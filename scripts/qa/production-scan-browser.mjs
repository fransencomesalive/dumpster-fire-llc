#!/usr/bin/env node

// This check intentionally mutates production with a disposable account. It uses
// the service-role Auth and REST APIs only, so it does not depend on a rotating
// Supabase Management API token. The confirmation variable below is fail-closed.

import { randomBytes, randomUUID } from "node:crypto";
import { chromium } from "playwright-core";
import { createRestProfileSeeder } from "./lib/seed-complete-profile.mjs";

if (process.env.PRODUCTION_SCAN_QA_CONFIRM !== "yes") {
  throw new Error(
    "Refusing to create a disposable production account. Set PRODUCTION_SCAN_QA_CONFIRM=yes.",
  );
}

const APP_URL = (
  process.env.PRODUCTION_APP_URL
  ?? "https://www.thejobmarketisadumpsterfire.com"
).replace(/\/$/, "");
const CHROME_EXECUTABLE = process.env.CHROME_EXECUTABLE
  ?? "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome";
const VIEWPORT_WIDTH = Number(process.env.PRODUCTION_SCAN_QA_WIDTH ?? 1280);
const VIEWPORT_HEIGHT = Number(process.env.PRODUCTION_SCAN_QA_HEIGHT ?? 900);

function required(name, fallback) {
  const value = process.env[name]?.trim()
    || (fallback ? process.env[fallback]?.trim() : "");
  if (!value) {
    throw new Error(`Missing ${name}${fallback ? ` or ${fallback}` : ""}`);
  }
  return value;
}

const supabaseUrl = required("SUPABASE_URL", "NEXT_PUBLIC_SUPABASE_URL")
  .replace(/\/$/, "");
const serviceRoleKey = required("SUPABASE_SERVICE_ROLE_KEY");
const expectedDeployment = process.env.PRODUCTION_DEPLOYMENT_ID?.trim() || null;
const expectedCommit = process.env.PRODUCTION_COMMIT_SHA?.trim() || null;
const SCAN_TIMEOUT_MS = 210000;

function expect(condition, message) {
  if (!condition) throw new Error(message);
}

async function responseJson(response, label) {
  const text = await response.text();
  let body = null;
  try {
    body = text ? JSON.parse(text) : null;
  } catch {}
  if (!response.ok) {
    throw new Error(`${label} failed with HTTP ${response.status}: ${text.slice(0, 500)}`);
  }
  return body;
}

async function rest(path, { method = "GET", body } = {}, label = path) {
  const response = await fetch(`${supabaseUrl}/rest/v1/${path}`, {
    method,
    headers: {
      apikey: serviceRoleKey,
      Authorization: `Bearer ${serviceRoleKey}`,
      "Content-Type": "application/json",
      Prefer: "return=representation",
    },
    ...(body === undefined ? {} : { body: JSON.stringify(body) }),
  });
  return responseJson(response, label);
}

async function createQaUser(email, password) {
  const response = await fetch(`${supabaseUrl}/auth/v1/admin/users`, {
    method: "POST",
    headers: {
      apikey: serviceRoleKey,
      Authorization: `Bearer ${serviceRoleKey}`,
      "Content-Type": "application/json",
    },
    body: JSON.stringify({
      email,
      password,
      email_confirm: true,
      user_metadata: { qa_scope: "production_scan_browser" },
    }),
  });
  const body = await responseJson(response, "Disposable scan QA user creation");
  expect(typeof body?.id === "string", "Disposable scan QA user creation returned no id");
  return body.id;
}

async function deleteQaUser(userId) {
  const response = await fetch(`${supabaseUrl}/auth/v1/admin/users/${userId}`, {
    method: "DELETE",
    headers: {
      apikey: serviceRoleKey,
      Authorization: `Bearer ${serviceRoleKey}`,
    },
  });
  await responseJson(response, "Disposable scan QA user deletion");
}

