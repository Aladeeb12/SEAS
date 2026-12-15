"""
Grade Reports, Difficulty Analytics, Read-Only Student/Parent Portal (Req 4),
Mobile Sync, and External Server Synchronization Readiness Layer (Req 6).
"""
import json
import random
import urllib.request
from datetime import datetime, timezone

from fastapi import APIRouter, Depends, HTTPException
from fastapi.responses import Response

from app.auth import TenantContext, require_permission
from app.models import (
    AcademicUnit,
    AnswerSheet,
    Exam,
    ExamVersion,
    Student,
    StudentAnswer,
    Subject,
    SyncOutbox,
    VersionQuestion,
)
from app.schemas import BatchSyncRequest, ExternalSyncConfigUpdate
from app.services.exam_generator import VERSION_LABELS_AR, verify_qr_payload
from app.services.pdf_service import generate_grade_report_pdf
from app.services.report_service import build_exam_report_data, export_exam_grades_excel

router = APIRouter(tags=["Reports, Portal & External Sync"])


@router.get("/api/reports/exams/{exam_id}")
def get_exam_report(
    exam_id: str,
    ctx: TenantContext = Depends(require_permission("view_results")),
):
    exam = ctx.db.query(Exam).filter(Exam.id == exam_id).first()
    if not exam:
        raise HTTPException(status_code=404, detail="الاختبار غير موجود")
    return build_exam_report_data(ctx.db, exam)


@router.get("/api/reports/exams/{exam_id}/export/excel")
def download_exam_report_excel(
    exam_id: str,
    ctx: TenantContext = Depends(require_permission("view_results")),
):
    exam = ctx.db.query(Exam).filter(Exam.id == exam_id).first()
    if not exam:
        raise HTTPException(status_code=404, detail="الاختبار غير موجود")
    report = build_exam_report_data(ctx.db, exam)
    data = export_exam_grades_excel(report)
    return Response(
        content=data,
        media_type="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
        headers={"Content-Disposition": f'attachment; filename="seas_grades_{exam.id[:8]}.xlsx"'},
    )


@router.get("/api/reports/exams/{exam_id}/export/pdf")
def download_exam_report_pdf(
    exam_id: str,
    ctx: TenantContext = Depends(require_permission("view_results")),
):
    exam = ctx.db.query(Exam).filter(Exam.id == exam_id).first()
    if not exam:
        raise HTTPException(status_code=404, detail="الاختبار غير موجود")
    report = build_exam_report_data(ctx.db, exam)
    data = generate_grade_report_pdf(ctx.institution, report)
    return Response(
        content=data,
        media_type="application/pdf",
        headers={"Content-Disposition": f'inline; filename="seas_grades_{exam.id[:8]}.pdf"'},
    )


@router.post("/api/sync/sheets")
def sync_graded_sheets(
    payload: BatchSyncRequest,
    ctx: TenantContext = Depends(require_permission("scan_sheets")),
):
    synced = 0
    errors = []
    now = datetime.now(timezone.utc)

    for item in payload.sheets:
        if not verify_qr_payload(item.qr_payload):
            errors.append(f"توقيع رمز QR غير صالح: {item.qr_payload}")
            continue

        sheet = ctx.db.query(AnswerSheet).filter(AnswerSheet.qr_payload == item.qr_payload).first()
        if not sheet:
            errors.append(f"ورقة الإجابة غير موجودة لرمز QR: {item.qr_payload}")
            continue

        vqs = {
            vq.question_order: vq
            for vq in ctx.db.query(VersionQuestion)
            .filter(VersionQuestion.exam_version_id == sheet.exam_version_id)
            .all()
        }
        ctx.db.query(StudentAnswer).filter(StudentAnswer.answer_sheet_id == sheet.id).delete()

        total_score = 0.0
        correct_cnt = wrong_cnt = blank_cnt = double_cnt = 0

        for ans_in in item.answers:
            vq = vqs.get(ans_in.question_number)
            if not vq:
                continue
            det = (ans_in.detected_option or "").strip().upper() or None
            flag = ans_in.flag_status
            is_correct = False
            earned = 0.0

            if flag == "BLANK" or det in (None, "BLANK"):
                flag = "BLANK"
                blank_cnt += 1
            elif flag == "DOUBLE_MARK" or det == "MULTI":
                flag = "DOUBLE_MARK"
                double_cnt += 1
            else:
                if det == vq.mapped_correct_opt:
                    is_correct = True
                    earned = float(vq.marks)
                    correct_cnt += 1
                    total_score += earned
                else:
                    wrong_cnt += 1

            ctx.db.add(
                StudentAnswer(
                    answer_sheet_id=sheet.id,
                    version_question_id=vq.id,
                    question_number=ans_in.question_number,
                    detected_option=det,
                    is_correct=is_correct,
                    flag_status=flag,
                    earned_marks=earned,
                )
            )

        sheet.total_score = round(total_score, 2)
        sheet.correct_cnt = correct_cnt
        sheet.wrong_cnt = wrong_cnt
        sheet.blank_cnt = blank_cnt
        sheet.double_mark_cnt = double_cnt
        sheet.requires_review = (blank_cnt > 0) or (double_cnt > 0)
        sheet.sync_status = "SYNCED"
        sheet.device_id = item.device_id
        sheet.scanned_at = now
        sheet.synced_at = now
        synced += 1

    ctx.db.commit()
    return {"synced_count": synced, "errors": errors}


