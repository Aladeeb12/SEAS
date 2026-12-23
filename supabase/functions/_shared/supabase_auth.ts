// SEAS OMR — Shared Server-Authoritative Auth, Session-Scoped Multi-Tenant RBAC & Audit Helper
// Target Runtime: Supabase Edge Functions (Deno)
// Stage 2 Upgrade: Resolves active institution per session (`x-seas-session-id` /
// `x-seas-institution-id`) validated against `public.institution_memberships` (Fail-Closed).

import { createClient, SupabaseClient } from "https://esm.sh/@supabase/supabase-js@2.49.1";

export const CORS_HEADERS: Record<string, string> = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers":
    "authorization, x-client-info, apikey, content-type, x-seas-session-id, x-seas-institution-id",
  "Access-Control-Allow-Methods": "POST, GET, OPTIONS",
};

export interface InstitutionMembershipInfo {
  institutionId: string;
  membershipStatus: string;
  isDefault: boolean;
}

export interface AuthContext {
  userId: string;
  email: string;
  userScope: "platform" | "institution";
  institutionId: string | null;
  sessionKey: string | null;
  primaryRole: string | null;
  activeRoles: string[];
  effectivePermissions: Set<string>;
  memberships: InstitutionMembershipInfo[];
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

  const userScope = userRow.user_scope as "platform" | "institution";
  const sessionKey = (req.headers.get("x-seas-session-id") ?? "").trim() || null;
  const requestedInstHeader = (req.headers.get("x-seas-institution-id") ?? "").trim() || null;

  let activeInstitutionId: string | null = null;
  let memberships: InstitutionMembershipInfo[] = [];

  if (userScope === "institution") {
    const { data: membershipRows } = await adminClient
      .from("institution_memberships")
      .select("institution_id, membership_status, is_default")
      .eq("user_id", userId)
      .eq("membership_status", "active")
      .is("deleted_at", null);

    memberships = (membershipRows ?? []).map((m) => ({
      institutionId: String(m.institution_id),
      membershipStatus: String(m.membership_status),
      isDefault: Boolean(m.is_default),
    }));

    const activeInstSet = new Set(memberships.map((m) => m.institutionId));

    // Priority 1: Verified Session-Scoped Context (never collides across devices)
    if (sessionKey) {
      const sessionKeyHash = await sha256Hex(sessionKey);
      const { data: sessRow } = await adminClient
        .from("user_session_contexts")
        .select("active_institution_id, revoked_at")
        .eq("user_id", userId)
        .eq("session_key_hash", sessionKeyHash)
        .maybeSingle();

      if (!sessRow || sessRow.revoked_at !== null || !activeInstSet.has(String(sessRow.active_institution_id))) {
        return {
          errorResponse: jsonResponse(
            { error: "SESSION_REVOKED_OR_INVALID: Active session context is invalid or revoked." },
            403,
          ),
        };
      }
      activeInstitutionId = String(sessRow.active_institution_id);
    } else if (requestedInstHeader) {
      // Priority 2: Explicit institution header validated strictly against active memberships (Fail-Closed)
      if (!activeInstSet.has(requestedInstHeader)) {
        return {
          errorResponse: jsonResponse(
            { error: "TENANT_MEMBERSHIP_DENIED: User does not hold an active membership in the requested institution." },
            403,
          ),
        };
      }
      activeInstitutionId = requestedInstHeader;
    } else {
      // Priority 3: Default active membership or legacy users.institution_id
      const def = memberships.find((m) => m.isDefault) ?? memberships[0];
      activeInstitutionId = def ? def.institutionId : (userRow.institution_id ? String(userRow.institution_id) : null);
    }
  }

  const { data: roleRows } = await adminClient
    .from("user_roles")
    .select("role_code, role_scope, institution_id")
    .eq("user_id", userId)
    .eq("is_active", true);

  const activeRoles = (roleRows ?? [])
    .filter((r) =>
      r.role_scope === userScope &&
      (r.institution_id ?? null) === (activeInstitutionId ?? null)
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
      ov.permission_scope !== userScope ||
      (ov.institution_id ?? null) !== (activeInstitutionId ?? null)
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
      userScope,
      institutionId: activeInstitutionId,
      sessionKey,
      primaryRole: activeRoles[0] ?? (userRow.role ? String(userRow.role) : null),
      activeRoles,
      effectivePermissions,
      memberships,
    },
  };
}

/**
 * Enforces server-authoritative active tenant: NEVER trusts a client-supplied
 * institution_id that differs from the session's verified active institution_id.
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
