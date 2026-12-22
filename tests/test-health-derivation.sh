#!/usr/bin/env bash
set -Eeuo pipefail

# Behavioural validation for ENG-0006-H10: Health state derivation (D1c).
#
# `tools.health.derivation.derive_state` turns a subject's envelope, its
# observations and its prior state into one CHSTATE payload, and
# `evaluate_subject` writes it. The rulings under test:
#
#   Q-H10-1  a violation not yet established never supports `healthy`; with no
#            prior state it is `unknown`, from a prior `healthy` it is
#            `unknown`, and a prior finding is retained until its exit is
#            proven, citing what established it and never presenting that as
#            current evidence
#   Q-H10-2  only `unknown`, `unmonitored` and `insufficient-policy` may cite
#            nothing; a run that found nothing leaves a record
#   Q-H10-3  a move into an inert state on evidence loss records its reason and
#            never clears a finding
#   Q-H13-1  under one observation per qualifying result, a window with no
#            failure observation is `unknown`, never `healthy`
#
# Expected values are written here from the rulings and ADR-0013/0019, never
# read from the module. FIXTURES ONLY: every store and approval directory is a
# temporary directory owned by the user running this suite.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

PRODUCTION_HEALTH_ROOT="/var/lib/kyri/health"   # prod-path-reference
if [[ -e "${PRODUCTION_HEALTH_ROOT}" ]]; then
  production_before="present"
else
  production_before="absent"
fi

python3 - "${ROOT}" <<'PY'
import atexit
import copy
import os
import random
import shutil
import sys
import tempfile
from datetime import datetime, timedelta
from pathlib import Path

root = Path(sys.argv[1])
sys.path.insert(0, str(root))
failures = 0


def check(condition, description):
    global failures
    if condition:
        print(f"PASS: {description}")
    else:
        print(f"FAIL: {description}", file=sys.stderr)
        failures += 1


from tools.common import canonical_json  # noqa: E402
from tools.health import derivation as D  # noqa: E402
from tools.health import errors as E  # noqa: E402
from tools.health import ingest as I  # noqa: E402
from tools.health import observations as O  # noqa: E402
from tools.health import records as H  # noqa: E402
from tools.health.store import HealthStore  # noqa: E402

ENV, OBS, STATE = ("capability-health-envelope", "capability-health-observation",
                   "capability-health-state")
SUBJECT = "CINST-000007"
T = datetime.fromisoformat("2026-12-21T12:00:00+00:00")
UID = os.geteuid()
SCRATCH = Path(tempfile.mkdtemp(prefix="h10-derivation-"))
atexit.register(shutil.rmtree, SCRATCH, True)


def at(seconds_before):
    return (T - timedelta(seconds=seconds_before)).isoformat()


EVAL = at(0)

