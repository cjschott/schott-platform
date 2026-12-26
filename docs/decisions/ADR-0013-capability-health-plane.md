# ADR-0013: The Capability Health Plane

- **Status:** Accepted
- **Date:** 2026-08-03
- **Decision Makers:** Schott Platform Engineering

> **Numbering note.** ADR-0005 and ADR-0006 remain unassigned and reserved.

> **Amended 2026-10-13 at ENG-0006-C**, after independent review of the
> ENG-0006-A reconciliation and the ENG-0006-B resolution package. Three
> self-contradictions were corrected — the state count, the recommendation
> vocabulary and the `withheld` definition — and the normative gaps that blocked
> implementation were closed: collector identity, the heartbeat trust model,
> execution-outcome attribution, the evaluation trigger and the two freshnesses,
> the store boundary, referential integrity, and what subtracts. Publication
> authority for `withheld` is explicitly **deferred**. Each correction names the
> text it replaces rather than quietly overwriting it. The condition and
> hysteresis grammar is a separate ADR.

> **Amended 2026-12-18 at ENG-0006 (rulings 3 and 6 of the H8/H9 review).**
> Collector identity is necessary but not sufficient, and the authoritative
> collector set is not the submitter's to supply
> (§Collector identity). The evaluation trigger admits an operator-authorised
> one-shot timer; the replaced sentence is quoted where it stood
> (§When a state is derived).

> **Amended 2026-12-21 at ENG-0006 (H10/H13 rulings).** The fingerprint form
> and meaning (§Collector identity); the execution-outcome collector's
> identity, emission and timestamp (§Execution outcomes); and the derivation
> rules for findings, evidence loss and empty citations (§When a state is
> derived).

> **This ADR defines architecture only. There is no runtime implementation in
> this release** — no health engine, no collectors, no probes, no heartbeat
> receiver, no evaluation loop, no rerouting, no drain, no quarantine, no
> remediation. This document plus the six schemas are the specification; a
> future engineer should be able to build the Health Plane from them without
> inventing behaviour or redesigning it.

## Context

v0.9.5 defined where a capability may execute. It could not say whether the
thing it selected was working, and it deliberately did not try: ADR-0012 gave
health exactly one power — to remove a candidate — and left the definition of
health to this release.

That restraint has a cost that is now visible. A route lists candidates in
declared order and takes the first eligible one. If the first candidate is
trusted, admitted, and silently broken, the fabric selects it every time, and
the operator's only signal is that requests fail. The platform can say what it
is permitted to do and not whether it is doing it.

The obvious fix is the dangerous one. A monitor that notices a broken node and
reroutes around it is what every operator wants at three in the morning, and it
is an autonomous controller wearing an observability label. **Availability data
is the easiest signal in the platform to manipulate from outside** — a node
that wants work need only look healthy, and a node that wants to shed work need
only look sick. Anything that acts on that signal automatically has handed the
decision to whoever can influence it.

There is a second, quieter risk. Health is a *number-shaped* domain: latency,
queue depth, utilisation, success rate. Numbers invite thresholds, thresholds
invite tuning, and tuning invites learning them from observed behaviour. A
threshold the platform derived from a node's own history is a threshold that
node chose, and "degraded" then means "different from how it has been
behaving", which is not a statement about whether it works.

## Decision

Health becomes a **governed observational layer**: the **Capability Health
Plane**, beside Observation, Knowledge, Integrity, Experience, Occurrence,
Trust, and the Fabric.

> **Capability health describes whether a trusted capability is available and
> behaving within its declared operational envelope.**
> **Health never grants trust, and trust never implies health.**

These are two axes, not one scale. A subject may be **trusted and healthy**,
**trusted and degraded**, **trusted and unavailable**, or **restricted and
healthy**. A quarantined subject cannot be made usable by any health status,
however good. An untrusted subject cannot be made eligible by excellent health.

**Health must never override trust. Where the two disagree, trust decides.**

### Principles

Fifteen, stated individually because each is a distinct way an observability
layer turns into a controller or into false reassurance.

1. **Unknown is inert on eligibility but always visible.** It changes no
   routing decision and it never disappears from an explanation.
2. **Unknown cannot support a positive claim.** Absence of evidence is not
   evidence of health.
3. **Health state is inseparable from freshness.** A state without an age is
   not an assessment.
4. **Health removes eligibility only on fresh positive evidence of an
   ineligible condition.** Never on silence, and never on stale evidence.
5. **Health cannot grant eligibility.** It only ever subtracts from what trust
   already allowed.
6. **Collection failure is not capability failure.**
7. **Thresholds are human-declared.**
8. **Experience may inform an operator but cannot author policy.**
9. **Health recommendations cannot mutate Trust or Fabric state.**
10. **Health has no aggregate score.**
11. **Health observations are not Trust evidence by default.**
12. **Health history is append-only.**
13. **Envelope supersession never rewrites prior evaluations.**
14. **Withheld is distinct from Fabric availability intent.**
15. **Manual drain is Fabric-local and operator-controlled.**

### Trust, Fabric, and Health

| Layer | Question | May it grant eligibility? |
|---|---|---|
| **Trust Plane** (ADR-0011) | May this subject participate? | Yes — it is the only thing that may |
| **Capability Fabric** (ADR-0012) | Where may this workload execute? | No — it narrows what trust allowed |
| **Health Plane** (this ADR) | Is the trusted capability currently available and operating within its declared limits? | No — it may only remove, and only on evidence |

The direction never reverses:

