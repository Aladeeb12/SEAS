// SEAS OMR — Stage 3 Edge Function: results-approve-and-publish
// Strictly Separates:
//   - action = "resolve_review" (requires `omr.review`)
//   - action = "approve_sheet"  (requires `results.approve`; blocks unresolved `requires_review`)
//   - action = "publish_exam"   (requires `results.publish`; blocks if unresolved review sheets remain)
//   - action = "post_approval_correction" (requires `results.approve` + mandatory audited `reason`)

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

      const updateFields: Record<string, unknown> = {
        approval_status: "reviewed",
        reviewed_by: ctx.userId,
        reviewed_at: new Date().toISOString(),
        review_reason: reason,
      };
      if (updatedScore !== null && updatedScore >= 0) updateFields.final_score = updatedScore;

      const { error: updErr } = await adminClient
        .from("answer_sheets")
        .update(updateFields)
        .eq("id", sheetId)
        .eq("institution_id", instId)
        .is("deleted_at", null);

      if (updErr) return jsonResponse({ error: `REVIEW_UPDATE_FAILED: ${updErr.message}` }, 400);

      await appendAuditLog(adminClient, {
        institutionId: instId,
        actorUserId: ctx.userId,
        actorRole: ctx.primaryRole ?? "answer_reviewer",
        action: "OMR_SHEET_REVIEW_RESOLVED",
        entityType: "answer_sheets",
        entityId: sheetId,
        reason,
        metadata: { final_score: updatedScore },
      });
      return jsonResponse({ status: "reviewed", sheet_id: sheetId }, 200);
    }

    if (action === "approve_sheet") {
      if (!ctx.effectivePermissions.has("results.approve")) {
        return jsonResponse({ error: "FORBIDDEN: Requires results.approve permission." }, 403);
      }
      const sheetId = String(body.sheet_id ?? "").trim();
      if (!sheetId) return jsonResponse({ error: "INVALID_INPUT: sheet_id is required." }, 400);

      const { data: sheet } = await adminClient
        .from("answer_sheets")
        .select("id, exam_id, student_id, approval_status, final_score")
        .eq("id", sheetId)
        .eq("institution_id", instId)
        .is("deleted_at", null)
        .maybeSingle();

      if (!sheet) return jsonResponse({ error: "ANSWER_SHEET_NOT_FOUND" }, 404);
      if (sheet.approval_status === "pending_review") {
        return jsonResponse(
          { error: "REVIEW_REQUIRED_BEFORE_APPROVAL: Complete human review before approving." },
          400,
        );
      }

      const { error: appErr } = await adminClient
        .from("answer_sheets")
        .update({
          approval_status: "approved",
          approved_by: ctx.userId,
          approved_at: new Date().toISOString(),
        })
        .eq("id", sheetId)
        .eq("institution_id", instId);

      if (appErr) return jsonResponse({ error: `APPROVE_FAILED: ${appErr.message}` }, 400);

      await appendAuditLog(adminClient, {
        institutionId: instId,
        actorUserId: ctx.userId,
        actorRole: ctx.primaryRole ?? "results_approver",
        action: "ANSWER_SHEET_APPROVED",
        entityType: "answer_sheets",
        entityId: sheetId,
        reason,
        metadata: { exam_id: sheet.exam_id, student_id: sheet.student_id, final_score: sheet.final_score },
      });
      return jsonResponse({ status: "approved", sheet_id: sheetId }, 200);
    }

    if (action === "publish_exam") {
      if (!ctx.effectivePermissions.has("results.publish")) {
        return jsonResponse({ error: "FORBIDDEN: Requires results.publish permission." }, 403);
      }
      const examId = String(body.exam_id ?? "").trim();
      if (!examId) return jsonResponse({ error: "INVALID_INPUT: exam_id is required." }, 400);

      const { data: unresolved } = await adminClient
        .from("answer_sheets")
        .select("id")
        .eq("institution_id", instId)
        .eq("exam_id", examId)
        .eq("approval_status", "pending_review")
        .eq("is_excluded_from_scoring", false)
        .is("deleted_at", null);

      if ((unresolved ?? []).length > 0) {
        return jsonResponse(
          { error: `UNRESOLVED_REVIEWS_EXIST: ${(unresolved ?? []).length} sheet(s) still require review.` },
          400,
        );
      }

      const { error: pubErr } = await adminClient
        .from("exams")
        .update({
          results_published_at: new Date().toISOString(),
          results_published_by: ctx.userId,
        })
        .eq("id", examId)
        .eq("institution_id", instId);

      if (pubErr) return jsonResponse({ error: `PUBLISH_FAILED: ${pubErr.message}` }, 400);

      await appendAuditLog(adminClient, {
        institutionId: instId,
        actorUserId: ctx.userId,
        actorRole: ctx.primaryRole ?? "results_approver",
        action: "EXAM_RESULTS_PUBLISHED",
        entityType: "exams",
        entityId: examId,
        reason,
      });
      return jsonResponse({ status: "published", exam_id: examId }, 200);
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

      const { data: existing } = await adminClient
        .from("answer_sheets")
        .select("id, final_score, total_marks")
        .eq("id", sheetId)
        .eq("institution_id", instId)
        .maybeSingle();

      if (!existing) return jsonResponse({ error: "ANSWER_SHEET_NOT_FOUND" }, 404);
      if (newScore > Number(existing.total_marks)) {
        return jsonResponse({ error: "SCORE_EXCEEDS_TOTAL_MARKS" }, 400);
      }

      const { error: corrErr } = await adminClient
        .from("answer_sheets")
        .update({ final_score: newScore })
        .eq("id", sheetId)
        .eq("institution_id", instId);

      if (corrErr) return jsonResponse({ error: `CORRECTION_FAILED: ${corrErr.message}` }, 400);

      await appendAuditLog(adminClient, {
        institutionId: instId,
        actorUserId: ctx.userId,
        actorRole: ctx.primaryRole ?? "results_approver",
        action: "POST_APPROVAL_SCORE_CORRECTED",
        entityType: "answer_sheets",
        entityId: sheetId,
        reason,
        metadata: { previous_score: existing.final_score, new_score: newScore },
      });
      return jsonResponse({ status: "corrected", sheet_id: sheetId, final_score: newScore }, 200);
    }

    return jsonResponse({ error: "INVALID_ACTION" }, 400);
  } catch (err) {
    return jsonResponse({ error: `INTERNAL_ERROR: ${String(err)}` }, 500);
  }
});
