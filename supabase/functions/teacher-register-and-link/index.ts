// SEAS OMR — Stage 2 Edge Function: teacher-register-and-link
// Unified Teacher Profile Lifecycle:
//   1. Create `public.teacher_profiles` WITHOUT requiring an existing auth/user account.
//   2. Optionally attach initial multi-subject / multi-class `public.teacher_assignments`.
//   3. Optionally link an existing same-tenant `public.users` account (zero duplicates,
//      blocks platform/student/foreign-tenant hijacking) OR issue a unified single-use
//      SHA-256 invitation token in `public.account_activation_tokens`.

import {
  appendAuditLog,
  authenticateRequest,
  CORS_HEADERS,
  getAdminClient,
  jsonResponse,
  resolveAuthoritativeTenant,
  sha256Hex,
} from "../_shared/supabase_auth.ts";

function generateInviteCode(): string {
  const bytes = new Uint8Array(6);
  crypto.getRandomValues(bytes);
  return Array.from(bytes)
    .map((b) => b.toString(16).padStart(2, "0"))
    .join("")
    .toUpperCase();
}

async function ensureInstitutionRole(
  adminClient: ReturnType<typeof getAdminClient>,
  params: { userId: string; institutionId: string; roleCode: string; grantedBy: string | null },
): Promise<void> {
  const { data: existingRole } = await adminClient
    .from("user_roles")
    .select("id, is_active")
    .eq("user_id", params.userId)
    .eq("institution_id", params.institutionId)
    .eq("role_scope", "institution")
    .eq("role_code", params.roleCode)
    .maybeSingle();

  if (existingRole?.id) {
    if (!existingRole.is_active) {
      await adminClient
        .from("user_roles")
        .update({ is_active: true, granted_by: params.grantedBy })
        .eq("id", existingRole.id);
    }
    return;
  }

  await adminClient.from("user_roles").insert({
    user_id: params.userId,
    role_code: params.roleCode,
    role_scope: "institution",
    institution_id: params.institutionId,
    is_active: true,
    granted_by: params.grantedBy,
  });
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS_HEADERS });
  if (req.method !== "POST") return jsonResponse({ error: "METHOD_NOT_ALLOWED" }, 405);

  try {
    const adminClient = getAdminClient();
    const { ctx, errorResponse } = await authenticateRequest(req, adminClient);
    if (errorResponse || !ctx) return errorResponse!;

    if (
      !ctx.effectivePermissions.has("teachers.manage") &&
      !ctx.effectivePermissions.has("users.manage") &&
      !ctx.effectivePermissions.has("academic.structure.manage")
    ) {
      return jsonResponse(
        { error: "FORBIDDEN: Requires teachers.manage, users.manage, or academic.structure.manage." },
        403,
      );
    }

    const body = await req.json();
    const tenant = resolveAuthoritativeTenant(ctx, body.institution_id);
    if (tenant.errorResponse || !tenant.institutionId) return tenant.errorResponse!;
    const instId = tenant.institutionId;

    const fullName = String(body.full_name ?? "").trim();
    if (fullName.length < 2) {
      return jsonResponse({ error: "INVALID_INPUT: full_name is required." }, 400);
    }

    const employeeNumber = body.employee_number ?? body.employee_code
      ? String(body.employee_number ?? body.employee_code).trim()
      : null;
    const specialization = body.specialization ? String(body.specialization).trim() : null;
    const phone = body.phone ? String(body.phone).trim() : null;
    const email = body.email ? String(body.email).trim().toLowerCase() : null;
    const accountAction = String(body.account_action ?? "none").trim().toLowerCase(); // none | link_existing | send_invitation

    // Pre-validate `link_existing` & `send_invitation` BEFORE creating profile so failures leave zero orphan rows
    if (accountAction === "send_invitation" && !email && !phone) {
      return jsonResponse(
        { error: "INVALID_INPUT: email or phone is required when issuing a teacher invitation." },
        400,
      );
    }

    let validatedLinkUserId: string | null = null;
    if (accountAction === "link_existing") {
      if (!ctx.effectivePermissions.has("users.manage")) {
        return jsonResponse(
          { error: "FORBIDDEN: Linking an existing user account and granting the teacher role requires users.manage." },
          403,
        );
      }
      const requestedUserId = body.link_user_id ? String(body.link_user_id).trim() : null;
      let userQuery = adminClient
        .from("users")
        .select("id, user_scope, institution_id, is_active, deleted_at")
        .eq("user_scope", "institution")
        .eq("is_active", true)
        .is("deleted_at", null);

      if (requestedUserId) {
        userQuery = userQuery.eq("id", requestedUserId);
      } else if (email) {
        userQuery = userQuery.eq("email_or_username", email);
      } else {
        return jsonResponse({ error: "INVALID_INPUT: link_user_id or email is required for link_existing." }, 400);
      }

      const { data: targetUser } = await userQuery.maybeSingle();
      if (!targetUser) {
        return jsonResponse({ error: "TARGET_USER_NOT_FOUND: No eligible institution account found." }, 404);
      }
      if (String(targetUser.id) === ctx.userId) {
        return jsonResponse({ error: "SELF_ESCALATION_BLOCKED: Cannot self-link and self-grant teacher role." }, 403);
      }

      // Cross-tenant & active-membership safety: reject suspended/disabled memberships too!
      const { data: targetMembership } = await adminClient
        .from("institution_memberships")
        .select("id, membership_status, deleted_at")
        .eq("user_id", targetUser.id)
        .eq("institution_id", instId)
        .maybeSingle();

      if (targetMembership && (targetMembership.membership_status !== "active" || targetMembership.deleted_at !== null)) {
        return jsonResponse(
          { error: "MEMBERSHIP_NOT_ACTIVE: Cannot link a suspended or disabled institution membership." },
          403,
        );
      }
      if (!targetMembership && String(targetUser.institution_id ?? "") !== instId) {
        return jsonResponse(
          { error: "CROSS_TENANT_LINK_FORBIDDEN: Use send_invitation to invite a user from outside this institution." },
          403,
        );
      }

      // Reject incompatible student role in this institution
      const { data: studentRole } = await adminClient
        .from("user_roles")
        .select("id")
        .eq("user_id", targetUser.id)
        .eq("institution_id", instId)
        .eq("role_code", "student")
        .eq("is_active", true)
        .maybeSingle();

      if (studentRole) {
        return jsonResponse(
          { error: "INCOMPATIBLE_ROLE_COMBINATION: Cannot link an active student account as a teacher." },
          400,
        );
      }

      validatedLinkUserId = String(targetUser.id);
    }

    // 1. Insert decoupled teacher profile (user_id NULL initially)
    const { data: profile, error: profErr } = await adminClient
      .from("teacher_profiles")
      .insert({
        institution_id: instId,
        full_name: fullName,
        employee_number: employeeNumber,
        specialization,
        phone,
        email,
        employment_status: "active",
      })
      .select("id, full_name, employee_number, specialization")
      .single();

    if (profErr || !profile) {
      return jsonResponse({ error: `TEACHER_PROFILE_CREATE_FAILED: ${profErr?.message ?? "unknown"}` }, 400);
    }

    // 2. Optional initial multi-subject / multi-class assignments
    const assignments = Array.isArray(body.assignments) ? body.assignments : [];
    const createdAssignments: string[] = [];
    for (const item of assignments) {
      if (!item?.academic_unit_id || !item?.subject_id || !item?.academic_year_id) continue;
      const { data: ta } = await adminClient
        .from("teacher_assignments")
        .insert({
          institution_id: instId,
          teacher_profile_id: profile.id,
          academic_unit_id: String(item.academic_unit_id),
          subject_id: String(item.subject_id),
          academic_year_id: String(item.academic_year_id),
          is_active: true,
          assignment_status: "active",
        })
        .select("id")
        .maybeSingle();
      if (ta?.id) createdAssignments.push(String(ta.id));
    }

    let linkedUserId: string | null = null;
    let invitationCode: string | null = null;

    // 3a. Link validated same-tenant account without duplicates
    if (accountAction === "link_existing" && validatedLinkUserId) {
      const { error: linkErr } = await adminClient
        .from("teacher_profiles")
        .update({ user_id: validatedLinkUserId })
        .eq("id", profile.id)
        .eq("institution_id", instId);

      if (linkErr) {
        return jsonResponse({ error: `TEACHER_LINK_FAILED: ${linkErr.message}` }, 400);
      }

      await adminClient.from("institution_memberships").upsert(
        {
          user_id: validatedLinkUserId,
          institution_id: instId,
          membership_status: "active",
          invited_by: ctx.userId,
        },
        { onConflict: "user_id,institution_id" },
      );

      await ensureInstitutionRole(adminClient, {
        userId: validatedLinkUserId,
        institutionId: instId,
        roleCode: "teacher",
        grantedBy: ctx.userId,
      });

      await adminClient
        .from("teacher_assignments")
        .update({ teacher_id: validatedLinkUserId })
        .eq("institution_id", instId)
        .eq("teacher_profile_id", profile.id);

      linkedUserId = validatedLinkUserId;
    } else if (accountAction === "send_invitation") {
      // 3b. Issue unified single-use SHA-256 invitation token (reuses account_activation_tokens!)
      const rawCode = generateInviteCode();
      const tokenHash = await sha256Hex(`${instId}:${rawCode}`);
      const expiresAt = new Date(Date.now() + 7 * 24 * 60 * 60 * 1000).toISOString();

      // Only pass created_by if actor's primary users.institution_id matches instId (composite FK safety)
      const { data: actorUserRow } = await adminClient
        .from("users")
        .select("institution_id")
        .eq("id", ctx.userId)
        .maybeSingle();
      const safeCreatedBy = actorUserRow?.institution_id === instId ? ctx.userId : null;

      const { error: invErr } = await adminClient.from("account_activation_tokens").insert({
        institution_id: instId,
        user_id: null,
        invitation_type: "invitation",
        target_role: "teacher",
        invite_email: email,
        invite_phone: phone,
        teacher_profile_id: profile.id,
        token_hash: tokenHash,
        expires_at: expiresAt,
        created_by: safeCreatedBy,
      });

      if (invErr) {
        return jsonResponse({ error: `INVITATION_CREATE_FAILED: ${invErr.message}` }, 500);
      }
      invitationCode = rawCode;
    }

    await appendAuditLog(adminClient, {
      institutionId: instId,
      actorUserId: ctx.userId,
      actorRole: ctx.primaryRole ?? "institution_admin",
      action: "TEACHER_PROFILE_REGISTERED",
      entityType: "teacher_profiles",
      entityId: profile.id,
      metadata: {
        account_action: accountAction,
        linked_user_id: linkedUserId,
        assignments_count: createdAssignments.length,
        invitation_issued: invitationCode !== null,
      },
    });

    return jsonResponse(
      {
        status: "created",
        teacher_profile: profile,
        assignment_ids: createdAssignments,
        linked_user_id: linkedUserId,
        invitation_code: invitationCode,
      },
      201,
    );
  } catch (err) {
    return jsonResponse({ error: `INTERNAL_ERROR: ${String(err)}` }, 500);
  }
});
