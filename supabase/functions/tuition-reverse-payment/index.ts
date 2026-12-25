// SEAS OMR — Stage 3 Edge Function: tuition-reverse-payment
// Audited tuition reversal. All writes are performed by one SECURITY DEFINER RPC
// so the reversal ledger, payment status, account balance and audit row commit atomically.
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
    const institutionId = tenant.institutionId;

    const paymentId = String(body.payment_id ?? "").trim();
    const reason = String(body.reason ?? "").trim();
    if (!paymentId || reason.length < 4) {
      return jsonResponse(
        { error: "INVALID_INPUT: payment_id and reversal reason (>= 4 chars) are required." },
        400,
      );
    }

    const { data: payment, error: paymentLookupError } = await adminClient
      .from("student_fee_payments")
      .select("id, institution_id, account_id, student_id, amount, payment_status")
      .eq("id", paymentId)
      .eq("institution_id", institutionId)
      .maybeSingle();

    if (paymentLookupError) {
      return jsonResponse({ error: `PAYMENT_LOOKUP_FAILED: ${paymentLookupError.message}` }, 500);
    }
    if (!payment) return jsonResponse({ error: "PAYMENT_NOT_FOUND" }, 404);

    // Idempotent retry after a lost response: return the existing reversal only
    // when the same user repeats the same reason for the already-reversed item.
    if (payment.payment_status === "reversed") {
      const { data: existingReversal, error: reversalLookupError } = await adminClient
        .from("student_fee_reversals")
        .select("id, reason, reversed_by, reversed_amount")
        .eq("institution_id", institutionId)
        .eq("payment_id", paymentId)
        .maybeSingle();

      if (reversalLookupError) {
        return jsonResponse({ error: `REVERSAL_LOOKUP_FAILED: ${reversalLookupError.message}` }, 500);
      }
      if (
        existingReversal &&
        existingReversal.reversed_by === ctx.userId &&
        existingReversal.reason === reason
      ) {
        return jsonResponse({
          status: "ok",
          idempotent_replay: true,
          result: {
            reversal_id: existingReversal.id,
            payment_id: paymentId,
            reversed_amount: existingReversal.reversed_amount,
            status: "reversed",
          },
        }, 200);
      }
      return jsonResponse({ error: "PAYMENT_ALREADY_REVERSED: A different reversal already exists." }, 409);
    }

    if (payment.payment_status !== "verified") {
      return jsonResponse(
        { error: `ONLY_VERIFIED_PAYMENTS_CAN_BE_REVERSED: status is ${payment.payment_status}.` },
        400,
      );
    }

    const { data: rpcResult, error: rpcError } = await adminClient
      .schema("private")
      .rpc("reverse_tuition_payment_atomic", {
        p_institution_id: institutionId,
        p_payment_id: paymentId,
        p_actor_id: ctx.userId,
        p_reason: reason,
      });

    if (rpcError || !rpcResult) {
      return jsonResponse({
        error: `REVERSAL_RPC_FAILED: ${rpcError?.message ?? "empty RPC result"}`,
      }, 409);
    }

    return jsonResponse({ status: "ok", result: rpcResult }, 200);
  } catch (err) {
    return jsonResponse({ error: `INTERNAL_ERROR: ${String(err)}` }, 500);
  }
});
