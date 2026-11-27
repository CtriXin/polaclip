import XCTest
@testable import PolaClip

final class TopCenterTriggerTests: XCTestCase {
    /// A 1512×982 MacBook screen with a 38 pt (notched) menu bar.
    let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)

    func makeTrigger(dwell: TimeInterval = 0.22, glide: Bool = false) -> TopCenterTrigger {
        let zones = TopGeometry.zones(screens: [screen], menuBarHeights: [38], config: .default)
        return TopCenterTrigger(zones: zones, dwell: dwell, glide: glide)
    }

    /// Holds the pointer still at `p`, sampled every 10 ms for `duration`.
    @discardableResult
    func hold(_ t: TopCenterTrigger, at p: CGPoint, from start: TimeInterval, for duration: TimeInterval,
              buttons: Bool = false) -> [TopCenterTrigger.Event] {
        var events: [TopCenterTrigger.Event] = []
        var time = start
        while time <= start + duration + 1e-9 {
            events += t.handle(point: p, time: time, buttonsDown: buttons)
            time += 0.01
        }
        return events
    }

    private func triggered(_ events: [TopCenterTrigger.Event]) -> Bool {
        events.contains { if case .triggered = $0 { return true } else { return false } }
    }

    // MARK: Defaults & geometry

    func testTopCentreIsTheDefaultPlacement() {
        XCTAssertEqual(TriggerPlacement.default, .top)
        let c = TopTriggerConfig.default
        XCTAssertEqual(c.center, 0.50)
        XCTAssertEqual(c.width, 0.32)
        XCTAssertEqual(c.dwell, 0.16)
        XCTAssertEqual(TopTriggerConfig.dwellPresets, [0.08, 0.16, 0.35])
        XCTAssertEqual(TopTriggerConfig.dwellRange, 0.05...0.60)
        XCTAssertEqual(TopTriggerConfig.centerRange, 0.25...0.75)
        XCTAssertEqual(TopTriggerConfig.widthRange, 0.15...0.60)
    }

    func testPlacementChoiceRoundTrips() {
        XCTAssertEqual(PlacementChoice(placement: .top, side: .left), .top)
        XCTAssertEqual(PlacementChoice(placement: .side, side: .right), .right)
        XCTAssertEqual(PlacementChoice.both.placement, .side)
        XCTAssertEqual(PlacementChoice.both.side, .both)
        XCTAssertNil(PlacementChoice.top.side)
        XCTAssertEqual(PlacementChoice.allCases.map(\.title), ["顶部正中（推荐）", "左侧", "右侧", "双侧"])
    }

    func testDefaultZoneIsTheMiddle32PercentOfTheTopEdge() throws {
        let z = try XCTUnwrap(TopGeometry.zones(screens: [screen], menuBarHeights: [38], config: .default).first)
        XCTAssertEqual(z.minX, 1512 * 0.34, accuracy: 0.5)
        XCTAssertEqual(z.maxX, 1512 * 0.66, accuracy: 0.5)
        XCTAssertTrue(z.contains(CGPoint(x: 756, y: 981)))
        XCTAssertTrue(z.contains(CGPoint(x: 756, y: 982)))
        XCTAssertFalse(z.contains(CGPoint(x: 756, y: 960)))   // menu bar, but below the hit strip
        XCTAssertFalse(z.contains(CGPoint(x: 200, y: 981)))   // app menus on the left
        XCTAssertFalse(z.contains(CGPoint(x: 1400, y: 981)))  // status icons on the right
        XCTAssertEqual(z.menuBarBottom, 944)
    }

    func testSpanStaysOnScreen() {
        var c = TopTriggerConfig.default
        c.center = 0.25
        c.width = 0.6
        let s = c.span
        XCTAssertEqual(s.left, 0, accuracy: 1e-9)
        XCTAssertEqual(s.right, 0.6, accuracy: 1e-9)
    }

    func testEveryDisplayGetsItsOwnZoneSoTheTriggerFollowsThePointer() {
        // External display to the LEFT of the MacBook (negative x), taller.
        let ext = CGRect(x: -2560, y: 0, width: 2560, height: 1440)
        let zones = TopGeometry.zones(screens: [screen, ext], menuBarHeights: [38, 25], config: .default)
        XCTAssertEqual(zones.count, 2)
        XCTAssertEqual(zones[1].midX, -1280, accuracy: 0.5)
        let t = TopCenterTrigger(zones: zones)
        let events = hold(t, at: CGPoint(x: -1280, y: 1439.5), from: 0, for: 0.3)
        XCTAssertTrue(events.contains(.triggered(zone: 1, anchorX: -1280)))
        // The seam between the displays and the left edge (Chrome vertical tabs) are nowhere near a zone.
        XCTAssertFalse(zones.contains { $0.contains(CGPoint(x: 2, y: 600)) })
        XCTAssertFalse(zones.contains { $0.contains(CGPoint(x: -1, y: 981)) })
    }

    // MARK: Dwell

    func testOpensAfterResting022s() {
        let t = makeTrigger()
        let p = CGPoint(x: 760, y: 981)
        hold(t, at: p, from: 0, for: 0.20)
        XCTAssertEqual(t.state, .dwelling)
        XCTAssertGreaterThan(t.progress, 0.85)
        let events = t.handle(point: p, time: 0.221, buttonsDown: false)
        XCTAssertEqual(events.last, .triggered(zone: 0, anchorX: 760))
        XCTAssertEqual(t.state, .triggered)
    }

    func testStillPointerFinishesItsDwellOnTick() {
        let t = makeTrigger()
        t.handle(point: CGPoint(x: 700, y: 982), time: 10, buttonsDown: false)
        let mid = t.tick(time: 10.15)
        XCTAssertEqual(mid.count, 1)
        XCTAssertEqual(t.state, .dwelling)
        XCTAssertEqual(t.progress, HoverDwell.trail(elapsed: 0.15, dwell: 0.22), accuracy: 0.01)
        XCTAssertEqual(t.tick(time: 10.23), [.triggered(zone: 0, anchorX: 700)])
    }

    func testCustomDwellPresets() {
        for dwell in TopTriggerConfig.dwellPresets {
            let t = makeTrigger(dwell: dwell)
            hold(t, at: CGPoint(x: 756, y: 981), from: 0, for: dwell - 0.03)
            XCTAssertEqual(t.state, .dwelling, "dwell \(dwell)")
            hold(t, at: CGPoint(x: 756, y: 981), from: dwell - 0.02, for: 0.03)
            XCTAssertEqual(t.state, .triggered, "dwell \(dwell)")
        }
    }

    func testFastPassThroughIsIgnored() {
        let t = makeTrigger()
        // Sweeping along the top edge across the whole zone at 600 pt/s.
        var x: CGFloat = 400
        var time: TimeInterval = 0
        var events: [TopCenterTrigger.Event] = []
        while x < 1150 {
            events += t.handle(point: CGPoint(x: x, y: 981), time: time, buttonsDown: false)
            x += 6
            time += 0.01
        }
        XCTAssertFalse(triggered(events))
        // A diagonal fling up through the zone and straight back down.
        let t2 = makeTrigger()
        var ev2: [TopCenterTrigger.Event] = []
        for i in 0..<12 {
            let y = 900 + CGFloat(min(i, 6)) * 14 - CGFloat(max(0, i - 6)) * 14
            ev2 += t2.handle(point: CGPoint(x: 700 + CGFloat(i) * 8, y: min(982, y)), time: Double(i) * 0.01, buttonsDown: false)
        }
        XCTAssertFalse(triggered(ev2))
        XCTAssertNotEqual(t2.state, .triggered)
    }

    func testSlowingDownInsideTheZoneStillOpens() {
        let t = makeTrigger()
        var time: TimeInterval = 0
        // Arrive fast (500 pt/s), then drift slowly (100 pt/s) for 0.3 s.
        for i in 0..<5 { t.handle(point: CGPoint(x: 600 + CGFloat(i) * 5, y: 981), time: time, buttonsDown: false); time += 0.01 }
        var events: [TopCenterTrigger.Event] = []
        var x: CGFloat = 625
        for _ in 0..<30 { events += t.handle(point: CGPoint(x: x, y: 981), time: time, buttonsDown: false); x += 1; time += 0.01 }
        XCTAssertTrue(triggered(events))
    }

    func testHeldMouseButtonNeverOpens() {
        let t = makeTrigger()
        let events = hold(t, at: CGPoint(x: 756, y: 981), from: 0, for: 0.6, buttons: true)
        XCTAssertFalse(triggered(events))
        XCTAssertEqual(t.state, .idle)
    }

    func testLeavingTheZoneResetsTheDwell() {
        let t = makeTrigger()
        hold(t, at: CGPoint(x: 756, y: 981), from: 0, for: 0.15)
        XCTAssertEqual(t.handle(point: CGPoint(x: 756, y: 930), time: 0.16, buttonsDown: false), [.reset])
        hold(t, at: CGPoint(x: 756, y: 981), from: 0.17, for: 0.15)
        XCTAssertEqual(t.state, .dwelling)   // needs a fresh 0.22 s
    }

    // MARK: Menu bar click suppression

    func testMenuBarClickSuppressesUntilThePointerLeavesTheMenuBar() {
        let t = makeTrigger()
        // Click the menu bar right at the top centre, then rest there.
        XCTAssertEqual(t.mouseDown(at: CGPoint(x: 756, y: 970), time: 0), [.suppressed])
        XCTAssertTrue(t.isSuppressed)
        let events = hold(t, at: CGPoint(x: 756, y: 981), from: 0.05, for: 1.0)
        XCTAssertFalse(triggered(events))
        XCTAssertEqual(t.state, .suppressed)
        // Moving around inside the menu bar keeps it silent.
        hold(t, at: CGPoint(x: 500, y: 950), from: 1.1, for: 0.1)
        XCTAssertEqual(t.state, .suppressed)
        // Leaving the menu bar lifts it; coming back and resting opens again.
        XCTAssertEqual(t.handle(point: CGPoint(x: 756, y: 900), time: 1.3, buttonsDown: false), [.reset])
        XCTAssertFalse(t.isSuppressed)
        let again = hold(t, at: CGPoint(x: 756, y: 981), from: 1.4, for: 0.3)
        XCTAssertTrue(triggered(again))
    }

    func testClickOutsideTheMenuBarJustCancelsTheDwell() {
        let t = makeTrigger()
        hold(t, at: CGPoint(x: 756, y: 981), from: 0, for: 0.1)
        XCTAssertEqual(t.mouseDown(at: CGPoint(x: 756, y: 500), time: 0.11), [.reset])
        XCTAssertFalse(t.isSuppressed)
    }

    func testMenuBarClickWhileTheTrayIsOpenSuppressesAfterItCloses() {
        let t = makeTrigger()
        hold(t, at: CGPoint(x: 756, y: 981), from: 0, for: 0.3)
        XCTAssertEqual(t.state, .triggered)
        t.mouseDown(at: CGPoint(x: 300, y: 970), time: 1)   // opening an app menu dismisses the tray
        t.reset()
        XCTAssertTrue(t.isSuppressed)
        XCTAssertFalse(triggered(hold(t, at: CGPoint(x: 756, y: 981), from: 1.1, for: 0.6)))
    }

    func testAfterClosingThePointerMustLeaveBeforeReopening() {
        let t = makeTrigger()
        hold(t, at: CGPoint(x: 756, y: 981), from: 0, for: 0.3)
        XCTAssertEqual(t.state, .triggered)
        t.reset()   // e.g. Esc with the pointer still at the top
        XCTAssertFalse(triggered(hold(t, at: CGPoint(x: 756, y: 981), from: 0.4, for: 0.6)))
        t.handle(point: CGPoint(x: 756, y: 700), time: 1.1, buttonsDown: false)
        XCTAssertTrue(triggered(hold(t, at: CGPoint(x: 756, y: 981), from: 1.2, for: 0.3)))
    }

    // MARK: External drag & glide

    func testExternalDragIntoTheZoneOpensAtOnce() throws {
        let t = makeTrigger()
        let hit = try XCTUnwrap(t.externalDragTarget(point: CGPoint(x: 800, y: 981)))
        XCTAssertEqual(hit.zone, 0)
        XCTAssertEqual(hit.x, 800)
        XCTAssertNotNil(t.externalDragTarget(point: CGPoint(x: 800, y: 960)))   // just below: still caught
        XCTAssertNil(t.externalDragTarget(point: CGPoint(x: 800, y: 700)))
        XCTAssertNil(t.externalDragTarget(point: CGPoint(x: 100, y: 981)))
    }

    func testGlideModeOpensOnAGentleSweep() {
        let t = makeTrigger(glide: true)
        var events: [TopCenterTrigger.Event] = []
        // 3 pt per 10 ms = 300 pt/s: too fast to dwell, gentle enough to glide.
        for i in 0..<25 { events += t.handle(point: CGPoint(x: 600 + CGFloat(i) * 3, y: 981), time: Double(i) * 0.01, buttonsDown: false) }
        XCTAssertTrue(triggered(events))
        // Without glide the same sweep does nothing.
        let plain = makeTrigger()
        var ev2: [TopCenterTrigger.Event] = []
        for i in 0..<25 { ev2 += plain.handle(point: CGPoint(x: 600 + CGFloat(i) * 3, y: 981), time: Double(i) * 0.01, buttonsDown: false) }
        XCTAssertFalse(triggered(ev2))
    }

    // MARK: The tray

    func testTrayFrameSitsCentredBelowTheMenuBar() {
        let vis = CGRect(x: 0, y: 0, width: 1512, height: 944)
        let f = TopGeometry.trayFrame(visibleFrame: vis, screenFrame: screen, anchorX: 756)
        // Default: 72% of the visible width, 中 prints.
        XCTAssertEqual(f.width, (1512 * 0.72).rounded())
        XCTAssertEqual(f.height, 276)
        XCTAssertEqual(f.maxY, 944 - 6)
        XCTAssertEqual(f.midX, 756, accuracy: 1)
        // A narrow screen: at least 520 pt, kept 16 pt clear of the sides.
        let small = CGRect(x: 0, y: 0, width: 800, height: 600)
        let g = TopGeometry.trayFrame(visibleFrame: CGRect(x: 0, y: 0, width: 800, height: 576), screenFrame: small,
                                      anchorX: 60, widthRatio: 0.45)
        XCTAssertEqual(g.width, 520)
        XCTAssertEqual(g.minX, 16)
        XCTAssertEqual(PolaroidCardView.traySize, CGSize(width: 164, height: 198))
        XCTAssertEqual(PolaroidCardView.traySize.height / PolaroidCardView.traySize.width, 1.2, accuracy: 0.03)
        XCTAssertEqual(PolaroidCardView.border, 7)
        XCTAssertEqual(PolaroidCardView.chinHeight, 32)
        // Deterministic strip width guarantees overflow arrows/scrollbar appear even with LazyHStack.
        let w8 = TopTrayView.stripContentWidth(itemCount: 8, cardWidth: 164)
        XCTAssertEqual(w8, 8 * 164 + 7 * 18 + 44, accuracy: 0.01)
        let metrics = StripMetrics(offset: 0, contentWidth: w8, visibleWidth: 900)
        XCTAssertTrue(metrics.overflows)
        XCTAssertTrue(metrics.canPageForward)
        XCTAssertFalse(metrics.canPageBack)
    }
}

