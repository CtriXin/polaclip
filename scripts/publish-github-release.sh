#!/bin/bash
# Publishes or updates a GitHub Release on CtriXin/polaclip with pre-built
# macOS / Windows / Android installers and SHA256SUMS.txt so download traffic
# is served by GitHub's global CDN rather than the relay VPS.
#
# Usage:
#   scripts/publish-github-release.sh <tag> <assets-dir> [notes-file] [title]
#
# Example:
#   scripts/publish-github-release.sh v1.0.0.39 /tmp/polaclip-release /tmp/notes.md "PolaClip v1.0.0.39 (c035bce)"
set -euo pipefail

if [ "$#" -lt 2 ]; then
  echo "Usage: $0 <tag> <assets-dir> [notes-file] [title]" >&2
  exit 2
fi

TAG="$1"
ASSETS_DIR="$2"
NOTES_FILE="${3:-}"
SHORT_SHA="$(git rev-parse --short HEAD 2>/dev/null || echo "")"
DEFAULT_TITLE="PolaClip $TAG${SHORT_SHA:+ ($SHORT_SHA)}"
TITLE="${4:-$DEFAULT_TITLE}"
REPO="${GITHUB_REPO:-CtriXin/polaclip}"

command -v gh >/dev/null || { echo "gh CLI is required (brew install gh)" >&2; exit 1; }
[ -d "$ASSETS_DIR" ] || { echo "Assets directory not found: $ASSETS_DIR" >&2; exit 1; }

# Carry over unchanged platform installers from the current latest release so
# releases/latest/download/* never 404s when publishing a single-platform build.
LATEST_TAG="$(gh release list -R "$REPO" --limit 1 --json tagName --jq '.[0].tagName' 2>/dev/null || true)"
if [ -n "$LATEST_TAG" ] && [ "$LATEST_TAG" != "$TAG" ]; then
  for name in PolaClip-1.0.0.dmg PolaClip-Windows.zip PolaClip.apk; do
    if [ ! -f "$ASSETS_DIR/$name" ]; then
      echo "== Carrying over $name from $LATEST_TAG =="
      gh release download "$LATEST_TAG" -R "$REPO" -p "$name" -D "$ASSETS_DIR" >/dev/null 2>&1 || true
    fi
  done
fi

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
  EDIT_ARGS=(release edit "$TAG" --title "$TITLE" --latest -R "$REPO")
  if [ -n "$NOTES_FILE" ] && [ -f "$NOTES_FILE" ]; then
    EDIT_ARGS+=(--notes-file "$NOTES_FILE")
  fi
  gh "${EDIT_ARGS[@]}"
else
  echo "== Creating GitHub Release $TAG on $REPO =="
  ARGS=(release create "$TAG" "${FILES[@]}" --title "$TITLE" --latest -R "$REPO")
  if [ -n "$NOTES_FILE" ] && [ -f "$NOTES_FILE" ]; then
    ARGS+=(--notes-file "$NOTES_FILE")
  else
    ARGS+=(--generate-notes)
  fi
  gh "${ARGS[@]}"
fi

echo "== Published assets on $REPO ($TAG) =="
gh release view "$TAG" -R "$REPO" --json url,assets --jq '.url, (.assets[] | "  - \(.name) (\(.size) bytes)")'

if [ "${SKIP_SITE_SYNC:-0}" != "1" ] && [ -f "$(dirname "$0")/sync-site-release.py" ]; then
  echo "== Syncing official site metadata, Lag-2 fallback mirror & live stats =="
  python3 "$(dirname "$0")/sync-site-release.py" || echo "[WARN] site sync failed; run: python3 scripts/sync-site-release.py"
fi
