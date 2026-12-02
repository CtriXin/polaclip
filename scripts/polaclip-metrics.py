#!/usr/bin/env python3
"""PolaClip 跨渠道增长、埋点归因与多包下载统计脚本（GitHub + 官网 Caddy 日志 + 官网实时数据同步）。

用法:
    python3 scripts/polaclip-metrics.py                 # 拉取全量数据、输出看板并写入每日快照
    python3 scripts/polaclip-metrics.py --days 30       # 查看近 30 天官网分渠道与埋点数据
    python3 scripts/polaclip-metrics.py --publish-stats # 同时刷新官网 /downloads/site-stats.json
    python3 scripts/polaclip-metrics.py --no-save       # 仅查看，不写本地历史快照
    python3 scripts/polaclip-metrics.py --json          # 输出原始 JSON（方便二次分析）
"""

from __future__ import annotations

import argparse
import concurrent.futures
import datetime as dt
import json
import os
import re
import subprocess
import sys
from collections import Counter
from pathlib import Path
from typing import Any

REPO = "CtriXin/polaclip"
SITE_HOST = "syd-oracle"
HISTORY_PATH = Path.home() / ".config" / "polaclip" / "metrics-history.jsonl"


def run_gh_json(endpoint: str) -> Any:
    proc = subprocess.run(
        ["gh", "api", endpoint],
        capture_output=True,
        text=True,
        timeout=15,
        check=True,
    )
    return json.loads(proc.stdout)


def fetch_github_stats() -> dict[str, Any]:
    endpoints = {
        "repo": f"repos/{REPO}",
        "releases": f"repos/{REPO}/releases?per_page=100",
        "views": f"repos/{REPO}/traffic/views",
        "clones": f"repos/{REPO}/traffic/clones",
        "referrers": f"repos/{REPO}/traffic/popular/referrers",
    }
    raw: dict[str, Any] = {}
    with concurrent.futures.ThreadPoolExecutor(max_workers=5) as ex:
        futs = {k: ex.submit(run_gh_json, ep) for k, ep in endpoints.items()}
        for k, f in futs.items():
            raw[k] = f.result()

    releases_summary = []
    platform_totals = Counter()
    checksum_total = 0

    for rel in sorted(raw["releases"], key=lambda r: r.get("published_at") or ""):
        mac = win = android = sha = other = 0
        for asset in rel.get("assets", []):
            name = (asset.get("name") or "").lower()
            cnt = int(asset.get("download_count") or 0)
            if name.endswith(".dmg"):
                mac += cnt
            elif name.endswith(".zip") or name.endswith(".exe"):
                win += cnt
            elif name.endswith(".apk"):
                android += cnt
            elif "sha256" in name or name.endswith(".txt"):
                sha += cnt
            else:
                other += cnt
        platform_totals["mac"] += mac
        platform_totals["win"] += win
        platform_totals["android"] += android
        platform_totals["other"] += other
        checksum_total += sha
        releases_summary.append(
            {
                "tag": rel.get("tag_name"),
                "published_at": rel.get("published_at"),
                "mac": mac,
                "win": win,
                "android": android,
                "checksum": sha,
                "app_total": mac + win + android + other,
            }
        )

    repo = raw["repo"]
    return {
        "created_at": repo.get("created_at"),
        "stars": int(repo.get("stargazers_count") or 0),
        "forks": int(repo.get("forks_count") or 0),
        "open_issues": int(repo.get("open_issues_count") or 0),
        "release_count": len(releases_summary),
        "installer_downloads": {
            "total": sum(platform_totals.values()),
            "mac": platform_totals["mac"],
            "win": platform_totals["win"],
            "android": platform_totals["android"],
            "checksum_files": checksum_total,
        },
        "releases": releases_summary,
        "traffic_14d": {
            "views_count": int(raw["views"].get("count") or 0),
            "views_uniques": int(raw["views"].get("uniques") or 0),
            "views_daily": raw["views"].get("views") or [],
            "clones_count": int(raw["clones"].get("count") or 0),
            "clones_uniques": int(raw["clones"].get("uniques") or 0),
            "clones_daily": raw["clones"].get("clones") or [],
            "referrers": raw["referrers"] or [],
        },
    }


