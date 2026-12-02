<p align="center">
  <img src="assets/brand/PolaClip-1024.png" width="96" alt="PolaClip 图标">
</p>

<h1 align="center">PolaClip 拍立贴</h1>

<p align="center">
  <strong>平时隐身，抬手即得的四端拍立得剪贴板</strong><br>
  <sub>免费开源 · 免注册账号 · Mac / Windows / iPhone / Android</sub>
</p>

<p align="center">
  <a href="https://polaclip.evilsngx.ccwu.cc"><img src="https://img.shields.io/badge/Website-polaclip.evilsngx.ccwu.cc-E54826?style=flat-square" alt="Website"></a>
  <a href="https://github.com/CtriXin/polaclip/releases/latest"><img src="https://img.shields.io/github/v/release/CtriXin/polaclip?style=flat-square&color=10B981&label=Release" alt="Latest Release"></a>
  <a href="https://github.com/CtriXin/polaclip/releases"><img src="https://img.shields.io/github/downloads/CtriXin/polaclip/total?style=flat-square&color=3B82F6&label=Downloads" alt="GitHub Downloads"></a>
  <a href="https://github.com/CtriXin/polaclip/stargazers"><img src="https://img.shields.io/github/stars/CtriXin/polaclip?style=flat-square&color=F59E0B&label=Stars" alt="GitHub Stars"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-111318?style=flat-square" alt="MIT License"></a>
</p>

<p align="center">
  <strong>简体中文</strong> ·
  <a href="README.en.md">English</a> ·
  <a href="https://polaclip.evilsngx.ccwu.cc">交互官网（含 42s 演示片）</a> ·
  <a href="#下载安装">下载安装</a> ·
  <a href="#界面速览">界面速览</a> ·
  <a href="PROTOCOL_V3.md">Protocol v3</a> ·
  <a href="relay/README.md">自建中继</a>
</p>

<p align="center">
  <a href="https://polaclip.evilsngx.ccwu.cc">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="docs/assets/media/mk-hero-dark.webp">
      <source media="(prefers-color-scheme: light)" srcset="docs/assets/media/mk-hero-light.webp">
      <img src="docs/assets/media/mk-hero-light.webp" width="960" alt="PolaClip 拍立得剪贴板暗盒：灵动岛静默收片、左侧常驻分组栏、4 款画廊相纸与 35mm 密钥袋">
    </picture>
  </a>
</p>

---

受够了传统剪贴板列表冰冷拥挤、截完图还爱弹窗抢焦点，于是自己动手写了 **PolaClip 拍立贴**。

平时它彻底隐身，截完图只在刘海/顶边静默收片；鼠标滑向顶边（或双击 `Fn`、按鼠标侧键），纤薄的磨砂拍立得暗盒顺滑落下——成叠拖出发图、拖到桌面原地识字炸词、随手打码圈重点、四端端到端加密同步，全都顺手搞定。

## 下载安装

