#!/usr/bin/env bash
set -Eeuo pipefail

# Static and documentation validation for the Capability Health Plane.
#
# THIS SPRINT DEFINES ARCHITECTURE ONLY. There is no runtime implementation,
# and this suite asserts that: no health engine, no collectors, no probes, no
# heartbeat receiver, no evaluation loop, no remediation, no rerouting, no
# drain, no quarantine, no trust mutation, and no prediction of any kind.
#
# The Health Plane is the most dangerous layer in the platform to build
# carelessly, because availability data is the easiest signal to manipulate
# from outside and the most tempting to act on automatically. Most of the
# assertions here are about what must remain impossible.
#
# Nothing here contacts a host, reads a credential, or executes a transport.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
ADR="docs/decisions/ADR-0013-capability-health-plane.md"
HEALTH_DOC="docs/health/capability-health.md"
STATES_DOC="docs/health/health-states.md"
OBSERVATION_DOC="docs/health/observation-model.md"
ENVELOPE_DOC="docs/health/operational-envelope.md"
DEGRADATION_DOC="docs/health/degradation-semantics.md"
GOVERNANCE_DOC="docs/health/governance-boundaries.md"
ROADMAP="docs/platform-roadmap.md"
FAILURES=0

pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1" >&2; FAILURES=$((FAILURES + 1)); }

assert_file() {
  if [[ -f "${ROOT}/$1" ]]; then pass "file exists: $1"; else fail "required file missing: $1"; fi
}

assert_contains() {
  if [[ -f "${ROOT}/$1" ]] && grep -Eq "$2" "${ROOT}/$1"; then
    pass "$3"
  else
    fail "$3 (expected /$2/ in $1)"
  fi
}

assert_absent_in() {
  local target="$1" pattern="$2" description="$3" matches
  if [[ ! -e "${ROOT}/${target}" ]]; then
    fail "${description} (missing ${target})"
    return
  fi
  matches="$(grep -rIniE -e "${pattern}" "${ROOT}/${target}" || true)"
  if [[ -z "${matches}" ]]; then
    pass "${description}"
  else
    fail "${description}; found: $(printf '%s' "${matches}" | head -2 | tr '\n' ' ')"
  fi
}

# --- Required artefacts ------------------------------------------------------
assert_file "${ADR}"
for doc in "${HEALTH_DOC}" "${STATES_DOC}" "${OBSERVATION_DOC}" "${ENVELOPE_DOC}" \
           "${DEGRADATION_DOC}" "${GOVERNANCE_DOC}"; do
  assert_file "${doc}"
done

HEALTH_SCHEMAS=(capability-health-envelope capability-heartbeat
                capability-health-observation capability-health-state
                capability-degradation-event capability-health-recommendation)
for schema in "${HEALTH_SCHEMAS[@]}"; do
  assert_file "platform-model/schemas/${schema}.schema.yaml"
done

# --- ADR structure -----------------------------------------------------------
assert_contains "${ADR}" '^-[[:space:]]+\*\*Status:\*\*[[:space:]]+Accepted' "ADR-0013 is accepted"
for section in '^## Context' '^## Decision' '^## Rejected Alternatives' '^## Consequences'; do
  assert_contains "${ADR}" "${section}" "ADR-0013 contains ${section#^## }"
done
assert_contains "${ADR}" '[Aa]rchitecture only' "ADR-0013 declares itself architecture only"
assert_contains "${ADR}" '[Nn]o runtime implementation' "ADR-0013 declares no runtime implementation"

# --- The governing principle -------------------------------------------------
assert_contains "${ADR}" '[Hh]ealth never grants trust' "ADR-0013 states health never grants trust"
assert_contains "${ADR}" '[Tt]rust never implies health' "ADR-0013 states trust never implies health"
assert_contains "${ADR}" '[Dd]eclared operational envelope' \
  "ADR-0013 defines health against a declared operational envelope"
assert_contains "${ADR}" '[Hh]ealth must never override trust|[Hh]ealth never overrides trust' \
  "ADR-0013 states health never overrides trust"
assert_contains "${ADR}" '[Ww]here the two disagree, trust decides' \
  "ADR-0013 states trust decides on disagreement"

# --- The three layers --------------------------------------------------------
assert_contains "${ADR}" '^### Trust, Fabric, and Health' "ADR-0013 defines the three-layer separation"
for question in '[Mm]ay this subject participate' \
                '[Ww]here may .*execute|[Ww]here can this workload execute' \
                '[Ii]s the trusted capability currently available'; do
  assert_contains "${ADR}" "${question}" "ADR-0013 states the layer question: ${question}"
done

# --- What health may never do ------------------------------------------------
# Each is a different way an observability layer becomes a controller. Named
# individually because a single "no remediation" line would not cover them.
for forbidden in '[Hh]ealth cannot grant trust' \
                 '[Hh]ealth cannot (change|mutate) [Tt]rust' \
                 '[Hh]ealth cannot override quarantine' \
                 '[Hh]ealth cannot broaden scope' \
                 '[Hh]ealth cannot admit' \
                 '[Nn]o automatic rerouting' \
                 '[Nn]o automatic drain' \
                 '[Nn]o automatic quarantine' \
                 '[Nn]o autonomous remediation' \
                 '[Nn]o automatic node admission' \
                 '[Nn]o prediction' \
                 '[Nn]o forecasting' \
                 '[Nn]o .*anomaly'; do
  assert_contains "${ADR}" "${forbidden}" "ADR-0013 forbids: ${forbidden}"
done

# The one thing health may produce, and it is a record rather than an act.
assert_contains "${ADR}" '[Rr]ecommend' "ADR-0013 permits recommendation"
assert_contains "${ADR}" '[Cc]annot execute remediation' "ADR-0013 forbids executing remediation"

# --- Health states -----------------------------------------------------------
for state in 'unknown' 'unmonitored' 'healthy' 'degraded' 'unavailable' 'withheld'; do
  assert_contains "${STATES_DOC}" "\`${state}\`" "states document defines ${state}"
done

# The distinction that keeps a monitoring outage from becoming a platform
# outage, and an unmonitored node from becoming the preferred one.
assert_contains "${STATES_DOC}" '[Nn]ever healthy' "unknown is never healthy"
assert_contains "${STATES_DOC}" '[Ii]nert' "unknown is inert with respect to eligibility"
assert_contains "${ADR}" '^### Why unknown does not remove a candidate' \
  "ADR-0013 explains why unknown neither qualifies nor disqualifies"

