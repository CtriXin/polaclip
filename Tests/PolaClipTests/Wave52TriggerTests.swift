import Carbon
import CoreGraphics
import XCTest
@testable import PolaClip

final class Wave52TriggerTests: XCTestCase {

    // MARK: - TriggerBinding Keycaps & Persistence

    func testTriggerBindingKeycapsAndCodableRoundTrip() {
        let bindings: [TriggerBinding] = [
            .none,
            .from(shortcut: .standard),
            .doubleTap(.fn),
            .doubleTap(.leftOption),
            .normalizedChord([.leftControl, .leftOption]),
            .mouseButton(.sideBack),
            .mouseButton(.middleLongPress),
        ]

        XCTAssertEqual(bindings[0].keycaps, [])
        XCTAssertEqual(bindings[1].keycaps, ["⌃", "⌥", "P"])
        XCTAssertEqual(bindings[2].keycaps, ["双击", "fn"])
        XCTAssertEqual(bindings[3].keycaps, ["双击", "左 ⌥"])
        XCTAssertEqual(bindings[4].keycaps, ["左 ⌃", "左 ⌥"])
        XCTAssertEqual(bindings[5].keycaps, ["鼠标侧键 4"])
        XCTAssertEqual(bindings[6].keycaps, ["中键长按"])

        for b in bindings {
            let encoded = b.encodeToString()
            let decoded = TriggerBinding.decode(from: encoded)
            XCTAssertEqual(decoded, b)
        }
    }

    // MARK: - DoubleTapModifierDetector

    func testDoubleTapModifierFiresOnlyOnCleanRapidDoubleTap() {
        var detector = DoubleTapModifierDetector()
        // First tap: down at 1.00, up at 1.06
        XCTAssertNil(detector.handleModifier(.leftOption, isDown: true, currentlyHeldCount: 1, time: 1.00))
        XCTAssertNil(detector.handleModifier(.leftOption, isDown: false, currentlyHeldCount: 0, time: 1.06))
        // Second tap within 0.34s: down at 1.20, up at 1.25 -> fires!
        XCTAssertNil(detector.handleModifier(.leftOption, isDown: true, currentlyHeldCount: 1, time: 1.20))
        XCTAssertEqual(detector.handleModifier(.leftOption, isDown: false, currentlyHeldCount: 0, time: 1.25), .leftOption)
        // Third tap alone does not re-fire immediately
        XCTAssertNil(detector.handleModifier(.leftOption, isDown: true, currentlyHeldCount: 1, time: 1.35))
        XCTAssertNil(detector.handleModifier(.leftOption, isDown: false, currentlyHeldCount: 0, time: 1.40))
    }

    func testDoubleTapModifierCancelledByInterveningKeyOrSlowInterval() {
        var detector = DoubleTapModifierDetector()
        _ = detector.handleModifier(.fn, isDown: true, currentlyHeldCount: 1, time: 2.00)
        detector.handleOtherKeyDown()
        _ = detector.handleModifier(.fn, isDown: false, currentlyHeldCount: 0, time: 2.05)
        _ = detector.handleModifier(.fn, isDown: true, currentlyHeldCount: 1, time: 2.15)
        XCTAssertNil(detector.handleModifier(.fn, isDown: false, currentlyHeldCount: 0, time: 2.20))

        // Slow second tap (> 0.34s) should not fire
        _ = detector.handleModifier(.rightCommand, isDown: true, currentlyHeldCount: 1, time: 5.00)
        _ = detector.handleModifier(.rightCommand, isDown: false, currentlyHeldCount: 0, time: 5.05)
        _ = detector.handleModifier(.rightCommand, isDown: true, currentlyHeldCount: 1, time: 5.60)
        XCTAssertNil(detector.handleModifier(.rightCommand, isDown: false, currentlyHeldCount: 0, time: 5.65))
    }

    // MARK: - ModifierChordDetector

    func testModifierChordFiresCleanlyAndCancelsOnRegularKey() {
        var chord = ModifierChordDetector()
        XCTAssertNil(chord.handleModifier(.leftOption, isDown: true))
        XCTAssertNil(chord.handleModifier(.leftControl, isDown: true))
        XCTAssertNil(chord.handleModifier(.leftOption, isDown: false))
        let fired = chord.handleModifier(.leftControl, isDown: false)
        XCTAssertEqual(fired, [.leftControl, .leftOption])

        // Intervening regular key cancels chord
        XCTAssertNil(chord.handleModifier(.fn, isDown: true))
        XCTAssertNil(chord.handleModifier(.leftShift, isDown: true))
        chord.handleOtherKeyDown()
        XCTAssertNil(chord.handleModifier(.leftShift, isDown: false))
        XCTAssertNil(chord.handleModifier(.fn, isDown: false))
    }

    // MARK: - SystemDockInspector (macOS Hot Corner Conflict Detection)

