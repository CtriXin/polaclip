import XCTest
@testable import PolaClip

final class HoverTriggerTests: XCTestCase {
    let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)

    func makeHover(dwell: TimeInterval = HoverDwell.defaultDelay, side: EdgeSideSetting = .left) -> EdgeHoverTrigger {
        var cfg = EdgeHandleConfig.default
        cfg.side = side
        return EdgeHoverTrigger(zones: EdgeGeometry.zones(screens: [screen], config: cfg), dwell: dwell)
    }

    @discardableResult
    func hold(_ t: EdgeHoverTrigger, at p: CGPoint, from start: TimeInterval, for duration: TimeInterval,
              buttons: Bool = false) -> [EdgeHoverTrigger.Event] {
        var events: [EdgeHoverTrigger.Event] = []
        var time = start
        while time <= start + duration + 1e-9 {
            events += t.handle(point: p, time: time, buttonsDown: buttons)
            time += 1.0 / 60
        }
        return events
    }

    private func triggered(_ e: [EdgeHoverTrigger.Event]) -> Bool {
        e.contains { if case .triggered = $0 { return true } else { return false } }
    }

    // MARK: Settings model

    func testSideTriggerBehaviorTitlesAndApplicability() {
        XCTAssertEqual(SideTriggerBehavior.default, .zipper)
        XCTAssertEqual(SideTriggerBehavior.zipper.title, "贴边下拉（拉链）")
        XCTAssertEqual(SideTriggerBehavior.hover.title, "贴边悬停")
        XCTAssertFalse(SideTriggerBehavior.isApplicable(to: .top), "never shown in top mode")
        XCTAssertTrue([PlacementChoice.left, .right, .both].allSatisfy(SideTriggerBehavior.isApplicable(to:)))
    }

    func testHoverDwellClampsAndDefaults() {
        XCTAssertEqual(HoverDwell.defaultDelay, 0.16)
        XCTAssertEqual(HoverDwell.range, 0.05...0.60)
        XCTAssertEqual(HoverDwell.clamp(0.01), 0.05)
        XCTAssertEqual(HoverDwell.clamp(2), 0.60)
        XCTAssertEqual(HoverDwell.clamp(0.33), 0.33)
        XCTAssertEqual(HoverDwell.clamp(.nan), 0.16)
        XCTAssertEqual(HoverDwell.presets.map(\.title), ["极速", "跟手", "稳妥"])
        XCTAssertEqual(HoverDwell.presets.map(\.delay), [0.08, 0.16, 0.35])
        XCTAssertEqual(HoverDwell.label(0.16), "0.16s")
        XCTAssertEqual(HoverDwell.trackerInterval, 1.0 / 60.0, accuracy: 1e-12)
    }

    func testHistoryLimitClamp() {
        XCTAssertEqual(HistoryLimit.clamp(5), 20)
        XCTAssertEqual(HistoryLimit.clamp(1000), 300)
        XCTAssertEqual(HistoryLimit.clamp(64), 60)
        XCTAssertEqual(HistoryLimit.presets, [30, 60, 120, 240])
    }

    // MARK: Light trail

    func testLightTrailRunsFrom8PercentTo100() {
        XCTAssertEqual(HoverDwell.trail(elapsed: 0, dwell: 0.16), 0.08, accuracy: 1e-9)
        XCTAssertEqual(HoverDwell.trail(elapsed: 0.08, dwell: 0.16), 0.54, accuracy: 1e-9)
        XCTAssertEqual(HoverDwell.trail(elapsed: 1, dwell: 0.16), 1)
    }

    func testTopZoneLightsOnTheVeryFirstTick() {
        let zones = TopGeometry.zones(screens: [screen], menuBarHeights: [38], config: .default)
        let t = TopCenterTrigger(zones: zones, dwell: 0.35)
        let events = t.handle(point: CGPoint(x: 756, y: 981), time: 5, buttonsDown: false)
        XCTAssertEqual(events.first, .dwellBegan(zone: 0))
        XCTAssertGreaterThan(t.progress, 0, "lit immediately, no hidden debounce")
        XCTAssertEqual(t.progress, HoverDwell.trailStart, accuracy: 1e-9)
        XCTAssertEqual(events.last, .progress(HoverDwell.trailStart))
    }

    // MARK: Side hover machine

    func testSideHoverLightsImmediatelyAndOpensAfterTheDwell() {
        let t = makeHover(dwell: 0.16)
        let p = CGPoint(x: 2, y: 491)
        let first = t.handle(point: p, time: 0, buttonsDown: false)
        XCTAssertEqual(first.first, .dwellBegan(zone: 0))
        XCTAssertGreaterThan(t.progress, 0)
        XCTAssertEqual(t.state, .dwelling)
        hold(t, at: p, from: 1.0 / 60, for: 0.12)
        XCTAssertEqual(t.state, .dwelling)
        XCTAssertGreaterThan(t.progress, 0.7)
        let events = t.handle(point: p, time: 0.161, buttonsDown: false)
        XCTAssertEqual(events.last, .triggered(zone: 0, anchorY: 491))
        XCTAssertEqual(t.state, .triggered)
    }

    func testStillPointerFinishesTheHoverOnTick() {
        let t = makeHover(dwell: 0.20)
        t.handle(point: CGPoint(x: 1511, y: 400), time: 10, buttonsDown: false)
        XCTAssertEqual(t.state, .idle, "left handle only")
        let r = makeHover(dwell: 0.20, side: .right)
        r.handle(point: CGPoint(x: 1511, y: 400), time: 10, buttonsDown: false)
        XCTAssertEqual(r.tick(time: 10.1).count, 1)
        XCTAssertEqual(r.progress, HoverDwell.trail(elapsed: 0.1, dwell: 0.2), accuracy: 1e-6)
        XCTAssertEqual(r.tick(time: 10.21), [.triggered(zone: 0, anchorY: 400)])
    }

    func testFastPassThroughCancelsSilently() {
        let t = makeHover()
        // Sweeping down the edge at 600 pt/s.
        var y: CGFloat = 700
        var time: TimeInterval = 0
        var events: [EdgeHoverTrigger.Event] = []
        while y > 300 {
            events += t.handle(point: CGPoint(x: 3, y: y), time: time, buttonsDown: false)
            y -= 10
            time += 1.0 / 60
        }
        XCTAssertFalse(triggered(events))
        XCTAssertEqual(t.lastCancelReason, .fast)
        XCTAssertEqual(t.progress, 0)
    }

    func testMouseButtonCancelsAndNeverStarts() {
        let t = makeHover()
        let p = CGPoint(x: 2, y: 500)
        t.handle(point: p, time: 0, buttonsDown: false)
        XCTAssertEqual(t.state, .dwelling)
        XCTAssertEqual(t.handle(point: p, time: 0.05, buttonsDown: true), [.cancelled(.mouseDown)])
        XCTAssertEqual(t.state, .idle)
        XCTAssertFalse(triggered(hold(t, at: p, from: 0.06, for: 0.5, buttons: true)), "dragging along the edge never opens")
    }

    func testLeavingTheZoneCancels() {
        let t = makeHover()
        t.handle(point: CGPoint(x: 2, y: 500), time: 0, buttonsDown: false)
        XCTAssertEqual(t.handle(point: CGPoint(x: 60, y: 500), time: 0.1, buttonsDown: false), [.cancelled(.left)])
        XCTAssertEqual(t.progress, 0)
    }

    func testAfterCloseThePointerMustLeaveOnce() {
        let t = makeHover()
        let p = CGPoint(x: 2, y: 500)
        hold(t, at: p, from: 0, for: 0.2)
        XCTAssertEqual(t.state, .triggered)
        t.reset()
        XCTAssertFalse(triggered(hold(t, at: p, from: 1, for: 0.4)), "no re-open loop")
        t.handle(point: CGPoint(x: 80, y: 500), time: 2, buttonsDown: false)
        XCTAssertTrue(triggered(hold(t, at: p, from: 3, for: 0.2)))
    }

    func testHoverModeUsesTheCrispDismissal() {
        let crisp = DrawerDismissPolicy.forDrawer(top: false, sideHover: true)
        XCTAssertEqual(crisp.copyDelay, 0.35)
        XCTAssertEqual(crisp.exitBuffer, 28)
        XCTAssertEqual(crisp.exitDelay, 0.22)
        let zipper = DrawerDismissPolicy.forDrawer(top: false, sideHover: false)
        XCTAssertEqual(zipper.copyDelay, 0.8)
        XCTAssertEqual(DrawerDismissPolicy.forDrawer(top: true, sideHover: false).exitDelay, 0.22)
    }

    func testHoldingPausesTimersButOutsideClickStillCloses() {
        var p = DrawerDismissPolicy.topTray
        p.holding = true
        p.pointer(CGPoint(x: 5000, y: 5000), safeAreas: [CGRect(x: 0, y: 0, width: 100, height: 100)], at: 0)
        p.cardCopied(at: 0)
        XCTAssertFalse(p.shouldDismiss(at: 10))
        p.outsideClick()
        XCTAssertTrue(p.shouldDismiss(at: 10))
    }

    // MARK: Multi-monitor window placement

    func testSettingsCentresInsideScreen2VisibleFrame() {
        // Screen 2 sits to the right of the MacBook, with its own menu bar.
        let screen2Visible = CGRect(x: 1512, y: -200, width: 2560, height: 1415)
        let size = CGSize(width: 640, height: 660)
        let o = WindowPlacement.centeredOrigin(size: size, in: screen2Visible)
        let frame = CGRect(origin: o, size: size)
        XCTAssertTrue(screen2Visible.contains(frame))
        XCTAssertEqual(frame.midX, screen2Visible.midX, accuracy: 1)
        XCTAssertEqual(frame.midY, screen2Visible.midY, accuracy: 1)
        XCTAssertFalse(frame.intersects(CGRect(x: 0, y: 0, width: 1512, height: 982)), "not on screen 1")
    }

    func testOversizedWindowStaysCentred() {
        let vis = CGRect(x: -1280, y: 0, width: 600, height: 500)
        let o = WindowPlacement.centeredOrigin(size: CGSize(width: 640, height: 660), in: vis)
        XCTAssertEqual(o.x, vis.midX - 320, accuracy: 1)
        XCTAssertEqual(o.y, vis.midY - 330, accuracy: 1)
    }

    func testAlreadyVisibleSettingsWindowDoesNotJumpScreens() {
        XCTAssertTrue(WindowPlacement.shouldReposition(isNew: true, isVisible: false))
        XCTAssertTrue(WindowPlacement.shouldReposition(isNew: false, isVisible: false))
        XCTAssertFalse(WindowPlacement.shouldReposition(isNew: false, isVisible: true))
    }
}