- **Health cannot grant trust.**
- **Health cannot change trust state**, in either direction.
- **Health cannot override quarantine.**
- **Health cannot broaden scope.**
- **Health cannot admit a node**, register a capability, or create an instance.
- **The Trust Plane does not use health records as evidence of
  trustworthiness.** A capability that has been healthy for six months has
  earned nothing; a compromised capability's most likely behaviour is to look
  well.

### The observation model

Health is built on the platform's existing evidence-first architecture rather
than a parallel metrics pipeline.

**A `capability-health-observation` is evidence.** One measurement, of one
dimension, of one subject, at one moment, from one named source. It is
immutable, and it **carries no verdict** — no state, no conclusion, no score.
An observation that concluded would be a measurement that had already decided.

**A `capability-health-state` is derived.** It is a deterministic function of
the observations cited on it and the envelope it was evaluated against. Same
inputs, same state, every time. It records the observation identifiers it was
derived from, so any state can be re-checked against the evidence that produced
it.

**A collection failure is not a subject failure.** This is the collector
standard's rule, one layer up, and it matters more here than anywhere. A
collector that cannot reach a host records `collection_status: failed`; it
concludes nothing about the host. A monitor that read its own outage as the
subject being broken would manufacture findings out of its own failures — and
would do so most enthusiastically during a network incident, when its findings
are least reliable and most likely to be acted on.

**Freshness reuses the existing four states** — `current`, `aging`, `stale`,
`unknown` — and the **Null Policy Rule** from the Confidence and Freshness
Standard. A dimension with no declared policy produces `unknown`, never a
default maximum age. Inventing an age would convert an unanswered configuration
question into a confident-looking assessment.

### The heartbeat trust model

A heartbeat is a **claim**. The question this section settles is how much a claim
is worth, because the released schema conferred nothing and also defended nothing.

**Neither timestamp alone is sufficient, and seeing both fail is what fixes the
rule.** If freshness came from the subject's `observed_at`, the subject would
choose the number deciding its own liveness. If freshness came from a
Health-authored receipt time with no replay protection, a **replayed** old
heartbeat would arrive now and read as fresh. Each closes the other's hole.

- **`observed_at` is subject-authored and is never an input to
  `heartbeat-freshness`.** It is retained as a claim. An `observed_at` in the
  future, or diverging from the receipt time, beyond declared tolerances is
  refused.
- **`received_at` is Health-authored at the receiving surface, and is the only
  input to `heartbeat-freshness`.** Subject clock skew is therefore irrelevant to
  freshness by construction, and remains visible as the recorded divergence.
- **`epoch` is Health-authored, not subject-asserted.** It is bound to the
  authenticated session in which the heartbeat arrived, and increases
  monotonically per subject. **A subject cannot advance its own epoch**, which is
  what stops the epoch becoming an unverified replay bypass: a counter the subject
  controls would let it replay an old sequence simply by claiming a new epoch.
- **`sequence` is subject-authored and must strictly increase within an epoch.** A
  pair that is not strictly greater than the last accepted pair for that subject
  is **refused** and the refusal recorded, so a replay never acquires a
  `received_at`.
- **A restart advances the epoch only by re-authenticating.** Establishing a new
  authenticated session is itself evidence that something is alive, so a genuine
  restart is admitted and a passive replay is not. A bare `sequence` decrease
  within an epoch is a replay.
- **`subject_id` is bound to the authenticated channel identity**, and a mismatch
  is refused. Taking it from the payload alone would let any subject heartbeat on
  another's behalf.

#### A subject cannot establish its own health

> **INDEPENDENT-EVIDENCE INVARIANT.** `healthy` requires at least one satisfied
> dimension established by an observation whose `collector_id` is **not the
> subject itself**. Dimensions derived from a subject's own claims —
> `heartbeat-freshness` foremost — may support **bounded liveness** and can never,
> alone, support a `healthy` conclusion.

**No subject self-report independently establishes Health standing.** An envelope
declaring only subject-derived dimensions yields **`insufficient-policy`**, not
`healthy`: an envelope that cannot distinguish "alive" from "working" has not
declared enough to assert health. That is visible, inert, and creates pressure to
finish the envelope — the Null Policy Rule's mechanism applied to a different
incompleteness.

### Collector identity, and contradicting sources

**An observation names a governed collector, not a free-text source.** Every
`capability-health-observation` carries a **`collector_id`** drawn from Health's
closed collector registry, and a **`source_fingerprint`** — exactly the two
fields the released `observation` schema already requires. An unregistered
`collector_id` is **refused**. A self-chosen string is not an identity: it cannot
be weighed against a contradicting one, and it lets a forged observation name any
origin it likes.

**The registry is Health's own** (amended 2026-12-26, ruling on Q-H13-3). It is
`tools/health/collector_registry.py`: a closed, compiled literal, reviewed with
this ADR, that imports only the standard library and reads nothing. Each
declaration names the one collection path that writes its identifier, the
source it reads, the subject types and dimensions it may emit, and its
versioned fingerprint preimage. Adding a collector is a reviewed change to that
file and to this ADR; nothing a submitter supplies, and nothing read at run
time, can add to it. The Observation plane's `tools.collectors` registry is not
consulted: Health may not import it, and registering a Health collector there
would mean a plugin that never runs and an orchestrator that would try to run
it. No Observation-plane plugin is created, and the knowledge orchestrator is
unchanged.

*The text replaced: "drawn from the platform's existing closed collector
registry".*

**Membership is necessary, not sufficient** (amended 2026-12-18). The
authoritative collector set is held by the authorised production collection
path. A submitter of an observation can neither supply nor extend it.

