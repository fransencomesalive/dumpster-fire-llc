# Scan pool timeout, Dec 15, 2026

## Scope and status

Randall requested `git pull` and a fix for scan error reference
`7767cca6-b9bf-4d54-b62b-05b496bfb86a`. Main fast-forwarded to `cd236b2` with a
clean working tree. Scope is a database index, its regression harness/release
integration, and internal evidence docs. Application source, matching, existing
account results, UI, and public copy are unchanged.

Randall explicitly approved Chrome access to inspect/apply the production index
and one disposable authenticated production-browser scan with cleanup. The
index is now applied and valid, and that browser scan passed. Migration history
is reconciled, and both first/deepest-page execution plans are verified. The fix is committed/pushed as `e691a3a`, CI passed, and its production deployment
is Ready with HTTP 200.

## Confirmed failure

The canonical homepage returned HTTP 200 on deployment
`dpl_DF3dFLD9nuZk5pWSKE9vuhrQJHPx`, commit `cd236b2`. Vercel's exact correlated
log records `POST /api/jobs/scan`, request `bj82m-1797354600951-f68a5b8ce416`,
at Dec 15, 2026, 10:10 AM MT. The exception is `Supabase GET jobs failed (500)`,
PostgreSQL `57014`, `canceling statement due to statement timeout`. This differs
from JOB-041's former platform timeout. The failed attempt did not finalize a
new immutable scan run; the reported account's newest completed run remains
Sep 28, 2026.

The scan reads ten 1,000-row pages, ordered by `scraped_at DESC, id ASC`, up to
10,000 jobs. It allows only shared rows and the current user's private rows.
Before the fix, the first exact full REST page took 7,845 ms; narrower-projection
checks at offsets 5,000/9,000 took 6,925/6,709 ms. Production SQL inventory found
six existing jobs indexes and none supplying the scan's exact order.

The exact full query at offset 9,000 used a parallel sequential scan and external
merge sort, spilling about 29 MB per worker to disk. The top node returned in
about 5.6 seconds. This confirms the expensive database access path rather than
an authentication, UI, private-board, or route-duration failure.

## Production correction and read-only verification

`supabase/migrations/20261215000100_jobs_scan_pool_order.sql` creates
`jobs_scan_pool_order_idx` on `(scraped_at DESC, id ASC)` concurrently. It is one
standalone statement, executed outside a transaction so ordinary ingestion
writes can continue. It does not change rows, privacy, matching, result caps,
or atomic scan finalization.

The production SQL editor reported successful construction. Postflight found:

- `CREATE INDEX jobs_scan_pool_order_idx ON public.jobs USING btree (scraped_at DESC, id)`.
- `indisvalid=true`, `indisready=true`.
- Same deepest full query: ordered index scan, no sort, 60.227 ms execution.
- Exact first full page: ordered index scan, no sort, 865.632 ms execution in
  the later production check. Shared compute load can vary these timings.
- Same ordered 10,000-row candidate fingerprint before/after:
  `3fd5117c1a58c7e31e89a44ec534425c`.

All ten full REST pages subsequently returned HTTP 200 with 1,000 rows each,
10,000 unique IDs, no foreign private rows, and that identical fingerprint.
Total wall time, including response transfer/parsing, was 31,757 ms. Individual
pages ranged from 1,868 to 7,102 ms. Those are network/serialization-inclusive
wall times and must not be described as 60 ms end-to-end reads.

Production migration history now contains exactly one row for version
`20261215000100`, name `jobs_scan_pool_order`, with one statement containing the
applied concurrent index SQL. The preflight found no existing version. The insert
required the index to be valid/ready, and readback verified its version, name,
statement count, and SQL. No migration-history divergence remains for this fix.

## Authenticated production-browser verification: passed

The existing `npm run qa:production-scan` harness passed using a disposable
complete profile created Dec 15, 2026, at 3:56 PM MT:

- Account: `scan-browser-qa-1797375407032-ad78e5ba@example.invalid`.
- Deployment: `dpl_DF3dFLD9nuZk5pWSKE9vuhrQJHPx`.
- Application source: `cd236b2404291fea4acf821fab20548af04f48b8`.
- Zero initial results. Clicking the live dashboard Run scan sent exactly one
  `POST /api/jobs/scan`, returning HTTP 200 and 75 matches.
- Reference: `ff654b74-ad80-45ca-91cb-f6336116b8a4`; Vercel request:
  `sfo1::iad1::h2srb-1797375429435-5a75a609d82c`.
- Same user: 75 persisted active results, rendered before and after reload at
  1280 by 900. Browser console/page errors: zero.
- Cleanup: Auth user HTTP 404, zero profiles, zero scan results.

