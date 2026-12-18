# ENG-0006 — H8/H9 rulings applied; H10 and H13 review packages

**Status:** rulings 1, 2, 3, 5 and 6 applied on schmain; rulings 4 and 7
answered here without implementation. **H10 and H13 are not started.** No
timer is implemented or installed. schai was not contacted.
**Branch:** `arch/eng-0006-health-runtime`. **Baseline:** `33f0f7f`.

| Commit | Content |
|---|---|
| `dcc8dfd` | ADR-0013 amendments (rulings 3 and 6); CHSTATE trigger declaration and its assertions |
| `92bc4b3` | Q-H3-3: canonical measured values with per-unit domains (ruling 1); ADR-0019 amendments (rulings 1 and 2) |
| `0d7e30f` | development installer re-pin to `92bc4b3`; per-commit bootstrap path (ruling 5) |
| this commit | this report, the ledger |

---

## 1. Rulings applied

### Ruling 1 — Q-H3-3 (implemented)

A collected `measured_value` must now meet two rules:

- **Grammar.** It is a decimal string matching the envelope's own
  `condition_value_grammar`, the single spelling ruling O-12 set for
  thresholds.
- **Domain.** It lies inside the domain its unit declares.

| Unit | Domain name | Rule (exact `Decimal`) |
|---|---|---|
| `boolean` | `zero-or-one` | exactly `"0"` or `"1"` |
| `count`, `items` | `non-negative-integer` | no fractional part, `>= 0` |
| `seconds`, `milliseconds` | `non-negative` | `>= 0` |
| `percent` | `zero-to-one-hundred` | `0 <= v <= 100` |

There is no rule common to all units. A unit with no entry is refused
(`undeclared-domain`) rather than given a default, and the suite requires the
domain map to cover exactly the declared units. The following are all refused,
never converted:

- native numbers, booleans and `Decimal` objects;
- `NaN`, `Infinity` and `inf`;
- exponents, a sign on zero, leading or trailing zeros, padding, and a trailing
  newline.

Refusals reuse `field-type-invalid` (with the domain name as the detail) and
`decimal-not-canonical`. They never echo the value. **No record field, unit or
refusal code was added.** The CHOBS schema declares four keys:

- `measured_value_representation`;
- `measured_value_grammar`;
- `measured_value_domains`;
- `measured_value_domain_by_unit`.

**Conflicts checked, as the ruling required.** None of the following is an
architectural conflict, so no requirement was changed:

- **ADR-0019 "Integers are decimal strings with no fractional part".**
  Consistent with the new rule.
- **`_decimal_text` "no range restriction is imposed: none is declared".**
  That text is about thresholds and still holds for them; a measurement
  domain is now declared, separately.
- **`windowed_count` ignores values.** The values are still typed.
- **Percent over 100 on multi-core tools.** The ruling fixes 0–100, so a
  collector must normalise.

One test expectation did conflict: `test-health-conditions.sh` equated
measured `"1.0"`, `"2.0e3"` and `"-0"` with canonical thresholds. Those
spellings moved to the threshold side, which the evaluator still reads
leniently. Every equivalence is still asserted. The evaluator's own refusal of
a bad measured value is now unreachable through `parse()`, so it is kept as
defence in depth and still exercised, through an unvalidated `HealthRecord`.

### Ruling 2 — Q-H5-1 (documentation)

ADR-0019 gains a section, "Consumers of the hysteresis result". It sets three
rules:

- Hysteresis answers only whether a transition is established.
- Clear and unknown are the condition evaluator's answers.
- Hysteresis never turns missing, stale or insufficient evidence into a clear
  result.

No code changed.

### Ruling 3 — collector identity (documentation; H13 plan in §4)

ADR-0013 "Collector identity" now states three rules:

- **Necessary, not sufficient.** Membership in the collector set is required,
  but it does not establish provenance.
- **Held by the authorised path.** The authoritative set belongs to the
  authorised collection path; the submitter can neither supply nor extend it.
- **A claim, not an authentication.** A `collector_id` in a payload is a claim.