A registered `collector_id` written in a payload is a claim, not an
authentication. An observation's provenance is established by the path that
produced it: a reviewed collector, run by the authorised identity, writing
through the ingestion helper with the set compiled into it.

The record model and ingestion check membership only. Provenance is the
collection path's to establish.

**`source_fingerprint` is a content identity, not an authentication**
(amended 2026-12-21, ruling on Q-H8-1). Its form is `sha256:` followed by
exactly 64 lowercase hexadecimal characters, and the record model refuses any
other. It is an unkeyed digest: identical source content yields an identical
fingerprint, and anyone holding the content can recompute it, so it names
*what* was collected and authenticates neither the collector nor the source.
Each collector's preimage is declared in that collector's reviewed
specification, and no implicit coercion may form part of it.

For `capability-outcome` (H13) the preimage is **`kyri-cres-fingerprint/v1`**
(amended 2026-12-26, ruling on Q-H13-2): the complete, validated
`capability-result` record under `kyri-strict-canonical-json/v1`, with exactly
one declared, typed rendering.

- `recorded_at` must be a `datetime` carrying a UTC offset, which is the type the
  Capability writer stores and YAML reads back. It is rendered as that instant
  in UTC, `YYYY-MM-DDTHH:MM:SS.ffffffZ`, always with six fractional digits.
- Equivalent representations of one instant therefore share a fingerprint: any
  offset, and any YAML spelling. Two instants never do.
- A `recorded_at` of any other type (a string, a date, a naive datetime or
  null) is refused (`recorded-at-invalid`).
- Every other value canonical JSON cannot represent is refused
  (`source-not-canonical`), never stringified.
- The preimage's name travels in each observation's provenance. A change to
  what is rendered, or how, is a new version, never an edit of this one.

The Capability writer is unchanged.

**Contradicting fresh observations yield `unknown`, never a winner.** Two or more
fresh observations of the same dimension for the same subject, from different
`collector_id`s, disagreeing about the declared condition, produce **`unknown`**
for that dimension, **citing every contradicting observation**, with
`review_required: true`.

The alternatives were each rejected for the same underlying reason. *Newest wins*
lets a compromised collector win by writing last, which is the cheapest attack
available. *Trusted-source precedence* would make Health read trust standing as an
input to a health verdict, which is the direction ADR-0011 exists to keep closed.
Uncertainty must become **neither a positive claim nor positive evidence for
removal**, and that property is worth more than a resolution rule. The cost is
accepted and named: one compromised collector can force a dimension to `unknown`
and so prevent `healthy`. That is a denial of *reassurance*, not of service — it
removes no candidate.

### Execution outcomes as health evidence

Capability execution history is **an input to a collector**, never a push from the
Capability Runtime. The Capability Runtime is architecturally barred from this
plane and its test suite enforces that by module name; the only permitted
direction is **Health reads Capability**.

A Health-side collector reads `capability-result` records and emits observations
on the `success-count` and `failure-count` dimensions. The mapping is normative
here rather than left to a collector's private judgement, and it carries a second
column — **attribution** — because a failure the platform caused is not evidence
about the subject:

| `outcome_class` | Counts as | Attribution |
|---|---|---|
| `completed` | success | capability-instance |
| `refused` | neither | platform-governed |
| `cancelled` | neither | external-decision |
| `provider-error` | failure | capability-instance |
| `adapter-error` | failure | platform-side |
| `timeout` | failure | ambiguous |
| `interrupted` | failure | ambiguous |
| `serialisation-failure` | failure | platform-side |

**Only a failure attributed to `capability-instance` may contribute to
`failure-count`**, and so to a negative health finding. A governed `refused` is
the platform working correctly, and counting it as degradation would let anyone
who can provoke refusals manufacture a finding. A `cancelled` is somebody else's
decision. An `adapter-error` or a `serialisation-failure` is **Kyri's** failure,
and reading it as the subject's is the same mistake as a collector reporting its
own outage as the host being broken.

**`timeout` and `interrupted` are ambiguous and are excluded from
`failure-count`.** A timeout may be a hanging provider or a misconfigured
supervisor; an interruption may be the host, the supervisor or a signal. Nothing
in the released record distinguishes them, so attributing either automatically is
exactly what this section forbids. Whether additional evidence could later make
them attributable is **deferred architecture** and requires its own decision.

**No dimension counts platform-side failures.** A platform-side failure rate is a
fact about Kyri, not about the subject, and belongs with the
observability-of-the-observer dimensions rather than among a subject's health
findings. Defining it is deferred; inventing it now would create a dimension
whose semantics could not be defended.

**The collector** (amended 2026-12-21, H13 boundary ruling and Q-H13-1). It
is registered as `capability-outcome` and runs as two stages joined by a pipe
inside one operator-authorised, root-installed one-shot unit:

- **Stage 1** (`tools/health_collection`) runs as the Capability store's owner,
  opens the store with `open_for_read`, and writes one fact or one refusal per
  `capability-result`. It may import `tools.capability.store`,
  `tools.capability.records` and `tools.common`, and nothing from Health,
  Fabric, Trust or the collectors.
- **Stage 2** (`tools.health.outcomes`) runs as `kyri-health`, applies the
  table above, and ingests through observation ingestion. It writes
  `collector_id` itself from a compiled constant, with a compiled collector
  set; a fact names no collector, dimension, unit or value.

**One observation per qualifying result**, valued `"1"`: `success-count` for a
`completed` result whose output was admitted, `failure-count` for a
`provider-error`, and nothing for any other class. `cancelled`, which the
runtime emits nowhere, is refused as unmapped, as the contract translation
already refuses it, so its first appearance needs a ruling; it never counts.

