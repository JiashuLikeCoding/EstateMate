import { requireUser, supabaseServiceClient } from "../_shared/supabase.ts";

type AttachmentRef = {
  storage_path: string;
  filename: string;
  mime_type?: string;
  size_bytes?: number;
};

type SendBody = {
  to: string;
  subject: string;
  text?: string;
  html?: string;
  fromName?: string;
  attachments?: AttachmentRef[];
  submissionId: string;
  workspace?: string; // crm|openhouse
  threadId?: string;
  inReplyTo?: string;
  references?: string;
  trackingLogId?: string;
};

function escapeHtml(input: string): string {
  return input
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;");
}

function base64UrlEncode(input: string): string {
  // btoa expects binary string; Gmail raw expects base64url of the RFC822 message bytes.
  // For our ASCII-only headers + UTF-8 body, TextEncoder is safer.
  const bytes = new TextEncoder().encode(input);
  let binary = "";
  for (const b of bytes) binary += String.fromCharCode(b);
  const b64 = btoa(binary);
  return b64.replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/g, "");
}

function containsNonAscii(s: string): boolean {
  // Anything outside 0x20-0x7E likely needs RFC 2047 encoding in headers.
  for (let i = 0; i < s.length; i++) {
    const c = s.charCodeAt(i);
    if (c > 0x7e || c < 0x20) return true;
  }
  return false;
}

function base64EncodeUtf8(s: string): string {
  const bytes = new TextEncoder().encode(s);
  let binary = "";
  for (const b of bytes) binary += String.fromCharCode(b);
  return btoa(binary);
}

function rfc2047EncodeHeaderValue(value: string): string {
  // RFC 2047 encoded-word, Base64, UTF-8.
  // Example: =?UTF-8?B?5L2g5aW9?=
  return `=?UTF-8?B?${base64EncodeUtf8(value)}?=`;
}

function base64EncodeBytes(bytes: Uint8Array): string {
  let binary = "";
  for (const b of bytes) binary += String.fromCharCode(b);
  return btoa(binary);
}

function wrapBase64Lines(b64: string, lineLength = 76): string {
  const s = b64.replace(/\s+/g, "");
  const out: string[] = [];
  for (let i = 0; i < s.length; i += lineLength) {
    out.push(s.slice(i, i + lineLength));
  }
  return out.join("\r\n");
}

