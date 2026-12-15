"""Grade sheet reporting, item difficulty analysis, and Excel export (FR-16, FR-17)."""
import io
from collections import defaultdict
from typing import Any, Dict, List

from openpyxl import Workbook
from openpyxl.styles import Alignment, Font, PatternFill
from sqlalchemy.orm import Session

from app.models import AnswerSheet, Exam, ExamVersion, Question, Student, StudentAnswer, VersionQuestion
from app.services.exam_generator import VERSION_LABELS_AR


def build_exam_report_data(db: Session, exam: Exam) -> Dict[str, Any]:
    versions = db.query(ExamVersion).filter(ExamVersion.exam_id == exam.id).order_by(ExamVersion.version_code).all()
    version_map = {v.id: v for v in versions}
    version_ids = list(version_map.keys())

    sheets = (
        db.query(AnswerSheet)
        .join(Student, Student.id == AnswerSheet.student_id)
        .filter(AnswerSheet.exam_version_id.in_(version_ids))
        .order_by(Student.full_name)
        .all()
        if version_ids
        else []
    )

    grade_rows: List[Dict[str, Any]] = []
    graded_scores: List[float] = []

    for sh in sheets:
        v = version_map[sh.exam_version_id]
        is_graded = sh.scanned_at is not None or len(sh.answers) > 0
        score = float(sh.total_score or 0)
        pct = round((score / exam.total_marks) * 100, 1) if exam.total_marks > 0 and is_graded else 0.0
        if is_graded:
            graded_scores.append(pct)
        grade_rows.append(
            {
                "sheet_id": sh.id,
                "student_id": sh.student_id,
                "student_code": sh.student.student_code,
                "student_name": sh.student.full_name,
                "version_code": v.version_code,
                "version_label_ar": VERSION_LABELS_AR.get(v.version_code, v.version_code),
                "qr_payload": sh.qr_payload,
                "total_score": score,
                "total_marks": exam.total_marks,
                "percentage": pct,
                "correct_cnt": sh.correct_cnt,
                "wrong_cnt": sh.wrong_cnt,
                "blank_cnt": sh.blank_cnt,
                "double_mark_cnt": sh.double_mark_cnt,
                "requires_review": sh.requires_review,
                "sync_status": sh.sync_status,
                "is_graded": is_graded,
                "scanned_at": sh.scanned_at.isoformat() if sh.scanned_at else None,
            }
        )

    # Score distribution buckets
    buckets = [
        {"label": "ممتاز (90-100%)", "min": 90, "max": 101, "count": 0},
        {"label": "جيد جداً (80-89%)", "min": 80, "max": 90, "count": 0},
        {"label": "جيد (70-79%)", "min": 70, "max": 80, "count": 0},
        {"label": "مقبول (50-69%)", "min": 50, "max": 70, "count": 0},
        {"label": "ضعيف (< 50%)", "min": 0, "max": 50, "count": 0},
    ]
    for pct in graded_scores:
        for b in buckets:
            if b["min"] <= pct < b["max"]:
                b["count"] += 1
                break

    # Item difficulty analysis grouped by canonical Question.id across all shuffled versions (FR-17)
    vq_list = (
        db.query(VersionQuestion)
        .filter(VersionQuestion.exam_version_id.in_(version_ids))
        .all()
        if version_ids
        else []
    )
    vq_to_q = {vq.id: vq.question_id for vq in vq_list}
    canonical_q_ids = list(dict.fromkeys(vq.question_id for vq in vq_list))
    questions_by_id = {
        q.id: q for q in db.query(Question).filter(Question.id.in_(canonical_q_ids)).all()
    } if canonical_q_ids else {}

    stats_by_q: Dict[str, Dict[str, int]] = defaultdict(
        lambda: {"attempts": 0, "correct": 0, "wrong": 0, "blank": 0, "double_mark": 0}
    )

    sheet_ids = [s.id for s in sheets]
    if sheet_ids:
        all_answers = db.query(StudentAnswer).filter(StudentAnswer.answer_sheet_id.in_(sheet_ids)).all()
        for ans in all_answers:
            q_id = vq_to_q.get(ans.version_question_id)
            if not q_id:
                continue
            st = stats_by_q[q_id]
            st["attempts"] += 1
            if ans.is_correct:
                st["correct"] += 1
            elif ans.flag_status == "BLANK":
                st["blank"] += 1
            elif ans.flag_status == "DOUBLE_MARK":
                st["double_mark"] += 1
            else:
                st["wrong"] += 1

    difficulty_items: List[Dict[str, Any]] = []
    for idx, q_id in enumerate(canonical_q_ids, start=1):
        q = questions_by_id.get(q_id)
        if not q:
            continue
        st = stats_by_q[q_id]
        attempts = st["attempts"]
        correct_rate = round((st["correct"] / attempts) * 100, 1) if attempts > 0 else 0.0
        if attempts == 0:
            level = "لم يُصحّح بعد"
        elif correct_rate >= 80:
            level = "سهل"
        elif correct_rate >= 45:
            level = "متوسط"
        else:
            level = "صعب"

        difficulty_items.append(
            {
                "index": idx,
                "question_id": q.id,
                "question_type": q.question_type,
                "stem_text": q.stem_text,
                "attempts": attempts,
                "correct_count": st["correct"],
                "wrong_count": st["wrong"],
                "blank_count": st["blank"],
                "double_mark_count": st["double_mark"],
                "correct_rate": correct_rate,
                "difficulty_label": level,
            }
        )

    avg_pct = round(sum(graded_scores) / len(graded_scores), 1) if graded_scores else 0.0
    max_score = max((r["total_score"] for r in grade_rows if r["is_graded"]), default=0.0)
    min_score = min((r["total_score"] for r in grade_rows if r["is_graded"]), default=0.0)

    return {
        "exam_id": exam.id,
        "exam_title": exam.title,
        "subject_name": exam.subject.name if exam.subject else "",
        "academic_unit_name": exam.academic_unit.name if exam.academic_unit else "",
        "exam_date": exam.exam_date.isoformat(),
        "total_marks": exam.total_marks,
        "total_students": len(grade_rows),
        "graded_students": len(graded_scores),
        "average_percentage": avg_pct,
        "highest_score": max_score,
        "lowest_score": min_score,
        "score_distribution": [{"label": b["label"], "count": b["count"]} for b in buckets],
        "grades": grade_rows,
        "difficulty_analysis": difficulty_items,
    }