**A completed execution without an admitted result is never a success**
(amended 2026-12-26, ruling on Q-H13-4). `success-count` needs all three: a
`completed` class, an admitted result (a governed result digest, which the
writer records exactly when T14 admitted one) and no reason.

A completion without an admitted result could count as a failure only where
the execution contract attributes the missing result to the capability
instance. It attributes it to nobody:

- the contract translation presents it as `result-missing`,
  `serialisation-failure` or `adapter-error`, and names no party;
- the CRES `reason` cannot tell those three apart.

So it counts as neither. Stage 2 reports it as
`completed-without-admitted-result`, with the CRES reason beside it
(`result-missing`, `serialisation-failure`, or `unrecognised`), so it can be
inspected. Failure attribution is not broadened beyond the contract.

*The text replaced: "A `completed` result with no admitted output (G11-AN's
`result-missing`) counts as neither, pending review."*
**`observed_at` is the result's `ended_at`**, the execution's own end; a
missing or invalid `ended_at` is refused, never replaced by `recorded_at` or
the current time. Re-collecting the same result replays; a result whose
stored observation differs from what it would now produce is refused, so one
result is counted at most once.

**Absence of failure observations is not health.** A windowed `failure-count`
with no failure in its window holds fewer than `min_samples` observations and
is `unknown`. "The collector ran and saw only successes" is distinguishable
from "the collector did not run" by the `success-count` observations the run
left, and neither establishes `healthy` through `failure-count`.

**The stages are separated by the filesystem as well as by review.** Stage 1
imports from its own root-owned library, which holds the Capability store
reader and no Health module. Stage 2 imports from the Health library, which
holds no Capability module. Each entrypoint refuses a closure that crossed
planes. The production launcher and unit are reviewed text, not installed:
`provisioning/health/collect-outcomes/`, with the acceptance procedure beside
them.

**The trust limit.** The Capability store's owner writes CRES and runs stage 1,
so provenance extends to the Capability store and no further. Authenticating
CRES is a Capability-plane question. No Capability store permission changes,
and the Fabric is not read: the subject is the invocation's `instance_id`.

### The operational envelope

Health is meaningless without a declared limit to be inside or outside of.

A **`capability-health-envelope`** declares, per dimension, what acceptable
looks like for one subject. It is **authored by a human** and **never learned**:
no baseline, no anomaly model, no threshold derived from the subject's own
history. A threshold a node taught the platform is a threshold that node chose.

**A subject with no envelope is `unmonitored`, not healthy.** There is nothing
to compare against, and saying so is the honest answer. This mirrors the Null
Policy Rule exactly: absence of a policy produces an explicit "we have not
defined this", never a favourable default.

### Health states

Seven states. **`unknown` is the default.**

| State | Meaning | Healthy? |
|---|---|---|
| `unknown` | No fresh observation exists. | No |
| `unmonitored` | No envelope declared; health is not assessable. | No |
| `insufficient-policy` | An envelope exists but a metric it should govern has no declared threshold. | No |
| `healthy` | Within the declared envelope on every measured dimension. | Yes |
| `degraded` | Outside the envelope on at least one dimension, still responding. | No |
| `unavailable` | Not responding, or heartbeat stale beyond its declared threshold. | No |
| `withheld` | Health conclusions are intentionally not asserted or published for this subject. | Not a health finding |

> **Amended 2026-12-26 (ruling on Q-H10-5).** Which established violations
> support `unavailable` is declared in "Which finding supports which state"
> below. The heartbeat clause of `unavailable` needs an explicitly authorised
> liveness policy, and none is authorised. Until one is, an established
> `heartbeat-freshness` violation supports `degraded`, and missing or stale
> evidence establishes nothing.

> **Corrected at ENG-0006-C.** This table previously declared **six** states,
> omitting `insufficient-policy` — which the Accepted Consequences below already
> named as a visible state, and which `health-states.md`, the `capability-health-state`
> schema and both `capability-degradation-event` state enums have always carried.
> The `withheld` row previously read "The operator set the host's availability
> intent to draining or withheld", which is the definition the next section
> repudiates; it made a *health state* into a *selection control*. Both were stale
> prose, and the schemas held the corrected position throughout.

### Withheld is not the Fabric's availability intent

These were the same thing in the first draft of this ADR, and that was wrong in
a way worth recording.

A health state that meant "the operator withdrew this node" is a second name
for the Fabric's `availability_intent`, and it makes a *health state* into a
*selection control*. It also left the health layer with no way to express
something it genuinely needs: that it is deliberately not asserting a
conclusion.

| | Fabric `availability_intent` | Health `withheld` |
|---|---|---|
| **Owner** | The Fabric operator | The Health Plane |
| **Says** | Whether the capability should be offered for selection | Whether health conclusions are being asserted or published |
| **Controls selection** | **Yes** — it is the selection-control declaration | **No** |
| **Can set the other** | May influence whether Health evaluates or publishes | **Never** sets `availability_intent` |

So, precisely:

- `withheld` **does not mean healthy**, degraded, or unavailable.
- `withheld` **does not itself remove Fabric eligibility.**
- `withheld` is **not a synonym for do-not-select.**
- **Health cannot set** `availability_intent`.
- `availability_intent` **may** influence whether Health evaluates or publishes
  — a node an operator has withdrawn is a reasonable one to stop publishing
  conclusions about.

The two coincide often. During a maintenance window the Fabric's intent is
`withheld` *and* the health state is `withheld`, and an operator reading either
one alone would draw the same conclusion. They are still different facts, and
the moment they diverge — a published health finding on a node nobody withdrew,
or a withdrawn node still reporting healthy — is exactly the moment the
distinction earns its keep.