# --- hand-written fixtures -----------------------------------------------------
# A 300-second freshness policy and a 120-second duration: see Q-H10-4 for why
# the duration must not exceed the policy.
LATENCY = {
    "dimension": "latency", "unit": "milliseconds",
    "aggregation": {"kind": "instant"},
    "entry_condition": {"operator": "gt", "value": "2000"},
    "exit_condition": {"operator": "le", "value": "1500"},
    "hysteresis": {"kind": "duration", "seconds": 120, "max_gap_seconds": 30,
                   "min_samples": 3},
    "freshness_policy_seconds": 300,
}
AVAILABILITY = {
    "dimension": "availability", "unit": "boolean",
    "aggregation": {"kind": "instant"},
    "entry_condition": {"operator": "eq", "value": "0"},
    "exit_condition": {"operator": "eq", "value": "1"},
    "hysteresis": {"kind": "duration", "seconds": 60, "max_gap_seconds": 30,
                   "min_samples": 2},
    "freshness_policy_seconds": 300,
}
HEARTBEAT = {
    "dimension": "heartbeat-freshness", "unit": "seconds",
    "aggregation": {"kind": "instant"},
    "entry_condition": {"operator": "gt", "value": "60"},
    "exit_condition": {"operator": "le", "value": "30"},
    "hysteresis": {"kind": "duration", "seconds": 60, "max_gap_seconds": 30,
                   "min_samples": 2},
    "freshness_policy_seconds": 300,
}
# Q-H13-1: one observation per attributed failure, valued "1".
FAILURES = {
    "dimension": "failure-count", "unit": "count",
    "aggregation": {"kind": "windowed_count", "window_seconds": 600,
                    "min_samples": 1},
    "entry_condition": {"operator": "gt", "value": "3"},
    "exit_condition": {"operator": "le", "value": "1"},
    "hysteresis": {"kind": "duration", "seconds": 120, "max_gap_seconds": 60,
                   "min_samples": 2},
    "freshness_policy_seconds": 600,
}
APPROVAL = {
    "approval_statement_version": 1, "approval_domain": "capability-health-envelope",
    "operation": "initial", "request_id": "REQ-0001", "actor": "operator",
    "approving_authority": "operator-review",
    "approved_at": "2026-12-01T08:00:00+00:00",
    "canonicalisation": "kyri-strict-canonical-json/v1", "digest_algorithm": "sha256",
    "approval_digest": "sha256:" + "0" * 64,
    "approval_source": {"authority": "health-approvals", "name": "REQ-0001.json"},
}


def envelope(*entries, subject=SUBJECT, version=1, envelope_id="CHENV-0001"):
    extra = {} if version == 1 else {"supersedes": "CHENV-0001"}
    approval = dict(APPROVAL, operation="initial" if version == 1 else "replacement")
    return H.parse(ENV, {
        **extra, "envelope_id": envelope_id, "envelope_version": version,
        "subject_type": "capability-instance", "subject_id": subject,
        "dimensions": {e["dimension"]: copy.deepcopy(e) for e in entries},
        "evaluation": "worst-dimension-wins",
        "provenance": {"class": "declared"},
        "approval": approval})


_seq = [0]


def obs(dimension, value, seconds_before, *, collector="git-repository",
        status="collected", subject=SUBJECT):
    _seq[0] += 1
    unit = H.DIMENSION_UNITS[dimension]
    return H.parse(OBS, {
        "observation_id": f"CHOBS-{_seq[0]:06d}", "subject_type": "capability-instance",
        "subject_id": subject, "dimension": dimension,
        "measured_value": value if status == "collected" else None,
        "unit": unit, "observed_at": at(seconds_before), "collector_id": collector,
        "source_fingerprint": "sha256:" + f"{_seq[0]:064x}",
        "collection_status": status, "provenance": {"class": "observed"}})


def derive(env, observations, prior=None, evaluated_at=EVAL, subject=SUBJECT):
    return D.derive_state(subject_type="capability-instance", subject_id=subject,
                          envelope=env, observations=observations, prior=prior,
                          evaluated_at=evaluated_at)


def as_record(derived, state_id="CHSTATE-000001"):
    return H.parse(STATE, {**derived.payload, "state_id": state_id})


def dr(record, name):
    """One dimension result, thawed, so lists compare as lists."""
    return record.to_dict()["dimension_results"][name]


def violating_run(dimension="latency", value="2500", seconds=(130, 100, 70, 40, 10)):
    return [obs(dimension, value, s) for s in seconds]


def refused_with(code, label, **kwargs):
    try:
        derive(**kwargs)
        check(False, label)
    except E.HealthRecordError as error:
        check(error.code == code, f"{label} ({error.code})")


print("--- every derived payload is a valid CHSTATE ---")
# Asserted for every derivation below through `as_record`.

print("--- no envelope: unmonitored, citing nothing (Q-H10-2) ---")
d = derive(None, [])
r = as_record(d)
check(r.state == "unmonitored" and r.envelope_id is None and r.envelope_version is None,
      "no envelope derives unmonitored with a null citation of the envelope")
check(r.derived_from_observation_ids == () and r.review_required is False
      and r.freshness == "unknown", "unmonitored cites nothing, flags nothing, and is unknown-fresh")
