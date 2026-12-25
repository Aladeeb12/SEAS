// SEAS OMR — Pilot Edge Function: tuition-verify-payment
// Maker-Checker Verification of Yemen Manual Tuition Payments (Cash & Bank Transfer).
// Strictly separated from SEAS OMR SaaS Billing!
// Requires `fees.payments.approve`. Issues receipt, updates student fee account
// balance atomically, and auto-releases settled fee result holds.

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

    const body = await req.json();
    const { institutionId, errorResponse: tenantErr } = resolveAuthoritativeTenant(
      ctx,
      body.institution_id,
    );
    if (tenantErr || !institutionId) return tenantErr!;

    if (!ctx.effectivePermissions.has("fees.payments.approve")) {
      return jsonResponse({ error: "FORBIDDEN: Requires fees.payments.approve permission." }, 403);
    }

    const paymentId = String(body.payment_id ?? "").trim();
    const approve = body.approve === true;
    const reason = body.reason ? String(body.reason).trim() : null;

    if (!paymentId) return jsonResponse({ error: "INVALID_INPUT: payment_id is required." }, 400);
    if (!approve && (!reason || reason.length < 3)) {
      return jsonResponse({ error: "INVALID_INPUT: rejection reason (>= 3 chars) is required." }, 400);
    }

    // Confirm payment belongs to caller's institution
    const { data: payRow, error: payLookupError } = await adminClient
      .from("student_fee_payments")
      .select("id, institution_id, payment_status, verified_by, receipt_number")
      .eq("id", paymentId)
      .eq("institution_id", institutionId)
      .maybeSingle();

    if (payLookupError) {
      return jsonResponse({ error: `PAYMENT_LOOKUP_FAILED: ${payLookupError.message}` }, 500);
    }
    if (!payRow) {
      return jsonResponse({ error: "NOT_FOUND: Tuition payment not found in this institution." }, 404);
    }

    // Safe retry after a lost HTTP response: the RPC may already have committed.
    // Only the same approver may replay the same final decision as success.
    const requestedFinalStatus = approve ? "verified" : "rejected";
    if (payRow.payment_status === requestedFinalStatus && payRow.verified_by === ctx.userId) {
      return jsonResponse({
        status: "ok",
        idempotent_replay: true,
        result: {
          payment_id: paymentId,
          payment_status: payRow.payment_status,
          receipt_number: payRow.receipt_number,
        },
      }, 200);
    }
    if (payRow.payment_status !== "pending" && payRow.payment_status !== "submitted") {
      return jsonResponse({
        error: `PAYMENT_ALREADY_FINALIZED: payment status is ${payRow.payment_status}.`,
      }, 409);
    }

    const { data: rpcResult, error: rpcErr } = await adminClient.schema("private").rpc(
      "verify_tuition_payment",
      {
        p_payment_id: paymentId,
        p_verifier_id: ctx.userId,
        p_approve: approve,
        p_reason: reason,
      },
    );

    if (rpcErr) {
      const code = rpcErr.message.includes("MAKER_CHECKER_VIOLATION") ? 403 : 400;
      return jsonResponse({ error: rpcErr.message }, code);
    }

    return jsonResponse({ status: "ok", result: rpcResult }, 200);
  } catch (err) {
    return jsonResponse({ error: `INTERNAL_ERROR: ${String(err)}` }, 500);
  }
});
