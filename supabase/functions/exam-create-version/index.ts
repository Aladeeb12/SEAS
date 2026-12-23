// SEAS OMR — Stage 3 Edge Function: exam-create-version
// Server-Authoritative Multi-Version Exam Snapshot Generator & Locker.
// - Enforces `exams.individual.manage` or `exams.unified.manage`.
// - Strictly permits ONLY `MCQ` & `TRUE_FALSE` OMR question types.
// - Freezes immutable `exam_version_questions` snapshots so later question bank edits
//   NEVER alter published or graded exam versions.

import {
  appendAuditLog,
  authenticateRequest,
  CORS_HEADERS,
  getAdminClient,
  jsonResponse,
  resolveAuthoritativeTenant,
  sha256Hex,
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
    const instId = tenant.institutionId;

    const examId = String(body.exam_id ?? "").trim();
    const versionCode = String(body.version_code ?? "A").trim().toUpperCase();
    const questionIds = Array.isArray(body.question_ids)
      ? body.question_ids.map((q: unknown) => String(q).trim()).filter((q: string) => q.length > 0)
      : [];

    if (!examId || !versionCode || questionIds.length === 0) {
      return jsonResponse(
        { error: "INVALID_INPUT: exam_id, version_code, and non-empty question_ids are required." },
        400,
      );
    }

    const { data: exam } = await adminClient
      .from("exams")
      .select("id, subject_id")
      .eq("id", examId)
      .eq("institution_id", instId)
      .is("deleted_at", null)
      .maybeSingle();

    if (!exam) {
      return jsonResponse({ error: "EXAM_NOT_FOUND" }, 404);
    }

    const { data: qRows } = await adminClient
      .from("questions")
      .select("id, question_type, question_text, option_label_style, correct_answer, max_marks, author_teacher_id")
      .eq("institution_id", instId)
      .in("id", questionIds)
      .is("deleted_at", null);

    const qById = new Map<string, Record<string, unknown>>();
    for (const q of qRows ?? []) {
      qById.set(String(q.id), q as Record<string, unknown>);
    }

    let totalMarks = 0;
    for (const qid of questionIds) {
      const q = qById.get(qid);
      if (!q) {
        return jsonResponse({ error: `QUESTION_NOT_FOUND: ${qid}` }, 404);
      }
      const qType = String(q.question_type ?? "");
      if (qType !== "MCQ" && qType !== "TRUE_FALSE") {
        return jsonResponse(
          { error: `UNSUPPORTED_OMR_QUESTION_TYPE: Only MCQ and TRUE_FALSE are allowed (got ${qType}).` },
          400,
        );
      }
      totalMarks += Number(q.max_marks ?? 1);
    }

    if (!(totalMarks > 0)) {
      return jsonResponse({ error: "INVALID_EXAM_TOTAL_MARKS" }, 400);
    }

    const { data: versionRow, error: vErr } = await adminClient
      .from("exam_versions")
      .insert({
        institution_id: instId,
        exam_id: examId,
        version_code: versionCode,
        is_locked: false,
        version_total_marks: totalMarks,
      })
      .select("id")
      .single();

    if (vErr || !versionRow) {
      return jsonResponse({ error: `VERSION_CREATE_FAILED: ${vErr?.message ?? "unknown"}` }, 400);
    }

    let order = 0;
    for (const qid of questionIds) {
      const q = qById.get(qid)!;
      const marks = Number(q.max_marks ?? 1);
      order += 1;

      const { data: opts } = await adminClient
        .from("question_options")
        .select("option_key, option_text, display_order")
        .eq("institution_id", instId)
        .eq("question_id", qid)
        .order("display_order", { ascending: true });

      const snapshotHash = await sha256Hex(
        `${qid}|${String(q.question_text ?? "")}|${String(q.correct_answer ?? "")}|${JSON.stringify(opts ?? [])}`,
      );

      const { error: evqErr } = await adminClient.from("exam_version_questions").insert({
        institution_id: instId,
        exam_id: examId,
        exam_version_id: versionRow.id,
        question_order: order,
        section_type: q.question_type,
        source_question_id: qid,
        contributor_teacher_id: q.author_teacher_id ?? null,
        question_text_snapshot: q.question_text,
        option_label_style_snapshot: q.option_label_style ?? "ABCD",
        options_snapshot_json: opts ?? [],
        mapped_correct_option: q.correct_answer ?? null,
        marks,
        snapshot_hash: snapshotHash,
      });

      if (evqErr) {
        return jsonResponse({ error: `SNAPSHOT_INSERT_FAILED: ${evqErr.message}` }, 500);
      }
    }

    // Permanently lock version header
    const { error: lockErr } = await adminClient
      .from("exam_versions")
      .update({
        version_total_marks: totalMarks,
        is_locked: true,
        locked_at: new Date().toISOString(),
      })
      .eq("id", versionRow.id)
      .eq("institution_id", instId);

    if (lockErr) {
      return jsonResponse({ error: `VERSION_LOCK_FAILED: ${lockErr.message}` }, 500);
    }

    await appendAuditLog(adminClient, {
      institutionId: instId,
      actorUserId: ctx.userId,
      actorRole: ctx.primaryRole ?? "exam_manager",
      action: "EXAM_VERSION_SNAPSHOT_LOCKED",
      entityType: "exam_versions",
      entityId: versionRow.id,
      metadata: { exam_id: examId, version_code: versionCode, question_count: order, total_marks: totalMarks },
    });

    return jsonResponse(
      {
        status: "locked",
        exam_version_id: versionRow.id,
        version_code: versionCode,
        question_count: order,
        total_marks: totalMarks,
      },
      201,
    );
  } catch (err) {
    return jsonResponse({ error: `INTERNAL_ERROR: ${String(err)}` }, 500);
  }
});
