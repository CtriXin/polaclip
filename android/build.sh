#!/usr/bin/env bash
# PolaClip Android (io.github.ctrixin.polaclip).
# Honors ANDROID_HOME / ANDROID_SDK_ROOT and JAVA_HOME (needs JDK 11+ and build-tools + a platform).
# Zero-Gradle ultra-fast APK builder using Android SDK build-tools directly.
# Bundles ZXing core (pure Java QR decoder) for zero-Play-Services in-app QR pairing.
set -euo pipefail
cd "$(dirname "$0")"

if [ -n "${JAVA_HOME:-}" ] && [ -x "$JAVA_HOME/bin/javac" ]; then export PATH="$JAVA_HOME/bin:$PATH"; fi
SDK="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-$HOME/Library/Android/sdk}}"
PLATFORM="$(ls -d "$SDK"/platforms/android-* 2>/dev/null | sort -V | tail -1)"
BUILD_TOOLS="$(ls -d "$SDK"/build-tools/* 2>/dev/null | sort -V | tail -1)"
if [ -z "$PLATFORM" ] || [ -z "$BUILD_TOOLS" ]; then
  echo "Android SDK platforms / build-tools not found in $SDK" >&2
  exit 1
fi

OUT="build"
mkdir -p "$OUT/gen" "$OUT/classes" "$OUT/dex" "$OUT/libs"

ZXING_JAR="$OUT/libs/zxing-core-3.5.3.jar"
if [ ! -f "$ZXING_JAR" ]; then
  curl -fsSL "https://repo1.maven.org/maven2/com/google/zxing/core/3.5.3/core-3.5.3.jar" -o "$ZXING_JAR"
fi

# 1. Compile XML resources
"$BUILD_TOOLS/aapt2" compile --dir res -o "$OUT/res.zip"
"$BUILD_TOOLS/aapt2" link \
  -I "$PLATFORM/android.jar" \
  --manifest AndroidManifest.xml \
  --java "$OUT/gen" \
  -o "$OUT/unsigned.apk" \
  "$OUT/res.zip"

# 2. Compile Java sources
javac --release 11 \
  -classpath "$PLATFORM/android.jar:$ZXING_JAR" \
  -d "$OUT/classes" \
  $(find src "$OUT/gen" -name '*.java')

# 3. Dex bytecode (app + ZXing QR decoder)
"$BUILD_TOOLS/d8" --min-api 26 --lib "$PLATFORM/android.jar" --output "$OUT/dex" \
  $(find "$OUT/classes" -name '*.class') "$ZXING_JAR"

# 4. Package, zipalign, sign
(cd "$OUT/dex" && zip -q -u ../unsigned.apk classes*.dex)
"$BUILD_TOOLS/zipalign" -f 4 "$OUT/unsigned.apk" "$OUT/aligned.apk"

# Release signing: set POLACLIP_KEYSTORE (+ POLACLIP_KEYSTORE_PASS, POLACLIP_KEY_ALIAS, POLACLIP_KEY_PASS).
# Passwords are handed to apksigner via env: so they never appear on the command line.
# When POLACLIP_KEYSTORE is unset, a local debug keystore (build/debug.keystore) is generated / reused.
if [ -n "${POLACLIP_KEYSTORE:-}" ]; then
  : "${POLACLIP_KEYSTORE_PASS:?set POLACLIP_KEYSTORE_PASS for $POLACLIP_KEYSTORE}"
  : "${POLACLIP_KEY_ALIAS:?set POLACLIP_KEY_ALIAS for $POLACLIP_KEYSTORE}"
  [ -f "$POLACLIP_KEYSTORE" ] || { echo "POLACLIP_KEYSTORE not found: $POLACLIP_KEYSTORE" >&2; exit 1; }
  export POLACLIP_KEY_PASS="${POLACLIP_KEY_PASS:-$POLACLIP_KEYSTORE_PASS}"
  "$BUILD_TOOLS/apksigner" sign \
    --ks "$POLACLIP_KEYSTORE" \
    --ks-key-alias "$POLACLIP_KEY_ALIAS" \
    --ks-pass env:POLACLIP_KEYSTORE_PASS \
    --key-pass env:POLACLIP_KEY_PASS \
    --out "$OUT/PolaClip.apk" \
    "$OUT/aligned.apk"
  echo "Signed with release keystore (alias $POLACLIP_KEY_ALIAS)"
else
  KEYSTORE="$OUT/debug.keystore"
  if [ ! -f "$KEYSTORE" ]; then
    keytool -genkeypair -v -keystore "$KEYSTORE" -storepass android -alias androiddebugkey \
      -keypass android -keyalg RSA -keysize 2048 -validity 10000 \
      -dname "CN=PolaClip,O=PolaClip,C=CN" >/dev/null 2>&1
  fi
  "$BUILD_TOOLS/apksigner" sign \
    --ks "$KEYSTORE" \
    --ks-pass pass:android \
    --key-pass pass:android \
    --out "$OUT/PolaClip.apk" \
    "$OUT/aligned.apk"
  echo "Signed with local debug keystore ($KEYSTORE) — set POLACLIP_KEYSTORE for release builds"
fi

ls -lh "$OUT/PolaClip.apk"
echo "Built $OUT/PolaClip.apk"
