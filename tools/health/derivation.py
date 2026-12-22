"""Health state derivation -- ENG-0006-H10 (component D1c).

**The first Health component permitted to conclude.** It reads a subject's
verified envelope head, the subject's observations and its prior state, and
writes one `capability-health-state`. It writes no degradation event (H11),
no recommendation (H12), and nothing outside the Health store. It reads no
clock: the evaluation instant is always the caller's.

**Per dimension, the standing comes from the condition evaluator** (ADR-0019,
"Consumers of the hysteresis result"):

  unknown                      the condition is unknown, the evidence is not
                               current, or fresh sources contradict each other
  clear                        not satisfied, on current evidence
  violation-not-established    satisfied, but its hysteresis is not satisfied
  violating                    satisfied, with its hysteresis satisfied

Hysteresis is consulted only for a dimension whose entry condition is
satisfied, and never turns missing, stale or insufficient evidence into
`clear`.

**Worst dimension wins, with a finding carried until it is disproved**
(rulings on Q-H10-1 and Q-H10-3):

  * A violating dimension makes the subject `degraded`.
  * A prior `degraded` or `unavailable` finding is retained, per dimension,
    until that dimension's EXIT condition satisfies its hysteresis. Evidence
    loss is not recovery: a retained finding is never cleared by a move into
    an inert state, so it cannot indirectly restore eligibility it removed.
    A retained finding cites the observations that established it, recorded
    separately from the current evidence in `dimension_results`; nothing is
    presented as current support that is not.
  * Otherwise any unknown or not-yet-established dimension makes the subject
    `unknown`, with no prior state and equally from a prior `healthy`: a
    violation that has not satisfied hysteresis never supports `healthy`.
  * `healthy` needs every declared dimension clear and at least one clear
    dimension, other than a subject-reported one, measured by a collector that
    is not the subject.
  * No envelope is `unmonitored`. An envelope declaring only subject-reported
    dimensions is `insufficient-policy`.

Derivation never emits `withheld` (D1) and never newly derives `unavailable`:
which dimensions establish "not responding" is not yet ruled, and the
conservative reading is the one that subtracts nothing.

**An evaluation that ran and found nothing is recorded** (ruling on Q-H10-2):
an inert state may cite no observation, and every other state cites at least
one. Nothing is substituted for a missing citation.

**Not here:** a CLI, a timer, a daemon, a transition record, any read of
another plane, and any decision about eligibility.
"""

from __future__ import annotations

from dataclasses import dataclass
from datetime import datetime
from pathlib import Path
from typing import Any, Mapping

from . import errors as E
from .conditions import evaluate_condition
from .freshness import evaluate_freshness
from .hysteresis import evaluate_hysteresis
from .ingest import verify
from .records import (EMPTY_CITATION_STATES, IDENTITY_FIELD, SUBJECT_TYPES,
                      HealthRecord, _instant, _text, parse, validate_citations)
from .store import HealthStore, HealthStoreError

__all__ = ["DERIVATION_REFUSALS", "SUBJECT_REPORTED_DIMENSIONS", "Derivation",
           "StateResult", "derive_state", "evaluate_subject"]

ENVELOPE = "capability-health-envelope"
OBSERVATION = "capability-health-observation"
STATE = "capability-health-state"
# Never allocated: the sequence starts at 1.
STATE_PROBE_ID = "CHSTATE-000000"
_EVAL = "state-derivation"
_STATE_SECTION = "state"

STANDINGS = ("clear", "unknown", "violation-not-established", "violating")
FINDING_STATES = ("degraded", "unavailable")
# A subject's own liveness claim. It may support bounded liveness and never,
# alone, `healthy` (ADR-0013, "A subject cannot establish its own health").
SUBJECT_REPORTED_DIMENSIONS = ("heartbeat-freshness",)
# Worst last, so the stored label is the least favourable of the dimensions'.
_FRESHNESS_ORDER = ("current", "aging", "stale", "unknown")
PROVENANCE = {"class": "derived", "derivation": "eng-0006-h10"}

