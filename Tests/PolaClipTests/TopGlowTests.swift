import XCTest
import AppKit
@testable import PolaClip

/// 3-mode hardware-adaptive top contour glow.
final class TopGlowGeometryTests: XCTestCase {
    // 14" M1 MacBook Pro at 1512×982: 38 pt safe-area top, 204 pt notch.
    let mbp = CGRect(x: 0, y: 0, width: 1512, height: 982)
    let left = CGRect(x: 0, y: 944, width: 654, height: 38)
    let right = CGRect(x: 858, y: 944, width: 654, height: 38)
    // External 2560×1440 display above-right of it, no notch.
    let ext = CGRect(x: 1512, y: -200, width: 2560, height: 1440)

    func testAutoPicksPhysicalNotchOnNotchedMacBook() {
        let g = TopGlowGeometry.resolve(style: .auto, screenFrame: mbp, safeAreaTop: 38, leftAux: left, rightAux: right)
        XCTAssertEqual(g.shape, .notch)
        XCTAssertTrue(g.isPhysical)
        // Exactly leftAux.maxX … rightAux.minX, safeAreaTop tall, flush with the top.
        XCTAssertEqual(g.rect, CGRect(x: 654, y: 982 - 38, width: 858 - 654, height: 38))
        XCTAssertEqual(g.cornerRadius, 10)
    }

    func testAutoPicksBarOnExternalScreen() {
        let g = TopGlowGeometry.resolve(style: .auto, screenFrame: ext, safeAreaTop: 0, leftAux: nil, rightAux: nil, zoneMidX: 2900)
        XCTAssertEqual(g.shape, .bar)
        XCTAssertFalse(g.isPhysical)
        XCTAssertEqual(g.rect.width, 148)
        XCTAssertEqual(g.rect.height, 3.5)
        XCTAssertEqual(g.rect.midX, 2900)
        XCTAssertEqual(g.rect.maxY, ext.maxY - 2)
        // Without a zone it centres on the screen.
        let c = TopGlowGeometry.resolve(style: .auto, screenFrame: ext, safeAreaTop: 0, leftAux: nil, rightAux: nil)
        XCTAssertEqual(c.rect.midX, ext.midX)
    }

    func testAutoUsesAFutureFloatingIslandCutout() {
        let cut = CGRect(x: ext.midX - 60, y: ext.maxY - 30, width: 120, height: 24)
        let g = TopGlowGeometry.resolve(style: .auto, screenFrame: ext, safeAreaTop: 0, leftAux: nil, rightAux: nil, islandCutout: cut)
        XCTAssertEqual(g.shape, .island)
        XCTAssertTrue(g.isPhysical)
        XCTAssertEqual(g.rect, cut)
    }

    func testExplicitNotchUsesHardwareOrSynthesizesAPreview() {
        let real = TopGlowGeometry.resolve(style: .notch, screenFrame: mbp, safeAreaTop: 38, leftAux: left, rightAux: right)
        XCTAssertEqual(real.rect, CGRect(x: 654, y: 944, width: 204, height: 38))
        XCTAssertTrue(real.isPhysical)
        let fake = TopGlowGeometry.resolve(style: .notch, screenFrame: ext, safeAreaTop: 0, leftAux: nil, rightAux: nil)
        XCTAssertEqual(fake.shape, .notch)
        XCTAssertFalse(fake.isPhysical)
        XCTAssertEqual(fake.rect.size, CGSize(width: 186, height: 32))
        XCTAssertEqual(fake.rect.maxY, ext.maxY)
        XCTAssertEqual(fake.rect.midX, ext.midX)
    }

