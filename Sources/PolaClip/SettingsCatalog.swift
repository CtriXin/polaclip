import Foundation

/// Identifies a boolean setting that can be toggled directly from Settings Search results.
enum SettingsToggleKey: String, Equatable, Hashable {
    case launchAtLogin
    case hideMenuBarIcon
    case stickyAutoBurnOnCopy
    case watchClipboard
    case watchScreenshots
    case stripMarkdownOnDefaultCopy
    case sound
    case edgeEnabled
    case topGlide
    case livePreview
    case syncEnabled
    case outboundSyncEnabled
    case remoteAutoWriteClipboard
    case syncImages
    case syncScreenshots
    case pinSyncCommon
    case pinSyncSecrets
    case maskSecrets
    case hideFromScreenCapture
    case syncSecrets
    case loadFavicons
    case showPlaintextOTPInToast
    case flashOnLocalText
    case flashOnLocalImage
    case flashOnRemoteArrival
    case reduceAllMotion
    case stickyBurnAnimationEnabled
    case trayMicroAnimationsEnabled
}

/// One searchable Settings entry, optionally carrying a Tesla-style per-item blue-dot badge.
struct SettingsSearchItem: Identifiable, Equatable {
    let id: String
    let tab: SettingsTab
    let title: String
    let subtitle: String
    let keywords: String
    let toggleKey: SettingsToggleKey?
    /// True when this setting belongs to Advanced mode (still searchable from Basic mode).
    let isAdvanced: Bool
    /// Unique, immutable badge ID persisted individually in `seenUpdateBadges`.
    /// Adding a new badgeID in a future build lights up only the new item + any previously unread items.
    let badgeID: String?
    /// Short label on the blue pill: e.g. "必看" (first-install essentials) or "新" (release update).
    let badgeLabel: String?
    let changeNote: String?

    init(
        id: String,
        tab: SettingsTab,
        title: String,
        subtitle: String,
        keywords: String,
        toggleKey: SettingsToggleKey? = nil,
        isAdvanced: Bool = false,
        badgeID: String? = nil,
        badgeLabel: String? = nil,
        changeNote: String? = nil
    ) {
        self.id = id
        self.tab = tab
        self.title = title
        self.subtitle = subtitle
        self.keywords = keywords
        self.toggleKey = toggleKey
        self.isAdvanced = isAdvanced
        self.badgeID = badgeID
        self.badgeLabel = badgeLabel
        self.changeNote = changeNote
    }
}

/// Declarative catalog powering Settings search (with direct 1-click toggles),
/// Basic vs Advanced progressive disclosure, and per-item persistent blue-dot guidance.
enum SettingsCatalog {
    enum BadgeID {
        // First-install must-know essentials
        static let onboardShortcut = "onboard.shortcut"
        static let onboardEdgeTrigger = "onboard.edge_trigger"
        static let onboardCaptureGuard = "onboard.capture_guard"
        static let onboardSyncSecrets = "onboard.sync_secrets"
        // Build 9 release updates
        static let syncScreenshotsDefault = "b9.sync_screenshots_default"
        static let lanLightningStatus = "b9.lan_lightning_status"
    }

