-- READ ONLY. Review every result set before preparing a separately approved deletion.
-- Age means last ingested, not confirmed closed. Source caps, partial pages, and
-- fetch failures can leave open jobs unrefreshed. No production data changes here.

-- 1. Inspect actual deployed foreign keys, including references absent from the
-- repository. Any REVIEW_UNCOVERED entry requires updating the protection query.
with covered(table_name, column_name) as (values
  ('saved_jobs', 'job_id'), ('pursuits', 'job_id'),
  ('contact_suggestions', 'job_id'), ('job_scan_results', 'job_id'),
  ('job_match_feedback', 'job_id'), ('usage_ledger', 'related_job_id'),
  ('provider_usage_events', 'job_id'), ('job_link_extraction_claims', 'job_id')
)
select ns.nspname as referencing_schema, relation.relname as referencing_table,
  attribute.attname as referencing_column, constraint_row.conname,
  pg_get_constraintdef(constraint_row.oid) as definition,
  case when ns.nspname = 'public' and covered.table_name is not null
    and cardinality(constraint_row.conkey) = 1 then 'covered'
    else 'REVIEW_UNCOVERED' end as protection_status
from pg_constraint constraint_row
join pg_class relation on relation.oid = constraint_row.conrelid
join pg_namespace ns on ns.oid = relation.relnamespace
cross join lateral unnest(constraint_row.conkey) as key(attnum)
join pg_attribute attribute on attribute.attrelid = relation.oid and attribute.attnum = key.attnum
left join covered on covered.table_name = relation.relname and covered.column_name = attribute.attname
where constraint_row.contype = 'f' and constraint_row.confrelid = 'public.jobs'::regclass
order by referencing_schema, referencing_table, referencing_column;

-- 2. Inspect direct identifiers and JSON snapshot columns, including immutable
-- job_scan_run_results.job_id, which intentionally has no jobs foreign key.
select table_name, column_name, data_type
from information_schema.columns
where table_schema = 'public'
  and (column_name in ('job_id', 'related_job_id', 'job_snapshot')
    or (data_type in ('json', 'jsonb') and table_name in (
      'pursuits', 'pursuit_events', 'job_match_feedback',
      'provider_usage_events', 'job_scan_results', 'job_scan_run_results'
    )))
order by table_name, ordinal_position;

-- Installed extensions are inventory only. No extension is installed and no
-- pgstattuple/heap/TOAST bloat measurement is inferred from these size counters.
select extname, extversion, extnamespace::regnamespace::text as extension_schema
from pg_extension order by extname;

select pg_size_pretty(pg_database_size(current_database())) as database_size,
  pg_size_pretty(pg_relation_size('public.jobs')) as jobs_main_heap,
  pg_size_pretty(pg_table_size('public.jobs')) as jobs_table_including_toast,
  pg_size_pretty(pg_indexes_size('public.jobs')) as jobs_indexes,
  pg_size_pretty(pg_total_relation_size('public.jobs')) as jobs_total;

select n_live_tup, n_dead_tup, n_tup_ins, n_tup_upd, n_tup_del,
  last_vacuum, last_autovacuum, last_analyze, last_autoanalyze
from pg_stat_user_tables where relid = 'public.jobs'::regclass;

