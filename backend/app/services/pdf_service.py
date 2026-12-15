"""High-precision PDF & QR Sheet Engine for SEAS v2.0 (2-Section Exams: TF + MCQ 1,2,3,4)."""
import io
import json
from pathlib import Path
from typing import Any, Dict, List, Tuple

import arabic_reshaper
import qrcode
from bidi.algorithm import get_display
from qrcode.constants import ERROR_CORRECT_H
from reportlab.lib import colors
from reportlab.lib.pagesizes import A4
from reportlab.lib.units import mm
from reportlab.lib.utils import ImageReader
from reportlab.pdfbase import pdfmetrics
from reportlab.pdfbase.ttfonts import TTFont
from reportlab.pdfgen import canvas

from app.models import AnswerSheet, Exam, ExamVersion, Institution, VersionQuestion
from app.services.exam_generator import VERSION_LABELS_AR

NAVY = colors.HexColor("#1B365D")
TEAL = colors.HexColor("#0D9488")
LIGHT_BG = colors.HexColor("#F1F5F9")
BORDER_GRAY = colors.HexColor("#CBD5E1")
TEXT_DARK = colors.HexColor("#0F172A")
TEXT_MUTED = colors.HexColor("#475569")

FONT_REGULAR = "SEASArabic"
FONT_BOLD = "SEASArabicBold"
_FONTS_REGISTERED = False

OPT_DISPLAY_LABEL = {
    "1": "1",
    "2": "2",
    "3": "3",
    "4": "4",
    "A": "1",
    "B": "2",
    "C": "3",
    "D": "4",
    "T": "ص",
    "F": "خ",
}


def _register_fonts() -> None:
    global _FONTS_REGISTERED
    if _FONTS_REGISTERED:
        return

    candidates = [
        (Path("C:/Windows/Fonts/tahoma.ttf"), Path("C:/Windows/Fonts/tahomabd.ttf")),
        (Path("C:/Windows/Fonts/arial.ttf"), Path("C:/Windows/Fonts/arialbd.ttf")),
        (Path("/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf"), Path("/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf")),
    ]
    for reg_path, bold_path in candidates:
        if reg_path.exists():
            pdfmetrics.registerFont(TTFont(FONT_REGULAR, str(reg_path)))
            pdfmetrics.registerFont(TTFont(FONT_BOLD, str(bold_path if bold_path.exists() else reg_path)))
            _FONTS_REGISTERED = True
            return

    raise RuntimeError("لم يتم العثور على خط عربي متوافق على النظام (Tahoma / Arial).")


def ar(text: str) -> str:
    if not text:
        return ""
    reshaped = arabic_reshaper.reshape(str(text))
    return get_display(reshaped)


def _wrap_text(c: canvas.Canvas, text: str, font_name: str, font_size: float, max_width: float) -> List[str]:
    words = str(text or "").split()
    if not words:
        return [""]
    lines: List[str] = []
    current = words[0]
    for w in words[1:]:
        trial = f"{current} {w}"
        if c.stringWidth(ar(trial), font_name, font_size) <= max_width:
            current = trial
        else:
            lines.append(current)
            current = w
    lines.append(current)
    return lines


def _make_qr_image(payload: str) -> ImageReader:
    qr = qrcode.QRCode(version=None, error_correction=ERROR_CORRECT_H, box_size=10, border=2)
    qr.add_data(payload)
    qr.make(fit=True)
    img = qr.make_image(fill_color="black", back_color="white").convert("RGB")
    buf = io.BytesIO()
    img.save(buf, format="PNG")
    buf.seek(0)
    return ImageReader(buf)


