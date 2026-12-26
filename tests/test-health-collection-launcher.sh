#!/usr/bin/env bash
set -Eeuo pipefail

# Validation for the ENG-0006-H13 production launcher, which is NOT INSTALLED:
# provisioning/health/collect-outcomes/.
#
# What a fixture can show, and what it cannot:
#
#   SHOWN   the launcher and unit text; the entrypoints' library, identity
#           and import-closure refusals; that stage 1 opens nothing for
#           writing and nothing in the Health store, and that stage 2 opens
#           nothing in the Capability store (Python audit hooks); partial
#           ingestion and its safe replay; and -- inside an unprivileged user
#           namespace, where available -- that each stage starts with every
#           capability set empty, no new privileges, only descriptors 0-2 and
#           only PATH and LC_ALL, and that the launcher fails without
#           CAP_SETPCAP in its bounding set.
#   NOT     distinct production UIDs and GIDs (an unprivileged namespace maps
#           one), clearing supplementary groups (the kernel denies setgroups
#           there), or the file permissions of the production stores. Those
#           are the production acceptance procedure's, and nothing here
#           claims them.
#
# FIXTURES ONLY. Every store and library is a temporary directory owned by this
# user, and the production Health root is only ever checked for absence.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

PRODUCTION_HEALTH_ROOT="/var/lib/kyri/health"   # prod-path-reference
if [[ -e "${PRODUCTION_HEALTH_ROOT}" ]]; then
  production_before="present"
else
  production_before="absent"
fi

python3 - "${ROOT}" <<'PY'
import atexit
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
from datetime import datetime, timezone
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


from tools.capability import records as CR  # noqa: E402
from tools.capability.store import CapabilityStore  # noqa: E402
from tools.health import records as H  # noqa: E402
from tools.health.store import HealthStore  # noqa: E402

BUNDLE = root / "provisioning/health/collect-outcomes"
LAUNCHER = BUNDLE / "kyri-health-collect-outcomes"
UNIT = BUNDLE / "kyri-health-collect-outcomes.service"
STAGE1 = BUNDLE / "kyri-health-collect-stage1.py"
STAGE2 = BUNDLE / "kyri-health-collect-stage2.py"
SCRATCH = Path(tempfile.mkdtemp(prefix="h13-launcher-"))
atexit.register(shutil.rmtree, SCRATCH, True)
UID, GID = os.geteuid(), os.getegid()
OBS = "capability-health-observation"
_n = [0]


def fresh(name):
    _n[0] += 1
    path = SCRATCH / f"{name}-{_n[0]:03d}"
    path.mkdir(mode=0o700)
    return path


def capability_store(count=6):
    """CRES and CINV in the released shapes, recorded_at as the writer's type."""
    store = CapabilityStore(fresh("capability"), expected_uid=UID, expected_gid=GID)
    for number in range(1, count + 1):
        invocation = {field: None for field in CR.INVOCATION_FIELDS}
        invocation.update({
            "invocation_record_id": f"CINV-{number:06d}", "invocation_id": f"inv-{number}",
            "request_id": f"req-{number}", "selection_id": "CSEL-000001",
            "instance_id": "CINST-000007", "capability_package_id": "CPKG-0001",
            "contract_id": "CCON-0001", "capability_id": "CAP-0001",
            "operation": "summarise", "actor": "operator",
            "payload_digest": "sha256:" + "1" * 64, "binding_digest": "sha256:" + "2" * 64,
            "effect_class": "read-only", "requested_at": "2026-12-21T09:00:00+00:00",
            "kind": CR.INVOCATION_KIND, "schema_version": CR.INVOCATION_SCHEMA_VERSION,
            "evidence": {"actor": "operator", "outcome": "prepared"}})
        store.write_atomic(store.path_for(CR.INVOCATION_KIND, invocation["invocation_record_id"]),
                           invocation)
        outcome = "completed" if number % 2 else "provider-error"
        result = {
            "capability_result_id": f"CRES-{number:06d}",
            "invocation_record_id": f"CINV-{number:06d}", "attempt_number": 1,
            "outcome_class": outcome, "reason": None if outcome == "completed" else outcome,
            "result_digest": "sha256:" + "3" * 64 if outcome == "completed" else None,
            "result_artifact_reference": None, "started_at": "2026-12-21T09:59:00Z",
            "ended_at": f"2026-12-21T10:00:{number:02d}Z",
            "recorded_at": datetime(2026, 12, 21, 10, 1, tzinfo=timezone.utc),
            "kind": CR.RESULT_KIND, "schema_version": CR.RESULT_SCHEMA_VERSION,
            "evidence": {"actor": "operator", "outcome": outcome}}
        store.write_atomic(store.path_for(CR.RESULT_KIND, result["capability_result_id"]),
                           result)
    return store


