#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="FileShelf"
BUILD_DIR="$ROOT_DIR/build"
APP_BUNDLE="$BUILD_DIR/$APP_NAME.app"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$ROOT_DIR/Resources/Info.plist")"

DO_INSTALL=false
DO_DMG=false
for arg in "$@"; do
    case "$arg" in
        --install) DO_INSTALL=true ;;
        --dmg) DO_DMG=true ;;
        *) echo "Unknown option: $arg (supported: --install, --dmg)" >&2; exit 1 ;;
    esac
done

# Auto-detect persistent local code-signing cert (LocalShelfDev) so macOS TCC permissions
# survive rebuilds; fall back cleanly to ad-hoc signing (-) if not created yet.
if [[ -z "${SIGN_IDENTITY:-}" ]]; then
    if security find-identity -v -p codesigning 2>/dev/null | grep -q '"LocalShelfDev"'; then
        SIGN_IDENTITY="LocalShelfDev"
    else
        SIGN_IDENTITY="-"
    fi
fi

cd "$ROOT_DIR"

echo "==> Building $APP_NAME v$VERSION (release)..."
swift build -c release

BIN_PATH="$(swift build -c release --show-bin-path)/$APP_NAME"
if [[ ! -f "$BIN_PATH" ]]; then
    echo "Error: compiled binary not found at $BIN_PATH" >&2
    exit 1
fi

echo "==> Assembling $APP_BUNDLE..."
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"

cp "$BIN_PATH" "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
strip -x "$APP_BUNDLE/Contents/MacOS/$APP_NAME"

# Stamp the host macOS SDK version into LC_BUILD_VERSION so macOS 26/27 enables native
# Liquid Glass rendering instead of legacy macOS 14 compatibility mode.
SDK_VER="$(xcrun --show-sdk-version 2>/dev/null || true)"
if [[ -n "$SDK_VER" ]] && command -v vtool >/dev/null 2>&1; then
    vtool -set-build-version macos 14.0 "$SDK_VER" -replace \
        -output "$APP_BUNDLE/Contents/MacOS/$APP_NAME" \
        "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
fi

cp "$ROOT_DIR/Resources/Info.plist" "$APP_BUNDLE/Contents/Info.plist"
if [[ -f "$ROOT_DIR/Resources/AppIcon.icns" ]]; then
    cp "$ROOT_DIR/Resources/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
fi

echo "==> Signing with identity: $SIGN_IDENTITY"
codesign --force --deep --sign "$SIGN_IDENTITY" "$APP_BUNDLE"

echo "==> Bundle summary:"
du -sh "$APP_BUNDLE"
ls -lh "$APP_BUNDLE/Contents/MacOS/$APP_NAME"

if [[ "$DO_DMG" == true ]]; then
    DMG_PATH="$BUILD_DIR/${APP_NAME}-${VERSION}.dmg"
    STAGE_DIR="$BUILD_DIR/dmg-stage"
    echo "==> Packaging DMG: $DMG_PATH..."
    rm -rf "$STAGE_DIR" "$DMG_PATH"
    mkdir -p "$STAGE_DIR"
    cp -R "$APP_BUNDLE" "$STAGE_DIR/"
    ln -s /Applications "$STAGE_DIR/Applications"
    hdiutil create -volname "$APP_NAME" -srcfolder "$STAGE_DIR" -ov -format UDZO "$DMG_PATH" >/dev/null
    rm -rf "$STAGE_DIR"
    ls -lh "$DMG_PATH"
fi

if [[ "$DO_INSTALL" == true ]]; then
    echo "==> Installing to /Applications/$APP_NAME.app..."
    pkill -x "$APP_NAME" 2>/dev/null || true
    sleep 0.4
    rm -rf "/Applications/$APP_NAME.app"
    cp -R "$APP_BUNDLE" "/Applications/$APP_NAME.app"
    # Remove duplicate build copy so macOS LaunchServices & TCC only see /Applications/FileShelf.app.
    rm -rf "$APP_BUNDLE"
    open "/Applications/$APP_NAME.app"
    echo "==> Launched /Applications/$APP_NAME.app"
fi

echo "==> Done."