DERIVATION_REFUSALS = frozenset({
    "parameters-invalid",                 # S1
    "envelopes-unverifiable",             # S2
    "subject-frozen",
    "state-history-unreadable",           # S3
    "evaluation-not-after-prior",
    "prior-state-withheld",
    "state-invalid",                      # S5
    "state-roundtrip-unstable",           # S6
    "allocation-refused",                 # S7
    "write-refused",                      # S8
    "committed-unverified",               # S9
})


@dataclass(frozen=True)
class Derivation:
    """A derived state, before it has an identity. `transition` names the
    move from the prior state, or is None for a first evaluation or an
    unchanged state; it is for H11 and is not written here."""

    payload: Mapping[str, Any]
    cited: tuple[str, ...]
    transition: tuple[str, str] | None


@dataclass(frozen=True)
class _Dimension:
    name: str
    standing: str
    reason: str | None
    observation_ids: tuple[str, ...]
    freshness: str
    independent: bool
    review: bool


def _record(value: Any, kind: str, field: str) -> HealthRecord:
    if not isinstance(value, HealthRecord) or value.kind != kind:
        raise E.refuse(E.FIELD_TYPE_INVALID, kind=_EVAL, field=field,
                       detail=kind)
    return value


def _moment(value: str) -> datetime:
    return datetime.fromisoformat(value)


def _contradiction(name: str, entry: Mapping[str, Any], observations: tuple,
                   instant: str) -> tuple[str, ...] | None:
    """The newest fresh observation of each collector, if they disagree.

    ADR-0013: two or more fresh observations of one dimension from different
    collectors, disagreeing about the declared condition, are `unknown` with
    every one cited. Newest-wins is exactly what this refuses to do. Decided
    for `instant` conditions only: a windowed count already aggregates every
    collector's observations, and what a disagreement between counts would be
    is not declared.
    """
    if entry["aggregation"]["kind"] != "instant" or \
            entry["freshness_policy_seconds"] is None:
        return None
    newest: dict[str, Any] = {}
    for observation in observations:
        if observation.dimension != name:
            continue
        verdict = evaluate_condition(
            dimension=name, unit=entry["unit"],
            condition=entry["entry_condition"], aggregation={"kind": "instant"},
            freshness_policy_seconds=entry["freshness_policy_seconds"],
            observations=[observation], evaluated_at=instant).outcome
        if verdict == "unknown":
            continue
        key = (_moment(observation.observed_at), observation.observation_id)
        held = newest.get(observation.collector_id)
        if held is None or key > held[0]:
            newest[observation.collector_id] = (key, verdict,
                                                observation.observation_id)
    if len({verdict for _, verdict, _ in newest.values()}) < 2:
        return None
    return tuple(sorted(identifier for _, _, identifier in newest.values()))


def _dimension(name: str, entry: Mapping[str, Any], observations: tuple,
               subject_id: str, instant: str) -> _Dimension:
    policy = entry["freshness_policy_seconds"]
    freshness = evaluate_freshness(dimension=name, freshness_policy_seconds=policy,
                                   observations=observations,
                                   evaluated_at=instant).state
    contradicting = _contradiction(name, entry, observations, instant)
    if contradicting is not None:
        return _Dimension(name, "unknown", "contradicting-sources", contradicting,
                          freshness, False, True)
    condition = evaluate_condition(
        dimension=name, unit=entry["unit"], condition=entry["entry_condition"],
        aggregation=entry["aggregation"], freshness_policy_seconds=policy,
        observations=observations, evaluated_at=instant)
    cited = tuple(condition.observation_ids)
    if condition.outcome == "unknown":
        return _Dimension(name, "unknown", condition.unknown_reason, cited,
                          freshness, False,
                          condition.unknown_reason == "null-freshness-policy")
    if condition.outcome == "not-satisfied":
        # `stale_may_support_healthy: false` holds by construction: a clear
        # result rests on usable observations, which are within the freshness
        # policy at the evaluation instant, so stale evidence is never clear.
        by_id = {o.observation_id: o for o in observations}
        independent = any(by_id[i].collector_id != subject_id for i in cited)
        return _Dimension(name, "clear", None, cited, freshness, independent,
                          False)
    hysteresis = evaluate_hysteresis(
        dimension=name, unit=entry["unit"], condition=entry["entry_condition"],
        hysteresis=entry["hysteresis"], freshness_policy_seconds=policy,
        observations=observations, evaluated_at=instant)
    if hysteresis.outcome == "satisfied":
        interval = tuple(hysteresis.proof.derived_from_observation_ids)
        return _Dimension(name, "violating", None,
                          tuple(sorted(set(cited) | set(interval))),
                          freshness, False, False)
    return _Dimension(name, "violation-not-established",
                      f"hysteresis-{hysteresis.outcome}-{hysteresis.reason}",
                      cited, freshness, False, False)


