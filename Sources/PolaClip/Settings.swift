import AppKit
import Carbon
import Combine
import CryptoKit
import ServiceManagement
import SwiftUI

enum AccentTheme: String, CaseIterable, Identifiable, Hashable {
    case leicaOrange
    case cobaltBlue
    case forestFilm
    case amberGold
    case burgundyRed
    case graphiteInk

    var id: String { rawValue }

    var baseHex: UInt32 {
        switch self {
        case .leicaOrange: return 0xFF5A36
        case .cobaltBlue: return 0x2F7CF6
        case .forestFilm: return 0x1E9E63
        case .amberGold: return 0xD98218
        case .burgundyRed: return 0xC93852
        case .graphiteInk: return 0x3F4652
        }
    }

    var displayName: String {
        switch self {
        case .leicaOrange: return L10n.tr("徕卡橙")
        case .cobaltBlue: return L10n.tr("光学钴蓝")
        case .forestFilm: return L10n.tr("胶片森绿")
        case .amberGold: return L10n.tr("暗房琥珀")
        case .burgundyRed: return L10n.tr("徕卡酒红")
        case .graphiteInk: return L10n.tr("极简石墨")
        }
    }

    func color(for scheme: ColorScheme) -> Color {
        let hex: UInt32 = self == .graphiteInk && scheme == .dark ? 0xC2C8D4 : baseHex
        return Color(.sRGB,
                     red: Double((hex >> 16) & 0xFF) / 255,
                     green: Double((hex >> 8) & 0xFF) / 255,
                     blue: Double(hex & 0xFF) / 255,
                     opacity: 1)
    }

    func nsColor(for scheme: NSAppearance.Name? = nil) -> NSColor {
        let dark = scheme == .darkAqua || scheme == .vibrantDark
        let hex: UInt32 = self == .graphiteInk && dark ? 0xC2C8D4 : baseHex
        return NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                       green: CGFloat((hex >> 8) & 0xFF) / 255,
                       blue: CGFloat(hex & 0xFF) / 255,
                       alpha: 1)
    }

    func onAccentForeground(for scheme: ColorScheme) -> Color {
        if self == .graphiteInk {
            return scheme == .dark ? Color(.sRGB, red: 0x16 / 255, green: 0x18 / 255, blue: 0x1C / 255)
                                  : .white
        }
        switch self {
        case .amberGold: return Color(.sRGB, red: 0.12, green: 0.08, blue: 0.03)
        default: return .white
        }
    }

    var shutterGradientColors: [NSColor] {
        let values: [UInt32]
        switch self {
        case .leicaOrange: values = [0xFF987D, 0xFF5A36, 0xD93618]
        case .cobaltBlue: values = [0x8DB6FF, 0x2F7CF6, 0x1553C7]
        case .forestFilm: values = [0x7AD6A8, 0x1E9E63, 0x0F6D43]
        case .amberGold: values = [0xFFC66E, 0xD98218, 0x9D5608]
        case .burgundyRed: values = [0xF18A9A, 0xC93852, 0x8F2037]
        case .graphiteInk: values = [0xE5E8EE, 0x3F4652, 0x202631]
        }
        return values.map {
            NSColor(srgbRed: CGFloat(($0 >> 16) & 0xFF) / 255,
                    green: CGFloat(($0 >> 8) & 0xFF) / 255,
                    blue: CGFloat($0 & 0xFF) / 255,
                    alpha: 1)
        }
    }
}

enum ScreenshotAnimationStyle: String, CaseIterable, Identifiable {
    case dynamicIsland, ghostLens, off

    var id: Self { self }
    var title: String {
        switch self {
        case .dynamicIsland: return L10n.tr("灵动岛收片")
        case .ghostLens: return L10n.tr("快门拍照动效")
        case .off: return L10n.tr("关闭动效")
        }
    }

    static var detail: String { L10n.tr("未锁钉时：「灵动岛收片」会自动识别鼠标所在屏幕——有刘海或灵动岛时沿两侧展开，普通显示器则收紧为顶部精致小长条；「快门拍照动效」按真实暗盒比例覆盖原位。") }
}

/// 图片卡片的相纸画框风格（参考徕卡画廊、暗房胶片、经典拍立得与柔彩相纸）。
enum PhotoPaperStyle: String, CaseIterable, Identifiable, Hashable {
    case leicaWhite
    case darkroomFilm
    case vintagePolaroid
    case pastelDream

    static let `default`: PhotoPaperStyle = .leicaWhite
    var id: String { rawValue }

    var title: String {
        switch self {
        case .leicaWhite: return L10n.tr("徕卡画廊白")
        case .darkroomFilm: return L10n.tr("暗房胶片黑")
        case .vintagePolaroid: return L10n.tr("复古拍立得")
        case .pastelDream: return L10n.tr("柔彩相纸")
        }
    }

    var subtitle: String {
        switch self {
        case .leicaWhite: return L10n.tr("纯白装裱 · 红标竖线")
        case .darkroomFilm: return L10n.tr("哑光炭黑 · 胶片微孔")
        case .vintagePolaroid: return L10n.tr("暖象牙纸 · 经典留白")
        case .pastelDream: return L10n.tr("轻透淡虹 · 彩边相纸")
        }
    }
}

/// Every user preference, in the PolaClip preferences domain only.
@MainActor
final class PolaSettings: ObservableObject {
    static let defaultLoadFavicons = false
    /// Desktop default ON (Mac & Windows): local screenshots auto-sync unless user toggles off.
    static let defaultSyncScreenshots = true

    static let shared = PolaSettings()

    private let d: UserDefaults
    private let loadNotSecretKey: () throws -> SymmetricKey
    private var notSecretKey: SymmetricKey?

