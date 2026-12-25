param(
    [Parameter(Mandatory = $true)]
    [string]$IsccPath
)

$ErrorActionPreference = "Stop"
$installerScript = (Resolve-Path (Join-Path $PSScriptRoot "..\installer\windows\seas_omr.iss")).Path
$releaseDir = (Resolve-Path (Join-Path $PSScriptRoot "..\build\windows\x64\runner\Release")).Path
$outputRoot = Join-Path (Split-Path $PSScriptRoot -Parent) "dist\windows-upgrade-test"
$installDir = Join-Path $env:RUNNER_TEMP "SEAS-OMR-UpgradeTest"
$appId = "{7E8D4B71-3FD4-4B97-84C4-9C5E3422F114}"
$displayName = "SEAS OMR"

if (-not (Test-Path (Join-Path $releaseDir "seas_mobile.exe"))) {
    throw "seas_mobile.exe is missing from the Windows Release bundle."
}
if (Test-Path $outputRoot) { Remove-Item $outputRoot -Recurse -Force }
New-Item -ItemType Directory -Path $outputRoot -Force | Out-Null
New-Item -ItemType Directory -Path $installDir -Force | Out-Null

function Build-Installer([string]$Version, [string]$OutDir, [string]$ScriptPath) {
    New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
    $compileLog = Join-Path $OutDir "innosetup-compile.log"

    # Do not let native ISCC stdout become the PowerShell function's return value.
    # The installer path must be the ONLY object returned to Start-Process.
    & $IsccPath "/DMyAppVersion=$Version" "/O$OutDir" "/FSEAS-OMR-Setup-$Version" $ScriptPath *> $compileLog
    if ($LASTEXITCODE -ne 0) {
        Get-Content -Path $compileLog -ErrorAction SilentlyContinue
        throw "ISCC failed for installer version $Version. See $compileLog"
    }

    $path = Join-Path $OutDir "SEAS-OMR-Setup-$Version.exe"
    if (-not (Test-Path -LiteralPath $path)) {
        Get-Content -Path $compileLog -ErrorAction SilentlyContinue
        throw "Installer output missing: $path"
    }
    return (Resolve-Path -LiteralPath $path).Path
}

function Run-Installer([string]$Path, [string]$Arguments) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "Installer executable does not exist: $Path"
    }
    $process = Start-Process -FilePath $Path -ArgumentList $Arguments -Wait -PassThru
    if ($process.ExitCode -ne 0) { throw "Installer exited with code $($process.ExitCode): $Path" }
}

# Recreate the legacy packaging behavior: no AppId directive means Inno Setup
# uses AppName (SEAS OMR). This verifies that the new explicit identity upgrades
# that legacy installation instead of creating a second uninstall registration.
$legacyScript = Join-Path (Split-Path $installerScript -Parent) ".seas_omr_legacy_upgrade_test.iss"
$legacyContent = [IO.File]::ReadAllText($installerScript)
$legacyContent = [regex]::Replace($legacyContent, '(?m)^AppId=.*\r?\n', '')
if ($legacyContent -eq [IO.File]::ReadAllText($installerScript)) {
    throw "Could not construct a legacy installer without an AppId directive."
}
[IO.File]::WriteAllText($legacyScript, $legacyContent, [Text.UTF8Encoding]::new($false))
try {
    $installerV1 = Build-Installer "4.0.1" (Join-Path $outputRoot "v1") $legacyScript
} finally {
    Remove-Item -LiteralPath $legacyScript -Force -ErrorAction SilentlyContinue
}
$installerV2 = Build-Installer "4.1.0" (Join-Path $outputRoot "v2") $installerScript

