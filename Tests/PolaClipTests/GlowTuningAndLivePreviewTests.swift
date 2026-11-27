import XCTest
import AppKit
@testable import PolaClip

/// 刘海两翼长度 / 外接屏光条长度 / 光带粗细: clamping, persistence (in a
/// throwaway defaults suite, never the app's real preferences), reset and
/// the contour each value draws.
@MainActor
final class GlowTuningSettingsTests: XCTestCase {
    private var suite = ""
    private var d: UserDefaults!

    override func setUp() {
        super.setUp()
        suite = "polaclip.tests.glowtuning.\(UUID().uuidString)"
        d = UserDefaults(suiteName: suite)
    }

    override func tearDown() {
        d.removePersistentDomain(forName: suite)
        d = nil
        super.tearDown()
    }

    func testDefaults() {
        let s = PolaSettings(defaults: d)
        XCTAssertEqual(s.notchWingLength, 14)
        XCTAssertEqual(s.externalBarLength, 148)
        XCTAssertEqual(s.glowLineWidth, 2.2, accuracy: 0.0001)
        XCTAssertTrue(s.livePreview)
        XCTAssertEqual(s.glowTuning, .default)
    }

    func testValuesClampToTheirRanges() {
        let s = PolaSettings(defaults: d)
        s.notchWingLength = -10
        XCTAssertEqual(s.notchWingLength, 0)
        s.notchWingLength = 500
        XCTAssertEqual(s.notchWingLength, 80)
        s.externalBarLength = 10
        XCTAssertEqual(s.externalBarLength, 80)
        s.externalBarLength = 9999
        XCTAssertEqual(s.externalBarLength, 360)
        s.glowLineWidth = 0.2
        XCTAssertEqual(s.glowLineWidth, 1.5)
        s.glowLineWidth = 12
        XCTAssertEqual(s.glowLineWidth, 4.5)
        XCTAssertEqual(d.double(forKey: "edge.glow.notchWingLength"), 80)
        XCTAssertEqual(d.double(forKey: "edge.glow.externalBarLength"), 360)
        XCTAssertEqual(d.double(forKey: "edge.glow.lineWidth"), 4.5)
        // Out-of-range stored values are clamped on load too.
        d.set(-3, forKey: "edge.glow.notchWingLength")
        d.set(1000, forKey: "edge.glow.externalBarLength")
        d.set(0, forKey: "edge.glow.lineWidth")
        let r = PolaSettings(defaults: d)
        XCTAssertEqual(r.notchWingLength, 0)
        XCTAssertEqual(r.externalBarLength, 360)
        XCTAssertEqual(r.glowLineWidth, 1.5)
        // The struct clamps on its own as well.
        let t = TopGlowTuning(wingLength: 99, barLength: 1, lineWidth: .nan)
        XCTAssertEqual(t.wingLength, 80)
        XCTAssertEqual(t.barLength, 80)
        XCTAssertEqual(t.lineWidth, 1.5)
    }

    func testValuesPersist() {
        let s = PolaSettings(defaults: d)
        s.notchWingLength = 36
        s.externalBarLength = 240
        s.glowLineWidth = 3.4
        s.livePreview = false
        let r = PolaSettings(defaults: d)
        XCTAssertEqual(r.notchWingLength, 36)
        XCTAssertEqual(r.externalBarLength, 240)
        XCTAssertEqual(r.glowLineWidth, 3.4, accuracy: 0.0001)
        XCTAssertFalse(r.livePreview)
        XCTAssertEqual(r.glowTuning.wingLength, 36)
        XCTAssertEqual(r.glowTuning.barLength, 240)
        XCTAssertEqual(r.glowTuning.lineWidth, 3.4, accuracy: 0.0001)
    }

    func testResetEdgeAndTopDefaultsRestoreGlow() {
        let s = PolaSettings(defaults: d)
        s.notchWingLength = 80
        s.externalBarLength = 360
        s.glowLineWidth = 4.5
        s.resetEdgeDefaults()
        XCTAssertEqual(s.notchWingLength, 14)
        XCTAssertEqual(s.externalBarLength, 148)
        XCTAssertEqual(s.glowLineWidth, 2.2, accuracy: 0.0001)
        s.notchWingLength = 0
        s.externalBarLength = 80
        s.glowLineWidth = 1.5
        s.resetTopDefaults()
        XCTAssertEqual(PolaSettings(defaults: d).glowTuning, .default)
    }
}

final class GlowTuningGeometryTests: XCTestCase {
    let notch = CGRect(x: 654, y: 944, width: 204, height: 38)
    let mbp = CGRect(x: 0, y: 0, width: 1512, height: 982)
    let ext = CGRect(x: 1512, y: -200, width: 2560, height: 1440)