check("no envelope" in r.reason, "unmonitored carries a written reason")
check(d.transition is None and getattr(r, "supersedes", None) is None,
      "a first evaluation is not a transition and supersedes nothing")
# Observations exist but no envelope governs them: still nothing is cited.
check(derive(None, [obs("latency", "100", 10)]).payload["derived_from_observation_ids"] == [],
      "with no envelope, no observation is cited as evidence for anything")

print("--- an envelope and no evidence: unknown, citing nothing ---")
r = as_record(derive(envelope(LATENCY), []))
check(r.state == "unknown" and r.derived_from_observation_ids == (),
      "no usable observation derives unknown with an empty citation")
check("latency: unknown (no-usable-observation)" in r.reason,
      "the reason names the dimension and why it is unknown")
check(dr(r, "latency")["standing"] == "unknown"
      and dr(r, "latency")["observation_ids"] == [],
      "the dimension result records the unknown standing with no evidence")
# A failed collection is not evidence of anything.
r = as_record(derive(envelope(LATENCY), [obs("latency", None, 10, status="failed")]))
check(r.state == "unknown" and r.derived_from_observation_ids == (),
      "a failed collection concludes nothing and is not cited")

print("--- clear, current, independent evidence: healthy ---")
o = obs("latency", "900", 10)
r = as_record(derive(envelope(LATENCY), [o]))
check(r.state == "healthy" and r.derived_from_observation_ids == (o.observation_id,),
      "a current clear reading from an independent collector derives healthy, citing it")
check(r.freshness == "current" and r.review_required is False,
      "healthy is current and needs no review")
# The subject measuring itself establishes nothing.
o = obs("latency", "900", 10, collector=SUBJECT)
r = as_record(derive(envelope(LATENCY), [o]))
check(r.state == "unknown" and "independently" in r.reason,
      "a clear reading the subject reported about itself does not support healthy")
# A subject-reported dimension alone never supports healthy, and an envelope
# of only that dimension is insufficient-policy.
r = as_record(derive(envelope(HEARTBEAT), [obs("heartbeat-freshness", "5", 10)]))
check(r.state == "insufficient-policy" and r.review_required is True,
      "an envelope of only subject-reported dimensions is insufficient-policy, flagged")
r = as_record(derive(envelope(HEARTBEAT, LATENCY),
                     [obs("heartbeat-freshness", "5", 10),
                      obs("latency", "900", 10, collector=SUBJECT)]))
check(r.state == "unknown",
      "a clear heartbeat plus a self-reported latency is not healthy")
# Every declared dimension must be clear.
r = as_record(derive(envelope(LATENCY, AVAILABILITY), [obs("latency", "900", 10)]))
check(r.state == "unknown" and "availability: unknown" in r.reason,
      "one dimension without evidence prevents healthy")

print("--- freshness and the Null Policy Rule ---")
o = obs("latency", "900", 400)
r = as_record(derive(envelope(LATENCY), [o]))
check(r.state == "unknown" and r.freshness == "stale",
      "a clear reading older than the policy is unknown and stored as stale")
null_policy = dict(LATENCY, freshness_policy_seconds=None)
r = as_record(derive(envelope(null_policy), [obs("latency", "900", 10)]))
check(r.state == "unknown" and r.review_required is True
      and "null-freshness-policy" in r.reason,
      "a null freshness policy is unknown with review_required")
o = obs("latency", "900", -30)
r = as_record(derive(envelope(LATENCY), [o]))
check(r.state == "unknown" and o.observation_id not in r.derived_from_observation_ids,
      "an observation after the evaluation instant supports nothing")

print("--- Q-H10-1: a violation not yet established ---")
one = [obs("latency", "2500", 10)]
d = derive(envelope(LATENCY), one)
r = as_record(d)
check(r.state == "unknown", "with no prior state, a single violating reading is unknown")
check(r.state not in ("healthy", "degraded"), "never healthy, and never degraded without proof")
check("violation-not-established" in r.reason
      and dr(r, "latency")["standing"] == "violation-not-established",
      "the reason and the dimension result name the unestablished violation")
