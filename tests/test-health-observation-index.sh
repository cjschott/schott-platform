#!/usr/bin/env bash
set -Eeuo pipefail

# Behavioural validation for ENG-0006 TD-1: the rebuildable observation index
# behind H9's replay lookup (O5) and H13's per-result conflict check.
#
# The index decides nothing. The oracle throughout is the FULL SCAN the
# lookup replaced: for every probe, the index must name exactly the record the
# scan would have named -- the first match in identifier order -- and a write
# must never be duplicated because an index entry was stale, missing, damaged
# or interrupted. Every inconsistency is either reconciled or rebuilt from the
# immutable records, and the rebuilt index must equal the incremental one.
#
# FIXTURES ONLY. Every store is a temporary directory owned by this user, and
# the production Health root is only ever checked for absence.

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
import json
import multiprocessing
import os
import random
import shutil
import stat
import subprocess
import sys
import tempfile
from datetime import date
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


import yaml  # noqa: E402

from tools.health import observation_index as X  # noqa: E402
from tools.health import observations as O  # noqa: E402
from tools.health import records as H  # noqa: E402
from tools.health.store import HealthStore, HealthStoreError  # noqa: E402

OBS = "capability-health-observation"
SCRATCH = Path(tempfile.mkdtemp(prefix="td1-index-"))
atexit.register(shutil.rmtree, SCRATCH, True)
REGISTERED = frozenset({"capability-outcome", "git-repository"})
_n = [0]


def fresh_store():
    _n[0] += 1
    path = SCRATCH / f"store-{_n[0]:03d}"
    path.mkdir(mode=0o700)
    return HealthStore(path)


def payload(number, **changes):
    body = {
        "subject_type": "capability-instance", "subject_id": "CINST-000007",
        "dimension": "failure-count", "measured_value": "1", "unit": "count",
        "observed_at": f"2026-12-21T10:{number // 60 % 60:02d}:{number % 60:02d}+00:00",
        "collector_id": "capability-outcome",
        "source_fingerprint": "sha256:" + f"{number:064x}",
        "collection_status": "collected",
        "provenance": {"class": "observed", "capability_result_id": f"CRES-{number:06d}"},
    }
    body.update(changes)
    return body


def ingest(store, body):
    return O.ingest_observation(store, body, registered_collectors=REGISTERED)


def write_directly(store, number, body):
    """A record written outside ingestion, as an out-of-band writer would."""
    record = H.parse(OBS, {**body, "observation_id": f"CHOBS-{number:06d}"})
    store.write_record(OBS, record)


def scan_replay(store, body):
    """The oracle: H9's original O5, every stored record compared."""
    probe = H.parse(OBS, {**body, "observation_id": "CHOBS-000000"})
    content = X.content_of(probe)
    for stem, stored in store.scan_records(OBS):
        if not isinstance(stored, dict):
            continue
        try:
            record = H.parse(OBS, stored)
        except Exception:  # noqa: BLE001
            continue
        if record.observation_id == stem and X.content_of(record) == content:
            return stem
    return None


def index_replay(store, body):
    probe = H.parse(OBS, {**body, "observation_id": "CHOBS-000000"})
    with store.request_critical_section("test"):
        return X.find_replay(store, X.content_of(probe))[0]


def audited(store):
    with store.request_critical_section("test"):
        return X.audit(store)


def index_dir(store):
    return store.root / "sequences" / "observation-index"


def record_files(store):
    return sorted(p.name for p in (store.root / f"{OBS}s").glob("*.yaml"))


def manifest(store):
    return json.loads((index_dir(store) / "manifest").read_text())


def set_manifest(store, **changes):
    path = index_dir(store) / "manifest"
    body = dict(manifest(store), **changes)
    path.write_text(json.dumps(body, sort_keys=True, separators=(",", ":")))


print("--- the index matches the scan it replaced ---")
store = fresh_store()
bodies = [payload(n) for n in range(1, 41)]
for body in bodies:
    check(ingest(store, body).status == "accepted", f"observation {body['source_fingerprint'][-3:]} accepted") \
        if body is bodies[0] else ingest(store, body)
check(len(record_files(store)) == 40, "forty observations stored")
probes = bodies + [payload(n) for n in range(41, 61)] + [
    payload(3, measured_value="2"), payload(5, provenance={"class": "observed"}),
    payload(7, subject_id="CINST-000008")]
check(all(index_replay(store, b) == scan_replay(store, b) for b in probes),
      "for every probe, present or absent, the index names what the scan names")