H8/H9 adds no authentication infrastructure.

### Ruling 5 — development installer pins (implemented)

**A pin update cannot share a commit with the change it pins.** The installer
reads every payload from `COMMIT`, which must already contain the new bytes.
So the change lands at `92bc4b3` and the re-pin follows at `0d7e30f`.
`test-health-install.sh` fails at `92bc4b3` alone ("the pin is current"), as
that commit's message records, and passes at every later commit. This is the
narrowest reading of "in commits that modify pinned runtime files" the
installer's design allows.

**Pin consistency at `0d7e30f`:**

```
COMMIT="92bc4b3a4eaa2870b20b9f112af1a5b49c334080"
tools/health/records.py  d54a6b10…474c (5131dfc)  ->  dfbe33d0…53d2 (92bc4b3)
the other 18 digests      unchanged (their blobs are identical at 5131dfc and 92bc4b3)
PASS: the pinned commit 92bc4b3a4eaa is an ancestor of HEAD
PASS: all 19 pinned digests are the blobs at the pinned commit, recomputed here
PASS: the pinned blobs are what HEAD carries, so the pin is current
PASS: the accepted H18 runtime 5131dfc is still an ancestor of HEAD
PASS: the accepted H18 installer c79da5b is still an ancestor of HEAD
PASS: the installer says it is a development revision and names the accepted release
```

**Distinguishing development from production:**

- **Installer header.** It reads "DEVELOPMENT REVISION". It names runtime
  `5131dfc` with installer `c79da5b` as the accepted release.
- **`--bootstrap-instructions`.** It ends: "Only a commit named by a review
  record is production-approved; a development re-pin is not."
- **README.** It has a table separating the accepted release from HEAD.

**Bootstrap path corrected.** Each installer goes to
`/root/kyri-health-install/<commit>/`. The suite now asserts the per-commit
path and the absence of the flat path.

**Store lock docstring.** `store.py` was not modified, so its correction is
still pending, per the ruling.

**H18 evidence preserved, not rewritten.** The install suite's split-recovery
cases previously ran HEAD's installer as "the corrected installer". They now
run the accepted `c79da5b` bytes, digest-checked against `27f00b8d…cb7a`.
HEAD's runtime differs from `5131dfc`, and HEAD's installer correctly refuses
to adopt it.

**Upgrade path (new finding).** The ceremony repairs nothing, so a newer
installer refuses the accepted runtime and leaves it untouched. The upgrade is
`c79da5b --uninstall`, which removes the runtime and keeps the account, store
and approvals, followed by `--install` with the new installer. The suite
rehearses this sequence on a fixture. The consolidated release's review record
must spell it out.

### Ruling 6 — autonomous evaluation (documentation and schema)

**ADR-0013.** The evaluation-trigger sentence is replaced, and the old text
is quoted in place. An invocation is an operator command or a one-shot run of
a restricted evaluator started by an operator-authorised, root-installed
systemd timer. Authorising the schedule authorises its runs. The amendment
also requires:

- no resident Health process;
- no evaluation in response to evidence arriving;
- no overlapping writers;
- deterministic runs;
- no remediation authority;
- no Fabric behaviour change.

The timer is the initial mechanism, not a permanent prohibition on others.

**CHSTATE schema.** It keeps `evaluation_trigger: explicitly-invoked` and
`background_writer: none`, and adds three declarations, each pinned by the
records suite:

- `evaluation_invocations: [operator-command, operator-authorised-oneshot-timer]`;
- `concurrent_evaluation_writers: forbidden`;
- `evaluation_grants_remediation_authority: false`.

### Ruling 7 — observation scalability (recorded)

**TD-1.** Replay lookup in `ingest_observation` (O5) reads and compares every
stored observation inside the store-wide lock. Cost is linear in the store
size and blocks envelope ingestion while it runs.

**Before the consolidated release:**

- Benchmark at 1,000, 10,000 and 100,000 stored observations on fixture roots,
  on schmain and, if the operator allows, on a non-production path on schai's
  file system.
- Measure two things separately: (a) O5 lookup alone, and (b) end-to-end
  ingestion, accepted and replayed.