> 主下载走 **GitHub Releases 全球 CDN**（附 [`SHA256SUMS.txt`](https://github.com/CtriXin/polaclip/releases/latest/download/SHA256SUMS.txt) 校验），每行均保留国内备用直链。

| 平台 | 版本 | 包体 | 主下载（GitHub Releases） | 备用直链 | 说明 |
|---|---|---|---|---|---|
| **macOS 14+** | `v1.0.0` | 10.5 MB | **[下载 PolaClip-1.0.0.dmg](https://github.com/CtriXin/polaclip/releases/latest/download/PolaClip-1.0.0.dmg)** | [备用直链](https://polaclip.evilsngx.ccwu.cc/downloads/PolaClip-1.0.0.dmg) | Apple 芯片与 Intel 通用，Apple 公证，内置一键更新 |
| **Windows 10 / 11** | `v1.0.0` | 698 KB | **[下载 PolaClip-Windows.zip](https://github.com/CtriXin/polaclip/releases/latest/download/PolaClip-Windows.zip)** | [备用直链](https://polaclip.evilsngx.ccwu.cc/downloads/PolaClip-Windows.zip) | 解压双击 `Install-PolaClip.cmd` 即装，免管理员权限 |
| **Android 8+** | `v1.0.0` | 19 MB | **[下载 PolaClip.apk](https://github.com/CtriXin/polaclip/releases/latest/download/PolaClip.apk)** | [备用直链](https://polaclip.evilsngx.ccwu.cc/downloads/PolaClip.apk) | 适配折叠屏双栏，本机离线 OCR，短信验证码 60 秒自焚 |
| **iOS 17+** | `v1.0.0` | TestFlight | **[打开 TestFlight](https://testflight.apple.com/)** | [iOS 工程](ios/) | 含拍立得主应用、系统分享菜单、本机识字与离线粘贴键盘 |

---

## 界面速览

<table>
  <tr>
    <td width="50%" valign="top">
      <img src="docs/assets/media/mk-gallery-papers.webp" alt="4 款画廊相纸与高对比条码文字卡"><br>
      <sub><b>4 款画廊相纸 + 去灰雾条码文字卡</b>：徕卡画廊白、暗房胶片黑、复古拍立得、柔彩相纸一键切换，搭配 6 款胶片色与快门声。</sub>
    </td>
    <td width="50%" valign="top">
      <img src="docs/assets/media/mk-wf-sticky.webp" alt="置顶图片便利贴原地识字炸词与逐行即焚"><br>
      <sub><b>置顶图片便利贴</b>：拖出暗盒即贴在桌面，图内直接切「原图 / 框选识字 / 炸词」，开启复制即焚后多行内容复制一行烧一行。</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <img src="docs/assets/media/mk-wf-annotator.webp" alt="6 工具留白暗房标注器"><br>
      <sub><b>留白暗房轻标注</b>：6 工具极简顶栏 + 落笔自动收起的悬浮子面板，支持指针 <code>V</code> 拖拽与角点无级缩放、仅文字无底、<code>Shift</code> 直线与棋盘马赛克。</sub>
    </td>
    <td width="50%" valign="top">
      <img src="docs/assets/media/mk-wf-skills-on.webp" alt="设置页能力开关实时预览与 Markdown 自动洗净"><br>
      <sub><b>能力开关实时预览 &amp; Markdown 洗净</b>：拨动开关当场对比开启/关闭效果；复制带 <code>##</code>、<code>**</code> 的文本自动洗成干净纯文字（可随时还原）。</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <img src="docs/assets/media/mk-dark-35mm.webp" alt="35mm 避光密钥底片与会议投屏隐身"><br>
      <sub><b>35mm 密钥底片 &amp; 投屏自动隐身</b>：口令与 API Key 自动装进避光暗袋（下拉临时显影 3 秒），录屏或会议共享屏幕时暗盒对观众全程隐藏。</sub>
    </td>
    <td width="50%" valign="top">
      <img src="docs/assets/media/mk-temp-room.webp" alt="四端加密同步与 6 位码临时快传房"><br>
      <sub><b>四端互通 + 6 位码半小时临时房</b>：同 Wi-Fi 自动局域网高速直连；跟同事临时传图无需加好友，开个纯内存临时房散会即毁。</sub>
    </td>
  </tr>
</table>

---

## 日常顺手的细节

- **平时彻底隐身，花式顺手唤出**：截完图只在刘海/顶边静默收片，绝不抢当前窗口焦点；支持顶边轻触、双击 `Fn`、鼠标侧键与四角防误触，设置里提供 **1:1 迷你屏可视化拖拽热区**。
- **像访达一样 `⌘` 多选成叠拖发**：按住 `⌘` 点选或 `⇧` 连选多张相纸，一把拖进飞书、微信、Slack 发图，或直接拖进左侧分组栏长期收藏。
- **本机离线识字，零云端上传**：截图识字、框选提取与分词全部调用设备本地算力完成，断网照常可用，不向任何第三方上传图片。
- **开会防社死**：密码管理器复制的敏感条目默认自动跳过；已收录的口令装入 35mm 底片避光遮蔽，录屏、直播或共享屏幕时窗口自动隐身。
- **免账号四端加密同步**：Mac、Windows、iPhone、Android 通过 8 位短码 + 当面 6 位数字核对配对（单组最多 6 台设备），休眠或断网重连后自动补齐错过的记录。

---

## 隐私与传输规格

| 项目 | 机制说明 |
|---|---|
| **加密时机** | 离开本机前已完成端到端加密（AES-256-GCM / Protocol v3），中继无密钥、不可见明文 |
| **同 Wi-Fi 传输** | 自动发现并走局域网高速直连（单张图片最高 `12 MB`，不经过公网） |
| **跨网与断网** | 内置免费加密中继（纯内存转发，最长 `10 分钟` 自动销毁，单图 `5 MB`），重连自动补齐 |
| **验证码接力** | Android 短信验证码提取直达电脑，默认 `60 秒` 自动焚毁不留历史 |
| **iOS 键盘隔离** | 离线粘贴键盘扩展零网络权限，仅通过本机 App Group 读取你允许的条目 |

<details>
<summary><strong>开发者选项：自建私有中继 &amp; 从源码构建四端</strong></summary>

### 1. 一键启动私有中继（可选）

中继服务端同样采用 MIT 协议开源，单文件 Go 二进制即可在个人 VPS 或公司内网运行，随后在客户端设置中填入自定义地址：

```bash
polaclip-relay -profile private -admin-token-file ./admin.token -state-file ./state.json
```

详见 [`relay/README.md`](relay/README.md) 与 [`PROTOCOL_V3.md`](PROTOCOL_V3.md)。

### 2. 从源码构建四端

```bash
# macOS（运行单测并构建 Universal App + DMG）
swift test
bash scripts/build-app.sh

# Windows（C# 原生零外部依赖，Windows 10/11 内置 .NET Framework 即可编译）
bash windows/tools/run-tests.sh      # macOS/Linux 交叉校验与单测
# 在 Windows PowerShell 中执行: .\windows\build.ps1 && .\windows\install.ps1

# Android
bash android/tests/run-tests.sh
bash android/build.sh

# iOS（需先安装 XcodeGen）
bash ios/tests/run-tests.sh
```

</details>

---

## 开源协议

MIT License。PolaClip 基于 **Tendedero**（© Alejandro Buján）及其衍生分支 Clipline 演进开发，PolaClip 新增与重构部分 © CtriXin。详见 [LICENSE](LICENSE) 与 [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md)。

如果这个小工具刚好也治好了你的剪贴板强迫症，欢迎顺手在右上角点颗 **Star** 支持一下。