check(audited(store), "the incremental index is exactly what the records imply")
check(manifest(store) == {"format": X.INDEX_FORMAT, "model": X._model(), "count": 40},
      "the manifest records the format, the record model and the count")
mode = stat.S_IMODE(index_dir(store).stat().st_mode)
check(mode == 0o700, f"the index directory is private (0{mode:o})")
check(all(stat.S_IMODE(p.stat().st_mode) == 0o600 for p in index_dir(store).iterdir()),
      "every index file is 0600")
for body in bodies[:5]:
    result = ingest(store, body)
    check(result.status == "replayed" and result.observation_id == scan_replay(store, body),
          f"re-ingesting {result.observation_id} replays it")
check(len(record_files(store)) == 40, "and writes no record")
incremental = {p.name: p.read_bytes() for p in index_dir(store).iterdir()}
with store.request_critical_section("test"):
    X.ObservationIndex(store).rebuild()
rebuilt = {p.name: p.read_bytes() for p in index_dir(store).iterdir()}
check({k: sorted(v.splitlines()) for k, v in rebuilt.items()}
      == {k: sorted(v.splitlines()) for k, v in incremental.items()},
      "a rebuild from the records alone reproduces the incremental index")

print("--- equality is Python's, so the key never splits equal contents ---")
store = fresh_store()
ingest(store, payload(1, provenance={"class": "observed", "n": 1, "f": 2.0}))
for label, provenance in (("True for 1", {"class": "observed", "n": True, "f": 2.0}),
                          ("2 for 2.0", {"class": "observed", "n": 1, "f": 2}),
                          ("reordered keys", {"f": 2.0, "n": 1, "class": "observed"})):
    body = payload(1, provenance=provenance)
    check(scan_replay(store, body) == "CHOBS-000001"
          and index_replay(store, body) == "CHOBS-000001",
          f"{label}: equal under the scan, found by the index")
check(index_replay(store, payload(1, provenance={"class": "observed", "n": "1", "f": 2.0}))
      is None, "a string is not a number: no replay")

print("--- an unkeyable observation is always compared ---")
store = fresh_store()
dated = payload(1, provenance={"class": "observed", "on": date(2026, 12, 21)})
check(ingest(store, dated).status == "accepted", "an observation holding a date is admitted")
irregular = (index_dir(store) / "irregular").read_text()
check(" unkeyed " in irregular, "it is indexed as unkeyed")
check(ingest(store, dated).status == "replayed",
      "and its replay is found: a probe with no key is compared with every record")
check(index_replay(store, payload(2)) is None and ingest(store, payload(2)).status == "accepted",
      "a keyed probe still compares it and still misses correctly")

print("--- a hash collision costs a comparison, never a match ---")
store = fresh_store()
_real_key = X._content_key
X._content_key = lambda content: None if _real_key(content) is None else "0" * 16
try:
    for n in range(1, 6):
        ingest(store, payload(n))
    check(all(index_replay(store, payload(n)) == f"CHOBS-{n:06d}" for n in range(1, 6))
          and index_replay(store, payload(9)) is None,
          "with every key colliding, the comparison still decides")
finally:
    X._content_key = _real_key
check(not audited(store), "and the audit finds the collided index is not what "
      "the records imply")
# Keys computed by other code are never used: the manifest's model covers the
# bytes of the record model AND of the index module, so changing either file
# invalidates every persisted key.
check([Path(p).name for p in X._MODEL_SOURCES] == ["records.py", "observation_index.py"],
      "the model digest covers the record model and the index module")
edited = SCRATCH / "observation_index_edited.py"
edited.write_bytes(Path(X.__file__).read_bytes() + b"\n# changed\n")
_real_sources = X._MODEL_SOURCES
X._MODEL_SOURCES = (_real_sources[0], str(edited))
try:
    changed_model = X._model()
finally:
    X._MODEL_SOURCES = _real_sources
check(changed_model != X._model(), "one changed byte in the index module changes the model")
set_manifest(store, model=changed_model)
check(ingest(store, payload(2)).status == "replayed" and audited(store),
      "an index built under other code is rebuilt before it is used")

print("--- cold start: an existing store with no index ---")
store = fresh_store()
for n in range(1, 21):
    write_directly(store, n, payload(n))
check(not index_dir(store).exists(), "no index exists")
result = ingest(store, payload(7))
check(result.status == "replayed" and result.observation_id == "CHOBS-000007",
      "the first lookup builds the index and finds the replay")