final class TopTrayDismissTests: XCTestCase {
    let tray = CGRect(x: 346, y: 690, width: 820, height: 248)

    func testCrispPresetTimings() {
        let p = DrawerDismissPolicy.topTray
        XCTAssertEqual(p.copyDelay, 0.35)
        XCTAssertEqual(p.exitBuffer, 28)
        XCTAssertEqual(p.exitDelay, 0.22)
    }

    func testOutsideClickDismissesIn0ms() {
        var p = DrawerDismissPolicy.topTray
        p.outsideClick()
        XCTAssertTrue(p.shouldDismiss(at: 0))
        // Even with the button that made the click held down.
        var q = DrawerDismissPolicy.topTray
        q.draggingOut = true
        q.outsideClick()
        XCTAssertTrue(q.shouldDismiss(at: 0))
    }

    func testOutsideClickRespectsPinAndOutboundDrag() {
        var p = DrawerDismissPolicy.topTray
        p.pinned = true
        p.outsideClick()
        XCTAssertFalse(p.shouldDismiss(at: 5))
        var q = DrawerDismissPolicy.topTray
        q.outsideClick(draggingCard: true)
        XCTAssertFalse(q.shouldDismiss(at: 5))
    }

    func testLeavingBelowBy28ptDismissesAfter022s() {
        var p = DrawerDismissPolicy.topTray
        p.pointer(CGPoint(x: 700, y: 690 - 27), safeAreas: [tray], at: 0)   // 27 pt below: within buffer
        XCTAssertNil(p.exitDeadline)
        p.pointer(CGPoint(x: 700, y: 690 - 40), safeAreas: [tray], at: 1)   // 40 pt below
        XCTAssertFalse(p.shouldDismiss(at: 1.2))
        XCTAssertTrue(p.shouldDismiss(at: 1.221))
    }