- Report the median and p95 over repeated runs, and the lock-hold time.

**No index or new storage is proposed until the numbers exist.** If the
numbers require one, the smallest candidate is a key file per replay key
inside the existing store layout, which is a store change and would need
review.

---

## 2. Test results

| Suite | Assertions before (`33f0f7f`) | After |
|---|---|---|
| `test-health-records.sh` | 1006 | 1340 |
| `test-health-conditions.sh` | 297 | 307 |
| `test-health-observations.sh` | 223 | 285 |
| `test-health-install.sh` | 223 | 234 |

**New assertions:**

- **Records:**
  - schema oracle: the grammar is the envelope's, every unit has a domain,
    and the module equals the schema;
  - 14 canonical values × 6 units checked against an oracle written from each
    domain's meaning, with every refusal checked for code, field, domain and
    no echo;
  - 13 non-canonical spellings and 21 non-decimal or non-string values × 6
    units;
  - undeclared unit; a failed collection is not domain-checked;
  - three trigger declarations.
- **Conditions:** H1 refuses each bad measured value by name; the evaluator
  still refuses each through an unvalidated record.
- **Observations:** ten new O3 refusals (with an unchanged store and no
  identifier consumed); percent 100 and boolean 1 admitted.
- **Install:**
  - per-commit bootstrap path; no flat path; the development statement;
  - the accepted commits remain ancestors; the development header;
  - `c79da5b` digest check;
  - four upgrade-path steps.

**Modified assertions:**

- Conditions: the equivalence pairs were re-sided; the measured-value refusal
  loops now use unvalidated records.
- Records: the enum loop sets `measured_value` to `"1"` when it swaps
  dimension.
- Install: eight split cases now run `c79da5b`.

**Mutants of the Q-H3-3 rule, all killed (records, observations and
conditions suites):**

| # | Mutant | Suites failing |
|---|---|---|
| M1 | value check removed | 3 |
| M2 | lenient grammar instead of canonical | 2 |
| M3 | no percent upper bound | 2 |
| M4 | fractional count accepted | 2 |
| M5 | boolean accepts any non-negative | 2 |
| M6 | undeclared unit defaults open | 1 |
| M7 | negative durations accepted | 1 |
| M8 | percent domain drifts from the schema | 2 |

**Validation at `0d7e30f`**, with ShellCheck 0.9.0:

```
tools/dev/run-validation.sh --quick   154/154 steps
tools/dev/run-validation.sh           179/179 steps
```

---

## 3. Q-H8-1 — what `source_fingerprint` means (ruling 4; nothing implemented)

**Architectural meaning.** ADR-0013 and `docs/health/observation-model.md`
say that CHOBS carries `collector_id` and `source_fingerprint` as "exactly
the two fields the released `observation` schema already requires, reused
rather than reinvented". Its meaning is therefore inherited from
`platform-model/schemas/observation.schema.yaml` (ADR-0004), which lists it
as required and declares no form.

**Existing producer.** There is exactly one:
`tools/observation/evidence_builder.py:39-54` `fingerprint()`. It computes
`"sha256:" + hex(SHA-256(json.dumps({collector_id, status, facts,
errors-after-redaction}, sort_keys=True, separators=(",", ":"),
default=str)))`.

**Existing consumers:**

- `tools/observation/deduplicator.py:find_duplicate` uses it as a
  **content-identity key**, together with target, collector, fact namespace
  and status, to recognise a repeated collection.
- `build_evidence_record` copies it into the evidence record's
  `content_fingerprint`.
- In Health, `records.py` checks only for non-empty text, and H9 replay
  compares it as one member of the whole record.
- No Health producer exists yet.

**What it is and is not:**

- **It is** a deterministic, unkeyed **content digest**: an identity of *what
  was collected*, so the same content collected twice yields the same value.
- **It is not** an authentication or a signature. Anyone holding the content
  can compute it.
- **It is not** the separate `tools/platform_model/evidence_fingerprint`
  (six fields, strict canonical JSON, no coercion), which the Fabric
  recomputes. That module's docstring says the two "cover a different
  preimage" and are not substitutes.

