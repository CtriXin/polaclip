#!/usr/bin/env bash
# Host-side tests for the iOS Shared Protocol v3 code (PROTOCOL_V3.md v3.0-rc3), compiled with swiftc for macOS
# with -warnings-as-errors:
#   Gate 1  V3VectorsTests      — spec/v3/vectors.json 87/87 vectors + 20 negative tamper cases (+ window / URI models)
#   Gate 2  V3RelayInteropTests — the shipped V3SyncEngine against a real Go polaclip-relay (private + public profiles)
#           SharedLogicTests    — privacy masking, Markdown stripper, §8 intake (all v2 pairing vectors refused)
#           PinboardTests       — main-app 常驻库 Vault v2: lock-on-error (never overwrites), rolling backups, .pcvault
#                                 round-trip, secret 备注名 guard, retention, 5-min biometric grace, keyboard isolation
#   Gate K  the keyboard extension type-checks from ONLY its own sources + the allow-listed Shared files, i.e. it
#           cannot depend on Pinboard / Vault / Keychain / Protocol v3 / network code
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
# Main-app-only Pinboard core (Foundation / CryptoKit / CommonCrypto / Security; no UIKit) + the 传输路径 copy.
PINBOARD=../PolaClip/Pinboard
swiftc -swift-version 5 -warnings-as-errors -O -o "$OUT/shared-logic-tests" \
  "$SHARED/V3Crypto.swift" "$SHARED/V3Net.swift" "$SHARED/V3SyncEngine.swift" "$SHARED/RelayConfig.swift" \
  "$SHARED/V3PairingIntake.swift" "$SHARED/PolaClipSecurity.swift" "$SHARED/PolaClipKeychain.swift" \
  "$SHARED/PolaClipSharedStore.swift" "$SHARED/PolaClipMarkdownStripper.swift" \
  "$SHARED/PolaClipDedup.swift" \
  ../PolaClip/CacheHealthManager.swift \
  "$PINBOARD/PinboardModel.swift" "$PINBOARD/PinboardVault.swift" "$PINBOARD/PinboardPolicy.swift" \
  "$PINBOARD/PinboardBackup.swift" "$PINBOARD/PinboardStore.swift" "$PINBOARD/PinSyncCore.swift" "$PINBOARD/PinboardSync.swift" \
  ../PolaClip/NotSecretOverrides.swift ../PolaClip/RouteLabel.swift \
  ../PolaClipShare/SharePayloadValidation.swift \
  ../PolaClip/TempSessionCore.swift \
  ../PolaClip/TextTokenizer.swift ../PolaClip/SecretRevealDuration.swift ../PolaClip/ImageOCR.swift \
  ../PolaClip/GuideState.swift \
  TestSupport.swift TestHTTPServer.swift V3PairWindow.swift V3TestOwner.swift \
  V3VectorsTests.swift Build10Tests.swift SharedLogicTests.swift PinboardTests.swift PinSyncVectorsTests.swift Track3Tests.swift V3RelayInteropTests.swift main.swift

# Gate K: compile the keyboard extension in isolation for the iOS Simulator SDK. The file list is the keyboard
# target's real source set (PolaClipKeyboard/ + the Shared files project.yml does not exclude; PinboardTests asserts
# that allow-list against project.yml), so any reference to a Pinboard / Keychain / V3 / network type fails here.
if SDK="$(xcrun --sdk iphonesimulator --show-sdk-path 2>/dev/null)" && [[ -n "$SDK" ]]; then
  swiftc -typecheck -swift-version 5 -warnings-as-errors -application-extension \
    -sdk "$SDK" -target "$(uname -m)-apple-ios17.0-simulator" \
    ../PolaClipKeyboard/*.swift \
    "$SHARED/PolaClipMarkdownStripper.swift" "$SHARED/PolaClipSecurity.swift" "$SHARED/PolaClipSharedStore.swift"
  echo "Gate K — keyboard extension type-checks in isolation (zero Pinboard / Vault / Keychain / V3 / network dependencies)"
else
  echo "SKIP  Gate K — iOS Simulator SDK not found (install Xcode to run the keyboard isolation compile check)"
fi

"$OUT/shared-logic-tests" "$ROOT/spec/v3/vectors.json" "$ROOT/android/tests/pairing_vectors.tsv" "$OUT/polaclip-relay" "$ROOT/ios"
