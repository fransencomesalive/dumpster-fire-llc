# Production confirmation and database usage investigation, Dec 16, 2026

## Scope and completed plan

Randall requested: confirm the app is fixed, then investigate why usage is high.
Main was clean and `git pull --ff-only` reported up to date before work.

- [x] Confirm current production availability, deployment, and passing release CI.
- [x] Complete a fresh authenticated production-browser scan, persistence,
  rendered-card, reload, and disposable cleanup check.
- [x] Measure production relation sizes and exact aggregate counts read-only.
- [x] Trace ingestion, deduplication, lifecycle, and retention in current code.
- [x] Separate confirmed causes, unmeasured overhead, and proposed remediation.

Only the production verification harness and internal documentation change.
No production job data, billing settings, retention, UI, or application behavior
is changed. Investigation is not authorization to delete retained data.

## Current production app: scan confirmed working

Canonical HTTP response: 200. Vercel deployment
`dpl_6MzchVcTXn8wExcrTA4AV1sgm3iM` is Ready, commit
`4d5319327a27c0c0c9687cd8e7c9356809f7929f`. CI run `49676035526` passed the
complete release check on that commit, including the native database regression.

Fresh production-browser evidence:

- Disposable account: `scan-browser-qa-1797432808150-b317399a@example.invalid`.
- User: `4ed073db-9e46-473b-ad29-7dfbd19bb26a`.
- Complete profile and zero starting scan results.
- Actual dashboard Run scan: exactly one `POST /api/jobs/scan`, HTTP 200.
- Reference: `d6ca031f-b68a-4b3d-a9b9-c89d1a4a76e7`.
- Request: `sfo1::iad1::5jwt9-1797432820983-66036d318b0e`.
- Immutable scan run: `086c2861-51f5-4119-a19c-7fa30e5605dc`.
- Its stored deployment and source commit match the release above.
- 75 selected/persisted active results for that same user. All 75 matching job
  IDs appear in rendered front cards before and after reload, at 1280 by 900.
- No browser console errors or uncaught page errors, including after reload.
- Cleanup: Auth HTTP 404, zero profiles, scan results, scan runs, and diagnostic
  children. No existing user was rescanned.

The initial attempt stopped before any scan because the old harness required a
deployment ID in the page's asset Link header. Next 16.5.2 uses asset URLs that
omit it. That disposable account also cleaned up completely. The harness now
uses authoritative persisted scan metadata, requires expected deployment/commit
when the header is absent, verifies actual persisted job-card IDs before/after
reload, audits diagnostic cleanup, and allows 210 seconds for the 180-second
route. The successful run above verifies that narrow harness correction.
Node syntax, targeted ESLint, and whitespace checks pass.

Ignored machine evidence: `local-artifacts/usage-investigation/production-scan.json`.

## What is consuming space

The prior Billing summary was 90% of the Free-plan database allowance. Current
read-only SQL measured database allocation at **436,522,131 bytes**, about
436.5 decimal MB or 416.3 MiB. The dashboard separately shows about 727.93 MB of
physical disk use; physical disk includes other PostgreSQL components and is not
the same measurement as database allocation. Billing summaries can be sampled
at different times. No current quota failure was observed.

`public.jobs` and its indexes use **387,489,792 bytes**, about 387.5 decimal MB
(369.54 MiB), **88.8% of the measured database allocation**:

| Component | Allocated bytes | MiB |
| --- | ---: | ---: |
| Main jobs heap | 93,200,384 | 88.88 |
| TOAST and table auxiliary allocation | 267,952,128 | 255.54 |
| Jobs indexes | 26,337,280 | 25.12 |
| Jobs total | 387,489,792 | 369.54 |

TOAST holds oversized field storage. This allocation is not a measurement of
live description bytes or reclaimable waste. Catalog statistics report 63,159
live tuples, 7,613 dead tuples, 504,973 updates, 63,238 inserts, and 53 deletes.
The statistics-reset interval was not measured. Last jobs autovacuum was Dec 13,
2026 in Mountain Time. These counters demonstrate substantial write churn but
do not establish exact bloat or recoverable bytes, especially inside TOAST.

## Exact production counts

Aggregate REST queries used service-role HEAD requests with exact counts. They
returned no profile contents, job descriptions, or user contact information.

| Measurement | Count |
| --- | ---: |
| Jobs | 63,159 |
| Shared jobs | 63,139 |
| Private jobs | 20 |
| Not refreshed for more than 7 days | 56,152 |
| Not refreshed for more than 30 days | 45,662 |
| Shared jobs not refreshed for more than 30 days | 45,642 |
| Not refreshed for more than 60 days | 33,367 |
| Not refreshed for more than 90 days | 20,758 |
| New jobs in the last 30 days | 13,954 |
| Profiles | 31 |
| Active shared source configurations | 85 |
| User scan runs | 19 |
| Immutable per-candidate scan decisions | 6,303 |
| Current/historical scan-result rows | 1,834 |
| Legacy match decisions | 7,338 |
| Legacy jobs | 309 |
| Job links with unknown status | 63,109 |

About **72.3%** of stored jobs have not been refreshed in over 30 days and
**32.9%** in over 90 days. The last 30 days added about 465 jobs per day on
average. These are age and creation measurements, not a forecast of linear disk
growth. "Not refreshed" does not mean confirmed closed or safe to delete.

