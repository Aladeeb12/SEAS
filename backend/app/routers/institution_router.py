"""Institution Mandatory Onboarding Profile, Academic Hierarchy, Subjects & Stats (Req 1, 2)."""
from typing import List, Optional

from fastapi import APIRouter, Depends, HTTPException, Query, status

from app.auth import TenantContext, get_tenant_context, require_admin, require_permission
from app.database import TenantRegistry, get_registry_session
from app.models import (
    AcademicUnit,
    AnswerSheet,
    Exam,
    Question,
    Student,
    Subject,
    SyncOutbox,
    TeacherAssignment,
    User,
)
from app.schemas import (
    AcademicUnitCreate,
    AcademicUnitOut,
    AcademicUnitUpdate,
    DashboardStats,
    InstitutionOut,
    InstitutionProfileUpdate,
    SubjectCreate,
    SubjectOut,
)

router = APIRouter(tags=["Institution & Hierarchy"])


@router.get("/api/dashboard/stats", response_model=DashboardStats)
def get_dashboard_stats(ctx: TenantContext = Depends(get_tenant_context)):
    db = ctx.db
    inst = ctx.institution
    return DashboardStats(
        institution_username=ctx.tenant_username,
        institution_name=inst.name,
        institution_type=inst.institution_type,
        profile_completed=inst.profile_completed,
        academic_units_count=db.query(AcademicUnit).count(),
        subjects_count=db.query(Subject).count(),
        teachers_count=db.query(User).filter(User.role == "TEACHER").count(),
        students_count=db.query(Student).count(),
        questions_count=db.query(Question).count(),
        exams_count=db.query(Exam).count(),
        answer_sheets_count=db.query(AnswerSheet).count(),
        graded_sheets_count=db.query(AnswerSheet).filter(AnswerSheet.scanned_at.isnot(None)).count(),
        pending_external_sync=db.query(SyncOutbox).filter(SyncOutbox.status == "PENDING").count(),
        db_file=f"tenant_{ctx.tenant_username}.db",
        lan_status="قاعدة بيانات محلية مستقلة (Offline-First)",
    )


@router.get("/api/institution", response_model=InstitutionOut)
def get_institution(ctx: TenantContext = Depends(get_tenant_context)):
    return InstitutionOut.model_validate(ctx.institution)


@router.put("/api/institution/profile", response_model=InstitutionOut)
def complete_or_update_institution_profile(
    payload: InstitutionProfileUpdate,
    ctx: TenantContext = Depends(require_admin(allow_incomplete_profile=True)),
):
    """Mandatory onboarding profile setup & ongoing updates for the institution."""
    inst = ctx.institution
    inst.name = payload.name.strip()
    inst.institution_type = payload.institution_type
    inst.director_name = payload.director_name.strip()
    inst.phone = payload.phone.strip()
    inst.city = payload.city.strip()
    inst.address = payload.address.strip()
    inst.academic_year = payload.academic_year.strip()
    inst.enable_student_portal = payload.enable_student_portal
    inst.logo_url = payload.logo_url
    inst.profile_completed = True
    ctx.db.commit()
    ctx.db.refresh(inst)

    # Mirror updated display name & type into master tenant registry
    reg = get_registry_session()
    try:
        entry = (
            reg.query(TenantRegistry)
            .filter(TenantRegistry.institution_username == ctx.tenant_username)
            .first()
        )
        if entry:
            entry.display_name = inst.name
            entry.institution_type = inst.institution_type
            reg.commit()
    finally:
        reg.close()

    return InstitutionOut.model_validate(inst)


@router.get("/api/academic-units", response_model=List[AcademicUnitOut])
def list_academic_units(
    unit_level: Optional[str] = Query(None),
    assigned_only: bool = Query(False),
    ctx: TenantContext = Depends(get_tenant_context),
):
    q = ctx.db.query(AcademicUnit)
    if unit_level:
        q = q.filter(AcademicUnit.unit_level == unit_level)
    if assigned_only and ctx.user.role == "TEACHER":
        assigned_ids = [
            uid
            for (uid,) in ctx.db.query(TeacherAssignment.academic_unit_id)
            .filter(TeacherAssignment.teacher_id == ctx.user.id)
            .distinct()
            .all()
        ]
        if assigned_ids:
            q = q.filter(AcademicUnit.id.in_(assigned_ids))

    units = q.order_by(AcademicUnit.created_at.asc()).all()
    return [
        AcademicUnitOut(
            id=u.id,
            institution_id=u.institution_id,
            parent_unit_id=u.parent_unit_id,
            name=u.name,
            unit_level=u.unit_level,
            student_count=len(u.students),
            subject_count=len(u.subjects),
        )
        for u in units
    ]