def get_bubble_sheet_geometry(question_count: int) -> Dict[str, Any]:
    """Deterministic A4 millimeter geometry shared between PDF Generator and OMR Engine."""
    page_w_mm, page_h_mm = 210.0, 297.0
    fid_size_mm = 8.0
    fid_margin_mm = 12.0

    fiducials_top_left_mm = {
        "top_left": [fid_margin_mm + fid_size_mm / 2, fid_margin_mm + fid_size_mm / 2],
        "top_right": [page_w_mm - fid_margin_mm - fid_size_mm / 2, fid_margin_mm + fid_size_mm / 2],
        "bottom_left": [fid_margin_mm + fid_size_mm / 2, page_h_mm - fid_margin_mm - fid_size_mm / 2],
        "bottom_right": [page_w_mm - fid_margin_mm - fid_size_mm / 2, page_h_mm - fid_margin_mm - fid_size_mm / 2],
    }

    rows_per_col = max(12, (question_count + 1) // 2)
    rows_per_col = min(rows_per_col, 25)
    grid_top_from_top_mm = 86.0
    grid_bottom_from_top_mm = 272.0
    avail_h = grid_bottom_from_top_mm - grid_top_from_top_mm - 10.0
    row_pitch_mm = min(11.0, avail_h / rows_per_col)
    bubble_radius_mm = 2.6 if row_pitch_mm >= 8.0 else 2.2

    # Two columns RTL: Question # on right, then choices 1, 2, 3, 4 (or ص, خ for Section 1 TF)
    col_specs = [
        {"col_index": 0, "right_x_mm": 186.0, "left_x_mm": 110.0, "q_num_x_mm": 178.0, "bubble_xs_mm": [162.0, 147.0, 132.0, 117.0]},
        {"col_index": 1, "right_x_mm": 100.0, "left_x_mm": 24.0, "q_num_x_mm": 92.0, "bubble_xs_mm": [76.0, 61.0, 46.0, 31.0]},
    ]

    return {
        "spec_version": "SEAS_A4_OMR_V2.0",
        "page_mm": [page_w_mm, page_h_mm],
        "fiducial_size_mm": fid_size_mm,
        "fiducial_margin_mm": fid_margin_mm,
        "fiducials_centers_top_left_mm": fiducials_top_left_mm,
        "qr_box_top_left_mm": {"x": 24.0, "y": 24.0, "w": 36.0, "h": 36.0},
        "rows_per_col": rows_per_col,
        "grid_top_from_top_mm": grid_top_from_top_mm,
        "row_pitch_mm": round(row_pitch_mm, 3),
        "bubble_radius_mm": bubble_radius_mm,
        "columns": col_specs,
    }


def _draw_single_bubble_sheet(
    c: canvas.Canvas,
    institution: Institution,
    exam: Exam,
    version: ExamVersion,
    sheet: AnswerSheet,
    version_questions: List[VersionQuestion],
) -> None:
    w, h = A4
    q_count = len(version_questions)
    geom = get_bubble_sheet_geometry(q_count)
    fid_s = geom["fiducial_size_mm"] * mm
    fid_m = geom["fiducial_margin_mm"] * mm

    c.setStrokeColor(BORDER_GRAY)
    c.setLineWidth(0.5)
    c.rect(20 * mm, 20 * mm, w - 40 * mm, h - 40 * mm)

    # 4 Corner Fiducial Markers
    c.setFillColor(colors.black)
    c.rect(fid_m, h - fid_m - fid_s, fid_s, fid_s, fill=1, stroke=0)
    c.rect(w - fid_m - fid_s, h - fid_m - fid_s, fid_s, fid_s, fill=1, stroke=0)
    c.rect(fid_m, fid_m, fid_s, fid_s, fill=1, stroke=0)
    c.rect(w - fid_m - fid_s, fid_m, fid_s, fid_s, fill=1, stroke=0)

    # QR Code Zone
    qr_x = 24 * mm
    qr_y = h - 60 * mm
    qr_size = 36 * mm
    c.setStrokeColor(NAVY)
    c.setLineWidth(1.0)
    c.rect(qr_x - 1 * mm, qr_y - 4 * mm, qr_size + 2 * mm, qr_size + 5 * mm, fill=0, stroke=1)
    qr_img = _make_qr_image(sheet.qr_payload)
    c.drawImage(qr_img, qr_x, qr_y, width=qr_size, height=qr_size)
    c.setFillColor(TEXT_MUTED)
    c.setFont(FONT_REGULAR, 5.2)
    c.drawCentredString(qr_x + qr_size / 2, qr_y - 2.8 * mm, f"ID: {sheet.student.student_code} | Ver: {version.version_code} | QR-H")

    # Header & Student Info Zone
    hdr_left = 65 * mm
    hdr_right = 186 * mm
    hdr_w = hdr_right - hdr_left

    c.setFillColor(NAVY)
    c.roundRect(hdr_left, h - 32 * mm, hdr_w, 9 * mm, 2 * mm, fill=1, stroke=0)
    c.setFillColor(colors.white)
    c.setFont(FONT_BOLD, 10.5)
    c.drawCentredString(hdr_left + hdr_w / 2, h - 29 * mm, ar("نظام SEAS — ورقة الإجابة الموحدة (صح/خطأ + اختيار 1-4)"))

    c.setFillColor(LIGHT_BG)
    c.setStrokeColor(BORDER_GRAY)
    c.setLineWidth(0.7)
    c.roundRect(hdr_left, h - 64 * mm, hdr_w, 30 * mm, 2 * mm, fill=1, stroke=1)

    v_label = VERSION_LABELS_AR.get(version.version_code, version.version_code)
    unit_name = exam.academic_unit.name if exam.academic_unit else ""
    subj_name = exam.subject.name if exam.subject else ""

    meta_lines = [
        f"المؤسسة: {institution.name}",
        f"الاختبار: {exam.title} — {subj_name}",
        f"اسم الطالب: {sheet.student.full_name}  ({sheet.student.student_code})",
        f"الصف/المجموعة: {unit_name}   |   النموذج: ({v_label})   |   التاريخ: {exam.exam_date.isoformat()}",
    ]
    c.setFillColor(TEXT_DARK)
    y_cursor = h - 39.5 * mm
    for idx, line in enumerate(meta_lines):
        c.setFont(FONT_BOLD if idx in (0, 2) else FONT_REGULAR, 9.2)
        c.drawRightString(hdr_right - 3 * mm, y_cursor, ar(line))
        y_cursor -= 6.8 * mm

    # Instructions Strip
    inst_y = h - 76 * mm
    c.setFillColor(colors.HexColor("#E0F2FE"))
    c.setStrokeColor(TEAL)
    c.setLineWidth(0.8)
    c.roundRect(24 * mm, inst_y, 162 * mm, 8 * mm, 1.5 * mm, fill=1, stroke=1)
    c.setFillColor(NAVY)
    c.setFont(FONT_BOLD, 8.4)
    c.drawCentredString(
        105 * mm,
        inst_y + 2.6 * mm,
        ar("الفقرة 1: صح (ص) / خطأ (خ)  |  الفقرة 2: اختيار من متعدد (1، 2، 3، 4)  |  ظلّل دائرة واحدة فقط بقلم غامق"),
    )

    # Structured Bubble Grid (2 RTL Columns, Header: س | 1 | 2 | 3 | 4)
    rows_per_col = geom["rows_per_col"]
    grid_top_y = h - geom["grid_top_from_top_mm"] * mm
    row_pitch = geom["row_pitch_mm"] * mm
    radius = geom["bubble_radius_mm"] * mm

    for col_spec in geom["columns"]:
        col_idx = col_spec["col_index"]
        start_q = col_idx * rows_per_col
        col_qs = version_questions[start_q : start_q + rows_per_col]
        if not col_qs:
            continue

        left_x = col_spec["left_x_mm"] * mm
        right_x = col_spec["right_x_mm"] * mm
        col_w = right_x - left_x
        header_h = 8 * mm
        body_h = len(col_qs) * row_pitch + 3 * mm

        c.setFillColor(NAVY)
        c.rect(left_x, grid_top_y - header_h, col_w, header_h, fill=1, stroke=0)
        c.setFillColor(colors.white)
        c.setFont(FONT_BOLD, 9.5)
        c.drawCentredString(col_spec["q_num_x_mm"] * mm, grid_top_y - 5.8 * mm, ar("س"))
        for bx_mm, lbl in zip(col_spec["bubble_xs_mm"], ["1", "2", "3", "4"]):
            c.drawCentredString(bx_mm * mm, grid_top_y - 5.8 * mm, lbl)

        c.setStrokeColor(NAVY)
        c.setLineWidth(0.7)
        c.rect(left_x, grid_top_y - header_h - body_h, col_w, body_h, fill=0, stroke=1)

        for row_i, vq in enumerate(col_qs):
            cy = grid_top_y - header_h - (row_i + 0.5) * row_pitch - 1.5 * mm

            if row_i % 2 == 1:
                c.setFillColor(colors.HexColor("#F8FAFC"))
                c.rect(left_x + 0.4 * mm, cy - row_pitch / 2, col_w - 0.8 * mm, row_pitch, fill=1, stroke=0)

            c.setFillColor(TEXT_DARK)
            c.setFont(FONT_BOLD, 9)
            c.drawCentredString(col_spec["q_num_x_mm"] * mm, cy - 1.3 * mm, f"{vq.question_order:02d}")

            q_type = vq.question.question_type if vq.question else "MCQ"
            if q_type == "TRUE_FALSE":
                bubble_labels = [("T", "ص"), ("F", "خ")]
            else:
                opts = json.loads(vq.shuffled_options_map)
                keys = list(opts.keys())[:4]
                bubble_labels = [(k, OPT_DISPLAY_LABEL.get(k, k)) for k in keys]

            for b_idx, (_, b_lbl) in enumerate(bubble_labels):
                bx = col_spec["bubble_xs_mm"][b_idx] * mm
                c.setFillColor(colors.white)
                c.setStrokeColor(colors.black)
                c.setLineWidth(1.0)
                c.circle(bx, cy, radius, fill=1, stroke=1)
                c.setFillColor(colors.HexColor("#94A3B8"))
                c.setFont(FONT_REGULAR, 6.8)
                c.drawCentredString(bx, cy - 1.1 * mm, ar(b_lbl))

    c.setFillColor(TEXT_MUTED)
    c.setFont(FONT_REGULAR, 7.5)
    c.drawCentredString(w / 2, 15 * mm, "SEAS Standardized A4 Sheet v2.0 — Section 1 (TF) + Section 2 (MCQ 1-4)")


def generate_bubble_sheets_pdf(
    institution: Institution,
    exam: Exam,
    sheets_with_versions: List[Tuple[ExamVersion, AnswerSheet, List[VersionQuestion]]],
) -> bytes:
    _register_fonts()
    buf = io.BytesIO()
    c = canvas.Canvas(buf, pagesize=A4)
    c.setTitle(f"SEAS Bubble Sheets - {exam.title}")
    for idx, (version, sheet, vqs) in enumerate(sheets_with_versions):
        if idx > 0:
            c.showPage()
        _draw_single_bubble_sheet(c, institution, exam, version, sheet, vqs)
    c.save()
    return buf.getvalue()


def generate_question_paper_pdf(
    institution: Institution,
    exam: Exam,
    version: ExamVersion,
    version_questions: List[VersionQuestion],
    include_answer_key: bool = False,
) -> bytes:
    """Generate 2-Section Arabic RTL Question Paper PDF (Section 1: TF | Section 2: MCQ 1,2,3,4)."""
    _register_fonts()
    buf = io.BytesIO()
    c = canvas.Canvas(buf, pagesize=A4)
    w, h = A4
    v_label = VERSION_LABELS_AR.get(version.version_code, version.version_code)
    c.setTitle(f"{exam.title} - Version {version.version_code}")

    def draw_page_header(page_num: int) -> float:
        c.setFillColor(NAVY)
        c.roundRect(18 * mm, h - 38 * mm, w - 36 * mm, 22 * mm, 3 * mm, fill=1, stroke=0)
        c.setFillColor(colors.white)
        c.setFont(FONT_BOLD, 13)
        c.drawRightString(w - 23 * mm, h - 24 * mm, ar(institution.name))
        c.setFont(FONT_REGULAR, 10.5)
        subj_name = exam.subject.name if exam.subject else ""
        unit_name = exam.academic_unit.name if exam.academic_unit else ""
        c.drawRightString(w - 23 * mm, h - 32 * mm, ar(f"{exam.title}  —  المادة: {subj_name}  ({unit_name})"))

        badge_color = TEAL if not include_answer_key else colors.HexColor("#B45309")
        c.setFillColor(badge_color)
        c.roundRect(22 * mm, h - 34 * mm, 36 * mm, 14 * mm, 2 * mm, fill=1, stroke=0)
        c.setFillColor(colors.white)
        c.setFont(FONT_BOLD, 11)
        badge_txt = f"مفتاح نموذج ({v_label})" if include_answer_key else f"نموذج ({v_label})"
        c.drawCentredString(40 * mm, h - 28.5 * mm, ar(badge_txt))

        c.setFillColor(LIGHT_BG)
        c.rect(18 * mm, h - 47 * mm, w - 36 * mm, 7.5 * mm, fill=1, stroke=0)
        c.setFillColor(TEXT_DARK)
        c.setFont(FONT_REGULAR, 9)
        mode_ar = "توزيع تلقائي" if exam.grading_mode == "AUTO" else "توزيع يدوي"
        c.drawRightString(
            w - 22 * mm,
            h - 44.5 * mm,
            ar(f"التاريخ: {exam.exam_date.isoformat()}  |  الدرجة الكلية: {exam.total_marks:g} ({mode_ar})  |  الأسئلة: {len(version_questions)}"),
        )
        c.drawString(22 * mm, h - 44.5 * mm, ar(f"صفحة {page_num}"))
        return h - 56 * mm

    page_num = 1
    y = draw_page_header(page_num)
    max_text_w = w - 44 * mm
    last_section = 0

    for vq in version_questions:
        q = vq.question
        sec_no = vq.section_number or (1 if q.question_type == "TRUE_FALSE" else 2)

        # Draw Section Banner when entering Section 1 or Section 2
        if sec_no != last_section:
            if y < 38 * mm:
                c.showPage()
                page_num += 1
                y = draw_page_header(page_num)
            sec_title = (
                f"الفقرة الأولى: أسئلة الصواب والخطأ (صح / خطأ) — {exam.section1_total_marks:g} درجة"
                if sec_no == 1
                else f"الفقرة الثانية: أسئلة الاختيار من متعدد (1، 2، 3، 4) — {exam.section2_total_marks:g} درجة"
            )
            c.setFillColor(colors.HexColor("#E0F2FE") if sec_no == 1 else colors.HexColor("#EEF2FF"))
            c.setStrokeColor(TEAL if sec_no == 1 else NAVY)
            c.setLineWidth(0.8)
            c.roundRect(18 * mm, y - 5 * mm, w - 36 * mm, 9 * mm, 2 * mm, fill=1, stroke=1)
            c.setFillColor(NAVY)
            c.setFont(FONT_BOLD, 10.5)
            c.drawRightString(w - 22 * mm, y - 2 * mm, ar(sec_title))
            y -= 13 * mm
            last_section = sec_no

        opts: Dict[str, str] = json.loads(vq.shuffled_options_map)
        stem_full = f"{vq.question_order}. {q.stem_text}  ({vq.marks:g} درجة)"
        stem_lines = _wrap_text(c, stem_full, FONT_BOLD, 10.5, max_text_w)

        est_height = (len(stem_lines) * 6 + len(opts) * 6 + 10) * mm
        if y - est_height < 22 * mm:
            c.showPage()
            page_num += 1
            y = draw_page_header(page_num)

        c.setFillColor(TEXT_DARK)
        c.setFont(FONT_BOLD, 10.5)
        for line in stem_lines:
            c.drawRightString(w - 20 * mm, y, ar(line))
            y -= 5.8 * mm

        c.setFont(FONT_REGULAR, 9.8)
        for opt_k, opt_val in opts.items():
            lbl = OPT_DISPLAY_LABEL.get(opt_k, opt_k)
            is_corr = include_answer_key and opt_k == vq.mapped_correct_opt
            prefix = "[صحيح] " if is_corr else ""
            c.setFillColor(colors.HexColor("#047857") if is_corr else TEXT_DARK)
            opt_lines = _wrap_text(c, f"{prefix}({lbl})  {opt_val}", FONT_REGULAR, 9.8, max_text_w - 8 * mm)
            for ol in opt_lines:
                c.drawRightString(w - 28 * mm, y, ar(ol))
                y -= 5.2 * mm

        y -= 2 * mm
        c.setStrokeColor(BORDER_GRAY)
        c.setLineWidth(0.4)
        c.line(20 * mm, y, w - 20 * mm, y)
        y -= 6 * mm

    c.save()
    return buf.getvalue()


def generate_grade_report_pdf(institution: Institution, report: Dict[str, Any]) -> bytes:
    _register_fonts()
    buf = io.BytesIO()
    c = canvas.Canvas(buf, pagesize=A4)
    w, h = A4
    c.setTitle(f"Grade Report - {report['exam_title']}")

    def draw_header(page_num: int) -> float:
        c.setFillColor(NAVY)
        c.rect(16 * mm, h - 32 * mm, w - 32 * mm, 18 * mm, fill=1, stroke=0)
        c.setFillColor(colors.white)
        c.setFont(FONT_BOLD, 13)
        c.drawRightString(w - 20 * mm, h - 21 * mm, ar(f"كشف الدرجات النهائي — {institution.name}"))
        c.setFont(FONT_REGULAR, 9.5)
        c.drawRightString(
            w - 20 * mm,
            h - 28.5 * mm,
            ar(f"{report['exam_title']} | {report['subject_name']} | {report['academic_unit_name']} | متوسط الأداء: {report['average_percentage']}%"),
        )
        c.drawString(20 * mm, h - 28.5 * mm, ar(f"صفحة {page_num}"))

        ty = h - 42 * mm
        c.setFillColor(TEAL)
        c.rect(16 * mm, ty, w - 32 * mm, 8 * mm, fill=1, stroke=0)
        c.setFillColor(colors.white)
        c.setFont(FONT_BOLD, 9)
        cols = [
            (186, "م"),
            (168, "الرقم"),
            (126, "اسم الطالب"),
            (84, "النموذج"),
            (66, "الدرجة"),
            (48, "النسبة"),
            (28, "الحالة"),
        ]
        for x_mm, lbl in cols:
            c.drawCentredString(x_mm * mm, ty + 2.5 * mm, ar(lbl))
        return ty - 7 * mm

    page_num = 1
    y = draw_header(page_num)

    for i, row in enumerate(report["grades"], start=1):
        if y < 22 * mm:
            c.showPage()
            page_num += 1
            y = draw_header(page_num)

        if i % 2 == 0:
            c.setFillColor(LIGHT_BG)
            c.rect(16 * mm, y - 1.5 * mm, w - 32 * mm, 7 * mm, fill=1, stroke=0)

        c.setFillColor(TEXT_DARK)
        c.setFont(FONT_REGULAR, 8.8)
        status_ar = "مراجعة" if row["requires_review"] else ("مُصحّح" if row["is_graded"] else "بانتظار المسح")
        c.drawCentredString(186 * mm, y + 0.5 * mm, str(i))
        c.drawCentredString(168 * mm, y + 0.5 * mm, str(row["student_code"]))
        c.drawRightString(154 * mm, y + 0.5 * mm, ar(row["student_name"][:34]))
        c.drawCentredString(84 * mm, y + 0.5 * mm, ar(row["version_label_ar"]))
        c.drawCentredString(66 * mm, y + 0.5 * mm, f"{row['total_score']:g}/{row['total_marks']:g}" if row["is_graded"] else "-")
        c.drawCentredString(48 * mm, y + 0.5 * mm, f"{row['percentage']}%" if row["is_graded"] else "-")
        c.drawCentredString(28 * mm, y + 0.5 * mm, ar(status_ar))
        y -= 7 * mm

    c.save()
    return buf.getvalue()
