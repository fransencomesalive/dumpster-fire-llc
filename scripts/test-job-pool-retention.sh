#!/usr/bin/env bash
set -euo pipefail

# Exercises the actual read-only preflight against disposable PostgreSQL fixtures.
# This never connects to the application database or reads application credentials.
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PREFLIGHT="$REPO_ROOT/scripts/qa/job-pool-retention-preflight.sql"
if ! command -v pg_config >/dev/null 2>&1; then
  echo "job pool retention preflight: PostgreSQL execution NOT VERIFIED (pg_config unavailable)" >&2
  exit 1
fi

TEST_ROOT="$(mktemp -d /tmp/job-pool-retention.XXXXXX)"
PG_BIN="$(pg_config --bindir)"
PG_DATA="$TEST_ROOT/data"
PG_PORT="${JOB_POOL_RETENTION_TEST_PORT:-55514}"
cleanup() {
  if [[ -d "$PG_DATA" ]]; then
    "$PG_BIN/pg_ctl" -D "$PG_DATA" -m fast stop >/dev/null 2>&1 || true
  fi
  rm -rf "$TEST_ROOT"
}
trap cleanup EXIT
mkdir -p "$TEST_ROOT/socket"
"$PG_BIN/initdb" -D "$PG_DATA" --auth=trust --username=postgres >/dev/null
"$PG_BIN/pg_ctl" -D "$PG_DATA" -l "$TEST_ROOT/postgres.log" \
  -o "-p $PG_PORT -k $TEST_ROOT/socket" start >/dev/null
PSQL=("$PG_BIN/psql" -X -q -v ON_ERROR_STOP=1 -h "$TEST_ROOT/socket" -p "$PG_PORT" -U postgres -d postgres)

# Extract the real CTE, rather than maintaining a test copy of its protection list.
python3 - "$PREFLIGHT" "$TEST_ROOT" <<'PY'
from pathlib import Path
import sys
import re
source = Path(sys.argv[1]).read_text()
root = Path(sys.argv[2])
query = source[source.index('with references_to_keep'):source.index('-- Candidate ID fingerprints')].strip()
prefix = query[:query.index('), thresholds(days)')]
candidate_query = prefix + ") select id from classified where owner_user_id is null and not has_reference and not in_current_pool and scraped_at < statement_timestamp() - interval '30 days';"
fk_query = source[source.index('with covered'):source.index('-- 2.')].strip()
(root / 'report.sql').write_text('create temp table retention_report as ' + query)
(root / 'after-report.sql').write_text('create temp table retention_after_report as ' + query)
(root / 'candidate-ids.sql').write_text('create temp table candidate_ids as ' + candidate_query)
(root / 'fk-report.sql').write_text('create temp table fk_report as ' + fk_query)
execution = Path(sys.argv[1]).with_name('job-pool-cleanup.sql').read_text()
for name, field in {
    'reviewed_cutoff':'cutoff', 'reviewed_candidate_count':'candidate_count',
    'reviewed_candidate_hash':'candidate_hash', 'reviewed_pool_hash':'pool_hash',
    'reviewed_private_count':'private_count', 'reviewed_private_hash':'private_hash',
    'reviewed_total_count':'total_count', 'reviewed_archive_old_count':'archive_old_count',
    'verified_archive_old_hash':'archive_old_hash', 'verified_archive_rows_hash':'archive_rows_hash',
    'verified_backup_started_at':'backup_started_at',
}.items():
    execution, count = re.subn(
        rf'(\b{name} constant \w+ := )[^;]+;',
        rf'\g<1>(select {field} from public.fixture_reviewed_values);', execution)
    if count != 1:
        raise AssertionError(f'Expected exactly one reviewed parameter: {name}')
(root / 'execution.sql').write_text(execution)
PY

cat > "$TEST_ROOT/fixture.sql" <<'SQL'
create function fixture_id(n integer) returns uuid language sql immutable as $$
  select ('00000000-0000-0000-0000-' || lpad(n::text,12,'0'))::uuid
