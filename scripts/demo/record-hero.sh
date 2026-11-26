#!/bin/bash
# Records the landing page's hero takes with the real app on its private
# demo stage (Sources/PolaClip/DemoMode.swift): ProRes masters plus a JSON
# sidecar each, into build/demo/. Encode them with scripts/demo/encode-hero.sh.
#
# Usage: scripts/demo/record-hero.sh [desktop] [mobile]      (default: both)
#
# Needs a MacBook with a notch, and Screen Recording + Accessibility granted
# to the terminal this runs in: the binary is executed directly (never via
# `open`), so it records and moves the pointer under the terminal's grants.
# Each take borrows the pointer for about 20 seconds (an unrecorded
# rehearsal, then the 8 s loop) and puts it back where it was; a take that
# was disturbed, or in which any beat failed, is rejected and shot again.
# An installed, running PolaClip is neither touched nor recorded.
set -euo pipefail
cd "$(dirname "$0")/../.."

OUT="${DEMO_OUT:-build/demo}"
ATTEMPTS="${DEMO_ATTEMPTS:-4}"
if [ "$#" -gt 0 ]; then PROFILES=("$@"); else PROFILES=(desktop mobile); fi

swift build -c release >&2
BIN="$(swift build -c release --show-bin-path)/PolaClip"
mkdir -p "$OUT"

# The stage wipes its preferences suite on exit, but the system still keeps
# an empty plist for a wiped domain. Once the process is gone, drop it.
drop_empty_demo_plist() {
  local plist="$HOME/Library/Preferences/io.github.ctrixin.polaclip.demo.plist"
  sleep 1
  if [ -f "$plist" ] && [ "$(plutil -p "$plist" 2>/dev/null | tr -d ' \n')" = "{}" ]; then rm -f -- "$plist"; fi
}
trap drop_empty_demo_plist EXIT

for profile in "${PROFILES[@]}"; do
  case "$profile" in desktop|mobile) ;; *) echo "Unknown profile: $profile" >&2; exit 2 ;; esac
  ok=0
  for attempt in $(seq 1 "$ATTEMPTS"); do
    echo "== $profile: take $attempt of $ATTEMPTS, hands off the mouse for ~20 s" >&2
    # Fixed hash seeds keep per-run tints (the link card) identical across takes.
    if SWIFT_DETERMINISTIC_HASHING=1 "$BIN" --demo --demo-profile "$profile" --demo-out "$OUT" \
        > "$OUT/hero-$profile.log"; then
      ok=1
      break
    fi
    echo "   rejected:" >&2
    sed -n '/"problems"/,/\]/p' "$OUT/hero-$profile.log" >&2 || true
    sleep 2
  done
  if [ "$ok" != 1 ]; then
    echo "No clean $profile take in $ATTEMPTS attempts (see $OUT/hero-$profile.log)" >&2
    exit 1
  fi
  echo "   kept: $OUT/hero-$profile-master.mov" >&2
done
echo "Next: scripts/demo/encode-hero.sh ${PROFILES[*]}" >&2
