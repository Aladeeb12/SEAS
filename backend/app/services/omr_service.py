"""
OpenCV Computer Vision OMR Grading Engine (Phase 2 — Fig 2.1, Sec 2.2.3, FR-11..FR-14).

9-Stage Pipeline:
  1. Image decode (camera frame / uploaded photo)
  2. Grayscale + Gaussian Blur
  3. 4-Corner Fiducial Marker Detection
  4. Four-Point Perspective Transform (Homography -> Canonical A4 1680x2376 @ 8 px/mm)
  5. QR Code Decoding (Reed-Solomon Level H) + HMAC Signature Verification
  6. Gaussian Adaptive Thresholding (lighting & hand-shadow immunity)
  7. ROI Bubble Fill-Ratio Analysis (calibrated threshold 45%-55%)
  8. Answer Key Matching + Double-Mark / Blank Anomaly Detection
  9. Annotated Visual Overlay Generation + Processing Time Telemetry (< 2s)
"""
import base64
import io
import json
import random
import time
from typing import Any, Dict, List, Optional, Tuple

import cv2
import numpy as np
import qrcode
from PIL import Image
from qrcode.constants import ERROR_CORRECT_H
from sqlalchemy.orm import Session, joinedload

from app.models import AnswerSheet, Exam, ExamVersion, VersionQuestion
from app.services.exam_generator import VERSION_LABELS_AR, verify_qr_payload
from app.services.pdf_service import get_bubble_sheet_geometry

PX_PER_MM = 6.0
CANONICAL_W = int(210.0 * PX_PER_MM)  # 1260 px
CANONICAL_H = int(297.0 * PX_PER_MM)  # 1782 px
_QR_DETECTOR = cv2.QRCodeDetector()

OPT_ARABIC = {"1": "1", "2": "2", "3": "3", "4": "4", "T": "ص", "F": "خ", "BLANK": "فارغ", "MULTI": "مزدوج"}


