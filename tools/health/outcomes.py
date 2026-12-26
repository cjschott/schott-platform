"""Stage 2 of the execution-outcome collector -- ENG-0006-H13 (E1).

Reads the outcome facts stage 1 (`tools.health_collection.capability_outcomes`)
wrote, decides attribution, and ingests one observation per qualifying
`capability-result` through H9. It runs as the Health service identity and
imports nothing from another plane.

**Identity comes from this code path, not from the input** (ruling 3, the H13
boundary ruling, and Q-H13-3). `collector_id` is the compiled `COLLECTOR_ID`,
whose declaration in Health's closed collector registry names this module as
the collector, and the closed set handed to ingestion is the compiled
`PRODUCTION_COLLECTORS`. A fact
carries no collector, dimension, unit, value or provenance shape: each is
decided here, so a substituted input can at most describe a different
capability result, which anything able to write the Capability store could
already do (see stage 1 on the trust limit).

**Attribution is ADR-0013's table, and an unmapped class refuses:**

  completed (result admitted)  success-count "1"
  provider-error               failure-count "1"
  refused                      not counted: platform-governed
  cancelled                    refused: emitted by nothing, so unruled here
  adapter-error,
  serialisation-failure        not counted: Kyri's failure, not the subject's
  timeout, interrupted         not counted: ambiguous (D2)

**A completed execution without an admitted result is never a success**
(ruling on Q-H13-4). `success-count` needs `completed`, an admitted result and
no reason. A `completed` result without one is a failure only where the
execution contract attributes the missing result to the capability instance,
and it attributes it to nobody: the contract presents it as `result-missing`,
`serialisation-failure` or `adapter-error` without naming a party, and the
CRES `reason` cannot tell those apart. It is therefore not counted, reported
as `completed-without-admitted-result` with the CRES reason beside it.

**One observation per qualifying result** (ruling on Q-H13-1), valued "1",
observed at the result's `ended_at` -- the execution's own end, never
`recorded_at` and never the current time, and refused when absent or invalid.
Re-collecting the same result is a replay (H9), and a result whose stored
observation differs from what it would now produce is refused, so one result
is never counted twice.
"""

from __future__ import annotations

import dataclasses
import json
import re
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Iterable, Mapping

from . import errors as E
from .collector_registry import COLLECTORS
from .observation_index import IndexUnavailable, find_by_reference
from .observations import ingest_observation
from .operator import _open_store
from .records import SOURCE_FINGERPRINT, _instant, parse
from .store import HealthStore, HealthStoreError

__all__ = ["ATTRIBUTION", "COLLECTOR_ID", "PRODUCTION_COLLECTORS", "CollectionReport", "OutcomeResult",
           "collect_command", "collect_outcomes"]

COLLECTOR_ID = "capability-outcome"
DECLARATION = COLLECTORS[COLLECTOR_ID]
PRODUCTION_COLLECTORS = frozenset({DECLARATION.collector_id})

# outcome class -> (dimension, or None when not counted, and why). Every
# released class but one; the suite holds the keys to
# `tools.capability.records.OUTCOME_CLASSES`. The one absent is the class the
# runtime emits nowhere (`contract_outcome.UNREACHABLE_OUTCOME_CLASSES`): ADR-0013
# would count it as neither, and while nothing produces it, it is refused as
# unmapped -- the same stance the contract translation takes -- so its first
# appearance is a ruling rather than a default. Either way it never counts.
ATTRIBUTION: Mapping[str, tuple[str | None, str | None]] = {
    "completed": ("success-count", None),
    "provider-error": ("failure-count", None),
    "refused": (None, "platform-governed"),
    "adapter-error": (None, "platform-side"),
    "serialisation-failure": (None, "platform-side"),
    "timeout": (None, "ambiguous"),
    "interrupted": (None, "ambiguous"),
}

FACT_FIELDS = ("kind", "capability_result_id", "invocation_record_id",
               "instance_id", "outcome_class", "reason", "result_admitted",
               "ended_at", "source_fingerprint")
STAGE1_REFUSALS = frozenset({
    "result-unreadable", "result-malformed", "recorded-at-invalid",
    "source-not-canonical", "invocation-unreadable", "invocation-malformed",
})
# The Capability writer's governed terminal reasons
# (`tools.capability.records.TERMINAL_REASONS`), restated because Health may
# not import the Capability Runtime; the suite asserts they agree. Reported
# beside an uncounted completion, so it can be inspected without echoing an
# arbitrary source string.
TERMINAL_REASONS = ("result-missing", "serialisation-failure")
RESULT_ID = re.compile(r"CRES-[0-9]{6}")
INVOCATION_ID = re.compile(r"CINV-[0-9]{6}")
INSTANCE_ID = re.compile(r"CINST-[0-9]{6}")
MAX_LINE_BYTES = 4096

