import { requireUser, supabaseServiceClient } from "../_shared/supabase.ts";

type Body = {
  contactId?: string;
};

type GmailListItem = {
  id: string;
};

type GmailMessage = {
  id: string;
  snippet?: string;
  internalDate?: string;
  payload?: {
    mimeType?: string;
    headers?: { name: string; value: string }[];
    body?: { data?: string };
    parts?: any[];
  };
};

type CandidateRow = {
  id: string;
  sent_at: string | null;
  opened_at: string | null;
  delivery_status: string | null;
  crm_contacts?: {
    email?: string | null;
  } | null;
};

const BOUNCE_WINDOW_MS = 14 * 24 * 60 * 60 * 1000;

function envOptional(name: string): string | null {
  const v = Deno.env.get(name);
  return v && v.trim().length > 0 ? v.trim() : null;
}

function envRequired(name: string): string {
  const v = envOptional(name);
  if (!v) throw new Error(`Missing env: ${name}`);
  return v;
}

function googleClientConfig() {
  const clientId = envOptional("GOOGLE_OAUTH_CLIENT_ID") ?? envRequired("GOOGLE_OAUTH_WEB_CLIENT_ID");
  const clientSecret = envOptional("GOOGLE_OAUTH_CLIENT_SECRET") ?? envOptional("GOOGLE_OAUTH_WEB_CLIENT_SECRET");
  return { clientId, clientSecret };
}

async function googleRefreshAccessToken(refreshToken: string) {
  const { clientId, clientSecret } = googleClientConfig();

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

  return json as { access_token: string; expires_in: number; token_type: string };
}

function headerValue(headers: { name: string; value: string }[] | undefined, name: string): string {
  const v = headers?.find((h) => h.name.toLowerCase() === name.toLowerCase())?.value;
  return (v ?? "").trim();
}

function normalizeEmail(s: string): string {
  return s.trim().toLowerCase();
}

function extractEmails(text: string): string[] {
  const matches = text.match(/[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}/gi) ?? [];
  const seen = new Set<string>();
  const out: string[] = [];
  for (const match of matches) {
    const normalized = normalizeEmail(match);
    if (seen.has(normalized)) continue;
    seen.add(normalized);
    out.push(normalized);
  }
  return out;
}

function b64UrlToBytes(s: string): Uint8Array {
  const t = s.replace(/-/g, "+").replace(/_/g, "/");
  const pad = t.length % 4 === 0 ? "" : "=".repeat(4 - (t.length % 4));
  const bin = atob(t + pad);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}

function decodeUtf8(bytes: Uint8Array): string {
  return new TextDecoder("utf-8").decode(bytes);
}

function htmlToText(html: string): string {
  return html
    .replace(/<style[\s\S]*?<\/style>/gi, " ")
    .replace(/<script[\s\S]*?<\/script>/gi, " ")
    .replace(/<br\s*\/?>/gi, "\n")
    .replace(/<\/p>/gi, "\n")
    .replace(/<[^>]+>/g, " ")
    .replace(/&nbsp;/gi, " ")
    .replace(/&amp;/gi, "&")
    .replace(/&lt;/gi, "<")
    .replace(/&gt;/gi, ">")
    .replace(/\r/g, "")
    .replace(/\n{3,}/g, "\n\n")
    .trim();
}

function findBestBody(payload: any): { mimeType: string; text: string } {
  const candidates: { mimeType: string; data: string }[] = [];

  function walk(node: any) {
    if (!node) return;
    const mt = node.mimeType;
    const data = node.body?.data;
    if (mt && data && (mt === "text/plain" || mt === "text/html")) {
      candidates.push({ mimeType: mt, data });
    }
    const parts = node.parts as any[] | undefined;
    if (parts) for (const p of parts) walk(p);
  }

  walk(payload);

  const plain = candidates.find((c) => c.mimeType === "text/plain");
  const html = candidates.find((c) => c.mimeType === "text/html");
  const pick = plain ?? html;
  if (!pick) return { mimeType: payload?.mimeType ?? "", text: "" };

  const bytes = b64UrlToBytes(pick.data);
  const text = decodeUtf8(bytes);
  return {
    mimeType: pick.mimeType,
    text: pick.mimeType === "text/html" ? htmlToText(text) : text,
  };
}