check(audited(store), "and the built index is complete")
check(ingest(store, payload(21)).status == "accepted" and len(record_files(store)) == 21,
      "a new observation is written once")

print("--- interrupted writes: the index never causes a duplicate ---")
# 1. The record committed, the index not told (a crash between O8 and the
# index update), in this process.
store = fresh_store()
ingest(store, payload(1))
_real_note = O.note_written
O.note_written = lambda index, observation_id: None
try:
    check(ingest(store, payload(2)).status == "accepted", "a write whose indexing is lost")
finally:
    O.note_written = _real_note
check(manifest(store)["count"] == 1, "leaves the manifest one behind")
result = ingest(store, payload(2))
check(result.status == "replayed" and result.observation_id == "CHOBS-000002",
      "the next lookup indexes the uncounted file and replays it")
check(record_files(store) == ["CHOBS-000001.yaml", "CHOBS-000002.yaml"] and audited(store),
      "no duplicate, and the index is whole again")


# 2. The same, by a process killed between the write and the index update.
KILLER = (
    "import os, sys; sys.path.insert(0, sys.argv[1]);"
    "from tools.health import observations as O;"
    "from tools.health.store import HealthStore;"
    "import json;"
    "O.note_written = lambda index, observation_id: os._exit(9);"
    "O.ingest_observation(HealthStore(sys.argv[2]), json.loads(sys.argv[3]),"
    " registered_collectors=frozenset({'capability-outcome'}))")
store = fresh_store()
ingest(store, payload(1))
killed = subprocess.run([sys.executable, "-c", KILLER, str(root), str(store.root),
                         json.dumps(payload(2))], capture_output=True)
check(killed.returncode == 9 and len(record_files(store)) == 2,
      "a process killed after its write leaves the record and no index entry")
check(ingest(store, payload(2)).status == "replayed" and len(record_files(store)) == 2,
      "a retry after the kill replays: one record")


# 3. Killed after the reference lines, before the content line.
store = fresh_store()
ingest(store, payload(1))
_real_append = X._append
calls = []


def _append_then_die(path, lines):
    calls.append(path.name)
    _real_append(path, lines)
    if path.name.startswith("reference-"):
        raise KeyboardInterrupt


X._append = _append_then_die
try:
    try:
        ingest(store, payload(2))
    except KeyboardInterrupt:
        pass
finally:
    X._append = _real_append
check(calls and calls[0].startswith("reference-") and len(record_files(store)) == 2,
      "an interruption after the reference lines leaves the record unindexed")
check(ingest(store, payload(2)).status == "replayed" and audited(store),
      "the next use indexes it: replayed, and the index is whole")


# 4. A content line cut short by a crash.
store = fresh_store()
for n in range(1, 4):
    ingest(store, payload(n))
shard = next(p for p in index_dir(store).iterdir() if p.name.startswith("content-"))
with open(shard, "a") as handle:
    handle.write("000099 0123")
check(ingest(store, payload(4)).status == "accepted",
      "a partial line does not block ingestion")
check(all(ingest(store, payload(n)).status == "replayed" for n in range(1, 5))
      and len(record_files(store)) == 4 and audited(store),
      "it is detected and rebuilt: every replay found, no duplicate")


# 5. A rebuild interrupted part-way: no manifest, partial shards.
store = fresh_store()
for n in range(1, 6):
    ingest(store, payload(n))
(index_dir(store) / "manifest").unlink()
for path in index_dir(store).iterdir():
    if path.name.startswith("content-"):
        path.write_text("")
        break
check(ingest(store, payload(3)).status == "replayed" and audited(store),
      "an interrupted rebuild is no index: the next use rebuilds and replays")

print("--- index inconsistency is detected and repaired ---")
store = fresh_store()
for n in range(1, 11):
    ingest(store, payload(n))
cases = []


def damage_line(s):
    path = next(p for p in sorted(index_dir(s).iterdir()) if p.name.startswith("content-"))
    text = path.read_text()
    path.write_text(text[:7] + ("f" if text[7] != "f" else "e") + text[8:])


def stale_count(s):
    set_manifest(s, count=manifest(s)["count"] - 3)


def inflated_count(s):
    set_manifest(s, count=manifest(s)["count"] + 1)


def other_model(s):
    set_manifest(s, model="sha256:" + "0" * 64)


def other_format(s):
    set_manifest(s, format="kyri-health-observation-index/v0")