    func testMovingBackInsideCancelsAtOnce() {
        var p = DrawerDismissPolicy.topTray
        p.pointer(CGPoint(x: 700, y: 600), safeAreas: [tray], at: 0)
        p.pointer(CGPoint(x: 700, y: 750), safeAreas: [tray], at: 0.1)
        XCTAssertFalse(p.shouldDismiss(at: 0.5))
    }

    func testCopyDismissesAfter035sUnlessShiftOrPinned() {
        var p = DrawerDismissPolicy.topTray
        p.cardCopied(at: 0)
        XCTAssertFalse(p.shouldDismiss(at: 0.3))
        XCTAssertTrue(p.shouldDismiss(at: 0.351))
        var shift = DrawerDismissPolicy.topTray
        shift.cardCopied(at: 0, keepOpen: true)
        XCTAssertFalse(shift.shouldDismiss(at: 5))
        var pinned = DrawerDismissPolicy.topTray
        pinned.pinned = true
        pinned.cardCopied(at: 0)
        XCTAssertFalse(pinned.shouldDismiss(at: 5))
    }

    func testOutboundDragKeepsItOpenUntilItEnds() {
        var p = DrawerDismissPolicy.topTray
        p.draggingOut = true
        p.pointer(CGPoint(x: 100, y: 100), safeAreas: [tray], at: 0)
        XCTAssertFalse(p.shouldDismiss(at: 3))
        p.draggingOut = false
        p.pointer(CGPoint(x: 100, y: 100), safeAreas: [tray], at: 3)
        XCTAssertTrue(p.shouldDismiss(at: 3.23))
    }

