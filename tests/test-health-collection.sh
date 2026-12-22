#!/usr/bin/env bash
set -Eeuo pipefail

# Behavioural validation for ENG-0006-H13: the execution-outcome collector
# (E1), fixture-only.
#
# Stage 1, `tools.health_collection.capability_outcomes`, reads CRES and CINV
# from a Capability store as its owner and writes facts. Stage 2,
# `tools.health.outcomes`, decides attribution and ingests through H9. The
# rulings under test:
#
#   Q-H8-1   source_fingerprint is sha256 over the complete CRES under
#            kyri-strict-canonical-json/v1, with nothing coerced
#   Q-H13-1  one observation per qualifying CRES, valued "1"; refused,
#            cancelled and non-instance failures never count; re-collection
#            is idempotent; no failure observation is not health
#   observed_at is the CRES `ended_at`, never `recorded_at` or now
#   boundary stage 1 imports only tools.capability.{store,records} and
#            tools.common; stage 2 decides identity itself
#
# Expected values are written here from ADR-0013 and the rulings, or read from
# the OTHER plane's own module as an oracle, never from the module under test.
# FIXTURES ONLY: every store is a temporary directory owned by this user.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

PRODUCTION_HEALTH_ROOT="/var/lib/kyri/health"   # prod-path-reference
if [[ -e "${PRODUCTION_HEALTH_ROOT}" ]]; then
  production_before="present"
else
  production_before="absent"
fi

python3 - "${ROOT}" <<'PY'
import ast
import atexit
import copy
import hashlib
import io
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
from datetime import datetime, timezone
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


from tools.capability import records as CR  # noqa: E402
from tools.capability.store import CapabilityStore  # noqa: E402
from tools.common import canonical_json  # noqa: E402
from tools.health import derivation as D  # noqa: E402
from tools.health import outcomes as OC  # noqa: E402
from tools.health import records as H  # noqa: E402
from tools.health.store import HealthStore  # noqa: E402
from tools.health_collection import capability_outcomes as S1  # noqa: E402

UID, GID = os.geteuid(), os.getegid()
SCRATCH = Path(tempfile.mkdtemp(prefix="h13-collection-"))
atexit.register(shutil.rmtree, SCRATCH, True)
OBS = "capability-health-observation"
_n = [0]


def fresh(name):
    _n[0] += 1
    path = SCRATCH / f"{name}-{_n[0]:03d}"
    path.mkdir(mode=0o700)
    return path


def capability_store():
    return CapabilityStore(fresh("capability"), expected_uid=UID, expected_gid=GID)


# --- hand-written records in the released shapes ---------------------------
def cinv(number, instance="CINST-000007"):
    record = {field: None for field in CR.INVOCATION_FIELDS}
    record.update({
        "invocation_record_id": f"CINV-{number:06d}", "invocation_id": f"inv-{number}",
        "request_id": f"req-{number}", "selection_id": "CSEL-000001",
        "instance_id": instance, "capability_package_id": "CPKG-0001",
        "contract_id": "CCON-0001", "capability_id": "CAP-0001",
        "operation": "summarise", "actor": "operator",
        "payload_digest": "sha256:" + "1" * 64, "binding_digest": "sha256:" + "2" * 64,
        "effect_class": "read-only", "requested_at": "2026-12-21T09:00:00+00:00",
        "kind": CR.INVOCATION_KIND, "schema_version": CR.INVOCATION_SCHEMA_VERSION,
        "evidence": {"actor": "operator", "outcome": "prepared"}})
    return record


def cres(number, outcome_class, *, invocation=None, reason=None,
         ended_at="2026-12-21T10:00:00.123456789Z",
         recorded_at="2026-12-21T10:00:05+00:00"):
    return {
        "capability_result_id": f"CRES-{number:06d}",
        "invocation_record_id": invocation or f"CINV-{number:06d}",
        "attempt_number": 1, "outcome_class": outcome_class, "reason": reason,
        "result_digest": "sha256:" + "3" * 64 if reason is None else None,
        "result_artifact_reference": None,
        "started_at": "2026-12-21T09:59:00Z", "ended_at": ended_at,
        "recorded_at": recorded_at, "kind": CR.RESULT_KIND,
        "schema_version": CR.RESULT_SCHEMA_VERSION,
        "evidence": {"actor": "operator", "outcome": outcome_class}}


