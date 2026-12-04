# PolaClip Agent 协作与四端构建 / 签名 / 部署速查手册

> **任何会话（主线程、旁支线程、Codex / Claude / Antigravity / Devin）接手 PolaClip 仓库时，务必先读本文件。**
> **严禁向用户弹窗索要 SSH 密码、Android Keystore、iOS TestFlight / App Store Connect 凭据！** 本机与远端节点均已配置免密通道与本地凭据。

---

## 0. 核心铁律（必须遵守）

1. **禁止打扰用户要凭据**：
   - 所有远端节点均已在本机 `~/.ssh/config` 配好免密别名（`BatchMode=yes` 可直连）：
     - `office-mini`：macOS Apple 公证主力机（直连 Apple Notary ~0.35s）+ 部署节点
     - `home-mini`：Android SDK + 稳定签名机 + macOS 公证兜底机 + 部署节点
     - `xin-pc` / `win`：Windows 原生编译与 Session 1 热部署目标机（已配好免密别名与密钥，直接用 `ssh xin-pc` 或 `ssh win`，**不要猜本机用户名直连 IP**）
     - `syd-oracle`：公网下载站与 `polaclip-relay` 宿主机
   - 仅当某个别名实测 `ssh -o BatchMode=yes -o ConnectTimeout=5 <alias> true` 超时/离线（如 Tailscale 未连或机器休眠）时，再如实汇报离线状态，**不要随便弹 `request_secret` 卡**。
2. **禁止泄露敏感信息与内部术语**：
   - 严禁把原始 IP、SSH 用户名、Apple Team/Key/Issuer ID、`.p8` 私钥内容、Keystore 密码写入 Git 跟踪文件、日志或回复。
   - **对外面向用户的文案**（`What's New`、`updates.json`、GitHub Release Notes、海报/宣传素材）**严禁出现任何参考/竞品应用名称或内部 Git/commit 术语**，只描述产品自身功能。
   - **图文更新日志铁律（从 Build 48 起强制执行）**：今后**每一个发布版本**都必须配套 2× Retina 真实界面截图来向用户展示核心改动：
     1. 导出本版关键改动的 3–4 张 2× 真实界面截图（含原生 `Menu` 的视图须用离屏 `NSWindow` + `NSHostingView` + 2× `NSBitmapImageRep.cacheDisplay`，避免 `ImageRenderer` 出现黄色占位块；导出后**必须逐张 `read_file` 目视验片**），上传至 `syd-oracle` 的 `https://polaclip.evilsngx.ccwu.cc/downloads/releases/b<N>/` 并校验 HTTP 200；
     2. 在 `updates.json` 对应版本的 `releases` 条目中写入 `highlights: [{ title, caption, imageUrl, badge }]`，让应用内「发现新版本 / 更新记录」直接图文并茂展示（兼容老版本自动降级纯文字）；
     3. 在 **GitHub Release Notes** 中同样以 Markdown 图片嵌入这些 2× 截图，让用户和开发者都能一眼看清每一版改了什么。
   - **GitHub 主下载 + 官网 Lag-2 备用稳定镜像铁律**：
     1. **主下载与自动更新统一走 GitHub Releases**：官网主下载按钮及 `updates.json` 中各端 `url` 均指向 `https://github.com/CtriXin/polaclip/releases/download/...`，最大化引导用户使用 GitHub 最新版并完整归因下载量；
     2. **官网 `/downloads/PolaClip-1.0.0.dmg` 刻意落后 2 个版本作为稳定备用镜像**，日常发版**不要**手工把最新 DMG 覆盖到 `syd-oracle`；发完 GitHub Release 后运行 `python3 scripts/sync-site-release.py`（`publish-github-release.sh` 已自动串联）即可按 Lag-2 策略按需滚动备用包、更新 `updates.json` 与 `site-stats.json`、同步官网页面；
     3. **跨渠道归因与埋点看板**：运行 `python3 scripts/polaclip-metrics.py` 查看 GitHub 累计下载、各 Release 分端下载、官网分渠道漏斗（`?from=&c=` 与自动 Referer 识别）、分包/目标渠道/按钮位埋点点击及镜像下载；`syd-oracle` 定时任务每 30 分钟自动刷新 `/downloads/site-stats.json` 供官网实时展示。