REMOTE_LOG_AGGREGATOR = r"""
import datetime, hashlib, glob, json, re, sys
from collections import Counter, defaultdict
from urllib.parse import parse_qs, urlparse

days = int(sys.argv[1])
cutoff = datetime.datetime.now(datetime.timezone.utc).timestamp() - days * 86400

BOT_RE = re.compile(
    r"(bot|crawler|spider|slurp|curl/|wget/|python-requests|go-http-client|headless|"
    r"uptime|monitor|check_http|zgrab|censys|shodan|ahrefs|semrush|bytespider|"
    r"gptbot|claudebot|bingpreview|facebookexternalhit|twitterbot|telegrambot)",
    re.I,
)

def clean_tag(v, maxlen=32):
    return re.sub(r"[^a-z0-9._-]", "", str(v or "").lower())[:maxlen]

def classify_channel(query, referer):
    src = clean_tag((query.get("from") or query.get("utm_source") or query.get("ref") or [""])[0], 24)
    if src:
        return src
    if referer:
        try:
            host = (urlparse(referer).hostname or "").lower()
        except Exception:
            host = ""
        if host and "polaclip.evilsngx.ccwu.cc" not in host:
            if re.search(r"(^|\.)(t\.co|x\.com|twitter\.com)$", host):
                return "x"
            if re.search(r"(^|\.)(xiaohongshu\.com|xhslink\.com)$", host):
                return "xhs"
            if re.search(r"(^|\.)v2ex\.com$", host):
                return "v2ex"
            if re.search(r"(^|\.)(okjike\.com|jike\.city)$", host):
                return "jike"
            if re.search(r"(^|\.)zhihu\.com$", host):
                return "zhihu"
            if re.search(r"(^|\.)(bilibili\.com|b23\.tv)$", host):
                return "bilibili"
            if re.search(r"(^|\.)(weixin\.qq\.com|mp\.weixin\.qq\.com)$", host):
                return "wechat"
            if re.search(r"(^|\.)news\.ycombinator\.com$", host):
                return "hn"
            if re.search(r"(^|\.)reddit\.com$", host):
                return "reddit"
            if re.search(r"(^|\.)producthunt\.com$", host):
                return "ph"
            if re.search(r"(^|\.)github\.com$", host):
                return "github"
            if re.search(r"(google\.|bing\.com|baidu\.com|duckduckgo\.com|sogou\.com|so\.com|yandex\.)", host):
                return "search"
            return "ref_" + clean_tag(re.sub(r"^www\.", "", host), 20)
    return "direct"

def extract_client_ip(req, headers):
    for h in ("Cf-Connecting-Ip", "CF-Connecting-IP", "X-Real-Ip", "X-Real-IP"):
        vals = headers.get(h)
        if vals and vals[0]:
            return vals[0].strip()
    xff = headers.get("X-Forwarded-For")
    if xff and xff[0]:
        return xff[0].split(",")[0].strip()
    return req.get("remote_ip") or ""

def ip_hash(ip):
    return hashlib.sha256(("polaclip-uv:" + (ip or "")).encode()).hexdigest()[:16]

files = sorted(glob.glob("/var/log/caddy/polaclip-access*.log"))

pv_total = 0
uv_all = set()
channel_pv = Counter()
channel_uv = defaultdict(set)
campaign_pv = Counter()
campaign_uv = defaultdict(set)
campaign_dl = Counter()
daily_pv = Counter()
daily_uv = defaultdict(set)

dl_clicks_by_src = Counter()
dl_clicks_by_os = Counter()
dl_clicks_by_ch = Counter()
dl_clicks_by_pkg = Counter()   # "os:ch:pkg:bld"
dl_clicks_by_pos = Counter()   # hero / ledger
gh_clicks_by_src = Counter()
gh_clicks_by_pos = Counter()   # nav_star / hero_star / toast_star / footer_star ...
film_clicks = 0
copy_clicks = 0

mirror_dl_dedup = set()  # (hour_bucket, ip_h, platform, filename)
mirror_dl_by_os = Counter()
mirror_dl_daily = Counter()

updater_dau = defaultdict(set)  # date -> set(ip_h)
updater_wau = set()
wau_cutoff = datetime.datetime.now(datetime.timezone.utc).timestamp() - 7 * 86400

log_entries_scanned = 0
earliest_ts = None
latest_ts = None

for path in files:
    try:
        fh = open(path, "r", encoding="utf-8", errors="ignore")
    except OSError:
        continue
    with fh:
        for line in fh:
            line = line.strip()
            if not line or line[0] != "{":
                continue
            try:
                rec = json.loads(line)
            except Exception:
                continue
            ts = rec.get("ts")
            if not isinstance(ts, (int, float)) or ts < cutoff:
                continue
            req = rec.get("request") or {}
            headers = req.get("headers") or {}
            ip = extract_client_ip(req, headers)
            if ip in ("127.0.0.1", "::1", ""):
                continue
            status = int(rec.get("status") or 0)
            method = req.get("method") or ""
            if method not in ("GET", "POST"):
                continue
            uri = req.get("uri") or "/"
            parsed = urlparse(uri)
            p = parsed.path
            q = parse_qs(parsed.query)
            ua = (headers.get("User-Agent") or [""])[0]
            ref = (headers.get("Referer") or [""])[0]

            log_entries_scanned += 1
            if earliest_ts is None or ts < earliest_ts:
                earliest_ts = ts
            if latest_ts is None or ts > latest_ts:
                latest_ts = ts

            day = datetime.datetime.fromtimestamp(ts, datetime.timezone.utc).strftime("%Y-%m-%d")
            ih = ip_hash(ip)

            # 1) In-app updater checks (DAU / WAU proxy)
            if p == "/downloads/updates.json" and status in (200, 304):
                if not BOT_RE.search(ua):
                    updater_dau[day].add(ih)
                    if ts >= wau_cutoff:
                        updater_wau.add(ih)
                continue

            # 2) Mirror installer downloads (dedupe Range chunks per IP+file+hour)
            if p.startswith("/downloads/") and status in (200, 206):
                low = p.lower()
                os_key = None
                if low.endswith(".dmg"):
                    os_key = "mac"
                elif low.endswith(".zip") or low.endswith(".exe"):
                    os_key = "win"
                elif low.endswith(".apk"):
                    os_key = "android"
                if os_key:
                    hour_bucket = int(ts // 3600)
                    key = (hour_bucket, ih, os_key, low)
                    if key not in mirror_dl_dedup:
                        mirror_dl_dedup.add(key)
                        mirror_dl_by_os[os_key] += 1
                        mirror_dl_daily[day] += 1
                continue

            # 3) Zero-cookie click beacon (/_e)
            if p == "/_e" and status == 204:
                act = clean_tag((q.get("a") or [""])[0], 16)
                src = clean_tag((q.get("src") or ["direct"])[0], 24) or "direct"
                cmp_tag = clean_tag((q.get("c") or [""])[0], 32)
                pos = clean_tag((q.get("pos") or ["unknown"])[0], 20) or "unknown"
                if src == "internal" or act == "setup_check":
                    continue
                if act == "dl":
                    os_key = clean_tag((q.get("os") or ["unknown"])[0], 12) or "unknown"
                    ch_key = clean_tag((q.get("ch") or ["unknown"])[0], 12) or "unknown"
                    pkg = clean_tag((q.get("pkg") or [""])[0], 40)
                    bld = clean_tag((q.get("bld") or [""])[0], 12)
                    dl_clicks_by_src[src] += 1
                    dl_clicks_by_os[os_key] += 1
                    dl_clicks_by_ch[ch_key] += 1
                    dl_clicks_by_pos[pos] += 1
                    pkg_label = f"{os_key}|{ch_key}|{pkg or '-'}|{('b'+bld) if bld and bld!='0' else '-'}"
                    dl_clicks_by_pkg[pkg_label] += 1
                    if cmp_tag:
                        campaign_dl[f"{src}:{cmp_tag}"] += 1
                elif act == "gh":
                    gh_clicks_by_src[src] += 1
                    gh_clicks_by_pos[pos] += 1
                elif act == "film":
                    film_clicks += 1
                elif act == "copy":
                    copy_clicks += 1
                continue

            # 4) Landing page visits (/ or /index.html), excluding bots
            if p in ("/", "/index.html") and status in (200, 304):
                if BOT_RE.search(ua):
                    continue
                ch = classify_channel(q, ref)
                cmp_tag = clean_tag((q.get("c") or q.get("utm_campaign") or [""])[0], 32)
                pv_total += 1
                uv_all.add(ih)
                channel_pv[ch] += 1
                channel_uv[ch].add(ih)
                daily_pv[day] += 1
                daily_uv[day].add(ih)
                if cmp_tag:
                    ckey = f"{ch}:{cmp_tag}"
                    campaign_pv[ckey] += 1
                    campaign_uv[ckey].add(ih)

out = {
    "window_days": days,
    "log_files": len(files),
    "entries_scanned": log_entries_scanned,
    "earliest_utc": datetime.datetime.fromtimestamp(earliest_ts, datetime.timezone.utc).isoformat() if earliest_ts else None,
    "latest_utc": datetime.datetime.fromtimestamp(latest_ts, datetime.timezone.utc).isoformat() if latest_ts else None,
    "site": {
        "pv": pv_total,
        "uv": len(uv_all),
        "by_channel": {
            ch: {"pv": channel_pv[ch], "uv": len(channel_uv[ch]), "dl_clicks": dl_clicks_by_src[ch], "gh_clicks": gh_clicks_by_src[ch]}
            for ch in sorted(set(channel_pv) | set(dl_clicks_by_src) | set(gh_clicks_by_src), key=lambda k: (-channel_pv[k], -dl_clicks_by_src[k], k))
        },
        "by_campaign": {
            ck: {"pv": campaign_pv[ck], "uv": len(campaign_uv[ck]), "dl_clicks": campaign_dl[ck]}
            for ck in sorted(set(campaign_pv) | set(campaign_dl), key=lambda k: (-campaign_pv[k], -campaign_dl[k], k))
        },
        "daily": [
            {"date": d, "pv": daily_pv[d], "uv": len(daily_uv[d])}
            for d in sorted(daily_pv)
        ],
    },
    "click_events": {
        "dl_total": sum(dl_clicks_by_src.values()),
        "dl_by_os": dict(dl_clicks_by_os),
        "dl_by_channel_target": dict(dl_clicks_by_ch),
        "dl_by_package": dict(dl_clicks_by_pkg.most_common(30)),
        "dl_by_position": dict(dl_clicks_by_pos),
        "gh_total": sum(gh_clicks_by_src.values()),
        "gh_by_position": dict(gh_clicks_by_pos),
        "film_clicks": film_clicks,
        "copy_clicks": copy_clicks,
    },
    "mirror_downloads": {
        "total": sum(mirror_dl_by_os.values()),
        "by_os": dict(mirror_dl_by_os),
        "daily": [{"date": d, "downloads": mirror_dl_daily[d]} for d in sorted(mirror_dl_daily)],
    },
    "active_installs_proxy": {
        "wau_7d": len(updater_wau),
        "dau_daily": [{"date": d, "active_ips": len(updater_dau[d])} for d in sorted(updater_dau)],
    },
}
print(json.dumps(out, ensure_ascii=False))
"""


