"""Excel (.xlsx/.csv) & Word (.docx) import & templates for Students, Teachers (with Relations), and 2-Section Questions (Req 2, 5)."""
import csv
import io
import json
import re
from typing import Dict, List, Optional, Tuple

import docx
from openpyxl import Workbook, load_workbook
from openpyxl.styles import Alignment, Font, PatternFill
from sqlalchemy.orm import Session

from app.auth import default_permissions_for_role, hash_password
from app.models import AcademicUnit, Question, Student, Subject, TeacherAssignment, User

CHOICE_NORMALIZE = {
    "1": "1",
    "A": "1",
    "أ": "1",
    "ا": "1",
    "2": "2",
    "B": "2",
    "ب": "2",
    "3": "3",
    "C": "3",
    "ج": "3",
    "4": "4",
    "D": "4",
    "د": "4",
    "T": "T",
    "TRUE": "T",
    "ص": "T",
    "صح": "T",
    "F": "F",
    "FALSE": "F",
    "خ": "F",
    "خطأ": "F",
    "خطا": "F",
}

QTYPE_MAP = {
    "MCQ": "MCQ",
    "اختيار من متعدد": "MCQ",
    "اختيار": "MCQ",
    "الفقرة الثانية": "MCQ",
    "TRUE_FALSE": "TRUE_FALSE",
    "TF": "TRUE_FALSE",
    "صح وخطأ": "TRUE_FALSE",
    "صح أو خطأ": "TRUE_FALSE",
    "صح وخطا": "TRUE_FALSE",
    "صواب وخطأ": "TRUE_FALSE",
    "الفقرة الأولى": "TRUE_FALSE",
}


def _norm_choice(raw: str) -> str:
    txt = str(raw or "").strip()
    return CHOICE_NORMALIZE.get(txt.upper(), CHOICE_NORMALIZE.get(txt, txt.upper()))


def _norm_qtype(raw: str) -> str:
    txt = str(raw or "").strip()
    return QTYPE_MAP.get(txt.upper(), QTYPE_MAP.get(txt, "MCQ"))


def _style_header(ws, count: int) -> None:
    fill = PatternFill(start_color="1B365D", end_color="1B365D", fill_type="solid")
    font = Font(color="FFFFFF", bold=True, size=11)
    for col_idx in range(1, count + 1):
        cell = ws.cell(row=1, column=col_idx)
        cell.fill = fill
        cell.font = font
        cell.alignment = Alignment(horizontal="center", vertical="center")


# ============================================================
# 1. STUDENTS EXCEL TEMPLATE & IMPORTER (Req 2)
# ============================================================
def generate_students_template() -> bytes:
    wb = Workbook()
    ws = wb.active
    ws.title = "قالب استيراد الطلاب"
    ws.sheet_view.rightToLeft = True

    headers = [
        "الرقم المدرسي",
        "الاسم الكامل",
        "الشعبة أو المجموعة (اختياري)",
        "جوال ولي الأمر (اختياري)",
        "كلمة مرور بوابة الطالب (اختياري)",
    ]
    ws.append(headers)
    _style_header(ws, len(headers))

    ws.append(["2026101", "محمد أحمد سعيد العلي", "شعبة (أ)", "0550001122", "1234"])
    ws.append(["2026102", "آمنة خالد عبد الله", "شعبة (ب)", "0550003344", ""])

    for col, w in zip("ABCDE", [18, 32, 26, 22, 28]):
        ws.column_dimensions[col].width = w

    buf = io.BytesIO()
    wb.save(buf)
    return buf.getvalue()


