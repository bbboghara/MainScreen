#!/bin/bash
# Installs or updates Main Screen on this Mac:
#
#   curl -fsSL https://mainscreen.threeb.dev/install.sh | bash
#
# It downloads the newest release from GitHub, puts "Main Screen.app" in
# /Applications (replacing an older copy) and starts it. Running it again updates.
# Source: https://github.com/threebdev/MainScreen/blob/main-screen/website/install.sh
set -euo pipefail

URL="https://github.com/threebdev/MainScreen/releases/latest/download/MainScreen-mac.zip"
APP_NAME="Main Screen.app"

[ "$(uname -s)" = Darwin ] || { echo "Main Screen's Mac app needs macOS."; exit 1; }
MAJOR=$(sw_vers -productVersion | cut -d. -f1)
[ "$MAJOR" -ge 13 ] || { echo "Main Screen needs macOS 13 or later."; exit 1; }

DEST=/Applications
if [ ! -w "$DEST" ]; then
  DEST="$HOME/Applications"
  mkdir -p "$DEST"
fi

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

echo "Downloading Main Screen..."
curl -fL --progress-bar "$URL" -o "$TMP/MainScreen-mac.zip"
ditto -x -k "$TMP/MainScreen-mac.zip" "$TMP"
[ -d "$TMP/$APP_NAME" ] || { echo "The download did not contain $APP_NAME."; exit 1; }
# Accept only an app signed with Main Screen's own certificate ("Main Screen Signing").
CERT='certificate leaf = H"080114B9AD9708C4CD8D81B1841D69709CB4244C"'
codesign --verify --strict -R="$CERT" "$TMP/$APP_NAME" || { echo "The app is not signed by Main Screen. Nothing was installed."; exit 1; }

# Close a running copy so it can be replaced.
if pgrep -xq SideScreen; then
  echo "Closing Main Screen..."
  osascript -e 'quit app "Main Screen"' >/dev/null 2>&1 || true
  for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -xq SideScreen || break; sleep 0.5; done
  pkill -x SideScreen 2>/dev/null || true
fi

rm -rf "${DEST:?}/$APP_NAME"
ditto "$TMP/$APP_NAME" "$DEST/$APP_NAME"
xattr -dr com.apple.quarantine "$DEST/$APP_NAME" 2>/dev/null || true

VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$DEST/$APP_NAME/Contents/Info.plist" 2>/dev/null || echo "")
echo "Installed Main Screen ${VERSION} in $DEST."

if ! command -v adb >/dev/null 2>&1 && [ ! -x /opt/homebrew/bin/adb ] && [ ! -x /usr/local/bin/adb ]; then
  echo
  echo "For a USB cable connection Main Screen also needs adb. With Homebrew:"
  echo "  brew install --cask android-platform-tools"
  echo "Wi-Fi works without it."
fi

open "$DEST/$APP_NAME"
