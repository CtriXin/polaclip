#!/usr/bin/env python3
"""Render PolaClip vector brand SVGs into full multi-platform icon deliverables.

Uses a single headless Chromium pass over a transparent sprite sheet (namespace-isolated SVG IDs)
so all renders finish cleanly in ~2-3 seconds with full SVG filter/gradient/alpha fidelity.
"""
import io
import os
import re
import shutil
import struct
import subprocess
import tempfile
from pathlib import Path
from PIL import Image

ROOT = Path(__file__).resolve().parent.parent
BRAND = ROOT / "assets/brand"
CHROME = os.environ.get("CHROME", "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome")


def prefix_svg_ids(svg_text: str, prefix: str) -> str:
    ids = set(re.findall(r'\bid="([^"]+)"', svg_text))
    for oid in ids:
        nid = f"{prefix}_{oid}"
        svg_text = svg_text.replace(f'id="{oid}"', f'id="{nid}"')
        svg_text = svg_text.replace(f"url(#{oid})", f"url(#{nid})")
        svg_text = svg_text.replace(f"href=\"#{oid}\"", f"href=\"#{nid}\"")
    return svg_text


def render_sprite(slots: list[tuple[str, Path, int, int, int]]) -> dict[str, Image.Image]:
    """slots: [(key, svg_path, x, y, size), ...] rendered in one Chromium screenshot."""
    sheet_w = max(x + sz for _, _, x, _, sz in slots) + 32
    sheet_h = max(y + sz for _, _, _, y, sz in slots) + 32

    parts = []
    for idx, (key, svg_path, x, y, sz) in enumerate(slots):
        raw = prefix_svg_ids(svg_path.read_text(encoding="utf-8"), f"s{idx}")
        parts.append(
            f'<div style="position:absolute;left:{x}px;top:{y}px;width:{sz}px;height:{sz}px;overflow:hidden;">'
            f'{raw}</div>'
        )
    html = (
        f"<!doctype html><html><head><meta charset='utf-8'>"
        f"<style>html,body{{margin:0;padding:0;width:{sheet_w}px;height:{sheet_h}px;background:transparent;overflow:hidden;position:relative;}}"
        f"div>svg{{display:block;width:100%;height:100%;}}</style></head>"
        f"<body>{''.join(parts)}</body></html>"
    )
    tmp_dir = Path(tempfile.mkdtemp(prefix="polaclip-sprite-"))
    try:
        html_path = tmp_dir / "sheet.html"
        out_png = tmp_dir / "sheet.png"
        html_path.write_text(html, encoding="utf-8")
        cmd = [
            CHROME,
            "--headless=new",
            "--disable-gpu",
            "--no-sandbox",
            "--hide-scrollbars",
            "--default-background-color=00000000",
            "--force-device-scale-factor=1",
            f"--window-size={sheet_w},{sheet_h}",
            f"--screenshot={out_png}",
            html_path.as_uri(),
        ]
        subprocess.run(cmd, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=12)
        sheet = Image.open(out_png).convert("RGBA")
        out = {}
        for key, _, x, y, sz in slots:
            out[key] = sheet.crop((x, y, x + sz, y + sz)).copy()
        return out
    finally:
        shutil.rmtree(tmp_dir, ignore_errors=True)


def write_ico(images_by_size: dict[int, Image.Image], out_ico: Path):
    """Write a multi-resolution Windows ICO with PNG-encoded RGBA frames."""
    sizes = sorted(images_by_size.keys())
    entries = []
    payloads = []
    for sz in sizes:
        im = images_by_size[sz].convert("RGBA")
        if im.size != (sz, sz):
            im = im.resize((sz, sz), Image.Resampling.LANCZOS)
        buf = io.BytesIO()
        im.save(buf, format="PNG", optimize=True)
        data = buf.getvalue()
        entries.append((sz, len(data)))
        payloads.append(data)

    header = struct.pack("<HHH", 0, 1, len(sizes))
    offset = 6 + 16 * len(sizes)
    dir_bytes = bytearray()
    for sz, length in entries:
        w_byte = 0 if sz >= 256 else sz
        h_byte = 0 if sz >= 256 else sz
        dir_bytes += struct.pack("<BBBBHHII", w_byte, h_byte, 0, 0, 1, 32, length, offset)
        offset += length

    out_ico.parent.mkdir(parents=True, exist_ok=True)
    out_ico.write_bytes(header + bytes(dir_bytes) + b"".join(payloads))


