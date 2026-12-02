import Foundation

/// Hand-reviewed English copy for PolaClip. Keys are the exact Chinese source strings.
/// Product nouns follow README.en.md / docs/index.html: Tray, Gallery Paper, Darkroom,
/// Sticky Note, Burn After Copy, Word Split, Temp Room, Motion & Sound,
/// Screen-Share Stealth, Capabilities, Recent / Pinned / Secrets.
enum L10nEnglish {
    static let exact: [String: String] = [
        // Language and app-wide chrome
        "跟随系统": "Follow System",
        "语言": "Language",
        "界面语言": "Interface Language",
        "切换后立即生效，无需重启": "Applies instantly — no restart required",
        "退出 PolaClip": "Quit PolaClip",
        "编辑": "Edit",
        "撤销": "Undo",
        "重做": "Redo",
        "剪切": "Cut",
        "拷贝": "Copy",
        "粘贴": "Paste",
        "全选": "Select All",
        "打开抽屉": "Open Tray",
        "锁钉抽屉": "Pin Tray",
        "将本机复制同步到其他设备": "Sync Local Copies to Other Devices",
        "防投屏隐身（远程桌面时关闭）": "Screen-Share Stealth (off for remote desktop)",
        "设置…": "Settings…",
        "重新观看引导教程…": "Replay Onboarding…",
        "本版更新亮点…": "What’s New in This Version…",
        "检查更新…": "Check for Updates…",
        "确认清空": "Clear",
        "取消": "Cancel",
        "关闭": "Close",
        "稍后": "Later",
        "知道了": "Got it",
        "重试下载": "Retry Download",
        "重新检查": "Check Again",
        "取消下载": "Cancel Download",
        "请稍候…": "Please Wait…",
        "立即更新并重启": "Update and Restart Now",
        "校验通过": "Verified",

        // Settings navigation
        "首页": "Home",
        "能力": "Capabilities",
        "外观与唤出": "Appearance & Triggers",
        "多设备": "Devices",
        "钉板": "Pinboard",
        "隐私与排除": "Privacy & Exclusions",
        "通用": "General",
        "关于": "About",
        "搜索…": "Search…",
        "清空搜索": "Clear Search",
        "高级": "Advanced",
        "常规": "Standard",
        "必看": "Essential",
        "新": "New",
        "快捷键与启动": "Shortcuts & Startup",
        "临时缓存": "Temporary Cache",
        "快捷键与原地唤出": "Shortcuts & In-Place Triggers",
        "系统与菜单栏": "System & Menu Bar",
        "隐私与防窥": "Privacy & Screen Protection",

        // Core product terms
        "画廊相纸": "Gallery Paper",
        "桌面便利贴": "Sticky Note",
        "阅后即焚": "Burn After Copy",
        "分词炸词": "Word Split",
        "分词炸开": "Word Split",
        "暗房标注": "Darkroom Annotator",
        "动效与声音": "Motion & Sound",
        "临时互联": "Temp Room",
        "防投屏隐身": "Screen-Share Stealth",
        "复制": "Copy",
        "删除": "Delete",
        "分享": "Share",
        "保存": "Save",
        "打开链接": "Open Link",
        "识别中": "Recognizing",
        "识字": "OCR",
        "框选": "Select Region",
        "复制验证码": "Copy Code",
        "仅复制密文": "Copy Secret Only",
        "查看": "Reveal",
        "非密码": "Not a Password",
        "密钥底片": "Secret Negative",
        "点击任意处复制": "Click anywhere to copy",
        "向下拉出底片显影": "Pull down to develop the negative",
        "松手自动回卷": "Release to rewind",
        "▾ 下拉显影": "▾ Pull to develop",
        "图片": "Image",
        "链接": "Link",
        "本机": "This Mac",

        // Gallery paper / motion terms
        "徕卡画廊白": "Leica White",
        "暗房胶片黑": "Darkroom Black",
        "复古拍立得": "Vintage Ivory",
        "柔彩相纸": "Pastel",
        "灵动岛收片": "Dynamic Island",
        "快门拍照动效": "Shutter Camera",
        "关闭动效": "Motion Off",
        "纯白装裱 · 红标竖线": "White gallery mat · red accent line",
        "哑光炭黑 · 胶片微孔": "Matte charcoal · film perforations",
        "暖象牙纸 · 经典留白": "Warm ivory · classic border",
        "轻透淡虹 · 彩边相纸": "Soft pastel · tinted photo edge",
        "徕卡橙": "Leica Orange",
        "光学钴蓝": "Optical Cobalt",
        "胶片森绿": "Film Forest",
        "暗房琥珀": "Darkroom Amber",
        "徕卡酒红": "Leica Burgundy",
        "极简石墨": "Minimal Graphite",

        // Updater chrome
        "PolaClip 软件更新": "PolaClip Software Update",
        "PolaClip 更新记录": "PolaClip Release Notes",
        "正在检查最新版本…": "Checking for the latest version…",
        "已是最新版本": "You’re up to date",
        "准备检查更新…": "Preparing to check…",
        "正在校验 SHA-256 与 Apple Developer ID 签名…": "Verifying SHA-256 and Apple Developer ID signature…",
        "正在替换应用并自动重启…": "Replacing the app and restarting…",
        "新功能": "New Features",
        "改进": "Improvements",
        "修复": "Fixes",
        "本次更新亮点": "Highlights",
        "点击图片可放大": "Click an image to enlarge",
        "包含体验优化与稳定性改进。": "Includes experience refinements and stability improvements.",
        "正在加载更新预览图…": "Loading update preview…",
        "有更新": "Update",
        "校验中": "Verifying",
        "重启更新": "Restart",
        "更新中": "Updating",
    ]