    func testSystemDockInspectorDetectsUnmodifiedVsModifierGuardedHotCorners() {
        let suite = "io.github.ctrixin.polaclip.tests.dock.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        // Top-right: Lock Screen (13) with NO modifier -> unmodified conflict!
        defaults.set(13, forKey: "wvous-tr-corner")
        defaults.set(0, forKey: "wvous-tr-modifier")
        // Bottom-right: Quick Note (14) with Cmd modifier -> modifier-guarded, safe to share!
        defaults.set(14, forKey: "wvous-br-corner")
        defaults.set(1_048_576, forKey: "wvous-br-modifier")
        // Top-left: disabled (1)
        defaults.set(1, forKey: "wvous-tl-corner")
        defaults.set(0, forKey: "wvous-tl-modifier")
        defaults.set("bottom", forKey: "orientation")
        defaults.set(false, forKey: "autohide")

        let corners = SystemDockInspector.inspectHotCorners(defaults: defaults)
        XCTAssertTrue(corners[.topRight]?.isUnmodifiedConflict == true)
        XCTAssertEqual(corners[.topRight]?.actionName, "锁定屏幕")
        XCTAssertFalse(corners[.bottomRight]?.isUnmodifiedConflict == true)
        XCTAssertTrue(corners[.bottomRight]?.isModifierGuarded == true)
        XCTAssertEqual(corners[.bottomRight]?.actionName, "快速备忘录")
        XCTAssertFalse(corners[.topLeft]?.isUnmodifiedConflict == true)
        XCTAssertFalse(corners[.bottomLeft]?.isUnmodifiedConflict == true)

        let dock = SystemDockInspector.inspectDock(defaults: defaults)
        XCTAssertEqual(dock.orientation, .bottom)
        XCTAssertFalse(dock.autohide)
    }

    // MARK: - Dock-Aware Bottom Edge & Corner Dwell

    func testBottomEdgeGeometryAvoidsBottomDockCenterAndOuterCorners() {
        let screen = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let bottomDockZones = BottomEdgeGeometry.zones(screens: [screen], dockOrientation: .bottom)
        XCTAssertEqual(bottomDockZones.count, 2, "Bottom Dock should split bottom trigger into left & right safe bands")
        // Center where Dock lives must NOT be inside any bottom zone
        XCTAssertFalse(bottomDockZones.contains { $0.contains(CGPoint(x: 960, y: 2)) })
        // Outer corners (0,0) and (1920,0) must NOT be inside bottom zones
        XCTAssertFalse(bottomDockZones.contains { $0.contains(CGPoint(x: 5, y: 2)) })
        XCTAssertFalse(bottomDockZones.contains { $0.contains(CGPoint(x: 1915, y: 2)) })
        // Left & right blank margins SHOULD match
        XCTAssertTrue(bottomDockZones.contains { $0.contains(CGPoint(x: 120, y: 2)) })
        XCTAssertTrue(bottomDockZones.contains { $0.contains(CGPoint(x: 1800, y: 2)) })

        // When Dock is on left, center bottom is free
        let leftDockZones = BottomEdgeGeometry.zones(screens: [screen], dockOrientation: .left)
        XCTAssertEqual(leftDockZones.count, 1)
        XCTAssertTrue(leftDockZones[0].contains(CGPoint(x: 960, y: 2)))
    }

    func testAuxiliaryHoverTriggerRespectsDwellAndBlocksSystemConflictCorner() {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        var hover = AuxiliaryHoverTrigger()
        hover.dwell = 0.16

        // Blocked top-right corner never fires even if listed in enabledCorners
        XCTAssertNil(hover.evaluate(
            point: CGPoint(x: 1438, y: 898), time: 1.0, buttonsDown: false,
            screens: [screen], enabledCorners: [.topRight, .bottomLeft], blockedCorners: [.topRight],
            bottomEdgeEnabled: false, dockOrientation: .bottom
        ))
        XCTAssertNil(hover.evaluate(
            point: CGPoint(x: 1438, y: 898), time: 1.5, buttonsDown: false,
            screens: [screen], enabledCorners: [.topRight, .bottomLeft], blockedCorners: [.topRight],
            bottomEdgeEnabled: false, dockOrientation: .bottom
        ))

        // Free bottom-left corner fires after 0.16s dwell
        XCTAssertNil(hover.evaluate(
            point: CGPoint(x: 3, y: 3), time: 2.0, buttonsDown: false,
            screens: [screen], enabledCorners: [.bottomLeft], blockedCorners: [.topRight],
            bottomEdgeEnabled: false, dockOrientation: .bottom
        ))
        XCTAssertEqual(hover.evaluate(
            point: CGPoint(x: 3, y: 3), time: 2.2, buttonsDown: false,
            screens: [screen], enabledCorners: [.bottomLeft], blockedCorners: [.topRight],
            bottomEdgeEnabled: false, dockOrientation: .bottom
        ), .corner(.bottomLeft, 0))
    }

    func testSettingsPersistsAllNewTriggerOptions() {
        let suite = "io.github.ctrixin.polaclip.tests.triggers.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        MainActor.assumeIsolated {
            let s = PolaSettings(defaults: defaults)
            s.quickOpenBinding = .doubleTap(.fn)
            s.screenshotBinding = .mouseButton(.sideForward)
            s.enabledScreenCorners = [ScreenCorner.bottomLeft.rawValue]
            s.bottomEdgeEnabled = true

            let reloaded = PolaSettings(defaults: defaults)
            XCTAssertEqual(reloaded.quickOpenBinding, .doubleTap(.fn))
            XCTAssertEqual(reloaded.screenshotBinding, .mouseButton(.sideForward))
            XCTAssertEqual(reloaded.enabledScreenCorners, [ScreenCorner.bottomLeft.rawValue])
            XCTAssertTrue(reloaded.bottomEdgeEnabled)
        }
    }
}