@router.post("/api/reports/exams/{exam_id}/simulate-grading")
def simulate_exam_grading(
    exam_id: str,
    ctx: TenantContext = Depends(require_permission("view_results")),
):
    exam = ctx.db.query(Exam).filter(Exam.id == exam_id).first()
    if not exam:
        raise HTTPException(status_code=404, detail="الاختبار غير موجود")

    versions = ctx.db.query(ExamVersion).filter(ExamVersion.exam_id == exam.id).all()
    now = datetime.now(timezone.utc)
    rng = random.Random(exam.id)
    graded = 0

    for v in versions:
        vqs = sorted(v.version_questions, key=lambda x: x.question_order)
        for sh in v.answer_sheets:
            ctx.db.query(StudentAnswer).filter(StudentAnswer.answer_sheet_id == sh.id).delete()
            total_score = 0.0
            correct_cnt = wrong_cnt = blank_cnt = double_cnt = 0
            student_skill = rng.uniform(0.55, 0.96)

            for vq in vqs:
                roll = rng.random()
                if roll < 0.03:
                    det, flag, is_corr, earned = "MULTI", "DOUBLE_MARK", False, 0.0
                    double_cnt += 1
                elif roll < 0.06:
                    det, flag, is_corr, earned = "BLANK", "BLANK", False, 0.0
                    blank_cnt += 1
                elif roll < student_skill:
                    det, flag, is_corr, earned = vq.mapped_correct_opt, "OK", True, float(vq.marks)
                    correct_cnt += 1
                    total_score += earned
                else:
                    wrong_choices = ["T", "F"] if vq.mapped_correct_opt in ("T", "F") else ["1", "2", "3", "4"]
                    wrong_choices = [c for c in wrong_choices if c != vq.mapped_correct_opt]
                    det, flag, is_corr, earned = rng.choice(wrong_choices), "OK", False, 0.0
                    wrong_cnt += 1

                ctx.db.add(
                    StudentAnswer(
                        answer_sheet_id=sh.id,
                        version_question_id=vq.id,
                        question_number=vq.question_order,
                        detected_option=det,
                        is_correct=is_corr,
                        flag_status=flag,
                        earned_marks=earned,
                    )
                )

            sh.total_score = round(total_score, 2)
            sh.correct_cnt = correct_cnt
            sh.wrong_cnt = wrong_cnt
            sh.blank_cnt = blank_cnt
            sh.double_mark_cnt = double_cnt
            sh.requires_review = (blank_cnt > 0) or (double_cnt > 0)
            sh.sync_status = "SYNCED"
            sh.device_id = "simulator"
            sh.scanned_at = now
            sh.synced_at = now
            graded += 1

    exam.status = "GRADED"
    ctx.db.commit()
    return {"graded_sheets": graded, "message": "تم توليد نتائج محاكاة بنجاح"}