3. **本地保护红线**：
   - **不要覆盖**本机 MBP 的 `/Applications/PolaClip.app`（保留给用户实测应用内自动升级）。
   - **不要触碰**同级目录 `clipline`，**不要**暂存/提交/还原本地既有的 `build/updates.json` 或 `android/evidence/`。
   - 覆盖任何远端二进制前必须先备份旧文件再原子替换；macOS/mini 侧禁用 `sudo` 与 `rm -rf`。
   - `home-mini` 保持 `privacy.hideFromScreenCapture == 0`。
4. **本地编译产物即弃规则（2026-12-04 起强制）**：
   - 每次打包、测试、签名、公证、上传或热部署完成并验证成功后，必须主动清理可重建的本地编译产物，严禁让旧版本产物长期堆积。
   - 默认可清理范围：`.build/`、`ios/build/`、`windows/build/`、`android/build/` 中的中间产物与已完成本轮使命的安装包；版本号升级后，上一版本本地产物默认视为过期产物。
   - 根目录 `build/` 不得整目录盲清：其中可能包含 `updates.json`、公证/同步脚本与发布元数据；只允许删除已发布、已回传或已过期且确认不再需要的大体积二进制/DMG/IPA/APK/EXE/zip。
   - 清理前必须确认没有正在运行的构建、测试、签名、公证、上传或部署进程；清理方式遵守全局安全规则，优先 `mv` 到 `/tmp/trash-<时间戳>/`，严禁 `rm -rf`。
   - 若产物尚未上传/发布/回传，或本轮仍要用它做安装验证，则先保留并在 handoff 中写明保留原因与下一轮清理责任人。

---

## 1. 四端一键构建 / 签名 / 部署（开箱即用）

完整细节见 [`docs/RELEASE_AND_SIGNING.md`](docs/RELEASE_AND_SIGNING.md)。

### macOS（Universal 构建 + Developer ID 签名 + Apple 公证）
- **单测**：`swift test`
- **构建 Universal App + DMG**：确认 `scripts/build-app.sh` 中 `BUILD_NUMBER` 已递增后运行：
  ```bash
  bash scripts/build-app.sh
  ```
- **签名与公证**：
  - 本机登录钥匙串已有 `Developer ID Application` 证书与 `clipline-notary` Profile；本地 ASC 凭据另备份在 `~/.config/polaclip/asc.env`（`0600`，不入库）。
  - 直连公证：`xcrun notarytool submit build/PolaClip-1.0.0.dmg --keychain-profile clipline-notary --keychain "$HOME/Library/Keychains/login.keychain-db" --wait --timeout 10m`
  - 若本机直连 Apple CDN 超时（`-1001`），直接走远端公证装订脚本：`python3 build/run_notary33_remote.py`（自动经 `office-mini` / `home-mini` 完成公证 + `stapler staple` + 回传）。
  - **注意**：必须在 `stapler staple` 之后重新计算 DMG 字节数与 SHA-256，再更新 `updates.json`。

### iOS（XcodeGen + Gate K 键盘隔离 + TestFlight 无交互上传）
- **版本号**：同步递增 `ios/project.yml` 中 3 个 Target（`PolaClip`、`PolaClipKeyboard`、`PolaClipShare`）的 `CURRENT_PROJECT_VERSION`。
- **单测 + Gate K**：
  ```bash
  bash ios/tests/run-tests.sh
  ```
- **一键归档 + 键盘二进制零泄漏检查 + 自动签名上传 TestFlight**：
  ```bash
  bash ios/scripts/build-testflight.sh --upload
  ```
  - 脚本会自动读取 `ios/Local.xcconfig` 的 `DEVELOPMENT_TEAM` 和 `~/.config/polaclip/asc.env`（`ASC_KEY_PATH` / `ASC_KEY_ID` / `ASC_ISSUER_ID`），**无需 Xcode 账号登录、无需人工干预**。
  - 只打本地 IPA 不上传：去掉 `--upload` 即可。

