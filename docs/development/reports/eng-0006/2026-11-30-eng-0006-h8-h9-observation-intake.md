# ENG-0006-H8+H9 — Observation Intake (collector identity and observation ingestion)

**Status:** implemented on schmain for development, fixture-only. **Not
installed, not merged.** schai was not contacted. **H9 is not complete:**
Q-H3-3 (the representation of `measured_value`) is unresolved, so ingestion
applies the record model's existing value rules unchanged.
**Branch:** `arch/eng-0006-health-runtime`. **Baseline:** `938dc43` (H18 closed).

## 1. Authority applied

| Source | Applied as |
|---|---|
| H18 closure ruling, 2026-11-30 | H8+H9 as one increment, fixture-only; schema decisions not implemented until reviewed |
| ENG-0006-D §3 C3, C4 | closed collector identity; observation ingestion with H1's rules; package subjects refused |
| ADR-0013 "Collector identity" | an unregistered `collector_id` is refused; no free-text source |
| CHOBS `collection_failure_implies_subject_failure: false` | a `failed` or `unavailable` collection is admitted with no value |
| `tools/collectors/models.py` `CollectorResult` | the store numbers a record, never the collector |

## 2. What was built

`tools/health/observations.py`, `ingest_observation(store, payload, *, registered_collectors) -> ObservationResult`:

| Stage | Rule |
|---|---|
| O1 | `store` is a `HealthStore`; `registered_collectors` is a `frozenset` of collector identifiers in the registry's grammar `[a-z0-9]+(-[a-z0-9]+)*` (fullmatch) |
| O2 | the payload is a mapping that names no `observation_id` |
| O3 | the full record model on a probe identity `CHOBS-000000`, which is never allocated |
| O4 | `collector_id` is a member of the supplied set, compared as a whole string |
| — | the store-wide critical section is entered |
| O5 | replay: an identical stored observation (everything but its identifier) returns that record as `replayed` |
| O6 | the record survives the store's serialisation, checked before allocation |
| O7 | the identifier is allocated; from here a refusal leaves a permanent gap |
| O8 | written once |
| O9 | read back and re-verified; a failure is `committed-unverified` |

The refusal vocabulary is closed at nine reasons. A result carries
identifiers and codes only.

## 3. Decisions taken within the direction (for review)

| # | Decision | Why |
|---|---|---|
| **AD-1** | **The closed collector set is a parameter, not an import.** | ADR-0013 binds `collector_id` to the existing registry, but `tools.collectors.registry` imports `tools.trust.gateway`. Health may import neither: Health→Trust is "Never", and the AST guard forbids `tools.collectors`. The set therefore arrives as data, as production paths already do. The future helper compiles in a reviewed set, and a test holds that set to `build_default_registry().ids()`. **No identity system is added**: the identifiers are the registry's, and only membership is enforced here. |
| AD-2 | **A separate, uninstalled module.** | Every existing Health module is installed and pinned by the H18 installer, and `test-health-install.sh` requires the pins to equal HEAD. A module that nothing installed imports leaves the reviewed installation exactly as accepted. It joins the runtime at the next installer release. |
| AD-3 | **Replay is whole-record equality.** | An identical observation stored twice would be counted twice by `windowed_count`. Equality on every member is the one rule that needs no key choice. A key such as collector + fingerprint + dimension is H13's to propose. |
| AD-4 | **The envelope ingestion lock is reused.** | One store-wide `flock` serialises replay lookup, allocation and write. `store.py`'s docstring still says "every envelope write"; it was not edited because store.py is installed (AD-2). |
| AD-5 | **A stored observation that does not parse is skipped by replay.** | It is not usable evidence, so it cannot be the original, and blocking all intake on one bad file would be the envelope's O-5 rule applied without a ruling. `verify`'s `store-structural` still reports a partial write. |
| AD-6 | **Ingestion does not judge a self-report.** | The independent-evidence invariant (`collector_id` ≠ subject) belongs to derivation (H10). It is admitted here and asserted as such. |

## 4. Portions that wait for Q-H3-3

- **Measured-value typing.** The decision package proposes the changes to
  `records.py`, the schema and the tests. Ingestion inherits them at O3, with
  no change to this module.
- **Fingerprint form (Q-H8-1, new).** The platform's collectors and evidence
  builder write `sha256:<64 hex>`, but neither CHOBS nor `observation.schema`
  declares a form. Ingestion requires only a non-empty string, as the record
  model does. A declared form would be one more schema key, so it is held for
  review rather than imposed.