def observations(store_root):
    return sorted(p.name for p in (Path(store_root) / f"{OBS}s").glob("*.yaml"))


print("--- the launcher text ---")
launcher = LAUNCHER.read_text()
check(launcher.startswith("#!/usr/bin/env bash\nset -Eeuo pipefail\n"),
      "the launcher follows the repository shell standard")
check(os.access(LAUNCHER, os.X_OK), "the launcher is executable")
drop = re.search(r"readonly DROP=\(([^)]*)\)", launcher, re.S).group(1).split()
check(drop == ["--clear-groups", "--no-new-privs", "--inh-caps=-all",
               "--ambient-caps=-all", "--bounding-set=-all"],
      "each stage drops groups, new privileges and every capability set")
check(launcher.count('setpriv --reuid=') == 2 and launcher.count('"${DROP[@]}"') == 2
      and launcher.count("env -i PATH=") == 2,
      "both stages start through setpriv with the drop set and a cleared environment")
check(re.search(r'--reuid="\$\{CAPABILITY_USER\}" --regid="\$\{CAPABILITY_USER\}"', launcher)
      and re.search(r'--reuid="\$\{HEALTH_USER\}" --regid="\$\{HEALTH_USER\}"', launcher),
      "stage 1 runs as the Capability store owner and stage 2 as kyri-health")
check(re.search(r'"\$\{STAGE1\}" </dev/null \\\n\| env -i', launcher) is not None,
      "stage 1's stdin is /dev/null and its stdout is the pipe to stage 2")
for refusal in ("not-root", "identity-absent", "identity-is-root",
                "identities-not-distinct"):
    check(f'refuse "{refusal}"' in launcher, f"the launcher refuses: {refusal}")
body = launcher.split("\n}\n", 1)[1]   # everything after refuse()
check(not re.search(r'\$[1-9@*#]|\$\{[1-9@*#]', body.replace('"${DROP[@]}"', "")),
      "the launcher reads no argument")
check("readonly CAPABILITY_USER=cschott" in launcher
      and "readonly HEALTH_USER=kyri-health" in launcher,
      "the accounts are compiled in, by name, resolved by root")
print("--- the unit text ---")
unit = dict(line.split("=", 1) for line in UNIT.read_text().splitlines()
            if "=" in line and not line.startswith("#"))
check(unit["User"] == "root" and unit["ExecStart"] == "/usr/libexec/kyri-health-collect-outcomes"
      and unit["Type"] == "oneshot", "a one-shot root unit that starts only the launcher")
check(set(unit["CapabilityBoundingSet"].split()) == {"CAP_SETUID", "CAP_SETGID", "CAP_SETPCAP"}
      and unit["AmbientCapabilities"] == "" and unit["NoNewPrivileges"] == "yes",
      "root keeps exactly SETUID, SETGID and SETPCAP, with no ambient set")
check(unit["ReadOnlyPaths"] == "/data/kyri/capability-runtime"
      and unit["ReadWritePaths"] == "/var/lib/kyri/health"
      and unit["ProtectSystem"] == "strict" and unit["PrivateNetwork"] == "yes",
      "the Capability store is read-only, the Health store the only writable path, no network")
check(not list(BUNDLE.glob("*.timer")), "no timer is defined")
installer = (root / "provisioning/health/install-health-runtime.sh").read_text()
check("collect-outcomes" not in installer and "collect-stage" not in installer,
      "nothing in the bundle is installed")

print("--- the entrypoints: library, identity and closure ---")


def library(kind):
    """A fixture copy of one stage's library: only the modules it may hold."""
    base = fresh(f"library-{kind}")
    files = ["tools/__init__.py", *[f"tools/common/{p.name}"
                                    for p in (root / "tools/common").glob("*.py")]]
    if kind == "stage1":
        files += [f"tools/capability/{name}.py" for name in
                  ("__init__", "errors", "identifiers", "records", "store")]
        files += ["tools/health_collection/__init__.py",
                  "tools/health_collection/capability_outcomes.py"]
    else:
        files += [f"tools/health/{p.name}" for p in (root / "tools/health").glob("*.py")]
    for name in files:
        target = base / name
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(root / name, target)
    # As an installer lays a library out: writable by nobody but its owner.
    for path in [base, *base.rglob("*")]:
        path.chmod(0o755 if path.is_dir() else 0o444)
    return base


