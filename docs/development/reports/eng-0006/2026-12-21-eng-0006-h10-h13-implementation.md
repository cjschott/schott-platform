# ENG-0006 — Q-H8-1 closure, H10 state derivation, H13 execution-outcome collector

**Status:** implemented on schmain, **fixture-only**. Not installed, not
merged. schai was not contacted, no timer or unit was installed, and no
production state was changed.
**Branch:** `arch/eng-0006-health-runtime`.
**Baseline:** `847014e` (the reporting standard).
**Authority:** "ENG-0006 — H10/H13 Architecture Rulings and Implementation" (2026-12-21).

| Commit | Content |
|---|---|
| `9d9502a` | CLAUDE.md: the REVIEW PACKAGE closing fence on its own line |
| `ed76628` | Record model (Q-H8-1 fingerprint form, Q-H10-2 empty citations); CHOBS/CHSTATE schema keys; ADR-0013 amendments; fixture updates |
| `7cfee99` | H10 `tools/health/derivation.py`; H13 `tools/health_collection/` (stage 1) and `tools/health/outcomes.py` (stage 2); two new suites; guard transitions; validation wiring |
| `f043f1a` | Development installer re-pin to `7cfee99` |
| this commit | The replay benchmark script and results; this report; the ledger |

---

## 1. Rulings applied

| Ruling | Where | Evidence |
|---|---|---|
| CLAUDE.md fence | `CLAUDE.md` | `9d9502a` |
| **Q-H8-1** fingerprint form, preimage, meaning | `records.py` `SOURCE_FINGERPRINT`; CHOBS `source_fingerprint_form/meaning/authenticates`; ADR-0013 §Collector identity; stage 1 | records suite (+29), observations suite (+3 via ingestion), collection suite |
| **Q-H10-1** unestablished violation; retained findings | `derivation.py` | derivation suite |
| **Q-H10-2** empty citation only for the inert three | `records.py` `EMPTY_CITATION_STATES`; CHSTATE `empty_citation_permitted_for_states`, `citation_substitution: forbidden` | records suite (+31); derivation suite (store-level "ran and found nothing") |
| **Q-H10-3** inert-state moves; findings never cleared by evidence loss | `derivation.py`; ADR-0013 §When a state is derived | derivation suite; **CHDEG conflict returned (§4)** |
| **H13 boundary** two stages, package, imports, identity | `tools/health_collection/`, `tools/health/outcomes.py`; ADR-0013 §Execution outcomes | collection suite; **launch design §5.6** |
| **Q-H13-1** one CHOBS per qualifying CRES, `"1"` | `outcomes.py`; CHOBS `execution_outcome_*` | collection suite |
| **H13 `observed_at`** = `ended_at` | `outcomes.py` | collection suite (missing, invalid, delayed, replay); **conflict returned (§6.1)** |
| Re-pin | `install-health-runtime.sh` | install suite "pin is current" |
| Benchmarks 1k/10k/100k | `tools/dev/benchmark-observation-replay.py` | §8 |

---

## 2. Q-H8-1 — `source_fingerprint`

- **Form.** `sha256:` followed by exactly 64 lowercase hex characters, matched
  with `fullmatch` (a trailing newline is not part of a digest). Anything else
  is refused as `field-type-invalid`, detail `sha256-digest`; the value is never
  echoed. A non-string is refused before the form is checked, so nothing is
  coerced.
- **Meaning.** Declared in CHOBS (`source_fingerprint_meaning: content-identity`,
  `source_fingerprint_authenticates: false`) and ADR-0013: an unkeyed digest that
  names *what* was collected and authenticates neither the collector nor the
  source.
- **H13 preimage.** The complete CRES record as the Capability store reads it,
  validated for shape, serialised by `tools.common.canonical_json.serialise`
  (`kyri-strict-canonical-json/v1`). A record holding a value canonical JSON
  cannot represent is **refused** (`source-not-canonical`), never stringified.
  The suite recomputes the digest independently and kills two mutants: a
  `default=str` encoder and a fingerprint over a subset of the record.
- **Not changed.** `tools/observation/evidence_builder.fingerprint` still uses
  `default=str`. It is the Observation plane's producer, feeds no Health record,
  and the ruling's prohibition applies to Health's fingerprint. Recorded as a
  limitation, not fixed (no unrelated hardening).
- **Fixtures.** Five suites used `"sha256:abc"` and now use a well-formed digest.

---

## 3. H10 — state derivation (`tools/health/derivation.py`)

### 3.1 Per dimension