    func testExplicitIslandAndBarOverrideTheNotch() {
        let island = TopGlowGeometry.resolve(style: .island, screenFrame: mbp, safeAreaTop: 38, leftAux: left, rightAux: right)
        XCTAssertEqual(island.shape, .island)
        XCTAssertEqual(island.rect.size, CGSize(width: 156, height: 26))
        XCTAssertEqual(island.rect.maxY, mbp.maxY - 6)
        XCTAssertEqual(island.rect.midX, mbp.midX)
        XCTAssertEqual(island.cornerRadius, 13)
        let bar = TopGlowGeometry.resolve(style: .bar, screenFrame: mbp, safeAreaTop: 38, leftAux: left, rightAux: right, zoneMidX: 500)
        XCTAssertEqual(bar.shape, .bar)
        XCTAssertEqual(bar.rect, CGRect(x: 500 - 74, y: 982 - 2 - 3.5, width: 148, height: 3.5))
        // Kept on screen near an edge.
        let edge = TopGlowGeometry.resolve(style: .bar, screenFrame: mbp, notch: nil, zoneMidX: 10)
        XCTAssertEqual(edge.rect.minX, 0)
    }

    func testPerScreenDualMonitorSetup() {
        let builtIn = TopGlowGeometry.resolve(style: .auto, screenFrame: mbp, safeAreaTop: 38, leftAux: left, rightAux: right)
        let external = TopGlowGeometry.resolve(style: .auto, screenFrame: ext, safeAreaTop: 0, leftAux: nil, rightAux: nil)
        XCTAssertEqual([builtIn.shape, external.shape], [.notch, .bar])
    }

    func testStyleTitlesAndDecoding() {
        XCTAssertEqual(TopGlowStyle.default, .auto)
        XCTAssertEqual(TopGlowStyle.allCases.map(\.title), ["自动", "经典刘海", "灵动岛", "顶部光条"])
        XCTAssertEqual(TopGlowStyle.resolve(nil), .auto)
        XCTAssertEqual(TopGlowStyle.resolve("bogus"), .auto)
        XCTAssertEqual(TopGlowStyle.resolve("island"), .island)
    }
}

final class TopGlowPathTests: XCTestCase {
    let notch = CGRect(x: 654, y: 944, width: 204, height: 38)

    func testNotchUContourHugsTheNotch1_5ptOutside() {
        let g = TopGlowGeometry(shape: .notch, rect: notch, cornerRadius: 10, isPhysical: true)
        let box = TopGlowPath.full(for: g).boundingBoxOfPath
        let wing = TopGlowPath.notchWingLength
        let sr = min(TopGlowPath.notchShoulderRadius, wing)
        let topY = notch.maxY - TopGlowPath.notchTopWingInset
        XCTAssertEqual(box.minX, notch.minX - 1.5 - sr - wing, accuracy: 0.01)
        XCTAssertEqual(box.maxX, notch.maxX + 1.5 + sr + wing, accuracy: 0.01)
        XCTAssertEqual(box.minY, notch.minY - 1.5, accuracy: 0.01)
        XCTAssertEqual(box.maxY, topY, accuracy: 0.01)   // wings 2pt inside the screen edge
        let h = TopGlowPath.notchHalves(notch)
        // Both halves start at the bottom centre and end at the top corners.
        XCTAssertEqual(h.left.boundingBoxOfPath.maxX, notch.midX, accuracy: 0.01)
        XCTAssertEqual(h.right.boundingBoxOfPath.minX, notch.midX, accuracy: 0.01)
        XCTAssertEqual(h.left.currentPoint.x, notch.minX - 1.5 - sr - wing, accuracy: 0.01)
        XCTAssertEqual(h.left.currentPoint.y, topY, accuracy: 0.01)
        XCTAssertEqual(h.right.currentPoint.x, notch.maxX + 1.5 + sr + wing, accuracy: 0.01)
        XCTAssertEqual(h.right.currentPoint.y, topY, accuracy: 0.01)
        // Mirror images.
        XCTAssertEqual(h.left.boundingBoxOfPath.width, h.right.boundingBoxOfPath.width, accuracy: 0.01)
        // (207/2 − 10) + π·10/2 + (36 − 1... wall) + π·8/2 + wing
        let wall = (topY - sr) - (notch.minY - 1.5) - 10
        XCTAssertEqual(h.halfLength, 93.5 + .pi * 5 + wall + .pi * sr / 2 + wing, accuracy: 0.01)
    }