def put(store, kind, record):
    field = "invocation_record_id" if kind == CR.INVOCATION_KIND else "capability_result_id"
    store.write_atomic(store.path_for(kind, record[field]), record)


def populate(store, results, *, instance="CINST-000007"):
    for result in results:
        number = int(result["capability_result_id"].split("-")[1])
        if not store.path_for(CR.INVOCATION_KIND, result["invocation_record_id"]).exists():
            put(store, CR.INVOCATION_KIND,
                cinv(int(result["invocation_record_id"].split("-")[1]), instance))
        put(store, CR.RESULT_KIND, result)


def expected_fingerprint(store, identifier):
    # Independently: the record as the store reads it, canonical bytes, sha256.
    record = store.read_record(CR.RESULT_KIND, identifier)
    return "sha256:" + hashlib.sha256(canonical_json.serialise(record)).hexdigest()


def stage1(store):
    return list(S1.read_outcomes(CapabilityStore.open_for_read(
        store.root, expected_uid=UID, expected_gid=GID)))


def lines_of(facts):
    return [canonical_json.serialise(f).decode("utf-8") for f in facts]


def tree(path):
    return {str(p.relative_to(path)): (p.read_bytes(), p.stat().st_mtime_ns)
            for p in sorted(Path(path).rglob("*")) if p.is_file()}


def health_store():
    return HealthStore(fresh("health"))


def observations(store):
    return [H.parse(OBS, payload) for _, payload in store.scan_records(OBS)]


print("--- agreement with the other planes' own declarations ---")
from tools.capability.execution.contract_outcome import UNREACHABLE_OUTCOME_CLASSES  # noqa: E402
check(set(OC.ATTRIBUTION) | set(UNREACHABLE_OUTCOME_CLASSES) == set(CR.OUTCOME_CLASSES)
      and not set(OC.ATTRIBUTION) & set(UNREACHABLE_OUTCOME_CLASSES),
      "attribution covers every released outcome class the runtime can emit, and no other")
from tools.fabric.identifiers import CAPABILITY_INSTANCE_ID  # noqa: E402
for sample in ("CINST-000007", "CINST-999999", "CINST-0007", "CINST-000007\n",
               "cinst-000007", "CINST-0000070", "CHENV-0001"):
    check(bool(CAPABILITY_INSTANCE_ID.match(sample) and not sample.endswith("\n"))
          == bool(S1.INSTANCE_ID.fullmatch(sample))
          == bool(OC.INSTANCE_ID.fullmatch(sample)),
          f"both stages read the instance identity as the Fabric does: {sample!r}")
check(tuple(OC.FACT_FIELDS) == ("kind", *S1.FACT_FIELDS),
      "stage 2 expects exactly the fields stage 1 writes")
check(OC.STAGE1_REFUSALS == S1.STAGE1_REFUSALS,
      "stage 2 knows exactly stage 1's refusal codes")
from tools.collectors.models import COLLECTOR_ID as REGISTRY_GRAMMAR  # noqa: E402
from tools.collectors.registry import build_default_registry  # noqa: E402
check(OC.COLLECTOR_ID == "capability-outcome"
      and REGISTRY_GRAMMAR.match(OC.COLLECTOR_ID) is not None,
      "the collector identity is capability-outcome, in the registry's grammar")
check(OC.PRODUCTION_COLLECTORS == frozenset({"capability-outcome"}),
      "the compiled collector set is exactly capability-outcome")
registered = set(build_default_registry().ids())
check(OC.COLLECTOR_ID not in registered,
      "capability-outcome is NOT yet in tools.collectors' default registry "
      "(an open Observation-plane registration, reported for review)")

