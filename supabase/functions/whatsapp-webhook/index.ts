// SEAS OMR — P2 Readiness Edge Function: whatsapp-webhook
// Receives Official Meta WhatsApp Cloud API webhook verification challenges (GET)
// and HMAC-SHA256 signed delivery/read status updates (POST), updating
// `whatsapp_message_logs` strictly scoped to the verified institution.

import {
  CORS_HEADERS,
  getAdminClient,
  hmacSha256Hex,
  jsonResponse,
  sha256Hex,
  timingSafeEqualStr,
} from "../_shared/supabase_auth.ts";

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS_HEADERS });

  const adminClient = getAdminClient();
  const url = new URL(req.url);
  const instId = (url.searchParams.get("institution_id") ?? "").trim();

  // 1. Meta Webhook Verification Handshake (GET)
  if (req.method === "GET") {
    const mode = url.searchParams.get("hub.mode");
    const token = url.searchParams.get("hub.verify_token") ?? "";
    const challenge = url.searchParams.get("hub.challenge") ?? "";

    if (mode !== "subscribe" || !token || !challenge || !instId) {
      return new Response("Forbidden", { status: 403 });
    }

    const tokenHash = await sha256Hex(token);
    const { data: verified } = await adminClient.rpc("seas_svc_verify_whatsapp_webhook_token", {
      p_institution_id: instId,
      p_token_hash: tokenHash,
    });

    if (verified !== true) return new Response("Forbidden", { status: 403 });
    return new Response(challenge, { status: 200, headers: { "Content-Type": "text/plain" } });
  }

  // 2. Meta Delivery Status Callback (POST) — Mandatory `X-Hub-Signature-256` HMAC Verification!
  if (req.method === "POST") {
    try {
      if (!instId) {
        return jsonResponse({ error: "FORBIDDEN: institution_id query parameter is required." }, 403);
      }

      const sigHeader = (req.headers.get("X-Hub-Signature-256") ?? "").trim();
      if (!sigHeader.startsWith("sha256=")) {
        return jsonResponse({ error: "FORBIDDEN: Missing or malformed X-Hub-Signature-256 header." }, 403);
      }
      const providedHex = sigHeader.slice(7).toLowerCase();

      const { data: credsRaw } = await adminClient.rpc("seas_svc_get_whatsapp_credentials", {
        p_institution_id: instId,
      });
      const creds = (credsRaw && typeof credsRaw === "object")
        ? (credsRaw as Record<string, unknown>)
        : {};
      const appSecret = String(creds.app_secret_encrypted ?? "").trim();
      if (!appSecret) {
        return jsonResponse({ error: "FORBIDDEN: WhatsApp webhook app secret is not configured." }, 403);
      }

      const rawBody = await req.text();
      const expectedHex = (await hmacSha256Hex(appSecret, rawBody)).toLowerCase();
      if (!timingSafeEqualStr(providedHex, expectedHex)) {
        return jsonResponse({ error: "FORBIDDEN: Invalid X-Hub-Signature-256 signature." }, 403);
      }

      const payload = JSON.parse(rawBody);
      const entries = Array.isArray(payload?.entry) ? payload.entry : [];
      let updated = 0;

      for (const entry of entries) {
        const changes = Array.isArray(entry?.changes) ? entry.changes : [];
        for (const change of changes) {
          const statuses = Array.isArray(change?.value?.statuses) ? change.value.statuses : [];
          for (const st of statuses) {
            const msgId = String(st?.id ?? "").trim();
            const rawStatus = String(st?.status ?? "").trim();
            if (!msgId || !["sent", "delivered", "read", "failed"].includes(rawStatus)) continue;

            // Strictly tenant-scoped update!
            await adminClient
              .from("whatsapp_message_logs")
              .update({
                status: rawStatus,
                error_message: rawStatus === "failed" ? JSON.stringify(st?.errors ?? []).slice(0, 500) : null,
              })
              .eq("institution_id", instId)
              .eq("meta_message_id", msgId);
            updated++;
          }
        }
      }
      return jsonResponse({ received: true, statuses_updated: updated }, 200);
    } catch (err) {
      return jsonResponse({ error: `WEBHOOK_PARSE_ERROR: ${String(err)}` }, 400);
    }
  }

  return jsonResponse({ error: "METHOD_NOT_ALLOWED" }, 405);
});