    enum K {
        static let side = "edge.side"
        static let placement = "edge.placement"
        static let topCenter = "edge.topCenter"
        static let topWidth = "edge.topWidth"
        /// v2: one continuous 0.05…0.60 s dwell shared by top and side hover
        /// (the old 3-choice top dwell key is retired).
        static let hoverDwell = "edge.hoverDwellDelay"
        static let sideTrigger = "edge.sideTriggerBehavior"
        static let topGlide = "edge.topGlide"
        static let topGlowStyle = "edge.topGlowStyle"
        static let notchWingLength = "edge.glow.notchWingLength"
        static let externalBarLength = "edge.glow.externalBarLength"
        static let glowLineWidth = "edge.glow.lineWidth"
        static let livePreview = "settings.livePreview"
        static let trayWidthRatio = "tray.widthRatio"
        static let cardSize = "tray.cardSize"
        static let trayGripSide = "tray.gripSide"
        static let photoPaperStyle = "tray.photoPaperStyle"
        static let center = "edge.verticalCenter"
        static let length = "edge.handleLength"
        static let hitWidth = "edge.hitWidth"
        static let pull = "edge.pullDistance"
        static let excludeInner = "edge.excludeInnerEdges"
        static let edgeEnabled = "edge.enabled"
        static let remoteAutoWrite = "sync.remoteAutoWriteClipboard"
        static let outboundSync = "sync.outboundEnabled"
        static let watchClipboard = "clip.watchClipboard"
        static let watchScreenshots = "clip.watchScreenshots"
        static let historyLimit = "clip.historyLimit"
        static let cacheRetentionDays = "cache.retentionDays"
        static let stripMarkdown = "clip.stripMarkdownOnDefaultCopy"
        static let maskSecrets = "privacy.maskSecrets"
        static let notSecretHashes = "privacy.notSecretHashes"
        static let notSecretTags = "privacy.notSecretTags"
        static let forcedSecretTags = "privacy.forcedSecretTags"
        static let hideFromScreenCapture = ScreenCaptureProtection.defaultsKey
        static let syncSecrets = "privacy.syncSecrets"
        /// PinSync v1 (§18.10): 常用分组同步 default on, 密钥分组同步
        /// default off and opt-in per device, retention per §18.13.
        static let pinSyncCommon = "pin.syncCommon"
        static let pinSyncSecrets = "pin.syncSecrets"
        static let pinRetention = Pinboard.RetentionPolicy.defaultsKey
        static let loadFavicons = "privacy.loadFavicons"
        static let syncScreenshots = "sync.syncScreenshots"
        static let excludedApps = "privacy.excludedApps"
        static let syncFeedbackMode = "privacy.syncFeedbackMode"
        static let showPlaintextOTP = "privacy.showPlaintextOTPInToast"
        static let secretRevealSeconds = "privacy.secretRevealSeconds"
        static let flashOnLocalText = "feedback.flashOnLocalText"
        static let flashOnLocalImage = "feedback.flashOnLocalImage"
        static let flashOnRemoteArrival = "feedback.flashOnRemoteArrival"
        static let feedbackScreenScope = "feedback.screenScope"
        static let blockedDevices = "groups.blockedDevices"
        static let deviceAliases = "groups.deviceAliases"
        static let sound = "feedback.sound"
        static let mutePolaShutterOnSystemScreenshot = "feedback.mutePolaShutterOnSystemScreenshot"
        static let shutterSoundStyle = "feedback.shutterSoundStyle"
        static let copySoundStyle = "feedback.copySoundStyle"
        static let screenshotAnimationStyle = "appearance.screenshotAnimationStyle"
        static let shutterShowcaseSeen = "appearance.shutterShowcaseSeen"
        static let reduceAllMotion = "motion.reduceAll"
        static let stickyBurnAnimation = "motion.stickyBurnAnimation"
        static let trayMicroAnimations = "motion.trayMicroAnimations"
        static let accentTheme = "appearance.accentTheme"
        static let highContrast = "appearance.highContrast"
        static let hideMenuBarIcon = "ui.hideMenuBarIcon"
        static let stickyAutoBurnOnCopy = "ui.stickyAutoBurnOnCopy"
        static let onboardingDone = "onboarding.done"
        static let starterCardsSeeded = "onboarding.starterCardsSeeded"
        static let lastSeenGuideBuild = "guide.lastSeenBuild"
        static let shortcutCode = "shortcut.keyCode"
        static let shortcutMods = "shortcut.modifiers"
        static let shortcutKey = "shortcut.key"
        static let quickOpenBinding = "trigger.quickOpenBinding"
        static let screenshotBinding = "trigger.screenshotBinding"
        static let enabledScreenCorners = "trigger.enabledScreenCorners"
        static let bottomEdgeEnabled = "trigger.bottomEdgeEnabled"
        static let seenUpdateBadges = "settings.seenUpdateBadges"
        static let advancedSettingsMode = "settings.advancedMode"
        static let acceptedPublicRelayTerms = "sync.acceptedPublicRelayTerms"
        static let appearance = "ui.appearance"
        static let appLanguage = L10n.defaultsKey
        static let autoDownloadUpdates = "updater.autoDownloadUpdates"
    }