| Condition result | Hysteresis | Standing | Cited |
|---|---|---|---|
| fresh collectors disagree (`instant`) | — | `unknown`, `contradicting-sources`, review | the newest usable observation of each collector |
| `unknown` | — | `unknown` with the evaluator's reason; review if `null-freshness-policy` | what the evaluator looked at |
| `not-satisfied` | — | `clear` | the observations the verdict rests on |
| `satisfied` | `satisfied` | `violating` | the verdict's observations ∪ the hysteresis interval |
| `satisfied` | `unsatisfied` / `unprovable` | `violation-not-established`, reason `hysteresis-<outcome>-<reason>` | the verdict's observations |

`stale_may_support_healthy: false` holds by construction: a `clear` verdict rests
on usable observations, which are within the freshness policy at the evaluation
instant. A mutant that drops the policy bound from usability is killed.

### 3.2 Combination and the prior state

1. **Findings.** A `violating` dimension is a finding established now. Each
   dimension a prior `degraded`/`unavailable` rests on (read from the prior's
   `dimension_results`; every declared dimension if the prior names none) is a
   finding **retained** unless its **exit condition satisfies its hysteresis**.
   A dimension the current envelope no longer declares cannot prove an exit and
   is retained (`exit-not-declared`).
2. Any finding → `degraded`, or `unavailable` when the prior was `unavailable`
   and any dimension it rested on is still a finding. A continuing violation
   never eases `unavailable` to `degraded`.
3. Else no envelope → `unmonitored`. An envelope of only subject-reported
   dimensions (`heartbeat-freshness`) → `insufficient-policy`, review.
4. Else any non-clear dimension → `unknown`, reason naming each.
5. Else, if no clear non-subject-reported dimension is measured by a collector
   other than the subject → `unknown`.
6. Else `healthy`.

From a prior `healthy`, a non-finding result appends "current evidence no
longer supports the healthy state of CHSTATE-…" to the reason. A disproved
finding appends "the finding of CHSTATE-… is disproved". Every state after the
first sets `supersedes` to its predecessor.

**Never derived:** `withheld` (D1), and `unavailable` from scratch. Which
dimensions establish "not responding" is not ruled, and the conservative reading
subtracts nothing (Q-H10-5). A prior `withheld` is refused.

### 3.3 Retained findings and current evidence (Q-H10-1's last condition)

`dimension_results` keeps the two apart, per dimension:

```
standing, reason, observation_ids, freshness       # current evidence only
finding, finding_state_id, finding_observation_ids # established | retained | null
recovery                                           # exit-proven | exit-<why> | null
```

A retained finding cites the observations that **established** it
(`finding_observation_ids`, `finding_state_id`). Nothing current is attributed
to it. `derived_from_observation_ids` is the union, so subject binding is
checked for every citation, and the stored `freshness` is the honest
at-evaluation label (for total evidence loss: `stale` or `unknown`, never
`current`).

### 3.4 The store operation (`evaluate_subject`)

S1 parameters → inside the store-wide critical section: S2 `verify`, with the
subject's verified envelope head; a frozen subject or a blocked store refuses →
S3 the subject's history must parse and must not include a later instant →
S4 derive → S5 parse on probe `CHSTATE-000000` and `validate_citations` against
the stored observations and envelope → S6 round trip → S7 allocate → S8 write
→ S9 read back. A state already recorded at the same instant with identical
content is `replayed`. A different result at an already-recorded instant is
refused (`evaluation-not-after-prior`), never overwritten.

**Decisions taken within the rulings (for review):**

| # | Decision | Why |
|---|---|---|
| AD-H10-1 | Only the verified approved envelope **head** is evaluated against, via `verify` | An envelope whose approval no longer verifies must not govern a verdict; `verify` already defines the head |
| AD-H10-2 | An unparseable CHSTATE anywhere refuses evaluation (`state-history-unreadable`) | A retained finding cannot be judged against an uncertain history. Observations keep H9's AD-5 (skipped) |
| AD-H10-3 | Contradiction is decided for `instant` conditions only, on the newest usable observation per collector | A windowed count aggregates collectors; a contradiction between counts is undeclared |
| AD-H10-4 | Stored `freshness` is the least favourable per-dimension label | One label must not hide the dimension that stopped reporting |
| AD-H10-5 | `provenance` is `{"class": "derived", "derivation": "eng-0006-h10"}` | Deterministic; the evaluator's identity, not a caller's claim |
| AD-H10-6 | `derivation.py` is not installed | As H9 (AD-2): it joins the runtime with the consolidated installer |

---

