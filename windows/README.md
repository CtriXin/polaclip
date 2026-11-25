# PolaClip for Windows

Native Windows 10/11 client for **PolaClip（拍立贴）** — zero external SDK or NuGet dependencies, compiled directly with Windows' built-in `.NET Framework 4.8 csc.exe` (100% C# 5 compatible).

## Highlights

- **Win11 × Dieter Rams Modern UI**: Auto-follows Windows dark/light theme (`AppsUseLightTheme`), applies DWM rounded corners (`DWMWCP_ROUND`) and immersive dark chrome, custom frameless 4-tab navigation, capsule toggle switches, thin vermilion (`#FF5A36`) sliders with monospace value pills.
- **Top-Center Floating Polaroid Tray (`PlacementMode.Top`, default)**:
  - Hover top-center edge (configurable `50–600 ms`, default `160 ms`) with 60fps progress ribbon, or press `Ctrl+Alt+P` / click tray icon.
  - Horizontal archival-paper Polaroid card strip with wheel horizontal scroll, frosted `‹` / `›` page buttons, `✓ COPIED` stamp (`0.35 s` auto-hide), 📌 pin lock, and Left / Right / Both edge modes.
- **Persistent Grouped Pinboard**: Built-in `常用` / `密钥` + unlimited custom groups, encrypted locally via Windows DPAPI (`%APPDATA%\PolaClip\pinboard.dat`).
- **Markdown Stripper**: Right-click any text card to copy raw or copy with Markdown stripped (or enable by default in Settings).
- **End-to-End Encrypted Blind Relay + CrossDesk LAN-First Direct**:
  - Uses native Windows CNG **`bcrypt.dll`** AES-256-GCM (RFC 5116, byte-compatible with Apple CryptoKit `AES.GCM`).
  - One-click Sydney public blind relay room (`https://polaclip.evilsngx.ccwu.cc`): relay forwards ciphertext only and never stores, decrypts, or intercepts data; keys live solely in local DPAPI.
  - Automatically prefers 250ms LAN direct delivery (`⚡ 局域网直连`) when peers share a LAN/Tailscale network, falling back seamlessly to `☁️ E2EE 加密中继`.
- **Screen-Capture & Clipboard Privacy**:
  - Optional screen-capture exclusion (`SetWindowDisplayAffinity` / `WDA_EXCLUDEFROMCAPTURE`): off by default on Windows so remote-desktop tools remain visible, with a 1-click live toggle in the tray menu and Settings → 常驻与隐私.
  - Restrained `3 px` warm vermilion top-edge breathing glow (`BreathOnly` default) with 3 independent triggers and multi-screen scope.
  - Remote clips, secrets, pairing codes, and OTPs carry Windows clipboard history & cloud-clipboard exclusion flags; secrets are never synced by default and always display a fixed-length uniform mask.

## Build & Install (Windows, no admin, no SDK)

```powershell
.\build.ps1                 # -> build\PolaClip.exe (csc.exe /warn:4)
.\install.ps1               # install to %LOCALAPPDATA%\PolaClip + Start Menu + launch
.\install.ps1 -AutoStart    # ... and start with Windows
.\uninstall.ps1 [-Purge]    # remove (keep or purge %APPDATA%\PolaClip)
```

For end users: right-click `PolaClip-Windows.zip` → **Extract All**, then double-click `Install-PolaClip.cmd`.

| Item | Value |
|---|---|
| Binary | `%LOCALAPPDATA%\PolaClip\PolaClip.exe` |
| Config & Pinboard | `%APPDATA%\PolaClip` (`settings.ini`, `pinboard.dat`) |
| Single-instance Mutex | `Local\PolaClipSingleInstance` |
| Hotkey | `Ctrl+Alt+P` (toggle) / `Esc` (close) |
| Pairing URI | `polaclip://e2ee?...` / `polaclip://pair?...` |

## Cross-check & Tests

- `windows/tools/check-compile.sh` (`WARN=4` C# 5 compile verification against `.NET Framework 4.8` reference assemblies).
- `windows/tools/run-tests.sh` (unit tests for `Zipper`, `Feedback`, `TempStore`, `FrameQueue`, `SyncProtocol`, `RelayCrypto`, `MarkdownStripper`, `PinboardStore`).
