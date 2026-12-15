"""Multi-Tenant Auth (Username-Only, No Email), Tenant Provisioning, and Dynamic RBAC Users (Req 1, 3, 4)."""
import json
from typing import List

from fastapi import APIRouter, Depends, HTTPException, status

from app.auth import (
    PERMISSION_CATALOG,
    TenantContext,
    create_access_token,
    default_permissions_for_role,
    get_tenant_context,
    get_user_permissions,
    hash_password,
    require_admin,
    require_permission,
    verify_password,
)
from app.database import TenantRegistry, get_registry_session, open_tenant_session
from app.models import Institution, Student, User
from app.schemas import (
    InstitutionOut,
    LoginRequest,
    TenantPublicInfo,
    TenantRegisterRequest,
    TokenResponse,
    UserCreate,
    UserOut,
    UserUpdate,
)
from app.seed import provision_tenant

router = APIRouter(tags=["Multi-Tenant Auth & RBAC"])


def _serialize_user(u: User) -> UserOut:
    return UserOut(
        id=u.id,
        institution_id=u.institution_id,
        full_name=u.full_name,
        username=u.username,
        role=u.role,
        permissions=get_user_permissions(u),
        linked_student_id=u.linked_student_id,
        linked_student_name=u.linked_student.full_name if u.linked_student else None,
        is_active=u.is_active,
        created_at=u.created_at,
    )


@router.get("/api/tenants/public", response_model=List[TenantPublicInfo])
def list_public_tenants():
    """List registered institution usernames (no sensitive data) to assist local LAN login."""
    reg = get_registry_session()
    try:
        rows = (
            reg.query(TenantRegistry)
            .filter(TenantRegistry.is_active == True)  # noqa: E712
            .order_by(TenantRegistry.created_at.asc())
            .all()
        )
        return [
            TenantPublicInfo(
                institution_username=r.institution_username,
                display_name=r.display_name,
                institution_type=r.institution_type,
            )
            for r in rows
        ]
    finally:
        reg.close()


@router.post("/api/tenants/register", response_model=TokenResponse, status_code=status.HTTP_201_CREATED)
def register_new_institution(payload: TenantRegisterRequest):
    """Provision a brand-new institution with its own isolated local SQLite DB (profile_completed=False)."""
    try:
        uname = provision_tenant(
            institution_username=payload.institution_username,
            display_name=payload.display_name,
            institution_type=payload.institution_type,
            admin_full_name=payload.admin_full_name,
            admin_password=payload.admin_password,
            profile_completed=False,
        )
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc))

    tdb = open_tenant_session(uname)
    try:
        inst = tdb.query(Institution).first()
        admin = tdb.query(User).filter(User.username == uname).first()
        token = create_access_token(admin, uname)
        return TokenResponse(
            access_token=token,
            tenant_username=uname,
            profile_completed=inst.profile_completed,
            institution=InstitutionOut.model_validate(inst),
            user=_serialize_user(admin),
        )
    finally:
        tdb.close()


@router.post("/api/auth/login", response_model=TokenResponse)
def login(payload: LoginRequest):
    """
    Username-only Multi-Tenant Login (NO email!).
    Routes directly to the institution's isolated local SQLite DB via `institution_username`.
    """
    inst_uname = payload.institution_username.strip().lower()
    user_uname = (payload.username or "").strip() or inst_uname

    try:
        tdb = open_tenant_session(inst_uname)
    except KeyError:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail=f"اسم مستخدم المؤسسة ({inst_uname}) غير مسجّل في النظام",
        )

    try:
        user = tdb.query(User).filter(User.username == user_uname).first()
        if not user or not verify_password(payload.password, user.password_hash):
            raise HTTPException(
                status_code=status.HTTP_401_UNAUTHORIZED,
                detail="اسم المستخدم أو كلمة المرور غير صحيحة",
            )
        if not user.is_active:
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail="هذا الحساب معطّل من قبل مدير المؤسسة",
            )
        inst = tdb.query(Institution).filter(Institution.id == user.institution_id).first()
        if user.role == "STUDENT_PARENT" and not inst.enable_student_portal:
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail="بوابة الطالب وولي الأمر غير مفعّلة في هذه المؤسسة",
            )
        token = create_access_token(user, inst_uname)
        return TokenResponse(
            access_token=token,
            tenant_username=inst_uname,
            profile_completed=inst.profile_completed,
            institution=InstitutionOut.model_validate(inst),
            user=_serialize_user(user),
        )
    finally:
        tdb.close()