| Stored source | Jobs |
| --- | ---: |
| Himalayas | 14,252 |
| Arbeitnow | 14,242 |
| HTML connectors | 12,701 |
| Adzuna | 9,529 |
| Greenhouse | 5,652 |
| Remote OK | 2,301 |
| Workable | 1,425 |
| Ashby | 1,343 |
| We Work Remotely | 1,195 |
| Lever | 382 |
| Remotive | 82 |
| Magnit | 35 |
| User-pasted private links | 20 |

The first four source groups account for 50,724 rows, **80.3% of all jobs**.
These counts describe accumulation, not the relative size of each provider's
descriptions or current usefulness. Including the separately checked `user_link` source, these totals cover all
63,159 jobs. The automated-source subtotal is 63,139.

Ignored evidence: `local-artifacts/usage-investigation/counts.json` and
`source-counts.json`. Browser SQL inventory used PostgreSQL catalog size functions
and `pg_stat_user_tables`; no vacuum, DDL, data writes, or deletes were executed.

## Confirmed causes in current code

1. **The shared pool grows independently of account activity.** The daily global
   source-scan cron in `vercel.json` loads all active shared sources through
   `lib/scan/sources/registry.ts`. `lib/scan/source-scan.ts` fetches up to 200 jobs
   per source and stores complete normalized descriptions and extracted sections.
2. **There is no shared-pool retention or missing-posting reconciliation.** The
   source scan fetches/upserts and marks source bookkeeping. It does not expire
   vanished listings or prune old jobs. The 10,000-candidate and 75-result limits
   in `lib/public-jobs/repository.ts` limit reads/selection, not stored jobs.
3. **Stable URL updates do not create daily copies, but changed URLs accumulate.**
   The unique `(source, source_url, owner_user_id)` key merges stable URLs with
   null shared owners. Company/title deduplication in matching is in memory only,
   so equivalent postings from different source URLs can remain stored. Actual
   semantic duplicate prevalence was not measured.
4. **Every upsert rewrites timestamps, including unchanged content.**
   `jobRowBody` refreshes `scraped_at` and `updated_at`, and the merge is
   unconditional. This is consistent with the measured update churn. It does
   not prove how much allocation is avoidable without a separate bloat check.
5. **Lifecycle maintenance does not cover the entire pool.**
   `lib/public-jobs/link-health.ts` checks only pursued jobs, with a 24-link
   execution cap. It marks gone links and expires active associations but retains
   posting text. The 63,109 unknown link statuses support the limited coverage.
6. **There are secondary inefficiencies, but they do not explain most usage.**
   Lever concatenates HTML and plain descriptions in
   `lib/scan/sources/connectors.ts`, which can repeat equivalent text when both
   are supplied. Lever represents only 382 rows; production duplication bytes
   were not measured. Immutable scan diagnostics retain eligible-candidate
   decisions across runs, but currently have only 19 runs and 6,303 decision
   rows. The jobs relation, not scan history, dominates allocation.

## Recommended next scope, not yet implemented

The evidence supports a shared-pool lifecycle correction rather than treating
this as heavy user usage or immediately purchasing more capacity.

1. Design source-aware freshness and retention rules. Account for failed source
   fetches, capped feeds, pagination, and postings omitted from a capped response.
   Age alone cannot establish closure. Preserve private postings and every job
   needed by user activity or history. Protect every `job_scan_results` status,
   including dismissed rows that encode Skip memory, plus saved jobs, all pursuit
   statuses, contacts, feedback, usage/provider events, extraction claims, and
   immutable diagnostic job IDs. Also inspect JSON snapshot IDs when direct job
   references have already become null. Confirm deployed foreign keys first: some
   relations cascade, others lose links via SET NULL, and successful extraction
   claims can reject a deletion.
2. Produce a read-only deletion/archive dry run showing exact candidates,
   referenced rows excluded, source/age distribution, and measured bytes. Review
   it with Randall before any production data mutation or scheduled retention.
3. Measure live/free/dead heap and TOAST allocation before promising reclaimed
   space. Avoid a blanket `VACUUM FULL`: it locks the table and requires temporary
   working space. Plain vacuum makes dead space reusable and does not guarantee
   an immediate reduction in reported allocation. See
   [Supabase database-size guidance](https://supabase.com/docs/guides/platform/database-size)
   and [safe data deletion](https://supabase.com/docs/guides/database/postgres/data-deletion).
4. Separately scope unnecessary content rewrites and the Lever body duplication.
   Do not change result eligibility, source coverage, or discovery ordering as a
   shortcut to reduce storage.

No deletion candidates, reclaimable-byte total, or retention duration has been
approved. No production cleanup was attempted. Exact heap/TOAST bloat and
semantic duplicate counts remain unmeasured. The investigation established the
dominant relation, stale-pool accumulation, and its code path; those limits must
remain explicit in any follow-up implementation.

## Next immediate starting point

Verify the harness/documentation release's Git, CI, and deployment state, then
review the shared-pool lifecycle scope above. The production scan is freshly
verified on the recorded release; do not repeat real-account scans. No UI or
billing change is selected. Existing lint and feedback-widget findings remain
separate follow-ups recorded in `security-maintenance-2026-12-15.md`.