def main():
    slots = [
        ("master_1024", BRAND / "PolaClip-icon-master.svg", 0, 0, 1024),
        ("macos_1024",  BRAND / "PolaClip-icon-macos.svg", 1056, 0, 1024),
        ("and_bg_432",  BRAND / "PolaClip-adaptive-background.svg", 0, 1056, 432),
        ("and_fg_432",  BRAND / "PolaClip-adaptive-foreground.svg", 464, 1056, 432),
        ("macos_32",    BRAND / "PolaClip-icon-macos.svg", 928, 1056, 32),
        ("icon_16",     BRAND / "PolaClip-icon-16.svg", 992, 1056, 16),
        ("mb_18",       BRAND / "PolaClip-menubar-template.svg", 1040, 1056, 18),
        ("mb_36",       BRAND / "PolaClip-menubar-template.svg", 1088, 1056, 36),
    ]
    imgs = render_sprite(slots)

    # Opaque 1024x1024 RGB master (strictly zero alpha for iOS / full-bleed)
    im_master_rgba = imgs["master_1024"]
    im_master_rgb = Image.new("RGB", (1024, 1024), (228, 221, 208))
    im_master_rgb.paste(im_master_rgba, mask=im_master_rgba.split()[3])

    im_macos = imgs["macos_1024"]
    im_macos_32 = imgs["macos_32"]
    im_16 = imgs["icon_16"]
    im_and_bg = imgs["and_bg_432"].convert("RGB")
    im_and_fg = imgs["and_fg_432"]

    # 1. Master + macOS + 16px PNGs
    im_master_rgb.save(BRAND / "PolaClip-1024.png", "PNG", optimize=True)
    im_macos.save(BRAND / "PolaClip-macos-1024.png", "PNG", optimize=True)
    im_16.save(BRAND / "PolaClip-16.png", "PNG", optimize=True)
    im_macos_32.save(BRAND / "PolaClip-32.png", "PNG", optimize=True)

    # 2. macOS .icns (16..1024 full iconset; 16px uses dedicated line-free vector)
    tmp_icns = Path(tempfile.mkdtemp(prefix="polaclip-icns-"))
    try:
        iconset = tmp_icns / "PolaClip.iconset"
        iconset.mkdir()
        im_16.save(iconset / "icon_16x16.png", "PNG")
        mac_slots = [
            ("icon_16x16@2x.png", 32),
            ("icon_32x32.png", 32),
            ("icon_32x32@2x.png", 64),
            ("icon_128x128.png", 128),
            ("icon_128x128@2x.png", 256),
            ("icon_256x256.png", 256),
            ("icon_256x256@2x.png", 512),
            ("icon_512x512.png", 512),
            ("icon_512x512@2x.png", 1024),
        ]
        for fname, sz in mac_slots:
            frame = im_macos_32 if sz == 32 else im_macos.resize((sz, sz), Image.Resampling.LANCZOS)
            frame.save(iconset / fname, "PNG")
        subprocess.run(
            ["iconutil", "-c", "icns", str(iconset), "-o", str(BRAND / "PolaClip.icns")],
            check=True,
            timeout=5,
        )
    finally:
        shutil.rmtree(tmp_icns, ignore_errors=True)

    # 3. iOS 1024x1024 strictly opaque RGB PNG
    ios_dir = BRAND / "ios/AppIcon.appiconset"
    ios_dir.mkdir(parents=True, exist_ok=True)
    im_master_rgb.save(ios_dir / "AppIcon-1024.png", "PNG", optimize=True)
    ios_app_dir = ROOT / "ios/PolaClip/Assets.xcassets/AppIcon.appiconset"
    if ios_app_dir.exists():
        shutil.copy2(ios_dir / "AppIcon-1024.png", ios_app_dir / "AppIcon-1024.png")

    # 4. Android legacy mipmap + adaptive foreground/background layers + mipmap-anydpi-v26/ic_launcher.xml
    and_densities = [
        ("mipmap-mdpi", 48, 108),
        ("mipmap-hdpi", 72, 162),
        ("mipmap-xhdpi", 96, 216),
        ("mipmap-xxhdpi", 144, 324),
        ("mipmap-xxxhdpi", 192, 432),
    ]
    and_brand = BRAND / "android"
    and_res = ROOT / "android/res"
    for folder, legacy_px, adapt_px in and_densities:
        d = and_brand / folder
        d.mkdir(parents=True, exist_ok=True)
        im_master_rgb.resize((legacy_px, legacy_px), Image.Resampling.LANCZOS).save(
            d / "ic_launcher.png", "PNG", optimize=True
        )
        im_and_fg.resize((adapt_px, adapt_px), Image.Resampling.LANCZOS).save(
            d / "ic_launcher_foreground.png", "PNG", optimize=True
        )
        im_and_bg.resize((adapt_px, adapt_px), Image.Resampling.LANCZOS).save(
            d / "ic_launcher_background.png", "PNG", optimize=True
        )
        if and_res.exists():
            dst = and_res / folder
            dst.mkdir(parents=True, exist_ok=True)
            shutil.copy2(d / "ic_launcher.png", dst / "ic_launcher.png")
            shutil.copy2(d / "ic_launcher_foreground.png", dst / "ic_launcher_foreground.png")
            shutil.copy2(d / "ic_launcher_background.png", dst / "ic_launcher_background.png")

    adaptive_xml = (
        '<?xml version="1.0" encoding="utf-8"?>\n'
        '<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">\n'
        '    <background android:drawable="@mipmap/ic_launcher_background" />\n'
        '    <foreground android:drawable="@mipmap/ic_launcher_foreground" />\n'
        '</adaptive-icon>\n'
    )
    v26_brand = and_brand / "mipmap-anydpi-v26"
    v26_brand.mkdir(parents=True, exist_ok=True)
    (v26_brand / "ic_launcher.xml").write_text(adaptive_xml, encoding="utf-8")
    if and_res.exists():
        v26_res = and_res / "mipmap-anydpi-v26"
        v26_res.mkdir(parents=True, exist_ok=True)
        (v26_res / "ic_launcher.xml").write_text(adaptive_xml, encoding="utf-8")

    # 5. Windows .ico (16/24/32/48/256; 16px uses dedicated line-free vector)
    win_imgs = {
        16: im_16,
        24: im_macos.resize((24, 24), Image.Resampling.LANCZOS),
        32: im_macos_32,
        48: im_macos.resize((48, 48), Image.Resampling.LANCZOS),
        256: im_macos.resize((256, 256), Image.Resampling.LANCZOS),
    }
    write_ico(win_imgs, BRAND / "windows/PolaClip.ico")
    win_assets = ROOT / "windows/assets"
    if win_assets.exists():
        shutil.copy2(BRAND / "windows/PolaClip.ico", win_assets / "PolaClip.ico")

    # 6. Web + docs/assets/brand mirror
    web_dir = BRAND / "web"
    web_dir.mkdir(parents=True, exist_ok=True)
    im_16.save(web_dir / "favicon-16.png", "PNG", optimize=True)
    im_macos_32.save(web_dir / "favicon-32.png", "PNG", optimize=True)
    im_master_rgb.resize((180, 180), Image.Resampling.LANCZOS).save(web_dir / "apple-touch-icon.png", "PNG", optimize=True)
    im_master_rgb.resize((512, 512), Image.Resampling.LANCZOS).save(web_dir / "icon-512.png", "PNG", optimize=True)

    docs_brand = ROOT / "docs/assets/brand"
    if docs_brand.exists():
        shutil.copy2(BRAND / "PolaClip-1024.png", docs_brand / "PolaClip-1024.png")
        docs_web = docs_brand / "web"
        docs_web.mkdir(parents=True, exist_ok=True)
        for wf in ["favicon-16.png", "favicon-32.png", "apple-touch-icon.png", "icon-512.png"]:
            shutil.copy2(web_dir / wf, docs_web / wf)

    # 7. Menu bar monochrome template PNGs (@1x 18px, @2x 36px)
    mb_dir = BRAND / "menubar"
    mb_dir.mkdir(parents=True, exist_ok=True)
    imgs["mb_18"].save(mb_dir / "PolaClip-menubar-template.png", "PNG", optimize=True)
    imgs["mb_36"].save(mb_dir / "PolaClip-menubar-template@2x.png", "PNG", optimize=True)

    print("ALL BRAND ICONS BUILT SUCCESSFULLY")
    print("  iOS mode:", Image.open(ios_dir / "AppIcon-1024.png").mode, Image.open(ios_dir / "AppIcon-1024.png").size)
    print("  icns size:", (BRAND / "PolaClip.icns").stat().st_size, "bytes")
    print("  ico size:", (BRAND / "windows/PolaClip.ico").stat().st_size, "bytes")


if __name__ == "__main__":
    main()
