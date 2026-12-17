# Old shared job cleanup, Dec 16, 2026

## Authorization and scope

After the production scan confirmation and storage investigation, Randall said:
"yea we need to dump old jobs. proceed". This authorizes preparing and executing
a one-off old shared-job cleanup. A precise cutoff and production deletion set
are being measured before mutation. No recurring deletion schedule, source
coverage reduction, billing change, UI change, or matcher change is included.

Current work is limited to `scripts/qa/job-pool-retention-preflight.sql`,
`scripts/test-job-pool-retention.sh`, `scripts/qa/job-pool-cleanup.sql`,
`scripts/qa/backup-old-shared-jobs.mjs`, release-check integration in `package.json`,
and internal evidence/state documentation. All work remains on `main`.

## Plan

- [x] Review the prior investigation, preserved references, and current scan path.
- [x] Test actual preflight SQL in PGlite against realistic PostgreSQL fixtures.
  Native PostgreSQL execution remains a separate CI check.
- [x] Inspect actual deployed foreign keys, known snapshot/non-FK columns,
  legacy-ID overlap, extensions, and delete-trigger inventory read-only.
- [x] Measure 30/60/90-day deletion candidates and stored description payloads.
- [ ] Capture candidate identities, current scan pool, private rows, and reference
  preservation checks. Prepare a bounded, race-safe execution and recovery plan.
- [ ] Obtain any required per-action browser confirmation for the exact permanent
  deletion after its scope is concrete.
- [ ] Execute approved cleanup and verify references and candidate pool preserved.
- [ ] Measure actual size/free-space consequences before choosing compaction.
- [ ] Verify production and record Git/CI/deployment evidence for repository work.

## Preservation contract

Exclude every private job. Preserve all direct foreign-key references, all scan
result statuses (including dismissed/Skip history), saved jobs, pursuits of every
status, contacts, feedback, usage/provider events, extraction claims, historical
scan diagnostic IDs, and known JSON snapshot ID forms. An unrecognized deployed
reference must prevent execution until its treatment is reviewed.

Also preserve the shared latest 10,000 rows in exact production order:
`scraped_at DESC, id ASC`. This prefix contains the shared portion of every
user's combined shared/private 10,000-row candidate pool. Keeping this prefix
and every private row preserves current scan inputs for all users, including
rows filtered as gone only after the cap. Reference preservation alone would
not establish that scan inputs were unchanged.

Age means last ingestion, not confirmed closure. Feed caps, incomplete pages,
and failed fetches can leave valid postings unrefreshed. This is a deliberate
retention choice, not a claim that every old posting is closed.

## Current status and blockers

The SELECT-only preflight is production-verified. The actual deletion artifact
and its independent fixture/safety review are in progress. No production
deletion has been attempted.

The native Chrome interface follows the foreground window. Automatic approval
review rejected a full accessibility read while LinkedIn was in front because
it would expose unrelated private content. Direct browser tab control is
unavailable. Randall foregrounded Supabase, but Chrome switched back before a
query could run; a request to leave the SQL Editor foregrounded briefly is
was completed by holding Supabase in front long enough for the read-only checks.
Do not work around that rejection by reading browser session files,
credentials, or unrelated pages.

Before claiming storage reclaimed, distinguish deleted live data, reusable
allocated space, and space returned to the database filesystem. Exact
heap/TOAST bloat was not measured in the original investigation. No blanket
`VACUUM FULL` is approved; it can block reads/writes and needs separate measured
justification and an agreed interruption if required.


## Production preflight evidence

All eight expected foreign keys are deployed. There are zero custom jobs DELETE
triggers. The seven legacy job-search text-ID tables have zero references to
shared global job UUIDs; they will still be protected conservatively during
execution. Installed extensions are pg_stat_statements, pgcrypto, plpgsql,
supabase_vault, and uuid-ossp. No bloat-measurement extension was installed.

The frozen review time is Dec 16, 2026, 8:18 AM MT. The 30-day cutoff is
Nov 16, 2026, 8:18 AM MT. Machine-precision timestamps are retained in the ignored
`local-artifacts/job-pool-cleanup/scope.json`.

| Days since ingestion | Old shared rows | History-protected | Pool-only protection | Deletion candidates | Stored description bytes |
| --- | ---: | ---: | ---: | ---: | ---: |
| 30 | 45,642 | 4,779 | 0 | 40,863 | 115,519,603 |
| 60 | 33,347 | 4,620 | 0 | 28,727 | 79,499,365 |
| 90 | 20,740 | 4,201 | 0 | 16,539 | 44,264,549 |