def _prior_findings(prior: HealthRecord | None,
                    declared: tuple[str, ...]) -> dict[str, tuple[str, ...]]:
    """Each dimension a prior finding rests on, with the observations it cited.

    A prior state that does not say which dimensions its finding rests on is
    read as resting on every declared dimension, so each must prove its exit.
    """
    if prior is None or prior.state not in FINDING_STATES:
        return {}
    results = getattr(prior, "dimension_results", None)
    if isinstance(results, Mapping):
        found = {name: tuple(entry.get("finding_observation_ids") or ())
                 for name, entry in results.items()
                 if isinstance(entry, Mapping) and entry.get("finding")}
        if found:
            return found
    return {name: tuple(prior.derived_from_observation_ids) for name in declared}


def _exit_proven(name: str, entry: Mapping[str, Any], observations: tuple,
                 instant: str) -> str:
    """`exit-proven`, or why the exit is not proven."""
    result = evaluate_hysteresis(
        dimension=name, unit=entry["unit"], condition=entry["exit_condition"],
        hysteresis=entry["hysteresis"],
        freshness_policy_seconds=entry["freshness_policy_seconds"],
        observations=observations, evaluated_at=instant)
    if result.outcome == "satisfied":
        return "exit-proven"
    return f"exit-{result.outcome}-{result.reason}"


def _describe(dimension: _Dimension) -> str:
    if dimension.reason is None:
        return f"{dimension.name}: {dimension.standing}"
    return f"{dimension.name}: {dimension.standing} ({dimension.reason})"


