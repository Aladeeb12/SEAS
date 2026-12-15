"""
Multi-Tenant Authentication (Username-Only, No Email) & Dynamic Fine-Grained RBAC (Req 1, 3, 4).
"""
import base64
import hashlib
import hmac
import json
import secrets
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone
from typing import Callable, Dict, Generator, List, Optional

import jwt
from fastapi import Depends, HTTPException, status
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer
from sqlalchemy.orm import Session

from app.config import settings
from app.database import open_tenant_session
from app.models import Institution, User

bearer_scheme = HTTPBearer(auto_error=False)
PBKDF2_ITERATIONS = 200_000

# Complete catalog of dynamic fine-grained permissions controllable by Institution Admin
PERMISSION_CATALOG: List[Dict[str, str]] = [
    {"key": "manage_hierarchy", "label": "إدارة الهيكل الأكاديمي والمواد"},
    {"key": "manage_students", "label": "إدارة الطلاب والاستيراد من Excel"},
    {"key": "manage_teachers", "label": "إدارة المدرسين والربط بالمواد والشعب"},
    {"key": "manage_users", "label": "إدارة حسابات المستخدمين والصلاحيات"},
    {"key": "upload_questions", "label": "رفع وإدارة بنك الأسئلة"},
    {"key": "create_exams", "label": "إنشاء الاختبارات وتوليد النماذج وطباعة PDF"},
    {"key": "scan_sheets", "label": "تصوير ورفع أوراق الإجابة (OMR)"},
    {"key": "grade_override", "label": "مراجعة واعتماد التنبيهات اليدوية (مزدوج/فارغ)"},
    {"key": "view_results", "label": "الاطلاع على نتائج الطلاب وتصدير التقارير"},
    {"key": "view_own_results", "label": "الاطلاع على نتيجة الطالب (بوابة الطالب/ولي الأمر)"},
    {"key": "manage_backups", "label": "النسخ الاحتياطي والمزامنة مع السيرفر الخارجي"},
]

ALL_PERMISSION_KEYS = [p["key"] for p in PERMISSION_CATALOG]


def default_permissions_for_role(role: str) -> Dict[str, bool]:
    base = {k: False for k in ALL_PERMISSION_KEYS}
    if role == "ADMIN":
        return {k: True for k in ALL_PERMISSION_KEYS}
    if role == "TEACHER":
        base["upload_questions"] = True
        base["create_exams"] = True
        base["scan_sheets"] = True
        base["grade_override"] = True
        base["view_results"] = True
        return base
    if role == "GRADER":
        # المصحح: دوره محصور فقط في تصوير أوراق الإجابة ورفعها
        base["scan_sheets"] = True
        return base
    if role == "STUDENT_PARENT":
        # الطالب / ولي الأمر: قراءة فقط لاستعراض نتيجة الطالب
        base["view_own_results"] = True
        return base
    return base


def get_user_permissions(user: User) -> Dict[str, bool]:
    if user.role == "ADMIN":
        return {k: True for k in ALL_PERMISSION_KEYS}
    defaults = default_permissions_for_role(user.role)
    try:
        saved = json.loads(user.permissions_json or "{}")
        if isinstance(saved, dict):
            for k in ALL_PERMISSION_KEYS:
                if k in saved:
                    defaults[k] = bool(saved[k])
    except Exception:
        pass
    return defaults


def hash_password(password: str) -> str:
    salt = secrets.token_bytes(16)
    dk = hashlib.pbkdf2_hmac("sha256", password.encode("utf-8"), salt, PBKDF2_ITERATIONS)
    return f"pbkdf2_sha256${PBKDF2_ITERATIONS}${base64.b64encode(salt).decode()}${base64.b64encode(dk).decode()}"


def verify_password(password: str, stored_hash: str) -> bool:
    try:
        scheme, iter_str, salt_b64, dk_b64 = stored_hash.split("$", 3)
        if scheme != "pbkdf2_sha256":
            return False
        iterations = int(iter_str)
        salt = base64.b64decode(salt_b64)
        expected = base64.b64decode(dk_b64)
        computed = hashlib.pbkdf2_hmac("sha256", password.encode("utf-8"), salt, iterations)
        return hmac.compare_digest(computed, expected)
    except Exception:
        return False


