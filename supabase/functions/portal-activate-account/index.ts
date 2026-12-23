// SEAS OMR — Unified Account Activation & Invitation Acceptance Edge Function
// Evolves `portal-activate-account` (ZERO duplicate functions!) to handle:
//   1. `invitation_type = 'activation'` (Students & Guardians with pre-provisioned user_id)
//   2. `invitation_type = 'invitation'` (Teachers & Staff accepting an institution invite)
// Security Invariants:
//   - Anti-Enumeration: uniform 400 error on ANY mismatch, expiry, revocation, or reuse.
//   - Never permits platform role grants via invitation tokens.
//   - Atomically consumes single-use SHA-256 token and links `teacher_profile_id` when present.

import {
  appendAuditLog,
  CORS_HEADERS,
  getAdminClient,
  jsonResponse,
  sha256Hex,
} from "../_shared/supabase_auth.ts";

const UNIFORM_FAIL_MSG = "INVALID_ACTIVATION_CREDENTIALS: Unable to verify activation details.";
const ALLOWED_INSTITUTION_ROLES = new Set([
  "institution_admin",
  "academic_manager",
  "exam_manager",
  "teacher",
  "omr_operator",
  "answer_reviewer",
  "results_approver",
  "accountant",
  "student",
  "guardian",
]);

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS_HEADERS });
  if (req.method !== "POST") return jsonResponse({ error: "METHOD_NOT_ALLOWED" }, 405);

  try {
    const adminClient = getAdminClient();
    const body = await req.json();
    const instCode = String(body.institution_code ?? "").trim().toLowerCase();
    const identifier = String(body.academic_or_seating_number ?? body.email ?? "").trim();
    const activationCode = String(body.activation_code ?? "").trim().toUpperCase();
    const newPassword = String(body.new_password ?? "");
    const fullNameInput = String(body.full_name ?? "").trim();

    if (!instCode || !identifier || !activationCode || newPassword.length < 8) {
      return jsonResponse({ error: UNIFORM_FAIL_MSG }, 400);
    }

    const { data: inst } = await adminClient
      .from("institutions")
      .select("id, is_active")
      .eq("code", instCode)
      .maybeSingle();

    if (!inst || !inst.is_active) {
      return jsonResponse({ error: UNIFORM_FAIL_MSG }, 400);
    }

    const tokenHash = await sha256Hex(`${inst.id}:${activationCode}`);
    const { data: tokenRow } = await adminClient
      .from("account_activation_tokens")
      .select(
        "id, user_id, invitation_type, target_role, student_id, teacher_profile_id, invite_email, invite_phone, expires_at, consumed_at, revoked_at",
      )
      .eq("institution_id", inst.id)
      .eq("token_hash", tokenHash)
      .maybeSingle();

    if (
      !tokenRow ||
      tokenRow.consumed_at !== null ||
      tokenRow.revoked_at !== null ||
      new Date(tokenRow.expires_at).getTime() <= Date.now() ||
      !ALLOWED_INSTITUTION_ROLES.has(String(tokenRow.target_role))
    ) {
      return jsonResponse({ error: UNIFORM_FAIL_MSG }, 400);
    }

    // Verify identity binding depending on token type
    if (tokenRow.student_id) {
      const { data: stu } = await adminClient
        .from("students")
        .select("id, academic_number, seating_number")
        .eq("institution_id", inst.id)
        .eq("id", tokenRow.student_id)
        .maybeSingle();

      if (!stu || (stu.academic_number !== identifier && stu.seating_number !== identifier)) {
        return jsonResponse({ error: UNIFORM_FAIL_MSG }, 400);
      }
    } else if (tokenRow.invitation_type === "invitation") {
      const normalizedId = identifier.toLowerCase();
      const emailMatch = tokenRow.invite_email && String(tokenRow.invite_email).toLowerCase() === normalizedId;
      const phoneMatch = tokenRow.invite_phone && String(tokenRow.invite_phone).toLowerCase() === normalizedId;
      if ((tokenRow.invite_email || tokenRow.invite_phone) && !emailMatch && !phoneMatch) {
        return jsonResponse({ error: UNIFORM_FAIL_MSG }, 400);
      }
    }

    // Atomically consume single-use token BEFORE mutating credentials
    const { data: consumed, error: consumeErr } = await adminClient
      .from("account_activation_tokens")
      .update({ consumed_at: new Date().toISOString() })
      .eq("id", tokenRow.id)
      .is("consumed_at", null)
      .select("id")
      .maybeSingle();

    if (consumeErr || !consumed) {
      return jsonResponse({ error: UNIFORM_FAIL_MSG }, 400);
    }

    let resolvedUserId: string | null = tokenRow.user_id ? String(tokenRow.user_id) : null;

    if (resolvedUserId) {
      // Pre-provisioned account activation (Student / Guardian / Pre-created staff)
      const { error: pwErr } = await adminClient.auth.admin.updateUserById(resolvedUserId, {
        password: newPassword,
      });
      if (pwErr) {
        return jsonResponse({ error: "PASSWORD_UPDATE_FAILED: Please contact school administration." }, 500);
      }
      await adminClient.from("users").update({ must_change_password: false }).eq("id", resolvedUserId);
    } else {
      // Teacher / Staff invitation acceptance: create or reuse auth account by email
      const inviteEmail = String(tokenRow.invite_email ?? identifier).trim().toLowerCase();
      const { data: existingProfile } = await adminClient
        .from("users")
        .select("id")
        .eq("email_or_username", inviteEmail)
        .is("deleted_at", null)
        .maybeSingle();

      if (existingProfile?.id) {
        const { data: existingDetail } = await adminClient
          .from("users")
          .select("id, user_scope, is_active")
          .eq("id", existingProfile.id)
          .maybeSingle();
        if (!existingDetail || existingDetail.user_scope !== "institution" || !existingDetail.is_active) {
          return jsonResponse({ error: UNIFORM_FAIL_MSG }, 400);
        }
        resolvedUserId = String(existingProfile.id);
      } else {
        const { data: createdAuth, error: createAuthErr } = await adminClient.auth.admin.createUser({
          email: inviteEmail,
          password: newPassword,
          email_confirm: true,
        });
        if (createAuthErr || !createdAuth?.user?.id) {
          return jsonResponse({ error: "ACCOUNT_PROVISION_FAILED: Unable to create invited account." }, 500);
        }
        resolvedUserId = createdAuth.user.id;

        const displayName = fullNameInput.length >= 2 ? fullNameInput : inviteEmail.split("@")[0];
        await adminClient.from("users").insert({
          id: resolvedUserId,
          institution_id: inst.id,
          user_scope: "institution",
          full_name: displayName,
          email_or_username: inviteEmail,
          role: tokenRow.target_role,
          is_active: true,
          must_change_password: false,
        });
      }

      // Bind active membership & canonical role in target institution (safe for partial unique index)
      await adminClient.from("institution_memberships").upsert(
        {
          user_id: resolvedUserId,
          institution_id: inst.id,
          membership_status: "active",
        },
        { onConflict: "user_id,institution_id" },
      );

      const { data: existingRole } = await adminClient
        .from("user_roles")
        .select("id, is_active")
        .eq("user_id", resolvedUserId)
        .eq("institution_id", inst.id)
        .eq("role_scope", "institution")
        .eq("role_code", tokenRow.target_role)
        .maybeSingle();

      if (existingRole?.id) {
        if (!existingRole.is_active) {
          await adminClient
            .from("user_roles")
            .update({ is_active: true })
            .eq("id", existingRole.id);
        }
      } else {
        await adminClient.from("user_roles").insert({
          user_id: resolvedUserId,
          role_code: tokenRow.target_role,
          role_scope: "institution",
          institution_id: inst.id,
          is_active: true,
        });
      }

      // Link decoupled teacher profile & backfill teacher_assignments.teacher_id
      if (tokenRow.teacher_profile_id) {
        await adminClient
          .from("teacher_profiles")
          .update({ user_id: resolvedUserId })
          .eq("id", tokenRow.teacher_profile_id)
          .eq("institution_id", inst.id);

        await adminClient
          .from("teacher_assignments")
          .update({ teacher_id: resolvedUserId })
          .eq("institution_id", inst.id)
          .eq("teacher_profile_id", tokenRow.teacher_profile_id);
      }
    }

    await appendAuditLog(adminClient, {
      institutionId: inst.id,
      actorUserId: resolvedUserId,
      actorRole: String(tokenRow.target_role),
      action: tokenRow.invitation_type === "invitation"
        ? "INSTITUTION_INVITATION_ACCEPTED"
        : "PORTAL_ACCOUNT_ACTIVATED",
      entityType: "users",
      entityId: resolvedUserId,
      metadata: {
        invitation_type: tokenRow.invitation_type,
        target_role: tokenRow.target_role,
        teacher_profile_id: tokenRow.teacher_profile_id ?? null,
      },
    });

    return jsonResponse(
      {
        status: "activated",
        user_id: resolvedUserId,
        invitation_type: tokenRow.invitation_type,
        message: "Account activated. Sign in with your credentials.",
      },
      200,
    );
  } catch (err) {
    return jsonResponse({ error: `INTERNAL_ERROR: ${String(err)}` }, 500);
  }
});
