#!/usr/bin/env bash
#
# Build the release TV APK and update it ON the Android TV *in place*, so app
# data — including the saved Jellyfin login/session — survives the update.
#
# Why this exists: `flutter install` ALWAYS uninstalls the old app first, which
# wipes SharedPreferences (server URL + account token) and logs you out. This
# uses `adb install -r` instead, which updates in place. That only works with a
# stable release signing key (android/key.properties + the .jks it points at);
# without one, Android rejects the in-place update on a signature mismatch.
#
# Optional: put a TMDB v3 API key in ./tmdb.key (gitignored) to build it in as
# the default for title artwork. Users can still set their own in Settings.
#
# Usage:  tool/install-tv.sh [device]
#         device = the TV's adb address (host:port); defaults to $VIXEO_TV.
set -euo pipefail

# Resolve the toolchain: an explicit env var wins, then whatever is on PATH,
# then the checkout under ~/Tools.
FLUTTER="${FLUTTER:-$(command -v flutter || echo "$HOME/Tools/flutter/bin/flutter")}"
ADB="${ADB:-$(command -v adb || echo "$HOME/Tools/Android/Sdk/platform-tools/adb")}"
export ANDROID_HOME="${ANDROID_HOME:-$HOME/Tools/Android/Sdk}"
export JAVA_HOME="${JAVA_HOME:-$HOME/Tools/jdks/jdk-21.0.12+8}"
DEVICE="${1:-${VIXEO_TV:-}}"
if [[ -z "$DEVICE" ]]; then
  echo "usage: $0 <tv-adb-address>   (or set VIXEO_TV, e.g. 192.168.1.50:5555)" >&2
  exit 1
fi
APK="build/app/outputs/flutter-apk/app-tv-release.apk"

cd "$(dirname "$0")/.."

DEFINES=()
if [[ -s tmdb.key ]]; then
  DEFINES+=("--dart-define=TMDB_API_KEY=$(tr -d '[:space:]' < tmdb.key)")
fi

echo ">> Building release APK…"
"$FLUTTER" build apk --release --flavor tv "${DEFINES[@]}"

echo ">> Connecting to $DEVICE…"
"$ADB" connect "$DEVICE" >/dev/null 2>&1 || true

echo ">> Installing in place (keeps your login)…"
"$ADB" -s "$DEVICE" install -r "$APK"

echo ">> Done — updated on $DEVICE with the login preserved."
