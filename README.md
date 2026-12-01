<p align="center">
  <img src="assets/brand/PolaClip-1024.png" width="112" alt="PolaClip emblem">
</p>

<h1 align="center">PolaClip 拍立贴</h1>

<p align="center">
  <strong>平时隐身，抬手即得的拍立得剪贴板</strong><br>
  <em>Invisible until needed — your end-to-end encrypted Polaroid clipboard for Mac, Windows, Android &amp; iPhone</em>
</p>

<p align="center">
  <a href="https://polaclip.evilsngx.ccwu.cc"><img src="https://img.shields.io/badge/Website-polaclip.evilsngx.ccwu.cc-FF5A36?style=flat-square" alt="Website"></a>
  <a href="https://github.com/CtriXin/polaclip/releases/latest"><img src="https://img.shields.io/github/v/release/CtriXin/polaclip?style=flat-square&color=128954&label=Download" alt="Latest Release"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-0F141A?style=flat-square" alt="MIT License"></a>
  <img src="https://img.shields.io/badge/Platforms-macOS%20%7C%20Windows%20%7C%20Android%20%7C%20iOS-3B82F6?style=flat-square" alt="Platforms">
</p>

<p align="center">
  <a href="#中文">中文介绍</a> ·
  <a href="#下载安装">下载安装</a> ·
  <a href="#真机界面">真机界面</a> ·
  <a href="#english">English</a> ·
  <a href="https://polaclip.evilsngx.ccwu.cc">交互官网</a> ·
  <a href="PROTOCOL_V3.md">Protocol v3</a> ·
  <a href="relay/README.md">自建中继</a>
</p>

<p align="center">
  <a href="https://polaclip.evilsngx.ccwu.cc">
    <img src="docs/assets/media/hero-demo-github.gif" width="880" alt="PolaClip 宽屏真实桌面演示：4pt 顶边微光 → 悬停唤出暗盒 → ⌘ 多选 2 张截图批量拖入聊天窗 → 手机验证码局域网直达">
  </a>
  <br>
  <sub>真实桌面演示：平时完全隐身、顶边 4pt 微光静默收纳 → 悬停或快捷键唤出暗盒 → <code>⌘</code> 多选批量拖出发图 → 手机验证码局域网直达（<a href="https://polaclip.evilsngx.ccwu.cc">打开官网观看 1080p 流畅视频</a>）</sub>
</p>

---

## 中文

**PolaClip 拍立贴** 是一款免费开源、免注册账号的跨设备剪贴板。它把你的截图、文字、链接和密码收进屏幕顶边的一只磨砂拍立得暗盒——**平时完全隐身、不弹窗不抢焦点，需要时抬手即得**，在 Mac、Windows、Android 和 iPhone 之间自动局域网直连或端到端加密同步。

### 下载安装

> 推荐通过 **GitHub Releases** 全球 CDN 下载；如遇网络波动，也可使用官网国内备用直链。