**A weakness.** The runtime producer uses `default=str`, which stringifies
values JSON cannot represent. That is the implicit coercion the platform
otherwise refuses. It does not affect Health today, because no Health
producer exists.

**Recommendation.** It is a cryptographic digest by its only producer, so
declare that rather than reinterpret it:

1. **Form.** `'^sha256:[0-9a-f]{64}$'` on CHOBS (one schema key), enforced in
   `records.py`, which is pinned and therefore needs a re-pin.
2. **Input bytes.** Per collector, stated in that collector's reviewed
   specification and never left to the producer. For the H13 CRES collector:
   SHA-256 over the CRES record's canonical bytes under
   `tools.common.canonical_json` (`kyri-strict-canonical-json/v1`, already in
   the installed closure). The record is read through the authorised path,
   minus nothing. The fingerprint then names exactly which Capability record
   the observation came from. A reviewer with read access can recompute it,
   and identical CRES content yields identical fingerprints.
3. **Meaning.** The fingerprint identifies the source evidence. It does not
   authenticate the collector; provenance is §4's subject.
4. **Fixtures.** Fixtures that use `"sha256:abc"` change with the form rule.

These four points are the decision requested. Nothing is implemented.

---

## 4. H13 boundary review package — execution-outcome collector (CRES → CHOBS)

**Source:** ENG-0006-D §3 E1, §5, §8; ADR-0013 "Execution outcomes as health
evidence"; the CHOBS attribution keys.

### 4.1 Facts that constrain the design

| Fact | Source |
|---|---|
| Health modules may not import `tools.capability`, `tools.fabric`, `tools.trust` or `tools.collectors` | AST guard in `test-capability-health.sh`; the records suite's banned list |
| `tools.collectors.registry` imports `tools.trust.gateway` | H8/H9 AD-1 |
| The Capability Runtime may not import or name Health (`tools.health`, `health`, `liveness`, `heartbeat`) | `test-capability-runtime.sh:143-145`, which must pass unaltered |
| The Capability store reader is `CapabilityStore.open_for_read(root, expected_uid=, expected_gid=)`. It refuses a store whose owner is not the expected one | `tools/capability/store.py:173` |
| CRES carries `invocation_record_id` and `outcome_class`. CINV carries `instance_id`. **The subject is therefore reachable without reading the Fabric** | `tools/capability/records.py:47, 80-83` |
| On schai the Capability store is owned by `cschott` (1000:1000). The Health store is `kyri-health` 0700 (996:986) | ENG-0005 and H18 records; the modes are confirmed by §7's discovery block |
| The registered collector ids are `configuration-render`, `example-synthetic`, `git-repository` and `manual-attestation`. None is a CRES collector | `build_default_registry().ids()` |

### 4.2 How collector identity is established

1. A new collector identifier, proposed as `capability-outcome`, is
   registered in `tools.collectors`, so the closed registry stays the one
   authority (ADR-0013).
2. The ingestion helper that H13 adds is root-installed. It is compiled with
   a reviewed constant `frozenset({"capability-outcome"})`. A test holds that
   constant to the registry. **Nothing a submitter supplies can extend it.**
   This is ruling 3's first requirement, and it is what AD-1 already
   anticipated.
3. **The helper does not accept a `collector_id` from its input.** The helper
   *is* the collector. It reads CRES itself and writes the identifier it was
   built with, so a payload has nowhere to claim an identity. This is ruling
   3's second requirement: identity comes from the code path, not from a
   string.

### 4.3 How CRES is read without unauthorised Capability store access

**The constraint.** No single process can both read `/data/kyri/capability-runtime`
(as `cschott`) and write `/var/lib/kyri/health` (as `kyri-health`) without
either new privilege or a handoff. The options:

