#!/usr/bin/env bash
# ============================================================================
# SEAS OMR — Cross-Platform Flutter Bootstrap Script (Linux / macOS)
# ============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MOBILE_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

cd "$MOBILE_DIR"

echo "1/4 Enabling Linux & Windows desktop targets..."
flutter config --enable-linux-desktop --enable-windows-desktop

echo "2/4 Generating missing platform runners (android, ios, windows, linux)..."
flutter create --platforms=android,ios,windows,linux --org edu.seas --project-name seas_mobile .

if [ -f "android_overrides/AndroidManifest.xml" ]; then
  echo "3/4 Applying SEAS AndroidManifest & launcher icons..."
  cp android_overrides/AndroidManifest.xml android/app/src/main/AndroidManifest.xml
  cp -r android_overrides/res/* android/app/src/main/res/
fi

echo "4/4 Installing packages, generating Drift DB code, and running analyzer & tests..."
flutter pub get
dart run build_runner build --delete-conflicting-outputs
flutter analyze --no-fatal-infos
flutter test
echo "SEAS Cross-Platform Flutter workspace is ready!"