No real account was rescanned. This verifies the production scan journey with
the corrected database path while application code remained unchanged.

## Local regression coverage and release checks

`scripts/test-jobs-scan-pool-index-migration.sh` seeds 150,000 mixed-owner rows
with tied timestamps. It applies the concurrent migration twice in autocommit,
checks valid/ready state and exact definition, compares full pages at offsets
0/9,000 and the ordered first 10,000 IDs, verifies foreign-user exclusion, and
requires actual ordered index plans with no sort. `package.json` adds this
harness to the beginning of the existing release command.

Two temporary PGlite PostgreSQL runs passed. The second executed the persistent
harness's actual fixture/SQL assertions and full production projection. Both
pages retained their rows; offsets 0/9,000 used index scans without sorts
(1.526/6.216 ms in that local run). This is distinct from native-server shell
execution and production verification. Syntax, explicit static-contract fallback,
and `git diff --check` passed.

The initial full local release command stopped because `pg_config` is absent.
Docker is not running. A temporary embedded-server package lacked the needed
`psql` client, and Homebrew installation failed because its directories are not writable.
Do not change system ownership for this task. Use the existing CI host for native
PostgreSQL execution and the full release checks.

## Release evidence

Implementation commit `e691a3a829696bf7fc3c1b95a4c5cff86accaef0` was pushed to
`origin/main`. [GitHub Actions run 49669699371](https://github.com/fransencomesalive/dumpster-fire-llc/actions/runs/49669699371)
passed the complete `npm run release:check`. Its native PostgreSQL receipt reads
`jobs scan pool index migration: passed (150000 rows, idempotency, private exclusion,
identical ordered 10000 IDs/pages, ordered index plans at offsets 0/9000)`.
All 37 fixture suites, typecheck, lint (zero errors, four existing warnings), and
production build passed. Native regression execution is therefore verified in CI;
the local Mac still lacks the PostgreSQL prerequisites.

Vercel deployment `dpl_ABobic5mnp6seE5nxvSUiuT6vc49` is Ready and aliases the
canonical domain, whose fresh HEAD response is HTTP 200. The earlier complete
browser journey is pinned to the preceding deployment with identical application
source; this commit changes only the database migration, test/release integration,
and internal docs. No second disposable scan was run.

CI dependency installation reported 24 advisories (10 moderate, 12 high, 2
critical). Dependency remediation is outside this narrowly scoped database fix;
no lockfile or dependency versions changed. Preserve this alongside the observed
Supabase quota warning for separate owner review.

## Access failures, browser correction, and preserved risks

- Production REST works with the established service role. The saved Supabase
  management token returns HTTP 401; PostgREST execution-plan media is disabled
  (HTTP 406). Neither failed attempt changed production.
- Existing Vercel CLI login refreshed. One-/three-day runtime searches exceeded
  retention; the default recent window found the exact error.
- Tab-level browser control is unavailable. This project's Supabase login is in
  personal Chrome `Randall`, not `Randall (BRAINS)`. A different foreground
  profile does not mean the established connection is unavailable. Randall's
  correction restored the correct session and exact production-project identity
  was confirmed before the index was applied.
- Automatic review repeatedly rejected opening Chrome's Window menu. Randall subsequently
  explicitly approved the Window menu. Selecting the existing Supabase window
  then allowed migration-history reconciliation and the first-page plan. No
  browser permission remains pending for this completed task.
- A diagnostic request to list production Auth users was rejected for exceeding
  disposable-QA scope and was not executed. The existing QA process then
  completed normally with its scoped results/cleanup receipt. No enumeration
  is needed.
- Supabase displays an expired quota-grace banner on the Free organization,
  warning requests may stop once quota is exhausted. Billing was not changed.
  This observed infrastructure risk is separate from the corrected query.

## Next immediate starting point

The scan fix, production index/history, production-browser journey, and native
CI release checks are verified. No additional scan implementation or real-account
rescan is in flight. Verify the final documentation commit is on origin/main and
its CI/deployment is green, then wait for Randall's next explicit scope. Do not
repeat the index, history insert, or disposable scan for redundant evidence.

The observed Supabase quota-grace warning and dependency advisories remain
separate owner-review items, not authorization for billing changes or upgrades.
The local Mac still lacks native PostgreSQL prerequisites; CI is the verified
native execution source for this change. No further task has been selected.

If a concurrent build is ever canceled, check `pg_index.indisvalid` before
retrying: `IF NOT EXISTS` does not repair an invalid same-named index.
Rollback is `DROP INDEX CONCURRENTLY public.jobs_scan_pool_order_idx` as a single
standalone statement. It removes only the index and restores the old slow path;
it does not restore/change account data.
