#!/usr/bin/env bash
# JVM unit tests for the pure-Java (no Android classes) parts of PolaClip Android:
#   - Gate 1  V3VectorsTest       — PROTOCOL_V3 §14: all 87 vectors + 20 negative tamper cases in ../spec/v3/vectors.json
#                                   (+ P-256 off-curve rejection) recomputed by the Android V3Crypto implementation
#   - Gate 2  V3RelayInteropTest  — real Java ↔ Go: builds ../relay/cmd/polaclip-relay and drives the same V3Sync engine
#                                   the APK runs through it (pairing + SAS, E2EE text/image/OTP, LAN direct, kick + epoch,
#                                   offline mailbox catch-up, public-profile 429 quota)
#   - OTP extraction, secret detection, clipboard privacy, image cache, Markdown stripping, pinboard persistence,
#     echo-only dedup, tombstones, fixed masking, AES-GCM sealed storage, v3 link rejection / confirmation text.
# Needs a JDK 11+ (javac + java) on PATH / JAVA_HOME, and Go 1.22+ for Gate 2.
set -euo pipefail
cd "$(dirname "$0")/.."
JAVAC="${JAVA_HOME:+$JAVA_HOME/bin/}javac"; JAVA="${JAVA_HOME:+$JAVA_HOME/bin/}java"
T="$(mktemp -d)"
cleanup() {
  find "$T" -type f -delete 2>/dev/null || true
  find "$T" -depth -type d -exec rmdir {} \; 2>/dev/null || true
}
trap cleanup EXIT
P=src/io/github/ctrixin/polaclip
"$JAVAC" -encoding UTF-8 -d "$T/o" \
  $P/GroupCredentialWrite.java $P/ScreenshotSource.java $P/OtpExtractor.java $P/SecretDetector.java $P/ClipPrivacy.java $P/ImageCache.java $P/CacheHealthManager.java \
  $P/MiniJson.java $P/ClipItem.java $P/ClipFormat.java $P/MarkdownStripper.java $P/PinboardStore.java \
  $P/EchoGuard.java $P/SecretBox.java $P/VaultExport.java $P/NotSecretOverrides.java $P/PinSyncAgent.java \
  $P/RelayConfig.java $P/ShareIntake.java $P/V3Crypto.java $P/V3Net.java $P/V3Pairing.java $P/PinSyncCore.java $P/V3Sync.java \
  $P/TextTokenizer.java $P/GuidePolicy.java $P/GuideSample.java $P/OcrPostProcess.java $P/OcrModelMetadata.java \
  $P/TempCrypto.java $P/AppUpdaterCore.java tests/TempCryptoUpdaterTest.java \
  tests/OtpExtractorTest.java tests/HardeningTest.java tests/MarkdownStripperTest.java tests/PinboardStoreTest.java \
  tests/SecurityHardeningTest.java tests/VaultV2Test.java tests/PinSyncVectorsTest.java tests/AuditHardeningTest.java \
  tests/V3VectorsTest.java tests/V3PairWindowTest.java tests/V3RelayInteropTest.java tests/AndroidRound2RegressionTest.java tests/AndroidRound3RegressionTest.java \
  tests/TextTokenizerTest.java tests/OcrPostProcessTest.java tests/SecretDetectorValueTest.java tests/OcrModelMetadataTest.java \
  tests/GuidePolicyTest.java tests/CacheHealthManagerTest.java

GO="$(command -v go || true)"
[ -z "$GO" ] && [ -x /opt/homebrew/bin/go ] && GO=/opt/homebrew/bin/go
[ -z "$GO" ] && [ -x /usr/local/go/bin/go ] && GO=/usr/local/go/bin/go
RELAY_BIN="$T/polaclip-relay"
if [ -n "$GO" ]; then
  (cd ../relay && GOFLAGS=-mod=mod "$GO" build -o "$RELAY_BIN" ./cmd/polaclip-relay)
fi

rc=0; suites=0; passed=0
run() {
  suites=$((suites + 1))
  echo "== $1"
  if "$JAVA" -cp "$T/o" "$@"; then passed=$((passed + 1)); else rc=1; echo "!! $1 FAILED"; fi
}
for t in OtpExtractorTest HardeningTest MarkdownStripperTest PinboardStoreTest SecurityHardeningTest VaultV2Test AuditHardeningTest; do run "$t"; done
run TextTokenizerTest
run GuidePolicyTest
run io.github.ctrixin.polaclip.CacheHealthManagerTest
run OcrPostProcessTest
run SecretDetectorValueTest
run OcrModelMetadataTest
run io.github.ctrixin.polaclip.AndroidRound2RegressionTest
run io.github.ctrixin.polaclip.AndroidRound3RegressionTest
run TempCryptoUpdaterTest
run PinSyncVectorsTest ../spec/pin-sync-vectors.json
run V3VectorsTest ../spec/v3/vectors.json
run V3PairWindowTest ../spec/v3/vectors.json
if [ -x "$RELAY_BIN" ]; then
  mkdir -p "$T/interop"
  run V3RelayInteropTest "$RELAY_BIN" "$T/interop"
else
  echo "!! Gate 2 needs Go to build ../relay/cmd/polaclip-relay"; rc=1
fi
echo "SUITES $passed/$suites passed"
exit $rc