OUTCOME_REFUSALS = frozenset({
    "line-malformed", "fact-malformed", "outcome-class-unmapped",
    "ended-at-missing", "ended-at-invalid", "result-repeated",
    "result-conflicts-with-stored", "source-refused", "observation-refused",
    "committed-unverified",
})


@dataclass(frozen=True)
class OutcomeResult:
    """One line's outcome. `status` is `accepted`, `replayed`, `not-counted`,
    `refused` or `committed-unverified`. Identifiers and codes only."""

    status: str
    capability_result_id: str | None = None
    reason: str | None = None
    observation_id: str | None = None
    record_code: str | None = None
    # For an uncounted completion: the CRES reason, or `unrecognised`.
    source_reason: str | None = None


@dataclass(frozen=True)
class CollectionReport:
    results: tuple[OutcomeResult, ...]

    def count(self, status: str) -> int:
        return sum(1 for result in self.results if result.status == status)


def _no_float(literal: str) -> Any:
    raise ValueError("fractional number")


def _no_constant(literal: str) -> Any:
    raise ValueError("non-finite number")


def _no_duplicates(pairs: list) -> dict:
    keys = [key for key, _ in pairs]
    if len(set(keys)) != len(keys):
        raise ValueError("duplicate key")
    return dict(pairs)


def _line(raw: Any) -> Any:
    """One JSON object, read strictly: no float, no NaN, no repeated key."""
    if isinstance(raw, str):
        raw = raw.encode("utf-8")
    if not isinstance(raw, bytes) or len(raw) > MAX_LINE_BYTES:
        return None
    try:
        value = json.loads(raw.decode("utf-8"), parse_float=_no_float,
                           parse_constant=_no_constant,
                           object_pairs_hook=_no_duplicates)
    except (UnicodeDecodeError, ValueError):
        return None
    return value if isinstance(value, dict) else None


def _text_matching(value: Any, pattern: re.Pattern[str]) -> bool:
    return isinstance(value, str) and pattern.fullmatch(value) is not None


def _fact_valid(fact: Mapping[str, Any]) -> bool:
    return (tuple(sorted(fact)) == tuple(sorted(FACT_FIELDS))
            and _text_matching(fact["capability_result_id"], RESULT_ID)
            and _text_matching(fact["invocation_record_id"], INVOCATION_ID)
            and _text_matching(fact["instance_id"], INSTANCE_ID)
            and isinstance(fact["outcome_class"], str)
            and (fact["reason"] is None or isinstance(fact["reason"], str))
            and type(fact["result_admitted"]) is bool
            and (fact["ended_at"] is None or isinstance(fact["ended_at"], str))
            and _text_matching(fact["source_fingerprint"], SOURCE_FINGERPRINT))


def _observation(fact: Mapping[str, Any], dimension: str) -> dict[str, Any]:
    return {
        "subject_type": "capability-instance",
        "subject_id": fact["instance_id"],
        "dimension": dimension,
        "measured_value": "1",
        "unit": "count",
        "observed_at": fact["ended_at"],
        "collector_id": COLLECTOR_ID,
        "source_fingerprint": fact["source_fingerprint"],
        "collection_status": "collected",
        "provenance": {
            "class": "observed",
            "collector": COLLECTOR_ID,
            "capability_result_id": fact["capability_result_id"],
            "invocation_record_id": fact["invocation_record_id"],
            "source_fingerprint_preimage": DECLARATION.fingerprint_preimage,
        },
    }


def _scanned_for_result(store: HealthStore, identifier: str) -> list:
    """Every observation this collector stored for one result, by full scan."""
    found = []
    for stem, payload in store.scan_records("capability-health-observation"):
        if not isinstance(payload, dict):
            continue
        try:
            record = parse("capability-health-observation", payload)
        except E.HealthRecordError:
            continue
        if record.collector_id == COLLECTOR_ID and record.observation_id == stem \
                and record.provenance.get("capability_result_id") == identifier:
            found.append(record)
    return found


