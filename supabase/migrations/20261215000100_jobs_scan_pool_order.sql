-- Run this single statement outside a transaction. Concurrent construction keeps
-- source ingestion available while the index is built on an existing jobs pool.
-- The mixed-direction order exactly matches the public scan's paginated read;
-- owner filtering, candidate limits, and matching behavior remain unchanged.
-- Before retrying a canceled build, check pg_index.indisvalid: IF NOT EXISTS
-- does not repair an invalid index left behind by concurrent construction.
create index concurrently if not exists jobs_scan_pool_order_idx
  on public.jobs (scraped_at desc, id asc);