    // Edge trigger
    @Published var edgeEnabled: Bool { didSet { d.set(edgeEnabled, forKey: K.edgeEnabled) } }
    /// Top-centre film tray (default) or the side zipper drawer.
    @Published var placement: TriggerPlacement { didSet { d.set(placement.rawValue, forKey: K.placement) } }
    @Published var topCenter: Double { didSet { d.set(topCenter, forKey: K.topCenter) } }
    @Published var topWidth: Double { didSet { d.set(topWidth, forKey: K.topWidth) } }
    /// 停留时长 (0.05…0.60 s, default 0.16 s), shared by the top-centre zone
    /// and the side-edge hover mode.
    @Published var hoverDwellDelay: Double {
        didSet {
            // Assigning inside didSet does not re-enter the observer.
            let c = HoverDwell.clamp(hoverDwellDelay)
            if c != hoverDwellDelay { hoverDwellDelay = c }
            d.set(c, forKey: K.hoverDwell)
        }
    }
    /// 侧边触发方式: zipper pull (default) or plain hover. Side placements only.
    @Published var sideTriggerBehavior: SideTriggerBehavior { didSet { d.set(sideTriggerBehavior.rawValue, forKey: K.sideTrigger) } }
    @Published var topGlide: Bool { didSet { d.set(topGlide, forKey: K.topGlide) } }
    /// 顶部发光形态: 自动 (per screen) / 经典刘海 / 灵动岛 / 顶部光条.
    @Published var topGlowStyle: TopGlowStyle { didSet { d.set(topGlowStyle.rawValue, forKey: K.topGlowStyle) } }
    /// 刘海两翼长度 (0…80 pt, default 14): 0 = pure U, 14 = subtle lip, 80 = full wings.
    @Published var notchWingLength: Double {
        didSet {
            let c = TopGlowTuning.clamp(notchWingLength, TopGlowTuning.wingRange)
            if c != notchWingLength { notchWingLength = c }
            d.set(c, forKey: K.notchWingLength)
        }
    }
    /// 外接屏光条长度 (80…360 pt, default 148): the bar on non-notch screens / 顶部光条.
    @Published var externalBarLength: Double {
        didSet {
            let c = TopGlowTuning.clamp(externalBarLength, TopGlowTuning.barRange)
            if c != externalBarLength { externalBarLength = c }
            d.set(c, forKey: K.externalBarLength)
        }
    }
    /// 光带粗细 (1.5…4.5 pt, default 2.2): the contour stroke; bloom = 4.5 × it.
    @Published var glowLineWidth: Double {
        didSet {
            let c = TopGlowTuning.clamp(glowLineWidth, TopGlowTuning.lineWidthRange)
            if c != glowLineWidth { glowLineWidth = c }
            d.set(c, forKey: K.glowLineWidth)
        }
    }
    /// 实时联调预览: while 触发区域 is open, light the real control bar and
    /// open the real tray / drawer beside Settings.
    @Published var livePreview: Bool { didSet { d.set(livePreview, forKey: K.livePreview) } }
    /// 暗盒宽度: the top tray's width as a share of the active screen (0.45…0.94).
    @Published var trayWidthRatio: Double { didSet { d.set(trayWidthRatio, forKey: K.trayWidthRatio) } }
    /// 卡片尺寸: 小 / 中 / 大 prints in the top tray.
    @Published var cardSize: CardSizePreset { didSet { d.set(cardSize.rawValue, forKey: K.cardSize) } }
    /// 暗盒功能栏位置: 左侧（默认 · 贴近首卡 & 呼应设置左侧栏）或右侧（经典）。
    @Published var trayGripSide: TrayGripSide { didSet { d.set(trayGripSide.rawValue, forKey: K.trayGripSide) } }
    /// 图片卡片的相纸画框风格（徕卡画廊白 / 暗房胶片黑 / 复古拍立得 / 柔彩相纸）。
    @Published var photoPaperStyle: PhotoPaperStyle { didSet { d.set(photoPaperStyle.rawValue, forKey: K.photoPaperStyle) } }
    @Published var side: EdgeSideSetting { didSet { d.set(side.rawValue, forKey: K.side) } }
    @Published var verticalCenter: Double { didSet { d.set(verticalCenter, forKey: K.center) } }
    @Published var handleLength: Double { didSet { d.set(handleLength, forKey: K.length) } }
    @Published var hitWidth: Double { didSet { d.set(hitWidth, forKey: K.hitWidth) } }
    @Published var pullDistance: Double { didSet { d.set(pullDistance, forKey: K.pull) } }
    @Published var excludeInnerEdges: Bool { didSet { d.set(excludeInnerEdges, forKey: K.excludeInner) } }

    // Clipboard
    /// Off by default: remote clips land in the drawer without overwriting
    /// this Mac's clipboard, so two machines never fight over it.
    @Published var remoteAutoWriteClipboard: Bool { didSet { d.set(remoteAutoWriteClipboard, forKey: K.remoteAutoWrite) } }
    /// On by default: local clipboard changes sync out to paired devices.
    /// Turn off to keep this Mac's copies local-only while still receiving remote clips.
    @Published var outboundSyncEnabled: Bool { didSet { d.set(outboundSyncEnabled, forKey: K.outboundSync) } }
    @Published var watchClipboard: Bool { didSet { d.set(watchClipboard, forKey: K.watchClipboard) } }
    @Published var watchScreenshots: Bool { didSet { d.set(watchScreenshots, forKey: K.watchScreenshots) } }
    /// Off by default: a left click copies text exactly as it was copied.
    @Published var stripMarkdownOnDefaultCopy: Bool { didSet { d.set(stripMarkdownOnDefaultCopy, forKey: K.stripMarkdown) } }
    @Published var historyLimit: Int {
        didSet {
            let c = HistoryLimit.clamp(historyLimit)
            if c != historyLimit { historyLimit = c }
            d.set(c, forKey: K.historyLimit)
            ClipStore.shared.limit = c
        }
    }
    /// Ephemeral temporary cache retention in days (1 / 3 / 7 / 14 / 30; default 7).
    @Published var cacheRetentionDays: Int {
        didSet {
            let normalized = CacheRetentionOption.normalize(cacheRetentionDays)
            if normalized != cacheRetentionDays { cacheRetentionDays = normalized }
            d.set(normalized, forKey: K.cacheRetentionDays)
        }
    }

    // Privacy & groups
    @Published var maskSecrets: Bool { didSet { d.set(maskSecrets, forKey: K.maskSecrets) } }
    /// Device-local tags for text explicitly marked as "这不是密码", capped at 200.
    @Published var notSecretTags: [String] { didSet { d.set(notSecretTags, forKey: K.notSecretTags) } }
    /// Device-local tags for text explicitly marked as "标记为密文", capped at 200.
    @Published var forcedSecretTags: [String] { didSet { d.set(forcedSecretTags, forKey: K.forcedSecretTags) } }

