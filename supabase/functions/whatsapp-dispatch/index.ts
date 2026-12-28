// SEAS OMR — P2 Readiness Edge Function: whatsapp-dispatch
// Official Meta WhatsApp Business Cloud API Adapter ONLY (ZERO WhatsApp Web/QR hacks).
// Reads server-side token strictly from `private.whatsapp_credentials` (NEVER exposed to Flutter).
// Supports explicit `mock_testing` mode labeled `mock_logged` (NEVER claims real Meta delivery!).

import {
  authenticateRequest,
  CORS_HEADERS,
  getAdminClient,
  jsonResponse,
  resolveAuthoritativeTenant,
} from "../_shared/supabase_auth.ts";

function maskPhone(phone: string): string {
  const clean = phone.replace(/\s+/g, "");
  if (clean.length <= 4) return "****";
  return `${clean.slice(0, 4)}****${clean.slice(-3)}`;
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS_HEADERS });
  if (req.method !== "POST") return jsonResponse({ error: "METHOD_NOT_ALLOWED" }, 405);

  try {
    const adminClient = getAdminClient();
    const { ctx, errorResponse } = await authenticateRequest(req, adminClient);
    if (errorResponse || !ctx) return errorResponse!;

    const body = await req.json();
    const { institutionId, errorResponse: tenantErr } = resolveAuthoritativeTenant(
      ctx,
      body.institution_id,
    );
    if (tenantErr || !institutionId) return tenantErr!;

    if (
      !ctx.effectivePermissions.has("integrations.whatsapp.manage") &&
      !ctx.effectivePermissions.has("notifications.manage")
    ) {
      return jsonResponse({ error: "FORBIDDEN: Insufficient permissions for WhatsApp dispatch." }, 403);
    }

    const templateName = String(body.template_name ?? "").trim();
    const recipientPhone = String(body.recipient_phone_e164 ?? "").trim();
    const languageCode = String(body.language_code ?? "ar").trim();
    const templateParams: string[] = Array.isArray(body.parameters)
      ? body.parameters.map((p: unknown) => String(p))
      : [];

    if (!templateName || !recipientPhone) {
      return jsonResponse({ error: "INVALID_INPUT: template_name and recipient_phone_e164 required." }, 400);
    }

    const { data: cfg } = await adminClient
      .from("whatsapp_institution_configs")
      .select("provider_mode, phone_number_id, is_enabled, daily_rate_limit")
      .eq("institution_id", institutionId)
      .maybeSingle();

    if (!cfg || !cfg.is_enabled || cfg.provider_mode === "disabled") {
      return jsonResponse({ error: "WHATSAPP_NOT_ENABLED: Configure WhatsApp integration first." }, 400);
    }

    // Check guardian opt-in consent
    const { data: consent } = await adminClient
      .from("whatsapp_recipient_consents")
      .select("is_opted_in")
      .eq("institution_id", institutionId)
      .eq("phone_e164", recipientPhone)
      .maybeSingle();

    if (!consent || !consent.is_opted_in) {
      return jsonResponse({ error: "RECIPIENT_NOT_OPTED_IN: Guardian opt-in consent is required." }, 403);
    }

    // Enforce institutional daily_rate_limit before dispatch
    const dailyLimit = Number(cfg.daily_rate_limit ?? 200);
    if (dailyLimit > 0) {
      const startOfUtcDay = new Date();
      startOfUtcDay.setUTCHours(0, 0, 0, 0);
      const { count: sentToday } = await adminClient
        .from("whatsapp_message_logs")
        .select("id", { count: "exact", head: true })
        .eq("institution_id", institutionId)
        .gte("created_at", startOfUtcDay.toISOString());

      if ((sentToday ?? 0) >= dailyLimit) {
        return jsonResponse(
          { error: `DAILY_RATE_LIMIT_EXCEEDED: Limit of ${dailyLimit} messages/day reached.` },
          429,
        );
      }
    }

    // Explicit Mock Mode (Local Testing ONLY — clearly labeled `mock_logged`!)
    if (cfg.provider_mode === "mock_testing") {
      const mockId = `mock_wa_${crypto.randomUUID().slice(0, 8)}`;
      await adminClient.from("whatsapp_message_logs").insert({
        institution_id: institutionId,
        notification_id: body.notification_id ?? null,
        template_name: templateName,
        recipient_phone_masked: maskPhone(recipientPhone),
        provider_mode: "mock_testing",
        status: "mock_logged",
        meta_message_id: mockId,
      });
      return jsonResponse({
        mode: "mock_testing",
        real_delivery: false,
        status: "mock_logged",
        mock_message_id: mockId,
      });
    }

    // Official Meta WhatsApp Business Cloud API v21.0 (fetched via service_role-only RPC)
    const { data: credsRaw } = await adminClient.rpc("seas_svc_get_whatsapp_credentials", {
      p_institution_id: institutionId,
    });
    const creds = (credsRaw && typeof credsRaw === "object")
      ? (credsRaw as Record<string, unknown>)
      : {};
    const accessToken = String(creds.access_token_encrypted ?? "").trim();

    const phoneNumberId = String(cfg.phone_number_id ?? "").trim();
    if (!accessToken || !phoneNumberId) {
      return jsonResponse({ error: "WHATSAPP_CREDENTIALS_MISSING: Meta API credentials not configured." }, 400);
    }
    if (!/^\d{5,30}$/.test(phoneNumberId)) {
      return jsonResponse({ error: "INVALID_WHATSAPP_CONFIG: phone_number_id must be numeric." }, 400);
    }

    const metaEndpoint = `https://graph.facebook.com/v21.0/${phoneNumberId}/messages`;
    const metaPayload = {
      messaging_product: "whatsapp",
      to: recipientPhone.replace(/^\+/, ""),
      type: "template",
      template: {
        name: templateName,
        language: { code: languageCode },
        components: templateParams.length > 0
          ? [{ type: "body", parameters: templateParams.map((text) => ({ type: "text", text })) }]
          : [],
      },
    };

    const metaRes = await fetch(metaEndpoint, {
      method: "POST",
      headers: {
        "Authorization": `Bearer ${accessToken}`,
        "Content-Type": "application/json",
      },
      body: JSON.stringify(metaPayload),
    });

    const metaBody = await metaRes.json().catch(() => ({}));
    const metaMsgId = metaBody?.messages?.[0]?.id ?? null;
    const ok = metaRes.ok && !!metaMsgId;

    await adminClient.from("whatsapp_message_logs").insert({
      institution_id: institutionId,
      notification_id: body.notification_id ?? null,
      template_name: templateName,
      recipient_phone_masked: maskPhone(recipientPhone),
      provider_mode: "meta_cloud_api",
      status: ok ? "sent" : "failed",
      meta_message_id: metaMsgId,
      error_message: ok ? null : JSON.stringify(metaBody?.error ?? metaBody).slice(0, 500),
    });

    return jsonResponse(
      {
        mode: "meta_cloud_api",
        real_delivery: ok,
        status: ok ? "sent" : "failed",
        meta_message_id: metaMsgId,
      },
      ok ? 200 : 502,
    );
  } catch (err) {
    return jsonResponse({ error: `INTERNAL_ERROR: ${String(err)}` }, 500);
  }
});
