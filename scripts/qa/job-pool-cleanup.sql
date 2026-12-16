-- ONE-OFF PRODUCTION DELETION. Do not run without the completed backup and the
-- exact deletion approval. These reviewed values deliberately reject drift.
-- Age is a retention choice, not a claim that the source posting is closed.
-- Ordinary reads continue while history/ingestion writes pause for this short
-- transaction. Lock acquisition fails after 2 seconds; each statement has a
-- 30-second budget. Any failed assertion aborts and rolls back the deletion.
-- This does not run VACUUM, install a function, or schedule recurring retention.

begin;
set local lock_timeout = '2s';
set local statement_timeout = '30s';
set local idle_in_transaction_session_timeout = '10s';
set local timezone = 'UTC';

do $cleanup$
declare
  reviewed_cutoff constant timestamptz := '2026-11-16T15:18:11.798Z';
  reviewed_candidate_count constant bigint := 40863;
  reviewed_candidate_hash constant text := 'a5398a89fc1306460b094fb59502f79b';
  reviewed_pool_hash constant text := '2a774baa6a7a18f758bf77236021f7e7';
  reviewed_private_count constant bigint := 20;
  reviewed_private_hash constant text := '9ad362fa65d2807977a0add223131696';
  reviewed_total_count constant bigint := 63160;
  reviewed_archive_old_count constant bigint := 45642;
  -- DRAFT: root fills these only after verifying the completed local archive.
  verified_archive_old_hash constant text := null;
  verified_archive_rows_hash constant text := null;
  verified_backup_started_at constant timestamptz := null;
  history_tables constant text[] := array[
    'saved_jobs','pursuits','contact_suggestions','job_scan_results',
    'job_match_feedback','usage_ledger','provider_usage_events',
    'job_link_extraction_claims','job_scan_runs','job_scan_run_results',
    'job_search_application_actions','job_search_contacts',
    'job_search_cover_letters','job_search_match_decisions',
    'job_search_match_feedback','job_search_outreach_messages','job_search_remote_notes'
  ];
  table_name text;
  candidate_ids uuid[];
  referenced_job_ids uuid[];
  candidate_count bigint;
  candidate_hash text;
  total_before bigint;
  private_count bigint;
  private_hash text;
  private_rows_before text;
  private_rows_after text;
  pool_hash_before text;
  pool_hash_after text;
  history_before jsonb := '{}';
  history_after jsonb := '{}';
  row_count_value bigint;
  row_hash_value text;
  deleted_count bigint;
  deleted_hash text;
  remaining_count bigint;
  archive_old_count bigint;
  archive_old_hash text;
  archive_rows_hash text;
