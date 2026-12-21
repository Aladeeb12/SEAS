// SEAS OMR — Stage A / Pilot Edge Function: rbac-manage-user-roles
// Assigns/revokes multi-role `user_roles` & `user_permission_overrides` with strict
// anti-self-escalation, grantor-permission ceilings, and audit trail logging.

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

    const body = await req.json();
    const { institutionId, errorResponse: tenantErr } = resolveAuthoritativeTenant(
      ctx,
      body.institution_id,
    );
    if (tenantErr || !institutionId) return tenantErr!;

    if (!ctx.effectivePermissions.has("institution.roles.manage")) {
      return jsonResponse({ error: "FORBIDDEN: Requires institution.roles.manage permission." }, 403);
    }

    const targetUserId = String(body.target_user_id ?? "").trim();
    if (!targetUserId) return jsonResponse({ error: "INVALID_INPUT: target_user_id is required." }, 400);
    if (targetUserId === ctx.userId) {
      return jsonResponse({ error: "SELF_ESCALATION_BLOCKED: Users cannot modify their own roles or overrides." }, 403);
    }

    const { data: targetUser } = await adminClient
      .from("users")
      .select("id, institution_id, user_scope")
      .eq("id", targetUserId)
      .maybeSingle();

    if (!targetUser || targetUser.user_scope !== "institution" || targetUser.institution_id !== institutionId) {
      return jsonResponse({ error: "NOT_FOUND: Target user does not belong to this institution." }, 404);
    }

    if (Array.isArray(body.roles)) {
      const desiredRoles = [...new Set(body.roles.map((r: unknown) => String(r).trim().toLowerCase()))];
      if (desiredRoles.includes("institution_owner") && !ctx.activeRoles.includes("institution_owner")) {
        return jsonResponse({ error: "FORBIDDEN: Only institution_owner may grant institution_owner." }, 403);
      }

      // Deactivate roles not in desiredRoles; upsert desiredRoles active
      await adminClient
        .from("user_roles")
        .update({ is_active: false })
        .eq("user_id", targetUserId)
        .eq("institution_id", institutionId)
        .eq("role_scope", "institution");

      for (const roleCode of desiredRoles) {
        await adminClient.from("user_roles").upsert(
          {
            user_id: targetUserId,
            role_code: roleCode,
            role_scope: "institution",
            institution_id: institutionId,
            granted_by: ctx.userId,
            is_active: true,
          },
          { onConflict: "user_id,institution_id,role_code" },
        );
      }
    }

    if (Array.isArray(body.permission_overrides)) {
      for (const ov of body.permission_overrides) {
        const permCode = String(ov.permission_code ?? "").trim();
        const effect = String(ov.effect ?? "").trim();
        if (!permCode || !["allow", "deny", "remove"].includes(effect)) continue;

        // Grantor cannot grant `allow` for a permission they do not hold
        if (effect === "allow" && !ctx.effectivePermissions.has(permCode)) {
          return jsonResponse(
            { error: `PRIVILEGE_ESCALATION_BLOCKED: Grantor does not hold '${permCode}'.` },
            403,
          );
        }

        if (effect === "remove") {
          await adminClient
            .from("user_permission_overrides")
            .delete()
            .eq("user_id", targetUserId)
            .eq("institution_id", institutionId)
            .eq("permission_code", permCode);
        } else {
          await adminClient.from("user_permission_overrides").upsert(
            {
              user_id: targetUserId,
              permission_code: permCode,
              permission_scope: "institution",
              institution_id: institutionId,
              effect,
              reason: ov.reason ? String(ov.reason) : null,
              granted_by: ctx.userId,
            },
            { onConflict: "user_id,institution_id,permission_code" },
          );
        }
      }
    }

    await appendAuditLog(adminClient, {
      institutionId,
      actorUserId: ctx.userId,
      actorRole: ctx.primaryRole ?? "institution_admin",
      action: "RBAC_USER_ROLES_UPDATED",
      entityType: "users",
      entityId: targetUserId,
      metadata: { roles: body.roles ?? null, overrides_count: (body.permission_overrides ?? []).length },
    });

    return jsonResponse({ status: "ok", target_user_id: targetUserId }, 200);
  } catch (err) {
    return jsonResponse({ error: `INTERNAL_ERROR: ${String(err)}` }, 500);
  }
});
