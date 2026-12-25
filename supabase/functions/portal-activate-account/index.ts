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

function normalizePhoneForAuth(raw: string): string | null {
  const trimmed = raw.trim();
  const digits = trimmed.replace(/\D/g, "");
  if (trimmed.startsWith("+") && digits.length >= 9) return `+${digits}`;
  if (digits.startsWith("00") && digits.length >= 11) return `+${digits.slice(2)}`;
  if (digits.startsWith("967") && digits.length === 12) return `+${digits}`;
  if (digits.length === 10 && digits.startsWith("07")) return `+967${digits.slice(1)}`;
  if (digits.length === 9 && digits.startsWith("7")) return `+967${digits}`;
  return null;
}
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
    const guardianPhoneInput = String(body.guardian_phone ?? "").trim();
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
        "id, user_id, invitation_type, target_role, student_id, guardian_id, teacher_profile_id, invite_email, invite_phone, expires_at, consumed_at, revoked_at",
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

    // Verify student binding and keep the student row for Guardian relationship checks.
    let linkedStudent: { id: string; academic_number: string; seating_number: string | null } | null = null;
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
      linkedStudent = {
        id: String(stu.id),
        academic_number: String(stu.academic_number),
        seating_number: stu.seating_number == null ? null : String(stu.seating_number),
      };
    } else if (tokenRow.invitation_type === "invitation") {
      const normalizedId = identifier.toLowerCase();
      const emailMatch = tokenRow.invite_email && String(tokenRow.invite_email).toLowerCase() === normalizedId;
      const phoneMatch = tokenRow.invite_phone && String(tokenRow.invite_phone).toLowerCase() === normalizedId;
      if ((tokenRow.invite_email || tokenRow.invite_phone) && !emailMatch && !phoneMatch) {
        return jsonResponse({ error: UNIFORM_FAIL_MSG }, 400);
      }
    }

    // Guardian activation must match both the school's stored phone AND the
    // actual student_guardians relationship; a student number alone is not enough.
    let guardianRecord: { id: string; user_id: string | null; full_name: string; phone: string; is_active: boolean } | null = null;
    let guardianPhoneForAuth: string | null = null;
    if (String(tokenRow.target_role) === "guardian") {
      if (!tokenRow.guardian_id || !linkedStudent || guardianPhoneInput.length === 0) {
        return jsonResponse({ error: UNIFORM_FAIL_MSG }, 400);
      }

      const { data: guardian } = await adminClient
        .from("guardians")
        .select("id, user_id, full_name, phone, is_active")
        .eq("institution_id", inst.id)
        .eq("id", tokenRow.guardian_id)
        .is("deleted_at", null)
        .maybeSingle();

      const { data: studentGuardian } = await adminClient
        .from("student_guardians")
        .select("id")
        .eq("institution_id", inst.id)
        .eq("student_id", linkedStudent.id)
        .eq("guardian_id", tokenRow.guardian_id)
        .eq("can_view_results", true)
        .is("deleted_at", null)
        .maybeSingle();

      const storedDigits = String(guardian?.phone ?? "").replace(/\D/g, "");
      const enteredDigits = guardianPhoneInput.replace(/\D/g, "");
      if (
        !guardian ||
        !guardian.is_active ||
        !studentGuardian ||
        storedDigits.length < 9 ||
        enteredDigits.length < 9 ||
        storedDigits.slice(-9) !== enteredDigits.slice(-9)
      ) {
        return jsonResponse({ error: UNIFORM_FAIL_MSG }, 400);
      }

      // A token with no bound user may create the guardian account only once.
      // Any other previously issued code must not become a password-reset route.
      if (guardian.user_id && String(guardian.user_id) !== String(tokenRow.user_id ?? "")) {
        return jsonResponse({ error: UNIFORM_FAIL_MSG }, 400);
      }
      guardianRecord = {
        id: String(guardian.id),
        user_id: guardian.user_id == null ? null : String(guardian.user_id),
        full_name: String(guardian.full_name),
        phone: String(guardian.phone),
        is_active: Boolean(guardian.is_active),
      };
      guardianPhoneForAuth = normalizePhoneForAuth(guardianRecord.phone);
      if (!guardianPhoneForAuth) return jsonResponse({ error: UNIFORM_FAIL_MSG }, 400);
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

    let resolvedUserId: string | null = tokenRow.user_id
      ? String(tokenRow.user_id)
      : (guardianRecord?.user_id ?? null);

    if (resolvedUserId) {
      // Pre-provisioned account activation (Student / Guardian / Pre-created staff).
      const authUpdate: Record<string, unknown> = { password: newPassword };
      if (guardianPhoneForAuth) {
        authUpdate.phone = guardianPhoneForAuth;
        authUpdate.phone_confirm = true;
      }
      const { error: pwErr } = await adminClient.auth.admin.updateUserById(resolvedUserId, authUpdate);
      if (pwErr) {
        return jsonResponse({ error: "PASSWORD_UPDATE_FAILED: Please contact school administration." }, 500);
      }
      const profileUpdate: Record<string, unknown> = { must_change_password: false };
      if (guardianPhoneForAuth) profileUpdate.phone = guardianPhoneForAuth;
      await adminClient.from("users").update(profileUpdate).eq("id", resolvedUserId);
      if (guardianRecord) {
        await adminClient.from("guardians").update({ user_id: resolvedUserId }).eq("id", guardianRecord.id).eq("institution_id", inst.id);
      }
    } else if (String(tokenRow.target_role) === "guardian" && guardianRecord && guardianPhoneForAuth) {
      // Guardian can create their own Auth account by the phone verified above;
      // no school-wide shared/default password is issued.
      const { data: createdAuth, error: createAuthErr } = await adminClient.auth.admin.createUser({
        phone: guardianPhoneForAuth,
        phone_confirm: true,
        password: newPassword,
        user_metadata: { full_name: guardianRecord.full_name },
      });
      if (createAuthErr || !createdAuth?.user?.id) {
        return jsonResponse({ error: "ACCOUNT_PROVISION_FAILED: Unable to create guardian account." }, 500);
      }
      resolvedUserId = createdAuth.user.id;

      const { error: profileErr } = await adminClient.from("users").insert({
        id: resolvedUserId,
        institution_id: inst.id,
        user_scope: "institution",
        full_name: guardianRecord.full_name,
        email_or_username: guardianPhoneForAuth,
        phone: guardianPhoneForAuth,
        role: "guardian",
        is_active: true,
        must_change_password: false,
      });
      if (profileErr) {
        await adminClient.auth.admin.deleteUser(resolvedUserId);
        return jsonResponse({ error: "ACCOUNT_PROVISION_FAILED: Unable to create guardian profile." }, 500);
      }

      const { error: guardianLinkErr } = await adminClient
        .from("guardians")
        .update({ user_id: resolvedUserId })
        .eq("id", guardianRecord.id)
        .eq("institution_id", inst.id)
        .is("user_id", null);
      if (guardianLinkErr) {
        await adminClient.auth.admin.deleteUser(resolvedUserId);
        return jsonResponse({ error: "ACCOUNT_LINK_FAILED: Unable to link guardian account." }, 500);
      }

      const { error: membershipErr } = await adminClient.from("institution_memberships").upsert(
        {
          user_id: resolvedUserId,
          institution_id: inst.id,
          membership_status: "active",
          is_default: true,
        },
        { onConflict: "user_id,institution_id" },
      );
      if (membershipErr) {
        await adminClient.auth.admin.deleteUser(resolvedUserId);
        return jsonResponse({ error: "ACCOUNT_LINK_FAILED: Unable to activate guardian membership." }, 500);
      }

      const { data: guardianRole } = await adminClient
        .from("user_roles")
        .select("id, is_active")
        .eq("user_id", resolvedUserId)
        .eq("institution_id", inst.id)
        .eq("role_scope", "institution")
        .eq("role_code", "guardian")
        .maybeSingle();
      if (guardianRole?.id) {
        if (!guardianRole.is_active) {
          await adminClient.from("user_roles").update({ is_active: true }).eq("id", guardianRole.id);
        }
      } else {
        const { error: guardianRoleErr } = await adminClient.from("user_roles").insert({
          user_id: resolvedUserId,
          role_code: "guardian",
          role_scope: "institution",
          institution_id: inst.id,
          is_active: true,
        });
        if (guardianRoleErr) {
          await adminClient.auth.admin.deleteUser(resolvedUserId);
          return jsonResponse({ error: "ACCOUNT_LINK_FAILED: Unable to activate guardian role." }, 500);
        }
      }
    } else {
      // Teacher / Staff invitation acceptance: create or reuse auth account by email.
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

    // The consumed code completes Guardian activation for this person.
    // Revoke any other outstanding code, including legacy codes issued for
    // another linked student, so none can become a second password-set path.
    if (guardianRecord) {
      const { error: otherTokensError } = await adminClient
        .from("account_activation_tokens")
        .update({ revoked_at: new Date().toISOString() })
        .eq("institution_id", inst.id)
        .eq("guardian_id", guardianRecord.id)
        .eq("target_role", "guardian")
        .neq("id", tokenRow.id)
        .is("consumed_at", null)
        .is("revoked_at", null);
      if (otherTokensError) {
        return jsonResponse({ error: "ACCOUNT_LINK_FAILED: Unable to revoke previous activation codes." }, 500);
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
        guardian_id: tokenRow.guardian_id ?? null,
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