def import_students_file(
    db: Session,
    institution_id: str,
    default_academic_unit_id: Optional[str],
    filename: str,
    content: bytes,
) -> Tuple[int, int, List[str]]:
    errors: List[str] = []
    lower = filename.lower()
    if lower.endswith(".csv"):
        text = content.decode("utf-8-sig", errors="replace")
        all_rows = list(csv.reader(io.StringIO(text)))
    elif lower.endswith(".xlsx"):
        wb = load_workbook(io.BytesIO(content), read_only=True, data_only=True)
        ws = wb.active
        all_rows = [[str(c).strip() if c is not None else "" for c in row] for row in ws.iter_rows(values_only=True)]
    else:
        return 0, 0, ["صيغة الملف غير مدعومة. يرجى رفع ملف Excel (.xlsx) أو CSV (.csv)."]

    if not all_rows:
        return 0, 0, ["الملف فارغ."]

    units = db.query(AcademicUnit).filter(AcademicUnit.institution_id == institution_id).all()
    unit_by_name = {u.name.strip().lower(): u.id for u in units}

    # Skip header if detected
    header_joined = " ".join(all_rows[0]).lower()
    start_row = 1 if any(k in header_joined for k in ("الرقم", "الاسم", "code", "name")) else 0

    existing_codes = {code for (code,) in db.query(Student.student_code).all()}
    existing_usernames = {u for (u,) in db.query(User.username).all()}
    imported = 0
    skipped = 0

    for line_no, r in enumerate(all_rows[start_row:], start=start_row + 1):
        padded = [str(x or "").strip() for x in r] + [""] * 5
        if not any(padded[:2]):
            continue
        code, name, unit_name, phone, portal_pwd = padded[0], padded[1], padded[2], padded[3], padded[4]

        if not code or not name:
            skipped += 1
            errors.append(f"الصف {line_no}: رقم الطالب أو الاسم الكامل فارغ.")
            continue
        if code in existing_codes:
            skipped += 1
            errors.append(f"الصف {line_no}: الرقم ({code}) مسجّل مسبقاً.")
            continue

        resolved_unit = unit_by_name.get(unit_name.lower()) if unit_name else default_academic_unit_id
        if not resolved_unit:
            resolved_unit = default_academic_unit_id
        if not resolved_unit:
            skipped += 1
            errors.append(f"الصف {line_no}: لم يتم العثور على الشعبة/المجموعة ({unit_name}).")
            continue

        student = Student(
            academic_unit_id=resolved_unit,
            student_code=code,
            full_name=name,
            guardian_phone=phone or None,
        )
        db.add(student)
        db.flush()
        existing_codes.add(code)

        # Optional Student/Parent read-only portal account
        if portal_pwd and code not in existing_usernames:
            db.add(
                User(
                    institution_id=institution_id,
                    full_name=f"الطالب / ولي الأمر: {name}",
                    username=code,
                    password_hash=hash_password(portal_pwd),
                    role="STUDENT_PARENT",
                    permissions_json=json.dumps(default_permissions_for_role("STUDENT_PARENT")),
                    linked_student_id=student.id,
                    is_active=True,
                )
            )
            existing_usernames.add(code)

        imported += 1

    db.commit()
    return imported, skipped, errors


# ============================================================
# 2. TEACHERS EXCEL TEMPLATE & RELATIONAL IMPORTER (Req 2)
# ============================================================
def generate_teachers_template() -> bytes:
    wb = Workbook()
    ws = wb.active
    ws.title = "قالب استيراد المدرسين"
    ws.sheet_view.rightToLeft = True

    headers = [
        "الاسم الكامل",
        "اسم المستخدم",
        "كلمة المرور",
        "المواد الدراسية (مفصولة بفاصلة)",
        "الشعب أو المجموعات (مفصولة بفاصلة)",
    ]
    ws.append(headers)
    _style_header(ws, len(headers))

    ws.append(["أ. محمد صالح العتيبي", "m_otaibi", "pass1234", "العلوم العامة, الرياضيات", "شعبة (أ), شعبة (ب)"])
    ws.append(["أ. ريم عبد الله السالم", "reem_eng", "pass1234", "اللغة الإنجليزية", "شعبة (أ)"])

    for col, w in zip("ABCDE", [28, 18, 16, 34, 34]):
        ws.column_dimensions[col].width = w

    buf = io.BytesIO()
    wb.save(buf)
    return buf.getvalue()


