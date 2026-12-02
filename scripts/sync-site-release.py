#!/usr/bin/env python3
"""Sync PolaClip official site metadata, GitHub-first updates.json, Lag-2 stable mirror DMG, and live stats.

Policy:
  1. Primary downloads (both official website AND in-app auto-updater) point to
     GitHub Releases CDN (`https://github.com/CtriXin/polaclip/releases/download/...`)
     so every install & update counts toward GitHub release telemetry and uses GitHub CDN.
  2. Official site `/downloads/PolaClip-1.0.0.dmg` intentionally stays ~2 builds behind
     latest (`latestBuild - 2`, configurable via `--mirror-lag`) as a proven stable fallback.
     - On routine releases: skipped automatically if the hosted mirror is already lagging
       2 builds (no need to re-upload DMG every single release).
     - When lagging >= 3 builds (or currently newer than `latest - 2`, or `--force-mirror`):
       fetches the exact notarized `v1.0.0.<target>` DMG from GitHub Releases directly on
       `syd-oracle`, verifies SHA-256 against `SHA256SUMS.txt`, backs up the previous file,
       and swaps atomically.
  3. Updates `/downloads/updates.json` with latest metadata across macOS / Windows / Android / iOS
     + `siteMirror`, refreshes `/downloads/site-stats.json`, and syncs `docs/index.html` to `syd-oracle`.

Usage:
    python3 scripts/sync-site-release.py                # Standard sync (Lag-2 mirror + updates.json + site + stats)
    python3 scripts/sync-site-release.py --no-html      # Skip syncing docs/index.html
    python3 scripts/sync-site-release.py --dry-run      # Preview actions without modifying syd-oracle
"""

from __future__ import annotations

import argparse
import datetime as dt
import json
import re
import subprocess
import sys
import urllib.request
from pathlib import Path
from typing import Any

REPO = "CtriXin/polaclip"
SITE_HOST = "syd-oracle"
SITE_ROOT = "/srv/polaclip-site"
DOWNLOADS_DIR = f"{SITE_ROOT}/downloads"
ROOT_DIR = Path(__file__).resolve().parent.parent


def run_gh_json(endpoint: str) -> Any:
    proc = subprocess.run(
        ["gh", "api", endpoint],
        capture_output=True,
        text=True,
        timeout=20,
        check=True,
    )
    return json.loads(proc.stdout)


def parse_build_from_tag(tag: str) -> int | None:
    m = re.match(r"^v\d+\.\d+\.\d+\.(\d+)$", tag or "")
    return int(m.group(1)) if m else None


def fetch_text_url(url: str) -> str:
    req = urllib.request.Request(url, headers={"User-Agent": "PolaClip-ReleaseSync/1.0"})
    with urllib.request.urlopen(req, timeout=20) as resp:
        return resp.read().decode("utf-8", errors="replace")


def parse_sha256sums(text: str) -> dict[str, str]:
    out: dict[str, str] = {}
    for line in text.splitlines():
        parts = line.strip().split()
        if len(parts) >= 2 and re.fullmatch(r"[0-9a-fA-F]{64}", parts[0]):
            out[parts[1].lstrip("*")] = parts[0].lower()
    return out


def ssh_run(cmd: str, stdin_data: str | None = None, timeout: int = 30) -> str:
    proc = subprocess.run(
        ["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=8", SITE_HOST, cmd],
        input=stdin_data,
        capture_output=True,
        text=True,
        timeout=timeout,
    )
    if proc.returncode != 0:
        raise RuntimeError(f"ssh failed ({proc.returncode}): {(proc.stderr or proc.stdout).strip()}")
    return proc.stdout


