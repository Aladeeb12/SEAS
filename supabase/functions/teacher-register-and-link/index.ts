// SEAS OMR — Stage 2 Edge Function: teacher-register-and-link
// Unified Teacher Profile Lifecycle:
//   1. Create `public.teacher_profiles` WITHOUT requiring an existing auth/user account.
//   2. Optionally attach initial multi-subject / multi-class `public.teacher_assignments`.
//   3. Optionally link an existing same-tenant `public.users` account (zero duplicates,
//      blocks platform/student/foreign-tenant hijacking) OR issue a unified single-use
//      SHA-256 invitation token in `public.account_activation_tokens`.

import {
  appendAuditLog,
  authenticateRequest,
  CORS_HEADERS,
  getAdminClient,
  jsonResponse,
  resolveAuthoritativeTenant,
  sha256Hex,
} from "../_shared/supabase_auth.ts";

function generateInviteCode(): string {
  const bytes = new Uint8Array(6);
  crypto.getRandomValues(bytes);
  return Array.from(bytes)
    .map((b) => b.toString(16).padStart(2, "0"))
    .join("")
    .toUpperCase();
}

type TeacherProfileRow = {
  id: string;
  user_id: string | null;
  full_name: string;
  employee_number: string | null;
  specialization: string | null;
  phone: string | null;
  email: string | null;
  client_request_key: string | null;
};

const normalizeTeacherName = (value: unknown) => String(value ?? "").trim().toLocaleLowerCase();
const normalizeEmployeeNumber = (value: unknown) => String(value ?? "").trim().toLocaleLowerCase();
const normalizeTeacherEmail = (value: unknown) => String(value ?? "").trim().toLowerCase();
const normalizeTeacherPhone = (value: unknown) => String(value ?? "").replace(/\s+/g, "").toLowerCase();

async function findExistingTeacherProfile(
  adminClient: ReturnType<typeof getAdminClient>,
  params: {
    institutionId: string;
    requestKey: string | null;
    employeeNumber: string | null;
    email: string | null;
    phone: string | null;
  },
): Promise<TeacherProfileRow | null> {
  if (!params.requestKey && !params.employeeNumber && !params.email && !params.phone) {
    return null;
  }

  // Teacher registration is low-volume and institution-scoped. Reading only the
  // identity columns avoids brittle PostgREST OR-filter escaping and lets us
  // compare the exact same normalized values used by the unique DB indexes.
  const { data, error } = await adminClient
    .from("teacher_profiles")
    .select("id, user_id, full_name, employee_number, specialization, phone, email, client_request_key")
    .eq("institution_id", params.institutionId)
    .is("deleted_at", null);

  if (error) throw new Error(`TEACHER_PROFILE_LOOKUP_FAILED: ${error.message}`);

  const rows = (data ?? []) as TeacherProfileRow[];
  const matches = rows.filter((row) =>
    (params.requestKey !== null && row.client_request_key === params.requestKey) ||
    (params.employeeNumber !== null &&
      normalizeEmployeeNumber(row.employee_number) === normalizeEmployeeNumber(params.employeeNumber)) ||
    (params.email !== null &&
      normalizeTeacherEmail(row.email) === normalizeTeacherEmail(params.email)) ||
    (params.phone !== null &&
      normalizeTeacherPhone(row.phone) === normalizeTeacherPhone(params.phone))
  );

  const uniqueMatches = [...new Map(matches.map((row) => [row.id, row])).values()];
  if (uniqueMatches.length > 1) {
    throw new Error("TEACHER_IDENTITY_COLLISION: Supplied identity fields point to different teacher profiles.");
  }
  return uniqueMatches[0] ?? null;
}

