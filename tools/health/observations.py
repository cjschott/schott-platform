"""Observation ingestion -- ENG-0006-H8 (C3) and H9 (C4).

**One operation: admit one collected observation, or refuse.** There is no
approval: an observation is machine-generated evidence, and it carries no
verdict for anyone to approve. What it must carry is a governed origin.

  O1  parameters: a store, and the closed collector set as a frozenset of
      collector identifiers in the registry's own grammar
  O2  the payload is a mapping that names no `observation_id`: the store
      numbers the record, because a collector that numbers its own records
      controls the audit trail
  O3  full record validation of the would-be record, on a probe identity
  O4  `collector_id` is a member of the supplied closed set (H8 / C3)
  --  store-wide critical section entered
  O5  replay: an identical observation already stored returns that record,
      found through the rebuildable observation index (TD-1), with every
      candidate compared in full; a full scan when the index cannot serve
  O6  the record survives the store's serialisation, checked before allocation
  O7  identifier allocated -- from here a refusal leaves a permanent gap
  O8  written once
  O9  read back and re-verified; a failure is `committed-unverified`

Every refusal before O7 writes no record and consumes no identifier. The
lookup at O5 may bring the derived index up to date first; that is not a
record, and the index is never the authority on what is stored.

**The collector set is supplied, not imported.** ADR-0013 binds
`collector_id` to Health's closed collector registry
(`tools.health.collector_registry`, ruling on Q-H13-3). The set arrives as
data, exactly as the production path supplies it: the collector compiles in
its own registry declaration, and its suite holds that set to the registry.
This module only enforces membership.

**Not here:** any judgement of the measured value (Q-H3-3 is unresolved, so
the record model's existing rules apply unchanged), contradiction handling and
the independent-evidence rule (both derivation's, H10), any check that the
subject exists (that would read the Fabric), any collector, CLI or helper, and
any Trust, Fabric, Capability or collector-package import. Not yet installed:
nothing installed imports this module, and it joins the runtime at the next
installer release.
"""

from __future__ import annotations

import re
from dataclasses import dataclass
from typing import Any, Mapping

from . import errors as E
from .observation_index import IndexUnavailable, find_replay, note_written
from .records import IDENTITY_FIELD, parse
from .store import HealthStore, HealthStoreError

__all__ = ["COLLECTOR_ID_PATTERN", "OBSERVATION_REFUSALS", "ObservationResult",
           "ingest_observation"]

OBSERVATION = "capability-health-observation"
# Never allocated: the sequence starts at 1.
OBSERVATION_PROBE_ID = "CHOBS-000000"
# The registry's identifier grammar (`tools.collectors.models.COLLECTOR_ID`),
# restated because Health may not import it; the suite asserts they agree.
COLLECTOR_ID_PATTERN = re.compile(r"[a-z0-9]+(?:-[a-z0-9]+)*")
# Names the critical section in a contention report; never a lock name.
_OBSERVATION_SECTION = "observation"

OBSERVATION_REFUSALS = frozenset({
    "parameters-invalid",                # O1
    "observation-not-a-mapping",
    "observation-identifier-supplied",   # O2
    "observation-invalid",               # O3
    "collector-not-registered",          # O4
    "observation-roundtrip-unstable",    # O6
    "allocation-refused",                # O7
    "write-refused",                     # O8
    "committed-unverified",              # O9
})


@dataclass(frozen=True)
class ObservationResult:
    """The outcome of one observation ingestion. Identifiers and codes only.

    `status` is `accepted`, `replayed`, `refused` or `committed-unverified`.
    `observation_id` names the record for every status but `refused`.
    `record_code` is the record model's refusal code when O3 refused.
    """

    status: str
    stage: str | None = None
    reason: str | None = None
    observation_id: str | None = None
    record_code: str | None = None

    @property
    def accepted(self) -> bool:
        return self.status in ("accepted", "replayed")


def _observation_refused(stage: str, reason: str, *,
                         record_code: str | None = None,
                         observation_id: str | None = None) -> ObservationResult:
    assert reason in OBSERVATION_REFUSALS
    status = "committed-unverified" if reason == "committed-unverified" else "refused"
    return ObservationResult(status=status, stage=stage, reason=reason,
                             observation_id=observation_id,
                             record_code=record_code)


