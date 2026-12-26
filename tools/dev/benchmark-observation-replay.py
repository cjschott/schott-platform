#!/usr/bin/env python3
"""Benchmark observation replay lookup and ingestion -- ENG-0006 TD-1.

Observation ingestion (H9, stage O5) found a replay by scanning every stored
observation; since TD-1 it reads the rebuildable observation index and
compares only the candidates it names. This measures, at several store sizes
and each separately:

  scan          the replaced O5 scan (the baseline), for an absent probe
  cold start    the first replay lookup on a store with no index: it builds one
  rebuild       a complete rebuild of the index from the records
  reconcile     the first lookup after one write whose indexing was lost
  lookup        warm `find_replay`, absent and last-match probes
  reference     warm `find_by_reference` (stage 2's conflict check)
  ingest        a whole `ingest_observation`, new and replay, warm
  collect       stage 2 (`collect_outcomes`) per new result, warm

Fixture-only: each store is a fresh temporary directory, removed afterwards,
filled by writing records directly (filling through ingestion would measure
ingestion). Every record so written is a valid observation, so the scan and
the rebuild do exactly the work they do in production.

    python3 tools/dev/benchmark-observation-replay.py [N ...]

Prints Markdown tables. Defaults: 1000 10000 100000.
"""

from __future__ import annotations

import json
import os
import platform
import shutil
import statistics
import sys
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))

from tools.common.canonical_json import serialise  # noqa: E402
from tools.health import observation_index as X  # noqa: E402
from tools.health import observations as O  # noqa: E402
from tools.health import outcomes as OC  # noqa: E402
from tools.health.records import parse  # noqa: E402
from tools.health.store import HealthStore  # noqa: E402

KIND = "capability-health-observation"
REPEATS = 3
WARM_REPEATS = 25
COLLECTED = 20
REGISTERED = frozenset({"capability-outcome"})


def payload(number: int) -> dict:
    return {
        "subject_type": "capability-instance",
        "subject_id": f"CINST-{number % 100:06d}",
        "dimension": "failure-count", "measured_value": "1", "unit": "count",
        "observed_at": f"2026-12-21T{(number // 3600) % 24:02d}:"
                       f"{(number // 60) % 60:02d}:{number % 60:02d}+00:00",
        "collector_id": "capability-outcome",
        "source_fingerprint": "sha256:" + f"{number:064x}",
        "collection_status": "collected",
        "provenance": {"class": "observed", "capability_result_id": f"CRES-{number:06d}"},
    }


def content(body: dict) -> dict:
    return X.content_of(parse(KIND, {**body, "observation_id": "CHOBS-000000"}))


def fill(store: HealthStore, count: int) -> float:
    started = time.perf_counter()
    for number in range(count):
        identifier = store.allocate_id(KIND)
        store.write_record(KIND, parse(KIND, {**payload(number),
                                              "observation_id": identifier}))
    return time.perf_counter() - started


def timed(operation) -> tuple[float, object]:
    started = time.perf_counter()
    value = operation()
    return time.perf_counter() - started, value


def scan(store: HealthStore, probe: dict) -> bool:
    """The replaced O5: every record parsed and compared."""
    for stem, stored in store.scan_records(KIND):
        record = O._stored_observation(stem, stored)
        if record is not None and O._content_of(record.to_dict()) == probe:
            return True
    return False


def in_section(store: HealthStore, operation):
    with store.request_critical_section("benchmark"):
        return operation()


def fact(number: int) -> bytes:
    """A stage-1 outcome line for a provider error, whose observation is new."""
    return serialise({
        "kind": "outcome", "capability_result_id": f"CRES-{number:06d}",
        "invocation_record_id": f"CINV-{number:06d}",
        "instance_id": f"CINST-{number % 100:06d}", "outcome_class": "provider-error",
        "reason": "provider-error", "result_admitted": False,
        "ended_at": f"2026-12-22T00:{(number // 60) % 60:02d}:{number % 60:02d}+00:00",
        "source_fingerprint": "sha256:" + f"{number:064x}"})


def median(values: list[float]) -> float:
    return statistics.median(values)


def ms(seconds: float) -> str:
    return f"{seconds * 1000:.1f}"