| | Shape | Evidence integrity | Cost or risk |
|---|---|---|---|
| **H13-A** | **Two stages in one root-installed one-shot unit.** Stage 1 runs as `cschott`: the reviewed reader opens the store read-only and emits CHOBS payloads on a pipe. Stage 2 runs as `kyri-health`: the H9 ingestion, with the set compiled in. Both are root-owned code under `/usr/lib/kyri/health`, sandboxed as the verify unit is | stage 1 runs as an account an agent may use | no permission change to the Capability store; the handoff is a pipe between two processes systemd starts, never a file in writable space |
| H13-B | grant `kyri-health` read access to the Capability store (group or ACL); one process | one identity, one process | **changes the Capability store's permissions**, which is a Capability-plane change outside H13's authority |
| H13-C | the operator exports CRES with `tools.capability.cli inspect`; Health ingests the export | weakest: the export is an unauthenticated file | manual, and not repeatable by a timer |

**Recommendation: H13-A.** It needs no new privilege and changes nothing in
another plane.

**Its limit, stated plainly.** CRES records are written by `cschott`. A
process able to forge a CRES can already mislead any reader of that store,
H13 included. H13 therefore establishes **provenance up to the Capability
store**: "the reviewed collector derived this observation from the CRES whose
canonical bytes hash to F" (Q-H8-1). Authenticating CRES itself is a
Capability-plane question and out of scope.

**Code placement.** The stage-1 reader cannot live in `tools/health` (no
`tools.capability` import), nor in `tools/capability` (which may not name
Health). The proposal is a new top-level package, for example
`tools/health_collection/`:

- it may import `tools.capability.store`, `tools.capability.records` and
  `tools.common`;
- it may **not** import `tools.health`, `tools.fabric` or `tools.trust`;
- it emits plain mappings.

Stage 2 is the existing H9 code. Two consequences follow:

- **The installed closure grows.** It gains the read-only Capability modules
  and their imports. The boundary review should approve that list
  explicitly.
- **Import boundaries.** The Capability→Health barrier test is untouched. A
  new guard pins the stage-1 package's imports.

### 4.4 How provenance is preserved

Each CHOBS written by H13 carries the following fields:

| Field | Value |
|---|---|
| `collector_id` | the compiled constant |
| `source_fingerprint` | over the CRES canonical bytes (Q-H8-1) |
| `provenance` | `{"class": "observed", "capability_result_id": "CRES-…", "invocation_record_id": "CINV-…"}` |
| `observed_at` | the CRES `recorded_at`; `ended_at` is the alternative, for review |
| `subject_id` | the CINV's `instance_id` |

**Attribution.** The mapping is the ADR-0013 table, and an unmapped class
refuses:

- `completed` counts as success;
- an outcome attributed to the instance counts as failure;
- `refused` and `cancelled` count as neither;
- `adapter-error`, `serialisation-failure`, `timeout` and `interrupted` never
  reach `failure-count` (D2).

**Emission model (needs a ruling: Q-H13-1).** `windowed_count` counts
observations, not values, so the natural emission is **one CHOBS per CRES**:

- `failure-count`: `"1"` when the outcome is attributed to the instance;
- `success-count`: `"1"` when it is `completed`.

H9 replay makes a second run over the same CRES a no-op, because the record
is identical. That makes the collector idempotent by construction, and AD-3
(whole-record replay) is then the right key.

### 4.5 H13 and H14, and the Fabric prohibition

**H13 reads only the Capability store.** The subject comes from CINV, so H13
needs no Fabric read. Whether the instance still exists or is admitted is not
H13's question. Health records evidence about an identifier; H9 L-3 already
records the absence of a subject-existence check.

**H14 is the reverse direction.** It is the Fabric's only read path *into*
Health, and it reads only the Health store. Neither increment gives Health a
read of the Fabric store. If a future need arises to confirm a subject
against the Fabric, it must be a separately reviewed read-only path.

### 4.6 Dependency ordering

The approved consolidation remains valid, with one refinement.

**Order:**

1. H10 (derivation)
2. H13 (CRES collector)
3. H11, H12 and H17
4. H14, alongside H11/H12

**H10 and H13 in parallel:**

- **They share nothing in code.** H10 consumes CHOBS from the store. H13
  produces CHOBS through H9.