def _content_of(payload: Mapping[str, Any]) -> dict[str, Any]:
    """An observation without its store-assigned identity."""
    return {key: value for key, value in payload.items()
            if key != IDENTITY_FIELD[OBSERVATION]}


def _stored_observation(stem: str, payload: Any):
    """The parsed record if it is a well-formed observation named `stem`."""
    if not isinstance(payload, dict):
        return None
    try:
        record = parse(OBSERVATION, payload)
    except E.HealthRecordError:
        return None
    if getattr(record, IDENTITY_FIELD[OBSERVATION]) != stem:
        return None
    return record


def ingest_observation(store: HealthStore, payload: Any, *,
                       registered_collectors: Any) -> ObservationResult:
    """Admit one observation from a registered collector, or refuse.

    `registered_collectors` is the closed collector set, supplied and never
    inferred. Returns an `ObservationResult`. Never raises for a refused input.
    """
    # O1
    if not isinstance(store, HealthStore) or \
            not isinstance(registered_collectors, frozenset) or \
            not all(isinstance(name, str) and COLLECTOR_ID_PATTERN.fullmatch(name)
                    for name in registered_collectors):
        return _observation_refused("parameters", "parameters-invalid")

    # O2
    if not isinstance(payload, Mapping):
        return _observation_refused("O2", "observation-not-a-mapping")
    if IDENTITY_FIELD[OBSERVATION] in payload:
        return _observation_refused("O2", "observation-identifier-supplied")

    # O3: the record model's whole rule set, on an identity never allocated.
    try:
        probe = parse(OBSERVATION, {**payload,
                                    IDENTITY_FIELD[OBSERVATION]: OBSERVATION_PROBE_ID})
    except E.HealthRecordError as error:
        return _observation_refused("O3", "observation-invalid",
                                    record_code=error.code)

    # O4: membership, compared as a whole string. The record model has already
    # refused a free-text `source`, and requires a non-empty fingerprint.
    if probe.collector_id not in registered_collectors:
        return _observation_refused("O4", "collector-not-registered")

    content = _content_of(probe.to_dict())
    with store.request_critical_section(_OBSERVATION_SECTION):
        # O5: an identical observation is the same evidence; storing it twice
        # would count it twice. A stored file that does not parse is not
        # usable evidence, so it cannot be the original and is not compared.
        # The index names the candidates; the records decide. When it cannot
        # serve, every record is compared, as before it existed.
        try:
            replayed, index = find_replay(store, content)
        except IndexUnavailable:
            replayed, index = None, None
            for stem, stored_payload in store.scan_records(OBSERVATION):
                stored = _stored_observation(stem, stored_payload)
                if stored is not None and _content_of(stored.to_dict()) == content:
                    replayed = stem
                    break
        if replayed is not None:
            return ObservationResult(status="replayed", observation_id=replayed)

        # O6
        previewed = _stored_observation(OBSERVATION_PROBE_ID,
                                        store.preview_readback(probe))
        if previewed is None or previewed.to_dict() != probe.to_dict():
            return _observation_refused("O6", "observation-roundtrip-unstable")

        # O7
        try:
            observation_id = store.allocate_id(OBSERVATION)
        except HealthStoreError:
            return _observation_refused("O7", "allocation-refused")
        record = parse(OBSERVATION, {**content,
                                     IDENTITY_FIELD[OBSERVATION]: observation_id})

        # O8
        try:
            store.write_record(OBSERVATION, record)
        except HealthStoreError:
            return _observation_refused("O8", "write-refused")
        # Written, so indexed now, whatever O9 finds. If this is interrupted
        # the next lookup finds the file uncounted and indexes it.
        note_written(index, observation_id)

        # O9: the reader is the authority on success.
        try:
            stored_back = store.read_record(OBSERVATION, observation_id)
        except Exception:  # noqa: BLE001
            stored_back = None
        verified = _stored_observation(observation_id, stored_back)
        if verified is None or verified.to_dict() != record.to_dict():
            return _observation_refused("O9", "committed-unverified",
                                        observation_id=observation_id)
        return ObservationResult(status="accepted", observation_id=observation_id)
