import AppKit
import XCTest
@testable import PolaClip

final class TrayAppearanceTests: XCTestCase {
    private let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
    private let vis = CGRect(x: 0, y: 0, width: 1512, height: 944)

    // MARK: 暗盒宽度

    func testWidthRatioDefaultsAndRange() {
        XCTAssertEqual(TrayLayout.defaultWidthRatio, 0.72)
        XCTAssertEqual(TrayLayout.widthRatioRange, 0.45...0.94)
        XCTAssertEqual(TrayLayout.widthPresets.map(\.ratio), [0.55, 0.72, 0.88])
        XCTAssertEqual(TrayLayout.widthPresets.map(\.title), ["紧凑", "标准", "宽屏"])
        XCTAssertEqual(TrayLayout.clampRatio(0.1), 0.45)
        XCTAssertEqual(TrayLayout.clampRatio(1.5), 0.94)
        XCTAssertEqual(TrayLayout.clampRatio(0.6), 0.6)
    }

    func testWidthFollowsRatio() {
        for ratio in [0.45, 0.55, 0.72, 0.88, 0.94] {
            let f = TopGeometry.trayFrame(visibleFrame: vis, screenFrame: screen, anchorX: 756, widthRatio: ratio)
            XCTAssertEqual(f.width, max(520, (1512 * CGFloat(ratio)).rounded()), "ratio \(ratio)")
            XCTAssertGreaterThanOrEqual(f.minX, vis.minX + 16)
            XCTAssertLessThanOrEqual(f.maxX, vis.maxX - 16)
        }
        // Out-of-range ratios are clamped.
        let wide = TopGeometry.trayFrame(visibleFrame: vis, screenFrame: screen, anchorX: 756, widthRatio: 3)
        XCTAssertEqual(wide.width, (1512 * 0.94).rounded())
    }

    func testWidthNeverBelow520OrOffScreen() {
        let small = CGRect(x: 0, y: 0, width: 1024, height: 768)
        let v = CGRect(x: 0, y: 0, width: 1024, height: 744)
        let f = TopGeometry.trayFrame(visibleFrame: v, screenFrame: small, anchorX: 512, widthRatio: 0.45)
        XCTAssertEqual(f.width, 520)
        // A screen narrower than 520 + margins: fits inside the 16 pt margins.
        let tiny = CGRect(x: 0, y: 0, width: 500, height: 400)
        let t = TopGeometry.trayFrame(visibleFrame: tiny, screenFrame: tiny, anchorX: 250, widthRatio: 0.45)
        XCTAssertEqual(t.width, 468)
        XCTAssertEqual(t.minX, 16)
    }

    func testTrayClampsToSecondaryScreenEdges() {
        let ext = CGRect(x: 1512, y: 0, width: 1920, height: 1080)
        let v = CGRect(x: 1512, y: 0, width: 1920, height: 1055)
        let f = TopGeometry.trayFrame(visibleFrame: v, screenFrame: ext, anchorX: 3400, widthRatio: 0.88)
        XCTAssertEqual(f.maxX, v.maxX - 16, accuracy: 1)
        XCTAssertEqual(f.width, (1920 * 0.88).rounded())
    }

    // MARK: 卡片尺寸

    func testCardSizePresets() {
        XCTAssertEqual(CardSizePreset.default, .standard)
        XCTAssertEqual(CardSizePreset.allCases.map(\.title), ["小", "中", "大"])
        XCTAssertEqual(CardSizePreset.compact.size, CGSize(width: 138, height: 166))
        XCTAssertEqual(CardSizePreset.standard.size, CGSize(width: 164, height: 198))
        XCTAssertEqual(CardSizePreset.large.size, CGSize(width: 192, height: 232))
        for preset in CardSizePreset.allCases {
            XCTAssertEqual(preset.size.height / preset.size.width, 1.2, accuracy: 0.03, "\(preset)")
            XCTAssertEqual(CardSizePreset(rawValue: preset.rawValue), preset)
        }
    }

