# SEAS One-Click Localhost/LAN Launcher (Phase 1 Core)
param(
    [switch]$DevMode
)

$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent $MyInvocation.MyCommand.Path

$PyExe = "$Root\backend\.venv\Scripts\python.exe"
if (-not (Test-Path $PyExe)) {
    Write-Host "Creating Python virtual environment and installing backend packages..." -ForegroundColor Cyan
    python -m venv "$Root\backend\.venv"
    & $PyExe -m pip install --upgrade pip
    & $PyExe -m pip install -r "$Root\backend\requirements.txt"
}

if (-not (Test-Path "$Root\frontend\node_modules")) {
    Write-Host "Installing frontend dependencies..." -ForegroundColor Cyan
    Push-Location "$Root\frontend"
    npm.cmd install
    Pop-Location
}

if (-not $DevMode -and -not (Test-Path "$Root\frontend\dist\index.html")) {
    Write-Host "Building production Arabic dashboard..." -ForegroundColor Cyan
    Push-Location "$Root\frontend"
    npm.cmd run build
    Pop-Location
}

if ($DevMode) {
    Write-Host "Starting SEAS in Development Mode (Backend :8000 + Vite :5173)..." -ForegroundColor Green
    Start-Process powershell -ArgumentList "-NoExit", "-Command", "cd '$Root\backend'; & '$PyExe' -m uvicorn app.main:app --host 0.0.0.0 --port 8000 --reload"
    Start-Process powershell -ArgumentList "-NoExit", "-Command", "cd '$Root\frontend'; npm.cmd run dev"
    Write-Host "  Dashboard (Dev): http://localhost:5173" -ForegroundColor White
    Write-Host "  API Docs       : http://localhost:8000/docs" -ForegroundColor White
} else {
    Write-Host "Starting SEAS Local/LAN Server (Single Port :8000)..." -ForegroundColor Green
    Write-Host "  Dashboard : http://localhost:8000" -ForegroundColor White
    Write-Host "  API Docs  : http://localhost:8000/docs" -ForegroundColor White
    Write-Host "  Demo Accounts: admin/admin123 | teacher/teacher123 | proctor/proctor123" -ForegroundColor Yellow
    Set-Location "$Root\backend"
    & $PyExe -m uvicorn app.main:app --host 0.0.0.0 --port 8000
}
