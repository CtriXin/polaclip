#!/usr/bin/env bash
# JVM unit tests for the pure-Java (no Android classes) parts: OTP extraction, secret detection, pairing parser,
# clipboard privacy flags, bounded image cache, Markdown stripping, pinboard / history persistence, hub API
# (history pull, kick, LAN PIN exchange against an in-process HTTP server), canonical cross-platform pairing vectors
# (tests/pairing_vectors.tsv, shared with iOS), echo-only dedup, tombstones, fixed masking, AES-GCM sealed storage.
# Needs a JDK (javac + java) on PATH / JAVA_HOME.
set -euo pipefail
cd "$(dirname "$0")/.."
JAVAC="${JAVA_HOME:+$JAVA_HOME/bin/}javac"; JAVA="${JAVA_HOME:+$JAVA_HOME/bin/}java"
T="$(mktemp -d)"; trap 'rm -f "$T"/o/*.class 2>/dev/null; rm -f -- "$T"/o/io/github/ctrixin/polaclip/*.class 2>/dev/null; rmdir "$T"/o/io/github/ctrixin/polaclip "$T"/o/io/github/ctrixin "$T"/o/io/github "$T"/o/io "$T"/o "$T" 2>/dev/null || true' EXIT
P=src/io/github/ctrixin/polaclip
"$JAVAC" -d "$T/o" $P/OtpExtractor.java $P/SecretDetector.java $P/RelayCrypto.java $P/PairingParser.java $P/ClipPrivacy.java $P/ImageCache.java \
  $P/MiniJson.java $P/ClipItem.java $P/ClipFormat.java $P/MarkdownStripper.java $P/PinboardStore.java $P/HubApi.java $P/LanPairing.java \
  $P/EchoGuard.java $P/SecretBox.java \
  tests/OtpExtractorTest.java tests/HardeningTest.java tests/MarkdownStripperTest.java tests/PinboardStoreTest.java tests/HubApiTest.java \
  tests/PairingVectorsTest.java tests/SecurityHardeningTest.java tests/RelayCryptoTest.java
rc=0
for t in OtpExtractorTest HardeningTest MarkdownStripperTest PinboardStoreTest HubApiTest PairingVectorsTest SecurityHardeningTest RelayCryptoTest; do
  echo "== $t"
  "$JAVA" -cp "$T/o" "$t" || rc=1
done
exit $rc
