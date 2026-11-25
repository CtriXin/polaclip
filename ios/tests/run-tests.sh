#!/usr/bin/env bash
# Host-side unit tests for the pure iOS Shared logic (pairing parser + privacy rules), compiled with swiftc for macOS.
# The pairing vectors are the canonical cross-platform set in android/tests/pairing_vectors.tsv.
set -euo pipefail
cd "$(dirname "$0")"
OUT="$(mktemp -d)"
trap 'rm -f -- "$OUT/shared-logic-tests"; rmdir "$OUT" 2>/dev/null || true' EXIT
swiftc -swift-version 5 -warnings-as-errors -o "$OUT/shared-logic-tests" \
  ../Shared/PolaClipPairing.swift ../Shared/PolaClipSecurity.swift \
  ../Shared/PolaClipRelayCrypto.swift ../Shared/PolaClipMarkdownStripper.swift main.swift
"$OUT/shared-logic-tests" ../../android/tests/pairing_vectors.tsv