import yaml  # noqa: E402
CHOBS = yaml.safe_load((root / "platform-model/schemas/"
                        "capability-health-observation.schema.yaml").read_text())
check(CHOBS["execution_outcome_collector"] == "capability-outcome"
      and CHOBS["execution_outcome_emission"] == "one-observation-per-qualifying-result"
      and CHOBS["execution_outcome_measured_value"] == "1"
      and CHOBS["execution_outcome_observed_at"] == "ended_at"
      and CHOBS["execution_outcome_timestamp_substitution"] == "forbidden"
      and CHOBS["execution_outcome_recollection"] == "idempotent",
      "the CHOBS schema declares the Q-H13-1 emission and the ended_at rule")
check(OC.COLLECTOR_ID == CHOBS["execution_outcome_collector"],
      "the compiled collector identity is the schema's")

print("--- ADR-0013's attribution table is the oracle ---")
adr = (root / "docs/decisions/ADR-0013-capability-health-plane.md").read_text()
table = dict(re.findall(r"^\| `([a-z-]+)` \| (success|failure|neither) \| ", adr, re.M))
check(set(table) == set(CR.OUTCOME_CLASSES), "the ADR table covers every outcome class")
for outcome_class, counts in table.items():
    dimension, _ = OC.ATTRIBUTION.get(outcome_class, (None, None))
    if counts == "success":
        check(dimension == "success-count", f"{outcome_class} counts as a success")
    elif counts == "neither":
        check(dimension is None, f"{outcome_class} counts as neither")
    else:
        attribution = re.search(rf"^\| `{outcome_class}` \| failure \| ([a-z-]+) \|",
                                adr, re.M).group(1)
        expected = "failure-count" if attribution == "capability-instance" else None
        check(dimension == expected,
              f"{outcome_class} ({attribution}) reaches failure-count: {expected is not None}")

print("--- stage 1: facts, fingerprints, refusals ---")
cap = capability_store()
populate(cap, [cres(1, "completed"), cres(2, "provider-error"), cres(3, "refused",
              reason="refused"), cres(4, "timeout", reason="timeout")])
before = tree(cap.root)
facts = stage1(cap)
check(tree(cap.root) == before, "stage 1 changes nothing in the Capability store")
check([f["capability_result_id"] for f in facts] == ["CRES-000001", "CRES-000002",
                                                    "CRES-000003", "CRES-000004"],
      "one line per CRES, in identifier order")
first = facts[0]
check(first == {"kind": "outcome", "capability_result_id": "CRES-000001",
                "invocation_record_id": "CINV-000001", "instance_id": "CINST-000007",
                "outcome_class": "completed", "reason": None,
                "ended_at": "2026-12-21T10:00:00.123456789Z",
                "source_fingerprint": expected_fingerprint(cap, "CRES-000001")},
      "a fact copies the CRES and CINV values and fingerprints the whole CRES")
check(len({f["source_fingerprint"] for f in facts}) == 4
      and all(H.SOURCE_FINGERPRINT.fullmatch(f["source_fingerprint"]) for f in facts),
      "distinct results have distinct fingerprints in the declared form")
check(stage1(cap) == facts, "stage 1 is deterministic")

# A real runtime CRES: `_result_body` writes `recorded_at` as a datetime, which
# YAML stores as a timestamp and reads back as a datetime. Canonical JSON cannot
# represent it, and it is refused rather than stringified (the conflict
# returned for review).
from tools.capability.evidence import _result_body  # noqa: E402
cap2 = capability_store()
put(cap2, CR.INVOCATION_KIND, cinv(1))
put(cap2, CR.RESULT_KIND, _result_body(
    "CRES-000001", invocation_record_id="CINV-000001", reason=None,
    recorded_at=datetime(2026, 12, 21, 10, 0, 5, tzinfo=timezone.utc), actor="operator",
    outcome_class="completed", result_digest="sha256:" + "3" * 64,
    started_at="2026-12-21T09:59:00Z", ended_at="2026-12-21T10:00:00Z",
    outcome="completed"))