def fetch_site_stats(days: int) -> dict[str, Any]:
    proc = subprocess.run(
        [
            "ssh",
            "-o",
            "BatchMode=yes",
            "-o",
            "ConnectTimeout=5",
            SITE_HOST,
            "python3",
            "-",
            str(days),
        ],
        input=REMOTE_LOG_AGGREGATOR,
        capture_output=True,
        text=True,
        timeout=15,
    )
    if proc.returncode != 0:
        return {"error": (proc.stderr or proc.stdout).strip() or f"ssh exit {proc.returncode}"}
    return json.loads(proc.stdout)


def publish_public_site_stats(payload: dict[str, Any]) -> None:
    gh = payload["github"]
    site = payload["site_logs"]
    gh_dl = gh["installer_downloads"]
    mirror_total = 0
    click_total = 0
    if isinstance(site, dict) and "error" not in site:
        mirror_total = int(site.get("mirror_downloads", {}).get("total") or 0)
        click_total = int(site.get("click_events", {}).get("dl_total") or 0)

    public_obj = {
        "updatedAt": payload["captured_at_local"],
        "githubStars": int(gh["stars"]),
        "githubDownloads": int(gh_dl["total"]),
        "githubByPlatform": {
            "mac": int(gh_dl["mac"]),
            "win": int(gh_dl["win"]),
            "android": int(gh_dl["android"]),
        },
        "mirrorDownloads": mirror_total,
        "siteDownloadClicks": click_total,
        "totalDownloads": int(gh_dl["total"]) + mirror_total,
    }
    raw = json.dumps(public_obj, ensure_ascii=False, indent=2) + "\n"
    remote_cmd = (
        "python3 -c 'import os,sys; d=sys.stdin.read(); "
        "p=\"/srv/polaclip-site/downloads/site-stats.json\"; t=p+\".tmp\"; "
        "open(t,\"w\",encoding=\"utf-8\").write(d); os.chmod(t,0o644); os.replace(t,p)'"
    )
    subprocess.run(
        ["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=5", SITE_HOST, remote_cmd],
        input=raw,
        text=True,
        check=True,
        timeout=10,
    )


