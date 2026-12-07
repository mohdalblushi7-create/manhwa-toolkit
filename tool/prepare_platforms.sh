#!/usr/bin/env bash
# Generates the Android/Windows platform folders (not kept in git) and
# applies the app's settings to them. Used by CI and by tool/build.sh.
set -euo pipefail
PLAT="$1"
if [ ! -d "$PLAT" ]; then
  flutter create --project-name manhwa_toolkit --org com.manhwatoolkit --platforms="$PLAT" .
fi
rm -f test/widget_test.dart

if [ "$PLAT" = "android" ]; then
  M=android/app/src/main/AndroidManifest.xml
  if ! grep -q 'android.permission.INTERNET' "$M"; then
    sed -i 's#<application#<uses-permission android:name="android.permission.INTERNET"/>\n    <application#' "$M"
  fi
  if ! grep -q 'usesCleartextTraffic' "$M"; then
    # needed to reach Ollama on a home PC over http://192.168.x.x
    sed -i 's#<application#<application android:usesCleartextTraffic="true"#' "$M"
  fi
  sed -i 's#android:label="manhwa_toolkit"#android:label="Manhwa Toolkit"#' "$M"
  for G in android/app/build.gradle.kts android/app/build.gradle; do
    if [ -f "$G" ]; then
      sed -i -E 's/minSdk *= *flutter\.minSdkVersion/minSdk = 24/; s/minSdkVersion +flutter\.minSdkVersion/minSdkVersion 24/' "$G"
    fi
  done
  # Newer Android Gradle Plugin versions reject the old default ProGuard file
  # that some plugins still reference; switch them to the optimize variant.
  flutter pub get
  PUB="${PUB_CACHE:-$HOME/.pub-cache}"
  find "$PUB/hosted" -path '*/android/build.gradle*' -type f 2>/dev/null | while read -r f; do
    if grep -q "proguard-android.txt" "$f"; then
      sed -i "s/proguard-android.txt/proguard-android-optimize.txt/g" "$f"
      echo "patched proguard in $f"
    fi
    # Some plugins still compile against an old SDK while their own
    # dependencies require 36+; raise their compileSdk.
    if grep -Eq "compileSdk(Version)?[[:space:]]*=?[[:space:]]*(2[0-9]|3[0-5])([^0-9]|$)" "$f"; then
      sed -i -E "s/(compileSdk(Version)?[[:space:]]*=?[[:space:]]*)(2[0-9]|3[0-5])([^0-9]|$)/\136\4/" "$f"
      echo "patched compileSdk in $f"
    fi
  done || true
fi

if [ "$PLAT" = "windows" ]; then
  R=windows/runner/main.cpp
  if [ -f "$R" ]; then
    sed -i 's/L"manhwa_toolkit"/L"Manhwa Toolkit"/' "$R"
  fi
  C=windows/CMakeLists.txt
  if [ -f "$C" ] && ! grep -q "_SILENCE_EXPERIMENTAL_COROUTINE_DEPRECATION_WARNINGS" "$C"; then
    # The web view plugin still uses <experimental/coroutine>, which new
    # Visual Studio versions reject unless this is defined.
    sed -i '0,/^project(.*$/s//&\nadd_compile_definitions(_SILENCE_EXPERIMENTAL_COROUTINE_DEPRECATION_WARNINGS)/' "$C"
    grep -n "_SILENCE_EXPERIMENTAL" "$C" || echo "WARNING: could not patch $C"
  fi
fi
echo "prepared $PLAT"