check(isinstance(cap2.read_record(CR.RESULT_KIND, "CRES-000001")["recorded_at"], datetime),
      "the runtime's own writer stores recorded_at as a YAML timestamp")
check(stage1(cap2) == [{"kind": "refusal", "capability_result_id": "CRES-000001",
                        "code": "source-not-canonical"}],
      "a CRES holding a value canonical JSON cannot represent is refused, not coerced")

cap3 = capability_store()
populate(cap3, [cres(1, "completed")])
put(cap3, CR.RESULT_KIND, cres(2, "completed", invocation="CINV-000009"))
bad = cres(3, "completed")
del bad["evidence"]
put(cap3, CR.RESULT_KIND, bad)
put(cap3, CR.INVOCATION_KIND, dict(cinv(4), instance_id="not-an-instance"))
put(cap3, CR.RESULT_KIND, cres(4, "completed"))
put(cap3, CR.RESULT_KIND, dict(cres(5, "completed"), schema_version=1))
(cap3.root / "capability-results" / "CRES-000006.yaml").write_text("{unterminated")
codes = {f["capability_result_id"]: f.get("code") for f in stage1(cap3)}
check(codes == {"CRES-000001": None, "CRES-000002": "invocation-unreadable",
                "CRES-000003": "result-malformed", "CRES-000004": "invocation-malformed",
                "CRES-000005": "result-malformed", "CRES-000006": "result-unreadable"},
      "each unreadable or malformed record is a named refusal, and the rest still read")

# Stage 1's entry point: identity and store refusals.
out = io.StringIO()
check(S1.main(["--store-root", str(cap.root), "--expected-uid", str(UID),
               "--expected-gid", str(GID)], out=out) == 0
      and out.getvalue().splitlines() == lines_of(facts),
      "stage 1's entry point writes one canonical JSON line per fact")
check(S1.main(["--store-root", str(cap.root), "--expected-uid", str(UID + 1),
               "--expected-gid", str(GID)], out=io.StringIO()) == 2,
      "stage 1 refuses to run as any identity but the store owner's")
# The process identity is checked as well as the store's owner: run as some
# other identity against a store whose owner matches, it still refuses.
_real_geteuid = S1.os.geteuid
S1.os.geteuid = lambda: UID + 1
try:
    check(S1.main(["--store-root", str(cap.root), "--expected-uid", str(UID),
                   "--expected-gid", str(GID)], out=io.StringIO()) == 2,
          "stage 1 refuses when the process is not the identity it was told to be")
finally:
    S1.os.geteuid = _real_geteuid
check(S1.main(["--store-root", str(SCRATCH / "absent"), "--expected-uid", str(UID),
               "--expected-gid", str(GID)], out=io.StringIO()) == 2,
      "stage 1 refuses an absent store and creates nothing")
check(not (SCRATCH / "absent").exists(), "the absent store was not created")
check(S1.main(["--store-root", str(cap.root)], out=io.StringIO()) == 2,
      "stage 1 refuses an incomplete command line")

print("--- stage 2: attribution (Q-H13-1, ADR-0013) ---")
cap = capability_store()
results = [cres(1, "completed"), cres(2, "provider-error"),
           cres(3, "refused", reason="refused", ended_at=None),
           cres(4, "cancelled", reason="cancelled"), cres(5, "adapter-error", reason="adapter-error"),
           cres(6, "serialisation-failure", reason="serialisation-failure"),
           cres(7, "timeout", reason="timeout"), cres(8, "interrupted", reason="interrupted"),
           cres(9, "completed", reason="result-missing")]
populate(cap, results)
health = health_store()
report = OC.collect_outcomes(health, lines_of(stage1(cap)))
by_id = {r.capability_result_id: r for r in report.results}
check(by_id["CRES-000001"].status == "accepted" and by_id["CRES-000002"].status == "accepted",
      "a completed result and a provider error each produce one observation")