def export_exam_grades_excel(report: Dict[str, Any]) -> bytes:
    wb = Workbook()

    # Sheet 1: Grade Sheet
    ws1 = wb.active
    ws1.title = "كشف الدرجات"
    ws1.sheet_view.rightToLeft = True

    header_fill = PatternFill(start_color="1B365D", end_color="1B365D", fill_type="solid")
    header_font = Font(color="FFFFFF", bold=True, size=11)
    title_font = Font(color="1B365D", bold=True, size=14)

    ws1.merge_cells("A1:I1")
    ws1["A1"] = f"كشف درجات: {report['exam_title']} — {report['subject_name']} ({report['academic_unit_name']})"
    ws1["A1"].font = title_font
    ws1["A1"].alignment = Alignment(horizontal="center")

    headers = [
        "م",
        "الرقم المدرسي",
        "اسم الطالب",
        "النموذج",
        "الدرجة",
        "النسبة %",
        "صحيحة",
        "خاطئة",
        "الحالة",
    ]
    ws1.append([])
    ws1.append(headers)
    for col_idx in range(1, len(headers) + 1):
        cell = ws1.cell(row=3, column=col_idx)
        cell.fill = header_fill
        cell.font = header_font
        cell.alignment = Alignment(horizontal="center")

    for i, g in enumerate(report["grades"], start=1):
        status_ar = "يحتاج مراجعة" if g["requires_review"] else ("مُصحّح" if g["is_graded"] else "بانتظار المسح")
        ws1.append(
            [
                i,
                g["student_code"],
                g["student_name"],
                g["version_label_ar"],
                g["total_score"] if g["is_graded"] else "-",
                f"{g['percentage']}%" if g["is_graded"] else "-",
                g["correct_cnt"] if g["is_graded"] else "-",
                g["wrong_cnt"] if g["is_graded"] else "-",
                status_ar,
            ]
        )

    for col, width in zip("ABCDEFGHI", [6, 16, 32, 10, 12, 12, 10, 10, 16]):
        ws1.column_dimensions[col].width = width

    # Sheet 2: Item Difficulty Analysis
    ws2 = wb.create_sheet("تحليل صعوبة الأسئلة")
    ws2.sheet_view.rightToLeft = True
    q_headers = ["#", "النوع", "نص السؤال", "عدد المحاولات", "الإجابات الصحيحة", "نسبة النجاح %", "مستوى الصعوبة"]
    ws2.append(q_headers)
    for col_idx in range(1, len(q_headers) + 1):
        cell = ws2.cell(row=1, column=col_idx)
        cell.fill = header_fill
        cell.font = header_font
        cell.alignment = Alignment(horizontal="center")

    for item in report["difficulty_analysis"]:
        ws2.append(
            [
                item["index"],
                item["question_type"],
                item["stem_text"],
                item["attempts"],
                item["correct_count"],
                f"{item['correct_rate']}%",
                item["difficulty_label"],
            ]
        )

    for col, width in zip("ABCDEFG", [6, 14, 52, 14, 16, 14, 16]):
        ws2.column_dimensions[col].width = width

    buf = io.BytesIO()
    wb.save(buf)
    return buf.getvalue()
