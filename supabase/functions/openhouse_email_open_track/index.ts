import { supabaseServiceClient } from "../_shared/supabase.ts";

const PIXEL = Uint8Array.from([
  71, 73, 70, 56, 57, 97, 1, 0, 1, 0, 128, 0, 0, 0, 0, 0,
  255, 255, 255, 33, 249, 4, 1, 0, 0, 1, 0, 44, 0, 0, 0, 0,
  1, 0, 1, 0, 0, 2, 2, 68, 1, 0, 59,
]);

Deno.serve(async (req) => {
  const headers = new Headers({
    "content-type": "image/gif",
    "cache-control": "no-store, max-age=0",
  });

  try {
    const url = new URL(req.url);
    const submissionId = (url.searchParams.get("submission_id") ?? "").trim();

    if (submissionId) {
      const admin = supabaseServiceClient();
      await admin
        .from("openhouse_auto_emails")
        .update({ opened_at: new Date().toISOString() })
        .eq("submission_id", submissionId)
        .is("opened_at", null);
    }
  } catch {
    // Always return the pixel even if tracking update fails.
  }

  return new Response(PIXEL, { status: 200, headers });
});