Sorted candidate-ID fingerprints: 30 days `a5398a89fc1306460b094fb59502f79b`,
60 days `85350dd766352985bf3c437b207296fd`, 90 days
`d9f91835b96fa90a1c374faa8e9276eb`.

Shared latest-10,000 fingerprint: `2a774baa6a7a18f758bf77236021f7e7`.
Private rows: 20; sorted-ID fingerprint `9ad362fa65d2807977a0add223131696`.
At the later preservation check, total jobs were 63,160, database allocation
436,726,931 bytes, jobs allocation 387,506,176 bytes. One fresh job arrived
between investigation and this check; current-state drift must be checked again
inside the deletion transaction.

Description sizes use `pg_column_size` directly on the stored column and reflect
its compression. They are not a promise of physical space reclaimed, and exclude
other fields, indexes, and page/TOAST overhead.

## Recovery export status

The recovery export selects only shared jobs older than the frozen cutoff,
including protected old rows. It is a local JSONL export, not normal product
undelete functionality. It does not remove data from Supabase.

Initial 1,000-row batches stopped at 4,000 rows after an HTTP 500. The first
100-row retry failed at the preliminary count with HTTP 500. A diagnostic retry
of the same count shapes succeeded (45,642 rows); no original database error body
was captured, so a specific server error code is not established. The current
export uses 100-row pages and bounded 5xx retries for counts and data. An incomplete
export must never be treated as a backup. Independent JSONL/count/order/SHA
verification is required before deletion.


## Verified recovery export

The small-page export completed successfully. A separate streaming verifier read
and parsed every JSONL row, checked owner is null, checked the fixed age cutoff,
required strictly increasing unique IDs, verified description presence, and
recomputed byte count, SHA-256, and sorted-ID fingerprint. REST exact old-shared
counts before/after export were both 45,642. Verification passed.

- Directory: `local-artifacts/job-pool-cleanup/backup-1797434729499/`.
- File: `old-shared-jobs.jsonl`, private local permissions, excluded from Git.
- Rows: 45,642; bytes: 299,163,994.
- SHA-256: `d1dcfedbafa50f63331608d7847bf451759394657d1c63e572296bce79e4b46f`.
- Sorted old-shared ID fingerprint: `19a23e58f952f4e6c5180cbc4332c821`.
- Backup began Dec 16, 2026, 8:25 AM MT and finished at 8:29 AM MT.
- Manifest and independent `verification.json` are in that same directory.

Do not remove the verified backup or mistake either earlier incomplete directory
for it. The export is a recovery artifact, not an application undo feature.
The execution template also requires the old-shared ID set and canonical full-row
checksum to match the archive, and rejects candidate rows updated after backup
start. Its three archive constants remain null in the repository template; only a verified execution copy may fill
them. No schema function, migration, or recurring cron is installed by cleanup.


## Actual execution artifact validation

Independent review found that `updated_at` alone does not establish archive
content equality: existing posting-refinement claims can change state without
advancing that field. The execution artifact therefore pins UTC and compares
`md5(string_agg(md5(to_jsonb(job)::text), ',' order by id))` for the entire archived
old-shared set while holding its transaction locks. Local PGlite canonicalized
all 45,642 exported JSON documents with PostgreSQL JSONB serialization; the
full-row-set hash is `d29a37a716069d7bf3a7482be7e2aa0d`. A representation or
content mismatch aborts safely instead of deleting.

The actual artifact passed PGlite fixture execution on 10,021 disposable jobs,
including unknown/changed foreign keys, a custom DELETE trigger, a new non-FK
reference column, new user references, each legacy history table, pool drift,
archive identity drift, updates after backup, and full-row content changes that
leave `updated_at` unchanged. Every rejection preserved full fixture jobs/history
and per-user pool hashes after rollback. Successful execution removed exactly
three approved fixture jobs and retained private jobs, current pools, and history.

The production transaction uses a 2-second lock acquisition timeout and a
30-second statement budget. Ordinary reads continue; ingestion and user-history
writes can pause during the transaction. On failure, deletion rolls back.
Native PostgreSQL CI is the next required check before action-time approval.
No production deletion has occurred. Physical space reclaim remains unmeasured.