## 4. Q-H10-3 — the CHDEG conflict (returned: Q-H11-1)

H10 writes CHSTATE only, and the ruling's requirements hold there. The
transition **record** is H11's, and the current CHDEG schema cannot represent
the moves the ruling permits without contradiction.

**The exact conflict.**

| CHDEG declares | A move into an inert state on evidence loss has |
|---|---|
| `required_fields`: `dimension` — "Which dimension moved" | possibly several dimensions, or none (a healthy subject whose envelope was replaced by a subject-only one) |
| `required_fields`: `entry_condition` — "The declared condition that was satisfied" | no condition satisfied |
| six required hysteresis proof fields; `records.py` requires `hysteresis_satisfied_over_seconds ≥ 1` and `hysteresis_sample_count ≥ 1` | no interval, no samples |
| `derived_from_observation_ids` non-empty | often nothing to cite (total evidence loss) |
| `hysteresis: declared-required`, `unprovable_transition: refuse` | no hysteresis by the ruling's own permission |

The same conflict covers every non-violation move: `unknown → healthy` when
evidence returns, `unknown ↔ insufficient-policy` on an envelope change, and
`healthy → unknown`. ADR-0019 defines a proof only for entering or leaving a
violation.

**Proposed minimal resolution.** One required enum on CHDEG, `transition_basis`:

| Basis | Permitted moves | Proof fields | Citations |
|---|---|---|---|
| `entry-hysteresis` | into `degraded`/`unavailable` | all six, as today | the interval |
| `exit-hysteresis` | out of `degraded`/`unavailable` | all six, over the exit condition | the interval |
| `current-evidence` | inert → `healthy` | null | the clear observations |
| `evidence-insufficient` | `healthy` or inert → inert | null | may be empty; `reason` required |

`dimension` and `entry_condition` become required only for the two hysteresis
bases. `unprovable_transition: refuse` keeps its meaning for those two. A move
out of a finding is representable **only** as `exit-hysteresis`, so evidence
loss can never record a cleared finding. That is the H15/H16 invariant,
enforced on the transition record too.

H11 is not authorised; nothing here is implemented.

---

## 5. H13 — execution-outcome collector

### 5.1 Stage 1: `tools/health_collection/capability_outcomes.py`

- Runs as the Capability store owner. `main` refuses unless the process's
  effective UID and GID equal `--expected-uid/--expected-gid`. It refuses an
  absent or non-directory root: opening for read creates nothing, and would
  otherwise read an absent store as one with no results.
- `CapabilityStore.open_for_read` checks ownership, and every path is guarded.
  It lists `CRES-NNNNNN.yaml`, reads each CRES and the CINV it names, and checks
  exact field sets, kind and schema version. `instance_id` must be
  `CINST-NNNNNN`, restated from `tools.fabric.identifiers` and held equal by the
  suite.
- One canonical-JSON line per CRES, in identifier order: an outcome fact
  (seven fields) or a refusal. Refusal codes: `result-unreadable`,
  `result-malformed`, `source-not-canonical`, `invocation-unreadable`,
  `invocation-malformed`.
- It writes nothing. The suite compares the Capability store's bytes and
  mtimes before and after, and scans the source for write verbs.

**Direct imports:** `tools.capability.records`, `tools.capability.store` and
`tools.common.canonical_json`, plus `hashlib`, `os`, `re`, `stat`, `sys` and
`typing`.

**Full transitive closure** (asserted in a fresh interpreter):

- `tools.capability`: `errors`, `identifiers`, `records`, `store`;
- `tools.common`: `canonical_json`, `containment`, `immutable_store`;
- PyYAML, through the store.

No Health, Fabric, Trust, collector or Observation module is in it. Existing
guards are unchanged, and the Capability→Health barrier
(`test-capability-runtime.sh`) passes unaltered.

### 5.2 Stage 2: `tools/health/outcomes.py`

- Each line is read strictly with stdlib `json`: no float, no NaN or Infinity,
  no repeated key, at most 4096 bytes, an object.
- An outcome fact must have **exactly** the eight keys and match every pattern.
- **Identity comes from the code path.** `collector_id` is the compiled
  `capability-outcome`. The set given to H9 is the compiled
  `frozenset({"capability-outcome"})`. A fact carries no collector, dimension,
  unit, value or provenance shape; a fact naming any of them is refused.
