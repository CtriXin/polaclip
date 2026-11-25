# PolaClip for Windows

Standalone client that installs **side by side** with Clipline / Pegline.

| | PolaClip | Clipline (baseline) |
|---|---|---|
| Binary | `PolaClip.exe` | `Clipline.exe` |
| Install dir | `%LOCALAPPDATA%\PolaClip` | — |
| Config dir | `%APPDATA%\PolaClip` | `%APPDATA%\Pegline` |
| Mutex | `Global\PolaClipSingleInstance` | `Local\Pegline.SingleInstance` |
| Run key value | `PolaClip` | `Pegline` |
| Pairing scheme | `polaclip://` (also accepts `clipsync://`) | `clipsync://` |
| Hotkey | `Ctrl+Alt+P` | `Ctrl+Alt+T/S/N` |

## Build / install (on Windows, no admin, no SDK)

```powershell
.\build.ps1                 # -> build\PolaClip.exe   (csc.exe from .NET Framework 4.x)
.\install.ps1               # build if needed, install to %LOCALAPPDATA%\PolaClip, Start Menu shortcut, launch
.\install.ps1 -AutoStart    # ... and start with Windows
.\install.ps1 -AutoStart -RetireClipline   # ... and safely retire an old Clipline / Pegline (see below)
.\uninstall.ps1 [-Purge]    # remove (keep / delete %APPDATA%\PolaClip)
```

Double-click bundle: `Install-PolaClip.cmd` (= `install.ps1 -AutoStart -RetireClipline`) / `Uninstall-PolaClip.cmd`, with
`使用说明.txt`. `-RetireClipline` stops `Clipline` / `Pegline`, removes their `HKCU\…\Run` values and **moves** (never deletes)
`%LOCALAPPDATA%\Clipline|Pegline` to `%TEMP%\trash-clipline-retired-<timestamp>\`; `%APPDATA%` settings are never touched.

## Use

* Put the pointer on the thin strip on the screen edge (default: left edge, 25%–75% of the height) and
  **pull down** — a short, deliberate zipper: dwell 120 ms → move > 12 px → ≥ 56 px held ≥ 180 ms opens it.
  Reverse > 20 px, drifting sideways, a fling, or pressing a mouse button cancels silently.
* Dragging a file / image / text in from another app onto the strip opens the drawer by itself ("peek"); release to send it.
* `Ctrl+Alt+P` or the tray icon toggles the drawer, `Esc` closes it, the pin keeps it open.
* Click a print = copy (`✓ COPIED`, closes after 800 ms) · drag it out to any app · drop it on a **device port** to send only there ·
  right-click a port = sticky "send only to this device" · right-click a print = send menu.
* Secrets (passwords / API keys) are masked as `CONFIDENTIAL`; click to reveal for 3 s.
* Remote clips only go into the drawer by default (non-clobbering). Turn on auto-overwrite in Settings → Preferences.
* A verification code pushed from a phone (`kind: "otp"` / `ephemeral: true`) is copied with the Windows clipboard-history
  exclusion flags, and burned from the clipboard after 60 s if unchanged. It is never put in the drawer history.

### Discreet privacy (DESIGN_SPEC §5) — Settings → 隐私

The drawer **never opens by itself** — not on a local capture / copied picture, not when something arrives from another device.
Pick how much feedback you want (`privacy.feedbackMode` in `settings.ini`):

| Tier | Local screenshot / copied picture | Remote item arrives | Remote OTP |
|---|---|---|---|
| 仅边条呼吸灯 `breath` | 0.8 s edge glow pulse | 3 pt dot + tray dot breathe | dot + tray dot only |
| 脱敏微胶囊 `capsule` (default) | pulse + 180 px capsule「已收入拍立贴」(1.2 s) | dots + capsule「来自 <设备名> · 收到新照片 / 收到 1 项新内容」(1.8 s) | toast「验证码已就绪 · 60秒后自动清除」/「来自 <设备名> · 按 Ctrl+V 直接粘贴」 |
| 完全静音 `silent` | nothing | nothing | copied + burned silently |

Capsules never show a thumbnail, an excerpt or a code. The digits appear in the OTP toast only with
「提示胶囊中显示明文验证码」 (`privacy.showPlaintextOtpInToast`, default off).

### Protocol v2 notes

* The sync token is stored with DPAPI (`dpapi:` + `ProtectedData`, CurrentUser); a legacy plaintext token is migrated once, at
  startup, on the UI thread. Settings are read / written under a lock and swapped in atomically.
* SSE uses `meta=1&since=<lastClipId>&device_id=…`; images are fetched on demand via `GET /api/history/{id}/raw`.
  Fetched / dragged images live in `%LOCALAPPDATA%\PolaClip\SyncTemp` (≤ 24 files / 96 MiB LRU, wiped on start-up and exit,
  pinned while an outbound drag / `FileDrop` may still read them).
* The embedded Host hub authenticates **before** reading a body, requires `0 ≤ Content-Length ≤ 16 MiB` (`400` / `413`; chunked → `411`),
  keeps `ephemeral` / `otp` clips out of history, and writes SSE from one bounded outbox + writer thread per subscriber with a
  `SendTimeout`, so a stalled phone can't block the others.

### Protocol v2.1 (kick / leave / revoked, one-click pairing)

* `event: revoked` (kicked by the host, or token reset): sync stops immediately and **does not reconnect**; hub + token are kept so
  the user can re-pair deliberately; status reads 「已被主机断开连接」 (+ a discreet capsule unless privacy mode is BreathOnly / Silent).
* `CrossSync.KickDevice(id, done)` → `POST /api/devices/kick {"device_id":…}` (Bearer); `LeaveSyncGroup()` stops sync and clears
  hub URL, DPAPI token, last-working hub, sticky target and the device list. The embedded Windows host implements kick too and
  advertises it in `/api/health` (`features` incl. `target_device`, `kick`); client side reads `features` from the hub it connects to.
* Settings → 跨设备同步: 「从剪贴板导入配对码」 (accepts `polaclip://pair?hub=…&token=…`, `polaclip://<b64>`, `clipsync://<b64>`,
  `…/#pair=<token>`, JSON), online devices with 「断开」, and 「退出同步并清除配对」 (confirmed). Pure logic: `src/SyncProtocol.cs`.

## Verify on macOS / Linux

`tools/check-compile.sh` compiles all sources with Roslyn as **C# 5** against the .NET Framework 4.8 reference
assemblies (the same dialect as Windows' own csc.exe). It checks compilation only; run `build.ps1` on Windows for the binary.
