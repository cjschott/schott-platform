# ENG-0006 — Decision package: Q-H3-3, Q-H5-1 and the evaluation trigger

**Status:** for review. **Nothing in this package is implemented.** Each
section gives the existing decision text and its source, the relevant schema
text, the constraints in the current code, the alternatives, and a recommended
minimal resolution with the exact changes.
**Branch:** `arch/eng-0006-health-runtime`. **Baseline:** `938dc43`.

A constraint applies to every resolution that changes code. All of
`tools/health/` except the new `observations.py`, plus three modules of
`tools/common`, is installed on schai and pinned by the H18 installer. The
pins are commit `5131dfc` and 19 SHA-256 digests.
`tests/test-health-install.sh` asserts that the pinned blobs equal HEAD ("the
pin is current"). **A change to an installed module therefore fails
validation unless the same commit re-pins the installer.** §4 asks for a
ruling on how that is handled during consolidated development.

---

## 1. Q-H3-3 — the representation of `measured_value`

### 1.1 Existing text

Source: `docs/development/reports/eng-0006/2026-10-16-eng-0006-h3-condition-grammar-evaluator.md:237-259`.

> **Nothing anywhere declares what a `measured_value` is.** CHENV declares
> `condition_value_representation: decimal-string` for the *threshold*; CHOBS
> declares nothing for the *measurement*, and `docs/health/observation-model.md`
> says only that a failed collection has none.
>
> Consequently **H1 does not type-validate it at all** — verified: a `collected`
> observation carrying `"banana"`, `True`, `1500`, `[1]`, `{"a": 1}`, `"NaN"` or
> `"Infinity"` is accepted by `parse()` today. […]
>
> H3 refuses a non-decimal or non-finite measured value **at evaluation time**,
> because ADR-0019 requires the comparison to be an exact decimal one and that is
> unsatisfiable otherwise. A consequence worth the reviewer's attention: the
> `boolean`-unit dimensions (`availability`, `transport-health`) therefore have
> to be written as `"1"` and `"0"`, since `"true"` is not a decimal — and nothing
> declares that either.
>
> *RECOMMENDATION:* declare `measured_value`'s representation on CHOBS and add
> the matching H1 refusal, as a small increment of its own.

The H6 readiness assessment (`2026-10-22-eng-0006-h6-readiness-assessment.md:280-283`)
lists it as **required before H9**.

### 1.2 Relevant schema and ADR text

- `platform-model/schemas/capability-health-observation.schema.yaml:54-56`
  lists `measured_value` as required, with only the comment "Null when
  collection_status is not 'collected'". No representation is declared.
- `platform-model/schemas/capability-health-envelope.schema.yaml:217-226`:

  ```yaml
  condition_value_representation: decimal-string
  # ENG-0006-H7a (ruling O-12). One spelling per value. […]
  condition_value_grammar: '^(0|-?[1-9][0-9]*(\.[0-9]*[1-9])?|-?0\.[0-9]*[1-9])$'
  ```

- `docs/decisions/ADR-0019-health-condition-grammar.md:74-78`:
  "A **decimal string**, compared as an exact decimal. Not a binary float […]
  Integers are decimal strings with no fractional part." The text concerns
  thresholds and is silent on measurements.
- ADR-0019's unit table gives `availability` and `transport-health` the unit
  `boolean`.

### 1.3 Constraints in the current code

| Where | Behaviour |
|---|---|
| `tools/health/records.py:681-694` (`_validate_observation`) | only presence/absence against `collection_status`; any non-null value accepted |
| `tools/health/records.py:224-272` (`_decimal_text`) | lenient finite decimal grammar; used for evaluator thresholds |
| `tools/health/records.py:268-284` (`_canonical_decimal`) | the envelope's one-spelling grammar (ruling O-12) |
| `tools/health/conditions.py:131-139` (`_decimal_of`) | the evaluator parses a measured value with `_decimal_text` and refuses anything else, at evaluation time |
| `tools/health/conditions.py`, `windowed_count` | compares the **count** of usable observations; the measured value is never read |
| `tests/test-health-conditions.sh:240-244` | asserts `eq` treats measured `"1.0"`, `"1.000"`, `"2.0e3"` and `"-0"` as equal to canonical thresholds. These fixtures pass through `parse()` |
| production | no CHOBS record exists anywhere, so no stored record is affected |

### 1.4 Alternatives

| | Representation | Determinism | Coercion / ambiguity | Grammar compatibility | Cost |
|---|---|---|---|---|---|
| **A** | **canonical decimal string** (the envelope's `condition_value_grammar`), plus a domain per unit | exact decimal | none; one spelling per value | identical to thresholds | records.py rule; 5 fixture spellings in the conditions suite move to the threshold side |
| B | lenient decimal string (`_decimal_text`) | exact decimal | several spellings per value (`1`, `1.0`, `1e0`) | evaluator already accepts | smallest change; ambiguity stays, and whole-record replay (H9 O5) treats `1` and `1.0` as different observations |
| C | typed object `{type, value}` | depends | explicit | new record structure | **a new record field shape**, so outside the direction given |
| D | native JSON/YAML numbers | binary floats are not deterministic | implicit int/float/bool typing | incompatible | rejected by ADR-0019's own reasoning |

### 1.5 Recommendation: A, minimal

Explicit typing comes from the unit the record already carries; no new record
field is needed. The value's form is one canonical spelling, and the unit
bounds the domain. Booleans are `"0"` and `"1"`, which H3 already requires de
facto.

**Exact proposed changes (for review; not made):**

1. `platform-model/schemas/capability-health-observation.schema.yaml`. Add
   these declarative keys after `required_fields`. No record field is added:

   ```yaml
   # Q-H3-3. A collected measurement is a canonical decimal string -- the
   # envelope's own condition_value_grammar -- so a measurement and the
   # threshold it is compared with share one representation and one spelling.
   # Its type is fixed by the unit the record already carries; nothing is
   # coerced. Null when collection_status is not `collected`, as before.
   measured_value_representation: decimal-string
   measured_value_grammar: '^(0|-?[1-9][0-9]*(\.[0-9]*[1-9])?|-?0\.[0-9]*[1-9])$'
   measured_value_domain_by_unit:
     boolean: ['0', '1']
     count: non-negative-integer
     items: non-negative-integer
     seconds: non-negative
     milliseconds: non-negative
     percent: non-negative
   ```

2. `docs/decisions/ADR-0019-health-condition-grammar.md` §Numeric
   representation. Append one paragraph: "A collected `measured_value` uses
   the same representation and the same canonical spelling as a threshold. Its
   unit fixes its domain: `boolean` is `"0"` or `"1"`, `count` and `items` are
   non-negative integers, and every other unit is non-negative."

3. `tools/health/records.py` `_validate_observation`: when `collected`, apply
   `_canonical_decimal(kind, "measured_value", measured)`, then the unit's
   domain. Refusals use the existing codes `field-type-invalid` and
   `decimal-not-canonical`, so no new refusal code is needed.

4. Tests:
   - `test-health-records.sh`: refusals for each non-canonical spelling, each
     non-string type, `NaN`/`Infinity`, and each domain violation.
   - `test-health-conditions.sh:240-244`: move the non-canonical spellings to
     the threshold side, which stays lenient in the evaluator. Every
     equivalence asserted there is still asserted.
   - `test-health-observations.sh`: ingestion refuses each of the above at O3.

5. Re-pin the installer (records.py is installed), per the §4 ruling.

**Left open on purpose:** an upper bound for `percent`. Utilisation measured
across several cores can exceed 100 in common tools, and declaring a bound
would decide how collectors normalise. That is H13's decision, and a
resource-collector decision after it.

---

## 2. Q-H5-1 — "checked and clear" against "not checked"

### 2.1 Existing text

Source: `docs/development/reports/eng-0006/2026-10-20-eng-0006-h5-hysteresis-evaluator.md:256-303`.

> **Q-H5-1 — where the `unsatisfied` / `unprovable` line falls.** ADR-0019 does
> not draw it. […] H5 takes the narrower, more informative reading: `unprovable`
> when **no candidate interval exists at all** […], and `unsatisfied` when
> an interval exists and fails a declared requirement.
>
> **EXPANDED IN ENG-0006-H5C — the conflation this reading produces.**
> `unprovable` / `no-candidate-interval` is returned for **two materially
> different situations** […]:
>
> | situation | evidence | H5 result |
> |---|---|---|
> | no observations at all, or only failed/unavailable ones, […] | **absent** | `unprovable` / `no-candidate-interval` |
> | observations exist, are usable, and **none violates** the condition | **present and conclusive** | `unprovable` / `no-candidate-interval` |
>
> […] **No path asserts a non-violation.** […] The defect is the reverse: a
> proven non-violation is reported as though nothing were known.
>
> **Q-H5-1 MUST BE RESOLVED BEFORE H10 STATE DERIVATION.** […] Resolving it may
> mean a fourth reason, a split outcome, or an explicit statement that the
> distinction is H10's to make; **this report does not choose.**

### 2.2 Relevant schema text

From `platform-model/schemas/capability-health-state.schema.yaml`:

- `default_state: unknown`, with the comment "Absence of an assessment is
  unknown, and unknown is never healthy".
- `unknown_may_clear_prior_finding: false`.
- `stale_may_support_healthy: false`.
- `states_supporting_positive_claim: [healthy]`.
- `reason_required_for_all_states: true`.
- `freshness_required_for_all_states: true`.

`tools/health/conditions.py:45-52`:
`CONDITION_OUTCOMES = ("satisfied", "not-satisfied", "unknown")`, with
`UNKNOWN_REASONS = ("no-usable-observation", "below-minimum-samples",
"null-freshness-policy")`.

### 2.3 Constraints in the current code

- **The condition evaluator already separates the two cases.** A proven
  non-violation returns `not-satisfied`, citing the observation it used. An
  absence returns `unknown` with one of three reasons. Only the hysteresis
  evaluator conflates them, and its job is narrower: deciding whether a
  *transition* is provable.
- `hysteresis.py` is installed, so changing its reason vocabulary means a
  re-pin.
- `records.py:_validate_state` requires `derived_from_observation_ids` to be
  non-empty for **every** state, `unknown` included. An evaluation that found
  no observation at all cannot be written as a CHSTATE. "Ran and found
  nothing" and "never ran" therefore look the same: no record, and the default
  `unknown`.

### 2.4 Alternatives

| | Change | Cost |
|---|---|---|
| a | split `no-candidate-interval` into two reasons, one for no usable observation and one for no violating observation | internal reason vocabulary only, no schema change; hysteresis.py is installed (re-pin); duplicates what the condition evaluator already reports |
| b | a fourth hysteresis outcome | grows an outcome vocabulary towards a state-like value; rejected |
| **c** | **declare that the distinction is H10's, taken from the condition evaluator; hysteresis answers only "is a transition provable"** | documentation only; no code, schema or installed-module change |

### 2.5 Recommendation: c, with an explicit H10 contract

**Exact proposed text.** Add to ADR-0019 after "Interruption and reset", as
"Consumers of the hysteresis result":

> A hysteresis result answers one question: whether a transition is provable.
> `unprovable` is never read as evidence that a dimension is clear, and never
> as evidence that it is unknown. Whether a dimension is clear or unknown is
> the condition evaluator's answer: `not-satisfied` is a proven non-violation
> by a usable observation, and `unknown` is an absence of usable evidence, with
> its reason. State derivation takes clear and unknown from the condition
> result, and consults hysteresis only for a dimension whose entry condition is
> `satisfied`.

**The H10 contract this implies.** For each declared dimension, in order:

| Condition result (entry condition) | Dimension standing | Can support `healthy`? |
|---|---|---|
| `unknown`, any reason | unknown; the reason is carried into the state `reason` | no. One unknown dimension prevents `healthy` (worst-dimension-wins) |
| `not-satisfied`, freshness `current` | clear, citing the observation | yes, if at least one clear dimension comes from a collector other than the subject |
| `not-satisfied`, freshness not `current` | treated as unknown (`stale_may_support_healthy: false`) | no |
| `satisfied` + hysteresis `satisfied` | violating with proof; a transition is recordable (H11) | no |
| `satisfied` + hysteresis `unsatisfied` / `unprovable` | violation not yet sustained: no transition, and the prior state stands | no |

With this contract, a completed evaluation with a clear result is a CHSTATE
`healthy` that cites its observations. An evaluation without enough current
evidence is a CHSTATE `unknown` whose reason names the dimension and the
cause. An evaluation that never ran has no CHSTATE, and the schema's default
is `unknown`. Missing or stale evidence never reaches `healthy`.

**Two questions this leaves for H10's review, not settled here:**

- **Q-H10-1.** With no prior state, a violation that is not yet sustained
  (last row above) needs a written state. The recommendation is `unknown` with
  reason `violation-not-yet-sustained`. It is never `healthy`, and never
  `degraded` without proof.
- **Q-H10-2.** The non-empty `derived_from_observation_ids` rule means an
  evaluation that found *no* observation cannot be recorded. If "ran and found
  nothing" must be distinguishable from "never ran", that needs a narrow
  schema ruling: an empty citation permitted for `unknown` only. The
  requirement given ("clear distinguishable from never-ran **or**
  insufficient") is met without it.

---

## 3. The evaluation trigger — does a timer fit "explicitly invoked"?

### 3.1 Existing text

- ADR-0013 (`docs/decisions/ADR-0013-capability-health-plane.md:511-513`):
  "**Derivation is explicitly invoked and append-only.** There is no
  background daemon and no scheduler: every evaluation writes a new state
  record carrying its own `evaluated_at`".
- CHSTATE schema `:102-105`: "Explicitly invoked and append-only. Every
  evaluation writes a new record carrying its own evaluated_at; there is no
  background daemon and no scheduler." The keys are
  `evaluation_trigger: explicitly-invoked` and `background_writer: none`.

### 3.2 Assessment

**The current text does not accommodate a timer.** "No scheduler" is literal,
and a systemd timer is a scheduler. The H18 verify timer is not a precedent:
`verify` writes nothing, while an evaluator writes CHSTATE. Calling a timer
"explicit invocation" without saying so would make the declaration mean
something other than what it says.

The properties the text protects all survive a one-shot timer. There is no
resident process. Each run is a separate, complete, append-only evaluation
with its own `evaluated_at`. Nothing evaluates in response to evidence
arriving. A narrow amendment is therefore enough.

### 3.3 Proposed amendment (for review; not made)

ADR-0013, replacing the sentence quoted above:

> **Derivation is explicitly invoked and append-only.** An invocation is
> either an operator's command or a one-shot run of a root-installed systemd
> timer whose unit, schedule and evaluator the operator has authorised. No
> process stays resident, nothing evaluates in response to evidence arriving,
> and every run writes new state records carrying their own `evaluated_at`.
> Authorising the schedule authorises its runs; individual runs need no
> further approval. The evaluator holds no remediation authority: it writes
> only Health records, and a recommendation stays advisory.

CHSTATE schema: keep both keys, and add one declaration:

```yaml
evaluation_trigger: explicitly-invoked
# An operator command, or a one-shot run of an operator-authorised,
# root-installed timer. Never a resident process; never evidence-driven.
evaluation_invocations: [operator-command, operator-authorised-oneshot-timer]
background_writer: none
```

Nothing is implemented in H8/H9. The timer, its unit hardening and the
evaluator identity (`kyri-health`, already provisioned) belong to the
consolidated installer release after H10.

---

## 4. Re-pinning during consolidated development (ruling requested)

The consolidated-installation direction means H10–H13 will change installed
modules several times before one installer release. The options:

| | Approach | Effect |
|---|---|---|
| **i** | **each increment that changes an installed module re-pins the installer in the same commit; only the final release candidate gets a review record and a ceremony** | validation stays strict; a re-pin is repository state only, and the operator installs only the reviewed one |
| ii | keep new code in modules nothing installed imports (as H8/H9 did) until the release | works for additive modules only; Q-H3-3 and H10 both touch records.py |
| iii | relax "the pin is current" during development | weakens validation; not recommended |

**Recommendation: i.** Starting with the next installer release also lets the
bootstrap-path correction land in the first re-pin, as already directed.

## REVIEW PACKAGE

```
Task:                   Q-H3-3 and Q-H5-1 decision text, alternatives and minimal resolutions;
                        evaluation-trigger assessment
Files Changed:          this report
Tests Executed:         none required (documentation)
Known Risks:            Q-H3-3 A tightens the record model; five evaluator fixtures change shape
Architecture Decisions: none taken; four requested (§1.5, §2.5, §3.3, §4)
Questions for Reviewer: Q-H3-3 A; Q-H5-1 c; the trigger amendment; re-pin approach i;
                        Q-H10-1 and Q-H10-2 for H10's review
```