- **Their review questions are disjoint.** H10's are Q-H10-1, Q-H10-2 and
  Q-H10-3 (§5). H13's are §4.3 and Q-H13-1.
- **The refinement.** H13 depends on Q-H8-1 (fingerprint form) and Q-H13-1
  (emission model). H10's fixtures should use Q-H13-1's emission model, so
  Q-H13-1 should be ruled before H10's windowed-count fixtures are written.

**Prerequisite for production.** An envelope declaring `failure-count` waits
for H13's emission model; the first-envelope runbook already says so.

### 4.7 Questions for the H13 boundary review

- §4.3: approve H13-A, and the new package with its import list.
- Q-H8-1: the form and preimage (§3).
- Q-H13-1: one observation per CRES, with the value `"1"`.
- `observed_at`: `recorded_at` or `ended_at`.
- The `capability-outcome` identifier, and its registration in
  `tools.collectors`.

---

## 5. H10 architecture review package — state derivation

**Source:** ENG-0006-D §3 D1c; the CHSTATE schema; ADR-0013; ADR-0019 as
amended (ruling 2); the H5 report's Q-H5-1.

### 5.1 The contract ruling 2 fixes

For each declared dimension, taking the entry condition:

| Condition result | Dimension standing | Supports `healthy`? |
|---|---|---|
| `unknown`, any reason | unknown; the reason goes into `reason` | no; one unknown dimension prevents `healthy` |
| `not-satisfied`, freshness `current` | clear; cites the observation | yes, if at least one clear dimension comes from a collector other than the subject |
| `not-satisfied`, freshness not `current` | unknown (`stale_may_support_healthy: false`) | no |
| `satisfied`, hysteresis `satisfied` | violating with proof; a transition is recordable | no |
| `satisfied`, hysteresis `unsatisfied` or `unprovable` | violation not yet established | no; Q-H10-1 |

### 5.2 Q-H10-1 — a violation not yet established

**Decision text.** Decision package `2026-11-30`, §2.5: "With no prior state, a
violation that is not yet sustained (last row above) needs a written state.
The recommendation is `unknown` with reason `violation-not-yet-sustained`. It
is never `healthy`, and never `degraded` without proof."

**Schema constraints:**

- **CHSTATE:**
  - `default_state: unknown`;
  - `unknown_may_clear_prior_finding: false`;
  - `stale_may_support_healthy: false`;
  - `states_supporting_positive_claim: [healthy]`;
  - `first_evaluation_is_transition: false`;
  - `reason_required_for_all_states: true`.
  `reason` is written text, not a code (schema `:246-248`).
