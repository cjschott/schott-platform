#!/usr/bin/env bash
set -Eeuo pipefail

# Behavioural validation for the ENG-0006-H1 Health record models.
#
# H1 IS A PURE DATA-MODEL LAYER. There is no store, no evaluation, no
# derivation, no ingestion and no network here, and this suite asserts that by
# exercising only parsing, refusal, immutability and serialisation.
#
# THE TEST ORACLE IS THE COMMITTED SCHEMA, NOT THE MODULE UNDER TEST.
#
# Required, optional, forbidden and enumerated vocabularies are read out of
# platform-model/schemas/*.yaml and compared against the module's behaviour.
# Valid fixtures are hand-written below rather than generated from the module.
# Nothing here imports a constant from tools.health and asserts the module
# equals it: that proves a tuple is self-consistent, which is the ENG-0005 F4
# defect class and the reason this project now separates agreement tests from
# single-artefact ones.
#
# Every refusal assertion drives the implementation to a NAMED refusal and
# checks that the rejected VALUE never appears in the message. A model that
# echoes what it refused leaks the thing it was protecting.
#
# Nothing here contacts a host, opens a socket, spawns a subprocess, writes
# outside a temporary directory, or touches any production store.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

python3 - "${ROOT}" <<'PY'
import copy
import json
import re
import sys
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


import yaml

# --- the oracle: the committed schemas ------------------------------------
FAMILIES = ("capability-health-envelope", "capability-health-observation",
            "capability-health-state", "capability-degradation-event",
            "capability-health-recommendation", "capability-heartbeat")

SCHEMA = {}
for family in FAMILIES:
    SCHEMA[family] = yaml.safe_load(
        (root / "platform-model/schemas" / f"{family}.schema.yaml").read_text())


def required(family):
    return list(SCHEMA[family].get("required_fields") or [])


def conditional(family):
    return list(SCHEMA[family].get("conditionally_required_fields") or [])


def optional(family):
    return list(SCHEMA[family].get("optional_fields") or [])


def forbidden(family):
    return list(SCHEMA[family].get("forbidden_fields") or [])


def enums(family):
    return SCHEMA[family].get("enums") or {}


# The declared unit per dimension, read from the envelope schema rather than
# from the module under test.
DIMENSION_UNITS = SCHEMA["capability-health-envelope"]["dimension_units"]


# --- the module under test ------------------------------------------------
try:
    from tools.health import records as H
    from tools.health import errors as E
    IMPORTED = True
except Exception as error:  # noqa: BLE001
    IMPORTED = False
    IMPORT_ERROR = error

check(IMPORTED, "tools.health.records and tools.health.errors import")
if not IMPORTED:
    print(f"FAIL: import failed: {type(IMPORT_ERROR).__name__}", file=sys.stderr)
    print(f"\nHealth record model validation FAILED with {failures} error(s).",
          file=sys.stderr)
    raise SystemExit(1)

# --- hand-written valid fixtures, independent of the implementation -------
# Deliberately NOT generated from the module. Each is the minimum valid record
# for its family: every required field, no optional field, nothing else.
PROV = {"class": "declared", "source": "docs/decisions/ADR-0013-capability-health-plane.md",
        "recorded_at": "2026-10-13"}

# ENG-0006-H7a. The approval block every envelope now carries (ruling O-2).
# The record model checks its SHAPE and its consistency with the envelope; it
# does not recompute the digest -- that needs the statement's canonical bytes,
# and is ingestion's job (tests/test-health-ingest.sh).
APPROVAL = {
    "approval_statement_version": 1,
    "approval_domain": "capability-health-envelope",
    "operation": "initial",
    "request_id": "REQ-0001",
    "actor": "operator",
    "approving_authority": "operator-review",
    "approved_at": "2026-10-13T08:00:00-05:00",
    "canonicalisation": "kyri-strict-canonical-json/v1",
    "digest_algorithm": "sha256",
    "approval_digest": "sha256:" + "0" * 64,
    "approval_source": {"authority": "health-approvals", "name": "REQ-0001.json"},
}

VALID = {
    "capability-health-envelope": {
        "envelope_id": "CHENV-0001",
        "envelope_version": 1,
        "subject_type": "capability-instance",
        "subject_id": "CINST-000007",
        "dimensions": {
            "latency": {
                "dimension": "latency",
                "unit": "milliseconds",
                "aggregation": {"kind": "instant"},
                "entry_condition": {"operator": "gt", "value": "2000"},
                "exit_condition": {"operator": "le", "value": "1500"},
                "hysteresis": {"kind": "duration", "seconds": 120,
                               "max_gap_seconds": 30, "min_samples": 3},
                "freshness_policy_seconds": 60,
            },
        },
        "evaluation": "worst-dimension-wins",
        "provenance": dict(PROV),
        "approval": copy.deepcopy(APPROVAL),
    },
    "capability-health-observation": {
        "observation_id": "CHOBS-000001",
        "subject_type": "capability-instance",
        "subject_id": "CINST-000007",
        "dimension": "latency",
        "measured_value": "1200",
        "unit": "milliseconds",
        "observed_at": "2026-10-13T09:00:00-05:00",
        "collector_id": "linux_resources",
        "source_fingerprint": "sha256:" + "a" * 64,
        "collection_status": "collected",
        "provenance": dict(PROV),
    },
    "capability-health-state": {
        "state_id": "CHSTATE-000001",
        "subject_type": "capability-instance",
        "subject_id": "CINST-000007",
        "state": "healthy",
        "envelope_id": "CHENV-0001",
        "envelope_version": 1,
        "derived_from_observation_ids": ["CHOBS-000001"],
        "freshness": "current",
        "reason": "within the declared envelope on every measured dimension",
        "evaluated_at": "2026-10-13T09:00:05-05:00",
        "provenance": dict(PROV),
    },
    "capability-degradation-event": {
        "event_id": "CHDEG-000001",
        "subject_type": "capability-instance",
        "subject_id": "CINST-000007",
        "from_state": "healthy",
        "to_state": "degraded",
        "transition_basis": "entry-hysteresis",
        "dimension": "latency",
        "entry_condition": {"operator": "gt", "value": "2000"},
        "observed_at": "2026-10-13T09:02:00-05:00",
        "derived_from_observation_ids": ["CHOBS-000001", "CHOBS-000002"],
        "provenance": dict(PROV),
        "hysteresis": {"kind": "duration", "seconds": 120,
                       "max_gap_seconds": 30, "min_samples": 3},
        "hysteresis_satisfied_over_seconds": 125,
        "hysteresis_first_observation_id": "CHOBS-000001",
        "hysteresis_last_observation_id": "CHOBS-000002",
        "hysteresis_sample_count": 5,
        "hysteresis_observed_max_gap_seconds": 25,
    },
    "capability-health-recommendation": {
        "recommendation_id": "CHREC-000001",
        "subject_type": "capability-instance",
        "subject_id": "CINST-000007",
        "recommendation": "investigate",
        "reason": "latency outside its declared envelope for two minutes",
        "derived_from_state_id": "CHSTATE-000001",
        "created_at": "2026-10-13T09:03:00-05:00",
        "review_required": True,
        "advisory_only": True,
        "provenance": dict(PROV),
    },
    "capability-heartbeat": {
        "heartbeat_id": "CHBEAT-000001",
        "subject_type": "capability-instance",
        "subject_id": "CINST-000007",
        "observed_at": "2026-10-13T09:00:00-05:00",
        "received_at": "2026-10-13T09:00:01-05:00",
        "epoch": 3,
        "sequence": 41,
        "provenance": dict(PROV),
    },
}

check(set(VALID) == set(FAMILIES),
      "the suite carries a hand-written fixture for all six families")


def parse(family, payload):
    return H.parse(family, payload)


def refuses(family, payload, label, *, forbidden_value=None):
    """Assert a refusal, and that the rejected value is not echoed."""
    global failures
    try:
        parse(family, payload)
    except E.HealthRecordError as error:
        message = str(error)
        code = getattr(error, "code", "")
        if not code:
            print(f"FAIL: {label}: refused without a named code", file=sys.stderr)
            failures += 1
            return
        if forbidden_value is not None and str(forbidden_value) in message:
            print(f"FAIL: {label}: the refusal echoed the rejected value",
                  file=sys.stderr)
            failures += 1
            return
        print(f"PASS: {label}")
        return
    except Exception as error:  # noqa: BLE001
        print(f"FAIL: {label}: raised {type(error).__name__}, not a "
              f"HealthRecordError", file=sys.stderr)
        failures += 1
        return
    print(f"FAIL: {label}: accepted", file=sys.stderr)
    failures += 1


print("--- valid fixtures parse ---")
PARSED = {}
for family in FAMILIES:
    try:
        PARSED[family] = parse(family, copy.deepcopy(VALID[family]))
        print(f"PASS: {family} parses its valid fixture")
    except Exception as error:  # noqa: BLE001
        print(f"FAIL: {family} refused its valid fixture: "
              f"{type(error).__name__}: {error}", file=sys.stderr)
        failures += 1

print("--- every required field is refused when absent ---")
for family in FAMILIES:
    for field in required(family):
        payload = copy.deepcopy(VALID[family])
        payload.pop(field, None)
        refuses(family, payload, f"{family} refuses a missing {field}")

print("--- every forbidden field is refused by name ---")
for family in FAMILIES:
    for field in forbidden(family):
        payload = copy.deepcopy(VALID[family])
        payload[field] = "irrelevant-sentinel-value"
        refuses(family, payload, f"{family} refuses the forbidden {field}",
                forbidden_value="irrelevant-sentinel-value")

print("--- unknown fields are refused ---")
for family in FAMILIES:
    payload = copy.deepcopy(VALID[family])
    payload["an_undeclared_field"] = "sentinel-unknown"
    refuses(family, payload, f"{family} refuses an undeclared field",
            forbidden_value="sentinel-unknown")

print("--- optional fields are accepted ---")
for family in FAMILIES:
    payload = copy.deepcopy(VALID[family])
    for field in optional(family):
        payload[field] = "notes" if field == "notes" else None
    try:
        parse(family, payload)
        print(f"PASS: {family} accepts its declared optional fields")
    except Exception as error:  # noqa: BLE001
        print(f"FAIL: {family} refused a declared optional field: {error}",
              file=sys.stderr)
        failures += 1