RUNNER = r"""
import json, os, runpy, sys
entry, constants, stdin_path = sys.argv[1], json.loads(sys.argv[2]), sys.argv[3]
module = runpy.run_path(entry, run_name="fixture")
main = module["main"]
for key, value in constants.items():
    main.__globals__[key] = value
if constants.get("_GROUPS") is not None:
    os.getgroups = lambda: constants["_GROUPS"]
if constants.get("_PRELOAD"):
    sys.modules[constants["_PRELOAD"]] = type(sys)(constants["_PRELOAD"])
if stdin_path != "-":
    sys.stdin = open(stdin_path)
raise SystemExit(main([entry]))
"""


def run_entry(entry, constants, stdin_bytes=None):
    stdin_path = "-"
    if stdin_bytes is not None:
        stdin_path = str(fresh("stdin") / "lines")
        Path(stdin_path).write_bytes(stdin_bytes)
    return subprocess.run([sys.executable, "-I", "-B", "-c", RUNNER, str(entry),
                           json.dumps(constants), stdin_path],
                          capture_output=True, cwd=SCRATCH)


ME = __import__("pwd").getpwuid(UID).pw_name
lib1, lib2 = library("stage1"), library("stage2")
capability = capability_store()
stage1_ok = {"LIBRARY_ROOT": str(lib1), "LIBRARY_OWNER": UID, "ANCESTRY_ROOT": str(lib1),
             "CAPABILITY_USER": ME, "CAPABILITY_ROOT": str(capability.root), "_GROUPS": []}
done = run_entry(STAGE1, stage1_ok)
facts = [json.loads(line) for line in done.stdout.decode().splitlines()]
check(done.returncode == 0 and len(facts) == 6 and all(f["kind"] == "outcome" for f in facts),
      "stage 1's entrypoint reads the store from its own library and writes one fact per CRES")
for label, change, reason in (
        ("a library not owned by the library owner", {"LIBRARY_OWNER": 0}, "library-untrusted"),
        ("supplementary groups", {"_GROUPS": [GID, 4]}, "identity-has-supplementary-groups"),
        ("an absent account", {"CAPABILITY_USER": "no-such-account-kyri"}, "identity-absent"),
        ("a Health module in its closure", {"_PRELOAD": "tools.health.records"},
         "closure-crosses-plane")):
    refused = run_entry(STAGE1, dict(stage1_ok, **change))
    check(refused.returncode == 2 and refused.stdout == b""
          and json.loads(refused.stderr.decode().splitlines()[0])["reason"] == reason,
          f"stage 1 refuses {label} ({reason}), writing nothing to the pipe")
health_root = fresh("health")
HealthStore(health_root)
stage2_ok = {"LIBRARY_ROOT": str(lib2), "LIBRARY_OWNER": UID, "ANCESTRY_ROOT": str(lib2),
             "SERVICE_USER": ME, "STORE_ROOT": str(health_root), "_GROUPS": []}
done = run_entry(STAGE2, stage2_ok, done.stdout)
report = json.loads(done.stdout.decode().splitlines()[-1])
check(done.returncode == 0 and [r["status"] for r in report["results"]] == ["accepted"] * 6
      and len(observations(health_root)) == 6,
      "stage 2's entrypoint ingests every fact from its own library")
for label, change, reason in (
        ("a library not owned by the library owner", {"LIBRARY_OWNER": 0}, "library-untrusted"),
        ("supplementary groups", {"_GROUPS": [GID, 4]}, "identity-has-supplementary-groups"),
        ("another identity", {"SERVICE_USER": "root"}, "identity-mismatch"),
        ("a Capability module in its closure", {"_PRELOAD": "tools.capability.store"},
         "closure-crosses-plane"),
        ("the collection package in its closure",
         {"_PRELOAD": "tools.health_collection.capability_outcomes"}, "closure-crosses-plane")):
    refused = run_entry(STAGE2, dict(stage2_ok, **change), b"")
    check(refused.returncode == 2 and json.loads(refused.stdout)["reason"] == reason,
          f"stage 2 refuses {label} ({reason})")
check(not list((lib2 / "tools").glob("capability*")) and not (lib2 / "tools/health_collection").exists()
      and not (lib1 / "tools/health").exists(),
      "the two libraries share no plane: the closures are separated by the filesystem")

