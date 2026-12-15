"""Tenant-isolated local SQLite database backup and restore endpoints (Req 6 & FR-18)."""
from fastapi import APIRouter, Depends, HTTPException
from fastapi.responses import FileResponse

from app.auth import TenantContext, require_permission
from app.services.backup_service import create_backup, get_backup_path, list_backups, restore_backup

router = APIRouter(prefix="/api/backups", tags=["Backup & Restore"])


@router.get("")
def get_backups(ctx: TenantContext = Depends(require_permission("manage_backups"))):
    return {
        "tenant_username": ctx.tenant_username,
        "backups": list_backups(ctx.tenant_username),
    }


@router.post("")
def trigger_backup(ctx: TenantContext = Depends(require_permission("manage_backups"))):
    try:
        info = create_backup(ctx.tenant_username, label="manual")
        return {"message": "تم إنشاء النسخة الاحتياطية لقاعدة المؤسسة بنجاح", "backup": info}
    except Exception as exc:
        raise HTTPException(status_code=500, detail=str(exc))


@router.get("/{filename}/download")
def download_backup(filename: str, ctx: TenantContext = Depends(require_permission("manage_backups"))):
    try:
        path = get_backup_path(ctx.tenant_username, filename)
    except FileNotFoundError as exc:
        raise HTTPException(status_code=404, detail=str(exc))
    return FileResponse(path=path, filename=path.name, media_type="application/octet-stream")


@router.post("/{filename}/restore")
def trigger_restore(filename: str, ctx: TenantContext = Depends(require_permission("manage_backups"))):
    try:
        res = restore_backup(ctx.tenant_username, filename)
        return {"message": "تمت استعادة قاعدة بيانات المؤسسة بأمان", **res}
    except FileNotFoundError as exc:
        raise HTTPException(status_code=404, detail=str(exc))
    except Exception as exc:
        raise HTTPException(status_code=500, detail=str(exc))
