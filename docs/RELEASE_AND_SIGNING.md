# PolaClip 四端构建、签名、公证与发布运维手册

> **安全声明**：本文档严格脱敏，不包含任何原始 IP、SSH 用户名、Apple Team/Key/Issuer ID、`.p8` 私钥路径或 keystore 密码。所有远端操作统一使用本机 `~/.ssh/config` 免密别名（`office-mini`、`home-mini`、`syd-oracle`、`xin-pc` / `win`），本机私有凭据统一存放在不入库的 `~/.config/polaclip/`（`0600` 权限）。
>
> **零交互一键脚本入口**（详见根目录 [`AGENTS.md`](../AGENTS.md)）：
> - **macOS**：`bash scripts/build-app.sh` + `python3 build/run_notary33_remote.py`（直连超时兜底）
> - **iOS TestFlight**：`bash ios/scripts/build-testflight.sh --upload`
> - **Android 稳定签名出包**：`bash scripts/build-android-remote.sh`
> - **Windows 编译并热部署到 `xin-pc`**：`bash scripts/deploy-windows.sh`

---

## 一、全局发布铁律与保护红线

1. **产物先于清单（Atomic Release Order）**：发布到公网时，**必须先上传并校验二进制产物**（`.dmg` / `.apk` / `.zip` HTTP 200 且字节数与 SHA-256 完全匹配），**最后再原子更新 `updates.json`**，杜绝用户拉到新清单却下到旧包导致 SHA-256 校验失败。
2. **先备份、后原子替换（Zero Destructive Delete）**：覆盖远端或双 mini 应用前，先按时间戳备份旧版本，再通过临时文件 `mv` 原子切换；macOS/mini 侧禁用 `sudo` 与 `rm -rf`。
3. **跨平台字段、历史记录与图文亮点（Visual What's New）**：
   - 更新 `updates.json` 必须先读取线上实时 JSON，**完整保留其他平台块**（如发 macOS 时保留 `android`，发 Android 时保留 `macos`）以及**全部历史 `releases` 列表**，且所有下载 `url` 与图片 `imageUrl` 必须为完整 `https://` 绝对地址。
   - **图文更新日志规范（Build 48+）**：每次发版必须将本版核心视觉/交互改动的 2× Retina 真实截图上传至 `https://polaclip.evilsngx.ccwu.cc/downloads/releases/b<N>/`，在 `updates.json` 对应版本的 `highlights` 数组中写入 `{ "title", "caption", "imageUrl", "badge" }`（应用内「软件更新 / 更新记录」将直接以图文卡片展示并支持点击放大），并在 GitHub Release Notes 中嵌入同一组截图。
4. **本地测试保护面**：
   - 本机 MBP `/Applications/PolaClip.app` 默认保留不覆盖，便于随时实测应用内自动升级。
   - `home-mini` 保持 `privacy.hideFromScreenCapture == 0` 以便远端排查画面。
   - 不触碰同级仓库 `clipline`，不暂存/提交/还原本地未跟踪或既有草稿 `build/updates.json`。

---

## 二、macOS：Universal 构建、Developer ID 签名、Apple 公证与部署

### 1. 测试与 Universal 构建
```bash
# 1) 全量单测（343+ tests，必须 0 failures）
swift test

# 2) 构建 Universal (x86_64 + arm64) Release App + DMG
#    确认 scripts/build-app.sh 中 BUILD_NUMBER 已递增
bash scripts/build-app.sh
```
**构建验收清单**：
- `lipo -info build/PolaClip.app/Contents/MacOS/PolaClip` 必须同时包含 `x86_64` 与 `arm64`。
- `Info.plist`：`CFBundleShortVersionString == 1.0.0`，`CFBundleVersion == <目标 Build>`，`CFBundleIconFile == PolaClip.icns`。
- 声学资源检查：`Contents/Resources/Sounds/` 下必须存在 `leica_m10_shutter.wav` 与 `hasselblad_c500_shutter.wav`（44.1kHz 立体声 WAV）。

