import { handlePublicJobsScanRequest } from "@/lib/public-jobs/api";

export const dynamic = "force-dynamic";
// The scan live-fetches the user's private company boards before matching. A full
// board cohort can legitimately exceed one minute even with bounded concurrency,
// so keep the route budget aligned with the source-scan worker.
export const maxDuration = 180;

export async function POST(request: Request) {
  return handlePublicJobsScanRequest(request);
}