def save_snapshot(snapshot: dict[str, Any]) -> Path:
    HISTORY_PATH.parent.mkdir(parents=True, exist_ok=True)
    today = snapshot["date_local"]
    existing_lines: list[str] = []
    if HISTORY_PATH.exists():
        for raw in HISTORY_PATH.read_text(encoding="utf-8").splitlines():
            if not raw.strip():
                continue
            try:
                obj = json.loads(raw)
                if obj.get("date_local") == today:
                    continue
            except Exception:
                pass
            existing_lines.append(raw)
    existing_lines.append(json.dumps(snapshot, ensure_ascii=False))
    HISTORY_PATH.write_text("\n".join(existing_lines) + "\n", encoding="utf-8")
    os.chmod(HISTORY_PATH, 0o600)
    return HISTORY_PATH


def label_channel(code: str) -> str:
    mapping = {
        "xhs": "小红书 (xhs)",
        "x": "X / Twitter (x)",
        "v2ex": "V2EX (v2ex)",
        "jike": "即刻 (jike)",
        "zhihu": "知乎 (zhihu)",
        "bilibili": "B站 (bilibili)",
        "wechat": "微信 (wechat)",
        "hn": "Hacker News (hn)",
        "reddit": "Reddit (reddit)",
        "ph": "Product Hunt (ph)",
        "github": "GitHub",
        "search": "搜索引擎",
        "direct": "直接/自然流量",
    }
    return mapping.get(code, code)


