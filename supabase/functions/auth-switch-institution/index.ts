// SEAS OMR — Stage 2 Edge Function: auth-switch-institution
// Session-Scoped Multi-Institution Context Switcher & Device Session Manager.
// Security Guarantees:
//   - Never mutates `public.users.institution_id` (concurrent sessions stay 100% isolated!).
//   - Validates active membership in `public.institution_memberships`.
//   - Never overwrites another user's session hash and never resurrects a revoked session.
//   - Never logs raw `session_key` in `audit_logs` (hashes only).
//   - Computes effective permissions including `user_permission_overrides` (deny > allow > roles).

import {
  appendAuditLog,
  authenticateRequest,
  CORS_HEADERS,
  getAdminClient,
  jsonResponse,
  sha256Hex,
} from "../_shared/supabase_auth.ts";

const VALID_PLATFORMS = new Set(["windows", "android", "ios", "linux", "web"]);

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS_HEADERS });
  if (req.method !== "POST") return jsonResponse({ error: "METHOD_NOT_ALLOWED" }, 405);

  try {
    const adminClient = getAdminClient();
    const { ctx, errorResponse } = await authenticateRequest(req, adminClient, {
      allowUnregisteredSession: true,
    });
    if (errorResponse || !ctx) return errorResponse!;

    if (ctx.userScope !== "institution") {
      return jsonResponse({ error: "FORBIDDEN: Platform accounts do not switch institutions." }, 403);
    }

    const body = await req.json();
    const action = String(body.action ?? "switch").trim().toLowerCase();
    const sessionKey = String(body.session_key ?? ctx.sessionKey ?? "").trim();

    if (action === "list_sessions") {
      const { data: sessions } = await adminClient
        .from("user_session_contexts")
        .select("id, active_institution_id, device_label, platform, last_seen_at, expires_at, revoked_at")
        .eq("user_id", ctx.userId)
        .is("revoked_at", null)
        .order("last_seen_at", { ascending: false });

      return jsonResponse({ sessions: sessions ?? [] }, 200);
    }

    if (action === "revoke_other_sessions") {
      if (!sessionKey) {
        return jsonResponse({ error: "INVALID_REQUEST: session_key is required." }, 400);
      }
      const keepHash = await sha256Hex(sessionKey);
      await adminClient
        .from("user_session_contexts")
        .update({ revoked_at: new Date().toISOString() })
        .eq("user_id", ctx.userId)
        .neq("session_key_hash", keepHash)
        .is("revoked_at", null);

      await appendAuditLog(adminClient, {
        institutionId: ctx.institutionId,
        actorUserId: ctx.userId,
        actorRole: ctx.primaryRole ?? "institution_user",
        action: "OTHER_SESSIONS_REVOKED",
        entityType: "user_session_contexts",
        metadata: { kept_session_hash_prefix: keepHash.slice(0, 12) },
      });
      return jsonResponse({ status: "revoked_others" }, 200);
    }

    // Default: Switch active institution for THIS session only
    const targetInstitutionId = String(body.target_institution_id ?? "").trim();
    const deviceLabel = String(body.device_label ?? "SEAS Client").trim();
    const rawPlatform = String(body.platform ?? "").trim().toLowerCase();
    const platform: string | null = VALID_PLATFORMS.has(rawPlatform) ? rawPlatform : null;

    if (!sessionKey || !targetInstitutionId) {
      return jsonResponse({ error: "INVALID_REQUEST: session_key and target_institution_id are required." }, 400);
    }

    const isMember = ctx.memberships.some(
      (m) => m.institutionId === targetInstitutionId && m.membershipStatus === "active",
    );
    if (!isMember) {
      return jsonResponse(
        { error: "TENANT_MEMBERSHIP_DENIED: User does not hold an active membership in the target institution." },
        403,
      );
    }

    const nowIso = new Date().toISOString();
    const expiresAtIso = new Date(Date.now() + 30 * 24 * 60 * 60 * 1000).toISOString();
    const sessionKeyHash = await sha256Hex(sessionKey);

    // Ownership & revocation check (never overwrite another user's session or resurrect revoked sessions!)
    const { data: existingSession } = await adminClient
      .from("user_session_contexts")
      .select("id, user_id, revoked_at")
      .eq("session_key_hash", sessionKeyHash)
      .maybeSingle();

    if (existingSession) {
      if (String(existingSession.user_id) !== ctx.userId) {
        return jsonResponse({ error: "SESSION_OWNERSHIP_MISMATCH" }, 403);
      }
      if (existingSession.revoked_at !== null) {
        return jsonResponse({ error: "SESSION_REVOKED: Please sign in again to create a new session." }, 403);
      }

      const { error: updErr } = await adminClient
        .from("user_session_contexts")
        .update({
          active_institution_id: targetInstitutionId,
          device_label: deviceLabel,
          platform,
          last_seen_at: nowIso,
          expires_at: expiresAtIso,
        })
        .eq("id", existingSession.id)
        .eq("user_id", ctx.userId)
        .is("revoked_at", null);

      if (updErr) {
        return jsonResponse({ error: `SESSION_SWITCH_FAILED: ${updErr.message}` }, 500);
      }
    } else {
      const { error: insErr } = await adminClient
        .from("user_session_contexts")
        .insert({
          user_id: ctx.userId,
          session_key_hash: sessionKeyHash,
          active_institution_id: targetInstitutionId,
          device_label: deviceLabel,
          platform,
          last_seen_at: nowIso,
          expires_at: expiresAtIso,
        });

      if (insErr) {
        return jsonResponse({ error: `SESSION_SWITCH_FAILED: ${insErr.message}` }, 500);
      }
    }

    const { data: inst } = await adminClient
      .from("institutions")
      .select("id, code, name, institution_type, primary_color, secondary_color, accent_color, default_locale")
      .eq("id", targetInstitutionId)
      .maybeSingle();

    const { data: roleRows } = await adminClient
      .from("user_roles")
      .select("role_code")
      .eq("user_id", ctx.userId)
      .eq("role_scope", "institution")
      .eq("institution_id", targetInstitutionId)
      .eq("is_active", true);

    const activeRoles = (roleRows ?? []).map((r) => String(r.role_code));
    const effectivePerms = new Set<string>();
    if (activeRoles.length > 0) {
      const { data: rpRows } = await adminClient
        .from("role_permissions")
        .select("permission_code")
        .in("role_code", activeRoles);
      for (const row of rpRows ?? []) effectivePerms.add(String(row.permission_code));

      // Apply per-user overrides scoped to target institution (`deny` always wins)
      const { data: overrideRows } = await adminClient
        .from("user_permission_overrides")
        .select("permission_code, effect")
        .eq("user_id", ctx.userId)
        .eq("permission_scope", "institution")
        .eq("institution_id", targetInstitutionId);

      for (const ov of overrideRows ?? []) {
        const perm = String(ov.permission_code);
        if (ov.effect === "allow") effectivePerms.add(perm);
        if (ov.effect === "deny") effectivePerms.delete(perm);
      }
    }

    await appendAuditLog(adminClient, {
      institutionId: targetInstitutionId,
      actorUserId: ctx.userId,
      actorRole: activeRoles[0] ?? "institution_user",
      action: "SESSION_INSTITUTION_SWITCHED",
      entityType: "user_session_contexts",
      metadata: {
        session_hash_prefix: sessionKeyHash.slice(0, 12),
        target_institution_id: targetInstitutionId,
        platform,
      },
    });

    return jsonResponse(
      {
        status: "switched",
        active_institution: inst,
        active_roles: activeRoles,
        effective_permissions: Array.from(effectivePerms),
      },
      200,
    );
  } catch (err) {
    return jsonResponse({ error: `INTERNAL_ERROR: ${String(err)}` }, 500);
  }
});
