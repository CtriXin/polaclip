#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
command -v xcodebuild >/dev/null || { echo "xcodebuild is required on macOS with Xcode 15+" >&2; exit 1; }
command -v xcodegen >/dev/null && xcodegen generate || echo "xcodegen not found; using checked-in PolaClip.xcodeproj" >&2
xcodebuild -project PolaClip.xcodeproj -scheme PolaClip -configuration Release -archivePath build/PolaClip.xcarchive archive DEVELOPMENT_TEAM=2HJP9YYL3H
xcodebuild -exportArchive -archivePath build/PolaClip.xcarchive -exportOptionsPlist ExportOptions.plist -exportPath build/export
printf '%s\n' 'Upload build/export/PolaClip.ipa with Transporter or xcrun altool.'
printf '%s\n' 'Apple Developer Portal: register App IDs io.github.ctrixin.polaclip, .keyboard, .share and enable App Groups group.io.github.ctrixin.polaclip before first archive.'
