import { supabaseServiceClient } from "../_shared/supabase.ts";

const PIXEL_GIF = Uint8Array.from([
  71, 73, 70, 56, 57, 97, 1, 0, 1, 0, 128, 0, 0, 0, 0, 0,
  255, 255, 255, 33, 249, 4, 1, 0, 0, 1, 0, 44, 0, 0, 0, 0,
  1, 0, 1, 0, 0, 2, 2, 68, 1, 0, 59,
]);

Deno.serve(async (req) => {
  const headers = {
    "content-type": "image/gif",
    "cache-control": "no-store, max-age=0, private",
  };

  try {
    if (req.method !== "GET" && req.method !== "HEAD") {
      return new Response(null, { status: 405, headers });
    }

    const url = new URL(req.url);
    const logId = url.searchParams.get("log_id")?.trim() ?? "";

    if (logId) {
      const admin = supabaseServiceClient();
      await admin
        .from("crm_email_logs")
        .update({ opened_at: new Date().toISOString() })
        .eq("id", logId)
        .is("opened_at", null);
    }

    if (req.method === "HEAD") {
      return new Response(null, { status: 200, headers });
    }

    return new Response(PIXEL_GIF, { status: 200, headers });
  } catch {
    return new Response(PIXEL_GIF, { status: 200, headers });
  }
});
