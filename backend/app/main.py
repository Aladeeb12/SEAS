"""FastAPI entry point for SEAS v2.0 — Multi-Tenant Local-DB Smart Exam Automation System."""
import io
import socket
from contextlib import asynccontextmanager
from pathlib import Path

import qrcode
from fastapi import FastAPI, HTTPException, Request
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import FileResponse, Response
from fastapi.staticfiles import StaticFiles

from app.config import settings
from app.database import init_registry
from app.routers import (
    auth_router,
    backup_router,
    exams_router,
    institution_router,
    omr_router,
    questions_router,
    reports_router,
    students_router,
    teachers_router,
)
from app.seed import seed_default_tenants


@asynccontextmanager
async def lifespan(app: FastAPI):
    init_registry()
    seed_default_tenants()
    yield


app = FastAPI(
    title=settings.app_name,
    version=settings.app_version,
    description="Multi-Tenant Local-DB Smart Exam Automation System (SEAS v2.0) with Dynamic RBAC, 2-Section Exams, OpenCV OMR & External Sync Readiness.",
    lifespan=lifespan,
)

origins = [o.strip() for o in settings.cors_origins.split(",")] if settings.cors_origins != "*" else ["*"]
app.add_middleware(
    CORSMiddleware,
    allow_origins=origins,
    allow_credentials=True,
    allow_methods=["*"],
    allow_headers=["*"],
)

app.include_router(auth_router.router)
app.include_router(institution_router.router)
app.include_router(teachers_router.router)
app.include_router(students_router.router)
app.include_router(questions_router.router)
app.include_router(exams_router.router)
app.include_router(omr_router.router)
app.include_router(reports_router.router)
app.include_router(backup_router.router)


def _get_lan_ip() -> str:
    try:
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        s.connect(("8.8.8.8", 80))
        ip = s.getsockname()[0]
        s.close()
        return ip
    except Exception:
        return "127.0.0.1"


@app.get("/api/health")
def health_check():
    return {
        "status": "ok",
        "app": settings.app_name,
        "version": settings.app_version,
        "architecture": "Multi-Tenant Isolated Local SQLite + External Sync Ready",
        "lan_ip": _get_lan_ip(),
    }


@app.get("/api/lan-connect-qr")
def get_lan_connect_qr(request: Request):
    lan_ip = _get_lan_ip()
    port = request.url.port or 8000
    scheme = request.url.scheme or "http"
    target_url = f"{scheme}://{lan_ip}:{port}/"
    qr = qrcode.QRCode(box_size=8, border=2)
    qr.add_data(target_url)
    qr.make(fit=True)
    img = qr.make_image(fill_color="#1B365D", back_color="white")
    buf = io.BytesIO()
    img.save(buf, format="PNG")
    return Response(content=buf.getvalue(), media_type="image/png")


_FRONTEND_DIST = Path(__file__).resolve().parent.parent.parent / "frontend" / "dist"
if (_FRONTEND_DIST / "index.html").exists():
    _assets_dir = _FRONTEND_DIST / "assets"
    if _assets_dir.exists():
        app.mount("/assets", StaticFiles(directory=str(_assets_dir)), name="assets")

    @app.get("/{full_path:path}", include_in_schema=False)
    def serve_spa(full_path: str):
        if full_path.startswith("api/"):
            raise HTTPException(status_code=404, detail="Endpoint not found")
        candidate = _FRONTEND_DIST / full_path
        if full_path and candidate.is_file():
            return FileResponse(str(candidate))
        return FileResponse(str(_FRONTEND_DIST / "index.html"))