- **Attribution (ADR-0013's table is the suite's oracle):**

  | Class | Result |
  |---|---|
  | `completed`, result admitted | success-count `"1"` |
  | `provider-error` | failure-count `"1"` |
  | `refused` | not counted (platform-governed) |
  | `adapter-error`, `serialisation-failure` | not counted (platform-side) |
  | `timeout`, `interrupted` | not counted (ambiguous, D2) |
  | `completed` without an admitted result | not counted (§6.3) |
  | `cancelled` | refused as unmapped (§6.4) |
  | unknown class | refused |

- `observed_at = ended_at`, checked as an offset-aware instant. Missing →
  `ended-at-missing`; unparseable or naive → `ended-at-invalid`. There is no
  substitute. Stage 2's code names no `recorded_at` and reads no clock.
- `provenance = {"class": "observed", "collector": "capability-outcome",
  "capability_result_id", "invocation_record_id"}`.
- **Idempotency and replay:**
  - Re-collection replays through H9, writes nothing, and returns the original
    identifiers.
  - The same CRES twice in one stream → `result-repeated`.
  - A CRES whose stored observation differs from what it would now produce
    (fingerprint or `ended_at`) → `result-conflicts-with-stored`. One result is
    counted at most once.
- Stage-1 refusals are reported as `source-refused` with their code, never
  dropped. `collect_command` exits 1 when anything is refused.

### 5.3 Q-H13-1 — "no failures" versus "did not run"

Tested end to end (CRES → stage 1 → stage 2 → derivation) with a windowed
`failure-count` envelope:

- A run that saw only successes, and a collector that never ran, both give
  `failure-count` `unknown` (`below-minimum-samples`). Neither is `healthy`.
- The two are distinguishable in the store. The run left three `success-count`
  observations; the absence left none.

### 5.4 Delayed persistence and historical replay

- A CRES recorded a week after its `ended_at` is observed at `ended_at`.
- Evaluated at the recording instant, it falls outside the window and gives
  `unknown`. Evaluated as of its execution, it counts.
- Re-running the collector over the same store, or in another store, gives
  byte-identical observations.

### 5.5 What H13 establishes, and the trust limit

**What it establishes.** "The reviewed collector read the CRES whose canonical
bytes hash to F, and the CINV it names."

**The limit.**

- `cschott` writes CRES and runs stage 1.
- A process able to write as `cschott` can forge a CRES that stage 1 will
  faithfully report.
- On Ubuntu's default `ptrace_scope=1`, such a process could not attach to
  stage 1. It does not need to: it can forge the record.

So provenance extends to the Capability store and no further. No Capability
store permission was changed, and no Fabric store is read.

### 5.6 Production launch and privilege transition (design for review; nothing installed)

**One root-installed, root-owned one-shot unit.** It runs a root-owned launcher
that creates the pipe and starts each stage under its own identity:

```ini
# /etc/systemd/system/kyri-health-collect-outcomes.service   (NOT INSTALLED)
[Unit]
Description=Kyri Health execution-outcome collection (one-shot)
[Service]
Type=oneshot
User=root
ExecStart=/usr/libexec/kyri-health-collect-outcomes
NoNewPrivileges=yes
CapabilityBoundingSet=CAP_SETUID CAP_SETGID
AmbientCapabilities=
ProtectSystem=strict
ReadOnlyPaths=/data/kyri/capability-runtime
ReadWritePaths=/var/lib/kyri/health
ProtectHome=yes
PrivateTmp=yes
PrivateNetwork=yes
RestrictAddressFamilies=AF_UNIX
ProtectKernelTunables=yes
ProtectKernelModules=yes
ProtectControlGroups=yes
LockPersonality=yes
RestrictSUIDSGID=yes
SystemCallFilter=@system-service
UMask=0077
```

```bash
#!/usr/bin/env bash
# /usr/libexec/kyri-health-collect-outcomes   root:root 0755   (NOT INSTALLED)
set -Eeuo pipefail
export PATH=/usr/sbin:/usr/bin:/sbin:/bin LC_ALL=C
umask 077
cd /
# Identities pinned by the reviewed installer at install time, never looked up
# from anything the Capability store's owner can change.
CAP_UID=1000 CAP_GID=1000          # the Capability store owner (schai: cschott)
HEALTH_UID=996 HEALTH_GID=986      # kyri-health
DROP=(--clear-groups --no-new-privs --inh-caps=-all --bounding-set=-all)
env -i PATH="${PATH}" LC_ALL=C \
  setpriv --reuid="${CAP_UID}" --regid="${CAP_GID}" "${DROP[@]}" \
  /usr/bin/python3 -I -B /usr/lib/kyri/health/collect-stage1 \
    --store-root /data/kyri/capability-runtime \
    --expected-uid "${CAP_UID}" --expected-gid "${CAP_GID}" </dev/null \
| env -i PATH="${PATH}" LC_ALL=C \
  setpriv --reuid="${HEALTH_UID}" --regid="${HEALTH_GID}" "${DROP[@]}" \
  /usr/bin/python3 -I -B /usr/lib/kyri/health/collect-stage2 \
    --store-root /var/lib/kyri/health
```

