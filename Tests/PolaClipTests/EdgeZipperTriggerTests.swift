import XCTest
@testable import PolaClip

final class EdgeZipperTriggerTests: XCTestCase {
    /// One 1512×982 screen, default left handle covering 25%–75% of the height.
    let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)

    func makeTrigger(pull: CGFloat = 56) -> EdgeZipperTrigger {
        let zones = EdgeGeometry.zones(screens: [screen], config: .default)
        return EdgeZipperTrigger(zones: zones, pullDistance: pull)
    }

    /// Rests the pointer on the edge long and slowly enough to arm, at y.
    @discardableResult
    func arm(_ t: EdgeZipperTrigger, y: CGFloat = 600, x: CGFloat = 4, start: TimeInterval = 0) -> TimeInterval {
        var time = start
        for _ in 0...14 {   // 140 ms of stillness, sampled every 10 ms
            t.handle(point: CGPoint(x: x, y: y), time: time, buttonsDown: false)
            time += 0.01
        }
        XCTAssertEqual(t.state, .armed)
        return time
    }

    /// Moves down by `step` per 10 ms sample, `count` times, from `y`.
    @discardableResult
    func pull(_ t: EdgeZipperTrigger, from y: CGFloat, step: CGFloat, count: Int, start: TimeInterval,
              x: CGFloat = 4, buttons: Bool = false) -> [EdgeZipperTrigger.Event] {
        var events: [EdgeZipperTrigger.Event] = []
        var time = start
        var cy = y
        for _ in 0..<count {
            cy -= step
            time += 0.01
            events += t.handle(point: CGPoint(x: x, y: cy), time: time, buttonsDown: buttons)
        }
        return events
    }

    // MARK: Geometry

    func testDefaultZoneCoversMiddleHalfOfLeftEdge() throws {
        let zones = EdgeGeometry.zones(screens: [screen], config: .default)
        XCTAssertEqual(zones.count, 1)
        let z = try XCTUnwrap(zones.first)
        XCTAssertEqual(z.side, .left)
        XCTAssertEqual(z.maxY, 982 * 0.75, accuracy: 0.5)
        XCTAssertEqual(z.minY, 982 * 0.25, accuracy: 0.5)
        XCTAssertEqual(z.hitWidth, 16)
        XCTAssertEqual(z.visualWidth, 6)
        XCTAssertTrue(z.contains(CGPoint(x: 0, y: 490)))
        XCTAssertTrue(z.contains(CGPoint(x: 15, y: 490)))
        XCTAssertFalse(z.contains(CGPoint(x: 30, y: 490)))
        XCTAssertFalse(z.contains(CGPoint(x: 0, y: 900)))   // above the handle
    }

    func testRightAndBothSides() {
        var cfg = EdgeHandleConfig.default
        cfg.side = .right
        let right = EdgeGeometry.zones(screens: [screen], config: cfg)
        XCTAssertEqual(right.map(\.side), [.right])
        XCTAssertTrue(right[0].contains(CGPoint(x: 1511, y: 490)))
        cfg.side = .both
        XCTAssertEqual(EdgeGeometry.zones(screens: [screen], config: cfg).map(\.side), [.left, .right])
    }

    func testInnerEdgesBetweenDisplaysAreExcluded() {
        // Main display, and an external one to its right.
        let main = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let ext = CGRect(x: 1512, y: -200, width: 2560, height: 1440)
        var cfg = EdgeHandleConfig.default
        cfg.side = .both
        let zones = EdgeGeometry.zones(screens: [main, ext], config: cfg)
        // Only the two outer edges remain: main's left and the external's right.
        XCTAssertEqual(zones.count, 2)
        XCTAssertTrue(zones.contains { $0.screenIndex == 0 && $0.side == .left })
        XCTAssertTrue(zones.contains { $0.screenIndex == 1 && $0.side == .right })
        XCTAssertFalse(zones.contains { $0.screenIndex == 0 && $0.side == .right })
        XCTAssertFalse(zones.contains { $0.screenIndex == 1 && $0.side == .left })

        // Left side only, external display on the LEFT: main's left edge is inner.
        let leftExt = CGRect(x: -1920, y: 0, width: 1920, height: 1080)
        cfg.side = .left
        let leftZones = EdgeGeometry.zones(screens: [main, leftExt], config: cfg)
        XCTAssertEqual(leftZones.map(\.screenIndex), [1])

        // Turning the exclusion off keeps every edge.
        cfg.side = .both
        cfg.excludeInnerEdges = false
        XCTAssertEqual(EdgeGeometry.zones(screens: [main, ext], config: cfg).count, 4)
    }

    func testDisplaysThatOnlyTouchAtACornerKeepTheirEdges() {
        let main = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let above = CGRect(x: 1512, y: 982, width: 1920, height: 1080)   // diagonal, no vertical overlap
        XCTAssertFalse(EdgeGeometry.isInnerEdge(screen: main, side: .right, others: [above]))
    }

    func testCrossingIntoAnotherDisplayNeverArms() {
        let main = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let ext = CGRect(x: 1512, y: 0, width: 1920, height: 1080)
        var cfg = EdgeHandleConfig.default
        cfg.side = .right
        let t = EdgeZipperTrigger(zones: EdgeGeometry.zones(screens: [main, ext], config: cfg))
        // Sliding slowly along main's right edge, which touches the external display.
        var time: TimeInterval = 0
        for i in 0..<40 {
            t.handle(point: CGPoint(x: 1510, y: 600 - CGFloat(i)), time: time, buttonsDown: false)
            time += 0.01
        }
        XCTAssertEqual(t.state, .idle)
    }

    // MARK: State machine

    func testFullGestureIdleArmedPullingTriggered() {
        let t = makeTrigger()
        XCTAssertEqual(t.state, .idle)
        let time = arm(t)
        // 3 pt per 10 ms = 300 pt/s, 20 samples = 60 pt over 200 ms.
        let events = pull(t, from: 600, step: 3, count: 20, start: time)
        XCTAssertTrue(events.contains(.pullingBegan(zone: 0)))
        XCTAssertTrue(events.contains(.triggered(zone: 0, anchorY: 600)))
        XCTAssertEqual(t.state, .triggered)
        XCTAssertEqual(t.progress, 1)
    }

    func testDoesNotArmBeforeDwell() {
        let t = makeTrigger()
        for i in 0..<10 {   // 90 ms
            t.handle(point: CGPoint(x: 4, y: 600), time: Double(i) * 0.01, buttonsDown: false)
        }
        XCTAssertEqual(t.state, .idle)
        t.handle(point: CGPoint(x: 4, y: 600), time: 0.13, buttonsDown: false)
        XCTAssertEqual(t.state, .armed)
    }

    func testFastHorizontalSweepDoesNotArm() {
        let t = makeTrigger()
        // Moving 2 pt sideways every 10 ms (200 pt/s) inside the hit band, back and forth.
        var time: TimeInterval = 0
        for i in 0..<30 {
            let x: CGFloat = i % 8 < 4 ? CGFloat(i % 4) * 2 : CGFloat(6 - (i % 4) * 2)
            t.handle(point: CGPoint(x: x, y: 600), time: time, buttonsDown: false)
            time += 0.01
        }
        XCTAssertEqual(t.state, .idle)
    }

    func testPullingStartsOnlyAfterTwelvePoints() {
        let t = makeTrigger()
        let time = arm(t)
        pull(t, from: 600, step: 2, count: 5, start: time)   // 10 pt
        XCTAssertEqual(t.state, .armed)
        pull(t, from: 590, step: 2, count: 2, start: time + 0.05)   // 14 pt
        XCTAssertEqual(t.state, .pulling)
        XCTAssertGreaterThan(t.progress, 0)
    }

    func testPullDistanceReachedTooQuicklyWaitsForMinimumDuration() {
        let t = makeTrigger()
        let time = arm(t)
        // 60 pt in 100 ms: 600 pt/s, under the fling limit but too quick.
        pull(t, from: 600, step: 6, count: 10, start: time)
        XCTAssertEqual(t.state, .pulling)
        // Holding still: the time condition is met at 180 ms.
        XCTAssertEqual(t.tick(time: time + 0.15), [])
        XCTAssertEqual(t.tick(time: time + 0.19), [.triggered(zone: 0, anchorY: 600)])
        XCTAssertEqual(t.state, .triggered)
    }

    func testCustomPullDistance() {
        let t = makeTrigger(pull: 100)
        let time = arm(t)
        pull(t, from: 600, step: 3, count: 25, start: time)   // 75 pt
        XCTAssertEqual(t.state, .pulling)
        pull(t, from: 525, step: 3, count: 10, start: time + 0.25)   // 105 pt
        XCTAssertEqual(t.state, .triggered)
    }

    func testCancelOnReverseMoreThanTwentyPoints() {
        let t = makeTrigger()
        let time = arm(t)
        pull(t, from: 600, step: 3, count: 10, start: time)   // down 30
        XCTAssertEqual(t.state, .pulling)
        // Back up 15: still fine.
        pull(t, from: 570, step: -3, count: 5, start: time + 0.1)
        XCTAssertEqual(t.state, .pulling)
        // Another 6 up: 21 from the lowest point.
        let events = pull(t, from: 585, step: -3, count: 2, start: time + 0.15)
        XCTAssertTrue(events.contains(.cancelled(.reversed)))
        XCTAssertEqual(t.state, .cancelled)
        XCTAssertEqual(t.progress, 0)
    }

    func testCancelOnHorizontalExitMoreThanTwentyFourPoints() {
        let t = makeTrigger()
        let time = arm(t)
        pull(t, from: 600, step: 3, count: 6, start: time)
        var events: [EdgeZipperTrigger.Event] = []
        var x: CGFloat = 4
        var tm = time + 0.06
        for _ in 0..<12 {
            x += 2.5
            tm += 0.01
            events += t.handle(point: CGPoint(x: x, y: 582), time: tm, buttonsDown: false)
        }
        XCTAssertTrue(events.contains(.cancelled(.horizontalExit)))
    }

    func testCancelOnFling() {
        let t = makeTrigger()
        let time = arm(t)
        // 12 pt per 10 ms = 1200 pt/s.
        let events = pull(t, from: 600, step: 12, count: 6, start: time)
        XCTAssertTrue(events.contains(.cancelled(.fling)))
        XCTAssertFalse(events.contains { if case .triggered = $0 { return true } else { return false } })
    }

    func testCancelOnMouseButton() {
        let t = makeTrigger()
        let time = arm(t)
        pull(t, from: 600, step: 3, count: 6, start: time)
        let events = t.handle(point: CGPoint(x: 4, y: 580), time: time + 0.07, buttonsDown: true)
        XCTAssertEqual(events, [.cancelled(.mouseDown)])
    }

    func testMouseButtonHeldNeverArms() {
        let t = makeTrigger()
        for i in 0..<30 {
            t.handle(point: CGPoint(x: 4, y: 600), time: Double(i) * 0.01, buttonsDown: true)
        }
        XCTAssertEqual(t.state, .idle)
    }

    func testCancelResetsAndNeedsFreshDwell() {
        let t = makeTrigger()
        let time = arm(t)
        t.handle(point: CGPoint(x: 4, y: 600), time: time + 0.01, buttonsDown: true)
        XCTAssertEqual(t.state, .cancelled)
        let events = t.handle(point: CGPoint(x: 4, y: 600), time: time + 0.02, buttonsDown: false)
        XCTAssertEqual(events.first, .reset)
        XCTAssertEqual(t.state, .idle)
        arm(t, start: time + 0.03)
    }

    func testDampedProgressCurve() {
        XCTAssertEqual(EdgeZipperTrigger.dampedProgress(0), 0)
        XCTAssertEqual(EdgeZipperTrigger.dampedProgress(0.3), 0.35, accuracy: 1e-9)
        XCTAssertEqual(EdgeZipperTrigger.dampedProgress(0.6), 0.7, accuracy: 1e-9)
        XCTAssertEqual(EdgeZipperTrigger.dampedProgress(1), 1, accuracy: 1e-9)
        XCTAssertEqual(EdgeZipperTrigger.dampedProgress(2), 1, accuracy: 1e-9)
        // The last 30% of the rail moves slower than the first 70%.
        let early = EdgeZipperTrigger.dampedProgress(0.2) - EdgeZipperTrigger.dampedProgress(0.1)
        let late = EdgeZipperTrigger.dampedProgress(0.9) - EdgeZipperTrigger.dampedProgress(0.8)
        XCTAssertLessThan(late, early)
    }

    func testExternalDragNearEdgePeeks() throws {
        let t = makeTrigger()
        let hit = try XCTUnwrap(t.externalDragTarget(point: CGPoint(x: 30, y: 500)))
        XCTAssertEqual(hit.zone, 0)
        XCTAssertEqual(hit.y, 500)
        XCTAssertNil(t.externalDragTarget(point: CGPoint(x: 200, y: 500)))
        XCTAssertNil(t.externalDragTarget(point: CGPoint(x: 4, y: 950)))
    }
}