    func testResetClearsAPendingOutsideClick() {
        var p = DrawerDismissPolicy.topTray
        p.outsideClick()
        p.reset()
        XCTAssertFalse(p.shouldDismiss(at: 0))
    }
}

final class NotchGeometryTests: XCTestCase {
    func testNotchedMacBookGeometry() throws {
        // 14" MacBook Pro at 1512×982: 38 pt notch, 204 pt wide in the middle.
        let sf = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let left = CGRect(x: 0, y: 944, width: 654, height: 38)
        let right = CGRect(x: 858, y: 944, width: 654, height: 38)
        let n = try XCTUnwrap(NotchGeometry.notchRect(screenFrame: sf, safeAreaTop: 38, leftAux: left, rightAux: right))
        XCTAssertEqual(n, CGRect(x: 654, y: 944, width: 204, height: 38))
        let a = NotchGeometry.anchor(screenFrame: sf, safeAreaTop: 38, leftAux: left, rightAux: right)
        XCTAssertTrue(a.hasNotch)
        XCTAssertEqual(a.rect, n)
    }

    func testNotchOnABuiltInDisplayThatIsNotTheMainOne() throws {
        // Built-in to the right of a primary external; aux areas reported screen-local.
        let sf = CGRect(x: 2560, y: 0, width: 1512, height: 982)
        let n = try XCTUnwrap(NotchGeometry.notchRect(screenFrame: sf, safeAreaTop: 38,
                                                      leftAux: CGRect(x: 0, y: 944, width: 654, height: 38),
                                                      rightAux: CGRect(x: 858, y: 944, width: 654, height: 38)))
        XCTAssertEqual(n.minX, 2560 + 654)
        XCTAssertEqual(n.width, 204)
        // The same areas already in global coordinates.
        let g = try XCTUnwrap(NotchGeometry.notchRect(screenFrame: sf, safeAreaTop: 38,
                                                      leftAux: CGRect(x: 2560, y: 944, width: 654, height: 38),
                                                      rightAux: CGRect(x: 3418, y: 944, width: 654, height: 38)))
        XCTAssertEqual(g, n)
    }

