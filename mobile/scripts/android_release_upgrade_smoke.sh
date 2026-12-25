#!/usr/bin/env bash
set -euo pipefail

BASELINE_APK="${1:?signed 4.1.0 baseline Release APK required}"
CANDIDATE_APK="${2:?signed future update-validation APK required}"
EXPECTED_BASELINE_CODE="${3:?expected 4.1.0 baseline versionCode required}"
EXPECTED_CANDIDATE_CODE="${4:?expected next-version candidate versionCode required}"
PACKAGE="edu.seas.seas_mobile"

if (( EXPECTED_CANDIDATE_CODE <= EXPECTED_BASELINE_CODE )); then
  echo "Candidate versionCode must be greater than the official baseline." >&2
  exit 1
fi

adb wait-for-device

# Installing the official baseline then using adb install -r is Android's real
# update path. No uninstall is run between these two signed Release packages.
adb install "$BASELINE_APK"
BASELINE_INFO="$(adb shell dumpsys package "$PACKAGE")"
printf '%s\n' "$BASELINE_INFO" | grep -Fq "versionCode=$EXPECTED_BASELINE_CODE"

adb install -r "$CANDIDATE_APK"

CANDIDATE_INFO="$(adb shell dumpsys package "$PACKAGE")"
printf '%s\n' "$CANDIDATE_INFO" | grep -Fq "versionCode=$EXPECTED_CANDIDATE_CODE"
adb shell pm list packages | grep -qx "package:$PACKAGE"

echo "PASS: signed Release 4.1.0 (versionCode=$EXPECTED_BASELINE_CODE) updated in place to next candidate (versionCode=$EXPECTED_CANDIDATE_CODE)."
