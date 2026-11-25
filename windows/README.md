# PolaClip for Windows

Native Windows 10/11 client for **PolaClip（拍立贴）** — zero external SDK or NuGet dependencies, compiled directly with Windows' built-in `.NET Framework 4.8 csc.exe` (100% C# 5 compatible).

## Highlights

- **Win11 × Dieter Rams Modern UI**: Auto-follows Windows dark/light theme (`AppsUseLightTheme`), applies DWM rounded corners (`DWMWCP_ROUND`) and immersive dark chrome, custom frameless 4-tab navigation, capsule toggle switches, thin vermilion (`#FF5A36`) sliders with monospace value pills.
- **Top-Center Floating Polaroid Tray (`PlacementMode.Top`, default)**:
  - Hover top-center edge (configurable `50–600 ms`, default `160 ms`) with 60fps progress ribbon, or press `Ctrl+Alt+P` / click tray icon.
  - Horizontal archival-paper Polaroid card strip with wheel horizontal scroll, frosted `‹` / `›` page buttons, `✓ COPIED` stamp (`0.35 s` auto-hide), 📌 pin lock, and Left / Right / Both edge modes.
- **Persistent Grouped Pinboard**: Built-in `常用` / `密钥` + unlimited custom groups, encrypted locally via Windows DPAPI (`%APPDATA%\PolaClip\pinboard.dat`).
- **Markdown Stripper**: Right-click any text card to copy raw or copy with Markdown stripped (or enable by default in Settings).
- **PolaClip Sync Protocol v3 (`PROTOCOL_V3.md` v3.0-rc3)** — end-to-end encrypted, single-owner groups:
  - Every clip is an AES-256-GCM envelope with an 11-line AAD (room / epoch / sender / instance / seq / ts / meta_kind / ephemeral / ttl / target) and binary inner framing, using native Windows CNG **`bcrypt.dll`** (with AAD); P-256 ECDH via `ECDiffieHellmanCng` (`KeyDerivationFunction = Hash`, SHA-256 → `dh = SHA-256(Z)`).
  - Every request is HMAC-SHA256 signed (`X-Pola-*` headers, server-corrected clock); no bearer tokens, no `?token=`, no plaintext path.
  - Pairing: the owner opens a 120 s window (「添加设备」), the new device shows a 6-digit SAS that is typed on the owner (3 attempts, separate 3-commit quotas for LAN / invite, slot token on invite links `polaclip://v3/pair?...`). No PIN.
  - Kick = permanent credential revocation + atomic epoch rotation + per-device encrypted rekey mailbox; offline devices catch up from the mailbox first.
  - Relay is optional and blind (self-hosted `polaclip-relay`, `private` / `public` profiles with pre-send quota checks). Built-in default: the best-effort public relay `RelayConfig.DefaultRelayUrl = "https://polaclip.evilsngx.ccwu.cc"` (ciphertext only, `public` profile limits); switch to your own relay in Settings. Grant / QR relay > Settings > constant; with no relay at all the UI shows 「需要填写中继地址」.
  - CrossDesk-style LAN fast path: encrypted `lan_hint`, 250 ms `/api/lan/hello` HMAC probe, direct inbox; relay unreachable → LAN only with 「跨网络暂不可用」.
  - Upgrading from v2 wipes the old pairing and shows 「PolaClip 已升级为端到端加密，请重新配对」.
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
| Group keys | DPAPI CurrentUser `%APPDATA%\PolaClip\v3-group.dat` (never synced / uploaded) |
| Pairing URI | `polaclip://v3/pair?...` (v2 `polaclip://e2ee` / `polaclip://pair` links are rejected as legacy) |
| LAN hub / inbox port | `8766` (+8 fallback) |

## Cross-check & Tests

- `windows/tools/check-compile.sh` — `WARN=4` C# 5 compile of every `src/*.cs` against the `.NET Framework 4.8` reference assemblies (`NET48_REFS=...`).
- `windows/tools/run-tests.sh` — .NET 8 runner: zipper / feedback / SyncTemp / FrameQueue / Markdown / Pinboard / security-audit tests, plus Protocol v3:
  - **Gate 1** `tests/V3VectorsTests.cs`: all 87 `spec/v3/vectors.json` vectors + 20 negative tamper cases (managed fallback),
  - `tests/V3EngineTests.cs`: LAN hub / inbox / §7.1 pairing-window model / relay-less LAN group,
  - **Gate 2** `tests/V3RelayInteropTests.cs`: the C# engine against the real Go `relay/cmd/polaclip-relay` (built by the script).
- Real CNG check on Windows (no SDK): compile the standalone console with the built-in compiler and run it against the vectors:

```bat
C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe /langversion:5 /warn:4 /out:v3check.exe /r:System.Numerics.dll src\V3Crypto.cs tests\V3VectorsTests.cs tests\V3VectorCheckMain.cs
v3check.exe ..\spec\v3\vectors.json
```

`PolaClip.exe --selftest-crypto` runs a built-in known-answer self-test (E7 / T1 / P6) and writes `%TEMP%\polaclip-selftest.txt`.