begin
  if verified_archive_old_hash is null or verified_archive_old_hash !~ '^[0-9a-f]{32}$'
    or verified_archive_rows_hash is null or verified_archive_rows_hash !~ '^[0-9a-f]{32}$'
    or verified_backup_started_at is null or verified_backup_started_at > transaction_timestamp()
  then raise exception 'cleanup_aborted: completed archive identity has not been verified'; end if;
  -- Fixed order prevents writers from changing jobs, direct references, JSON
  -- snapshots, or non-FK diagnostics between the recheck and DELETE.
  lock table public.jobs,
    public.saved_jobs,public.pursuits,public.contact_suggestions,
    public.job_scan_results,public.job_match_feedback,public.usage_ledger,
    public.provider_usage_events,public.job_link_extraction_claims,
    public.job_scan_runs,public.job_scan_run_results,
    public.job_search_application_actions,public.job_search_contacts,
    public.job_search_cover_letters,public.job_search_match_decisions,
    public.job_search_match_feedback,public.job_search_outreach_messages,
    public.job_search_remote_notes in share row exclusive mode;

  if (select relkind <> 'r' from pg_class where oid='public.jobs'::regclass)
    or exists (select 1 from pg_inherits where inhparent='public.jobs'::regclass)
  then raise exception 'cleanup_aborted: unexpected jobs inheritance or partitioning'; end if;

  -- Match the deployed eight single-column jobs FKs, including delete actions.
  -- An additional relation, composite key, or changed action is a new review.
  if (select count(*) from pg_constraint where contype='f'
      and confrelid='public.jobs'::regclass) <> 8
    or exists (
      select 1
      from pg_constraint constraint_row
      join pg_class relation on relation.oid=constraint_row.conrelid
      join pg_namespace namespace on namespace.oid=relation.relnamespace
      where constraint_row.contype='f' and constraint_row.confrelid='public.jobs'::regclass
        and not (
          namespace.nspname='public'
          and cardinality(constraint_row.conkey)=1
          and cardinality(constraint_row.confkey)=1
          and (select attname from pg_attribute where attrelid='public.jobs'::regclass
            and attnum=constraint_row.confkey[1])='id'
          and (relation.relname,
            (select attname from pg_attribute where attrelid=relation.oid
              and attnum=constraint_row.conkey[1]),constraint_row.confdeltype::text)
            in (('saved_jobs','job_id','c'),('pursuits','job_id','n'),
              ('contact_suggestions','job_id','c'),('job_scan_results','job_id','c'),
              ('job_match_feedback','job_id','n'),('usage_ledger','related_job_id','n'),
              ('provider_usage_events','job_id','n'),('job_link_extraction_claims','job_id','n'))
        )
    ) then raise exception 'cleanup_aborted: jobs foreign-key inventory changed'; end if;

  if exists (select 1 from pg_trigger where tgrelid='public.jobs'::regclass
      and not tgisinternal and (tgtype::integer & 8)=8)
  then raise exception 'cleanup_aborted: unexpected custom jobs DELETE trigger'; end if;

  -- The non-FK references were inventoried separately. A new stored identifier
  -- column must not be silently ignored merely because it has no foreign key.
  if exists (
    select 1 from information_schema.columns column_row
    join pg_namespace namespace on namespace.nspname=column_row.table_schema
    join pg_class relation on relation.relnamespace=namespace.oid
      and relation.relname=column_row.table_name and relation.relkind in ('r','p','m','f')
    where column_row.table_schema='public'
      and column_row.column_name in ('job_id','related_job_id','job_snapshot')
      and (column_row.table_name,column_row.column_name) not in (
        ('saved_jobs','job_id'),('pursuits','job_id'),('pursuits','job_snapshot'),
        ('contact_suggestions','job_id'),('job_scan_results','job_id'),
        ('job_match_feedback','job_id'),('job_match_feedback','job_snapshot'),
        ('usage_ledger','related_job_id'),('provider_usage_events','job_id'),
        ('job_link_extraction_claims','job_id'),('job_scan_run_results','job_id'),
        ('job_search_application_actions','job_id'),('job_search_contacts','job_id'),
        ('job_search_cover_letters','job_id'),('job_search_match_decisions','job_id'),
        ('job_search_match_feedback','job_id'),('job_search_outreach_messages','job_id'),
        ('job_search_remote_notes','job_id')
      )
  ) then raise exception 'cleanup_aborted: unreviewed stored job-reference column'; end if;

  select count(*) into total_before from public.jobs;
  select count(*),md5(coalesce(string_agg(id::text,',' order by id),'')),
    md5(coalesce(string_agg(md5(to_jsonb(job)::text),',' order by id),''))
    into private_count,private_hash,private_rows_before
  from public.jobs job where owner_user_id is not null;
  select md5(coalesce(string_agg(id::text,',' order by scraped_at desc,id asc),''))
    into pool_hash_before
  from (select id,scraped_at from public.jobs where owner_user_id is null
    order by scraped_at desc,id asc limit 10000) pool;
  if total_before <> reviewed_total_count
    or private_count <> reviewed_private_count or private_hash <> reviewed_private_hash
    or pool_hash_before <> reviewed_pool_hash
  then raise exception 'cleanup_aborted: reviewed total/private/current-pool snapshot changed'; end if;
  select count(*),md5(coalesce(string_agg(id::text,',' order by id),'')),
    md5(coalesce(string_agg(md5(to_jsonb(job)::text),',' order by id),''))
    into archive_old_count,archive_old_hash,archive_rows_hash from public.jobs job
  where owner_user_id is null and scraped_at < reviewed_cutoff;
  if archive_old_count <> reviewed_archive_old_count or archive_old_hash <> verified_archive_old_hash
  then raise exception 'cleanup_aborted: archived old-shared ID set changed'; end if;
  if archive_rows_hash <> verified_archive_rows_hash
  then raise exception 'cleanup_aborted: archived old-shared row content changed'; end if;

  foreach table_name in array history_tables loop
    execute format(
      'select count(*),md5(coalesce(string_agg(row_hash,'','' order by row_hash),'''')) '
      'from (select md5(to_jsonb(history_row)::text) as row_hash from public.%I history_row) rows_to_hash',
      table_name) into row_count_value,row_hash_value;
    history_before := history_before || jsonb_build_object(table_name,
      jsonb_build_object('count',row_count_value,'hash',row_hash_value));
  end loop;

  -- This is the reviewed preflight protection set plus seven legacy text-ID
  -- tables (their production UUID overlap was zero at review time).
  with references_to_keep(job_key) as materialized (
    select job_id::text from public.saved_jobs
    union all select job_id::text from public.pursuits
    union all select job_id::text from public.contact_suggestions
    union all select job_id::text from public.job_scan_results
    union all select job_id::text from public.job_match_feedback
    union all select related_job_id::text from public.usage_ledger
    union all select job_id::text from public.provider_usage_events
    union all select job_id::text from public.job_link_extraction_claims
    union all select job_id::text from public.job_scan_run_results
    union all select job_snapshot->>'jobId' from public.pursuits
    union all select job_snapshot->>'id' from public.pursuits
    union all select job_snapshot->>'id' from public.job_match_feedback
    union all select job_snapshot->>'jobId' from public.job_match_feedback
    union all select job_id from public.job_search_application_actions
    union all select job_id from public.job_search_contacts
    union all select job_id from public.job_search_cover_letters
    union all select job_id from public.job_search_match_decisions
    union all select job_id from public.job_search_match_feedback
    union all select job_id from public.job_search_outreach_messages
    union all select job_id from public.job_search_remote_notes
  ), referenced_ids as materialized (
    select distinct job_key from references_to_keep where job_key is not null
  ), current_shared_pool as materialized (
    select id,scraped_at from public.jobs where owner_user_id is null
    order by scraped_at desc,id asc limit 10000
  ), classified as materialized (
    select job.id,job.owner_user_id,job.scraped_at,
      refs.job_key is not null as has_reference,pool.id is not null as in_current_pool
    from public.jobs job
    left join referenced_ids refs on refs.job_key=job.id::text
    left join current_shared_pool pool on pool.id=job.id
  ), candidates as materialized (
    select id from classified where owner_user_id is null
      and scraped_at < reviewed_cutoff and not has_reference and not in_current_pool
  )
  select (select array_agg(id order by id) from candidates),
    (select count(*) from candidates),
    (select md5(coalesce(string_agg(id::text,',' order by id),'')) from candidates),
    (select coalesce(array_agg(id order by id),'{}'::uuid[]) from classified where has_reference)
    into candidate_ids,candidate_count,candidate_hash,referenced_job_ids;

  if candidate_count <> reviewed_candidate_count or candidate_hash <> reviewed_candidate_hash
  then raise exception 'cleanup_aborted: reviewed candidate count or fingerprint changed'; end if;
  if exists (select 1 from public.jobs where id=any(candidate_ids)
    and (updated_at is null or updated_at > verified_backup_started_at))
  then raise exception 'cleanup_aborted: candidate changed after backup started'; end if;

  with deleted as (
    delete from public.jobs job using unnest(candidate_ids) approved(id)
    where job.id=approved.id returning job.id
  )
  select count(*),md5(coalesce(string_agg(id::text,',' order by id),''))
    into deleted_count,deleted_hash from deleted;
  if deleted_count <> reviewed_candidate_count or deleted_hash <> reviewed_candidate_hash
  then raise exception 'cleanup_aborted: deletion did not match the approved set'; end if;

  select count(*) into remaining_count from public.jobs;
  select count(*),md5(coalesce(string_agg(id::text,',' order by id),'')),
    md5(coalesce(string_agg(md5(to_jsonb(job)::text),',' order by id),''))
    into private_count,private_hash,private_rows_after
  from public.jobs job where owner_user_id is not null;
  select md5(coalesce(string_agg(id::text,',' order by scraped_at desc,id asc),''))
    into pool_hash_after
  from (select id,scraped_at from public.jobs where owner_user_id is null
    order by scraped_at desc,id asc limit 10000) pool;
  foreach table_name in array history_tables loop
    execute format(
      'select count(*),md5(coalesce(string_agg(row_hash,'','' order by row_hash),'''')) '
      'from (select md5(to_jsonb(history_row)::text) as row_hash from public.%I history_row) rows_to_hash',
      table_name) into row_count_value,row_hash_value;
    history_after := history_after || jsonb_build_object(table_name,
      jsonb_build_object('count',row_count_value,'hash',row_hash_value));
  end loop;
  if total_before-remaining_count <> deleted_count
    or private_count <> reviewed_private_count or private_hash <> reviewed_private_hash
    or private_rows_before <> private_rows_after or pool_hash_before <> pool_hash_after
    or history_before <> history_after
    or (select count(*) from public.jobs where id=any(referenced_job_ids)) <> cardinality(referenced_job_ids)
    or exists (select 1 from public.jobs where id=any(candidate_ids))
  then raise exception 'cleanup_aborted: post-delete preservation assertion failed'; end if;

  create temp table job_pool_cleanup_result (
    deleted_jobs bigint,remaining_jobs bigint,deleted_id_fingerprint text,
    private_jobs_preserved bigint,shared_pool_preserved boolean,history_preserved boolean
  ) on commit preserve rows;
  insert into job_pool_cleanup_result values
    (deleted_count,remaining_count,deleted_hash,private_count,true,true);
end
$cleanup$;

commit;
select * from pg_temp.job_pool_cleanup_result;
