"""Teachers Management, Relational Subject/Section Assignments, and Excel Bulk Import (Req 2)."""
import json
from typing import List

from fastapi import APIRouter, Depends, File, HTTPException, UploadFile, status
from fastapi.responses import Response

from app.auth import (
    TenantContext,
    default_permissions_for_role,
    get_user_permissions,
    hash_password,
    require_permission,
)
from app.models import AcademicUnit, Subject, TeacherAssignment, User
from app.schemas import (
    AssignmentItem,
    ImportResult,
    TeacherAssignmentOut,
    TeacherCreateRequest,
    TeacherOut,
)
from app.services.import_service import generate_teachers_template, import_teachers_file

router = APIRouter(prefix="/api/teachers", tags=["Teachers & Relations"])


def _serialize_teacher(u: User) -> TeacherOut:
    return TeacherOut(
        id=u.id,
        full_name=u.full_name,
        username=u.username,
        is_active=u.is_active,
        permissions=get_user_permissions(u),
        assignments=[
            TeacherAssignmentOut(
                id=a.id,
                subject_id=a.subject_id,
                subject_name=a.subject.name if a.subject else "",
                academic_unit_id=a.academic_unit_id,
                academic_unit_name=a.academic_unit.name if a.academic_unit else "",
            )
            for a in u.teacher_assignments
        ],
    )


@router.get("", response_model=List[TeacherOut])
def list_teachers(ctx: TenantContext = Depends(require_permission("manage_teachers", "manage_users"))):
    teachers = ctx.db.query(User).filter(User.role == "TEACHER").order_by(User.full_name.asc()).all()
    return [_serialize_teacher(t) for t in teachers]


@router.post("", response_model=TeacherOut, status_code=status.HTTP_201_CREATED)
def create_teacher_with_assignments(
    payload: TeacherCreateRequest,
    ctx: TenantContext = Depends(require_permission("manage_teachers")),
):
    uname = payload.username.strip()
    if ctx.db.query(User).filter(User.username == uname).first():
        raise HTTPException(status_code=400, detail=f"اسم المستخدم ({uname}) مستخدم مسبقاً")

    perms = default_permissions_for_role("TEACHER")
    if payload.permissions:
        for k, v in payload.permissions.items():
            if k in perms:
                perms[k] = bool(v)

    teacher = User(
        institution_id=ctx.institution.id,
        full_name=payload.full_name.strip(),
        username=uname,
        password_hash=hash_password(payload.password),
        role="TEACHER",
        permissions_json=json.dumps(perms),
        is_active=True,
    )
    ctx.db.add(teacher)
    ctx.db.flush()

    seen = set()
    for a in payload.assignments:
        pair = (a.subject_id, a.academic_unit_id)
        if pair in seen:
            continue
        seen.add(pair)
        ctx.db.add(
            TeacherAssignment(
                teacher_id=teacher.id,
                subject_id=a.subject_id,
                academic_unit_id=a.academic_unit_id,
            )
        )

    ctx.db.commit()
    ctx.db.refresh(teacher)
    return _serialize_teacher(teacher)


@router.post("/{teacher_id}/assignments", response_model=TeacherOut)
def add_teacher_assignment(
    teacher_id: str,
    payload: AssignmentItem,
    ctx: TenantContext = Depends(require_permission("manage_teachers")),
):
    teacher = ctx.db.query(User).filter(User.id == teacher_id, User.role == "TEACHER").first()
    if not teacher:
        raise HTTPException(status_code=404, detail="المعلم غير موجود")
    if not ctx.db.query(Subject).filter(Subject.id == payload.subject_id).first():
        raise HTTPException(status_code=404, detail="المادة غير موجودة")
    if not ctx.db.query(AcademicUnit).filter(AcademicUnit.id == payload.academic_unit_id).first():
        raise HTTPException(status_code=404, detail="الشعبة/المجموعة غير موجودة")

    exists = (
        ctx.db.query(TeacherAssignment)
        .filter(
            TeacherAssignment.teacher_id == teacher.id,
            TeacherAssignment.subject_id == payload.subject_id,
            TeacherAssignment.academic_unit_id == payload.academic_unit_id,
        )
        .first()
    )
    if not exists:
        ctx.db.add(
            TeacherAssignment(
                teacher_id=teacher.id,
                subject_id=payload.subject_id,
                academic_unit_id=payload.academic_unit_id,
            )
        )
        ctx.db.commit()
    ctx.db.refresh(teacher)
    return _serialize_teacher(teacher)


@router.delete("/assignments/{assignment_id}", status_code=status.HTTP_204_NO_CONTENT)
def remove_teacher_assignment(
    assignment_id: str,
    ctx: TenantContext = Depends(require_permission("manage_teachers")),
):
    row = ctx.db.query(TeacherAssignment).filter(TeacherAssignment.id == assignment_id).first()
    if not row:
        raise HTTPException(status_code=404, detail="الربط غير موجود")
    ctx.db.delete(row)
    ctx.db.commit()


@router.get("/template")
def download_teachers_template():
    data = generate_teachers_template()
    return Response(
        content=data,
        media_type="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
        headers={"Content-Disposition": 'attachment; filename="seas_teachers_template.xlsx"'},
    )


@router.post("/import", response_model=ImportResult)
async def import_teachers_excel(
    file: UploadFile = File(...),
    ctx: TenantContext = Depends(require_permission("manage_teachers")),
):
    content = await file.read()
    imported, skipped, errors = import_teachers_file(
        ctx.db,
        ctx.institution.id,
        file.filename or "teachers.xlsx",
        content,
    )
    return ImportResult(imported_count=imported, skipped_count=skipped, errors=errors)