def _stored_for_result(store: HealthStore, identifier: str) -> dict[str, Any] | None:
    """What this collector already stored for one capability result: the
    first such observation, in identifier order, without its identity.

    Read through the observation index inside the store's critical section,
    so it sees every committed observation; by scan when the index cannot
    serve. Each candidate the index names is verified in full."""
    with store.request_critical_section("observation"):
        try:
            found = find_by_reference(store, COLLECTOR_ID, "capability_result_id",
                                      identifier)
        except IndexUnavailable:
            found = _scanned_for_result(store, identifier)
    if not found:
        return None
    content = found[0].to_dict()
    del content["observation_id"]
    return content


def _refused(identifier: Any, reason: str, *, record_code: str | None = None,
             observation_id: str | None = None) -> OutcomeResult:
    assert reason in OUTCOME_REFUSALS
    status = "committed-unverified" if reason == "committed-unverified" else "refused"
    return OutcomeResult(status=status,
                         capability_result_id=identifier
                         if _text_matching(identifier, RESULT_ID) else None,
                         reason=reason, record_code=record_code,
                         observation_id=observation_id)


def _collect_one(store: HealthStore, fact: Any, seen: set[str]) -> OutcomeResult:
    if fact is None:
        return _refused(None, "line-malformed")
    identifier = fact.get("capability_result_id")
    if fact.get("kind") == "refusal":
        if set(fact) == {"kind", "capability_result_id", "code"} and \
                fact["code"] in STAGE1_REFUSALS and \
                _text_matching(identifier, RESULT_ID):
            return _refused(identifier, "source-refused", record_code=fact["code"])
        return _refused(identifier, "fact-malformed")
    if fact.get("kind") != "outcome" or not _fact_valid(fact):
        return _refused(identifier, "fact-malformed")
    if identifier in seen:
        return _refused(identifier, "result-repeated")
    seen.add(identifier)
    if fact["outcome_class"] not in ATTRIBUTION:
        return _refused(identifier, "outcome-class-unmapped")
    dimension, uncounted = ATTRIBUTION[fact["outcome_class"]]
    if dimension == "success-count" and \
            (fact["result_admitted"] is not True or fact["reason"] is not None):
        return OutcomeResult(
            status="not-counted", capability_result_id=identifier,
            reason="completed-without-admitted-result",
            source_reason=fact["reason"] if fact["reason"] is None
            or fact["reason"] in TERMINAL_REASONS else "unrecognised")
    if dimension is None:
        return OutcomeResult(status="not-counted", capability_result_id=identifier,
                             reason=uncounted)
    if fact["ended_at"] is None:
        return _refused(identifier, "ended-at-missing")
    try:
        _instant("capability-outcome", "ended_at", fact["ended_at"])
    except E.HealthRecordError:
        return _refused(identifier, "ended-at-invalid")
    payload = _observation(fact, dimension)
    previous = _stored_for_result(store, identifier)
    if previous is not None and previous != payload:
        return _refused(identifier, "result-conflicts-with-stored")
    result = ingest_observation(store, payload,
                                registered_collectors=PRODUCTION_COLLECTORS)
    if result.status in ("accepted", "replayed"):
        return OutcomeResult(status=result.status, capability_result_id=identifier,
                             observation_id=result.observation_id)
    if result.status == "committed-unverified":
        return _refused(identifier, "committed-unverified",
                        observation_id=result.observation_id)
    return _refused(identifier, "observation-refused",
                    record_code=result.record_code or result.reason)


def collect_outcomes(store: HealthStore, lines: Iterable[Any]) -> CollectionReport:
    """Ingest every qualifying outcome in `lines`. Never raises for a bad line."""
    if not isinstance(store, HealthStore):
        raise E.refuse(E.FIELD_TYPE_INVALID, kind="capability-outcome",
                       field="store")
    seen: set[str] = set()
    results = tuple(_collect_one(store, _line(raw), seen) for raw in lines)
    return CollectionReport(results=results)


COLLECT_EXIT = {"accepted": 0, "replayed": 0, "not-counted": 0, "refused": 1,
                "committed-unverified": 3}


def collect_command(lines: Iterable[Any], *,
                    store_root: Path | str) -> tuple[int, dict]:
    """Stage 2 as the service identity runs it. (exit status, the report)."""
    store, refusal = _open_store(store_root)
    if store is None:
        return 2, {"status": "refused", "reason": refusal}
    try:
        report = collect_outcomes(store, lines)
    except HealthStoreError:
        return 2, {"status": "refused", "reason": "store-untrusted"}
    status = max((COLLECT_EXIT[r.status] for r in report.results), default=0)
    return status, {"results": [dataclasses.asdict(r) for r in report.results]}