def measure(size: int) -> dict:
    scratch = Path(tempfile.mkdtemp(prefix="replay-benchmark-"))
    try:
        store = HealthStore(scratch / "store")
        filled = fill(store, size)
        absent = content(payload(size + 10 ** 6))
        last = content(payload(size - 1))
        row: dict = {"stored": size, "fill_s": filled}

        row["scan_absent_s"] = median([timed(lambda: scan(store, absent))[0]
                                       for _ in range(REPEATS)])

        seconds, (found, _) = timed(lambda: in_section(
            store, lambda: X.find_replay(store, last)))
        assert found == f"CHOBS-{size:06d}", found
        row["cold_start_s"] = seconds

        rebuilds = []
        for _ in range(REPEATS):
            seconds, _ = timed(lambda: in_section(
                store, lambda: X.ObservationIndex(store).rebuild()))
            rebuilds.append(seconds)
        row["rebuild_s"] = median(rebuilds)
        index_bytes = sum(p.stat().st_size for p in
                          (store.root / "sequences" / "observation-index").iterdir())
        row["index_mib"] = index_bytes / 2 ** 20

        warm_absent, warm_last, reference = [], [], []
        for _ in range(WARM_REPEATS):
            seconds, (found, _) = timed(lambda: in_section(
                store, lambda: X.find_replay(store, absent)))
            assert found is None
            warm_absent.append(seconds)
            seconds, (found, _) = timed(lambda: in_section(
                store, lambda: X.find_replay(store, last)))
            assert found == f"CHOBS-{size:06d}"
            warm_last.append(seconds)
            seconds, found = timed(lambda: in_section(
                store, lambda: X.find_by_reference(
                    store, "capability-outcome", "capability_result_id",
                    f"CRES-{size - 1:06d}")))
            assert len(found) == 1
            reference.append(seconds)
        row["lookup_absent_ms"] = median(warm_absent) * 1000
        row["lookup_last_ms"] = median(warm_last) * 1000
        row["reference_ms"] = median(reference) * 1000

        new, replay = [], []
        for repeat in range(WARM_REPEATS):
            seconds, result = timed(lambda: O.ingest_observation(
                store, payload(size + 1000 + repeat), registered_collectors=REGISTERED))
            assert result.status == "accepted", result
            new.append(seconds)
            seconds, result = timed(lambda: O.ingest_observation(
                store, payload(size - 1), registered_collectors=REGISTERED))
            assert result.status == "replayed", result
            replay.append(seconds)
        row["ingest_new_ms"] = median(new) * 1000
        row["ingest_replay_ms"] = median(replay) * 1000

        reconciles = []
        for repeat in range(REPEATS):
            body = payload(size + 5000 + repeat)
            identifier = store.allocate_id(KIND)
            store.write_record(KIND, parse(KIND, {**body, "observation_id": identifier}))
            seconds, (found, _) = timed(lambda: in_section(
                store, lambda: X.find_replay(store, content(body))))
            assert found == identifier, (found, identifier)
            reconciles.append(seconds)
        row["reconcile_s"] = median(reconciles)

        lines = [fact(size + 20000 + n) for n in range(COLLECTED)]
        seconds, report = timed(lambda: OC.collect_outcomes(store, lines))
        assert report.count("accepted") == COLLECTED, report
        row["collect_per_result_ms"] = seconds / COLLECTED * 1000
        seconds, report = timed(lambda: OC.collect_outcomes(store, lines))
        assert report.count("replayed") == COLLECTED, report
        row["recollect_per_result_ms"] = seconds / COLLECTED * 1000
        return row
    finally:
        shutil.rmtree(scratch, ignore_errors=True)


def main(sizes: list[int]) -> int:
    print(f"Python {platform.python_version()}, {platform.system()} "
          f"{platform.release()}, {os.cpu_count()} CPUs, host {platform.node()}. "
          f"Medians: {REPEATS} runs for scan, rebuild and reconcile; "
          f"{WARM_REPEATS} for warm operations; stage 2 over {COLLECTED} results.\n")
    rows = []
    for size in sizes:
        rows.append(measure(size))
        print(json.dumps(rows[-1]), file=sys.stderr, flush=True)
    print("| stored | fill (s) | scan, absent (s) | cold start (s) | rebuild (s) "
          "| reconcile (s) | index (MiB) |")
    print("|---:|---:|---:|---:|---:|---:|---:|")
    for r in rows:
        print(f"| {r['stored']:,} | {r['fill_s']:.1f} | {r['scan_absent_s']:.3f} "
              f"| {r['cold_start_s']:.3f} | {r['rebuild_s']:.3f} | {r['reconcile_s']:.3f} "
              f"| {r['index_mib']:.1f} |")
    print()
    print("| stored | lookup, absent (ms) | lookup, last match (ms) | reference (ms) "
          "| ingest, new (ms) | ingest, replay (ms) | stage 2, new (ms/result) "
          "| stage 2, replay (ms/result) |")
    print("|---:|---:|---:|---:|---:|---:|---:|---:|")
    for r in rows:
        print(f"| {r['stored']:,} | {r['lookup_absent_ms']:.1f} | {r['lookup_last_ms']:.1f} "
              f"| {r['reference_ms']:.1f} | {r['ingest_new_ms']:.1f} "
              f"| {r['ingest_replay_ms']:.1f} | {r['collect_per_result_ms']:.1f} "
              f"| {r['recollect_per_result_ms']:.1f} |")
    return 0


if __name__ == "__main__":
    raise SystemExit(main([int(a) for a in sys.argv[1:]] or [1000, 10000, 100000]))
