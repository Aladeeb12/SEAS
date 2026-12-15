# ============================================================================
# SEAS OMR — Clean Git Initialization & Push to GitHub Actions Helper
# يحترم ملف .gitignore تلقائياً (يستثني .env وقواعد البيانات المحلية و MT5_Experts)
# ============================================================================
param(
    [Parameter(Mandatory = $true)]
    [string]$RepoUrl,
    [string]$Branch = "main",
    [string]$CommitMessage = "feat(omr,drift,supabase): complete Phase 1 & Phase 2 cross-platform offline-first core"
)

$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent $PSScriptRoot

$GitCmd = Get-Command git -ErrorAction SilentlyContinue
$GitExe = if ($GitCmd) { $GitCmd.Source } elseif (Test-Path "C:\Program Files\Git\cmd\git.exe") { "C:\Program Files\Git\cmd\git.exe" } else { $null }
if (-not $GitExe) {
    Write-Error "أداة Git غير مثبتة في PATH. ثبّت Git من https://git-scm.com/download/win ثم أعد تشغيل هذا السكربت."
    exit 1
}

Push-Location $Root
try {
    if (-not (Test-Path ".git")) {
        Write-Host "1/4 Initializing clean Git repository..." -ForegroundColor Cyan
        & $GitExe init -b $Branch
    }

    Write-Host "2/4 Checking ignored files (.env, *.db, MT5_Experts) & staging changes..." -ForegroundColor Cyan
    & $GitExe add -A
    & $GitExe status -s

    Write-Host "3/4 Creating commit..." -ForegroundColor Cyan
    $statusOut = & $GitExe status --porcelain
    if ($statusOut) {
        & $GitExe commit -m $CommitMessage
    }

    $existingOrigin = & $GitExe remote get-url origin 2>$null
    if ($existingOrigin) {
        & $GitExe remote set-url origin $RepoUrl
    } else {
        & $GitExe remote add origin $RepoUrl
    }

    Write-Host "4/4 Pushing to $RepoUrl ($Branch) -> GitHub Actions will start automatically!" -ForegroundColor Green
    & $GitExe push -u origin $Branch
} finally {
    Pop-Location
}
