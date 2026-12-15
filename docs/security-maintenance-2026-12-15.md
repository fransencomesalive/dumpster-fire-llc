# Dependency security maintenance and Supabase usage, Dec 15, 2026

## Scope and plan

Randall's instruction to keep fixing extended the completed scan repair to the
reported dependency advisories and read-only Supabase quota diagnosis. No UI,
copy, matching behavior, billing settings, or retained production data is changed.

- [x] Reproduce the dependency audit and identify the vulnerable dependency paths.
- [x] Upgrade affected dependencies and verify existing application compatibility.
- [x] Inspect the established personal Chrome Supabase organization and usage.
- [x] Publish to main, pass the complete CI release check, and verify deployment.
- [x] Record release identifiers and the next starting point.

## Cause and change

The old lockfile reported 24 vulnerabilities: 10 moderate, 12 high, and 2 critical.
Outdated Next.js, Nodemailer, and transitive packages were affected. Unused
`@vercel/blob` introduced the vulnerable Vercel OIDC/CLI and undici chain. A source,
configuration, script, and build-trace search found no Blob consumer.

The change upgrades Next.js and eslint-config-next together from 16.2.10 to
16.5.2, Nodemailer from 9.0.3 to 10.6.7, and the PostCSS override from 8.5.19 to
8.5.35. It removes unused Blob, its now-unnecessary undici override, and the
separate Nodemailer type package because Nodemailer now supplies its own types.
`npm audit fix --ignore-scripts` updates vulnerable transitive packages within
the retained dependency ranges, without force. Unrelated unused packages remain.
The generated `next-env.d.ts` root-params import is emitted by the new Next build.
The project's Node 24 CI/runtime meets both packages' new minimum Node versions.

Version-specific Next documentation was read before implementation. Official
references: [Next 16.5.2 release](https://github.com/vercel/next.js/releases/tag/v16.5.2)
and [Nodemailer changelog](https://github.com/nodemailer/nodemailer/blob/master/CHANGELOG.md).

## Verification and limits

- Fresh `npm audit --json`: zero vulnerabilities at every severity.
- All 37 fixture suites, TypeScript checking, and the production build pass.
- The QA reply test now compiles the actual message with Nodemailer's buffered
  stream transport and verifies envelope, headers, idempotency key, and body.
  It creates no SMTP connection and sends no email.
- Lint passes with zero errors and 11 warnings. Four warnings already existed;
  the new Next config adds three navigation recommendations and four React
  compiler findings in existing components. Compiler findings remain visible as
  advisory warnings scoped only to ApplyWizardModal's memoization rule and
  OnboardingClient's state-in-effect rule. Future occurrences of those rules in
  those exact files will also be warnings until separately scoped remediation.
  React Compiler is not enabled. No component files were edited to refactor
  protected presentation surfaces during dependency maintenance.
- Local production-server GETs for home/onboarding return 200; signed-out jobs,
  plan, and scan API calls return 401. Browser captures of both signed-out pages
  at 320, 375, 390, 1280, and 1440 pixels show no horizontal overflow or page
  errors. Captures were visually inspected. Ignored evidence is under
  `local-artifacts/security-qa/`.
- The floating feedback widget overlaps homepage text on narrow viewports.
  Read-only captures of the old production deployment confirm this predates the
  dependency change. At 320 pixels and 900 pixels height, it also touches the
  signed-out onboarding sign-in control locally. This is documented separately;
  no visual correction is authorized by this maintenance task. Full visual QA
  must not be described as passing all overlap checks.
- An initial sandboxed build stalled; stopping that task-owned build and running
  the same build outside the restricted sandbox passed. Local PostgreSQL binaries
  remain unavailable because Homebrew directories are not writable. The complete
  native regression is a CI verification step, not a local pass.
- A new authenticated production scan and live SMTP delivery are NOT VERIFIED
  for this dependency release. No additional production scan, account mutation,
  or email send is performed. The earlier approved scan-index verification is
  recorded separately in `scan-pool-timeout-2026-12-15.md`.

## Supabase: warning does not mean current overage

Read-only inspection used personal Chrome profile Randall, organization
`ggvwlscwtrocvdyebdqg`, and job-search project `ngftlvlslhjsyjcbuuwv`.
The Free-plan grace period ended Dec 5, 2026. The banner explains potential
HTTP 402 responses **if** a quota is exceeded; the current usage page reports
zero overages. The billing cycle is Dec 4, 2026 through Jan 4, 2027.

- Database summary: 0.448 / 0.5 GB, 90%. The project displays 427.62 MB.
- Egress: 0.126 / 5 GB, 3%; storage: 0 / 1 GB; MAU: 1 / 50,000.
- Log ingestion: 0.049 / 1 GB, 5%. Cached egress is zero.
- Database-size report: database 0.42 GB, physical disk 727.28 MB of 2 GB.
- Largest objects: jobs 369.05 MB (85.78%), jobs source/owner index 13.24 MB,
  match decisions 13.23 MB, jobs company/title index 4.86 MB, scan rows 4.13 MB.

No plan, spend cap, payment method, retention, job rows, scan rows, diagnostics,
or indexes were changed. Deleting retained content or purchasing a plan requires
an explicit owner decision. Current usage is close enough to the database limit
to remain a capacity risk, but there is no evidence of an active quota failure.

## Release evidence and next starting point

Implementation commit `867635280eead38931e60203aae3b09127a90283` is pushed to
`origin/main`. [CI run 49675629376](https://github.com/fransencomesalive/dumpster-fire-llc/actions/runs/49675629376)
passed the complete release check, including native PostgreSQL execution, all
37 fixture suites, typecheck, lint (11 warnings, zero errors), and the Next
16.5.2 production build. Vercel deployment `dpl_9E6B1JS7SBsFxQMvwJ8cqeHggzca`
is Ready and serves the canonical domain with HTTP 200.

Production read-only smoke checks confirm home/onboarding GET 200 and signed-out
jobs/plan GET 401. Ten production browser captures cover both pages at 320, 375,
390, 1280, and 1440 pixels with zero page errors and no horizontal overflow.
Mobile/desktop production captures were visually reviewed. The feedback-widget
finding remains; no visual fix was made. Evidence is retained in the ignored
`local-artifacts/security-qa/production-report.json` and corresponding images.

No additional implementation is selected. First verify Git/CI/deployment for any
subsequent documentation-only commit, then wait for explicit scope. Preserve the
separate lint, feedback-widget, and database-capacity follow-ups. Do not repeat
the index migration, disposable scan, or real-account scans. A future fresh scan
or SMTP delivery test requires its own authorization and exact evidence.
