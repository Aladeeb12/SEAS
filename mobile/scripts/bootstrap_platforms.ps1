# ============================================================================
# SEAS OMR — Cross-Platform Flutter Bootstrap Script (Windows PowerShell)
# يفعّل منصات سطح المكتب (Windows / Linux) والجوال (Android / iOS) بأمان
# دون المساس بملفات lib/ أو pubspec.yaml أو android_overrides/
# ============================================================================
$ErrorActionPreference = "Stop"
$MobileDir = Split-Path -Parent $PSScriptRoot

if (-not (Get-Command flutter -ErrorAction SilentlyContinue)) {
    Write-Error "Flutter SDK غير مثبت في PATH. يرجى تثبيت Flutter أولاً أو استخدام GitHub Actions للبناء السحابي."
    exit 1
}

Push-Location $MobileDir
try {
    Write-Host "1/4 Enabling Windows & Linux desktop targets..." -ForegroundColor Cyan
    flutter config --enable-windows-desktop --enable-linux-desktop

    Write-Host "2/4 Generating missing platform runners (android, ios, windows, linux)..." -ForegroundColor Cyan
    flutter create --platforms=android,ios,windows,linux --org edu.seas --project-name seas_mobile .

    if (Test-Path "$MobileDir\android_overrides\AndroidManifest.xml") {
        Write-Host "3/4 Applying SEAS AndroidManifest & launcher icons..." -ForegroundColor Cyan
        Copy-Item "$MobileDir\android_overrides\AndroidManifest.xml" "$MobileDir\android\app\src\main\AndroidManifest.xml" -Force
        Copy-Item "$MobileDir\android_overrides\res\*" "$MobileDir\android\app\src\main\res\" -Recurse -Force
    }

    Write-Host "4/4 Installing packages, generating Drift DB code, and verifying..." -ForegroundColor Cyan
    flutter pub get
    dart run build_runner build --delete-conflicting-outputs
    flutter analyze --no-fatal-infos
    flutter test
    Write-Host "SEAS Cross-Platform Flutter workspace is ready!" -ForegroundColor Green
} finally {
    Pop-Location
}