def derive_state(*, subject_type: Any, subject_id: Any, envelope: Any,
                 observations: Any, prior: Any, evaluated_at: Any) -> Derivation:
    """Derive one state. Deterministic, and performs no I/O.

    `envelope` is the subject's verified head or None; `observations` are the
    subject's parsed observations; `prior` is the subject's latest state
    before `evaluated_at`, or None. Every parameter is keyword-only and
    `evaluated_at` has no default, so the instant is always the caller's.
    Raises `HealthRecordError` on an input it cannot derive from.
    """
    if subject_type not in SUBJECT_TYPES:
        raise E.refuse(E.SUBJECT_TYPE_NOT_PERMITTED, kind=_EVAL,
                       field="subject_type")
    _text(_EVAL, "subject_id", subject_id)
    instant = _instant(_EVAL, "evaluated_at", evaluated_at)
    subject = (subject_type, subject_id)
    if envelope is not None:
        envelope = _record(envelope, ENVELOPE, "envelope")
    if prior is not None:
        prior = _record(prior, STATE, "prior")
        if prior.state == "withheld":
            # D1: publication authority is deferred, and derivation must not
            # overwrite a decision it may never make.
            raise E.refuse(E.CONDITIONAL_REQUIREMENT_UNMET, kind=_EVAL,
                           field="prior", detail="withheld")
    if isinstance(observations, (str, bytes, Mapping)):
        raise E.refuse(E.FIELD_TYPE_INVALID, kind=_EVAL, field="observations",
                       detail="sequence")
    observations = tuple(_record(o, OBSERVATION, "observations")
                         for o in observations)
    for record in (envelope, prior, *observations):
        if record is not None and \
                (record.subject_type, record.subject_id) != subject:
            raise E.refuse(E.CROSS_SUBJECT_CITATION, kind=_EVAL,
                           field="observations" if record.kind == OBSERVATION
                           else record.kind)

    declared = tuple(sorted(envelope.dimensions)) if envelope is not None else ()
    dimensions = {name: _dimension(name, envelope.dimensions[name], observations,
                                   subject_id, instant)
                  for name in declared}

    # Findings: established now, or carried from the prior state until their
    # exit is proven.
    findings: dict[str, tuple[str, str | None, tuple[str, ...]]] = {}
    recoveries: dict[str, str] = {}
    for name, dimension in dimensions.items():
        if dimension.standing == "violating":
            findings[name] = ("established", None, dimension.observation_ids)
    prior_findings = _prior_findings(prior, declared)
    for name, cited in sorted(prior_findings.items()):
        if name in findings:
            continue
        outcome = ("exit-not-declared" if name not in dimensions else
                   _exit_proven(name, envelope.dimensions[name], observations,
                                instant))
        recoveries[name] = outcome
        if outcome != "exit-proven":
            findings[name] = ("retained", prior.state_id, cited)

    clear = [d for d in dimensions.values() if d.standing == "clear"]
    open_ = [d for d in dimensions.values() if d.standing != "clear"]
    review = any(d.review for d in dimensions.values())
    if findings:
        # A prior `unavailable` stands while any dimension it rests on is
        # still a finding, whether retained or violating again: moving it to
        # `degraded` would restore eligibility nothing has proved.
        continuing = prior is not None and prior.state == "unavailable" and \
            any(name in findings for name in prior_findings)
        state = "unavailable" if continuing else "degraded"
        parts = []
        for name, (basis, origin, _) in sorted(findings.items()):
            if basis == "established":
                parts.append(f"{name}: entry condition violated, hysteresis satisfied")
            else:
                parts.append(f"{name}: finding of {origin} retained "
                             f"({recoveries[name]}); evidence loss is not recovery")
        reason = f"{state}: " + "; ".join(parts)
    elif envelope is None:
        state = "unmonitored"
        reason = "unmonitored: no envelope is declared for this subject"
    elif not declared or set(declared) <= set(SUBJECT_REPORTED_DIMENSIONS):
        state = "insufficient-policy"
        review = True
        reason = ("insufficient-policy: the envelope declares only "
                  "subject-reported dimensions, which cannot establish health")
    elif open_:
        state = "unknown"
        reason = "unknown: " + "; ".join(_describe(d) for d in open_)
    elif not any(d.independent and d.name not in SUBJECT_REPORTED_DIMENSIONS
                 for d in clear):
        state = "unknown"
        reason = ("unknown: no clear dimension is measured independently of "
                  "the subject")
    else:
        state = "healthy"
        reason = ("healthy: every declared dimension is clear on current "
                  "evidence: " + ", ".join(d.name for d in clear))
    if prior is not None and prior.state != state:
        if prior.state == "healthy" and state not in FINDING_STATES:
            reason += (f"; current evidence no longer supports the healthy "
                       f"state of {prior.state_id}")
        elif prior.state in FINDING_STATES and state not in FINDING_STATES:
            reason += f"; the finding of {prior.state_id} is disproved"

    results: dict[str, Any] = {}
    for name in declared:
        dimension = dimensions[name]
        basis, origin, finding_cited = findings.get(name, (None, None, ()))
        results[name] = {
            "standing": dimension.standing,
            "reason": dimension.reason,
            "observation_ids": list(dimension.observation_ids),
            "freshness": dimension.freshness,
            "finding": basis,
            "finding_state_id": origin,
            "finding_observation_ids": list(finding_cited),
            "recovery": recoveries.get(name),
        }
    for name, (basis, origin, finding_cited) in sorted(findings.items()):
        if name not in results:
            results[name] = {
                "standing": "unknown", "reason": "dimension-not-declared",
                "observation_ids": [], "freshness": "unknown",
                "finding": basis, "finding_state_id": origin,
                "finding_observation_ids": list(finding_cited),
                "recovery": recoveries.get(name),
            }

    cited = set()
    for entry in results.values():
        cited.update(entry["observation_ids"])
        cited.update(entry["finding_observation_ids"])
    cited_ids = tuple(sorted(cited))
    if not cited_ids and state not in EMPTY_CITATION_STATES:
        # Unreachable by construction: a clear, violating or retained
        # dimension always cites. Kept so a weakened derivation refuses rather
        # than writing a finding or a positive claim that cites nothing.
        raise E.refuse(E.FIELD_EMPTY, kind=_EVAL,
                       field="derived_from_observation_ids")
    labels = [r["freshness"] for r in results.values()] or ["unknown"]
    freshness = max(labels, key=_FRESHNESS_ORDER.index)

    payload: dict[str, Any] = {
        "subject_type": subject_type,
        "subject_id": subject_id,
        "state": state,
        "envelope_id": None if envelope is None else envelope.envelope_id,
        "envelope_version": None if envelope is None else envelope.envelope_version,
        "derived_from_observation_ids": list(cited_ids),
        "freshness": freshness,
        "reason": reason,
        "evaluated_at": instant,
        "provenance": dict(PROVENANCE),
        "review_required": review,
    }
    if results:
        payload["dimension_results"] = results
    if prior is not None:
        payload["supersedes"] = prior.state_id
    transition = None
    if prior is not None and prior.state != state:
        transition = (prior.state, state)
    return Derivation(payload=payload, cited=cited_ids, transition=transition)


