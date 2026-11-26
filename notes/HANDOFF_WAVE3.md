# PolaClip (拍立贴) — Wave 3 结项与 Wave 4 交接手册

> 生成时间：2026-11-26（Wave 3 全平台结项节点）
> 仓库路径：`/Users/xin/auto-skills/polaclip`（分支：`main`，Wave 3 结项提交：`49a3bce`）
> Bundle ID / Package：`io.github.ctrixin.polaclip`
> 官网与下载源：`https://polaclip.evilsngx.ccwu.cc`

---

## 1. 硬隔离与安全红线（每次开工必守）

1. **仓库硬隔离**：`/Users/xin/auto-skills/clipline` 为历史参照仓，**严禁任何写入或修改**；PolaClip 所有代码、脚本、文档均在 `/Users/xin/auto-skills/polaclip` 内维护。
2. **禁止泄露敏感凭据**：任何回复、日志、提交或文档中**严禁打印** Apple Issuer UUID、Apple Team ID、`.p8` 私钥内容、签名证书口令或中继房间口令。
3. **禁止破坏性清理**：严禁使用 `rm -rf`；部署覆盖应用采用原子替换或先备份再替换。
4. **宿主机保护**：
   - `home-mini` 必须保留 `defaults read io.github.ctrixin.polaclip privacy.hideFromScreenCapture == 0`（防止远控截屏黑屏）。
   - `syd-oracle` 上严禁触碰无关服务（`caddy` 配置中非 polaclip 部分、`sing-box`、`lw-syd`、`designbox` 等）。
5. **公网站点隔离**：`docs/` 目录对应官网静态文件（部署至 `syd-oracle:/srv/polaclip-site/`），内部文档请始终放在 `notes/`，切勿放进 `docs/`。
6. **App Store Connect 审核红线（ITMS-90626）**：所有 `AppIntent` 的 `title`、`description` 与 `AppShortcutsProvider` 短语中**严禁出现 Apple 商标词**（如 `iPhone`、`iPad`、`Mac`、`iOS`、`Apple`、`Siri`、`Watch`），统一使用「当前设备」「已配对的设备」等中性表述。
7. **设置页与 UI 约束**：
   - 保持人性化、克制的中文文案，拒绝 AI 味长段解释与密码学术语（如 `PBKDF2-SHA256`、`0600 文件`）。
   - 依赖前置状态的选项优先按条件显示/隐藏，不要保留常年灰掉的无效开关。
8. **模型与调度策略**：
   - SWE-2 额度已耗尽，禁止调用；Claude 仅留作关键审查；常规构建/测试/部署优先委派 `opencode / magpie/auto/gpt-6.1-terra` 或 `codex / gpt-6-sol`，UI/UX 与统筹使用 Gemini。

---

## 2. 当前线上与机队全量状态（Wave 3 结项基线）

| 端 / 组件 | 当前版本 | Git Commit | 验证与测试 | 线上 / 机队部署状态 |
| :--- | :--- | :--- | :--- | :--- |
| **macOS** | `1.0.0 Build 8` | `49a3bce` | `swift test` **268/268 PASS**（0 warnings）；Universal `x86_64 arm64` 公证 + stapler + `spctl` Accepted | 3 台 Mac 全部运行 Build 8（Local MBP、`office-mini`、`home-mini` 且 `hideFromScreenCapture=0`）；官网 DMG HTTP 200（`5,020,328` bytes，SHA-256 `872c221f…18e4`） |
| **Windows** | `1.0.0 Build 8` | `d272fe7` | 28 C# files **0 errors / 0 warnings**；**487/487 PASS**；`--selftest-ui` 返回 `UI_OK` | `XIN-PC` 已安装并在 Session 1 桌面运行；官网 ZIP HTTP 200（`253,022` bytes，SHA-256 `9e16c9f4…4610`） |
| **iOS** | `1.0.0 Build 7` | `fa56ad1` | **942/942 PASS**（0 warnings）；Keyboard 二进制 `0` 泄漏符号；AppIntents 无商标词 | 已修复 `ITMS-90626` 并成功上传 **TestFlight**（`** EXPORT SUCCEEDED **`） |
| **Android** | `1.0.0 Build 6` | `d32a602` | **11/11 suites PASS**；稳定本地 keystore 签名（cert `088b8473…0e5be`） | Fold 8（`SM_F971B`）已安装 Build 6 且无崩溃，并已恢复 `stay_on_while_plugged_in=0`；官网 APK HTTP 200（`844,115` bytes，SHA-256 `ea33eb4e…65c`） |
| **Relay** | Hardening #5 | `4f3ebf3` | 16 KiB mailbox cap、`-max-rooms 4096`、IPv6 `/56` 限流、`-trusted-proxy=127.0.0.1/32` | 运行于 `syd-oracle`（`127.0.0.1:8768`），`/api/health` HTTP 200 |
| **Landing Page** | Hero Looping Video | `a1f74de` | 桌面 16:9 + 移动 4:5 循环演示视频 MP4/WebM + Poster 均 HTTP 200/206 | 运行于 `https://polaclip.evilsngx.ccwu.cc`（Caddy 静态目录 `/srv/polaclip-site/`，下载目录 `/srv/polaclip-site/downloads/`） |