check(r.derived_from_observation_ids == (one[0].observation_id,),
      "the unestablished violation cites the reading it rests on")
# Duration not met, coverage short, and a gap: each is not established.
for label, seconds in (("duration not met", (50, 30, 10)),
                       ("too few samples", (130, 10)),
                       ("a gap over the maximum", (130, 100, 40, 10))):
    r = as_record(derive(envelope(LATENCY), violating_run(seconds=seconds)))
    check(r.state == "unknown", f"{label}: the violation is not established, so unknown")

print("--- an established violation: degraded ---")
run = violating_run()
d = derive(envelope(LATENCY), run)
r = as_record(d)
check(r.state == "degraded", "a violation satisfying its hysteresis derives degraded")
check(set(o.observation_id for o in run) <= set(r.derived_from_observation_ids),
      "degraded cites the whole hysteresis interval")
check(dr(r, "latency")["finding"] == "established"
      and dr(r, "latency")["finding_state_id"] is None,
      "the finding is recorded as established now")
check(all(as_record(derive(envelope(LATENCY, AVAILABILITY),
                           run + [obs("availability", "1", 10)])).state != s
          for s in ("unavailable", "withheld")),
      "derivation does not newly derive unavailable or withheld")

print("--- Q-H10-1 / Q-H10-3: leaving healthy without a provable transition ---")
healthy = as_record(derive(envelope(LATENCY), [obs("latency", "900", 200)],
                           evaluated_at=at(190)), "CHSTATE-000001")
check(healthy.state == "healthy", "fixture: a prior healthy state")
d = derive(envelope(LATENCY), [], prior=healthy)
r = as_record(d, "CHSTATE-000002")
check(r.state == "unknown" and d.transition == ("healthy", "unknown"),
      "evidence loss after healthy is a move to unknown")
check("no longer supports the healthy state of CHSTATE-000001" in r.reason
      and "no-usable-observation" in r.reason,
      "the move records the actual reason, naming the prior state")
check(r.supersedes == "CHSTATE-000001" and r.derived_from_observation_ids == (),
      "it supersedes the prior state and cites nothing it does not rest on")
d = derive(envelope(LATENCY), [obs("latency", "2500", 10)], prior=healthy)
check(as_record(d).state == "unknown" and d.transition == ("healthy", "unknown"),
      "an unestablished violation after healthy is unknown, never healthy")

print("--- Q-H10-1 / Q-H10-3: a finding is retained until its exit is proven ---")
run = violating_run(seconds=(700, 670, 640, 610, 580))
degraded = as_record(derive(envelope(LATENCY), run, evaluated_at=at(575)),
                     "CHSTATE-000003")
check(degraded.state == "degraded", "fixture: a prior degraded finding")
established = set(degraded.derived_from_observation_ids)
# Total evidence loss.
d = derive(envelope(LATENCY), run, prior=degraded)
r = as_record(d, "CHSTATE-000004")
check(r.state == "degraded" and d.transition is None,
      "evidence loss retains degraded; it is not a transition into an inert state")
result = dr(r, "latency")
check(result["finding"] == "retained" and result["finding_state_id"] == "CHSTATE-000003",
      "the retained finding names the state that established it")
check(set(result["finding_observation_ids"]) == established
      and result["observation_ids"] == [],
      "the retained finding cites what established it, kept apart from current evidence (none)")
check(result["standing"] == "unknown" and r.freshness == "stale",
      "the current standing is unknown and the stored freshness is not current")
check("retained" in r.reason and "evidence loss is not recovery" in r.reason,
      "the reason says the finding was retained")
