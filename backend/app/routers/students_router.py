"""Student CRUD, Optional Student/Parent Portal Provisioning, and Excel/CSV Bulk Import (Req 2, 4)."""
import json
from typing import List, Optional

from fastapi import APIRouter, Depends, File, Form, HTTPException, Query, UploadFile, status
from fastapi.responses import Response

from app.auth import (
    TenantContext,
    default_permissions_for_role,
    hash_password,
    require_permission,
)
from app.models import AcademicUnit, Student, User
from app.schemas import ImportResult, StudentCreate, StudentOut, StudentUpdate
from app.services.import_service import generate_students_template, import_students_file

router = APIRouter(prefix="/api/students", tags=["Students"])


def _serialize_student(db, s: Student) -> StudentOut:
    portal_u = db.query(User).filter(User.linked_student_id == s.id, User.role == "STUDENT_PARENT").first()
    return StudentOut(
        id=s.id,
        academic_unit_id=s.academic_unit_id,
        academic_unit_name=s.academic_unit.name if s.academic_unit else None,
        student_code=s.student_code,
        full_name=s.full_name,
        guardian_phone=s.guardian_phone,
        has_portal_account=portal_u is not None,
        portal_username=portal_u.username if portal_u else None,
        created_at=s.created_at,
    )


@router.get("", response_model=List[StudentOut])
def list_students(
    academic_unit_id: Optional[str] = Query(None),
    search: Optional[str] = Query(None),
    ctx: TenantContext = Depends(require_permission("manage_students", "create_exams", "view_results", "manage_users")),
):
    q = ctx.db.query(Student)
    if academic_unit_id:
        q = q.filter(Student.academic_unit_id == academic_unit_id)
    if search:
        like = f"%{search.strip()}%"
        q = q.filter((Student.full_name.ilike(like)) | (Student.student_code.ilike(like)))

    students = q.order_by(Student.student_code.asc()).all()
    return [_serialize_student(ctx.db, s) for s in students]


@router.post("", response_model=StudentOut, status_code=status.HTTP_201_CREATED)
def create_student(
    payload: StudentCreate,
    ctx: TenantContext = Depends(require_permission("manage_students")),
):
    unit = ctx.db.query(AcademicUnit).filter(AcademicUnit.id == payload.academic_unit_id).first()
    if not unit:
        raise HTTPException(status_code=404, detail="الشعبة أو المجموعة غير موجودة")

    code = payload.student_code.strip()
    if ctx.db.query(Student).filter(Student.student_code == code).first():
        raise HTTPException(status_code=400, detail=f"الرقم المدرسي ({code}) مسجّل لطالب آخر")

    student = Student(
        academic_unit_id=unit.id,
        student_code=code,
        full_name=payload.full_name.strip(),
        guardian_phone=payload.guardian_phone.strip() if payload.guardian_phone else None,
    )
    ctx.db.add(student)
    ctx.db.flush()

    if payload.create_portal_account:
        pwd = (payload.portal_password or "1234").strip()
        if not ctx.db.query(User).filter(User.username == code).first():
            ctx.db.add(
                User(
                    institution_id=ctx.institution.id,
                    full_name=f"الطالب / ولي الأمر: {student.full_name}",
                    username=code,
                    password_hash=hash_password(pwd),
                    role="STUDENT_PARENT",
                    permissions_json=json.dumps(default_permissions_for_role("STUDENT_PARENT")),
                    linked_student_id=student.id,
                    is_active=True,
                )
            )

    ctx.db.commit()
    ctx.db.refresh(student)
    return _serialize_student(ctx.db, student)


@router.patch("/{student_id}", response_model=StudentOut)
def update_student(
    student_id: str,
    payload: StudentUpdate,
    ctx: TenantContext = Depends(require_permission("manage_students")),
):
    student = ctx.db.query(Student).filter(Student.id == student_id).first()
    if not student:
        raise HTTPException(status_code=404, detail="الطالب غير موجود")

    if payload.student_code is not None:
        new_code = payload.student_code.strip()
        conflict = ctx.db.query(Student).filter(Student.student_code == new_code, Student.id != student.id).first()
        if conflict:
            raise HTTPException(status_code=400, detail=f"الرقم المدرسي ({new_code}) مستخدم مسبقاً")
        student.student_code = new_code
    if payload.full_name is not None:
        student.full_name = payload.full_name.strip()
    if payload.academic_unit_id is not None:
        student.academic_unit_id = payload.academic_unit_id
    if payload.guardian_phone is not None:
        student.guardian_phone = payload.guardian_phone.strip() or None

    ctx.db.commit()
    ctx.db.refresh(student)
    return _serialize_student(ctx.db, student)


@router.delete("/{student_id}", status_code=status.HTTP_204_NO_CONTENT)
def delete_student(
    student_id: str,
    ctx: TenantContext = Depends(require_permission("manage_students")),
):
    student = ctx.db.query(Student).filter(Student.id == student_id).first()
    if not student:
        raise HTTPException(status_code=404, detail="الطالب غير موجود")
    ctx.db.delete(student)
    ctx.db.commit()


@router.get("/template")
def download_students_template():
    data = generate_students_template()
    return Response(
        content=data,
        media_type="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
        headers={"Content-Disposition": 'attachment; filename="seas_students_template.xlsx"'},
    )


@router.post("/import", response_model=ImportResult)
async def import_students(
    academic_unit_id: Optional[str] = Form(None),
    file: UploadFile = File(...),
    ctx: TenantContext = Depends(require_permission("manage_students")),
):
    content = await file.read()
    imported, skipped, errors = import_students_file(
        ctx.db,
        ctx.institution.id,
        academic_unit_id or None,
        file.filename or "students.xlsx",
        content,
    )
    return ImportResult(imported_count=imported, skipped_count=skipped, errors=errors)
