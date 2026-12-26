#!/usr/bin/env bash
set -Eeuo pipefail

# Behavioural validation for ENG-0006-H8 and H9: collector identity (C3) and
# observation ingestion (C4).
#
# `tools.health.observations.ingest_observation` admits ONE observation from a
# collector in a closed set the caller supplies, or refuses. Every refusal
# before allocation (O1-O6) must leave the store byte-for-byte unchanged and
# consume no identifier; that is asserted for every refusal below, not sampled.
#
# The representation of `measured_value` (Q-H3-3) is the record model's rule;
# this suite asserts only that ingestion refuses a violation of it at O3, and
# tests/test-health-records.sh holds the rule itself to the schema.
#
# FIXTURES ONLY. Nothing here contacts a host or writes outside a temporary
# directory, and the production Health root is only ever checked for absence.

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
import copy
import shutil
import subprocess
import sys
import tempfile
from contextlib import contextmanager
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


from tools.health import observations as O  # noqa: E402
from tools.health.store import HealthStore, HealthStoreError  # noqa: E402

OBS = "capability-health-observation"
SCRATCH = Path(tempfile.mkdtemp(prefix="h9-observations-"))
_n = [0]


def fresh_store():
    _n[0] += 1
    path = SCRATCH / f"store-{_n[0]:03d}"
    path.mkdir(mode=0o755)
    return HealthStore(path)


def snapshot(store):
    """Every file under the store, with its bytes. Directories by name."""
    return {str(p.relative_to(store.root)): (p.read_bytes() if p.is_file() else None)
            for p in sorted(store.root.rglob("*"))}


REGISTERED = frozenset({"cres-outcome", "git-repository"})

# Hand-written, independent of the implementation.
OBSERVATION = {
    "subject_type": "capability-instance",
    "subject_id": "CINST-000007",
    "dimension": "failure-count",
    "measured_value": "0",
    "unit": "count",
    "observed_at": "2026-11-30T04:30:00-06:00",
    "collector_id": "cres-outcome",
    "source_fingerprint": "sha256:" + "a" * 64,
    "collection_status": "collected",
    "provenance": {"class": "observed"},
}


def variant(**changes):
    payload = copy.deepcopy(OBSERVATION)
    for key, value in changes.items():
        if value is ...:
            payload.pop(key, None)
        else:
            payload[key] = value
    return payload


# --- acceptance -------------------------------------------------------------
store = fresh_store()
result = O.ingest_observation(store, OBSERVATION, registered_collectors=REGISTERED)
check(result.status == "accepted" and result.accepted, "a registered collector's observation is accepted")
check(result.observation_id == "CHOBS-000001", "the store numbers it, from 1")
stored = store.read_record(OBS, "CHOBS-000001")
check(stored == {**OBSERVATION, "observation_id": "CHOBS-000001"},
      "the stored record is the payload plus its store-assigned identity")
check(store.validate() == [], "the store is structurally clean after ingestion")

second = O.ingest_observation(store, variant(observed_at="2026-11-30T04:31:00-06:00"),
                              registered_collectors=REGISTERED)
check(second.status == "accepted" and second.observation_id == "CHOBS-000002",
      "a different observation gets the next identifier")

# A collection failure is recorded as one, with no value, and accepted.
failed = O.ingest_observation(
    store, variant(collection_status="failed", measured_value=None,
                   collection_error="unreachable"),
    registered_collectors=REGISTERED)
check(failed.status == "accepted", "a failed collection is admitted as evidence of a failure")
check(store.read_record(OBS, failed.observation_id)["measured_value"] is None,
      "and carries no measured value")

# --- replay -----------------------------------------------------------------
before = snapshot(store)
replay = O.ingest_observation(store, copy.deepcopy(OBSERVATION),
                              registered_collectors=REGISTERED)