def main() -> int:
    parser = argparse.ArgumentParser(description="Sync GitHub-first updates.json, Lag-2 mirror DMG, site HTML & live stats")
    parser.add_argument("--mirror-lag", type=int, default=2, help="How many builds behind latest the site mirror DMG should stay (default: 2)")
    parser.add_argument("--force-mirror", action="store_true", help="Force sync site mirror DMG to exact latest - mirror-lag")
    parser.add_argument("--no-html", action="store_true", help="Skip syncing docs/index.html to syd-oracle")
    parser.add_argument("--no-stats", action="store_true", help="Skip refreshing site-stats.json")
    parser.add_argument("--dry-run", action="store_true", help="Print planned changes without modifying remote host")
    args = parser.parse_args()

    print(f"=== [1/5] Reading GitHub Releases ({REPO}) & remote updates.json ===")
    releases = run_gh_json(f"repos/{REPO}/releases?per_page=40")
    by_build: dict[int, dict[str, Any]] = {}
    for rel in releases:
        b = parse_build_from_tag(rel.get("tag_name") or "")
        if b is not None and not rel.get("draft"):
            by_build[b] = rel
    if not by_build:
        raise RuntimeError("No valid vX.Y.Z.B releases found on GitHub")

    latest_build = max(by_build.keys())
    latest_rel = by_build[latest_build]
    latest_tag = latest_rel["tag_name"]
    latest_date = (latest_rel.get("published_at") or "")[:10]

    def asset_map(rel: dict[str, Any]) -> dict[str, dict[str, Any]]:
        return {a["name"]: a for a in rel.get("assets", [])}

    latest_assets = asset_map(latest_rel)
    latest_sums: dict[str, str] = {}
    if "SHA256SUMS.txt" in latest_assets:
        latest_sums = parse_sha256sums(fetch_text_url(latest_assets["SHA256SUMS.txt"]["browser_download_url"]))

    remote_updates_raw = ssh_run(f"cat {DOWNLOADS_DIR}/updates.json")
    updates = json.loads(remote_updates_raw)

    # Identify Lag-2 stable fallback build (find exact latest - lag, or nearest lower release with DMG)
    desired_mirror_build = latest_build - max(1, args.mirror_lag)
    mirror_candidates = [b for b in sorted(by_build.keys(), reverse=True) if b <= desired_mirror_build and "PolaClip-1.0.0.dmg" in asset_map(by_build[b])]
    if not mirror_candidates:
        mirror_candidates = [latest_build]
    target_mirror_build = mirror_candidates[0]
    target_mirror_rel = by_build[target_mirror_build]
    target_mirror_tag = target_mirror_rel["tag_name"]
    target_mirror_assets = asset_map(target_mirror_rel)
    target_mirror_dmg = target_mirror_assets["PolaClip-1.0.0.dmg"]
    target_mirror_sums = (
        parse_sha256sums(fetch_text_url(target_mirror_assets["SHA256SUMS.txt"]["browser_download_url"]))
        if "SHA256SUMS.txt" in target_mirror_assets
        else {}
    )
    target_mirror_sha = target_mirror_sums.get("PolaClip-1.0.0.dmg", "")
    target_mirror_size = int(target_mirror_dmg["size"])
    target_mirror_date = (target_mirror_rel.get("published_at") or "")[:10]

    # Check currently hosted site mirror DMG on syd-oracle
    remote_dmg_info = ssh_run(
        f"sha256sum {DOWNLOADS_DIR}/PolaClip-1.0.0.dmg 2>/dev/null | awk '{{print $1}}'; "
        f"stat -c%s {DOWNLOADS_DIR}/PolaClip-1.0.0.dmg 2>/dev/null || echo 0"
    ).strip().splitlines()
    current_mirror_sha = remote_dmg_info[0].strip().lower() if len(remote_dmg_info) >= 1 else ""
    current_mirror_size = int(remote_dmg_info[1].strip()) if len(remote_dmg_info) >= 2 and remote_dmg_info[1].strip().isdigit() else 0
    existing_mirror_build = (updates.get("siteMirror") or {}).get("macos", {}).get("build")

    print(f"  Latest GitHub Release: {latest_tag} (Build {latest_build}, {latest_date})")
    print(f"  Target Lag-{args.mirror_lag} Mirror: {target_mirror_tag} (Build {target_mirror_build}, {target_mirror_size} bytes, sha={target_mirror_sha[:12]}...)")
    print(f"  Current Site Mirror: build={existing_mirror_build}, size={current_mirror_size}, sha={current_mirror_sha[:12]}...")

    # Determine if site mirror needs update:
    # - Always roll back if current mirror is newer than target_mirror_build (e.g. currently b49 > b47)
    # - Or if SHA doesn't match target AND (no mirror build recorded, or lagging >= mirror_lag+1, or --force-mirror)
    need_mirror_sync = False
    if args.force_mirror:
        need_mirror_sync = True
    elif current_mirror_sha != target_mirror_sha:
        if existing_mirror_build is None:
            need_mirror_sync = True
        elif int(existing_mirror_build) > target_mirror_build:
            need_mirror_sync = True
        elif (latest_build - int(existing_mirror_build)) >= (args.mirror_lag + 1):
            need_mirror_sync = True
        else:
            print(f"  Mirror build {existing_mirror_build} is within Lag-{args.mirror_lag} window; skipping DMG transfer.")
    else:
        print(f"  Site mirror DMG already matches exact Build {target_mirror_build} SHA-256; skipping DMG transfer.")

    if args.dry_run:
        print(f"[DRY-RUN] need_mirror_sync={need_mirror_sync}, would update updates.json, html={not args.no_html}, stats={not args.no_stats}")
        return 0

    ts = dt.datetime.now().strftime("%Y%m%d-%H%M%S")

    # [2/5] Sync Lag-2 stable fallback DMG on syd-oracle directly from GitHub Releases
    if need_mirror_sync:
        print(f"=== [2/5] Syncing Lag-{args.mirror_lag} fallback DMG (Build {target_mirror_build}) directly on syd-oracle ===")
        dl_url = target_mirror_dmg["browser_download_url"]
        sync_cmd = f"""
set -euo pipefail
BK="{DOWNLOADS_DIR}/.mirror-sync-{ts}"
mkdir -p "$BK"
[ -f "{DOWNLOADS_DIR}/PolaClip-1.0.0.dmg" ] && cp -p "{DOWNLOADS_DIR}/PolaClip-1.0.0.dmg" "$BK/"
TMP="{DOWNLOADS_DIR}/.PolaClip-1.0.0.dmg.mirror.tmp"
curl -fLsS --retry 3 -o "$TMP" "{dl_url}"
GOT_SIZE=$(stat -c%s "$TMP")
GOT_SHA=$(sha256sum "$TMP" | awk '{{print $1}}')
[ "$GOT_SIZE" = "{target_mirror_size}" ] || {{ echo "SIZE_MISMATCH $GOT_SIZE != {target_mirror_size}"; rm -f "$TMP"; exit 1; }}
if [ -n "{target_mirror_sha}" ]; then
  [ "$GOT_SHA" = "{target_mirror_sha}" ] || {{ echo "SHA_MISMATCH $GOT_SHA != {target_mirror_sha}"; rm -f "$TMP"; exit 1; }}
fi
chmod 644 "$TMP"
mv -f "$TMP" "{DOWNLOADS_DIR}/PolaClip-1.0.0.dmg"
echo "MIRROR_SYNCED_OK build={target_mirror_build} size=$GOT_SIZE sha=$GOT_SHA backup=$BK"
"""
        print(" ", ssh_run(sync_cmd, timeout=90).strip())
        final_mirror_build = target_mirror_build
        final_mirror_sha = target_mirror_sha or ssh_run(f"sha256sum {DOWNLOADS_DIR}/PolaClip-1.0.0.dmg | awk '{{print $1}}'").strip()
        final_mirror_size = target_mirror_size
        final_mirror_date = target_mirror_date
    else:
        print("=== [2/5] Site mirror DMG already satisfies Lag-2 policy (no transfer needed) ===")
        final_mirror_build = int(existing_mirror_build) if existing_mirror_build is not None else target_mirror_build
        final_mirror_sha = current_mirror_sha
        final_mirror_size = current_mirror_size
        final_mirror_date = (updates.get("siteMirror") or {}).get("macos", {}).get("date") or target_mirror_date

    # [3/5] Update updates.json with GitHub-first URLs + all-platform metadata + siteMirror
    print("=== [3/5] Updating updates.json with GitHub Releases URLs & siteMirror metadata ===")
    mac_asset = latest_assets.get("PolaClip-1.0.0.dmg")
    if mac_asset:
        mac_obj = updates.setdefault("macos", {})
        mac_obj["latestVersion"] = mac_obj.get("latestVersion") or "1.0.0"
        mac_obj["latestBuild"] = latest_build
        mac_obj["date"] = latest_date
        mac_obj["url"] = mac_asset["browser_download_url"]
        mac_obj["sizeBytes"] = int(mac_asset["size"])
        if "PolaClip-1.0.0.dmg" in latest_sums:
            mac_obj["sha256"] = latest_sums["PolaClip-1.0.0.dmg"]

    win_asset = latest_assets.get("PolaClip-Windows.zip")
    if win_asset:
        win_obj = updates.setdefault("windows", {})
        win_obj["latestVersion"] = win_obj.get("latestVersion") or "1.0.0"
        win_obj["date"] = win_obj.get("date") or "2026-11-29"
        win_obj["url"] = win_asset["browser_download_url"]
        win_obj["sizeBytes"] = int(win_asset["size"])
        if "PolaClip-Windows.zip" in latest_sums:
            win_obj["sha256"] = latest_sums["PolaClip-Windows.zip"]

    and_asset = latest_assets.get("PolaClip.apk")
    if and_asset:
        and_obj = updates.setdefault("android", {})
        and_obj["latestVersion"] = and_obj.get("latestVersion") or "1.0.0"
        and_obj["date"] = and_obj.get("date") or "2026-11-30"
        and_obj["url"] = and_asset["browser_download_url"]
        and_obj["sizeBytes"] = int(and_asset["size"])
        if "PolaClip.apk" in latest_sums:
            and_obj["sha256"] = latest_sums["PolaClip.apk"]

    ios_obj = updates.setdefault("ios", {})
    ios_obj.setdefault("latestVersion", "1.0.0")
    ios_obj.setdefault("date", latest_date)
    ios_obj.setdefault("url", "https://testflight.apple.com/")

    updates["siteMirror"] = {
        "policy": f"lag-{args.mirror_lag}-stable-fallback",
        "macos": {
            "version": "1.0.0",
            "build": final_mirror_build,
            "date": final_mirror_date,
            "sizeBytes": final_mirror_size,
            "sha256": final_mirror_sha,
            "url": "/downloads/PolaClip-1.0.0.dmg",
        },
    }

    updates_json_str = json.dumps(updates, ensure_ascii=False, indent=2) + "\n"
    update_cmd = f"""
set -euo pipefail
BK="{DOWNLOADS_DIR}/.updates-sync-{ts}"
mkdir -p "$BK"
cp -p "{DOWNLOADS_DIR}/updates.json" "$BK/"
python3 -c 'import os,sys; d=sys.stdin.read(); p="{DOWNLOADS_DIR}/updates.json"; t=p+".sync.tmp"; open(t,"w",encoding="utf-8").write(d); os.chmod(t,0o644); os.replace(t,p)'
echo "UPDATES_JSON_OK macos_url={updates['macos']['url']} mirror_build={final_mirror_build}"
"""
    print(" ", ssh_run(update_cmd, stdin_data=updates_json_str).strip())

    # [4/5] Sync docs/index.html to syd-oracle atomically
    if not args.no_html:
        print("=== [4/5] Syncing docs/index.html to syd-oracle ===")
        local_html = ROOT_DIR / "docs" / "index.html"
        html_bytes = local_html.read_text(encoding="utf-8")
        html_cmd = f"""
set -euo pipefail
cp -p "{SITE_ROOT}/index.html" "{SITE_ROOT}/index.html.bak-{ts}"
python3 -c 'import os,sys; d=sys.stdin.read(); p="{SITE_ROOT}/index.html"; t=p+".sync.tmp"; open(t,"w",encoding="utf-8").write(d); os.chmod(t,0o644); os.replace(t,p)'
echo "HTML_SYNCED_OK bytes=$(stat -c%s {SITE_ROOT}/index.html)"
"""
        print(" ", ssh_run(html_cmd, stdin_data=html_bytes).strip())
    else:
        print("=== [4/5] Skipped docs/index.html sync (--no-html) ===")

    # [5/5] Refresh public site-stats.json
    if not args.no_stats:
        print("=== [5/5] Refreshing live site-stats.json via polaclip-metrics.py ===")
        subprocess.run(
            [sys.executable, str(ROOT_DIR / "scripts" / "polaclip-metrics.py"), "--publish-stats", "--no-save"],
            check=True,
            timeout=30,
        )
    else:
        print("=== [5/5] Skipped site-stats.json refresh (--no-stats) ===")

    print("\nSITE_RELEASE_SYNC_OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