### Android（零 Gradle 构建 + 固定稳定签名 + 离线 OCR 红线）
- **本机无 Android SDK**，统一在 `home-mini` 编译并用固定 Keystore 签名（`~/.config/polaclip/polaclip-local.keystore`，与本机备份完全一致）。
- **一键远端测试 + 构建 + 签名 + 指纹校验 + 拉回 APK**：
  ```bash
  bash scripts/build-android-remote.sh
  # 跳过单测仅快速出包：
  bash scripts/build-android-remote.sh --skip-tests
  ```
- **强制验收（脚本已内置自动校验）**：
  - 签名证书 SHA-256 必须严格等于 `088b8473466fbf71795d93f375fa6baec36fc632a50ae1a3a4b834309230e5be`（否则三星/Android 覆盖升级会失败并丢失数据）。
  - APK 内必须包含 **0 个 `.onnx` 模型文件**（模型由客户端按需独立下载）。
  - 产物自动回传到 `android/build/PolaClip.apk`。

### Windows（C# 5 约束 + `xin-pc` 免密编译与 Session 1 热部署）
- **语法红线**：`windows/src/*.cs` 严格限定 **C# 5**（兼容 Windows 内置 `.NET Framework 4.8` `csc.exe`，禁止 `?.`、`$""`、`nameof`、`=>` 表达式体等 C# 6+ 语法）。
- **macOS 侧交叉编译校验与单测**：
  ```bash
  bash windows/tools/check-compile.sh
  bash windows/tools/run-tests.sh
  ```
- **一键在 `xin-pc` 原生编译 + 备份旧版 + 热替换 + Session 1 交互桌面重启**：
  ```bash
  bash scripts/deploy-windows.sh
  # 仅编译并拉回 windows/build/PolaClip.exe（不重启远端进程）：
  bash scripts/deploy-windows.sh --build-only
  # 部署但不拉起窗口：
  bash scripts/deploy-windows.sh --no-launch
  ```
  - 脚本通过免密别名 `xin-pc` 执行，**绝不触碰 `%APPDATA%\PolaClip` 用户配置与剪贴板库**，只备份并替换 `%LOCALAPPDATA%\PolaClip\PolaClip.exe`，并通过一次性 `schtasks` 在交互桌面 Session 1 拉起并校验 SHA-256。

---

## 2. 常用验证命令速查

| 端 | 核心测试命令 |
|---|---|
| macOS | `swift test` |
| iOS | `bash ios/tests/run-tests.sh` |
| Android | `bash scripts/build-android-remote.sh`（内置 `android/tests/run-tests.sh`） |
| Windows | `bash windows/tools/run-tests.sh` + `bash scripts/deploy-windows.sh --build-only` |
| Relay | `cd relay && go test ./...` |

---

## 3. macOS 关键设计护栏与最新交接文档

- **设计护栏（后续改动严禁回退）**：
  - **禁止切换 `NSApp.setActivationPolicy`**：打开/关闭设置、更新引导或首次引导窗口时不得在 `.regular` 与 `.accessory` 之间切换，避免 macOS 顶部菜单栏与程序坞跳动。
  - **刘海收片方向**：截屏出片动效与灵动岛收片固定 **小红点在刘海左侧、拍立得小图在刘海右侧**（避开物理摄像头遮挡）；顶栏暗盒已打开时跳过外部悬浮动效，仅闪真实暗盒闪光灯与光圈。
  - **主题色语义**：主题色仅用于关键强调与警示；下拉菜单（`PolaSelectMenu`）、快捷键预置按钮与常规操作按钮一律保持柔和中性语义。
  - **历史深翻锚定**：用户向后翻阅历史（`offset >= 60pt`）时新卡片到达不得强行滚回首位；左侧 `[ ⇤ ] [ < ]` 负责一键回首屏，顶栏 `● N 条新内容` 胶囊**仅在有未读新内容时出现**，严禁在卡片上悬浮遮挡。
- **阶段交接与下一版本规划**：详见 [`docs/HANDOFF_2026-12-02.md`](docs/HANDOFF_2026-12-02.md)（含线上四端基线、发版截图 SOP、`v1.0.1` 中英文双语版本规划）。