$$;
create table public.jobs (
  id uuid primary key, source text not null, owner_user_id uuid,
  scraped_at timestamptz not null, description text not null default 'fixture',
  updated_at timestamptz not null default now()-interval '1 day'
);
create table public.saved_jobs (id integer primary key, job_id uuid references public.jobs on delete cascade);
create table public.pursuits (id integer primary key, job_id uuid references public.jobs on delete set null, job_snapshot jsonb not null default '{}');
create table public.contact_suggestions (id integer primary key, job_id uuid references public.jobs on delete cascade);
create table public.job_scan_results (id integer primary key, job_id uuid references public.jobs on delete cascade, status text);
create table public.job_match_feedback (id integer primary key, job_id uuid references public.jobs on delete set null, job_snapshot jsonb not null default '{}');
create table public.usage_ledger (id integer primary key, related_job_id uuid references public.jobs on delete set null);
create table public.provider_usage_events (id integer primary key, job_id uuid references public.jobs on delete set null);
create table public.job_link_extraction_claims (
  id integer primary key, job_id uuid references public.jobs on delete set null,
  state text not null, check (state <> 'succeeded' or job_id is not null)
);
create table public.job_scan_run_results (id integer primary key, job_id uuid not null, disposition text);
create table public.job_scan_runs (id integer primary key, matcher_version text not null);
create table public.job_search_application_actions (id integer primary key, job_id text);
create table public.job_search_contacts (id integer primary key, job_id text);
create table public.job_search_cover_letters (id integer primary key, job_id text);
create table public.job_search_match_decisions (id integer primary key, job_id text);
create table public.job_search_match_feedback (id integer primary key, job_id text);
create table public.job_search_outreach_messages (id integer primary key, job_id text);
create table public.job_search_remote_notes (id integer primary key, job_id text);
create schema unknown_history;
create table unknown_history.job_references (job_id uuid references public.jobs);

insert into jobs(id,source,scraped_at)
select fixture_id(n),'fixture',now()-interval '1 day' from generate_series(1,9998) n;
-- The 10,000th shared row is itself old. The same-timestamp candidate has a
-- higher UUID, exercising the exact mixed-direction ordering at the boundary.
insert into jobs(id,source,scraped_at) values
  (fixture_id(10000),'fixture',now()-interval '45 days'),
  (fixture_id(20001),'fixture',now()-interval '45 days'),
  (fixture_id(20002),'fixture',now()-interval '75 days'),
  (fixture_id(20003),'fixture',now()-interval '120 days'),
  (fixture_id(20004),'fixture',now()-interval '15 days');
insert into jobs(id,source,scraped_at)
select fixture_id(n),'fixture',now()-interval '120 days' from generate_series(30001,30016) n;
update jobs set description=repeat('Retained posting content. ',2000)
where id in (fixture_id(20001),fixture_id(20002),fixture_id(20003));
insert into jobs(id,source,owner_user_id,scraped_at) values
  (fixture_id(40001),'private',fixture_id(90001),now()-interval '120 days'),
  (fixture_id(40002),'private',fixture_id(90002),now());

insert into saved_jobs values (1,fixture_id(30001));
insert into pursuits(id,job_id) values (1,fixture_id(30002));
insert into contact_suggestions values (1,fixture_id(30003));
insert into job_scan_results values
  (1,fixture_id(30004),'active'),(2,fixture_id(30005),'dismissed'),(3,fixture_id(30006),'expired');
insert into job_match_feedback(id,job_id) values (1,fixture_id(30007));
insert into usage_ledger values (1,fixture_id(30008));
insert into provider_usage_events values (1,fixture_id(30009));
insert into job_link_extraction_claims values (1,fixture_id(30010),'succeeded');
insert into job_scan_run_results values
  (1,fixture_id(30011),'selected'),(2,fixture_id(30012),'cutoff');
insert into job_scan_runs values (1,'fixture');
insert into job_search_application_actions values (1,'legacy-job');
insert into job_search_contacts values (1,'legacy-job');
insert into job_search_cover_letters values (1,'legacy-job');
insert into job_search_match_decisions values (1,'legacy-job');
insert into job_search_match_feedback values (1,'legacy-job');
insert into job_search_outreach_messages values (1,'legacy-job');
insert into job_search_remote_notes values (1,'legacy-job');
insert into pursuits(id,job_snapshot) values
  (2,jsonb_build_object('jobId',fixture_id(30013))),
  (3,jsonb_build_object('id',fixture_id(30014)));
insert into job_match_feedback(id,job_snapshot) values
  (2,jsonb_build_object('id',fixture_id(30015))),
  (3,jsonb_build_object('jobId',fixture_id(30016)));

