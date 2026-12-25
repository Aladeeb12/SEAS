// SEAS OMR — Pilot Edge Function: student-register-with-guardian
// Linked Accounts Workflow:
//   1. Registers student under caller's authoritative institution.
//   2. Automatically searches for an existing Guardian by normalized phone or email
//      inside the same institution (ZERO duplicate guardian accounts!).
//   3. Reuses existing guardian OR creates a new guardian record, then links M:N
//      in `student_guardians` with explicit relationship & permissions.
//   4. Optionally generates a SHA-256 hashed single-use time-limited activation code
//      (plaintext returned ONCE to admin for secure institutional handoff).

import {
  appendAuditLog,
  authenticateRequest,
  CORS_HEADERS,
  getAdminClient,
  jsonResponse,
  normalizePhone,
  resolveAuthoritativeTenant,
  sha256Hex,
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

    if (!ctx.effectivePermissions.has("students.manage")) {
      return jsonResponse({ error: "FORBIDDEN: Requires students.manage permission." }, 403);
    }

    const academicNumber = String(body.academic_number ?? "").trim();
    const fullName = String(body.full_name ?? "").trim();
    if (!academicNumber || !fullName) {
      return jsonResponse({ error: "INVALID_INPUT: academic_number and full_name are required." }, 400);
    }

    // 1. Upsert Student
    const { data: student, error: stuErr } = await adminClient
      .from("students")
      .upsert(
        {
          institution_id: institutionId,
          academic_unit_id: body.academic_unit_id ?? null,
          academic_number: academicNumber,
          seating_number: body.seating_number ?? null,
          full_name: fullName,
          class_section: body.class_section ?? null,
          guardian_phone: body.guardian?.phone ?? body.guardian_phone ?? null,
          enrollment_status: body.enrollment_status ?? "active",
        },
        { onConflict: "institution_id,academic_number" },
      )
      .select("id, academic_number, full_name, user_id, enrollment_status")
      .single();

    if (stuErr || !student) {
      return jsonResponse({ error: `STUDENT_UPSERT_FAILED: ${stuErr?.message ?? "unknown"}` }, 400);
    }

    // 2. Auto-match existing Guardian OR create new Guardian (Linked Accounts — zero duplication)
    let guardianId: string | null = null;
    let guardianReused = false;
    const gInput = body.guardian;
    if (gInput && (gInput.phone || gInput.email || gInput.full_name)) {
      const cleanPhone = normalizePhone(gInput.phone);
      const cleanEmail = String(gInput.email ?? "").trim().toLowerCase();

      const { data: existingGuardians } = await adminClient
        .from("guardians")
        .select("id, full_name, phone, email")
        .eq("institution_id", institutionId)
        .is("deleted_at", null);

      const matched = (existingGuardians ?? []).find((g) => {
        const gp = normalizePhone(g.phone);
        const ge = String(g.email ?? "").trim().toLowerCase();
        return (cleanPhone && gp === cleanPhone) || (cleanEmail && ge === cleanEmail);
      });

      if (matched) {
        guardianId = String(matched.id);
        guardianReused = true;
      } else if (gInput.full_name) {
        const { data: createdG, error: gErr } = await adminClient
          .from("guardians")
          .insert({
            institution_id: institutionId,
            full_name: String(gInput.full_name).trim(),
            phone: gInput.phone ? String(gInput.phone).trim() : null,
            email: cleanEmail || null,
            is_active: true,
          })
          .select("id")
          .single();
        if (gErr || !createdG) {
          return jsonResponse({ error: `GUARDIAN_CREATE_FAILED: ${gErr?.message ?? "unknown"}` }, 400);
        }
        guardianId = String(createdG.id);
      }

      if (guardianId) {
        await adminClient.from("student_guardians").upsert(
          {
            institution_id: institutionId,
            student_id: student.id,
            guardian_id: guardianId,
            relationship_type: String(gInput.relationship_type ?? "father"),
            can_view_results: gInput.can_view_results !== false,
            can_view_schedule: gInput.can_view_schedule !== false,
            can_receive_announcements: gInput.can_receive_announcements !== false,
            deleted_at: null,
          },
          { onConflict: "institution_id,student_id,guardian_id" },
        );
      }
    }

    // 3. Optional single-use student activation token.
    let activationCodeOnce: string | null = null;
    let guardianActivationCodeOnce: string | null = null;
    if (body.issue_activation_code === true && student.user_id) {
      const rand = crypto.getRandomValues(new Uint8Array(6));
      activationCodeOnce = Array.from(rand)
        .map((b) => (b % 36).toString(36).toUpperCase())
        .join("");
      const tokenHash = await sha256Hex(`${institutionId}:${activationCodeOnce}`);
      const expiresAt = new Date(Date.now() + 72 * 3600 * 1000).toISOString();

      await adminClient.from("account_activation_tokens").insert({
        institution_id: institutionId,
        user_id: student.user_id,
        target_role: "student",
        student_id: student.id,
        token_hash: tokenHash,
        expires_at: expiresAt,
        created_by: ctx.userId,
      });
    }

    // 4. Optional Guardian Activation: bind the token to this exact student,
    // guardian record, and the phone already stored by the institution.
    if (body.issue_guardian_activation_code === true && guardianId) {
      const { data: guardian, error: guardianErr } = await adminClient
        .from("guardians")
        .select("id, user_id, full_name, phone, is_active")
        .eq("institution_id", institutionId)
        .eq("id", guardianId)
        .is("deleted_at", null)
        .maybeSingle();

      if (guardianErr || !guardian || !guardian.is_active || !String(guardian.phone ?? "").trim()) {
        return jsonResponse({ error: "GUARDIAN_ACTIVATION_REQUIRES_ACTIVE_GUARDIAN_PHONE" }, 400);
      }

      // A guardian can activate only once. If already linked to an Auth user,
      // do not issue a new token that could act as a password-reset bypass.
      if (!guardian.user_id) {
        // Revoke any earlier unused code for this guardian, regardless of student.
        await adminClient
          .from("account_activation_tokens")
          .update({ revoked_at: new Date().toISOString() })
          .eq("institution_id", institutionId)
          .eq("guardian_id", guardianId)
          .eq("target_role", "guardian")
          .is("consumed_at", null)
          .is("revoked_at", null);

        const guardianRand = crypto.getRandomValues(new Uint8Array(6));
        guardianActivationCodeOnce = Array.from(guardianRand)
          .map((b) => (b % 36).toString(36).toUpperCase())
          .join("");
        const guardianTokenHash = await sha256Hex(`${institutionId}:${guardianActivationCodeOnce}`);
        const guardianExpiresAt = new Date(Date.now() + 72 * 3600 * 1000).toISOString();

        const { error: guardianTokenErr } = await adminClient.from("account_activation_tokens").insert({
          institution_id: institutionId,
          user_id: null,
          target_role: "guardian",
          student_id: student.id,
          guardian_id: guardianId,
          invite_phone: String(guardian.phone).trim(),
          token_hash: guardianTokenHash,
          expires_at: guardianExpiresAt,
          created_by: ctx.userId,
        });
        if (guardianTokenErr) {
          if (guardianTokenErr.code === "23505") {
            return jsonResponse({ error: "GUARDIAN_ACTIVATION_ALREADY_ISSUED_RETRY" }, 409);
          }
          return jsonResponse({ error: "GUARDIAN_ACTIVATION_TOKEN_ISSUE_FAILED" }, 500);
        }
      }
    }

    await appendAuditLog(adminClient, {
      institutionId,
      actorUserId: ctx.userId,
      actorRole: ctx.primaryRole ?? "institution_admin",
      action: "STUDENT_REGISTERED_WITH_LINKED_GUARDIAN",
      entityType: "students",
      entityId: student.id,
      metadata: {
        academic_number: academicNumber,
        guardian_id: guardianId,
        guardian_reused: guardianReused,
        guardian_activation_issued: guardianActivationCodeOnce !== null,
      },
    });

    return jsonResponse(
      {
        student_id: student.id,
        enrollment_status: student.enrollment_status,
        guardian_id: guardianId,
        guardian_reused: guardianReused,
        activation_code_once: activationCodeOnce,
        guardian_activation_code_once: guardianActivationCodeOnce,
      },
      201,
    );
  } catch (err) {
    return jsonResponse({ error: `INTERNAL_ERROR: ${String(err)}` }, 500);
  }
});