check(r.supersedes == "CHSTATE-000003", "the retained finding supersedes its predecessor")
# One clear reading is not an exit.
clear = [obs("latency", "900", 10)]
r = as_record(derive(envelope(LATENCY), run + clear, prior=degraded))
result = dr(r, "latency")
check(r.state == "degraded" and result["recovery"].startswith("exit-")
      and result["recovery"] != "exit-proven",
      "a single clear reading does not prove the exit, so the finding stands")
check(result["observation_ids"] == [clear[0].observation_id]
      and result["standing"] == "clear",
      "the current clear reading is recorded as current evidence, beside the retained finding")
# A reading between the thresholds is neither a violation nor an exit.
between = [obs("latency", "1800", s) for s in (130, 100, 70, 40, 10)]
r = as_record(derive(envelope(LATENCY), run + between, prior=degraded))
check(r.state == "degraded", "readings between the entry and exit thresholds retain the finding")
# The exit proven: recovery.
recovered = [obs("latency", "900", s) for s in (130, 100, 70, 40, 10)]
d = derive(envelope(LATENCY), run + recovered, prior=degraded)
r = as_record(d)
check(r.state == "healthy" and d.transition == ("degraded", "healthy"),
      "an exit satisfying its hysteresis recovers the subject to healthy")
check(dr(r, "latency")["recovery"] == "exit-proven"
      and dr(r, "latency")["finding"] is None,
      "the recovery is recorded as a proven exit")
check("disproved" in r.reason, "the reason says the finding was disproved")
# Exit proven, but another dimension unknown: unknown, not healthy, and that is
# a recovery, not evidence loss.
d = derive(envelope(LATENCY, AVAILABILITY), run + recovered, prior=degraded)
r = as_record(d)
check(r.state == "unknown" and dr(r, "latency")["recovery"] == "exit-proven",
      "a proven exit with another dimension unknown is unknown")
# A prior without per-dimension results must prove the exit on every
# declared dimension.
bare = H.parse(STATE, {k: v for k, v in degraded.to_dict().items()
                       if k != "dimension_results"})
r = as_record(derive(envelope(LATENCY, AVAILABILITY), run + recovered, prior=bare))
check(r.state == "degraded"
      and dr(r, "availability")["finding"] == "retained",
      "a finding that does not name its dimensions must be disproved on all of them")
# A dimension removed by a later envelope cannot prove its exit.
r = as_record(derive(envelope(AVAILABILITY, version=2), [obs("availability", "1", 10)],
                     prior=degraded))
check(r.state == "degraded"
      and dr(r, "latency")["recovery"] == "exit-not-declared",
      "a finding on a dimension the new envelope dropped is retained")

print("--- a prior unavailable stays unavailable while its finding continues ---")
unavailable = H.parse(STATE, dict(degraded.to_dict(), state="unavailable",
                                  state_id="CHSTATE-000005"))
r = as_record(derive(envelope(LATENCY), run, prior=unavailable))
check(r.state == "unavailable", "evidence loss retains unavailable")
r = as_record(derive(envelope(LATENCY), violating_run(), prior=unavailable))
check(r.state == "unavailable",
      "a continuing violation keeps unavailable rather than easing it to degraded")
r = as_record(derive(envelope(LATENCY), run + recovered, prior=unavailable))
check(r.state == "healthy", "a proven exit recovers an unavailable subject")
for inert in ("unknown", "unmonitored", "insufficient-policy"):
    check(as_record(derive(envelope(LATENCY), [], prior=unavailable)).state != inert,
          f"evidence loss never moves unavailable to {inert}")

print("--- withheld is never produced and never overwritten (D1) ---")
withheld = H.parse(STATE, dict(healthy.to_dict(), state="withheld"))
refused_with(E.CONDITIONAL_REQUIREMENT_UNMET, "a prior withheld state is refused",
             env=envelope(LATENCY), observations=[], prior=withheld)

print("--- contradicting sources (ADR-0013) ---")
a = obs("latency", "900", 20, collector="git-repository")
b = obs("latency", "2500", 10, collector="configuration-render")
r = as_record(derive(envelope(LATENCY), [a, b]))
check(r.state == "unknown" and r.review_required is True,
      "fresh disagreeing collectors yield unknown with review_required")
