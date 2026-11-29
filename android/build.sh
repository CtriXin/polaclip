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

# ONNX Runtime is the engine only: model weights are downloaded explicitly in Settings.
ORT_AAR="$OUT/libs/onnxruntime-android-1.20.0.aar"
ORT_JAR="$OUT/libs/onnxruntime-android-1.20.0.jar"
if [ ! -s "$ORT_AAR" ]; then
  curl -fsSL "https://repo.maven.apache.org/maven2/com/microsoft/onnxruntime/onnxruntime-android/1.20.0/onnxruntime-android-1.20.0.aar" -o "$ORT_AAR.part"
  mv "$ORT_AAR.part" "$ORT_AAR"
fi
unzip -p "$ORT_AAR" classes.jar > "$ORT_JAR"
mkdir -p "$OUT/native/lib/arm64-v8a"
unzip -p "$ORT_AAR" jni/arm64-v8a/libonnxruntime.so > "$OUT/native/lib/arm64-v8a/libonnxruntime.so"
unzip -p "$ORT_AAR" jni/arm64-v8a/libonnxruntime4j_jni.so > "$OUT/native/lib/arm64-v8a/libonnxruntime4j_jni.so"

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
  -classpath "$PLATFORM/android.jar:$ZXING_JAR:$ORT_JAR" \
  -d "$OUT/classes" \
  $(find src "$OUT/gen" -name '*.java')

# 3. Dex bytecode (app + ZXing QR decoder)
"$BUILD_TOOLS/d8" --min-api 26 --lib "$PLATFORM/android.jar" --output "$OUT/dex" \
  $(find "$OUT/classes" -name '*.class') "$ZXING_JAR" "$ORT_JAR"

# 4. Package, zipalign, sign
(cd "$OUT/dex" && zip -q -u ../unsigned.apk classes*.dex)
(cd "$OUT/native" && zip -q -0 ../unsigned.apk lib/arm64-v8a/*.so)
"$BUILD_TOOLS/zipalign" -f -p 4 "$OUT/unsigned.apk" "$OUT/aligned.apk"

# Signing — the keystore ALWAYS lives outside build/ so `clean` can never wipe it:
#   release : ${POLACLIP_KEYSTORE:-$HOME/.config/polaclip/android-release.jks}
#             (+ POLACLIP_KEYSTORE_PASS, POLACLIP_KEY_ALIAS, POLACLIP_KEY_PASS; passwords via env only)
#   local   : $HOME/.config/polaclip/polaclip-local.keystore — generated once, and an existing
#             build/debug.keystore is copied there on first run so the signature (e.g. the one
#             already installed on Fold 8) stays identical across clean builds.
STABLE_DIR="$HOME/.config/polaclip"
RELEASE_KS="${POLACLIP_KEYSTORE:-$STABLE_DIR/android-release.jks}"
LOCAL_KS="$STABLE_DIR/polaclip-local.keystore"

if [ -f "$RELEASE_KS" ]; then
  : "${POLACLIP_KEYSTORE_PASS:?set POLACLIP_KEYSTORE_PASS for $RELEASE_KS}"
  : "${POLACLIP_KEY_ALIAS:?set POLACLIP_KEY_ALIAS for $RELEASE_KS}"
  export POLACLIP_KEY_PASS="${POLACLIP_KEY_PASS:-$POLACLIP_KEYSTORE_PASS}"
  "$BUILD_TOOLS/apksigner" sign \
    --ks "$RELEASE_KS" \
    --ks-key-alias "$POLACLIP_KEY_ALIAS" \
    --ks-pass env:POLACLIP_KEYSTORE_PASS \
    --key-pass env:POLACLIP_KEY_PASS \
    --out "$OUT/PolaClip.apk" \
    "$OUT/aligned.apk"
  SIGN_DESC="release keystore $RELEASE_KS (alias $POLACLIP_KEY_ALIAS)"
else
  if [ -n "${POLACLIP_KEYSTORE:-}" ]; then
    echo "warning: POLACLIP_KEYSTORE set but file missing: $POLACLIP_KEYSTORE — falling back to local keystore" >&2
  fi
  mkdir -p "$STABLE_DIR"
  if [ ! -f "$LOCAL_KS" ]; then
    if [ -f "$OUT/debug.keystore" ]; then
      cp "$OUT/debug.keystore" "$LOCAL_KS"
      echo "Preserved existing debug keystore -> $LOCAL_KS (survives clean)"
    else
      keytool -genkeypair -v -keystore "$LOCAL_KS" -storepass android -alias androiddebugkey \
        -keypass android -keyalg RSA -keysize 2048 -validity 10000 \
        -dname "CN=PolaClip,O=PolaClip,C=CN" >/dev/null 2>&1
      echo "Generated local keystore -> $LOCAL_KS"
    fi
  fi
  # Keep build/debug.keystore in sync so any existing workflow that reads it still works.
  if [ ! -f "$OUT/debug.keystore" ]; then cp "$LOCAL_KS" "$OUT/debug.keystore"; fi
  "$BUILD_TOOLS/apksigner" sign \
    --ks "$LOCAL_KS" \
    --ks-pass pass:android \
    --key-pass pass:android \
    --out "$OUT/PolaClip.apk" \
    "$OUT/aligned.apk"
  SIGN_DESC="local keystore $LOCAL_KS — drop a release JKS at $RELEASE_KS (or set POLACLIP_KEYSTORE) for release builds"
fi

# Signature consistency is always visible: print the cert SHA-256 on every build.
FINGERPRINT="$("$BUILD_TOOLS/apksigner" verify --print-certs "$OUT/PolaClip.apk" 2>/dev/null | sed -n 's/.*SHA-256 digest: //p' | head -1)"
echo "Signed with $SIGN_DESC"
echo "Cert SHA-256: ${FINGERPRINT:-unavailable}"

ls -lh "$OUT/PolaClip.apk"
echo "Built $OUT/PolaClip.apk"
