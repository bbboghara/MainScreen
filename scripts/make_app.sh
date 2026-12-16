#!/bin/bash
# Put a built binary into an app bundle and sign it.
#
#   scripts/make_app.sh <folder of the built binary> "<path>/Main Screen.app" [identity]
#
# Without an identity the app is signed ad-hoc. An app already at that path is replaced.
set -euo pipefail

BIN_DIR="${1:?usage: make_app.sh <bin dir> <target.app> [identity]}"
APP="${2:?usage: make_app.sh <bin dir> <target.app> [identity]}"
[[ "$APP" == *.app ]] || { echo "$APP does not end in .app"; exit 1; }
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
VERSION=$(tr -d '[:space:]' < "$ROOT_DIR/VERSION")

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
cp "$BIN_DIR/SideScreen" "$APP/Contents/MacOS/"
# The app is linked against Sparkle, so it does not start without it.
cp -R "$BIN_DIR/Sparkle.framework" "$APP/Contents/Frameworks/"
cp "$ROOT_DIR/MacHost/Resources/AppIcon.icns" "$APP/Contents/Resources/"
PLIST="$APP/Contents/Info.plist"
cp "$ROOT_DIR/MacHost/Info.plist" "$PLIST"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $VERSION" -c "Set :CFBundleShortVersionString $VERSION" "$PLIST"
"$ROOT_DIR/scripts/sign_app.sh" "$APP" "${3:--}"
