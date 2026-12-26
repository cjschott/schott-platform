"""A rebuildable index of stored observations -- ENG-0006 TD-1.

Observation ingestion's replay lookup (H9 O5) compared the incoming content
with every stored observation, parsing each one: linear in the store, about
0.7 ms per record, 70 s at 100,000. This index makes the lookup read a handful
of small files instead. **It decides nothing.**

**The records stay authoritative.** The index only narrows which records are
compared. Every candidate it names is read, parsed and compared in full,
exactly as the scan compared it, and the first match in identifier order is
the answer, exactly as the scan's was. A key is a NECESSARY condition of
equality -- two equal contents always share one -- so a stale or colliding key
can cost a comparison and never a match.

**Derived, and rebuildable from the records alone.** Nothing in it is a fact
that is not recomputable from the observation files and the record model. It
lives in the store's own control directory, `sequences/observation-index/`,
beside the allocation state, so the store layout, the installer and the
record directories are unchanged.

  manifest        canonical JSON: format, model, count. Replaced
                  atomically, and written last: it is the commit point of a
                  rebuild, and its absence means "no index".
  content-XX      one line per indexed observation, `NNNNNN KEY CHECK`
  reference-XX    one line per (collector, provenance field, string value)
  irregular       files that are not keyable observations, by hex name

`XX` is the key's first two hex digits; `CHECK` is a digest of the rest of the
line, so a damaged line is detected rather than read.

**Consistency is checked, and an inconsistency is repaired by rebuilding.**
Every use, inside the store's critical section, compares the number of record
files with the manifest's count. A difference (an interrupted write, a record
written outside ingestion) is reconciled by indexing exactly the missing
files; a file the index names that is gone, a damaged or duplicated line, a
format or model change, or a candidate whose content no longer carries its
indexed key causes a complete rebuild. A rebuild that cannot complete falls
back to the full scan, so a broken index costs time and never a duplicate.

**Ordering makes an interrupted write safe.** A new observation's reference
lines are appended first, its content line second (that line is the entry's
commit point) and the manifest last, each synced. A crash before the content
line leaves the file uncounted, and the next use indexes it; a crash after it
leaves the manifest behind, and the next use corrects the count.

**What it does not defend against.** A line's check detects accidental
damage. A writer holding the store's own authority can write a well-formed
line under the wrong key, as it can write any record; that is the store's
threat model, not a new one, and `audit` recomputes the whole index from the
records to find it.

**What a key is.** The first 16 hex digits of a SHA-256 over a deterministic
encoding that maps every pair of values Python considers equal to the same
bytes (so `True` and `1`, or `1.0` and `1`, share an encoding, and key order
in a mapping never matters). A content holding a value outside that encoding
is `unkeyed`: it is always a candidate, so the comparison still decides.

Every operation here must run inside `HealthStore.request_critical_section`.
"""

from __future__ import annotations

import errno
import hashlib
import json
import os
import re
import stat
from pathlib import Path
from typing import Any, Iterator, Mapping

from . import errors as E
from . import records
from .records import IDENTITY_FIELD, parse
from .store import HealthStore, HealthStoreError

__all__ = ["INDEX_FORMAT", "IndexUnavailable", "ObservationIndex", "audit",
           "content_of", "find_by_reference", "find_replay", "note_written"]

OBSERVATION = "capability-health-observation"
INDEX_FORMAT = "kyri-health-observation-index/v1"
KEY_DIGITS = 16
_NAME = re.compile(r"CHOBS-([0-9]{6})\.yaml")
_LINE = re.compile(r"([0-9]{6}) ([0-9a-f]{16}) ([0-9a-f]{8})")
_IRREGULAR = re.compile(r"([0-9a-f]+) (foreign|unparsed|unkeyed) ([0-9a-f]{8})")
# A foreign name cannot hold an observation named after it, and an unparsed
# file is not usable evidence (H9 AD-5): neither can ever be a match. An
# unkeyed observation can, so it is compared on every lookup.
_ALWAYS_COMPARED = ("unkeyed",)
_FILE_MODE = 0o600
_DIR_MODE = 0o700


class IndexInconsistent(Exception):
    """The index disagrees with the records. Repaired by a rebuild."""


class IndexUnavailable(Exception):
    """The index cannot be trusted or rebuilt now. The caller scans instead."""


class _Unkeyable(Exception):
    pass


# --- keys --------------------------------------------------------------------