check(replay.status == "replayed" and replay.accepted, "an identical observation is a replay")
check(replay.observation_id == "CHOBS-000001", "the replay names the original record")
check(snapshot(store) == before, "a replay writes nothing and consumes no identifier")

# Replay is whole-record equality: one differing member is a new observation.
other = O.ingest_observation(store, variant(collector_id="git-repository"),
                             registered_collectors=REGISTERED)
check(other.status == "accepted", "the same reading from another collector is a separate observation")

# A stored file that does not parse is not usable evidence, so it is neither a
# replay match nor a reason to refuse.
corrupt = fresh_store()
(corrupt.root / f"{OBS}s" / "CHOBS-000001.yaml").write_text("not: [a record\n")
(corrupt.root / "sequences" / f"{OBS}.seq").write_text("1\n")
around = O.ingest_observation(corrupt, OBSERVATION, registered_collectors=REGISTERED)
check(around.status == "accepted" and around.observation_id == "CHOBS-000002",
      "an unreadable stored observation neither matches nor blocks ingestion")


# --- refusals before allocation leave the store unchanged ---------------------
def refused(label, payload, reason, *, registered=REGISTERED, target=None,
            record_code=None, stage=None):
    target = target or fresh_store()
    seed = O.ingest_observation(target, variant(observed_at="2026-01-01T00:00:00+00:00"),
                                registered_collectors=REGISTERED)
    expected_next = "CHOBS-000002" if seed.accepted else "CHOBS-000001"
    before = snapshot(target)
    got = O.ingest_observation(target, payload, registered_collectors=registered)
    check(got.status == "refused" and got.reason == reason and not got.accepted,
          f"{label}: refused as {reason}")
    if record_code is not None:
        check(got.record_code == record_code, f"{label}: record code {record_code}")
    if stage is not None:
        check(got.stage == stage, f"{label}: at {stage}")
    check(got.observation_id is None, f"{label}: names no record")
    check(snapshot(target) == before, f"{label}: the store is byte-for-byte unchanged")
    nxt = target.allocate_id(OBS)
    check(nxt == expected_next, f"{label}: no identifier was consumed")


# O1
for label, registered in (("a mutable set", {"cres-outcome"}),
                          ("a list", ["cres-outcome"]),
                          ("a tuple", ("cres-outcome",)),
                          ("None", None),
                          ("a non-string member", frozenset({1})),
                          ("an upper-case member", frozenset({"Cres-outcome"})),
                          ("an underscore member", frozenset({"cres_outcome"})),
                          ("a double-hyphen member", frozenset({"cres--outcome"})),
                          ("an empty member", frozenset({""})),
                          ("a member with a newline", frozenset({"cres-outcome\n"}))):
    refused(f"collector set as {label}", OBSERVATION, "parameters-invalid",
            registered=registered, stage="parameters")
not_a_store = O.ingest_observation(str(SCRATCH), OBSERVATION, registered_collectors=REGISTERED)
check(not_a_store.reason == "parameters-invalid", "a path is not a store")

# O2
for label, payload in (("a list", [OBSERVATION]), ("None", None), ("a string", "{}")):
    refused(f"payload as {label}", payload, "observation-not-a-mapping", stage="O2")
for identifier in ("CHOBS-000009", "CHOBS-000000", None):
    refused(f"a supplied observation_id {identifier!r}",
            variant(observation_id=identifier), "observation-identifier-supplied",
            stage="O2")

