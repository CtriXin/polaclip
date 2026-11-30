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
        case .permissions: return "权限"
        case .triggerAndShutter: return "唤出与快门"
        case .ocrBigBang: return "OCR 炸词"
        case .floatingSticky: return "浮动便利贴"
        case .pairing: return "跨设备配对"
        }
    }

    var fullTitle: String {
        switch self {
        case .permissions: return "1 · 一键检查权限与环境"
        case .triggerAndShutter: return "2 · 唤出暗盒与一键快门"
        case .ocrBigBang: return "3 · 图片原位 OCR 框选 + 分词大爆炸"
        case .floatingSticky: return "4 · 桌面浮动便利贴与逐行即焚"
        case .pairing: return "5 · 跨设备扫码配对"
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

/// Centralized catalog for Wave 5.1 onboarding & What's New content on macOS.
enum GuideCatalog {
    /// Current Wave 5.1 macOS guide build number.
    static let currentGuideBuild = 36

    static func effectiveBuildNumber(bundleBuild: Int = AppIdentity.buildNumber) -> Int {
        bundleBuild > 0 ? bundleBuild : currentGuideBuild
    }

    static let highlights: [GuideHighlight] = [
        GuideHighlight(
            id: "cache-health",
            symbol: "internaldrive",
            title: "缓存健康与按时间自动清理（防膨胀）",
            detail: "支持 1/3/7/14/30 天自动过期与 80 MB 硬顶 LRU，设置页实时查看占用并可一键清理，绝不触碰常驻库。",
            tryActionTitle: "看引导",
            targetStep: .permissions
        ),
        GuideHighlight(
            id: "ocr-bigbang",
            symbol: "text.viewfinder",
            title: "原位 OCR 框选 + 弹窗样式精修",
            detail: "去除框选窗口重复关闭钮、放大更新弹窗底部留白、修复密文卡悬停挤压并过滤 2×1 无意义占位图。",
            tryActionTitle: "试一下",
            targetStep: .ocrBigBang
        ),
        GuideHighlight(
            id: "fast-sync",
            symbol: "bolt.horizontal.circle",
            title: "更灵敏的跨设备 SSE 快重连",
            detail: "收紧长连接断流检测与重连退避（25s / 1s），网络波动后更快恢复验证码与截图同步。",
            tryActionTitle: "试一下",
            targetStep: .pairing
        ),
    ]
}

/// Pure, unit-testable launch state machine for onboarding vs. What's New.
enum GuideState {
    /// Decides whether to show onboarding, What's New, or nothing on launch:
    /// - Fresh install (`!onboardingDone`): ONLY `.onboarding` (never stacks What's New).
    /// - Existing user upgraded (`onboardingDone && lastSeenGuideBuild < currentBuild`): `.whatsNew` once.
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

    static let lines: [RegionLine] = [
        RegionLine(
            id: 0,
            badge: "标题",
            text: "PolaClip 拍立贴 · 会议与取餐备忘",
            normalizedRect: CGRect(x: 0.06, y: 0.14, width: 0.88, height: 0.16)
        ),
        RegionLine(
            id: 1,
            badge: "取餐码",
            text: "取餐验证码 849201 · 冰美式 Oat Latte",
            normalizedRect: CGRect(x: 0.06, y: 0.36, width: 0.88, height: 0.16)
        ),
        RegionLine(
            id: 2,
            badge: "日程",
            text: "下午 14:30 B302 会议室 Review 设计方案",
            normalizedRect: CGRect(x: 0.06, y: 0.58, width: 0.88, height: 0.16)
        ),
        RegionLine(
            id: 3,
            badge: "链接",
            text: "文档链接 https://polaclip.dev/wave5",
            normalizedRect: CGRect(x: 0.06, y: 0.78, width: 0.88, height: 0.15)
        ),
    ]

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
        case lines = "逐行"
        case paragraph = "整段"
        case explode = "分词"
        var id: String { rawValue }
    }

    struct LineItem: Identifiable, Equatable {
        let id: Int
        let label: String
        let value: String
    }

    static let defaultLines: [LineItem] = [
        LineItem(id: 0, label: "取件码", value: "849201"),
        LineItem(id: 1, label: "访客 Wi-Fi", value: "PolaStudio-5G"),
        LineItem(id: 2, label: "会议室", value: "B302 · 14:30 Review 方案"),
    ]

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
