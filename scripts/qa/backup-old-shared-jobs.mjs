#!/usr/bin/env node

// Read-only recovery export. This script never writes to production.
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { mkdir, open, writeFile } from "node:fs/promises";
import path from "node:path";

const cutoff = process.env.JOB_POOL_BACKUP_CUTOFF;
assert(cutoff && Number.isFinite(Date.parse(cutoff)), "Set JOB_POOL_BACKUP_CUTOFF to a fixed timestamp");
const base = (process.env.SUPABASE_URL || process.env.NEXT_PUBLIC_SUPABASE_URL || "").replace(/\/$/, "");
assert(new URL(base).hostname === "ngftlvlslhjsyjcbuuwv.supabase.co", "Unexpected production project");
const key = process.env.SUPABASE_SERVICE_ROLE_KEY;
assert(key, "Missing service-role key");
const startedAt = new Date().toISOString();
const PAGE_SIZE = 100;
const directory = path.resolve("local-artifacts", "job-pool-cleanup", `backup-${Date.now()}`);
await mkdir(directory, { recursive: true, mode: 0o700 });
const dataPath = path.join(directory, "old-shared-jobs.jsonl");
const output = await open(dataPath, "wx", 0o600);
const headers = { apikey: key, Authorization: `Bearer ${key}`, Prefer: "count=exact" };
const hash = createHash("sha256");
let count = 0;
let bytes = 0;
let lastId;

function url(extra = {}) {
  return `${base}/rest/v1/jobs?${new URLSearchParams({
    select: "*", owner_user_id: "is.null", scraped_at: `lt.${cutoff}`,
    order: "id.asc", limit: String(PAGE_SIZE), ...extra,
  })}`;
}

async function exactCount() {
  for (let attempt = 0; attempt < 4; attempt += 1) {
    const response = await fetch(url({ select: "id", limit: "1" }), {
      headers, signal: AbortSignal.timeout(60000),
    });
    const detail = await response.text();
    if (response.ok) {
      const total = Number(response.headers.get("content-range")?.split("/")[1]);
      assert(Number.isSafeInteger(total) && total >= 0, "Count response omitted exact total");
      return total;
    }
    assert(response.status >= 500 && attempt < 3,
      `Count failed: HTTP ${response.status}: ${detail.slice(0, 400)}`);
    await new Promise((resolve) => setTimeout(resolve, (attempt + 1) * 1000));
  }
}

let expectedCount;
let manifest;
try {
  expectedCount = await exactCount();
  while (true) {
    let rows;
    for (let attempt = 0; attempt < 4; attempt += 1) {
      const response = await fetch(url(lastId ? { id: `gt.${lastId}` } : {}), {
        headers: { apikey: key, Authorization: `Bearer ${key}` },
        signal: AbortSignal.timeout(60000),
      });
      if (response.ok) {
        rows = await response.json();
        break;
      }
      const detail = (await response.text()).slice(0, 400);
      assert(response.status >= 500 && attempt < 3,
        `Export failed: HTTP ${response.status}: ${detail}`);
      await new Promise((resolve) => setTimeout(resolve, (attempt + 1) * 1000));
    }
    assert(Array.isArray(rows), "Export returned no row array");
    for (const row of rows) {
      assert(row.owner_user_id === null, "Export included a private job");
      assert(Date.parse(row.scraped_at) < Date.parse(cutoff), "Export included a recent job");
      assert(/^[0-9a-f-]{36}$/.test(row.id), "Export returned an invalid job id");
      assert(!lastId || row.id > lastId, "Export ordering repeated or skipped backwards");
      const line = `${JSON.stringify(row)}\n`;
      await output.writeFile(line);
      hash.update(line);
      bytes += Buffer.byteLength(line);
      count += 1;
      lastId = row.id;
    }
    if (count % 5000 === 0) console.log(JSON.stringify({ progressRows: count, expectedCount, bytes }));
    if (rows.length < PAGE_SIZE) break;
  }
  await output.sync();
  const afterCount = await exactCount();
  assert(count === expectedCount && afterCount === expectedCount,
    `Old shared pool changed during export: before=${expectedCount}, exported=${count}, after=${afterCount}`);
  manifest = {
    status: "complete", project: new URL(base).hostname.split(".")[0],
    startedAt, completedAt: new Date().toISOString(), cutoff,
    expectedCount, count, bytes, sha256: hash.digest("hex"), lastId,
    file: dataPath,
    scope: "All shared jobs older than cutoff, including protected rows. This export is not deletion authorization.",
  };
} catch (error) {
  manifest = { status: "incomplete", startedAt, cutoff, count, bytes, file: dataPath,
    message: error instanceof Error ? error.message : String(error) };
  process.exitCode = 1;
} finally {
  await output.close();
}
await writeFile(path.join(directory, "manifest.json"), `${JSON.stringify(manifest, null, 2)}\n`, { mode: 0o600 });
console.log(JSON.stringify(manifest, null, 2));