    func testTrayHeightScalesWithCardSize() {
        XCTAssertEqual(TrayLayout.height(card: .compact), 244)
        XCTAssertEqual(TrayLayout.height(card: .standard), 276)
        XCTAssertEqual(TrayLayout.height(card: .large), 310)
        for preset in CardSizePreset.allCases {
            let f = TopGeometry.trayFrame(visibleFrame: vis, screenFrame: screen, anchorX: 756, cardSize: preset)
            XCTAssertEqual(f.height, TrayLayout.topBarHeight + preset.size.height + TrayLayout.verticalPadding)
            XCTAssertEqual(f.maxY, vis.maxY - 6)
        }
    }

    // MARK: Rounded glass mask

    private func alpha(_ image: NSImage, size: CGSize, at p: CGPoint) -> CGFloat {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height),
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.clear.set()
        NSRect(origin: .zero, size: size).fill(using: .copy)
        // Stretched to the window size, as NSVisualEffectView does.
        image.draw(in: NSRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()
        return rep.colorAt(x: Int(p.x), y: Int(p.y))?.alphaComponent ?? -1
    }

    func testRoundedMaskImageIsStretchableNineSlice() {
        let img = makeRoundedMaskImage(cornerRadius: 22)
        XCTAssertEqual(img.capInsets.top, 22)
        XCTAssertEqual(img.capInsets.left, 22)
        XCTAssertEqual(img.capInsets.bottom, 22)
        XCTAssertEqual(img.capInsets.right, 22)
        XCTAssertEqual(img.resizingMode, .stretch)
        XCTAssertEqual(img.size, NSSize(width: 45, height: 45))
    }

    func testRoundedMaskImageClipsCornersWhenStretched() {
        let img = makeRoundedMaskImage(cornerRadius: 22)
        let size = CGSize(width: 600, height: 276)
        // The four outside corner pixels are transparent: no rectangular bleed.
        for p in [CGPoint(x: 1, y: 1), CGPoint(x: 598, y: 1), CGPoint(x: 1, y: 274), CGPoint(x: 598, y: 274)] {
            XCTAssertEqual(alpha(img, size: size, at: p), 0, accuracy: 0.01, "corner \(p)")
        }
        // Inside, along the edges and at the centre, the mask is opaque.
        for p in [CGPoint(x: 300, y: 138), CGPoint(x: 300, y: 1), CGPoint(x: 1, y: 138), CGPoint(x: 22, y: 22)] {
            XCTAssertEqual(alpha(img, size: size, at: p), 1, accuracy: 0.01, "inside \(p)")
        }
    }

    func testRoundedMaskImageHandlesZeroRadius() {
        let img = makeRoundedMaskImage(cornerRadius: 0)
        XCTAssertEqual(img.capInsets.top, 0)
        XCTAssertEqual(alpha(img, size: CGSize(width: 40, height: 20), at: CGPoint(x: 0, y: 0)), 1, accuracy: 0.01)
    }

    // MARK: Print LED

    func testPrintLEDIsOneCrispPulse() {
        XCTAssertEqual(NotchFeedback.printLEDLevel(at: 0), 0)
        XCTAssertEqual(NotchFeedback.printLEDLevel(at: NotchFeedback.printLEDStart - 0.01), 0)
        XCTAssertEqual(NotchFeedback.printLEDLevel(at: NotchFeedback.printLEDStart + 0.06), 1)
        // Dark again after 160 ms, and it never comes back.
        let end = NotchFeedback.printLEDStart + NotchFeedback.printLEDPulseDuration
        for t in stride(from: end + 0.001, through: 1.2, by: 0.01) {
            XCTAssertEqual(NotchFeedback.printLEDLevel(at: t), 0, "t \(t)")
        }
    }

    func testDevelopingIsSnappy() {
        XCTAssertEqual(DevelopingModifier.duration, 0.38)
        XCTAssertGreaterThan(DevelopingModifier.startSaturation, 0)
    }
}
