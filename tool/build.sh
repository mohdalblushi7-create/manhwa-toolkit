#!/usr/bin/env bash
# Local build: bash tool/build.sh [android|windows]
set -euo pipefail
cd "$(dirname "$0")/.."
TARGET="${1:-android}"
bash tool/prepare_platforms.sh "$TARGET"
flutter pub get
flutter test
if [ "$TARGET" = "android" ]; then
  flutter build apk --release
  echo "APK: build/app/outputs/flutter-apk/app-release.apk"
else
  flutter build windows --release
  echo "Windows app: build/windows/x64/runner/Release/manhwa_toolkit.exe"
fi
