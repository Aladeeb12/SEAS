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

    // The institution switch is authoritative. Do not create student fee
    // accounts or attempt a batch when the fee feature is disabled.
    const { data: institutionRow, error: institutionError } = await adminClient
      .from("institutions")
      .select("fees_enabled")
      .eq("id", instId)
      .maybeSingle();

    if (institutionError) {
      return jsonResponse({ error: "INSTITUTION_FEE_SETTINGS_UNAVAILABLE" }, 500);
    }
    if (!institutionRow) {
      return jsonResponse({ error: "INSTITUTION_NOT_FOUND" }, 404);
    }
    if (institutionRow.fees_enabled !== true) {
      return jsonResponse({ error: "FEES_DISABLED: enable institution fees before generating charges." }, 409);
    }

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

    const { data: catRow, error: categoryError } = await adminClient
      .from("fee_categories")
      .select("id, currency_code")
      .eq("institution_id", instId)
      .eq("id", categoryId)
      .maybeSingle();

    if (categoryError) {
      return jsonResponse({ error: "FEE_CATEGORY_LOOKUP_FAILED" }, 500);
    }
    if (!catRow) {
      return jsonResponse({ error: "FEE_CATEGORY_NOT_FOUND" }, 404);
    }

    let stuQuery = adminClient
      .from("students")
      .select("id")
      .eq("institution_id", instId)
      .eq("enrollment_status", "active")
      .is("deleted_at", null);

    if (targetScope !== "all" && targetAcademicUnitId) {
      stuQuery = stuQuery.eq("academic_unit_id", targetAcademicUnitId);
    } else if (targetScope === "student" && body.student_id) {
      stuQuery = stuQuery.eq("id", String(body.student_id));
    }

    const { data: students, error: stuErr } = await stuQuery;
    if (stuErr) {
      return jsonResponse({ error: `STUDENT_QUERY_FAILED: ${stuErr.message}` }, 500);
    }

    let createdCount = 0;
    let skippedCount = 0;

    for (const stu of students ?? []) {
      const idempotencyKey = `${instId}:${academicYearId}:${categoryId}:${batchKey}:${stu.id}`;
      const { data: existing, error: existingError } = await adminClient
        .from("student_fee_charges")
        .select("id")
        .eq("institution_id", instId)
        .eq("idempotency_key", idempotencyKey)
        .is("deleted_at", null)
        .maybeSingle();

      if (existingError) {
        return jsonResponse({ error: "EXISTING_FEE_CHARGE_LOOKUP_FAILED" }, 500);
      }
      if (existing) {
        skippedCount += 1;
        continue;
      }

      // Ensure student_fee_account exists for (institution_id, student_id, academic_year_id)
      const { data: foundAccount, error: accountLookupError } = await adminClient
        .from("student_fee_accounts")
        .select("id")
        .eq("institution_id", instId)
        .eq("student_id", stu.id)
        .eq("academic_year_id", academicYearId)
        .maybeSingle();

      if (accountLookupError) {
        return jsonResponse({ error: "FEE_ACCOUNT_LOOKUP_FAILED" }, 500);
      }

      let acct = foundAccount;
      if (!acct) {
        const { data: createdAcct, error: accountInsertError } = await adminClient
          .from("student_fee_accounts")
          .insert({
            institution_id: instId,
            student_id: stu.id,
            academic_year_id: academicYearId,
            currency_code: catRow.currency_code ?? "YER",
          })
          .select("id")
          .single();

        if (accountInsertError?.code === "23505") {
          // Another request may have created the same account concurrently.
          const { data: racedAccount, error: racedLookupError } = await adminClient
            .from("student_fee_accounts")
            .select("id")
            .eq("institution_id", instId)
            .eq("student_id", stu.id)
            .eq("academic_year_id", academicYearId)
            .maybeSingle();
          if (racedLookupError || !racedAccount) {
            return jsonResponse({ error: "FEE_ACCOUNT_CONCURRENT_CREATE_FAILED" }, 500);
          }
          acct = racedAccount;
        } else if (accountInsertError) {
          return jsonResponse({ error: "FEE_ACCOUNT_CREATE_FAILED" }, 500);
        } else {
          acct = createdAcct;
        }
      }

      if (!acct?.id) {
        return jsonResponse({ error: "FEE_ACCOUNT_CREATE_FAILED" }, 500);
      }

      const { error: insErr } = await adminClient.from("student_fee_charges").insert({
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
      });

      if (!insErr) {
        createdCount += 1;
      } else if (insErr.code === "23505") {
        // Idempotent concurrent retry: the unique ledger key already exists.
        skippedCount += 1;
      } else if (insErr.message.includes("FEES_DISABLED")) {
        // The institution may have disabled fees after the initial check.
        return jsonResponse({ error: "FEES_DISABLED: institution fees were disabled during batch generation." }, 409);
      } else {
        return jsonResponse({ error: "FEE_CHARGE_INSERT_FAILED" }, 500);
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
      },
      200,
    );
  } catch (err) {
    return jsonResponse({ error: `INTERNAL_ERROR: ${String(err)}` }, 500);
  }
});
