<p align="center">
  <img src="assets/brand/PolaClip-1024.png" width="96" alt="PolaClip icon">
</p>

<h1 align="center">PolaClip</h1>

<p align="center">
  <strong>Invisible until needed — your Polaroid clipboard for Mac, Windows, iPhone &amp; Android</strong><br>
  <sub>Free &amp; MIT Open Source · No Account Required · End-to-End Encrypted</sub>
</p>

<p align="center">
  <a href="https://polaclip.evilsngx.ccwu.cc/?lang=en"><img src="https://img.shields.io/badge/Website-polaclip.evilsngx.ccwu.cc-E54826?style=flat-square" alt="Website"></a>
  <a href="https://github.com/CtriXin/polaclip/releases/latest"><img src="https://img.shields.io/github/v/release/CtriXin/polaclip?style=flat-square&color=10B981&label=Release" alt="Latest Release"></a>
  <a href="https://github.com/CtriXin/polaclip/releases"><img src="https://img.shields.io/github/downloads/CtriXin/polaclip/total?style=flat-square&color=3B82F6&label=Downloads" alt="GitHub Downloads"></a>
  <a href="https://github.com/CtriXin/polaclip/stargazers"><img src="https://img.shields.io/github/stars/CtriXin/polaclip?style=flat-square&color=F59E0B&label=Stars" alt="GitHub Stars"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-111318?style=flat-square" alt="MIT License"></a>
</p>

<p align="center">
  <a href="README.md">简体中文</a> ·
  <strong>English</strong> ·
  <a href="https://polaclip.evilsngx.ccwu.cc/?lang=en">Website &amp; 42s Film</a> ·
  <a href="#download">Download</a> ·
  <a href="#screenshots">Screenshots</a> ·
  <a href="PROTOCOL_V3.md">Protocol v3</a> ·
  <a href="relay/README.md">Self-Host Relay</a>
</p>

<p align="center">
  <a href="https://polaclip.evilsngx.ccwu.cc/?lang=en">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="docs/assets/media/mk-hero-dark-en.webp">
      <source media="(prefers-color-scheme: light)" srcset="docs/assets/media/mk-hero-light-en.webp">
      <img src="docs/assets/media/mk-hero-light-en.webp" width="960" alt="PolaClip Polaroid tray: quiet notch capture, left shelf rail, 4 paper stocks, and 35mm secret sleeve">
    </picture>
  </a>
</p>

---

Built out of frustration with cold, cluttered clipboard lists that pop up and steal window focus every time you take a screenshot.

**PolaClip** stays completely out of sight while you work, tucking new captures quietly into the notch. Glide your cursor to the top edge (or double-tap `Fn` / press a mouse side button) to drop a slim frosted Polaroid tray — batch-drag stacks into chat, pin floating sticky notes with on-image OCR, annotate in a clean darkroom, and sync across Mac, Windows, iPhone, and Android with zero account.

## Download

