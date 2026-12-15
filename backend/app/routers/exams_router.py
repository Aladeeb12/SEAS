"""2-Section Multi-Version Exam Creator (AUTO/MANUAL Grading), PDF/QR Printing, and Offline Bundle (Req 5)."""
import json
import random
from typing import List, Optional, Tuple

from fastapi import APIRouter, Depends, HTTPException, Query, status
from fastapi.responses import Response

from app.auth import TenantContext, require_permission
from app.models import (
    AcademicUnit,
    AnswerSheet,
    Exam,
    ExamVersion,
    Question,
    Student,
    Subject,
    VersionQuestion,
)
from app.schemas import ExamCreate, ExamOut, ExamVersionSummary
from app.services.exam_generator import (
    VERSION_LABELS_AR,
    compute_structured_question_marks,
    generate_exam_versions_and_sheets,
)
from app.services.pdf_service import (
    generate_bubble_sheets_pdf,
    generate_question_paper_pdf,
    get_bubble_sheet_geometry,
)

router = APIRouter(prefix="/api/exams", tags=["Exams & Printing"])


def _serialize_exam(db, exam: Exam) -> ExamOut:
    versions = (
        db.query(ExamVersion)
        .filter(ExamVersion.exam_id == exam.id)
        .order_by(ExamVersion.version_code.asc())
        .all()
    )
    v_summaries: List[ExamVersionSummary] = []
    total_sheets = 0
    graded_sheets = 0
    q_count = 0

    for v in versions:
        vqs = v.version_questions
        q_count = max(q_count, len(vqs))
        sec1_cnt = sum(1 for x in vqs if x.section_number == 1)
        sec2_cnt = sum(1 for x in vqs if x.section_number != 1)
        sheets = v.answer_sheets
        total_sheets += len(sheets)
        graded_sheets += sum(1 for s in sheets if s.scanned_at is not None or len(s.answers) > 0)
        v_summaries.append(
            ExamVersionSummary(
                id=v.id,
                version_code=v.version_code,
                version_label_ar=VERSION_LABELS_AR.get(v.version_code, v.version_code),
                question_count=len(vqs),
                section1_count=sec1_cnt,
                section2_count=sec2_cnt,
                sheet_count=len(sheets),
                answer_key=json.loads(v.answer_key_json),
            )
        )

    return ExamOut(
        id=exam.id,
        title=exam.title,
        subject_id=exam.subject_id,
        subject_name=exam.subject.name if exam.subject else None,
        academic_unit_id=exam.academic_unit_id,
        academic_unit_name=exam.academic_unit.name if exam.academic_unit else None,
        teacher_name=exam.teacher.full_name if exam.teacher else None,
        exam_date=exam.exam_date,
        grading_mode=exam.grading_mode,
        section1_total_marks=exam.section1_total_marks,
        section2_total_marks=exam.section2_total_marks,
        total_marks=exam.total_marks,
        status=exam.status,
        shuffle_questions=exam.shuffle_questions,
        shuffle_options=exam.shuffle_options,
        question_count=q_count,
        student_count=total_sheets,
        graded_count=graded_sheets,
        versions=v_summaries,
        created_at=exam.created_at,
    )


@router.get("", response_model=List[ExamOut])
def list_exams(ctx: TenantContext = Depends(require_permission("create_exams", "scan_sheets", "view_results"))):
    exams = ctx.db.query(Exam).order_by(Exam.created_at.desc()).all()
    return [_serialize_exam(ctx.db, e) for e in exams]


@router.get("/{exam_id}", response_model=ExamOut)
def get_exam(
    exam_id: str,
    ctx: TenantContext = Depends(require_permission("create_exams", "scan_sheets", "view_results")),
):
    exam = ctx.db.query(Exam).filter(Exam.id == exam_id).first()
    if not exam:
        raise HTTPException(status_code=404, detail="الاختبار غير موجود")
    return _serialize_exam(ctx.db, exam)


