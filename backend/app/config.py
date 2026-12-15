"""Configuration settings for Multi-Tenant Local-DB SEAS with External Sync readiness."""
from pathlib import Path
from pydantic_settings import BaseSettings, SettingsConfigDict

BASE_DIR = Path(__file__).resolve().parent.parent
DATA_DIR = BASE_DIR / "data"
TENANTS_DIR = DATA_DIR / "tenants"
BACKUPS_DIR = DATA_DIR / "backups"
EXPORTS_DIR = DATA_DIR / "exports"

DATA_DIR.mkdir(parents=True, exist_ok=True)
TENANTS_DIR.mkdir(parents=True, exist_ok=True)
BACKUPS_DIR.mkdir(parents=True, exist_ok=True)
EXPORTS_DIR.mkdir(parents=True, exist_ok=True)


class Settings(BaseSettings):
    model_config = SettingsConfigDict(env_prefix="SEAS_", env_file=".env", extra="ignore")

    app_name: str = "SEAS - نظام أتمتة الاختبارات الذكي للمعاهد والمدارس"
    app_version: str = "2.0.0-multitenant"
    registry_db_path: str = (DATA_DIR / "registry.db").as_posix()
    tenants_dir: str = TENANTS_DIR.as_posix()
    secret_key: str = "seas-local-lan-super-secret-key-change-in-production-2026"
    qr_hmac_secret: str = "seas-qr-integrity-hmac-key-2026"
    jwt_algorithm: str = "HS256"
    access_token_expire_minutes: int = 60 * 12
    auto_backup_interval_hours: int = 24
    max_backup_files: int = 14
    cors_origins: str = "*"


settings = Settings()
