#!/usr/bin/env bash
# Binary-level keyboard isolation check, to run after an Xcode build:
#   ios/tests/check-keyboard-binary.sh <path/to/PolaClipKeyboard.appex>
# Fails when the built keyboard extension contains any Pinboard / vault symbol or string, or any Keychain /
# Protocol v3 / network / LocalAuthentication symbol. (run-tests.sh covers the same rule at source and
# type-check level; this looks at what was actually linked.)
set -euo pipefail
APPEX="${1:?usage: check-keyboard-binary.sh <PolaClipKeyboard.appex>}"
[[ -d "$APPEX" ]] || { echo "FAIL  not an .appex bundle: $APPEX" >&2; exit 1; }
PATTERN='[Pp]inboard|PinSync|SharePayloadValidation|ShareViewController|PolaClipSyncClient|ScreenshotCollector|SendLatestScreenshotIntent|SendClipboardToPolaClipIntent|pcvault|PinItem|PinGroup|polaclip\.vault|SecItem|kSecAttr|Keychain|V3SyncEngine|V3Crypto|V3Net|RelayConfig|URLSession|NWConnection|LAContext|VNRecognizeText|VNImageRequest|NLTokenizer|PhotosPicker|ImageOCROverlaySheet|BigBangSheet'
status=0
found=0
while IFS= read -r -d '' bin; do
  file "$bin" | grep -q 'Mach-O' || continue
  found=1
  hits="$( { nm -a "$bin" 2>/dev/null; strings -a "$bin"; } | grep -E -c "$PATTERN" || true)"
  if [[ "$hits" != "0" ]]; then
    echo "FAIL  $(basename "$bin"): $hits forbidden symbol / string hits"
    { nm -a "$bin" 2>/dev/null; strings -a "$bin"; } | grep -E "$PATTERN" | sort -u | head -10
    status=1
  else
    echo "ok    $(basename "$bin"): zero Pinboard / Vault / Keychain / V3 / network symbols"
  fi
done < <(find "$APPEX" -type f -print0)
[[ "$found" == 1 ]] || { echo "FAIL  no Mach-O binary found in $APPEX" >&2; exit 1; }
exit "$status"