`collect-stage1` and `collect-stage2` are two-line root-owned entrypoints that
call `capability_outcomes.main` and `outcomes.collect_command`. Before opening
its store, stage 2 applies the existing `operator.identity_refusal`: exactly
`kyri-health`, with no supplementary group.

**How each property holds:**

| Property | Mechanism |
|---|---|
| Stage 1 runs as the store owner, stage 2 as `kyri-health` | `setpriv --reuid/--regid --clear-groups` in each child, before `exec`. Each stage re-checks its own identity (stage 1 in `main`, stage 2 via `identity_refusal`) |
| No privilege inherited | `--no-new-privs`, empty inheritable and bounding capability sets, `env -i`. `python3 -I` ignores `PYTHONPATH`, user site and the working directory. The code is root-owned under `/usr/lib/kyri/health`, so neither stage can modify the code it runs |
| The pipe is the only channel | root's bash creates an anonymous pipe before either child exists. Stage 1 holds only the write end (stdin `/dev/null`); stage 2 holds only the read end. No FIFO or file in writable space, and no socket (`PrivateNetwork`, `AF_UNIX` only) |
| No input substitution | nothing else holds the write end. Stage 2 validates every line strictly and decides identity, dimension, value and provenance itself, so a substituted line can at most describe another CRES. That power is already within the trust limit (§5.5) |
| Failures visible | `pipefail`: either stage's non-zero exit fails the unit. Refusals are reported by stage 2 to the journal |
| No overlap with evaluation | stage 2 writes through H9 inside the store's critical section, so it serialises with derivation and envelope ingestion |
| No resident process, no remediation | `Type=oneshot`; no timer is installed. Stage 2 writes only observations |

**Demonstrated in this increment:**

- The two stages ran as two processes joined by an OS pipe.
- Stage 1 refuses a mismatched process identity and a mismatched store owner.
- Stage 2 refuses a store root that is not its own private directory.

**Not demonstrated:** the `setpriv` transition itself. It needs root, and
production installation is unauthorised. The unit and launcher above are the
exact text for review.

---

## 6. Conflicts and findings returned for review

### 6.1 Q-H13-2 — the runtime's CRES is not canonical-JSON representable (BLOCKS H13 IN PRODUCTION)

The cause, step by step:

- `tools/capability/evidence.py` `_result_body` writes `recorded_at` as a Python
  `datetime`, and both the CLI and the coordinator pass one.
- `ImmutableStore.write_atomic` serialises it with `yaml.safe_dump` as a YAML
  timestamp.
- `yaml.safe_load` reads it back as a `datetime`.
- `kyri-strict-canonical-json/v1` cannot represent a `datetime`, and the ruling
  forbids coercion.

**So every CRES the runtime writes today is refused by stage 1
(`source-not-canonical`).** The suite asserts this against the runtime's own
writer.

`started_at` and `ended_at` are unaffected: they carry the runtime's own
RFC 3339 strings, and YAML quotes them.

**Options:**

| | Change | Cost |
|---|---|---|
| a | **Declare one explicit, typed rendering in the preimage:** a value that is a timezone-aware `datetime` *and* is the CRES `recorded_at` is rendered with `datetime.isoformat()`; every other non-JSON value is still refused | a ruled rule, not implicit coercion; the preimage is then "the CRES with `recorded_at` in ISO form" |
| b | Fingerprint the stored YAML file's exact bytes (`sha256sum`-recomputable) | not canonical; a reformatted but identical record would change identity |
| c | Change the Capability writer to store `recorded_at` as a string | a Capability-plane change to an installed generation; outside H13's authority |

**Recommendation: (a).** It is the narrowest change that keeps the canonical form
and adds no coercion that has not been ruled. Until a ruling, H13 is correct but
produces nothing from real records.

### 6.2 Q-H13-3 — `capability-outcome` is not in `tools.collectors`' default registry

- The identifier is compiled into stage 2. It is held to the registry grammar
  and the CHOBS schema, and it collides with no registered id.
- Registering it means adding an Observation-plane plugin: a manifest, a
  `source_type` from `APPROVED_SOURCE_TYPES`, a permission from
  `APPROVED_PERMISSIONS` (none fits "read another plane's store"), a collector
  document and the plugin validator.
