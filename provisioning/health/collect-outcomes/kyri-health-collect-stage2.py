#!/usr/bin/python3 -IB
"""`kyri-health-collect-stage2`: stage 2 of the execution-outcome collector.

ENG-0006-H13. NOT INSTALLED. Committed for review and fixture testing only.
Intended as `/usr/libexec/kyri-health-collect-stage2`, `root:root 0555`,
started only by `kyri-health-collect-outcomes` as `kyri-health`, with its
standard input the pipe from stage 1.

No arguments. It runs `tools.health.outcomes.collect_command` over standard
input against the compiled Health store. Its library is the Health library,
which holds no Capability module, and a closure that reached one is refused.

Output: the report as one JSON line on stdout; one summary line to the
journal. Exit 0 when every line was accepted, replayed or not counted, 1 when
any was refused, 2 when the stage refused, 3 on an unverified commit.
"""

from __future__ import annotations

import json
import os
import pwd
import stat
import sys
import syslog
from typing import NoReturn

HELPER = "kyri-health-collect-stage2"

# Compiled in. Every other way of arriving at these values is something a
# caller can influence; an installer would pin this file's bytes.
LIBRARY_ROOT = "/usr/lib/kyri/health"
LIBRARY_OWNER = 0
# The library's ancestry is checked up to and including this directory.
ANCESTRY_ROOT = "/"
SERVICE_USER = "kyri-health"
STORE_ROOT = "/var/lib/kyri/health"                  # prod-path-reference
# What this stage must import, and what must never be in its closure.
REQUIRED_MODULES = ("tools", "tools.common", "tools.health",
                    "tools.health.outcomes", "tools.health.observations",
                    "tools.health.observation_index",
                    "tools.health.collector_registry", "tools.health.store",
                    "tools.health.operator")
FORBIDDEN_PREFIXES = ("tools.capability", "tools.health_collection",
                      "tools.fabric", "tools.trust", "tools.collectors",
                      "tools.observation")

# --- bootstrap: the Health helpers' own --------------------------------------


def _refuse(reason: str, stage: str = "helper") -> NoReturn:
    print(json.dumps({"status": "refused", "stage": stage, "reason": reason},
                     sort_keys=True))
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
    """`tools.health.outcomes` and `operator` from the library, or refuse."""
    if not _trusted_library():
        _refuse("library-untrusted")
    sys.dont_write_bytecode = True
    sys.path.insert(0, LIBRARY_ROOT)
    try:
        import tools.health.operator as operator
        import tools.health.outcomes as outcomes
    except ImportError:
        _refuse("library-unimportable")
    boundary = os.path.realpath(LIBRARY_ROOT) + os.sep
    for module in REQUIRED_MODULES:
        origin = getattr(sys.modules.get(module), "__file__", None) or ""
        if not os.path.realpath(origin).startswith(boundary):
            _refuse("library-outside-root")
    if any(name.startswith(FORBIDDEN_PREFIXES) for name in sys.modules):
        _refuse("closure-crosses-plane")
    return operator, outcomes

# --- end bootstrap -----------------------------------------------------------


def main(argv: list[str]) -> int:
    if len(argv) != 1:
        _refuse("usage", stage="arguments")
    os.chdir("/")
    operator, outcomes = _load()
    try:
        account = pwd.getpwnam(SERVICE_USER)
    except KeyError:
        _refuse("identity-absent")
    refusal = operator.identity_refusal(
        expected_uid=account.pw_uid, expected_gid=account.pw_gid,
        euid=os.geteuid(), egid=os.getegid(), groups=os.getgroups())
    if refusal is not None:
        _refuse(refusal)
    status, report = outcomes.collect_command(sys.stdin.buffer,
                                              store_root=STORE_ROOT)
    print(json.dumps(report, sort_keys=True))
    results = report.get("results", [])
    counts = {name: sum(1 for r in results if r["status"] == name)
              for name in ("accepted", "replayed", "not-counted", "refused",
                           "committed-unverified")}
    _log(" ".join(f"{name}={count}" for name, count in counts.items())
         + f" status={status} reason={report.get('reason')}", refused=status != 0)
    return status


if __name__ == "__main__":
    sys.exit(main(sys.argv))
