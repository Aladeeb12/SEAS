#!/usr/bin/env bash
set -euo pipefail

BASELINE_APK="${1:?baseline APK required}"
CANDIDATE_APK="${2:?candidate APK required}"
EXPECTED_VERSION_CODE="${3:-2}"
PACKAGE="edu.seas.seas_mobile"
DB_NAME="seas_omr_offline_v3.sqlite"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

adb wait-for-device
adb install "$BASELINE_APK"

# Start the real app once so Drift creates its real schema in app documents.
adb shell monkey -p "$PACKAGE" 1 >/dev/null
for attempt in $(seq 1 20); do
  if adb shell run-as "$PACKAGE" test -f "app_flutter/$DB_NAME"; then
    break
  fi
  sleep 1
done
adb shell run-as "$PACKAGE" test -f "app_flutter/$DB_NAME"
adb shell am force-stop "$PACKAGE"

# Pull the app-created Drift database, add one real outbox record and one real
# media upload queue row, then put it back before the update is installed.
adb exec-out run-as "$PACKAGE" cat "app_flutter/$DB_NAME" > "$TMP_DIR/$DB_NAME"
python3 - "$TMP_DIR/$DB_NAME" <<'PY'
import json, sqlite3, sys, time
db = sqlite3.connect(sys.argv[1])
db.execute("PRAGMA integrity_check")
tables = {r[0] for r in db.execute("SELECT name FROM sqlite_master WHERE type='table'")}
assert "sync_outbox" in tables, f"Drift sync_outbox missing; found {sorted(tables)}"
assert "media_upload_queue" in tables, f"Drift media_upload_queue missing; found {sorted(tables)}"

now = int(time.time() * 1000)
payload = json.dumps({
    "id": "upgrade-offline-student-1",
    "institution_id": "upgrade-test-institution",
    "academic_number": "UPGRADE-001",
    "full_name": "Offline update preservation probe"
}, separators=(",", ":"))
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
""", ("upgrade-media-probe",
      "/data/user/0/edu.seas.seas_mobile/app_flutter/pending_attachments/upgrade-test.bin",
      "upgrade-test-institution/exam/upgrade-media-probe.jpg",
      "pending", 1, "waiting for network", now))
db.commit()
integrity = db.execute("PRAGMA integrity_check").fetchone()[0]
assert integrity == "ok", integrity
db.close()
print("PASS: seeded actual Drift sync_outbox and media_upload_queue tables.")
PY

adb push "$TMP_DIR/$DB_NAME" /data/local/tmp/"$DB_NAME"
adb shell run-as "$PACKAGE" cp /data/local/tmp/"$DB_NAME" "app_flutter/$DB_NAME"
adb shell run-as "$PACKAGE" sh -c 'mkdir -p app_flutter/pending_attachments && printf "%s" "unsynced-attachment" > app_flutter/pending_attachments/upgrade-test.bin'

# Open the seeded database once before upgrade, then close it cleanly.
adb shell monkey -p "$PACKAGE" 1 >/dev/null
sleep 4
adb shell am force-stop "$PACKAGE"

# PackageManager update path: same applicationId and signing certificate.
# No uninstall is used between the two installs.
adb install -r "$CANDIDATE_APK"

# Open the upgraded database so Drift runs any pending schema migration.
adb shell monkey -p "$PACKAGE" 1 >/dev/null
sleep 4
adb shell am force-stop "$PACKAGE"

adb exec-out run-as "$PACKAGE" cat "app_flutter/$DB_NAME" > "$TMP_DIR/after-update.sqlite"
python3 - "$TMP_DIR/after-update.sqlite" <<'PY'
import sqlite3, sys
db = sqlite3.connect(sys.argv[1])
assert db.execute("PRAGMA integrity_check").fetchone()[0] == "ok"
outbox = db.execute(
    "SELECT entity_type, entity_id, payload_json, retry_count, last_error "
    "FROM sync_outbox WHERE id = ?",
    ("upgrade-outbox-probe",)
).fetchone()
assert outbox, "pending sync_outbox row was lost"
assert outbox[0] == "students" and outbox[1] == "upgrade-offline-student-1", outbox
assert "UPGRADE-001" in outbox[2] and outbox[3] == 2 and outbox[4] == "simulated offline retry", outbox
media = db.execute(
    "SELECT local_file_path, remote_storage_path, upload_status, retry_count "
    "FROM media_upload_queue WHERE submission_id = ?",
    ("upgrade-media-probe",)
).fetchone()
assert media and media[2] == "pending" and media[3] == 1, media
tables = {r[0] for r in db.execute("SELECT name FROM sqlite_master WHERE type='table'")}
assert "institutions" in tables and "students" in tables, sorted(tables)
db.close()
print("PASS: real Drift schema, pending outbox row, media upload row and retry state survived Android in-place update.")
PY

ATTACHMENT="$(adb shell run-as "$PACKAGE" cat app_flutter/pending_attachments/upgrade-test.bin | tr -d '\r')"
test "$ATTACHMENT" = "unsynced-attachment"
adb shell dumpsys package "$PACKAGE" | grep -q "versionCode=$EXPECTED_VERSION_CODE"
echo "PASS: Android updated package in place to versionCode=$EXPECTED_VERSION_CODE; no uninstall was used."
