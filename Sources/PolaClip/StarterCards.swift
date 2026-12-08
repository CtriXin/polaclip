import AppKit
import Foundation

/// Seeds a one-time interactive starter kit of sample cards inside the tray strictly for brand-new installs,
/// so first-time users can immediately experience Darkroom Annotator, side-by-side OCR Big-Bang,
/// drag-out Sticky Notes with fire burn, Secret Shield hold-⌥ reveal, and Markdown strip
/// without having to copy or screenshot anything first.
///
/// Strictly guarded so upgrading or existing users NEVER receive starter cards.
@MainActor
enum StarterCardSeeder {

    static var sampleMarkdownCardText: String {
        L10n.tr("## Markdown 纯净复制体验\n点一下这张卡片复制，再去聊天框 **⌘V 粘贴**——\nPolaClip 会自动去掉 `**粗体**` 和 `## 标题` 等杂乱符号。")
    }

    static let sampleSecretCardText = "POLACLIP_DEMO_KEY=sk-pola-demo-9f8e7d6c5b4a3210"

    static var sampleStickyChecklistText: String {
        L10n.tr("📌 把我拖出暗盒松手 → 秒变桌面置顶便利贴\n✨ 在便利贴里点任意一行，逐行复制自动划掉\n🔥 底部打开「复制即焚」，用完自动火焰消散\n💡 右键卡片可收入左侧「常用」常驻分组（重启不丢）")
    }

    /// Pure, unit-testable guard ensuring starter cards are injected strictly on a genuine fresh install.
    static func shouldSeedFreshInstall(
        isDemo: Bool,
        onboardingDone: Bool,
        lastSeenGuideBuild: Int,
        starterCardsSeeded: Bool,
        hasPinnedItems: Bool,
        isPaired: Bool
    ) -> Bool {
        guard !isDemo else { return false }
        guard !onboardingDone else { return false }
        guard lastSeenGuideBuild == 0 else { return false }
        guard !starterCardsSeeded else { return false }
        guard !hasPinnedItems else { return false }
        guard !isPaired else { return false }
        return true
    }

    /// Seeds 4 interactive starter cards once on a genuine fresh install and persists `starterCardsSeeded = true`.
    /// Returns the number of cards added (0 when skipped).
    @discardableResult
    static func seedIfFreshInstall(
        store: ClipStore,
        settings: PolaSettings,
        pinboard: Pinboard,
        sync: CrossSync,
        isDemo: Bool = DemoMode.isActive
    ) async -> Int {
        guard shouldSeedFreshInstall(
            isDemo: isDemo,
            onboardingDone: settings.onboardingDone,
            lastSeenGuideBuild: settings.lastSeenGuideBuild,
            starterCardsSeeded: settings.starterCardsSeeded,
            hasPinnedItems: !pinboard.items.isEmpty,
            isPaired: sync.isPaired
        ) else {
            return 0
        }

        // Persist immediately so a second launch or crash can never re-seed.
        settings.starterCardsSeeded = true

        let sender = ClipSender(name: L10n.tr("新手体验"), id: nil, platform: "macos")
        var added = 0

        // Insert from lowest priority to highest so the visual guide image sits first on the left of the tray.
        if store.addText(sampleMarkdownCardText, sender: sender, isRemote: false, sourceApp: L10n.tr("上手引导")) != nil {
            added += 1
        }
        if store.addText(sampleSecretCardText, sender: sender, isRemote: false, sourceApp: L10n.tr("防窥演示")) != nil {
            added += 1
        }
        if store.addText(sampleStickyChecklistText, sender: sender, isRemote: false, sourceApp: L10n.tr("便利贴体验")) != nil {
            added += 1
        }
        if let png = renderInteractiveGuideCardPNG() {
            let identity = await Task.detached { ImageIdentity.prepare(png) }.value
            if store.addImage(data: png, sender: sender, isRemote: false, identity: identity) != nil { added += 1 }
        }

        return added
    }

    /// Renders a crisp 2x Retina interactive guide image (1080x720 px) with high-contrast bilingual text
    /// that looks sharp in the Polaroid tray AND works cleanly with offline Apple Vision OCR & Darkroom Annotator.
    static func renderInteractiveGuideCardPNG() -> Data? {
        let width = 1080
        let height = 720
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return nil }
        rep.size = NSSize(width: width, height: height)

        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        guard let nsCtx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.current = nsCtx
        let cg = nsCtx.cgContext

        // Warm Leica gallery paper backdrop
        cg.setFillColor(NSColor(srgbRed: 0.985, green: 0.980, blue: 0.968, alpha: 1).cgColor)
        cg.fill(CGRect(x: 0, y: 0, width: width, height: height))