    func testNonNotchScreenFallsBackToACentredIsland() {
        let ext = CGRect(x: 1512, y: -200, width: 2560, height: 1440)
        XCTAssertNil(NotchGeometry.notchRect(screenFrame: ext, safeAreaTop: 0, leftAux: nil, rightAux: nil))
        let a = NotchGeometry.anchor(screenFrame: ext, safeAreaTop: 0, leftAux: nil, rightAux: nil)
        XCTAssertFalse(a.hasNotch)
        XCTAssertEqual(a.rect.width, 176)
        XCTAssertEqual(a.rect.height, 28)
        XCTAssertEqual(a.rect.midX, ext.midX)
        XCTAssertEqual(a.rect.maxY, ext.maxY)   // flush with the top
    }

    func testLipGrowsDownAndOutBy16pt() {
        let notch = CGRect(x: 654, y: 944, width: 204, height: 38)
        XCTAssertEqual(NotchGeometry.lip(anchor: notch, amount: 0), notch)
        let full = NotchGeometry.lip(anchor: notch, amount: 1)
        XCTAssertEqual(full, CGRect(x: 638, y: 928, width: 236, height: 54))
        XCTAssertEqual(full.maxY, notch.maxY)   // top stays flush with the bezel
        XCTAssertEqual(NotchGeometry.lip(anchor: notch, amount: 3), full)
    }

