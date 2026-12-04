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

# Derive expected versioned macOS DMG asset name from local assets or tag (e.g. v1.0.1.54 -> PolaClip-1.0.1.dmg).
find_local_dmg_name() {
  local dir="$1"
  local tag_ver=""
  if [[ "$TAG" =~ ^v([0-9]+\.[0-9]+\.[0-9]+)\.[0-9]+$ ]]; then
    tag_ver="${BASH_REMATCH[1]}"
  fi
  if [ -n "$tag_ver" ] && [ -f "$dir/PolaClip-${tag_ver}.dmg" ]; then
    printf '%s\n' "PolaClip-${tag_ver}.dmg"
    return 0
  fi
  local found
  found="$(find "$dir" -maxdepth 1 -type f -name 'PolaClip-*.dmg' -print | sort -V | tail -1)"
  if [ -n "$found" ]; then
    basename "$found"
    return 0
  fi
  return 1
}

MAC_DMG_NAME="$(find_local_dmg_name "$ASSETS_DIR" || true)"

# Carry over unchanged platform installers from the current latest release so
# releases/latest/download/* never 404s when publishing a single-platform build.
LATEST_TAG="$(gh release list -R "$REPO" --limit 1 --json tagName --jq '.[0].tagName' 2>/dev/null || true)"
if [ -n "$LATEST_TAG" ] && [ "$LATEST_TAG" != "$TAG" ]; then
  if [ -z "$MAC_DMG_NAME" ]; then
    CARRY_DMG="$(gh release view "$LATEST_TAG" -R "$REPO" --json assets --jq '[.assets[].name | select(test("^PolaClip-.*\\.dmg$"))] | last // empty' 2>/dev/null || true)"
    if [ -n "$CARRY_DMG" ]; then
      echo "== Carrying over $CARRY_DMG from $LATEST_TAG =="
      gh release download "$LATEST_TAG" -R "$REPO" -p "$CARRY_DMG" -D "$ASSETS_DIR" >/dev/null 2>&1 || true
      if [ -f "$ASSETS_DIR/$CARRY_DMG" ]; then
        MAC_DMG_NAME="$CARRY_DMG"
      fi
    fi
  fi
  for name in PolaClip-Windows.zip PolaClip.apk; do
    if [ ! -f "$ASSETS_DIR/$name" ]; then
      echo "== Carrying over $name from $LATEST_TAG =="
      gh release download "$LATEST_TAG" -R "$REPO" -p "$name" -D "$ASSETS_DIR" >/dev/null 2>&1 || true
    fi
  done
fi

FILES=()
if [ -n "$MAC_DMG_NAME" ] && [ -f "$ASSETS_DIR/$MAC_DMG_NAME" ]; then
  FILES+=("$ASSETS_DIR/$MAC_DMG_NAME")
fi
for name in PolaClip-Windows.zip PolaClip.apk; do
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