check(set(r.derived_from_observation_ids) == {a.observation_id, b.observation_id}
      and "contradicting-sources" in r.reason,
      "every contradicting observation is cited, and newest does not win")
c = obs("latency", "800", 5, collector="configuration-render")
r = as_record(derive(envelope(LATENCY), [a, c]))
check(r.state == "healthy", "agreeing collectors do not contradict")

print("--- Q-H13-1: a windowed failure count under one observation per result ---")
fenv = envelope(FAILURES)
r = as_record(derive(fenv, [obs("success-count", "1", s, collector="capability-outcome")
                            for s in (300, 200, 100)]))
check(r.state == "unknown" and "below-minimum-samples" in r.reason,
      "a window holding no failure observation is unknown, never healthy")
check(r.derived_from_observation_ids == (),
      "and it cites nothing, because no failure observation exists to cite")
r = as_record(derive(fenv, []))
check(r.state == "unknown",
      "a collector that never ran is also unknown: absence of failures is not health")
r = as_record(derive(fenv, [obs("failure-count", "1", 100, collector="capability-outcome")]))
check(r.state == "healthy",
      "one failure under a gt-3 condition is a count of 1, not satisfied: healthy (see Q-H10-4)")
many = [obs("failure-count", "1", s, collector="capability-outcome")
        for s in (500, 400, 300, 200, 100)]
r = as_record(derive(fenv, many))
check(r.state == "unknown"
      and dr(r, "failure-count")["standing"] == "violation-not-established",
      "five failures satisfy gt-3, but per-observation hysteresis cannot establish it (Q-H10-4)")

print("--- determinism ---")
inputs = run + recovered + [obs("availability", "1", 10)]
first = derive(envelope(LATENCY, AVAILABILITY), inputs, prior=degraded).payload
shuffled = list(inputs)
random.Random(7).shuffle(shuffled)
check(derive(envelope(LATENCY, AVAILABILITY), shuffled, prior=degraded).payload == first,
      "the same inputs in any order derive the same payload")
check(canonical_json.serialise(first) ==
      canonical_json.serialise(derive(envelope(LATENCY, AVAILABILITY), inputs,
                                      prior=degraded).payload),
      "repeated derivation is byte-identical")

print("--- refused inputs ---")
refused_with(E.CROSS_SUBJECT_CITATION, "another subject's observation is refused",
             env=envelope(LATENCY), observations=[obs("latency", "900", 10,
                                                      subject="CINST-000008")])
refused_with(E.CROSS_SUBJECT_CITATION, "another subject's envelope is refused",
             env=envelope(LATENCY, subject="CINST-000008"), observations=[])
refused_with(E.CROSS_SUBJECT_CITATION, "another subject's prior state is refused",
             env=envelope(LATENCY), observations=[],
             prior=H.parse(STATE, dict(healthy.to_dict(), subject_id="CINST-000008")))
refused_with(E.TIMESTAMP_NOT_OFFSET_AWARE, "a naive evaluation instant is refused",
             env=None, observations=[], evaluated_at="2026-12-21T12:00:00")
refused_with(E.FIELD_TYPE_INVALID, "an unparsed observation is refused",
             env=None, observations=[{"observation_id": "CHOBS-000001"}])
refused_with(E.FIELD_TYPE_INVALID, "an envelope of the wrong kind is refused",
             env=healthy, observations=[])

print("--- the store operation ---")
_n = [0]


def fresh(name):
    _n[0] += 1
    path = SCRATCH / f"{name}-{_n[0]:03d}"
    path.mkdir(mode=0o700)
    return path


