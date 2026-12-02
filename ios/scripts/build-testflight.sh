#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

UPLOAD=0
if [[ "${1:-}" == "--upload" ]]; then
  UPLOAD=1
fi

command -v xcodebuild >/dev/null || { echo "xcodebuild is required on macOS with Xcode 15+" >&2; exit 1; }

# Resolve DEVELOPMENT_TEAM from env or untracked Local.xcconfig (never hardcoded in Git)
if [[ -z "${DEVELOPMENT_TEAM:-}" && -f Local.xcconfig ]]; then
  DEVELOPMENT_TEAM="$(awk -F'=' '/^[[:space:]]*DEVELOPMENT_TEAM[[:space:]]*=/{gsub(/[[:space:]]/,"",$2); print $2; exit}' Local.xcconfig)"
fi
if [[ -z "${DEVELOPMENT_TEAM:-}" ]]; then
  echo "DEVELOPMENT_TEAM is not set. Export DEVELOPMENT_TEAM=<YOUR_TEAM_ID> or create ios/Local.xcconfig." >&2
  exit 1
fi

# Auto-load local untracked App Store Connect API credentials (~/.config/polaclip/asc.env, 0600)
# so xcodebuild never fails with "Failed to Use Accounts" or prompts interactively.
if [[ -z "${ASC_KEY_PATH:-}" && -f "$HOME/.config/polaclip/asc.env" ]]; then
  # shellcheck disable=SC1090
  source "$HOME/.config/polaclip/asc.env"
fi

ASC_AUTH_ARGS=()
if [[ -n "${ASC_KEY_PATH:-}" && -f "${ASC_KEY_PATH}" && -n "${ASC_KEY_ID:-}" && -n "${ASC_ISSUER_ID:-}" ]]; then
  ASC_AUTH_ARGS=(
    -authenticationKeyPath "${ASC_KEY_PATH}"
    -authenticationKeyID "${ASC_KEY_ID}"
    -authenticationKeyIssuerID "${ASC_ISSUER_ID}"
  )
fi

if command -v xcodegen >/dev/null; then
  xcodegen generate
elif /usr/bin/grep -Fq 'scripts/prepare-app-info.sh' PolaClip.xcodeproj/project.pbxproj 2>/dev/null; then
  echo "xcodegen not found; using the existing generated project with PiP-linked plist processing" >&2
else
  echo "Generate the current Xcode project with xcodegen before archiving." >&2
  exit 1
fi

mkdir -p build
DEST="export"
if [[ "${UPLOAD}" -eq 1 ]]; then
  DEST="upload"
fi

cat > build/ExportOptions.plist <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>destination</key>
  <string>${DEST}</string>
  <key>method</key>
  <string>app-store-connect</string>
  <key>teamID</key>
  <string>${DEVELOPMENT_TEAM}</string>
  <key>signingStyle</key>
  <string>automatic</string>
  <key>stripSwiftSymbols</key>
  <true/>
</dict>
</plist>
EOF

xcodebuild \
  -project PolaClip.xcodeproj \
  -scheme PolaClip \
  -configuration Release \
  -destination "generic/platform=iOS" \
  -archivePath build/PolaClip.xcarchive \
  -allowProvisioningUpdates \
  "${ASC_AUTH_ARGS[@]}" \
  DEVELOPMENT_TEAM="${DEVELOPMENT_TEAM}" \
  archive

if [[ -x tests/check-keyboard-binary.sh ]]; then
  bash tests/check-keyboard-binary.sh build/PolaClip.xcarchive
fi

xcodebuild \
  -exportArchive \
  -archivePath build/PolaClip.xcarchive \
  -exportOptionsPlist build/ExportOptions.plist \
  -exportPath build/export \
  -allowProvisioningUpdates \
  "${ASC_AUTH_ARGS[@]}"

if [[ "${UPLOAD}" -eq 1 ]]; then
  printf '%s\n' 'Uploaded PolaClip to App Store Connect / TestFlight.'
else
  printf '%s\n' 'Built build/export/PolaClip.ipa — pass --upload or use Transporter / Xcode Organizer.'
fi
