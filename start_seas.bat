@echo off
chcp 65001 >nul
echo Starting SEAS - Smart Exam Automation System...
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0start_seas.ps1"
pause