## 5. Guard transitions

Names were added, each pinned by exact content. No rule was relaxed.

| Suite | Change |
|---|---|
| `test-capability-health.sh` | `observations.py` added to the closed module allowlist. Six impostor names added to the intruder battery. It is a victim in every moved-import battery: `immutable_store`, `yaml`, `canonical_json`/`trusted_source`, and the still-forbidden forms. It joins the storage-name exemption and is held to ingestion's narrower rule (no store base class, no production root). Its cross-plane import set is empty |
| `test-static.sh`, `test-docs-static.sh`, `test-capability-fabric.sh` | allowlist membership |
| `test-health-ingest.sh` (L-10) | the writer set adds `observations.py`, **and** a new assertion requires every write call in it to name the observation kind. Ingestion therefore remains the only envelope writer |
| `run-validation.sh`, `ci.yml` | the new suite runs in both modes; totals are 154 quick / 179 full |

## 6. Tests

`tests/test-health-observations.sh` has **223 assertions**:

- acceptance, numbering and the stored bytes;
- a failed collection admitted with a null value;
- replay, including no write and no identifier consumed;
- a differing collector is a new observation;
- a corrupt stored record neither matches nor blocks.

**Every refusal path, each with an unchanged store and no identifier
consumed:**

- O1: ten malformed collector sets, and a non-store.
- O2: non-mappings, and a supplied identifier (including the probe identity
  and `None`).
- O3: thirteen record-model refusals reached through ingestion. They include
  a free-text `source`, a `verdict`, a missing or empty fingerprint, a value on
  a failed collection, a package subject, a unit mismatch and a naive
  timestamp.
- O4: exact membership (prefix, extension and case), and an empty set.
- O6–O9: through store seams.

**Other properties:**

- lock order (`enter, scan, allocate, write, exit`);
- byte-identical storage across two stores;
- the restated grammar agrees with `tools.collectors.models.COLLECTOR_ID` on
  14 samples, and the registry's own ids form a valid set;
- importing the module loads no other plane;
- the installer and the installed modules do not reference it;
- `/var/lib/kyri/health` is absent before and after.

**Mutants of `observations.py`, all killed:**

1. no lock;
2. no replay;
3. no membership check;
4. supplied identifier accepted;
5. no grammar check on the set;
6. any iterable accepted as the set;
7. no round-trip check;
8. readback compares nothing;
9. prefix membership.

**Validation on schmain:**

```
tools/dev/run-validation.sh --quick   154/154 steps
tools/dev/run-validation.sh           179/179 steps
(final working tree, ShellCheck 0.9.0 via shellcheck-py 0.9.0.6 on PATH)
tests/test-health-observations.sh     223 PASS, 0 FAIL
tests/test-health-install.sh          pass: the installer pin is still current
```

## 7. Known limitations

- **L-1.** Replay lookup scans every stored observation inside the lock, so
  the cost grows linearly with the store. That is acceptable for the expected
  volume and needs an index before a high-rate collector.
- **L-2.** The production collector set does not exist yet. The H13 collector
  is not registered in `tools.collectors`, and no installed helper calls this
  module.
- **L-3.** No subject-existence check. Checking the subject would read the
  Fabric, and Health's only route to the Fabric is the adapter (H14).
- **L-4.** The registry's own manifest check uses `COLLECTOR_ID.match` on a
  `^…$` pattern, so it accepts a trailing newline. This module's fullmatch does
  not. That is a pre-existing collectors-plane behaviour, noted and not
  changed.

## REVIEW PACKAGE

```
Task:                   ENG-0006-H8+H9 observation intake (fixture-only)
Files Changed:          tools/health/observations.py (new); tests/test-health-observations.sh (new);
                        tests/test-capability-health.sh, test-static.sh, test-docs-static.sh,
                        test-capability-fabric.sh, test-health-ingest.sh (guard transitions);
                        tools/dev/run-validation.sh; .github/workflows/ci.yml; this report
Tests Executed:         §6
Commands Run:           the suites above; 9 mutants; run-validation.sh quick and full,
                        with ShellCheck 0.9.0 on PATH
Known Risks:            AD-1 is a boundary interpretation; Q-H3-3 open, so value typing is
                        unchanged
Architecture Decisions: AD-1..AD-6 (§3), for review
Questions for Reviewer: AD-1; AD-3 replay rule; Q-H8-1 fingerprint form
```