check(by_id["CRES-000004"].status == "refused"
      and by_id["CRES-000004"].reason == "outcome-class-unmapped"
      and by_id["CRES-000004"].observation_id is None,
      "cancelled, which nothing emits, is refused as unmapped and never counted")
for number, why in ((3, "platform-governed"),
                    (5, "platform-side"), (6, "platform-side"), (7, "ambiguous"),
                    (8, "ambiguous"), (9, "completed-without-admitted-result")):
    result = by_id[f"CRES-{number:06d}"]
    check(result.status == "not-counted" and result.reason == why
          and result.observation_id is None,
          f"{results[number - 1]['outcome_class']} is not counted ({why})")
stored = observations(health)
check(len(stored) == 2, "exactly two observations were written")
success = [o for o in stored if o.dimension == "success-count"]
failure = [o for o in stored if o.dimension == "failure-count"]
check(len(success) == 1 and len(failure) == 1, "one success-count and one failure-count")
s = success[0]
check(s.measured_value == "1" and s.unit == "count" and s.collection_status == "collected"
      and s.subject_type == "capability-instance" and s.subject_id == "CINST-000007",
      "the observation is a count of 1 about the invoked instance")
check(s.collector_id == "capability-outcome", "the collector identity is the compiled one")
check(s.observed_at == "2026-12-21T10:00:00.123456789Z",
      "observed_at is the CRES ended_at, exactly as recorded")
check(s.source_fingerprint == expected_fingerprint(cap, "CRES-000001"),
      "the observation carries the CRES fingerprint")
check(s.to_dict()["provenance"] == {"class": "observed", "collector": "capability-outcome",
                                    "capability_result_id": "CRES-000001",
                                    "invocation_record_id": "CINV-000001"},
      "provenance names the CRES and the CINV")
fact = dict(stage1(cap)[0], outcome_class="exploded")
check(OC.collect_outcomes(health_store(), lines_of([fact])).results[0].reason
      == "outcome-class-unmapped", "an unmapped outcome class is refused, never defaulted")

print("--- observed_at: ended_at, never recorded_at or now ---")
cap = capability_store()
populate(cap, [cres(1, "provider-error", ended_at=None),
               cres(2, "provider-error", ended_at="yesterday"),
               cres(3, "completed", ended_at="2026-12-21T10:00:00"),
               cres(4, "completed", ended_at="2026-12-14T10:00:00+00:00",
                    recorded_at="2026-12-21T10:00:00+00:00")])
health = health_store()
report = OC.collect_outcomes(health, lines_of(stage1(cap)))
reasons = [r.reason for r in report.results]
check(reasons[:3] == ["ended-at-missing", "ended-at-invalid", "ended-at-invalid"],
      "a missing, unparseable or naive ended_at is refused, with no substitute")
stored = observations(health)
check(len(stored) == 1 and stored[0].observed_at == "2026-12-14T10:00:00+00:00",
      "a result persisted a week late is observed at its execution's end")
# Delayed persistence meets freshness: a week-old outcome supports nothing now.
ENVELOPE = H.parse("capability-health-envelope", {
    "envelope_id": "CHENV-0001", "envelope_version": 1,
    "subject_type": "capability-instance", "subject_id": "CINST-000007",
    "dimensions": {"success-count": {
        "dimension": "success-count", "unit": "count",
        "aggregation": {"kind": "windowed_count", "window_seconds": 3600, "min_samples": 1},
        "entry_condition": {"operator": "lt", "value": "1"},
        "exit_condition": {"operator": "ge", "value": "1"},
        "hysteresis": {"kind": "duration", "seconds": 60, "max_gap_seconds": 60,
                       "min_samples": 1},
        "freshness_policy_seconds": 3600}},
    "evaluation": "worst-dimension-wins", "provenance": {"class": "declared"},
    "approval": {"approval_statement_version": 1,
                 "approval_domain": "capability-health-envelope", "operation": "initial",
                 "request_id": "REQ-0001", "actor": "operator",
                 "approving_authority": "operator-review",
                 "approved_at": "2026-12-01T08:00:00+00:00",
                 "canonicalisation": "kyri-strict-canonical-json/v1",
                 "digest_algorithm": "sha256", "approval_digest": "sha256:" + "0" * 64,
                 "approval_source": {"authority": "health-approvals",
                                     "name": "REQ-0001.json"}}})