@router.post("", response_model=ExamOut, status_code=status.HTTP_201_CREATED)
def create_exam(
    payload: ExamCreate,
    ctx: TenantContext = Depends(require_permission("create_exams")),
):
    db = ctx.db
    subj = db.query(Subject).filter(Subject.id == payload.subject_id).first()
    if not subj:
        raise HTTPException(status_code=404, detail="المادة الدراسية غير موجودة")

    unit = db.query(AcademicUnit).filter(AcademicUnit.id == payload.academic_unit_id).first()
    if not unit:
        raise HTTPException(status_code=404, detail="الشعبة أو المجموعة غير موجودة")

    students = db.query(Student).filter(Student.academic_unit_id == unit.id).all()
    if not students:
        child_units = db.query(AcademicUnit).filter(AcademicUnit.parent_unit_id == unit.id).all()
        child_ids = [cu.id for cu in child_units]
        if child_ids:
            students = db.query(Student).filter(Student.academic_unit_id.in_(child_ids)).all()
    if not students:
        raise HTTPException(
            status_code=400,
            detail="لا يوجد طلاب مسجّلون في الشعبة/المجموعة المختارة. يرجى إضافة أو استيراد الطلاب أولاً.",
        )

    question_pairs: List[Tuple[Question, float]] = []
    if payload.selection_mode == "RANDOM":
        tf_pool = db.query(Question).filter(Question.subject_id == subj.id, Question.question_type == "TRUE_FALSE").all()
        mcq_pool = db.query(Question).filter(Question.subject_id == subj.id, Question.question_type == "MCQ").all()

        need_tf = payload.random_tf_count
        need_mcq = payload.random_mcq_count
        if need_tf == 0 and need_mcq == 0:
            raise HTTPException(status_code=400, detail="حدد عدد أسئلة الفقرة الأولى (صح/خطأ) أو الفقرة الثانية (اختيار من متعدد)")
        if need_tf > len(tf_pool):
            raise HTTPException(status_code=400, detail=f"عدد أسئلة (صح وخطأ) المتوفرة في البنك ({len(tf_pool)}) أقل من المطلوب ({need_tf})")
        if need_mcq > len(mcq_pool):
            raise HTTPException(status_code=400, detail=f"عدد أسئلة (الاختيار من متعدد) المتوفرة ({len(mcq_pool)}) أقل من المطلوب ({need_mcq})")

        for q in random.sample(tf_pool, need_tf):
            question_pairs.append((q, q.default_weight or 1.0))
        for q in random.sample(mcq_pool, need_mcq):
            question_pairs.append((q, q.default_weight or 1.0))
    else:
        if not payload.selected_questions:
            raise HTTPException(status_code=400, detail="يرجى اختيار سؤال واحد على الأقل من بنك الأسئلة")
        q_ids = [sq.question_id for sq in payload.selected_questions]
        found = {q.id: q for q in db.query(Question).filter(Question.id.in_(q_ids)).all()}
        for sq in payload.selected_questions:
            q = found.get(sq.question_id)
            if not q:
                raise HTTPException(status_code=404, detail=f"السؤال غير موجود: {sq.question_id}")
            marks = sq.marks if sq.marks is not None else (q.default_weight or 1.0)
            question_pairs.append((q, marks))

    if len(question_pairs) > 50:
        raise HTTPException(status_code=400, detail="الحد الأقصى لورقة الإجابة الموحدة A4 هو 50 سؤالاً")

    tf_final, mcq_final, s1_total, s2_total, grand_total = compute_structured_question_marks(
        question_pairs=question_pairs,
        grading_mode=payload.grading_mode,
        section1_total_marks=payload.section1_total_marks,
        section2_total_marks=payload.section2_total_marks,
    )

    exam = Exam(
        subject_id=subj.id,
        academic_unit_id=unit.id,
        teacher_id=ctx.user.id,
        title=payload.title.strip(),
        exam_date=payload.exam_date,
        grading_mode=payload.grading_mode,
        section1_total_marks=s1_total,
        section2_total_marks=s2_total,
        total_marks=grand_total,
        status="PUBLISHED",
        shuffle_questions=payload.shuffle_questions,
        shuffle_options=payload.shuffle_options,
    )
    db.add(exam)
    db.flush()

    generate_exam_versions_and_sheets(
        db=db,
        tenant_username=ctx.tenant_username,
        exam=exam,
        tf_pairs=tf_final,
        mcq_pairs=mcq_final,
        version_count=payload.version_count,
        shuffle_questions=payload.shuffle_questions,
        shuffle_options=payload.shuffle_options,
        students=students,
    )
    db.refresh(exam)
    return _serialize_exam(db, exam)


@router.delete("/{exam_id}", status_code=status.HTTP_204_NO_CONTENT)
def delete_exam(
    exam_id: str,
    ctx: TenantContext = Depends(require_permission("create_exams")),
):
    exam = ctx.db.query(Exam).filter(Exam.id == exam_id).first()
    if not exam:
        raise HTTPException(status_code=404, detail="الاختبار غير موجود")
    ctx.db.delete(exam)
    ctx.db.commit()


@router.get("/{exam_id}/versions/{version_code}/pdf")
def download_question_paper_pdf(
    exam_id: str,
    version_code: str,
    include_key: bool = Query(False),
    ctx: TenantContext = Depends(require_permission("create_exams")),
):
    exam = ctx.db.query(Exam).filter(Exam.id == exam_id).first()
    if not exam:
        raise HTTPException(status_code=404, detail="الاختبار غير موجود")
    version = (
        ctx.db.query(ExamVersion)
        .filter(ExamVersion.exam_id == exam.id, ExamVersion.version_code == version_code.upper())
        .first()
    )
    if not version:
        raise HTTPException(status_code=404, detail="النموذج غير موجود")

    vqs = (
        ctx.db.query(VersionQuestion)
        .filter(VersionQuestion.exam_version_id == version.id)
        .order_by(VersionQuestion.question_order.asc())
        .all()
    )
    pdf_bytes = generate_question_paper_pdf(ctx.institution, exam, version, vqs, include_answer_key=include_key)
    suffix = "answer_key" if include_key else "questions"
    return Response(
        content=pdf_bytes,
        media_type="application/pdf",
        headers={"Content-Disposition": f'inline; filename="seas_exam_{version.version_code}_{suffix}.pdf"'},
    )


