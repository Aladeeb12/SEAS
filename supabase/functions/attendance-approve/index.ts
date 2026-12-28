// SEAS OMR — Pilot Edge Function: attendance-approve
// Server-authoritative approval of Daily or Lesson attendance session.
// Enforces `attendance.approve` permission + tenant match, propagates approved daily
// absences to lesson attendance, and dispatches deduplicated absence notifications
// ONLY after approval.

import {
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

    if (!ctx.effectivePermissions.has("attendance.approve")) {
      return jsonResponse({ error: "FORBIDDEN: Requires attendance.approve permission." }, 403);
    }

    const sessionId = String(body.session_id ?? "").trim();
    if (!sessionId) return jsonResponse({ error: "INVALID_INPUT: session_id is required." }, 400);

    // Confirm session belongs to caller's institution
    const { data: sess } = await adminClient
      .from("attendance_sessions")
      .select("id, institution_id, academic_unit_id")
      .eq("id", sessionId)
      .eq("institution_id", institutionId)
      .maybeSingle();

    if (!sess) {
      return jsonResponse({ error: "NOT_FOUND: Attendance session not found in this institution." }, 404);
    }

    // Scope teacher attendance approval strictly to their assigned classes (admins/managers bypass)
    const isSchoolWideApprover =
      ctx.effectivePermissions.has("institution.settings.manage") ||
      ctx.effectivePermissions.has("academic.structure.manage") ||
      ctx.effectivePermissions.has("students.manage");
    if (!isSchoolWideApprover) {
      const { data: ta } = await adminClient
        .from("teacher_assignments")
        .select("id")
        .eq("institution_id", institutionId)
        .eq("teacher_id", ctx.userId)
        .eq("academic_unit_id", sess.academic_unit_id)
        .eq("is_active", true)
        .is("deleted_at", null)
        .limit(1)
        .maybeSingle();
      if (!ta) {
        return jsonResponse(
          { error: "FORBIDDEN: Teachers may only approve attendance for their assigned classes." },
          403,
        );
      }
    }

    const { data: rpcResult, error: rpcErr } = await adminClient.rpc(
      "seas_svc_approve_attendance_session",
      { p_session_id: sessionId, p_actor_id: ctx.userId },
    );

    if (rpcErr) {
      return jsonResponse({ error: `ATTENDANCE_APPROVE_FAILED: ${rpcErr.message}` }, 400);
    }

    return jsonResponse({ status: "approved", result: rpcResult }, 200);
  } catch (err) {
    return jsonResponse({ error: `INTERNAL_ERROR: ${String(err)}` }, 500);
  }
});