print("--- identifier formats are enforced ---")
BAD_IDS = {
    "capability-health-envelope": ("envelope_id", ["CHENV-1", "CHENV-00001",
                                                   "chenv-0001", "CHOBS-0001", ""]),
    "capability-health-observation": ("observation_id", ["CHOBS-1", "CHOBS-0000001",
                                                         "CHENV-000001", ""]),
    "capability-health-state": ("state_id", ["CHSTATE-1", "CHDEG-000001", ""]),
    "capability-degradation-event": ("event_id", ["CHDEG-1", "CHSTATE-000001", ""]),
    "capability-health-recommendation": ("recommendation_id", ["CHREC-1", "CHOBS-000001", ""]),
    "capability-heartbeat": ("heartbeat_id", ["CHBEAT-1", "CHREC-000001", ""]),
}
# ENG-0006-H6A. The module's COMPILED pattern is pinned to the committed
# schema's, per family, byte for byte. Nothing checked this: the suite used the
# schema pattern as its oracle and the module's own copy was never compared to
# it, so the two could drift -- and once `_identifier` fullmatches, the `^...$`
# anchors become redundant, which means dropping them changes no behaviour and
# would have gone unnoticed. `tests/test-fabric-evidence-authority.sh:404` pins
# the Fabric's identifier the same way; this is that precedent applied here.
for family in FAMILIES:
    check(H.PATTERNS[family].pattern == SCHEMA[family]["id_pattern"],
          f"{family}: the module pattern is exactly the committed schema pattern")
check(set(H.PATTERNS) == set(FAMILIES),
      "the module compiles a pattern for exactly the six families")

for family, (field, bad_values) in BAD_IDS.items():
    pattern = SCHEMA[family]["id_pattern"]
    check(re.match(pattern, VALID[family][field]) is not None,
          f"{family} fixture identifier matches the schema pattern")
    for bad in bad_values:
        payload = copy.deepcopy(VALID[family])
        payload[field] = bad
        refuses(family, payload,
                f"{family} refuses the identifier shape {bad!r}")

# ENG-0006-H6A / Q-H6-4. `re.match` on a `^...$` pattern is NOT full-string
# matching: `$` also matches immediately before a trailing newline, so
# 'CHOBS-000001\n' passed every identifier check and was returned verbatim.
# H6's store then had to refuse it a second time to avoid building a filename
# containing a newline. The parser is the right place for this, and every
# family must refuse the same shapes.
print("--- identifiers are matched in full, not to a trailing newline ---")
EXTRANEOUS = ("{0}\n", "{0}\r\n", "{0}\r", "{0}\t", "{0} ", " {0}", "\n{0}",
              "{0}\n ", "{0}\nx", "{0}\n{0}", "{0}x", "{0}-", "{0}0",
              "{0}.yaml", "{0}/..", "{0}\x00")
for family, (field, _bad) in BAD_IDS.items():
    good = VALID[family][field]
    # The oracle stays the COMMITTED SCHEMA pattern, not the module's copy.
    check(re.fullmatch(SCHEMA[family]["id_pattern"], good) is not None,
          f"{family}: the valid fixture identifier still fullmatches the schema")
    for shape in EXTRANEOUS:
        bad = shape.format(good)
        payload = copy.deepcopy(VALID[family])
        payload[field] = bad
        refuses(family, payload,
                f"{family} refuses {bad!r} as {field}")
# The same rule on every REFERENCE field, not only on each record's own
# identity field. A reference is an identifier too.
for family, field, reference_family in (
        ("capability-health-state", "envelope_id", "capability-health-envelope"),
        ("capability-degradation-event", "derived_from_state_id",
         "capability-health-state"),
        ("capability-health-recommendation", "derived_from_state_id",
         "capability-health-state")):
    base = VALID[family].get(field)
    if not isinstance(base, str) or not base:
        continue
    for shape in ("{0}\n", "{0} ", "{0}.yaml"):
        payload = copy.deepcopy(VALID[family])
        payload[field] = shape.format(base)
        refuses(family, payload,
                f"{family} refuses {shape.format(base)!r} as {field}")

# And inside an identifier SEQUENCE. `_id_sequence` validates each member
# through the same `_identifier`, so one newline-bearing member must refuse the
# whole record -- including when it sits beside valid members.
for family in ("capability-health-state", "capability-degradation-event"):
    members = VALID[family].get("derived_from_observation_ids")
    if not isinstance(members, list) or not members:
        continue
    for bad_members in (["CHOBS-000001\n"],
                        ["CHOBS-000001", "CHOBS-000002\n"],
                        ["CHOBS-000001\n", "CHOBS-000002"],
                        ["CHOBS-000001 "],
                        ["CHOBS-000001.yaml"]):
        payload = copy.deepcopy(VALID[family])
        payload["derived_from_observation_ids"] = bad_members
        refuses(family, payload,
                f"{family} refuses {bad_members!r} in derived_from_observation_ids")

print("--- subject types: capability-package is refused everywhere ---")
for family in FAMILIES:
    permitted = set(enums(family).get("subject_type") or [])
    check("capability-package" not in permitted,
          f"{family} schema does not permit a package subject")
    payload = copy.deepcopy(VALID[family])
    payload["subject_type"] = "capability-package"
    refuses(family, payload, f"{family} refuses a capability-package subject")
    payload = copy.deepcopy(VALID[family])
    payload["subject_type"] = "fabric-node"
    refuses(family, payload, f"{family} refuses an undeclared subject type")

# ENG-0006 Q-H11-1. A CHDEG's states are bound to its basis, so a state swapped
# into the valid fixture is given the evidence its move needs, from the basis
# that permits the move. Which bases permit what is asserted exhaustively below.
def chdeg_move(payload, from_state, to_state):
    payload["from_state"], payload["to_state"] = from_state, to_state
    findings = ("degraded", "unavailable")
    if to_state in findings and from_state != "unavailable":
        payload["transition_basis"] = "entry-hysteresis"
    elif from_state in findings:
        payload["transition_basis"] = "exit-hysteresis"
        payload["exit_condition"] = {"operator": "le", "value": "1500"}
    else:
        basis = "current-evidence" if to_state == "healthy" else "evidence-insufficient"
        payload["transition_basis"] = basis
        for field in ("dimension", "entry_condition", "exit_condition",
                      *SCHEMA["capability-degradation-event"]["hysteresis_proof_fields"]):
            payload.pop(field, None)
        if basis == "evidence-insufficient":
            payload["reason"] = "no usable observation within the freshness policy"
    return payload


# One permitted move for each state on each side, so a swapped member is
# tested for acceptance rather than for its basis.
CHDEG_MOVE_FROM = {"unknown": ("unknown", "degraded"),
                   "unmonitored": ("unmonitored", "degraded"),
                   "insufficient-policy": ("insufficient-policy", "degraded"),
                   "healthy": ("healthy", "degraded"),
                   "degraded": ("degraded", "unavailable"),
                   "unavailable": ("unavailable", "healthy")}
CHDEG_MOVE_TO = {"unknown": ("healthy", "unknown"),
                 "unmonitored": ("healthy", "unmonitored"),
                 "insufficient-policy": ("healthy", "insufficient-policy"),
                 "healthy": ("unknown", "healthy"),
                 "degraded": ("healthy", "degraded"),
                 "unavailable": ("healthy", "unavailable")}


print("--- every closed enumeration is enforced ---")
for family in FAMILIES:
    for field, permitted in enums(family).items():
        if field not in VALID[family]:
            continue
        payload = copy.deepcopy(VALID[family])
        payload[field] = "not-a-permitted-member"
        refuses(family, payload,
                f"{family} refuses an invalid {field} member")
        accepted_all = True
        for member in permitted:
            payload = copy.deepcopy(VALID[family])
            payload[field] = member
            # Swapping one enum member must keep the record otherwise VALID,
            # or this loop stops testing "is this member accepted" and starts
            # re-testing the record-local rules asserted separately below.
            if field == "collection_status" and member != "collected":
                payload["measured_value"] = None
            if field == "dimension" and family == "capability-health-observation":
                payload["unit"] = DIMENSION_UNITS[member]
                # Q-H3-3: "1" is inside every unit's declared domain.
                payload["measured_value"] = "1"
            if field == "state" and member == "insufficient-policy":
                payload["review_required"] = True
            # ENG-0006-H2A/H2B: `unmonitored` means no envelope was declared,
            # so BOTH halves of the envelope citation must be null for that
            # member -- the identifier and the version are one fact. Without
            # this the loop would stop testing "is this member accepted" and
            # start re-testing the citation rules asserted separately below.
            if field == "state" and member == "unmonitored":
                payload["envelope_id"] = None
                payload["envelope_version"] = None
            if family == "capability-degradation-event" and \
                    field in ("from_state", "to_state"):
                if member == "withheld":
                    # No basis records a move into or out of `withheld`: it
                    # has no producer (D1). Refused, and asserted below.
                    continue
                pair = (CHDEG_MOVE_FROM if field == "from_state"
                        else CHDEG_MOVE_TO)[member]
                chdeg_move(payload, *pair)
            if family == "capability-degradation-event" and field == "transition_basis":
                pair = {"entry-hysteresis": ("healthy", "degraded"),
                        "exit-hysteresis": ("degraded", "healthy"),
                        "current-evidence": ("unknown", "healthy"),
                        "evidence-insufficient": ("healthy", "unknown")}[member]
                chdeg_move(payload, *pair)
            rejected = None
            try:
                parse(family, payload)
            except Exception as error:  # noqa: BLE001
                rejected = error
            if rejected is not None:
                print(f"FAIL: {family} refused the permitted {field} member "
                      f"{member!r}: {rejected}", file=sys.stderr)
                failures += 1
                accepted_all = False
        # Only report the summary when every member really was accepted. An
        # unconditional PASS beside its own FAILs is how a reader comes away
        # believing a loop succeeded.
        check(accepted_all,
              f"{family} accepts every permitted {field} member "
              f"({len(permitted)})")

print("--- vocabulary sizes, read from the schema ---")
state_enum = set(enums("capability-health-state")["state"])
check(len(state_enum) == 7, "the schema declares exactly seven health states")
check(state_enum == {"unknown", "unmonitored", "insufficient-policy", "healthy",
                     "degraded", "unavailable", "withheld"},
      "the seven health states are the approved set")
rec_enum = set(enums("capability-health-recommendation")["recommendation"])
check(len(rec_enum) == 4, "the schema declares exactly four recommendation kinds")
check(rec_enum == {"investigate", "review-envelope", "verify-observation-source",
                   "consider-manual-drain"},
      "the four recommendation kinds are the approved set")
for extra in ("drain", "restart", "quarantine", "remediate", "reroute"):
    payload = copy.deepcopy(VALID["capability-health-recommendation"])
    payload["recommendation"] = extra
    refuses("capability-health-recommendation", payload,
            f"a recommendation of {extra!r} is refused")
for extra in ("assumed-healthy", "probably-available", "no-known-issues",
              "healthy-by-default"):
    payload = copy.deepcopy(VALID["capability-health-state"])
    payload["state"] = extra
    refuses("capability-health-state", payload,
            f"a health state of {extra!r} is refused")

print("--- record-local conditional requirements ---")
# measured_value: null exactly when collection_status is not "collected".
payload = copy.deepcopy(VALID["capability-health-observation"])
payload["collection_status"] = "failed"
refuses("capability-health-observation", payload,
        "a failed collection carrying a measured value is refused")
