"""2-Section Question Bank (TRUE_FALSE + MCQ 1,2,3,4) guarded by dynamic RBAC permission `upload_questions` (Req 3, 5)."""
import json
from typing import List, Optional

from fastapi import APIRouter, Depends, File, Form, HTTPException, Query, UploadFile, status
from fastapi.responses import Response

from app.auth import TenantContext, require_permission
from app.models import Question, Subject, TeacherAssignment
from app.schemas import ImportResult, QuestionCreate, QuestionOut, QuestionUpdate
from app.services.import_service import (
    generate_questions_excel_template,
    generate_questions_word_template,
    import_questions_file,
)

router = APIRouter(prefix="/api/questions", tags=["Question Bank"])


def _to_question_out(q: Question) -> QuestionOut:
    return QuestionOut(
        id=q.id,
        subject_id=q.subject_id,
        subject_name=q.subject.name if q.subject else None,
        question_type=q.question_type,
        stem_text=q.stem_text,
        options=json.loads(q.options_json),
        correct_key=q.correct_key,
        default_weight=q.default_weight,
        created_at=q.created_at,
    )


def _validate_question_payload(qtype: str, options: dict, correct_key: str) -> None:
    if qtype == "TRUE_FALSE":
        if correct_key not in {"T", "F"}:
            raise HTTPException(status_code=400, detail="لسؤال الصح والخطأ يجب أن تكون الإجابة الصحيحة T (صح) أو F (خطأ)")
    else:
        allowed_keys = {"1", "2", "3", "4"}
        if len(options) < 2 or not set(options.keys()).issubset(allowed_keys):
            raise HTTPException(status_code=400, detail="يجب أن تحتوي أسئلة الاختيار من متعدد على خيارات مرقّمة (1، 2، 3، 4)")
        if correct_key not in options:
            raise HTTPException(status_code=400, detail="رقم الإجابة الصحيحة غير موجود ضمن الخيارات (1-4)")


@router.get("", response_model=List[QuestionOut])
def list_questions(
    subject_id: Optional[str] = Query(None),
    question_type: Optional[str] = Query(None),
    search: Optional[str] = Query(None),
    ctx: TenantContext = Depends(require_permission("upload_questions", "create_exams")),
):
    q = ctx.db.query(Question)
    if subject_id:
        q = q.filter(Question.subject_id == subject_id)
    elif ctx.user.role == "TEACHER":
        assigned = [
            sid
            for (sid,) in ctx.db.query(TeacherAssignment.subject_id)
            .filter(TeacherAssignment.teacher_id == ctx.user.id)
            .distinct()
            .all()
        ]
        if assigned:
            q = q.filter(Question.subject_id.in_(assigned))

    if question_type:
        q = q.filter(Question.question_type == question_type)
    if search:
        q = q.filter(Question.stem_text.ilike(f"%{search.strip()}%"))

    items = q.order_by(Question.created_at.desc()).all()
    return [_to_question_out(item) for item in items]


@router.post("", response_model=QuestionOut, status_code=status.HTTP_201_CREATED)
def create_question(
    payload: QuestionCreate,
    ctx: TenantContext = Depends(require_permission("upload_questions")),
):
    subj = ctx.db.query(Subject).filter(Subject.id == payload.subject_id).first()
    if not subj:
        raise HTTPException(status_code=404, detail="المادة غير موجودة")

    options = payload.options
    if payload.question_type == "TRUE_FALSE":
        options = {"T": "صح", "F": "خطأ"}
    _validate_question_payload(payload.question_type, options, payload.correct_key)

    question = Question(
        subject_id=subj.id,
        created_by=ctx.user.id,
        question_type=payload.question_type,
        stem_text=payload.stem_text.strip(),
        options_json=json.dumps(options, ensure_ascii=False),
        correct_key=payload.correct_key,
        default_weight=payload.default_weight,
    )
    ctx.db.add(question)
    ctx.db.commit()
    ctx.db.refresh(question)
    return _to_question_out(question)


@router.patch("/{question_id}", response_model=QuestionOut)
def update_question(
    question_id: str,
    payload: QuestionUpdate,
    ctx: TenantContext = Depends(require_permission("upload_questions")),
):
    question = ctx.db.query(Question).filter(Question.id == question_id).first()
    if not question:
        raise HTTPException(status_code=404, detail="السؤال غير موجود")

    new_type = payload.question_type or question.question_type
    new_opts = payload.options if payload.options is not None else json.loads(question.options_json)
    new_key = (payload.correct_key or question.correct_key).strip().upper()
    if new_type == "TRUE_FALSE":
        new_opts = {"T": "صح", "F": "خطأ"}
    _validate_question_payload(new_type, new_opts, new_key)

    question.question_type = new_type
    question.options_json = json.dumps(new_opts, ensure_ascii=False)
    question.correct_key = new_key
    if payload.stem_text is not None:
        question.stem_text = payload.stem_text.strip()
    if payload.default_weight is not None:
        question.default_weight = payload.default_weight

    ctx.db.commit()
    ctx.db.refresh(question)
    return _to_question_out(question)


@router.delete("/{question_id}", status_code=status.HTTP_204_NO_CONTENT)
def delete_question(
    question_id: str,
    ctx: TenantContext = Depends(require_permission("upload_questions")),
):
    question = ctx.db.query(Question).filter(Question.id == question_id).first()
    if not question:
        raise HTTPException(status_code=404, detail="السؤال غير موجود")
    ctx.db.delete(question)
    ctx.db.commit()


@router.get("/template/excel")
def download_questions_excel_template():
    return Response(
        content=generate_questions_excel_template(),
        media_type="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
        headers={"Content-Disposition": 'attachment; filename="seas_questions_template.xlsx"'},
    )


@router.get("/template/word")
def download_questions_word_template():
    return Response(
        content=generate_questions_word_template(),
        media_type="application/vnd.openxmlformats-officedocument.wordprocessingml.document",
        headers={"Content-Disposition": 'attachment; filename="seas_questions_template.docx"'},
    )


@router.post("/import", response_model=ImportResult)
async def import_questions(
    subject_id: str = Form(...),
    file: UploadFile = File(...),
    ctx: TenantContext = Depends(require_permission("upload_questions")),
):
    subj = ctx.db.query(Subject).filter(Subject.id == subject_id).first()
    if not subj:
        raise HTTPException(status_code=404, detail="المادة غير موجودة")

    content = await file.read()
    imported, skipped, errors = import_questions_file(
        ctx.db,
        subj.id,
        ctx.user.id,
        file.filename or "questions.xlsx",
        content,
    )
    return ImportResult(imported_count=imported, skipped_count=skipped, errors=errors)