### Withheld publication authority is deferred

The state and its semantics are settled. **Who may cause Health to publish
`withheld` is not, and is deliberately left unresolved in this release.**

- **No v1 mechanism produces `withheld`.** Deterministic derivation never emits
  it: it is the one state that is not a finding about a subject, so observations
  and an envelope cannot produce it.
- **There is no implicit mapping from `availability_intent` to `withheld`.** That
  mapping is the defect this ADR corrected above, and it does not return as an
  implementation shortcut.
- **No publication-control block is added to the envelope.** An envelope declares
  limits. Attaching a publication decision to it to avoid defining an authority
  would mix two concerns on one record, and the Accepted Risks below already note
  that `withheld`'s publication rules may belong somewhere else entirely.
- **Publication authority is deferred architecture.** A future producer must be
  human-authorised, auditable, immutable or superseding rather than mutable,
  unable to mutate Fabric, and unable to masquerade as evidence-derived health.
  Whether that is a new record family or a field on an existing one is a decision
  this release does not take.

Keeping the state with no producer is the honest position: the vocabulary can
express "we are deliberately not asserting", and nothing yet has the standing to
say it.

### Why unknown does not remove a candidate

The load-bearing decision of this layer, and the one most likely to be
reversed by someone who has not thought it through.

**Health may remove a candidate only on a fresh, positive observation.
`unknown` neither qualifies nor disqualifies — it is inert with respect to
eligibility.**

The two alternatives are both worse:

- **If `unknown` removed candidates**, losing the health collector would empty
  every route at once. A monitoring failure would become a platform outage, and
  the blast radius of the observability layer would exceed that of the thing it
  observes. An attacker wanting to disable the fabric would attack the monitor.
- **If `unknown` counted as healthy**, an unmonitored node would be
  indistinguishable from a verified-good one, and the cheapest way to look
  healthy would be to stop reporting.

So health is **fail-closed on claims and inert on eligibility**. It never
asserts healthy without evidence, and it never changes routing without
evidence. Eligibility remains the Trust Plane's fail-closed gate; health only
ever subtracts from what trust already allowed, and only when it has something
to show.

### What subtracts, in this release

**Fresh `unavailable` subtracts. Nothing else does.**

| State | Effect on eligibility |
|---|---|
| `unavailable`, fresh positive evidence | **removes** |
| `degraded`, however fresh | **inert** — disclosed, and the primary trigger for a recommendation |
| `healthy`, however fresh | nothing; health never adds |
| `unknown`, `unmonitored`, `insufficient-policy`, `withheld` | **inert** |
| stale evidence, any state | **inert**; cited with its age, carrying no current claim |
| malformed, unreadable or unverifiable evidence | **inert** |

`degraded` means "outside the envelope on at least one dimension, **still
responding**" — a working capability outside a hand-authored limit that the
Accepted Consequences below admit "will be wrong at first". Removing working
capacity on the strength of a first-draft guess is the worse failure, and it is
the one an operator cannot see, because the route silently narrows. A
`degraded` finding is therefore made conspicuous and handed to a human.

#### Which finding supports which state

*Added 2026-12-26 (ruling on Q-H10-5).* An **established** violation is an
entry condition that is satisfied and whose hysteresis is satisfied. The state
it supports is declared per dimension, in CHSTATE's
`finding_state_by_dimension`, and that declaration covers every dimension:

| Dimension | An established violation supports |
|---|---|
| `availability`, `transport-health` | `unavailable`, when every observation establishing it came from a collector other than the subject; otherwise `degraded` |
| `latency`, `queue-depth`, the four utilisation dimensions, `storage-pressure`, `success-count`, `failure-count`, `heartbeat-freshness`, `collector-freshness` | `degraded` |

The rules around the table:

- The subject takes the worst of its findings.
- A subject that reports its own unreachability has, by reporting, been
  reached, so its own evidence never establishes `unavailable`.
- **Missing or stale observations never establish `unavailable`.** Silence is
  not unreachability. No liveness policy that would let it be one is
  authorised in this release, so a stale heartbeat establishes nothing beyond
  the measurement it carries.
- **A finding is retained, with the state it supported, until its own exit
  condition satisfies its hysteresis.** Where a dimension is violating again
  while a worse prior finding on it is undisproved, the worse finding stands.
- A prior state whose findings do not account for its own state is read
  conservatively: every finding it names carries that state.

Fabric eligibility subtraction is not implemented by this ruling. It remains
H16's, under the table above.

**"Inert" is a statement about Health, not about eligibility.** A candidate Health
did not remove may still be ineligible: trust standing, the eligibility
conditions, quarantine, `availability_intent`, restricted scope and revocation all
decide independently, and all of them are evaluated before health is consulted at
all.

### Degradation semantics

Degradation is a **recorded transition**, not a status flag.

- **Entry and exit conditions are declared** on the envelope, separately. A
  single threshold used for both is what produces flapping.
- **Hysteresis is required**, not optional. A subject that crosses a boundary
  once has not degraded; the declared condition says how long or how often.
- **Every transition produces a `capability-degradation-event`** naming the
  dimension, the direction, the entry condition met, and the observations it
  was derived from.
- **A degradation event describes observed history and never the future.** It
  is not a warning that something will fail. The Occurrence and Experience
  layers already refuse to predict; health refuses for the same reason.

#### A first evaluation is not a transition