    private func notchBox(wing: CGFloat) -> CGRect {
        let tuning = TopGlowTuning(wingLength: wing, barLength: 148, lineWidth: 2.2)
        let g = TopGlowGeometry.resolve(style: .notch, screenFrame: mbp, notch: notch, tuning: tuning)
        XCTAssertEqual(g.wingLength, wing)
        return TopGlowPath.full(for: g).boundingBoxOfPath
    }

    func testWingLengthDrivesTheNotchContourWidth() {
        // 0 pt: a pure U, no shoulder flare, exactly the notch + 1.5 pt.
        let u = notchBox(wing: 0)
        XCTAssertEqual(u.minX, notch.minX - 1.5, accuracy: 0.01)
        XCTAssertEqual(u.maxX, notch.maxX + 1.5, accuracy: 0.01)
        // 14 pt (default): shoulder 8 + wing 14 each side.
        let lip = notchBox(wing: 14)
        XCTAssertEqual(lip.width, notch.width + 3 + 2 * (8 + 14), accuracy: 0.01)
        // 80 pt: full wings.
        let full = notchBox(wing: 80)
        XCTAssertEqual(full.minX, notch.minX - 1.5 - 8 - 80, accuracy: 0.01)
        XCTAssertEqual(full.maxX, notch.maxX + 1.5 + 8 + 80, accuracy: 0.01)
        XCTAssertEqual(full.maxY, notch.maxY - TopGlowPath.notchTopWingInset, accuracy: 0.01)
        XCTAssertEqual(full.minY, notch.minY - 1.5, accuracy: 0.01)
        // Small wings shrink the shoulder with them (smooth from the U).
        let tiny = notchBox(wing: 4)
        XCTAssertEqual(tiny.width, notch.width + 3 + 2 * (4 + 4), accuracy: 0.01)
        // The traced half length grows by exactly the extra wing.
        let a = TopGlowPath.notchHalves(notch, wing: 20).halfLength
        let b = TopGlowPath.notchHalves(notch, wing: 60).halfLength
        XCTAssertEqual(b - a, 40, accuracy: 0.01)
    }

    func testBarLengthDrivesTheExternalBar() {
        for len in [80.0, 148.0, 260.0, 360.0] {
            let tuning = TopGlowTuning(wingLength: 14, barLength: CGFloat(len), lineWidth: 2.2)
            let g = TopGlowGeometry.resolve(style: .auto, screenFrame: ext, safeAreaTop: 0, leftAux: nil, rightAux: nil,
                                            zoneMidX: 2900, tuning: tuning)
            XCTAssertEqual(g.shape, .bar)
            XCTAssertEqual(g.rect.width, CGFloat(len), accuracy: 0.01)
            XCTAssertEqual(g.rect.midX, 2900, accuracy: 0.01)
            XCTAssertEqual(TopGlowPath.full(for: g).boundingBoxOfPath.width, CGFloat(len), accuracy: 0.01)
        }
        // The forced 顶部光条 on a notched screen uses it too, kept on screen.
        let wide = TopGlowTuning(wingLength: 14, barLength: 360, lineWidth: 2.2)
        let edge = TopGlowGeometry.resolve(style: .bar, screenFrame: mbp, notch: notch, zoneMidX: 10, tuning: wide)
        XCTAssertEqual(edge.rect.width, 360, accuracy: 0.01)
        XCTAssertEqual(edge.rect.minX, mbp.minX)
    }

    func testLineWidthScalesBloomAndPaintBounds() {
        XCTAssertEqual(TopGlowPath.bloomBlur(lineWidth: 2.2), 9.9, accuracy: 0.001)
        XCTAssertEqual(TopGlowPath.bloomBlur(lineWidth: 4.5), 20.25, accuracy: 0.001)
        XCTAssertEqual(TopGlowPath.bloomMargin(lineWidth: 2.2), 14)
        let thin = TopGlowGeometry.resolve(style: .notch, screenFrame: mbp, notch: notch,
                                           tuning: TopGlowTuning(wingLength: 14, barLength: 148, lineWidth: 1.5))
        let thick = TopGlowGeometry.resolve(style: .notch, screenFrame: mbp, notch: notch,
                                            tuning: TopGlowTuning(wingLength: 14, barLength: 148, lineWidth: 4.5))
        XCTAssertEqual(thick.lineWidth, 4.5)
        XCTAssertGreaterThan(thick.paintBounds.width, thin.paintBounds.width)
        let contour = TopGlowPath.full(for: thick).boundingBoxOfPath
        XCTAssertLessThanOrEqual(thick.paintBounds.minY, contour.minY - TopGlowPath.bloomBlur(lineWidth: 4.5))
        // The bar thickens with the stroke.
        let bar = TopGlowGeometry.resolve(style: .bar, screenFrame: ext, notch: nil,
                                          tuning: TopGlowTuning(wingLength: 14, barLength: 148, lineWidth: 4.5))
        XCTAssertEqual(bar.rect.height, 5.8, accuracy: 0.001)
        // Moving / re-cutting a geometry keeps its tuning.
        XCTAssertEqual(thick.offsetBy(dx: 5, dy: 5).lineWidth, 4.5)
        XCTAssertEqual(thick.with(rect: notch.insetBy(dx: -4, dy: -4)).wingLength, 14)
    }

