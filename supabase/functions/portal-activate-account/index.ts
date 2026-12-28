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

    // Brute-force protection (fail-closed, keyed by client IP + institution code to prevent identifier rotation)
    const clientIp = (req.headers.get("cf-connecting-ip") ??
      req.headers.get("x-forwarded-for")?.split(",")[0] ??
      "unknown").trim();
    const rateKey = await sha256Hex(`activate:${instCode}:${clientIp}:${identifier.toLowerCase()}`);
    const ipRateKey = await sha256Hex(`activate-ip:${instCode}:${clientIp}`);
    const [{ data: allowed, error: rateErr }, { data: ipAllowed, error: ipRateErr }] = await Promise.all([
      adminClient.rpc("seas_svc_check_and_record_rate_limit", {
        p_identifier_hash: rateKey,
        p_action_type: "portal_activate",
        p_max_attempts: 10,
        p_window_seconds: 900,
      }),
      adminClient.rpc("seas_svc_check_and_record_rate_limit", {
        p_identifier_hash: ipRateKey,
        p_action_type: "portal_activate",
        p_max_attempts: 25,
        p_window_seconds: 900,
      }),
    ]);
    if (rateErr || ipRateErr || allowed !== true || ipAllowed !== true) {
      return jsonResponse({ error: "RATE_LIMIT_EXCEEDED: Too many activation attempts. Try again later." }, 429);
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

    // Mandatory identity binding on EVERY token type (reject unbound tokens!)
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
    } else if (tokenRow.invite_email || tokenRow.invite_phone) {
      const normalizedId = identifier.toLowerCase();
      const emailMatch = Boolean(tokenRow.invite_email && String(tokenRow.invite_email).toLowerCase() === normalizedId);
      const phoneMatch = Boolean(tokenRow.invite_phone && String(tokenRow.invite_phone).toLowerCase() === normalizedId);
      if (!emailMatch && !phoneMatch) {
        return jsonResponse({ error: UNIFORM_FAIL_MSG }, 400);
      }
    } else {
      return jsonResponse({ error: UNIFORM_FAIL_MSG }, 400);
    }

    let resolvedUserId: string | null = tokenRow.user_id ? String(tokenRow.user_id) : null;

    // Pre-validate pre-provisioned target account BEFORE consuming token (blocks cross-tenant or owner takeover!)
    if (resolvedUserId) {
      const { data: targetUser } = await adminClient
        .from("users")
        .select("id, institution_id, user_scope, is_active, deleted_at, role")
        .eq("id", resolvedUserId)
        .maybeSingle();
      if (
        !targetUser ||
        targetUser.user_scope !== "institution" ||
        !targetUser.is_active ||
        targetUser.deleted_at !== null ||
        String(targetUser.institution_id ?? "") !== String(inst.id) ||
        targetUser.role === "institution_owner"
      ) {
        return jsonResponse({ error: UNIFORM_FAIL_MSG }, 400);
      }
      const { data: ownerRole } = await adminClient
        .from("user_roles")
        .select("id")
        .eq("user_id", resolvedUserId)
        .eq("role_code", "institution_owner")
        .eq("is_active", true)
        .maybeSingle();
      if (ownerRole) {
        return jsonResponse({ error: UNIFORM_FAIL_MSG }, 400);
      }
    }

    // Atomically claim the single-use token BEFORE mutating credentials/roles (eliminates race window!)
    const nowIso = new Date().toISOString();
    const { data: consumed, error: consumeErr } = await adminClient
      .from("account_activation_tokens")
      .update({ consumed_at: nowIso })
      .eq("id", tokenRow.id)
      .is("consumed_at", null)
      .is("revoked_at", null)
      .gt("expires_at", nowIso)
      .select("id")
      .maybeSingle();

    if (consumeErr || !consumed) {
      return jsonResponse({ error: UNIFORM_FAIL_MSG }, 400);
    }

    if (resolvedUserId) {
      // Pre-provisioned account activation (Student / Guardian / Pre-created staff)
      const { error: pwErr } = await adminClient.auth.admin.updateUserById(resolvedUserId, {
        password: newPassword,
      });
      if (pwErr) {
        console.error("portal-activate-account password update failed:", pwErr);
        // Roll back token claim on transient auth failure so user can retry safely
        await adminClient.from("account_activation_tokens").update({ consumed_at: null }).eq("id", tokenRow.id);
        return jsonResponse({ error: UNIFORM_FAIL_MSG }, 400);
      }
      await adminClient.from("users").update({ must_change_password: false }).eq("id", resolvedUserId);
    } else {
      // Teacher / Staff invitation acceptance: verify existing account via Auth email (NEVER trust spoofed public.users.email_or_username!)
      const inviteEmail = String(tokenRow.invite_email ?? identifier).trim().toLowerCase();
      if (!inviteEmail.includes("@")) {
        await adminClient.from("account_activation_tokens").update({ consumed_at: null }).eq("id", tokenRow.id);
        return jsonResponse({ error: UNIFORM_FAIL_MSG }, 400);
      }

      const { data: createdAuth, error: createAuthErr } = await adminClient.auth.admin.createUser({
        email: inviteEmail,
        password: newPassword,
        email_confirm: true,
      });

      if (!createAuthErr && createdAuth?.user?.id) {
        resolvedUserId = createdAuth.user.id;
        const displayName = fullNameInput.length >= 2 ? fullNameInput : inviteEmail.split("@")[0];
        const { error: profileInsErr } = await adminClient.from("users").insert({
          id: resolvedUserId,
          institution_id: inst.id,
          user_scope: "institution",
          full_name: displayName,
          email_or_username: inviteEmail,
          role: tokenRow.target_role,
          is_active: true,
          must_change_password: false,
        });
        if (profileInsErr) {
          console.error("portal-activate-account profile insert failed:", profileInsErr);
          await adminClient.auth.admin.deleteUser(resolvedUserId);
          await adminClient.from("account_activation_tokens").update({ consumed_at: null }).eq("id", tokenRow.id);
          return jsonResponse({ error: UNIFORM_FAIL_MSG }, 400);
        }
      } else {
        // Account already exists in Supabase Auth: verify email match directly against Auth (prevents cross-tenant email_or_username hijack!)
        const { data: candidates } = await adminClient
          .from("users")
          .select("id, user_scope, is_active, deleted_at")
          .eq("email_or_username", inviteEmail)
          .eq("user_scope", "institution")
          .eq("is_active", true)
          .is("deleted_at", null)
          .limit(5);

        let verifiedExistingId: string | null = null;
        for (const cand of candidates ?? []) {
          const { data: authRec } = await adminClient.auth.admin.getUserById(String(cand.id));
          if (authRec?.user?.email && authRec.user.email.toLowerCase() === inviteEmail) {
            verifiedExistingId = String(cand.id);
            break;
          }
        }
        if (!verifiedExistingId) {
          console.error("portal-activate-account existing user verification failed:", createAuthErr);
          await adminClient.from("account_activation_tokens").update({ consumed_at: null }).eq("id", tokenRow.id);
          return jsonResponse({ error: UNIFORM_FAIL_MSG }, 400);
        }
        resolvedUserId = verifiedExistingId;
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
    console.error("portal-activate-account unexpected error:", err);
    return jsonResponse({ error: UNIFORM_FAIL_MSG }, 400);
  }
});
