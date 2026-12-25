param(
    [Parameter(Mandatory = $true)]
    [string]$IsccPath
)

$ErrorActionPreference = "Stop"
$installerScript = (Resolve-Path (Join-Path $PSScriptRoot "..\installer\windows\seas_omr.iss")).Path
$releaseDir = (Resolve-Path (Join-Path $PSScriptRoot "..\build\windows\x64\runner\Release")).Path
$outputRoot = Join-Path (Split-Path $PSScriptRoot -Parent) "dist\windows-upgrade-test"
$installDir = Join-Path $env:RUNNER_TEMP "SEAS-OMR-UpgradeTest"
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

function Start-And-StopSeas([string]$ExePath) {
    $process = Start-Process -FilePath $ExePath -WorkingDirectory (Split-Path $ExePath -Parent) -PassThru
    Start-Sleep -Seconds 6
    if ($process.HasExited) {
        throw "SEAS exited before opening its local database: exit code $($process.ExitCode)."
    }
    $null = $process.CloseMainWindow()
    if (-not $process.WaitForExit(10000)) {
        Stop-Process -Id $process.Id -Force
        $process.WaitForExit()
    }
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
# SharedPreferences Windows stores its JSON in the app's roaming support path:
# %APPDATA%\\edu.seas\\seas_mobile\\shared_preferences.json.
$prefsDir = Join-Path $env:APPDATA "edu.seas\\seas_mobile"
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

# Launch v1 once so the real Drift schema (including sync_outbox and
# media_upload_queue) is created before we seed offline rows.
Start-And-StopSeas (Join-Path $installDir "seas_mobile.exe")

$attachment = Join-Path $attachmentDir "pending-upgrade-test.bin"
[IO.File]::WriteAllText($attachment, "unsynced-attachment")
$dbSeedReal = Join-Path $outputRoot "seed-real-drift-queues.py"
@'
import sqlite3, sys, time
db = sqlite3.connect(sys.argv[1])
tables = {row[0] for row in db.execute("SELECT name FROM sqlite_master WHERE type='table'")}
assert "sync_outbox" in tables and "media_upload_queue" in tables, sorted(tables)
now = int(time.time() * 1000)
payload = '{"id":"upgrade-offline-student-1","academic_number":"UPGRADE-001","full_name":"Offline update preservation probe"}'
db.execute("""
    INSERT OR REPLACE INTO sync_outbox
      (id, entity_type, entity_id, operation, payload_json, retry_count, last_error, created_at, updated_at)
    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
""", ("upgrade-outbox-probe", "students", "upgrade-offline-student-1",
      "UPSERT", payload, 2, "simulated offline retry", now, now))
db.execute("""
    INSERT OR REPLACE INTO media_upload_queue
      (submission_id, local_file_path, remote_storage_path, upload_status, retry_count, last_error, updated_at)
    VALUES (?, ?, ?, ?, ?, ?, ?)
""", ("upgrade-media-probe", sys.argv[2],
      "upgrade-test-institution/exam/upgrade-media-probe.jpg",
      "pending", 1, "waiting for network", now))
db.commit()
assert db.execute("PRAGMA integrity_check").fetchone()[0] == "ok"
db.close()
print("PASS: seeded actual Drift outbox and media upload queue rows.")
'@ | Set-Content -Path $dbSeedReal -Encoding UTF8
python $dbSeedReal $dbPath $attachment
if ($LASTEXITCODE -ne 0) { throw "Could not seed the real Drift offline queues." }

# Write into the real Windows SharedPreferences JSON file, not a stand-in marker.
$prefs = Join-Path $prefsDir "shared_preferences.json"
@{
    "flutter.seas_ui_locale" = "ar"
    "flutter.seas_ui_theme_mode" = "light"
    "flutter.seas_upgrade_probe" = "user-setting-must-survive"
} | ConvertTo-Json | Set-Content -Path $prefs -Encoding UTF8

# Do not pass /DIR on v2: UsePreviousAppDir must resolve the first installation.
Run-Installer $installerV2 "/VERYSILENT /SUPPRESSMSGBOXES /NORESTART"
if (-not (Test-Path (Join-Path $installDir "seas_mobile.exe"))) {
    throw "Version 2 did not update the previous installation directory."
}

# Reopen the upgraded app so any Drift schema migrations execute, then close it
# cleanly before querying the database file.
Start-And-StopSeas (Join-Path $installDir "seas_mobile.exe")

$dbCheck = Join-Path $outputRoot "verify-upgrade-db.py"
@'
import sqlite3, sys
db = sqlite3.connect(sys.argv[1])
assert db.execute("PRAGMA integrity_check").fetchone()[0] == "ok"
row = db.execute("SELECT value FROM upgrade_probe WHERE key = ?",
                 ("pending_outbox_payload",)).fetchone()
assert row and row[0] == "offline-change-must-survive", row
outbox = db.execute(
    "SELECT entity_id, payload_json, retry_count, last_error FROM sync_outbox WHERE id = ?",
    ("upgrade-outbox-probe",)
).fetchone()
assert outbox and outbox[0] == "upgrade-offline-student-1" and "UPGRADE-001" in outbox[1], outbox
assert outbox[2] == 2 and outbox[3] == "simulated offline retry", outbox
media = db.execute(
    "SELECT local_file_path, upload_status, retry_count FROM media_upload_queue WHERE submission_id = ?",
    ("upgrade-media-probe",)
).fetchone()
assert media and media[1] == "pending" and media[2] == 1, media
assert db.execute("PRAGMA user_version").fetchone()[0] == 10
db.close()
print("PASS: real Drift schema version 10, offline outbox, media queue and retry state survived Windows update.")
'@ | Set-Content -Path $dbCheck -Encoding UTF8
python $dbCheck $dbPath
if ($LASTEXITCODE -ne 0) { throw "Windows local SQLite/Drift data was not preserved after update." }
if ([IO.File]::ReadAllText($attachment) -ne "unsynced-attachment") { throw "Pending attachment was lost." }
$prefsData = Get-Content -Raw -Path $prefs | ConvertFrom-Json
if ($prefsData.'flutter.seas_upgrade_probe' -ne "user-setting-must-survive") { throw "Real SharedPreferences JSON did not survive." }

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