---

## 3. Wave 3 已落地核心能力清单

1. **Fable 安全审计 15 项全清（`#1`–`#15`）**：Relay 与四端全部修复并覆盖回归测试，已满足 Fable 第二轮验收条件。
2. **8–32 位 4 类强密码智能检测 + 「这不是密码（显示原文）」**：四端统一覆盖，支持持久化非密码 hash 解除误判。
3. **本机出站同步开关（「将本机复制同步到其他设备」）**：四端统一支持（默认开），关闭后仍可接收他端同步并手动推送，但不自动外发本机复制。
4. **移动端单手友好导航（iOS + Android）**：底部固定 3 Tab（`全部` / `常用` / `密钥`）+ 悬浮操作行（左侧紧凑设备筛选胶囊 + 右侧大号珊瑚红发送 FAB，支持点击直发与长按选目标）；图片过期自动清理。
5. **移动端自动同步本机截图**：
   - iOS：TestFlight 全量 `ScreenshotCollector.swift` + 快捷指令 `PolaClipIntents.swift`。
   - Android：`MediaStore` `ContentObserver` 自动监听（默认关，开启时请求运行时权限）。
6. **macOS 进阶交互与设置重塑**：
   - 独立第 5 设置标签页 **`收藏分组`**（折叠式新建分组/条目，合理字段顺序，零加密黑话）；
   - **`隐私与提示`** 条件显隐（仅在胶囊模式下显示「提示胶囊中显示明文验证码」，静默模式隐藏触发开关）；
   - 卡片 `⌘+点击` / `⇧+点击` 多选、悬浮批量操作栏与原生 AppKit 多选拖拽（`MultiDragHandle`）；
   - **macOS 原生离线 OCR**（`Sources/PolaClip/ImageOCR.swift`，基于 Apple `Vision` `VNRecognizeTextRequest`，支持中英繁自动识别，图片卡片悬浮「识别文字」与右键「识别文字并复制（OCR）」）。

---

## 4. 机队与工具链速查

- **macOS 机队**：本地 MBP、`office-mini`、`home-mini`（SSH 别名直连；Fold 8 插在 `home-mini` 上，ADB 路径 `/opt/homebrew/bin/adb`）。
- **Windows 机队**：`XIN-PC`（`Admin@100.79.136.65`，桌面交互会话需在 Session 1 启动，验证使用 `--selftest-ui`）。
- **云端服务器**：`syd-oracle`（`root@100.119.94.45`；下载目录 `/srv/polaclip-site/downloads/`，更新下载包务必采用临时文件 + `mv` 原子替换并校验远端 SHA-256 与公网 HTTP 200）。
- **Windows 交叉编译/测试（在 MBP 上）**：`.NET 8` 位于 `$HOME/.dotnet`，`NET48_REFS="$HOME/.cache/polaclip-tools/net48/build/.NETFramework/v4.8"`，`GOTOOLCHAIN=local`；使用 `windows/tools/check-compile.sh`（`WARN=4`）与 `windows/tools/run-tests.sh`。
- **Android 签名与工具链（在 MBP 上）**：稳定本地签名 keystore 位于 `~/.config/polaclip/polaclip-local.keystore`（证书指纹 `088b8473…0e5be`，勿换签名导致 Fold 8 覆盖安装失败）。
- **iOS TestFlight 上传**：API Key 文件位于 `~/Downloads/AuthKey_ZV48LXKS84.p8`（Key ID `ZV48LXKS84`），构建前需确保 Keyboard target 二进制隔离无主应用符号泄漏。

---

## 5. Wave 4 待推进路线图

1. **Fable 第二轮验收（高优先，已就绪）**：
   - 复核 Wave 2 全部 15 项安全修复（`#1`–`#15`）；
   - 回归验收 Wave 3 新增能力（四端 8–32 位密码检测与「这不是密码」、出站同步开关、移动端底部导航/FAB/截图同步、macOS 多选拖拽与离线 Vision OCR）。
2. **补齐其余三端离线文字识别（OCR）**：
   - **iOS**：复用 Apple 原生 `Vision`（`VNRecognizeTextRequest`，零包体积增量，与 macOS 一致的中英繁离线识别）。
   - **Windows**：接入原生 `Windows.Media.Ocr`（支持系统语言包自动回退与友好提示，零额外体积）。
   - **Android**：轻量壳 + 按需下载离线模型包方案（`ncnn` + 约 6 MB PP-OCRv4 模型包，下载强制 SHA-256 校验，保持基础 APK 轻量化）。
3. **日常体验持续打磨与上架准备**：
   - 收集四端真实日常使用反馈（macOS / Windows / Fold 8 / iPhone TestFlight）快速迭代；
   - 视 TestFlight 反馈决定是否开启 iOS App Store 正式审核分支（必要时按审核策略剥离或调整截图监听能力）。