A health state with no predecessor for its subject is an **initial state**. It
produces **no** transition record. `unknown` is the *default* — "no fresh
observation exists" — not a state a subject was previously in, so there is nothing
to transition from, and a declared hysteresis could not be satisfied over a span
that does not exist. Re-deriving the **same** state value is a new state record
and also produces no transition, because nothing transitioned.

#### Every transition names its basis

*Added 2026-12-26 (ruling on Q-H11-1).* A `capability-degradation-event` carries
a required `transition_basis`. The basis decides which moves are recordable and
what evidence each must carry. `withheld` has no producer and appears in no
basis. An unchanged state is not a transition.

| Basis | From | To | Requires | Must not carry | Citations |
|---|---|---|---|---|---|
| `entry-hysteresis` | `unknown`, `unmonitored`, `insufficient-policy`, `healthy`, `degraded` | `degraded`, `unavailable` | `dimension`, `entry_condition`, the six-field hysteresis proof | — | non-empty |
| `exit-hysteresis` | `degraded`, `unavailable` | `healthy`, `unknown`, `insufficient-policy`, `degraded` | `dimension`, `exit_condition`, the proof over the exit condition | — | non-empty |
| `current-evidence` | `unknown`, `unmonitored`, `insufficient-policy` | `healthy` | — | `dimension`, either condition, any proof field | non-empty: the clear observations |
| `evidence-insufficient` | `healthy`, `unknown`, `unmonitored`, `insufficient-policy` | `unknown`, `unmonitored`, `insufficient-policy` | a written `reason` | `dimension`, either condition, any proof field | may be empty |

**A move out of a finding is representable only as `exit-hysteresis`.**
Evidence loss can therefore never be recorded as a cleared finding, and can
never indirectly restore eligibility. That is the invariant H15 and H16 must
preserve, enforced on the transition record as well as on the state.

**Nothing is fabricated.** A move between non-findings carries no proof, so it
is not an unprovable transition but a different basis. A proof, dimension or
condition on such a record would claim a judgement nobody made, and is refused.
`unprovable_transition: refuse` keeps its meaning for the two hysteresis bases.

The record model enforces these rules. The writer is H11's and is not
implemented.

#### The record is named for degradation and records every transition

`capability-degradation-event` records **all** state transitions, including
recovery and including movement between non-findings. The name is historical: it
comes from the v0.9.6 reservation's `degradation-event`, and this ADR has always
required recovery to be recorded by the same family. A transition toward `healthy`
is not a degradation, and it is recorded here regardless. **The family is not
renamed in this release** — the identifier prefix, the schema, the ontology entry
and the reserved name all depend on it, and a rename is a deliberate identifier
change rather than a readability fix.

### The only output

**A `capability-health-recommendation` is the single thing this layer produces
that touches operations, and it is a record rather than an act.**

- It draws from a **closed vocabulary of exactly four**: **`investigate`**,
  **`review-envelope`**, **`verify-observation-source`**, and
  **`consider-manual-drain`**. Nothing else, and the list is closed rather than
  merely enumerated.
- **`consider-manual-drain` is not `drain`.** *Consider*, not do: the drain is a
  Fabric decision taken by an operator, and health neither performs nor triggers
  one. A bare `drain` kind names an act and is a permitted value nowhere.

  > **Corrected at ENG-0006-C.** This bullet previously read "It may recommend
  > `investigate` or `drain`. Nothing else." That named a value no schema permits
  > and omitted the two kinds that distinguish a wrong threshold
  > (`review-envelope`) and a wrong measurement (`verify-observation-source`) from
  > a broken subject — the collection-failure distinction applied to advice.
- It **may never propose** quarantine, revocation, rerouting, restart, or
  remediation. Those are trust decisions or fabric changes, and neither belongs
  to an observer.
- It **requires a human to act on it**. It is never executed automatically.

Stated as the roadmap reservation stated it: the Health Monitor **may recommend
investigation, or that an operator consider a drain**.
The Health Monitor **cannot execute remediation**, and cannot perform, trigger or
reverse a drain.

That asymmetry is the whole design. A monitor that can change trust is a
monitor that can be induced to grant it.

### Reconciling the v0.9.6 reservation

The roadmap reserved seven entity names before the Fabric existed. Four survive
as written, and three are reconciled here rather than shipped with nothing to
refer to:

| Reserved | Outcome |
|---|---|
| `capability-health-observation` | Kept |
| `capability-health-state` | Kept |
| `degradation-event` | Kept as `capability-degradation-event`, namespaced with the rest |
| `node-heartbeat` | Generalised to `capability-heartbeat`; instances have liveness too, and one record with a subject type beats two nearly identical ones |
| `endpoint-health` | **Not an entity.** An endpoint is reached through an instance, so endpoint health is an observation dimension of that instance |
| `lease-health` | **Not an entity.** v0.9.5 deliberately defined no lease; there is nothing to observe |
| `placement-health` | **Not an entity.** v0.9.5 defined no placement record; selections are observed instead |

Shipping `lease-health` and `placement-health` would have created schemas whose
subjects do not exist, which is the specification equivalent of a dangling
reference.

Two new entities were added that the reservation did not anticipate: the
**envelope**, because "within its declared operational envelope" is unusable
without a record of the envelope; and the **recommendation**, because the
reservation granted the power to recommend without saying what a recommendation
is.

### When a state is derived, and which freshness it carries

**Derivation is explicitly invoked and append-only.** An invocation is either
an operator's command or a one-shot run, started by a root-installed systemd
timer, of a restricted Health evaluator whose scope, policy and schedule the
operator has authorised. Authorising the schedule authorises its runs, so
individual runs need no further approval.