# Health states must not be confused with trust states.
assert_contains "${STATES_DOC}" '[Tt]rust state' "states document distinguishes health from trust states"
for trust_state in 'Trusted' 'Restricted' 'Quarantined' 'Revoked'; do
  matches="$(grep -nE "^\| \`?${trust_state}" "${ROOT}/${STATES_DOC}" || true)"
  if [[ -z "${matches}" ]]; then
    pass "health states do not redefine the trust state ${trust_state}"
  else
    fail "health states must not redefine the trust state ${trust_state}"
  fi
done

# --- Freshness reuses the existing standard ----------------------------------
# Four freshness states already exist. Inventing a fifth here would give the
# platform two vocabularies for the same idea.
for freshness in 'current' 'aging' 'stale' 'unknown'; do
  assert_contains "${OBSERVATION_DOC}" "${freshness}" \
    "observation model reuses the freshness state ${freshness}"
done
assert_contains "${OBSERVATION_DOC}" '[Nn]ull [Pp]olicy [Rr]ule|no freshness policy' \
  "observation model inherits the null policy rule"
assert_contains "${OBSERVATION_DOC}" 'confidence-freshness-standard' \
  "observation model cites the confidence and freshness standard"

# --- A collection failure is not a subject failure ---------------------------
# The collector standard already establishes this one layer down. A health
# monitor that concluded "unreachable therefore unhealthy" would manufacture
# findings out of its own outages.
assert_contains "${ADR}" '[Cc]ollection failure is not a' \
  "ADR-0013 states a collection failure is not a subject failure"
assert_contains "${OBSERVATION_DOC}" '[Cc]ollection failure' \
  "observation model separates collection failure from subject failure"

# --- Observed dimensions -----------------------------------------------------
for dimension in '[Aa]vailability' '[Ll]atency' 'queue depth' '[Rr]esource pressure' \
                 '[Hh]eartbeat' '[Ss]uccess' '[Ff]ailure' '[Tt]ransport' \
                 '[Cc]ollector freshness'; do
  assert_contains "${OBSERVATION_DOC}" "${dimension}" \
    "observation model covers ${dimension}"
done
for resource in 'GPU' 'VRAM' 'CPU' '[Mm]emory'; do
  assert_contains "${OBSERVATION_DOC}" "${resource}" \
    "observation model covers ${resource} utilization"
done

# --- Envelope ----------------------------------------------------------------
assert_contains "${ENVELOPE_DOC}" '[Dd]eclared' "envelope is declared, not learned"
assert_contains "${ENVELOPE_DOC}" '[Hh]uman' "envelope is authored by a human"
assert_contains "${ENVELOPE_DOC}" 'unmonitored' \
  "a subject with no envelope is unmonitored rather than healthy"
assert_contains "${ENVELOPE_DOC}" '[Nn]ever (learned|derived|inferred)|not learned' \
  "envelope thresholds are never learned from observed behaviour"

# --- Degradation semantics ---------------------------------------------------
assert_contains "${DEGRADATION_DOC}" '[Hh]ysteresis' "degradation defines hysteresis"
assert_contains "${DEGRADATION_DOC}" '[Ff]lap' "degradation addresses flapping"
assert_contains "${DEGRADATION_DOC}" '[Ee]ntry' "degradation defines entry conditions"
assert_contains "${DEGRADATION_DOC}" '[Ee]xit' "degradation defines exit conditions"
assert_contains "${DEGRADATION_DOC}" '[Dd]eterministic' "degradation evaluation is deterministic"
assert_contains "${DEGRADATION_DOC}" '[Nn]ever.*future|[Nn]o .*prediction|never predicts' \
  "degradation describes observed history, never the future"

# --- Governance boundaries ---------------------------------------------------
assert_contains "${GOVERNANCE_DOC}" '[Cc]onsumes [Tt]rust' "health consumes trust state"
assert_contains "${GOVERNANCE_DOC}" '[Cc]annot change|cannot mutate' "health cannot change trust state"
assert_contains "${GOVERNANCE_DOC}" '[Rr]ecommend' "health may recommend"
assert_contains "${GOVERNANCE_DOC}" '[Aa]udit' "governance defines audit requirements"
assert_contains "${ADR}" '^### Audit requirements' "ADR-0013 defines audit requirements"

# The Trust Plane must not read health back as evidence, or the loop closes.
assert_contains "${ADR}" '[Tt]rust Plane .*(does not|never) (use|consume)' \
  "ADR-0013 forbids the Trust Plane consuming health as evidence"

# --- Reconciliation with the v0.9.6 reservation ------------------------------
# The reservation named lease-health and placement-health. v0.9.5 deliberately
# defined no lease and no placement entity, so those two have nothing to
# observe. Saying so is better than shipping entities with no referent.
assert_contains "${ADR}" 'lease' "ADR-0013 reconciles the reserved lease-health entity"
assert_contains "${ADR}" 'placement' "ADR-0013 reconciles the reserved placement-health entity"

# --- No health runtime -------------------------------------------------------
# ADR-0013 remains architecture for everything that RUNS. `tools/fabric` is
# released by ENG-0004, which implements the Fabric and evaluates no health;
# every health-runtime name below stays forbidden outright.
#
# `tools/health` is no longer among them. ENG-0006-H1 is an authorised, isolated
# record-model layer -- six frozen families, their refusals, and nothing else --
# so a bare directory-absence check would now fail for a reason that has nothing
# to do with whether a health runtime exists.
#
# Absence is still permitted; what replaces the absence check is a CLOSED
# ALLOWLIST plus a set of non-operational properties. That is strictly stronger:
# the old check could only say the directory was missing, and this says that
# whatever is there is exactly the three approved modules and that none of them
# runs anything.
for forbidden_dir in tools/monitor tools/heartbeat tools/probe \
                     tools/telemetry tools/metrics; do
  if [[ -d "${ROOT}/${forbidden_dir}" ]]; then
    fail "architecture only; ${forbidden_dir} must not exist"
  else
    pass "no implementation directory: ${forbidden_dir}"
  fi
done

# The closed Health module allowlist. Exact relative paths, compared by
# equality: a prefix or substring rule would admit `records_v2.py` or
# `health_store.py` on the strength of looking similar to something approved.
#
# ENG-0006-H6 added `store.py`, component B1/B2: the append-only Health store
# and its identifier allocation. It is the first Health module that is not a
# pure function -- and the only one authorised to name a store, an allocator,
# a production root or a serialiser. Those authorisations are pinned
# separately below, each to this one file, so none of them can drift into an
# evaluator. `store.py` therefore left the intruder battery and `store`,
# `stores.py`, `store_v2.py`, `record_store.py` and friends joined it.
#
# ENG-0006-H3A added `conditions.py`, the ADR-0019 condition grammar evaluator,
# which ENG-0006-H3 had to carry inside `records.py` because this list named
# three modules. ENG-0006-H4 added `freshness.py`, component A4, for the same
# architectural reason: an evaluator is not a record model, and the ENG-0006-D
# plan schedules a third evaluator (A5 hysteresis) after it. The list is still
# CLOSED and still compared by equality: one name was added per increment, no
# rule was relaxed, and the fixture battery below proves an unapproved module --
# including one named to look like an approved one -- is still rejected.
#
# ENG-0006-H7a added `ingest.py`, component C1: initial-envelope ingestion. It
# is the second module that may name the allocator, and the only one that may
# read an approval statement. Its two cross-package imports are pinned to it
# below, exactly as the store's are. There is still no CLI, no `__main__`, no
# `verify` (H7b) and no approval helper, and the intruder battery says so.
#
# ENG-0006-H18 added `operator.py`: what the installed helpers do (draft,
# publish, and ingest/verify as the service identity), as library code so it
# is installed and reviewed as such. The helpers themselves and the drafting
# CLI live in provisioning/health/, never here, so there is still no CLI and
# no `__main__` in this package, and `cli.py`, `approve.py`, `helper.py` and
# `publish.py` are still intruders. Its one cross-package import is pinned to
# it below.
#
# ENG-0006-H8/H9 added `observations.py`, components C3 and C4: observation
# ingestion and collector identity. It is the third module that may name the
# allocator, and it imports nothing from outside this package -- the closed
# collector set is a parameter, because the collector registry imports Trust.
# There is still no collector, CLI or `__main__`; `collector.py` stays an
# intruder.
#
# ENG-0006-H10 added `derivation.py`, component D1c: state derivation, the
# fourth module that may name the allocator. ENG-0006-H13 added `outcomes.py`,
# stage 2 of component E1: attribution of execution outcomes, ingesting through
# `observations.py`. Neither imports anything from outside this package; the
# stage that reads the Capability store is `tools/health_collection/`, outside
# it. There is still no CLI and no `__main__`.
#
# The H10/H13 completion added `collector_registry.py` (Q-H13-3), Health's
# closed collector registry -- a compiled literal that imports only the
# standard library -- and `observation_index.py` (TD-1), the rebuildable index
# behind observation replay. The index reads records through the store and
# writes only its own files under `sequences/`; it names no store base, no
# allocator and no production root, and `yaml` stays the store's alone.
HEALTH_MODULE_ALLOWLIST=(
  "tools/health/__init__.py"
  "tools/health/records.py"
  "tools/health/errors.py"
  "tools/health/conditions.py"
  "tools/health/freshness.py"
  "tools/health/hysteresis.py"
  "tools/health/store.py"
  "tools/health/ingest.py"
  "tools/health/operator.py"
  "tools/health/observations.py"
  "tools/health/derivation.py"
  "tools/health/outcomes.py"
  "tools/health/collector_registry.py"
  "tools/health/observation_index.py"
)

# Echoes every file under $1 that the allowlist does not name exactly.
# `__pycache__` is generated by importing and is git-ignored, so it is excluded
# from the comparison rather than approved by it.
health_unapproved_files() {
  local base="$1" rel approved candidate found
  while IFS= read -r found; do
    rel="${found#"${base}/"}"
    rel="tools/health/${rel}"
    approved=0
    for candidate in "${HEALTH_MODULE_ALLOWLIST[@]}"; do
      if [[ "${rel}" == "${candidate}" ]]; then approved=1; break; fi
    done
    if (( approved == 0 )); then printf '%s ' "${rel}"; fi
  done < <(find "${base}" -type f -not -path '*__pycache__*' | sort)
}

if [[ ! -e "${ROOT}/tools/health" ]]; then
  # The architecture-only state. Still entirely valid.
  pass "no health implementation directory"
else
  if [[ ! -d "${ROOT}/tools/health" ]]; then
    fail "tools/health exists and is not a directory"
  fi
  unapproved="$(health_unapproved_files "${ROOT}/tools/health")"
  if [[ -z "${unapproved}" ]]; then
    pass "tools/health holds only the approved Health modules"
  else
    fail "unapproved health implementation file(s): ${unapproved}"
  fi
  for required_module in "${HEALTH_MODULE_ALLOWLIST[@]}"; do
    if [[ -f "${ROOT}/${required_module}" ]]; then
      pass "approved Health module present: ${required_module}"
    else
      fail "approved Health module missing: ${required_module}"
    fi
  done

  # --- the allowlist rejects an unauthorised addition ----------------------
  # Asserted against a TEMPORARY FIXTURE, never by adding a file to the real
  # package. A guard that is only ever run against a compliant tree has not
  # been shown to reject anything, which is the defect this project has already
  # produced once: a suite that passes because it reads the artefact it was
  # derived from.
  allowlist_fixture="$(mktemp -d)"
  cp "${ROOT}/tools/health/__init__.py" "${allowlist_fixture}/__init__.py"
  cp "${ROOT}/tools/health/records.py" "${allowlist_fixture}/records.py"
  cp "${ROOT}/tools/health/errors.py" "${allowlist_fixture}/errors.py"
  cp "${ROOT}/tools/health/conditions.py" "${allowlist_fixture}/conditions.py"
  cp "${ROOT}/tools/health/freshness.py" "${allowlist_fixture}/freshness.py"
  cp "${ROOT}/tools/health/hysteresis.py" "${allowlist_fixture}/hysteresis.py"
  cp "${ROOT}/tools/health/store.py" "${allowlist_fixture}/store.py"
  cp "${ROOT}/tools/health/ingest.py" "${allowlist_fixture}/ingest.py"
  cp "${ROOT}/tools/health/operator.py" "${allowlist_fixture}/operator.py"
  cp "${ROOT}/tools/health/observations.py" "${allowlist_fixture}/observations.py"
  cp "${ROOT}/tools/health/derivation.py" "${allowlist_fixture}/derivation.py"
  cp "${ROOT}/tools/health/outcomes.py" "${allowlist_fixture}/outcomes.py"
  cp "${ROOT}/tools/health/collector_registry.py" "${allowlist_fixture}/collector_registry.py"
  cp "${ROOT}/tools/health/observation_index.py" "${allowlist_fixture}/observation_index.py"
  if [[ -z "$(health_unapproved_files "${allowlist_fixture}")" ]]; then
    pass "the allowlist accepts a tree holding exactly the approved modules"
  else
    fail "the allowlist rejected a compliant tree"
  fi
  for intruder in adapter.py collector.py evaluator.py scheduler.py \
                  daemon.py receiver.py service.py __main__.py records_v2.py \
                  health_store.py store_v2.py stores.py store.pyc xstore.py \
                  store_adapter.py store_collector.py record_store.py store \
                  conditions_v2.py conditions.pyc \
                  conditions_evaluator.py conditions_store.py xconditions.py \
                  conditions freshness_v2.py freshness.pyc xfreshness.py \
                  freshness_store.py freshness_collector.py freshness \
                  hysteresis_v2.py hysteresis.pyc xhysteresis.py \
                  hysteresis_store.py hysteresis \
                  ingest_v2.py ingest.pyc xingest.py ingestion.py \
                  ingest_store.py ingest cli.py verify.py approve.py \
                  publish.py helper.py observations_v2.py observations.pyc \
                  xobservations.py observation.py observations_store.py \
                  observations derivation_v2.py derivation.pyc xderivation.py \
                  derive.py derivations.py derivation outcomes_v2.py \
                  outcomes.pyc xoutcomes.py outcome.py outcomes_store.py \
                  outcomes collector_registry_v2.py collector_registry.pyc \
                  xcollector_registry.py collectors.py registry.py \
                  collector_registry observation_index_v2.py \
                  observation_index.pyc xobservation_index.py index.py \
                  observation_indexes.py observation_index; do
    : > "${allowlist_fixture}/${intruder}"
    if [[ -n "$(health_unapproved_files "${allowlist_fixture}")" ]]; then
      pass "the allowlist rejects an unapproved module: ${intruder}"
    else
      fail "the allowlist admitted an unapproved module: ${intruder}"
    fi
    rm -f "${allowlist_fixture}/${intruder}"
  done
  mkdir -p "${allowlist_fixture}/execution"
  : > "${allowlist_fixture}/execution/launch.py"
  if [[ -n "$(health_unapproved_files "${allowlist_fixture}")" ]]; then
    pass "the allowlist rejects a nested unapproved subpackage"
  else
    fail "the allowlist admitted a nested unapproved subpackage"
  fi
  rm -rf "${allowlist_fixture}"
  if [[ ! -e "${allowlist_fixture}" ]]; then
    pass "the allowlist fixture is removed"
  else
    fail "the allowlist fixture was left behind"
  fi

  # --- H1 is non-operational ----------------------------------------------
  # The properties the old absence check was standing in for. Each is a
  # different way a record model would stop being one.
  if [[ -z "$(find "${ROOT}/tools/health" -type f -perm -u+x -not -path '*__pycache__*')" ]]; then
    pass "no health module is executable"
  else
    fail "a health module carries an executable bit"
  fi
  if ! grep -rq '^#!' "${ROOT}/tools/health" --include='*.py'; then
    pass "no health module declares an interpreter line"
  else
    fail "a health module declares an interpreter line"
  fi
  if [[ ! -e "${ROOT}/tools/health/__main__.py" ]]; then
    pass "the health package has no executable entrypoint"
  else
    fail "the health package has an executable entrypoint"
  fi
  # A record model imports nothing that could reach a host, a store, a socket,
  # or another plane. Checked as import statements rather than as substrings,
  # so prose describing the absence of a thing is not mistaken for the thing.
  # ENG-0006-H6. The forbidden list is unchanged and still applies to every
  # Health module. One PAIR is excepted: `yaml` in `tools/health/store.py`.
  # H6 is the plane's serialisation boundary -- `validate()` has to parse the
  # records it reports on -- and pairing the exception to a single file is
  # what stops it drifting into the evaluators. Every other module still
  # imports no serialiser, and the store still imports no socket, no
  # subprocess and no concurrency facility.
  HEALTH_STORAGE_IMPORT_EXCEPTION="tools/health/store.py:yaml"
  # ENG-0006-H6A / Q-H6-5. The scan takes the tree to scan as an argument, so
  # the same rule that judges the repository can be pointed at a FIXTURE tree.
  # That is what lets the battery below demonstrate an approved import being
  # refused once it is moved into another module -- a claim no assertion over
  # the real tree can make, because the real tree is compliant.
  health_host_import_scan() {
    grep -rnE '^[[:space:]]*(import|from)[[:space:]]+(socket|subprocess|requests|urllib|http|asyncio|threading|multiprocessing|sqlite3|yaml)\b' \
      "$1/tools/health" --include='*.py' 2>/dev/null \
    | while IFS= read -r health_host_hit; do
        health_host_rel="tools/health/${health_host_hit#"$1/tools/health/"}"
        health_host_rel="${health_host_rel%%:*}"
        health_host_mod="$(sed -E 's/^[^:]*:[0-9]+:[[:space:]]*(import|from)[[:space:]]+([A-Za-z0-9_]+).*/\2/' \
          <<<"${health_host_hit}")"
        if [[ "${health_host_rel}:${health_host_mod}" \
              != "${HEALTH_STORAGE_IMPORT_EXCEPTION}" ]]; then
          printf '%s ' "${health_host_rel}:${health_host_mod}"
        fi
      done
  }
  health_host_imports="$(health_host_import_scan "${ROOT}")"
  if [[ -z "${health_host_imports}" ]]; then
    pass "no health module imports a network, concurrency or storage module"
  else
    fail "a health module imports a network, concurrency or storage module: ${health_host_imports}"
  fi
  # THE EXCEPTION ITSELF IS PINNED, for the same reason the forbidden sets are:
  # widening it must require changing this line.
  if [[ "${HEALTH_STORAGE_IMPORT_EXCEPTION}" == "tools/health/store.py:yaml" ]]; then
    pass "the serialiser exception names the store module and yaml alone"
  else
    fail "the serialiser import exception changed: ${HEALTH_STORAGE_IMPORT_EXCEPTION}"
  fi
  if ! grep -rqE '^[[:space:]]*(import|from)[[:space:]]+tools\.(fabric|capability|trust|collectors)\b' \
       "${ROOT}/tools/health" --include='*.py'; then
    pass "no health module imports the fabric, capability, trust or collector packages"
  else
    fail "a health module imports another plane"
  fi

  # --- the Health import boundary, decided by AST -------------------------
  # ENG-0006-H4A. The grep above is kept, and is not enough on its own: it
  # names four sibling packages out of eleven, and it reads only the ABSOLUTE
  # form, so `from ..trust import models` walked straight past the very rule
  # that forbids `tools.trust`. That was measured, not supposed.
  #
  # The other two sides of this barrier already do it properly and are the
  # precedent followed here: `tests/test-capability-runtime.sh` forbids
  # "tools.health" AND "..health" by name, and AC 25 in
  # `tests/test-fabric-runtime.sh` walks the AST for absolute, relative and
  # dynamic imports. The Health-outbound direction was the weakest of the
  # three.
  #
  # ALLOWLIST, NOT DENYLIST. The permitted set below is compared by exact
  # equality, because a denylist of planes silently permits the next package
  # somebody adds under tools/. ENG-0006-D foresees two Health dependencies,
  # and each must arrive with its own increment, justification and negative
  # tests, exactly as the module allowlist does:
  #
  #   * `tools.common` -- `ImmutableStore`, the declared base for H6's
  #     HealthStore (ENG-0006-D lines 100, 187, 504). AUTHORISED BY H6, and
  #     authorised as `tools.common.immutable_store`, NOT as `tools.common`:
  #     the guard matches on exact name or dotted prefix, so naming the module
  #     admits the one module H6 needs while every other future member of
  #     tools.common still has to come back here.
  #
  # ENG-0006-H6A / Q-H6-5. Each entry is now a `file:module` PAIR, not a bare
  # module name. H6 authorised the import for the PACKAGE, which meant the AST
  # guard would have let any Health module import `ImmutableStore` -- the
  # authorisation was wider than the justification. The pair form matches the
  # serialiser exception above, so both cross-package dependencies are now
  # expressed the same way and both are scoped to `tools/health/store.py`
  # alone. A bare module name is refused outright by the shape pin below, so
  # a package-wide permission cannot return by accident.
  #   * `tools.capability.records` -- `OUTCOME_CLASSES`, read-only, for
  #     H13/E1's execution-outcome collector (ENG-0006-D line 261). STILL NOT
  #     AUTHORISED.
  #
  # Health-local imports (`from .`, `from . import`) and the standard library
  # stay permitted: the rule is about leaving the package, not about importing.
  #
  # ENG-0006-H7a (ruling D-2). Two more pairs, both scoped to `ingest.py` and
  # both naming one MODULE of tools.common, never the package:
  #   * `tools.common.canonical_json` -- the shared byte-identical copy of the
  #     Capability encoder (ruling O-3), which defines the approval digest.
  #   * `tools.common.trusted_source` -- descriptor-checked reading of the
  #     approval statement from a directory this process cannot write.
  #
  # ENG-0006-H18. One more pair, scoped to `operator.py`:
  #   * `tools.common.canonical_json` -- drafting a statement IS producing its
  #     canonical bytes. Everything else operator.py reads (the statement, the
  #     store) it reaches through `ingest` and `store`, never directly.
  HEALTH_PERMITTED_PLANE_IMPORTS=("tools/health/store.py:tools.common.immutable_store"
                                  "tools/health/ingest.py:tools.common.canonical_json"
                                  "tools/health/ingest.py:tools.common.trusted_source"
                                  "tools/health/operator.py:tools.common.canonical_json")
  # ENG-0006-H4B. The H4A guard matched import STATEMENTS plus two callee
  # spellings, and that was not enough: it tracked no name binding, so
  #
  #     _ALIAS = __import__
  #     _TRUST = _ALIAS("tools.trust.models")
  #
  # loaded another plane from inside a Health module with every suite green.
  # A bare `__import__` on the right of an assignment is a Name LOAD, not a
  # Call, and the later call's callee is `_ALIAS`. Fourteen of sixteen
  # dangerous fixtures were admitted. So the rule now reads the IDENTIFIER
  # wherever it appears -- assignment, call, attribute root or any other
  # expression -- rather than trying to recognise a call shape.
  HEALTH_FORBIDDEN_NAMES=(__import__ import_module eval exec compile
                          builtins __builtins__ globals locals vars)
  # Attributes are a SHORTER list on purpose. `compile` is deliberately absent:
  # `re.compile` is in legitimate use seven times in the record model, and the
  # BUILTIN `compile` cannot be reached as an attribute without a root named
  # `builtins` or `__builtins__`, both of which the Name list above forbids.
  # `getattr` is permitted for the mirror-image reason -- it is in legitimate
  # use twice in the citation validator, and `getattr(builtins, "eval")` is
  # already caught by its root.
  HEALTH_FORBIDDEN_ATTRS=(__import__ import_module eval exec)
  # THE POLICY ITSELF IS PINNED. Without this, deleting a name from the sets
  # above would silently retire a prohibition and every suite would still pass
  # -- which is how the H4A gap survived its own review. Each required name is
  # asserted present, and the permitted set is asserted EMPTY so a cross-plane
  # permission cannot arrive without an increment that changes this line.
  for required_name in __import__ import_module eval exec compile builtins \
                       __builtins__ globals locals vars; do
    if [[ " ${HEALTH_FORBIDDEN_NAMES[*]} " == *" ${required_name} "* ]]; then
      pass "the import policy forbids the identifier ${required_name}"
    else
      fail "the import policy no longer forbids ${required_name}"
    fi
  done
  for required_attr in __import__ import_module eval exec; do
    if [[ " ${HEALTH_FORBIDDEN_ATTRS[*]} " == *" ${required_attr} "* ]]; then
      pass "the import policy forbids the attribute .${required_attr}"
    else
      fail "the import policy no longer forbids the attribute .${required_attr}"
    fi
  done
  # `compile` must stay OUT of the attribute list: `re.compile` is legitimate
  # and in use, and the builtin is unreachable as an attribute without a root
  # the Name list already forbids.
  if [[ " ${HEALTH_FORBIDDEN_ATTRS[*]} " != *" compile "* ]]; then
    pass "the policy permits .compile as an attribute, so re.compile still works"
  else
    fail "the policy forbids .compile as an attribute, which breaks re.compile"
  fi
  # Pinned by EXACT CONTENT, not by emptiness. H4B could assert the set was
  # empty; now that one import is authorised, emptiness is no longer the
  # property to hold, and "non-empty" would be no property at all -- it would
  # accept `tools.trust`. The exact expected contents are therefore spelled
  # out, so permitting anything further, widening the entry to `tools.common`,
  # or widening its SCOPE from one module to the package, must change this line.
  if [[ "${HEALTH_PERMITTED_PLANE_IMPORTS[*]}" \
        == "tools/health/store.py:tools.common.immutable_store tools/health/ingest.py:tools.common.canonical_json tools/health/ingest.py:tools.common.trusted_source tools/health/operator.py:tools.common.canonical_json" ]]; then
    pass "exactly four cross-plane imports are permitted: one to the store, two to ingestion, one to the operator commands"
  else
    fail "the permitted cross-plane set changed: ${HEALTH_PERMITTED_PLANE_IMPORTS[*]}"
  fi
  # SHAPE PIN. Every entry must carry a file scope. A bare module name would be
  # read by the scan as applying to no file at all -- but relying on that would
  # make a silent mistake into a silent pass, so the shape is asserted outright.
  for health_permitted_entry in "${HEALTH_PERMITTED_PLANE_IMPORTS[@]}"; do
    if [[ "${health_permitted_entry}" == tools/health/*.py:*.* ]]; then
      pass "the permitted entry is scoped to a file: ${health_permitted_entry}"
    else
      fail "a permitted cross-plane import is not scoped to a file: ${health_permitted_entry}"
    fi
  done
  # The denied planes are compared against the MODULE half of each pair, so
  # that `tools/health/store.py:tools.common.immutable_store` is not mistaken
  # for a permission on `tools.common` by a substring match.
  health_permitted_modules=""
  for health_permitted_entry in "${HEALTH_PERMITTED_PLANE_IMPORTS[@]}"; do
    health_permitted_modules+="${health_permitted_entry##*:} "
  done
  for health_denied_plane in tools.trust tools.fabric tools.capability \
                             tools.observation tools.common tools; do
    if [[ " ${health_permitted_modules} " == *" ${health_denied_plane} "* ]]; then
      fail "${health_denied_plane} must not be permitted to any health module"
    else
      pass "${health_denied_plane} is not permitted to any health module"
    fi
  done
  # And only the store and ingestion modules may appear on the left of any
  # pair, each with its own modules and no other's.
  for health_permitted_entry in "${HEALTH_PERMITTED_PLANE_IMPORTS[@]}"; do
    case "${health_permitted_entry}" in
      tools/health/store.py:tools.common.immutable_store \
      | tools/health/ingest.py:tools.common.canonical_json \
      | tools/health/ingest.py:tools.common.trusted_source \
      | tools/health/operator.py:tools.common.canonical_json)
        pass "the permitted entry is scoped to its one module: ${health_permitted_entry}" ;;
      *)
        fail "a cross-plane import is permitted outside the store/ingest pairs: ${health_permitted_entry}" ;;
    esac
  done

  # ENG-0006-H6A / Q-H6-5. Root-parameterised for the same reason the
  # serialiser scan is: the module-scoped rule can only be DEMONSTRATED
  # against a tree where an approved import has been moved, and the real
  # tree is compliant by construction.
  health_ast_scan() {
    HEALTH_PERMITTED="${HEALTH_PERMITTED_PLANE_IMPORTS[*]-}" \
    HEALTH_FORBIDDEN_NAMES="${HEALTH_FORBIDDEN_NAMES[*]}" \
    HEALTH_FORBIDDEN_ATTRS="${HEALTH_FORBIDDEN_ATTRS[*]}" \
    python3 - "$1" <<'HEALTHIMPORTS'
import ast
import os
import pathlib
import sys

root = pathlib.Path(sys.argv[1])
# ENG-0006-H6A / Q-H6-5. Entries are `path:module` PAIRS, so a cross-package
# permission belongs to ONE file rather than to the package. An entry with no
# file scope permits nothing at all -- deliberately fail-closed -- and the
# suite's shape pin asserts that such an entry can never arrive unnoticed.
permitted_pairs = set()
for entry in (os.environ.get("HEALTH_PERMITTED", "") or "").split():
    if ":" in entry:
        scope, permitted_module = entry.rsplit(":", 1)
        permitted_pairs.add((scope, permitted_module))


def permits(relative_path, imported):
    """Whether THIS file is permitted THIS import, by exact name or dotted prefix."""
    return any(scope == relative_path
               and (imported == module or imported.startswith(module + "."))
               for scope, module in permitted_pairs)
forbidden_names = set((os.environ.get("HEALTH_FORBIDDEN_NAMES", "") or "").split())
forbidden_attrs = set((os.environ.get("HEALTH_FORBIDDEN_ATTRS", "") or "").split())
violations = []
for path in sorted((root / "tools/health").rglob("*.py")):
    if "__pycache__" in path.parts:
        continue
    rel = path.relative_to(root).as_posix()
    tree = ast.parse(path.read_text())
    for node in ast.walk(tree):
        # `import tools.X`, `import tools.X.Y`, `import tools.X as Z`
        if isinstance(node, ast.Import):
            for alias in node.names:
                if alias.name == "tools" or alias.name.startswith("tools."):
                    if not permits(rel, alias.name):
                        violations.append(f"{rel}: import {alias.name}")
                if alias.name == "importlib" or alias.name.startswith("importlib"):
                    violations.append(f"{rel}: import {alias.name} (dynamic import)")
        elif isinstance(node, ast.ImportFrom):
            # level 0 is absolute; level 1 is inside tools.health; level >= 2
            # escapes the package and names a sibling plane.
            if node.level == 0:
                module = node.module or ""
                if module == "tools" or module.startswith("tools."):
                    if not permits(rel, module):
                        violations.append(f"{rel}: from {module} import ...")
                if module == "importlib" or module.startswith("importlib."):
                    violations.append(f"{rel}: from {module} import ... (dynamic)")
            elif node.level >= 2:
                sibling = ("tools." + node.module.split(".")[0]) if node.module else "tools"
                resolved = "tools." + node.module if node.module else "tools"
                if not permits(rel, resolved):
                    dots = "." * node.level
                    violations.append(
                        f"{rel}: from {dots}{node.module or ''} import ... "
                        f"(relative, resolves to {sibling})")
        # `importlib.import_module(...)` and `__import__(...)`
        elif isinstance(node, ast.Call):
            target = node.func
            name = None
            if isinstance(target, ast.Name):
                name = target.id
            elif isinstance(target, ast.Attribute):
                name = target.attr
            if name in ("import_module", "__import__"):
                violations.append(f"{rel}: {name}() (dynamic import)")
        # ENG-0006-H4B. `ast.walk` visits every node, so a Name serving as a
        # call's callee is seen here as well -- the Call clause above is kept
        # as defence in depth rather than replaced.
        elif isinstance(node, ast.Name):
            if node.id in forbidden_names:
                violations.append(f"{rel}:{node.lineno}: reference to {node.id}")
        elif isinstance(node, ast.Attribute):
            if node.attr in forbidden_attrs:
                violations.append(f"{rel}:{node.lineno}: attribute .{node.attr}")
print(" | ".join(violations))
HEALTHIMPORTS
  }
  health_import_report="$(health_ast_scan "${ROOT}")"
  if [[ -z "${health_import_report}" ]]; then
    pass "no health module reaches another plane or a dynamic-import facility"
  else
    fail "a health module leaves its package: ${health_import_report}"
  fi

  # ENG-0006-H6A / Q-H6-5. THE MODULE-SCOPED RULE, DEMONSTRATED.
  #
  # Asserting that the compliant tree passes proves nothing about scope: it
  # would pass under a package-wide permission too. The only way to show the
  # permission is bound to one file is to MOVE it and watch the scan refuse
  # it. That needs a tree the suite may edit, so the approved modules are
  # copied into a fixture and the same two scans are pointed at the copy.
  boundary_fixture="$(mktemp -d)"
  mkdir -p "${boundary_fixture}/tools/health"
  cp "${ROOT}"/tools/health/*.py "${boundary_fixture}/tools/health/"
  if [[ -z "$(health_ast_scan "${boundary_fixture}")" ]] \
     && [[ -z "$(health_host_import_scan "${boundary_fixture}")" ]]; then
    pass "the fixture copy of the approved tree is clean, so the battery starts from zero"
  else
    fail "the fixture copy of the approved tree is not clean"
  fi
  # Positive control, and NOT a repeat of the clean check above: that the
  # fixture is clean is only meaningful if the fixture actually exercises the
  # permission. A copy that silently failed would also scan clean. So the
  # fixture's store module is asserted to really carry the approved import.
  if grep -qE '^[[:space:]]*from[[:space:]]+\.\.common\.immutable_store[[:space:]]+import' \
       "${boundary_fixture}/tools/health/store.py" \
     && grep -qE '^[[:space:]]*import[[:space:]]+yaml\b' \
       "${boundary_fixture}/tools/health/store.py"; then
    pass "the fixture's store module really carries both authorised imports"
  else
    fail "the fixture's store module does not carry the authorised imports, so the battery is vacuous"
  fi
  if grep -qE '^[[:space:]]*from[[:space:]]+\.\.common\.canonical_json[[:space:]]+import' \
       "${boundary_fixture}/tools/health/ingest.py" \
     && grep -qE '^[[:space:]]*from[[:space:]]+\.\.common\.trusted_source[[:space:]]+import' \
       "${boundary_fixture}/tools/health/ingest.py"; then
    pass "the fixture's ingestion module really carries both authorised imports"
  else
    fail "the fixture's ingestion module does not carry its imports, so the battery is vacuous"
  fi
  # Every spelling of the approved cross-package import, moved into every
  # other approved module. Each must be refused.
  for health_moved_form in \
      'from ..common.immutable_store import ImmutableStore' \
      'from ..common.immutable_store import ImmutableStore as _S' \
      'from ..common import immutable_store' \
      'from tools.common.immutable_store import ImmutableStore' \
      'import tools.common.immutable_store' \
      'import tools.common.immutable_store as _S' \
      'from ...tools.common.immutable_store import ImmutableStore'; do
    for health_victim in __init__ records errors conditions freshness hysteresis ingest observations derivation outcomes collector_registry observation_index; do
      printf '%s\n' "${health_moved_form}" \
        > "${boundary_fixture}/tools/health/${health_victim}.py"
      cat "${ROOT}/tools/health/${health_victim}.py" \
        >> "${boundary_fixture}/tools/health/${health_victim}.py"
      if [[ -n "$(health_ast_scan "${boundary_fixture}")" ]]; then
        pass "refused in ${health_victim}.py: ${health_moved_form}"
      else
        fail "PERMITTED in ${health_victim}.py: ${health_moved_form}"
      fi
      cp "${ROOT}/tools/health/${health_victim}.py" \
        "${boundary_fixture}/tools/health/${health_victim}.py"
    done
  done
  # The same for the serialiser. `yaml` is the store's alone.
  for health_moved_yaml in 'import yaml' 'import yaml as _y' 'from yaml import safe_load'; do
    for health_victim in __init__ records errors conditions freshness hysteresis ingest operator observations derivation outcomes collector_registry observation_index; do
      printf '%s\n' "${health_moved_yaml}" \
        > "${boundary_fixture}/tools/health/${health_victim}.py"
      cat "${ROOT}/tools/health/${health_victim}.py" \
        >> "${boundary_fixture}/tools/health/${health_victim}.py"
      if [[ -n "$(health_host_import_scan "${boundary_fixture}")" ]]; then
        pass "refused in ${health_victim}.py: ${health_moved_yaml}"
      else
        fail "PERMITTED in ${health_victim}.py: ${health_moved_yaml}"
      fi
      cp "${ROOT}/tools/health/${health_victim}.py" \
        "${boundary_fixture}/tools/health/${health_victim}.py"
    done
  done
  # ENG-0006-H7a. Ingestion's two imports, moved into every other module --
  # the store included -- are refused in every spelling.
  for health_moved_form in \
      'from ..common.canonical_json import serialise' \
      'from ..common.canonical_json import parse as _p' \
      'from tools.common.canonical_json import serialise' \
      'import tools.common.canonical_json' \
      'from ..common.trusted_source import open_trusted_regular_file' \
      'from tools.common.trusted_source import TrustedSourceError' \
      'import tools.common.trusted_source as _t'; do
    for health_victim in __init__ records errors conditions freshness hysteresis store observations derivation outcomes collector_registry observation_index; do
      printf '%s\n' "${health_moved_form}" \
        > "${boundary_fixture}/tools/health/${health_victim}.py"
      cat "${ROOT}/tools/health/${health_victim}.py" \
        >> "${boundary_fixture}/tools/health/${health_victim}.py"
      if [[ -n "$(health_ast_scan "${boundary_fixture}")" ]]; then
        pass "refused in ${health_victim}.py: ${health_moved_form}"
      else
        fail "PERMITTED in ${health_victim}.py: ${health_moved_form}"
      fi
      cp "${ROOT}/tools/health/${health_victim}.py" \
        "${boundary_fixture}/tools/health/${health_victim}.py"
    done
  done
  # The pairs name MODULES. The package form resolves to `tools.common` and is
  # refused even in ingest.py, as is any other member of tools.common.
  for health_package_form in 'from ..common import canonical_json' \
                             'from ..common import trusted_source' \
                             'import tools.common' \
                             'from ..common.containment import contained_path' \
                             'from ..common.yaml_strict import loads_strict'; do
    printf '%s\n' "${health_package_form}" > "${boundary_fixture}/tools/health/ingest.py"
    cat "${ROOT}/tools/health/ingest.py" >> "${boundary_fixture}/tools/health/ingest.py"
    if [[ -n "$(health_ast_scan "${boundary_fixture}")" ]]; then
      pass "refused in ingest.py: ${health_package_form}"
    else
      fail "PERMITTED in ingest.py: ${health_package_form}"
    fi
    cp "${ROOT}/tools/health/ingest.py" "${boundary_fixture}/tools/health/ingest.py"
  done
  # ENG-0006-H18. The operator module's pair is canonical_json alone: the
  # store base and descriptor reading, moved into it, are refused.
  for health_moved_form in \
      'from ..common.trusted_source import open_trusted_regular_file' \
      'import tools.common.trusted_source as _t' \
      'from ..common.immutable_store import ImmutableStore' \
      'from ..common import canonical_json' \
      'from ..common.yaml_strict import loads_strict'; do
    printf '%s\n' "${health_moved_form}" > "${boundary_fixture}/tools/health/operator.py"
    cat "${ROOT}/tools/health/operator.py" >> "${boundary_fixture}/tools/health/operator.py"
    if [[ -n "$(health_ast_scan "${boundary_fixture}")" ]]; then
      pass "refused in operator.py: ${health_moved_form}"
    else
      fail "PERMITTED in operator.py: ${health_moved_form}"
    fi
    cp "${ROOT}/tools/health/operator.py" "${boundary_fixture}/tools/health/operator.py"
  done
  for health_impostor in ingest2.py ingestion.py approve.py verify.py; do
    printf 'from ..common.canonical_json import serialise\nfrom ..common.trusted_source import open_trusted_regular_file\n' \
      > "${boundary_fixture}/tools/health/${health_impostor}"
    if [[ -n "$(health_ast_scan "${boundary_fixture}")" ]]; then
      pass "refused in a new module named ${health_impostor}"
    else
      fail "a new module named ${health_impostor} was permitted the ingestion imports"
    fi
    rm -f "${boundary_fixture}/tools/health/${health_impostor}"
  done
  # And a NEW module may not carry either, however it is named -- including a
  # name chosen to look like the authorised one.
  for health_impostor in store2.py health_store.py stores.py store_base.py; do
    printf 'from ..common.immutable_store import ImmutableStore\nimport yaml\n' \
      > "${boundary_fixture}/tools/health/${health_impostor}"
    if [[ -n "$(health_ast_scan "${boundary_fixture}")" ]] \
       && [[ -n "$(health_host_import_scan "${boundary_fixture}")" ]]; then
      pass "refused in a new module named ${health_impostor}"
    else
      fail "a new module named ${health_impostor} was permitted the store imports"
    fi
    rm -f "${boundary_fixture}/tools/health/${health_impostor}"
  done
  # H4B's protections are unchanged by the rescoping: still refused ANYWHERE,
  # including in the store module, which now has one authorisation and no more.
  for health_still_forbidden in \
      'from ..trust import models' \
      'from ..fabric import records' \
      'from ..capability import records' \
      'from ..collectors import probe' \
      'import tools.trust.models' \
      'import importlib' \
      'from importlib import import_module' \
      '_A = __import__' \
      'eval("1")' \
      'exec("x=1")' \
      'import tools.common.secrets' \
      'from ..common import anything_else'; do
    for health_victim in records store ingest observations derivation outcomes collector_registry observation_index; do
      printf '%s\n' "${health_still_forbidden}" \
        > "${boundary_fixture}/tools/health/${health_victim}.py"
      cat "${ROOT}/tools/health/${health_victim}.py" \
        >> "${boundary_fixture}/tools/health/${health_victim}.py"
      if [[ -n "$(health_ast_scan "${boundary_fixture}")" ]]; then
        pass "still refused in ${health_victim}.py: ${health_still_forbidden}"
      else
        fail "H4B protection lost in ${health_victim}.py: ${health_still_forbidden}"
      fi
      cp "${ROOT}/tools/health/${health_victim}.py" \
        "${boundary_fixture}/tools/health/${health_victim}.py"
    done
  done
  rm -rf "${boundary_fixture}"
  if [[ ! -e "${boundary_fixture}" ]]; then
    pass "the import-boundary fixture is removed"
  else
    fail "the import-boundary fixture was left behind"
  fi
  # The scan must cover EVERY approved module, not only the evaluators: the
  # H4A gap included `errors.py` and `__init__.py`, which no suite inspected.
  health_scanned="$(
    python3 - "${ROOT}" <<'HEALTHSCANNED'
import pathlib
import sys

root = pathlib.Path(sys.argv[1])
print(",".join(p.relative_to(root).as_posix()
               for p in sorted((root / "tools/health").rglob("*.py"))
               if "__pycache__" not in p.parts))
HEALTHSCANNED
  )"
  for approved_module in "${HEALTH_MODULE_ALLOWLIST[@]}"; do
    if [[ ",${health_scanned}," == *",${approved_module},"* ]]; then
      pass "the import boundary scans ${approved_module}"
    else
      fail "the import boundary never scanned ${approved_module}"
    fi
  done
  # ENG-0006-H6. This assertion was written when the plane had no store, and
  # it is kept rather than deleted: the EVALUATORS must still not reach
  # storage, and deleting the rule because one module now legitimately breaks
  # it would retire the guard for the other six. The scan therefore skips
  # `store.py` alone -- which necessarily names its base class, its allocator
  # and the production roots it refuses -- and still holds everywhere else.
  #
  # ENG-0006-H7a (ruling D-2). `ingest.py` allocates the envelope identifier,
  # so it names `allocate_id`. It is excepted from this scan and then held to
  # a NARROWER rule of its own just below: it may name the allocator and
  # nothing else on this list -- not the store base class, not a production
  # root.
  #
  # ENG-0006-H8/H9. `observations.py` allocates the observation identifier and
  # is held to the same narrower rule as ingestion.
  #
  # ENG-0006-H10. `derivation.py` allocates the state identifier and is held to
  # the same narrower rule. `outcomes.py` allocates nothing -- it writes only
  # through `observations.py` -- and is not excepted.
  HEALTH_STORAGE_NAME_EXCEPTIONS=("tools/health/store.py" "tools/health/ingest.py"
                                  "tools/health/observations.py"
                                  "tools/health/derivation.py")
  health_storage_names="$(
    grep -rlE 'ImmutableStore|allocate_id|/var/lib/kyri' \
      "${ROOT}/tools/health" --include='*.py' 2>/dev/null \
    | while IFS= read -r health_storage_hit; do
        health_storage_rel="tools/health/${health_storage_hit#"${ROOT}/tools/health/"}"
        if [[ " ${HEALTH_STORAGE_NAME_EXCEPTIONS[*]} " != *" ${health_storage_rel} "* ]]; then
          printf '%s ' "${health_storage_rel}"
        fi
      done
  )"
  if [[ -z "${health_storage_names}" ]]; then
    pass "no health module outside the store names a store, an allocator or a production root"
  else
    fail "a health module names a store, an allocator or a production root: ${health_storage_names}"
  fi
  # The exemption is pinned by exact content, so widening it must change this
  # line -- the same reason the forbidden sets and the permitted import set
  # are pinned.
  if [[ "${HEALTH_STORAGE_NAME_EXCEPTIONS[*]}" \
        == "tools/health/store.py tools/health/ingest.py tools/health/observations.py tools/health/derivation.py" ]]; then
    pass "the storage-name exemption names the store, the two ingestion modules and derivation alone"
  else
    fail "the storage-name exemption changed: ${HEALTH_STORAGE_NAME_EXCEPTIONS[*]}"
  fi
  for health_ingesting_module in ingest observations derivation; do
    if ! grep -qE 'ImmutableStore|/var/lib/kyri' \
         "${ROOT}/tools/health/${health_ingesting_module}.py"; then
      pass "tools/health/${health_ingesting_module}.py names no store base class and no production root"
    else
      fail "tools/health/${health_ingesting_module}.py names a store base class or a production root"
    fi
  done
  # And each pure module is checked BY NAME as well as by the scan above. A
  # scan with an exemption list can be widened; an enumeration cannot be,
  # without deleting a line that says which module stopped being checked.
  for health_pure_module in __init__ records errors conditions freshness hysteresis outcomes collector_registry observation_index; do
    if ! grep -qE 'ImmutableStore|allocate_id|/var/lib/kyri' \
         "${ROOT}/tools/health/${health_pure_module}.py" 2>/dev/null; then
      pass "tools/health/${health_pure_module}.py names no store, allocator or production root"
    else
      fail "tools/health/${health_pure_module}.py names a store, an allocator or a production root"
    fi
  done
  # And the store names them only to REFUSE the production roots. H6 must not
  # create /var/lib/kyri/health; the suite proves the refusal behaviourally,
  # and this proves the module contains no provisioning verb beside the path.
  if ! grep -nE '(mkdir|makedirs|touch|chown|chmod|rmtree|unlink)[^|]*/var/lib/kyri' \
       "${ROOT}/tools/health/store.py" >/dev/null 2>&1; then
    pass "the store never provisions a production path"
  else
    fail "the store provisions a production path"
  fi
fi

# No health runtime records may be committed.
HEALTH_RUNTIME_RECORDS="$(git -C "${ROOT}" ls-files \
  '*CHOBS-[0-9][0-9][0-9][0-9][0-9][0-9]*' \
  '*CHSTATE-[0-9][0-9][0-9][0-9][0-9][0-9]*' \
  '*CHBEAT-[0-9][0-9][0-9][0-9][0-9][0-9]*' \
  '*CHDEG-[0-9][0-9][0-9][0-9][0-9][0-9]*' \
  '*CHREC-[0-9][0-9][0-9][0-9][0-9][0-9]*' 2>/dev/null)" || HEALTH_RUNTIME_RECORDS=""
if [[ -z "${HEALTH_RUNTIME_RECORDS}" ]]; then
  pass "no health runtime records are committed"
else
  fail "health runtime records must not be committed: ${HEALTH_RUNTIME_RECORDS}"
fi

# The health documentation must not acquire an execution vocabulary.
for doc in "${HEALTH_DOC}" "${OBSERVATION_DOC}" "${GOVERNANCE_DOC}" "${DEGRADATION_DOC}"; do
  assert_absent_in "${doc}" \
    '(docker (run|exec)|ssh +[a-z]|systemctl (start|restart)|curl +http|apt-get install|pip install)' \
    "$(basename "${doc}") contains no execution command"
done

# No probing vocabulary asserted as a thing that happens. Health in this
# release describes what a future runtime would record, not something running.
for probe_word in 'we poll' 'polls every' 'scrape interval' 'probe interval' \
                  'is running' 'currently monitors'; do
  matches="$(grep -rIniE -e "${probe_word}" "${ROOT}/docs/health/" 2>/dev/null || true)"
  if [[ -z "${matches}" ]]; then
    pass "no runtime behaviour asserted: ${probe_word}"
  else
    fail "health documentation asserts runtime behaviour: ${probe_word}"
  fi
done

# --- Schema invariants -------------------------------------------------------
set +e
python3 - "${ROOT}" <<'PY'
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


try:
    from tools.common.yaml_strict import load_strict
except Exception as exc:  # noqa: BLE001
    print(f"FAIL: strict YAML loader is importable ({exc})", file=sys.stderr)
    print("__FAILURES__=1")
    sys.exit(1)


def load(relative):
    path = root / relative
    if not path.is_file():
        return None
    return load_strict(path)


EXPECTED_IDS = {
    "capability-health-envelope": ("CHENV", 4),
    "capability-heartbeat": ("CHBEAT", 6),
    "capability-health-observation": ("CHOBS", 6),
    "capability-health-state": ("CHSTATE", 6),
    "capability-degradation-event": ("CHDEG", 6),
    "capability-health-recommendation": ("CHREC", 6),
}

schemas = {}
for name, (prefix, digits) in EXPECTED_IDS.items():
    schema = load(f"platform-model/schemas/{name}.schema.yaml")
    check(schema is not None, f"{name} schema loads")
    if schema is None:
        continue
    schemas[name] = schema
    check(schema.get("schema_for") == name, f"{name} declares schema_for")
    check(schema.get("id_pattern") == f"^{prefix}-[0-9]{{{digits}}}$",
          f"{name} uses the {prefix} identifier pattern")
    provenance = schema.get("provenance") or {}
    check(provenance.get("source") == "docs/decisions/ADR-0013-capability-health-plane.md",
          f"{name} cites ADR-0013 as its source")

# Everything the health plane records is immutable. A health history that can
# be edited cannot answer what was known at the moment a decision was made.
for name in EXPECTED_IDS:
    schema = schemas.get(name, {})
    check(schema.get("mutability") == "immutable", f"{name} is immutable")
    check(schema.get("update_methods") == "none", f"{name} has no update method")
    check(schema.get("delete_methods") == "none", f"{name} has no delete method")

# --- The invariant the whole layer exists to preserve -----------------------
for name in EXPECTED_IDS:
    schema = schemas.get(name, {})
    check(schema.get("may_modify_trust_state") is False,
          f"{name} may never modify trust state")
    check(schema.get("may_execute") is False,
          f"{name} may never execute anything")

# --- Envelope: declared, never learned --------------------------------------
env = schemas.get("capability-health-envelope", {})
for field in ("envelope_id", "subject_type", "subject_id", "dimensions",
              "evaluation", "provenance"):
    check(field in (env.get("required_fields") or []), f"envelope requires {field}")
check(env.get("authored_by") == "human",
      "an envelope is authored by a human")
check(env.get("threshold_source") == "declared-only",
      "envelope thresholds are declared, never learned from behaviour")
check(env.get("absent_envelope_means") == "unmonitored",
      "a subject with no envelope is unmonitored, never healthy")
for forbidden in ("learned_threshold", "auto_threshold", "baseline_threshold",
                  "anomaly_model", "forecast", "predicted_limit", "trust_state"):
    check(forbidden in (env.get("forbidden_fields") or []),
          f"envelope forbids {forbidden}")

# Experience may be cited as supporting evidence for a human's judgement. It
# may never author or mutate the policy, or the threshold becomes one the
# subject taught the platform.
check(env.get("experience_may_reference") is True,
      "Experience output may be referenced as supporting evidence")
check(env.get("experience_may_author") is False,
      "Experience cannot author an envelope")
check(env.get("experience_may_mutate") is False,
      "Experience cannot mutate an envelope")
check(env.get("baseline_promotion") == "forbidden",
      "no baseline automatically becomes a threshold")
check(env.get("violation_widens_threshold") is False,
      "frequent violations cannot widen a threshold")
check(env.get("change_requires") == "immutable-approval",
      "envelope changes require immutable approval")

# The Null Policy Rule, applied per metric rather than per envelope. An
# envelope covering four dimensions and declaring three of them must not report
# the fourth as satisfied.
check(env.get("null_policy_scope") == "per-metric",
      "the null policy rule applies independently per metric")
check(env.get("absent_threshold_means") == "insufficient-policy",
      "a metric with no threshold produces insufficient-policy")
check(env.get("absent_threshold_never_means") == "healthy",
      "a missing threshold never produces healthy")

# Supersession keeps the chain readable, and never reaches back.
check("envelope_version" in (env.get("required_fields") or []),
      "envelope records its version")
check(env.get("supersession") == "new-record-only",
      "an envelope is superseded, never edited")
check(env.get("supersession_rewrites_prior_evaluations") is False,
      "superseding an envelope never rewrites evaluations made against the old one")

# --- Observation: evidence, never a conclusion ------------------------------
obs = schemas.get("capability-health-observation", {})
# `source` was a free-text field until ENG-0006-C. A self-chosen string is not
# an identity: it cannot be weighed against a contradicting observation, and it
# lets a forged observation name any origin it likes. It is now a governed
# collector_id from the existing closed registry, with a source_fingerprint --
# the two fields the released `observation` schema already requires.
for field in ("observation_id", "subject_type", "subject_id", "dimension",
              "measured_value", "unit", "observed_at", "collector_id",
              "source_fingerprint", "collection_status", "provenance"):
    check(field in (obs.get("required_fields") or []), f"observation requires {field}")
check("source" in (obs.get("forbidden_fields") or []),
      "a free-text observation source is forbidden")
check(obs.get("collector_identity") == "closed-registry",
      "an observation's collector identity comes from the closed registry")
check(obs.get("record_class") == "evidence",
      "an observation is evidence")
# The distinction that stops a monitoring outage manufacturing findings.
check(obs.get("collection_failure_implies_subject_failure") is False,
      "a collection failure implies nothing about the subject")
statuses = (obs.get("enums") or {}).get("collection_status") or []
for value in ("collected", "failed", "unavailable"):
    check(value in statuses, f"collection status includes {value}")
dimensions = (obs.get("enums") or {}).get("dimension") or []
for value in ("availability", "heartbeat-freshness", "latency", "queue-depth",
              "success-count", "failure-count", "cpu-utilization",
              "memory-utilization", "gpu-utilization", "vram-utilization",
              "transport-health", "collector-freshness"):
    check(value in dimensions, f"observation dimension includes {value}")
for forbidden in ("health_state", "verdict", "conclusion", "trust_state",
                  "predicted_value", "forecast", "anomaly_score", "command"):
    check(forbidden in (obs.get("forbidden_fields") or []),
          f"observation forbids {forbidden}")

# --- State: derived, deterministic, cited -----------------------------------
state = schemas.get("capability-health-state", {})
for field in ("state_id", "subject_type", "subject_id", "state", "envelope_id",
              "derived_from_observation_ids", "freshness", "reason",
              "evaluated_at", "provenance"):
    check(field in (state.get("required_fields") or []), f"health state requires {field}")
check(state.get("supersession") == "new-record-only",
      "a health state is superseded, never edited")
check(state.get("evaluation") == "deterministic",
      "health evaluation is deterministic for identical inputs")
check(state.get("default_state") == "unknown",
      "the default health state is unknown")
health_states = (state.get("enums") or {}).get("state") or []
for value in ("unknown", "unmonitored", "insufficient-policy", "healthy",
              "degraded", "unavailable", "withheld"):
    check(value in health_states, f"health state enum includes {value}")
check(len(health_states) == 7, "exactly seven health states are defined")

# Only these may support a positive claim. Everything else is an absence of
# one, and an absence must never be rendered as reassurance.
check(state.get("states_supporting_positive_claim") == ["healthy"],
      "only healthy supports a positive claim")
check(set(state.get("inert_states") or [])
      == {"unknown", "unmonitored", "insufficient-policy", "withheld"},
      "unknown, unmonitored, insufficient-policy, and withheld are inert on eligibility")
# Fresh positive evidence of an ineligible condition is the only thing that
# subtracts. An absence never clears a finding either.
check(state.get("removal_requires") == "fresh-positive-evidence",
      "removal from eligibility requires fresh positive evidence")
check(state.get("unknown_may_clear_prior_finding") is False,
      "unknown cannot clear a prior degraded or unavailable finding")
check(state.get("stale_may_support_healthy") is False,
      "stale evidence cannot support a healthy claim")

# Rendering rules. The four phrasings that convert an absence of evidence into
# a positive claim are forbidden on the record, not merely discouraged in prose.
forbidden_renderings = state.get("forbidden_renderings") or []
for phrasing in ("assumed-healthy", "probably-available", "no-known-issues",
                 "healthy-by-default"):
    check(phrasing in forbidden_renderings,
          f"health state forbids rendering unknown as {phrasing}")

# Freshness and reason are required on every state, including unknown. A state
# with neither cannot be argued with.
check(state.get("freshness_required_for_all_states") is True,
      "every health state carries freshness, including unknown")
check(state.get("reason_required_for_all_states") is True,
      "every health state carries a reason, including unknown")

# The envelope version the evaluation used, so a later supersession cannot
# change what a past assessment meant.
check("envelope_version" in (state.get("required_fields") or []),
      "health state records the envelope version it was evaluated against")
check(state.get("supersession_rewrites_prior_evaluations") is False,
      "envelope supersession never rewrites prior evaluations")

# A fresh healthy reading overrides nothing. Health subtracts; it never adds.
cannot_override = set(state.get("cannot_override") or [])
for governed in ("manual-drain", "restricted-scope", "quarantine", "revocation",
                 "availability-intent"):
    check(governed in cannot_override,
          f"a healthy state cannot override {governed}")

# withheld, corrected. It was a second name for the Fabric's availability
# intent, which left the health layer with no way to say "we are deliberately
# not asserting a conclusion".
withheld = state.get("withheld_semantics") or {}
check(withheld.get("means") == "health-conclusion-not-asserted-or-published",
      "withheld means a health conclusion is intentionally not asserted or published")
check(withheld.get("implies_healthy") is False, "withheld does not mean healthy")
check(withheld.get("implies_degraded") is False, "withheld does not mean degraded")
check(withheld.get("implies_unavailable") is False, "withheld does not mean unavailable")
check(withheld.get("removes_eligibility") is False,
      "withheld does not itself remove Fabric eligibility")
check(withheld.get("equivalent_to_do_not_select") is False,
      "withheld is not a synonym for do-not-select")
check(withheld.get("may_set_availability_intent") is False,
      "health may never set the Fabric availability intent")
check(withheld.get("availability_intent_may_influence_publication") is True,
      "Fabric availability intent may influence whether health publishes")
freshness = (state.get("enums") or {}).get("freshness") or []
check(freshness == ["current", "aging", "stale", "unknown"],
      "health state reuses the four existing freshness states")

# Eligibility effects. This is the load-bearing pair: health may subtract on
# positive evidence and may never add, and unknown does neither.
check(state.get("may_remove_from_eligibility") is True,
      "an observed unavailable state may remove a candidate")
check(state.get("may_add_to_eligibility") is False,
      "health may never add a candidate")
check(state.get("may_reorder_candidates") is False,
      "health may never reorder candidates")
check(state.get("unknown_effect_on_eligibility") == "inert",
      "unknown health neither qualifies nor disqualifies a candidate")

# --- Heartbeat: a claim, like an advertisement ------------------------------
beat = schemas.get("capability-heartbeat", {})
for field in ("heartbeat_id", "subject_type", "subject_id", "observed_at",
              "provenance"):
    check(field in (beat.get("required_fields") or []), f"heartbeat requires {field}")
check(beat.get("record_class") == "claim", "a heartbeat is a claim")
check(beat.get("confers_trust") is False, "a heartbeat confers no trust")
check(beat.get("confers_eligibility") is False, "a heartbeat confers no eligibility")
check(beat.get("absent_heartbeat_means") == "unknown-never-healthy",
      "an absent heartbeat is unknown, never healthy")

# --- Degradation: a recorded transition -------------------------------------
deg = schemas.get("capability-degradation-event", {})
for field in ("event_id", "subject_type", "subject_id", "from_state", "to_state",
              "transition_basis", "observed_at", "derived_from_observation_ids",
              "provenance"):
    check(field in (deg.get("required_fields") or []), f"degradation event requires {field}")
# ENG-0006 Q-H11-1: the dimension and the condition met are required for every
# move into or out of a finding, and those moves are representable only with a
# hysteresis basis.
for basis, field in (("entry-hysteresis", "dimension"),
                     ("entry-hysteresis", "entry_condition"),
                     ("exit-hysteresis", "dimension"),
                     ("exit-hysteresis", "exit_condition")):
    check(field in (deg.get("conditionally_required_fields") or [])
          and field in deg["transition_bases"][basis]["requires"],
          f"a degradation event under {basis} requires {field}")
check(deg.get("describes") == "observed-history-only",
      "a degradation event describes observed history, never the future")
check(deg.get("hysteresis") == "declared-required",
      "degradation transitions require declared hysteresis")

# --- Recommendation: the only output, and it is never an action -------------
rec = schemas.get("capability-health-recommendation", {})
for field in ("recommendation_id", "subject_type", "subject_id",
              "recommendation", "reason", "derived_from_state_id",
              "created_at", "provenance"):
    check(field in (rec.get("required_fields") or []), f"recommendation requires {field}")
# A closed vocabulary of exactly four. Closed rather than merely enumerated:
# an open list is one pull request away from containing "restart".
kinds = (rec.get("enums") or {}).get("recommendation") or []
check(kinds == ["investigate", "review-envelope", "verify-observation-source",
                "consider-manual-drain"],
      "recommendation vocabulary is exactly the four approved kinds")
check(rec.get("vocabulary") == "closed", "the recommendation vocabulary is closed")
for value in ("quarantine", "revoke", "trust", "approve", "broaden-scope",
              "reroute", "restart", "stop", "kill", "repair", "remediate",
              "execute", "apply"):
    check(value not in kinds, f"recommendation may never propose {value}")

check(rec.get("is_action") is False, "a recommendation is not an action")
check(rec.get("advisory_only") is True, "a recommendation is advisory only")
check(rec.get("requires_human_action") is True,
      "a recommendation requires a human to act on it")
check(rec.get("auto_execution") == "forbidden",
      "a recommendation is never executed automatically")
for field in ("review_required", "advisory_only", "created_at"):
    check(field in (rec.get("required_fields") or []),
          f"recommendation requires {field}")

# Named as forbidden fields so a future runtime cannot quietly add an execution
# surface and still pass. Each is a different way the advisory boundary breaks.
for field in ("execution_target", "command", "script", "shell", "action_payload",
              "route_id", "trust_decision_id", "auto_apply", "auto_execute",
              "auto_drain", "auto_quarantine", "mutates_route",
              "mutates_trust_state"):
    check(field in (rec.get("forbidden_fields") or []),
          f"recommendation forbids the field {field}")

# --- Ontology ---------------------------------------------------------------
types = (load("platform-model/ontology/entity-types.yaml") or {}).get("entity_types") or {}
for name, (prefix, _digits) in EXPECTED_IDS.items():
    check(name in types, f"ontology defines the {name} entity type")
    check((types.get(name) or {}).get("id_prefix") == prefix,
          f"{name} uses the {prefix} prefix")

catalog = (load("platform-model/ontology/relationship-types.yaml") or {}).get("relationship_types") or {}
for name in ("OBSERVES_HEALTH_OF", "HEALTH_STATE_OF", "EVALUATED_AGAINST",
             "RECOMMENDS_ACTION"):
    check(name in catalog, f"ontology defines the {name} relationship")

# No lease or placement entity arrives to satisfy the old reservation. There is
# nothing to observe, because v0.9.5 defined neither.
for absent in ("lease-health", "placement-health", "workload-lease", "placement"):
    check(absent not in types, f"no entity with no referent is added ({absent})")

# Health must never be a source of trust. This is the same guard the Fabric
# carries, one layer up, and it is the reason this layer is safe to build.
HEALTH_TYPES = set(EXPECTED_IDS)
for name in ("TRUSTS", "VERIFIED_BY", "APPROVED_BY"):
    sources = set((catalog.get(name) or {}).get("allowed_sources") or [])
    check(not (sources & HEALTH_TYPES),
          f"{name} does not take a health record as its source")

# A trust record must never derive from a health record. The relationship
# catalog cannot express a per-pair rule in its lists, so the constraint is
# declared explicitly and asserted here.
derived = catalog.get("DERIVED_FROM") or {}
forbidden_pairs = derived.get("forbidden_source_target_pairs") or []
joined = " ".join(str(pair) for pair in forbidden_pairs)
check("trust-record" in joined and "capability-health" in joined,
      "DERIVED_FROM forbids a trust record deriving from a health record")

# Health observes the Fabric entities that exist.
observes = catalog.get("OBSERVES_HEALTH_OF") or {}
observed_targets = set(observes.get("allowed_targets") or [])
for target in ("capability-instance", "capability-host"):
    check(target in observed_targets, f"health may observe a {target}")
check("capability-route" not in observed_targets,
      "health does not observe a route, which is policy rather than a running thing")

# --- Trust domains are still fifteen ----------------------------------------
# Health introduces no trust subject. A health record is never trusted; it is
# evidence about something that already was.
for schema_name in ("trust-record", "trust-policy"):
    schema = load(f"platform-model/schemas/{schema_name}.schema.yaml") or {}
    domains = (schema.get("enums") or {}).get("domain") or []
    if domains:
        check(len(domains) == 15, f"{schema_name} still declares fifteen trust domains")

print(f"__FAILURES__={failures}")
sys.exit(1 if failures else 0)
PY
PY_STATUS=$?
set -e
if (( PY_STATUS != 0 )); then
  FAILURES=$((FAILURES + 1))
fi

# --- Reviewer clarifications: unknown health --------------------------------
# unknown is inert on eligibility but must never be invisible. An unknown that
# nobody sees is indistinguishable from a healthy one at the moment it matters.
UNKNOWN_DOC="docs/health/unknown-and-freshness.md"
assert_file "${UNKNOWN_DOC}"
for rule in '[Ii]nert on eligibility' \
            '[Nn]ever invisible|not invisible|always visible' \
            '[Cc]annot support a (positive|healthy) claim' \
            '[Cc]annot clear' \
            '[Mm]ust carry freshness' \
            '[Mm]ust carry a reason'; do
  assert_contains "${UNKNOWN_DOC}" "${rule}" "unknown document states: ${rule}"
done

# The four phrasings an unknown must never be rendered as. Each converts an
# absence of evidence into a positive claim, which is the one thing this layer
# exists to prevent.
for phrasing in 'assumed healthy' 'probably available' 'no known issues' \
                'healthy by default'; do
  assert_contains "${UNKNOWN_DOC}" "${phrasing}" \
    "unknown document forbids the phrasing: ${phrasing}"
done

# And the worked example a future runtime must be able to produce.
for field in 'eligible_by_fabric' 'health_state' 'health_effect' 'health_warning'; do
  assert_contains "${UNKNOWN_DOC}" "${field}" \
    "unknown document shows the ${field} example field"
done

# --- Freshness ---------------------------------------------------------------
for rule in '[Ss]tale evidence cannot support' \
            '[Ss]tale.*degraded|degraded.*stale' \
            '[Cc]ollection failure is not' \
            '[Mm]issing evidence is not' \
            '[Ii]ndependently per'; do
  assert_contains "${UNKNOWN_DOC}" "${rule}" "freshness rule stated: ${rule}"
done

# A fresh healthy reading overrides nothing. Health subtracts; it never adds.
for override in '[Mm]anual drain' '[Rr]estricted' '[Qq]uarantine' '[Rr]evocation' \
                'availability intent|availability_intent'; do
  assert_contains "${UNKNOWN_DOC}" "${override}" \
    "fresh healthy cannot override ${override}"
done

# --- Envelopes and the Experience separation ---------------------------------
for rule in '[Ee]xperience' '[Cc]annot (write|author)' '[Nn]o baseline' \
            '[Ff]requent violation' '[Ii]mmutable approval'; do
  assert_contains "${ENVELOPE_DOC}" "${rule}" "envelope document states: ${rule}"
done
assert_contains "${ENVELOPE_DOC}" 'insufficient-policy' \
  "a metric with no threshold produces insufficient-policy"
assert_contains "${ENVELOPE_DOC}" '[Pp]er metric|independently per' \
  "the null policy rule applies per metric"
assert_contains "${ENVELOPE_DOC}" '[Ss]upersed' "envelope supersession is defined"
assert_contains "${ENVELOPE_DOC}" '[Bb]oth remain auditable|remain auditable' \
  "two envelope versions may yield different results, both auditable"

# --- Manual drain ------------------------------------------------------------
for rule in '[Pp]revents new selections' \
            '[Dd]oes not alter trust' \
            '[Dd]oes not quarantine' \
            '[Dd]oes not revoke' \
            '[Rr]eversible only by an explicit [Ff]abric decision' \
            '[Cc]annot be executed by [Hh]ealth'; do
  assert_contains "${GOVERNANCE_DOC}" "${rule}" "manual drain: ${rule}"
done
assert_contains "${GOVERNANCE_DOC}" 'consider-manual-drain' \
  "health may recommend considering a manual drain"

# --- withheld versus availability intent -------------------------------------
# These were the same thing. If withheld means "the operator withdrew the
# node", it is a second name for availability_intent and the health layer has
# no state of its own for "we are deliberately not asserting a conclusion".
for rule in '[Nn]ot asserted|not published' \
            '[Dd]oes not mean healthy' \
            '[Dd]oes not mean degraded' \
            '[Dd]oes not mean unavailable' \
            '[Dd]oes not itself remove' \
            '[Nn]ot a synonym for do-not-select'; do
  assert_contains "${STATES_DOC}" "${rule}" "withheld: ${rule}"
done
assert_contains "${STATES_DOC}" '[Hh]ealth cannot set' \
  "health cannot set the Fabric availability intent"

# --- Selection visibility ----------------------------------------------------
SELECTION_DOC="docs/health/selection-visibility.md"
assert_file "${SELECTION_DOC}"
for exposure in '[Hh]ealth state' '[Ff]reshness' '[Ww]hether [Hh]ealth changed eligibility' \
                '[Ee]xplanation' '[Ee]nvelope version' '[Ww]arning'; do
  assert_contains "${SELECTION_DOC}" "${exposure}" \
    "future selection must expose ${exposure}"
done
assert_contains "${SELECTION_DOC}" '[Nn]ever silently disappear|must never silently' \
  "health may never silently disappear from a selection explanation"

# --- No aggregate score ------------------------------------------------------
# Named individually because each is a different spelling of the same mistake:
# a threshold nobody chose becoming the operational boundary.
for score in 'health_score' 'aggregate_score' 'composite_score' \
             'weighted_health' 'overall_numeric_health'; do
  assert_contains "${ADR}" "${score}" "ADR-0013 forbids the field ${score}"
done
assert_contains "${ADR}" '[Nn]o aggregate' "ADR-0013 forbids an aggregate health score"

# --- The fifteen stated principles -------------------------------------------
assert_contains "${ADR}" '^### Principles' "ADR-0013 states its principles under a heading"
for principle in '[Uu]nknown is inert on eligibility but always visible' \
                 '[Uu]nknown cannot support a positive claim' \
                 '[Hh]ealth state is inseparable from freshness' \
                 'only on fresh positive evidence' \
                 '[Hh]ealth cannot grant eligibility' \
                 '[Cc]ollection failure is not capability failure' \
                 '[Tt]hresholds are human-declared' \
                 '[Ee]xperience may inform an operator but cannot author policy' \
                 '[Hh]ealth has no aggregate score' \
                 '[Hh]ealth observations are not [Tt]rust evidence by default' \
                 '[Hh]ealth history is append-only' \
                 '[Ee]nvelope supersession never rewrites prior evaluations' \
                 '[Ww]ithheld is distinct from [Ff]abric availability intent' \
                 '[Mm]anual drain is [Ff]abric-local and operator-controlled'; do
  assert_contains "${ADR}" "${principle}" "ADR-0013 principle: ${principle}"
done

# --- Accepted consequences ---------------------------------------------------
for consequence in 'unmonitored capability may remain eligible' \
                   '[Mm]issing monitoring must remain conspicuous' \
                   '[Dd]eclared thresholds may initially be imperfect' \
                   '[Hh]uman approval remains a bottleneck' \
                   'without controlling admission'; do
  assert_contains "${ADR}" "${consequence}" "ADR-0013 accepts: ${consequence}"
done

# --- Roadmap -----------------------------------------------------------------
assert_contains "${ROADMAP}" 'v0\.9\.6 — Capability Health Monitor' "roadmap keeps the v0.9.6 heading"
assert_contains "${ROADMAP}" 'ADR-0013' "roadmap cites ADR-0013"
assert_contains "${ROADMAP}" '[Hh]ealth never grants trust' "roadmap keeps the governing principle"

# --- Summary -----------------------------------------------------------------
if (( FAILURES == 0 )); then
  printf '\nAll capability health assertions passed.\n'
else
  printf '\n%d capability health assertion(s) failed.\n' "${FAILURES}" >&2
  exit 1
fi