    static var entries: [SettingsSearchItem] { [
        // 通用
        SettingsSearchItem(
            id: "general.launchAtLogin",
            tab: .general,
            title: L10n.tr("登录时启动 PolaClip"),
            subtitle: L10n.tr("开机登录 macOS 后自动在后台运行"),
            keywords: "开机 启动 登录 自动 launch login startup",
            toggleKey: .launchAtLogin
        ),
        SettingsSearchItem(
            id: "general.hideMenuBarIcon",
            tab: .general,
            title: L10n.tr("隐藏菜单栏图标"),
            subtitle: L10n.tr("隐藏顶部状态栏图标，可随时从暗盒右上角 ⚙ 或聚焦搜索打开设置"),
            keywords: "菜单栏 状态栏 图标 隐藏 menubar status icon hide",
            toggleKey: .hideMenuBarIcon
        ),
        SettingsSearchItem(
            id: "general.shortcut",
            tab: .general,
            title: L10n.tr("打开抽屉全局快捷键"),
            subtitle: L10n.tr("默认 ⌃⌥P 随时呼出或收起暗盒，可按习惯自定义"),
            keywords: "快捷键 热键 键盘 shortcut hotkey",
            toggleKey: nil,
            badgeID: BadgeID.onboardShortcut,
            badgeLabel: L10n.tr("必看"),
            changeNote: L10n.tr("随时按 ⌃⌥P 一键呼出或收起暗盒，也可点击「更改」自定义快捷键。")
        ),
        SettingsSearchItem(
            id: "general.watchClipboard",
            tab: .general,
            title: L10n.tr("记录剪贴板"),
            subtitle: L10n.tr("自动收集本机复制的文字与图片进入暗盒"),
            keywords: "剪贴板 监听 收集 记录 clipboard watch",
            toggleKey: .watchClipboard
        ),
        SettingsSearchItem(
            id: "general.clearRecent",
            tab: .general,
            title: L10n.tr("清空最近记录"),
            subtitle: L10n.tr("一键清空本机「最近」临时记录，不影响常驻「常用」与「密钥」分组"),
            keywords: "清空 清除 删除 历史 最近 clear delete recent",
            toggleKey: nil
        ),
        SettingsSearchItem(
            id: "general.stickyAutoBurn",
            tab: .general,
            title: L10n.tr("桌面便利贴复制后自动阅后即焚（多行逐行焚毁）"),
            subtitle: L10n.tr("开启后多行便利贴复制一行焚毁一行，全部复制完销毁整张；关闭时需手动点 🔥 销毁"),
            keywords: "便利贴 置顶 阅后即焚 自动消失 sticky pin burn",
            toggleKey: .stickyAutoBurnOnCopy
        ),
        SettingsSearchItem(
            id: "general.watchScreenshots",
            tab: .general,
            title: L10n.tr("收集新截图（系统截图文件夹）"),
            subtitle: L10n.tr("监听 macOS 截图保存目录，新截图自动进暗盒"),
            keywords: "截图 文件夹 桌面 收集 screenshot folder",
            toggleKey: .watchScreenshots
        ),
        SettingsSearchItem(
            id: "general.stripMarkdown",
            tab: .general,
            title: L10n.tr("复制 Markdown 文本时默认去除标记"),
            subtitle: L10n.tr("点按卡片复制纯文本，右键仍可随时复制原文"),
            keywords: "markdown md 纯文本 去除标记 格式 复制",
            toggleKey: .stripMarkdownOnDefaultCopy
        ),
        SettingsSearchItem(
            id: "general.sound",
            tab: .general,
            title: L10n.tr("触发时播放轻提示音"),
            subtitle: L10n.tr("控制截图、复制和暗盒触发等应用内声音"),
            keywords: "声音 音效 提示音 静音 sound audio",
            toggleKey: .sound
        ),

        SettingsSearchItem(
            id: "feedback.shutterSoundStyle",
            tab: .edge,
            title: L10n.tr("截图快门声"),
            subtitle: L10n.tr("独立选择并试听徕卡、拍立得、系统轻响或静音"),
            keywords: "声效主题 音效 快门 徕卡 拍立得 截屏 截图 声音 shutter sound theme"
        ),
        SettingsSearchItem(
            id: "feedback.copySoundStyle",
            tab: .edge,
            title: L10n.tr("复制内容声"),
            subtitle: L10n.tr("独立选择并试听纸笔、印章、系统轻响或静音"),
            keywords: "声效主题 音效 复制 纸笔 盖章 声音 copy sound theme"
        ),
        SettingsSearchItem(
            id: "appearance.screenshotAnimationStyle",
            tab: .edge,
            title: L10n.tr("截屏出片动效"),
            subtitle: ScreenshotAnimationStyle.detail,
            keywords: "灵动岛收片 快门拍照动效 截图 动效 拍立得 镜头 关闭 dynamic island shutter animation off"
        ),
        SettingsSearchItem(
            id: "motion.reduceAll",
            tab: .edge,
            title: L10n.tr("关闭全部视觉动效（极简无动画模式）"),
            subtitle: L10n.tr("一键关闭拍照快门、便利贴火焰燃烧、相纸显影与顶边流光等装饰动效"),
            keywords: "关闭动效 减弱动画 极简 无动画 燃烧 拍照 显影 reduce motion animation off",
            toggleKey: .reduceAllMotion
        ),
        SettingsSearchItem(
            id: "motion.stickyBurnAnimation",
            tab: .edge,
            title: L10n.tr("便利贴火焰燃烧动效"),
            subtitle: L10n.tr("关闭后保留阅后即焚与销毁功能，但改为干净的极简淡出消失，不再冒火飘灰"),
            keywords: "便利贴 火焰 燃烧 灰烬 阅后即焚 动效 关闭 sticky burn fire animation",
            toggleKey: .stickyBurnAnimationEnabled
        ),
        SettingsSearchItem(
            id: "motion.trayMicroAnimations",
            tab: .edge,
            title: L10n.tr("拍立得显影与镜头微动效"),
            subtitle: L10n.tr("控制新卡片相纸白雾显影、暗盒闪光灯脉冲、6 叶光圈开合与卡片入场弹性动画"),
            keywords: "显影 光圈 闪光灯 弹跳 微动效 拍立得 developing iris flash animation",
            toggleKey: .trayMicroAnimationsEnabled
        ),
        SettingsSearchItem(
            id: "appearance.accentTheme",
            tab: .edge,
            title: L10n.tr("主题色"),
            subtitle: L10n.tr("徕卡橙、光学钴蓝、胶片森绿、暗房琥珀、徕卡酒红、极简石墨"),
            keywords: "主题色 配色 徕卡橙 蓝色 绿色 琥珀 酒红 石墨 theme accent color"
        ),
        SettingsSearchItem(
            id: "appearance.highContrast",
            tab: .edge,
            title: L10n.tr("高对比度增强"),
            subtitle: L10n.tr("增强卡片、悬浮预览、暗盒和设置行的边框与次级文字对比度"),
            keywords: "高对比度 contrast border ink card preview settings"
        ),

        // 触发区域
        SettingsSearchItem(
            id: "edge.enabled",
            tab: .edge,
            title: L10n.tr("屏幕边缘触发（顶边 / 侧边）"),
            subtitle: L10n.tr("鼠标触碰屏幕顶边或侧边自动滑出暗盒，可在迷你屏切换位置"),
            keywords: "边缘 触发 顶边 侧边 悬停 呼出 edge trigger hover",
            toggleKey: .edgeEnabled,
            badgeID: BadgeID.onboardEdgeTrigger,
            badgeLabel: L10n.tr("必看"),
            changeNote: L10n.tr("鼠标轻触屏幕顶边或侧边即可滑出暗盒，点迷你屏可随时切换位置。")
        ),
        SettingsSearchItem(
            id: "edge.topGlide",
            tab: .edge,
            title: L10n.tr("顶边顺滑展开"),
            subtitle: L10n.tr("顶部暗盒平滑滑落，支持刘海屏与外接屏微光条调校"),
            keywords: "顶边 刘海 微光 展开 动画 glide notch glow",
            toggleKey: .topGlide,
            isAdvanced: true
        ),
        SettingsSearchItem(
            id: "edge.livePreview",
            tab: .edge,
            title: L10n.tr("触发区域实时联调预览"),
            subtitle: L10n.tr("调整滑块时在屏幕边缘同步显示真实触发条与暗盒"),
            keywords: "预览 联调 滑块 宽度 长度 preview",
            toggleKey: .livePreview,
            isAdvanced: true
        ),

        // 跨设备同步
        SettingsSearchItem(
            id: "sync.enabled",
            tab: .sync,
            title: L10n.tr("开启跨设备同步"),
            subtitle: L10n.tr("端到端加密（E2EE）+ 局域网直连同步总开关"),
            keywords: "跨设备 同步 总开关 e2ee sync",
            toggleKey: .syncEnabled
        ),
        SettingsSearchItem(
            id: "sync.outbound",
            tab: .sync,
            title: L10n.tr("将本机复制同步到其他设备"),
            subtitle: L10n.tr("关闭后本机仅接收，不主动外发剪贴内容"),
            keywords: "外发 发送 推送 同步 outbound push",
            toggleKey: .outboundSyncEnabled
        ),
        SettingsSearchItem(
            id: "sync.remoteAutoWrite",
            tab: .sync,
            title: L10n.tr("远端内容自动写入本机剪贴板"),
            subtitle: L10n.tr("默认关闭：远端内容先落入暗盒，不覆盖本机当前剪贴板"),
            keywords: "远端 自动写入 覆盖 剪贴板 nonclobber remote clipboard",
            toggleKey: .remoteAutoWriteClipboard,
            isAdvanced: true
        ),
        SettingsSearchItem(
            id: "sync.images",
            tab: .sync,
            title: L10n.tr("同步图片"),
            subtitle: L10n.tr("允许跨设备收发图片与剪贴板截图"),
            keywords: "图片 照片 同步 image photo png",
            toggleKey: .syncImages
        ),
        SettingsSearchItem(
            id: "sync.screenshots",
            tab: .sync,
            title: L10n.tr("自动同步本机截图到其他设备"),
            subtitle: L10n.tr("电脑端默认开启：本机新截图自动加密同步到其他设备，可随时关闭"),
            keywords: "截图 自动同步 图片 screenshot sync 默认",
            toggleKey: .syncScreenshots,
            badgeID: BadgeID.syncScreenshotsDefault,
            badgeLabel: L10n.tr("新"),
            changeNote: L10n.tr("电脑端现已默认开启截图自动同步，如不需要可随时直接关闭。")
        ),
        SettingsSearchItem(
            id: "sync.deviceStatus",
            tab: .sync,
            title: L10n.tr("设备在线状态与四态图标（⚡ 闪电标）"),
            subtitle: L10n.tr("局域网高速直连显示绿色闪电 ⚡，E2EE 为绿点，异常为黄点，离线为灰点"),
            keywords: "闪电 局域网 状态 图标 绿点 黄点 离线 设备 lan lightning status",
            toggleKey: nil,
            badgeID: BadgeID.lanLightningStatus,
            badgeLabel: L10n.tr("新"),
            changeNote: L10n.tr("同局域网设备现以绿色闪电 ⚡ 标识，版本过低或连接异常以黄点提示。")
        ),
        SettingsSearchItem(
            id: "sync.tempSession",
            tab: .sync,
            title: L10n.tr("临时互联（临时会话邀请）"),
            subtitle: L10n.tr("不拆散永久同步组，通过 6 位邀请码或二维码开启纯内存端到端临时互传房间"),
            keywords: "临时 互联 会话 邀请 房间 协作 6位码 二维码 temp session invite",
            toggleKey: nil
        ),

        // 收藏分组
        SettingsSearchItem(
            id: "pinboard.syncCommon",
            tab: .pinboard,
            title: L10n.tr("跨设备同步常用与自定义收藏分组"),
            subtitle: L10n.tr("已配对设备间自动加密同步常驻条目"),
            keywords: "收藏 常驻 分组 同步 pinboard pin",
            toggleKey: .pinSyncCommon
        ),
        SettingsSearchItem(
            id: "pinboard.syncSecrets",
            tab: .pinboard,
            title: L10n.tr("同步「密钥」分组条目"),
            subtitle: L10n.tr("默认关闭：仅向同样开启此选项的设备同步密钥常驻库"),
            keywords: "密钥 密码 常驻 同步 secret pin vault",
            toggleKey: .pinSyncSecrets,
            isAdvanced: true
        ),

        // 隐私与提示
        SettingsSearchItem(
            id: "privacy.hideCapture",
            tab: .privacy,
            title: L10n.tr("防投屏 / 防录屏隐藏窗口"),
            subtitle: L10n.tr("会议共享屏幕或录屏时隐藏暗盒与设置窗口（使用 UU/ToDesk 等远控时请关闭）"),
            keywords: "防投屏 录屏 隐身 共享屏幕 远控 screen capture sharing",
            toggleKey: .hideFromScreenCapture,
            badgeID: BadgeID.onboardCaptureGuard,
            badgeLabel: L10n.tr("必看"),
            changeNote: L10n.tr("会议共享屏幕时自动保护隐私；若使用 UU 远程 / ToDesk 等远控软件请关闭此项。")
        ),
        SettingsSearchItem(
            id: "privacy.maskSecrets",
            tab: .privacy,
            title: L10n.tr("暗盒中自动遮罩密钥与密码"),
            subtitle: L10n.tr("检测为 API Key / 密码的卡片默认以 35mm 底片避光收卷，下拉显影"),
            keywords: "遮罩 密钥 密码 隐私 胶卷 mask secret password",
            toggleKey: .maskSecrets
        ),
        SettingsSearchItem(
            id: "privacy.syncSecrets",
            tab: .privacy,
            title: L10n.tr("允许跨设备同步密钥 / Token 内容"),
            subtitle: L10n.tr("默认关闭：识别为敏感密钥的剪贴板条目仅留在本机"),
            keywords: "密钥 token 密码 跨设备 同步 隐私 secret",
            toggleKey: .syncSecrets,
            badgeID: BadgeID.onboardSyncSecrets,
            badgeLabel: L10n.tr("必看"),
            changeNote: L10n.tr("识别为密码/密钥的内容默认仅留在本机且避光保护，如需跨设备同步可在此开启。")
        ),
        SettingsSearchItem(
            id: "privacy.loadFavicons",
            tab: .privacy,
            title: L10n.tr("加载链接卡片网站图标（Favicon）"),
            subtitle: L10n.tr("默认关闭：展开暗盒时不主动请求外部网站图标"),
            keywords: "图标 网站 链接 favicon url 隐私",
            toggleKey: .loadFavicons,
            isAdvanced: true
        ),
        SettingsSearchItem(
            id: "privacy.otpPlaintext",
            tab: .privacy,
            title: L10n.tr("提示胶囊中显示明文验证码"),
            subtitle: L10n.tr("默认关闭：避免旁人看到屏幕上的验证码数字"),
            keywords: "验证码 otp 胶囊 明文 隐私 toast",
            toggleKey: .showPlaintextOTPInToast,
            isAdvanced: true
        ),
        SettingsSearchItem(
            id: "privacy.flashLocalText",
            tab: .privacy,
            title: L10n.tr("本机复制文字时顶边轻闪"),
            subtitle: L10n.tr("默认关闭，保持日常写作打字零打扰"),
            keywords: "微光 轻闪 呼吸 文字 提示 flash glow text",
            toggleKey: .flashOnLocalText,
            isAdvanced: true
        ),
        SettingsSearchItem(
            id: "privacy.flashLocalImage",
            tab: .privacy,
            title: L10n.tr("本机截图 / 复制图片时顶边轻闪"),
            subtitle: L10n.tr("默认开启：屏幕顶边轻柔呼吸暖朱红光带"),
            keywords: "微光 轻闪 呼吸 截图 图片 提示 flash glow image",
            toggleKey: .flashOnLocalImage,
            isAdvanced: true
        ),
        SettingsSearchItem(
            id: "privacy.flashRemote",
            tab: .privacy,
            title: L10n.tr("远端同步到达时顶边轻闪"),
            subtitle: L10n.tr("默认开启：静默到达提示，不弹出暗盒打断焦点"),
            keywords: "微光 轻闪 呼吸 远端 到达 提示 flash glow remote",
            toggleKey: .flashOnRemoteArrival,
            isAdvanced: true
        ),
    ] }