def publish_envelope(store, approvals, entries, request_id="REQ-0001"):
    body = {
        "approval_statement_version": 1,
        "approval_domain": "capability-health-envelope", "operation": "initial",
        "request_id": request_id, "actor": "operator",
        "approving_authority": "operator-review",
        "approved_at": "2026-12-01T08:00:00+00:00",
        "canonicalisation": "kyri-strict-canonical-json/v1",
        "digest_algorithm": "sha256",
        "envelope": {"envelope_version": 1, "subject_type": "capability-instance",
                     "subject_id": SUBJECT,
                     "dimensions": {e["dimension"]: copy.deepcopy(e) for e in entries},
                     "evaluation": "worst-dimension-wins",
                     "provenance": {"class": "declared"}}}
    path = approvals / f"{request_id}.json"
    path.write_bytes(canonical_json.serialise(body))
    path.chmod(0o444)
    result = I.ingest_envelope(store, request_id=request_id, approval_root=approvals,
                               trusted_uid=UID, allow_own_uid_fixture=True)
    assert result.status == "accepted", result
    return result


def observe(store, dimension, value, seconds_before, collector="git-repository"):
    payload = obs(dimension, value, seconds_before, collector=collector).to_dict()
    del payload["observation_id"]
    result = O.ingest_observation(store, payload,
                                  registered_collectors=frozenset({collector}))
    assert result.accepted, result
    return result.observation_id


def evaluate(store, approvals, evaluated_at=EVAL, subject=SUBJECT, **kwargs):
    kwargs.setdefault("allow_own_uid_fixture", True)
    return D.evaluate_subject(store, subject_type="capability-instance",
                              subject_id=subject, evaluated_at=evaluated_at,
                              approval_root=approvals, trusted_uid=UID, **kwargs)


def tree(store):
    return {str(p.relative_to(store.root)): p.read_bytes()
            for p in sorted(store.root.rglob("*")) if p.is_file()}


def states(store):
    return [H.parse(STATE, payload) for _, payload in store.scan_records(STATE)]


store, approvals = HealthStore(fresh("store")), fresh("approvals")
check(states(store) == [], "before any evaluation there is no state record")
result = evaluate(store, approvals)
check(result.status == "accepted" and result.state == "unmonitored"
      and result.state_id == "CHSTATE-000001",
      "an evaluation that found nothing writes an unmonitored record")
check(states(store)[0].derived_from_observation_ids == (),
      "ran-and-found-nothing is a stored record citing nothing; never-ran is no record")

publish_envelope(store, approvals, [LATENCY])
result = evaluate(store, approvals, evaluated_at=at(-10))
check(result.status == "accepted" and result.state == "unknown"
      and result.transition == ("unmonitored", "unknown"),
      "with an envelope and no evidence the next run is unknown")
first_obs = observe(store, "latency", "900", -15)
result = evaluate(store, approvals, evaluated_at=at(-20))
check(result.status == "accepted" and result.state == "healthy",
      "an ingested clear observation derives healthy through the store")
healthy_record = H.parse(STATE, store.read_record(STATE, result.state_id))
check(healthy_record.derived_from_observation_ids == (first_obs,)
      and healthy_record.supersedes == "CHSTATE-000002",
      "the stored state cites the stored observation and supersedes its predecessor")
before = tree(store)
again = evaluate(store, approvals, evaluated_at=at(-20))
check(again.status == "replayed" and again.state_id == result.state_id
      and tree(store) == before,
      "re-evaluating the same instant with the same evidence replays and writes nothing")
for label, instant in (("an earlier instant", at(-5)),):
    refused = evaluate(store, approvals, evaluated_at=instant)
    check(refused.status == "refused" and refused.reason == "evaluation-not-after-prior"
          and tree(store) == before,
          f"{label} is refused and changes nothing")
observe(store, "latency", "950", -18)
refused = evaluate(store, approvals, evaluated_at=at(-20))
check(refused.reason == "evaluation-not-after-prior",
      "a different result at an already-recorded instant is refused, not overwritten")
later = evaluate(store, approvals, evaluated_at=at(-600))
check(later.status == "accepted" and later.state == "unknown"
      and later.transition == ("healthy", "unknown"),
      "evidence loss after healthy writes unknown")
check(len(states(store)) == 4, "the history is preserved: every evaluation is its own record")

