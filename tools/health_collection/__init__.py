"""Cross-plane collection readers for the Health plane (ENG-0006-H13).

A boundary package, separate from both planes on purpose. Health may not
import the Capability Runtime, and the Capability Runtime may not name Health,
so a reader of Capability records that feeds Health can live in neither.

**It reads; it never writes.** It may import `tools.capability.store`,
`tools.capability.records` and `tools.common`, and nothing from
`tools.health`, `tools.fabric`, `tools.trust` or `tools.collectors`. What it
emits is plain data on its standard output, for the Health-side stage to
validate and ingest under its own identity.
"""