# Install v1 at a controlled path and verify registration.
Run-Installer $installerV1 "/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /DIR=`"$installDir`""
if (-not (Test-Path (Join-Path $installDir "seas_mobile.exe"))) {
    throw "Version 1 was not installed to the requested path."
}

# Drift default path in this app: getApplicationDocumentsDirectory() / seas_omr_offline_v3.sqlite.
$documents = [Environment]::GetFolderPath("MyDocuments")
$dbPath = Join-Path $documents "seas_omr_offline_v3.sqlite"
$attachmentDir = Join-Path $documents "seas_omr_pending_attachments"
$prefsDir = Join-Path $env:APPDATA "SEAS OMR"
New-Item -ItemType Directory -Path $documents,$attachmentDir,$prefsDir -Force | Out-Null
$dbSeeder = Join-Path $outputRoot "seed-upgrade-db.py"
@'
import sqlite3, sys
db = sqlite3.connect(sys.argv[1])
db.execute("CREATE TABLE IF NOT EXISTS upgrade_probe (key TEXT PRIMARY KEY, value TEXT NOT NULL)")
db.execute("INSERT OR REPLACE INTO upgrade_probe(key, value) VALUES (?, ?)",
           ("pending_outbox_payload", "offline-change-must-survive"))
db.commit()
db.close()
'@ | Set-Content -Path $dbSeeder -Encoding UTF8
python $dbSeeder $dbPath
if ($LASTEXITCODE -ne 0) { throw "Could not seed the local SQLite upgrade test database." }
$attachment = Join-Path $attachmentDir "pending-upgrade-test.bin"
$prefs = Join-Path $prefsDir "preferences.marker"
[IO.File]::WriteAllText($attachment, "unsynced-attachment")
[IO.File]::WriteAllText($prefs, "user-setting-must-survive")

# Do not pass /DIR on v2: UsePreviousAppDir must resolve the first installation.
Run-Installer $installerV2 "/VERYSILENT /SUPPRESSMSGBOXES /NORESTART"
if (-not (Test-Path (Join-Path $installDir "seas_mobile.exe"))) {
    throw "Version 2 did not update the previous installation directory."
}

$dbCheck = Join-Path $outputRoot "verify-upgrade-db.py"
@'
import sqlite3, sys
db = sqlite3.connect(sys.argv[1])
row = db.execute("SELECT value FROM upgrade_probe WHERE key = ?",
                 ("pending_outbox_payload",)).fetchone()
assert row and row[0] == "offline-change-must-survive", row
db.close()
print("PASS: Drift database and pending local outbox probe survived Windows update.")
'@ | Set-Content -Path $dbCheck -Encoding UTF8
python $dbCheck $dbPath
if ($LASTEXITCODE -ne 0) { throw "Windows local SQLite data was not preserved after update." }
if ([IO.File]::ReadAllText($attachment) -ne "unsynced-attachment") { throw "Pending attachment was lost." }
if ([IO.File]::ReadAllText($prefs) -ne "user-setting-must-survive") { throw "User preferences marker was lost." }

$uninstallRoots = @(
    "HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall",
    "HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall"
)
$installedApps = foreach ($root in $uninstallRoots) {
    if (Test-Path $root) {
        Get-ChildItem $root | ForEach-Object {
            $item = Get-ItemProperty $_.PSPath
            if ($item.DisplayName -eq $displayName) { $item }
        }
    }
}
if (@($installedApps).Count -ne 1) {
    throw "Expected exactly one SEAS OMR Add/Remove Programs entry; found $(@($installedApps).Count)."
}
if ($installedApps[0].DisplayVersion -ne "4.1.0") {
    throw "The installed entry did not update to version 4.1.0."
}
$appPath = $installedApps[0].'Inno Setup: App Path'
if ($appPath -and ([IO.Path]::GetFullPath($appPath).TrimEnd('\') -ne [IO.Path]::GetFullPath($installDir).TrimEnd('\'))) {
    throw "Previous installation path was not reused: $appPath"
}

$releaseSetup = Join-Path (Split-Path $PSScriptRoot -Parent) "dist\windows"
New-Item -ItemType Directory -Path $releaseSetup -Force | Out-Null
Copy-Item $installerV2 (Join-Path $releaseSetup "SEAS-OMR-Setup-4.1.0.exe") -Force
Write-Host "PASS: Windows installer updated in place, kept one uninstall entry, and preserved the local SQLite database, attachment and settings."