- That plugin would never be the code that runs, and the knowledge
  orchestrator iterates the default registry.
- It was not added: it is a cross-plane change with an unruled `source_type`
  and permission. The suite asserts the identifier's current absence, so
  adding it later is a visible change.
- **Decision needed:** register as a non-executing manifest (and with which
  source type and permission), or accept Health's compiled set as the governed
  registry for this collector and amend ADR-0013's "existing closed registry"
  sentence.

### 6.3 Q-H13-4 — `completed` with no admitted result

- G11-AN writes `outcome_class: completed`, `reason: result-missing` (and
  `result_digest: null`) for a run that exited 0 but produced nothing
  admissible.
- ADR-0013's table predates this case. Counting it as a success would
  manufacture a positive reading, so it is **not counted** (reason
  `completed-without-admitted-result`).
- **Decision needed:** neither, or `failure-count`. The contract translation
  treats it as a failure mode, and the capability produced no result.

### 6.4 `cancelled`

- `tests/test-capability-execution-contract-outcome.sh` holds that no module
  under `tools/` carries a `cancelled` literal, because nothing emits that
  class.
- That guard was **not relaxed**. Stage 2 omits `cancelled` from its table, so
  it is refused as unmapped, the stance `contract_outcome` already takes.
- The suite holds the table's keys plus
  `contract_outcome.UNREACHABLE_OUTCOME_CLASSES` equal to the released
  vocabulary.
- The effect on health is the same as "neither": no observation.

### 6.5 Q-H10-4 — hysteresis and the windowed conditions (pre-existing H5 behaviour, surfaced by H10)

1. **Per-observation hysteresis on a windowed condition.**
   - `evaluate_hysteresis` classifies each observation under `instant`
     aggregation. Under Q-H13-1 every failure observation is `"1"`, so for
     `failure-count gt 3` no single observation violates.
   - Five failures therefore satisfy the windowed entry condition, but the
     hysteresis is `unprovable`. The dimension stays
     `violation-not-established`, so the subject is `unknown`, never
     `degraded`. This fails safe.
   - Conversely, one failure under `gt 3` is a count of 1, `not-satisfied`, so
     `failure-count` is clear. The suite pins both behaviours.
   - **Proposal:** for `windowed_count`, judge continuity by re-evaluating the
     windowed condition at each usable observation's instant.
2. **A duration longer than the freshness policy can never be satisfied.**
   - Usability is judged at the evaluation instant, so observations older than
     `freshness_policy_seconds` cannot be in the run.
   - The canonical fixture envelope (60 s policy, 120 s duration) can therefore
     never degrade.
   - **Proposal:** envelope ingestion refuses `hysteresis.seconds >
     freshness_policy_seconds`, or ADR-0019 states the intended reading.

### 6.6 Q-H10-5 — which dimensions establish `unavailable`

- ADR-0013 defines `unavailable` as "not responding, or heartbeat stale beyond
  its declared threshold", but no rule maps a dimension's violation to it.
- `unavailable` is the one state that subtracts (H16), so H10 never derives it
  from scratch, and it only retains a prior one.
- **Decision needed:** a dimension-to-state rule, for example that an
  established `availability` or `transport-health` violation is `unavailable`.

---

## 7. Tests and validation

### 7.1 Assertion counts (`PASS` lines)

| Suite | Before (`847014e`) | After |
|---|---:|---:|
| test-health-records | 1340 | 1400 |
| test-health-observations | 285 | 303 |
| **test-health-derivation** (new) | — | 110 |
| **test-health-collection** (new) | — | 128 |
| test-health-ingest | 469 | 470 |
| test-capability-health | 796 | 872 |
| test-static | 884 | 886 |
| test-docs-static | 994 | 994 |
| test-health-store / conditions / freshness / hysteresis | 240 / 307 / 217 / 206 | unchanged (fixtures only) |
| test-health-install | 234 | 234 |

### 7.2 New and modified assertions

**New:**

- **Records, Q-H8-1:** schema oracle; 3 admitted digests; 15 malformed forms,
  each refused unechoed; 4 non-strings refused uncoerced; blank; a failed
  collection held to the same form.
- **Records, Q-H10-2:** schema oracle; positive-claim states excluded; module
  equals schema; each of the 7 states with an empty citation; 18 malformed
  sequences for the inert states; CHDEG still non-empty.
- **Observations:** 3 fingerprint refusals through ingestion.
- **Derivation:** every rule in §3, each against a hand-written fixture; the
  store operation's stages; determinism (shuffled, repeated, two stores);
  not installed; no clock.