> Primary installers are served via **GitHub Releases CDN** with [`SHA256SUMS.txt`](https://github.com/CtriXin/polaclip/releases/latest/download/SHA256SUMS.txt), plus direct mirrors on every row.

| Platform | Version | Size | GitHub Releases (Recommended) | Mirror | Notes |
|---|---|---|---|---|---|
| **macOS 14+** | `v1.0.0` | 10.5 MB | **[PolaClip-1.0.0.dmg](https://github.com/CtriXin/polaclip/releases/latest/download/PolaClip-1.0.0.dmg)** | [Direct](https://polaclip.evilsngx.ccwu.cc/downloads/PolaClip-1.0.0.dmg) | Apple Silicon &amp; Intel Universal, Apple notarized, built-in updater |
| **Windows 10 / 11** | `v1.0.0` | 698 KB | **[PolaClip-Windows.zip](https://github.com/CtriXin/polaclip/releases/latest/download/PolaClip-Windows.zip)** | [Direct](https://polaclip.evilsngx.ccwu.cc/downloads/PolaClip-Windows.zip) | Unzip &amp; run `Install-PolaClip.cmd` — no admin rights needed |
| **Android 8+** | `v1.0.0` | 19 MB | **[PolaClip.apk](https://github.com/CtriXin/polaclip/releases/latest/download/PolaClip.apk)** | [Direct](https://polaclip.evilsngx.ccwu.cc/downloads/PolaClip.apk) | Foldable two-column UI, offline OCR, 60s self-burning SMS OTP sync |
| **iOS 17+** | `v1.0.0` | TestFlight | **[Open TestFlight](https://testflight.apple.com/)** | [Source](ios/) | Polaroid main app, Share sheet, on-device OCR &amp; offline keyboard |

---

## Screenshots

<table>
  <tr>
    <td width="50%" valign="top">
      <img src="docs/assets/media/mk-gallery-papers-en.webp" alt="4 Gallery Polaroid paper stocks and archival barcode text cards"><br>
      <sub><b>4 Gallery Paper Stocks &amp; Crisp Text Cards</b>: Switch between Leica White, Darkroom Black, Vintage Polaroid, and Pastel stocks — paired with haze-free barcode text cards and 6 film accents.</sub>
    </td>
    <td width="50%" valign="top">
      <img src="docs/assets/media/mk-wf-sticky-en.webp" alt="Floating image sticky note with on-image OCR, word split, and line-by-line burn"><br>
      <sub><b>Floating Sticky Notes</b>: Drag any card onto the desktop to pin it above windows. Switch <i>Original / Region OCR / Word Split</i> in place, and torch multi-line notes line by line after copying.</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <img src="docs/assets/media/mk-wf-annotator-en.webp" alt="Spacious 6-tool Darkroom Annotator"><br>
      <sub><b>Spacious Darkroom Annotator</b>: Minimal 6-tool bar with an auto-hiding style popover, pointer <code>V</code> drag &amp; corner scaling, borderless text, <code>Shift</code>-straight line, and checkerboard mosaic.</sub>
    </td>
    <td width="50%" valign="top">
      <img src="docs/assets/media/mk-wf-skills-on-en.webp" alt="Live Settings capability preview cards and automatic Markdown cleanup"><br>
      <sub><b>Live Settings Previews &amp; Markdown Cleanup</b>: Flip any capability switch to preview before/after behavior live; copied <code>##</code> and <code>**</code> Markdown pastes as clean plain text automatically.</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <img src="docs/assets/media/mk-dark-35mm-en.webp" alt="35mm secret film sleeve and automatic screen-share stealth"><br>
      <sub><b>35mm Secret Film &amp; Screen-Share Stealth</b>: Passwords and API keys tuck into darkroom sleeves (hold to reveal for 3s) and hide automatically during screen sharing or recording.</sub>
    </td>
    <td width="50%" valign="top">
      <img src="docs/assets/media/mk-temp-room-en.webp" alt="4-device E2EE sync and 6-digit RAM Temp Room"><br>
      <sub><b>4-Device Sync &amp; 30-Min Temp Rooms</b>: Automatic LAN direct over the same Wi-Fi, plus 6-digit RAM-only ephemeral rooms to drop files to teammates without leaving your personal sync group.</sub>
    </td>
  </tr>
</table>

---

## Everyday Details

- **Quiet by default, instant on demand**: Captures slide into the notch without popups or stealing focus. Wake via top-edge hover, double-tap `Fn`, mouse side button, or conflict-free screen corners tuned on a **1:1 live trigger mini-map**.
- **Finder-style `⌘` multi-select batch drag**: `⌘`-click or `⇧`-select multiple prints to drag a whole stack straight into Slack, Discord, or permanent left-rail shelves.
- **100% on-device OCR**: Full-image OCR, region selection, and word splitting run locally on your machine — fast offline, zero cloud uploads.
- **Built for screen sharing**: Password managers are skipped by default, secrets stay masked inside 35mm film sleeves, and the entire tray hides from viewers whenever you share or record your screen.
- **Account-free 4-platform sync**: Pair Mac, Windows, iPhone, and Android with an 8-character code and 6-digit in-person verification (up to 6 devices per group), with automatic offline catch-up on wake.

---

## Privacy &amp; Sync Architecture

| Aspect | How It Works |
|---|---|
| **Encryption** | End-to-end encrypted before leaving your device (`AES-256-GCM` / Protocol v3); relays never hold keys |
| **Same Wi-Fi** | Automatic peer-to-peer LAN direct transfer (up to `12 MB` per image, never touches the internet) |
| **Across Networks** | Free built-in E2EE relay (RAM-only forwarding, auto-purged within `10 min`, up to `5 MB` per image) |
| **SMS OTP Relay** | Android OTP extraction syncs straight to desktop and self-burns in `60 seconds` |
| **iOS Keyboard** | Strict zero-network sandbox; reads authorized clips locally via App Group only |

<details>
<summary><strong>For Developers: Self-Host Relay &amp; Build From Source</strong></summary>

### 1. Run Your Own Private Relay (Optional)

The relay server is MIT-licensed as a single Go binary. Run it on your VPS or intranet and point PolaClip Settings to your URL:

```bash
polaclip-relay -profile private -admin-token-file ./admin.token -state-file ./state.json
```

See [`relay/README.md`](relay/README.md) and [`PROTOCOL_V3.md`](PROTOCOL_V3.md) for protocol details.

### 2. Build All 4 Platforms From Source

```bash
# macOS (unit tests + Universal App & DMG)
swift test
bash scripts/build-app.sh

# Windows (zero external dependencies; compiles with built-in .NET Framework csc.exe)
bash windows/tools/run-tests.sh
# On Windows PowerShell: .\windows\build.ps1 && .\windows\install.ps1

# Android
bash android/tests/run-tests.sh
bash android/build.sh

# iOS (requires XcodeGen)
bash ios/tests/run-tests.sh
```

</details>

---

## License

MIT License. PolaClip builds on **Tendedero** (© Alejandro Buján) via its derivative Clipline; PolaClip additions and redesign © CtriXin. See [LICENSE](LICENSE) and [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md).

If PolaClip makes your daily copy-and-paste calmer, consider dropping a **Star** on GitHub!