    func testTopHandlePanelGrowsWithWingsAndBloom() {
        let zones = TopGeometry.zones(screens: [mbp], menuBarHeights: [38], config: .default)
        let zone = try! XCTUnwrap(zones.first)
        let short = TopGlowGeometry.resolve(style: .notch, screenFrame: mbp, notch: notch,
                                            tuning: TopGlowTuning(wingLength: 0, barLength: 148, lineWidth: 2.2))
        let long = TopGlowGeometry.resolve(style: .notch, screenFrame: mbp, notch: notch,
                                           tuning: TopGlowTuning(wingLength: 80, barLength: 148, lineWidth: 4.5))
        let f = TopHandlePanel.frame(for: zone, glow: long, safeAreaTop: 38)
        XCTAssertTrue(f.contains(TopGlowPath.full(for: long).boundingBoxOfPath))
        XCTAssertGreaterThanOrEqual(TopHandlePanel.frame(for: zone, glow: long, safeAreaTop: 38).height,
                                    TopHandlePanel.frame(for: zone, glow: short, safeAreaTop: 38).height)
    }
}

/// 实时联调预览: the tray never folds itself away while Settings previews
/// it, and the normal rules come back the moment the preview ends.
final class SettingsPreviewDismissTests: XCTestCase {
    let tray = CGRect(x: 300, y: 600, width: 900, height: 260)

    func testPreviewSuppressesOutsideClickLeaveAndCopy() {
        for base in [DrawerDismissPolicy.topTray, .sideDrawer, .forDrawer(top: false, sideHover: true)] {
            var p = base
            p.settingsPreview = true
            p.outsideClick()
            XCTAssertFalse(p.shouldDismiss(at: 0))
            p.pointer(CGPoint(x: 20, y: 20), safeAreas: [tray], at: 0)   // far outside
            XCTAssertNil(p.exitDeadline)
            XCTAssertFalse(p.shouldDismiss(at: 10))
            p.cardCopied(at: 10)
            XCTAssertNil(p.copyDeadline)
            XCTAssertFalse(p.shouldDismiss(at: 20))
        }
    }

    func testEnteringPreviewCancelsPendingDismissal() {
        var p = DrawerDismissPolicy.topTray
        p.pointer(CGPoint(x: 20, y: 20), safeAreas: [tray], at: 0)
        p.cardCopied(at: 0)
        p.outsideClick()
        XCTAssertTrue(p.shouldDismiss(at: 0))
        p.settingsPreview = true
        XCTAssertNil(p.exitDeadline)
        XCTAssertNil(p.copyDeadline)
        XCTAssertFalse(p.shouldDismiss(at: 5))
    }

    func testEndingPreviewRestoresNormalDismissal() {
        var p = DrawerDismissPolicy.topTray
        p.settingsPreview = true
        p.outsideClick()
        p.pointer(CGPoint(x: 20, y: 20), safeAreas: [tray], at: 0)
        p.settingsPreview = false
        // Nothing stale from the preview fires on its own.
        XCTAssertFalse(p.shouldDismiss(at: 5))
        // Outside click: 0 ms again.
        var click = p
        click.outsideClick()
        XCTAssertTrue(click.shouldDismiss(at: 5))
        // Leaving: 0.22 s again.
        var leave = p
        leave.pointer(CGPoint(x: 20, y: 20), safeAreas: [tray], at: 6)
        XCTAssertFalse(leave.shouldDismiss(at: 6.1))
        XCTAssertTrue(leave.shouldDismiss(at: 6.23))
        // Copy: 0.35 s again.
        var copy = p
        copy.cardCopied(at: 7)
        XCTAssertTrue(copy.shouldDismiss(at: 7.36))
    }

    func testPinStillWinsAfterPreview() {
        var p = DrawerDismissPolicy.topTray
        p.pinned = true
        p.settingsPreview = true
        p.settingsPreview = false
        p.outsideClick()
        XCTAssertFalse(p.shouldDismiss(at: 1))
    }
}

