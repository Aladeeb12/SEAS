"""Tenant-isolated SQLite online database backup and safe restore service (Req 6 & FR-18)."""
import sqlite3
from datetime import datetime, timezone
from pathlib import Path
from typing import Dict, List

from app.config import BACKUPS_DIR, settings
from app.database import dispose_tenant_engine, get_tenant_engine_and_session


def _tenant_backup_dir(tenant_username: str) -> Path:
    d = BACKUPS_DIR / tenant_username
    d.mkdir(parents=True, exist_ok=True)
    return d


def create_backup(tenant_username: str, label: str = "manual") -> Dict[str, object]:
    _, _, src_path = get_tenant_engine_and_session(tenant_username)
    if not src_path.exists():
        raise FileNotFoundError("ملف قاعدة البيانات المحلية للمؤسسة غير موجود.")

    bdir = _tenant_backup_dir(tenant_username)
    ts = datetime.now(timezone.utc).strftime("%Y%m%d_%H%M%S")
    safe_label = "".join(ch for ch in label if ch.isalnum() or ch in ("-", "_"))[:24] or "manual"
    dest_path = bdir / f"seas_{tenant_username}_{safe_label}_{ts}.db"

    src_conn = sqlite3.connect(str(src_path))
    dst_conn = sqlite3.connect(str(dest_path))
    try:
        src_conn.backup(dst_conn)
    finally:
        dst_conn.close()
        src_conn.close()

    _enforce_retention(tenant_username)

    stat = dest_path.stat()
    return {
        "filename": dest_path.name,
        "size_bytes": stat.st_size,
        "created_at": datetime.fromtimestamp(stat.st_mtime, tz=timezone.utc).isoformat(),
    }


def _enforce_retention(tenant_username: str) -> None:
    bdir = _tenant_backup_dir(tenant_username)
    backups = sorted(bdir.glob("*.db"), key=lambda p: p.stat().st_mtime, reverse=True)
    for old in backups[settings.max_backup_files :]:
        try:
            old.unlink()
        except OSError:
            pass


def list_backups(tenant_username: str) -> List[Dict[str, object]]:
    bdir = _tenant_backup_dir(tenant_username)
    files = sorted(bdir.glob("*.db"), key=lambda p: p.stat().st_mtime, reverse=True)
    return [
        {
            "filename": p.name,
            "size_bytes": p.stat().st_size,
            "created_at": datetime.fromtimestamp(p.stat().st_mtime, tz=timezone.utc).isoformat(),
        }
        for p in files
    ]


def get_backup_path(tenant_username: str, filename: str) -> Path:
    safe_name = Path(filename).name
    target = _tenant_backup_dir(tenant_username) / safe_name
    if not target.exists() or target.suffix != ".db":
        raise FileNotFoundError("ملف النسخة الاحتياطية غير موجود.")
    return target


def restore_backup(tenant_username: str, filename: str) -> Dict[str, str]:
    backup_path = get_backup_path(tenant_username, filename)
    _, _, dst_path = get_tenant_engine_and_session(tenant_username)

    create_backup(tenant_username, label="pre_restore")
    dispose_tenant_engine(tenant_username)

    src_conn = sqlite3.connect(str(backup_path))
    dst_conn = sqlite3.connect(str(dst_path))
    try:
        src_conn.backup(dst_conn)
    finally:
        dst_conn.close()
        src_conn.close()

    return {"restored_from": backup_path.name, "target": dst_path.name}
