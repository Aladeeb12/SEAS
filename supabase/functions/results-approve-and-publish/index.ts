// SEAS OMR — Stage 3 Edge Function: results-approve-and-publish
// All state-changing result operations are delegated to service-role-only
// transactional RPCs. The authenticated caller's permissions are checked here.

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
      const answers = Array.isArray(body.answers) ? body.answers : null;
      if (!sheetId || !answers || answers.length === 0) {
        return jsonResponse(
          { error: "INVALID_INPUT: sheet_id and a non-empty per-question answers array are required." },
          400,
        );
      }

      const { data, error } = await adminClient.rpc("omr_resolve_answer_sheet_review_server", {
        p_institution_id: instId,
        p_sheet_id: sheetId,
        p_actor_id: ctx.userId,
        p_reason: reason,
        p_answers: answers,
      });
      if (error) return jsonResponse({ error: `REVIEW_UPDATE_FAILED: ${error.message}` }, 400);
      return jsonResponse(data ?? { status: "reviewed", sheet_id: sheetId }, 200);
    }

    if (action === "approve_sheet") {
      if (!ctx.effectivePermissions.has("results.approve")) {
        return jsonResponse({ error: "FORBIDDEN: Requires results.approve permission." }, 403);
      }
      const sheetId = String(body.sheet_id ?? "").trim();
      if (!sheetId) return jsonResponse({ error: "INVALID_INPUT: sheet_id is required." }, 400);

      const { data, error } = await adminClient.rpc("omr_approve_answer_sheet_server", {
        p_institution_id: instId,
        p_sheet_id: sheetId,
        p_actor_id: ctx.userId,
        p_reason: reason,
      });
      if (error) return jsonResponse({ error: `APPROVE_FAILED: ${error.message}` }, 400);
      return jsonResponse(data ?? { status: "approved", sheet_id: sheetId }, 200);
    }

    if (action === "publish_exam") {
      if (!ctx.effectivePermissions.has("results.publish")) {
        return jsonResponse({ error: "FORBIDDEN: Requires results.publish permission." }, 403);
      }
      const examId = String(body.exam_id ?? "").trim();
      if (!examId) return jsonResponse({ error: "INVALID_INPUT: exam_id is required." }, 400);

      const { data, error } = await adminClient.rpc("omr_publish_exam_results_server", {
        p_institution_id: instId,
        p_exam_id: examId,
        p_actor_id: ctx.userId,
        p_reason: reason,
      });
      if (error) return jsonResponse({ error: `PUBLISH_FAILED: ${error.message}` }, 400);
      return jsonResponse(data ?? { status: "published", exam_id: examId }, 200);
    }

    if (action === "post_approval_correction") {
      if (!ctx.effectivePermissions.has("results.approve")) {
        return jsonResponse({ error: "FORBIDDEN: Requires results.approve for post-approval correction." }, 403);
      }
      const sheetId = String(body.sheet_id ?? "").trim();
      const newScore = Number(body.final_score ?? -1);
      if (!sheetId || !Number.isFinite(newScore) || newScore < 0 || !reason || reason.length < 4) {
        return jsonResponse(
          { error: "INVALID_INPUT: sheet_id, final_score >= 0, and audited reason (>= 4 chars) are required." },
          400,
        );
      }

      const { data, error } = await adminClient.rpc("omr_correct_approved_answer_sheet_server", {
        p_institution_id: instId,
        p_sheet_id: sheetId,
        p_actor_id: ctx.userId,
        p_new_score: newScore,
        p_reason: reason,
      });
      if (error) return jsonResponse({ error: `CORRECTION_FAILED: ${error.message}` }, 400);
      return jsonResponse(data ?? { status: "corrected", sheet_id: sheetId, final_score: newScore }, 200);
    }

    return jsonResponse({ error: "INVALID_ACTION" }, 400);
  } catch (err) {
    return jsonResponse({ error: `INTERNAL_ERROR: ${String(err)}` }, 500);
  }
});