@router.post("/api/academic-units", response_model=AcademicUnitOut, status_code=status.HTTP_201_CREATED)
def create_academic_unit(
    payload: AcademicUnitCreate,
    ctx: TenantContext = Depends(require_permission("manage_hierarchy")),
):
    if payload.parent_unit_id:
        parent = ctx.db.query(AcademicUnit).filter(AcademicUnit.id == payload.parent_unit_id).first()
        if not parent:
            raise HTTPException(status_code=404, detail="الوحدة الأكاديمية الأب غير موجودة")

    unit = AcademicUnit(
        institution_id=ctx.institution.id,
        parent_unit_id=payload.parent_unit_id,
        name=payload.name.strip(),
        unit_level=payload.unit_level,
    )
    ctx.db.add(unit)
    ctx.db.commit()
    ctx.db.refresh(unit)
    return AcademicUnitOut(
        id=unit.id,
        institution_id=unit.institution_id,
        parent_unit_id=unit.parent_unit_id,
        name=unit.name,
        unit_level=unit.unit_level,
        student_count=0,
        subject_count=0,
    )


@router.patch("/api/academic-units/{unit_id}", response_model=AcademicUnitOut)
def update_academic_unit(
    unit_id: str,
    payload: AcademicUnitUpdate,
    ctx: TenantContext = Depends(require_permission("manage_hierarchy")),
):
    unit = ctx.db.query(AcademicUnit).filter(AcademicUnit.id == unit_id).first()
    if not unit:
        raise HTTPException(status_code=404, detail="الوحدة الأكاديمية غير موجودة")
    unit.name = payload.name.strip()
    ctx.db.commit()
    ctx.db.refresh(unit)
    return AcademicUnitOut(
        id=unit.id,
        institution_id=unit.institution_id,
        parent_unit_id=unit.parent_unit_id,
        name=unit.name,
        unit_level=unit.unit_level,
        student_count=len(unit.students),
        subject_count=len(unit.subjects),
    )


@router.delete("/api/academic-units/{unit_id}", status_code=status.HTTP_204_NO_CONTENT)
def delete_academic_unit(
    unit_id: str,
    ctx: TenantContext = Depends(require_permission("manage_hierarchy")),
):
    unit = ctx.db.query(AcademicUnit).filter(AcademicUnit.id == unit_id).first()
    if not unit:
        raise HTTPException(status_code=404, detail="الوحدة الأكاديمية غير موجودة")
    ctx.db.delete(unit)
    ctx.db.commit()


@router.get("/api/subjects", response_model=List[SubjectOut])
def list_subjects(
    academic_unit_id: Optional[str] = Query(None),
    assigned_only: bool = Query(False),
    ctx: TenantContext = Depends(get_tenant_context),
):
    q = ctx.db.query(Subject)
    if academic_unit_id:
        q = q.filter(Subject.academic_unit_id == academic_unit_id)
    if assigned_only and ctx.user.role == "TEACHER":
        assigned_subj_ids = [
            sid
            for (sid,) in ctx.db.query(TeacherAssignment.subject_id)
            .filter(TeacherAssignment.teacher_id == ctx.user.id)
            .distinct()
            .all()
        ]
        if assigned_subj_ids:
            q = q.filter(Subject.id.in_(assigned_subj_ids))

    subjects = q.order_by(Subject.name.asc()).all()
    return [
        SubjectOut(
            id=s.id,
            academic_unit_id=s.academic_unit_id,
            academic_unit_name=s.academic_unit.name if s.academic_unit else None,
            name=s.name,
            code=s.code,
            question_count=len(s.questions),
        )
        for s in subjects
    ]


@router.post("/api/subjects", response_model=SubjectOut, status_code=status.HTTP_201_CREATED)
def create_subject(
    payload: SubjectCreate,
    ctx: TenantContext = Depends(require_permission("manage_hierarchy")),
):
    unit = ctx.db.query(AcademicUnit).filter(AcademicUnit.id == payload.academic_unit_id).first()
    if not unit:
        raise HTTPException(status_code=404, detail="الصف أو المستوى الأكاديمي غير موجود")

    subj = Subject(
        academic_unit_id=unit.id,
        name=payload.name.strip(),
        code=payload.code.strip() if payload.code else None,
    )
    ctx.db.add(subj)
    ctx.db.commit()
    ctx.db.refresh(subj)
    return SubjectOut(
        id=subj.id,
        academic_unit_id=subj.academic_unit_id,
        academic_unit_name=unit.name,
        name=subj.name,
        code=subj.code,
        question_count=0,
    )


@router.delete("/api/subjects/{subject_id}", status_code=status.HTTP_204_NO_CONTENT)
def delete_subject(
    subject_id: str,
    ctx: TenantContext = Depends(require_permission("manage_hierarchy")),
):
    subj = ctx.db.query(Subject).filter(Subject.id == subject_id).first()
    if not subj:
        raise HTTPException(status_code=404, detail="المادة غير موجودة")
    ctx.db.delete(subj)
    ctx.db.commit()
