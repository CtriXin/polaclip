#!/bin/bash
# Builds PolaClip.app into ./build without needing an Xcode project.
# Usage: scripts/build-app.sh [debug|release]
# Universal (arm64 + x86_64), macOS 14+, Developer ID signed with the
# hardened runtime when an identity is available.
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="${1:-release}"
APP="build/PolaClip.app"
NAME="PolaClip"
BUNDLE_ID="io.github.ctrixin.polaclip"
VERSION="1.0.0"
BUILD_NUMBER="${BUILD_NUMBER:-36}"
GIT_COMMIT="${GIT_COMMIT:-$(git rev-parse --short HEAD 2>/dev/null || echo dev)}"
ICON="assets/brand/PolaClip.icns"
SOUNDS_DIR="assets/sounds"

[ -f "$ICON" ] || { echo "Missing $ICON" >&2; exit 1; }
[ -f "$SOUNDS_DIR/leica_m10_shutter.wav" ] || { echo "Missing $SOUNDS_DIR/leica_m10_shutter.wav" >&2; exit 1; }
[ -f "$SOUNDS_DIR/hasselblad_c500_shutter.wav" ] || { echo "Missing $SOUNDS_DIR/hasselblad_c500_shutter.wav" >&2; exit 1; }

# Builds one architecture and copies the binary to $OUT/PolaClip-<arch>.
# Some Command Line Tools SDKs ship a SwiftUI that needs a macro plugin they
# do not include; if the default SDK fails, retry with the newest 26 SDK.
build_arch() {
  local triple="$1-apple-macosx14.0"
  if [ -z "${SDKROOT:-}" ] && ! swift build -c "$CONFIG" --triple "$triple" >&2; then
    FALLBACK="$(ls -d /Library/Developer/CommandLineTools/SDKs/MacOSX26*.sdk 2>/dev/null | sort -V | tail -1)"
    [ -n "$FALLBACK" ] || exit 1
    echo "Retrying with $FALLBACK" >&2
    export SDKROOT="$FALLBACK"
  fi
  if [ -n "${SDKROOT:-}" ]; then swift build -c "$CONFIG" --triple "$triple" >&2; fi
  cp "$(swift build -c "$CONFIG" --triple "$triple" --show-bin-path)/$NAME" "$OUT/$NAME-$1"
}

OUT="$(mktemp -d)"
build_arch arm64
build_arch x86_64
lipo -create "$OUT/$NAME-arm64" "$OUT/$NAME-x86_64" -output "$OUT/$NAME"

# Replace the previous bundle (moved aside, never force-deleted in place).
if [ -e "$APP" ]; then
  TRASH="$(mktemp -d)/old"
  mv "$APP" "$TRASH"
fi
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/Sounds"
cp "$OUT/$NAME" "$APP/Contents/MacOS/$NAME"
cp "$ICON" "$APP/Contents/Resources/$NAME.icns"
cp "$SOUNDS_DIR"/*.wav "$APP/Contents/Resources/Sounds/"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>${NAME}</string>
  <key>CFBundleDisplayName</key><string>${NAME}</string>
  <key>CFBundleIdentifier</key><string>${BUNDLE_ID}</string>
  <key>CFBundleExecutable</key><string>${NAME}</string>
  <key>CFBundleIconFile</key><string>${NAME}.icns</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${BUILD_NUMBER}</string>
  <key>PolaClipGitCommit</key><string>${GIT_COMMIT}</string>
  <key>CFBundleDevelopmentRegion</key><string>zh_CN</string>
  <key>CFBundleLocalizations</key><array><string>zh_CN</string><string>en</string></array>
  <key>CFBundleURLTypes</key>
  <array>
    <dict>
      <key>CFBundleURLName</key><string>${BUNDLE_ID}</string>
      <key>CFBundleURLSchemes</key><array><string>polaclip</string></array>
    </dict>
  </array>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSHumanReadableCopyright</key><string>MIT License. Derived from Clipline / Tendedero.</string>
  <key>NSDesktopFolderUsageDescription</key>
  <string>PolaClip watches the folder where macOS saves your screenshots so new ones appear in the drawer.</string>
  <key>NSLocalNetworkUsageDescription</key>
  <string>PolaClip discovers nearby PolaClip devices on your local network and connects to your sync hub to share clipboard items across your devices.</string>
  <key>NSBonjourServices</key>
  <array>
    <string>_polaclip._tcp</string>
  </array>
  <key>NSAppTransportSecurity</key>
  <dict>
    <key>NSAllowsArbitraryLoads</key><true/>
  </dict>
</dict>
</plist>
PLIST

# Developer ID (or SIGN_IDENTITY) with hardened runtime + secure timestamp,
# as notarization requires. Without one, sign ad hoc so it still runs.
IDENTITY="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Developer ID Application/{print $2; exit}')}"
if [ -n "$IDENTITY" ]; then
  codesign --force --options runtime --timestamp --identifier "$BUNDLE_ID" --sign "$IDENTITY" "$APP"
  echo "Signed with Developer ID"
else
  codesign --force --deep --identifier "$BUNDLE_ID" --sign - "$APP" >/dev/null
  echo "WARNING: Signed ad hoc (no Developer ID found). Keychain-backed vault access and release acceptance are unavailable." >&2
fi
codesign --verify --deep --strict "$APP"
echo "Built $APP ($(lipo -archs "$APP/Contents/MacOS/$NAME"))"