def create_access_token(user: User, tenant_username: str) -> str:
    now = datetime.now(timezone.utc)
    payload = {
        "sub": user.id,
        "tenant": tenant_username,
        "username": user.username,
        "role": user.role,
        "institution_id": user.institution_id,
        "iat": now,
        "exp": now + timedelta(minutes=settings.access_token_expire_minutes),
    }
    return jwt.encode(payload, settings.secret_key, algorithm=settings.jwt_algorithm)


def decode_token(token: str) -> dict:
    try:
        return jwt.decode(token, settings.secret_key, algorithms=[settings.jwt_algorithm])
    except jwt.ExpiredSignatureError:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="انتهت صلاحية الجلسة، يرجى تسجيل الدخول مجدداً",
        )
    except jwt.InvalidTokenError:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="رمز المصادقة غير صالح",
        )


@dataclass
class TenantContext:
    tenant_username: str
    db: Session
    user: User
    institution: Institution
    permissions: Dict[str, bool]


def get_tenant_context(
    credentials: Optional[HTTPAuthorizationCredentials] = Depends(bearer_scheme),
) -> Generator[TenantContext, None, None]:
    """Resolve the institution's isolated local SQLite DB + authenticated user from JWT."""
    if not credentials or not credentials.credentials:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="يرجى تسجيل الدخول للوصول إلى هذا المورد",
        )
    payload = decode_token(credentials.credentials)
    tenant_username = payload.get("tenant")
    if not tenant_username:
        raise HTTPException(status_code=status.HTTP_401_UNAUTHORIZED, detail="رمز المؤسسة مفقود في الجلسة")

    try:
        db = open_tenant_session(tenant_username)
    except KeyError:
        raise HTTPException(status_code=status.HTTP_401_UNAUTHORIZED, detail="المؤسسة غير موجودة أو غير مفعّلة")

    try:
        user = db.query(User).filter(User.id == payload.get("sub")).first()
        if not user or not user.is_active:
            raise HTTPException(status_code=status.HTTP_401_UNAUTHORIZED, detail="الحساب غير موجود أو معطّل")
        inst = db.query(Institution).filter(Institution.id == user.institution_id).first()
        if not inst:
            raise HTTPException(status_code=status.HTTP_401_UNAUTHORIZED, detail="ملف المؤسسة غير موجود")
        perms = get_user_permissions(user)
        yield TenantContext(
            tenant_username=tenant_username,
            db=db,
            user=user,
            institution=inst,
            permissions=perms,
        )
    finally:
        db.close()


def require_permission(*perm_keys: str, allow_incomplete_profile: bool = False) -> Callable:
    """Enforce dynamic fine-grained RBAC permissions + mandatory institution profile completion."""
    def _checker(ctx: TenantContext = Depends(get_tenant_context)) -> TenantContext:
        if not allow_incomplete_profile and not ctx.institution.profile_completed:
            raise HTTPException(
                status_code=status.HTTP_428_PRECONDITION_REQUIRED,
                detail="يجب إكمال ملف بيانات المؤسسة أولاً قبل استخدام النظام",
            )
        if ctx.user.role == "ADMIN":
            return ctx
        if any(ctx.permissions.get(k, False) for k in perm_keys):
            return ctx
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="لا تملك الصلاحية المطلوبة لتنفيذ هذا الإجراء (راجع مدير المؤسسة)",
        )

    return _checker


def require_admin(allow_incomplete_profile: bool = False) -> Callable:
    def _checker(ctx: TenantContext = Depends(get_tenant_context)) -> TenantContext:
        if not allow_incomplete_profile and not ctx.institution.profile_completed:
            raise HTTPException(
                status_code=status.HTTP_428_PRECONDITION_REQUIRED,
                detail="يجب إكمال ملف بيانات المؤسسة أولاً قبل استخدام النظام",
            )
        if ctx.user.role != "ADMIN":
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail="هذا الإجراء متاح لمدير النظام في المؤسسة فقط",
            )
        return ctx

    return _checker