def print_report(data: dict[str, Any], saved_path: Path | None, published_stats: bool) -> None:
    gh = data["github"]
    site = data["site_logs"]
    dl = gh["installer_downloads"]
    tr = gh["traffic_14d"]

    print(f"=== PolaClip 增长、归因与多包下载统计 ({data['captured_at_local']}) ===\n")
    print("[1] GitHub 累计表现")
    print(
        f"  Stars: {gh['stars']} | Forks: {gh['forks']} | Releases: {gh['release_count']} | "
        f"安装包累计下载: {dl['total']} (macOS {dl['mac']} / Win {dl['win']} / Android {dl['android']})"
    )
    print(
        f"  近 14 天 Traffic: 页面访问 {tr['views_count']} ({tr['views_uniques']} UV) | "
        f"Clones {tr['clones_count']} ({tr['clones_uniques']} UV)"
    )
    if tr["referrers"]:
        refs = ", ".join(f"{r['referrer']}({r['count']}/{r['uniques']}UV)" for r in tr["referrers"][:6])
        print(f"  GitHub 来源 Top: {refs}")
    recent_rels = gh["releases"][-8:][::-1]
    if recent_rels:
        print("\n  近期 GitHub Releases 分端下载:")
        print(f"  {'版本 Tag':<14} {'合计':>5} {'macOS':>6} {'Win':>5} {'Android':>8}")
        for r in recent_rels:
            print(f"  {r['tag']:<14} {r['app_total']:>5} {r['mac']:>6} {r['win']:>5} {r['android']:>8}")

    print("\n[2] 官网渠道归因与埋点点击 (近 %d 天)" % data["window_days"])
    if "error" in site:
        print(f"  [!] 无法读取下载站日志: {site['error']}")
    else:
        s = site["site"]
        ce = site["click_events"]
        md = site["mirror_downloads"]
        ap = site["active_installs_proxy"]
        ch_t = ce.get("dl_by_channel_target", {})
        print(
            f"  官网访问: {s['pv']} PV / {s['uv']} UV | "
            f"下载按钮点击: {ce['dl_total']} (GitHub {ch_t.get('gh', 0)} / 官网备用 {ch_t.get('mirror', 0)} / TestFlight {ch_t.get('tf', 0)}) | "
            f"GitHub 跳转: {ce['gh_total']}"
        )
        print(
            f"  互动意向: 观看演示短片 {ce.get('film_clicks', 0)} 次 | 复制自建中继 {ce.get('copy_clicks', 0)} 次"
        )
        print(
            f"  官网备用镜像实际下载: {md['total']} "
            f"(macOS {md['by_os'].get('mac', 0)} / Win {md['by_os'].get('win', 0)} / Android {md['by_os'].get('android', 0)}) | "
            f"近 7 天活跃设备估算 (WAU): {ap['wau_7d']}"
        )
        if s["by_channel"]:
            print("\n  分渠道归因漏斗:")
            print(f"  {'渠道':<20} {'PV':>5} {'UV':>5} {'下载点击':>8} {'点GH':>6} {'下载转化':>8}")
            for ch, st in s["by_channel"].items():
                conv = f"{(st['dl_clicks'] / st['uv'] * 100):.0f}%" if st["uv"] > 0 else "-"
                print(
                    f"  {label_channel(ch):<20} {st['pv']:>5} {st['uv']:>5} "
                    f"{st['dl_clicks']:>8} {st['gh_clicks']:>6} {conv:>8}"
                )
        else:
            print("  (等待首批真实访客流量进入)")

        if ce.get("dl_by_package"):
            print("\n  分包/目标渠道下载点击明细:")
            for k, cnt in ce["dl_by_package"].items():
                parts = k.split("|")
                print(f"    - {parts[0]:<4} / {parts[1]:<6} / {parts[2]:<22} ({parts[3]}): {cnt}")

        if ce.get("dl_by_position") or ce.get("gh_by_position"):
            dl_pos = ", ".join(f"{k}:{v}" for k, v in sorted(ce.get("dl_by_position", {}).items()))
            gh_pos = ", ".join(f"{k}:{v}" for k, v in sorted(ce.get("gh_by_position", {}).items()))
            print(f"\n  按钮位分布: 下载[{dl_pos or '-'}] | GitHub[{gh_pos or '-'}]")

        if s["by_campaign"]:
            print("\n  帖子级细分 (?from=...&c=...):")
            for ck, st in s["by_campaign"].items():
                print(f"    - {ck}: {st['pv']} PV / {st['uv']} UV / {st.get('dl_clicks', 0)} 下载点击")

    if published_stats:
        print("\n已同步最新聚合数据至官网: https://polaclip.evilsngx.ccwu.cc/downloads/site-stats.json")
    if saved_path:
        print(f"历史快照已更新: {saved_path}")