def unreadable_manifest(s):
    (index_dir(s) / "manifest").write_text("{not json")


def duplicated_line(s):
    path = next(p for p in sorted(index_dir(s).iterdir()) if p.name.startswith("content-"))
    path.write_text(path.read_text() * 2)
    stale_count(s)


def missing_shard(s):
    for path in sorted(index_dir(s).iterdir()):
        if path.name.startswith("content-"):
            path.write_text("")
    stale_count(s)


for label, damage in (("a damaged line", damage_line), ("a stale count", stale_count),
                      ("an inflated count", inflated_count), ("another record model", other_model),
                      ("another index format", other_format),
                      ("an unreadable manifest", unreadable_manifest),
                      ("a duplicated line", duplicated_line),
                      ("lost index lines", missing_shard)):
    target = fresh_store()
    for n in range(1, 11):
        ingest(target, payload(n))
    damage(target)
    replays = [ingest(target, payload(n)).status for n in range(1, 11)]
    check(replays == ["replayed"] * 10 and len(record_files(target)) == 10,
          f"{label}: every replay still found, no duplicate")
    check(audited(target), f"{label}: the index is repaired to exactly what the records imply")
# A record that has gone from the store (an append-only violation) is not
# silently forgiven: the index no longer agrees, and it is rebuilt.
target = fresh_store()
for n in range(1, 6):
    ingest(target, payload(n))
(target.root / f"{OBS}s" / "CHOBS-000003.yaml").unlink()
write_directly(target, 9, payload(3))
check(ingest(target, payload(3)).observation_id == "CHOBS-000009" and audited(target),
      "a vanished record and an out-of-band one at the same count: rebuilt, found")

target = fresh_store()
for n in range(1, 6):
    ingest(target, payload(n))
(target.root / f"{OBS}s" / "CHOBS-000002.yaml").unlink()
write_directly(target, 20, payload(20))
write_directly(target, 21, payload(21))
check(ingest(target, payload(30)).status == "accepted" and audited(target),
      "a vanished record found while reconciling a count is rebuilt, not carried")

print("--- records written outside ingestion are found ---")
store = fresh_store()
for n in range(1, 4):
    ingest(store, payload(n))
write_directly(store, 50, payload(50))
check(ingest(store, payload(50)).observation_id == "CHOBS-000050",
      "an out-of-band record is indexed on the next use and replayed")
(store.root / f"{OBS}s" / "notes.yaml").write_text("a: 1\n")
(store.root / f"{OBS}s" / "CHOBS-000777.yaml").write_text("not: [a record\n")
check(ingest(store, payload(4)).status == "accepted" and audited(store),
      "a foreign name and an unparseable file are counted, never matched")
check(len([l for l in (index_dir(store) / "irregular").read_text().splitlines()
           if " foreign " in l or " unparsed " in l]) == 2,
      "both are recorded as irregular")

print("--- a refusal writes no record and consumes no identifier ---")
store = fresh_store()
for n in range(1, 4):
    ingest(store, payload(n))
stale_count(store)


class Unstable(HealthStore):
    @classmethod
    def preview_readback(cls, record):
        data = super().preview_readback(record)
        data["subject_id"] = "CINST-999999"
        return data


refused = O.ingest_observation(Unstable(store.root), payload(4),
                               registered_collectors=REGISTERED)
check(refused.reason == "observation-roundtrip-unstable" and len(record_files(store)) == 3,
      "an O6 refusal after the index was repaired writes no record")
check(store.allocate_id(OBS) == "CHOBS-000004", "and consumes no identifier")
check(audited(store), "the repair it made is a correct index, not a record")

print("--- the index refuses what is not its own ---")
store = fresh_store()
ingest(store, payload(1))
moved = SCRATCH / "elsewhere"
shutil.move(str(index_dir(store)), moved)
index_dir(store).symlink_to(moved)
try:
    ingest(store, payload(2))
    check(False, "an index directory that is a link is refused")
except HealthStoreError:
    check(len(record_files(store)) == 1, "an index directory that is a link is refused")
index_dir(store).unlink()
shutil.move(str(moved), index_dir(store))
(index_dir(store) / "manifest").chmod(0o620)
try:
    ingest(store, payload(2))
    check(False, "a group-writable index file is refused")
except HealthStoreError:
    check(len(record_files(store)) == 1, "a group-writable index file is refused")
