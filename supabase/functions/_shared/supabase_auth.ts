// SEAS OMR — Shared Server-Authoritative Auth, Multi-Role RBAC, Tenant & Audit Helper
// Target Runtime: Supabase Edge Functions (Deno)

import { createClient, SupabaseClient } from "https://esm.sh/@supabase/supabase-js@2.49.1";

export const CORS_HEADERS: Record<string, string> = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, GET, OPTIONS",
};

export interface AuthContext {
  userId: string;
  email: string;
  userScope: "platform" | "institution";
  institutionId: string | null;
  primaryRole: string | null;
  activeRoles: string[];
  effectivePermissions: Set<string>;
}

export function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...CORS_HEADERS, "Content-Type": "application/json; charset=utf-8" },
  });
}

export function getAdminClient(): SupabaseClient {
  const url = Deno.env.get("SUPABASE_URL");
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!url || !serviceKey) {
    throw new Error("SERVER_CONFIG_ERROR: Missing SUPABASE_URL or SUPABASE_SERVICE_ROLE_KEY.");
  }
  return createClient(url, serviceKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  });
}

export async function sha256Hex(raw: string): Promise<string> {
  const data = new TextEncoder().encode(raw);
  const digest = await crypto.subtle.digest("SHA-256", data);
  return Array.from(new Uint8Array(digest))
    .map((b) => b.toString(16).padStart(2, "0"))
    .join("");
}

export function normalizePhone(raw: string | null | undefined): string {
  return (raw ?? "").replace(/\s+/g, "").trim().toLowerCase();
}

export async function authenticateRequest(
  req: Request,
  adminClient: SupabaseClient,
): Promise<{ ctx?: AuthContext; errorResponse?: Response }> {
  const authHeader = req.headers.get("Authorization") ?? "";
  const token = authHeader.startsWith("Bearer ") ? authHeader.slice(7).trim() : "";
  if (!token) {
    return { errorResponse: jsonResponse({ error: "UNAUTHORIZED: Missing bearer token." }, 401) };
  }

  const { data: authData, error: authErr } = await adminClient.auth.getUser(token);
  if (authErr || !authData?.user) {
    return { errorResponse: jsonResponse({ error: "UNAUTHORIZED: Invalid or expired session token." }, 401) };
  }

  const userId = authData.user.id;
  const { data: userRow, error: profileErr } = await adminClient
    .from("users")
    .select("id, institution_id, user_scope, role, is_active, deleted_at, email_or_username")
    .eq("id", userId)
    .maybeSingle();

  if (profileErr || !userRow || !userRow.is_active || userRow.deleted_at) {
    return { errorResponse: jsonResponse({ error: "FORBIDDEN: User profile is missing or inactive." }, 403) };
  }

  const { data: roleRows } = await adminClient
    .from("user_roles")
    .select("role_code, role_scope, institution_id")
    .eq("user_id", userId)
    .eq("is_active", true);

  const activeRoles = (roleRows ?? [])
    .filter((r) =>
      r.role_scope === userRow.user_scope &&
      (r.institution_id ?? null) === (userRow.institution_id ?? null)
    )
    .map((r) => String(r.role_code));

  const effectivePermissions = new Set<string>();
  if (activeRoles.length > 0) {
    const { data: rpRows } = await adminClient
      .from("role_permissions")
      .select("permission_code")
      .in("role_code", activeRoles);
    for (const row of rpRows ?? []) {
      effectivePermissions.add(String(row.permission_code));
    }
  }

  const { data: overrideRows } = await adminClient
    .from("user_permission_overrides")
    .select("permission_code, effect, permission_scope, institution_id")
    .eq("user_id", userId);

  for (const ov of overrideRows ?? []) {
    if (
      ov.permission_scope !== userRow.user_scope ||
      (ov.institution_id ?? null) !== (userRow.institution_id ?? null)
    ) {
      continue;
    }
    const perm = String(ov.permission_code);
    if (ov.effect === "allow") effectivePermissions.add(perm);
    if (ov.effect === "deny") effectivePermissions.delete(perm);
  }

  return {
    ctx: {
      userId,
      email: authData.user.email ?? String(userRow.email_or_username ?? ""),
      userScope: userRow.user_scope as "platform" | "institution",
      institutionId: userRow.institution_id ? String(userRow.institution_id) : null,
      primaryRole: userRow.role ? String(userRow.role) : null,
      activeRoles,
      effectivePermissions,
    },
  };
}

/**
 * Enforces Single-Tenant-Per-Account server-side: NEVER trusts a client-supplied
 * institution_id that differs from the authenticated user's bound institution_id.
 */
export function resolveAuthoritativeTenant(
  ctx: AuthContext,
  clientInstitutionId?: string | null,
): { institutionId?: string; errorResponse?: Response } {
  if (ctx.userScope !== "institution" || !ctx.institutionId) {
    return {
      errorResponse: jsonResponse(
        { error: "FORBIDDEN: Endpoint requires an active institution-scoped account." },
        403,
      ),
    };
  }
  if (clientInstitutionId && clientInstitutionId !== ctx.institutionId) {
    return {
      errorResponse: jsonResponse(
        { error: "TENANT_MISMATCH: Cross-tenant institution_id is strictly forbidden." },
        403,
      ),
    };
  }
  return { institutionId: ctx.institutionId };
}

export async function appendAuditLog(
  adminClient: SupabaseClient,
  entry: {
    institutionId: string | null;
    actorUserId: string | null;
    actorRole: string;
    action: string;
    entityType: string;
    entityId?: string | null;
    reason?: string | null;
    metadata?: Record<string, unknown>;
  },
): Promise<void> {
  await adminClient.from("audit_logs").insert({
    institution_id: entry.institutionId,
    actor_user_id: entry.actorUserId,
    actor_role: entry.actorRole,
    action: entry.action,
    entity_type: entry.entityType,
    entity_id: entry.entityId ?? null,
    reason: entry.reason ?? null,
    metadata_json: entry.metadata ?? {},
  });
}