- **CHDEG:**
  - `records: all-health-state-transitions`;
  - `unprovable_transition: refuse`;
  - every transition carries the hysteresis proof (ADR-0019 "What a
    transition must record").

**Recommended resolution:**

| Prior state | Written state |
|---|---|
| none | `unknown`, reason naming the dimension and "entry condition violated, not yet established". Its first evaluation is not a transition, so no CHDEG is written |
| `degraded` or `unavailable` | the prior state stands. It is re-written, citing the current observations, and is unchanged, so no CHDEG is written |
| `healthy` | see Q-H10-3 |

No new state or code is needed: `reason` is free text.

### 5.3 Q-H10-2 — an evaluation that found no observation

**Decision text.** Decision package §2.5: "The non-empty
`derived_from_observation_ids` rule means an evaluation that found *no*
observation cannot be recorded. If 'ran and found nothing' must be
distinguishable from 'never ran', that needs a narrow schema ruling: an empty
citation permitted for `unknown` only."

**Schema constraints:**

- CHSTATE `required_fields` includes `derived_from_observation_ids`, with the
  comment "A state that cited nothing could not be re-checked, which would
  make it an opinion" (`:244`).
- `records.py:787` (`_id_sequence`) refuses an empty sequence for **every**
  state.

**A wider consequence.** The same rule makes `unmonitored` (no envelope) and
`insufficient-policy` unwritable when no observation exists. Both are states
whose cause is usually the absence of anything to cite.

**Alternatives:**

| | Change | Effect |
|---|---|---|
| a | no change; write no CHSTATE when there is nothing to cite | "never ran" and "ran, found nothing" look the same in the store; the timer's journal is the only record of a run. Meets the stated requirement, because a clear result still always has a record |
| **b** | **permit an empty citation for the inert states only (`unknown`, `unmonitored`, `insufficient-policy`); `healthy`, `degraded` and `unavailable` keep the non-empty rule** | every run leaves a record; an empty citation can never support a positive claim or a subtraction. Costs one schema rule, a `records.py` change (re-pin) and a schema comment amendment |
| c | cite the envelope instead | conflates policy with evidence; rejected |

**Recommendation: b.** It is the smallest change that makes an evaluation
which ran auditable. A timer-driven evaluator makes that matter: without it,
a run that found nothing leaves no record in the store. The schema comment
needs rewording. An inert state citing nothing is re-checkable as "no
observation for this subject at `evaluated_at`", given the append-only store.

### 5.4 Q-H10-3 (new) — leaving `healthy` without a provable transition

**The constraint.** CHDEG records *every* state transition, including
movement between non-findings, and refuses an unprovable one. ADR-0019
defines the proof only for entry into and exit from a violating condition.

**The gap.** Two situations need to leave `healthy` without such a proof:

- a `healthy` subject whose collector stops reporting (the dimension becomes
  `unknown`);
- a `healthy` subject with a violation not yet established (Q-H10-1).

Either the next CHSTATE stays `healthy`, which would be a positive claim
without current evidence and is forbidden, or it moves to `unknown`, which is
a transition CHDEG cannot prove.

**Options:**

1. Declare a transition into an inert state as recordable without
   hysteresis, citing the evidence gap. That is a CHDEG schema ruling.
2. Declare that a move into an inert state is not a transition at all.
3. Leave the history to CHSTATE alone.

**Recommendation: option 1.** It keeps "every transition recorded" true, and
an inert state subtracts nothing, so a cheap transition into one cannot
change eligibility. **This blocks H10 and H11 and needs the architecture
review's ruling.**

### 5.5 H10's other open points

- **Placement and installation.** Derivation reads envelopes and observations
  and writes CHSTATE. It belongs in a new `tools/health/derivation.py`.
  Writing CHSTATE adds a writer to the L-10 guard.
- **Evaluator surface.** The restricted one-shot entry point for the timer
  (ruling 6) is H10's surface, but its unit and install belong to the
  consolidated installer.
- **Q-H10-1 and Q-H10-3 interact.** Rule them together.

---

## 6. Known limitations

- **TD-1:** linear replay lookup (ruling 7). The benchmark is still owed.
- **Self-reports admitted.** H9 admits a self-report, and H10 must discount
  it (AD-6).
- **No subject-existence check** (L-3).
- **Unenforced fingerprint form.** `source_fingerprint`'s form is not
  enforced until Q-H8-1 is ruled.
- **Lock docstring.** `store.py` still describes the lock as envelope-only
  (ruling 5: fix it when `store.py` is next modified).
- **Upgrade is rollback then install.** An upgrade from the accepted runtime
  is a rollback followed by an install, not an in-place upgrade. Between the
  two steps no helper exists, so verify does not run.
- **The intermediate commit fails one suite.** `92bc4b3` alone fails the
  install suite (§1, ruling 5).

## 7. Production discovery and preflight (read-only; for the operator)

Run on schai as `cschott`, in a session that hosts no agent. The commands
change nothing: no checkout, approval, ingestion or `systemctl start`. They
produce the evidence for choosing the subject (§1 of the first-envelope
runbook) and §4.1's store facts for the H13 review.

```bash
# --- 0. Session and host ------------------------------------------------------
ps -u "$(id -un)" -o pid,comm            # expect: no agent process
hostname; id; date --iso-8601=seconds
git -C /opt/schott-platform rev-parse HEAD
git -C /opt/schott-platform status --short | head

# --- 1. The accepted Health runtime is unchanged and the store is empty -------
sudo bash /root/kyri-health-install/c79da5b24af842485cb02c285d894416c66435d5/install-health-runtime.sh --verify-installed
                                          # expect: VERIFIED
sudo -u kyri-health /usr/libexec/kyri-health-verify; echo "exit $?"
                                          # expect: "status": "clean", "heads": [], exit 0
systemctl list-timers kyri-health-verify.timer --no-pager
journalctl -u kyri-health-verify -n 5 --no-pager
sudo ls -la /var/lib/kyri/health-approvals

# --- 2. Store ownership and modes (H13 boundary review input) -----------------
stat -c '%n %U:%G %u:%g %a' /data/kyri /data/kyri/capability-runtime \
  /data/kyri/capability-runtime/* /var/lib/kyri /var/lib/kyri/fabric
sudo -u kyri-health test -r /data/kyri/capability-runtime \
  && echo "kyri-health CAN read the capability store" \
  || echo "kyri-health cannot read the capability store"

# --- 3. Subject discovery (Capability, then Fabric), read-only ----------------
cd /usr/lib/kyri/python
python3 -m tools.capability.cli inspect \
  --store-root /data/kyri/capability-runtime \
  --expected-uid "$(id -u)" --expected-gid "$(id -g)" \
  --kind capability-result
python3 -m tools.capability.cli inspect \
  --store-root /data/kyri/capability-runtime \
  --expected-uid "$(id -u)" --expected-gid "$(id -g)" \
  --kind capability-invocation
python3 -m tools.fabric.cli inspect \
  --store-root /var/lib/kyri/fabric \
  --expected-uid "$(id -u)" --expected-gid "$(id -g)" \
  --kind capability-instance
# Then, for the chosen records:
#   ... tools.capability.cli inspect ... --kind capability-result     --identifier <CRES>
#   ... tools.capability.cli inspect ... --kind capability-invocation --identifier <CINV>
#   ... tools.fabric.cli     inspect ... --kind capability-instance   --identifier <CINST>
```

**What to bring back:**

- every command's output, unedited;
- for the chosen chain:
  - CRES `outcome_class`, `invocation_record_id`, `recorded_at` and
    `ended_at`;
  - CINV `instance_id`;
  - CINST status;
  - whether a later CINST serves the same capability.

If any inspect command refuses on ownership, stop and bring back the refusal.

## 8. Remaining architecture decisions

| ID | Decision | Blocks |
|---|---|---|
| Q-H8-1 | `source_fingerprint` form and per-collector preimage (§3) | H13 |
| Q-H10-1 | state for a violation not yet established (§5.2) | H10 |
| Q-H10-2 | empty citation for inert states (§5.3) | H10 |
| Q-H10-3 | transitions into inert states (§5.4) | H10, H11 |
| H13 §4.3 | two-stage collection, new package and closure growth | H13 |
| Q-H13-1 | one observation per CRES, value `"1"` (§4.4) | H13; H10 fixtures |
| AD-3 | whole-record replay as the dedup key (confirmed by Q-H13-1) | — |

## REVIEW PACKAGE

```
Task:                   Apply H8/H9 rulings 1-7; Q-H8-1 analysis; H10 and H13 review packages;
                        production discovery commands
Files Changed:          tools/health/records.py; platform-model/schemas/capability-health-
                        {observation,state}.schema.yaml; docs/decisions/ADR-0013, ADR-0019;
                        provisioning/health/install-health-runtime.sh, README.md;
                        tests/test-health-{records,conditions,observations,install}.sh;
                        this report; docs/history/v1.0-engineering-ledger.md
Tests Executed:         §2; run-validation.sh quick 154/154 and full 179/179 at 0d7e30f
Commands Run:           the four suites before and after; 8 mutants; run-validation.sh
                        quick and full with ShellCheck 0.9.0
Known Risks:            92bc4b3 alone fails the install suite; upgrade is rollback + install;
                        Q-H10-3 blocks H10/H11
Architecture Decisions: per-unit domain map with no default (ruling 1); pin follows its
                        payload commit (ruling 5); H18 split evidence replayed with c79da5b
Questions for Reviewer: §8
```
