// SEAS OMR — Stage A / Pilot Edge Function: platform-create-institution
// Provisions a new educational institution, its initial subscription, and its
// Institution Owner account atomically. Requires `platform.institutions.create`.

import {
  appendAuditLog,
  authenticateRequest,
  CORS_HEADERS,
  getAdminClient,
  jsonResponse,
} from "../_shared/supabase_auth.ts";

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS_HEADERS });
  if (req.method !== "POST") return jsonResponse({ error: "METHOD_NOT_ALLOWED" }, 405);

  try {
    const adminClient = getAdminClient();
    const { ctx, errorResponse } = await authenticateRequest(req, adminClient);
    if (errorResponse || !ctx) return errorResponse!;

    if (ctx.userScope !== "platform" || !ctx.effectivePermissions.has("platform.institutions.create")) {
      return jsonResponse({ error: "FORBIDDEN: Requires platform.institutions.create permission." }, 403);
    }

    const body = await req.json();
    const code = String(body.code ?? "").trim().toLowerCase();
    const name = String(body.name ?? "").trim();
    const institutionType = String(body.institution_type ?? "SCHOOL").trim().toUpperCase();
    const ownerFullName = String(body.owner_full_name ?? "").trim();
    const ownerEmail = String(body.owner_email ?? "").trim().toLowerCase();
    const ownerPassword = String(body.owner_password ?? "");
    const planCode = String(body.plan_code ?? "school_cloud").trim();

    if (!code || !name || !ownerFullName || !ownerEmail || ownerPassword.length < 8) {
      return jsonResponse(
        { error: "INVALID_INPUT: code, name, owner_full_name, owner_email, and strong owner_password (>= 8 chars) are required." },
        400,
      );
    }

    // 1. Create Institution
    const { data: inst, error: instErr } = await adminClient
      .from("institutions")
      .insert({
        code,
        name,
        institution_type: institutionType,
        subscription_status: "trial",
        is_active: true,
      })
      .select("id, code, name")
      .single();

    if (instErr || !inst) {
      return jsonResponse({ error: `INSTITUTION_CREATE_FAILED: ${instErr?.message ?? "unknown"}` }, 400);
    }

    // 2. Provision Institution Owner in GoTrue Auth
    const { data: createdAuth, error: authCreateErr } = await adminClient.auth.admin.createUser({
      email: ownerEmail,
      password: ownerPassword,
      email_confirm: true,
      user_metadata: { full_name: ownerFullName, institution_id: inst.id },
    });

    if (authCreateErr || !createdAuth?.user) {
      await adminClient.from("institutions").delete().eq("id", inst.id);
      return jsonResponse({ error: `OWNER_AUTH_CREATE_FAILED: ${authCreateErr?.message ?? "unknown"}` }, 400);
    }

    const ownerId = createdAuth.user.id;

    // 3. Create public.users + user_roles (`institution_owner`) + initial trial subscription
    const { error: userErr } = await adminClient.from("users").insert({
      id: ownerId,
      institution_id: inst.id,
      user_scope: "institution",
      full_name: ownerFullName,
      email_or_username: ownerEmail,
      role: "institution_owner",
      must_change_password: true,
      is_active: true,
    });

    if (userErr) {
      await adminClient.auth.admin.deleteUser(ownerId);
      await adminClient.from("institutions").delete().eq("id", inst.id);
      return jsonResponse({ error: `OWNER_PROFILE_FAILED: ${userErr.message}` }, 400);
    }

    await adminClient.from("user_roles").insert({
      user_id: ownerId,
      role_code: "institution_owner",
      role_scope: "institution",
      institution_id: inst.id,
      granted_by: ctx.userId,
      is_active: true,
    });

    await adminClient.from("subscriptions").insert({
      institution_id: inst.id,
      plan_code: ["starter_cloud", "school_cloud", "enterprise_cloud"].includes(planCode) ? planCode : "school_cloud",
      status: "trial",
    });

    await appendAuditLog(adminClient, {
      institutionId: inst.id,
      actorUserId: ctx.userId,
      actorRole: ctx.primaryRole ?? "platform_super_admin",
      action: "PLATFORM_INSTITUTION_PROVISIONED",
      entityType: "institutions",
      entityId: inst.id,
      metadata: { code, name, owner_user_id: ownerId, owner_email: ownerEmail },
    });

    return jsonResponse(
      {
        institution_id: inst.id,
        code: inst.code,
        name: inst.name,
        owner_user_id: ownerId,
        must_change_password: true,
      },
      201,
    );
  } catch (err) {
    return jsonResponse({ error: `INTERNAL_ERROR: ${String(err)}` }, 500);
  }
});