    func testIslandOuterRingIsAClosedStadium2ptOutside() {
        let island = CGRect(x: 678, y: 950, width: 156, height: 26)
        let g = TopGlowGeometry(shape: .island, rect: island, cornerRadius: 13, isPhysical: false)
        let box = TopGlowPath.full(for: g).boundingBoxOfPath
        XCTAssertEqual(box.minX, island.minX - 2, accuracy: 0.01)
        XCTAssertEqual(box.maxX, island.maxX + 2, accuracy: 0.01)
        XCTAssertEqual(box.minY, island.minY - 2, accuracy: 0.01)
        XCTAssertEqual(box.maxY, island.maxY + 2, accuracy: 0.01)
        let h = TopGlowPath.islandHalves(island)
        // Left half closes at top centre, so the two halves form one ring.
        XCTAssertEqual(h.left.currentPoint.x, island.midX, accuracy: 0.01)
        XCTAssertEqual(h.left.currentPoint.y, island.maxY + 2, accuracy: 0.01)
        XCTAssertEqual(h.right.currentPoint.x, island.midX, accuracy: 0.01)
        // R = (26 + 4) / 2 = 15: (160 − 30) + 15π
        XCTAssertEqual(h.halfLength, 130 + 15 * .pi, accuracy: 0.01)
        XCTAssertEqual(h.left.boundingBoxOfPath.maxX, island.midX, accuracy: 0.01)
    }

    func testFixedBarGrowsFromTheCentreTo148pt() {
        let bar = CGRect(x: 2000, y: 1234.5, width: 148, height: 3.5)
        XCTAssertEqual(TopGlowPath.barPath(bar).boundingBoxOfPath.width, 148, accuracy: 0.01)
        XCTAssertEqual(TopGlowPath.barPath(bar).boundingBoxOfPath.height, 3.5, accuracy: 0.01)
        let start = TopGlowPath.barRect(bar, progress: HoverDwell.trailStart)
        XCTAssertEqual(start.width, 148 * 0.08, accuracy: 0.01)
        XCTAssertEqual(start.midX, bar.midX, accuracy: 0.01)
        XCTAssertEqual(TopGlowPath.barRect(bar, progress: 3).width, 148)
        let g = TopGlowGeometry(shape: .bar, rect: bar, cornerRadius: 1.75, isPhysical: false)
        XCTAssertNil(TopGlowPath.halves(for: g))
        XCTAssertEqual(TopGlowPath.full(for: g).boundingBoxOfPath.width, 148, accuracy: 0.01)
    }

    func testTracedLengthFollowsDwellProgress() {
        XCTAssertEqual(TopGlowPath.tracedLength(halfLength: 100, progress: 0.08), 8, accuracy: 0.001)
        XCTAssertEqual(TopGlowPath.tracedLength(halfLength: 100, progress: 1), 100)
        XCTAssertEqual(TopGlowPath.tracedLength(halfLength: 100, progress: -1), 0)
    }

