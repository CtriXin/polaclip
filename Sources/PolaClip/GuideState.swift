import CoreGraphics
import Foundation

/// Steps of the macOS Wave 5 interactive onboarding walkthrough.
enum OnboardingStep: Int, CaseIterable, Identifiable {
    case permissions = 0
    case triggerAndShutter = 1
    case ocrBigBang = 2
    case floatingSticky = 3
    case pairing = 4

    var id: Int { rawValue }

    var shortTitle: String {
        switch self {
        case .permissions: return L10n.tr("权限")
        case .triggerAndShutter: return L10n.tr("唤出与快门")
        case .ocrBigBang: return L10n.tr("OCR 炸词")
        case .floatingSticky: return L10n.tr("浮动便利贴")
        case .pairing: return L10n.tr("跨设备配对")
        }
    }

    var fullTitle: String {
        switch self {
        case .permissions: return L10n.tr("1 · 一键检查权限与环境")
        case .triggerAndShutter: return L10n.tr("2 · 唤出暗盒与一键快门")
        case .ocrBigBang: return L10n.tr("3 · 图片原位 OCR 框选 + 分词大爆炸")
        case .floatingSticky: return L10n.tr("4 · 桌面浮动便利贴与逐行即焚")
        case .pairing: return L10n.tr("5 · 跨设备扫码配对")
        }
    }
}

/// Which guide surface (if any) should be presented automatically on launch.
enum GuideLaunchDecision: Equatable {
    case none
    case onboarding
    case whatsNew(build: Int)
}

/// One concise highlight item shown in the lightweight What's New card.
struct GuideHighlight: Identifiable, Equatable {
    let id: String
    let symbol: String
    let title: String
    let detail: String
    let tryActionTitle: String?
    let targetStep: OnboardingStep?
}

/// Centralized catalog for Wave 5.2 onboarding & What's New content on macOS.
enum GuideCatalog {
    /// Current Wave 5.2 macOS guide build number.
    static let currentGuideBuild = 37

    static func effectiveBuildNumber(bundleBuild: Int = AppIdentity.buildNumber) -> Int {
        bundleBuild > 0 ? bundleBuild : currentGuideBuild
    }

    static var highlights: [GuideHighlight] { [
        GuideHighlight(
            id: "chatterfly-shortcuts",
            symbol: "keyboard",
            title: L10n.tr("全新内联键帽快捷键与原地零距离唤出"),
            detail: L10n.tr("像 Chatterfly 一样点击键帽框原地录制：支持组合键、双击 fn / 左⌥ / 右⌥、双修饰键和弦、鼠标侧键 4/5 及一键截屏快捷键。"),
            tryActionTitle: L10n.tr("看引导"),
            targetStep: .triggerAndShutter
        ),
        GuideHighlight(
            id: "smart-corners-bottom",
            symbol: "rectangle.inset.filled.and.person.filled",
            title: L10n.tr("智能防冲突屏幕四角 + 避让 Dock 底边触发"),
            detail: L10n.tr("自动读取 macOS 系统触发角并锁定避让已占用角落（绝不冲撞睡眠/锁屏），大屏 iMac 也能顺手从底边或四角秒唤暗盒。"),
            tryActionTitle: L10n.tr("试一下"),
            targetStep: .triggerAndShutter
        ),
        GuideHighlight(
            id: "cache-health",
            symbol: "internaldrive",
            title: L10n.tr("缓存健康与按时间自动清理（防膨胀）"),
            detail: L10n.tr("支持 1/3/7/14/30 天自动过期与 80 MB 硬顶 LRU，设置页实时查看占用并一键清理，绝不触碰常驻库。"),
            tryActionTitle: L10n.tr("试一下"),
            targetStep: .ocrBigBang
        ),
    ] }
}

/// Pure, unit-testable launch state machine for onboarding vs. What's New.
enum GuideState {
    /// Decides whether to show onboarding, the installed build's release notes, or nothing on launch:
    /// - Fresh install (`!onboardingDone`): ONLY `.onboarding` (never stacks What's New).
    /// - Existing user on a newer build (`onboardingDone && lastSeenGuideBuild < currentBuild`): `.whatsNew` once.
    ///   Callers present the real `updates.json` / in-app update notes, not `GuideCatalog.highlights`.
    /// - Regular launch: `.none`.
    static func decideLaunch(
        onboardingDone: Bool,
        lastSeenGuideBuild: Int,
        currentBuild: Int,
        isDemo: Bool = false
    ) -> GuideLaunchDecision {
        guard !isDemo else { return .none }
        if !onboardingDone {
            return .onboarding
        }
        if currentBuild > 0 && lastSeenGuideBuild < currentBuild {
            return .whatsNew(build: currentBuild)
        }
        return .none
    }