def import_teachers_file(
    db: Session,
    institution_id: str,
    filename: str,
    content: bytes,
) -> Tuple[int, int, List[str]]:
    errors: List[str] = []
    lower = filename.lower()
    if lower.endswith(".csv"):
        text = content.decode("utf-8-sig", errors="replace")
        all_rows = list(csv.reader(io.StringIO(text)))
    elif lower.endswith(".xlsx"):
        wb = load_workbook(io.BytesIO(content), read_only=True, data_only=True)
        ws = wb.active
        all_rows = [[str(c).strip() if c is not None else "" for c in row] for row in ws.iter_rows(values_only=True)]
    else:
        return 0, 0, ["صيغة الملف غير مدعومة. يرجى رفع ملف Excel (.xlsx) أو CSV (.csv)."]

    if not all_rows:
        return 0, 0, ["الملف فارغ."]

    header_joined = " ".join(all_rows[0]).lower()
    start_row = 1 if any(k in header_joined for k in ("الاسم", "المستخدم", "username", "name")) else 0

    existing_usernames = {u.lower() for (u,) in db.query(User.username).all()}
    subjects = db.query(Subject).all()
    subj_by_name = {s.name.strip().lower(): s.id for s in subjects}
    units = db.query(AcademicUnit).filter(AcademicUnit.institution_id == institution_id).all()
    unit_by_name = {u.name.strip().lower(): u.id for u in units}

    imported = 0
    skipped = 0

    for line_no, r in enumerate(all_rows[start_row:], start=start_row + 1):
        padded = [str(x or "").strip() for x in r] + [""] * 5
        if not any(padded[:3]):
            continue
        full_name, uname, pwd, subj_raw, units_raw = padded[0], padded[1], padded[2], padded[3], padded[4]

        if not full_name or not uname or not pwd:
            skipped += 1
            errors.append(f"الصف {line_no}: الاسم أو اسم المستخدم أو كلمة المرور فارغة.")
            continue
        if uname.lower() in existing_usernames:
            skipped += 1
            errors.append(f"الصف {line_no}: اسم المستخدم ({uname}) مستخدم مسبقاً.")
            continue

        teacher = User(
            institution_id=institution_id,
            full_name=full_name,
            username=uname,
            password_hash=hash_password(pwd),
            role="TEACHER",
            permissions_json=json.dumps(default_permissions_for_role("TEACHER")),
            is_active=True,
        )
        db.add(teacher)
        db.flush()
        existing_usernames.add(uname.lower())

        # Parse comma / Arabic-comma separated Subjects & Units for relational linking
        subj_names = [x.strip() for x in re.split(r"[,،;]+", subj_raw) if x.strip()]
        unit_names = [x.strip() for x in re.split(r"[,،;]+", units_raw) if x.strip()]

        matched_subj_ids = []
        for sn in subj_names:
            sid = subj_by_name.get(sn.lower())
            if sid:
                matched_subj_ids.append(sid)
            else:
                errors.append(f"الصف {line_no}: لم يتم العثور على المادة ({sn}) في الهيكل الأكاديمي.")

        matched_unit_ids = []
        for un in unit_names:
            uid = unit_by_name.get(un.lower())
            if uid:
                matched_unit_ids.append(uid)
            else:
                errors.append(f"الصف {line_no}: لم يتم العثور على الشعبة/المجموعة ({un}) في الهيكل الأكاديمي.")

        for sid in matched_subj_ids:
            for uid in matched_unit_ids:
                db.add(TeacherAssignment(teacher_id=teacher.id, subject_id=sid, academic_unit_id=uid))

        imported += 1

    db.commit()
    return imported, skipped, errors


# ============================================================
# 3. 2-SECTION QUESTIONS EXCEL & WORD TEMPLATES & IMPORTER (Req 5)
# ============================================================
def generate_questions_excel_template() -> bytes:
    wb = Workbook()
    ws = wb.active
    ws.title = "بنك الأسئلة (فقرتان)"
    ws.sheet_view.rightToLeft = True

    headers = ["نوع السؤال", "نص السؤال", "1", "2", "3", "4", "الإجابة الصحيحة", "الدرجة"]
    ws.append(headers)
    _style_header(ws, len(headers))

    ws.append(["TRUE_FALSE", "تُعد القارة القطبية الجنوبية أكبر قارة من حيث عدد السكان.", "صح", "خطأ", "", "", "خطأ", 1])
    ws.append(["MCQ", "ما عاصمة المملكة العربية السعودية؟", "الرياض", "جدة", "الدمام", "مكة", "1", 2])

    for idx, w in enumerate([16, 46, 22, 22, 22, 22, 18, 12], start=1):
        ws.column_dimensions[chr(64 + idx)].width = w

    buf = io.BytesIO()
    wb.save(buf)
    return buf.getvalue()


def generate_questions_word_template() -> bytes:
    document = docx.Document()
    document.add_heading("قالب استيراد الأسئلة — نظام SEAS (فقرة صح/خطأ + فقرة اختيار من متعدد 1-4)", level=1)
    document.add_paragraph(
        "الأنواع المدعومة: TRUE_FALSE (الفقرة الأولى: صح وخطأ) و MCQ (الفقرة الثانية: خيارات 1، 2، 3، 4)."
    )

    table = document.add_table(rows=1, cols=8)
    table.style = "Table Grid"
    headers = ["النوع", "نص السؤال", "1", "2", "3", "4", "الإجابة", "الدرجة"]
    for i, text in enumerate(headers):
        table.rows[0].cells[i].text = text

    samples = [
        ["TRUE_FALSE", "الضوء أسرع من الصوت.", "صح", "خطأ", "", "", "صح", "1"],
        ["MCQ", "كم عدد أيام السنة الكبيسة؟", "365", "366", "364", "360", "2", "2"],
    ]
    for sample in samples:
        row_cells = table.add_row().cells
        for i, val in enumerate(sample):
            row_cells[i].text = val

    buf = io.BytesIO()
    document.save(buf)
    return buf.getvalue()