for label, kwargs, reason in (
        ("a naive instant", {"evaluated_at": "2026-12-21T12:00:00"}, "parameters-invalid"),
        ("a package subject", {"subject": SUBJECT}, None)):
    if reason:
        before = tree(store)
        refused = evaluate(store, approvals, **kwargs)
        check(refused.reason == reason and tree(store) == before,
              f"{label} is refused and changes nothing")
check(D.evaluate_subject(object(), subject_type="capability-instance",
                         subject_id=SUBJECT, evaluated_at=EVAL,
                         approval_root=approvals, trusted_uid=UID).reason
      == "parameters-invalid", "a non-store is refused")
check(D.evaluate_subject(store, subject_type="capability-package",
                         subject_id=SUBJECT, evaluated_at=at(-900),
                         approval_root=approvals, trusted_uid=UID,
                         allow_own_uid_fixture=True).reason == "parameters-invalid",
      "a package subject is refused")
# Without the fixture opt-in, approvals the evaluator could write are refused.
check(evaluate(store, approvals, evaluated_at=at(-900),
               allow_own_uid_fixture=False).reason == "envelopes-unverifiable",
      "approvals owned by the evaluator's own UID are refused without the opt-in")

# A frozen subject: its approval statement is gone.
store2, approvals2 = HealthStore(fresh("store")), fresh("approvals")
publish_envelope(store2, approvals2, [LATENCY])
(approvals2 / "REQ-0001.json").unlink()
before = tree(store2)
refused = evaluate(store2, approvals2)
check(refused.reason == "subject-frozen" and tree(store2) == before,
      "a subject whose envelope no longer verifies is not evaluated")

# An unattributable state record freezes evaluation.
store3, approvals3 = HealthStore(fresh("store")), fresh("approvals")
evaluate(store3, approvals3)
path = store3.path_for(STATE, "CHSTATE-000001")
path.chmod(0o600)
path.write_text("not: [a, state\n")
before = tree(store3)
refused = evaluate(store3, approvals3, evaluated_at=at(-10))
check(refused.reason == "state-history-unreadable" and tree(store3) == before,
      "an unreadable state record refuses evaluation rather than guessing the history")

# Byte-identical across stores.
pair = []
for _ in range(2):
    s, a = HealthStore(fresh("store")), fresh("approvals")
    publish_envelope(s, a, [LATENCY])
    observe(s, "latency", "900", 10)
    evaluate(s, a)
    pair.append(s.path_for(STATE, "CHSTATE-000001").read_bytes())
check(pair[0] == pair[1], "the same evaluation writes byte-identical records in two stores")

print("--- not installed in this increment ---")
installer = (root / "provisioning/health/install-health-runtime.sh").read_text()
check("derivation" not in installer, "the installer does not install derivation.py")
for installed in ("__init__", "operator", "ingest", "store", "records"):
    text = (root / f"tools/health/{installed}.py").read_text()
    check("derivation" not in text.replace("no state derivation", ""),
          f"tools/health/{installed}.py does not import derivation")

print("--- the module's surface ---")
import inspect
source = inspect.getsource(D)
for banned in ("datetime.now", "time.time", "utcnow", "subprocess", "socket",
               "tools.fabric", "tools.capability", "tools.trust", "tools.collectors",
               "capability-degradation-event", "capability-health-recommendation",
               'state = "withheld"'):
    check(banned not in source, f"derivation contains no {banned!r}")

print()
if failures:
    print(f"Health derivation validation FAILED with {failures} error(s).", file=sys.stderr)
    raise SystemExit(1)
print("All health derivation assertions passed.")
PY

if [[ -e "${PRODUCTION_HEALTH_ROOT}" ]]; then production_after="present"; else production_after="absent"; fi
if [[ "${production_before}" == "${production_after}" ]]; then
  echo "PASS: the production Health root is unchanged (${production_after})"
else
  echo "FAIL: the production Health root changed" >&2
  exit 1
fi