# ============================================================
# READ-ONLY STUDENT / PARENT RESULTS PORTAL (Req 4)
# ============================================================
@router.get("/api/portal/my-results")
def get_student_portal_results(
    ctx: TenantContext = Depends(require_permission("view_own_results")),
):
    if not ctx.institution.enable_student_portal:
        raise HTTPException(status_code=403, detail="بوابة الطالب وولي الأمر غير مفعّلة من قبل إدارة المؤسسة")

    student_id = ctx.user.linked_student_id
    if not student_id:
        raise HTTPException(status_code=400, detail="هذا الحساب غير مرتبط بسجل طالب")

    student = ctx.db.query(Student).filter(Student.id == student_id).first()
    if not student:
        raise HTTPException(status_code=404, detail="بيانات الطالب غير موجودة")

    sheets = (
        ctx.db.query(AnswerSheet)
        .filter(AnswerSheet.student_id == student.id)
        .order_by(AnswerSheet.created_at.desc())
        .all()
    )

    results = []
    for sh in sheets:
        v = sh.exam_version
        ex = v.exam
        is_graded = sh.scanned_at is not None or len(sh.answers) > 0
        score = float(sh.total_score or 0)
        pct = round((score / ex.total_marks) * 100.0, 1) if (ex.total_marks > 0 and is_graded) else 0.0

        # Section-level scores
        sec1_earned = sum(float(a.earned_marks) for a in sh.answers if a.version_question.section_number == 1)
        sec2_earned = sum(float(a.earned_marks) for a in sh.answers if a.version_question.section_number != 1)

        results.append(
            {
                "exam_id": ex.id,
                "exam_title": ex.title,
                "subject_name": ex.subject.name if ex.subject else "",
                "exam_date": ex.exam_date.isoformat(),
                "version_label_ar": VERSION_LABELS_AR.get(v.version_code, v.version_code),
                "is_graded": is_graded,
                "total_score": score,
                "total_marks": ex.total_marks,
                "percentage": pct,
                "section1_earned": round(sec1_earned, 2),
                "section1_total": ex.section1_total_marks,
                "section2_earned": round(sec2_earned, 2),
                "section2_total": ex.section2_total_marks,
                "correct_cnt": sh.correct_cnt,
                "wrong_cnt": sh.wrong_cnt,
                "scanned_at": sh.scanned_at.isoformat() if sh.scanned_at else None,
            }
        )

    return {
        "institution_name": ctx.institution.name,
        "student": {
            "id": student.id,
            "student_code": student.student_code,
            "full_name": student.full_name,
            "academic_unit_name": student.academic_unit.name if student.academic_unit else "",
        },
        "results": results,
    }


# ============================================================
# EXTERNAL SERVER SYNC READINESS LAYER (Req 6)
# ============================================================
@router.get("/api/external-sync/status")
def get_external_sync_status(ctx: TenantContext = Depends(require_permission("manage_backups"))):
    inst = ctx.institution
    pending = ctx.db.query(SyncOutbox).filter(SyncOutbox.status == "PENDING").count()
    pushed = ctx.db.query(SyncOutbox).filter(SyncOutbox.status == "PUSHED").count()
    return {
        "tenant_username": ctx.tenant_username,
        "local_db_file": f"tenant_{ctx.tenant_username}.db",
        "external_sync_url": inst.external_sync_url or "",
        "external_sync_enabled": inst.external_sync_enabled,
        "has_api_key": bool(inst.external_sync_api_key),
        "last_external_sync_at": inst.last_external_sync_at.isoformat() if inst.last_external_sync_at else None,
        "pending_outbox_count": pending,
        "pushed_outbox_count": pushed,
    }


@router.put("/api/external-sync/config")
def update_external_sync_config(
    payload: ExternalSyncConfigUpdate,
    ctx: TenantContext = Depends(require_permission("manage_backups")),
):
    inst = ctx.institution
    inst.external_sync_url = (payload.external_sync_url or "").strip() or None
    if payload.external_sync_api_key is not None:
        inst.external_sync_api_key = payload.external_sync_api_key.strip() or None
    inst.external_sync_enabled = payload.external_sync_enabled
    ctx.db.commit()
    return {"message": "تم حفظ إعدادات الربط مع السيرفر الخارجي بنجاح"}