def _encode(value: Any, out: list[str]) -> None:
    if value is None:
        out.append("n;")
    elif isinstance(value, bool) or isinstance(value, int):
        out.append(f"i{int(value)};")
    elif isinstance(value, float):
        out.append(f"i{int(value)};" if value.is_integer() else f"f{value!r};")
    elif isinstance(value, str):
        out.append(f"s{len(value)}:{value}")
    elif isinstance(value, (list, tuple)):
        out.append("[")
        for item in value:
            _encode(item, out)
        out.append("]")
    elif isinstance(value, Mapping):
        items = []
        for key, item in value.items():
            encoded_key: list[str] = []
            encoded_item: list[str] = []
            _encode(key, encoded_key)
            _encode(item, encoded_item)
            items.append(("".join(encoded_key), "".join(encoded_item)))
        out.append("{")
        for key, item in sorted(items):
            out.append(key)
            out.append(item)
        out.append("}")
    else:
        raise _Unkeyable


def _key(value: Any) -> str:
    out: list[str] = []
    _encode(value, out)
    return hashlib.sha256("".join(out).encode("utf-8", "surrogatepass")
                          ).hexdigest()[:KEY_DIGITS]


def _check(text: str) -> str:
    return hashlib.sha256(text.encode("utf-8")).hexdigest()[:8]


def content_of(record: Any) -> dict[str, Any]:
    """An observation without its store-assigned identity: what replay compares."""
    return {k: v for k, v in record.to_dict().items()
            if k != IDENTITY_FIELD[OBSERVATION]}


def _content_key(content: Mapping[str, Any]) -> str | None:
    try:
        return _key(["content", content])
    except _Unkeyable:
        return None


def _reference_key(collector_id: str, field: str, value: str) -> str:
    return _key(["reference", collector_id, field, value])


def _reference_keys(record: Any) -> list[str]:
    provenance = record.to_dict().get("provenance") or {}
    return sorted({_reference_key(record.collector_id, field, value)
                   for field, value in provenance.items()
                   if isinstance(field, str) and isinstance(value, str)})


# What the keys are a function of: the record model, because parsing produces
# the content, and this module, because it computes the keys. A change to
# either file's bytes invalidates every persisted key, so no lookup can run
# against keys some other code computed.
_MODEL_SOURCES = (records.__file__, __file__)


def _model() -> str:
    digest = hashlib.sha256()
    for source in _MODEL_SOURCES:
        digest.update(hashlib.sha256(Path(source).read_bytes()).digest())
    return "sha256:" + digest.hexdigest()


# --- files -------------------------------------------------------------------

def _open(path: Path, flags: int) -> int:
    """A regular file this user owns and nobody else may write, or refuse.

    Checked through the descriptor, as the store's lock is. A link or another
    owner in the index's place is not an inconsistency to repair: it is
    someone else's file, and the operation refuses.
    """
    try:
        handle = os.open(path, flags | os.O_NOFOLLOW | os.O_CLOEXEC, _FILE_MODE)
    except OSError as error:
        if error.errno == errno.ENOENT:  # absent, which the caller handles
            raise
        raise HealthStoreError("an observation index file could not be opened "
                               "as a regular file") from error
    entry = os.fstat(handle)
    if not stat.S_ISREG(entry.st_mode) or entry.st_uid != os.geteuid() or \
            entry.st_mode & (stat.S_IWGRP | stat.S_IWOTH):
        os.close(handle)
        raise HealthStoreError("an observation index file is not a private "
                               "regular file owned by the store's user")
    return handle


def _read(path: Path) -> str | None:
    try:
        handle = _open(path, os.O_RDONLY)
    except FileNotFoundError:
        return None
    try:
        chunks = []
        while chunk := os.read(handle, 1 << 20):
            chunks.append(chunk)
    finally:
        os.close(handle)
    try:
        return b"".join(chunks).decode("utf-8")
    except UnicodeDecodeError as error:
        raise IndexInconsistent from error


def _append(path: Path, lines: list[str]) -> None:
    handle = _open(path, os.O_WRONLY | os.O_APPEND | os.O_CREAT)
    try:
        os.write(handle, "".join(lines).encode("utf-8"))
        os.fsync(handle)
    finally:
        os.close(handle)


