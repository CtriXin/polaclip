#!/usr/bin/env bash
# Host-side tests for the iOS Shared Protocol v3 code (PROTOCOL_V3.md v3.0-rc3), compiled with swiftc for macOS
# with -warnings-as-errors:
#   Gate 1  V3VectorsTests      — spec/v3/vectors.json 87/87 vectors + 20 negative tamper cases (+ window / URI models)
#   Gate 2  V3RelayInteropTests — the shipped V3SyncEngine against a real Go polaclip-relay (private + public profiles)
#           SharedLogicTests    — privacy masking, Markdown stripper, §8 intake (all v2 pairing vectors refused)
set -euo pipefail
cd "$(dirname "$0")"
ROOT="$(cd ../.. && pwd)"
OUT="$(mktemp -d)"
cleanup() { rm -f -- "$OUT/shared-logic-tests" "$OUT/polaclip-relay"; rmdir "$OUT" 2>/dev/null || true; }
trap cleanup EXIT

export PATH="/opt/homebrew/bin:/usr/local/go/bin:/usr/local/bin:$PATH"
command -v go >/dev/null || { echo "FAIL  Go toolchain is required for Gate 2 (polaclip-relay interop)" >&2; exit 1; }
( cd "$ROOT/relay" && go build -o "$OUT/polaclip-relay" ./cmd/polaclip-relay )

SHARED=../Shared
swiftc -swift-version 5 -warnings-as-errors -O -o "$OUT/shared-logic-tests" \
  "$SHARED/V3Crypto.swift" "$SHARED/V3Net.swift" "$SHARED/V3SyncEngine.swift" "$SHARED/RelayConfig.swift" \
  "$SHARED/V3PairingIntake.swift" "$SHARED/PolaClipSecurity.swift" "$SHARED/PolaClipKeychain.swift" \
  "$SHARED/PolaClipSharedStore.swift" "$SHARED/PolaClipMarkdownStripper.swift" \
  TestSupport.swift TestHTTPServer.swift V3PairWindow.swift V3TestOwner.swift \
  V3VectorsTests.swift SharedLogicTests.swift V3RelayInteropTests.swift main.swift

"$OUT/shared-logic-tests" "$ROOT/spec/v3/vectors.json" "$ROOT/android/tests/pairing_vectors.tsv" "$OUT/polaclip-relay"