The following hold for every invocation:

- No Health process stays resident; there is no Health daemon in this release.
- Nothing evaluates in response to evidence arriving.
- Evaluation writers never overlap: a run holds the store's critical section,
  and a second run does not write concurrently with it.
- Every run is deterministic and writes new state records carrying their own
  `evaluated_at`. A state is superseded rather than edited.
- Evaluation authority grants no remediation authority. The evaluator writes
  only Health records, a recommendation stays advisory, and no Fabric
  behaviour changes.

The timer is the initial mechanism, not a permanent prohibition on a future
governed scheduling mechanism, which would need its own decision.

*Amended 2026-12-18. The text replaced: "There is no background daemon and no
scheduler: every evaluation writes a new state record carrying its own
`evaluated_at`, and a state is superseded rather than edited."*

**What a derivation writes** (amended 2026-12-21, rulings on Q-H10-1,
Q-H10-2 and Q-H10-3):

- **A violation that has not satisfied hysteresis never supports `healthy`.**
  With no prior state it is `unknown`, with its reason written. From a prior
  `healthy` it is `unknown` too: current evidence no longer supports the
  positive claim.
- **A finding stands until it is disproved.** A prior `degraded` or
  `unavailable` is retained, per dimension, until that dimension's exit
  condition satisfies its hysteresis. Evidence loss is not recovery, and a move
  into an inert state never clears an established finding, so it can never
  indirectly restore eligibility the finding removed. A retained finding cites
  the observations that established it, recorded apart from the current
  evidence, and no current observation is presented as supporting it. This is
  the invariant H15 and H16 must preserve.
- **A move into an inert state on evidence loss** needs no conventional
  hysteresis proof. The state record carries the actual reason and supersedes
  its predecessor, so the history is complete. The transition record carries it
  under `transition_basis: evidence-insufficient` (amended 2026-12-26, ruling on
  Q-H11-1; see "Every transition names its basis").
- **An evaluation that ran and found nothing is recorded.** `unknown`,
  `unmonitored` and `insufficient-policy` may cite no observation;
  `healthy`, `degraded` and `unavailable` always cite at least one. Nothing is
  substituted for a missing citation.

**Two different freshnesses exist and must not be confused.**

- **Stored on the record: freshness at `evaluated_at`.** A historical fact about
  what the evidence looked like when the assessment was made. This is what an
  incident review needs, and it is `freshness-at-evaluated-at`.
- **Computed at the moment of use: freshness now.** A consumer deciding anything
  recomputes freshness from each cited observation's `observed_at` against that
  dimension's declared policy and the caller's evaluation instant.

**A stored `freshness: current` never remains operationally current.** Nothing may
read the stored label to decide a subtraction. A state whose evidence has aged
past policy contributes **no subtraction** — and still does not become `healthy`,
and still does not clear its finding, because silence is not recovery.

### The Health store, and the authority boundary

Health records live in their own immutable store at **`/var/lib/kyri/health`**,
beside the Fabric and Trust stores and separate from both.

The separation is the mechanism, not a convention. If health records lived inside
the Fabric store, the Health writer would hold write access to the Fabric store,
and "Health cannot mutate Trust or Fabric state" would rest on application
discipline rather than on filesystem authority. Discipline does not survive a bug.

| Direction | Permitted |
|---|---|
| Health writes its own store | **Yes** |
| Health reads Fabric and Trust | **Only** through read-only adapters, never by direct record access |
| The Fabric reads Health | **Only** through a read-only adapter |
| The Fabric writes Health | **Never** — a Fabric defect must not be able to manufacture the evidence that removes its own candidates |
| Trust reads or writes Health | **Never**, in either direction |

**A derived observation index** (amended 2026-12-26, TD-1) lives in the
store's control directory, `sequences/observation-index/`, beside the
allocation state. It narrows which observations replay lookup compares, and it
decides nothing:

- every candidate it names is read and compared in full;
- it is rebuildable from the immutable records alone;
- an inconsistency is repaired by rebuilding it, never by trusting it.

The records remain the only authority on what is stored.

Human-authored envelope inputs follow the approved-input precedent and are
reviewed before they reach the store, so that authoring a threshold and running
the evaluator are not the same authority.

### Referential integrity

Identifier format is **not** sufficient to validate a citation. A state citing
another subject's observations is well-formed, correctly typed, and false — and it
is the cheapest route to a forged positive claim, because every individual record
passes inspection while the relationship between them lies.

- Every health state's subject equals the subject of **every** observation it
  cites.
- Every transition record's subject equals the subject of the observations and
  states it cites.
- Every recommendation's subject equals the subject of its cited state and, where
  present, its cited transition.
- A cited envelope's subject equals the state's subject.
- A reference to a record that does not exist is **refused**, not skipped.
- A refusal names the mismatch from a controlled vocabulary and echoes no value.

These are enforced at write time, because that is the only point at which a false
citation can be stopped before it becomes evidence.

### Audit requirements

Every health record is immutable, append-only, and superseded rather than
edited. States carry the observation identifiers they were derived from, so the
evidence behind any past assessment stays reachable.

Three questions must be answerable from records alone:

- **"Was this capability healthy when that request was routed to it?"**
- **"What evidence did that assessment rest on?"**
- **"Who was told, and what did they do about it?"**

A health history that can be edited cannot answer the first one, which is the
only one that matters after an incident.

### Explicitly forbidden