    /// Renders the U trace and checks it lights from the bottom centre
    /// outward, symmetrically, reaching the bezel only at 100%.
    func testNotchTraceLightsOutwardFromTheBottomCentre() throws {
        // A 400×70 canvas holding a 160×38 notch flush with its top.
        let n = CGRect(x: 120, y: 32, width: 160, height: 38)
        let g = TopGlowGeometry(shape: .notch, rect: n, cornerRadius: 10, isPhysical: true)
        func render(_ progress: Double) throws -> (CGPoint) -> UInt8 {
            let w = 400, h = 70
            let ctx = try XCTUnwrap(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            TopGlowRenderer.drawTrace(ctx, g, progress: progress)
            let img = try XCTUnwrap(ctx.makeImage())
            let data = try XCTUnwrap(img.dataProvider?.data) as Data
            return { p in
                let x = Int(p.x), y = h - 1 - Int(p.y)   // image rows run top-down
                return data[y * img.bytesPerRow + x * 4 + 3]
            }
        }
        let bottomCentre = CGPoint(x: n.midX, y: n.minY - 1.5)
        let sr = min(TopGlowPath.notchShoulderRadius, TopGlowPath.notchWingLength)
        let midWingOff = sr + TopGlowPath.notchWingLength * 0.35
        let topY = n.maxY - TopGlowPath.notchTopWingInset
        let leftWing = CGPoint(x: n.minX - 1.5 - midWingOff, y: topY - 0.5)
        let rightWing = CGPoint(x: n.maxX + 1.5 + midWingOff, y: topY - 0.5)
        let early = try render(0.1)
        XCTAssertGreaterThan(early(bottomCentre), 130)
        XCTAssertLessThan(early(leftWing), 10)
        XCTAssertLessThan(early(rightWing), 10)
        let full = try render(1)
        XCTAssertGreaterThan(full(bottomCentre), 200)
        // The tapered 4pt wings cover only part of a pixel at this scale.
        XCTAssertGreaterThan(full(leftWing), 25)
        XCTAssertGreaterThan(full(rightWing), 25)
        XCTAssertLessThan(full(leftWing), full(bottomCentre))
        XCTAssertEqual(Int(full(leftWing)), Int(full(rightWing)), accuracy: 10)
        // Nothing drawn inside the black notch itself.
        XCTAssertLessThan(full(CGPoint(x: n.midX, y: n.midY)), 40)
    }

    func testNotchWingTaperProfileStaysConstantOnBottomAndTapersToTip() {
        for wing in [CGFloat(0), CGFloat(14), CGFloat(36), CGFloat(80)] {
            let samples = TopGlowPath.notchSamples(notch, wing: wing, dir: 1)
            XCTAssertGreaterThan(samples.count, 20)
            // Bottom edge stays at full width (1.0)
            XCTAssertEqual(samples[0].widthFactor, 1.0, accuracy: 0.001)
            XCTAssertEqual(samples[5].widthFactor, 1.0, accuracy: 0.001)
            // Upper/wing tip tapers cleanly down below 20% of base width
            XCTAssertLessThanOrEqual(samples.last!.widthFactor, 0.16)
            // Monotonically non-increasing from bottom center to outer tip
            for i in 1..<samples.count {
                XCTAssertLessThanOrEqual(samples[i].widthFactor, samples[i - 1].widthFactor + 0.0001)
            }
        }
    }

    func testCapturePulseIsASingleSmooth0_6sBloom() {
        XCTAssertEqual(TopGlowPulse.duration, 0.6)
        XCTAssertEqual(TopGlowPulse.level(at: 0, kind: .shutter), 0)
        let s = TopGlowPulse.start(for: .shutter)
        XCTAssertEqual(TopGlowPulse.level(at: s + 0.2, kind: .shutter), 1, accuracy: 0.001)
        XCTAssertEqual(TopGlowPulse.level(at: s + 0.6, kind: .shutter), 0)
        XCTAssertEqual(TopGlowPulse.level(at: 2, kind: .gentle), 0)
        XCTAssertGreaterThan(TopGlowPulse.level(at: TopGlowPulse.start(for: .gentle) + 0.2, kind: .gentle), 0.9)
        // Rises, then only falls.
        var last: CGFloat = 0
        var peaked = false
        for i in 1..<60 {
            let v = TopGlowPulse.level(at: s + Double(i) * 0.01, kind: .shutter)
            if peaked { XCTAssertLessThanOrEqual(v, last + 0.0001) } else if v < last { peaked = true }
            last = v
        }
    }
}

@MainActor
final class TopGlowWindowTests: XCTestCase {
    let mbp = CGRect(x: 0, y: 0, width: 1512, height: 982)