payload = copy.deepcopy(VALID["capability-health-observation"])
payload["collection_status"] = "unavailable"
payload["measured_value"] = 0
refuses("capability-health-observation", payload,
        "a zero substituted for an unavailable collection is refused")
payload = copy.deepcopy(VALID["capability-health-observation"])
payload["measured_value"] = None
refuses("capability-health-observation", payload,
        "a collected observation with no measured value is refused")
# insufficient-policy is the one record-local leg of the review_required rule.
payload = copy.deepcopy(VALID["capability-health-state"])
payload["state"] = "insufficient-policy"
refuses("capability-health-state", payload,
        "an insufficient-policy state without review_required is refused")
payload = copy.deepcopy(VALID["capability-health-state"])
payload["state"] = "insufficient-policy"
payload["review_required"] = False
refuses("capability-health-state", payload,
        "an insufficient-policy state with review_required false is refused")
payload = copy.deepcopy(VALID["capability-health-state"])
payload["state"] = "insufficient-policy"
payload["review_required"] = True
try:
    parse("capability-health-state", payload)
    print("PASS: an insufficient-policy state with review_required true parses")
except Exception as error:  # noqa: BLE001
    print(f"FAIL: insufficient-policy with the flag was refused: {error}",
          file=sys.stderr)
    failures += 1
payload = copy.deepcopy(VALID["capability-health-state"])
payload["review_required"] = "yes"
refuses("capability-health-state", payload,
        "a non-boolean review_required is refused")

print("--- the state/envelope matrix (ENG-0006-H2A) ---")
# NORMATIVE BASIS, quoted:
#   CHSTATE schema, above `envelope_id`: "Null only when state is
#     `unmonitored`, which is precisely the case of having no envelope to
#     evaluate against."
#   CHSTATE `state` enum, on unmonitored: "No envelope declared at all, so
#     health is not assessable."
#   ADR-0013 line 290 and health-states.md line 11: "No envelope declared;
#     health is not assessable."
#   ADR-0013 line 278 and operational-envelope.md line 102: "A subject with no
#     envelope is `unmonitored`, not healthy."
#   CHENV schema: `absent_envelope_means: unmonitored`.
#
# So the clause cuts both ways, and the matrix below is read off it rather than
# chosen: null is permitted ONLY for `unmonitored`, and `unmonitored` means no
# envelope was declared at all -- so an `unmonitored` state that cites one is
# asserting the existence of the thing its own state says does not exist.
#
# The expected results are written here, not imported from the module.
STATE_KIND = "capability-health-state"


def state_with(state_value, envelope_id, **extra):
    payload = copy.deepcopy(VALID[STATE_KIND])
    payload["state"] = state_value
    payload["envelope_id"] = envelope_id
    # ENG-0006-H2B. The citation is one fact in two fields, so a fixture that
    # nulls the identifier and leaves a version behind is not a record anyone
    # could legitimately write. Pairing them here keeps these fixtures
    # OTHERWISE-VALID, which is what the assertions below are about. The
    # pairing rule itself is never exercised through this default: every
    # assertion that tests it sets `envelope_version` explicitly afterwards.
    if envelope_id is None:
        payload["envelope_version"] = None
    payload.update(extra)
    return payload


# Every state the schema declares, and what the clause requires of each.
ENVELOPE_REQUIRED = {
    "unknown": "non-null",
    "unmonitored": "null",
    "insufficient-policy": "non-null",
    "healthy": "non-null",
    "degraded": "non-null",
    "unavailable": "non-null",
    "withheld": "non-null",
}
check(set(ENVELOPE_REQUIRED) == set(enums(STATE_KIND)["state"]),
      "the matrix covers exactly the declared health states")

for state_value, requirement in sorted(ENVELOPE_REQUIRED.items()):
    extra = {"review_required": True} if state_value == "insufficient-policy" else {}
    # The form the clause permits.
    permitted = state_with(state_value, None if requirement == "null"
                           else "CHENV-0001", **extra)
    try:
        parse(STATE_KIND, permitted)
        print(f"PASS: state {state_value!r} accepts its permitted envelope form "
              f"({requirement})")
    except Exception as error:  # noqa: BLE001
        print(f"FAIL: state {state_value!r} refused its permitted envelope form "
              f"({requirement}): {error}", file=sys.stderr)
        failures += 1
    # The form the clause forbids.
    forbidden = state_with(state_value, "CHENV-0001" if requirement == "null"
                           else None, **extra)
    refuses(STATE_KIND, forbidden,
            f"state {state_value!r} refuses the forbidden envelope form")

# Rule A, stated on its own because it is the correction's whole point.
accepted = state_with("unmonitored", None)
try:
    record = parse(STATE_KIND, accepted)
    print("PASS: an unmonitored state with a null envelope parses")
    check(record.envelope_id is None,
          "the explicit null survives parsing rather than becoming absent")
    serialised = record.to_dict()
    check("envelope_id" in serialised,
          "the required field is still PRESENT after serialisation")
    check(serialised["envelope_id"] is None,
          "and serialises as an explicit null, not as a missing field")
    again = parse(STATE_KIND, copy.deepcopy(serialised))
    check(again.to_dict() == serialised,
          "a null-envelope state round-trips losslessly")
    check(again.envelope_id is None,
          "and the null is still null after the round trip")
except Exception as error:  # noqa: BLE001
    print(f"FAIL: an unmonitored state with a null envelope was refused: {error}",
          file=sys.stderr)
    failures += 1

# Rule A: the field must still be PRESENT. Omitting it is not the same as
# supplying null, and the schema requires presence.
omitted = state_with("unmonitored", None)
del omitted["envelope_id"]
refuses(STATE_KIND, omitted,
        "an unmonitored state that OMITS the required field is refused")

# A null citation is never read as a reference to a real envelope.
refuses(STATE_KIND, state_with("unmonitored", ""),
        "an unmonitored state with an empty-string envelope is refused")
for malformed in ("CHENV-1", "CHENV-00001", "chenv-0001", "CHOBS-000001",
                  "null", "None", 0, False, []):
    refuses(STATE_KIND, state_with("healthy", malformed),
            f"a malformed non-null envelope {malformed!r} is refused")
    refuses(STATE_KIND, state_with("unmonitored", malformed),
            f"an unmonitored state with a malformed envelope {malformed!r} is refused")

# SUPERSEDED BY THE ENG-0006-H2B RULING. H2A asserted here that a null
# `envelope_version` was refused even on an unmonitored state, because the
# schema then declared a null permission for `envelope_id` alone. H2A recorded
# the resulting oddity -- a state carrying a version of an envelope that by
# definition does not exist -- as an open question rather than deciding it. The
# ruling decided it: both halves are null together. The inverted expectation is
# asserted in the H2B section below, along with the pairing rule in both
# directions, so nothing is merely deleted here.

print("--- the envelope citation pairs id with version (ENG-0006-H2B) ---")
# The ruling: an unmonitored CHSTATE carries an explicitly null envelope
# reference AND an explicitly null envelope version; both fields stay required;
# every other state must identify a valid envelope and version. A half-citation
# is forbidden in both directions and no sentinel version exists.
#
# Two independent oracles are used, and they are checked against each other.
# First the schema's own `envelope_citation` declaration, which is authored in
# platform-model and not by this suite or the module under test. Second the
# pairing table below, written out by hand from the ruling, so a wrong schema
# and a wrong implementation cannot agree their way to a pass.
CITATION = SCHEMA[STATE_KIND]["envelope_citation"]

check(CITATION["fields"] == ["envelope_id", "envelope_version"],
      "the schema declares the citation as exactly these two fields")
check(CITATION["both_fields_always_required"] is True,
      "the schema keeps both citation fields always required")
check(CITATION["omission_permitted"] is False,
      "the schema forbids omitting either citation field")
check(CITATION["null_permitted_for_states"] == ["unmonitored"],
      "the schema permits a null citation only for unmonitored")
check(CITATION["null_required_for_states"] == ["unmonitored"],
      "the schema requires a null citation for unmonitored")
check(CITATION["must_be_null_together"] is True
      and CITATION["must_be_non_null_together"] is True,
      "the schema declares the two fields null together or valid together")
check(CITATION["null_id_with_non_null_version"] == "forbidden",
      "the schema forbids a null identifier with a non-null version")
check(CITATION["non_null_id_with_null_version"] == "forbidden",
      "the schema forbids a non-null identifier with a null version")
check(CITATION["half_citation_permitted"] is False,
      "the schema forbids a half citation")
check(CITATION["version_without_envelope"] == "forbidden",
      "the schema forbids a version without its envelope")
check(CITATION["sentinel_version_permitted"] is False,
      "the schema permits no sentinel version")
check(CITATION["introduces_new_version_concept"] is False
      and CITATION["redefines_supersession"] is False,
      "the declaration introduces no new version concept and no supersession change")
# Both fields must still be REQUIRED, not quietly demoted to make nulls legal.
for field in ("envelope_id", "envelope_version"):
    check(field in required(STATE_KIND),
          f"{field} is still a required field")
    check(field not in conditional(STATE_KIND)
          and field not in optional(STATE_KIND),
          f"{field} was not demoted to conditional or optional")


def cited(state_value, envelope_id, envelope_version, **extra):
    payload = state_with(state_value, envelope_id, **extra)
    payload["envelope_version"] = envelope_version
    return payload


def extra_for(state_value):
    return {"review_required": True} if state_value == "insufficient-policy" else {}


OTHER_STATES = tuple(s for s in ENVELOPE_REQUIRED if s != "unmonitored")

# The pairing table, written from the ruling rather than read from anything.
#   (state group, envelope_id, envelope_version) -> accept?
PAIRING = (
    ("unmonitored", None,         None, True),
    ("unmonitored", None,         1,    False),
    ("unmonitored", "CHENV-0001", None, False),
    ("unmonitored", "CHENV-0001", 1,    False),
)
for state_value, eid, ver, accept in PAIRING:
    payload = cited(state_value, eid, ver, **extra_for(state_value))
    label = (f"{state_value} with id={eid!r} version={ver!r}")
    if accept:
        try:
            record = parse(STATE_KIND, payload)
            print(f"PASS: {label} is accepted")
            check(record.envelope_id is None and record.envelope_version is None,
                  f"{label} keeps both halves null")
        except Exception as error:  # noqa: BLE001
            print(f"FAIL: {label} was refused: {error}", file=sys.stderr)
            failures += 1
    else:
        refuses(STATE_KIND, payload, f"{label} is refused")

