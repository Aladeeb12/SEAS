"""OpenCV OMR Scan & Manual Override guarded by dynamic RBAC (`scan_sheets` / `grade_override`)."""
import json
from datetime import datetime, timezone
from typing import List, Optional

from fastapi import APIRouter, Depends, File, Form, HTTPException, Query, UploadFile
from fastapi.responses import Response
from pydantic import BaseModel

from app.auth import TenantContext, require_permission
from app.models import AnswerSheet, Exam, ExamVersion, StudentAnswer, SyncOutbox, VersionQuestion
from app.services.omr_service import generate_synthetic_scanned_sheet, process_omr_image

router = APIRouter(prefix="/api/omr", tags=["OMR Computer Vision"])


class OverrideItem(BaseModel):
    question_number: int
    selected_option: Optional[str] = None  # T, F, 1, 2, 3, 4, or BLANK


class OverrideRequest(BaseModel):
    overrides: List[OverrideItem]
    mark_reviewed: bool = True


def _persist_omr_result(db, result: dict, device_id: str) -> None:
    sheet = db.query(AnswerSheet).filter(AnswerSheet.id == result["sheet_id"]).first()
    if not sheet:
        return

    now = datetime.now(timezone.utc)
    db.query(StudentAnswer).filter(StudentAnswer.answer_sheet_id == sheet.id).delete()

    for ans in result["answers"]:
        db.add(
            StudentAnswer(
                answer_sheet_id=sheet.id,
                version_question_id=ans["version_question_id"],
                question_number=ans["question_number"],
                detected_option=ans["detected_option"],
                is_correct=ans["is_correct"],
                flag_status=ans["flag_status"],
                earned_marks=ans["earned_marks"],
            )
        )

    sheet.total_score = result["total_score"]
    sheet.correct_cnt = result["correct_cnt"]
    sheet.wrong_cnt = result["wrong_cnt"]
    sheet.blank_cnt = result["blank_cnt"]
    sheet.double_mark_cnt = result["double_mark_cnt"]
    sheet.requires_review = result["requires_review"]
    sheet.sync_status = "SYNCED"
    sheet.device_id = device_id
    sheet.scanned_at = now
    sheet.synced_at = now

    exam = sheet.exam_version.exam
    if exam:
        exam.status = "GRADED"

    db.add(
        SyncOutbox(
            entity_type="answer_sheet",
            entity_id=sheet.id,
            action="UPSERT",
            payload_json=json.dumps(
                {
                    "sheet_id": sheet.id,
                    "qr_payload": sheet.qr_payload,
                    "student_code": result["student_code"],
                    "total_score": result["total_score"],
                },
                ensure_ascii=False,
            ),
        )
    )
    db.commit()


@router.post("/scan")
async def scan_bubble_sheet(
    file: UploadFile = File(...),
    fill_threshold: float = Form(0.45),
    save_result: bool = Form(True),
    device_id: str = Form("web-omr-scanner"),
    ctx: TenantContext = Depends(require_permission("scan_sheets")),
):
    content = await file.read()
    if not content:
        raise HTTPException(status_code=400, detail="الملف المرفوع فارغ")

    try:
        result = process_omr_image(db=ctx.db, image_bytes=content, fill_threshold=fill_threshold)
    except ValueError as exc:
        raise HTTPException(status_code=422, detail=str(exc))
    except Exception as exc:
        raise HTTPException(status_code=500, detail=f"خطأ في محرك الرؤية الحاسوبية: {exc}")

    if save_result:
        _persist_omr_result(ctx.db, result, device_id=device_id)
        result["saved"] = True
        result["sync_status"] = "SYNCED"
    else:
        result["saved"] = False
        result["sync_status"] = "PREVIEW"

    # For GRADER (المصحح) role without `view_results`, return upload confirmation without leaking full grading analytics if restricted
    if ctx.user.role == "GRADER" and not ctx.permissions.get("view_results", False):
        return {
            "sheet_id": result["sheet_id"],
            "exam_id": result["exam_id"],
            "exam_title": result["exam_title"],
            "subject_name": result["subject_name"],
            "student_code": result["student_code"],
            "student_name": result["student_name"],
            "version_label_ar": result["version_label_ar"],
            "qr_payload": result["qr_payload"],
            "perspective_corrected": result["perspective_corrected"],
            "processing_ms": result["processing_ms"],
            "requires_review": result["requires_review"],
            "blank_cnt": result["blank_cnt"],
            "double_mark_cnt": result["double_mark_cnt"],
            "saved": result["saved"],
            "sync_status": result["sync_status"],
            "grader_only_mode": True,
            "annotated_preview_base64": result["annotated_preview_base64"],
        }

    return result


