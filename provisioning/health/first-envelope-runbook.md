# First production envelope — operator runbook (ENG-0006)

This is the procedure for publishing and ingesting the **first real envelope**
on `schai`. It uses the H18 runtime that was installed and accepted on
2026-11-29 (runtime `5131dfc`, installer `c79da5b`). Nothing here has been run.
The operator runs every command. No agent runs any of them.

**It proves** that approval publication, envelope ingestion and `verify` work
on the real host against a populated store. **It does not prove** anything
about health evaluation. No observation, collector or state derivation exists
in production, so after this runbook the subject has an envelope and nothing
evaluates against it.

General procedure, exit codes and refusal meanings are in
[README.md](README.md). This runbook adds the subject discovery, the envelope
contents and the acceptance checks for the first real use.

## 0. Preconditions

| Check | Command | Expected |
|---|---|---|
| No agent in this session | `ps -u "$(id -un)" -o pid,comm` | no agent process |
| Runtime still verified | `sudo bash "/root/kyri-health-install/c79da5b24af842485cb02c285d894416c66435d5/install-health-runtime.sh" --verify-installed` | `VERIFIED` |
| Store empty and clean | `sudo -u kyri-health /usr/libexec/kyri-health-verify; echo "exit $?"` | `{"blocked": false, "findings": [], "frozen": [], "heads": [], "reason": null, "status": "clean"}`, exit 0 |
| No earlier request with the chosen id | `sudo ls /var/lib/kyri/health-approvals` | the chosen `<REQUEST_ID>.json` is absent |

If any check fails, stop. Do not repair anything by hand.

## 1. Discover the subject (read-only)

The subject is a capability instance that has a real Capability result
(CRES). The engineering ledger records that `CINV-000003` produced `CRES-000002`
(`outcome_class: completed`) on 2026-09-22. **Treat that as a lead, not as the
answer.** Confirm every identifier below from the live stores.

All three commands are read-only. They run as `cschott` from the installed
runtime, as in the ENG-0005 ceremonies. The stores belong to `cschott`
(`1000:1000` in the ENG-0005 record). If either command refuses on ownership,
stop.

```bash
cd /usr/lib/kyri/python

# 1a. Every Capability result. Choose one CRES; note its invocation_record_id.
python3 -m tools.capability.cli inspect \
  --store-root /data/kyri/capability-runtime \
  --expected-uid "$(id -u)" --expected-gid "$(id -g)" \
  --kind capability-result

# 1b. The invocation it belongs to. Note instance_id.
python3 -m tools.capability.cli inspect \
  --store-root /data/kyri/capability-runtime \
  --expected-uid "$(id -u)" --expected-gid "$(id -g)" \
  --kind capability-invocation --identifier <CINV-from-1a>

# 1c. The instance in the Fabric.
python3 -m tools.fabric.cli inspect \
  --store-root /var/lib/kyri/fabric \
  --expected-uid "$(id -u)" --expected-gid "$(id -g)" \
  --kind capability-instance --identifier <CINST-from-1b>
```

| Record | What to confirm |
|---|---|
| CRES (1a) | `outcome_class` is a real outcome (for example `completed`), and `invocation_record_id` names the CINV you inspect in 1b |
| CINV (1b) | `instance_id` names a `CINST-` identifier |
| CINST (1c) | `status: reported` and exactly one record. The instance is the one you intend Health to watch |

**Decide before going on.** If the instance from 1b has since been replaced (a
later CINST serves the same capability), choose which one Health watches. An
envelope for a retired instance is valid but will never have anything to
evaluate. Record the decision, and why, in the acceptance report.

Write the result down. These are the only identifiers the envelope may use:

```
SUBJECT_ID=<CINST from 1b/1c, after the decision above>
EVIDENCE_CRES=<CRES from 1a>      # cited in provenance; not an envelope field
EVIDENCE_CINV=<CINV from 1b>      # cited in provenance; not an envelope field
```

## 2. Write the envelope

The envelope is JSON. **Every value marked `OPERATOR` is a policy decision.
It must come from you, not from this document or an agent.**

