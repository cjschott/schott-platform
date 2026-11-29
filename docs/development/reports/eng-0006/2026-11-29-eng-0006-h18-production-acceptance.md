# ENG-0006-H18 — Production Acceptance and Closure

**Status: ACCEPTED / CLOSED within the H18 scope (operator ruling, 2026-11-29).**
**Host / operator:** `schai` / `cschott`. **Branch:** `arch/eng-0006-health-runtime`.
**Not merged, not released.** This report records the operator's acceptance; it
changes no runtime code and deployed nothing.

The two earlier H18 reports stay as written and are the historical record:

- [`2026-11-20-eng-0006-h18-health-runtime-installation.md`](2026-11-20-eng-0006-h18-health-runtime-installation.md):
  the ceremony as designed, and the superseded installer `a1df520`.
- [`2026-11-21-eng-0006-h18-ancestry-correction.md`](2026-11-21-eng-0006-h18-ancestry-correction.md):
  the ancestry defect, the corrected installer `c79da5b`, and the in-place
  recovery that was then performed.

## 1. Production evidence

| Item | Value |
|---|---|
| Repository | `/opt/schott-platform` |
| HEAD at acceptance | `0d31a21d554a0ba7c2ed29dd5da91bdd29944a19`, working tree clean |
| Runtime pinned commit | `5131dfcff560295d5d2c83d411255c0310de9911` |
| Installer commit | `c79da5b24af842485cb02c285d894416c66435d5` |
| Installer SHA-256 | `27f00b8d85ab40e8529d057a80c1a92b68a2b038163b91dad8fe58adcdfecb7a` |
| Superseded installer | `a1df520`, preserved on the host with its original digest |
| Service identity | `kyri-health`, UID:GID `996:986` |

## 2. Installation acceptance

| Check | Result |
|---|---|
| Corrected installer `--verify` | READY |
| Corrected installer `--verify-installed` | VERIFIED |
| Pinned payload digests | 19 of 19 verified |
| Runtime objects present | 6 of 6 |
| The seven ancestry ownership failures | resolved |
| Reinstall, ownership change or payload change needed | none |

The recovery followed the correction report's §6: the corrected installer
verified the existing `a1df520` installation in place, because both pin the
same runtime commit and the same 19 digests.

## 3. Security boundary acceptance

| Property | Observed |
|---|---|
| `kyri-health` account | locked; shell `/usr/sbin/nologin`; no supplementary groups; no sudo authority |
| Approval root `/var/lib/kyri/health-approvals` | `root:root 0755` |
| Approval staging `.staging` | `root:root 0700` |
| Health store `/var/lib/kyri/health` | `kyri-health:kyri-health 0700` |
| Service identity writing the approval root | cannot |
| Operator reading the Health store without elevation | cannot |
| Installed ingestion module and the three helpers | not writable by the operator or the service identity without elevation |
| Final acceptance block | zero failures |

**Deviation from the runbook.** The approval write restriction was checked with
a non-mutating permission test instead of the runbook's `touch` probe. The
runbook now uses that form (§7).

## 4. Functional acceptance

Direct verification as `kyri-health` exited 0:

```
{"blocked": false, "findings": [], "frozen": [], "heads": [], "reason": null, "status": "clean"}
```

| Check | Result |
|---|---|
| Scheduled runs, 2026-11-24 through 2026-11-29 | six consecutive, all successful and clean |
| Manual `systemctl start kyri-health-verify.service`, 2026-11-29 16:15:16 CST | `Result=success`, `ExecMainCode=1` (CLD_EXITED), `ExecMainStatus=0`, `ActiveState=inactive`, `SubState=dead` |
| Timer | enabled and active; next run observed 2026-11-30 04:30 CST |
| `systemd-analyze security kyri-health-verify.service` | 2.3 OK — informational; no further hardening is authorized under H18 |

## 5. Limitations and scope of the acceptance

- **The store is empty.** It holds only the expected
  `sequences/request_identity.lock`. Verification of an empty store is **not**
  evidence of populated-store behaviour.
- **Not exercised in production:** approval publication, envelope ingestion,
  and replacement chains. They are tested on fixtures only (H7a, H7b).
- **Closed by this acceptance:** H18 L-k, the simulated UID/GID limitation,
  for the installed configuration. Real-host ownership is now observed with
  root and `996:986` as distinct owners.
- **Unchanged:** the operator's existing `sudo` authority is intentional.
  L-c (a finding is only a failed unit), L-d, L-e, L-f, L-g (no frozen-subject
  recovery), L-h, L-i and L-j stand as recorded in the H18 report §7.
- **Outside H18:** CHSTATE, automated collectors, any daemon, frozen-subject
  recovery and expanded alerting.

## 6. Ruling

H18 is **ACCEPTED and CLOSED** within the scope above: the production Health
store, approval root, service identity, helpers and verify timer exist on
`schai`, as reviewed, and the empty store verifies clean on a schedule.

ENG-0006 is **not** complete. H8–H17 remain (ledger, ENG-0006 section).

## 7. Documentation changed by this closure

| File | Change |
|---|---|
| this report | new |
| `provisioning/health/README.md` | status; the corrected installer and its review record; the per-commit install directory; non-mutating permission checks in the acceptance block |
| `docs/history/v1.0-engineering-ledger.md` | ENG-0006 row and an ENG-0006 progress section |
| `docs/platform-roadmap.md` | v0.9.6 status note |

The 2026-11-20 and 2026-11-21 H18 reports are unchanged.

**Known divergence, left in place.** The installer's own
`--bootstrap-instructions` output still names the flat path
`/root/kyri-health-install/install-health-runtime.sh`. Used with a new installer,
that path would overwrite the preserved `a1df520` copy. The runbook now uses
`/root/kyri-health-install/<commit>/`, as the correction report's §6 did and as
the operator ran it. The installer is not changed here, because any change to it
changes its reviewed digest; the next installer release should adopt the
per-commit path.

## REVIEW PACKAGE

```
Task:                   ENG-0006-H18 production acceptance and formal closure
Files Changed:          §7
Tests Executed:         tools/dev/run-validation.sh on schmain: quick 153/153, full 178/178
                        (2026-11-29), with this change in the working tree
Commands Run:           run-validation.sh --quick; run-validation.sh (full), with
                        shellcheck 0.9.0 (shellcheck-py 0.9.0.6, scratch venv) on PATH;
                        git diff --check; a relative-link check of the changed files
Known Risks:            populated-store behaviour unproven in production (§5)
Architecture Decisions: none
Questions for Reviewer: none
```