    func testShutterOnlyWhenNotSilent() {
        XCTAssertEqual(NotchFeedback.kind(for: .localCapture, mode: .capsule, drawerOpen: false), .shutter)
        // 顶边微光呼吸 (the default) never fires the loud shutter, even for a screenshot.
        XCTAssertEqual(NotchFeedback.kind(for: .localCapture, mode: .breathOnly, drawerOpen: true), .gentle)
        XCTAssertNil(NotchFeedback.kind(for: .localCapture, mode: .silent, drawerOpen: false))
        XCTAssertEqual(NotchFeedback.kind(for: .remoteArrival(device: "Fold", isImage: true), mode: .capsule, drawerOpen: false), .gentle)
        XCTAssertNil(NotchFeedback.kind(for: .remoteArrival(device: "Fold", isImage: true), mode: .capsule, drawerOpen: true))
        XCTAssertNil(NotchFeedback.kind(for: .remoteArrival(device: "Fold", isImage: false), mode: .silent, drawerOpen: false))
        XCTAssertEqual(NotchFeedback.shutterDuration, 1.1)
        XCTAssertEqual(NotchFeedback.printLEDPulseDuration, 0.16)
        XCTAssertEqual(NotchFeedback.printLEDDiameter, 4)
        XCTAssertFalse(NotchFeedback.flashesStatusItem)
        XCTAssertEqual(NotchFeedback.vermilionHex, 0xFF5A36)
    }
}
