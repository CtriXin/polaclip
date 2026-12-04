#!/usr/bin/env python3
"""Sync PolaClip official site metadata, GitHub-first updates.json, Lag-2 stable mirror DMG, and live stats.

Policy:
  1. Primary downloads (both official website AND in-app auto-updater) point to
     GitHub Releases CDN (`https://github.com/CtriXin/polaclip/releases/download/...`)
     so every install & update counts toward GitHub release telemetry and uses GitHub CDN.
  2. Official site `/downloads/PolaClip-<mirror-version>.dmg` intentionally stays ~2 builds behind
     latest (`latestBuild - 2`, configurable via `--mirror-lag`) as a proven stable fallback.
     - On routine releases: skipped automatically if the hosted mirror is already lagging
       2 builds (no need to re-upload DMG every single release).
     - When lagging >= 3 builds (or currently newer than `latest - 2`, or `--force-mirror`):
       fetches the exact notarized `v<ver>.<target>` DMG from GitHub Releases directly on
       `syd-oracle`, verifies SHA-256 against `SHA256SUMS.txt`, backs up the previous file,
       and swaps atomically without deleting older versioned DMGs.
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


def parse_version_and_build_from_tag(tag: str) -> tuple[str, int] | None:
    m = re.match(r"^v(\d+\.\d+\.\d+)\.(\d+)$", tag or "")
    return (m.group(1), int(m.group(2))) if m else None


def parse_build_from_tag(tag: str) -> int | None:
    parsed = parse_version_and_build_from_tag(tag)
    return parsed[1] if parsed else None


def is_safe_dmg_filename(name: str) -> bool:
    return bool(re.fullmatch(r"PolaClip-[A-Za-z0-9._-]+\.dmg", name or ""))


def find_mac_dmg_asset(rel: dict[str, Any]) -> tuple[str, dict[str, Any]] | None:
    """Resolve the macOS versioned DMG asset (e.g. PolaClip-1.0.1.dmg or PolaClip-1.0.0.dmg)."""
    assets = {a["name"]: a for a in rel.get("assets", []) if isinstance(a.get("name"), str)}
    parsed = parse_version_and_build_from_tag(rel.get("tag_name") or "")
    if parsed:
        expected = f"PolaClip-{parsed[0]}.dmg"
        if expected in assets:
            return expected, assets[expected]
    dmg_names = sorted(n for n in assets.keys() if is_safe_dmg_filename(n))
    if dmg_names:
        name = dmg_names[-1]
        return name, assets[name]
    return None


def resolve_mirror_plan(
    by_build: dict[int, dict[str, Any]],
    updates: dict[str, Any],
    mirror_lag: int,
    force_mirror: bool,
    current_mirror_sha: str,
    current_mirror_size: int,
) -> dict[str, Any]:
    latest_build = max(by_build.keys())
    latest_rel = by_build[latest_build]
    latest_parsed = parse_version_and_build_from_tag(latest_rel.get("tag_name") or "")
    latest_version = latest_parsed[0] if latest_parsed else "1.0.0"

    desired_mirror_build = latest_build - max(1, mirror_lag)
    mirror_candidates = [
        b for b in sorted(by_build.keys(), reverse=True)
        if b <= desired_mirror_build and find_mac_dmg_asset(by_build[b]) is not None
    ]
    if not mirror_candidates:
        mirror_candidates = [
            b for b in sorted(by_build.keys(), reverse=True)
            if find_mac_dmg_asset(by_build[b]) is not None
        ]
    if not mirror_candidates:
        raise RuntimeError("No GitHub release contains a macOS PolaClip-*.dmg asset")

    target_mirror_build = mirror_candidates[0]
    target_mirror_rel = by_build[target_mirror_build]
    target_mirror_tag = target_mirror_rel["tag_name"]
    target_parsed = parse_version_and_build_from_tag(target_mirror_tag)
    target_mirror_version = target_parsed[0] if target_parsed else latest_version
    dmg_pair = find_mac_dmg_asset(target_mirror_rel)
    assert dmg_pair is not None
    target_mirror_dmg_name, target_mirror_dmg = dmg_pair

    existing_mirror = (updates.get("siteMirror") or {}).get("macos") or {}
    existing_mirror_build = existing_mirror.get("build")
    existing_mirror_version = existing_mirror.get("version") or target_mirror_version
    existing_mirror_url = existing_mirror.get("url") or f"/downloads/{target_mirror_dmg_name}"
    existing_mirror_name = Path(existing_mirror_url).name
    if not is_safe_dmg_filename(existing_mirror_name):
        existing_mirror_name = target_mirror_dmg_name
        existing_mirror_url = f"/downloads/{target_mirror_dmg_name}"

    return {
        "latest_build": latest_build,
        "latest_version": latest_version,
        "target_mirror_build": target_mirror_build,
        "target_mirror_tag": target_mirror_tag,
        "target_mirror_version": target_mirror_version,
        "target_mirror_dmg_name": target_mirror_dmg_name,
        "target_mirror_dmg": target_mirror_dmg,
        "existing_mirror_build": existing_mirror_build,
        "existing_mirror_version": existing_mirror_version,
        "existing_mirror_url": existing_mirror_url,
        "existing_mirror_name": existing_mirror_name,
        "force_mirror": force_mirror,
        "mirror_lag": mirror_lag,
        "current_mirror_sha": current_mirror_sha,
        "current_mirror_size": current_mirror_size,
    }


def should_sync_mirror(
    plan: dict[str, Any],
    target_mirror_sha: str,
    hosted_target_exists: bool,
) -> tuple[bool, str]:
    existing_build = plan["existing_mirror_build"]
    target_build = plan["target_mirror_build"]
    latest_build = plan["latest_build"]
    mirror_lag = plan["mirror_lag"]
    current_sha = plan["current_mirror_sha"]
    current_size = plan["current_mirror_size"]

    if plan["force_mirror"]:
        return True, "forced via --force-mirror"
    if current_size <= 0 or not current_sha:
        return True, "no hosted mirror file found on remote host"
    if existing_build is None:
        return True, "no mirror build recorded in updates.json"
    if int(existing_build) > target_build:
        return True, f"hosted mirror build {existing_build} is newer than Lag-{mirror_lag} target {target_build}"
    if (latest_build - int(existing_build)) >= (mirror_lag + 1):
        return True, f"hosted mirror build {existing_build} is lagging >= {mirror_lag + 1} builds behind {latest_build}"
    if hosted_target_exists and target_mirror_sha and current_sha == target_mirror_sha:
        return False, f"site mirror DMG already matches exact Build {target_build} SHA-256"
    return False, f"mirror build {existing_build} ({plan['existing_mirror_name']}) is within Lag-{mirror_lag} window"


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
    latest_parsed = parse_version_and_build_from_tag(latest_tag)
    latest_version = latest_parsed[0] if latest_parsed else "1.0.0"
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
    prelim = resolve_mirror_plan(
        by_build=by_build,
        updates=updates,
        mirror_lag=args.mirror_lag,
        force_mirror=args.force_mirror,
        current_mirror_sha="",
        current_mirror_size=0,
    )
    target_mirror_build = prelim["target_mirror_build"]
    target_mirror_rel = by_build[target_mirror_build]
    target_mirror_tag = prelim["target_mirror_tag"]
    target_mirror_version = prelim["target_mirror_version"]
    target_mirror_dmg_name = prelim["target_mirror_dmg_name"]
    target_mirror_dmg = prelim["target_mirror_dmg"]
    target_mirror_assets = asset_map(target_mirror_rel)
    target_mirror_sums = (
        parse_sha256sums(fetch_text_url(target_mirror_assets["SHA256SUMS.txt"]["browser_download_url"]))
        if "SHA256SUMS.txt" in target_mirror_assets
        else {}
    )
    target_mirror_sha = target_mirror_sums.get(target_mirror_dmg_name, "")
    target_mirror_size = int(target_mirror_dmg["size"])
    target_mirror_date = (target_mirror_rel.get("published_at") or "")[:10]

    # Check currently hosted site mirror DMG on syd-oracle (respecting versioned filename, e.g. PolaClip-1.0.0.dmg or PolaClip-1.0.1.dmg)
    existing_mirror_name = prelim["existing_mirror_name"]
    remote_dmg_info = ssh_run(
        f"sha256sum {DOWNLOADS_DIR}/{existing_mirror_name} 2>/dev/null | awk '{{print $1}}'; "
        f"stat -c%s {DOWNLOADS_DIR}/{existing_mirror_name} 2>/dev/null || echo 0; "
        f"[ -f {DOWNLOADS_DIR}/{target_mirror_dmg_name} ] && echo 1 || echo 0"
    ).strip().splitlines()
    current_mirror_sha = remote_dmg_info[0].strip().lower() if len(remote_dmg_info) >= 1 else ""
    current_mirror_size = int(remote_dmg_info[1].strip()) if len(remote_dmg_info) >= 2 and remote_dmg_info[1].strip().isdigit() else 0
    hosted_target_exists = len(remote_dmg_info) >= 3 and remote_dmg_info[2].strip() == "1"
    existing_mirror_build = prelim["existing_mirror_build"]
    prelim["current_mirror_sha"] = current_mirror_sha
    prelim["current_mirror_size"] = current_mirror_size

    print(f"  Latest GitHub Release: {latest_tag} (v{latest_version} Build {latest_build}, {latest_date})")
    print(f"  Target Lag-{args.mirror_lag} Mirror: {target_mirror_tag} (v{target_mirror_version} Build {target_mirror_build}, {target_mirror_dmg_name}, {target_mirror_size} bytes, sha={target_mirror_sha[:12]}...)")
    print(f"  Current Site Mirror: build={existing_mirror_build}, file={existing_mirror_name}, size={current_mirror_size}, sha={current_mirror_sha[:12]}...")

    need_mirror_sync, sync_reason = should_sync_mirror(
        plan=prelim,
        target_mirror_sha=target_mirror_sha,
        hosted_target_exists=hosted_target_exists,
    )
    print(f"  Mirror decision: sync={need_mirror_sync} ({sync_reason})")

    if args.dry_run:
        latest_dmg_pair = find_mac_dmg_asset(latest_rel)
        latest_dmg_name = latest_dmg_pair[0] if latest_dmg_pair else "(none)"
        print(
            f"[DRY-RUN] latest_mac={latest_dmg_name} (v{latest_version} b{latest_build}), "
            f"need_mirror_sync={need_mirror_sync} (target={target_mirror_dmg_name} b{target_mirror_build}), "
            f"would update updates.json, html={not args.no_html}, stats={not args.no_stats}"
        )
        return 0

    ts = dt.datetime.now().strftime("%Y%m%d-%H%M%S")

    # [2/5] Sync Lag-2 stable fallback DMG on syd-oracle directly from GitHub Releases
    if need_mirror_sync:
        print(f"=== [2/5] Syncing Lag-{args.mirror_lag} fallback DMG ({target_mirror_dmg_name}, Build {target_mirror_build}) directly on syd-oracle ===")
        dl_url = target_mirror_dmg["browser_download_url"]
        sync_cmd = f"""