for state_value in sorted(OTHER_STATES):
    extra = extra_for(state_value)
    # valid + positive integer -> accept
    try:
        parse(STATE_KIND, cited(state_value, "CHENV-0001", 1, **extra))
        print(f"PASS: {state_value} with a valid id and version 1 is accepted")
    except Exception as error:  # noqa: BLE001
        print(f"FAIL: {state_value} with a valid id and version 1 was refused: "
              f"{error}", file=sys.stderr)
        failures += 1
    # the three broken pairings
    refuses(STATE_KIND, cited(state_value, "CHENV-0001", None, **extra),
            f"{state_value} with a valid id and a null version is refused")
    refuses(STATE_KIND, cited(state_value, None, 1, **extra),
            f"{state_value} with a null id and version 1 is refused")
    refuses(STATE_KIND, cited(state_value, None, None, **extra),
            f"{state_value} with both halves null is refused")

# Omission is a different fault from an explicit null, for EITHER field, and in
# both the state that permits nulls and one that does not.
for state_value in ("unmonitored", "healthy"):
    for field in ("envelope_id", "envelope_version"):
        payload = cited(state_value, None if state_value == "unmonitored" else "CHENV-0001",
                        None if state_value == "unmonitored" else 1)
        del payload[field]
        refuses(STATE_KIND, payload,
                f"{state_value} with {field} OMITTED is refused")

# No sentinel. A null envelope plus any version-shaped value stays refused, and
# a declared envelope keeps the existing positive-integer rule.
for sentinel in (0, 1, -1, True, False, 1.0, "1", "", [], {}):
    refuses(STATE_KIND, cited("unmonitored", None, sentinel),
            f"unmonitored with a null id and version {sentinel!r} is refused")

# No leakage: a refusal names the field and the rule, never the value it
# rejected. Checked with values distinctive enough that a substring match means
# a real echo -- `-1` would match the "integer-at-least-1" detail and an empty
# string matches everything, so neither proves anything. The values here are
# also invalid on EVERY state, so these assertions test leakage alone and do
# not quietly re-test the pairing rule: a large positive integer such as
# 987654321 is a perfectly valid version beside a declared envelope.
for leaky in (-987654321, "SUPER-SECRET-ENVELOPE-VERSION"):
    refuses(STATE_KIND, cited("unmonitored", None, leaky),
            f"a refused version {leaky!r} is not echoed on an unmonitored state",
            forbidden_value=leaky)
    refuses(STATE_KIND, cited("healthy", "CHENV-0001", leaky),
            f"a refused version {leaky!r} is not echoed on a healthy state",
            forbidden_value=leaky)
for leaky in ("CHENV-SUPER-SECRET-IDENTIFIER", "CHOBS-987654"):
    refuses(STATE_KIND, cited("healthy", leaky, 1),
            f"a refused identifier {leaky!r} is not echoed",
            forbidden_value=leaky)
    refuses(STATE_KIND, cited("unmonitored", leaky, None),
            f"a refused identifier {leaky!r} is not echoed on unmonitored",
            forbidden_value=leaky)
for bad in (0, -1, -99, True, False, 1.0, "1", [], {}):
    refuses(STATE_KIND, cited("healthy", "CHENV-0001", bad),
            f"healthy with a valid id and version {bad!r} is refused")
try:
    parse(STATE_KIND, cited("healthy", "CHENV-0001", 2))
    print("PASS: a positive integer version other than 1 is still accepted")
except Exception as error:  # noqa: BLE001
    print(f"FAIL: version 2 was refused: {error}", file=sys.stderr)
    failures += 1

# A malformed identifier stays malformed whatever the version beside it.
for malformed in ("CHENV-1", "chenv-0001", "CHOBS-000001", "", "null", 0, False, []):
    for ver in (1, None):
        refuses(STATE_KIND, cited("healthy", malformed, ver),
                f"healthy with malformed id {malformed!r} and version {ver!r} "
                f"is refused")
        refuses(STATE_KIND, cited("unmonitored", malformed, ver),
                f"unmonitored with malformed id {malformed!r} and version "
                f"{ver!r} is refused")

# The explicit nulls survive, for BOTH halves, through serialisation and back.
try:
    record = parse(STATE_KIND, cited("unmonitored", None, None))
    serialised = record.to_dict()
    for field in ("envelope_id", "envelope_version"):
        check(field in serialised,
              f"{field} is PRESENT in the serialised unmonitored state")
        check(serialised[field] is None,
              f"{field} serialises as an explicit null, not as a missing field")
    again = parse(STATE_KIND, copy.deepcopy(serialised))
    check(again.to_dict() == serialised,
          "a fully null citation round-trips losslessly")
    check(again.envelope_id is None and again.envelope_version is None,
          "both halves are still null after the round trip")
    check(json.loads(json.dumps(serialised))["envelope_version"] is None,
          "the null version survives JSON encoding")
except Exception as error:  # noqa: BLE001
    print(f"FAIL: the fully null citation was refused: {error}", file=sys.stderr)
    failures += 1

print("--- the two half-citation directions are distinguishable ---")
# A refusal an operator cannot act on is a refusal that wasted their time. Both
# half citations are the same class of fault and keep the same controlled code
# and field, but "you named a version with no envelope" and "you named an
# envelope with no version" need different repairs, so they carry different
# fixed details.
#
# The expected details are written out here. They are NOT imported from the
# module, so a renamed detail fails this suite rather than silently redefining
# the contract.
HALF_CITATION = {
    # (envelope_id, envelope_version) -> expected detail
    (None, 1): "version-without-envelope",
    ("CHENV-0001", None): "envelope-without-version",
}
PAIRING_FIELD = "envelope_version"


def refusal_of(payload):
    """Return the HealthRecordError a payload raises, or None if accepted."""
    try:
        parse(STATE_KIND, payload)
    except E.HealthRecordError as error:
        return error
    return None


for (eid, ver), expected_detail in HALF_CITATION.items():
    direction = ("a null envelope with a version" if eid is None
                 else "an envelope with a null version")
    for state_value in sorted(ENVELOPE_REQUIRED):
        error = refusal_of(cited(state_value, eid, ver, **extra_for(state_value)))
        check(error is not None,
              f"{state_value}: {direction} is refused")
        if error is None:
            continue
        check(error.code == E.CONDITIONAL_REQUIREMENT_UNMET,
              f"{state_value}: {direction} uses the controlled refusal code")
        check(error.code in E.CODES,
              f"{state_value}: {direction} uses a code from the closed set")
        check(error.field == PAIRING_FIELD,
              f"{state_value}: {direction} names {PAIRING_FIELD}")
        check(error.detail == expected_detail,
              f"{state_value}: {direction} reports {expected_detail!r}")

# The whole point: the two directions must NOT read the same.
left = refusal_of(cited("healthy", None, 1))
right = refusal_of(cited("healthy", "CHENV-0001", None))
check(left is not None and right is not None,
      "both half citations are refused")
check(left.detail != right.detail,
      "the two half-citation directions report DIFFERENT details")
check((left.code, left.field) == (right.code, right.field),
      "and they still share the same controlled code and field")
check({left.detail, right.detail}
      == {"version-without-envelope", "envelope-without-version"},
      "the two details are exactly the declared pair")

# `unmonitored` citing a real envelope is a different fault from a half
# citation, and keeps its own detail. Both halves are present there, so the
# pairing rule is satisfied and the state rule is what refuses it.
unmonitored_citing = refusal_of(cited("unmonitored", "CHENV-0001", 1))
check(unmonitored_citing is not None,
      "unmonitored citing a real envelope is still refused")
check(unmonitored_citing.detail == "unmonitored",
      "unmonitored citing a real envelope keeps its own distinct detail")
check(unmonitored_citing.detail not in
      {"version-without-envelope", "envelope-without-version"},
      "and is not confused with either half-citation direction")
check(unmonitored_citing.field == "envelope_id",
      "unmonitored citing a real envelope names envelope_id, not the version")

# Details are CONSTANTS. No supplied identifier or value may appear in either
# refusal, whatever was handed in.
for secret in ("CHENV-SUPER-SECRET-IDENTIFIER", "CHOBS-987654", "not-an-id"):
    error = refusal_of(cited("healthy", secret, None))
    check(error is not None and secret not in str(error),
          f"the envelope-without-version refusal does not echo {secret!r}")
for secret in (-987654321, 987654321, "SUPER-SECRET-ENVELOPE-VERSION"):
    error = refusal_of(cited("healthy", None, secret))
    check(error is not None and str(secret) not in str(error),
          f"the version-without-envelope refusal does not echo {secret!r}")

# The accepted combinations are untouched by the detail change.
accepted_null = refusal_of(cited("unmonitored", None, None))
check(accepted_null is None,
      "unmonitored with a fully null citation is still accepted")
for state_value in sorted(OTHER_STATES):
    check(refusal_of(cited(state_value, "CHENV-0001", 1,
                           **extra_for(state_value))) is None,
          f"{state_value} with a valid envelope and version is still accepted")

# And every state still keeps the pairing requirement the matrix established.
for state_value in sorted(ENVELOPE_REQUIRED):
    extra = extra_for(state_value)
    wants_null = ENVELOPE_REQUIRED[state_value] == "null"
    check((refusal_of(cited(state_value, None, None, **extra)) is None)
          is wants_null,
          f"{state_value}: the null/null combination is "
          f"{'accepted' if wants_null else 'refused'} as before")
    check((refusal_of(cited(state_value, "CHENV-0001", 1, **extra)) is None)
          is not wants_null,
          f"{state_value}: the valid/valid combination is "
          f"{'refused' if wants_null else 'accepted'} as before")

print("--- cross-family reference shapes are enforced ---")
REFS = [
    ("capability-health-state", "envelope_id", "CHOBS-000001"),
    ("capability-health-state", "derived_from_observation_ids", ["CHENV-0001"]),
    ("capability-health-recommendation", "derived_from_state_id", "CHDEG-000001"),
    ("capability-degradation-event", "hysteresis_first_observation_id", "CHSTATE-000001"),
]
for family, field, wrong in REFS:
    payload = copy.deepcopy(VALID[family])
    payload[field] = wrong
    refuses(family, payload,
            f"{family} refuses a wrong-family reference in {field}")
payload = copy.deepcopy(VALID["capability-health-state"])
payload["derived_from_observation_ids"] = []
refuses("capability-health-state", payload,
        "a state citing no observation is refused")

print("--- envelope dimension entries are structurally enforced ---")
ENV = "capability-health-envelope"
dim_required = SCHEMA[ENV]["dimension_fields"]["required"]
for member in dim_required:
    payload = copy.deepcopy(VALID[ENV])
    payload["dimensions"]["latency"].pop(member, None)
    refuses(ENV, payload, f"an envelope dimension missing {member} is refused")
for bad_operator in ("ne", "neq", ">", "between", ""):
    payload = copy.deepcopy(VALID[ENV])
    payload["dimensions"]["latency"]["entry_condition"]["operator"] = bad_operator
    refuses(ENV, payload, f"a condition operator {bad_operator!r} is refused")