# --- the store operation -------------------------------------------------

@dataclass(frozen=True)
class StateResult:
    """The outcome of one evaluation. Identifiers and codes only.

    `status` is `accepted`, `replayed`, `refused` or `committed-unverified`.
    `transition` is (from, to) when the state changed, for H11.
    """

    status: str
    stage: str | None = None
    reason: str | None = None
    state_id: str | None = None
    state: str | None = None
    transition: tuple[str, str] | None = None
    record_code: str | None = None

    @property
    def accepted(self) -> bool:
        return self.status in ("accepted", "replayed")


def _refused(stage: str, reason: str, *, record_code: str | None = None,
             state_id: str | None = None) -> StateResult:
    assert reason in DERIVATION_REFUSALS
    status = "committed-unverified" if reason == "committed-unverified" else "refused"
    return StateResult(status=status, stage=stage, reason=reason,
                       state_id=state_id, record_code=record_code)


def _parsed(kind: str, stem: str, payload: Any) -> HealthRecord | None:
    if not isinstance(payload, dict):
        return None
    try:
        record = parse(kind, payload)
    except E.HealthRecordError:
        return None
    return record if getattr(record, IDENTITY_FIELD[kind]) == stem else None


def _content(record: HealthRecord) -> dict[str, Any]:
    return {k: v for k, v in record.to_dict().items() if k != IDENTITY_FIELD[STATE]}