    func testHandlePanelIsTallEnoughAndAboveTheMenuBar() {
        XCTAssertEqual(TopHandlePanel.windowLevel.rawValue, NSWindow.Level.statusBar.rawValue + 1)
        XCTAssertEqual(TopHandlePanel.stripHeight(safeAreaTop: 0), 52)
        XCTAssertEqual(TopHandlePanel.stripHeight(safeAreaTop: 38), 60)
        let zone = TopGeometry.zones(screens: [mbp], menuBarHeights: [38], config: .default)[0]
        let glow = TopGlowGeometry.resolve(style: .auto, screenFrame: mbp, safeAreaTop: 38,
                                           leftAux: CGRect(x: 0, y: 944, width: 654, height: 38),
                                           rightAux: CGRect(x: 858, y: 944, width: 654, height: 38))
        let f = TopHandlePanel.frame(for: zone, glow: glow, safeAreaTop: 38)
        XCTAssertEqual(f.maxY, mbp.maxY)
        XCTAssertGreaterThanOrEqual(f.height, 60)
        // The whole U and its bloom fit in the window.
        XCTAssertTrue(f.contains(TopGlowPath.full(for: glow).boundingBoxOfPath))
        XCTAssertLessThanOrEqual(f.minY, glow.rect.minY - 1.5 - TopGlowPath.bloomBlur)
    }

    func testHandlePanelCoversAnIslandAwayFromAnOffCentreZone() {
        var cfg = TopTriggerConfig.default
        cfg.center = 0.25
        cfg.width = 0.15
        let zone = TopGeometry.zones(screens: [mbp], config: cfg)[0]
        let island = TopGlowGeometry.resolve(style: .island, screenFrame: mbp, notch: nil)
        let f = TopHandlePanel.frame(for: zone, glow: island)
        XCTAssertTrue(f.contains(TopGlowPath.full(for: island).boundingBoxOfPath))
    }

    func testShutterStageFollowsTheGlowShape() {
        let notch = CGRect(x: 654, y: 944, width: 204, height: 38)
        let hw = (rect: notch, hasNotch: true)
        let n = TopGlowGeometry(shape: .notch, rect: notch, cornerRadius: 10, isPhysical: true)
        let s1 = NotchShutterOverlay.stage(for: n, hardware: hw, screenFrame: mbp)
        XCTAssertEqual(s1.rect, notch)
        XCTAssertTrue(s1.hasNotch)
        let island = TopGlowGeometry.resolve(style: .island, screenFrame: mbp, notch: notch)
        let s2 = NotchShutterOverlay.stage(for: island, hardware: hw, screenFrame: mbp)
        XCTAssertTrue(s2.floating)
        XCTAssertEqual(s2.rect, island.rect)
        let ext = CGRect(x: 1512, y: -200, width: 2560, height: 1440)
        let bar = TopGlowGeometry.resolve(style: .auto, screenFrame: ext, notch: nil, zoneMidX: 2200)
        let s3 = NotchShutterOverlay.stage(for: bar, hardware: NotchGeometry.anchor(screenFrame: ext, safeAreaTop: 0, leftAux: nil, rightAux: nil),
                                           screenFrame: ext)
        XCTAssertFalse(s3.hasNotch)
        XCTAssertEqual(s3.rect.midX, 2200, accuracy: 1)
        let frame = NotchShutterOverlay.panelFrame(anchor: s3.rect, glow: bar, screenFrame: ext)
        XCTAssertTrue(frame.contains(bar.rect))
        XCTAssertEqual(frame.maxY, ext.maxY, accuracy: 1)
    }
}

/// `topGlowStyle` persists in a throwaway defaults suite — never the app's
/// real preferences.
@MainActor
final class TopGlowSettingsTests: XCTestCase {
    func testTopGlowStylePersists() throws {
        let suite = "polaclip.tests.topglow.\(UUID().uuidString)"
        let d = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { d.removePersistentDomain(forName: suite) }
        let s = PolaSettings(defaults: d)
        XCTAssertEqual(s.topGlowStyle, .auto)
        s.topGlowStyle = .island
        XCTAssertEqual(d.string(forKey: "edge.topGlowStyle"), "island")
        XCTAssertEqual(PolaSettings(defaults: d).topGlowStyle, .island)
        s.topGlowStyle = .bar
        XCTAssertEqual(PolaSettings(defaults: d).topGlowStyle, .bar)
        s.resetTopDefaults()
        XCTAssertEqual(PolaSettings(defaults: d).topGlowStyle, .auto)
        d.set("garbage", forKey: "edge.topGlowStyle")
        XCTAssertEqual(PolaSettings(defaults: d).topGlowStyle, .auto)
    }
}