    @MainActor
    static func completeOnboarding(
        settings: PolaSettings,
        currentBuild: Int = GuideCatalog.effectiveBuildNumber()
    ) {
        settings.onboardingDone = true
        if currentBuild > settings.lastSeenGuideBuild {
            settings.lastSeenGuideBuild = currentBuild
        }
    }

    @MainActor
    static func markWhatsNewSeen(
        settings: PolaSettings,
        currentBuild: Int = GuideCatalog.effectiveBuildNumber()
    ) {
        settings.onboardingDone = true
        if currentBuild > settings.lastSeenGuideBuild {
            settings.lastSeenGuideBuild = currentBuild
        }
    }
}

// MARK: - Interactive Sample Data (Pure, Offline, Never Pollutes Real Store)

/// Built-in Polaroid sample card for hands-on OCR box selection + Big-Bang tokenization.
enum GuideSampleOCRCard {
    struct RegionLine: Identifiable, Equatable {
        let id: Int
        let badge: String
        let text: String
        /// Normalized frame inside the sample card (top-left origin, 0...1).
        let normalizedRect: CGRect
    }

    static var lines: [RegionLine] { [
        RegionLine(
            id: 0,
            badge: L10n.tr("标题"),
            text: L10n.tr("PolaClip 拍立贴 · 会议与取餐备忘"),
            normalizedRect: CGRect(x: 0.06, y: 0.14, width: 0.88, height: 0.16)
        ),
        RegionLine(
            id: 1,
            badge: L10n.tr("取餐码"),
            text: L10n.tr("取餐验证码 849201 · 冰美式 Oat Latte"),
            normalizedRect: CGRect(x: 0.06, y: 0.36, width: 0.88, height: 0.16)
        ),
        RegionLine(
            id: 2,
            badge: L10n.tr("日程"),
            text: L10n.tr("下午 14:30 B302 会议室 Review 设计方案"),
            normalizedRect: CGRect(x: 0.06, y: 0.58, width: 0.88, height: 0.16)
        ),
        RegionLine(
            id: 3,
            badge: L10n.tr("链接"),
            text: L10n.tr("文档链接 https://polaclip.dev/wave5"),
            normalizedRect: CGRect(x: 0.06, y: 0.78, width: 0.88, height: 0.15)
        ),
    ] }

    /// Pre-tuned box used when the user clicks "看演示" to watch automatic selection -> explosion.
    static let defaultDemoRect = CGRect(x: 0.05, y: 0.32, width: 0.90, height: 0.44)

    /// Returns the text of every sample line intersecting `normalizedRect` (clamped to 0...1).
    /// If the user drags a tiny box between lines, picks the nearest line so the demo always succeeds.
    static func extractText(in normalizedRect: CGRect) -> String {
        let clamped = normalizedRect.standardized.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard !clamped.isNull, clamped.width > 0.005 || clamped.height > 0.005 else {
            return ""
        }
        let hits = lines.filter { $0.normalizedRect.intersects(clamped) }
        if !hits.isEmpty {
            return hits.map(\.text).joined(separator: "\n")
        }
        let midY = clamped.midY
        if let nearest = lines.min(by: { abs($0.normalizedRect.midY - midY) < abs($1.normalizedRect.midY - midY) }) {
            return nearest.text
        }
        return ""
    }
}

/// Interactive sandboxed sticky-note model for Step 4 hands-on practice.
struct GuideSampleStickyState: Equatable {
    enum Mode: String, CaseIterable, Identifiable {
        case lines
        case paragraph
        case explode
        var id: String { rawValue }
        var title: String {
            switch self {
            case .lines: return L10n.tr("逐行")
            case .paragraph: return L10n.tr("整段")
            case .explode: return L10n.tr("分词")
            }
        }
    }

    struct LineItem: Identifiable, Equatable {
        let id: Int
        let label: String
        let value: String
    }

    static var defaultLines: [LineItem] { [
        LineItem(id: 0, label: L10n.tr("取件码"), value: "849201"),
        LineItem(id: 1, label: L10n.tr("访客 Wi-Fi"), value: "PolaStudio-5G"),
        LineItem(id: 2, label: L10n.tr("会议室"), value: L10n.tr("B302 · 14:30 Review 方案")),
    ] }

    var mode: Mode = .lines
    var burnedIDs: Set<Int> = []
    var lastCopied: String?

    var allLines: [LineItem] { Self.defaultLines }
    var remainingCount: Int { allLines.count - burnedIDs.count }
    var isAllBurned: Bool { burnedIDs.count >= allLines.count }

    var fullParagraph: String {
        allLines.map { "\($0.label): \($0.value)" }.joined(separator: "\n")
    }

    mutating func copyAndBurn(lineID: Int) -> String? {
        guard let item = allLines.first(where: { $0.id == lineID }) else { return nil }
        burnedIDs.insert(lineID)
        lastCopied = item.value
        return item.value
    }

    mutating func reset() {
        burnedIDs.removeAll()
        lastCopied = nil
    }
}
