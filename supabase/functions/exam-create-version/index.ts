// SEAS OMR — Stage 3 Edge Function: exam-create-version
// Server-Authoritative Multi-Version Exam Snapshot Generator & Locker.
// - Enforces `exams.individual.manage` or `exams.unified.manage` + authoritative tenant.
// - Delegates the whole mutation to ONE atomic Postgres transaction
//   (`private.create_locked_exam_version`): MCQ / TRUE_FALSE only, immutable
//   `exam_version_questions` rows with a single canonical `snapshot_hash` formula,
//   version lock and audit log. The same formula is re-verified by
//   `private.verify_exam_version_snapshot`.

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

    if (
      !ctx.effectivePermissions.has("exams.individual.manage") &&
      !ctx.effectivePermissions.has("exams.unified.manage")
    ) {
      return jsonResponse(
        { error: "FORBIDDEN: Requires exams.individual.manage or exams.unified.manage." },
        403,
      );
    }

    const body = await req.json();
    const tenant = resolveAuthoritativeTenant(ctx, body.institution_id);
    if (tenant.errorResponse || !tenant.institutionId) return tenant.errorResponse!;

    const examId = String(body.exam_id ?? "").trim();
    const versionCode = String(body.version_code ?? "A").trim().toUpperCase();
    const questionIds: string[] = Array.isArray(body.question_ids)
      ? body.question_ids.map((q: unknown) => String(q).trim()).filter((q: string) => q.length > 0)
      : [];

    if (!examId || !versionCode || questionIds.length === 0) {
      return jsonResponse(
        { error: "INVALID_INPUT: exam_id, version_code, and non-empty question_ids are required." },
        400,
      );
    }

    // Security guard: callers who hold ONLY `exams.individual.manage` (teachers) may lock
    // versions ONLY on individual exams they own (`created_by = ctx.userId`).
    if (!ctx.effectivePermissions.has("exams.unified.manage")) {
      const { data: examRow } = await adminClient
        .from("exams")
        .select("id, created_by, exam_mode")
        .eq("id", examId)
        .eq("institution_id", tenant.institutionId)
        .is("deleted_at", null)
        .maybeSingle();

      if (!examRow) {
        return jsonResponse({ error: "EXAM_NOT_FOUND" }, 404);
      }
      if (
        String(examRow.exam_mode ?? "").toLowerCase() === "unified" ||
        String(examRow.created_by ?? "") !== ctx.userId
      ) {
        return jsonResponse(
          { error: "FORBIDDEN: Only the owning teacher or an exam manager may lock versions for this exam." },
          403,
        );
      }

      // Horizontal IDOR protection: prevent teachers from referencing another teacher's private questions!
      if (!ctx.effectivePermissions.has("qbank.shared.approve")) {
        const [{ data: qRows }, { data: qbRows }] = await Promise.all([
          adminClient
            .from("questions")
            .select("id, author_teacher_id, approval_status, question_banks(visibility)")
            .eq("institution_id", tenant.institutionId)
            .in("id", questionIds)
            .is("deleted_at", null),
          adminClient
            .from("question_bank")
            .select("id, created_by")
            .eq("institution_id", tenant.institutionId)
            .in("id", questionIds)
            .is("deleted_at", null),
        ]);

        const authorizedIds = new Set<string>();
        for (const q of qRows ?? []) {
          const qbField = q.question_banks as unknown;
          const bankVis = Array.isArray(qbField)
            ? (qbField[0] as { visibility?: string } | undefined)?.visibility
            : (qbField as { visibility?: string } | null)?.visibility;
          if (
            String(q.author_teacher_id ?? "") === ctx.userId ||
            (q.approval_status === "approved" && bankVis === "shared")
          ) {
            authorizedIds.add(String(q.id));
          }
        }
        for (const qb of qbRows ?? []) {
          if (String(qb.created_by ?? "") === ctx.userId) {
            authorizedIds.add(String(qb.id));
          }
        }
        const unauthorized = questionIds.filter((qid) => !authorizedIds.has(qid));
        if (unauthorized.length > 0) {
          return jsonResponse(
            { error: "FORBIDDEN: One or more question_ids belong to another teacher's private question bank." },
            403,
          );
        }
      }
    }

    const { data, error } = await adminClient.rpc(
      "seas_svc_create_locked_exam_version",
      {
        p_institution_id: tenant.institutionId,
        p_exam_id: examId,
        p_version_code: versionCode,
        p_question_ids: questionIds,
        p_actor_id: ctx.userId,
      },
    );

    if (error) {
      const msg = error.message ?? "VERSION_CREATE_FAILED";
      const status = msg.includes("EXAM_NOT_FOUND") || msg.includes("QUESTION_NOT_FOUND") ? 404 : 400;
      return jsonResponse({ error: msg }, status);
    }

    return jsonResponse({ status: "locked", ...(data as Record<string, unknown>) }, 201);
  } catch (err) {
    return jsonResponse({ error: `INTERNAL_ERROR: ${String(err)}` }, 500);
  }
});