### 2. Developer ID 签名体系
- **签名证书**：本机登录钥匙串中的 `Developer ID Application` 证书（Hardened Runtime `--options runtime` + 安全时间戳 `--timestamp`）。
- **验证命令**：
  ```bash
  codesign --verify --deep --strict --verbose=2 build/PolaClip.app
  codesign --verify --verbose=2 build/PolaClip-1.0.0.dmg
  ```

### 3. Apple 公证（Notarization）与装订（Stapling）
- **钥匙串凭据**：本机登录钥匙串已配置 `clipline-notary` Profile（基于 App Store Connect API Key）。
- **直连公证**：
  ```bash
  xcrun notarytool submit build/PolaClip-1.0.0.dmg \
    --keychain-profile clipline-notary \
    --keychain "$HOME/Library/Keychains/login.keychain-db" \
    --wait --timeout 10m
  ```
- **CDN 超时绕过 SOP（关键经验）**：若本机 DNS 将 `appstoreconnect.apple.com` 解析到超时 CDN 节点（报 `NSURLErrorDomain Code=-1001`），**无需修改本机 DNS 或代理**，直接执行 `python3 build/run_notary33_remote.py`：
  1. 通过 SSH 将已签名的 `PolaClip-1.0.0.dmg` 与 `PolaClip.app` 传至 `office-mini`（直连 Apple Notary ~0.35s；自动兜底 `home-mini` ~1.1s）。
  2. 凭据仅经 SSH stdin 内存传输、远端落 `0600` 临时文件并在 `finally` 块立即删除，绝不残留。
  3. 远端完成 `notarytool submit --wait`（确认 `status: Accepted`）与 `stapler staple` / `validate`，再回传已装订的 DMG 与 `.app` 到本机 `build/`。
- **装订与 Gatekeeper 终验（必须同时装订 DMG 和 `.app`）**：
  ```bash
  xcrun stapler validate build/PolaClip-1.0.0.dmg
  xcrun stapler validate build/PolaClip.app
  spctl -a -vv --type execute build/PolaClip.app
  # 预期输出：accepted / source=Notarized Developer ID
  ```
- **注意**：`stapler staple` 会向 DMG 写入公证票据，**必须在 staple 之后重新计算最终 DMG 字节数与 SHA-256**，再写入 `updates.json`！

### 4. 双 mini 部署与公网发布
- **`office-mini` & `home-mini`**：将旧 `/Applications/PolaClip.app` 移至 `/tmp/PolaClip-backup-<ts>.app`，tar 流解压新版 `.app` 到 `/Applications`，平滑重启后核验：
  - 进程存活、版本为目标 Build、二进制 SHA-256 与本机一致、远端 `stapler validate` 通过；
  - `home-mini` 保持 `privacy.hideFromScreenCapture == 0`。
- **`syd-oracle` 公网发布**：先原子替换 `PolaClip-1.0.0.dmg` 并校验公网下载 SHA-256，再原子更新 `updates.json` 并校验 HTTP 200。

---

## 三、iOS：XcodeGen、Gate K 键盘隔离与 TestFlight 发布

### 1. 工程与版本号规范
- 工程定义文件：[ios/project.yml](../ios/project.yml)（通过 XcodeGen 生成 `ios/PolaClip.xcodeproj`）。
- 三个 Target（`PolaClip` 主 App、`PolaClipKeyboard` 键盘扩展、`PolaClipShare` 分享扩展）的 `MARKETING_VERSION` 与 `CURRENT_PROJECT_VERSION` 必须保持严格一致。

### 2. 测试与安全门禁（全绿才可归档）
```bash
# 1) 全量逻辑 + Go Relay 互操作 + Gate K 键盘独立编译门禁（1250+ checks）
bash ios/tests/run-tests.sh

# 2) 归档 Release Archive
xcodebuild archive \
  -project ios/PolaClip.xcodeproj \
  -scheme PolaClip \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -archivePath ios/build/PolaClip-b<N>.xcarchive \
  -allowProvisioningUpdates

# 3) 校验最终键盘二进制零敏感符号/零依赖
bash ios/tests/check-keyboard-binary.sh ios/build/PolaClip-b<N>.xcarchive
```

