// SEAS OMR — lock an immutable server version from the exam's approved answer key.
import {
  authenticateRequest,
  CORS_HEADERS,
  getAdminClient,
  jsonResponse,
  resolveAuthoritativeTenant,
  sha256Hex,
} from "../_shared/supabase_auth.ts";

type AnswerQuestion = {
  question_type?: string;
  section_type?: string;
  correct_answer?: string;
  mapped_correct_option?: string;
  max_marks?: number;
  marks?: number;
  question_text?: string;
  question_text_snapshot?: string;
  option_label_style?: string;
  option_label_style_snapshot?: string;
  options?: unknown[];
  options_snapshot_json?: unknown[];
};

function canonicalQuestions(rows: AnswerQuestion[]) {
  if (!Array.isArray(rows) || rows.length < 1 || rows.length > 50) {
    throw new Error("INVALID_QUESTIONS: expected 1..50 questions.");
  }
  return rows.map((row, index) => {
    const section = String(row.section_type ?? row.question_type ?? (row as Record<string, unknown>).type ?? "").trim().toUpperCase();
    const correct = String(row.mapped_correct_option ?? row.correct_answer ?? (row as Record<string, unknown>).correct ?? "").trim().toUpperCase();
    const marks = Number(row.marks ?? row.max_marks ?? 0);
    const style = String(row.option_label_style_snapshot ?? row.option_label_style ?? "1234").trim().toUpperCase();
    if (section !== "MCQ" && section !== "TRUE_FALSE") {
      throw new Error(`UNSUPPORTED_OMR_QUESTION_TYPE: question ${index + 1}`);
    }
    if (!Number.isFinite(marks) || marks <= 0 || marks > 1000) {
      throw new Error(`INVALID_QUESTION_MARKS: question ${index + 1}`);
    }
    if (section === "TRUE_FALSE" && !["T", "F"].includes(correct)) {
      throw new Error(`INVALID_TRUE_FALSE_ANSWER: question ${index + 1}`);
    }
    if (section === "MCQ") {
      if (!["ABCD", "1234"].includes(style)) throw new Error(`INVALID_OPTION_LABEL_STYLE: question ${index + 1}`);
      const allowed = style === "ABCD" ? ["A", "B", "C", "D"] : ["1", "2", "3", "4"];
      if (!allowed.includes(correct)) throw new Error(`INVALID_MCQ_ANSWER: question ${index + 1}`);
    }
    const optionKeys = section === "TRUE_FALSE" ? ["T", "F"] : (style === "ABCD" ? ["A", "B", "C", "D"] : ["1", "2", "3", "4"]);
    const rawOptions = row.options_snapshot_json ?? row.options;
    const options = Array.isArray(rawOptions) && rawOptions.length > 0
      ? rawOptions
      : optionKeys.map((key, i) => ({ option_key: key, option_text: key, display_order: i + 1 }));
    return {
      question_order: index + 1,
      section_type: section,
      question_text_snapshot: String(row.question_text_snapshot ?? row.question_text ?? `سؤال ${index + 1}`),
      option_label_style_snapshot: section === "TRUE_FALSE" ? "ABCD" : style,
      options_snapshot_json: options,
      mapped_correct_option: correct,
      marks: Number(marks.toFixed(2)),
    };
  });
}

function multisetSignature(rows: ReturnType<typeof canonicalQuestions>) {
  return rows.map((q) => `${q.section_type}|${q.mapped_correct_option}|${q.marks.toFixed(2)}`).sort();
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS_HEADERS });
  if (req.method !== "POST") return jsonResponse({ error: "METHOD_NOT_ALLOWED" }, 405);
  try {
    const admin = getAdminClient();
    const { ctx, errorResponse } = await authenticateRequest(req, admin);
    if (errorResponse || !ctx) return errorResponse!;
    if (!ctx.effectivePermissions.has("exams.individual.manage") &&
        !ctx.effectivePermissions.has("exams.unified.manage")) {
      return jsonResponse({ error: "FORBIDDEN: exam management permission required." }, 403);
    }
    const body = await req.json();
    const tenant = resolveAuthoritativeTenant(ctx, body.institution_id);
    if (tenant.errorResponse || !tenant.institutionId) return tenant.errorResponse!;
    const examId = String(body.exam_id ?? "").trim();
    const versionCode = String(body.version_code ?? "A").trim().toUpperCase();
    if (!examId || !["A", "B", "C", "D"].includes(versionCode)) {
      return jsonResponse({ error: "INVALID_INPUT: exam_id and version_code A..D are required." }, 400);
    }
    const { data: exam, error: examError } = await admin
      .from("exams")
      .select("id,answer_key")
      .eq("institution_id", tenant.institutionId)
      .eq("id", examId)
      .is("deleted_at", null)
      .maybeSingle();
    if (examError || !exam) return jsonResponse({ error: examError?.message ?? "EXAM_NOT_FOUND" }, 404);

    const versions = (exam.answer_key as Record<string, unknown> | null)?.versions as Record<string, unknown> | undefined;
    const baseRows = Array.isArray(versions?.A) ? versions!.A as AnswerQuestion[] : [];
    if (baseRows.length === 0) return jsonResponse({ error: "EXAM_HAS_NO_SERVER_ANSWER_KEY" }, 409);

    // Version A is always locked from the server-stored answer key. Client input
    // can only request an additional shuffled variant and never replace A.
    const requestedRows = versionCode === "A"
      ? baseRows
      : (Array.isArray(body.questions) ? body.questions as AnswerQuestion[] : baseRows);
    const canonical = canonicalQuestions(requestedRows);
    if (versionCode !== "A") {
      const base = canonicalQuestions(baseRows);
      const left = multisetSignature(canonical);
      const right = multisetSignature(base);
      if (left.length !== right.length || left.some((value, index) => value !== right[index])) {
        return jsonResponse({ error: "VERSION_QUESTIONS_MUST_BE_A_PERMUTATION_OF_BASE_ANSWER_KEY" }, 409);
      }
    }

    const snapshotHash = await sha256Hex(JSON.stringify(canonical));
    const { data, error } = await admin.rpc("omr_lock_exam_version_server", {
      p_institution_id: tenant.institutionId,
      p_exam_id: examId,
      p_actor_id: ctx.userId,
      p_version_code: versionCode,
      p_questions: canonical,
      p_snapshot_hash: snapshotHash,
    });
    if (error) return jsonResponse({ error: `EXAM_VERSION_LOCK_FAILED: ${error.message}` }, 400);
    return jsonResponse({ ...(data ?? {}), questions: canonical }, 200);
  } catch (err) {
    return jsonResponse({ error: `INTERNAL_ERROR: ${String(err)}` }, 500);
  }
});
