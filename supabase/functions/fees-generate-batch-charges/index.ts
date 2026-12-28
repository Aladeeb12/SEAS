// SEAS OMR — Stage 2 Edge Function: fees-generate-batch-charges
// Server-Authoritative Idempotent Batch Tuition Fee Generation.
// - Enforces `fees.manage` permission & verified active tenant.
// - Generates deterministic `idempotency_key` per (institution, year, category, batch_key, student)
//   so repeated calls NEVER duplicate student charges.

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

    if (!ctx.effectivePermissions.has("fees.manage")) {
      return jsonResponse({ error: "FORBIDDEN: Requires fees.manage permission." }, 403);
    }

    const body = await req.json();
    const tenant = resolveAuthoritativeTenant(ctx, body.institution_id);
    if (tenant.errorResponse || !tenant.institutionId) return tenant.errorResponse!;
    const instId = tenant.institutionId;

    const academicYearId = String(body.academic_year_id ?? "").trim();
    const categoryId = String(body.category_id ?? "").trim();
    const targetScope = String(body.target_scope ?? "all").trim();
    const targetAcademicUnitId = body.target_academic_unit_id ? String(body.target_academic_unit_id).trim() : null;
    const grossAmount = Number(body.gross_amount ?? body.amount ?? 0);
    const discountAmount = Number(body.discount_amount ?? 0);
    const dueDate = body.due_date ? String(body.due_date).trim() : null;
    const installmentNumber = Number(body.installment_number ?? 1);
    const batchKey = String(body.batch_key ?? "").trim();
    const description = String(body.description ?? body.notes ?? "Tuition Charge").trim();

    if (
      !academicYearId ||
      !categoryId ||
      !batchKey ||
      !(grossAmount > 0) ||
      discountAmount < 0 ||
      discountAmount > grossAmount ||
      !["student", "section", "class", "level", "all"].includes(targetScope)
    ) {
      return jsonResponse(
        { error: "INVALID_INPUT: academic_year_id, category_id, batch_key, and valid gross_amount are required." },
        400,
      );
    }

    const targetStudentId = body.student_id ? String(body.student_id).trim() : null;
    if (["section", "class", "level"].includes(targetScope) && !targetAcademicUnitId) {
      return jsonResponse(
        { error: "INVALID_INPUT: target_academic_unit_id is required for section/class/level scope." },
        400,
      );
    }
    if (targetScope === "student" && !targetStudentId) {
      return jsonResponse(
        { error: "INVALID_INPUT: student_id is required for student scope." },
        400,
      );
    }

    const { data: catRow } = await adminClient
      .from("fee_categories")
      .select("id, currency_code")
      .eq("institution_id", instId)
      .eq("id", categoryId)
      .maybeSingle();

    if (!catRow) {
      return jsonResponse({ error: "FEE_CATEGORY_NOT_FOUND" }, 404);
    }

    let stuQuery = adminClient
      .from("students")
      .select("id")
      .eq("institution_id", instId)
      .eq("enrollment_status", "active")
      .is("deleted_at", null);

    if (["section", "class", "level"].includes(targetScope) && targetAcademicUnitId) {
      stuQuery = stuQuery.eq("academic_unit_id", targetAcademicUnitId);
    } else if (targetScope === "student" && targetStudentId) {
      stuQuery = stuQuery.eq("id", targetStudentId);
    }

    const { data: students, error: stuErr } = await stuQuery;
    if (stuErr) {
      return jsonResponse({ error: `STUDENT_QUERY_FAILED: ${stuErr.message}` }, 500);
    }

    let createdCount = 0;
    let skippedCount = 0;
    const createdCharges: Array<{
      charge_id: string;
      account_id: string;
      student_id: string;
      idempotency_key: string;
    }> = [];

    for (const stu of students ?? []) {
      const idempotencyKey = `${instId}:${academicYearId}:${categoryId}:${batchKey}:${stu.id}`;
      const { data: existing } = await adminClient
        .from("student_fee_charges")
        .select("id")
        .eq("institution_id", instId)
        .eq("idempotency_key", idempotencyKey)
        .is("deleted_at", null)
        .maybeSingle();

      if (existing) {
        skippedCount += 1;
        continue;
      }

      // Ensure student_fee_account exists for (institution_id, student_id, academic_year_id)
      let { data: acct } = await adminClient
        .from("student_fee_accounts")
        .select("id")
        .eq("institution_id", instId)
        .eq("student_id", stu.id)
        .eq("academic_year_id", academicYearId)
        .maybeSingle();

      if (!acct) {
        const { data: createdAcct } = await adminClient
          .from("student_fee_accounts")
          .insert({
            institution_id: instId,
            student_id: stu.id,
            academic_year_id: academicYearId,
            currency_code: catRow.currency_code ?? "YER",
          })
          .select("id")
          .single();
        acct = createdAcct;
      }

      if (!acct?.id) {
        skippedCount += 1;
        continue;
      }

      const { data: insertedCharge, error: insErr } = await adminClient
        .from("student_fee_charges")
        .insert({
          institution_id: instId,
          account_id: acct.id,
          student_id: stu.id,
          fee_category_id: categoryId,
          description,
          gross_amount: grossAmount,
          discount_amount: discountAmount,
          due_date: dueDate,
          installment_number: installmentNumber,
          idempotency_key: idempotencyKey,
          target_scope: targetScope,
          target_academic_unit_id: targetAcademicUnitId,
          created_by: ctx.userId,
        })
        .select("id")
        .single();

      if (!insErr && insertedCharge?.id) {
        await adminClient.rpc("seas_svc_recalculate_student_fee_account", {
          p_account_id: acct.id,
        });
        createdCharges.push({
          charge_id: String(insertedCharge.id),
          account_id: String(acct.id),
          student_id: String(stu.id),
          idempotency_key: idempotencyKey,
        });
        createdCount += 1;
      } else {
        skippedCount += 1;
      }
    }

    await appendAuditLog(adminClient, {
      institutionId: instId,
      actorUserId: ctx.userId,
      actorRole: ctx.primaryRole ?? "accountant",
      action: "BATCH_FEE_CHARGES_GENERATED",
      entityType: "student_fee_charges",
      metadata: {
        batch_key: batchKey,
        target_scope: targetScope,
        created_count: createdCount,
        skipped_count: skippedCount,
        gross_amount: grossAmount,
        discount_amount: discountAmount,
      },
    });

    return jsonResponse(
      {
        status: "completed",
        batch_key: batchKey,
        created_count: createdCount,
        skipped_count: skippedCount,
        created_charges: createdCharges,
      },
      200,
    );
  } catch (err) {
    return jsonResponse({ error: `INTERNAL_ERROR: ${String(err)}` }, 500);
  }
});