| Field | Value | Authoritative source |
|---|---|---|
| `envelope_version` | `1` | first envelope for the subject (CHENV `supersedes_form`) |
| `subject_type` | `"capability-instance"` | CHOBS/CHENV `subject_type`; a package is refused |
| `subject_id` | `SUBJECT_ID` | step 1 |
| `evaluation` | `"worst-dimension-wins"` | the only declared value (CHENV `evaluation`) |
| `dimensions` | one entry per dimension, below | ADR-0019; CHENV `dimensions` |
| `provenance` | a mapping, e.g. `{"class": "declared", "reviewed_in": "<where>", "evidence": ["<EVIDENCE_CRES>", "<EVIDENCE_CINV>"]}` | CHENV `provenance` (free mapping) |
| `description`, `notes`, `review_due_at` | optional | CHENV `optional_fields` |
| `envelope_id`, `approval`, `supersedes` | **absent** | allocated or derived at ingestion; `supersedes` is forbidden at version 1 |

Each dimension entry has exactly these seven members, and no others:

| Member | Rule |
|---|---|
| `dimension` | equals its key; one of the CHOBS dimensions |
| `unit` | the dimension's one unit (ADR-0019 table). For example, `failure-count` is `count` |
| `aggregation` | `{"kind": "instant"}`, or `{"kind": "windowed_count", "window_seconds": n, "min_samples": m}` for `success-count` and `failure-count` |
| `entry_condition`, `exit_condition` | `{"operator": gt\|ge\|lt\|le\|eq, "value": "<canonical decimal>"}`. Canonical means `0`, `5` or `0.5`, and never `5.0`, `05`, `+5` or `5e0` |
| `hysteresis` | `{"kind": "duration", "seconds": n, "max_gap_seconds": n, "min_samples": n}`, all four required |
| `freshness_policy_seconds` | an integer of at least 1, or `null` (null means the dimension is always `unknown`) |

**Choosing dimensions.** The first producer planned is the H13 CRES collector,
which emits `success-count` and `failure-count`. Its emission model is not yet
reviewed. Under ADR-0019, `windowed_count` compares the number of usable
observations in the window, not their values. An envelope written now may
therefore need a replacement once H13 is reviewed. That is supported: a
replacement is a new version, and nothing is rewritten. Declaring only
subject-reported dimensions (for example `heartbeat-freshness` alone) will
later derive `insufficient-policy`, not `healthy`.

Template, with every policy value left for you to fill in:

```json
{
  "envelope_version": 1,
  "subject_type": "capability-instance",
  "subject_id": "<SUBJECT_ID>",
  "evaluation": "worst-dimension-wins",
  "dimensions": {
    "failure-count": {
      "dimension": "failure-count",
      "unit": "count",
      "aggregation": {"kind": "windowed_count", "window_seconds": "<OPERATOR integer>", "min_samples": "<OPERATOR integer>"},
      "entry_condition": {"operator": "<OPERATOR>", "value": "<OPERATOR canonical decimal>"},
      "exit_condition": {"operator": "<OPERATOR>", "value": "<OPERATOR canonical decimal>"},
      "hysteresis": {"kind": "duration", "seconds": "<OPERATOR integer>", "max_gap_seconds": "<OPERATOR integer>", "min_samples": "<OPERATOR integer>"},
      "freshness_policy_seconds": "<OPERATOR integer>"
    }
  },
  "provenance": {"class": "declared", "reviewed_in": "<OPERATOR>", "evidence": ["<EVIDENCE_CRES>", "<EVIDENCE_CINV>"]}
}
```

In the real file, integers are JSON integers, not strings. The drafting tool
refuses non-integer JSON numbers; thresholds are strings.

## 3. Draft and review the candidate

```bash
cd /opt/schott-platform
REQUEST_ID=<OPERATOR, printable ASCII without "/", at most 200 characters>
python3 provisioning/health/draft-health-approval.py \
  --envelope envelope.json --request-id "${REQUEST_ID}" --operation initial \
  --actor <OPERATOR name> --approving-authority <OPERATOR name> \
  --approved-at <OPERATOR ISO-8601 instant with offset, e.g. 2026-12-01T09:00:00-06:00> \
  > candidate.json
```

- **Refusals here** are the record model's: a unit mismatch, a non-canonical
  threshold, a missing hysteresis member, an unknown field, or self-approval
  (`actor` or `approving_authority` equal to `subject_id`). Fix
  `envelope.json` and draft again.
