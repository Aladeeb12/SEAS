// SEAS OMR — Issue a one-time Guardian portal activation code for one linked student.
// The code is returned once to an authorized school operator; only its SHA-256 hash is stored.
import {
  appendAuditLog,
  authenticateRequest,
  CORS_HEADERS,
  getAdminClient,
  jsonResponse,
  resolveAuthoritativeTenant,
  sha256Hex,
} from "../_shared/supabase_auth.ts";

const CODE_ALPHABET = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789";

function createActivationCode(): string {
  const bytes = crypto.getRandomValues(new Uint8Array(8));
  return Array.from(bytes, (value) => CODE_ALPHABET[value & 31]).join("");
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS_HEADERS });
  if (req.method !== "POST") return jsonResponse({ error: "METHOD_NOT_ALLOWED" }, 405);

  try {
    const adminClient = getAdminClient();
    const { ctx, errorResponse } = await authenticateRequest(req, adminClient);
    if (errorResponse || !ctx) return errorResponse!;

    const body = await req.json();
    const { institutionId, errorResponse: tenantError } = resolveAuthoritativeTenant(ctx, body.institution_id);
    if (tenantError || !institutionId) return tenantError!;

    if (!ctx.effectivePermissions.has("students.manage")) {
      return jsonResponse({ error: "FORBIDDEN: Requires students.manage permission." }, 403);
    }

    const guardianId = String(body.guardian_id ?? "").trim();
    const studentId = String(body.student_id ?? "").trim();
    const uuidPattern = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
    if (!uuidPattern.test(guardianId) || !uuidPattern.test(studentId)) {
      return jsonResponse({ error: "INVALID_GUARDIAN_STUDENT_LINK" }, 400);
    }

    const [{ data: guardian, error: guardianError }, { data: student, error: studentError }, { data: link, error: linkError }] =
      await Promise.all([
        adminClient.from("guardians")
          .select("id, user_id, full_name, phone, is_active")
          .eq("institution_id", institutionId).eq("id", guardianId)
          .is("deleted_at", null).maybeSingle(),
        adminClient.from("students")
          .select("id, full_name, academic_number")
          .eq("institution_id", institutionId).eq("id", studentId)
          .is("deleted_at", null).maybeSingle(),
        adminClient.from("student_guardians")
          .select("id, can_view_results")
          .eq("institution_id", institutionId).eq("guardian_id", guardianId)
          .eq("student_id", studentId).eq("can_view_results", true)
          .is("deleted_at", null).maybeSingle(),
      ]);

    if (guardianError || studentError || linkError || !guardian || !student || !link) {
      return jsonResponse({ error: "GUARDIAN_STUDENT_LINK_NOT_FOUND_OR_NOT_ALLOWED" }, 404);
    }
    if (!guardian.is_active) return jsonResponse({ error: "GUARDIAN_ACCOUNT_INACTIVE" }, 409);
    if (!String(guardian.phone ?? "").trim() || String(guardian.phone).replace(/[^0-9]/g, "").length < 9) {
      return jsonResponse({ error: "GUARDIAN_PHONE_REQUIRED" }, 400);
    }
    if (guardian.user_id) return jsonResponse({ error: "GUARDIAN_ALREADY_ACTIVATED_USE_EXISTING_ACCOUNT" }, 409);

    // Revoke any unused activation code for this exact Guardian/Student pair.
    const { error: revokeError } = await adminClient.from("account_activation_tokens")
      .update({ revoked_at: new Date().toISOString() })
      .eq("institution_id", institutionId).eq("guardian_id", guardianId)
      .eq("target_role", "guardian")
      .is("consumed_at", null).is("revoked_at", null);
    if (revokeError) return jsonResponse({ error: "PREVIOUS_ACTIVATION_CODE_REVOCATION_FAILED" }, 500);

    const code = createActivationCode();
    const tokenHash = await sha256Hex(`${institutionId}:${code}`);
    const expiresAt = new Date(Date.now() + 72 * 60 * 60 * 1000).toISOString();
    const { error: insertError } = await adminClient.from("account_activation_tokens").insert({
      institution_id: institutionId,
      user_id: null,
      target_role: "guardian",
      student_id: studentId,
      guardian_id: guardianId,
      invite_phone: String(guardian.phone).trim(),
      token_hash: tokenHash,
      expires_at: expiresAt,
      created_by: ctx.userId,
    });
    if (insertError) {
      if (insertError.code === "23505") {
        return jsonResponse({ error: "GUARDIAN_ACTIVATION_ALREADY_ISSUED_RETRY" }, 409);
      }
      return jsonResponse({ error: "GUARDIAN_ACTIVATION_TOKEN_ISSUE_FAILED" }, 500);
    }

    await appendAuditLog(adminClient, {
      institutionId,
      actorUserId: ctx.userId,
      actorRole: ctx.primaryRole ?? "institution_admin",
      action: "GUARDIAN_ACTIVATION_CODE_ISSUED",
      entityType: "guardians",
      entityId: guardianId,
      reason: "One-time guardian activation code issued for a verified linked student.",
      metadata: { student_id: studentId, expires_at: expiresAt, plaintext_token_persisted: false },
    });

    return jsonResponse({
      status: "issued",
      guardian_id: guardianId,
      guardian_name: guardian.full_name,
      student_id: studentId,
      student_name: student.full_name,
      activation_code_once: code,
      expires_at: expiresAt,
    }, 201);
  } catch (error) {
    return jsonResponse({ error: `INTERNAL_ERROR: ${String(error)}` }, 500);
  }
});
