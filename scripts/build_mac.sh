#!/bin/bash
set -e

# Get absolute path to root directory
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

# Read version
VERSION=$(cat "$ROOT_DIR/VERSION" | tr -d '[:space:]')
echo "Building version $VERSION..."

cd "$ROOT_DIR/MacHost"

# Clean old build
echo "Cleaning old build..."
rm -rf .build

# Build fresh (Universal Binary: arm64 + x86_64). One invocation with both
# --arch flags: separate builds overwrite each other on the Swift 6 .build layout.
echo "Building macOS Host (universal)..."
swift build -c release --arch arm64 --arch x86_64
BIN_DIR=$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)
lipo -archs "$BIN_DIR/SideScreen"

# Developer ID signing when SIDESCREEN_SIGN_IDENTITY is set (same flags as CI),
# otherwise ad-hoc — Gatekeeper then needs `xattr -cr` after install.
APP_DIR="$ROOT_DIR/Main Screen.app"
echo "Creating app bundle..."
"$ROOT_DIR/scripts/make_app.sh" "$BIN_DIR" "$APP_DIR" "${SIDESCREEN_SIGN_IDENTITY:--}"
if [ -n "${SIDESCREEN_SIGN_IDENTITY:-}" ] && [ -n "${APPSTORE_API_KEY_P8:-}" ]; then
    "$ROOT_DIR/scripts/notarize.sh" "$APP_DIR"
fi
echo "  ✓ App signed"

echo ""
echo "Build successful!"
echo ""
echo "App: $APP_DIR"

# Create DMG with Applications symlink
echo ""
echo "Creating DMG..."
DMG_DIR=$(mktemp -d)
cp -R "$APP_DIR" "$DMG_DIR/"
ln -s /Applications "$DMG_DIR/Applications"
DMG_PATH="$ROOT_DIR/MainScreen-${VERSION}-mac-universal.dmg"
hdiutil create -volname "Main Screen" -srcfolder "$DMG_DIR" -ov -format UDZO "$DMG_PATH"
if [ -n "${SIDESCREEN_SIGN_IDENTITY:-}" ]; then
    codesign --sign "$SIDESCREEN_SIGN_IDENTITY" --timestamp "$DMG_PATH"
    if [ -n "${APPSTORE_API_KEY_P8:-}" ]; then "$ROOT_DIR/scripts/notarize.sh" "$DMG_PATH"; fi
fi
rm -rf "$DMG_DIR"
echo "DMG: $DMG_PATH"