@router.get("/api/external-sync/snapshot")
def export_portable_sync_snapshot(ctx: TenantContext = Depends(require_permission("manage_backups"))):
    """Export a provider-agnostic JSON snapshot of this institution's local DB ready for any future remote server."""
    db = ctx.db
    inst = ctx.institution
    snapshot = {
        "schema_version": "SEAS_SYNC_V2.0",
        "exported_at": datetime.now(timezone.utc).isoformat(),
        "tenant_username": ctx.tenant_username,
        "institution": {
            "name": inst.name,
            "institution_type": inst.institution_type,
            "director_name": inst.director_name,
            "city": inst.city,
            "academic_year": inst.academic_year,
        },
        "counts": {
            "academic_units": db.query(AcademicUnit).count(),
            "subjects": db.query(Subject).count(),
            "students": db.query(Student).count(),
            "exams": db.query(Exam).count(),
            "graded_sheets": db.query(AnswerSheet).filter(AnswerSheet.scanned_at.isnot(None)).count(),
        },
        "outbox_events": [
            {
                "id": o.id,
                "entity_type": o.entity_type,
                "entity_id": o.entity_id,
                "action": o.action,
                "status": o.status,
                "payload": json.loads(o.payload_json),
                "created_at": o.created_at.isoformat(),
            }
            for o in db.query(SyncOutbox).order_by(SyncOutbox.created_at.asc()).all()
        ],
    }
    return Response(
        content=json.dumps(snapshot, ensure_ascii=False, indent=2).encode("utf-8"),
        media_type="application/json",
        headers={"Content-Disposition": f'attachment; filename="seas_sync_snapshot_{ctx.tenant_username}.json"'},
    )


@router.post("/api/external-sync/push")
def push_to_external_server(ctx: TenantContext = Depends(require_permission("manage_backups"))):
    """Push pending local outbox events to the configured external REST endpoint (provider-agnostic)."""
    inst = ctx.institution
    if not inst.external_sync_url:
        raise HTTPException(status_code=400, detail="لم يتم تحديد عنوان السيرفر الخارجي بعد في الإعدادات")

    pending_rows = ctx.db.query(SyncOutbox).filter(SyncOutbox.status == "PENDING").all()
    if not pending_rows:
        return {"pushed_count": 0, "message": "لا توجد سجلات معلّقة للمزامنة حالياً"}

    payload = {
        "tenant_username": ctx.tenant_username,
        "events": [
            {
                "id": r.id,
                "entity_type": r.entity_type,
                "entity_id": r.entity_id,
                "action": r.action,
                "payload": json.loads(r.payload_json),
                "created_at": r.created_at.isoformat(),
            }
            for r in pending_rows
        ],
    }
    req = urllib.request.Request(
        inst.external_sync_url,
        data=json.dumps(payload, ensure_ascii=False).encode("utf-8"),
        headers={
            "Content-Type": "application/json",
            **({"Authorization": f"Bearer {inst.external_sync_api_key}"} if inst.external_sync_api_key else {}),
        },
        method="POST",
    )
    try:
        with urllib.request.urlopen(req, timeout=10) as resp:
            if resp.status >= 400:
                raise HTTPException(status_code=502, detail=f"رفض السيرفر الخارجي الحزمة (HTTP {resp.status})")
    except HTTPException:
        raise
    except Exception as exc:
        raise HTTPException(status_code=502, detail=f"تعذر الاتصال بالسيرفر الخارجي حالياً (بقيت السجلات محفوظة محلياً): {exc}")

    now = datetime.now(timezone.utc)
    for r in pending_rows:
        r.status = "PUSHED"
        r.pushed_at = now
    inst.last_external_sync_at = now
    ctx.db.commit()
    return {"pushed_count": len(pending_rows), "message": f"تمت مزامنة {len(pending_rows)} سجل مع السيرفر الخارجي بنجاح"}