# O3: the record model's rules, reached through ingestion.
for label, payload, code in (
        ("a free-text source", variant(source="somewhere"), "forbidden-field"),
        ("a verdict", variant(verdict="fine"), "forbidden-field"),
        ("no fingerprint", variant(source_fingerprint=...), "missing-required-field"),
        ("an empty fingerprint", variant(source_fingerprint="  "), "field-empty"),
        # Q-H8-1: sha256: and exactly 64 lowercase hex characters.
        ("a short fingerprint", variant(source_fingerprint="sha256:abc"),
         "field-type-invalid"),
        ("an uppercase fingerprint", variant(source_fingerprint="sha256:" + "A" * 64),
         "field-type-invalid"),
        ("another algorithm", variant(source_fingerprint="md5:" + "a" * 32),
         "field-type-invalid"),
        ("no collector", variant(collector_id=...), "missing-required-field"),
        ("a non-string collector", variant(collector_id=7), "field-type-invalid"),
        ("a collected reading without a value", variant(measured_value=None),
         "measured-value-inconsistent-with-collection-status"),
        ("a failed collection with a value",
         variant(collection_status="failed"),
         "measured-value-inconsistent-with-collection-status"),
        ("a package subject", variant(subject_type="capability-package"),
         "subject-type-not-permitted"),
        ("a unit mismatch", variant(unit="percent"), "unit-mismatch"),
        ("an undeclared dimension", variant(dimension="mood"), "dimension-not-declared"),
        ("a naive timestamp", variant(observed_at="2026-11-30T04:30:00"),
         "timestamp-not-offset-aware"),
        ("an unknown field", variant(extra="x"), "unknown-field"),
        # Q-H3-3: one canonical decimal spelling, inside the unit's domain.
        ("a native integer value", variant(measured_value=0), "field-type-invalid"),
        ("a boolean value", variant(measured_value=False), "field-type-invalid"),
        ("a NaN value", variant(measured_value="NaN"), "field-type-invalid"),
        ("an Infinity value", variant(measured_value="Infinity"), "field-type-invalid"),
        ("a trailing-zero value", variant(measured_value="0.0"), "decimal-not-canonical"),
        ("an exponent value", variant(measured_value="1e0"), "decimal-not-canonical"),
        ("a negative count", variant(measured_value="-1"), "field-type-invalid"),
        ("a fractional count", variant(measured_value="0.5"), "field-type-invalid"),
        ("a percent above 100",
         variant(dimension="cpu-utilization", unit="percent", measured_value="100.5"),
         "field-type-invalid"),
        ("a boolean of 2",
         variant(dimension="availability", unit="boolean", measured_value="2"),
         "field-type-invalid")):
    refused(label, payload, "observation-invalid", record_code=code, stage="O3")
for label, payload in (
        ("a percent of exactly 100",
         variant(dimension="cpu-utilization", unit="percent", measured_value="100")),
        ("a boolean of 1",
         variant(dimension="availability", unit="boolean", measured_value="1"))):
    check(O.ingest_observation(fresh_store(), payload,
                               registered_collectors=REGISTERED).status == "accepted",
          f"{label} is admitted")

# O4: membership is exact.
for label, collector in (("an unregistered collector", "someone-else"),
                         ("a prefix of a registered one", "cres"),
                         ("an extension of a registered one", "cres-outcome-2"),
                         ("a different case", "CRES-OUTCOME")):
    refused(label, variant(collector_id=collector), "collector-not-registered", stage="O4")
refused("any collector against an empty set", OBSERVATION, "collector-not-registered",
        registered=frozenset(), stage="O4")
# The subject naming itself as its collector is admitted here: the
# independent-evidence invariant is derivation's (H10), not ingestion's.
self_report = O.ingest_observation(
    fresh_store(), variant(collector_id="cinst-000007"),
    registered_collectors=frozenset({"cinst-000007"}))
check(self_report.status == "accepted",
      "a self-report from a registered collector is admitted; H10 discounts it")


# O6, O7, O8, O9 through the store's seams.
class Unstable(HealthStore):
    @classmethod
    def preview_readback(cls, record):
        data = super().preview_readback(record)
        data["subject_id"] = "CINST-999999"
        return data


unstable_root = SCRATCH / "unstable"
unstable_root.mkdir()
refused("a record that does not survive serialisation", OBSERVATION,
        "observation-roundtrip-unstable", target=Unstable(unstable_root), stage="O6")