def state_at(store, instant):
    return D.derive_state(subject_type="capability-instance", subject_id="CINST-000007",
                          envelope=ENVELOPE, observations=observations(store),
                          prior=None, evaluated_at=instant).payload["state"]


check(state_at(health, "2026-12-21T10:00:00+00:00") == "unknown",
      "evaluated when it was recorded, the late outcome is outside the window: unknown")
check(state_at(health, "2026-12-14T10:30:00+00:00") == "healthy",
      "evaluated as of its execution, the same outcome counts")

print("--- idempotency and historical replay ---")
cap = capability_store()
populate(cap, [cres(n, "completed" if n % 2 else "provider-error") for n in range(1, 7)])
health = health_store()
first_report = OC.collect_outcomes(health, lines_of(stage1(cap)))
check(first_report.count("accepted") == 6, "six qualifying results, six observations")
snapshot = tree(health.root)
second = OC.collect_outcomes(health, lines_of(stage1(cap)))
check(second.count("replayed") == 6 and tree(health.root) == snapshot,
      "collecting the same evidence again replays every result and writes nothing")
check([r.observation_id for r in second.results]
      == [r.observation_id for r in first_report.results],
      "a replay names the original observation")
populate(cap, [cres(7, "completed")])
third = OC.collect_outcomes(health, lines_of(stage1(cap)))
check(third.count("replayed") == 6 and third.count("accepted") == 1,
      "a later run adds only the new result")
twin = health_store()
OC.collect_outcomes(twin, lines_of(stage1(cap)))
check(sorted(p.read_bytes() for p in (twin.root / "capability-health-observations").glob("*.yaml"))
      == sorted(p.read_bytes() for p in (health.root / "capability-health-observations").glob("*.yaml")),
      "two stores collecting the same results hold byte-identical observations")

print("--- substitution and malformed input are refused ---")
health = health_store()
cap = capability_store()
populate(cap, [cres(1, "completed")])
good = stage1(cap)[0]
before = tree(health.root)
for label, fact in (
        ("a supplied collector_id", dict(good, collector_id="git-repository")),
        ("a supplied dimension", dict(good, dimension="failure-count")),
        ("a supplied measured value", dict(good, measured_value="5")),
        ("a missing field", {k: v for k, v in good.items() if k != "ended_at"}),
        ("a malformed result id", dict(good, capability_result_id="CRES-1")),
        ("a malformed invocation id", dict(good, invocation_record_id="CINV-x")),
        ("a non-instance subject", dict(good, instance_id="CINST-000007\n")),
        ("a short fingerprint", dict(good, source_fingerprint="sha256:abc")),
        ("a numeric reason", dict(good, reason=0)),
        ("an unknown kind", dict(good, kind="verdict")),
        ("a forged stage-1 refusal", {"kind": "refusal", "capability_result_id": "CRES-000001",
                                      "code": "anything"})):
    result = OC.collect_outcomes(health, lines_of([fact])).results[0]
    check(result.status == "refused" and result.reason == "fact-malformed",
          f"{label} is refused")
for label, raw in (("a float", '{"kind": "outcome", "x": 1.5}'),
                   ("NaN", '{"kind": NaN}'), ("a repeated key", '{"kind": "a", "kind": "b"}'),
                   ("a list", '["outcome"]'), ("not JSON", "outcome"),
                   ("an oversized line", '{"kind": "' + "x" * 5000 + '"}'),
                   ("invalid UTF-8", b'{"kind": "\xff"}')):
    check(OC.collect_outcomes(health, [raw]).results[0].reason == "line-malformed",
          f"{label} is refused as a malformed line")
