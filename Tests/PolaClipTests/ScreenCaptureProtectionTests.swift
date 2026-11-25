import AppKit
import XCTest
@testable import PolaClip

/// 防投屏隐身: hidden from capture by default, switchable live so a Mac
/// controlled over a remote desktop can see its own windows.
@MainActor
final class ScreenCaptureProtectionTests: XCTestCase {
    private func throwawayDefaults() -> UserDefaults {
        let suite = "polaclip.test.screencapture.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: suite)!
        d.removePersistentDomain(forName: suite)
        return d
    }

    func testDefaultsToHiddenAndPersistsToggle() {
        let d = throwawayDefaults()
        let s = PolaSettings(defaults: d)
        XCTAssertTrue(s.hideFromScreenCapture)
        XCTAssertEqual(s.windowSharingType, .none)
        XCTAssertTrue(ScreenCaptureProtection.storedHide(d))

        s.hideFromScreenCapture = false
        XCTAssertEqual(s.windowSharingType, .readOnly)
        XCTAssertEqual(d.object(forKey: "privacy.hideFromScreenCapture") as? Bool, false)
        XCTAssertFalse(PolaSettings(defaults: d).hideFromScreenCapture, "survives a relaunch")
        XCTAssertFalse(ScreenCaptureProtection.storedHide(d))

        s.hideFromScreenCapture = true
        XCTAssertEqual(s.windowSharingType, .none)
        XCTAssertTrue(PolaSettings(defaults: d).hideFromScreenCapture)
    }

    func testSharingTypeMapping() {
        XCTAssertEqual(ScreenCaptureProtection.sharingType(hide: true), .none)
        XCTAssertEqual(ScreenCaptureProtection.sharingType(hide: false), .readOnly)
    }

    func testSettingsWindowSwitchesLive() {
        XCTAssertEqual(SettingsWindowController.makeWindow(hide: true).sharingType, .none)
        XCTAssertEqual(SettingsWindowController.makeWindow(hide: false).sharingType, .readOnly)
    }

    func testStageAndToastPanelsSwitchLiveAndBack() {
        let stage = NotchShutterStage()
        stage.applyScreenCaptureProtection(true)
        XCTAssertEqual(stage.panel.sharingType, .none)
        stage.applyScreenCaptureProtection(false)
        XCTAssertEqual(stage.panel.sharingType, .readOnly)
        stage.applyScreenCaptureProtection(true)
        XCTAssertEqual(stage.panel.sharingType, .none)

        // The overlay pushes the choice to every pooled panel.
        let overlay = NotchShutterOverlay()
        overlay.applyScreenCaptureProtection(false) // empty pool: no crash
        XCTAssertEqual(overlay.poolSize, 0)
    }
}