function isBounceText(text: string): boolean {
  const lower = text.toLowerCase();
  return [
    "delivery status notification",
    "delivery failure",
    "undeliverable",
    "address not found",
    "recipient address rejected",
    "user unknown",
    "no such user",
    "mail delivery subsystem",
    "returned mail",
    "delivery incomplete",
    "couldn't be delivered",
    "message blocked",
    "x-failed-recipients",
    "final-recipient:",
  ].some((keyword) => lower.includes(keyword));
}

function extractBounceRecipients(headers: { name: string; value: string }[] | undefined, text: string): string[] {
  const recipients: string[] = [];
  const xFailed = headerValue(headers, "X-Failed-Recipients");
  if (xFailed) recipients.push(...extractEmails(xFailed));

  const regexes = [
    /Final-Recipient:\s*rfc822;\s*([A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,})/gi,
    /Original-Recipient:\s*rfc822;\s*([A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,})/gi,
    /Delivery to the following recipient(?:s)? failed(?: permanently)?:\s*([A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,})/gi,
    /The response was:\s*550[\s\S]{0,120}?([A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,})/gi,
  ];

  for (const regex of regexes) {
    for (const match of text.matchAll(regex)) {
      if (match[1]) recipients.push(...extractEmails(match[1]));
    }
  }

  const seen = new Set<string>();
  const out: string[] = [];
  for (const email of recipients) {
    const normalized = normalizeEmail(email);
    if (seen.has(normalized)) continue;
    seen.add(normalized);
    out.push(normalized);
  }
  return out;
}

function extractBounceReason(subject: string, snippet: string, text: string): string {
  const lines = text
    .split(/\r?\n/)
    .map((line) => line.trim())
    .filter(Boolean);

  const preferred = lines.find((line) => {
    const lower = line.toLowerCase();
    return lower.includes("5.1.1")
      || lower.includes("550")
      || lower.includes("address not found")
      || lower.includes("recipient address rejected")
      || lower.includes("user unknown")
      || lower.includes("no such user")
      || lower.includes("mailbox unavailable")
      || lower.includes("couldn't be found")
      || lower.includes("does not exist");
  });

  const raw = preferred ?? snippet.trim() ?? subject.trim();
  const compact = raw.replace(/\s+/g, " ").trim();
  if (!compact) return "退信：收件地址无效或无法投递。";
  return `退信：${compact}`.slice(0, 1000);
}

async function listBounceMessageIds(accessToken: string): Promise<string[]> {
  const queries = [
    "in:anywhere from:mailer-daemon newer_than:14d",
    "in:anywhere from:postmaster newer_than:14d",
    "in:anywhere subject:\"Delivery Status Notification\" newer_than:14d",
    "in:anywhere subject:Undeliverable newer_than:14d",
    "in:anywhere subject:\"Delivery failure\" newer_than:14d",
  ];

  const seen = new Set<string>();
  const ids: string[] = [];

  for (const q of queries) {
    const listUrl = new URL("https://gmail.googleapis.com/gmail/v1/users/me/messages");
    listUrl.searchParams.set("q", q);
    listUrl.searchParams.set("maxResults", "25");

    const res = await fetch(listUrl, {
      headers: { Authorization: `Bearer ${accessToken}` },
    });
    const json = await res.json().catch(() => ({}));
    if (!res.ok) continue;

    const messages = (json?.messages as GmailListItem[] | undefined) ?? [];
    for (const message of messages) {
      if (seen.has(message.id)) continue;
      seen.add(message.id);
      ids.push(message.id);
    }
  }

  return ids;
}

async function getMessage(accessToken: string, messageId: string): Promise<GmailMessage | null> {
  const getUrl = new URL(`https://gmail.googleapis.com/gmail/v1/users/me/messages/${messageId}`);
  getUrl.searchParams.set("format", "full");

  const res = await fetch(getUrl, {
    headers: { Authorization: `Bearer ${accessToken}` },
  });
  if (!res.ok) return null;
  return await res.json() as GmailMessage;
}