@router.get("/{exam_id}/bubble-sheets/pdf")
def download_bubble_sheets_pdf(
    exam_id: str,
    version_code: Optional[str] = Query(None),
    ctx: TenantContext = Depends(require_permission("create_exams")),
):
    exam = ctx.db.query(Exam).filter(Exam.id == exam_id).first()
    if not exam:
        raise HTTPException(status_code=404, detail="الاختبار غير موجود")

    vq_query = ctx.db.query(ExamVersion).filter(ExamVersion.exam_id == exam.id)
    if version_code:
        vq_query = vq_query.filter(ExamVersion.version_code == version_code.upper())
    versions = vq_query.order_by(ExamVersion.version_code.asc()).all()

    items = []
    for v in versions:
        vqs = (
            ctx.db.query(VersionQuestion)
            .filter(VersionQuestion.exam_version_id == v.id)
            .order_by(VersionQuestion.question_order.asc())
            .all()
        )
        sheets = (
            ctx.db.query(AnswerSheet)
            .join(Student, Student.id == AnswerSheet.student_id)
            .filter(AnswerSheet.exam_version_id == v.id)
            .order_by(Student.student_code.asc())
            .all()
        )
        for sh in sheets:
            items.append((v, sh, vqs))

    if not items:
        raise HTTPException(status_code=400, detail="لا توجد أوراق إجابة مرتبطة بهذا الاختبار")

    pdf_bytes = generate_bubble_sheets_pdf(ctx.institution, exam, items)
    return Response(
        content=pdf_bytes,
        media_type="application/pdf",
        headers={"Content-Disposition": f'inline; filename="seas_bubble_sheets_{exam.id[:8]}.pdf"'},
    )


@router.get("/{exam_id}/bubble-layout")
def get_exam_bubble_layout(
    exam_id: str,
    ctx: TenantContext = Depends(require_permission("create_exams", "scan_sheets")),
):
    exam = ctx.db.query(Exam).filter(Exam.id == exam_id).first()
    if not exam:
        raise HTTPException(status_code=404, detail="الاختبار غير موجود")
    first_v = ctx.db.query(ExamVersion).filter(ExamVersion.exam_id == exam.id).first()
    q_count = len(first_v.version_questions) if first_v else 0
    return get_bubble_sheet_geometry(q_count)


@router.get("/{exam_id}/bundle")
def download_offline_exam_bundle(
    exam_id: str,
    ctx: TenantContext = Depends(require_permission("scan_sheets", "create_exams")),
):
    exam = ctx.db.query(Exam).filter(Exam.id == exam_id).first()
    if not exam:
        raise HTTPException(status_code=404, detail="الاختبار غير موجود")

    versions = (
        ctx.db.query(ExamVersion)
        .filter(ExamVersion.exam_id == exam.id)
        .order_by(ExamVersion.version_code.asc())
        .all()
    )
    q_count = len(versions[0].version_questions) if versions else 0

    versions_data = []
    sheets_data = []
    for v in versions:
        versions_data.append(
            {
                "version_id": v.id,
                "version_code": v.version_code,
                "version_label_ar": VERSION_LABELS_AR.get(v.version_code, v.version_code),
                "answer_key": json.loads(v.answer_key_json),
            }
        )
        for sh in v.answer_sheets:
            sheets_data.append(
                {
                    "sheet_id": sh.id,
                    "qr_payload": sh.qr_payload,
                    "version_code": v.version_code,
                    "student_id": sh.student_id,
                    "student_code": sh.student.student_code,
                    "student_name": sh.student.full_name,
                }
            )

    return {
        "tenant_username": ctx.tenant_username,
        "exam_id": exam.id,
        "title": exam.title,
        "subject_name": exam.subject.name if exam.subject else "",
        "academic_unit_name": exam.academic_unit.name if exam.academic_unit else "",
        "exam_date": exam.exam_date.isoformat(),
        "grading_mode": exam.grading_mode,
        "section1_total_marks": exam.section1_total_marks,
        "section2_total_marks": exam.section2_total_marks,
        "total_marks": exam.total_marks,
        "question_count": q_count,
        "layout_geometry": get_bubble_sheet_geometry(q_count),
        "versions": versions_data,
        "expected_sheets": sheets_data,
    }