- **Collection:** agreement with the Capability, Fabric and collectors modules
  and ADR-0013's table; the CHOBS schema; stage 1 facts, fingerprints, eight
  named refusals, identity and absent store; attribution; `ended_at`;
  delayed persistence; idempotency; 11 substitutions and 7 malformed lines;
  Q-H13-1; the piped two-process run; the import boundary and closure.

**Guard transitions:**

- Both modules join every Health module allowlist and every moved-import
  battery.
- 12 impostor names were added.
- `derivation.py` joins the storage-name exemption under the narrower rule
  (it names `allocate_id`, no store base and no production root).
  `outcomes.py` joins the pure-module enumeration.
- The L-10 writer set adds `derivation.py`, and a new assertion requires every
  write in it to name the state kind.

No rule was relaxed.

**Modified:**

- `"sha256:abc"` fixtures (store, conditions, freshness, hysteresis).
- The records sample `"fingerprint"` became `"opaque-token"` (it appears in the
  field name, which the no-echo check reads).

### 7.3 Mutation results

34 mutants over `records.py`, `derivation.py`, `outcomes.py`,
`capability_outcomes.py` and `conditions.py`, run against the four suites, with
the original bytes restored and verified by digest after each.

**33 of 34 are killed:**

- Q-H8-1: no form check; uppercase admitted; prefix match.
- Q-H10-2: all states, no state, or `withheld` may cite nothing.
- H10: findings not retained; exit not required; unestablished read as clear;
  independence dropped; subject-reported counted independent; newest-wins;
  freshness bound dropped; `unavailable` eased; subject-only envelope not
  `insufficient-policy`; earlier instant accepted; same instant overwritten;
  frozen subject evaluated.
- H13: `refused`, `timeout` or `adapter-error` counted; result-missing counted
  as success; unmapped class defaulted; extra fact fields tolerated; repeated
  result; changed result; a missing `ended_at` substituted; lenient JSON;
  stage-1 refusal dropped; `default=str`; a subset fingerprinted; the stage-1
  identity check removed; an absent store read as empty.

**1 equivalent mutant:**

- "collector identity taken from the input" cannot be reached. The closed fact
  schema refuses a fact with a `collector_id` key before that line runs, and
  the "a supplied collector_id is refused" test proves it.

**Changes the first run forced:**

- Two first-run survivors led to a change. An unreachable freshness re-check in
  `derivation.py` was removed (§3.1), and a stage-1 identity test with a
  mismatched process UID was added.
- The final run was at the committed code.

### 7.4 Validation

| Run | Result |
|---|---|
| `tools/dev/run-validation.sh` (full), on the tree committed here | **181/181 steps passed** |
| `tools/dev/run-validation.sh --quick`, on the tree committed here | **156/156 steps passed** |
| At `ed76628` and `7cfee99` alone | the install suite's "pin is current" fails by construction (the pin follows its payload commit); `f043f1a` restores it |

ShellCheck 0.9.0 is on PATH via shellcheck-py 0.9.0.6.

### 7.5 Installer pin consistency (`f043f1a`)

- `COMMIT` `92bc4b3…` → `7cfee992dc136712cc51f443b6ab820bf4333b0b`.
- `records.py` digest `dfbe33d0…53d2` → `24b56b5b…6ea4`. The other 18 digests
  are unchanged; it is a one-line diff.
- The install suite confirms:
  - the pinned commit is an ancestor of HEAD;
  - all 19 pinned digests are the blobs at that commit, recomputed;
  - the pinned blobs are what HEAD carries;
  - a development re-pin is not production-approved;
  - `5131dfc` and `c79da5b` remain ancestors.

---

## 8. Observation replay benchmark (ruling 7, TD-1)

**Method.** `tools/dev/benchmark-observation-replay.py` on schmain.

- The store is filled by direct writes of valid observations, so filling does
  not itself cost the quadratic time being measured.
- **Lookup** is H9's O5 alone: scan, parse and compare. It is timed for an
  absent probe and for a match on the last record.
- **Ingestion** is a whole `ingest_observation`, for a new observation and for
  a replay.
- Each figure is the median of three runs.

Python 3.12.3, Linux 7.0.0-38-generic, 20 CPUs; median of 3 runs.

| stored | fill (s) | lookup, absent (s) | lookup, last match (s) | ingest, new (s) | ingest, replay (s) |
|---:|---:|---:|---:|---:|---:|
| 1,000 | 2.0 | 0.673 | 0.676 | 0.672 | 0.683 |
| 10,000 | 20.3 | 7.037 | 7.160 | 7.230 | 7.097 |
| 100,000 | 785.4 | 70.405 | 72.042 | 74.739 | 73.864 |