    /// All currently active update/onboarding badge entries (in display order).
    static var badgedEntries: [SettingsSearchItem] {
        entries.filter { $0.badgeID != nil }
    }

    static var allBadgeIDs: [String] {
        badgedEntries.compactMap(\.badgeID)
    }

    static func badgeIDs(for tab: SettingsTab) -> [String] {
        badgedEntries.filter { $0.tab == tab }.compactMap(\.badgeID)
    }

    static func unreadEntries(seen: Set<String>, tab: SettingsTab? = nil) -> [SettingsSearchItem] {
        badgedEntries.filter { item in
            guard let bid = item.badgeID, !seen.contains(bid) else { return false }
            if let tab { return item.tab == tab }
            return true
        }
    }

    static func hasUnread(seen: Set<String>, tab: SettingsTab? = nil) -> Bool {
        !unreadEntries(seen: seen, tab: tab).isEmpty
    }

    static func isUnread(_ badgeID: String?, seen: Set<String>) -> Bool {
        guard let badgeID, !badgeID.isEmpty else { return false }
        return !seen.contains(badgeID)
    }

    /// Multi-token case-insensitive substring search across ALL settings (Basic + Advanced).
    static func search(_ rawQuery: String) -> [SettingsSearchItem] {
        let tokens = rawQuery
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
        guard !tokens.isEmpty else { return [] }
        return entries.filter { item in
            let haystack = [
                item.title,
                item.subtitle,
                item.keywords,
                item.tab.title,
                item.changeNote ?? ""
            ].joined(separator: " ").lowercased()
            return tokens.allSatisfy { haystack.contains($0) }
        }
    }
}