    /// Ordered longest-first patterns for interpolated legacy strings. These cover dynamic
    /// copy where the exact key cannot exist at runtime because interpolation happens first.
    private static let patterns: [(pattern: String, template: String)] = [
        (#"^清空「最近」全部 (\d+) 项？$"#, "Clear all $1 items in “Recent”?"),
        (#"^已清空「最近」(\d+) 项$"#, "Cleared $1 items in “Recent”"),
        (#"^清空「最近」全部 (\d+) 项\?$"#, "Clear all $1 items in “Recent”?"),
        (#"^清空抽屉（(\d+)）$"#, "Clear Tray ($1)"),
        (#"^同步：(.*)$"#, "Sync: $1"),
        (#"^(\d+) 台在线$"#, "$1 online"),
        (#"^已连 (\d+) 台设备$"#, "$1 devices connected"),
        (#"^(\d+) 项必看待看$"#, "$1 essential updates"),
        (#"^已从常驻移出 (\d+) 项$"#, "Removed $1 items from Pinboard"),
        (#"^已删除 (\d+) 项$"#, "Deleted $1 items"),
        (#"^已移动到「(.*)」$"#, "Moved to “$1”"),
        (#"^已收入常驻「(.*)」$"#, "Pinned to “$1”"),
        (#"^(\d+) 字$"#, "$1 chars"),
        (#"^已翻面 · (\d+) 秒后自动翻回$"#, "Revealed · flips back in $1 s"),
        (#"^发现新版本 v(.*) \(Build (.*)\)，点击查看更新内容与下载$"#, "Version v$1 (Build $2) is available. Click to view what’s new and download."),
        (#"^↑ 发现新版本 v(.*) \(Build (.*)\)…$"#, "↑ Version v$1 (Build $2) Available…"),
        (#"^更新到 v(.*)$"#, "Update to v$1"),
        (#"^自 v(.*) \(Build (.*)\) 以来的更新内容$"#, "Changes since v$1 (Build $2)"),
        (#"^当前版本 (.*)$"#, "Current version $1"),
        (#"^当前运行 PolaClip (.*)$"#, "Currently running PolaClip $1"),
        (#"^下载更新（(.*)）$"#, "Download Update ($1)"),
        (#"^已更新至 PolaClip v(.*) \(Build (.*)\)$"#, "Updated to PolaClip v$1 (Build $2)"),
        (#"^自 v(.*) \(Build (.*)\) 升级 · 本次更新记录$"#, "Upgraded from v$1 (Build $2) · Release notes"),
        (#"^PolaClip 拍立贴 (.*)$"#, "PolaClip $1"),
        (#"^PolaClip 拍立贴 (.*) · 有新版本可更新$"#, "PolaClip $1 · Update available"),
    ]

    private static let compiledPatterns: [(NSRegularExpression, String)] = patterns.compactMap { item in
        guard let rx = try? NSRegularExpression(pattern: item.pattern, options: []) else { return nil }
        return (rx, item.template)
    }

    static func translateInterpolated(_ chinese: String) -> String? {
        let range = NSRange(chinese.startIndex..., in: chinese)
        for (rx, template) in compiledPatterns {
            if let match = rx.firstMatch(in: chinese, options: [], range: range), match.range.location == 0, match.range.length == range.length {
                return rx.replacementString(for: match, in: chinese, offset: 0, template: template)
            }
        }
        return nil
    }
}
