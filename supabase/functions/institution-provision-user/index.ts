// SEAS OMR — Stage A / Pilot Edge Function: institution-provision-user
// Provisions an authenticated institution user (staff, teacher, accountant, student, guardian)
// with multi-role `user_roles` strictly scoped to the caller's own institution.

import {
  appendAuditLog,
  authenticateRequest,
  CORS_HEADERS,
  getAdminClient,
  jsonResponse,
  resolveAuthoritativeTenant,
} from "../_shared/supabase_auth.ts";

const ALLOWED_INSTITUTION_ROLES = new Set([
  "institution_owner",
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
    const { ctx, errorResponse } = await authenticateRequest(req, adminClient);
    if (errorResponse || !ctx) return errorResponse!;

    const body = await req.json();
    const { institutionId, errorResponse: tenantErr } = resolveAuthoritativeTenant(
      ctx,
      body.institution_id,
    );
    if (tenantErr || !institutionId) return tenantErr!;

    if (!ctx.effectivePermissions.has("users.manage")) {
      return jsonResponse({ error: "FORBIDDEN: Requires users.manage permission." }, 403);
    }

    const fullName = String(body.full_name ?? "").trim();
    const email = String(body.email ?? "").trim().toLowerCase();
    const password = String(body.password ?? "");
    const phone = body.phone ? String(body.phone).trim() : null;
    const requestedRoles: string[] = Array.isArray(body.roles) && body.roles.length > 0
      ? body.roles.map((r: unknown) => String(r).trim().toLowerCase())
      : [String(body.role ?? "teacher").trim().toLowerCase()];

    if (!fullName || !email || password.length < 8) {
      return jsonResponse({ error: "INVALID_INPUT: full_name, email, and password (>= 8 chars) are required." }, 400);
    }

    const { data: roleDefs } = await adminClient
      .from("roles")
      .select("code, hierarchy_rank")
      .eq("scope", "institution");
    const rankByCode = new Map<string, number>();
    for (const rd of roleDefs ?? []) {
      rankByCode.set(String(rd.code), Number(rd.hierarchy_rank ?? 0));
    }
    const actorIsOwner = ctx.activeRoles.includes("institution_owner");
    const actorMaxRank = Math.max(0, ...ctx.activeRoles.map((r) => rankByCode.get(r) ?? 0));

    for (const r of requestedRoles) {
      if (!ALLOWED_INSTITUTION_ROLES.has(r) || !rankByCode.has(r)) {
        return jsonResponse({ error: `FORBIDDEN_ROLE: '${r}' is not a valid institutional role.` }, 403);
      }
      if ((r === "institution_owner" || r === "institution_admin") && !actorIsOwner) {
        return jsonResponse({ error: "FORBIDDEN: Only institution_owner may provision owner/admin roles." }, 403);
      }
      if (!actorIsOwner && (rankByCode.get(r) ?? 100) >= actorMaxRank) {
        return jsonResponse(
          { error: `ROLE_RANK_ESCALATION_FORBIDDEN: Cannot provision role '${r}' at or above your own rank.` },
          403,
        );
      }
    }

    const { data: authCreated, error: authErr } = await adminClient.auth.admin.createUser({
      email,
      password,
      email_confirm: true,
      user_metadata: { full_name: fullName, institution_id: institutionId },
    });

    if (authErr || !authCreated?.user) {
      return jsonResponse({ error: `AUTH_PROVISION_FAILED: ${authErr?.message ?? "unknown"}` }, 400);
    }

    const newUserId = authCreated.user.id;
    const { error: userErr } = await adminClient.from("users").insert({
      id: newUserId,
      institution_id: institutionId,
      user_scope: "institution",
      full_name: fullName,
      email_or_username: email,
      phone,
      role: requestedRoles[0],
      must_change_password: body.must_change_password !== false,
      is_active: true,
    });

    if (userErr) {
      await adminClient.auth.admin.deleteUser(newUserId);
      return jsonResponse({ error: `PROFILE_CREATE_FAILED: ${userErr.message}` }, 400);
    }

    const roleInserts = [...new Set(requestedRoles)].map((roleCode) => ({
      user_id: newUserId,
      role_code: roleCode,
      role_scope: "institution",
      institution_id: institutionId,
      granted_by: ctx.userId,
      is_active: true,
    }));

    const { error: urErr } = await adminClient.from("user_roles").insert(roleInserts);
    if (urErr) {
      await adminClient.auth.admin.deleteUser(newUserId);
      return jsonResponse({ error: `ROLE_ASSIGN_FAILED: ${urErr.message}` }, 400);
    }

    await appendAuditLog(adminClient, {
      institutionId,
      actorUserId: ctx.userId,
      actorRole: ctx.primaryRole ?? "institution_admin",
      action: "INSTITUTION_USER_PROVISIONED",
      entityType: "users",
      entityId: newUserId,
      metadata: { email, roles: [...new Set(requestedRoles)] },
    });

    return jsonResponse({ user_id: newUserId, institution_id: institutionId, roles: [...new Set(requestedRoles)] }, 201);
  } catch (err) {
    return jsonResponse({ error: `INTERNAL_ERROR: ${String(err)}` }, 500);
  }
});