function buildRfc822Message(params: {
  from: string;
  to: string;
  subject: string;
  text: string;
  html?: string;
  replyTo?: string | null;
  inReplyTo?: string | null;
  references?: string | null;
  attachments?: { filename: string; mimeType?: string; contentBase64: string }[];
}): string {
  // Minimal RFC 822 message. Gmail API will accept this format.
  // Use CRLF line endings.
  const boundary = `em_${crypto.randomUUID()}`;

  const headers: string[] = [];

  // Encode display name in From if needed, e.g. "嘉树 <a@b.com>".
  const fromValue = (() => {
    const raw = params.from.trim();
    const lt = raw.indexOf("<");
    const gt = raw.indexOf(">", lt + 1);
    if (lt > 0 && gt > lt) {
      const name = raw.slice(0, lt).trim().replace(/^"|"$/g, "");
      const addr = raw.slice(lt).trim();
      if (name && containsNonAscii(name)) {
        return `"${rfc2047EncodeHeaderValue(name)}" ${addr}`;
      }
      return raw;
    }
    // If the whole value contains non-ascii, encode as a last resort.
    return containsNonAscii(raw) ? rfc2047EncodeHeaderValue(raw) : raw;
  })();

  headers.push(`From: ${fromValue}`);
  headers.push(`To: ${params.to}`);

  const subjectHeader = containsNonAscii(params.subject)
    ? rfc2047EncodeHeaderValue(params.subject)
    : params.subject;
  headers.push(`Subject: ${subjectHeader}`);

  headers.push(`MIME-Version: 1.0`);
  if (params.replyTo) headers.push(`Reply-To: ${params.replyTo}`);
  if (params.inReplyTo) headers.push(`In-Reply-To: ${params.inReplyTo}`);
  if (params.references) headers.push(`References: ${params.references}`);

  const atts = params.attachments ?? [];
  const hasAttachments = atts.length > 0;

  if (hasAttachments) {
    const mixedBoundary = `em_mixed_${crypto.randomUUID()}`;

    headers.push(`Content-Type: multipart/mixed; boundary="${mixedBoundary}"`);

    const parts: string[] = [];

    // Body part
    if (params.html && params.html.trim().length > 0) {
      const altBoundary = `em_alt_${crypto.randomUUID()}`;

      parts.push(`--${mixedBoundary}`);
      parts.push(`Content-Type: multipart/alternative; boundary="${altBoundary}"`);
      parts.push("");

      parts.push(`--${altBoundary}`);
      parts.push(`Content-Type: text/plain; charset="UTF-8"`);
      parts.push(`Content-Transfer-Encoding: 7bit`);
      parts.push("");
      parts.push(params.text);

      parts.push(`--${altBoundary}`);
      parts.push(`Content-Type: text/html; charset="UTF-8"`);
      parts.push(`Content-Transfer-Encoding: 7bit`);
      parts.push("");
      parts.push(params.html);

      parts.push(`--${altBoundary}--`);
    } else {
      parts.push(`--${mixedBoundary}`);
      parts.push(`Content-Type: text/plain; charset="UTF-8"`);
      parts.push(`Content-Transfer-Encoding: 7bit`);
      parts.push("");
      parts.push(params.text);
    }

    // Attachments
    for (const a of atts) {
      const mime = (a.mimeType ?? "application/octet-stream").trim() || "application/octet-stream";
      const filename = a.filename || "attachment";

      parts.push(`--${mixedBoundary}`);
      parts.push(`Content-Type: ${mime}; name="${filename}"`);
      parts.push(`Content-Disposition: attachment; filename="${filename}"`);
      parts.push(`Content-Transfer-Encoding: base64`);
      parts.push("");
      parts.push(wrapBase64Lines(a.contentBase64));
    }

    parts.push(`--${mixedBoundary}--`);

    return `${headers.join("\r\n")}\r\n\r\n${parts.join("\r\n")}`;
  }

  if (params.html && params.html.trim().length > 0) {
    headers.push(`Content-Type: multipart/alternative; boundary="${boundary}"`);

    const parts: string[] = [];
    parts.push(`--${boundary}`);
    parts.push(`Content-Type: text/plain; charset="UTF-8"`);
    parts.push(`Content-Transfer-Encoding: 7bit`);
    parts.push("");
    parts.push(params.text);

    parts.push(`--${boundary}`);
    parts.push(`Content-Type: text/html; charset="UTF-8"`);
    parts.push(`Content-Transfer-Encoding: 7bit`);
    parts.push("");
    parts.push(params.html);

    parts.push(`--${boundary}--`);
    return `${headers.join("\r\n")}\r\n\r\n${parts.join("\r\n")}`;
  }

  headers.push(`Content-Type: text/plain; charset="UTF-8"`);
  headers.push(`Content-Transfer-Encoding: 7bit`);

  return `${headers.join("\r\n")}\r\n\r\n${params.text}`;
}

function envOptional(name: string): string | null {
  const v = Deno.env.get(name);
  return v && v.trim().length > 0 ? v.trim() : null;
}

function envRequired(name: string): string {
  const v = envOptional(name);
  if (!v) throw new Error(`Missing env: ${name}`);
  return v;
}

function trackingPixelUrl(logId: string): string {
  const baseUrl = envRequired("SUPABASE_URL").replace(/\/+$/, "");
  return `${baseUrl}/functions/v1/crm_email_open_track?log_id=${encodeURIComponent(logId)}`;
}

function openHouseTrackingPixelUrl(submissionId: string): string {
  const baseUrl = envRequired("SUPABASE_URL").replace(/\/+$/, "");
  return `${baseUrl}/functions/v1/openhouse_email_open_track?submission_id=${encodeURIComponent(submissionId)}`;
}

function ensureHtmlBody(text: string, html: string | null | undefined): string {
  const trimmed = (html ?? "").trim();
  if (trimmed) return trimmed;
  const textHtml = escapeHtml(text)
    .replace(/\r\n/g, "\n")
    .replace(/\r/g, "\n")
    .replace(/\n/g, "<br>");
  return `<div>${textHtml}</div>`;
}

function appendTrackingPixel(html: string, logId: string): string {
  const pixel = `<img src="${trackingPixelUrl(logId)}" width="1" height="1" alt="" style="display:block;width:1px;height:1px;border:0;opacity:0;" />`;
  if (/<\/body>/i.test(html)) {
    return html.replace(/<\/body>/i, `${pixel}</body>`);
  }
  return `${html}${pixel}`;
}

function appendOpenHouseTrackingPixel(html: string, submissionId: string): string {
  const pixel = `<img src="${openHouseTrackingPixelUrl(submissionId)}" width="1" height="1" alt="" style="display:block;width:1px;height:1px;border:0;opacity:0;" />`;
  if (/<\/body>/i.test(html)) {
    return html.replace(/<\/body>/i, `${pixel}</body>`);
  }
  return `${html}${pixel}`;
}

function normalizeSenderName(value: string | null | undefined): string | null {
  const trimmed = (value ?? "").trim();
  if (!trimmed) return null;
  if (trimmed.toLowerCase() === "estatemate") return null;
  return trimmed;
}

