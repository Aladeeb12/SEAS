#!/usr/bin/env bash
set -euo pipefail

BASELINE_APK="${1:?signed baseline Release APK required}"
CANDIDATE_APK="${2:?signed candidate Release APK required}"
EXPECTED_VERSION_CODE="${3:?expected candidate versionCode required}"
PACKAGE="edu.seas.seas_mobile"

adb wait-for-device

# Installing the baseline and then using adb install -r is the Android
# PackageManager's real update path. It fails when applicationId changes or
# when the candidate is not signed by the same Release certificate.
adb install "$BASELINE_APK"
adb install -r "$CANDIDATE_APK"

PACKAGE_INFO="$(adb shell dumpsys package "$PACKAGE")"
printf '%s\n' "$PACKAGE_INFO" | grep -q "versionCode=$EXPECTED_VERSION_CODE"

# Ensure the intended package remains present as one app identity.
adb shell pm list packages | grep -qx "package:$PACKAGE"

echo "PASS: signed Release APK updated in place; package=$PACKAGE versionCode=$EXPECTED_VERSION_CODE."