-- 3. Threshold comparison. Protect ALL statuses of user activity/history, not
-- just active matches: deleting dismissed rows would erase persistent Skip memory.
-- JSON snapshots support both recorded id shapes without casting untrusted text.
-- The shared latest-10k prefix is a superset of the shared portion of every
-- user's current combined shared/private latest-10k pool. Preserve the prefix
-- exactly, including gone rows, because production filters gone AFTER its cap.
-- Keeping this prefix and every private row preserves current scan candidate
-- inputs; future source refreshes are a separate lifecycle/retention decision.
with references_to_keep(job_key, reason) as materialized (
  select job_id::text, 'saved_jobs.job_id' from public.saved_jobs
  union all select job_id::text, 'pursuits.job_id' from public.pursuits
  union all select job_id::text, 'contact_suggestions.job_id' from public.contact_suggestions
  union all select job_id::text, 'job_scan_results.job_id (all statuses)' from public.job_scan_results
  union all select job_id::text, 'job_match_feedback.job_id' from public.job_match_feedback
  union all select related_job_id::text, 'usage_ledger.related_job_id' from public.usage_ledger
  union all select job_id::text, 'provider_usage_events.job_id' from public.provider_usage_events
  union all select job_id::text, 'job_link_extraction_claims.job_id' from public.job_link_extraction_claims
  union all select job_id::text, 'job_scan_run_results.job_id (selected and cutoff)' from public.job_scan_run_results
  union all select job_snapshot ->> 'jobId', 'pursuits.job_snapshot.jobId' from public.pursuits
  union all select job_snapshot ->> 'id', 'pursuits.job_snapshot.id' from public.pursuits
  union all select job_snapshot ->> 'id', 'job_match_feedback.job_snapshot.id' from public.job_match_feedback
  union all select job_snapshot ->> 'jobId', 'job_match_feedback.job_snapshot.jobId' from public.job_match_feedback
), referenced_ids as materialized (
  select distinct job_key from references_to_keep where job_key is not null
), current_shared_pool as materialized (
  select id, scraped_at from public.jobs where owner_user_id is null
  order by scraped_at desc, id asc limit 10000
), classified as materialized (
  select job.id, job.source, job.owner_user_id, job.scraped_at,
    pg_column_size(job.description)::bigint as description_storage_bytes,
    refs.job_key is not null as has_reference,
    pool.id is not null as in_current_pool
  from public.jobs job
  left join referenced_ids refs on refs.job_key = job.id::text
  left join current_shared_pool pool on pool.id = job.id
), thresholds(days) as (values (30), (60), (90)), comparisons as (
  select threshold.days, job.source,
    count(*) as old_shared_rows,
    count(*) filter (where job.has_reference) as protected_reference_rows,
    count(*) filter (where not job.has_reference and job.in_current_pool) as protected_pool_only_rows,
    count(*) filter (where not job.has_reference and not job.in_current_pool) as candidate_rows,
    coalesce(sum(job.description_storage_bytes)
      filter (where not job.has_reference and not job.in_current_pool), 0) as candidate_description_storage_bytes,
    md5(coalesce(string_agg(job.id::text, ',' order by job.id)
      filter (where not job.has_reference and not job.in_current_pool), '')) as candidate_id_fingerprint,
    grouping(job.source) as is_total
  from classified job cross join thresholds threshold
  where job.owner_user_id is null
    and job.scraped_at < statement_timestamp() - make_interval(days => threshold.days)
  group by grouping sets ((threshold.days), (threshold.days, job.source))
)
select 'threshold' as report, days as retention_days,
  case when is_total = 1 then '(all shared sources)' else source end as source_or_reference,
  old_shared_rows, protected_reference_rows, protected_pool_only_rows, candidate_rows,
  candidate_description_storage_bytes, candidate_id_fingerprint
from comparisons
union all
select 'reference', null, refs.reason, null, count(distinct job.id), null, null, null, null
from references_to_keep refs join public.jobs job on job.id::text = refs.job_key
group by refs.reason
union all
select 'private_guard', null, '(every private job)', null, count(*), null, null, null, null
from classified where owner_user_id is not null
union all
select 'shared_pool_guard', null, '(current shared candidate prefix)', null, count(*), null, null, null,
  md5(coalesce(string_agg(id::text, ',' order by scraped_at desc, id asc), ''))
from current_shared_pool
order by report, retention_days nulls last, source_or_reference;

-- Candidate ID fingerprints and pool fingerprints describe this read snapshot;
-- rerun immediately before any separately reviewed mutation to detect drift.
-- candidate_description_storage_bytes sums pg_column_size(description) directly
-- on stored table values before materialization. It includes stored compression,
-- excludes other columns/indexes/TOAST overhead, and is NOT physical freed space.
-- No physical reclaimed-byte estimate: row age, dead-tuple count, and total
-- relation size cannot establish exact reusable/reclaimable heap or TOAST bytes.
