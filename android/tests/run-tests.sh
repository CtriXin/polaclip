#!/usr/bin/env bash
# JVM unit tests for the pure-Java (no Android classes) parts: OTP extraction, secret detection,
# pairing parser, clipboard privacy flags, bounded image cache.  Needs a JDK (javac + java) on PATH / JAVA_HOME.
set -euo pipefail
cd "$(dirname "$0")/.."
JAVAC="${JAVA_HOME:+$JAVA_HOME/bin/}javac"; JAVA="${JAVA_HOME:+$JAVA_HOME/bin/}java"
T="$(mktemp -d)"; trap 'rmdir "$T" 2>/dev/null || true' EXIT
P=src/io/github/ctrixin/polaclip
"$JAVAC" -d "$T/o" $P/OtpExtractor.java $P/SecretDetector.java $P/PairingParser.java $P/ClipPrivacy.java $P/ImageCache.java \
  tests/OtpExtractorTest.java tests/HardeningTest.java
"$JAVA" -cp "$T/o" OtpExtractorTest
"$JAVA" -cp "$T/o" HardeningTest