- **No automatic rerouting** and no automatic workload rerouting.
- **No automatic drain.**
- **No automatic quarantine.**
- **No automatic node admission.**
- **No automatic trust changes**, in either direction.
- **No autonomous remediation** — no restart, redeploy, requeue, or repair.
- **No prediction.**
- **No forecasting** of availability, capacity, or demand.
- **No machine-learned anomaly detection**, and no learned thresholds.
- **No aggregate health score**, in any spelling: `health_score`,
  `aggregate_score`, `composite_score`, `weighted_health`,
  `overall_numeric_health`, or any numeric ranking across dimensions. A number
  expressing degree of health invites a threshold nobody chose to become the
  operational boundary, and collapsing dimensions destroys the only thing that
  makes a finding actionable — *which* dimension moved. Availability, freshness,
  latency, queue depth, resource pressure, execution outcomes, heartbeat,
  transport health, and collector freshness stay individually explainable.
- **No collector concluding about a subject it could not reach.**

## Rejected Alternatives

**Health-aware automatic failover.** The single most requested behaviour, and
the reason this layer is dangerous. It makes the most manipulable signal in the
platform into a placement authority. Health may remove a candidate; the
declared route order decides what happens next.

**Learned baselines and anomaly detection.** The platform already computes
baselines in the Experience layer, so the machinery exists. Using it here would
mean "degraded" is defined as "unlike its own recent behaviour", which is a
statement about change rather than about function — and a subject that degrades
slowly enough teaches the baseline that its new behaviour is normal.

**A health score.** Attractive because it collapses many dimensions into one
sortable number, and rejected for exactly the reason ADR-0011 rejected trust
scores: the threshold becomes the real policy, and nobody chose it.

**Treating unknown as unhealthy.** Superficially the cautious choice. It makes
the monitor a single point of failure for the entire fabric, and rewards
attacking the observer.

**Treating unknown as healthy.** Superficially pragmatic, and it makes not
reporting the cheapest way to look good.

**Health as a Trust Plane input.** A long clean health record feels like
evidence of trustworthiness. It is evidence of behaviour, which ADR-0011's
directionality rule exists to keep out of trust decisions.

**Letting health recommend quarantine.** A quarantine recommendation reads as
harmless because a human still approves it. In practice a stream of automated
quarantine recommendations trains the approver to click through them, which is
an automatic path with a human-shaped delay in it. Health recommends
investigation; a human decides what the investigation found.

**Building the health runtime in this release.** The schemas exist and the
rules are written. A partially built monitor is worse than none: it reads as
coverage while observing a subset, and the gap is invisible precisely where it
matters. Architecture ships first, as it did for the Trust Plane and the
Fabric.

## Consequences

**Positive.** The platform gains a defined answer to "is the thing we selected
working", separated from "is it allowed to run". Health assessments are
reproducible from cited evidence rather than asserted. The Fabric's existing
one-line contract with health — it may only remove — now has a specification
behind it. The envelope makes "degraded" mean something a human wrote down.

**Negative.** Every subject worth monitoring needs a hand-authored envelope,
and a subject without one reports `unmonitored` rather than passing quietly.
This will feel like bureaucracy until the first incident where a threshold
nobody chose would have hidden the problem. Nothing is automatic, so every
recommendation costs human attention.

**Accepted consequences.**

- **A truly broken but unmonitored capability may remain eligible.** This is
  the direct cost of `unknown` being inert, and it is accepted so that a
  monitoring outage cannot disable the platform.
- **Missing monitoring must remain conspicuous.** `unmonitored` and
  `insufficient-policy` are visible states rather than quiet passes, because
  the previous consequence is only tolerable if the gap is obvious.
- **Declared thresholds may initially be imperfect.** A hand-authored limit is
  a guess until real traffic exists. It is a recorded guess with an author,
  which a learned threshold is not.
- **Human approval remains a bottleneck.** Every envelope and every
  recommendation costs someone's attention, and there is no fast path.
- **Health may identify concern without controlling admission.** The layer can
  be certain something is wrong and still be unable to act on it. That is the
  design, not a gap in it.

**Accepted risks.**

- **A specification is not a control.** Nothing here enforces anything yet.
- **Six entity types is a large vocabulary for zero runtime**, and this is the
  second layer in a row to add one. The envelope and the recommendation are the
  two most likely to prove unnecessary; both are additive to remove.
- **Declared thresholds will be wrong at first.** Hand-authored limits are a
  guess until real traffic exists. They are at least a recorded guess with an
  author, which a learned threshold is not.
- **`withheld` was reviewed against the Fabric's `availability_intent`** and
  redefined, because the first draft made them the same fact. The corrected
  meaning may still prove thin: a layer that needs a state for "not asserting"
  may be a layer whose publication rules belong somewhere else.
- **The inert treatment of `unknown` means a genuinely broken but unmonitored
  subject stays eligible.** That is the accepted cost of not letting a
  monitoring outage disable the platform, and it is why `unmonitored` is
  visible rather than quiet.

## Related

- [ADR-0002: Evidence-First Architecture](ADR-0002-evidence-first-architecture.md)
- [ADR-0010: Remote Read-Only Collection](ADR-0010-remote-read-only-collection.md)
- [ADR-0011: The Trust Plane](ADR-0011-trust-plane.md)
- [ADR-0012: The Distributed Capability Fabric](ADR-0012-distributed-capability-fabric.md)
- [Capability Health overview](../health/capability-health.md)
- [Health states](../health/health-states.md)
- [Observation model](../health/observation-model.md)
- [Operational envelope](../health/operational-envelope.md)
- [Degradation semantics](../health/degradation-semantics.md)
- [Governance boundaries](../health/governance-boundaries.md)
- [Confidence and Freshness Standard](../standards/confidence-freshness-standard.md)