set -euo pipefail
BK="{DOWNLOADS_DIR}/.mirror-sync-{ts}"
mkdir -p "$BK"
[ -f "{DOWNLOADS_DIR}/{target_mirror_dmg_name}" ] && cp -p "{DOWNLOADS_DIR}/{target_mirror_dmg_name}" "$BK/"
TMP="{DOWNLOADS_DIR}/.{target_mirror_dmg_name}.mirror.tmp"
curl -fLsS --retry 3 -o "$TMP" "{dl_url}"
GOT_SIZE=$(stat -c%s "$TMP")
GOT_SHA=$(sha256sum "$TMP" | awk '{{print $1}}')
[ "$GOT_SIZE" = "{target_mirror_size}" ] || {{ echo "SIZE_MISMATCH $GOT_SIZE != {target_mirror_size}"; rm -f "$TMP"; exit 1; }}
if [ -n "{target_mirror_sha}" ]; then
  [ "$GOT_SHA" = "{target_mirror_sha}" ] || {{ echo "SHA_MISMATCH $GOT_SHA != {target_mirror_sha}"; rm -f "$TMP"; exit 1; }}
fi
chmod 644 "$TMP"
mv -f "$TMP" "{DOWNLOADS_DIR}/{target_mirror_dmg_name}"
echo "MIRROR_SYNCED_OK file={target_mirror_dmg_name} build={target_mirror_build} size=$GOT_SIZE sha=$GOT_SHA backup=$BK"
"""
        print(" ", ssh_run(sync_cmd, timeout=90).strip())
        final_mirror_version = target_mirror_version
        final_mirror_build = target_mirror_build
        final_mirror_sha = target_mirror_sha or ssh_run(f"sha256sum {DOWNLOADS_DIR}/{target_mirror_dmg_name} | awk '{{print $1}}'").strip()
        final_mirror_size = target_mirror_size
        final_mirror_date = target_mirror_date
        final_mirror_url = f"/downloads/{target_mirror_dmg_name}"
    else:
        print("=== [2/5] Site mirror DMG already satisfies Lag-2 policy (no transfer needed) ===")
        final_mirror_version = prelim["existing_mirror_version"]
        final_mirror_build = int(existing_mirror_build) if existing_mirror_build is not None else target_mirror_build
        final_mirror_sha = current_mirror_sha
        final_mirror_size = current_mirror_size
        final_mirror_date = (updates.get("siteMirror") or {}).get("macos", {}).get("date") or target_mirror_date
        final_mirror_url = prelim["existing_mirror_url"]

    # [3/5] Update updates.json with GitHub-first URLs + all-platform metadata + siteMirror
    print("=== [3/5] Updating updates.json with GitHub Releases URLs & siteMirror metadata ===")
    mac_pair = find_mac_dmg_asset(latest_rel)
    if mac_pair:
        mac_dmg_name, mac_asset = mac_pair
        mac_obj = updates.setdefault("macos", {})
        mac_obj["latestVersion"] = latest_version
        mac_obj["latestBuild"] = latest_build
        mac_obj["date"] = latest_date
        mac_obj["url"] = mac_asset["browser_download_url"]
        mac_obj["sizeBytes"] = int(mac_asset["size"])
        if mac_dmg_name in latest_sums:
            mac_obj["sha256"] = latest_sums[mac_dmg_name]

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
            "version": final_mirror_version,
            "build": final_mirror_build,
            "date": final_mirror_date,
            "sizeBytes": final_mirror_size,
            "sha256": final_mirror_sha,
            "url": final_mirror_url,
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
