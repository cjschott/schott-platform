"""The Health collector registry -- ENG-0006 Q-H13-3.

**The closed set of collectors whose observations Health admits.** ADR-0013
binds every observation's `collector_id` to a governed, closed registry. That
registry is Health's own, and it is this module: the Observation plane's
`tools.collectors` registry describes knowledge collectors the orchestrator
runs, Health may not import it, and registering a Health collector there would
mean a plugin that never runs and an orchestrator that would try to.

**Closed, compiled and reviewed.** The registry is a literal in this file,
exposed read-only. Nothing is read from a file, the environment, an argument
or a record, so nothing a submitter supplies can add to it. Adding a collector
is a reviewed change to this file and to ADR-0013, never a runtime act.

**Membership is not authentication.** A `collector_id` written in a payload is
a claim. Each declaration names the one code path that IS the collector; that
path writes the identifier itself from this registry, and a submitter's input
to it names no collector at all. Supplying a known identifier therefore buys a
submitter nothing: the path that would carry it does not read it.

**What a declaration bounds.** The subject types and dimensions the collector
may emit, so the collection path refuses an observation outside its
declaration before ingestion sees it, and the declared preimage of its
`source_fingerprint`.

Imports nothing but the standard library and performs no I/O.
"""

from __future__ import annotations

from dataclasses import dataclass
from types import MappingProxyType
from typing import Mapping

__all__ = ["COLLECTORS", "CollectorDeclaration", "registered_collectors"]


@dataclass(frozen=True)
class CollectorDeclaration:
    """One governed collector. Frozen: a declaration is not edited in place."""

    collector_id: str
    # The module that is the collector, and the only one that writes this id.
    collection_path: str
    # What it reads.
    source: str
    subject_types: tuple[str, ...]
    dimensions: tuple[str, ...]
    # The versioned name of its `source_fingerprint` preimage (ADR-0013).
    fingerprint_preimage: str


COLLECTORS: Mapping[str, CollectorDeclaration] = MappingProxyType({
    "capability-outcome": CollectorDeclaration(
        collector_id="capability-outcome",
        collection_path="tools.health.outcomes",
        source="capability-result",
        subject_types=("capability-instance",),
        dimensions=("success-count", "failure-count"),
        fingerprint_preimage="kyri-cres-fingerprint/v1",
    ),
})


def registered_collectors() -> frozenset[str]:
    """The closed collector set, as observation ingestion takes it."""
    return frozenset(COLLECTORS)