/// 实时联调预览 on / off and the Settings window stepping out of the tray's way.
@MainActor
final class SettingsLivePreviewLayoutTests: XCTestCase {
    let vf = CGRect(x: 0, y: 0, width: 1512, height: 944)

    func testPreviewRunsOnlyOnVisibleEdgeTabWithToggleOn() {
        XCTAssertTrue(SettingsWindowController.wantsLivePreview(windowVisible: true, tab: .edge, livePreview: true))
        XCTAssertFalse(SettingsWindowController.wantsLivePreview(windowVisible: true, tab: .edge, livePreview: true, appActive: false))
        XCTAssertFalse(SettingsWindowController.wantsLivePreview(windowVisible: true, tab: .general, livePreview: true))
        XCTAssertFalse(SettingsWindowController.wantsLivePreview(windowVisible: true, tab: .edge, livePreview: false))
        XCTAssertFalse(SettingsWindowController.wantsLivePreview(windowVisible: false, tab: .edge, livePreview: true))
    }

    func testTopGlowStyleControlsConditionalVisibility() {
        // Explicit bar hides notch wing length; explicit notch hides bar length; island hides both.
        XCTAssertEqual(TopGlowStyle.bar.visibleControls(resolvedShapes: [.notch]),
                       .init(showsWingLength: false, showsBarLength: true, showsLineWidth: true))
        XCTAssertEqual(TopGlowStyle.notch.visibleControls(resolvedShapes: [.bar]),
                       .init(showsWingLength: true, showsBarLength: false, showsLineWidth: true))
        XCTAssertEqual(TopGlowStyle.island.visibleControls(resolvedShapes: [.notch, .bar]),
                       .init(showsWingLength: false, showsBarLength: false, showsLineWidth: true))
        // Auto adapts to the actual connected screens.
        XCTAssertEqual(TopGlowStyle.auto.visibleControls(resolvedShapes: [.bar]),
                       .init(showsWingLength: false, showsBarLength: true, showsLineWidth: true))
        XCTAssertEqual(TopGlowStyle.auto.visibleControls(resolvedShapes: [.notch]),
                       .init(showsWingLength: true, showsBarLength: false, showsLineWidth: true))
        XCTAssertEqual(TopGlowStyle.auto.visibleControls(resolvedShapes: [.notch, .bar]),
                       .init(showsWingLength: true, showsBarLength: true, showsLineWidth: true))
    }

    func testTopTrayNudgesSettingsDown() {
        let tray = CGRect(x: 300, y: 640, width: 900, height: 270)
        let window = CGRect(x: 436, y: 142, width: 640, height: 660)   // maxY 802 > 628
        let o = try! XCTUnwrap(SettingsWindowController.nudgedOrigin(window: window, tray: tray, layout: .top,
                                                                     side: .left, visibleFrame: vf))
        XCTAssertEqual(o.x, window.minX)
        // Clamped at visibleFrame.minY + 12 when the window is too tall to clear it.
        XCTAssertEqual(o.y, 12)
        let short = CGRect(x: 436, y: 300, width: 640, height: 400)
        let o2 = try! XCTUnwrap(SettingsWindowController.nudgedOrigin(window: short, tray: tray, layout: .top,
                                                                      side: .left, visibleFrame: vf))
        XCTAssertEqual(o2.y + short.height, tray.minY - 12)
        // Already clear: stays put.
        let clear = CGRect(x: 436, y: 20, width: 640, height: 400)
        XCTAssertNil(SettingsWindowController.nudgedOrigin(window: clear, tray: tray, layout: .top,
                                                           side: .left, visibleFrame: vf))
    }

    func testSideDrawerSlidesSettingsSideways() {
        let drawer = CGRect(x: 10, y: 140, width: 320, height: 680)
        let window = CGRect(x: 200, y: 142, width: 640, height: 660)
        let o = try! XCTUnwrap(SettingsWindowController.nudgedOrigin(window: window, tray: drawer, layout: .side,
                                                                     side: .left, visibleFrame: vf))
        XCTAssertEqual(o.x, drawer.maxX + 12)
        XCTAssertEqual(o.y, window.minY)
        let right = CGRect(x: vf.maxX - 330, y: 140, width: 320, height: 680)
        let o2 = try! XCTUnwrap(SettingsWindowController.nudgedOrigin(window: CGRect(x: 800, y: 142, width: 640, height: 660),
                                                                      tray: right, layout: .side, side: .right, visibleFrame: vf))
        XCTAssertEqual(o2.x + 640, right.minX - 12)
    }
}
