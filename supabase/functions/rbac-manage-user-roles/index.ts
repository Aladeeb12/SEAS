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

    if (!ctx.effectivePermissions.has("users.manage")) {
      return jsonResponse({ error: "FORBIDDEN: Requires users.manage permission." }, 403);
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

    // Validate membership in target institution (supports multi-institution accounts!)
    const { data: targetMembership } = await adminClient
      .from("institution_memberships")
      .select("id")
      .eq("user_id", targetUserId)
      .eq("institution_id", institutionId)
      .eq("membership_status", "active")
      .is("deleted_at", null)
      .maybeSingle();

    if (
      !targetUser ||
      targetUser.user_scope !== "institution" ||
      (targetUser.institution_id !== institutionId && !targetMembership)
    ) {
      return jsonResponse({ error: "NOT_FOUND: Target user does not belong to this institution." }, 404);
    }

    // Enforce full hierarchy_rank ceilings from `public.roles` against peer/superior escalation
    const [{ data: roleDefs }, { data: targetCurrentRoles }] = await Promise.all([
      adminClient.from("roles").select("code, hierarchy_rank").eq("scope", "institution"),
      adminClient
        .from("user_roles")
        .select("role_code")
        .eq("user_id", targetUserId)
        .eq("institution_id", institutionId)
        .eq("role_scope", "institution")
        .eq("is_active", true),
    ]);

    const rankByCode = new Map<string, number>();
    for (const rd of roleDefs ?? []) {
      rankByCode.set(String(rd.code), Number(rd.hierarchy_rank ?? 0));
    }
    const actorMaxRank = Math.max(0, ...ctx.activeRoles.map((r) => rankByCode.get(r) ?? 0));
    const targetMaxRank = Math.max(
      0,
      ...(targetCurrentRoles ?? []).map((r) => rankByCode.get(String(r.role_code)) ?? 0),
    );
    const actorIsOwner = ctx.activeRoles.includes("institution_owner");

    if (targetMaxRank >= actorMaxRank) {
      return jsonResponse(
        { error: "SUPERIOR_OR_PEER_ROLE_MODIFICATION_FORBIDDEN: Cannot modify a user with equal or higher role rank." },
        403,
      );
    }

    if (Array.isArray(body.roles)) {
      const desiredRoles: string[] = [
        ...new Set<string>((body.roles as unknown[]).map((r: unknown) => String(r).trim().toLowerCase())),
      ];
      for (const r of desiredRoles) {
        if (!rankByCode.has(r)) {
          return jsonResponse({ error: `FORBIDDEN_ROLE: '${r}' is not a valid institutional role.` }, 403);
        }
        const desiredRank = rankByCode.get(r) ?? 100;
        if ((r === "institution_owner" || r === "institution_admin") && !actorIsOwner) {
          return jsonResponse({ error: "FORBIDDEN: Only institution_owner may grant owner/admin roles." }, 403);
        }
        if (!actorIsOwner && desiredRank >= actorMaxRank) {
          return jsonResponse(
            { error: `ROLE_RANK_ESCALATION_FORBIDDEN: Cannot grant role '${r}' at or above your own rank.` },
            403,
          );
        }
      }

      // Safely update/insert without relying on partial unique index ON CONFLICT
      const { data: existingRoles } = await adminClient
        .from("user_roles")
        .select("id, role_code, is_active")
        .eq("user_id", targetUserId)
        .eq("institution_id", institutionId)
        .eq("role_scope", "institution");

      const existingByCode = new Map<string, { id: string; is_active: boolean }>();
      for (const er of existingRoles ?? []) {
        existingByCode.set(String(er.role_code), { id: String(er.id), is_active: Boolean(er.is_active) });
      }

      for (const [code, row] of existingByCode.entries()) {
        if (!desiredRoles.includes(code) && row.is_active) {
          const { error: deactErr } = await adminClient
            .from("user_roles")
            .update({ is_active: false })
            .eq("id", row.id);
          if (deactErr) return jsonResponse({ error: `ROLE_UPDATE_FAILED: ${deactErr.message}` }, 400);
        }
      }

      for (const roleCode of desiredRoles) {
        const prev = existingByCode.get(roleCode);
        if (prev) {
          if (!prev.is_active) {
            const { error: actErr } = await adminClient
              .from("user_roles")
              .update({ is_active: true, granted_by: ctx.userId })
              .eq("id", prev.id);
            if (actErr) return jsonResponse({ error: `ROLE_UPDATE_FAILED: ${actErr.message}` }, 400);
          }
        } else {
          const { error: insErr } = await adminClient.from("user_roles").insert({
            user_id: targetUserId,
            role_code: roleCode,
            role_scope: "institution",
            institution_id: institutionId,
            granted_by: ctx.userId,
            is_active: true,
          });
          if (insErr) return jsonResponse({ error: `ROLE_INSERT_FAILED: ${insErr.message}` }, 400);
        }
      }
    }

    if (Array.isArray(body.permission_overrides)) {
      for (const ov of body.permission_overrides) {
        const permCode = String(ov.permission_code ?? "").trim();
        const effect = String(ov.effect ?? "").trim();
        if (!permCode || !["allow", "deny", "remove"].includes(effect)) continue;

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
          const { data: existingOv } = await adminClient
            .from("user_permission_overrides")
            .select("id")
            .eq("user_id", targetUserId)
            .eq("institution_id", institutionId)
            .eq("permission_scope", "institution")
            .eq("permission_code", permCode)
            .maybeSingle();

          if (existingOv?.id) {
            const { error: ovUpdErr } = await adminClient
              .from("user_permission_overrides")
              .update({
                effect,
                reason: ov.reason ? String(ov.reason) : null,
                granted_by: ctx.userId,
              })
              .eq("id", existingOv.id);
            if (ovUpdErr) return jsonResponse({ error: `OVERRIDE_UPDATE_FAILED: ${ovUpdErr.message}` }, 400);
          } else {
            const { error: ovInsErr } = await adminClient.from("user_permission_overrides").insert({
              user_id: targetUserId,
              permission_code: permCode,
              permission_scope: "institution",
              institution_id: institutionId,
              effect,
              reason: ov.reason ? String(ov.reason) : null,
              granted_by: ctx.userId,
            });
            if (ovInsErr) return jsonResponse({ error: `OVERRIDE_INSERT_FAILED: ${ovInsErr.message}` }, 400);
          }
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