## Native CI and owner approval

Native PostgreSQL and the complete release check passed on `17540a6` in
GitHub Actions run `49834949276`. The actual 10,021-row preflight/execution
regression passed; all 37 fixture suites, typecheck, lint (11 warnings, zero
errors), and build passed. Dependency audit remains zero vulnerabilities.
The preceding run on `fa2db6f` failed because `rg` was absent in CI's runner;
the expected-error assertion now uses portable `grep -Fq`. No SQL behavior
changed for that test portability correction.

Randall explicitly replied **approved** to the exact 40,863-row deletion,
verified recovery export, up-to-30-second write pause, and one disposable
production scan with cleanup afterward. Do not ask for that approval again
unless the deletion set or material risk changes.

The verified execution copy is
`local-artifacts/job-pool-cleanup/verified-execution.sql`, SHA-256
`b9c72b2c44429f842223f8d970b69be5119bb4ebbaf26f4653ba9399255ec350`.
Repository SQL retains null archive constants; this local copy has all three
verified archive identities filled.

On resuming for execution, CUA's kernel had reset. Automatic approval review
rejected generic Chrome selection because it could expose an unrelated window.
The safer browser/app inventory returned a native discovery timeout and no
browser host; direct targeting of the known Supabase URL also reported the
browser access host unavailable. A foreground-Supabase readiness request is
pending. No production deletion has run. Approval is retained; the blocker is
restoring the authorized window, not permission for another deletion scope.


## Session closure and exact restart point

Randall requested **sync everything to close this session** before browser access
was restored. The pending foreground-window request is superseded by session
closure. No cleanup execution was attempted and no production jobs were deleted.
Read-only counts at the final approval check remained 63,160 total jobs, 20
private jobs, and 45,642 old shared jobs. The deletion set remains approved but
must be revalidated against live data before any resumed execution.

Completed and preserved: original scan index repair, security dependency fixes
(audit zero), fresh production 75-match scan confirmation, database growth
investigation, exact protected 30/60/90-day preflight, verified recovery export,
canonical archive full-row checksum, guarded execution artifact, independent
review, PGlite regression, and native PostgreSQL/full CI success on `17540a6`.
Closure changes are internal handoff/context only. The closing commit and push
must be reported from actual Git output, not inferred from this document.

NOT VERIFIED: production deletion, physical storage reclaimed, and the approved
post-cleanup disposable browser scan. No recurring retention or VACUUM FULL was
introduced. Other preserved follow-ups are 11 lint warnings, existing mobile
feedback-widget overlap, exact heap/TOAST bloat, and long-term retention policy.

The immediate restart sequence is:

1. Pull main and verify the closing Git/CI/deployment state.
2. Locate `local-artifacts/job-pool-cleanup/backup-1797434729499/` and verify its
   manifest, JSONL count/owner/cutoff/order, SHA-256, and JSONB row-set checksum.
   The verified export is local-only, not Git-synced. On another machine,
   transfer/verify it or create a fresh complete recovery export first.
3. Verify `local-artifacts/job-pool-cleanup/verified-execution.sql` against SHA-256
   `b9c72b2c44429f842223f8d970b69be5119bb4ebbaf26f4653ba9399255ec350`.
   If that local copy is missing, reconstruct only from the reviewed repository
   template and the three verified archive values documented above; compare it
   to the recorded hash. Never execute an unverified reconstruction.
4. Read-only revalidate live candidate/archive/private/pool/reference/schema
   identities. Any mismatch must be investigated. Do not force the old guards
   through changed data. Preserve the exact-set approval while scope is unchanged.
5. Restore the known Supabase SQL Editor in personal Chrome Randall, not BRAINS.
   Native control follows the foreground window; direct browser host was
   unavailable. Do not inspect unrelated windows or browser session credentials.
6. Only after those checks, execute the approved guarded artifact and prove the
   actual deleted count and all preservation assertions. Independently measure
   post-delete counts and storage. Then run the approved disposable production
   browser scan and cleanup using the current deployment/commit identity.

The backup contains shared posting content and remains intentionally ignored
alongside other local artifacts and secrets. It must not be force-added to Git
merely to make a clean working tree or claim cross-machine backup synchronization.
The user must be told that this recovery artifact is local-only in the closure
report. Preserve it until cleanup and recovery-retention decisions are complete.