def main() -> int:
    parser = argparse.ArgumentParser(description="PolaClip 跨渠道增长与下载统计")
    parser.add_argument("--days", type=int, default=14, help="官网日志统计天数（默认 14）")
    parser.add_argument("--publish-stats", action="store_true", help="同时将聚合下载数同步至官网 site-stats.json")
    parser.add_argument("--no-save", action="store_true", help="不写入每日历史 JSONL 快照")
    parser.add_argument("--json", action="store_true", help="以 JSON 格式输出")
    args = parser.parse_args()

    now_local = dt.datetime.now().astimezone()
    with concurrent.futures.ThreadPoolExecutor(max_workers=2) as ex:
        f_gh = ex.submit(fetch_github_stats)
        f_site = ex.submit(fetch_site_stats, args.days)
        gh_stats = f_gh.result()
        site_stats = f_site.result()

    payload = {
        "date_local": now_local.strftime("%Y-%m-%d"),
        "captured_at_local": now_local.isoformat(timespec="seconds"),
        "window_days": args.days,
        "github": gh_stats,
        "site_logs": site_stats,
    }

    if args.publish_stats:
        publish_public_site_stats(payload)

    saved_path = None if args.no_save else save_snapshot(payload)
    if args.json:
        print(json.dumps(payload, ensure_ascii=False, indent=2))
    else:
        print_report(payload, saved_path, args.publish_stats)
    return 0


if __name__ == "__main__":
    sys.exit(main())