function matchCandidate(
  rows: CandidateRow[],
  recipient: string,
  bouncedAtMs: number,
): CandidateRow | null {
  const normalized = normalizeEmail(recipient);

  for (const row of rows) {
    if (!row.sent_at || row.opened_at || row.delivery_status !== "sent") continue;
    const email = normalizeEmail(row.crm_contacts?.email ?? "");
    if (!email || email !== normalized) continue;

    const sentAtMs = Date.parse(row.sent_at);
    if (!Number.isFinite(sentAtMs)) continue;
    if (sentAtMs > bouncedAtMs) continue;
    if (bouncedAtMs - sentAtMs > BOUNCE_WINDOW_MS) continue;
    return row;
  }

  return null;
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

    const body = (await req.json().catch(() => ({}))) as Partial<Body>;
    const contactId = (body.contactId ?? "").trim();

    const userId = user!.id;
    const admin = supabaseServiceClient();

    const { data: conn, error: connErr } = await admin
      .from("gmail_connections")
      .select("refresh_token")
      .eq("user_id", userId)
      .maybeSingle();

    if (connErr) {
      return new Response(JSON.stringify({ error: connErr.message }), {
        status: 500,
        headers: { "content-type": "application/json" },
      });
    }
    if (!conn?.refresh_token) {
      return new Response(JSON.stringify({ ok: true, scanned: 0, updated: 0, skipped: "gmail_not_connected" }), {
        headers: { "content-type": "application/json" },
      });
    }

    let query = admin
      .from("crm_email_logs")
      .select("id,sent_at,opened_at,delivery_status,crm_contacts!inner(email)")
      .eq("created_by", userId)
      .eq("direction", "outbound")
      .eq("delivery_status", "sent")
      .not("sent_at", "is", null)
      .order("sent_at", { ascending: false })
      .limit(200);

    if (contactId) {
      query = query.eq("contact_id", contactId);
    }

    const { data: candidateRows, error: rowsErr } = await query;
    if (rowsErr) {
      return new Response(JSON.stringify({ error: rowsErr.message }), {
        status: 500,
        headers: { "content-type": "application/json" },
      });
    }

    const rows = ((candidateRows ?? []) as CandidateRow[])
      .filter((row) => row.sent_at && !row.opened_at && row.delivery_status === "sent");

    if (rows.length === 0) {
      return new Response(JSON.stringify({ ok: true, scanned: 0, updated: 0 }), {
        headers: { "content-type": "application/json" },
      });
    }

    const token = await googleRefreshAccessToken(conn.refresh_token);
    const bounceIds = await listBounceMessageIds(token.access_token);

    if (bounceIds.length === 0) {
      return new Response(JSON.stringify({ ok: true, scanned: 0, updated: 0 }), {
        headers: { "content-type": "application/json" },
      });
    }

    const updates = new Map<string, string>();
    let scanned = 0;

    for (const bounceId of bounceIds) {
      const message = await getMessage(token.access_token, bounceId);
      if (!message) continue;

      const headers = message.payload?.headers ?? [];
      const subject = headerValue(headers, "Subject");
      const from = headerValue(headers, "From");
      const snippet = message.snippet ?? "";
      const bodyText = findBestBody(message.payload).text;
      const combinedText = [subject, from, snippet, bodyText].filter(Boolean).join("\n");
      if (!isBounceText(combinedText)) continue;

      scanned += 1;

      const recipients = extractBounceRecipients(headers, combinedText);
      if (recipients.length === 0) continue;

      const bouncedAtMs = Number(message.internalDate ?? "0") || Date.now();
      const reason = extractBounceReason(subject, snippet, combinedText);

      for (const recipient of recipients) {
        const row = matchCandidate(rows, recipient, bouncedAtMs);
        if (!row) continue;
        if (!updates.has(row.id)) {
          updates.set(row.id, reason);
        }
      }
    }

    let updated = 0;
    for (const [rowId, reason] of updates.entries()) {
      const { error: updateErr } = await admin
        .from("crm_email_logs")
        .update({
          delivery_status: "failed",
          error_message: reason,
        })
        .eq("id", rowId)
        .eq("created_by", userId)
        .eq("delivery_status", "sent");

      if (!updateErr) updated += 1;
    }

    return new Response(JSON.stringify({ ok: true, scanned, updated }), {
      headers: { "content-type": "application/json" },
    });
  } catch (e) {
    return new Response(JSON.stringify({ error: String(e) }), {
      status: 500,
      headers: { "content-type": "application/json" },
    });
  }
});