def evaluate_subject(store: HealthStore, *, subject_type: Any, subject_id: Any,
                     evaluated_at: Any, approval_root: Path | str,
                     trusted_uid: Any,
                     allow_own_uid_fixture: bool = False) -> StateResult:
    """Evaluate one subject at `evaluated_at` and write its state, or refuse.

    S1 parameters; then, inside the store-wide critical section: S2 the
    envelopes verify and the subject is not frozen; S3 the subject's state
    history is readable and ends before `evaluated_at`; S4 derive; S5 the
    record validates and every citation resolves to this subject; S6 it
    survives serialisation; S7 allocate; S8 write; S9 read back. A state
    already recorded at the same instant with the same content is `replayed`.
    Never raises for a refused input.
    """
    # S1
    try:
        if not isinstance(store, HealthStore):
            raise E.refuse(E.FIELD_TYPE_INVALID, kind=_EVAL, field="store")
        if subject_type not in SUBJECT_TYPES:
            raise E.refuse(E.SUBJECT_TYPE_NOT_PERMITTED, kind=_EVAL)
        _text(_EVAL, "subject_id", subject_id)
        instant = _moment(_instant(_EVAL, "evaluated_at", evaluated_at))
    except E.HealthRecordError as error:
        return _refused("S1", "parameters-invalid", record_code=error.code)
    subject = (subject_type, subject_id)

    with store.request_critical_section(_STATE_SECTION):
        # S2: only a verified, approved envelope head is evaluated against.
        report = verify(store, approval_root=approval_root,
                        trusted_uid=trusted_uid,
                        allow_own_uid_fixture=allow_own_uid_fixture)
        if report.status == "refused" or report.blocked:
            return _refused("S2", "envelopes-unverifiable")
        if subject in report.frozen:
            return _refused("S2", "subject-frozen")
        head = dict(report.heads).get(subject)
        envelope = None
        if head is not None:
            envelope = _parsed(ENVELOPE, head, store.read_record(ENVELOPE, head))
            if envelope is None:
                return _refused("S2", "envelopes-unverifiable")

        # S3: a state file that cannot be attributed leaves the history
        # uncertain, and a retained finding cannot be judged against it.
        history = []
        for stem, payload in store.scan_records(STATE):
            record = _parsed(STATE, stem, payload)
            if record is None:
                return _refused("S3", "state-history-unreadable")
            if (record.subject_type, record.subject_id) == subject:
                history.append(record)
        history.sort(key=lambda r: (_moment(r.evaluated_at), r.state_id))
        earlier = [r for r in history if _moment(r.evaluated_at) < instant]
        same = [r for r in history if _moment(r.evaluated_at) == instant]
        if any(_moment(r.evaluated_at) > instant for r in history):
            return _refused("S3", "evaluation-not-after-prior")
        prior = earlier[-1] if earlier else None
        if prior is not None and prior.state == "withheld":
            return _refused("S3", "prior-state-withheld")

        observations = []
        for stem, payload in store.scan_records(OBSERVATION):
            # A stored observation that does not parse is not usable evidence
            # (H9 AD-5), and is reported by `verify`'s structural check.
            record = _parsed(OBSERVATION, stem, payload)
            if record is not None and \
                    (record.subject_type, record.subject_id) == subject:
                observations.append(record)

        # S4
        try:
            derived = derive_state(subject_type=subject_type,
                                   subject_id=subject_id, envelope=envelope,
                                   observations=observations, prior=prior,
                                   evaluated_at=evaluated_at)
        except E.HealthRecordError as error:
            return _refused("S4", "state-invalid", record_code=error.code)

        # S5
        try:
            probe = parse(STATE, {**derived.payload,
                                  IDENTITY_FIELD[STATE]: STATE_PROBE_ID})
            cited = {o.observation_id: o for o in observations}
            if envelope is not None:
                cited[envelope.envelope_id] = envelope
            validate_citations(probe, cited)
        except E.HealthRecordError as error:
            return _refused("S5", "state-invalid", record_code=error.code)

        for existing in same:
            if _content(existing) == _content(probe):
                return StateResult(status="replayed", state_id=existing.state_id,
                                   state=existing.state,
                                   transition=derived.transition)
        if same:
            return _refused("S3", "evaluation-not-after-prior")

        # S6
        previewed = _parsed(STATE, STATE_PROBE_ID, store.preview_readback(probe))
        if previewed is None or previewed.to_dict() != probe.to_dict():
            return _refused("S6", "state-roundtrip-unstable")

        # S7
        try:
            state_id = store.allocate_id(STATE)
        except HealthStoreError:
            return _refused("S7", "allocation-refused")
        record = parse(STATE, {**derived.payload, IDENTITY_FIELD[STATE]: state_id})

        # S8
        try:
            store.write_record(STATE, record)
        except HealthStoreError:
            return _refused("S8", "write-refused")

        # S9
        try:
            stored_back = store.read_record(STATE, state_id)
        except Exception:  # noqa: BLE001
            stored_back = None
        verified = _parsed(STATE, state_id, stored_back)
        if verified is None or verified.to_dict() != record.to_dict():
            return _refused("S9", "committed-unverified", state_id=state_id)
        return StateResult(status="accepted", state_id=state_id,
                           state=record.state, transition=derived.transition)