async function renderedPersistedJobs(page, jobIds) {
  const rendered = await page.waitForFunction((expectedIds) => {
    const prefix = "job-feedback-";
    const ids = [...document.querySelectorAll('article[aria-hidden="false"] button[aria-controls]')]
      .filter((button) => button.getAttribute("aria-controls").startsWith(prefix))
      .filter((button) => {
        const article = button.closest("article");
        const box = article.getBoundingClientRect();
        const style = window.getComputedStyle(article);
        return box.width > 0 && box.height > 0 && style.visibility === "visible";
      })
      .map((button) => button.getAttribute("aria-controls").slice(prefix.length));
    return ids.length === expectedIds.length && expectedIds.every((id) => ids.includes(id))
      ? ids : false;
  }, jobIds, { timeout: 20000 });
  return rendered.jsonValue();
}

const seedCompleteProfile = createRestProfileSeeder({ rest });

const suffix = `${Date.now()}-${randomBytes(4).toString("hex")}`;
const email = `scan-browser-qa-${suffix}@example.invalid`;
const password = randomBytes(30).toString("base64url");
const ids = {
  profileId: randomUUID(),
  roleTrackId: randomUUID(),
  resumeId: randomUUID(),
  workExampleId: randomUUID(),
  skillId: randomUUID(),
};
let userId;
let browser;
let failure;
let cleanup = null;
let runResult = null;
let scanRun = null;
const evidence = {
  deployment: null,
  headerDeployment: null,
  requests: [],
  responses: [],
  consoleErrors: [],
  pageErrors: [],
};

