#!/bin/bash
# Publishes or updates a GitHub Release on CtriXin/polaclip with pre-built
# macOS / Windows / Android installers and SHA256SUMS.txt so download traffic
# is served by GitHub's global CDN rather than the relay VPS.
#
# Usage:
#   scripts/publish-github-release.sh <tag> <assets-dir> [notes-file]
#
# Example:
#   scripts/publish-github-release.sh v1.0.0 /tmp/polaclip-release
set -euo pipefail

if [ "$#" -lt 2 ]; then
  echo "Usage: $0 <tag> <assets-dir> [notes-file]" >&2
  exit 2
fi

TAG="$1"
ASSETS_DIR="$2"
NOTES_FILE="${3:-}"
REPO="${GITHUB_REPO:-CtriXin/polaclip}"

command -v gh >/dev/null || { echo "gh CLI is required (brew install gh)" >&2; exit 1; }
[ -d "$ASSETS_DIR" ] || { echo "Assets directory not found: $ASSETS_DIR" >&2; exit 1; }

FILES=()
for name in PolaClip-1.0.0.dmg PolaClip-Windows.zip PolaClip.apk; do
  if [ -f "$ASSETS_DIR/$name" ]; then
    FILES+=("$ASSETS_DIR/$name")
  fi
done
[ "${#FILES[@]}" -gt 0 ] || { echo "No PolaClip installers found in $ASSETS_DIR" >&2; exit 1; }

(cd "$ASSETS_DIR" && shasum -a 256 "${FILES[@]##*/}" > SHA256SUMS.txt)
FILES+=("$ASSETS_DIR/SHA256SUMS.txt")

if gh release view "$TAG" -R "$REPO" >/dev/null 2>&1; then
  echo "== Updating existing GitHub Release $TAG on $REPO =="
  gh release upload "$TAG" "${FILES[@]}" --clobber -R "$REPO"
  if [ -n "$NOTES_FILE" ] && [ -f "$NOTES_FILE" ]; then
    gh release edit "$TAG" --notes-file "$NOTES_FILE" --latest -R "$REPO"
  fi
else
  echo "== Creating GitHub Release $TAG on $REPO =="
  ARGS=(release create "$TAG" "${FILES[@]}" --title "PolaClip $TAG" --latest -R "$REPO")
  if [ -n "$NOTES_FILE" ] && [ -f "$NOTES_FILE" ]; then
    ARGS+=(--notes-file "$NOTES_FILE")
  else
    ARGS+=(--generate-notes)
  fi
  gh "${ARGS[@]}"
fi

echo "== Published assets on $REPO ($TAG) =="
gh release view "$TAG" -R "$REPO" --json url,assets --jq '.url, (.assets[] | "  - \(.name) (\(.size) bytes)")'
