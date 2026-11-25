<p align="center"><img src="assets/brand/PolaClip-1024.png" width="128" alt="PolaClip emblem"></p>

# PolaClip 拍立贴

> **屏幕边缘的拍立得剪贴板暗袋**  
> *The Polaroid Edge-Pocket Clipboard for All Your Devices*

[中文](#中文) · [English](#english) · [Landing page](docs/index.html) · [Protocol v3](PROTOCOL_V3.md) · [Relay](relay/README.md) · [Design spec](DESIGN_SPEC.md)

---

## 中文

PolaClip 把剪贴板历史收进屏幕顶部正中的一只「暗袋」。每条内容都是一张拍立得相纸：独立、可定向投递，四个平台之间端到端加密同步。

设计语言：Dieter Rams × Polaroid——`#F7F4EE` 档案暖纸（另有 Obsidian 暗房模式）、唯一的 `#FF5A36` 朱红点缀、拉丝金属板夹与双层相纸轮廓。

### 功能

| 能力 | 说明 |
|---|---|
| **顶部正中悬浮胶片暗袋** | 默认在光标所在屏幕的顶部正中真空带展开，双显示器交界与 Chrome 垂直标签栏零冲突；光标停稳 `0.16s`（默认，可调 `0.05–0.60s`）展开，离开 28pt 以上 `0.22s` 收回，点击外部 0ms 收起；可改为左 / 右侧拉链或悬停边缘 |
| **硬件自适应刘海 / 灵动岛光效** | M1 刘海 U 形轮廓光、Dynamic Island 外环、外接屏顶部光条；截图或复制图片时不弹抽屉，只亮快门红点并把空白相纸吸入刘海 |
| **防截屏 / 投屏** | macOS：暗袋与提示胶囊 `sharingType = .none`，菜单栏一键切换「远程桌面可见」；Windows：`SetWindowDisplayAffinity`（`WDA_EXCLUDEFROMCAPTURE`，默认关闭以便远程桌面，托盘菜单一键开启）；Android：敏感页面 `FLAG_SECURE` |
| **有手感的相纸卡片** | 悬停转正上浮、右上朱红折角翻起；点击盖 `✓ COPIED`；密钥卡 `CONFIDENTIAL` 未显影，按住 ⌥ 翻面、3 秒自动翻回；富文本可去 Markdown 语法复制纯文本；纯鼠标可用 `‹` `›` 与滚轮横向浏览 |
| **Paste 式加密 Pinboard** | `最近 / 常用 / 密钥 / 自定义 Tag` 分组，AES-GCM 加密落盘（密钥存放见下方「本机存储」） |
| **跨设备同步** | 在线设备口：把卡片拖到 Mac / Win / Fold / iPhone 即定向发送；远端内容默认只进抽屉，不覆盖本机剪贴板 |
| **Android 验证码 60s 焚毁** | OTP 直达电脑剪贴板，`ephemeral` + 60 秒 TTL，不写入历史，提示胶囊默认不显示明文 |

### 同步：Protocol v3 端到端加密

- **单群主同步组**：HKDF-SHA256 派生密钥，每条内容是 AES-256-GCM 信封，11 行 AAD 绑定房间 / epoch / 发送者 / 实例 / 序号 / 时间 / 类型 / 阅后即焚 / TTL / 目标设备，内层二进制分帧。
- **请求认证**：每个请求 HMAC-SHA256 签名（`X-Pola-*` 头，时钟校正、nonce 防重放），不再有 bearer token 或 `?token=`。
- **配对**：群主点「添加设备」打开限时窗口，新设备显示 6 位 SAS，在群主端输入确认（尝试次数受限）。macOS / Android / iOS 支持二维码；Windows 生成可复制的 `polaclip://v3/pair` 邀请链接。旧版 `polaclip://pair`、`polaclip://e2ee` 配对码会被拒绝，并提示「PolaClip 已升级为端到端加密，请重新配对」。
- **踢出设备**：永久吊销凭据 + 原子轮换 epoch + 每台设备独立的加密 rekey 邮箱，离线设备上线后先从邮箱追上。
- **局域网直连**：加密的 `lan_hint` 让同一网络内的设备直连（单条最大 12 MiB）；中继不可达时只走局域网，并提示「跨网络暂不可用」。

### 本机存储

| 平台 | 同步组密钥与 Pinboard 密钥 |
|---|---|
| macOS | Developer ID 签名版存入 Keychain；`swift test` / 开发 / ad-hoc 构建回退为权限 `0600` 的本地文件 |
| Windows | DPAPI（当前用户） |
| Android | 不可导出的 AndroidKeyStore AES/GCM 密钥，排除云备份 |
| iOS | 主 App 的 Keychain，不放进 App Group，键盘扩展读不到 |

### 公共中继

跨网络同步默认使用内置公共中继 **`https://polaclip.evilsngx.ccwu.cc`**。它运行的就是本仓库的 [`polaclip-relay`](relay/)（`public` 配置）。可以在任意设备的设置里换成你自己的中继，配对二维码 / 邀请链接里的中继地址优先于设置，设置优先于内置常量。

1. **只转发密文**：中继只看到端到端加密信封，看不到剪贴板明文、设备名或局域网 IP。它能看到的元数据只有：谁在线、何时发送、大小、`meta_kind`（文字 / 图片）、是否阅后即焚、是否定向。
2. **剪贴内容不落盘**：内容只在内存中保留，`public` 配置最多 10 分钟，重启即清空；只有设备登记、吊销列表和加密邮箱以 `0600` 权限写盘，这些都无法解密任何内容。
3. **无需账号**：没有注册、邮箱或手机号。同步组只来自配对；24 小时内没有第二台设备加入的房间会被回收。
4. **`public` 配置限额**：

   | 限制 | 值 |
   |---|---|
   | 文字 / 验证码单条 | 256 KiB |
   | 图片单张 | 5 MiB |
   | 每组设备数 | 6 |
   | 每组每分钟 | 60 条 |
   | 每组每天（密文） | 200 MiB |
   | 历史保留 | 10 分钟 |
   | 每 IP 每小时新建组 | 5 |

   同一局域网直连不受这些限额影响（单条最大 12 MiB）。
5. **一条命令自建**（放在 TLS 反向代理之后，然后把各设备的中继地址改为你的域名，例如 `https://relay.example.com`）：

   ```bash
   polaclip-relay -profile private -admin-token-file ./admin.token -state-file ./state.json
   ```

   生成 admin token、`public` 配置和全部参数见 [`relay/README.md`](relay/README.md)。
6. **尽力而为**：公共中继会限流，管理员可以关闭房间，届时客户端回落到局域网同步。重要场景请自建中继。

### 下载 Beta

| 平台 | 获取方式 |
|---|---|
| macOS 14+ | `PolaClip-1.0.0.dmg`，拖入 Applications（GitHub Releases） |
| Windows 10 / 11 | 无需管理员：在 [`windows/`](windows/) 运行 `build.ps1` 生成 `PolaClip.exe`，再运行 `install.ps1` 安装 |
| Android 8+ | `PolaClip.apk`（GitHub Releases）；授予通知访问后启用 OTP 直达电脑 |
| iOS 17+ | TestFlight（含键盘与分享扩展）；工程见 [`ios/`](ios/) |

### 从源码构建

```bash
swift test && scripts/build-app.sh      # macOS：自动查找本机 Developer ID 证书，找不到则 ad-hoc 签名
scripts/make-dmg.sh                     # 可选：SIGN_IDENTITY / NOTARY_PROFILE 环境变量
android/build.sh                        # Android：见下方签名说明
```

**Android 签名**：设置 `POLACLIP_KEYSTORE`、`POLACLIP_KEYSTORE_PASS`、`POLACLIP_KEY_ALIAS`（可选 `POLACLIP_KEY_PASS`，默认同 keystore 密码）即用你的 release keystore 签名，密码通过 `env:` 传给 `apksigner`，不出现在命令行；未设置时自动生成 / 复用本地 `android/build/debug.keystore`（不提交）。

**iOS**：

```bash
cd ios
xcodegen generate          # 由 project.yml 生成 PolaClip.xcodeproj
xcodebuild -project PolaClip.xcodeproj -scheme PolaClip -sdk iphonesimulator \
  -configuration Debug CODE_SIGNING_ALLOWED=NO build
DEVELOPMENT_TEAM=<YOUR_TEAM_ID> ./scripts/build-testflight.sh   # Release archive + 导出 ipa
```

三个 target：`PolaClip`（App）、`PolaClipKeyboard`（键盘）、`PolaClipShare`（分享扩展）。Team ID 从环境变量 `DEVELOPMENT_TEAM` 或未提交的 `ios/Local.xcconfig` 读取，仓库内不写死。需在 Developer Portal 注册 Bundle ID `io.github.ctrixin.polaclip`、`.keyboard`、`.share` 与 App Group `group.io.github.ctrixin.polaclip`（fork 时换成你自己的前缀）。

---

## English

PolaClip tucks your clipboard history into a tray at the top-center of the screen. Every item is a Polaroid print: independent, targetable, and synced end-to-end encrypted across four platforms.

Design language: Dieter Rams × Polaroid — `#F7F4EE` archival warm paper (plus an Obsidian darkroom mode), a single `#FF5A36` vermilion accent, and a brushed-metal clipboard clip over layered instant-photo sheets.

### Features

| Capability | Details |
|---|---|
| **Top-center floating film tray** | Opens in the empty top-center band of the screen under the cursor — no clash with dual-monitor seams or Chrome vertical tabs. Opens after a `0.16 s` rest (default, adjustable `0.05–0.60 s`), retracts `0.22 s` after you move 28 pt+ away, dismisses at 0 ms on an outside click; left/right zipper or hover edge are optional |
| **Hardware-adaptive notch / Island glow** | M1 notch U-contour glow, Dynamic Island outer ring, external-monitor top light bar. Capturing never pops the tray: a shutter dot flashes and a blank print is drawn into the notch |
| **Screen-capture protection** | macOS: tray and capsule use `sharingType = .none`, with a menu-bar toggle to make them visible to remote desktop; Windows: `SetWindowDisplayAffinity` (`WDA_EXCLUDEFROMCAPTURE`, off by default so remote desktop keeps working, one click in the tray menu); Android: `FLAG_SECURE` on sensitive screens |
| **Tactile Polaroid cards** | Hover straightens and lifts the card while a vermilion corner peels; click stamps `✓ COPIED`; secret cards stay `CONFIDENTIAL` until you hold ⌥ (auto-hides after 3 s); rich text copies as plain text with Markdown stripped; mouse-only `‹` `›` and wheel scrolling |
| **Paste-style encrypted pinboard** | `Recent / Favorites / Secrets / custom tags`, AES-GCM encrypted at rest (see *Local storage* for where the key lives) |
| **Cross-device sync** | Online device ports — drag a card onto Mac / Win / Fold / iPhone to send it to that device only; remote content goes to the drawer and never overwrites the local clipboard |
| **Android OTP, 60 s auto-burn** | Codes land on the computer's clipboard (`ephemeral`, 60 s TTL), never in history; the capsule hides the digits by default |

### Sync: Protocol v3, end-to-end encrypted

- **Single-owner groups**: keys derived with HKDF-SHA256; every clip is an AES-256-GCM envelope whose 11-line AAD binds room / epoch / sender / instance / seq / timestamp / kind / ephemeral / TTL / target, with binary inner framing.
- **Request auth**: every request is HMAC-SHA256 signed (`X-Pola-*` headers, clock-corrected, nonce replay cache) — no bearer tokens, no `?token=`.
- **Pairing**: the owner opens a short 「添加设备」 (Add device) window, the new device shows a 6-digit SAS, and the owner types it in (limited attempts). macOS / Android / iOS support QR codes; Windows offers a copyable `polaclip://v3/pair` invite link. Older `polaclip://pair` / `polaclip://e2ee` codes are refused with a prompt to re-pair.
- **Kick**: permanent credential revocation + atomic epoch rotation + a per-device encrypted rekey mailbox; offline devices catch up from the mailbox first.
- **LAN fast path**: an encrypted `lan_hint` lets devices on the same network talk directly (up to 12 MiB per item); if the relay is unreachable, sync stays LAN-only and says 「跨网络暂不可用」.

### Local storage

| Platform | Group secrets and pinboard key |
|---|---|
| macOS | Keychain on Developer ID signed builds; `swift test` / dev / ad-hoc builds fall back to a `0600` file |
| Windows | DPAPI (current user) |
| Android | Non-exportable AndroidKeyStore AES/GCM key, excluded from cloud backup |
| iOS | Main-app Keychain, outside the App Group, so the keyboard extension cannot read it |

### Public relay

Cross-network sync uses the built-in public relay **`https://polaclip.evilsngx.ccwu.cc`** by default. It runs this repository's [`polaclip-relay`](relay/) with the `public` profile. You can switch any device to your own relay in Settings; a relay in a pairing QR / invite link wins over Settings, and Settings win over the built-in constant.

1. **Ciphertext only**: the relay only sees end-to-end encrypted envelopes — no clipboard plaintext, device names or LAN IPs. The metadata it does see: who is online, when and how much is sent, `meta_kind` (text / image), and whether a clip is ephemeral or targeted.
2. **No clip persistence**: clips stay in RAM only — at most 10 minutes on the `public` profile — and vanish on restart. Only the device registry, revocation list and encrypted mailboxes are written to disk (`0600`), none of which can decrypt anything.
3. **No accounts**: no sign-up, e-mail or phone number. Groups come from pairing; a room with no second device after 24 h is reclaimed.
4. **`public` profile limits**:

   | Limit | Value |
   |---|---|
   | Text / OTP per item | 256 KiB |
   | Image per item | 5 MiB |
   | Devices per group | 6 |
   | Clips per group per minute | 60 |
   | Ciphertext per group per day | 200 MiB |
   | History | 10 min |
   | New groups per IP per hour | 5 |

   Direct LAN sync is not subject to these limits (up to 12 MiB per item).
5. **Self-host in one command** (behind a TLS reverse proxy, then point every device at your domain, e.g. `https://relay.example.com`):

   ```bash
   polaclip-relay -profile private -admin-token-file ./admin.token -state-file ./state.json
   ```

   Admin-token generation, the `public` profile and every flag are in [`relay/README.md`](relay/README.md).
6. **Best effort**: the public relay is rate-limited and an admin can close rooms; clients then fall back to LAN sync. For critical workloads, self-host.

### Beta downloads

| Platform | How |
|---|---|
| macOS 14+ | `PolaClip-1.0.0.dmg`, drag to Applications (GitHub Releases) |
| Windows 10 / 11 | No admin rights: run `build.ps1` in [`windows/`](windows/) to produce `PolaClip.exe`, then `install.ps1` |
| Android 8+ | `PolaClip.apk` (GitHub Releases); grant notification access to enable OTP to computer |
| iOS 17+ | TestFlight (keyboard + share extensions); project in [`ios/`](ios/) |

### Building from source

```bash
swift test && scripts/build-app.sh      # macOS: finds a local Developer ID identity, else signs ad hoc
scripts/make-dmg.sh                     # optional SIGN_IDENTITY / NOTARY_PROFILE env vars
android/build.sh                        # Android: see signing below
```

**Android signing**: set `POLACLIP_KEYSTORE`, `POLACLIP_KEYSTORE_PASS` and `POLACLIP_KEY_ALIAS` (optional `POLACLIP_KEY_PASS`, defaults to the keystore password) to sign with your release keystore; passwords reach `apksigner` via `env:` and never appear on the command line. When unset, a local `android/build/debug.keystore` (not committed) is generated / reused.

**iOS**: see the commands above. Three targets — `PolaClip` (app), `PolaClipKeyboard`, `PolaClipShare`. The Team ID comes from the `DEVELOPMENT_TEAM` env var or an untracked `ios/Local.xcconfig`; none is committed. Register the three Bundle IDs and the App Group `group.io.github.ctrixin.polaclip` (use your own prefix in a fork) before archiving.

---

## License

MIT. PolaClip builds on **Tendedero** (© Alejandro Buján) via its derivative Clipline; PolaClip changes © CtriXin. See [LICENSE](LICENSE).
