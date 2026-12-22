#!/usr/bin/env python3
"""Benchmark observation replay lookup and ingestion -- ENG-0006 ruling 7 (TD-1).

Observation ingestion (H9, stage O5) finds a replay by scanning every stored
observation inside the store lock. This measures that cost at several store
sizes, with LOOKUP (the scan and comparison alone) and INGESTION (a whole
`ingest_observation` call, which includes the scan) timed separately.

Fixture-only: the store is a fresh temporary directory, removed afterwards.
The store is filled by writing records directly, because filling it through
ingestion would itself cost the quadratic time being measured; every record
written that way is a valid observation, so the scan does exactly the work it
does in production.

    python3 tools/dev/benchmark-observation-replay.py [N ...]

Prints a Markdown table. Defaults: 1000 10000 100000.
"""

from __future__ import annotations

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

from tools.health import observations as O  # noqa: E402
from tools.health.records import parse  # noqa: E402
from tools.health.store import HealthStore  # noqa: E402

KIND = "capability-health-observation"
REPEATS = 3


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


def fill(store: HealthStore, count: int) -> float:
    started = time.perf_counter()
    for number in range(count):
        identifier = store.allocate_id(KIND)
        store.write_record(KIND, parse(KIND, {**payload(number),
                                              "observation_id": identifier}))
    return time.perf_counter() - started


def lookup(store: HealthStore, probe: dict) -> tuple[float, bool]:
    """O5 exactly: scan, parse, compare everything but the identity."""
    started = time.perf_counter()
    found = False
    for stem, stored in store.scan_records(KIND):
        record = O._stored_observation(stem, stored)
        if record is not None and O._content_of(record.to_dict()) == probe:
            found = True
            break
    return time.perf_counter() - started, found


def timed_ingest(store: HealthStore, body: dict) -> tuple[float, str]:
    started = time.perf_counter()
    result = O.ingest_observation(store, body,
                                  registered_collectors=frozenset({"capability-outcome"}))
    return time.perf_counter() - started, result.status


def main(sizes: list[int]) -> int:
    print(f"Python {platform.python_version()}, {platform.system()} "
          f"{platform.release()}, {os.cpu_count()} CPUs; median of {REPEATS} runs.\n")
    print("| stored | fill (s) | lookup, absent (s) | lookup, last match (s) "
          "| ingest, new (s) | ingest, replay (s) |")
    print("|---:|---:|---:|---:|---:|---:|")
    for size in sizes:
        scratch = Path(tempfile.mkdtemp(prefix="replay-benchmark-"))
        try:
            store = HealthStore(scratch / "store")
            filled = fill(store, size)
            absent = parse(KIND, {**payload(size + 10 ** 7),
                                  "observation_id": "CHOBS-000000"}).to_dict()
            del absent["observation_id"]
            last = payload(size - 1)
            absent_times, last_times, new_times, replay_times = [], [], [], []
            for repeat in range(REPEATS):
                seconds, found = lookup(store, absent)
                assert not found
                absent_times.append(seconds)
                seconds, found = lookup(store, last)
                assert found
                last_times.append(seconds)
                seconds, status = timed_ingest(store, payload(size + repeat))
                assert status == "accepted", status
                new_times.append(seconds)
                seconds, status = timed_ingest(store, last)
                assert status == "replayed", status
                replay_times.append(seconds)
            print(f"| {size:,} | {filled:.1f} | {statistics.median(absent_times):.3f} "
                  f"| {statistics.median(last_times):.3f} "
                  f"| {statistics.median(new_times):.3f} "
                  f"| {statistics.median(replay_times):.3f} |", flush=True)
        finally:
            shutil.rmtree(scratch, ignore_errors=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main([int(a) for a in sys.argv[1:]] or [1000, 10000, 100000]))
