#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MIGRATION="$REPO_ROOT/supabase/migrations/20261215000100_jobs_scan_pool_order.sql"

if ! command -v pg_config >/dev/null 2>&1; then
  rg --quiet '^create index concurrently if not exists jobs_scan_pool_order_idx$' "$MIGRATION"
  rg --quiet '^  on public\.jobs \(scraped_at desc, id asc\);$' "$MIGRATION"
  echo "jobs scan pool index migration: static contract passed; PostgreSQL execution and query plans NOT VERIFIED (pg_config unavailable)"
  exit 0
fi

TEST_ROOT="$(mktemp -d "/tmp/jobs-scan-pool-index.XXXXXX")"
PG_DATA="$TEST_ROOT/data"
PG_SOCKET="$TEST_ROOT/socket"
PG_PORT="${JOBS_SCAN_POOL_INDEX_TEST_PORT:-55513}"
PG_LOG="$TEST_ROOT/postgres.log"
PG_BIN="$(pg_config --bindir)"

cleanup() {
  if [[ -d "$PG_DATA" ]]; then
    "$PG_BIN/pg_ctl" -D "$PG_DATA" -m fast stop >/dev/null 2>&1 || true
  fi
  rm -rf "$TEST_ROOT"
}
trap cleanup EXIT

mkdir -p "$PG_SOCKET"
"$PG_BIN/initdb" -D "$PG_DATA" --auth=trust --username=postgres >/dev/null
if ! "$PG_BIN/pg_ctl" -D "$PG_DATA" -l "$PG_LOG" -o "-p $PG_PORT -k $PG_SOCKET" start >/dev/null; then
  cat "$PG_LOG"
  exit 1
fi
PSQL=("$PG_BIN/psql" -X -q -v ON_ERROR_STOP=1 -h "$PG_SOCKET" -p "$PG_PORT" -U postgres -d postgres)

"${PSQL[@]}" <<'SQL' >/dev/null
create table public.jobs (
  id uuid primary key,
  source text not null,
  source_url text not null,
  owner_user_id uuid,
  company_name text not null,
  title text not null,
  location text,
  remote_type text,
  employment_type text,
  compensation_text text,
  department text,
  description text not null,
  posted_at timestamptz,
  scraped_at timestamptz not null,
  created_at timestamptz not null,
  updated_at timestamptz not null,
  responsibilities text[],
  required_experience text[],
  link_status text,
  link_checked_at timestamptz,
  link_http_status integer,
  link_health_reason text
);
insert into public.jobs
select md5(n::text)::uuid, 'fixture', 'https://example.test/jobs/' || n,
  case when n % 17 = 0 then '00000000-0000-0000-0000-000000000002'::uuid
       when n % 13 = 0 then '00000000-0000-0000-0000-000000000001'::uuid end,
  'Company ' || (n % 100), 'Program Manager ' || n, 'Denver', 'remote',
  'full_time', '$100000', 'Operations', repeat(md5(n::text) || ' ', 20),
  '2026-12-01'::timestamptz,
  '2026-12-01'::timestamptz + (n / 5) * interval '1 second',
  '2026-12-01'::timestamptz, '2026-12-01'::timestamptz,
  array['Manage programs'], array['Program experience'], 'healthy', null, null, null
from generate_series(1, 150000) n;
analyze public.jobs;
SQL

# These are the production projection, owner predicate, mixed-direction ordering,
# page size, and deepest production offset. Equal timestamps exercise the id tie-break.
PROJECTION="id,source,source_url,owner_user_id,company_name,title,location,remote_type,employment_type,compensation_text,department,description,posted_at,scraped_at,created_at,updated_at,responsibilities,required_experience,link_status,link_checked_at,link_http_status,link_health_reason"
PREDICATE="owner_user_id is null or owner_user_id = '00000000-0000-0000-0000-000000000001'::uuid"
snapshot() {
  local label="$1"
  "${PSQL[@]}" -At -c "select id from public.jobs where $PREDICATE order by scraped_at desc, id asc limit 10000" >"$TEST_ROOT/$label-ids"
  for offset in 0 9000; do
    "${PSQL[@]}" -At -c "select $PROJECTION from public.jobs where $PREDICATE order by scraped_at desc, id asc limit 1000 offset $offset" >"$TEST_ROOT/$label-page-$offset"
  done
}
snapshot before

# psql autocommit is deliberate: CREATE INDEX CONCURRENTLY cannot run in BEGIN.
"${PSQL[@]}" -f "$MIGRATION" >/dev/null
"${PSQL[@]}" -f "$MIGRATION" >/dev/null
snapshot after
cmp "$TEST_ROOT/before-ids" "$TEST_ROOT/after-ids"
for offset in 0 9000; do
  cmp "$TEST_ROOT/before-page-$offset" "$TEST_ROOT/after-page-$offset"
  "${PSQL[@]}" -At -c "explain (analyze, buffers, format json) select $PROJECTION from public.jobs where $PREDICATE order by scraped_at desc, id asc limit 1000 offset $offset" >"$TEST_ROOT/plan-$offset.json"
done

"${PSQL[@]}" <<'SQL' >/dev/null
do $$
declare
  v_index_count integer;
  v_pool_count integer;
  v_current_count integer;
  v_foreign_count integer;
begin
  select count(*) into v_index_count from pg_index i
  join pg_class c on c.oid = i.indexrelid
  where c.relname = 'jobs_scan_pool_order_idx' and i.indisvalid and i.indisready
    and pg_get_indexdef(i.indexrelid) like '%USING btree (scraped_at DESC, id)%';
  if v_index_count <> 1 then raise exception 'expected one valid, ready ordered index'; end if;
  if (select count(*) from public.jobs) <> 150000 then raise exception 'fixture rows changed'; end if;
  select count(*),
    count(*) filter (where owner_user_id = '00000000-0000-0000-0000-000000000001'::uuid),
    count(*) filter (where owner_user_id = '00000000-0000-0000-0000-000000000002'::uuid)
  into v_pool_count, v_current_count, v_foreign_count
  from (select id, owner_user_id from public.jobs
    where owner_user_id is null or owner_user_id = '00000000-0000-0000-0000-000000000001'::uuid
    order by scraped_at desc, id asc limit 10000) pool;
  if v_pool_count <> 10000 or v_current_count = 0 or v_current_count = 10000 or v_foreign_count <> 0 then
    raise exception 'shared/current-user pool or foreign-user exclusion changed';
  end if;
end $$;
SQL

node - "$TEST_ROOT" <<'JS'
const assert = require('node:assert/strict');
const fs = require('node:fs');
const root = process.argv[2];
assert.equal(fs.readFileSync(`${root}/after-ids`, 'utf8').trim().split('\n').length, 10000);
for (const offset of [0, 9000]) {
  const plan = JSON.parse(fs.readFileSync(`${root}/plan-${offset}.json`, 'utf8'))[0].Plan;
  const nodes = [];
  function walk(node) { nodes.push(node); for (const child of node.Plans ?? []) walk(child); }
  walk(plan);
  assert(nodes.some(node => node['Index Name'] === 'jobs_scan_pool_order_idx'), `offset ${offset}: ordered index unused`);
  assert(!nodes.some(node => /Sort/.test(node['Node Type'])), `offset ${offset}: explicit sort remains`);
}
JS
echo "jobs scan pool index migration: passed (150000 rows, idempotency, private exclusion, identical ordered 10000 IDs/pages, ordered index plans at offsets 0/9000)"
