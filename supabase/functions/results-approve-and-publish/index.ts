// SEAS OMR — Stage 3 Edge Function: results-approve-and-publish
// Strictly Separates:
//   - action = "resolve_review" (requires `omr.review`, blocks modifying approved sheets)
//   - action = "approve_sheet"  (requires `results.approve`; blocks unresolved `requires_review`)
//   - action = "publish_exam"   (requires `results.publish`; blocks if unresolved review sheets remain)
//   - action = "post_approval_correction" (requires `results.approve` + mandatory audited `reason` + recompute)
// Invokes PostgREST-exposed `public.seas_svc_*` wrappers (service_role ONLY) supporting BOTH
// `public.answer_sheets` AND Flutter-synced `public.submissions`.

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
    const tenant = resolveAuthoritativeTenant(ctx, body.institution_id);
    if (tenant.errorResponse || !tenant.institutionId) return tenant.errorResponse!;
    const instId = tenant.institutionId;

    const action = String(body.action ?? "").trim().toLowerCase();
    const reason = body.reason ? String(body.reason).trim() : null;

    if (action === "resolve_review") {
      if (!ctx.effectivePermissions.has("omr.review")) {
        return jsonResponse({ error: "FORBIDDEN: Requires omr.review permission." }, 403);
      }
      const sheetId = String(body.sheet_id ?? "").trim();
      const updatedScore = body.final_score !== undefined ? Number(body.final_score) : null;
      if (!sheetId) return jsonResponse({ error: "INVALID_INPUT: sheet_id is required." }, 400);

      // Scope teacher-only reviewers strictly to exams they own or classes they teach
      const isSchoolWideReviewer =
        ctx.effectivePermissions.has("results.approve") ||
        ctx.effectivePermissions.has("exams.unified.manage") ||
        ctx.effectivePermissions.has("institution.settings.manage") ||
        ctx.activeRoles.includes("answer_reviewer");
      if (!isSchoolWideReviewer) {
        const [{ data: asRow }, { data: subRow }] = await Promise.all([
          adminClient
            .from("answer_sheets")
            .select("exam_id")
            .eq("id", sheetId)
            .eq("institution_id", instId)
            .maybeSingle(),
          adminClient
            .from("submissions")
            .select("exam_id")
            .eq("id", sheetId)
            .eq("institution_id", instId)
            .maybeSingle(),
        ]);
        const targetExamId = String(asRow?.exam_id ?? subRow?.exam_id ?? "");
        if (!targetExamId) {
          return jsonResponse({ error: "ANSWER_SHEET_NOT_FOUND" }, 404);
        }
        const { data: ex } = await adminClient
          .from("exams")
          .select("id, created_by, academic_unit_id")
          .eq("id", targetExamId)
          .eq("institution_id", instId)
          .maybeSingle();
        let allowedScope = Boolean(ex && String(ex.created_by ?? "") === ctx.userId);
        if (!allowedScope && ex?.academic_unit_id) {
          const { data: ta } = await adminClient
            .from("teacher_assignments")
            .select("id")
            .eq("institution_id", instId)
            .eq("teacher_id", ctx.userId)
            .eq("academic_unit_id", ex.academic_unit_id)
            .eq("is_active", true)
            .is("deleted_at", null)
            .limit(1)
            .maybeSingle();
          allowedScope = Boolean(ta);
        }
        if (!allowedScope) {
          return jsonResponse(
            { error: "FORBIDDEN: Teachers may only review sheets for their own exams or assigned classes." },
            403,
          );
        }
      }

      const { data: revData, error: revErr } = await adminClient.rpc(
        "seas_svc_resolve_sheet_review",
        {
          p_institution_id: instId,
          p_sheet_id: sheetId,
          p_actor_id: ctx.userId,
          p_final_score: updatedScore,
          p_reason: reason,
        },
      );
      if (revErr) {
        const m = revErr.message ?? "REVIEW_UPDATE_FAILED";
        return jsonResponse({ error: m }, m.includes("ANSWER_SHEET_NOT_FOUND") ? 404 : 400);
      }
      return jsonResponse({ status: "reviewed", sheet_id: sheetId, result: revData }, 200);
    }

    if (action === "approve_sheet") {
      if (!ctx.effectivePermissions.has("results.approve")) {
        return jsonResponse({ error: "FORBIDDEN: Requires results.approve permission." }, 403);
      }
      const sheetId = String(body.sheet_id ?? "").trim();
      if (!sheetId) return jsonResponse({ error: "INVALID_INPUT: sheet_id is required." }, 400);

      const { data: appData, error: appErr } = await adminClient.rpc(
        "seas_svc_approve_answer_sheet",
        {
          p_institution_id: instId,
          p_sheet_id: sheetId,
          p_actor_id: ctx.userId,
          p_reason: reason,
        },
      );
      if (appErr) {
        const m = appErr.message ?? "APPROVE_FAILED";
        return jsonResponse({ error: m }, m.includes("ANSWER_SHEET_NOT_FOUND") ? 404 : 400);
      }
      return jsonResponse({ status: "approved", sheet_id: sheetId, result: appData }, 200);
    }

    if (action === "publish_exam") {
      if (!ctx.effectivePermissions.has("results.publish")) {
        return jsonResponse({ error: "FORBIDDEN: Requires results.publish permission." }, 403);
      }
      const examId = String(body.exam_id ?? "").trim();
      if (!examId) return jsonResponse({ error: "INVALID_INPUT: exam_id is required." }, 400);

      const { data: pubData, error: pubErr } = await adminClient.rpc(
        "seas_svc_publish_exam_results",
        {
          p_institution_id: instId,
          p_exam_id: examId,
          p_actor_id: ctx.userId,
          p_reason: reason,
        },
      );
      if (pubErr) {
        const m = pubErr.message ?? "PUBLISH_FAILED";
        return jsonResponse({ error: m }, m.includes("EXAM_NOT_FOUND") ? 404 : 400);
      }
      return jsonResponse({ status: "published", exam_id: examId, result: pubData }, 200);
    }

    if (action === "post_approval_correction") {
      if (!ctx.effectivePermissions.has("results.approve")) {
        return jsonResponse({ error: "FORBIDDEN: Requires results.approve for post-approval correction." }, 403);
      }
      const sheetId = String(body.sheet_id ?? "").trim();
      const newScore = Number(body.final_score ?? -1);
      if (!sheetId || newScore < 0 || !reason || reason.length < 4) {
        return jsonResponse(
          { error: "INVALID_INPUT: sheet_id, final_score >= 0, and audited reason (>= 4 chars) are required." },
          400,
        );
      }

      const { data: corrData, error: corrErr } = await adminClient.rpc(
        "seas_svc_correct_approved_score",
        {
          p_institution_id: instId,
          p_sheet_id: sheetId,
          p_actor_id: ctx.userId,
          p_new_score: newScore,
          p_reason: reason,
        },
      );
      if (corrErr) {
        const m = corrErr.message ?? "CORRECTION_FAILED";
        return jsonResponse({ error: m }, m.includes("ANSWER_SHEET_NOT_FOUND") ? 404 : 400);
      }
      return jsonResponse({ status: "corrected", sheet_id: sheetId, final_score: newScore, result: corrData }, 200);
    }

    return jsonResponse({ error: "INVALID_ACTION" }, 400);
  } catch (err) {
    return jsonResponse({ error: `INTERNAL_ERROR: ${String(err)}` }, 500);
  }
});