(index_dir(store) / "manifest").chmod(0o600)
target = index_dir(store) / "irregular"
target.unlink(missing_ok=True)
target.symlink_to(SCRATCH / "nowhere")
try:
    ingest(store, payload(2))
    check(False, "an index file that is a link is refused")
except HealthStoreError:
    check(not (SCRATCH / "nowhere").exists() and len(record_files(store)) == 1,
          "an index file that is a link is refused, not followed")

print("--- the reference lookup matches the scan ---")
store = fresh_store()
for n in range(1, 21):
    ingest(store, payload(n))
write_directly(store, 40, payload(40, provenance={"class": "observed",
                                                    "capability_result_id": "CRES-000005"}))
ingest(store, payload(41, collector_id="git-repository",
                      provenance={"class": "observed", "capability_result_id": "CRES-000006"}))
for number in (5, 6, 7, 99):
    identifier = f"CRES-{number:06d}"
    expected = [stem for stem, body in store.scan_records(OBS)
                if body and body["collector_id"] == "capability-outcome"
                and body["provenance"].get("capability_result_id") == identifier]
    with store.request_critical_section("test"):
        found = [r.observation_id for r in
                 X.find_by_reference(store, "capability-outcome", "capability_result_id",
                                     identifier)]
    check(found == expected, f"{identifier}: the same records, in the same order ({expected})")

_real_reference = X._reference_key
X._reference_key = lambda collector_id, field, value: "0" * 16
try:
    with store.request_critical_section("test"):
        X.ObservationIndex(store).rebuild()
        collided = [r.observation_id for r in X.find_by_reference(
            store, "capability-outcome", "capability_result_id", "CRES-000006")]
finally:
    X._reference_key = _real_reference
expected = [stem for stem, body in store.scan_records(OBS)
            if body and body["collector_id"] == "capability-outcome"
            and body["provenance"].get("capability_result_id") == "CRES-000006"]
check(collided == expected == ["CHOBS-000006"],
      "with every reference key colliding, the lookup still returns exactly the scan's "
      "records: not another collector's observation of the same result")
with store.request_critical_section("test"):
    X.ObservationIndex(store).rebuild()

print("--- concurrent ingestion: one record per content, identifiers contiguous ---")


def worker(arguments):
    store_root, numbers = arguments
    target = HealthStore(store_root)
    return [O.ingest_observation(target, payload(n),
                                 registered_collectors=REGISTERED).status for n in numbers]


store = fresh_store()
rng = random.Random(26)
plans = [(str(store.root), rng.sample(range(1, 61), 40)) for _ in range(6)]
with multiprocessing.get_context("fork").Pool(6) as pool:
    statuses = [s for result in pool.map(worker, plans) for s in result]
distinct = set().union(*(set(numbers) for _, numbers in plans))
check(statuses.count("accepted") == len(distinct),
      f"{len(statuses)} concurrent ingestions accept each of {len(distinct)} contents once")
check(set(statuses) == {"accepted", "replayed"}, "every other ingestion replays")
check(record_files(store) == [f"CHOBS-{n:06d}.yaml" for n in range(1, len(distinct) + 1)],
      "identifiers are allocated without gaps or repeats")
check(all(scan_replay(store, payload(n)) is not None for n in distinct), "every content is stored")
check(audited(store), "and the index is exactly what the records imply")
contents = [json.dumps(X.content_of(H.parse(OBS, body)), sort_keys=True)
            for _, body in store.scan_records(OBS)]
check(len(contents) == len(set(contents)), "no two stored observations share a content")

print("--- the module boundary ---")
source = (root / "tools/health/observation_index.py").read_text()
for banned in ("datetime.now", "time.time", "subprocess", "socket", "sqlite3",
               "tools.fabric", "tools.capability", "tools.trust", "tools.collectors",
               "ImmutableStore", "allocate_id", "/var/lib/kyri"):
    check(banned not in source, f"the index names no {banned!r}")
check("write_record" not in source and "write_atomic" not in source,
      "the index writes no record: only its own files")

print()
if failures:
    print(f"Observation index validation FAILED with {failures} error(s).", file=sys.stderr)
    raise SystemExit(1)
print("All observation index assertions passed.")
PY

if [[ -e "${PRODUCTION_HEALTH_ROOT}" ]]; then production_after="present"; else production_after="absent"; fi
if [[ "${production_before}" == "${production_after}" ]]; then
  echo "PASS: the production Health root is unchanged (${production_after})"
else
  echo "FAIL: the production Health root changed" >&2
  exit 1
fi