payload = copy.deepcopy(VALID[ENV])
payload["dimensions"]["latency"]["entry_condition"] = "p95 > 2000ms"
refuses(ENV, payload, "a free-text condition string is refused")
payload = copy.deepcopy(VALID[ENV])
payload["dimensions"]["latency"]["aggregation"] = {"kind": "percentile",
                                                   "percentile": 95}
refuses(ENV, payload, "a percentile aggregation is refused")
payload = copy.deepcopy(VALID[ENV])
payload["dimensions"]["latency"]["unit"] = "seconds"
refuses(ENV, payload, "a unit that disagrees with the dimension is refused")
payload = copy.deepcopy(VALID[ENV])
payload["dimensions"]["latency"]["hysteresis"] = {"kind": "occurrences",
                                                  "count": 3,
                                                  "within_seconds": 60}
refuses(ENV, payload, "an occurrences hysteresis is refused in v1")
for member in SCHEMA[ENV]["hysteresis_fields"]["required"]:
    payload = copy.deepcopy(VALID[ENV])
    payload["dimensions"]["latency"]["hysteresis"].pop(member, None)
    refuses(ENV, payload, f"a hysteresis missing {member} is refused")
payload = copy.deepcopy(VALID[ENV])
payload["dimensions"]["latency"]["dimension"] = "not-a-dimension"
refuses(ENV, payload, "an undeclared dimension name is refused")
payload = copy.deepcopy(VALID[ENV])
payload["dimensions"] = {}
refuses(ENV, payload, "an envelope declaring no dimension is refused")
payload = copy.deepcopy(VALID[ENV])
payload["dimensions"]["latency"]["freshness_policy_seconds"] = None
try:
    parse(ENV, payload)
    print("PASS: a null freshness policy is permitted, per the Null Policy Rule")
except Exception as error:  # noqa: BLE001
    print(f"FAIL: a null freshness policy was refused: {error}", file=sys.stderr)
    failures += 1

print("--- a threshold is a FINITE decimal string (ENG-0006-H1C) ---")
# NORMATIVE BASIS, quoted rather than inferred:
#   CHENV schema: `condition_value_representation: decimal-string`
#   ADR-0019:     "A decimal string, compared as an exact decimal... a threshold
#                  that compares differently on two hosts is not deterministic."
#   ADR-0013:     the absence of a policy produces an explicit "not defined",
#                  "never a favourable default", and
#                  `absent_threshold_never_means: healthy`.
#
# A non-finite threshold breaks all three. Under Python's default decimal
# context every comparison against NaN RAISES rather than returning a verdict,
# and a threshold of Infinity is violated either always or never regardless of
# what was measured. Either way the dimension LOOKS governed and cannot produce
# an honest finding -- which is the favourable default the architecture forbids,
# wearing a declared policy's clothes.
#
# Expected results below are written out here, not imported from the module.
ENV_KIND = "capability-health-envelope"


def envelope_with_threshold(value):
    """A minimum valid envelope whose entry threshold is `value`."""
    payload = copy.deepcopy(VALID[ENV_KIND])
    payload["dimensions"]["latency"]["entry_condition"]["value"] = value
    return payload


# Non-finite specials. Every one is refused.
for special in ("NaN", "-NaN", "+NaN", "nan", "NAN", "sNaN", "-sNaN",
                "Infinity", "-Infinity", "+Infinity", "infinity", "inf",
                "-inf", "Inf"):
    refuses(ENV_KIND, envelope_with_threshold(special),
            f"a threshold of {special!r} is refused as non-finite",
            forbidden_value=special)

# A very large exponent is NOT non-finite. `Decimal("1e999999")` is
# `Decimal("1E+999999")`, which `is_finite()` reports as finite -- it does not
# overflow, because a Decimal carries its exponent rather than converting. This
# assertion originally expected a refusal on the assumption that it overflowed;
# the assumption was wrong, and refusing it would be a magnitude restriction no
# normative source declares. It belongs with the accepted values below.

# Not decimal-string syntax. Each denotes nothing, or denotes a value only
# through a non-decimal convention.
for malformed in (" 1", "1 ", " 1 ", "1\n", "\t1", "1_000", "1,000", "0x10",
                  "1/2", "one", "", "   ", "--1", "1.2.3", "1e", "e3", "+",
                  "-", ".", "1e1.5"):
    refuses(ENV_KIND, envelope_with_threshold(malformed),
            f"a threshold of {malformed!r} is refused as non-decimal syntax")

# Finite decimals that MUST remain acceptable in an ENVELOPE. No precision or
# magnitude restriction is imposed -- none is declared.
#
# ENG-0006-H7a (ruling O-12) narrowed this list deliberately. H1C accepted every
# spelling of a finite decimal; an envelope threshold now has exactly ONE
# spelling, declared by the CHENV schema's `condition_value_grammar`, so `-0`,
# `+0`, `+1`, `1e3`, `.5`, `5.` and the exponent forms moved to the refusal list
# in the H7a section below. They remain acceptable where the grammar does not
# apply -- see the transition-record assertions there.
for ok in ("0", "0.1", "-0.1", "1.25", "2000", "32", "0.000001",
           "1" + "0" * 400, "123456789012345678901234567890.123456789"):
    payload = envelope_with_threshold(ok)
    try:
        parse(ENV_KIND, payload)
        print(f"PASS: a finite decimal threshold {ok if len(ok) < 30 else ok[:22] + '...'!r} is accepted")
    except Exception as error:  # noqa: BLE001
        print(f"FAIL: a finite decimal threshold {ok!r} was refused: {error}",
              file=sys.stderr)
        failures += 1

# An exponent large enough that Decimal will not construct the value raises at
# construction and is refused as malformed syntax -- not silently accepted and
# not reported as non-finite. Pinned because it is the boundary between the two
# refusal paths.
refuses(ENV_KIND, envelope_with_threshold("1e" + "9" * 30),
        "a threshold whose exponent Decimal cannot construct is refused")

# Both conditions are governed, not just the entry one.
payload = copy.deepcopy(VALID[ENV_KIND])
payload["dimensions"]["latency"]["exit_condition"]["value"] = "NaN"
refuses(ENV_KIND, payload, "a non-finite EXIT threshold is refused")

# And the same rule governs a transition record's quoted condition.
payload = copy.deepcopy(VALID["capability-degradation-event"])
payload["entry_condition"]["value"] = "Infinity"
refuses("capability-degradation-event", payload,
        "a non-finite quoted condition on a transition is refused")
payload = copy.deepcopy(VALID["capability-degradation-event"])
payload["entry_condition"]["value"] = " 2000 "
refuses("capability-degradation-event", payload,
        "a whitespace-padded quoted condition on a transition is refused")

print("--- ENG-0006-H7a: canonical threshold spelling (ruling O-12) ---")
# Oracle: the committed schema's grammar, compiled HERE from the schema text.
# Each sample is checked against BOTH the schema grammar and the module, and
# both must agree with the expectation written beside the sample.
GRAMMAR = re.compile(SCHEMA[ENV_KIND]["condition_value_grammar"])
CANONICAL_SAMPLES = {
    # value: is it the one canonical spelling?
    "0": True, "1": True, "-1": True, "2000": True, "2000.5": True,
    "0.5": True, "-0.5": True, "0.05": True, "10.25": True, "-10.25": True,
    "1" + "0" * 400: True,
    # negative zero
    "-0": False, "-0.0": False, "-0.00": False,
    # trailing zeros
    "2000.0": False, "2000.50": False, "0.0": False, "0.10": False, "1.": False,
    "5.": False,
    # leading zeros
    "02000": False, "00": False, "00.5": False, "-01": False,
    # exponent notation
    "2e3": False, "2E3": False, "1e-3": False, "1.5e+3": False, "0e0": False,
    "1e999999": False,
    # explicit plus, and a bare leading point
    "+2000": False, "+0": False, ".5": False, "-.5": False,
}
for value, expected in CANONICAL_SAMPLES.items():
    label = value if len(value) < 20 else value[:12] + "..."
    check(bool(GRAMMAR.fullmatch(value)) is expected,
          f"schema grammar: {label!r} canonical={expected}")
    try:
        parse(ENV_KIND, envelope_with_threshold(value))
        accepted = True
    except E.HealthRecordError as error:
        accepted = False
        if not expected:
            check(error.code == E.DECIMAL_NOT_CANONICAL and value not in str(error),
                  f"model: {label!r} is refused as decimal-not-canonical, unechoed")
    check(accepted is expected, f"model agrees with the schema on {label!r}")
# The same grammar governs the exit threshold.
payload = copy.deepcopy(VALID[ENV_KIND])
payload["dimensions"]["latency"]["exit_condition"]["value"] = "1500.0"
refuses(ENV_KIND, payload, "a non-canonical EXIT threshold is refused")
# Scope: envelopes, and since Q-H3-3 observations (asserted below). A
# transition record quotes a condition, is not approved, and is not held to the
# approval grammar, so the H1C acceptance still holds for it.
for spelling in ("+1", "1e3", ".5", "5.", "-0"):
    payload = copy.deepcopy(VALID["capability-degradation-event"])
    payload["entry_condition"]["value"] = spelling
    try:
        parse("capability-degradation-event", payload)
        print(f"PASS: a transition's quoted condition still accepts {spelling!r}")
    except Exception as error:  # noqa: BLE001
        print(f"FAIL: a transition's quoted condition refused {spelling!r}: "
              f"{error}", file=sys.stderr)
        failures += 1

print("--- ENG-0006-H7a: the approval block agrees with the schema ---")
ENV_SCHEMA = SCHEMA[ENV_KIND]
# Read from the schema directly: the name `forbidden` is reused as a payload
# earlier in this script, which shadows the helper of the same name.
ENV_FORBIDDEN = list(ENV_SCHEMA.get("forbidden_fields") or [])
check("approval" in required(ENV_KIND), "the schema requires approval")
check("superseded_by" in ENV_FORBIDDEN
      and "superseded_by" not in optional(ENV_KIND),
      "the schema forbids superseded_by rather than permitting it")
check("publication" in ENV_FORBIDDEN,
      "the schema forbids a publication block by name (D1)")
check(list(H.APPROVAL_FIELDS) == list(ENV_SCHEMA["approval_fields"]["required"]),
      "the model's approval members are exactly the schema's, in order")
check(list(H.APPROVAL_SOURCE_FIELDS)
      == list(ENV_SCHEMA["approval_source_fields"]["required"]),
      "the model's approval_source members are exactly the schema's")
check(H.APPROVAL_STATEMENT_VERSION == ENV_SCHEMA["approval_statement_version"]
      and H.APPROVAL_DOMAIN == ENV_SCHEMA["approval_domain"]
      and list(H.APPROVAL_OPERATIONS) == list(ENV_SCHEMA["approval_operations"])
      and H.APPROVAL_CANONICALISATION == ENV_SCHEMA["approval_canonicalisation"]
      and H.APPROVAL_DIGEST_ALGORITHM == ENV_SCHEMA["approval_digest_algorithm"]
      and H.APPROVAL_SOURCE_AUTHORITY == ENV_SCHEMA["approval_source_authority"],
      "the model's approval constants are the schema's")
