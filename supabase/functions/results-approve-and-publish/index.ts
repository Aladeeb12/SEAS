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

      // Atomic server transaction: review guard + approval + official result recompute + audit log.
      const { data: appData, error: appErr } = await adminClient.schema("private").rpc(
        "approve_answer_sheet_atomic",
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

      // Atomic server transaction: unresolved-review guard + publish stamp + audit log.
      const { data: pubData, error: pubErr } = await adminClient.schema("private").rpc(
        "publish_exam_results_atomic",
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
