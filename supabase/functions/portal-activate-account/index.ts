// SEAS OMR — Pilot Edge Function: portal-activate-account
// Secure First-Login Activation for Students & Guardians:
//   - Input: institution_code, academic_or_seating_number, activation_code, new_password
//   - Anti-Enumeration: returns uniform 400 error on ANY mismatch (invalid code,
//     wrong institution, expired/consumed token) so attackers cannot enumerate accounts.
//   - Atomically consumes single-use SHA-256 activation token, sets user's strong
//     personal password in GoTrue Auth, and clears `must_change_password`.

import {
  appendAuditLog,
  CORS_HEADERS,
  getAdminClient,
  jsonResponse,
  sha256Hex,
} from "../_shared/supabase_auth.ts";

const UNIFORM_FAIL_MSG = "INVALID_ACTIVATION_CREDENTIALS: Unable to verify activation details.";

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS_HEADERS });
  if (req.method !== "POST") return jsonResponse({ error: "METHOD_NOT_ALLOWED" }, 405);

  try {
    const adminClient = getAdminClient();
    const body = await req.json();
    const instCode = String(body.institution_code ?? "").trim().toLowerCase();
    const identifier = String(body.academic_or_seating_number ?? "").trim();
    const activationCode = String(body.activation_code ?? "").trim().toUpperCase();
    const newPassword = String(body.new_password ?? "");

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
      .select("id, user_id, target_role, student_id, expires_at, consumed_at, revoked_at")
      .eq("institution_id", inst.id)
      .eq("token_hash", tokenHash)
      .maybeSingle();

    if (
      !tokenRow ||
      tokenRow.consumed_at !== null ||
      tokenRow.revoked_at !== null ||
      new Date(tokenRow.expires_at).getTime() <= Date.now()
    ) {
      return jsonResponse({ error: UNIFORM_FAIL_MSG }, 400);
    }

    // Verify academic_number or seating_number matches the token's linked student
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
    }

    // Consume token first (optimistic single-use guard)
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

    // Set strong personal password in GoTrue Auth
    const { error: pwErr } = await adminClient.auth.admin.updateUserById(tokenRow.user_id, {
      password: newPassword,
    });

    if (pwErr) {
      return jsonResponse({ error: "PASSWORD_UPDATE_FAILED: Please contact school administration." }, 500);
    }

    await adminClient
      .from("users")
      .update({ must_change_password: false })
      .eq("id", tokenRow.user_id);

    await appendAuditLog(adminClient, {
      institutionId: inst.id,
      actorUserId: tokenRow.user_id,
      actorRole: tokenRow.target_role,
      action: "PORTAL_ACCOUNT_ACTIVATED",
      entityType: "users",
      entityId: tokenRow.user_id,
      metadata: { target_role: tokenRow.target_role },
    });

    return jsonResponse({ status: "activated", message: "Account activated. Sign in with your new password." }, 200);
  } catch (err) {
    return jsonResponse({ error: `INTERNAL_ERROR: ${String(err)}` }, 500);
  }
});