def _detect_corner_fiducials(gray: np.ndarray) -> Optional[np.ndarray]:
    """
    Detect the 4 solid black corner fiducial markers (8mm x 8mm squares at all 4 corners).
    Runs on a downscaled copy (max width 900px) for sub-50ms speed, then scales centroids back.
    Returns ordered 4x2 float32 array: [top_left, top_right, bottom_left, bottom_right].
    """
    orig_h, orig_w = gray.shape[:2]
    scale = 1.0
    if orig_w > 900:
        scale = 900.0 / float(orig_w)
        work = cv2.resize(gray, (900, int(round(orig_h * scale))), interpolation=cv2.INTER_AREA)
    else:
        work = gray

    h, w = work.shape[:2]
    img_area = float(h * w)

    blurred = cv2.GaussianBlur(work, (5, 5), 0)
    thresh = cv2.adaptiveThreshold(
        blurred,
        255,
        cv2.ADAPTIVE_THRESH_MEAN_C,
        cv2.THRESH_BINARY_INV,
        35,
        12,
    )

    # Clean tiny noise while keeping square shapes crisp
    kernel = cv2.getStructuringElement(cv2.MORPH_RECT, (3, 3))
    cleaned = cv2.morphologyEx(thresh, cv2.MORPH_OPEN, kernel)

    contours, _ = cv2.findContours(cleaned, cv2.RETR_LIST, cv2.CHAIN_APPROX_SIMPLE)

    # Partition valid solid-square candidates into 4 outer corner zones
    quadrants: Dict[str, List[Tuple[float, float, float, float]]] = {
        "tl": [],
        "tr": [],
        "bl": [],
        "br": [],
    }
    corners_ref = {
        "tl": (0.0, 0.0),
        "tr": (float(w), 0.0),
        "bl": (0.0, float(h)),
        "br": (float(w), float(h)),
    }

    min_area = img_area * 0.00025
    max_area = img_area * 0.025

    for cnt in contours:
        area = cv2.contourArea(cnt)
        if area < min_area or area > max_area:
            continue
        x, y, bw, bh = cv2.boundingRect(cnt)
        if bh == 0 or bw == 0:
            continue
        aspect = bw / float(bh)
        if not (0.62 <= aspect <= 1.60):
            continue
        extent = area / float(bw * bh)
        if extent < 0.72:
            continue

        # Check mean darkness inside the contour bounding box (must be genuinely dark, not a hollow QR box)
        roi = work[y : y + bh, x : x + bw]
        inner = roi[max(0, bh // 5) : max(1, bh - bh // 5), max(0, bw // 5) : max(1, bw - bw // 5)]
        if inner.size == 0:
            continue
        # Compare center darkness against local neighborhood around marker
        pad_y1, pad_y2 = max(0, y - bh), min(h, y + 2 * bh)
        pad_x1, pad_x2 = max(0, x - bw), min(w, x + 2 * bw)
        local_bg = float(np.percentile(work[pad_y1:pad_y2, pad_x1:pad_x2], 85))
        if float(np.mean(inner)) > local_bg * 0.65:
            continue

        cx = x + bw / 2.0
        cy = y + bh / 2.0

        # Must sit in outer 32% margins of the sheet
        is_left = cx < w * 0.32
        is_right = cx > w * 0.68
        is_top = cy < h * 0.30
        is_bottom = cy > h * 0.70

        key = None
        if is_top and is_left:
            key = "tl"
        elif is_top and is_right:
            key = "tr"
        elif is_bottom and is_left:
            key = "bl"
        elif is_bottom and is_right:
            key = "br"

        if key:
            rx, ry = corners_ref[key]
            dist = float(np.hypot(cx - rx, cy - ry))
            quadrants[key].append((dist, area, cx, cy))

    if any(len(quadrants[k]) == 0 for k in ("tl", "tr", "bl", "br")):
        return None

    # Choose the 4-tuple with best area consistency and closeness to the 4 outer corners
    best_pts = None
    best_score = float("inf")
    top_k = {k: sorted(v, key=lambda item: item[0])[:6] for k, v in quadrants.items()}

    for tl in top_k["tl"]:
        for tr in top_k["tr"]:
            for bl in top_k["bl"]:
                for br in top_k["br"]:
                    areas = [tl[1], tr[1], bl[1], br[1]]
                    mean_a = sum(areas) / 4.0
                    area_spread = (max(areas) - min(areas)) / max(mean_a, 1.0)
                    if area_spread > 0.75:
                        continue
                    norm_dist = (tl[0] + tr[0] + bl[0] + br[0]) / float(np.hypot(w, h))
                    score = norm_dist + area_spread * 1.5
                    if score < best_score:
                        best_score = score
                        best_pts = np.array(
                            [[tl[2] / scale, tl[3] / scale], [tr[2] / scale, tr[3] / scale], [bl[2] / scale, bl[3] / scale], [br[2] / scale, br[3] / scale]],
                            dtype=np.float32,
                        )

    return best_pts


def _warp_to_canonical_a4(image_bgr: np.ndarray, src_fiducials: np.ndarray) -> np.ndarray:
    """Apply Four-Point Perspective Transform (Homography) aligning the 4 fiducials to canonical A4 pixels."""
    geom = get_bubble_sheet_geometry(24)
    fids = geom["fiducials_centers_top_left_mm"]
    dst = np.array(
        [
            [fids["top_left"][0] * PX_PER_MM, fids["top_left"][1] * PX_PER_MM],
            [fids["top_right"][0] * PX_PER_MM, fids["top_right"][1] * PX_PER_MM],
            [fids["bottom_left"][0] * PX_PER_MM, fids["bottom_left"][1] * PX_PER_MM],
            [fids["bottom_right"][0] * PX_PER_MM, fids["bottom_right"][1] * PX_PER_MM],
        ],
        dtype=np.float32,
    )
    matrix = cv2.getPerspectiveTransform(src_fiducials, dst)
    return cv2.warpPerspective(
        image_bgr,
        matrix,
        (CANONICAL_W, CANONICAL_H),
        flags=cv2.INTER_LINEAR,
        borderMode=cv2.BORDER_CONSTANT,
        borderValue=(255, 255, 255),
    )


def _decode_qr_from_sheet(warped_bgr: np.ndarray, original_bgr: np.ndarray) -> Optional[str]:
    """Decode SEAS QR payload lazily from canonical QR ROI with fast adaptive fallback."""
    detector = _QR_DETECTOR

    # 1. Exact QR ROI on warped sheet (with generous quiet-zone margin)
    x1, y1 = int(18 * PX_PER_MM), int(18 * PX_PER_MM)
    x2, y2 = int(66 * PX_PER_MM), int(68 * PX_PER_MM)
    qr_crop = warped_bgr[y1:y2, x1:x2]

    def _try(img: np.ndarray) -> Optional[str]:
        try:
            data, _, _ = detector.detectAndDecode(img)
            if data and (data.strip().startswith("SEAS2|") or data.strip().startswith("SEAS1|")):
                return data.strip()
        except Exception:
            pass
        return None

    res = _try(qr_crop)
    if res:
        return res

    qr_gray = cv2.cvtColor(qr_crop, cv2.COLOR_BGR2GRAY)
    qr_bin = cv2.adaptiveThreshold(qr_gray, 255, cv2.ADAPTIVE_THRESH_MEAN_C, cv2.THRESH_BINARY, 35, 8)
    res = _try(qr_bin)
    if res:
        return res

    res = _try(cv2.resize(qr_crop, None, fx=1.5, fy=1.5, interpolation=cv2.INTER_LINEAR))
    if res:
        return res

    return _try(warped_bgr) or _try(original_bgr)


def process_omr_image(
    db: Session,
    image_bytes: bytes,
    fill_threshold: float = 0.45,
) -> Dict[str, Any]:
    """
    Execute the complete OpenCV OMR pipeline on a raw image buffer.
    Returns structured grading results, fill ratios, anomaly flags, timing, and annotated preview.
    """
    t0 = time.perf_counter()

    arr = np.frombuffer(image_bytes, dtype=np.uint8)
    original_bgr = cv2.imdecode(arr, cv2.IMREAD_COLOR)
    if original_bgr is None:
        raise ValueError("تعذر قراءة الصورة المرفوعة. يرجى رفع صورة صالحة (JPG / PNG).")

    # Step 2: Grayscale + Gaussian Blur
    gray = cv2.cvtColor(original_bgr, cv2.COLOR_BGR2GRAY)

    # Step 3 & 4: Detect 4 Corner Fiducials & Warp Perspective
    fiducials = _detect_corner_fiducials(gray)
    perspective_corrected = False
    if fiducials is not None:
        warped_bgr = _warp_to_canonical_a4(original_bgr, fiducials)
        perspective_corrected = True
    else:
        # Fallback: direct resize if user uploaded an already-flat cropped A4 scan
        warped_bgr = cv2.resize(original_bgr, (CANONICAL_W, CANONICAL_H), interpolation=cv2.INTER_CUBIC)

    # Step 5: Decode QR Code & Verify HMAC Signature
    qr_payload = _decode_qr_from_sheet(warped_bgr, original_bgr)
    if not qr_payload:
        raise ValueError(
            "تعذر قراءة رمز QR من الورقة. يرجى التأكد من وضوح علامات الزوايا الأربع ورمز QR أو تفعيل الفلاش."
        )
    if not verify_qr_payload(qr_payload):
        raise ValueError(f"فشل التحقق من التوقيع الرقمي لرمز QR (احتمال تلف أو تلاعب): {qr_payload}")

    sheet = db.query(AnswerSheet).filter(AnswerSheet.qr_payload == qr_payload).first()
    if not sheet:
        raise ValueError(f"رمز QR صحيح ولكنه غير مسجل في قاعدة البيانات المحلية: {qr_payload}")

    version: ExamVersion = sheet.exam_version
    exam: Exam = version.exam
    version_questions: List[VersionQuestion] = (
        db.query(VersionQuestion)
        .options(joinedload(VersionQuestion.question))
        .filter(VersionQuestion.exam_version_id == version.id)
        .order_by(VersionQuestion.question_order.asc())
        .all()
    )
    q_count = len(version_questions)
    geom = get_bubble_sheet_geometry(q_count)

    # Step 6: Adaptive Thresholding ONLY on Bubble Grid ROI (O(1) box-filter mean -> < 300ms total!)
    grid_y1 = int(84 * PX_PER_MM)
    grid_y2 = int(280 * PX_PER_MM)
    grid_gray = cv2.cvtColor(warped_bgr[grid_y1:grid_y2, :], cv2.COLOR_BGR2GRAY)
    grid_blur = cv2.GaussianBlur(grid_gray, (5, 5), 0)
    grid_bin = cv2.adaptiveThreshold(
        grid_blur,
        255,
        cv2.ADAPTIVE_THRESH_MEAN_C,
        cv2.THRESH_BINARY_INV,
        49,
        14,
    )
    binary_inv = np.zeros((CANONICAL_H, CANONICAL_W), dtype=np.uint8)
    binary_inv[grid_y1:grid_y2, :] = grid_bin

    # Step 7 & 8: ROI Bubble Fill-Ratio Analysis & Answer Key Matching
    rows_per_col = geom["rows_per_col"]
    grid_top_mm = geom["grid_top_from_top_mm"]
    row_pitch_mm = geom["row_pitch_mm"]
    radius_px = geom["bubble_radius_mm"] * PX_PER_MM
    inner_r = max(4, int(radius_px * 0.76))

    # Pre-build circular sampling mask
    mask_size = inner_r * 2 + 1
    circle_mask = np.zeros((mask_size, mask_size), dtype=np.uint8)
    cv2.circle(circle_mask, (inner_r, inner_r), inner_r, 255, -1)
    mask_pixel_total = float(cv2.countNonZero(circle_mask))

    annotated = warped_bgr.copy()
    # Draw subtle green frame showing successful fiducial lock
    if perspective_corrected:
        cv2.rectangle(
            annotated,
            (int(16 * PX_PER_MM), int(16 * PX_PER_MM)),
            (int(194 * PX_PER_MM), int(281 * PX_PER_MM)),
            (22, 163, 74),
            3,
        )

    detailed_results: List[Dict[str, Any]] = []
    total_score = 0.0
    correct_cnt = 0
    wrong_cnt = 0
    blank_cnt = 0
    double_mark_cnt = 0

    for idx, vq in enumerate(version_questions):
        col_idx = idx // rows_per_col
        row_i = idx % rows_per_col
        col_spec = geom["columns"][col_idx]

        cy_top_mm = grid_top_mm + 8.0 + (row_i + 0.5) * row_pitch_mm + 1.5
        cy_px = int(round(cy_top_mm * PX_PER_MM))

        q_type = vq.question.question_type if vq.question else "MCQ"
        if q_type == "TRUE_FALSE":
            option_keys = ["T", "F"]
        else:
            opts_map = json.loads(vq.shuffled_options_map)
            option_keys = list(opts_map.keys())[:4]

        ratios: Dict[str, float] = {}
        bubble_centers: Dict[str, Tuple[int, int]] = {}
        marked_keys: List[str] = []

        for b_idx, opt_k in enumerate(option_keys):
            bx_px = int(round(col_spec["bubble_xs_mm"][b_idx] * PX_PER_MM))
            bubble_centers[opt_k] = (bx_px, cy_px)

            y1, y2 = cy_px - inner_r, cy_px + inner_r + 1
            x1, x2 = bx_px - inner_r, bx_px + inner_r + 1
            patch = binary_inv[max(0, y1) : min(CANONICAL_H, y2), max(0, x1) : min(CANONICAL_W, x2)]
            if patch.shape == circle_mask.shape:
                filled = float(cv2.countNonZero(cv2.bitwise_and(patch, circle_mask)))
                ratio = round(filled / mask_pixel_total, 3)
            else:
                ratio = 0.0

            ratios[opt_k] = ratio
            if ratio >= fill_threshold:
                marked_keys.append(opt_k)

        # Classify question state (Fig 2.1)
        correct_opt = vq.mapped_correct_opt
        is_correct = False
        earned = 0.0

        if len(marked_keys) == 0:
            detected_opt = "BLANK"
            flag_status = "BLANK"
            blank_cnt += 1
        elif len(marked_keys) > 1:
            detected_opt = "MULTI"
            flag_status = "DOUBLE_MARK"
            double_mark_cnt += 1
        else:
            detected_opt = marked_keys[0]
            flag_status = "OK"
            if detected_opt == correct_opt:
                is_correct = True
                earned = float(vq.marks)
                correct_cnt += 1
                total_score += earned
            else:
                wrong_cnt += 1

        # Draw visual verification overlay (Green=Correct, Red=Wrong, Orange=Alert)
        draw_r = int(round(radius_px)) + 4
        if flag_status == "OK":
            det_center = bubble_centers[detected_opt]
            if is_correct:
                cv2.circle(annotated, det_center, draw_r, (22, 163, 74), 5)  # Emerald green
            else:
                cv2.circle(annotated, det_center, draw_r, (38, 38, 220), 5)  # Red (BGR)
                if correct_opt in bubble_centers:
                    cv2.circle(annotated, bubble_centers[correct_opt], draw_r - 2, (22, 163, 74), 3)
        elif flag_status == "DOUBLE_MARK":
            for mk in marked_keys:
                cv2.circle(annotated, bubble_centers[mk], draw_r + 2, (0, 140, 255), 6)  # Orange (BGR)
            if correct_opt in bubble_centers:
                cv2.circle(annotated, bubble_centers[correct_opt], draw_r - 3, (22, 163, 74), 2)
        elif flag_status == "BLANK":
            # Orange highlight bar across the unanswered row
            xs = [pt[0] for pt in bubble_centers.values()]
            cv2.rectangle(
                annotated,
                (min(xs) - draw_r, cy_px - draw_r),
                (max(xs) + draw_r, cy_px + draw_r),
                (0, 140, 255),
                4,
            )

        detailed_results.append(
            {
                "version_question_id": vq.id,
                "section_number": vq.section_number,
                "question_number": vq.question_order,
                "question_type": q_type,
                "stem_text": vq.question.stem_text if vq.question else "",
                "available_options": option_keys,
                "detected_option": detected_opt,
                "correct_option": correct_opt,
                "is_correct": is_correct,
                "flag_status": flag_status,
                "marks": float(vq.marks),
                "earned_marks": earned,
                "fill_ratios": ratios,
            }
        )

    # Encode compact annotated preview image (resize to width 640px for instant UI display)
    preview_h = int(640 * (CANONICAL_H / CANONICAL_W))
    preview_small = cv2.resize(annotated, (640, preview_h), interpolation=cv2.INTER_AREA)
    ok, jpg_buf = cv2.imencode(".jpg", preview_small, [int(cv2.IMWRITE_JPEG_QUALITY), 82])
    preview_b64 = base64.b64encode(jpg_buf.tobytes()).decode("ascii") if ok else ""

    elapsed_ms = round((time.perf_counter() - t0) * 1000.0, 1)
    total_score = round(total_score, 2)
    pct = round((total_score / exam.total_marks) * 100.0, 1) if exam.total_marks > 0 else 0.0

    return {
        "sheet_id": sheet.id,
        "exam_id": exam.id,
        "exam_title": exam.title,
        "subject_name": exam.subject.name if exam.subject else "",
        "student_id": sheet.student_id,
        "student_code": sheet.student.student_code,
        "student_name": sheet.student.full_name,
        "version_code": version.version_code,
        "version_label_ar": VERSION_LABELS_AR.get(version.version_code, version.version_code),
        "qr_payload": qr_payload,
        "perspective_corrected": perspective_corrected,
        "processing_ms": elapsed_ms,
        "total_score": total_score,
        "total_marks": exam.total_marks,
        "percentage": pct,
        "correct_cnt": correct_cnt,
        "wrong_cnt": wrong_cnt,
        "blank_cnt": blank_cnt,
        "double_mark_cnt": double_mark_cnt,
        "requires_review": (blank_cnt > 0) or (double_mark_cnt > 0),
        "answers": detailed_results,
        "annotated_preview_base64": f"data:image/jpeg;base64,{preview_b64}" if preview_b64 else None,
    }


def generate_synthetic_scanned_sheet(
    sheet: AnswerSheet,
    apply_tilt: bool = True,
    apply_shadow: bool = True,
    inject_anomalies: bool = True,
    seed: Optional[int] = None,
) -> Tuple[bytes, Dict[int, str]]:
    """
    Generate a realistic filled A4 SEAS Bubble Sheet image (with 4 fiducials, real Level-H QR,
    shaded pen marks, optional perspective tilt + uneven hand shadow, and optional double-mark/blank)
    for testing & verifying the real OpenCV OMR pipeline without needing a physical printer.
    Returns (jpeg_bytes, ground_truth_map {q_num: expected_detected_opt}).
    """
    rng = random.Random(seed if seed is not None else sheet.id)
    version: ExamVersion = sheet.exam_version
    vqs = sorted(version.version_questions, key=lambda x: x.question_order)
    geom = get_bubble_sheet_geometry(len(vqs))

    # White A4 canvas at canonical 8 px/mm
    canvas = np.full((CANONICAL_H, CANONICAL_W, 3), 252, dtype=np.uint8)

    # 1. Draw 4 Solid Black Corner Fiducials (exact 8mm x 8mm @ 12mm margin)
    m = int(geom["fiducial_margin_mm"] * PX_PER_MM)
    s = int(geom["fiducial_size_mm"] * PX_PER_MM)
    cv2.rectangle(canvas, (m, m), (m + s, m + s), (10, 10, 10), -1)
    cv2.rectangle(canvas, (CANONICAL_W - m - s, m), (CANONICAL_W - m, m + s), (10, 10, 10), -1)
    cv2.rectangle(canvas, (m, CANONICAL_H - m - s), (m + s, CANONICAL_H - m), (10, 10, 10), -1)
    cv2.rectangle(canvas, (CANONICAL_W - m - s, CANONICAL_H - m - s), (CANONICAL_W - m, CANONICAL_H - m), (10, 10, 10), -1)

    # 2. Draw Real Level-H QR Code at exact (24mm, 24mm, 36mm x 36mm)
    qr = qrcode.QRCode(version=None, error_correction=ERROR_CORRECT_H, box_size=10, border=2)
    qr.add_data(sheet.qr_payload)
    qr.make(fit=True)
    qr_pil = qr.make_image(fill_color="black", back_color="white").convert("RGB")
    qr_px = int(36 * PX_PER_MM)
    qr_pil = qr_pil.resize((qr_px, qr_px), Image.NEAREST)
    qr_np = cv2.cvtColor(np.array(qr_pil), cv2.COLOR_RGB2BGR)
    qx, qy = int(24 * PX_PER_MM), int(24 * PX_PER_MM)
    canvas[qy : qy + qr_px, qx : qx + qr_px] = qr_np

    # 3. Header block (visual realism)
    cv2.rectangle(canvas, (int(65 * PX_PER_MM), int(23 * PX_PER_MM)), (int(186 * PX_PER_MM), int(32 * PX_PER_MM)), (93, 54, 27), -1)
    cv2.rectangle(canvas, (int(65 * PX_PER_MM), int(34 * PX_PER_MM)), (int(186 * PX_PER_MM), int(64 * PX_PER_MM)), (242, 244, 248), -1)
    cv2.rectangle(canvas, (int(24 * PX_PER_MM), int(68 * PX_PER_MM)), (int(186 * PX_PER_MM), int(76 * PX_PER_MM)), (245, 235, 220), -1)

    # 4. Draw Bubble Grid & Realistic Student Pencil/Pen Marks
    rows_per_col = geom["rows_per_col"]
    grid_top_mm = geom["grid_top_from_top_mm"]
    row_pitch_mm = geom["row_pitch_mm"]
    radius_px = int(round(geom["bubble_radius_mm"] * PX_PER_MM))

    ground_truth: Dict[int, str] = {}
    double_idx = len(vqs) - 2 if (inject_anomalies and len(vqs) >= 4) else -1
    blank_idx = len(vqs) - 1 if (inject_anomalies and len(vqs) >= 4) else -1

    for idx, vq in enumerate(vqs):
        col_idx = idx // rows_per_col
        row_i = idx % rows_per_col
        col_spec = geom["columns"][col_idx]
        cy_top_mm = grid_top_mm + 8.0 + (row_i + 0.5) * row_pitch_mm + 1.5
        cy_px = int(round(cy_top_mm * PX_PER_MM))

        q_type = vq.question.question_type if vq.question else "MCQ"
        if q_type == "TRUE_FALSE":
            option_keys = ["T", "F"]
        else:
            opts_map = json.loads(vq.shuffled_options_map)
            option_keys = list(opts_map.keys())[:4]

        # Decide which bubbles the simulated student fills
        if idx == blank_idx:
            chosen_keys: List[str] = []
            ground_truth[vq.question_order] = "BLANK"
        elif idx == double_idx and len(option_keys) >= 2:
            alt = next(k for k in option_keys if k != vq.mapped_correct_opt)
            chosen_keys = [vq.mapped_correct_opt, alt]
            ground_truth[vq.question_order] = "MULTI"
        else:
            if rng.random() < 0.78:
                pick = vq.mapped_correct_opt
            else:
                wrongs = [k for k in option_keys if k != vq.mapped_correct_opt]
                pick = rng.choice(wrongs) if wrongs else vq.mapped_correct_opt
            chosen_keys = [pick]
            ground_truth[vq.question_order] = pick

        for b_idx, opt_k in enumerate(option_keys):
            bx_px = int(round(col_spec["bubble_xs_mm"][b_idx] * PX_PER_MM))
            cv2.circle(canvas, (bx_px, cy_px), radius_px, (30, 30, 30), 2)
            if opt_k in chosen_keys:
                # Realistic dark pen/pencil fill covering ~85% of circle
                cv2.circle(canvas, (bx_px, cy_px), int(radius_px * 0.85), (28, 30, 35), -1)

    # 5. Optional realistic camera perspective tilt + desk background
    out_img = canvas
    if apply_tilt:
        pad = 180
        desk = np.full((CANONICAL_H + 2 * pad, CANONICAL_W + 2 * pad, 3), (175, 185, 195), dtype=np.uint8)
        src_pts = np.array(
            [[0, 0], [CANONICAL_W, 0], [0, CANONICAL_H], [CANONICAL_W, CANONICAL_H]],
            dtype=np.float32,
        )
        dst_pts = np.array(
            [
                [pad + 65, pad + 45],
                [pad + CANONICAL_W - 30, pad + 110],
                [pad + 20, pad + CANONICAL_H - 60],
                [pad + CANONICAL_W - 85, pad + CANONICAL_H - 25],
            ],
            dtype=np.float32,
        )
        mat = cv2.getPerspectiveTransform(src_pts, dst_pts)
        warped_sheet = cv2.warpPerspective(
            canvas,
            mat,
            (CANONICAL_W + 2 * pad, CANONICAL_H + 2 * pad),
            borderMode=cv2.BORDER_CONSTANT,
            borderValue=(175, 185, 195),
        )
        out_img = warped_sheet

    # 6. Optional realistic uneven lighting & hand shadow gradient (tests Adaptive Thresholding!)
    if apply_shadow:
        oh, ow = out_img.shape[:2]
        yy, xx = np.mgrid[0:oh, 0:ow].astype(np.float32)
        # Diagonal lighting drop + soft hand shadow ellipse across right-middle area
        grad = 1.0 - 0.28 * (xx / ow) - 0.15 * (yy / oh)
        shadow_dist = ((xx - ow * 0.65) / (ow * 0.28)) ** 2 + ((yy - oh * 0.55) / (oh * 0.22)) ** 2
        hand_shadow = 1.0 - 0.32 * np.exp(-shadow_dist)
        illum = np.clip(grad * hand_shadow, 0.42, 1.0)[:, :, None]
        out_img = np.clip(out_img.astype(np.float32) * illum, 0, 255).astype(np.uint8)

    # Downscale slightly to realistic phone photo size (~1200px wide)
    scale = 1200.0 / out_img.shape[1]
    out_img = cv2.resize(out_img, (1200, int(out_img.shape[0] * scale)), interpolation=cv2.INTER_AREA)

    ok, buf = cv2.imencode(".jpg", out_img, [int(cv2.IMWRITE_JPEG_QUALITY), 90])
    if not ok:
        raise RuntimeError("فشل توليد صورة الاختبار.")
    return buf.tobytes(), ground_truth
