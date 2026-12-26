// SEAS OMR — Stage 3 Edge Function: tuition-reverse-payment
// Audited Tuition Payment Reversal (NEVER deletes or directly edits verified payments!).
// - Enforces `fees.payments.approve` + mandatory audit reason + authoritative tenant.
// - Delegates the whole mutation to ONE atomic Postgres transaction
//   (`private.reverse_tuition_payment_atomic`): row lock, status guard, reversal row,
//   balance recomputation and `audit_logs` entry. A second call fails (already reversed).

import {
  authenticateRequest,
  CORS_HEADERS,
  getAdminClient,
  jsonResponse,
  resolveAuthoritativeTenant,
} from "../_shared/supabase_auth.ts";

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS_HEADERS });
  if (req.method !== "POST") return jsonResponse({ error: "METHOD_NOT_ALLOWED" }, 405);

  try {
    const adminClient = getAdminClient();
    const { ctx, errorResponse } = await authenticateRequest(req, adminClient);
    if (errorResponse || !ctx) return errorResponse!;

    if (!ctx.effectivePermissions.has("fees.payments.approve")) {
      return jsonResponse({ error: "FORBIDDEN: Requires fees.payments.approve permission." }, 403);
    }

    const body = await req.json();
    const tenant = resolveAuthoritativeTenant(ctx, body.institution_id);
    if (tenant.errorResponse || !tenant.institutionId) return tenant.errorResponse!;

    const paymentId = String(body.payment_id ?? "").trim();
    const reason = String(body.reason ?? "").trim();
    if (!paymentId || reason.length < 4) {
      return jsonResponse(
        { error: "INVALID_INPUT: payment_id and reversal reason (>= 4 chars) are required." },
        400,
      );
    }

    const { data, error } = await adminClient.schema("private").rpc(
      "reverse_tuition_payment_atomic",
      {
        p_institution_id: tenant.institutionId,
        p_payment_id: paymentId,
        p_actor_id: ctx.userId,
        p_reason: reason,
      },
    );

    if (error) {
      const msg = error.message ?? "REVERSAL_FAILED";
      const status = msg.includes("PAYMENT_NOT_FOUND") ? 404 : 400;
      return jsonResponse({ error: msg }, status);
    }

    return jsonResponse({ status: "reversed", result: data }, 200);
  } catch (err) {
    return jsonResponse({ error: `INTERNAL_ERROR: ${String(err)}` }, 500);
  }
});