Filling 100k took disproportionately longer than 10k (785 s vs 20 s), from directory size and allocation; filling is the fixture set-up and is not on the ingestion path.

**Reading.**

- Lookup is linear, at about 0.7 ms per stored observation.
- It dominates ingestion: a new observation and a replay cost the same,
  because both scan everything.
- The cost is YAML parsing and record validation, not the comparison.

**What follows for H13.**

- One CRES costs one full scan.
- The first collection over C results into a store of N observations costs
  about C × N × 0.7 ms. A re-collection costs the same, because every replay
  scans.
- At 10k stored observations each result costs about 7 s, so collecting 100
  results takes about 12 minutes. At 100k each result costs about 70 s.

**Recommendation.**

- No new database is needed (ruling 7).
- Before H13 is installed, add an in-store index keyed by content fingerprint
  inside the existing lock, or have stage 2 build its replay map once per run
  as it already does for conflicts. Either makes a run linear in N rather than
  C × N.
- This is a decision for the consolidated release, not implemented here.

---

## 9. Known limitations

- **H13 is non-functional on real records** until Q-H13-2 is ruled (§6.1).
- `capability-outcome` is not in `tools.collectors`' registry (§6.2).
- The CHDEG representation of inert-state and current-evidence moves is
  unresolved (§4). H11 is blocked on it.
- Windowed-count hysteresis, and durations longer than the policy (§6.5).
- `unavailable` is never derived from scratch (§6.6).
- Linear replay lookup (§8).
- `evidence_builder.fingerprint` still uses `default=str` (Observation plane;
  §2).
- Derivation reads every observation in the store for each subject: linear,
  like replay.
- The `setpriv` transition is designed, not demonstrated (§5.6).
- `store.py`'s lock docstring is still stale. `store.py` was not modified, per
  ruling 5.

---

## 10. Decisions required

| ID | Question | Recommendation |
|---|---|---|
| Q-H11-1 | CHDEG representation of moves without a violation proof (§4) | `transition_basis` enum with per-basis requirements |
| **Q-H13-2** | CRES `recorded_at` is a YAML timestamp (§6.1) | (a) one ruled, typed `isoformat` rendering of `recorded_at` |
| Q-H13-3 | Registering `capability-outcome` (§6.2) | a ruling on manifest-only registration or Health's compiled set |
| Q-H13-4 | `completed` without an admitted result (§6.3) | ruling: neither, or failure |
| Q-H10-4 | Windowed hysteresis; duration > freshness policy (§6.5) | windowed continuity re-evaluation; refuse or document the duration bound |
| Q-H10-5 | Which dimensions establish `unavailable` (§6.6) | an explicit dimension→state rule |
| — | H13 production launch design (§5.6) | review the unit and launcher text |
| TD-1 | Replay index before H13 installation (§8) | per-run replay map or in-store fingerprint index |

---

## REVIEW PACKAGE

```
Task:                   Q-H8-1 closure; H10 state derivation and H13 execution-outcome
                        collector, fixture-only; ADR/schema updates; installer re-pin;
                        replay benchmarks
Files Changed:          CLAUDE.md; tools/health/records.py; tools/health/derivation.py (new);
                        tools/health/outcomes.py (new); tools/health_collection/ (new);
                        CHOBS and CHSTATE schemas; ADR-0013; provisioning/health/
                        install-health-runtime.sh; tests: derivation and collection (new),
                        records, observations, store, conditions, freshness, hysteresis,
                        ingest, capability-health, static, docs-static, capability-fabric;
                        run-validation.sh; ci.yml; tools/dev/benchmark-observation-replay.py;
                        this report; the ledger
Tests Executed:         §7; 34 mutants (33 killed, 1 equivalent); quick and full validation
Commands Run:           the suites; the mutant runner; run-validation.sh (ShellCheck 0.9.0);
                        the benchmark; git push
Known Risks:            H13 refuses every runtime-written CRES until Q-H13-2 (§6.1); CHDEG
                        cannot record inert moves (§4); windowed hysteresis never degrades
                        (§6.5); linear replay (§8)
Architecture Decisions: AD-H10-1..6; two-stage H13 with identity compiled into stage 2;
                        cancelled refused as unmapped; completed-without-result not counted
Questions for Reviewer: Q-H11-1, Q-H13-2, Q-H13-3, Q-H13-4, Q-H10-4, Q-H10-5; the launch design
```
