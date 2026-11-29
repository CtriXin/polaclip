#!/usr/bin/env bash
# Optional real ONNX inference acceptance: models remain outside the APK.
set -euo pipefail
cd "$(dirname "$0")/.."
JAVAC="${JAVA_HOME:+$JAVA_HOME/bin/}javac"; JAVA="${JAVA_HOME:+$JAVA_HOME/bin/}java"
mkdir -p build/libs build/host-ocr build/host-models
JAR=build/libs/onnxruntime-host-1.20.0.jar
if [ ! -s "$JAR" ]; then
  curl -fsSL https://repo.maven.apache.org/maven2/com/microsoft/onnxruntime/onnxruntime/1.20.0/onnxruntime-1.20.0.jar -o "$JAR.part"
  mv "$JAR.part" "$JAR"
fi
PACK=build/ppocrv4-mobile-zh-en-v1.zip
if [ ! -s "$PACK" ]; then
  curl -fsSL https://polaclip.evilsngx.ccwu.cc/downloads/models/ppocrv4-mobile-zh-en-v1.zip -o "$PACK"
fi
HASH="$(shasum -a 256 "$PACK" | cut -d ' ' -f 1)"
[ "$HASH" = 98d485e31ccfa8b444a5699ab2ca4746e74266809cb5c7be63c48409f70123c3 ]
unzip -oq "$PACK" -d build/host-models
"$JAVAC" -encoding UTF-8 -cp "$JAR" -d build/host-ocr src/io/github/ctrixin/polaclip/OcrPostProcess.java tests/OcrHostInferenceTest.java
"$JAVA" -cp "build/host-ocr:$JAR" OcrHostInferenceTest build/host-models tests/fixtures/ocr-zh-en.png
