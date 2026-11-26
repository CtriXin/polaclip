#!/bin/bash
# Build a plist from the same effective condition list Swift receives.
set -euo pipefail
input="${1:?input plist required}"
output="${2:?output plist required}"
conditions="${3:-}"

mkdir -p "$(dirname "$output")"
cp "$input" "$output"
/usr/libexec/PlistBuddy -c 'Delete :UIBackgroundModes' "$output" 2>/dev/null || true
case " $conditions " in
  *" POLACLIP_ENABLE_PIP_AUDIO "*)
    /usr/libexec/PlistBuddy -c 'Add :UIBackgroundModes array' -c 'Add :UIBackgroundModes:0 string audio' "$output"
    ;;
esac