check(tree(health.root) == before, "no refused line wrote anything")
twice = OC.collect_outcomes(health, lines_of([good, good])).results
check(twice[0].status == "accepted" and twice[1].reason == "result-repeated",
      "the same result twice in one stream is counted once")
altered = dict(good, source_fingerprint="sha256:" + "e" * 64)
check(OC.collect_outcomes(health, lines_of([altered])).results[0].reason
      == "result-conflicts-with-stored",
      "a result whose content changed since it was collected is refused, not counted twice")
relocated = dict(good, ended_at="2026-12-21T11:00:00Z")
check(OC.collect_outcomes(health, lines_of([relocated])).results[0].reason
      == "result-conflicts-with-stored", "a result cannot be re-collected at another time")
refusal = {"kind": "refusal", "capability_result_id": "CRES-000002",
           "code": "source-not-canonical"}
result = OC.collect_outcomes(health, lines_of([refusal])).results[0]
check(result.status == "refused" and result.reason == "source-refused"
      and result.record_code == "source-not-canonical",
      "a stage-1 refusal is reported, never silently dropped")

print("--- Q-H13-1: no failure observation is not health ---")
FAIL_ENV = H.parse("capability-health-envelope", dict(
    ENVELOPE.to_dict(), dimensions={"failure-count": {
        "dimension": "failure-count", "unit": "count",
        "aggregation": {"kind": "windowed_count", "window_seconds": 3600, "min_samples": 1},
        "entry_condition": {"operator": "gt", "value": "3"},
        "exit_condition": {"operator": "le", "value": "1"},
        "hysteresis": {"kind": "duration", "seconds": 60, "max_gap_seconds": 60,
                       "min_samples": 1},
        "freshness_policy_seconds": 3600}}))
ran = health_store()
cap = capability_store()
populate(cap, [cres(n, "completed", ended_at=f"2026-12-21T10:0{n}:00Z") for n in range(1, 4)])
OC.collect_outcomes(ran, lines_of(stage1(cap)))
never = health_store()
for store, label in ((ran, "a collector that ran and saw only successes"),
                     (never, "a collector that never ran")):
    payload = D.derive_state(subject_type="capability-instance", subject_id="CINST-000007",
                             envelope=FAIL_ENV, observations=observations(store),
                             prior=None, evaluated_at="2026-12-21T10:30:00+00:00").payload
    check(payload["state"] == "unknown"
          and payload["dimension_results"]["failure-count"]["reason"] == "below-minimum-samples",
          f"{label}: failure-count is unknown, never healthy")
check(len(observations(ran)) == 3 and observations(never) == [],
      "the two are distinguishable: the run left success observations, the absence left none")

print("--- the two stages joined by a pipe, as two processes ---")
cap = capability_store()
populate(cap, [cres(1, "completed"), cres(2, "refused", reason="refused")])
health = health_store()
stage1_cmd = [sys.executable, "-c",
              "import sys; sys.path.insert(0, sys.argv[1]);"
              "from tools.health_collection.capability_outcomes import main;"
              "raise SystemExit(main(sys.argv[2:]))",
              str(root), "--store-root", str(cap.root), "--expected-uid", str(UID),
              "--expected-gid", str(GID)]
stage2_cmd = [sys.executable, "-c",
              "import json, sys; sys.path.insert(0, sys.argv[1]);"
              "from tools.health.outcomes import collect_command;"
              "status, report = collect_command(sys.stdin.buffer, store_root=sys.argv[2]);"
              "print(json.dumps(report)); raise SystemExit(status)",
              str(root), str(health.root)]
producer = subprocess.Popen(stage1_cmd, stdout=subprocess.PIPE, cwd=SCRATCH)
consumer = subprocess.run(stage2_cmd, stdin=producer.stdout, capture_output=True, cwd=SCRATCH)
producer.stdout.close()
check(producer.wait() == 0 and consumer.returncode == 0,
      "stage 1 piped into stage 2 exits cleanly")
report = json.loads(consumer.stdout)
check([r["status"] for r in report["results"]] == ["accepted", "not-counted"],
      "the piped run ingests the completed result and counts the refusal as neither")