| 平台 | 最新版本 | 更新日期 | 包体 | GitHub Releases（推荐） | 备用下载 |
|---|---|---|---|---|---|
| **macOS 14+** (Apple 芯片 / Intel) | `v1.0.0.40 · 84b6fa9` | `2026-12-01` | 9.0 MB | **[下载 PolaClip-1.0.0.dmg](https://github.com/CtriXin/polaclip/releases/latest/download/PolaClip-1.0.0.dmg)** | [官网备用](https://polaclip.evilsngx.ccwu.cc/downloads/PolaClip-1.0.0.dmg) |
| **Windows 10 / 11** (免管理员) | `v1.0.0 · Build 9` | `2026-11-29` | 698 KB | **[下载 PolaClip-Windows.zip](https://github.com/CtriXin/polaclip/releases/latest/download/PolaClip-Windows.zip)** | [官网备用](https://polaclip.evilsngx.ccwu.cc/downloads/PolaClip-Windows.zip) |
| **Android 8+** (适配折叠屏) | `v1.0.0 · Build 18` | `2026-11-30` | 19 MB | **[下载 PolaClip.apk](https://github.com/CtriXin/polaclip/releases/latest/download/PolaClip.apk)** | [官网备用](https://polaclip.evilsngx.ccwu.cc/downloads/PolaClip.apk) |
| **iOS 17+** (主应用 + 离线键盘) | `v1.0.0 · Build 12` | `2026-11-30` | TestFlight | **[打开 TestFlight](https://testflight.apple.com/)** | [源码工程](ios/) |

<details>
<summary>安装小贴士 &amp; SHA-256 校验</summary>

- **macOS**：已通过 Apple Developer ID 签名与公证，拖进「应用程序」即可使用，后续支持 App 内一键自动检查更新。
- **Windows**：解压后双击 `Install-PolaClip.cmd` 即可完成安装，无需管理员权限。
- **Android**：授予通知读取权限后，可自动提取短信验证码并在 60 秒后焚毁，不写入历史记录。
- **校验和**：每次发版均附带 [`SHA256SUMS.txt`](https://github.com/CtriXin/polaclip/releases/latest/download/SHA256SUMS.txt)。

</details>

### 核心亮点

- **平时彻底隐身，抬手即得**：截完图只在屏幕顶边轻闪一道克制的 **4pt 微翼微光**，绝不弹窗抢焦点；支持顶边滑出、双击 `fn` / 修饰键原地唤出、鼠标侧键、智能防冲突屏幕四角、以及自动避让 Dock 的底边触发。
- **全新右侧相机握柄暗盒 & 120Hz 弹簧动画**：右侧固定常驻分组（最近 / 常用 / 密钥 / 自定义分组）与大号朱红快门，搭配放大出血镜头玻璃蚀刻，浅色 / 深色 / 跟随系统三外观自由切换。
- **多选批量拖出 & 桌面临时便利贴**：像 Finder 一样 `⌘` 点击多选 / `⇧` 连续选择，一次拖出多张截图直发飞书、微信或文档；拖到桌面还能变成**悬浮临时便利贴**，支持**大爆炸按字/词涂抹选词、系统朗读、复制即焚**。
- **多设备无缝衔接 & 临时互联房间**：Mac / Windows / Android / iPhone 免注册账号配对，**同 Wi-Fi 自动 `⚡` 局域网直连（不限速不限流）**；跨网走端到端加密中继；支持 **8 位短配对码**、**任意成员邀请新设备**，以及**30 分钟 / 2 小时纯内存临时互联房间**（不用退出自己的永久同步组就能和同事/朋友快传）。
- **极致私密与避光保护**：全链路端到端加密（Protocol v3）；密码和 API 密钥自动装进 **35mm 密钥底片**避光保护，支持按行隐身查看复制、拖入排除 1Password / 钥匙串等敏感 App，开会共享屏幕默认**一键防投屏隐身**。
- **离线 OCR 识字 & Markdown 洗净**：截图纯本机离线识别文字 / 框选局部识字（带高对比三点波浪动效）；复制带星号/井号/表格的 Markdown 文本默认自动洗成干净纯文字；内置缓存健康自动清理与同步到达彻底静音。

### 真机界面

<table>
  <tr>
    <td width="50%">
      <img src="docs/assets/media/feature-tray-light.jpg" alt="PolaClip 浅色拍立得暗盒"><br>
      <sub><b>浅色磨砂拍立得暗盒</b>：右侧相机握柄、朱红快门、离线 OCR 识字与 35mm 密钥底片</sub>
    </td>
    <td width="50%">
      <img src="docs/assets/media/feature-tray-dark.jpg" alt="PolaClip 深色拍立得暗盒"><br>
      <sub><b>深色暗房外观</b>：支持浅色 / 深色 / 跟随系统三色实时切换</sub>
    </td>
  </tr>
  <tr>
    <td width="50%">
      <img src="docs/assets/media/feature-sticky-note.jpg" alt="桌面临时便利贴与大爆炸分词"><br>
      <sub><b>桌面临时便利贴</b>：支持按字/词大爆炸涂抹选词、系统朗读、复制即焚</sub>
    </td>
    <td width="50%">
      <img src="docs/assets/media/feature-temp-room.jpg" alt="临时互联房间"><br>
      <sub><b>临时互联房间</b>：纯内存 E2EE、30 分钟 / 2 小时即建即用，不影响永久同步组</sub>
    </td>
  </tr>
  <tr>
    <td width="50%">
      <img src="docs/assets/media/feature-sync-settings.jpg" alt="跨设备同步与局域网直连"><br>
      <sub><b>多设备无缝衔接</b>：同 Wi-Fi 自动 ⚡ 局域网直连，支持 8 位短配对码与任意成员邀请</sub>
    </td>
    <td width="50%">
      <img src="docs/assets/media/feature-privacy-settings.jpg" alt="隐私与安全设置"><br>
      <sub><b>隐私与安全中心</b>：防投屏隐身、密文显影保持时间、拖入排除敏感 App</sub>
    </td>
  </tr>
</table>

### 隐私安全与自建中继

- **离开本机前就已经加密**：所有文字、截图和设备名都在你的设备上用 AES-256-GCM 加密后才发出，公共中继服务器没有密钥，永远看不到内容。
- **只过手、不存盘**：默认内置免费公共中继（`https://polaclip.evilsngx.ccwu.cc`），跨网密文只在内存暂存最多 10 分钟、不写硬盘；**同一 Wi-Fi 下自动走局域网直连，不限速、不限流**（单条最高 12 MB）。
- **无账号零门槛**：不需要邮箱或手机号；新设备入组须当面核对 6 位数字，移除旧设备立即吊销权限并轮换密钥。

<details>
<summary>开发者选项：自建私有中继 / 从源码构建 / 发布 GitHub Release</summary>

#### 1. 一条命令启动私有中继（客户端内也支持一键复制英文 AI 自动部署 Prompt）

```bash
polaclip-relay -profile private -admin-token-file ./admin.token -state-file ./state.json
```

详见 [`relay/README.md`](relay/README.md) 与 [`PROTOCOL_V3.md`](PROTOCOL_V3.md)。

#### 2. 从源码构建四端

```bash
swift test && scripts/build-app.sh      # macOS（自动查找本机 Developer ID，否则 ad-hoc 签名）
scripts/make-dmg.sh                     # 生成 DMG（支持 SIGN_IDENTITY / NOTARY_PROFILE）
android/build.sh                        # Android APK
```

- **Windows**：在 [`windows/`](windows/) 运行 `build.ps1` 生成 `PolaClip.exe`，再运行 `install.ps1` 安装。
- **iOS**：在 [`ios/`](ios/) 运行 `xcodegen generate`，详见 [`ios/scripts/build-testflight.sh`](ios/scripts/build-testflight.sh)。

#### 3. 发布安装包到 GitHub Releases（推荐，零服务器下载带宽压力）

```bash
scripts/publish-github-release.sh v1.0.0 /path/to/release-artifacts
```

</details>

---

## English

**PolaClip** is a free, open-source, account-free Polaroid clipboard for **macOS, Windows, Android, and iPhone**. It stays completely hidden until you need it — no popups, no focus stealing — with a subtle **4pt top-edge glow**, **automatic LAN direct (`⚡`)** on the same Wi-Fi, **end-to-end encryption (Protocol v3)** across networks, **multi-select batch drag**, **floating Sticky Notes with word-level selection & burn-after-copy**, **ephemeral Temp Rooms**, and **100% offline OCR**.

### Downloads (GitHub Releases CDN)

| Platform | Latest Build | Updated | Size | Download (GitHub Releases) | Mirror |
|---|---|---|---|---|---|
| **macOS 14+** (Universal) | `v1.0.0.40 · 84b6fa9` | `2026-12-01` | 9.0 MB | **[PolaClip-1.0.0.dmg](https://github.com/CtriXin/polaclip/releases/latest/download/PolaClip-1.0.0.dmg)** | [Direct](https://polaclip.evilsngx.ccwu.cc/downloads/PolaClip-1.0.0.dmg) |
| **Windows 10 / 11** | `v1.0.0 · Build 9` | `2026-11-29` | 698 KB | **[PolaClip-Windows.zip](https://github.com/CtriXin/polaclip/releases/latest/download/PolaClip-Windows.zip)** | [Direct](https://polaclip.evilsngx.ccwu.cc/downloads/PolaClip-Windows.zip) |
| **Android 8+** | `v1.0.0 · Build 18` | `2026-11-30` | 19 MB | **[PolaClip.apk](https://github.com/CtriXin/polaclip/releases/latest/download/PolaClip.apk)** | [Direct](https://polaclip.evilsngx.ccwu.cc/downloads/PolaClip.apk) |
| **iOS 17+** | `v1.0.0 · Build 12` | `2026-11-30` | TestFlight | **[Open TestFlight](https://testflight.apple.com/)** | [Source](ios/) |

### Highlights

- **Stealth-first & flexible wake**: 4pt top-edge glow on capture, hover top-center, double-tap `fn`/modifier keys, mouse side buttons, smart conflict-free 2×2 screen corners, and Dock-aware bottom edge.
- **Tactile Polaroid camera-grip tray**: Right-hand permanent shelves & vermilion shutter, enlarged bleed lens etching, 120Hz GPU spring animations, and Light / Dark / System appearances.
- **Batch drag & floating Sticky Notes**: `⌘`-click / `⇧`-click multi-select to drag stacked screenshots straight into chat apps, or drag onto your desktop as a floating **Sticky Note** with word/character segmentation, text-to-speech, and burn-after-copy.
- **Seamless sync & Temp Rooms**: Zero-account E2EE groups with automatic same-Wi-Fi `⚡` LAN direct, 8-char short codes, any-member invites, Android 60s auto-burn SMS OTP sync, and **30m / 2h memory-only Temp Rooms** for quick sharing with colleagues.
- **Darkroom privacy & offline OCR**: 35mm secret film cards with line-by-line concealed inspect, drag-in excluded apps, screen-share stealth by default, on-device OCR & Markdown cleanup, and automatic cache health cleanup.

---

## License

MIT. PolaClip builds on **Tendedero** (© Alejandro Buján) via its derivative Clipline; PolaClip changes © CtriXin. See [LICENSE](LICENSE) and [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md).