def _parse_question_row(row_vals: List[str], row_label: str) -> Tuple[Optional[dict], Optional[str]]:
    padded = [str(v or "").strip() for v in row_vals] + [""] * 8
    qtype = _norm_qtype(padded[0] or "MCQ")
    stem = padded[1]
    c1, c2, c3, c4 = padded[2], padded[3], padded[4], padded[5]
    correct_raw = padded[6]
    weight_raw = padded[7] or "1"

    if not stem:
        return None, f"{row_label}: نص السؤال فارغ."

    try:
        weight = float(weight_raw)
        if weight <= 0:
            weight = 1.0
    except ValueError:
        weight = 1.0

    correct = _norm_choice(correct_raw)

    if qtype == "TRUE_FALSE":
        options = {"T": "صح", "F": "خطأ"}
        if correct in {"1", "T"}:
            correct = "T"
        elif correct in {"2", "F"}:
            correct = "F"
        else:
            return None, f"{row_label}: إجابة غير صالحة لسؤال الصح والخطأ ({correct_raw})."
    else:
        qtype = "MCQ"
        options = {}
        for k, val in [("1", c1), ("2", c2), ("3", c3), ("4", c4)]:
            if val:
                options[k] = val
        if len(options) < 2:
            return None, f"{row_label}: يجب توفير خيارين على الأقل (1، 2، 3، 4)."
        if correct not in options:
            return None, f"{row_label}: رقم الإجابة الصحيحة ({correct_raw}) غير مطابق للخيارات."

    return {
        "question_type": qtype,
        "stem_text": stem,
        "options": options,
        "correct_key": correct,
        "default_weight": weight,
    }, None


def import_questions_file(
    db: Session,
    subject_id: str,
    user_id: str,
    filename: str,
    content: bytes,
) -> Tuple[int, int, List[str]]:
    parsed_items: List[dict] = []
    errors: List[str] = []
    skipped = 0
    lower = filename.lower()

    if lower.endswith(".xlsx"):
        wb = load_workbook(io.BytesIO(content), read_only=True, data_only=True)
        ws = wb.active
        all_rows = [[str(c).strip() if c is not None else "" for c in row] for row in ws.iter_rows(values_only=True)]
        if len(all_rows) <= 1:
            return 0, 0, ["ملف Excel لا يحتوي على أسئلة بعد صف العناوين."]
        for idx, row in enumerate(all_rows[1:], start=2):
            if not row or all(not c for c in row):
                continue
            item, err = _parse_question_row(row, f"الصف {idx}")
            if err:
                skipped += 1
                errors.append(err)
            elif item:
                parsed_items.append(item)

    elif lower.endswith(".docx"):
        document = docx.Document(io.BytesIO(content))
        if not document.tables:
            return 0, 0, ["يرجى استخدام جدول الأسئلة الموجود في قالب Word الرسمي."]
        for t_idx, table in enumerate(document.tables, start=1):
            for r_idx, row in enumerate(table.rows[1:], start=2):
                vals = [cell.text.strip() for cell in row.cells]
                if all(not v for v in vals):
                    continue
                item, err = _parse_question_row(vals, f"الجدول {t_idx} صف {r_idx}")
                if err:
                    skipped += 1
                    errors.append(err)
                elif item:
                    parsed_items.append(item)
    else:
        return 0, 0, ["صيغة الملف غير مدعومة. يرجى رفع ملف Excel (.xlsx) أو Word (.docx)."]

    imported = 0
    for item in parsed_items:
        db.add(
            Question(
                subject_id=subject_id,
                created_by=user_id,
                question_type=item["question_type"],
                stem_text=item["stem_text"],
                options_json=json.dumps(item["options"], ensure_ascii=False),
                correct_key=item["correct_key"],
                default_weight=item["default_weight"],
            )
        )
        imported += 1

    db.commit()
    return imported, skipped, errors