exhausted = fresh_store()
(exhausted.root / "sequences" / f"{OBS}.seq").write_text("999999\n")
got = O.ingest_observation(exhausted, OBSERVATION, registered_collectors=REGISTERED)
check(got.reason == "allocation-refused" and got.stage == "O7",
      "an exhausted sequence refuses at allocation")
check(not list((exhausted.root / f"{OBS}s").glob("*.yaml")), "and writes no record")


class WriteFails(HealthStore):
    def write_record(self, kind, record):
        raise HealthStoreError("simulated")


write_root = SCRATCH / "write-fails"
write_root.mkdir()
got = O.ingest_observation(WriteFails(write_root), OBSERVATION, registered_collectors=REGISTERED)
check(got.reason == "write-refused" and got.stage == "O8", "a refused write is reported")
check(HealthStore(write_root).allocate_id(OBS) == "CHOBS-000002",
      "a refused write leaves the identifier consumed: a permanent gap")


class ReadsBackWrong(HealthStore):
    def read_record(self, kind, identifier):
        data = super().read_record(kind, identifier)
        data["measured_value"] = "9"
        return data


class ReadBackRaises(HealthStore):
    def read_record(self, kind, identifier):
        raise OSError("simulated")


for name, cls in (("differs", ReadsBackWrong), ("raises", ReadBackRaises)):
    target_root = SCRATCH / f"readback-{name}"
    target_root.mkdir()
    got = O.ingest_observation(cls(target_root), OBSERVATION, registered_collectors=REGISTERED)
    check(got.status == "committed-unverified" and got.observation_id == "CHOBS-000001"
          and not got.accepted,
          f"a readback that {name} is committed-unverified and names the record")


# --- the store-wide section is held across replay, allocation and write --------
class Watched(HealthStore):
    events = []

    @contextmanager
    def request_critical_section(self, request_id):
        Watched.events.append(("enter", request_id))
        with super().request_critical_section(request_id):
            yield
        Watched.events.append(("exit", request_id))

    def scan_records(self, kind):
        Watched.events.append(("scan", kind))
        return super().scan_records(kind)

    def allocate_id(self, kind):
        Watched.events.append(("allocate", kind))
        return super().allocate_id(kind)

    def write_record(self, kind, record):
        Watched.events.append(("write", kind))
        return super().write_record(kind, record)


# TD-1: the lookup goes through the observation index, and falls back to the
# scan when the index cannot serve. Either way it is inside the section.
_real_find_replay = O.find_replay


def _watched_find_replay(store, content):
    Watched.events.append(("lookup", "index"))
    return _real_find_replay(store, content)


O.find_replay = _watched_find_replay
try:
    watched_root = SCRATCH / "watched"
    watched_root.mkdir()
    O.ingest_observation(Watched(watched_root), OBSERVATION,
                         registered_collectors=REGISTERED)
    order = [event for event, _ in Watched.events]
    check(order == ["enter", "lookup", "allocate", "write", "exit"],
          f"replay lookup, allocation and write happen inside one critical section: {order}")

    def _unavailable(store, content):
        Watched.events.append(("lookup", "index"))
        raise O.IndexUnavailable

    O.find_replay = _unavailable
    Watched.events.clear()
    fallback_root = SCRATCH / "watched-fallback"
    fallback_root.mkdir()
    O.ingest_observation(Watched(fallback_root), OBSERVATION,
                         registered_collectors=REGISTERED)
    order = [event for event, _ in Watched.events]
    check(order == ["enter", "lookup", "scan", "allocate", "write", "exit"],
          f"an unavailable index falls back to the scan, inside the section: {order}")
finally:
    O.find_replay = _real_find_replay

# --- determinism ----------------------------------------------------------------
one, two = fresh_store(), fresh_store()
for target in (one, two):
    O.ingest_observation(target, OBSERVATION, registered_collectors=REGISTERED)