async function ensureInstitutionRole(
  adminClient: ReturnType<typeof getAdminClient>,
  params: { userId: string; institutionId: string; roleCode: string; grantedBy: string | null },
): Promise<void> {
  const { data: existingRole, error: lookupError } = await adminClient
    .from("user_roles")
    .select("id, is_active")
    .eq("user_id", params.userId)
    .eq("institution_id", params.institutionId)
    .eq("role_scope", "institution")
    .eq("role_code", params.roleCode)
    .maybeSingle();

  if (lookupError) throw new Error(`TEACHER_ROLE_LOOKUP_FAILED: ${lookupError.message}`);

  if (existingRole?.id) {
    if (!existingRole.is_active) {
      const { error } = await adminClient
        .from("user_roles")
        .update({ is_active: true, granted_by: params.grantedBy })
        .eq("id", existingRole.id);
      if (error) throw new Error(`TEACHER_ROLE_REACTIVATION_FAILED: ${error.message}`);
    }
    return;
  }

  const { error: insertError } = await adminClient.from("user_roles").insert({
    user_id: params.userId,
    role_code: params.roleCode,
    role_scope: "institution",
    institution_id: params.institutionId,
    is_active: true,
    granted_by: params.grantedBy,
  });

  if (insertError) {
    // A concurrent retry may have inserted the same scoped role. Treat only
    // that exact unique-race as success; every other failure must surface.
    const { data: racedRole, error: retryLookupError } = await adminClient
      .from("user_roles")
      .select("id, is_active")
      .eq("user_id", params.userId)
      .eq("institution_id", params.institutionId)
      .eq("role_scope", "institution")
      .eq("role_code", params.roleCode)
      .maybeSingle();
    if (retryLookupError || !racedRole?.id) {
      throw new Error(`TEACHER_ROLE_CREATE_FAILED: ${insertError.message}`);
    }
    if (!racedRole.is_active) {
      const { error } = await adminClient
        .from("user_roles")
        .update({ is_active: true, granted_by: params.grantedBy })
        .eq("id", racedRole.id);
      if (error) throw new Error(`TEACHER_ROLE_REACTIVATION_FAILED: ${error.message}`);
    }
  }
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS_HEADERS });
  if (req.method !== "POST") return jsonResponse({ error: "METHOD_NOT_ALLOWED" }, 405);

  try {
    const adminClient = getAdminClient();
    const { ctx, errorResponse } = await authenticateRequest(req, adminClient);
    if (errorResponse || !ctx) return errorResponse!;

    if (
      !ctx.effectivePermissions.has("teachers.manage") &&
      !ctx.effectivePermissions.has("users.manage") &&
      !ctx.effectivePermissions.has("academic.structure.manage")
    ) {
      return jsonResponse(
        { error: "FORBIDDEN: Requires teachers.manage, users.manage, or academic.structure.manage." },
        403,
      );
    }

    const body = await req.json();
    const tenant = resolveAuthoritativeTenant(ctx, body.institution_id);
    if (tenant.errorResponse || !tenant.institutionId) return tenant.errorResponse!;
    const instId = tenant.institutionId;

    const fullName = String(body.full_name ?? "").trim();
    if (fullName.length < 2) {
      return jsonResponse({ error: "INVALID_INPUT: full_name is required." }, 400);
    }

    const employeeNumber = body.employee_number ?? body.employee_code
      ? String(body.employee_number ?? body.employee_code).trim()
      : null;
    const specialization = body.specialization ? String(body.specialization).trim() : null;
    const phone = body.phone ? String(body.phone).trim() : null;
    const email = body.email ? String(body.email).trim().toLowerCase() : null;
    const accountAction = String(body.account_action ?? "none").trim().toLowerCase(); // none | link_existing | send_invitation
    const requestKeyRaw = String(body.idempotency_key ?? body.client_request_key ?? "").trim();
    const requestKey = requestKeyRaw || null;
    if (requestKey && (requestKey.length < 8 || requestKey.length > 128)) {
      return jsonResponse({ error: "INVALID_INPUT: idempotency_key must contain 8..128 characters." }, 400);
    }
    if (!["none", "link_existing", "send_invitation"].includes(accountAction)) {
      return jsonResponse({ error: "INVALID_INPUT: unsupported account_action." }, 400);
    }
    if (!requestKey && !employeeNumber && !email && !phone) {
      return jsonResponse({
        error: "IDEMPOTENCY_KEY_REQUIRED: Supply an idempotency_key when no employee number, email, or phone is available.",
      }, 400);
    }

    // Pre-validate `link_existing` target BEFORE creating profile so failures leave zero orphan rows
    let validatedLinkUserId: string | null = null;
    if (accountAction === "link_existing") {
      const requestedUserId = body.link_user_id ? String(body.link_user_id).trim() : null;
      let userQuery = adminClient
        .from("users")
        .select("id, user_scope, institution_id, is_active, deleted_at")
        .eq("user_scope", "institution")
        .eq("is_active", true)
        .is("deleted_at", null);

      if (requestedUserId) {
        userQuery = userQuery.eq("id", requestedUserId);
      } else if (email) {
        userQuery = userQuery.eq("email_or_username", email);
      } else {
        return jsonResponse({ error: "INVALID_INPUT: link_user_id or email is required for link_existing." }, 400);
      }

      const { data: targetUser, error: targetUserError } = await userQuery.maybeSingle();
      if (targetUserError) {
        return jsonResponse({ error: `TARGET_USER_LOOKUP_FAILED: ${targetUserError.message}` }, 500);
      }
      if (!targetUser) {
        return jsonResponse({ error: "TARGET_USER_NOT_FOUND: No eligible institution account found." }, 404);
      }

      // Cross-tenant safety: only an active membership is sufficient. A suspended
      // or disabled membership must use the explicit reactivation/invitation path.
      const { data: targetMembership, error: membershipLookupError } = await adminClient
        .from("institution_memberships")
        .select("id, membership_status")
        .eq("user_id", targetUser.id)
        .eq("institution_id", instId)
        .eq("membership_status", "active")
        .is("deleted_at", null)
        .maybeSingle();
      if (membershipLookupError) {
        return jsonResponse({ error: `TARGET_MEMBERSHIP_LOOKUP_FAILED: ${membershipLookupError.message}` }, 500);
      }

      if (!targetMembership && String(targetUser.institution_id ?? "") !== instId) {
        return jsonResponse(
          { error: "CROSS_TENANT_LINK_FORBIDDEN: Use send_invitation to invite a user from outside this institution." },
          403,
        );
      }

      // Reject incompatible student role in this institution
      const { data: studentRole, error: studentRoleError } = await adminClient
        .from("user_roles")
        .select("id")
        .eq("user_id", targetUser.id)
        .eq("institution_id", instId)
        .eq("role_code", "student")
        .eq("is_active", true)
        .maybeSingle();
      if (studentRoleError) {
        return jsonResponse({ error: `TARGET_ROLE_LOOKUP_FAILED: ${studentRoleError.message}` }, 500);
      }

      if (studentRole) {
        return jsonResponse(
          { error: "INCOMPATIBLE_ROLE_COMBINATION: Cannot link an active student account as a teacher." },
          400,
        );
      }

      validatedLinkUserId = String(targetUser.id);
    }

    // 1. Reuse an existing profile on retries/identity matches, otherwise create
    // it once. The DB request key closes the race between concurrent retries.
    let profile: TeacherProfileRow | null;
    let profileCreated = false;
    try {
      profile = await findExistingTeacherProfile(adminClient, {
        institutionId: instId,
        requestKey,
        employeeNumber,
        email,
        phone,
      });
    } catch (lookupError) {
      const message = String(lookupError);
      const status = message.includes("TEACHER_IDENTITY_COLLISION") ? 409 : 500;
      return jsonResponse({ error: message }, status);
    }

    if (profile) {
      const identityConflicts =
        normalizeTeacherName(profile.full_name) !== normalizeTeacherName(fullName) ||
        (employeeNumber !== null && profile.employee_number !== null &&
          normalizeEmployeeNumber(profile.employee_number) !== normalizeEmployeeNumber(employeeNumber)) ||
        (email !== null && profile.email !== null &&
          normalizeTeacherEmail(profile.email) !== normalizeTeacherEmail(email)) ||
        (phone !== null && profile.phone !== null &&
          normalizeTeacherPhone(profile.phone) !== normalizeTeacherPhone(phone));
      if (identityConflicts) {
        return jsonResponse({
          error: "IDEMPOTENCY_PAYLOAD_MISMATCH: This request key or identity already belongs to a different teacher profile.",
        }, 409);
      }

      const patch: Record<string, unknown> = {};
      if (requestKey && !profile.client_request_key) patch.client_request_key = requestKey;
      if (employeeNumber && !profile.employee_number) patch.employee_number = employeeNumber;
      if (email && !profile.email) patch.email = email;
      if (phone && !profile.phone) patch.phone = phone;
      if (specialization && !profile.specialization) patch.specialization = specialization;
      if (Object.keys(patch).length > 0) {
        const { error: patchError } = await adminClient
          .from("teacher_profiles")
          .update(patch)
          .eq("id", profile.id)
          .eq("institution_id", instId);
        if (patchError) {
          return jsonResponse({ error: `TEACHER_PROFILE_RETRY_PATCH_FAILED: ${patchError.message}` }, 500);
        }
        profile = { ...profile, ...patch };
      }
    } else {
      const { data: inserted, error: profErr } = await adminClient
        .from("teacher_profiles")
        .insert({
          institution_id: instId,
          user_id: null,
          full_name: fullName,
          employee_number: employeeNumber,
          specialization,
          phone,
          email,
          client_request_key: requestKey,
          employment_status: "active",
        })
        .select("id, user_id, full_name, employee_number, specialization, phone, email, client_request_key")
        .maybeSingle();

      if (profErr || !inserted) {
        // Another identical request may have won the unique-key race. Re-read
        // and continue using that row; unrelated uniqueness/errors remain 409.
        try {
          profile = await findExistingTeacherProfile(adminClient, {
            institutionId: instId,
            requestKey,
            employeeNumber,
            email,
            phone,
          });
        } catch {
          profile = null;
        }
        if (!profile) {
          const duplicate = profErr?.code === "23505";
          return jsonResponse({
            error: `TEACHER_PROFILE_CREATE_FAILED: ${profErr?.message ?? "unknown"}`,
          }, duplicate ? 409 : 500);
        }
      } else {
        profile = inserted as TeacherProfileRow;
        profileCreated = true;
      }
    }

    if (!profile) {
      return jsonResponse({ error: "TEACHER_PROFILE_CREATE_FAILED: profile could not be resolved." }, 500);
    }

    // 2. Optional initial assignments are idempotent too: look up the same
    // active scope first and recover a concurrent unique-index race.
    const assignments = Array.isArray(body.assignments) ? body.assignments : [];
    const createdAssignments: string[] = [];
    for (const item of assignments) {
      if (!item?.academic_unit_id || !item?.subject_id || !item?.academic_year_id) {
        return jsonResponse({ error: "INVALID_ASSIGNMENT: academic_unit_id, subject_id, and academic_year_id are required." }, 400);
      }
      const assignmentKey = {
        institution_id: instId,
        teacher_profile_id: profile.id,
        academic_unit_id: String(item.academic_unit_id),
        subject_id: String(item.subject_id),
        academic_year_id: String(item.academic_year_id),
      };
      const { data: existingAssignment, error: assignmentLookupError } = await adminClient
        .from("teacher_assignments")
        .select("id")
        .match(assignmentKey)
        .eq("assignment_status", "active")
        .is("deleted_at", null)
        .maybeSingle();
      if (assignmentLookupError) {
        return jsonResponse({ error: `TEACHER_ASSIGNMENT_LOOKUP_FAILED: ${assignmentLookupError.message}` }, 500);
      }
      if (existingAssignment?.id) {
        createdAssignments.push(String(existingAssignment.id));
        continue;
      }

      const { data: ta, error: assignmentInsertError } = await adminClient
        .from("teacher_assignments")
        .insert({
          ...assignmentKey,
          is_active: true,
          assignment_status: "active",
        })
        .select("id")
        .maybeSingle();
      if (assignmentInsertError || !ta?.id) {
        const { data: racedAssignment } = await adminClient
          .from("teacher_assignments")
          .select("id")
          .match(assignmentKey)
          .eq("assignment_status", "active")
          .is("deleted_at", null)
          .maybeSingle();
        if (!racedAssignment?.id) {
          return jsonResponse({
            error: `TEACHER_ASSIGNMENT_CREATE_FAILED: ${assignmentInsertError?.message ?? "unknown"}`,
          }, 500);
        }
        createdAssignments.push(String(racedAssignment.id));
        continue;
      }
      createdAssignments.push(String(ta.id));
    }

    let linkedUserId: string | null = null;
    let invitationCode: string | null = null;

    // 3a. Link validated same-tenant account without duplicates
    if (accountAction === "link_existing" && validatedLinkUserId) {
      // Never overwrite an existing account link before checking ownership.
      if (profile.user_id && profile.user_id !== validatedLinkUserId) {
        return jsonResponse({
          error: "TEACHER_PROFILE_ALREADY_LINKED: This teacher profile belongs to another login account.",
        }, 409);
      }

      const { error: linkErr } = await adminClient
        .from("teacher_profiles")
        .update({ user_id: validatedLinkUserId })
        .eq("id", profile.id)
        .eq("institution_id", instId);

      if (linkErr) {
        return jsonResponse({ error: `TEACHER_LINK_FAILED: ${linkErr.message}` }, 400);
      }

      const { error: membershipError } = await adminClient.from("institution_memberships").upsert(
        {
          user_id: validatedLinkUserId,
          institution_id: instId,
          membership_status: "active",
          invited_by: ctx.userId,
        },
        { onConflict: "user_id,institution_id" },
      );
      if (membershipError) {
        return jsonResponse({ error: `TEACHER_MEMBERSHIP_UPSERT_FAILED: ${membershipError.message}` }, 500);
      }

      await ensureInstitutionRole(adminClient, {
        userId: validatedLinkUserId,
        institutionId: instId,
        roleCode: "teacher",
        grantedBy: ctx.userId,
      });

      const { error: assignmentLinkError } = await adminClient
        .from("teacher_assignments")
        .update({ teacher_id: validatedLinkUserId })
        .eq("institution_id", instId)
        .eq("teacher_profile_id", profile.id)
        .is("deleted_at", null);
      if (assignmentLinkError) {
        return jsonResponse({ error: `TEACHER_ASSIGNMENT_LINK_FAILED: ${assignmentLinkError.message}` }, 500);
      }

      linkedUserId = validatedLinkUserId;
    } else if (accountAction === "send_invitation") {
      // 3b. Issue unified single-use SHA-256 invitation token (reuses account_activation_tokens!)
      // Revoke any outstanding invite for this same teacher before issuing
      // a new one. This makes retries safe without leaving multiple valid codes.
      const revokedAt = new Date().toISOString();
      const { error: revokeError } = await adminClient
        .from("account_activation_tokens")
        .update({ revoked_at: revokedAt })
        .eq("institution_id", instId)
        .eq("teacher_profile_id", profile.id)
        .eq("target_role", "teacher")
        .eq("invitation_type", "invitation")
        .is("consumed_at", null)
        .is("revoked_at", null);
      if (revokeError) {
        return jsonResponse({ error: `TEACHER_INVITATION_REVOKE_FAILED: ${revokeError.message}` }, 500);
      }

      const rawCode = generateInviteCode();
      const tokenHash = await sha256Hex(`${instId}:${rawCode}`);
      const expiresAt = new Date(Date.now() + 7 * 24 * 60 * 60 * 1000).toISOString();

      // Only pass created_by if actor's primary users.institution_id matches instId (composite FK safety)
      const { data: actorUserRow } = await adminClient
        .from("users")
        .select("institution_id")
        .eq("id", ctx.userId)
        .maybeSingle();
      const safeCreatedBy = actorUserRow?.institution_id === instId ? ctx.userId : null;

      const { error: invErr } = await adminClient.from("account_activation_tokens").insert({
        institution_id: instId,
        user_id: null,
        invitation_type: "invitation",
        target_role: "teacher",
        invite_email: email,
        invite_phone: phone,
        teacher_profile_id: profile.id,
        token_hash: tokenHash,
        expires_at: expiresAt,
        created_by: safeCreatedBy,
      });

      if (invErr) {
        return jsonResponse({ error: `INVITATION_CREATE_FAILED: ${invErr.message}` }, 500);
      }
      invitationCode = rawCode;
    }

    await appendAuditLog(adminClient, {
      institutionId: instId,
      actorUserId: ctx.userId,
      actorRole: ctx.primaryRole ?? "institution_admin",
      action: "TEACHER_PROFILE_REGISTERED",
      entityType: "teacher_profiles",
      entityId: profile.id,
      metadata: {
        account_action: accountAction,
        linked_user_id: linkedUserId,
        assignments_count: createdAssignments.length,
        invitation_issued: invitationCode !== null,
        idempotent_replay: !profileCreated,
        idempotency_key_present: requestKey !== null,
      },
    });

    return jsonResponse(
      {
        status: profileCreated ? "created" : "reused",
        teacher_profile: profile,
        assignment_ids: createdAssignments,
        linked_user_id: linkedUserId ?? profile.user_id,
        invitation_code: invitationCode,
      },
      profileCreated ? 201 : 200,
    );
  } catch (err) {
    return jsonResponse({ error: `INTERNAL_ERROR: ${String(err)}` }, 500);
  }
});