### 3. TestFlight 签名与无交互上传
- **签名方式**：Automatic Signing（`Apple Distribution` 证书），配置见 `ios/build/ExportOptions.plist`（`method: app-store-connect`、`destination: upload`、`stripSwiftSymbols: true`）。
- **无交互一键上传（推荐）**：直接执行脚本（已自动读取 `ios/Local.xcconfig` 的 `DEVELOPMENT_TEAM` 与本机 `0600` 权限的 `~/.config/polaclip/asc.env`，自动执行 `check-keyboard-binary.sh`，彻底避免 Xcode 账号会话失效报 `Failed to Use Accounts`）：
  ```bash
  bash ios/scripts/build-testflight.sh --upload
  ```
- 若需手动指定 ASC API Key 参数调用 `xcodebuild -exportArchive`：
  ```bash
  xcodebuild -exportArchive \
    -archivePath ios/build/PolaClip-b<N>.xcarchive \
    -exportPath ios/build/export-b<N> \
    -exportOptionsPlist ios/build/ExportOptions.plist \
    -allowProvisioningUpdates \
    -authenticationKeyPath "$ASC_KEY_PATH" \
    -authenticationKeyID "$ASC_KEY_ID" \
    -authenticationKeyIssuerID "$ASC_ISSUER_ID"
  ```
- 确认日志出现 `Upload succeeded` 与 `** EXPORT SUCCEEDED **` 即完成提交。

---

## 四、Android：零 Gradle 构建、稳定签名、离线 OCR 模型包与发布

### 1. 构建链路与环境
- **一键远端构建、稳定签名与校验（推荐）**：
  ```bash
  bash scripts/build-android-remote.sh
  # 跳过单测仅快速打包：bash scripts/build-android-remote.sh --skip-tests
  ```
  脚本会自动打包 `android/` + `relay/` + `spec/` 传至 `home-mini`，加载 `~/android-sdk-niuma/env.sh`，调用零 Gradle 构建脚本 [android/build.sh](../android/build.sh)（`aapt2` → `javac --release 11` → `d8 --min-api 26` → `zip` → `zipalign -p 4` → `apksigner`），强制校验签名指纹与 `0` 个 `.onnx`，并将最终签好的 APK 拉回 `android/build/PolaClip.apk`。
- **构建主机**：`home-mini`（`source "$HOME/android-sdk-niuma/env.sh"`；本机 MBP 无 Android SDK）。
- **测试命令**（需确保 staging 同级包含 `android/`、`relay/`、`spec/`）：
  ```bash
  bash android/tests/run-tests.sh
  # 预期：18/18 suites PASS（含 87/87 V3 vectors、20/20 negative、73/73 Java↔Go relay interop）
  ```

### 2. 签名证书一致性（覆盖升级核心保障）
- **稳定签名路径**：`home-mini` 上独立于 `build/` 目录的 `$HOME/.config/polaclip/polaclip-local.keystore`（或正式发布时的 `POLACLIP_KEYSTORE`）。
- **线上固定公钥指纹（SHA-256）**：
  ```text
  088b8473466fbf71795d93f375fa6baec36fc632a50ae1a3a4b834309230e5be
  ```
- **每次发版强制校验**：`apksigner verify --print-certs` 输出的 SHA-256 必须与上述指纹**逐字一致**，否则三星/Android 设备无法直接应用内覆盖升级，且会丢失本地数据。

