<p align="center"><img src="assets/brand/PolaClip-1024.png" width="128" alt="PolaClip R2-01 emblem"></p>

# PolaClip 拍立贴

> **屏幕边缘的拍立得剪贴板暗袋**  
> *The Polaroid Edge-Pocket Clipboard for All Your Devices*

[中文](#中文) · [English](#english) · [Landing page](docs/index.html) · [Design spec](DESIGN_SPEC.md)

---

## 中文

PolaClip 把剪贴板历史收进屏幕顶部正中的一只「暗袋」。每条内容都是一张拍立得相纸：独立、可定向投递，并且与 Clipline 100% 并存（独立包名、端口、Keychain、数据目录）。

设计语言：Dieter Rams × Polaroid——`#F7F4EE` 档案暖纸（另有 Obsidian 暗房模式）、`#FF5A36` 朱红点缀、`R2-01` 红黄蓝三色微条。

### 功能

| 能力 | 说明 |
|---|---|
| **顶部正中悬浮胶片暗袋** | 默认在光标所在屏幕的顶部正中真空带展开，双显示器交界与 Chrome 垂直标签栏零冲突；光标停稳 0.22s 展开，点击外部 0ms 收起；可改为左 / 右侧拉链或悬停边缘 |
| **硬件自适应刘海 / 灵动岛光效** | M1 刘海 U 形轮廓光、Dynamic Island 外环、外接屏顶部光条；截图或复制图片时不弹抽屉，只亮快门红点并把空白相纸吸入刘海；提示胶囊 `sharingType = .none`，投屏不可见 |
| **有手感的相纸卡片** | 悬停转正上浮、右上朱红折角翻起；点击盖 `✓ COPIED`；密钥卡 `CONFIDENTIAL` 未显影，按住 ⌥ 翻面、3 秒自动翻回；富文本可去 Markdown 语法复制纯文本；纯鼠标可用 `‹` `›` 与滚轮横向浏览 |
| **Paste 式加密 Pinboard** | `最近 / 常用 / 密钥 / 自定义 Tag` 分组，AES-GCM 加密落盘 |
| **跨设备同步** | 在线设备口：把卡片拖到 Mac / Win / Fold / iPhone 即定向发送；远端内容默认只进抽屉，不覆盖本机剪贴板 |
| **Android 验证码 60s 焚毁** | OTP 直达电脑剪贴板，`ephemeral` + `ttl_seconds: 60`，不写入历史，提示胶囊默认不显示明文 |

### 下载 Beta

| 平台 | 获取方式 |
|---|---|
| macOS 14+ | `PolaClip-1.0.0.dmg`，拖入 Applications（GitHub Releases） |
| Windows | 无需管理员：在 [`windows/`](windows/) 运行 `build.ps1` 生成 `PolaClip.exe`，再运行 `install.ps1` 安装 |
| Android 8+ | `PolaClip.apk`（GitHub Releases）；授予通知访问后启用 OTP 直达电脑 |
| iOS 17+ | TestFlight（含键盘与分享扩展）；工程见 [`ios/`](ios/) |

首次连接：在任一设备的设置中显示配对二维码，其他设备扫码。配对码支持 `polaclip://pair?hub=…&token=…`、`polaclip://` / `clipsync://` + base64 JSON，以及 `http(s)://host:port/#pair=<token>`。

### iOS TestFlight 工程

```bash
cd ios
xcodegen generate          # 由 project.yml 生成 PolaClip.xcodeproj
xcodebuild -project PolaClip.xcodeproj -scheme PolaClip -sdk iphonesimulator \
  -configuration Debug CODE_SIGNING_ALLOWED=NO build
./scripts/build-testflight.sh   # Release archive + 导出 ipa
```

三个 target：`PolaClip`（App）、`PolaClipKeyboard`（键盘）、`PolaClipShare`（分享扩展）。需要 Apple Team `2HJP9YYL3H`，并在 Developer Portal 注册 Bundle ID `io.github.ctrixin.polaclip`、`.keyboard`、`.share`，以及 App Group `group.io.github.ctrixin.polaclip`。同步客户端遵循 Protocol v2 / v2.1：SSE `meta=1` + `since` 断点续传、图片经 `GET /api/history/{id}/raw` 懒加载、`target_device_id` 定向发送、OTP 不入历史。

---

## English

PolaClip tucks your clipboard history into a tray at the top-center of the screen. Every item is a Polaroid print: independent, targetable, and living fully beside Clipline (own bundle id, port, Keychain and data folder).

Design language: Dieter Rams × Polaroid — `#F7F4EE` archival warm paper (plus an Obsidian darkroom mode), `#FF5A36` vermilion accent, and the `R2-01` red-yellow-blue micro stripe.

### Features

| Capability | Details |
|---|---|
| **Top-center floating film tray** | Opens in the empty top-center band of the screen under the cursor — no clash with dual-monitor seams or Chrome vertical tabs. Opens after a 0.22 s rest, dismisses at 0 ms on an outside click; left/right zipper or hover edge are optional |
| **Hardware-adaptive notch / Island glow** | M1 notch U-contour glow, Dynamic Island outer ring, external-monitor top light bar. Capturing never pops the tray: a shutter dot flashes and a blank print is drawn into the notch; the privacy capsule uses `sharingType = .none` so screen shares never see it |
| **Tactile Polaroid cards** | Hover straightens and lifts the card while a vermilion corner peels; click stamps `✓ COPIED`; secret cards stay `CONFIDENTIAL` until you hold ⌥ (auto-hides after 3 s); rich text copies as plain text with Markdown stripped; mouse-only `‹` `›` and wheel scrolling |
| **Paste-style encrypted pinboard** | `Recent / Favorites / Secrets / custom tags`, AES-GCM encrypted at rest |
| **Cross-device sync** | Online device ports — drag a card onto Mac / Win / Fold / iPhone to send it to that device only; remote content goes to the drawer and never overwrites the local clipboard |
| **Android OTP, 60 s auto-burn** | Codes land on the computer's clipboard (`ephemeral`, `ttl_seconds: 60`), never in history; the capsule hides the digits by default |

### Beta downloads

| Platform | How |
|---|---|
| macOS 14+ | `PolaClip-1.0.0.dmg`, drag to Applications (GitHub Releases) |
| Windows | No admin rights: run `build.ps1` in [`windows/`](windows/) to produce `PolaClip.exe`, then `install.ps1` |
| Android 8+ | `PolaClip.apk` (GitHub Releases); grant notification access to enable OTP to computer |
| iOS 17+ | TestFlight (keyboard + share extensions); project in [`ios/`](ios/) |

First connection: show the pairing QR in any device's settings and scan it from the others. Accepted codes: `polaclip://pair?hub=…&token=…`, `polaclip://` / `clipsync://` + base64 JSON, and `http(s)://host:port/#pair=<token>`.

### iOS TestFlight project

See the commands above. Three targets — `PolaClip` (app), `PolaClipKeyboard`, `PolaClipShare` — under Apple Team `2HJP9YYL3H`; register the three Bundle IDs and the App Group `group.io.github.ctrixin.polaclip` in the Developer Portal before archiving. The sync client speaks Protocol v2 / v2.1: SSE `meta=1` + `since` resume, lazy images via `GET /api/history/{id}/raw`, `target_device_id` targeted sends, and OTPs that never reach history.

---

## License

MIT. PolaClip builds on **Tendedero** (© Alejandro Buján) and on Clipline; changes © CtriXin. See [LICENSE](LICENSE).