closure = subprocess.run(
    [sys.executable, "-I", "-c",
     "import sys; sys.path.insert(0, sys.argv[1]);"
     "import tools.health.outcomes, tools.health.operator;"
     "print(' '.join(sorted(m for m in sys.modules if m.startswith('tools'))))",
     str(root)], capture_output=True, text=True, check=True).stdout.split()
check(closure == ["tools", "tools.common", "tools.common.canonical_json",
                  "tools.common.immutable_store", "tools.common.trusted_source",
                  "tools.health", "tools.health.collector_registry",
                  "tools.health.conditions", "tools.health.errors",
                  "tools.health.freshness", "tools.health.hysteresis",
                  "tools.health.ingest", "tools.health.observation_index",
                  "tools.health.observations", "tools.health.operator",
                  "tools.health.outcomes", "tools.health.records",
                  "tools.health.store"],
      f"stage 2's full transitive closure is the reviewed list: {closure}")

print("--- what each stage can touch (audit hooks) ---")
HOOKED = r"""
import io, json, os, sys
log = []
WRITE = os.O_WRONLY | os.O_RDWR | os.O_CREAT | os.O_APPEND | os.O_TRUNC
def named(target):
    # A descriptor is reported by the file it names.
    return os.readlink(f"/proc/self/fd/{target}") if isinstance(target, int) else str(target)
def hook(event, args):
    if event == "open":
        path, mode, flags = (list(args) + [None, None])[:3]
        writes = (isinstance(mode, str) and any(c in mode for c in "wax+")) or \
                 (isinstance(flags, int) and flags & WRITE)
        log.append(["open", str(path), bool(writes)])
    elif event in ("os.listdir", "os.scandir"):
        log.append(["list", str(args[0]), False])
    elif event in ("os.mkdir", "os.rename", "os.remove", "os.rmdir", "os.link",
                   "os.symlink", "os.chmod", "os.chown", "os.truncate", "os.utime"):
        log.append([event, named(args[0]), True])
sys.addaudithook(hook)
sys.path.insert(0, sys.argv[1])
which = sys.argv[2]
if which == "1":
    from tools.health_collection.capability_outcomes import main
    status = main(["--store-root", sys.argv[3], "--expected-uid", str(os.geteuid()),
                   "--expected-gid", str(os.getegid())], out=io.StringIO())
else:
    from tools.health.outcomes import collect_command
    status, _ = collect_command(open(sys.argv[4], "rb"), store_root=sys.argv[3])
sys.stderr.write(json.dumps({"status": status, "log": log}))
"""
capability = capability_store()
health_root = fresh("health")
HealthStore(health_root)
lines = SCRATCH / "facts.jsonl"
from tools.common import canonical_json  # noqa: E402
from tools.health_collection import capability_outcomes as S1  # noqa: E402
lines.write_bytes(b"".join(canonical_json.serialise(f) + b"\n" for f in
                           S1.read_outcomes(CapabilityStore.open_for_read(
                               capability.root, expected_uid=UID, expected_gid=GID))))
one = subprocess.run([sys.executable, "-c", HOOKED, str(root), "1", str(capability.root)],
                     capture_output=True)
traced1 = json.loads(one.stderr.decode().splitlines()[-1])
check(traced1["status"] == 0 and traced1["log"], "stage 1 ran under the audit hook")
check(not [e for e in traced1["log"] if e[2]],
      "stage 1 opened nothing for writing and changed no file or directory")
check(not [e for e in traced1["log"] if e[1].startswith(str(health_root))],
      "stage 1 touched nothing in the Health store")
two = subprocess.run([sys.executable, "-c", HOOKED, str(root), "2", str(health_root), str(lines)],
                     capture_output=True)
traced2 = json.loads(two.stderr.decode().splitlines()[-1])
check(traced2["status"] == 0 and len(observations(health_root)) == 6,
      "stage 2 ran under the audit hook and ingested")
check(not [e for e in traced2["log"] if e[1].startswith(str(capability.root))],
      "stage 2 opened and listed nothing in the Capability store")
outside = [e for e in traced2["log"] if e[2] and not e[1].startswith(str(health_root))]
check(not outside, "every write stage 2 made was inside the Health store"
      + (f" {outside[:3]}" if outside else ""))

