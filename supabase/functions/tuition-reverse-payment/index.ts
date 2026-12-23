// SEAS OMR — Stage 3 Edge Function: tuition-reverse-payment
// Audited Tuition Payment Reversal (NEVER deletes or directly edits verified payments!).
// - Enforces `fees.payments.approve` permission + mandatory audit reason.
// - Inserts into `public.student_fee_reversals`, marks payment `reversed`, and logs `audit_logs`.

import {
  appendAuditLog,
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
    const instId = tenant.institutionId;

    const paymentId = String(body.payment_id ?? "").trim();
    const reason = String(body.reason ?? "").trim();
    if (!paymentId || reason.length < 4) {
      return jsonResponse(
        { error: "INVALID_INPUT: payment_id and reversal reason (>= 4 chars) are required." },
        400,
      );
    }

    const { data: pay } = await adminClient
      .from("student_fee_payments")
      .select("id, account_id, student_id, amount, payment_status")
      .eq("id", paymentId)
      .eq("institution_id", instId)
      .maybeSingle();

    if (!pay) return jsonResponse({ error: "PAYMENT_NOT_FOUND" }, 404);
    if (pay.payment_status !== "verified") {
      return jsonResponse(
        { error: `ONLY_VERIFIED_PAYMENTS_CAN_BE_REVERSED: status is ${pay.payment_status}.` },
        400,
      );
    }

    const { data: reversal, error: revErr } = await adminClient
      .from("student_fee_reversals")
      .insert({
        institution_id: instId,
        payment_id: pay.id,
        account_id: pay.account_id,
        reversed_amount: pay.amount,
        reason,
        reversed_by: ctx.userId,
      })
      .select("id")
      .single();

    if (revErr || !reversal) {
      return jsonResponse({ error: `REVERSAL_INSERT_FAILED: ${revErr?.message ?? "unknown"}` }, 400);
    }

    await adminClient
      .from("student_fee_payments")
      .update({ payment_status: "reversed" })
      .eq("id", pay.id)
      .eq("institution_id", instId);

    // Recompute student_fee_accounts from verified payments & active charges
    const { data: verifiedPays } = await adminClient
      .from("student_fee_payments")
      .select("amount")
      .eq("institution_id", instId)
      .eq("account_id", pay.account_id)
      .eq("payment_status", "verified");

    const totalPaid = (verifiedPays ?? []).reduce(
      (acc: number, r: { amount?: unknown }) => acc + Number(r.amount ?? 0),
      0,
    );
    const { data: acct } = await adminClient
      .from("student_fee_accounts")
      .select("total_charged, total_discounts, is_exempted")
      .eq("id", pay.account_id)
      .eq("institution_id", instId)
      .maybeSingle();

    if (acct) {
      const balance = Math.max(
        0,
        Number(acct.total_charged ?? 0) - Number(acct.total_discounts ?? 0) - totalPaid,
      );
      const nextStatus = acct.is_exempted ? "exempted" : balance <= 0 ? "clear" : "partial";
      await adminClient
        .from("student_fee_accounts")
        .update({ total_paid: totalPaid, balance_due: balance, account_status: nextStatus })
        .eq("id", pay.account_id)
        .eq("institution_id", instId);
    }

    await appendAuditLog(adminClient, {
      institutionId: instId,
      actorUserId: ctx.userId,
      actorRole: ctx.primaryRole ?? "accountant",
      action: "TUITION_PAYMENT_REVERSED",
      entityType: "student_fee_payments",
      entityId: pay.id,
      reason,
      metadata: { reversal_id: reversal.id, reversed_amount: pay.amount, student_id: pay.student_id },
    });

    return jsonResponse(
      { status: "reversed", reversal_id: reversal.id, payment_id: pay.id, reversed_amount: pay.amount },
      200,
    );
  } catch (err) {
    return jsonResponse({ error: `INTERNAL_ERROR: ${String(err)}` }, 500);
  }
});
