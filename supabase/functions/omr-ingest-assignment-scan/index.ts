// SEAS OMR — ingest a scan against a server-issued single-use assignment QR.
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
    const admin = getAdminClient();
    const { ctx, errorResponse } = await authenticateRequest(req, admin);
    if (errorResponse || !ctx) return errorResponse!;
    if (!ctx.effectivePermissions.has("omr.scan") && !ctx.effectivePermissions.has("omr.review")) {
      return jsonResponse({ error: "FORBIDDEN: omr.scan permission required." }, 403);
    }
    const body = await req.json();
    const tenant = resolveAuthoritativeTenant(ctx, body.institution_id);
    if (tenant.errorResponse || !tenant.institutionId) return tenant.errorResponse!;

    const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
    const sheetId = String(body.sheet_id ?? "").trim();
    const assignmentId = String(body.assignment_id ?? "").trim();
    const tokenHash = String(body.token_hash ?? "").trim().toLowerCase();
    const devicePlatform = String(body.device_platform ?? "").trim().toLowerCase();
    const deviceId = String(body.device_id ?? "").trim();
    const sourceType = String(body.source_type ?? "").trim();
    const confidence = Number(body.confidence_score ?? 1);
    const answers = Array.isArray(body.answers) ? body.answers : null;
    if (!uuid.test(sheetId) || !uuid.test(assignmentId) || !/^[a-f0-9]{64}$/.test(tokenHash)) {
      return jsonResponse({ error: "INVALID_INPUT: valid sheet_id, assignment_id and SHA-256 token_hash are required." }, 400);
    }
    if (!["windows", "android"].includes(devicePlatform) ||
        !["windows_scanner_batch", "android_camera_capture"].includes(sourceType) ||
        !deviceId || deviceId.length > 160 ||
        !Number.isFinite(confidence) || confidence < 0 || confidence > 1 ||
        !answers || answers.length < 1 || answers.length > 50) {
      return jsonResponse({ error: "INVALID_SCAN_METADATA_OR_ANSWER_SET" }, 400);
    }
    const hasManualOverride = answers.some((answer: Record<string, unknown>) =>
      String(answer.flag ?? "").toUpperCase() === "MANUAL_OVERRIDE"
    );
    if (hasManualOverride && !ctx.effectivePermissions.has("omr.review")) {
      return jsonResponse({ error: "FORBIDDEN: manual answer overrides require omr.review." }, 403);
    }

    const { data, error } = await admin.rpc("omr_ingest_assignment_scan_server", {
      p_institution_id: tenant.institutionId,
      p_sheet_id: sheetId,
      p_assignment_id: assignmentId,
      p_token_hash: tokenHash,
      p_actor_id: ctx.userId,
      p_actor_role: ctx.primaryRole ?? "omr_operator",
      p_source_type: sourceType,
      p_device_id: deviceId,
      p_device_platform: devicePlatform,
      p_confidence_score: confidence,
      p_answers: answers,
      p_annotated_image_path: body.annotated_image_path ? String(body.annotated_image_path) : null,
    });
    if (error) return jsonResponse({ error: `OMR_SCAN_INGEST_FAILED: ${error.message}` }, 400);
    const status = String(data?.status ?? "");
    // A quarantined/duplicate token is a resolved server-side conflict, not a transport failure.
    // Return 200 with a typed status so the offline client can persist it without retry-storms.
    return jsonResponse(data ?? { status: "accepted", answer_sheet_id: sheetId }, 200);
  } catch (err) {
    return jsonResponse({ error: `INTERNAL_ERROR: ${String(err)}` }, 500);
  }
});
