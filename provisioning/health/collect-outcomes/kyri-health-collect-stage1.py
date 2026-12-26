#!/usr/bin/python3 -IB
"""`kyri-health-collect-stage1`: stage 1 of the execution-outcome collector.

ENG-0006-H13. NOT INSTALLED. Committed for review and fixture testing only.
Intended as `/usr/libexec/kyri-health-collect-stage1`, `root:root 0555`,
started only by `kyri-health-collect-outcomes` as the Capability store's
owner, with its standard output the pipe to stage 2.

No arguments. It runs `tools.health_collection.capability_outcomes.main`
against the compiled store root, as the compiled owner. Its library is its
own root-owned tree, holding the Capability store reader and nothing from
Health: the two stages' import closures are separated by the filesystem, not
only by review.

Exit 0 when the store was read (per-record refusals are lines), 2 when the
stage refused.
"""

from __future__ import annotations

import json
import os
import pwd
import stat
import sys
import syslog
from typing import NoReturn

HELPER = "kyri-health-collect-stage1"

# Compiled in. Every other way of arriving at these values is something a
# caller can influence; an installer would pin this file's bytes.
LIBRARY_ROOT = "/usr/lib/kyri/health-collection"
LIBRARY_OWNER = 0
# The library's ancestry is checked up to and including this directory.
ANCESTRY_ROOT = "/"
CAPABILITY_USER = "cschott"
CAPABILITY_ROOT = "/data/kyri/capability-runtime"
# What this stage must import, and what must never be in its closure.
REQUIRED_MODULES = ("tools", "tools.common", "tools.capability",
                    "tools.capability.store", "tools.capability.records",
                    "tools.health_collection",
                    "tools.health_collection.capability_outcomes")
FORBIDDEN_PREFIXES = ("tools.health.", "tools.fabric", "tools.trust",
                      "tools.collectors", "tools.observation")

# --- bootstrap: the Health helpers' own, with this stage's library ----------


def _refuse(reason: str, stage: str = "helper") -> NoReturn:
    print(json.dumps({"status": "refused", "stage": stage, "reason": reason},
                     sort_keys=True), file=sys.stderr)
    _log(f"refused stage={stage} reason={reason}", refused=True)
    sys.exit(2)


def _log(message: str, *, refused: bool = False) -> None:
    syslog.openlog(HELPER, 0, syslog.LOG_USER)
    syslog.syslog(syslog.LOG_WARNING if refused else syslog.LOG_NOTICE, message)
    syslog.closelog()


def _trusted(path: str, *, directory: bool) -> bool:
    try:
        entry = os.lstat(path)
    except OSError:
        return False
    kind = stat.S_ISDIR if directory else stat.S_ISREG
    return kind(entry.st_mode) and entry.st_uid == LIBRARY_OWNER \
        and not entry.st_mode & (stat.S_IWGRP | stat.S_IWOTH)


def _trusted_library() -> bool:
    path = LIBRARY_ROOT
    while True:
        if not _trusted(path, directory=True):
            return False
        if path == ANCESTRY_ROOT or path == os.path.dirname(path):
            break
        path = os.path.dirname(path)
    for here, directories, files in os.walk(LIBRARY_ROOT, followlinks=False):
        for name in directories:
            if not _trusted(os.path.join(here, name), directory=True):
                return False
        for name in files:
            if not _trusted(os.path.join(here, name), directory=False):
                return False
    return True


def _load():
    """`capability_outcomes` from this stage's library, or refuse."""
    if not _trusted_library():
        _refuse("library-untrusted")
    sys.dont_write_bytecode = True
    sys.path.insert(0, LIBRARY_ROOT)
    try:
        import tools.health_collection.capability_outcomes as stage
    except ImportError:
        _refuse("library-unimportable")
    boundary = os.path.realpath(LIBRARY_ROOT) + os.sep
    for module in REQUIRED_MODULES:
        origin = getattr(sys.modules.get(module), "__file__", None) or ""
        if not os.path.realpath(origin).startswith(boundary):
            _refuse("library-outside-root")
    if any(name == "tools.health" or name.startswith(FORBIDDEN_PREFIXES)
           for name in sys.modules):
        _refuse("closure-crosses-plane")
    return stage

# --- end bootstrap -----------------------------------------------------------


def main(argv: list[str]) -> int:
    if len(argv) != 1:
        _refuse("usage", stage="arguments")
    os.chdir("/")
    stage = _load()
    try:
        account = pwd.getpwnam(CAPABILITY_USER)
    except KeyError:
        _refuse("identity-absent")
    if any(group != account.pw_gid for group in os.getgroups()):
        _refuse("identity-has-supplementary-groups")
    # The stage itself refuses unless this process IS the store's owner.
    status = stage.main(["--store-root", CAPABILITY_ROOT,
                         "--expected-uid", str(account.pw_uid),
                         "--expected-gid", str(account.pw_gid)])
    _log(f"status={status}", refused=status != 0)
    return status


if __name__ == "__main__":
    sys.exit(main(sys.argv))