check(len(observations(health)) == 1, "exactly one observation reached the Health store")
check(OC.collect_command([], store_root=SCRATCH / "absent-health")[0] == 2,
      "stage 2 refuses a store root that is not its own private directory")

print("--- not installed in this increment ---")
installer = (root / "provisioning/health/install-health-runtime.sh").read_text()
check("outcomes.py" not in installer and "health_collection" not in installer,
      "the installer installs neither stage")

print("--- the boundary package's imports and surface ---")
package = root / "tools/health_collection"
check(sorted(p.name for p in package.glob("*.py")) == ["__init__.py", "capability_outcomes.py"],
      "tools/health_collection holds exactly the reviewed modules")
APPROVED = {"tools.capability.records", "tools.capability.store",
            "tools.common.canonical_json"}
STDLIB = {"__future__", "hashlib", "os", "re", "stat", "sys", "typing"}
for path in sorted(package.glob("*.py")):
    imported = set()
    for node in ast.walk(ast.parse(path.read_text())):
        if isinstance(node, ast.Import):
            imported.update(alias.name for alias in node.names)
        elif isinstance(node, ast.ImportFrom):
            check(node.level == 0, f"{path.name} uses no relative import")
            imported.add(node.module)
        elif isinstance(node, ast.Name) and node.id in ("__import__", "eval", "exec",
                                                        "import_module", "compile"):
            check(False, f"{path.name} uses no dynamic import ({node.id})")
    check(imported <= APPROVED | STDLIB,
          f"{path.name} imports only the approved modules and the standard library")
    check(not any(name.startswith(("tools.health", "tools.fabric", "tools.trust",
                                   "tools.collectors", "tools.observation"))
                  for name in imported),
          f"{path.name} imports no Health, Fabric, Trust or collector module")
closure = subprocess.run(
    [sys.executable, "-c",
     "import sys; sys.path.insert(0, sys.argv[1]);"
     "import tools.health_collection.capability_outcomes;"
     "print(' '.join(sorted(m for m in sys.modules if m.startswith('tools'))))",
     str(root)], capture_output=True, text=True, check=True).stdout.split()
check(closure == ["tools", "tools.capability", "tools.capability.errors",
                  "tools.capability.identifiers", "tools.capability.records",
                  "tools.capability.store", "tools.common", "tools.common.canonical_json",
                  "tools.common.containment", "tools.common.immutable_store",
                  "tools.health_collection", "tools.health_collection.capability_outcomes"],
      "stage 1's full transitive closure is the reviewed list")
source = (package / "capability_outcomes.py").read_text()
for banned in ("write_atomic", "allocate_id", "invocation_critical_section",
               "os.write", "unlink", "chmod", "chown", "mkdir", "rename",
               '"w"', "'w'", "subprocess", "socket", "datetime.now"):
    check(banned not in source, f"stage 1 contains no {banned!r}")
import tokenize  # noqa: E402
outcomes_code = " ".join(
    token.string for token in tokenize.generate_tokens(
        io.StringIO((root / "tools/health/outcomes.py").read_text()).readline)
    if token.type not in (tokenize.COMMENT, tokenize.STRING)).replace(" . ", ".")
for banned in ("tools.capability", "tools.fabric", "tools.trust", "tools.collectors",
               "health_collection", "datetime.now", "recorded_at", "time.time"):
    check(banned not in outcomes_code, f"stage 2's code names no {banned!r}")

print()
if failures:
    print(f"Health collection validation FAILED with {failures} error(s).", file=sys.stderr)
    raise SystemExit(1)
print("All health collection assertions passed.")
PY

if [[ -e "${PRODUCTION_HEALTH_ROOT}" ]]; then production_after="present"; else production_after="absent"; fi
if [[ "${production_before}" == "${production_after}" ]]; then
  echo "PASS: the production Health root is unchanged (${production_after})"
else
  echo "FAIL: the production Health root changed" >&2
  exit 1
fi
