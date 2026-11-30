import Foundation

enum GuidePresentation: Equatable {
    case none
    case onboarding
    case whatsNew
}

struct GuideLegacyUsage: Equatable {
    let hasClips: Bool
    let isPaired: Bool
    let hasPinboardItems: Bool
    let previousBuild: Int?

    init(hasClips: Bool = false, isPaired: Bool = false, hasPinboardItems: Bool = false,
         previousBuild: Int? = nil) {
        self.hasClips = hasClips
        self.isPaired = isPaired
        self.hasPinboardItems = hasPinboardItems
        self.previousBuild = previousBuild
    }

    var hasExistingData: Bool { hasClips || isPaired || hasPinboardItems }
}

/// Pure persistence and launch-decision logic for the first-launch and update guides.
final class GuideState {
    static let onboardingDoneKey = "polaclip.onboarding.done"
    static let lastSeenGuideBuildKey = "polaclip.guide.lastSeenBuild"
    static let currentBuild = 12

    let defaults: UserDefaults
    let build: Int

    init(defaults: UserDefaults = .standard, currentBuild: Int? = nil) {
        self.defaults = defaults
        self.build = currentBuild ?? Self.bundleBuild() ?? Self.currentBuild
    }

    var onboardingDone: Bool { defaults.bool(forKey: Self.onboardingDoneKey) }
    var lastSeenGuideBuild: Int { defaults.integer(forKey: Self.lastSeenGuideBuildKey) }

    func presentation(for usage: GuideLegacyUsage = GuideLegacyUsage()) -> GuidePresentation {
        if onboardingDone {
            return lastSeenGuideBuild < build ? .whatsNew : .none
        }

        // Before this guide existed, existing app data is the reliable signal for an upgrade.
        // The optional build lets callers and tests explicitly identify a Build 10 install.
        if usage.hasExistingData,
           usage.previousBuild.map({ $0 <= build }) ?? true {
            defaults.set(true, forKey: Self.onboardingDoneKey)
            return lastSeenGuideBuild < build ? .whatsNew : .none
        }
        return .onboarding
    }

    func finishOnboarding() {
        defaults.set(true, forKey: Self.onboardingDoneKey)
        defaults.set(build, forKey: Self.lastSeenGuideBuildKey)
    }

    func dismissWhatsNew() {
        defaults.set(true, forKey: Self.onboardingDoneKey)
        defaults.set(build, forKey: Self.lastSeenGuideBuildKey)
    }

    private static func bundleBuild() -> Int? {
        guard let raw = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
              let value = Int(raw), value > 0 else { return nil }
        return value
    }
}

enum GuideDemoContent {
    static let otp = "849201"
    static let ocrText = "订单已确认\n验证码 849201\n2026-11-30 https://polaclip.app"
    static let quote = "把重要内容留在眼前，也留在自己的设备上。"
}

enum GuideOCRSelection {
    static let sampleImageSize = CGSize(width: 360, height: 220)

    /// The sandbox card treats any meaningful selection as a local OCR request.
    /// Keeping the mapping deterministic makes the drag interaction testable without Vision.
    static func selectedText(in rect: CGRect, imageSize: CGSize = sampleImageSize) -> String? {
        guard imageSize.width > 0, imageSize.height > 0,
              rect.intersects(CGRect(origin: .zero, size: imageSize)),
              rect.width >= 12, rect.height >= 12 else { return nil }
        return GuideDemoContent.ocrText
    }
}