    private func secretOverrideTag(_ text: String, domain: String) -> String? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        if notSecretKey == nil { notSecretKey = try? loadNotSecretKey() }
        guard let notSecretKey else { return nil }
        let message = Data((domain + "\n" + value).utf8)
        return V3.b64u(Data(HMAC<SHA256>.authenticationCode(for: message, using: notSecretKey)))
    }

    private func notSecretTag(_ text: String) -> String? {
        secretOverrideTag(text, domain: "POLACLIP-NOT-SECRET")
    }

    private func forcedSecretTag(_ text: String) -> String? {
        secretOverrideTag(text, domain: "POLACLIP-FORCED-SECRET")
    }

    func isNotSecret(_ text: String) -> Bool {
        guard !notSecretTags.isEmpty, let tag = notSecretTag(text) else { return false }
        return notSecretTags.contains(tag)
    }

    func isForcedSecret(_ text: String) -> Bool {
        guard !forcedSecretTags.isEmpty, let tag = forcedSecretTag(text) else { return false }
        return forcedSecretTags.contains(tag)
    }

    @discardableResult
    func markNotSecret(_ text: String) -> Bool {
        guard let tag = notSecretTag(text) else { return false }
        if let fTag = forcedSecretTag(text), forcedSecretTags.contains(fTag) {
            forcedSecretTags.removeAll { $0 == fTag }
        }
        guard !notSecretTags.contains(tag) else { return true }
        var next = notSecretTags
        next.append(tag)
        if next.count > 200 { next.removeFirst(next.count - 200) }
        notSecretTags = next
        return true
    }

    @discardableResult
    func markAsSecret(_ text: String) -> Bool {
        guard let tag = forcedSecretTag(text) else { return false }
        if let nTag = notSecretTag(text), notSecretTags.contains(nTag) {
            notSecretTags.removeAll { $0 == nTag }
        }
        guard !forcedSecretTags.contains(tag) else { return true }
        var next = forcedSecretTags
        next.append(tag)
        if next.count > 200 { next.removeFirst(next.count - 200) }
        forcedSecretTags = next
        return true
    }

    static func deviceNotSecretKey(directory: URL, backend: PinboardKeyBackend?) throws -> SymmetricKey {
        let url = directory.appendingPathComponent("not-secret.key")
        let fm = FileManager.default
        if fm.fileExists(atPath: url.path) {
            let key = try Data(contentsOf: url)
            guard key.count == 32 else { throw PinboardVault.VaultError.badKey }
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            if let backend, backend.read() == key || backend.store(key) {
                try fm.removeItem(at: url)
            }
            return SymmetricKey(data: key)
        }
        if let key = backend?.read(), key.count == 32 { return SymmetricKey(data: key) }
        let key = V3.random(32)
        if backend?.store(key) != true {
            try PinboardVault(directory: directory, keyBackend: nil).ensureDirectory()
            try PinboardVault.writeSecure(key, to: url)
        }
        return SymmetricKey(data: key)
    }
    /// 防投屏隐身 (default on): every PolaClip window is excluded from screen
    /// sharing / recording. Turn off when controlling this Mac through a
    /// remote desktop (Screen Sharing, UU, RustDesk), where excluded windows
    /// would be invisible to you too. The menu bar icon toggles it live.
    @Published var hideFromScreenCapture: Bool { didSet { d.set(hideFromScreenCapture, forKey: K.hideFromScreenCapture) } }
    @Published var syncSecrets: Bool { didSet { d.set(syncSecrets, forKey: K.syncSecrets) } }
    /// 常用分组同步 (PinSync scope "c"), default ON (§18.10).
    @Published var pinSyncCommon: Bool { didSet { d.set(pinSyncCommon, forKey: K.pinSyncCommon) } }
    /// 密钥分组同步 (PinSync scope "k"), default OFF, per-device opt-in.
    @Published var pinSyncSecrets: Bool { didSet { d.set(pinSyncSecrets, forKey: K.pinSyncSecrets) } }
    /// 保留策略 for the local pinboard vault (0 保留 / 1 启动清空 / 2 升级清空).
    @Published var pinRetention: Int { didSet { d.set(pinRetention, forKey: K.pinRetention) } }
    /// Off by default (A13): expanding the drawer must not ping an intranet host.
    @Published var loadFavicons: Bool { didSet { d.set(loadFavicons, forKey: K.loadFavicons) } }
    /// Desktop default ON: new screenshots auto-sync to paired devices; toggle off anytime in Settings.
    @Published var syncScreenshots: Bool { didSet { d.set(syncScreenshots, forKey: K.syncScreenshots) } }
    @Published var excludedApps: [String] { didSet { d.set(excludedApps, forKey: K.excludedApps) } }
    /// How arrivals are announced while the drawer stays closed (DESIGN_SPEC §5).
    /// Default: the discreet capsule. Never a thumbnail, never an excerpt.
    @Published var syncFeedbackMode: SyncFeedbackMode { didSet { d.set(syncFeedbackMode.rawValue, forKey: K.syncFeedbackMode) } }
    /// Off by default: the OTP capsule never shows the digits on screen.
    @Published var showPlaintextOTPInToast: Bool { didSet { d.set(showPlaintextOTPInToast, forKey: K.showPlaintextOTP) } }
    @Published var secretRevealSeconds: Int {
        didSet {
            let normalized = SecretRevealDuration.normalize(secretRevealSeconds)
            if normalized != secretRevealSeconds { secretRevealSeconds = normalized }
            d.set(normalized, forKey: K.secretRevealSeconds)
        }
    }
    /// 到达提示 triggers: 本机复制文字 (off) / 本机截图·复制图片 (on) / 远端同步到达 (on).
    @Published var flashOnLocalText: Bool { didSet { d.set(flashOnLocalText, forKey: K.flashOnLocalText) } }
    @Published var flashOnLocalImage: Bool { didSet { d.set(flashOnLocalImage, forKey: K.flashOnLocalImage) } }
    @Published var flashOnRemoteArrival: Bool { didSet { d.set(flashOnRemoteArrival, forKey: K.flashOnRemoteArrival) } }
    /// 提示显示在: the screen under the pointer (default) or every screen at once.
    @Published var feedbackScreenScope: FeedbackScreenScope { didSet { d.set(feedbackScreenScope.rawValue, forKey: K.feedbackScreenScope) } }
    @Published var blockedDevices: [String] { didSet { d.set(blockedDevices, forKey: K.blockedDevices) } }
    @Published var deviceAliases: [String: String] { didSet { d.set(deviceAliases, forKey: K.deviceAliases) } }

    @Published var sound: Bool {
        didSet {
            d.set(sound, forKey: K.sound)
            if !sound { SoundEngine.shared.stop() }
        }
    }
    @Published var shutterSoundStyle: ShutterSoundStyle { didSet { d.set(shutterSoundStyle.rawValue, forKey: K.shutterSoundStyle) } }
    /// Avoid double shutter sounds when the user takes a macOS system ⌘⇧4 / ⌘⇧3 screenshot
    /// (macOS already plays its system shutter sound; PolaClip's own shutter uses `screencapture -x` so it still plays Leica/Hasselblad).
    @Published var mutePolaShutterOnSystemScreenshot: Bool { didSet { d.set(mutePolaShutterOnSystemScreenshot, forKey: K.mutePolaShutterOnSystemScreenshot) } }
    @Published var copySoundStyle: CopySoundStyle { didSet { d.set(copySoundStyle.rawValue, forKey: K.copySoundStyle) } }
    @Published var screenshotAnimationStyle: ScreenshotAnimationStyle {
        didSet {
            d.set(screenshotAnimationStyle.rawValue, forKey: K.screenshotAnimationStyle)
            if !shutterShowcaseSeen { shutterShowcaseSeen = true }
        }
    }
    @Published var shutterShowcaseSeen: Bool {
        didSet { d.set(shutterShowcaseSeen, forKey: K.shutterShowcaseSeen) }
    }
    @Published var accentTheme: AccentTheme {
        didSet { d.set(accentTheme.rawValue, forKey: K.accentTheme) }
    }
    @Published var highContrastMode: Bool {
        didSet { d.set(highContrastMode, forKey: K.highContrast) }
    }
    @Published var hideMenuBarIcon: Bool { didSet { d.set(hideMenuBarIcon, forKey: K.hideMenuBarIcon) } }
    @Published var stickyAutoBurnOnCopy: Bool { didSet { d.set(stickyAutoBurnOnCopy, forKey: K.stickyAutoBurnOnCopy) } }
    @Published var onboardingDone: Bool { didSet { d.set(onboardingDone, forKey: K.onboardingDone) } }
    /// Ensures one-time interactive starter cards are seeded strictly once on a genuine fresh install.
    @Published var starterCardsSeeded: Bool { didSet { d.set(starterCardsSeeded, forKey: K.starterCardsSeeded) } }
    /// Highest build number for which the user has completed onboarding or dismissed What's New.
    @Published var lastSeenGuideBuild: Int { didSet { d.set(lastSeenGuideBuild, forKey: K.lastSeenGuideBuild) } }
    /// Acknowledged Tesla-style per-item blue-dot setting badge IDs (persisted individually across upgrades).
    @Published var seenUpdateBadges: Set<String> {
        didSet { d.set(Array(seenUpdateBadges).sorted(), forKey: K.seenUpdateBadges) }
    }
    /// Settings complexity tier: false = 常规/精简视图 (default), true = 高级设置 (all fine-tuning controls).
    @Published var advancedSettingsMode: Bool {
        didSet { d.set(advancedSettingsMode, forKey: K.advancedSettingsMode) }
    }
    /// Explicit consent to the built-in public demo relay's free-tier limits & terms.
    @Published var acceptedPublicRelayTerms: Bool {
        didSet { d.set(acceptedPublicRelayTerms, forKey: K.acceptedPublicRelayTerms) }
    }
    /// App-wide appearance override: 跟随系统 / 浅色 / 深色.
    @Published var appearance: AppAppearance {
        didSet {
            d.set(appearance.rawValue, forKey: K.appearance)
            if d === AppIdentity.defaults { applyAppearance() }
        }
    }
    /// App-wide UI language override: system / Simplified Chinese / English.
    /// Changing it republishes this settings object, so open SwiftUI surfaces refresh immediately.
    @Published var appLanguage: AppLanguage {
        didSet { d.set(appLanguage.rawValue, forKey: K.appLanguage) }
    }
    @Published var shortcut: Shortcut {
        didSet {
            d.set(shortcut.keyCode, forKey: K.shortcutCode)
            d.set(shortcut.modifiers, forKey: K.shortcutMods)
            d.set(shortcut.key, forKey: K.shortcutKey)
        }
    }
    /// Optional zero-travel trigger (double-tap modifier/fn, 2-modifier chord, mouse side button, or combo).
    @Published var quickOpenBinding: TriggerBinding {
        didSet { d.set(quickOpenBinding.encodeToString(), forKey: K.quickOpenBinding) }
    }
    /// Optional customizable global trigger for interactive screenshot shutter capture.
    @Published var screenshotBinding: TriggerBinding {
        didSet { d.set(screenshotBinding.encodeToString(), forKey: K.screenshotBinding) }
    }
    /// Independently enabled screen corners (`ScreenCorner.rawValue`), auto-avoiding macOS Hot Corners.
    @Published var enabledScreenCorners: Set<String> {
        didSet { d.set(Array(enabledScreenCorners).sorted(), forKey: K.enabledScreenCorners) }
    }
    /// Optional Dock-aware bottom-edge hover trigger.
    @Published var bottomEdgeEnabled: Bool {
        didSet { d.set(bottomEdgeEnabled, forKey: K.bottomEdgeEnabled) }
    }
    /// Default ON: silently pre-download newer releases in the background with HTTP Range resume & verification.
    @Published var autoDownloadUpdates: Bool {
        didSet { d.set(autoDownloadUpdates, forKey: K.autoDownloadUpdates) }
    }
    /// Global one-click off-switch for all decorative/skeuomorphic motion effects (burn fire, shutter ghost/island, developing haze, iris spin, arrival glow).
    @Published var reduceAllMotion: Bool {
        didSet { d.set(reduceAllMotion, forKey: K.reduceAllMotion) }
    }
    /// Independent toggle for sticky-note 120fps Metal fire & ash disintegration (OFF = clean 0.15s minimal fade-out while keeping auto-burn cleanup intact).
    @Published var stickyBurnAnimationEnabled: Bool {
        didSet { d.set(stickyBurnAnimationEnabled, forKey: K.stickyBurnAnimation) }
    }
    /// Independent toggle for tray micro-animations (0.38s Polaroid developing haze, shutter flash pulse, 6-blade iris spin, card spring entrance).
    @Published var trayMicroAnimationsEnabled: Bool {
        didSet { d.set(trayMicroAnimationsEnabled, forKey: K.trayMicroAnimations) }
    }

    /// `defaults` is injectable so tests use a throwaway suite, never the
    /// app's real preferences.
    init(defaults: UserDefaults = AppIdentity.defaults, loadNotSecretKey: (() throws -> SymmetricKey)? = nil) {
        self.d = defaults
        self.loadNotSecretKey = loadNotSecretKey ?? {
            let directory = DemoMode.isActive ? DemoMode.live.cacheDir : PinboardVault.defaultDirectory
            let backend = !DemoMode.isActive && KeychainPinboardKeyBackend.isAvailableForThisProcess
                ? KeychainPinboardKeyBackend(account: "not-secret-hmac-key") : nil
            return try Self.deviceNotSecretKey(directory: directory, backend: backend)
        }
        let d = defaults
        func double(_ k: String, _ def: Double, _ range: ClosedRange<Double>) -> Double {
            guard d.object(forKey: k) != nil else { return def }
            return min(max(d.double(forKey: k), range.lowerBound), range.upperBound)
        }
        func bool(_ k: String, _ def: Bool) -> Bool { d.object(forKey: k) == nil ? def : d.bool(forKey: k) }

        edgeEnabled = bool(K.edgeEnabled, true)
        side = EdgeSideSetting(rawValue: d.string(forKey: K.side) ?? "") ?? .left
        placement = TriggerPlacement(rawValue: d.string(forKey: K.placement) ?? "") ?? .default
        let top = TopTriggerConfig.default
        topCenter = double(K.topCenter, top.center, TopTriggerConfig.centerRange)
        topWidth = double(K.topWidth, top.width, TopTriggerConfig.widthRange)
        hoverDwellDelay = double(K.hoverDwell, HoverDwell.defaultDelay, HoverDwell.range)
        sideTriggerBehavior = SideTriggerBehavior(rawValue: d.string(forKey: K.sideTrigger) ?? "") ?? .default
        topGlide = bool(K.topGlide, top.glide)
        topGlowStyle = TopGlowStyle.resolve(d.string(forKey: K.topGlowStyle))
        notchWingLength = double(K.notchWingLength, TopGlowTuning.defaultWing, TopGlowTuning.wingRange)
        externalBarLength = double(K.externalBarLength, TopGlowTuning.defaultBar, TopGlowTuning.barRange)
        glowLineWidth = double(K.glowLineWidth, TopGlowTuning.defaultLineWidth, TopGlowTuning.lineWidthRange)
        livePreview = bool(K.livePreview, true)
        trayWidthRatio = double(K.trayWidthRatio, TrayLayout.defaultWidthRatio, TrayLayout.widthRatioRange)
        cardSize = CardSizePreset(rawValue: d.string(forKey: K.cardSize) ?? "") ?? .default
        trayGripSide = TrayGripSide(rawValue: d.string(forKey: K.trayGripSide) ?? "") ?? .default
        photoPaperStyle = PhotoPaperStyle(rawValue: d.string(forKey: K.photoPaperStyle) ?? "") ?? .default
        verticalCenter = double(K.center, 0.5, EdgeHandleConfig.verticalCenterRange)
        handleLength = double(K.length, 0.5, EdgeHandleConfig.handleLengthRange)
        hitWidth = double(K.hitWidth, 16, EdgeHandleConfig.hitWidthRange)
        pullDistance = double(K.pull, 56, EdgeHandleConfig.pullDistanceRange)
        excludeInnerEdges = bool(K.excludeInner, true)
        remoteAutoWriteClipboard = bool(K.remoteAutoWrite, false)
        outboundSyncEnabled = bool(K.outboundSync, true)
        watchClipboard = bool(K.watchClipboard, true)
        watchScreenshots = bool(K.watchScreenshots, true)
        stripMarkdownOnDefaultCopy = bool(K.stripMarkdown, false)
        let limit = d.integer(forKey: K.historyLimit)
        historyLimit = limit > 0 ? HistoryLimit.clamp(limit) : HistoryLimit.defaultValue
        let savedRetention = d.object(forKey: K.cacheRetentionDays) == nil
            ? CacheRetentionOption.defaultOption.rawValue
            : d.integer(forKey: K.cacheRetentionDays)
        cacheRetentionDays = CacheRetentionOption.normalize(savedRetention)
        maskSecrets = bool(K.maskSecrets, true)
        d.removeObject(forKey: K.notSecretHashes)
        notSecretTags = d.stringArray(forKey: K.notSecretTags) ?? []
        forcedSecretTags = d.stringArray(forKey: K.forcedSecretTags) ?? []
        hideFromScreenCapture = bool(K.hideFromScreenCapture, ScreenCaptureProtection.defaultHide)
        syncSecrets = bool(K.syncSecrets, false)
        pinSyncCommon = bool(K.pinSyncCommon, true)
        pinSyncSecrets = bool(K.pinSyncSecrets, false)
        pinRetention = d.integer(forKey: K.pinRetention)
        loadFavicons = bool(K.loadFavicons, Self.defaultLoadFavicons)
        syncScreenshots = bool(K.syncScreenshots, Self.defaultSyncScreenshots)
        excludedApps = d.stringArray(forKey: K.excludedApps) ?? ["com.agilebits.onepassword7", "com.1password.1password", "com.apple.keychainaccess"]
        syncFeedbackMode = SyncFeedbackMode.resolve(d.string(forKey: K.syncFeedbackMode))
        showPlaintextOTPInToast = bool(K.showPlaintextOTP, DiscreetFeedback.showPlaintextOTPDefault)
        secretRevealSeconds = SecretRevealDuration.normalize(
            d.object(forKey: K.secretRevealSeconds) == nil
                ? SecretRevealDuration.defaultValue
                : d.integer(forKey: K.secretRevealSeconds)
        )
        flashOnLocalText = bool(K.flashOnLocalText, FeedbackTriggers.defaultLocalText)
        flashOnLocalImage = bool(K.flashOnLocalImage, FeedbackTriggers.defaultLocalImage)
        flashOnRemoteArrival = bool(K.flashOnRemoteArrival, FeedbackTriggers.defaultRemoteArrival)
        feedbackScreenScope = FeedbackScreenScope.resolve(d.string(forKey: K.feedbackScreenScope))
        blockedDevices = d.stringArray(forKey: K.blockedDevices) ?? []
        deviceAliases = (d.dictionary(forKey: K.deviceAliases) as? [String: String]) ?? [:]
        sound = bool(K.sound, true)
        mutePolaShutterOnSystemScreenshot = bool(K.mutePolaShutterOnSystemScreenshot, true)
        shutterSoundStyle = d.string(forKey: K.shutterSoundStyle).flatMap(ShutterSoundStyle.init(rawValue:)) ?? .leica
        copySoundStyle = d.string(forKey: K.copySoundStyle).flatMap(CopySoundStyle.init(rawValue:)) ?? .systemChime
        let savedAnimationRaw = d.string(forKey: K.screenshotAnimationStyle)
        screenshotAnimationStyle = savedAnimationRaw.flatMap(ScreenshotAnimationStyle.init(rawValue:)) ?? .dynamicIsland
        shutterShowcaseSeen = d.object(forKey: K.shutterShowcaseSeen) != nil
            ? d.bool(forKey: K.shutterShowcaseSeen)
            : (savedAnimationRaw != nil)
        reduceAllMotion = bool(K.reduceAllMotion, false)
        stickyBurnAnimationEnabled = bool(K.stickyBurnAnimation, true)
        trayMicroAnimationsEnabled = bool(K.trayMicroAnimations, true)
        accentTheme = d.string(forKey: K.accentTheme).flatMap(AccentTheme.init(rawValue:)) ?? .leicaOrange
        highContrastMode = bool(K.highContrast, false)
        hideMenuBarIcon = bool(K.hideMenuBarIcon, false)
        stickyAutoBurnOnCopy = bool(K.stickyAutoBurnOnCopy, false)
        onboardingDone = d.bool(forKey: K.onboardingDone)
        starterCardsSeeded = d.bool(forKey: K.starterCardsSeeded)
        lastSeenGuideBuild = d.integer(forKey: K.lastSeenGuideBuild)
        seenUpdateBadges = Set(d.stringArray(forKey: K.seenUpdateBadges) ?? [])
        advancedSettingsMode = bool(K.advancedSettingsMode, false)
        acceptedPublicRelayTerms = bool(K.acceptedPublicRelayTerms, false)
        appearance = AppAppearance(rawValue: d.string(forKey: K.appearance) ?? "") ?? .system
        appLanguage = AppLanguage(rawValue: d.string(forKey: K.appLanguage) ?? "") ?? .system
        if let key = d.string(forKey: K.shortcutKey) {
            shortcut = Shortcut(keyCode: d.integer(forKey: K.shortcutCode), modifiers: d.integer(forKey: K.shortcutMods), key: key)
        } else {
            shortcut = .standard
        }
        quickOpenBinding = TriggerBinding.decode(from: d.string(forKey: K.quickOpenBinding))
        screenshotBinding = TriggerBinding.decode(from: d.string(forKey: K.screenshotBinding))
        enabledScreenCorners = Set(d.stringArray(forKey: K.enabledScreenCorners) ?? [])
        bottomEdgeEnabled = bool(K.bottomEdgeEnabled, false)
        autoDownloadUpdates = bool(K.autoDownloadUpdates, true)
        if defaults === AppIdentity.defaults { ClipStore.shared.limit = historyLimit }
    }

    /// Effective screenshot animation style respecting both the global `reduceAllMotion` master switch and per-feature choice.
    var effectiveScreenshotAnimationStyle: ScreenshotAnimationStyle {
        reduceAllMotion ? .off : screenshotAnimationStyle
    }

    /// Effective sticky-note fire & ash burn animation flag (false = crisp minimal fade-out).
    var effectiveStickyBurnAnimation: Bool {
        !reduceAllMotion && stickyBurnAnimationEnabled
    }

    /// Effective Polaroid tray micro-animations flag (developing haze, shutter flash pulse, 6-blade iris spin, spring entrance).
    var effectiveTrayMicroAnimations: Bool {
        !reduceAllMotion && trayMicroAnimationsEnabled
    }

    /// Resolves the animation style for an incoming real screenshot.
    /// On the user's first default-mode capture, showcases the full Polaroid camera shutter once
    /// while automatically returning to zero-burden `.dynamicIsland` from the 2nd screenshot onward.
    func resolveScreenshotAnimationForCapture() -> (style: ScreenshotAnimationStyle, isFirstShowcase: Bool) {
        if reduceAllMotion || screenshotAnimationStyle == .off {
            return (.off, false)
        }
        if screenshotAnimationStyle == .dynamicIsland && !shutterShowcaseSeen {
            shutterShowcaseSeen = true
            return (.ghostLens, true)
        }
        return (screenshotAnimationStyle, false)
    }

    // MARK: Tesla-style "What's New" blue-dot update badges

    var unreadUpdateBadgeCount: Int {
        SettingsCatalog.unreadEntries(seen: seenUpdateBadges).count
    }

    func hasUnreadUpdateBadges(for tab: SettingsTab? = nil) -> Bool {
        SettingsCatalog.hasUnread(seen: seenUpdateBadges, tab: tab)
    }

    func isUpdateBadgeUnread(_ badgeID: String) -> Bool {
        SettingsCatalog.isUnread(badgeID, seen: seenUpdateBadges)
    }

    func markUpdateBadgeSeen(_ badgeID: String) {
        guard !badgeID.isEmpty, !seenUpdateBadges.contains(badgeID) else { return }
        seenUpdateBadges.insert(badgeID)
    }

    func markTabBadgesSeen(_ tab: SettingsTab) {
        let ids = SettingsCatalog.badgeIDs(for: tab)
        guard !ids.isEmpty else { return }
        seenUpdateBadges.formUnion(ids)
    }

    func applyAppearance() {
        NSApp?.appearance = appearance.nsAppearance
    }

    func markAllUpdateBadgesSeen() {
        seenUpdateBadges.formUnion(SettingsCatalog.allBadgeIDs)
    }

    /// `.none` while 防投屏隐身 is on, `.readOnly` (visible over a remote
    /// desktop / screen share) while it is off.
    var windowSharingType: NSWindow.SharingType { ScreenCaptureProtection.sharingType(hide: hideFromScreenCapture) }

    var edgeConfig: EdgeHandleConfig {
        EdgeHandleConfig(side: side, verticalCenter: verticalCenter, handleLength: handleLength,
                         hitWidth: hitWidth, pullDistance: pullDistance, excludeInnerEdges: excludeInnerEdges)
    }

    /// The live glow dimensions every screen's contour is drawn with.
    var glowTuning: TopGlowTuning {
        TopGlowTuning(wingLength: CGFloat(notchWingLength), barLength: CGFloat(externalBarLength),
                      lineWidth: CGFloat(glowLineWidth))
    }

    var topConfig: TopTriggerConfig {
        TopTriggerConfig(center: topCenter, width: topWidth, dwell: hoverDwellDelay, glide: topGlide)
    }

    /// 顶部正中 / 左侧 / 右侧 / 双侧 as one value.
    var placementChoice: PlacementChoice {
        get { PlacementChoice(placement: placement, side: side) }
        set {
            if let s = newValue.side { side = s }
            placement = newValue.placement
        }
    }

    func resetTopDefaults() {
        let def = TopTriggerConfig.default
        topCenter = def.center
        topWidth = def.width
        hoverDwellDelay = HoverDwell.defaultDelay
        topGlide = def.glide
        topGlowStyle = .default
        resetGlowDefaults()
    }

    /// 刘海两翼长度 / 外接屏光条长度 / 光带粗细 back to 14 / 148 / 2.2 pt.
    func resetGlowDefaults() {
        notchWingLength = TopGlowTuning.defaultWing
        externalBarLength = TopGlowTuning.defaultBar
        glowLineWidth = TopGlowTuning.defaultLineWidth
    }

    func resetTrayDefaults() {
        trayWidthRatio = TrayLayout.defaultWidthRatio
        cardSize = .default
    }

    /// The side drawer is in 贴边悬停 mode (side placement + hover).
    var sideHoverActive: Bool { placement == .side && sideTriggerBehavior == .hover }

    func resetEdgeDefaults() {
        let def = EdgeHandleConfig.default
        sideTriggerBehavior = .default
        hoverDwellDelay = HoverDwell.defaultDelay
        side = def.side
        verticalCenter = def.verticalCenter
        handleLength = def.handleLength
        hitWidth = def.hitWidth
        pullDistance = def.pullDistance
        excludeInnerEdges = def.excludeInnerEdges
        resetGlowDefaults()
    }

    // Launch at login, through SMAppService so it shows in Login Items.
    var launchAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            do {
                if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                log.error("login item: \(error.localizedDescription, privacy: .public)")
            }
            objectWillChange.send()
        }
    }
}