### 3. Native `.so` 与按需离线 OCR 模型包规范
- **Native 运行时**：从官方 Maven Central 拉取 `onnxruntime-android:1.20.0` AAR，仅打入 `classes.jar` 与 `lib/arm64-v8a/*.so`（未压缩打包 + `zipalign -p 4` 保证 4096 字节页对齐，确保 Android 10–15 稳定加载）。
- **包内零模型红线**：打包完成后必须校验 APK 内 `.onnx` 文件数为 `0`。
- **独立开源模型包**：
  - 来源：官方 RapidOCR 1.4.4 PP-OCRv4 Mobile ONNX（`ch_PP-OCRv4_det_infer.onnx`、`ch_PP-OCRv4_rec_infer.onnx`、`ppocr_keys_v1.txt` + Apache-2.0 `LICENSE` / `NOTICE`）。
  - 公网地址：`https://polaclip.evilsngx.ccwu.cc/downloads/models/ppocrv4-mobile-zh-en-v1.zip`
  - 大小：`14,395,279` bytes
  - SHA-256：`98d485e31ccfa8b444a5699ab2ca4746e74266809cb5c7be63c48409f70123c3`
  - 持久化路径：`context.getFilesDir()/ocr_models/ppocrv4/`（同包名同签名覆盖升级 100% 保留，不会丢失；解压后自动删除临时 zip）。

---

## 五、Windows：C# 5 交叉校验、原生编译与 Session 1 热部署

### 1. 语言约束与 macOS 侧交叉校验
- `windows/src/*.cs` 严格限定 **C# 5** 语法（兼容 Windows 内置 `.NET Framework 4.8` `csc.exe`，禁用 `?.`、`$""`、`nameof`、`=>` 属性等 C# 6+ 语法）。
- macOS 侧可运行：
  ```bash
  bash windows/tools/check-compile.sh   # 需配置 DOTNET_ROOT 与 NET48_REFS
  bash windows/tools/run-tests.sh       # 713/713 单测
  ```

### 2. `xin-pc` 原生编译、WPF 冒烟与热部署
- **免密通道**：本机 `~/.ssh/config` 已配置 `Host win xin-pc`（免密直连，无需密码卡片）。
- **一键原生编译 + 备份 + Session 1 热部署（推荐）**：
  ```bash
  bash scripts/deploy-windows.sh
  # 仅编译并回传 windows/build/PolaClip.exe：bash scripts/deploy-windows.sh --build-only
  ```
- 脚本会在 `xin-pc` 隔离 staging 目录运行 `windows/build.ps1` 生成原生 `PolaClip.exe`，备份原 `%LOCALAPPDATA%\PolaClip\PolaClip.exe`，停止旧进程，仅替换 `PolaClip.exe` 与图标（严禁动 `%APPDATA%\PolaClip` 配置/密钥/常驻库），通过一次性 `schtasks` 在交互桌面 **Session 1** 拉起并核验运行中进程二进制 SHA-256。
- 使用独立隔离存储的 WPF 冒烟测试可校验 `SettingsWindow` 全部 5 个分页与 `FloatingStickyNoteWindow` 浅/深色模式 `0 exceptions`。
- **公网分发**：将 `PolaClip.exe`、`PolaClip.ico`、`Install-PolaClip.cmd`、`Uninstall-PolaClip.cmd`、`install.ps1`、`uninstall.ps1`、`使用说明.txt` 打包为 `PolaClip-Windows.zip`，原子发布到 `syd-oracle` 并校验 HTTP 200 与 SHA-256。

---

## 六、公网分发与 `updates.json` 运维建议

- **公网文件清单**（`https://polaclip.evilsngx.ccwu.cc/downloads/`）：
  - `PolaClip-1.0.0.dmg`（macOS Universal 公证安装包）
  - `PolaClip.apk`（Android arm64-v8a 安装包）
  - `PolaClip-Windows.zip`（Windows 免安装/脚本安装包）
  - `models/ppocrv4-mobile-zh-en-v1.zip`（Android 按需离线 OCR 模型包）
  - `updates.json`（macOS 与 Android 客户端自更新清单）
- **缓存优化建议**：当前服务端对 `updates.json` 返回 `cache-control: public, max-age=300`；建议后续将 `updates.json` 调整为 `Cache-Control: no-cache, max-age=0, must-revalidate`（仅元数据走即时协商，大文件 `.dmg`/`.apk` 保持长缓存），并在客户端点「重试下载」时主动重拉一次最新 `updates.json`，彻底杜绝旧缓存清单触发的 SHA-256 不一致提示。