@router.get("/api/auth/me")
def get_me(ctx: TenantContext = Depends(get_tenant_context)):
    return {
        "tenant_username": ctx.tenant_username,
        "profile_completed": ctx.institution.profile_completed,
        "institution": InstitutionOut.model_validate(ctx.institution),
        "user": _serialize_user(ctx.user),
    }


@router.get("/api/permissions/catalog")
def get_permissions_catalog(ctx: TenantContext = Depends(get_tenant_context)):
    return {
        "permissions": PERMISSION_CATALOG,
        "role_defaults": {
            "ADMIN": default_permissions_for_role("ADMIN"),
            "TEACHER": default_permissions_for_role("TEACHER"),
            "GRADER": default_permissions_for_role("GRADER"),
            "STUDENT_PARENT": default_permissions_for_role("STUDENT_PARENT"),
        },
    }


@router.get("/api/users", response_model=List[UserOut])
def list_users(ctx: TenantContext = Depends(require_permission("manage_users"))):
    users = ctx.db.query(User).order_by(User.created_at.desc()).all()
    return [_serialize_user(u) for u in users]


@router.post("/api/users", response_model=UserOut, status_code=status.HTTP_201_CREATED)
def create_user(
    payload: UserCreate,
    ctx: TenantContext = Depends(require_admin()),
):
    uname = payload.username.strip()
    if ctx.db.query(User).filter(User.username == uname).first():
        raise HTTPException(status_code=400, detail="اسم المستخدم مسجّل مسبقاً داخل المؤسسة")

    if payload.role == "STUDENT_PARENT":
        if not payload.linked_student_id:
            raise HTTPException(status_code=400, detail="يجب ربط حساب الطالب/ولي الأمر بسجل طالب محدد")
        st = ctx.db.query(Student).filter(Student.id == payload.linked_student_id).first()
        if not st:
            raise HTTPException(status_code=404, detail="الطالب المحدد غير موجود")

    perms = default_permissions_for_role(payload.role)
    if payload.permissions and payload.role != "ADMIN":
        for k, v in payload.permissions.items():
            if k in perms:
                perms[k] = bool(v)

    user = User(
        institution_id=ctx.institution.id,
        full_name=payload.full_name.strip(),
        username=uname,
        password_hash=hash_password(payload.password),
        role=payload.role,
        permissions_json=json.dumps(perms),
        linked_student_id=payload.linked_student_id if payload.role == "STUDENT_PARENT" else None,
        is_active=True,
    )
    ctx.db.add(user)
    ctx.db.commit()
    ctx.db.refresh(user)
    return _serialize_user(user)


@router.patch("/api/users/{user_id}", response_model=UserOut)
def update_user(
    user_id: str,
    payload: UserUpdate,
    ctx: TenantContext = Depends(require_admin()),
):
    user = ctx.db.query(User).filter(User.id == user_id).first()
    if not user:
        raise HTTPException(status_code=404, detail="المستخدم غير موجود")

    if payload.full_name is not None:
        user.full_name = payload.full_name.strip()
    if payload.password is not None:
        user.password_hash = hash_password(payload.password)
    if payload.role is not None:
        if user.id == ctx.user.id and payload.role != "ADMIN":
            raise HTTPException(status_code=400, detail="لا يمكن تخفيض صلاحية حساب المدير الحالي")
        user.role = payload.role
        if payload.permissions is None:
            user.permissions_json = json.dumps(default_permissions_for_role(payload.role))
    if payload.permissions is not None and user.role != "ADMIN":
        current = get_user_permissions(user)
        for k, v in payload.permissions.items():
            if k in current:
                current[k] = bool(v)
        user.permissions_json = json.dumps(current)
    if payload.linked_student_id is not None:
        user.linked_student_id = payload.linked_student_id or None
    if payload.is_active is not None:
        if user.id == ctx.user.id and not payload.is_active:
            raise HTTPException(status_code=400, detail="لا يمكن تعطيل حسابك الحالي")
        user.is_active = payload.is_active

    ctx.db.commit()
    ctx.db.refresh(user)
    return _serialize_user(user)


@router.delete("/api/users/{user_id}", status_code=status.HTTP_204_NO_CONTENT)
def delete_user(
    user_id: str,
    ctx: TenantContext = Depends(require_admin()),
):
    if user_id == ctx.user.id:
        raise HTTPException(status_code=400, detail="لا يمكن حذف الحساب المسجل به حالياً")
    user = ctx.db.query(User).filter(User.id == user_id).first()
    if not user:
        raise HTTPException(status_code=404, detail="المستخدم غير موجود")
    ctx.db.delete(user)
    ctx.db.commit()
