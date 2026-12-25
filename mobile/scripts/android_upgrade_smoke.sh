#!/usr/bin/env bash
set -euo pipefail

BASELINE_APK="${1:?baseline debug APK required}"
CANDIDATE_APK="${2:?candidate APK required}"
EXPECTED_VERSION_CODE="${3:-2}"
PACKAGE="edu.seas.seas_mobile"
DB_NAME="seas_omr_offline_v3.sqlite"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

adb wait-for-device
adb install "$BASELINE_APK"

# Seed the same private app-documents area returned by getApplicationDocumentsDirectory()
# (app_flutter on Android), where drift_flutter stores its named SQLite database. The row simulates a change still waiting in the outbox.
python3 - "$TMP_DIR/$DB_NAME" <<'PY'
import sqlite3, sys
db = sqlite3.connect(sys.argv[1])
db.execute("CREATE TABLE IF NOT EXISTS upgrade_probe (key TEXT PRIMARY KEY, value TEXT NOT NULL)")
db.execute("INSERT OR REPLACE INTO upgrade_probe(key, value) VALUES (?, ?)",
           ("pending_outbox_payload", "offline-change-must-survive"))
db.commit()
db.close()
PY

adb push "$TMP_DIR/$DB_NAME" /data/local/tmp/"$DB_NAME"
adb shell run-as "$PACKAGE" mkdir -p app_flutter
adb shell run-as "$PACKAGE" cp /data/local/tmp/"$DB_NAME" "app_flutter/$DB_NAME"
adb shell run-as "$PACKAGE" sh -c 'mkdir -p app_flutter/pending_attachments && printf "%s" "unsynced-attachment" > app_flutter/pending_attachments/upgrade-test.bin'

# This is the package-manager update path: same applicationId and same debug
# certificate (both APKs were built on this runner), without uninstalling.
adb install -r "$CANDIDATE_APK"

adb shell run-as "$PACKAGE" cat "app_flutter/$DB_NAME" > "$TMP_DIR/after-update.sqlite"
python3 - "$TMP_DIR/after-update.sqlite" <<'PY'
import sqlite3, sys
db = sqlite3.connect(sys.argv[1])
row = db.execute("SELECT value FROM upgrade_probe WHERE key = ?",
                 ("pending_outbox_payload",)).fetchone()
assert row and row[0] == "offline-change-must-survive", row
db.close()
print("PASS: Drift database file and unsynced outbox probe survived Android in-place update.")
PY

ATTACHMENT="$(adb shell run-as "$PACKAGE" cat app_flutter/pending_attachments/upgrade-test.bin | tr -d '\r')"
test "$ATTACHMENT" = "unsynced-attachment"
adb shell dumpsys package "$PACKAGE" | grep -q "versionCode=$EXPECTED_VERSION_CODE"
echo "PASS: Android updated package in place to versionCode=$EXPECTED_VERSION_CODE; no uninstall was used."