check((one.root / f"{OBS}s" / "CHOBS-000001.yaml").read_bytes()
      == (two.root / f"{OBS}s" / "CHOBS-000001.yaml").read_bytes(),
      "the same observation is stored as the same bytes in two stores")

# --- the closed vocabulary is exercised in full ----------------------------------
check(O.OBSERVATION_REFUSALS == {
    "parameters-invalid", "observation-not-a-mapping", "observation-identifier-supplied",
    "observation-invalid", "collector-not-registered", "observation-roundtrip-unstable",
    "allocation-refused", "write-refused", "committed-unverified"},
    "the refusal vocabulary is the nine reasons above, and nothing else")

# --- agreement with the collector registry (H8) ----------------------------------
# Test-side only: Health may not import the registry, so the suite holds the
# restated grammar to the registry's own.
from tools.collectors.models import COLLECTOR_ID  # noqa: E402
from tools.collectors.registry import build_default_registry  # noqa: E402

samples = ("git-repository", "a", "a1-b2", "cres-outcome", "A", "a_b", "a--b", "-a",
           "a-", "", "a b", "a.b", "a-b\n", "é")
check(all(bool(O.COLLECTOR_ID_PATTERN.fullmatch(s)) == bool(COLLECTOR_ID.fullmatch(s))
          for s in samples),
      "the restated collector grammar agrees with the registry's on every sample")
registry_ids = frozenset(build_default_registry().ids())
check(registry_ids and all(O.COLLECTOR_ID_PATTERN.fullmatch(i) for i in registry_ids),
      "every registered collector id is admissible as a collector set member")
from_registry = O.ingest_observation(fresh_store(), variant(collector_id="git-repository"),
                                     registered_collectors=registry_ids)
check(from_registry.status == "accepted",
      "the registry's own id set is a valid closed set")

# --- isolation -------------------------------------------------------------------
probe = subprocess.run(
    [sys.executable, "-c",
     "import sys; sys.path.insert(0, sys.argv[1]); import tools.health.observations; "
     "print(' '.join(sorted(m for m in sys.modules if m.startswith('tools.'))))",
     str(root)], capture_output=True, text=True, check=True)
loaded = probe.stdout.split()
check(not [m for m in loaded if m.split(".")[1] in
           ("trust", "fabric", "capability", "collectors", "observation")],
      f"importing observation ingestion loads no other plane: {loaded}")

# Not installed in this release: nothing on the installed import path names it.
installer = (root / "provisioning/health/install-health-runtime.sh").read_text()
check("observations.py" not in installer, "the reviewed installer does not install it")
for installed in ("__init__", "operator", "ingest", "store", "records"):
    tree = ast.parse((root / f"tools/health/{installed}.py").read_text())
    named = set()
    for node in ast.walk(tree):
        if isinstance(node, ast.ImportFrom):
            named.add(node.module or "")
            named.update(alias.name for alias in node.names)
        elif isinstance(node, ast.Import):
            named.update(alias.name for alias in node.names)
    check(not any(name.split(".")[-1] == "observations" for name in named),
          f"tools/health/{installed}.py does not import it")

shutil.rmtree(SCRATCH, ignore_errors=True)
check(not SCRATCH.exists(), "the scratch fixture tree is removed")
print()
if failures:
    print(f"Health observation validation FAILED with {failures} error(s).",
          file=sys.stderr)
    raise SystemExit(1)
print("All health observation assertions passed.")
PY

if [[ -e "${PRODUCTION_HEALTH_ROOT}" ]]; then
  production_after="present"
else
  production_after="absent"
fi
if [[ "${production_before}" == "absent" && "${production_after}" == "absent" ]]; then
  printf 'PASS: %s is absent before and after\n' "${PRODUCTION_HEALTH_ROOT}"
else
  printf 'FAIL: %s was %s before and %s after\n' "${PRODUCTION_HEALTH_ROOT}" \
    "${production_before}" "${production_after}" >&2
  exit 1
fi