print("--- partial ingestion, and its safe replay ---")
STAGE2_CMD = [sys.executable, "-c",
              "import json, sys; sys.path.insert(0, sys.argv[1]);"
              "from tools.health.outcomes import collect_command;"
              "status, report = collect_command(sys.stdin.buffer, store_root=sys.argv[2]);"
              "print(json.dumps(report)); raise SystemExit(status)"]
full = lines.read_bytes()
health_root = fresh("health")
HealthStore(health_root)
cut = full.index(b"\n", full.index(b"\n") + 1) + 1          # two whole lines
truncated = full[:cut] + full[cut:cut + 40]                 # and a line cut short
partial = subprocess.run(STAGE2_CMD + [str(root), str(health_root)], input=truncated,
                         capture_output=True)
statuses = [r["status"] for r in json.loads(partial.stdout)["results"]]
check(partial.returncode == 1 and statuses == ["accepted", "accepted", "refused"]
      and len(observations(health_root)) == 2,
      "a stream cut mid-line ingests the whole lines, refuses the fragment, and fails")
again = subprocess.run(STAGE2_CMD + [str(root), str(health_root)], input=full,
                       capture_output=True)
statuses = [r["status"] for r in json.loads(again.stdout)["results"]]
check(again.returncode == 0 and statuses == ["replayed"] * 2 + ["accepted"] * 4
      and len(observations(health_root)) == 6,
      "re-running replays what was ingested and adds the rest: six observations, once each")
health_root = fresh("health")
HealthStore(health_root)
KILLED = [sys.executable, "-c",
          "import os, sys; sys.path.insert(0, sys.argv[1]);"
          "from tools.health import observations as O, outcomes as OC;"
          "real = O.note_written; count = [0]\n"
          "def note(index, identifier):\n"
          "    count[0] += 1\n"
          "    if count[0] == 3: os._exit(9)\n"
          "    real(index, identifier)\n"
          "O.note_written = note\n"
          "OC.collect_command(sys.stdin.buffer, store_root=sys.argv[2])"]
killed = subprocess.run(KILLED + [str(root), str(health_root)], input=full, capture_output=True)
check(killed.returncode == 9 and len(observations(health_root)) == 3,
      "stage 2 killed after its third write leaves three observations, the last unindexed")
again = subprocess.run(STAGE2_CMD + [str(root), str(health_root)], input=full,
                       capture_output=True)
statuses = [r["status"] for r in json.loads(again.stdout)["results"]]
check(again.returncode == 0 and statuses == ["replayed"] * 3 + ["accepted"] * 3
      and observations(health_root) == [f"CHOBS-{n:06d}.yaml" for n in range(1, 7)],
      "re-running after the kill replays three and adds three: no duplicate, no gap")
empty = subprocess.run(STAGE2_CMD + [str(root), str(health_root)], input=b"",
                       capture_output=True)
check(empty.returncode == 0 and json.loads(empty.stdout)["results"] == []
      and len(observations(health_root)) == 6,
      "a stage 1 that failed before writing leaves stage 2 nothing to do")

print("--- privilege dropping in an unprivileged user namespace ---")
probe_ns = subprocess.run(["unshare", "-r", "true"], capture_output=True)
if probe_ns.returncode != 0 or shutil.which("setpriv") is None:
    print("SKIP: unprivileged user namespaces or setpriv are unavailable here; "
          "the drop is demonstrated only where they are")