@router.patch("/sheets/{sheet_id}/override")
def override_sheet_answers(
    sheet_id: str,
    payload: OverrideRequest,
    ctx: TenantContext = Depends(require_permission("grade_override")),
):
    sheet = ctx.db.query(AnswerSheet).filter(AnswerSheet.id == sheet_id).first()
    if not sheet:
        raise HTTPException(status_code=404, detail="ورقة الإجابة غير موجودة")

    vqs = {
        vq.question_order: vq
        for vq in ctx.db.query(VersionQuestion)
        .filter(VersionQuestion.exam_version_id == sheet.exam_version_id)
        .all()
    }
    answers_by_q = {a.question_number: a for a in sheet.answers}

    for item in payload.overrides:
        vq = vqs.get(item.question_number)
        if not vq:
            continue
        ans = answers_by_q.get(item.question_number)
        if not ans:
            ans = StudentAnswer(
                answer_sheet_id=sheet.id,
                version_question_id=vq.id,
                question_number=item.question_number,
            )
            ctx.db.add(ans)
            answers_by_q[item.question_number] = ans

        chosen = (item.selected_option or "BLANK").strip().upper()
        ans.detected_option = chosen
        ans.flag_status = "MANUAL_OVERRIDE"
        if chosen == vq.mapped_correct_opt:
            ans.is_correct = True
            ans.earned_marks = float(vq.marks)
        else:
            ans.is_correct = False
            ans.earned_marks = 0.0

    ctx.db.flush()
    all_answers = ctx.db.query(StudentAnswer).filter(StudentAnswer.answer_sheet_id == sheet.id).all()
    sheet.total_score = round(sum(float(a.earned_marks) for a in all_answers), 2)
    sheet.correct_cnt = sum(1 for a in all_answers if a.is_correct)
    sheet.blank_cnt = sum(1 for a in all_answers if a.flag_status == "BLANK")
    sheet.double_mark_cnt = sum(1 for a in all_answers if a.flag_status == "DOUBLE_MARK")
    sheet.wrong_cnt = sum(
        1 for a in all_answers if (not a.is_correct and a.flag_status not in ("BLANK", "DOUBLE_MARK"))
    )
    sheet.requires_review = False if payload.mark_reviewed else (sheet.blank_cnt > 0 or sheet.double_mark_cnt > 0)
    ctx.db.commit()

    exam = sheet.exam_version.exam
    pct = round((float(sheet.total_score) / exam.total_marks) * 100.0, 1) if exam.total_marks > 0 else 0.0
    return {
        "sheet_id": sheet.id,
        "total_score": float(sheet.total_score),
        "total_marks": exam.total_marks,
        "percentage": pct,
        "correct_cnt": sheet.correct_cnt,
        "wrong_cnt": sheet.wrong_cnt,
        "blank_cnt": sheet.blank_cnt,
        "double_mark_cnt": sheet.double_mark_cnt,
        "requires_review": sheet.requires_review,
        "message": "تم اعتماد التعديل اليدوي وإعادة حساب الدرجة بنجاح",
    }


@router.get("/demo-sheet/{exam_id}")
def get_demo_scanned_sheet_image(
    exam_id: str,
    student_index: int = Query(0, ge=0),
    tilt: bool = Query(True),
    shadow: bool = Query(True),
    anomalies: bool = Query(True),
    ctx: TenantContext = Depends(require_permission("scan_sheets")),
):
    exam = ctx.db.query(Exam).filter(Exam.id == exam_id).first()
    if not exam:
        raise HTTPException(status_code=404, detail="الاختبار غير موجود")

    versions = ctx.db.query(ExamVersion).filter(ExamVersion.exam_id == exam.id).order_by(ExamVersion.version_code).all()
    sheets: List[AnswerSheet] = []
    for v in versions:
        sheets.extend(v.answer_sheets)
    if not sheets:
        raise HTTPException(status_code=400, detail="لا توجد أوراق إجابة لهذا الاختبار")

    target_sheet = sheets[student_index % len(sheets)]
    jpg_bytes, _ = generate_synthetic_scanned_sheet(
        target_sheet,
        apply_tilt=tilt,
        apply_shadow=shadow,
        inject_anomalies=anomalies,
    )
    return Response(
        content=jpg_bytes,
        media_type="image/jpeg",
        headers={"Content-Disposition": f'inline; filename="seas_demo_scan_{target_sheet.student.student_code}.jpg"'},
    )
