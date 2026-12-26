"""Stage 1 of the execution-outcome collector -- ENG-0006-H13 (E1).

Reads every `capability-result` record (CRES) and the `capability-invocation`
record (CINV) it names, through `CapabilityStore.open_for_read`, and writes one
line per CRES to standard output: an outcome FACT, or a REFUSAL naming why the
record could not be read. It runs as the Capability store's owner and holds no
Health authority: it imports no Health module, writes no record, allocates
nothing and decides nothing about attribution. Stage 2
(`tools.health.outcomes`) does that, as the Health service identity.

**The fingerprint** (rulings on Q-H8-1 and Q-H13-2) is `sha256:` and the hex
SHA-256 of the preimage `kyri-cres-fingerprint/v1`: the complete CRES record,
exactly as read and validated, with one declared, typed rendering, under
`kyri-strict-canonical-json/v1`.

  * `recorded_at` must be a `datetime` carrying a UTC offset -- the type the
    Capability writer stores and YAML reads back -- and is rendered as that
    instant in UTC, `YYYY-MM-DDTHH:MM:SS.ffffffZ`, always six fractional
    digits. Two representations of the same instant therefore share a
    fingerprint; two instants never do. Anything else in `recorded_at` -- a
    string, a date, a naive datetime, null -- is refused as
    `recorded-at-invalid`.
  * Nothing else is rendered: any other value canonical JSON cannot represent
    is refused as `source-not-canonical`, never stringified.

It identifies the source content; it does not authenticate it.

**The trust limit, stated plainly.** CRES and CINV are written by the
Capability store's owner. Anything able to write as that owner can write a
record this stage will faithfully report, and can run this stage. Provenance
therefore extends to the Capability store and no further: "the reviewed
collector read the CRES whose canonical bytes hash to F".

**Each line** is one canonical JSON object:

  {"kind": "outcome", "capability_result_id", "invocation_record_id",
   "instance_id", "outcome_class", "reason", "result_admitted", "ended_at",
   "source_fingerprint"}
  {"kind": "refusal", "capability_result_id", "code"}

Values are copied from the records, never interpreted: `ended_at` may be null,
and an outcome class this stage does not recognise is passed on for stage 2 to
refuse. `result_admitted` states only whether the CRES carries a governed
result digest, which the Capability writer sets exactly when T14 admitted a
result (ruling on Q-H13-4); stage 2 decides what follows from it.
"""

from __future__ import annotations

import hashlib
import os
import re
import stat
import sys
from datetime import datetime, timezone
from typing import Any, Iterator, Mapping

from tools.capability.records import (INVOCATION_FIELDS, INVOCATION_KIND,
                                      INVOCATION_SCHEMA_VERSION, RESULT_FIELDS,
                                      RESULT_KIND, RESULT_SCHEMA_VERSION)
from tools.capability.store import CapabilityError, CapabilityStore
from tools.common.canonical_json import CanonicalJSONError, serialise

__all__ = ["FACT_FIELDS", "FINGERPRINT_PREIMAGE", "STAGE1_REFUSALS",
           "fingerprint_preimage", "read_outcomes", "main"]

FACT_FIELDS = ("capability_result_id", "invocation_record_id", "instance_id",
               "outcome_class", "reason", "result_admitted", "ended_at",
               "source_fingerprint")

STAGE1_REFUSALS = frozenset({
    "result-unreadable", "result-malformed", "recorded-at-invalid",
    "source-not-canonical", "invocation-unreadable", "invocation-malformed",
})

# The versioned name of the fingerprint preimage below. A change to what is
# rendered, or how, is a new version, never an edit of this one.
FINGERPRINT_PREIMAGE = "kyri-cres-fingerprint/v1"
RECORDED_AT_FORMAT = "%Y-%m-%dT%H:%M:%S.%fZ"

# The Capability writer's governed result digest (`evidence._digest_shaped`),
# restated because this package may not import `evidence`; the suite asserts
# they agree.
RESULT_DIGEST = re.compile(r"sha256:[0-9a-f]{64}")

# The Fabric's capability-instance identity (`tools.fabric.identifiers`),
# restated because this package may not import the Fabric; the suite asserts
# they agree.
INSTANCE_ID = re.compile(r"CINST-[0-9]{6}")


def _shape(record: Mapping[str, Any], fields: tuple, kind: str,
           version: int) -> bool:
    return (set(record) == set(fields) and record.get("kind") == kind
            and record.get("schema_version") == version)


def _refusal(identifier: str, code: str) -> dict[str, Any]:
    assert code in STAGE1_REFUSALS
    return {"kind": "refusal", "capability_result_id": identifier, "code": code}


