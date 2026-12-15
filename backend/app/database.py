"""
Multi-Tenant Local Database Manager (Req 1 & Req 6).

Architecture:
- Central Registry DB (`registry.db`): maps each institution's unique `username` (no email!)
  to its own isolated Local SQLite database file (`tenants/tenant_<username>.db`).
- Every institution owns a completely independent local database, while remaining
  decoupled and ready for future external server synchronization.
"""
import re
import uuid
from datetime import datetime, timezone
from pathlib import Path
from threading import RLock
from typing import Dict, Generator, Optional, Tuple

from sqlalchemy import Boolean, Column, DateTime, String, create_engine, event
from sqlalchemy.engine import Engine
from sqlalchemy.orm import Session, declarative_base, sessionmaker

from app.config import settings

RegistryBase = declarative_base()
Base = declarative_base()  # Per-tenant schema base


def _uuid() -> str:
    return str(uuid.uuid4())


def _now() -> datetime:
    return datetime.now(timezone.utc)


class TenantRegistry(RegistryBase):
    """Master registry mapping each institution's unique username to its isolated local DB."""
    __tablename__ = "tenant_registry"

    id = Column(String(36), primary_key=True, default=_uuid)
    institution_username = Column(String(64), unique=True, nullable=False, index=True)
    display_name = Column(String(200), nullable=False)
    institution_type = Column(String(20), nullable=False, default="SCHOOL")
    db_filename = Column(String(255), unique=True, nullable=False)
    is_active = Column(Boolean, default=True, nullable=False)
    created_at = Column(DateTime(timezone=True), default=_now, nullable=False)


def _make_sqlite_engine(db_path: Path) -> Engine:
    db_path.parent.mkdir(parents=True, exist_ok=True)
    eng = create_engine(
        f"sqlite:///{db_path.as_posix()}",
        connect_args={"check_same_thread": False},
        pool_pre_ping=True,
        future=True,
    )

    @event.listens_for(eng, "connect")
    def _set_sqlite_pragma(dbapi_connection, _connection_record):
        cursor = dbapi_connection.cursor()
        cursor.execute("PRAGMA foreign_keys=ON;")
        cursor.execute("PRAGMA journal_mode=WAL;")
        cursor.close()

    return eng


_lock = RLock()
_registry_engine: Optional[Engine] = None
_RegistrySessionLocal: Optional[sessionmaker] = None
_tenant_engines: Dict[str, Tuple[Engine, sessionmaker, Path]] = {}


def get_registry_session() -> Session:
    global _registry_engine, _RegistrySessionLocal
    with _lock:
        if _registry_engine is None:
            reg_path = Path(settings.registry_db_path)
            _registry_engine = _make_sqlite_engine(reg_path)
            RegistryBase.metadata.create_all(bind=_registry_engine)
            _RegistrySessionLocal = sessionmaker(
                autocommit=False, autoflush=False, bind=_registry_engine, future=True
            )
    return _RegistrySessionLocal()


def get_registry_db() -> Generator[Session, None, None]:
    db = get_registry_session()
    try:
        yield db
    finally:
        db.close()


def sanitize_tenant_username(raw: str) -> str:
    cleaned = re.sub(r"[^a-zA-Z0-9_\-]", "", (raw or "").strip().lower())
    if len(cleaned) < 3 or len(cleaned) > 48:
        raise ValueError("اسم مستخدم المؤسسة يجب أن يتكون من 3 إلى 48 حرفاً إنجليزياً أو أرقاماً بدون مسافات")
    return cleaned


def get_tenant_db_path(db_filename: str) -> Path:
    return Path(settings.tenants_dir) / db_filename


def get_tenant_engine_and_session(tenant_username: str) -> Tuple[Engine, sessionmaker, Path]:
    """Retrieve (and lazily initialize) the isolated local SQLite engine for a tenant."""
    uname = tenant_username.strip().lower()
    with _lock:
        if uname in _tenant_engines:
            return _tenant_engines[uname]

        reg = get_registry_session()
        try:
            entry = (
                reg.query(TenantRegistry)
                .filter(TenantRegistry.institution_username == uname, TenantRegistry.is_active == True)  # noqa: E712
                .first()
            )
            if not entry:
                raise KeyError(f"المؤسسة ({uname}) غير مسجّلة في النظام")
            db_path = get_tenant_db_path(entry.db_filename)
        finally:
            reg.close()

        from app import models  # noqa: F401
        eng = _make_sqlite_engine(db_path)
        Base.metadata.create_all(bind=eng)
        sess_factory = sessionmaker(autocommit=False, autoflush=False, bind=eng, future=True)
        _tenant_engines[uname] = (eng, sess_factory, db_path)
        return _tenant_engines[uname]


def open_tenant_session(tenant_username: str) -> Session:
    _, sess_factory, _ = get_tenant_engine_and_session(tenant_username)
    return sess_factory()


def dispose_tenant_engine(tenant_username: str) -> None:
    uname = tenant_username.strip().lower()
    with _lock:
        item = _tenant_engines.pop(uname, None)
        if item:
            item[0].dispose()


def reset_all_engines_for_tests() -> None:
    global _registry_engine, _RegistrySessionLocal
    with _lock:
        for eng, _, _ in _tenant_engines.values():
            eng.dispose()
        _tenant_engines.clear()
        if _registry_engine is not None:
            _registry_engine.dispose()
            _registry_engine = None
            _RegistrySessionLocal = None


def init_registry() -> None:
    db = get_registry_session()
    db.close()