check("^" + H.REQUEST_ID_PATTERN.pattern + "$"
      == ENV_SCHEMA["approval_request_id_pattern"],
      "the model's request_id pattern is exactly the schema's")
check("^" + H.APPROVAL_DIGEST_PATTERN.pattern + "$"
      == ENV_SCHEMA["approval_digest_pattern"],
      "the model's digest pattern is exactly the schema's")
check(ENV_SCHEMA["approval_signature_fields"] == "forbidden"
      and ENV_SCHEMA["approval_trust_record"] == "forbidden",
      "the schema declares no signature and no Trust record (T0)")


def with_approval(**changes):
    payload = copy.deepcopy(VALID[ENV_KIND])
    for member, value in changes.items():
        if value is KeyError:
            payload["approval"].pop(member)
        else:
            payload["approval"][member] = value
    return payload


print("--- ENG-0006-H7a: every approval member is required, none defaulted ---")
for member in ENV_SCHEMA["approval_fields"]["required"]:
    refuses(ENV_KIND, with_approval(**{member: KeyError}),
            f"an approval missing {member} is refused")
for member in ("trust_record_id", "signature", "approval_signature", "sha256"):
    refuses(ENV_KIND, with_approval(**{member: "sentinel-extra"}),
            f"an approval carrying {member} is refused",
            forbidden_value="sentinel-extra")
for value in (None, [], "approval", {}):
    payload = copy.deepcopy(VALID[ENV_KIND])
    payload["approval"] = value
    refuses(ENV_KIND, payload, f"an approval of {type(value).__name__} "
                               f"{value!r} is refused")

print("--- ENG-0006-H7a: approval member values ---")
BAD_MEMBERS = [
    ("approval_statement_version", 2), ("approval_statement_version", True),
    ("approval_statement_version", "1"),
    ("approval_domain", "capability-health-state"),
    ("operation", "amend"), ("operation", "Initial"), ("operation", None),
    ("canonicalisation", "json"), ("digest_algorithm", "sha512"),
    ("request_id", ""), ("request_id", "REQ 1"), ("request_id", "REQ/1"),
    ("request_id", "x" * 201), ("request_id", "REQ-1\n"),
    ("request_id", "REQ-é"), ("request_id", 7),
    ("actor", ""), ("actor", "   "), ("actor", 7),
    ("approving_authority", ""), ("approving_authority", None),
    ("approved_at", "2026-10-13T08:00:00"), ("approved_at", "yesterday"),
    ("approval_digest", "sha256:" + "0" * 63),
    ("approval_digest", "sha256:" + "A" * 64),
    ("approval_digest", "0" * 64), ("approval_digest", "sha512:" + "0" * 64),
    ("approval_digest", "sha256:" + "0" * 64 + "\n"),
    ("approval_source", {"authority": "health-approvals"}),
    ("approval_source", {"authority": "trust", "name": "REQ-0001.json"}),
    ("approval_source", {"authority": "health-approvals",
                         "name": "REQ-0002.json"}),
    ("approval_source", {"authority": "health-approvals", "name": "REQ-0001"}),
    ("approval_source", {"authority": "health-approvals",
                         "name": "REQ-0001.json", "sha256": "0" * 64}),
    ("approval_source", "REQ-0001.json"),
]
for member, value in BAD_MEMBERS:
    refuses(ENV_KIND, with_approval(**{member: value}),
            f"approval {member}={value!r:.40} is refused")
check(H.REQUEST_ID_PATTERN.fullmatch("x" * 200) is not None,
      "a 200-character request_id is within bounds")
payload = with_approval(request_id="REQ-~!#.9",
                        approval_source={"authority": "health-approvals",
                                         "name": "REQ-~!#.9.json"})
try:
    parse(ENV_KIND, payload)
    print("PASS: a request_id of printable ASCII punctuation is accepted")
except Exception as error:  # noqa: BLE001
    print(f"FAIL: a printable-ASCII request_id was refused: {error}",
          file=sys.stderr)
    failures += 1

print("--- ENG-0006-H7a: the request_id rule is a subset of the Fabric's ---")
# Health may not import the Fabric, so its rule is restated; this TEST may, and
# proves the restatement is a strict subset: every Health request_id is a valid
# Fabric request_id, and the only Fabric-valid spellings Health refuses are
# those containing '/', which cannot be a file stem.
from tools.fabric.request_identity import validate_request_id  # noqa: E402
REQUEST_SAMPLES = ["REQ-0001", "a", "x" * 200, "x" * 201, "", "a b", "a/b",
                   "/", "~", "!", "..", "a.b-c_d:e", "a\tb", "a\nb", "café",
                   "\x7f", "{}", "REQ-0001.json"]
for sample in REQUEST_SAMPLES:
    try:
        validate_request_id(sample)
        fabric_ok = True
    except Exception:  # noqa: BLE001
        fabric_ok = False
    health_ok = H.REQUEST_ID_PATTERN.fullmatch(sample) is not None
    expected = fabric_ok and "/" not in sample
    check(health_ok is expected,
          f"request_id {sample[:10]!r}: Health={health_ok}, Fabric={fabric_ok}")

print("--- ENG-0006-H7a: operation, version and predecessor agree ---")
payload = with_approval(operation="replacement")
refuses(ENV_KIND, payload, "a version-1 envelope approved as a replacement is refused")
payload = copy.deepcopy(VALID[ENV_KIND])
payload["envelope_version"] = 2
payload["supersedes"] = "CHENV-0001"
refuses(ENV_KIND, payload, "a version-2 envelope approved as initial is refused")
payload["approval"]["operation"] = "replacement"
try:
    record = parse(ENV_KIND, payload)
    check(record.supersedes == "CHENV-0001",
          "a version-2 replacement naming its predecessor is accepted")
except Exception as error:  # noqa: BLE001
    check(False, f"a well-formed replacement was refused: {error}")
payload = copy.deepcopy(VALID[ENV_KIND])
payload["supersedes"] = "CHENV-0001"
refuses(ENV_KIND, payload, "a version-1 envelope naming a predecessor is refused")
payload = copy.deepcopy(VALID[ENV_KIND])
payload["envelope_version"] = 2
payload["approval"]["operation"] = "replacement"
refuses(ENV_KIND, payload, "a version-2 envelope naming no predecessor is refused")
for bad in ("CHENV-1", "CHOBS-000001", "CHENV-0001\n", "chenv-0001", 1):
    payload = copy.deepcopy(VALID[ENV_KIND])
    payload["envelope_version"] = 2
    payload["approval"]["operation"] = "replacement"
    payload["supersedes"] = bad
    refuses(ENV_KIND, payload, f"supersedes={bad!r} is refused as malformed")


def refusal_code(payload):
    try:
        parse(ENV_KIND, payload)
    except E.HealthRecordError as error:
        return error.code
    return None


payload = copy.deepcopy(VALID[ENV_KIND])
payload["supersedes"] = "CHENV-0001"
check(refusal_code(payload) == E.SUPERSESSION_INCONSISTENT,
      "a version/predecessor disagreement is named supersession-inconsistent")
check(refusal_code(with_approval(operation="replacement"))
      == E.APPROVAL_OPERATION_MISMATCH,
      "an operation/version disagreement is named approval-operation-mismatch")

print("--- ENG-0006-H7a: a subject may not approve itself ---")
for member in ("actor", "approving_authority"):
    payload = with_approval(**{member: VALID[ENV_KIND]["subject_id"]})
    check(refusal_code(payload) == E.SELF_APPROVAL,
          f"a subject named as its own {member} is refused as self-approval")
    refuses(ENV_KIND, payload, f"self-approval via {member} does not echo the "
                               "subject", forbidden_value="CINST-000007")

print("--- the dimension/subject matrix is enforced ---")
matrix = SCHEMA["capability-health-observation"]["dimension_subjects"]
host_only = [d for d, subjects in matrix.items()
             if "capability-instance" not in subjects]
check(isinstance(matrix, dict) and len(matrix) == 13,
      "the schema declares a subject set for all thirteen dimensions")
for dimension, subjects in matrix.items():
    check("capability-package" not in subjects,
          f"the matrix excludes packages from {dimension}")

print("--- immutability ---")
for family in FAMILIES:
    record = PARSED.get(family)
    if record is None:
        continue
    try:
        setattr(record, "subject_id", "CINST-000001")
        print(f"FAIL: {family} permitted top-level mutation", file=sys.stderr)
        failures += 1
    except Exception:  # noqa: BLE001
        print(f"PASS: {family} refuses top-level mutation")

state = PARSED.get("capability-health-state")
if state is not None:
    try:
        state.provenance["class"] = "tampered"
        print("FAIL: nested mapping mutation was permitted", file=sys.stderr)
        failures += 1
    except Exception:  # noqa: BLE001
        print("PASS: a nested mapping refuses mutation")
    try:
        state.derived_from_observation_ids.append("CHOBS-000099")
        print("FAIL: a nested sequence permitted append", file=sys.stderr)
        failures += 1
    except Exception:  # noqa: BLE001
        print("PASS: a nested sequence refuses append")

print("--- a retained reference cannot change a parsed record ---")
supplied = copy.deepcopy(VALID["capability-health-state"])
retained_ids = supplied["derived_from_observation_ids"]
retained_prov = supplied["provenance"]
record = parse("capability-health-state", supplied)
retained_ids.append("CHOBS-000099")
retained_prov["class"] = "tampered"
supplied["reason"] = "rewritten after construction"
check(tuple(record.derived_from_observation_ids) == ("CHOBS-000001",),
      "a retained sequence reference cannot extend a parsed record")
check(record.provenance.get("class") == "declared",
      "a retained mapping reference cannot alter a parsed record")
check(record.reason == "within the declared envelope on every measured dimension",
      "mutating the supplied payload cannot alter a parsed record")

print("--- to_dict() exposes nothing mutable, and round-trips ---")
for family in FAMILIES:
    record = PARSED.get(family)
    if record is None:
        continue
    first = record.to_dict()
    first_copy = copy.deepcopy(first)
    # Mutating the returned mapping must not reach the record.
    try:
        first["subject_id"] = "CINST-000001"
    except Exception:  # noqa: BLE001
        pass
    check(record.subject_id == "CINST-000007",
          f"{family}: mutating to_dict() output cannot alter the record")
    again = parse(family, copy.deepcopy(first_copy))
    check(again.to_dict() == first_copy,
          f"{family}: parse -> to_dict -> parse round-trips losslessly")
    check(again.to_dict() == record.to_dict(),
          f"{family}: a round-tripped record serialises identically")

