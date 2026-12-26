# Execution-outcome collection: production acceptance procedure

ENG-0006-H13. **For later operator execution. Nothing here has been run.**
The launcher, unit and entrypoints in this directory are not installed, and no
installer references them yet. This procedure is run once a reviewed,
consolidated Health installer has installed them on `schai`, and it is the
only place their production identity transitions are proven. The fixture
suite (`tests/test-health-collection-launcher.sh`) proves what an unprivileged
user namespace can, and claims nothing about distinct production UIDs, GIDs,
supplementary groups or store permissions.

Every command is run by the operator on `schai`, in order. A result that
differs from the stated expectation stops the procedure: record it and do not
continue.

## 0. What the installer must have laid out

| Path | Owner, mode | Holds |
|---|---|---|
| `/usr/libexec/kyri-health-collect-outcomes` | `root:root 0755` | the launcher |
| `/usr/libexec/kyri-health-collect-stage1` | `root:root 0555` | stage 1's entrypoint |
| `/usr/libexec/kyri-health-collect-stage2` | `root:root 0555` | stage 2's entrypoint |
| `/etc/systemd/system/kyri-health-collect-outcomes.service` | `root:root 0644` | the unit; **no timer** |
| `/usr/lib/kyri/health-collection/` | `root:root`, nothing group- or world-writable | `tools/__init__.py`, `tools/common/`, `tools/capability/{__init__,errors,identifiers,records,store}.py`, `tools/health_collection/` |
| `/usr/lib/kyri/health/` | as installed by H18, plus `observation_index.py`, `collector_registry.py`, `outcomes.py`, `observations.py`, `derivation.py` | the Health library: no Capability module |

## 1. Identities and stores

```bash
id cschott
id kyri-health
sudo stat -c '%U:%G %a %n' /data/kyri/capability-runtime \
  /data/kyri/capability-runtime/capability-results \
  /data/kyri/capability-runtime/capability-invocations \
  /var/lib/kyri/health /var/lib/kyri/health/capability-health-observations \
  /var/lib/kyri/health/sequences
```

Expected:

- The two UIDs differ. Neither is 0.
- `kyri-health` has no supplementary group (H18: `996:986`).
- The Capability store directories are `cschott:cschott 700`.
- The Health store and its directories are `kyri-health:kyri-health 700`.

## 2. Installed bytes

```bash
sha256sum /usr/libexec/kyri-health-collect-outcomes \
  /usr/libexec/kyri-health-collect-stage1 /usr/libexec/kyri-health-collect-stage2 \
  /etc/systemd/system/kyri-health-collect-outcomes.service
sudo find /usr/lib/kyri/health-collection /usr/lib/kyri/health -type f -name '*.py' \
  -exec sha256sum {} + | sort -k2
```

Expected: every digest equals the installer's pinned manifest at its pinned
commit.

## 3. Library separation

```bash
sudo find /usr/lib/kyri/health-collection -path '*tools/health/*'
sudo find /usr/lib/kyri/health -path '*tools/capability*' -o -path '*health_collection*'
sudo find /usr/lib/kyri/health-collection /usr/lib/kyri/health \
  \( -perm -g+w -o -perm -o+w -o ! -user root \) -print
```

Expected: all three print nothing.

## 4. The unit

```bash
systemd-analyze verify /etc/systemd/system/kyri-health-collect-outcomes.service
systemctl show kyri-health-collect-outcomes.service -p CapabilityBoundingSet \
  -p AmbientCapabilities -p NoNewPrivileges -p ReadOnlyPaths -p ReadWritePaths \
  -p PrivateNetwork -p User
systemctl list-timers --all | grep -c kyri-health-collect || true
```

Expected:

- `verify` reports nothing.
- `CapabilityBoundingSet=cap_setgid cap_setuid cap_setpcap`, with no ambient
  set.
- `NoNewPrivileges=yes`.
- `ReadOnlyPaths=/data/kyri/capability-runtime` and
  `ReadWritePaths=/var/lib/kyri/health`.
- `PrivateNetwork=yes` and `User=root`.
- The timer count is `0`.

## 5. The privilege transition, without running a stage

The launcher's exact drop set, under the unit's own sandbox properties, for each
identity. `systemd-run` reproduces the unit's bounding set and no-new-privileges
setting.

```bash
DROP='--clear-groups --no-new-privs --inh-caps=-all --ambient-caps=-all --bounding-set=-all'
for account in cschott kyri-health; do
  sudo systemd-run --quiet --wait --pipe --collect \
    -p CapabilityBoundingSet="CAP_SETUID CAP_SETGID CAP_SETPCAP" \
    -p NoNewPrivileges=yes -p PrivateNetwork=yes -p ProtectSystem=strict \
    -p ReadOnlyPaths=/data/kyri/capability-runtime \
    -p ReadWritePaths=/var/lib/kyri/health \
    /usr/bin/env -i PATH=/usr/bin:/bin LC_ALL=C \
    /usr/bin/setpriv --reuid="${account}" --regid="${account}" ${DROP} -- \
    /usr/bin/sh -c 'grep -E "^(Uid|Gid|Groups|CapInh|CapPrm|CapEff|CapBnd|CapAmb|NoNewPrivs):" /proc/self/status; ls /proc/self/fd; env'
done
```

Expected, for each account:

- `Uid` and `Gid` are that account's, in all four positions.
- `Groups:` is empty.
- Every `Cap*` line is `0000000000000000`.
- `NoNewPrivs: 1`.
- The descriptors are `0 1 2`, plus the one `ls` itself opens.
- The environment is `PATH` and `LC_ALL`, plus what `sh` adds (`PWD`,
  `SHLVL`, `_`).

## 6. Stage 1 cannot write Health records

As `cschott`, under the same drop:

```bash
sudo systemd-run --quiet --wait --pipe --collect \
  -p CapabilityBoundingSet="CAP_SETUID CAP_SETGID CAP_SETPCAP" -p NoNewPrivileges=yes \
  -p ProtectSystem=strict -p ReadWritePaths=/var/lib/kyri/health \
  /usr/bin/setpriv --reuid=cschott --regid=cschott --clear-groups --no-new-privs \
  --inh-caps=-all --ambient-caps=-all --bounding-set=-all -- /usr/bin/sh -c '
    ls /var/lib/kyri/health; echo "list=$?"
    : > /var/lib/kyri/health/capability-health-observations/CHOBS-999999.yaml; echo "create=$?"
    : >> /var/lib/kyri/health/sequences/request_identity.lock; echo "lock=$?"'
```

Expected: every command reports `Permission denied`, and `list`, `create` and
`lock` are each non-zero. Afterwards
`sudo ls /var/lib/kyri/health/capability-health-observations/CHOBS-999999.yaml`
reports that the file does not exist.

## 7. Stage 2 cannot read Capability data

As `kyri-health`, under the same drop:

```bash
sudo systemd-run --quiet --wait --pipe --collect \
  -p CapabilityBoundingSet="CAP_SETUID CAP_SETGID CAP_SETPCAP" -p NoNewPrivileges=yes \
  -p ProtectSystem=strict -p ReadOnlyPaths=/data/kyri/capability-runtime \
  /usr/bin/setpriv --reuid=kyri-health --regid=kyri-health --clear-groups --no-new-privs \
  --inh-caps=-all --ambient-caps=-all --bounding-set=-all -- /usr/bin/sh -c '
    ls /data/kyri/capability-runtime/capability-results; echo "results=$?"
    cat /data/kyri/capability-runtime/capability-results/CRES-000001.yaml; echo "read=$?"
    ls /data/kyri/capability-runtime/capability-invocations; echo "invocations=$?"'
```

Expected: every command reports `Permission denied`, and each status is
non-zero.

## 8. The first collection

```bash
sudo find /data/kyri/capability-runtime/capability-results -name 'CRES-*.yaml' | wc -l
sudo find /var/lib/kyri/health/capability-health-observations -name 'CHOBS-*.yaml' | wc -l
sudo systemctl start kyri-health-collect-outcomes.service; echo "exit=$?"
journalctl -u kyri-health-collect-outcomes.service -o cat --since -10min
sudo find /var/lib/kyri/health/capability-health-observations -name 'CHOBS-*.yaml' | wc -l
```

Expected:

- The journal shows one stage 2 summary line:
  `accepted=A replayed=0 not-counted=N refused=R committed-unverified=0`.
- `A + N + R` equals the number of CRES.
- The observation count rose by exactly `A`.
- `exit=0` when `R` is 0. If `R` is not 0, the unit is failed and each refusal
  is in stage 2's JSON report in the journal. Record every refusal code before
  continuing.

## 9. Re-collection replays

```bash
sudo systemctl start kyri-health-collect-outcomes.service; echo "exit=$?"
journalctl -u kyri-health-collect-outcomes.service -o cat --since -2min | tail -1
sudo find /var/lib/kyri/health/capability-health-observations -name 'CHOBS-*.yaml' | wc -l
```

Expected:

- `accepted=0 replayed=A`, with `not-counted` and `refused` unchanged.
- The observation count is unchanged.

## 10. The observation index agrees with the records

```bash
sudo -u kyri-health /usr/bin/python3 -IB -c '
import sys; sys.path.insert(0, "/usr/lib/kyri/health")
from tools.health.store import HealthStore
from tools.health import observation_index as X
store = HealthStore("/var/lib/kyri/health", initialize=False)
with store.request_critical_section("acceptance"):
    print("audit", X.audit(store))'
```

Expected: `audit True`. This reads; it writes nothing.

## Partial ingestion, if a run fails

Each qualifying result becomes one independent observation, written whole and
read back. So a failed run leaves complete observations and nothing else:

- **Stage 1 fails part-way.** Stage 2 ingests every complete line it received
  and refuses a line cut short (`line-malformed`). `pipefail` fails the unit.
- **Stage 2 fails part-way.** Stage 2 is the one killed, or its store refuses.
  The observations already written stand. An observation written but not yet
  indexed is indexed by the next lookup.

Either way, re-run step 8. Everything already ingested replays; the rest is
ingested once. The fixture suite demonstrates both cases. Nothing is deleted
or edited to recover.

## Rollback

```bash
sudo systemctl disable --now kyri-health-collect-outcomes.service 2>/dev/null || true
```

Then remove the installed files through the consolidated installer's
uninstall. Observations already written are evidence and are kept.

## Record

Record, for the acceptance report:

- the output of steps 1 to 10, verbatim;
- the installer commit and its manifest digest;
- the date, the host and the operator.
