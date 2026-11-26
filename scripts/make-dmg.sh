#!/bin/bash
# Builds PolaClip.app and packs it into build/PolaClip-<version>.dmg, then
# signs, notarizes (keychain profile, default clipline-notary) and staples.
# Usage: scripts/make-dmg.sh
set -euo pipefail
cd "$(dirname "$0")/.."

scripts/build-app.sh release
APP="build/PolaClip.app"
NAME="PolaClip"
codesign -dvvv "$APP" 2>&1 | grep 'Authority=Developer ID Application:' >/dev/null || {
  echo "ERROR: $APP is not Developer ID signed; refusing to make a release DMG." >&2
  exit 1
}
VERSION="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$APP/Contents/Info.plist")"
DMG="build/$NAME-$VERSION.dmg"

WORK="$(mktemp -d)"
STAGE="$WORK/stage"
mkdir -p "$STAGE/.background"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
swift scripts/make-dmg-background.swift "$WORK/bg1x.png" 1
swift scripts/make-dmg-background.swift "$WORK/bg2x.png" 2
tiffutil -cathidpicheck "$WORK/bg1x.png" "$WORK/bg2x.png" -out "$STAGE/.background/background.tiff" >/dev/null

RW="$WORK/rw.dmg"
hdiutil create -quiet -srcfolder "$STAGE" -volname "$NAME" -fs HFS+ -format UDRW -size 80m "$RW"
MOUNT="$(hdiutil attach -readwrite -noverify -noautoopen "$RW" | awk -F'\t' '/\/Volumes\//{print $NF}')"

if command -v aerospace >/dev/null && pgrep -qx AeroSpace; then
  aerospace enable off
  trap 'aerospace enable on' EXIT
fi

# Finder layout needs Automation permission; without it the image still works.
osascript <<OSA || echo "Finder layout skipped"
tell application "Finder"
  tell disk "$NAME"
    open
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    set the bounds of container window to {200, 120, 800, 528}
    set opts to the icon view options of container window
    set arrangement of opts to not arranged
    set icon size of opts to 112
    set text size of opts to 13
    set background picture of opts to file ".background:background.tiff"
    set position of item "$NAME.app" of container window to {160, 190}
    set position of item "Applications" of container window to {440, 190}
    set the bounds of container window to {200, 120, 800, 528}
    update without registering applications
    delay 1
    close
  end tell
end tell
OSA

chmod -Rf go-w "$MOUNT" || true
sync
hdiutil detach -quiet "$MOUNT"
[ -e "$DMG" ] && mv "$DMG" "$WORK/old.dmg"
hdiutil convert -quiet "$RW" -format UDZO -imagekey zlib-level=9 -o "$DMG"
echo "Built $DMG"

IDENTITY="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Developer ID Application/{print $2; exit}')}"
PROFILE="${NOTARY_PROFILE:-clipline-notary}"
NOTARIZED=0
if [ -n "$IDENTITY" ]; then
  codesign --force --timestamp --sign "$IDENTITY" "$DMG"
  echo "Signed $DMG with Developer ID"
  if PROBE="$(xcrun notarytool history --keychain-profile "$PROFILE" 2>&1)"; then
    echo "Notarizing with profile $PROFILE, this usually takes a few minutes..."
    if xcrun notarytool submit "$DMG" --keychain-profile "$PROFILE" --wait >"$WORK/notary.log" 2>&1 && grep -q "status: Accepted" "$WORK/notary.log"; then
      cat "$WORK/notary.log"
      xcrun stapler staple "$DMG"
      xcrun stapler validate "$DMG"
      xcrun stapler staple "$APP" || true
      NOTARIZED=1
    else
      cat "$WORK/notary.log"
      echo "NOTARIZATION FAILED: see the log above." >&2
    fi
  else
    echo "NOTARIZATION SKIPPED: profile $PROFILE unusable: $(echo "$PROBE" | head -1)"
  fi
fi
hdiutil verify -quiet "$DMG" && echo "DMG checksum verified"
if [ "$NOTARIZED" = 1 ]; then
  spctl --assess --type open --context context:primary-signature --verbose=2 "$DMG" || true
else
  echo "Note: $DMG is signed but NOT notarized; Gatekeeper will warn on other Macs."
fi
