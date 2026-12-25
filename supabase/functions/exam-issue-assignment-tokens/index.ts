// SEAS OMR — issue per-student assignments and opaque single-use QR tokens.
import {
  authenticateRequest,
  CORS_HEADERS,
  getAdminClient,
  jsonResponse,
  resolveAuthoritativeTenant,
  sha256Hex,
} from "../_shared/supabase_auth.ts";

function newOpaqueToken(): string {
  const bytes = crypto.getRandomValues(new Uint8Array(32));
  return Array.from(bytes, (byte) => byte.toString(16).padStart(2, "0")).join("");
}

function nonUsableHint(token: string): string {
  return `S4-${token.slice(0, 2)}..${token.slice(-2)}`;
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
      return jsonResponse({ error: "FORBIDDEN: exam assignment permission required." }, 403);
    }
    const body = await req.json();
    const tenant = resolveAuthoritativeTenant(ctx, body.institution_id);
    if (tenant.errorResponse || !tenant.institutionId) return tenant.errorResponse!;

    const examId = String(body.exam_id ?? "").trim();
    const versionId = String(body.exam_version_id ?? "").trim();
    const attemptNumber = Number(body.attempt_number ?? 1);
    const normalizedStudentIds: string[] = Array.isArray(body.student_ids)
      ? body.student_ids
          .map((id: unknown): string => String(id).trim())
          .filter((id: string): boolean => id.length > 0)
      : [];
    const students: string[] = [...new Set<string>(normalizedStudentIds)];
    const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
    if (!uuid.test(examId) || !uuid.test(versionId) ||
        !Number.isInteger(attemptNumber) || attemptNumber < 1 || attemptNumber > 10 ||
        students.length < 1 || students.length > 500 || students.some((id) => !uuid.test(id))) {
      return jsonResponse({ error: "INVALID_INPUT: exam/version UUID, attempt 1..10, and 1..500 student UUIDs required." }, 400);
    }

    const expiresAt = new Date(Date.now() + 14 * 24 * 60 * 60 * 1000).toISOString();
    const tokenItems = [];
    const rawTokenByStudent = new Map<string, string>();
    for (const studentId of students) {
      const rawToken = newOpaqueToken();
      rawTokenByStudent.set(studentId, rawToken);
      tokenItems.push({
        student_id: studentId,
        token_hash: await sha256Hex(rawToken),
        token_hint: nonUsableHint(rawToken),
      });
    }

    const { data, error } = await admin.rpc("omr_issue_assignment_tokens_server", {
      p_institution_id: tenant.institutionId,
      p_exam_id: examId,
      p_exam_version_id: versionId,
      p_actor_id: ctx.userId,
      p_attempt_number: attemptNumber,
      p_expires_at: expiresAt,
      p_items: tokenItems,
    });
    if (error) return jsonResponse({ error: `ASSIGNMENT_TOKEN_ISSUE_FAILED: ${error.message}` }, 400);

    const issued = Array.isArray(data?.assignments) ? data.assignments : [];
    const assignments = issued.map((item: Record<string, unknown>) => {
      const studentId = String(item.student_id ?? "");
      return { ...item, raw_token: rawTokenByStudent.get(studentId) ?? null };
    });
    return jsonResponse({ status: "issued", expires_at: expiresAt, assignments }, 200);
  } catch (err) {
    return jsonResponse({ error: `INTERNAL_ERROR: ${String(err)}` }, 500);
  }
});