/// How every PolaClip window is exposed to screen sharing / recording / remote
/// desktop. Default hidden (`.none`); readable (`.readOnly`) when the user
/// controls this Mac remotely. Nonisolated so panels can read it in `init`.
enum ScreenCaptureProtection {
    static let defaultsKey = "privacy.hideFromScreenCapture"
    static let defaultHide = true

    static func sharingType(hide: Bool) -> NSWindow.SharingType { hide ? .none : .readOnly }

    /// The persisted choice (default hidden), for windows created before or
    /// without a `PolaSettings` instance.
    static func storedHide(_ defaults: UserDefaults = AppIdentity.defaults) -> Bool {
        defaults.object(forKey: defaultsKey) == nil ? defaultHide : defaults.bool(forKey: defaultsKey)
    }

    static var currentSharingType: NSWindow.SharingType { sharingType(hide: storedHide()) }
}

/// 抽屉保留上限: 20…300 cards in steps of 10, with four quick picks.
enum HistoryLimit {
    static let range: ClosedRange<Int> = 20...300
    static let step = 10
    static let defaultValue = 60
    static let presets = [30, 60, 120, 240]

    static func clamp(_ n: Int) -> Int {
        let c = min(max(n, range.lowerBound), range.upperBound)
        return Int((Double(c) / Double(step)).rounded()) * step
    }
}