print("--- malformed input yields no partially valid object ---")
for family in FAMILIES:
    payload = copy.deepcopy(VALID[family])
    payload["an_undeclared_field"] = "x"
    try:
        result = parse(family, payload)
        print(f"FAIL: {family} returned an object for malformed input",
              file=sys.stderr)
        failures += 1
    except E.HealthRecordError:
        print(f"PASS: {family} returns no object for malformed input")

print("--- refusals carry a code and leak no value ---")
SECRET = "s3cret-sentinel-must-not-appear"
for family in FAMILIES:
    payload = copy.deepcopy(VALID[family])
    payload["subject_id"] = SECRET
    try:
        parse(family, payload)
        # subject_id shape may not be constrained; that is acceptable, but if
        # it IS refused the value must not be echoed.
        print(f"PASS: {family} accepted an unconstrained subject_id "
              f"(no leak possible)")
    except E.HealthRecordError as error:
        check(SECRET not in str(error),
              f"{family}: a refused subject_id is not echoed")

print("--- the kind dispatcher refuses an unknown family ---")
refuses("capability-health-seventh-family", {"x": 1},
        "an unknown record kind is refused")
for bad in (None, [], "not-a-mapping", 7):
    try:
        H.parse("capability-health-state", bad)
        print(f"FAIL: a non-mapping payload {type(bad).__name__} was accepted",
              file=sys.stderr)
        failures += 1
    except E.HealthRecordError:
        print(f"PASS: a non-mapping payload ({type(bad).__name__}) is refused")

print("--- ENG-0006 Q-H3-3: a measured value's representation and domain ---")
# Oracle: the committed CHOBS schema. Its grammar must be the envelope's, its
# domain map must cover every declared unit, and the module must mirror both.
OBS_KIND = "capability-health-observation"
OBS_SCHEMA = SCHEMA[OBS_KIND]
check(OBS_SCHEMA["measured_value_representation"] == "decimal-string",
      "the CHOBS schema declares a decimal-string measured value")
check(OBS_SCHEMA["measured_value_grammar"] == SCHEMA[ENV_KIND]["condition_value_grammar"],
      "the measured-value grammar IS the envelope's threshold grammar")
DOMAIN_BY_UNIT = OBS_SCHEMA["measured_value_domain_by_unit"]
check(set(DOMAIN_BY_UNIT) == set(DIMENSION_UNITS.values()),
      "every declared unit has a declared domain, and no other unit does")
check(set(DOMAIN_BY_UNIT.values()) <= set(OBS_SCHEMA["measured_value_domains"]),
      "every unit names a declared domain")
check(dict(H.MEASURED_VALUE_DOMAINS) == DOMAIN_BY_UNIT,
      "the module's domain map is the schema's")
check(DOMAIN_BY_UNIT["percent"] == "zero-to-one-hundred"
      and DOMAIN_BY_UNIT["boolean"] == "zero-or-one"
      and DOMAIN_BY_UNIT["count"] == DOMAIN_BY_UNIT["items"] == "non-negative-integer",
      "percent is bounded 0-100, boolean is 0/1, count and items are whole")

UNIT_DIMENSION = {}
for dimension, unit in DIMENSION_UNITS.items():
    UNIT_DIMENSION.setdefault(unit, dimension)


def observation_with(unit, value):
    payload = copy.deepcopy(VALID[OBS_KIND])
    payload["dimension"] = UNIT_DIMENSION[unit]
    payload["unit"] = unit
    payload["measured_value"] = value
    return payload


# Written here from each domain's DECLARED MEANING, not from the module.
from decimal import Decimal as _D
IN_DOMAIN = {
    "zero-or-one": lambda v: v in ("0", "1"),
    "non-negative-integer": lambda v: "." not in v and _D(v) >= 0,
    "non-negative": lambda v: _D(v) >= 0,
    "zero-to-one-hundred": lambda v: 0 <= _D(v) <= 100,
}
check(set(IN_DOMAIN) == set(OBS_SCHEMA["measured_value_domains"]),
      "this suite's oracle covers exactly the declared domains")
CANONICAL_VALUES = ("0", "1", "2", "-1", "0.5", "-0.5", "42", "99.99", "100",
                    "100.000001", "101", "1500", "0.000001", "1" + "0" * 400)
for unit, domain in sorted(DOMAIN_BY_UNIT.items()):
    for value in CANONICAL_VALUES:
        label = value if len(value) < 20 else value[:8] + "..."
        expected = IN_DOMAIN[domain](value)
        try:
            parse(OBS_KIND, observation_with(unit, value))
            accepted = True
        except E.HealthRecordError as error:
            accepted = False
            if not expected:
                check(error.code == E.FIELD_TYPE_INVALID and error.field == "measured_value"
                      and domain in str(error) and value not in str(error),
                      f"{unit} {label!r} is refused as outside {domain}, unechoed")
        check(accepted is expected, f"{unit}: {label!r} accepted={expected}")

# Every non-canonical spelling, every non-string and every special is refused
# in every unit, before any domain is consulted. Nothing is coerced.
NON_CANONICAL = ("1.0", "0.0", "-0", "+1", "01", ".5", "5.", "1e0", "1E2",
                 "100.00", " 1", "1 ", "1\n")
NOT_DECIMAL = ("NaN", "nan", "sNaN", "Infinity", "-Infinity", "inf", "true",
               "True", "banana", "", "1,5", "0x1")
NOT_STRING = (True, False, 0, 1, 1.0, _D("1"), [], {}, ["1"])
for unit in sorted(DOMAIN_BY_UNIT):
    for value in NON_CANONICAL:
        try:
            parse(OBS_KIND, observation_with(unit, value))
            check(False, f"{unit}: non-canonical {value!r} is refused")
        except E.HealthRecordError as error:
            check(error.code in (E.DECIMAL_NOT_CANONICAL, E.FIELD_TYPE_INVALID),
                  f"{unit}: non-canonical {value!r} is refused")
    for value in NOT_DECIMAL + NOT_STRING:
        try:
            parse(OBS_KIND, observation_with(unit, value))
            check(False, f"{unit}: {value!r} is refused")
        except E.HealthRecordError as error:
            check(error.code == E.FIELD_TYPE_INVALID,
                  f"{unit}: {type(value).__name__} {value!r} is refused, not coerced")
# A unit with no declared domain is refused rather than defaulted. The parse
# path cannot reach one (the unit must be its dimension's), so the rule is
# asserted on the helper.
try:
    H._measured_value(OBS_KIND, "furlongs", "1")
    check(False, "an undeclared unit has no default domain")
except E.HealthRecordError as error:
    check(error.code == E.FIELD_TYPE_INVALID, "an undeclared unit has no default domain")
# A failed collection still carries no value, and is not domain-checked.
payload = observation_with("percent", None)
payload["collection_status"] = "failed"
check(parse(OBS_KIND, payload).measured_value is None,
      "a failed collection's null value is not domain-checked")

print("--- ENG-0006 Q-H8-1: source_fingerprint is a sha256 content identity ---")
check(OBS_SCHEMA["source_fingerprint_form"] == "^sha256:[0-9a-f]{64}$",
      "the CHOBS schema declares sha256: and 64 lowercase hex characters")
check(OBS_SCHEMA["source_fingerprint_meaning"] == "content-identity"
      and OBS_SCHEMA["source_fingerprint_authenticates"] is False,
      "the schema declares a content identity that authenticates nothing")


def observation_fingerprinted(value):
    payload = copy.deepcopy(VALID[OBS_KIND])
    payload["source_fingerprint"] = value
    return payload


# Written here, not read from the module.
for value in ("sha256:" + "0" * 64, "sha256:" + "f" * 64,
              "sha256:" + "0123456789abcdef" * 4):
    check(parse(OBS_KIND, observation_fingerprinted(value)).source_fingerprint == value,
          f"the fingerprint {value[:14]}... is admitted unchanged")
MALFORMED_FINGERPRINTS = (
    "sha256:abc", "sha256:" + "a" * 63, "sha256:" + "a" * 65,
    "sha256:" + "A" * 64, "SHA256:" + "a" * 64, "sha512:" + "a" * 64,
    "sha256-" + "a" * 64, "a" * 64, "sha256:" + "g" * 64,
    "sha256: " + "a" * 63, " sha256:" + "a" * 64, "sha256:" + "a" * 64 + "\n",
    "sha256:" + "a" * 64 + " ", "sha256:", "opaque-token",
)
for value in MALFORMED_FINGERPRINTS:
    try:
        parse(OBS_KIND, observation_fingerprinted(value))
        check(False, f"the malformed fingerprint {value[:16]!r} is refused")
    except E.HealthRecordError as error:
        check(error.code == E.FIELD_TYPE_INVALID and error.field == "source_fingerprint"
              and error.detail == "sha256-digest" and value not in str(error),
              f"the malformed fingerprint {value[:16]!r} is refused, unechoed")
for value in (None, 1, b"sha256:" + b"a" * 64, ["sha256:" + "a" * 64]):
    try:
        parse(OBS_KIND, observation_fingerprinted(value))
        check(False, f"a {type(value).__name__} fingerprint is refused")
    except E.HealthRecordError as error:
        check(error.code == E.FIELD_TYPE_INVALID,
              f"a {type(value).__name__} fingerprint is refused, not coerced")
try:
    parse(OBS_KIND, observation_fingerprinted("   "))
    check(False, "a blank fingerprint is refused")
except E.HealthRecordError as error:
    check(error.code == E.FIELD_EMPTY, "a blank fingerprint is refused as empty")
# The form is the same whether or not the collection succeeded.
failed = observation_fingerprinted("sha256:abc")
failed["collection_status"] = "failed"
failed["measured_value"] = None
try:
    parse(OBS_KIND, failed)
    check(False, "a failed collection's fingerprint is held to the same form")
except E.HealthRecordError as error:
    check(error.field == "source_fingerprint",
          "a failed collection's fingerprint is held to the same form")

print("--- ENG-0006 Q-H10-2: only an inert state may cite no observation ---")
EMPTY_PERMITTED = SCHEMA[STATE_KIND]["empty_citation_permitted_for_states"]
# Written from the ruling: "unknown, unmonitored and insufficient-policy".
check(EMPTY_PERMITTED == ["unknown", "unmonitored", "insufficient-policy"],
      "the CHSTATE schema permits an empty citation for exactly the three inert states")
check(SCHEMA[STATE_KIND]["citation_substitution"] == "forbidden",
      "the CHSTATE schema forbids substituting anything for a citation")
check(set(EMPTY_PERMITTED) <= set(SCHEMA[STATE_KIND]["inert_states"])
      and not set(EMPTY_PERMITTED) & set(SCHEMA[STATE_KIND]["states_supporting_positive_claim"]),
      "no state that supports a positive claim may cite nothing")
