# PolaClip — Claude / Agent 工作入口

请直接阅读并严格遵守根目录 [`AGENTS.md`](AGENTS.md) 与 [`docs/RELEASE_AND_SIGNING.md`](docs/RELEASE_AND_SIGNING.md)。

### 关键一句话速记（禁止向用户弹窗要凭据）
- **SSH 免密别名**（均在本机 `~/.ssh/config` 配好，直接 `ssh -o BatchMode=yes <alias>`）：`office-mini`、`home-mini`、`xin-pc`（别名 `win`）、`syd-oracle`。
- **macOS 构建/公证**：`bash scripts/build-app.sh` → `xcrun notarytool ... --keychain-profile clipline-notary`（CDN 超时走 `python3 build/run_notary33_remote.py`）。
- **iOS 签名上传 TestFlight**：`bash ios/scripts/build-testflight.sh --upload`（自动加载 `ios/Local.xcconfig` 与 `~/.config/polaclip/asc.env`）。
- **Android 签名出包**：`bash scripts/build-android-remote.sh`（自动在 `home-mini` 用稳定 Keystore 签名、校验固定 SHA-256 指纹与 0 `.onnx`，产物回传 `android/build/PolaClip.apk`）。
- **Windows 编译并安装到 `xin-pc`**：`bash scripts/deploy-windows.sh`（免密传包、编译、备份旧 exe、替换并在交互桌面 Session 1 拉起，不动 `%APPDATA%\PolaClip`）。
- **对外文案与图文更新日志铁律**：`What's New`、`updates.json`、Release Notes 与宣传图严禁出现任何参考/竞品名或内部 Git 术语；**从 Build 48 起，每次发版必须将本版 2× 真实界面截图上传至 `downloads/releases/b<N>/`，写入 `updates.json` 的 `highlights` 图文数组并同步嵌入 GitHub Release Notes**。