try {
  userId = await createQaUser(email, password);
  await seedCompleteProfile({ userId, email, ...ids });

  const before = await rest(
    `job_scan_results?user_id=eq.${userId}&select=id`,
    {},
    "Pre-scan result count",
  );
  expect(before.length === 0, "QA account did not start with zero scan results");

  browser = await chromium.launch({
    headless: true,
    executablePath: CHROME_EXECUTABLE,
  });
  const context = await browser.newContext({
    viewport: { width: VIEWPORT_WIDTH, height: VIEWPORT_HEIGHT },
  });
  const page = await context.newPage();

  page.on("request", (request) => {
    if (new URL(request.url()).pathname === "/api/jobs/scan") {
      evidence.requests.push({ method: request.method(), url: request.url() });
    }
  });
  page.on("response", async (response) => {
    if (new URL(response.url()).pathname !== "/api/jobs/scan") return;
    let body = null;
    try {
      body = await response.json();
    } catch {}
    evidence.responses.push({
      status: response.status(),
      jobs: Array.isArray(body?.jobs) ? body.jobs.length : null,
      totalJobs: body?.summary?.totalJobs ?? null,
      scanRunId: body?.scan?.scanRunId ?? null,
      reference: body?.scan?.reference ?? body?.reference ?? null,
      vercelRequestId: response.headers()["x-vercel-id"] ?? null,
    });
  });
  page.on("console", (message) => {
    if (message.type() === "error") evidence.consoleErrors.push(message.text());
  });
  page.on("pageerror", (error) => evidence.pageErrors.push(error.message));

  const onboardingResponse = await page.goto(`${APP_URL}/onboarding`, {
    waitUntil: "networkidle",
  });
  const deploymentLink = onboardingResponse?.headers()["link"] ?? "";
  evidence.headerDeployment = deploymentLink.match(/[?&]dpl=(dpl_[^>;]+)/)?.[1] ?? null;
  if (!evidence.headerDeployment) {
    expect(
      expectedDeployment && expectedCommit,
      "Production response has no deployment header; provide PRODUCTION_DEPLOYMENT_ID and PRODUCTION_COMMIT_SHA for persisted scan-run verification",
    );
  }
  if (expectedDeployment && evidence.headerDeployment) {
    expect(
      evidence.headerDeployment === expectedDeployment,
      `Expected deployment ${expectedDeployment}, received ${evidence.headerDeployment}`,
    );
  }
  await page.locator("#login-email").fill(email);
  await page.locator("#login-pass").fill(password);
  await page.getByRole("button", { name: "Sign in", exact: true }).click();
  await page.waitForFunction(
    () => window.localStorage.getItem("dumpster-fire-public-access-token"),
    null,
    { timeout: 20000 },
  );
  await page.goto(`${APP_URL}/dashboard`, { waitUntil: "networkidle" });

  // Regression condition for the Larissa failure: keep the authoritative
  // Supabase session, remove only the compatibility mirror, then use the real
  // production control. A resilient action must restore the token and proceed.
  await page.evaluate(() => {
    window.localStorage.removeItem("dumpster-fire-public-access-token");
  });

  const runButton = page.getByRole("button", { name: "Run scan", exact: true });
  await runButton.waitFor({ state: "visible", timeout: 20000 });
  await runButton.click();
  await Promise.race([
    page.getByRole("heading", { name: "Scan complete", exact: true })
      .waitFor({ timeout: SCAN_TIMEOUT_MS }),
    page.waitForURL(`${APP_URL}/onboarding`, { timeout: SCAN_TIMEOUT_MS }).then(() => {
      throw new Error(
        "Run scan returned to onboarding before dispatching the production scan request",
      );
    }),
  ]);

  const after = await rest(
    `job_scan_results?user_id=eq.${userId}&status=eq.active&select=id,job_id,scan_context`,
    {},
    "Persisted scan result count",
  );
  const persistedCount = after.length;
  const persistedJobIds = after.map((row) => row.job_id).sort();
  const runs = await rest(
    `job_scan_runs?user_id=eq.${userId}&select=id,user_id,profile_id,deployment_id,source_commit_sha,matcher_version,selected_count`,
    {},
    "Immutable production scan identity",
  );
  expect(runs.length === 1, "Disposable account did not produce exactly one immutable scan run");
  scanRun = runs[0];
  expect(scanRun.user_id === userId && scanRun.profile_id === ids.profileId, "Scan run belongs to a different user/profile");
  expect(scanRun.deployment_id, "Scan run did not record its production deployment");
  expect(scanRun.source_commit_sha, "Scan run did not record its source commit");
  expect(
    scanRun.deployment_id === (expectedDeployment ?? evidence.headerDeployment),
    "Persisted scan deployment did not match the verified production deployment",
  );
  if (expectedCommit) {
    expect(scanRun.source_commit_sha === expectedCommit, "Persisted scan commit did not match the verified production commit");
  }
  evidence.deployment = scanRun.deployment_id;
  expect(scanRun.selected_count === persistedCount, "Scan-run selection count did not match persisted active results");
  expect(after.every((row) => row.scan_context?.scanRunId === scanRun.id), "Persisted results do not reference the same immutable scan run");

  expect(evidence.requests.length === 1, "Run scan did not dispatch exactly one request");
  expect(evidence.requests[0]?.method === "POST", "Run scan did not dispatch POST");
  expect(evidence.responses[0]?.status === 200, "Production scan did not return HTTP 200");
  expect(evidence.responses[0]?.scanRunId === scanRun.id, "Scan response did not identify the persisted scan run");
  expect(persistedCount > 0, "Production scan persisted no active results");
  expect(
    evidence.responses[0]?.totalJobs === persistedCount,
    "Response total did not match persisted active results",
  );
  expect(evidence.consoleErrors.length === 0, "Browser console recorded an error");
  expect(evidence.pageErrors.length === 0, "Browser recorded an uncaught page error");

  await page.getByRole("button", { name: "View matches", exact: true }).click();
  const renderedBeforeReload = await renderedPersistedJobs(page, persistedJobIds);
  await page.reload({ waitUntil: "networkidle" });
  const renderedAfterReload = await renderedPersistedJobs(page, persistedJobIds);
  const bodyText = await page.locator("body").innerText();
  const reloadShowsJobs = new RegExp(`\\b${persistedCount}\\s+active jobs\\b`, "i")
    .test(bodyText);
  expect(reloadShowsJobs, "Reload did not render the persisted active-result count");
  expect(evidence.consoleErrors.length === 0, "Browser console recorded an error after reload");
  expect(evidence.pageErrors.length === 0, "Browser recorded an uncaught page error after reload");

  runResult = {
    account: email,
    userId,
    profileId: ids.profileId,
    scanRunId: scanRun.id,
    commit: scanRun.source_commit_sha,
    appUrl: APP_URL,
    deployment: evidence.deployment,
    viewport: { width: VIEWPORT_WIDTH, height: VIEWPORT_HEIGHT },
    startedWithResults: 0,
    persistedCount,
    persistedJobIds,
    selectedCount: scanRun.selected_count,
    renderedBeforeReload,
    renderedAfterReload,
    reloadShowsJobs,
  };
} catch (error) {
  failure = error;
} finally {
  if (browser) await browser.close().catch(() => undefined);
  if (userId) {
    try {
      // Discover every run before deleting its owner so child cleanup can be audited
      // even when a failure occurred before the main verification loaded the run.
      const runsForCleanup = await rest(
        `job_scan_runs?user_id=eq.${userId}&select=id`,
        {},
        "Disposable scan QA run cleanup inventory",
      ).catch(() => null);
      const cleanupRunIds = [...new Set([
        ...(runsForCleanup ?? []).map((run) => run.id),
        ...(scanRun ? [scanRun.id] : []),
      ])];
      await deleteQaUser(userId);
      const [profiles, scanResults, scanRuns, scanRunResults, authUserResponse] = await Promise.all([
        rest(
          `candidate_profiles?user_id=eq.${userId}&select=id`,
          {},
          "Disposable scan QA profile cleanup audit",
        ),
        rest(
          `job_scan_results?user_id=eq.${userId}&select=id`,
          {},
          "Disposable scan QA result cleanup audit",
        ),
        rest(`job_scan_runs?user_id=eq.${userId}&select=id`, {}, "Disposable scan QA run cleanup audit"),
        cleanupRunIds.length > 0
          ? rest(`job_scan_run_results?scan_run_id=in.(${cleanupRunIds.join(",")})&select=id`, {}, "Disposable scan QA diagnostic cleanup audit")
          : Promise.resolve([]),
        fetch(`${supabaseUrl}/auth/v1/admin/users/${userId}`, {
          headers: {
            apikey: serviceRoleKey,
            Authorization: `Bearer ${serviceRoleKey}`,
          },
        }),
      ]);
      cleanup = {
        authUsers: authUserResponse.status === 404 ? 0 : 1,
        authUserHttp: authUserResponse.status,
        profiles: profiles.length,
        scanResults: scanResults.length,
        scanRuns: scanRuns.length,
        scanRunResults: scanRunResults.length,
        diagnosticInventoryVerified: runsForCleanup !== null,
      };
      expect(
        cleanup.authUsers === 0
          && cleanup.profiles === 0
          && cleanup.scanResults === 0,
        "Disposable scan QA cleanup left production rows",
      );
      expect(
        cleanup.scanRuns === 0 && cleanup.scanRunResults === 0 && cleanup.diagnosticInventoryVerified,
        "Disposable scan QA diagnostics cleanup was incomplete or unverified",
      );
    } catch (error) {
      failure ??= error;
      console.error(
        `Disposable scan QA cleanup failed: ${
          error instanceof Error ? error.message : String(error)
        }`,
      );
    }
  }
}

const report = {
  status: failure ? "failed" : "passed",
  ...(runResult ?? {
    account: email,
    userId: userId ?? null,
    profileId: ids.profileId,
    scanRunId: scanRun?.id ?? null,
    commit: scanRun?.source_commit_sha ?? expectedCommit,
    appUrl: APP_URL,
    deployment: evidence.deployment,
  }),
  ...(failure
    ? { message: failure instanceof Error ? failure.message : String(failure) }
    : {}),
  evidence,
  cleanup,
};

console[failure ? "error" : "log"](JSON.stringify(report, null, 2));
if (failure) process.exit(1);