create function fixture_pool_hashes() returns table(user_id uuid,pool_hash text)
language sql stable as $$
  select owner_id,md5(string_agg(pool.id::text,',' order by pool.scraped_at desc,pool.id asc))
  from (values (fixture_id(90001)),(fixture_id(90002)),(fixture_id(90003))) owners(owner_id)
  cross join lateral (
    select id,scraped_at from jobs where owner_user_id is null or owner_user_id=owner_id
    order by scraped_at desc,id asc limit 10000
  ) pool group by owner_id
$$;
create function fixture_reference_hashes() returns table(table_name text,row_hash text)
language plpgsql stable as $$
declare relation_name text;
begin
  foreach relation_name in array array['saved_jobs','pursuits','contact_suggestions',
    'job_scan_results','job_match_feedback','usage_ledger','provider_usage_events',
    'job_link_extraction_claims','job_scan_run_results','job_scan_runs',
    'job_search_application_actions','job_search_contacts','job_search_cover_letters',
    'job_search_match_decisions','job_search_match_feedback',
    'job_search_outreach_messages','job_search_remote_notes'] loop
    return query execute format(
      'select %L::text,md5(coalesce(string_agg(to_jsonb(r)::text,'','' order by id),'''')) from public.%I r',
      relation_name,relation_name);
  end loop;
end $$;
create temp table pools_before as select * from fixture_pool_hashes();
create temp table references_before as select * from fixture_reference_hashes();
SQL

cat > "$TEST_ROOT/assert-before.sql" <<'SQL'
do $$
declare days integer; expected_ids text; expected_storage bigint; actual record;
begin
  if (select count(*) from jobs) <> 10021 then raise exception 'preflight changed jobs'; end if;
  if (select count(*) from fk_report where protection_status='REVIEW_UNCOVERED') <> 1
    then raise exception 'unknown-schema foreign key was not flagged'; end if;
  if (select count(*) from fk_report where protection_status='covered') <> 8
    then raise exception 'known foreign-key coverage changed'; end if;
  foreach days in array array[30,60,90] loop
    select * into strict actual from retention_report where report='threshold'
      and retention_days=days and source_or_reference='(all shared sources)';
    if actual.candidate_rows <> (case days when 30 then 3 when 60 then 2 else 1 end)
      then raise exception 'incorrect candidate count at % days: %',days,actual.candidate_rows; end if;
    if actual.protected_reference_rows <> 16
      then raise exception 'history reference missing at % days',days; end if;
    if actual.protected_pool_only_rows <> (case days when 30 then 1 else 0 end)
      then raise exception 'old pool boundary protection changed at % days',days; end if;
    select string_agg(fixture_id(n)::text,',' order by n) into expected_ids
      from generate_series(case days when 30 then 20001 when 60 then 20002 else 20003 end,20003) n;
    if actual.candidate_id_fingerprint <> md5(expected_ids)
      then raise exception 'candidate IDs changed at % days',days; end if;
    select coalesce(sum(pg_column_size(description)),0) into expected_storage from jobs
      where id in (select fixture_id(n) from generate_series(
        case days when 30 then 20001 when 60 then 20002 else 20003 end,20003) n);
    if actual.candidate_description_storage_bytes <> expected_storage
      then raise exception 'stored-description bytes changed at % days',days; end if;
  end loop;
  if (select protected_reference_rows from retention_report where report='private_guard') <> 2
    then raise exception 'private guard changed'; end if;
  if (select protected_reference_rows from retention_report where report='shared_pool_guard') <> 10000
    then raise exception 'pool cap changed'; end if;
  if (select count(*) from candidate_ids) <> 3 then raise exception 'candidate set mismatch'; end if;
end $$;
-- Only disposable fixtures are deleted. This is not executable production cleanup.
delete from jobs where id in (select id from candidate_ids);
do $$
begin
  if (select count(*) from jobs) <> 10018 then raise exception 'unexpected deletion count'; end if;
  if (select count(*) from jobs where owner_user_id is not null) <> 2
    then raise exception 'private jobs changed'; end if;
  if exists ((select * from pools_before except select * from fixture_pool_hashes())
    union all (select * from fixture_pool_hashes() except select * from pools_before))
    then raise exception 'per-user combined pool changed'; end if;
  if exists ((select * from references_before except select * from fixture_reference_hashes())
    union all (select * from fixture_reference_hashes() except select * from references_before))
    then raise exception 'history rows or snapshots changed'; end if;
end $$;
SQL

cat > "$TEST_ROOT/assert-after.sql" <<'SQL'
do $$
begin
  if exists (select 1 from retention_after_report where report='threshold' and candidate_rows <> 0)
    then raise exception 'preflight did not converge after disposable cleanup'; end if;
end $$;
SQL

"${PSQL[@]}" -f "$TEST_ROOT/fixture.sql" -f "$PREFLIGHT" \
  -f "$TEST_ROOT/fk-report.sql" -f "$TEST_ROOT/report.sql" \
  -f "$TEST_ROOT/candidate-ids.sql" -f "$TEST_ROOT/assert-before.sql" \
  -f "$TEST_ROOT/after-report.sql" -f "$TEST_ROOT/assert-after.sql" > "$TEST_ROOT/output.log"

# Execute the actual one-off artifact in a second isolated database. Only its
# reviewed constants are substituted with the independently captured fixture
# approval; all schema checks, locks, DELETE, and postconditions are unchanged.
"${PSQL[@]}" -c 'create database retention_execution' >/dev/null
PSQL_EXEC=("$PG_BIN/psql" -X -q -v ON_ERROR_STOP=1 -h "$TEST_ROOT/socket" -p "$PG_PORT" -U postgres -d retention_execution)
sed 's/create temp table pools_before/create table pools_before/;s/create temp table references_before/create table references_before/' \
  "$TEST_ROOT/fixture.sql" > "$TEST_ROOT/execution-fixture.sql"
cat >> "$TEST_ROOT/execution-fixture.sql" <<'SQL'
create table public.fixture_reviewed_values as
select now()-interval '30 days' as cutoff,3::bigint as candidate_count,
  md5(fixture_id(20001)::text||','||fixture_id(20002)::text||','||fixture_id(20003)::text) as candidate_hash,
  (select md5(string_agg(id::text,',' order by scraped_at desc,id asc)) from
    (select id,scraped_at from jobs where owner_user_id is null order by scraped_at desc,id asc limit 10000) pool) as pool_hash,
  2::bigint as private_count,
  (select md5(string_agg(id::text,',' order by id)) from jobs where owner_user_id is not null) as private_hash,
  (select count(*) from jobs) as total_count,
  (select count(*) from jobs where owner_user_id is null and scraped_at < now()-interval '30 days') as archive_old_count,
  (select md5(string_agg(id::text,',' order by id)) from jobs where owner_user_id is null and scraped_at < now()-interval '30 days') as archive_old_hash,
  (select md5(string_agg(md5(to_jsonb(job)::text),',' order by id)) from jobs job where owner_user_id is null and scraped_at < now()-interval '30 days') as archive_rows_hash,
  clock_timestamp() as backup_started_at;
SQL
"${PSQL_EXEC[@]}" -f "$TEST_ROOT/execution-fixture.sql" >/dev/null
snapshot_fixture() {
  "${PSQL_EXEC[@]}" -At -c "select jsonb_build_object(
    'jobs',(select md5(string_agg(md5(to_jsonb(job)::text),',' order by id)) from jobs job),
    'pools',(select jsonb_agg(to_jsonb(pool) order by user_id) from fixture_pool_hashes() pool),
    'history',(select jsonb_agg(to_jsonb(history) order by table_name) from fixture_reference_hashes() history))"
}
expect_cleanup_rejected() {
  local label="$1" expected_message="$2" artifact="${3:-$TEST_ROOT/execution.sql}"
  snapshot_fixture > "$TEST_ROOT/before-rejection"
  if "${PSQL_EXEC[@]}" -f "$artifact" > "$TEST_ROOT/rejection.log" 2>&1; then
    echo "retention execution unexpectedly accepted $label" >&2
    exit 1
  fi
  rg --quiet "$expected_message" "$TEST_ROOT/rejection.log"
  snapshot_fixture > "$TEST_ROOT/after-rejection"
  cmp "$TEST_ROOT/before-rejection" "$TEST_ROOT/after-rejection"
}

expect_cleanup_rejected 'unverified production archive' 'completed archive identity' "$REPO_ROOT/scripts/qa/job-pool-cleanup.sql"
expect_cleanup_rejected 'unknown foreign key' 'foreign-key inventory changed'
"${PSQL_EXEC[@]}" -c 'drop table unknown_history.job_references' >/dev/null
"${PSQL_EXEC[@]}" <<'SQL' >/dev/null
create function fixture_delete_noop() returns trigger language plpgsql as $$ begin return old; end $$;
create trigger unreviewed_delete before delete on jobs for each row execute function fixture_delete_noop();
SQL
expect_cleanup_rejected 'custom delete trigger' 'custom jobs DELETE trigger'
"${PSQL_EXEC[@]}" -c 'drop trigger unreviewed_delete on jobs; create table unreviewed_job_references(job_id uuid)' >/dev/null
expect_cleanup_rejected 'unknown non-FK reference' 'unreviewed stored job-reference column'
"${PSQL_EXEC[@]}" -c 'drop table unreviewed_job_references; insert into saved_jobs values (2,fixture_id(20001))' >/dev/null
expect_cleanup_rejected 'new user reference after review' 'candidate count or fingerprint changed'
"${PSQL_EXEC[@]}" -c 'delete from saved_jobs where id=2' >/dev/null
for legacy_table in job_search_application_actions job_search_contacts job_search_cover_letters \
  job_search_match_decisions job_search_match_feedback job_search_outreach_messages job_search_remote_notes; do
  "${PSQL_EXEC[@]}" -c "insert into $legacy_table values (2,fixture_id(20001)::text)" >/dev/null
  expect_cleanup_rejected "legacy reference in $legacy_table" 'candidate count or fingerprint changed'
  "${PSQL_EXEC[@]}" -c "delete from $legacy_table where id=2" >/dev/null
done
"${PSQL_EXEC[@]}" -c 'update jobs set scraped_at=now() where id=fixture_id(20001)' >/dev/null
expect_cleanup_rejected 'changed current pool' 'current-pool snapshot changed'
"${PSQL_EXEC[@]}" -c 'update jobs set scraped_at=(select scraped_at from jobs where id=fixture_id(10000)) where id=fixture_id(20001)' >/dev/null
"${PSQL_EXEC[@]}" -c 'update jobs set id=fixture_id(20005) where id=fixture_id(20003)' >/dev/null
expect_cleanup_rejected 'changed archive ID set' 'archived old-shared ID set changed'
"${PSQL_EXEC[@]}" -c 'update jobs set id=fixture_id(20003) where id=fixture_id(20005); create table fixture_candidate_before as select * from jobs where id=fixture_id(20001); update jobs set description=description||$changed$ changed without updating timestamp$changed$ where id=fixture_id(20001)' >/dev/null
expect_cleanup_rejected 'same ID and timestamp, changed content' 'archived old-shared row content changed'
"${PSQL_EXEC[@]}" -c 'update jobs set description=(select description from fixture_candidate_before) where id=fixture_id(20001); update jobs set updated_at=clock_timestamp() where id=fixture_id(20001)' >/dev/null
expect_cleanup_rejected 'content updated after backup began' 'archived old-shared row content changed'
"${PSQL_EXEC[@]}" -c 'update jobs set updated_at=(select updated_at from fixture_candidate_before) where id=fixture_id(20001)' >/dev/null
"${PSQL_EXEC[@]}" -f "$TEST_ROOT/execution.sql" > "$TEST_ROOT/execution-success.log"
"${PSQL_EXEC[@]}" <<'SQL' >/dev/null
do $$
begin
  if (select count(*) from jobs) <> 10018
    or exists (select 1 from jobs where id in (fixture_id(20001),fixture_id(20002),fixture_id(20003)))
  then raise exception 'actual execution artifact deleted the wrong fixture set'; end if;
  if exists ((select * from pools_before except select * from fixture_pool_hashes())
    union all (select * from fixture_pool_hashes() except select * from pools_before))
    or exists ((select * from references_before except select * from fixture_reference_hashes())
    union all (select * from fixture_reference_hashes() except select * from references_before))
  then raise exception 'actual execution artifact changed user pools or history'; end if;
end $$;
SQL
echo "job pool retention: passed (actual preflight and execution artifact; 10021 rows; private/pool/history preserved; schema, trigger, approval/archive and update drift rejected)"