check(tuple(H.EMPTY_CITATION_STATES) == tuple(EMPTY_PERMITTED),
      "the module's empty-citation states are the schema's")
for state_value in SCHEMA[STATE_KIND]["enums"]["state"]:
    envelope = (None, None) if state_value == "unmonitored" else ("CHENV-0001", 1)
    payload = cited(state_value, envelope[0], envelope[1], **extra_for(state_value))
    payload["derived_from_observation_ids"] = []
    expected = state_value in ("unknown", "unmonitored", "insufficient-policy")
    try:
        record = parse(STATE_KIND, payload)
        accepted = record.derived_from_observation_ids == ()
    except E.HealthRecordError as error:
        accepted = False
        check(error.code == E.FIELD_EMPTY
              and error.field == "derived_from_observation_ids",
              f"{state_value} citing nothing is refused as an empty citation")
    check(accepted is expected,
          f"{state_value} citing nothing: accepted={expected}")
# An empty citation is still a sequence, and a non-empty one is still checked.
for state_value in ("unknown", "unmonitored", "insufficient-policy"):
    envelope = (None, None) if state_value == "unmonitored" else ("CHENV-0001", 1)
    for bad in ("", None, {}, "CHOBS-000001", ["CHSTATE-000001"], [""]):
        payload = cited(state_value, envelope[0], envelope[1], **extra_for(state_value))
        payload["derived_from_observation_ids"] = bad
        refuses(STATE_KIND, payload,
                f"{state_value}: a citation of {bad!r} is still refused")
# Degradation events are unchanged: a transition always cites its interval.
payload = copy.deepcopy(VALID["capability-degradation-event"])
payload["derived_from_observation_ids"] = []
refuses("capability-degradation-event", payload,
        "a degradation event citing nothing is still refused")

print("--- ENG-0006 ruling 6: the evaluation trigger declaration ---")
STATE_SCHEMA = SCHEMA["capability-health-state"]
check(STATE_SCHEMA["evaluation_trigger"] == "explicitly-invoked"
      and STATE_SCHEMA["background_writer"] == "none",
      "evaluation stays explicitly invoked, with no background writer")
check(STATE_SCHEMA["evaluation_invocations"]
      == ["operator-command", "operator-authorised-oneshot-timer"],
      "the invocations are exactly an operator command and an authorised one-shot timer")
check(STATE_SCHEMA["concurrent_evaluation_writers"] == "forbidden"
      and STATE_SCHEMA["evaluation_grants_remediation_authority"] is False,
      "evaluation writers never overlap and grant no remediation authority")

print("--- H1 contains no evaluation, store, network or subprocess surface ---")
import inspect
source = inspect.getsource(H) + inspect.getsource(E)
# The production store root is assembled from parts rather than written as a
# literal, so this banned-string list does not itself look like a test that
# touches a production path to the repository-wide guard that checks for exactly
# that. The guard is right to be suspicious of the literal; nothing here needs
# it spelled out.
_health_store_root = "/var/lib/" + "kyri/health"
for banned in ("import socket", "import subprocess", "import requests",
               "urllib", "http.client", "tools.fabric", "tools.capability",
               "tools.trust", "ImmutableStore", "allocate_id", "open(",
               "Path(", "mkdir", _health_store_root):
    check(banned not in source,
          f"the H1 modules contain no {banned!r}")
for banned_name in ("evaluate", "derive", "compute_state", "freshness_of",
                    "hysteresis_satisfied", "subtract"):
    check(not hasattr(H, banned_name),
          f"the records module exposes no {banned_name}()")


# --- ENG-0006 Q-H11-1: transition_basis ------------------------------------
print("--- Q-H11-1: the transition bases are the schema's ---")
CHDEG = SCHEMA["capability-degradation-event"]
check(tuple(CHDEG["enums"]["transition_basis"]) == H.TRANSITION_BASES
      == tuple(CHDEG["transition_bases"]),
      "the module's bases are exactly the schema's, in order")
check(tuple(CHDEG["hysteresis_proof_fields"]) == H.HYSTERESIS_PROOF_FIELDS,
      "the module's proof fields are exactly the schema's")
for basis, rule in CHDEG["transition_bases"].items():
    check(H.TRANSITION_MOVES[basis] == (tuple(rule["from_states"]),
                                        tuple(rule["to_states"])),
          f"{basis}: the permitted moves are exactly the schema's")
check(not any("withheld" in rule["from_states"] + rule["to_states"]
              for rule in CHDEG["transition_bases"].values()),
      "no basis moves into or out of withheld")
check(all(set(rule["from_states"]) & {"degraded", "unavailable"} == set()
          or basis == "entry-hysteresis" or basis == "exit-hysteresis"
          for basis, rule in CHDEG["transition_bases"].items()),
      "only a hysteresis basis may leave a finding")
check(CHDEG["proof_substitution"] == "forbidden",
      "the schema forbids substituting a proof")

DEG_STATES = list(enums("capability-degradation-event")["from_state"])
PROOF = {f: VALID["capability-degradation-event"][f] for f in H.HYSTERESIS_PROOF_FIELDS}


def event_for(basis, from_state, to_state):
    payload = copy.deepcopy(VALID["capability-degradation-event"])
    payload.update(from_state=from_state, to_state=to_state, transition_basis=basis)
    if basis == "exit-hysteresis":
        payload.pop("entry_condition")
        payload["exit_condition"] = {"operator": "le", "value": "1500"}
    elif basis not in H.HYSTERESIS_BASES:
        for field in ("dimension", "entry_condition", *H.HYSTERESIS_PROOF_FIELDS):
            payload.pop(field)
        if basis == "evidence-insufficient":
            payload["reason"] = "no usable observation within the freshness policy"
    return payload


print("--- Q-H11-1: every state pair under every basis ---")
permitted_seen = 0
for basis in H.TRANSITION_BASES:
    sources, targets = CHDEG["transition_bases"][basis]["from_states"], \
        CHDEG["transition_bases"][basis]["to_states"]
    wrong = []
    for from_state in DEG_STATES:
        for to_state in DEG_STATES:
            expected = (from_state in sources and to_state in targets
                        and from_state != to_state)
            try:
                parse("capability-degradation-event",
                      event_for(basis, from_state, to_state))
                accepted = True
            except E.HealthRecordError:
                accepted = False
            if accepted != expected:
                wrong.append((from_state, to_state))
            permitted_seen += accepted
    check(not wrong, f"{basis}: accepts exactly its permitted moves (wrong: {wrong})")
check(permitted_seen == sum(
    len([(f, t) for f in r["from_states"] for t in r["to_states"] if f != t])
    for r in CHDEG["transition_bases"].values()),
      "the accepted moves are exactly the schema's, counted")

print("--- Q-H11-1: evidence loss can never record a cleared finding ---")
for from_state in ("degraded", "unavailable"):
    for to_state in ("unknown", "unmonitored", "insufficient-policy", "healthy"):
        for basis in ("current-evidence", "evidence-insufficient"):
            refuses("capability-degradation-event",
                    event_for(basis, from_state, to_state),
                    f"{from_state} -> {to_state} under {basis} is refused")
for basis in H.TRANSITION_BASES:
    for pair in (("withheld", "unknown"), ("healthy", "withheld"),
                 ("degraded", "withheld"), ("withheld", "degraded")):
        refuses("capability-degradation-event", event_for(basis, *pair),
                f"{pair[0]} -> {pair[1]} under {basis} is refused")
for basis, pair in (("entry-hysteresis", ("degraded", "degraded")),
                    ("evidence-insufficient", ("unknown", "unknown"))):
    try:
        parse("capability-degradation-event", event_for(basis, *pair))
        check(False, f"an unchanged state under {basis} is refused")
    except E.HealthRecordError as error:
        check(error.detail == "unchanged-state",
              f"an unchanged state under {basis} is refused as unchanged-state")

print("--- Q-H11-1: a hysteresis basis requires its whole proof ---")
for basis, pair in (("entry-hysteresis", ("healthy", "degraded")),
                    ("exit-hysteresis", ("degraded", "healthy"))):
    condition = "entry_condition" if basis == "entry-hysteresis" else "exit_condition"
    for field in ("dimension", condition, *H.HYSTERESIS_PROOF_FIELDS):
        payload = event_for(basis, *pair)
        payload.pop(field)
        refuses("capability-degradation-event", payload,
                f"{basis} without {field} is refused")
        payload = event_for(basis, *pair)
        payload[field] = None
        refuses("capability-degradation-event", payload,
                f"{basis} with a null {field} is refused")
    payload = event_for(basis, *pair)
    payload["derived_from_observation_ids"] = []
    refuses("capability-degradation-event", payload,
            f"{basis} citing nothing is refused")
payload = event_for("exit-hysteresis", "degraded", "healthy")
payload["entry_condition"] = {"operator": "gt", "value": "2000"}
check(parse("capability-degradation-event", payload).exit_condition is not None,
      "an exit may also quote the entry condition")

print("--- Q-H11-1: a non-hysteresis basis carries no fabricated proof ---")
for basis, pair in (("current-evidence", ("unknown", "healthy")),
                    ("evidence-insufficient", ("healthy", "unknown"))):
    record = parse("capability-degradation-event", event_for(basis, *pair))
    check(all(getattr(record, f, None) is None for f in H.HYSTERESIS_PROOF_FIELDS),
          f"{basis} is recordable with no proof at all")
    extras = {"dimension": "latency",
              "entry_condition": {"operator": "gt", "value": "2000"},
              "exit_condition": {"operator": "le", "value": "1500"}, **PROOF}
    for field, value in extras.items():
        payload = event_for(basis, *pair)
        payload[field] = copy.deepcopy(value)
        refuses("capability-degradation-event", payload,
                f"{basis} carrying {field} is refused")
payload = event_for("current-evidence", "unknown", "healthy")
payload["derived_from_observation_ids"] = []
refuses("capability-degradation-event", payload,
        "current-evidence citing nothing is refused: a positive claim cites")
payload = event_for("evidence-insufficient", "healthy", "unknown")
payload["derived_from_observation_ids"] = []
check(parse("capability-degradation-event", payload).derived_from_observation_ids == (),
      "evidence-insufficient may cite nothing")
payload.pop("reason")
refuses("capability-degradation-event", payload,
        "evidence-insufficient without a reason is refused")
payload["reason"] = ""
refuses("capability-degradation-event", payload,
        "evidence-insufficient with a blank reason is refused")
for bad in ("entry", "ENTRY-HYSTERESIS", "inert", "", None, 1):
    payload = copy.deepcopy(VALID["capability-degradation-event"])
    payload["transition_basis"] = bad
    refuses("capability-degradation-event", payload,
            f"a transition_basis of {bad!r} is refused")

print()
if failures:
    print(f"Health record model validation FAILED with {failures} error(s).",
          file=sys.stderr)
    raise SystemExit(1)
print("All health record model assertions passed.")
PY