        // Subtle warm top wash
        let gradColors = [
            NSColor(srgbRed: 0.99, green: 0.91, blue: 0.87, alpha: 0.65).cgColor,
            NSColor(srgbRed: 0.985, green: 0.980, blue: 0.968, alpha: 0.0).cgColor
        ] as CFArray
        if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: gradColors, locations: [0, 1]) {
            cg.drawLinearGradient(grad, start: CGPoint(x: 0, y: height), end: CGPoint(x: 0, y: height - 220), options: [])
        }

        // Top vermilion brand dot + badge
        let vermilion = NSColor(srgbRed: 0.91, green: 0.28, blue: 0.19, alpha: 1)
        let ink = NSColor(srgbRed: 0.11, green: 0.11, blue: 0.13, alpha: 1)
        let muted = NSColor(srgbRed: 0.40, green: 0.41, blue: 0.45, alpha: 1)

        // Authentic PolaClip clipboard brand emblem (top-left)
        let iconRect = CGRect(x: 56, y: height - 110, width: 52, height: 52)
        let iconBg = CGPath(roundedRect: iconRect, cornerWidth: 14, cornerHeight: 14, transform: nil)
        cg.setFillColor(NSColor.white.cgColor)
        cg.addPath(iconBg)
        cg.fillPath()
        cg.setStrokeColor(NSColor(srgbRed: 0.87, green: 0.87, blue: 0.89, alpha: 1).cgColor)
        cg.setLineWidth(1.5)
        cg.addPath(iconBg)
        cg.strokePath()
        // Mini clipboard card + 3 text bars + vermilion chin dash
        let cardBox = iconRect.insetBy(dx: 13, dy: 11)
        cg.setStrokeColor(ink.cgColor)
        cg.setLineWidth(2.6)
        cg.addPath(CGPath(roundedRect: cardBox, cornerWidth: 4, cornerHeight: 4, transform: nil))
        cg.strokePath()
        let clipTop = CGRect(x: iconRect.midX - 7, y: cardBox.maxY - 3, width: 14, height: 7)
        cg.setFillColor(ink.cgColor)
        cg.addPath(CGPath(roundedRect: clipTop, cornerWidth: 2.5, cornerHeight: 2.5, transform: nil))
        cg.fillPath()
        for (idx, w) in [14.0, 16.0, 11.0].enumerated() {
            let ly = cardBox.maxY - 10 - CGFloat(idx) * 5.2
            cg.setFillColor(ink.cgColor)
            cg.addPath(CGPath(roundedRect: CGRect(x: cardBox.minX + 5, y: ly, width: w, height: 2.4), cornerWidth: 1.2, cornerHeight: 1.2, transform: nil))
            cg.fillPath()
        }
        cg.setFillColor(vermilion.cgColor)
        cg.addPath(CGPath(roundedRect: CGRect(x: iconRect.midX - 5, y: cardBox.minY + 3.2, width: 10, height: 2.8), cornerWidth: 1.4, cornerHeight: 1.4, transform: nil))
        cg.fillPath()

        // Header Title (high-contrast for instant readability & OCR)
        let titleAttr: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 38, weight: .bold),
            .foregroundColor: ink
        ]
        (L10n.tr("欢迎来到 PolaClip 暗盒") as NSString).draw(at: CGPoint(x: 126, y: height - 108), withAttributes: titleAttr)

        let subAttr: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 21, weight: .medium),
            .foregroundColor: muted
        ]
        (L10n.tr("这张体验图支持直接标注、OCR 左图右炸分词与拖出置顶") as NSString).draw(at: CGPoint(x: 56, y: height - 156), withAttributes: subAttr)

        // Main white floating studio card with 3 clear interactive steps
        let cardRect = CGRect(x: 56, y: 158, width: width - 112, height: 372)
        let cardPath = CGPath(roundedRect: cardRect, cornerWidth: 24, cornerHeight: 24, transform: nil)
        cg.setFillColor(NSColor.white.cgColor)
        cg.addPath(cardPath)
        cg.fillPath()
        cg.setStrokeColor(NSColor(srgbRed: 0.88, green: 0.88, blue: 0.90, alpha: 1).cgColor)
        cg.setLineWidth(2)
        cg.addPath(cardPath)
        cg.strokePath()

        let stepNumAttr: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 22, weight: .bold),
            .foregroundColor: NSColor.white
        ]
        let stepTitleAttr: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 27, weight: .bold),
            .foregroundColor: ink
        ]
        let stepDescAttr: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 21, weight: .regular),
            .foregroundColor: muted
        ]

        let steps: [(String, String, String)] = [
            ("1", L10n.tr("悬停点红笔图标 → 暗房轻标注"), L10n.tr("试试给这张图画红框、正圆、45° 箭头或棋盘马赛克打码")),
            ("2", L10n.tr("点「框选文字」 → 左图右炸 OCR"), L10n.tr("原图与分词炸词同步展开，按原图换行涂抹选词复制")),
            ("3", L10n.tr("拖出暗盒松手 → 桌面置顶便利贴"), L10n.tr("核对参考图不挡窗，用完点「焚毁」一键火焰消散"))
        ]

        for (i, step) in steps.enumerated() {
            let rowTop = 456 - i * 116
            let badgeRect = CGRect(x: 92, y: rowTop - 4, width: 38, height: 38)
            cg.setFillColor(vermilion.cgColor)
            cg.fillEllipse(in: badgeRect)
            (step.0 as NSString).draw(at: CGPoint(x: 104, y: rowTop + 1), withAttributes: stepNumAttr)
            (step.1 as NSString).draw(at: CGPoint(x: 148, y: rowTop + 2), withAttributes: stepTitleAttr)
            (step.2 as NSString).draw(at: CGPoint(x: 148, y: rowTop - 34), withAttributes: stepDescAttr)
        }

        // Bottom crisp sample snippet bar (ideal OCR extraction target)
        let codeRect = CGRect(x: 56, y: 54, width: width - 112, height: 76)
        let codePath = CGPath(roundedRect: codeRect, cornerWidth: 16, cornerHeight: 16, transform: nil)
        cg.setFillColor(NSColor(srgbRed: 0.94, green: 0.945, blue: 0.96, alpha: 1).cgColor)
        cg.addPath(codePath)
        cg.fillPath()

        let codeAttr: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 22, weight: .semibold),
            .foregroundColor: ink
        ]
        (L10n.tr("OCR 试选片段：PolaClip Studio 2026 · hello@polaclip.app") as NSString).draw(
            at: CGPoint(x: 84, y: 79),
            withAttributes: codeAttr
        )

        return rep.representation(using: .png, properties: [:])
    }
}
