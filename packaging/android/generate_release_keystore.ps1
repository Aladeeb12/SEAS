# ============================================================================
# SEAS OMR — One-Time Permanent Android Release Keystore Generator
# Run locally ONCE (saves outside Git in %USERPROFILE%\seas-keys\) and paste
# the 4 printed values into GitHub Actions Secrets:
#   https://github.com/Aladeeb12/SEAS/settings/secrets/actions
# ============================================================================

param(
    [string]$KeyAlias = "seas_omr_release",
    [string]$OutDir = "$env:USERPROFILE\seas-keys"
)

$ErrorActionPreference = "Stop"

if (-not (Get-Command keytool -ErrorAction SilentlyContinue)) {
    Write-Error "Java 'keytool' not found in PATH. Install JDK 17 (Temurin) or run on a machine with JDK 17 installed."
    exit 1
}

New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$KeystorePath = Join-Path $OutDir "seas-release-key.jks"

if (Test-Path $KeystorePath) {
    Write-Warning "Keystore already exists at $KeystorePath. Refusing to overwrite your permanent signing key!"
    exit 1
}

$StorePass = Read-Host "Enter a strong ANDROID_KEYSTORE_PASSWORD (min 12 chars)"
$KeyPass   = Read-Host "Enter ANDROID_KEY_PASSWORD (press Enter to reuse StorePass)"
if ([string]::IsNullOrWhiteSpace($KeyPass)) { $KeyPass = $StorePass }

& keytool -genkey -v `
    -keystore $KeystorePath `
    -keyalg RSA -keysize 2048 -validity 10000 `
    -alias $KeyAlias `
    -storepass $StorePass `
    -keypass $KeyPass `
    -dname "CN=SEAS OMR, OU=Engineering, O=SEAS Educational Systems, L=Sanaa, C=YE"

$Base64 = [Convert]::ToBase64String([IO.File]::ReadAllBytes($KeystorePath))
$B64File = Join-Path $OutDir "ANDROID_KEYSTORE_BASE64.txt"
Set-Content -Path $B64File -Value $Base64 -NoNewline

Write-Host ""
Write-Host "=== SUCCESS! BACK UP $KeystorePath IN A SAFE VAULT (NEVER COMMIT TO GIT!) ===" -ForegroundColor Green
Write-Host "Add these 4 Repository Secrets in GitHub Settings -> Secrets and variables -> Actions:"
Write-Host "  1. ANDROID_KEYSTORE_BASE64   -> contents of $B64File"
Write-Host "  2. ANDROID_KEYSTORE_PASSWORD -> (the password you entered)"
Write-Host "  3. ANDROID_KEY_ALIAS         -> $KeyAlias"
Write-Host "  4. ANDROID_KEY_PASSWORD      -> (your key password)"
