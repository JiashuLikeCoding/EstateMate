import { supabaseServiceClient, requireUser } from "../_shared/supabase.ts";

async function googleRefreshAccessToken(refreshToken: string) {
  const clientId = Deno.env.get("GOOGLE_OAUTH_CLIENT_ID")?.trim()
    || Deno.env.get("GOOGLE_OAUTH_WEB_CLIENT_ID")?.trim();
  const clientSecret = Deno.env.get("GOOGLE_OAUTH_CLIENT_SECRET")?.trim()
    || Deno.env.get("GOOGLE_OAUTH_WEB_CLIENT_SECRET")?.trim();

  if (!clientId) throw new Error("Missing env: GOOGLE_OAUTH_CLIENT_ID");

  const params = new URLSearchParams();
  params.set("client_id", clientId);
  if (clientSecret) params.set("client_secret", clientSecret);
  params.set("grant_type", "refresh_token");
  params.set("refresh_token", refreshToken);

  const res = await fetch("https://oauth2.googleapis.com/token", {
    method: "POST",
    headers: { "content-type": "application/x-www-form-urlencoded" },
    body: params,
  });

  const json = await res.json();
  if (!res.ok) {
    throw new Error(`google_refresh_failed: ${JSON.stringify(json)}`);
  }

  return json as {
    access_token: string;
    expires_in: number;
    scope?: string;
    token_type: string;
  };
}

async function fetchGoogleUserProfile(accessToken: string): Promise<{ email: string | null; name: string | null }> {
  const res = await fetch("https://www.googleapis.com/oauth2/v2/userinfo", {
    headers: {
      Authorization: `Bearer ${accessToken}`,
    },
  });
  if (!res.ok) {
    return { email: null, name: null };
  }
  const json = await res.json();
  return {
    email: typeof json?.email === "string" ? json.email : null,
    name: typeof json?.name === "string" ? json.name : null,
  };
}

function normalizeSenderName(value: string | null | undefined): string | null {
  const trimmed = (value ?? "").trim();
  if (!trimmed) return null;
  if (trimmed.toLowerCase() == "estatemate") return null;
  return trimmed;
}

Deno.serve(async (req) => {
  try {
    if (req.method !== "POST") {
      return new Response(JSON.stringify({ error: "method_not_allowed" }), {
        status: 405,
        headers: { "content-type": "application/json" },
      });
    }

    const { user, errorResponse } = await requireUser(req);
    if (errorResponse) return errorResponse;

    const userId = user!.id;

    const admin = supabaseServiceClient();
    const { data, error } = await admin
      .from("gmail_connections")
      .select("email,display_name,refresh_token")
      .eq("user_id", userId)
      .maybeSingle();

    if (error) {
      return new Response(JSON.stringify({ error: error.message }), {
        status: 500,
        headers: { "content-type": "application/json" },
      });
    }

    let email = data?.email ?? null;
    let displayName = normalizeSenderName(data?.display_name);

    if (data?.refresh_token) {
      try {
        const token = await googleRefreshAccessToken(data.refresh_token);
        const profile = await fetchGoogleUserProfile(token.access_token);
        email = profile.email ?? email;
        displayName = normalizeSenderName(profile.name) ?? displayName;

        if ((profile.email && profile.email !== data?.email) || displayName !== normalizeSenderName(data?.display_name)) {
          await admin
            .from("gmail_connections")
            .update({
              email,
              display_name: displayName,
            })
            .eq("user_id", userId);
        }
      } catch {
        // Keep status endpoint resilient; email from DB is still enough to indicate connectivity.
      }
    }

    return new Response(
      JSON.stringify({ connected: !!email, email, displayName }),
      { headers: { "content-type": "application/json" } },
    );
  } catch (e) {
    return new Response(JSON.stringify({ error: String(e) }), {
      status: 500,
      headers: { "content-type": "application/json" },
    });
  }
});