else:
    PROBE = r"""#!/usr/bin/env python3
import json, os, stat, sys
status = dict(line.split(":", 1) for line in open("/proc/self/status").read().splitlines())
fds = []
for fd in range(0, 64):
    try:
        os.fstat(fd)
        fds.append(fd)
    except OSError:
        pass
kinds = {fd: ("pipe" if stat.S_ISFIFO(os.fstat(fd).st_mode) else
              "chr" if stat.S_ISCHR(os.fstat(fd).st_mode) else "other") for fd in (0, 1)}
report = {k: status[k].strip() for k in ("CapInh", "CapPrm", "CapEff", "CapBnd",
                                          "CapAmb", "NoNewPrivs")}
report.update(fds=fds, env=sorted(os.environ), stdin=kinds[0], stdout=kinds[1],
              stdin_ino=os.fstat(0).st_ino, stdout_ino=os.fstat(1).st_ino)
WHO = sys.argv[0].rsplit("-", 1)[-1]
with open(REPORT, "w") as out:
    json.dump(report, out)
if WHO == "stage1":
    print("line")
else:
    sys.stdin.read()
"""
    reports = fresh("reports")
    bin_dir = fresh("bin")
    for stage in ("stage1", "stage2"):
        path = bin_dir / f"probe-{stage}"
        path.write_text(PROBE.replace("REPORT", repr(str(reports / f"{stage}.json"))))
        path.chmod(0o755)
    fixture = launcher
    # The fixture's substitutions, and nothing else: both accounts are the
    # namespace's root (the only mapped identity), so the two root-identity
    # refusals are removed; supplementary groups cannot be cleared there, so
    # --clear-groups becomes --keep-groups; the stages are the probes.
    substitutions = [
        ("readonly CAPABILITY_USER=cschott", "readonly CAPABILITY_USER=root"),
        ("readonly HEALTH_USER=kyri-health", "readonly HEALTH_USER=root"),
        ('  [[ "${uid}" != 0 ]] || refuse "identity-is-root"\n', ""),
        ('[[ "$(id -u -- "${CAPABILITY_USER}")" != "$(id -u -- "${HEALTH_USER}")" ]] \\\n'
         '  || refuse "identities-not-distinct"\n', ""),
        ("--clear-groups", "--keep-groups"),
        ("readonly STAGE1=/usr/libexec/kyri-health-collect-stage1",
         f"readonly STAGE1={bin_dir}/probe-stage1"),
        ("readonly STAGE2=/usr/libexec/kyri-health-collect-stage2",
         f"readonly STAGE2={bin_dir}/probe-stage2"),
    ]
    for old, new in substitutions:
        check(fixture.count(old) == 1, f"fixture substitution applies once: {old.strip()[:50]}")
        fixture = fixture.replace(old, new)
    fixture_path = bin_dir / "launcher"
    fixture_path.write_text(fixture)
    fixture_path.chmod(0o755)
    UNIT_BOUNDING = "-all,+setuid,+setgid,+setpcap"
    ran = subprocess.run(["unshare", "-r", "setpriv", f"--bounding-set={UNIT_BOUNDING}",
                          "--", str(fixture_path)], capture_output=True, cwd="/")
    check(ran.returncode == 0, "the launcher runs under the unit's bounding set"
      + (f" ({ran.stderr[-200:]!r})" if ran.returncode else ""))
    for stage in ("stage1", "stage2"):
        r = json.loads((reports / f"{stage}.json").read_text())
        check(all(r[k] == "0000000000000000" for k in ("CapInh", "CapPrm", "CapEff",
                                                       "CapBnd", "CapAmb")),
              f"{stage}: inheritable, permitted, effective, bounding and ambient are empty")
        check(r["NoNewPrivs"] == "1", f"{stage}: no new privileges")
        check(r["fds"] == [0, 1, 2], f"{stage}: only descriptors 0, 1 and 2 ({r['fds']})")
        check(r["env"] == ["LC_ALL", "PATH"], f"{stage}: only PATH and LC_ALL ({r['env']})")
    s1 = json.loads((reports / "stage1.json").read_text())
    s2 = json.loads((reports / "stage2.json").read_text())
    check(s1["stdin"] == "chr" and s1["stdout"] == "pipe" and s2["stdin"] == "pipe"
          and s1["stdout_ino"] == s2["stdin_ino"],
          "stage 1 reads /dev/null and writes the one pipe that stage 2 reads")
    old_bounding = subprocess.run(["unshare", "-r", "setpriv",
                                   "--bounding-set=-all,+setuid,+setgid", "--",
                                   str(fixture_path)], capture_output=True, cwd="/")
    check(old_bounding.returncode != 0 and b"bounding set" in old_bounding.stderr,
          "under the earlier proposal's bounding set (no CAP_SETPCAP) the launcher "
          "cannot start a stage: the unit now keeps CAP_SETPCAP")
    as_user = subprocess.run([str(fixture_path)], capture_output=True, cwd="/")
    check(as_user.returncode == 2 and b"not-root" in as_user.stderr,
          "outside the namespace, as a non-root user, the launcher refuses")

print()
if failures:
    print(f"Collection launcher validation FAILED with {failures} error(s).", file=sys.stderr)
    raise SystemExit(1)
print("All collection launcher assertions passed.")
PY

if [[ -e "${PRODUCTION_HEALTH_ROOT}" ]]; then production_after="present"; else production_after="absent"; fi
if [[ "${production_before}" == "${production_after}" ]]; then
  echo "PASS: the production Health root is unchanged (${production_after})"
else
  echo "FAIL: the production Health root changed" >&2
  exit 1
fi