def _recorded_at(value: Any) -> str | None:
    """`recorded_at` rendered for the preimage, or None when it is not the
    writer's type. `type(...) is datetime` rather than `isinstance`, so a date
    or any subclass is refused, not rendered."""
    if type(value) is not datetime or value.utcoffset() is None:
        return None
    return value.astimezone(timezone.utc).strftime(RECORDED_AT_FORMAT)


def fingerprint_preimage(result: Mapping[str, Any]) -> bytes | str:
    """The canonical bytes of `kyri-cres-fingerprint/v1`, or the refusal code."""
    rendered = _recorded_at(result.get("recorded_at"))
    if rendered is None:
        return "recorded-at-invalid"
    try:
        return serialise({**result, "recorded_at": rendered})
    except CanonicalJSONError:
        return "source-not-canonical"


def _admitted(digest: Any) -> bool:
    return isinstance(digest, str) and RESULT_DIGEST.fullmatch(digest) is not None


def _result_ids(store: CapabilityStore) -> list[str]:
    pattern = store.id_patterns[RESULT_KIND]
    directory = store._directory(RESULT_KIND)
    return sorted(path.stem for path in directory.glob("*.yaml")
                  if pattern.fullmatch(path.stem))


def read_outcomes(store: CapabilityStore) -> Iterator[dict[str, Any]]:
    """One fact or refusal per stored CRES, in identifier order. Read-only."""
    invocation_pattern = store.id_patterns[INVOCATION_KIND]
    for identifier in _result_ids(store):
        try:
            result = store.read_record(RESULT_KIND, identifier)
        except CapabilityError:
            yield _refusal(identifier, "result-unreadable")
            continue
        if not _shape(result, RESULT_FIELDS, RESULT_KIND, RESULT_SCHEMA_VERSION) \
                or not isinstance(result.get("outcome_class"), str) \
                or not isinstance(result.get("invocation_record_id"), str) \
                or not invocation_pattern.fullmatch(result["invocation_record_id"]):
            yield _refusal(identifier, "result-malformed")
            continue
        canonical = fingerprint_preimage(result)
        if isinstance(canonical, str):
            yield _refusal(identifier, canonical)
            continue
        try:
            invocation = store.read_record(INVOCATION_KIND,
                                           result["invocation_record_id"])
        except CapabilityError:
            yield _refusal(identifier, "invocation-unreadable")
            continue
        instance = invocation.get("instance_id")
        if not _shape(invocation, INVOCATION_FIELDS, INVOCATION_KIND,
                      INVOCATION_SCHEMA_VERSION) \
                or not isinstance(instance, str) \
                or not INSTANCE_ID.fullmatch(instance):
            yield _refusal(identifier, "invocation-malformed")
            continue
        yield {
            "kind": "outcome",
            "capability_result_id": identifier,
            "invocation_record_id": result["invocation_record_id"],
            "instance_id": instance,
            "outcome_class": result["outcome_class"],
            "reason": result["reason"],
            "result_admitted": _admitted(result["result_digest"]),
            "ended_at": result["ended_at"],
            "source_fingerprint": "sha256:" + hashlib.sha256(canonical).hexdigest(),
        }


def main(argv: list[str], *, out: Any = None) -> int:
    """`--store-root R --expected-uid U --expected-gid G`. Exit 0 when the
    store was read (per-record refusals are lines), 2 when it was not.

    The process must BE the store's owner: a stage that read another
    identity's store would be a privilege it was not given.
    """
    out = sys.stdout if out is None else out
    arguments = dict(zip(argv[::2], argv[1::2]))
    if len(argv) % 2 or set(arguments) != {"--store-root", "--expected-uid",
                                           "--expected-gid"}:
        print("usage: --store-root R --expected-uid U --expected-gid G",
              file=sys.stderr)
        return 2
    try:
        uid = int(arguments["--expected-uid"])
        gid = int(arguments["--expected-gid"])
    except ValueError:
        print("refused: parameters-invalid", file=sys.stderr)
        return 2
    if os.geteuid() != uid or os.getegid() != gid:
        print("refused: identity-mismatch", file=sys.stderr)
        return 2
    # Opening for read creates nothing, and so would read an absent store as
    # one holding no results. "No store" and "no results" are not the same
    # report.
    try:
        if not stat.S_ISDIR(os.lstat(arguments["--store-root"]).st_mode):
            raise OSError
    except OSError:
        print("refused: store-unreadable", file=sys.stderr)
        return 2
    try:
        store = CapabilityStore.open_for_read(arguments["--store-root"],
                                              expected_uid=uid, expected_gid=gid)
        lines = [serialise(line) for line in read_outcomes(store)]
    except CapabilityError:
        print("refused: store-unreadable", file=sys.stderr)
        return 2
    for line in lines:
        out.write(line.decode("utf-8") + "\n")
    out.flush()
    return 0
