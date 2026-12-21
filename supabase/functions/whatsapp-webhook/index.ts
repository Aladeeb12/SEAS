// SEAS OMR — P2 Readiness Edge Function: whatsapp-webhook
// Receives Official Meta WhatsApp Cloud API webhook verification challenges (GET)
// and delivery/read status updates (POST), updating `whatsapp_message_logs`.

import {
  CORS_HEADERS,
  getAdminClient,
  jsonResponse,
  sha256Hex,
} from "../_shared/supabase_auth.ts";

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS_HEADERS });

  const adminClient = getAdminClient();

  // 1. Meta Webhook Verification Handshake (GET)
  if (req.method === "GET") {
    const url = new URL(req.url);
    const mode = url.searchParams.get("hub.mode");
    const token = url.searchParams.get("hub.verify_token") ?? "";
    const challenge = url.searchParams.get("hub.challenge") ?? "";
    const instId = url.searchParams.get("institution_id") ?? "";

    if (mode !== "subscribe" || !token || !challenge || !instId) {
      return new Response("Forbidden", { status: 403 });
    }

    const tokenHash = await sha256Hex(token);
    const { data: cred } = await adminClient
      .schema("private")
      .from("whatsapp_credentials")
      .select("institution_id")
      .eq("institution_id", instId)
      .eq("webhook_verify_token_hash", tokenHash)
      .maybeSingle();

    if (!cred) return new Response("Forbidden", { status: 403 });
    return new Response(challenge, { status: 200, headers: { "Content-Type": "text/plain" } });
  }

  // 2. Meta Delivery Status Callback (POST)
  if (req.method === "POST") {
    try {
      const payload = await req.json();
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

            await adminClient
              .from("whatsapp_message_logs")
              .update({
                status: rawStatus,
                error_message: rawStatus === "failed" ? JSON.stringify(st?.errors ?? []).slice(0, 500) : null,
              })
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