enum SecretRevealDuration: Int, CaseIterable, Codable, Identifiable {
    case three = 3
    case five = 5
    case seven = 7
    case permanent = 0

    static let defaultValue = three.rawValue
    var id: Int { rawValue }

    var label: String {
        switch self {
        case .three: return L10n.tr("3 秒")
        case .five: return L10n.tr("5 秒")
        case .seven: return L10n.tr("7 秒")
        case .permanent: return L10n.tr("永久")
        }
    }

    static func normalize(_ value: Int) -> Int {
        Self(rawValue: value)?.rawValue ?? defaultValue
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(Int.self)) ?? Self.defaultValue
        self = Self(rawValue: raw) ?? .three
    }
}

/// Default 到达提示 triggers.
enum FeedbackTriggers {
    static let defaultLocalText = false
    static let defaultLocalImage = true
    static let defaultRemoteArrival = true
}

/// Where the ambient glow plays on a multi-monitor desk.
enum FeedbackScreenScope: String, CaseIterable, Identifiable {
    /// 当前鼠标所在屏 (default)
    case mouseScreen
    /// 所有屏幕: every display breathes its own hardware-adapted glow at once.
    case allScreens

    static let `default`: FeedbackScreenScope = .mouseScreen

    var id: String { rawValue }

    var label: String {
        switch self {
        case .mouseScreen: return L10n.tr("当前鼠标所在屏")
        case .allScreens: return L10n.tr("所有屏幕")
        }
    }

    static func resolve(_ raw: String?) -> FeedbackScreenScope {
        FeedbackScreenScope(rawValue: raw ?? "") ?? .default
    }

    /// The screens (by index into `count`) a cue plays on. `.mouseScreen`
    /// falls back to `fallbackIndex` (the main screen) when the pointer is
    /// on none of them.
    func targetIndices(count: Int, pointerIndex: Int?, fallbackIndex: Int? = 0) -> [Int] {
        guard count > 0 else { return [] }
        switch self {
        case .allScreens: return Array(0..<count)
        case .mouseScreen:
            if let p = pointerIndex, (0..<count).contains(p) { return [p] }
            if let f = fallbackIndex, (0..<count).contains(f) { return [f] }
            return []
        }
    }
}

/// App-wide light / dark / system appearance selector.
enum AppAppearance: String, CaseIterable, Identifiable {
    case system, light, dark

    var id: String { rawValue }

    var label: String {
        switch self {
        case .system: return L10n.tr("跟随系统")
        case .light: return L10n.tr("浅色")
        case .dark: return L10n.tr("深色")
        }
    }

    var nsAppearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }
}