def _replace(path: Path, text: str) -> None:
    temporary = path.with_name(f".{path.name}.tmp")
    handle = _open(temporary, os.O_WRONLY | os.O_CREAT | os.O_TRUNC)
    try:
        os.write(handle, text.encode("utf-8"))
        os.fsync(handle)
    finally:
        os.close(handle)
    os.replace(temporary, path)


def _sync_directory(directory: Path) -> None:
    handle = os.open(directory, os.O_RDONLY | os.O_DIRECTORY | os.O_CLOEXEC)
    try:
        os.fsync(handle)
    finally:
        os.close(handle)


def _irregular_name(encoded: str) -> str:
    try:
        return bytes.fromhex(encoded).decode("utf-8", "surrogateescape")
    except ValueError as error:
        raise IndexInconsistent from error


def _lines(text: str, pattern: re.Pattern[str]) -> Iterator[re.Match[str]]:
    """Every line, each matched in full and its check verified, or refuse."""
    if text and not text.endswith("\n"):
        raise IndexInconsistent  # an append interrupted mid-line
    for line in text.splitlines():
        match = pattern.fullmatch(line)
        if match is None or _check(line[:-9]) != match.group(3):
            raise IndexInconsistent
        yield match


# --- the index ---------------------------------------------------------------

class ObservationIndex:
    """The index of one store, checked against its records on every use."""

    def __init__(self, store: HealthStore) -> None:
        if not isinstance(store, HealthStore):
            raise E.refuse(E.FIELD_TYPE_INVALID, kind="observation-index",
                           field="store")
        self._store = store
        sequences = store._vetted_directory(store.root / "sequences", "sequences")
        self._root = sequences / "observation-index"
        self._records = store._directory(OBSERVATION)
        self._manifest: dict[str, Any] | None = None

    # -- paths --

    def _shard(self, family: str, key: str) -> Path:
        return self._root / f"{family}-{key[:2]}"

    def _shards(self, family: str) -> list[Path]:
        return [self._root / f"{family}-{n:02x}" for n in range(256)]

    def _names(self) -> list[str]:
        """The record directory's `*.yaml` names, as `scan_records` sees them."""
        return [name for name in os.listdir(self._records)
                if name.endswith(".yaml") and not name.startswith(".")]

    def _ensure_root(self) -> None:
        if self._root.is_symlink():
            raise HealthStoreError("the observation index is a symbolic link")
        if not self._root.exists():
            self._root.mkdir(mode=_DIR_MODE)
        if not self._root.is_dir():
            raise HealthStoreError("the observation index is not a directory")

    # -- the manifest --

    def _read_manifest(self) -> dict[str, Any] | None:
        if self._root.is_symlink():
            raise HealthStoreError("the observation index is a symbolic link")
        if not self._root.is_dir():
            return None
        text = _read(self._root / "manifest")
        if text is None:
            return None
        try:
            manifest = json.loads(text)
        except ValueError as error:
            raise IndexInconsistent from error
        if not isinstance(manifest, dict) or \
                set(manifest) != {"format", "model", "count"} or \
                type(manifest["count"]) is not int:
            raise IndexInconsistent
        if manifest["format"] != INDEX_FORMAT or manifest["model"] != _model():
            raise IndexInconsistent
        return manifest

    def _write_manifest(self, count: int) -> None:
        self._manifest = {"format": INDEX_FORMAT, "model": _model(),
                          "count": count}
        _replace(self._root / "manifest",
                 json.dumps(self._manifest, sort_keys=True, separators=(",", ":")))
        _sync_directory(self._root)

    # -- entries --

    def _load(self, stem: str) -> Any:
        """The parsed observation named `stem`, read through the store as the
        replay scan reads it, or None when it is not usable evidence. An
        operating-system failure makes the index unavailable rather than
        recording a transient failure as a permanent fact."""
        try:
            payload = self._store.read_record(OBSERVATION, stem)
        except HealthStoreError:
            return None  # absent, or a link in the record's place
        except OSError as error:
            raise IndexUnavailable from error
        except Exception:  # noqa: BLE001 -- unreadable text is not evidence
            return None
        if not isinstance(payload, dict):
            return None
        try:
            record = parse(OBSERVATION, payload)
        except E.HealthRecordError:
            return None
        return record if record.observation_id == stem else None

    def _entry(self, name: str) -> tuple[str, Any]:
        """(class, parsed record or None) for one record file."""
        if _NAME.fullmatch(name) is None:
            return "foreign", None
        record = self._load(name[:-5])
        if record is None:
            return "unparsed", None
        if _content_key(content_of(record)) is None:
            return "unkeyed", record
        return "keyed", record

    def _lines_for(self, name: str, kind: str, record: Any
                   ) -> tuple[dict[Path, list[str]], dict[Path, list[str]]]:
        """(reference lines, then content or irregular lines) by file."""
        references: dict[Path, list[str]] = {}
        entries: dict[Path, list[str]] = {}
        if kind == "keyed":
            number = name[6:12]
            for key in _reference_keys(record):
                body = f"{number} {key}"
                references.setdefault(self._shard("reference", key), []).append(
                    f"{body} {_check(body)}\n")
            key = _content_key(content_of(record))
            body = f"{number} {key}"
            entries[self._shard("content", key)] = [f"{body} {_check(body)}\n"]
        else:
            if kind == "unkeyed":
                number = name[6:12]
                for key in _reference_keys(record):
                    body = f"{number} {key}"
                    references.setdefault(self._shard("reference", key), []
                                          ).append(f"{body} {_check(body)}\n")
            body = f"{name.encode('utf-8', 'surrogateescape').hex()} {kind}"
            entries[self._root / "irregular"] = [f"{body} {_check(body)}\n"]
        return references, entries

    def _index(self, names: list[str]) -> None:
        """Append entries for `names`, references before content."""
        references: dict[Path, list[str]] = {}
        entries: dict[Path, list[str]] = {}
        for name in sorted(names):
            kind, record = self._entry(name)
            more_references, more_entries = self._lines_for(name, kind, record)
            for target, source in ((references, more_references),
                                   (entries, more_entries)):
                for path, lines in source.items():
                    target.setdefault(path, []).extend(lines)
        for batch in (references, entries):
            for path, lines in sorted(batch.items()):
                _append(path, lines)

    def _indexed(self) -> set[str]:
        """Every name the index covers, verified line by line."""
        covered: list[str] = []
        for path in self._shards("content"):
            text = _read(path)
            if text:
                covered.extend(f"CHOBS-{m.group(1)}.yaml"
                               for m in _lines(text, _LINE))
        text = _read(self._root / "irregular")
        covered.extend(_irregular_name(m.group(1))
                       for m in _lines(text or "", _IRREGULAR))
        if len(set(covered)) != len(covered):
            raise IndexInconsistent  # one file indexed twice
        return set(covered)

    # -- the three operations that bring it up to date --

    def rebuild(self) -> None:
        """Index every record from scratch. The manifest goes first and comes
        back last, so an interrupted rebuild is no index at all."""
        self._ensure_root()
        manifest = self._root / "manifest"
        if manifest.exists() or manifest.is_symlink():
            os.unlink(manifest)
            _sync_directory(self._root)
        for path in (*self._shards("content"), *self._shards("reference"),
                     self._root / "irregular"):
            if path.exists() or path.is_symlink():
                handle = _open(path, os.O_WRONLY | os.O_TRUNC)
                os.close(handle)
        names = self._names()
        self._index(names)
        self._write_manifest(len(names))

    def ready(self) -> "ObservationIndex":
        """Check the index against the records, repairing what it can."""
        try:
            manifest = self._read_manifest()
        except IndexInconsistent:
            manifest = None
        if manifest is None:
            self.rebuild()
            return self
        names = self._names()
        if len(names) == manifest["count"]:
            self._manifest = manifest
            return self
        try:
            covered = self._indexed()
        except IndexInconsistent:
            self.rebuild()
            return self
        present = set(names)
        if covered - present:
            # A file the index names has gone from an append-only store.
            self.rebuild()
            return self
        self._index(sorted(present - covered))
        self._write_manifest(len(present))
        return self

    def add(self, observation_id: str) -> None:
        """Index one observation written since this index was made ready,
        inside the same critical section."""
        name = f"{observation_id}.yaml"
        if self._manifest is None or not _NAME.fullmatch(name):
            raise IndexInconsistent
        self._index([name])
        self._write_manifest(self._manifest["count"] + 1)

    def expected(self) -> dict[str, set[str]]:
        """The lines a complete, correct index holds, by file name, computed
        from the records alone. Writes nothing."""
        expected: dict[str, set[str]] = {}
        for name in self._names():
            kind, record = self._entry(name)
            for batch in self._lines_for(name, kind, record):
                for path, lines in batch.items():
                    expected.setdefault(path.name, set()).update(lines)
        return expected

    def persisted(self) -> dict[str, set[str]]:
        """The lines the index holds, by file name."""
        found: dict[str, set[str]] = {}
        for path in (*self._shards("content"), *self._shards("reference"),
                     self._root / "irregular"):
            text = _read(path)
            if text:
                found[path.name] = set(text.splitlines(keepends=True))
        return found

    # -- lookups --

    def _numbers(self, path: Path, key: str) -> list[str]:
        text = _read(path)
        return [f"CHOBS-{m.group(1)}" for m in _lines(text or "", _LINE)
                if m.group(2) == key]

    def _always_compared(self) -> list[str]:
        text = _read(self._root / "irregular")
        found = []
        for match in _lines(text or "", _IRREGULAR):
            if match.group(2) in _ALWAYS_COMPARED:
                found.append(_irregular_name(match.group(1))[:-5])
        return found

    def find(self, content: Mapping[str, Any]) -> str | None:
        """The first stored observation, in identifier order, whose content
        equals `content`, or None. Raises `IndexInconsistent` if a candidate
        does not carry the key it is indexed under."""
        key = _content_key(content)
        if key is None:
            # A probe with no key could equal any record: compare them all,
            # in identifier order, as the scan did.
            keyed: list[str] = []
            candidates = [name[:-5] for name in self._names() if _NAME.fullmatch(name)]
        else:
            keyed = self._numbers(self._shard("content", key), key)
            candidates = keyed + self._always_compared()
        for stem in sorted(set(candidates)):
            record = self._load(stem)
            if record is None:
                if stem in keyed:
                    raise IndexInconsistent
                continue
            stored = content_of(record)
            if stored == content:
                return stem
            if stem in keyed and _content_key(stored) != key:
                raise IndexInconsistent
        return None

    def find_reference(self, collector_id: str, field: str, value: str) -> list:
        """Every stored observation from `collector_id` whose provenance
        `field` is `value`, in identifier order, verified in full."""
        key = _reference_key(collector_id, field, value)
        indexed = self._numbers(self._shard("reference", key), key)
        found = []
        for stem in sorted(set(indexed) | set(self._always_compared())):
            record = self._load(stem)
            if record is None:
                if stem in indexed:
                    raise IndexInconsistent
                continue
            if record.collector_id == collector_id and \
                    record.to_dict()["provenance"].get(field) == value:
                found.append(record)
            elif stem in indexed and key not in _reference_keys(record):
                raise IndexInconsistent
        return found