- **The draft is not the review.** Read the exact bytes with root-owned tools
  and take the digest yourself:

```bash
python3 -I -m json.tool < candidate.json      # read every member
sha256sum candidate.json                      # this is <SHA256>
```

Stop if anything in the rendering differs from what you decided in step 2.

## 4. Publish the approval

```bash
sudo /usr/libexec/kyri-health-approve "${REQUEST_ID}" <SHA256> < candidate.json
```

The helper renders the statement on `/dev/tty` and asks you to type the first
12 hex digits of the digest.

| Exit | Meaning | Action |
|---|---|---|
| 0 | published (or already published, byte-identical) | continue |
| 1 | refused (for example, the digest does not match the bytes) | read the JSON reason; do not retry with different bytes under the same `REQUEST_ID` |
| 2 | the helper refused (for example, no terminal, or the library is untrusted) | stop |

Then check the result: `ls -l /var/lib/kyri/health-approvals/"${REQUEST_ID}.json"`
should show `root root`, mode `0444` and one link.

## 5. Ingest

```bash
sudo -u kyri-health /usr/libexec/kyri-health-ingest "${REQUEST_ID}"; echo "exit $?"
```

**Expected:** `{"approval_digest": "sha256:<SHA256>", "envelope_id": "CHENV-0001", "reason": null, "record_code": null, "stage": null, "status": "accepted"}`
with exit 0. `CHENV-0001` is expected because the store is empty and the
sequence starts at 1.

| Exit | Status | Meaning | Action |
|---|---|---|---|
| 0 | `accepted` | the record is written and verified | continue |
| 0 | `replayed` | this request was already ingested with these bytes | continue; nothing was written |
| 1 | `refused` | refused before allocation (V1–V13); nothing was written | record `stage` and `reason`; do not repair |
| 2 | `refused` | the helper or the store refused (identity, store trust) | stop |
| 3 | `committed-unverified` | the record exists but did not verify on readback; its subject is now frozen (no recovery, ruling O-5) | stop; operator ruling needed |

Reasons worth recognising: `approval-unavailable` (wrong name, owner, mode or
link count), `envelope-subject-exists` (the subject already has an envelope;
use a replacement), `request-identity-conflict` (the same `REQUEST_ID` was
ingested with different bytes).

Running the same command a second time must return `replayed` with the same
`envelope_id`, exit 0, and no new file. This is part of acceptance.

## 6. Populated-store verification

```bash
sudo -u kyri-health /usr/libexec/kyri-health-verify; echo "exit $?"
sudo systemctl start kyri-health-verify.service
systemctl show kyri-health-verify.service -p Result -p ExecMainStatus
journalctl -u kyri-health-verify -n 3 --no-pager
```

**Expected:**

- `status: clean`, `blocked: false`, `findings: []`, `frozen: []`, and
  `heads` containing exactly
  `{"subject": ["capability-instance", "<SUBJECT_ID>"], "head": "CHENV-0001"}`.
  Exit 0.
- The systemd run shows `Result=success` and `ExecMainStatus=0`.
- The next scheduled run (04:30 local) is clean with the same head.

Any finding is a stop:

| Finding | Meaning |
|---|---|
| `approval-statement-mismatch` | the retained statement differs from the record |
| `approval-statement-unavailable` | the statement is missing or no longer trusted |
| `record-unverified` | the record no longer matches its own digest |
| `store-structural` | partial writes or misnamed files |

None of these is repaired by hand.

## 7. Record for the acceptance report

- `SUBJECT_ID`, the CRES and CINV that justified it, and the decision from
  step 1;
- `REQUEST_ID`, `<SHA256>` and the `envelope_id`;
- the full JSON output of steps 5 and 6, with exit codes;
- `sudo ls -l /var/lib/kyri/health-approvals /var/lib/kyri/health/capability-health-envelopes`
  (as root, read-only);
- any deviation from this runbook.

## Rollback

There is none, and none is needed. An envelope is immutable: it is not
deleted, and a wrong one is corrected by a **replacement**. Use
`--operation replacement`, with `supersedes: "CHENV-0001"` and
`envelope_version: 2`, through the same steps. Removing the runtime
(`--uninstall`) keeps the store and the approvals.