function fallbackSenderNameFromEmail(email: string | null | undefined): string | null {
  const trimmed = (email ?? "").trim();
  if (!trimmed.includes("@")) return null;
  const localPart = trimmed.split("@")[0]?.trim() ?? "";
  return localPart || null;
}

function googleClientConfig() {
  // Prefer new generic names; fall back to legacy WEB_* secrets.
  const clientId = envOptional("GOOGLE_OAUTH_CLIENT_ID") ?? envRequired("GOOGLE_OAUTH_WEB_CLIENT_ID");
  const clientSecret = envOptional("GOOGLE_OAUTH_CLIENT_SECRET") ?? envOptional("GOOGLE_OAUTH_WEB_CLIENT_SECRET");
  return { clientId, clientSecret };
}

async function googleRefreshAccessToken(refreshToken: string) {
  const { clientId, clientSecret } = googleClientConfig();

  const params = new URLSearchParams();
  params.set("client_id", clientId);
  // For iOS/installed-app OAuth clients, client_secret should NOT be sent.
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

    const body = (await req.json()) as Partial<SendBody>;
    const to = (body.to ?? "").trim();
    const subject = (body.subject ?? "").trim();
    const submissionId = (body.submissionId ?? "").trim();
    const workspace = (body.workspace ?? "openhouse").trim();
    const threadId = (body.threadId ?? "").trim();
    const inReplyTo = (body.inReplyTo ?? "").trim();
    const references = (body.references ?? "").trim();
    const trackingLogId = (body.trackingLogId ?? "").trim();
    const text = (body.text ?? "").toString();
    const html = body.html?.toString();
    const fromName = (body.fromName ?? "").toString().trim();
    const attachmentRefs = body.attachments ?? [];

    if (!to || !subject || !submissionId) {
      return new Response(JSON.stringify({ error: "bad_request" }), {
        status: 400,
        headers: { "content-type": "application/json" },
      });
    }

    const userId = user!.id;

    const admin = supabaseServiceClient();

    // 1) Dedup: claim this submissionId.
    const { error: claimErr } = await admin
      .from("openhouse_auto_emails")
      .upsert(
        {
          created_by: userId,
          submission_id: submissionId,
          to_email: to,
          subject,
          body_text: text,
          body_html: html ?? null,
          provider: "gmail",
          status: "sending",
        },
        { onConflict: "created_by,submission_id", ignoreDuplicates: true },
      );

    if (claimErr) {
      return new Response(JSON.stringify({ error: claimErr.message }), {
        status: 500,
        headers: { "content-type": "application/json" },
      });
    }

    // If row already existed, ignoreDuplicates will do nothing but still returns ok.
    // We re-check whether a row exists with sent_at set; if so, treat as already sent.
    const { data: existing, error: existingErr } = await admin
      .from("openhouse_auto_emails")
      .select("id,status,sent_at")
      .eq("created_by", userId)
      .eq("submission_id", submissionId)
      .maybeSingle();

    if (existingErr) {
      return new Response(JSON.stringify({ error: existingErr.message }), {
        status: 500,
        headers: { "content-type": "application/json" },
      });
    }

    if (existing?.sent_at) {
      return new Response(
        JSON.stringify({ ok: true, alreadySent: true }),
        { headers: { "content-type": "application/json" } },
      );
    }

    // 2) Load refresh_token.
    const { data: conn, error: connErr } = await admin
      .from("gmail_connections")
      .select("email,display_name,refresh_token")
      .eq("user_id", userId)
      .maybeSingle();

    if (connErr) {
      return new Response(JSON.stringify({ error: connErr.message }), {
        status: 500,
        headers: { "content-type": "application/json" },
      });
    }

    if (!conn?.refresh_token) {
      return new Response(
        JSON.stringify({ error: "gmail_not_connected" }),
        { status: 400, headers: { "content-type": "application/json" } },
      );
    }

    // 3) Refresh access token.
    const token = await googleRefreshAccessToken(conn.refresh_token);
    const profile = await fetchGoogleUserProfile(token.access_token);
    const profileDisplayName = normalizeSenderName(profile.name);
    const storedDisplayName = normalizeSenderName((conn as { display_name?: string | null })?.display_name);
    const refreshedEmail = profile.email ?? conn.email ?? null;

    if ((profile.email && profile.email !== conn.email) || profileDisplayName !== storedDisplayName) {
      await admin
        .from("gmail_connections")
        .update({
          email: refreshedEmail,
          display_name: profileDisplayName ?? storedDisplayName,
        })
        .eq("user_id", userId);
    }

    const fromEmail = refreshedEmail || user!.email || "me";

    // Gmail inbox list shows the sender display name (if present). If we only send the raw email,
    // Gmail iOS will show something like "4524...@gmail.com" as the sender.
    // Prefer per-user settings (email_template_settings.from_name), fallback to env/default.
    const { data: settings } = await admin
      .from("email_template_settings")
      .select("from_name")
      .eq("created_by", userId)
      .eq("workspace", workspace)
      .maybeSingle();

    const displayName = normalizeSenderName(fromName)
      || normalizeSenderName((settings?.from_name as string | undefined))
      || profileDisplayName
      || storedDisplayName
      || normalizeSenderName(envOptional("GMAIL_FROM_NAME"))
      || fallbackSenderNameFromEmail(fromEmail)
      || "EstateMate";

    const fromHeader = fromEmail
      ? `${displayName} <${fromEmail}>`
      : (user!.email ?? "me");

    const replyTo = user!.email ?? null;

    // Supabase Edge Functions have strict CPU/memory limits; keep attachment sizes conservative.
    const MAX_TOTAL_BYTES = 8 * 1024 * 1024; // 8MB
    const MAX_FILE_BYTES = 6 * 1024 * 1024; // 6MB

    const declaredTotal = attachmentRefs.reduce((sum, r) => sum + (typeof r.size_bytes === "number" ? r.size_bytes : 0), 0);
    if (declaredTotal > MAX_TOTAL_BYTES) {
      return new Response(
        JSON.stringify({
          error: "attachments_too_large",
          message: `附件总大小过大（${declaredTotal} bytes），请缩小到 8MB 以内。`,
        }),
        { status: 413, headers: { "content-type": "application/json" } },
      );
    }

    const attachments = [] as { filename: string; mimeType?: string; contentBase64: string }[];
    for (const ref of attachmentRefs) {
      const storagePath = (ref.storage_path ?? "").trim();
      if (!storagePath) continue;

      const declared = typeof ref.size_bytes === "number" ? ref.size_bytes : null;
      if (declared && declared > MAX_FILE_BYTES) {
        return new Response(
          JSON.stringify({
            error: "attachment_too_large",
            message: `附件过大（${declared} bytes），请缩小到 6MB 以内。`,
          }),
          { status: 413, headers: { "content-type": "application/json" } },
        );
      }

      const { data: blob, error: dlErr } = await admin.storage
        .from("email_attachments")
        .download(storagePath);

      if (dlErr || !blob) {
        throw new Error(`attachment_download_failed: ${dlErr?.message ?? storagePath}`);
      }

      const buf = new Uint8Array(await blob.arrayBuffer());
      attachments.push({
        filename: ref.filename || "attachment",
        mimeType: ref.mime_type,
        contentBase64: base64EncodeBytes(buf),
      });
    }

    const finalHtml = (() => {
      if (trackingLogId) {
        return appendTrackingPixel(ensureHtmlBody(text, html), trackingLogId);
      }
      if (workspace === "openhouse" && submissionId) {
        return appendOpenHouseTrackingPixel(ensureHtmlBody(text, html), submissionId);
      }
      return html;
    })();

    const rfc822 = buildRfc822Message({
      from: fromHeader,
      to,
      subject,
      text,
      html: finalHtml,
      replyTo,
      inReplyTo: inReplyTo || null,
      references: references || null,
      attachments,
    });

    const raw = base64UrlEncode(rfc822);

    const sendBody: Record<string, unknown> = { raw };
    if (threadId) sendBody.threadId = threadId;

    const sendRes = await fetch("https://gmail.googleapis.com/gmail/v1/users/me/messages/send", {
      method: "POST",
      headers: {
        Authorization: `Bearer ${token.access_token}`,
        "content-type": "application/json",
      },
      body: JSON.stringify(sendBody),
    });

    const sendJson = await sendRes.json().catch(() => ({}));
    if (!sendRes.ok) {
      // Mark row as failed.
      await admin
        .from("openhouse_auto_emails")
        .update({ status: "failed", error_message: JSON.stringify(sendJson).slice(0, 1000) })
        .eq("created_by", userId)
        .eq("submission_id", submissionId);

      return new Response(
        JSON.stringify({ error: "gmail_send_failed", detail: sendJson }),
        { status: 502, headers: { "content-type": "application/json" } },
      );
    }

    const providerMessageId = (sendJson?.id as string | undefined) ?? null;

    await admin
      .from("openhouse_auto_emails")
      .update({
        status: "sent",
        sent_at: new Date().toISOString(),
        provider_message_id: providerMessageId,
        from_email: fromEmail,
      })
      .eq("created_by", userId)
      .eq("submission_id", submissionId);

    return new Response(
      JSON.stringify({ ok: true, alreadySent: false, id: providerMessageId }),
      { headers: { "content-type": "application/json" } },
    );
  } catch (e) {
    return new Response(JSON.stringify({ error: String(e) }), {
      status: 500,
      headers: { "content-type": "application/json" },
    });
  }
});