# --- what ingestion and collection call --------------------------------------

def audit(store: HealthStore) -> bool:
    """Whether the persisted index is exactly what the records imply, with a
    current manifest. Read-only. Run inside the store's critical section."""
    index = ObservationIndex(store)
    try:
        manifest = index._read_manifest()
    except IndexInconsistent:
        return False
    return (manifest is not None and manifest["count"] == len(index._names())
            and index.persisted() == index.expected())


def _with_index(store: HealthStore, operation: Any) -> tuple[Any, ObservationIndex]:
    """`operation(index)` on a ready index, rebuilt once on an inconsistency,
    with the index. Raises `IndexUnavailable` when even a rebuilt index will
    not serve, so the caller scans."""
    index = ObservationIndex(store)
    try:
        return operation(index.ready()), index
    except IndexInconsistent:
        pass
    index.rebuild()
    try:
        return operation(index), index
    except IndexInconsistent as error:
        raise IndexUnavailable from error


def find_replay(store: HealthStore, content: Mapping[str, Any]
                ) -> tuple[str | None, ObservationIndex]:
    """H9 O5 through the index: the replayed observation or None, and the
    ready index for `note_written`. Raises `IndexUnavailable` when the caller
    must scan instead."""
    return _with_index(store, lambda index: index.find(content))


def find_by_reference(store: HealthStore, collector_id: str, field: str,
                      value: str) -> list:
    """Stored observations by provenance reference, verified, in identifier
    order. Raises `IndexUnavailable` when the caller must scan instead."""
    return _with_index(store, lambda index: index.find_reference(
        collector_id, field, value))[0]


def note_written(index: ObservationIndex | None, observation_id: str) -> None:
    """Index an observation just committed. A failure here costs nothing but
    time: the next use finds the file uncounted and indexes it."""
    if index is None:
        return
    try:
        index.add(observation_id)
    except (IndexInconsistent, IndexUnavailable, OSError, HealthStoreError):
        pass
