import AppKit
import XCTest
@testable import PolaClip

/// 提醒，但不要太明确: the restrained ambient glow, its triggers and the
/// multi-monitor scope.
@MainActor
final class AmbientFeedbackTests: XCTestCase {
    /// A 14" MacBook Pro with its physical notch, and a flat external monitor.
    let mbp = CGRect(x: 0, y: 0, width: 1512, height: 982)
    let notch = CGRect(x: 654, y: 944, width: 204, height: 38)
    let ext = CGRect(x: 1512, y: -200, width: 2560, height: 1440)

    // MARK: Pixel checks

    private struct PixelStats { var black = 0; var vermilion = 0; var painted = 0 }

    private func render(_ view: NotchShutterView, at t: TimeInterval) throws -> PixelStats {
        view.t = t
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        var stats = PixelStats()
        for y in stride(from: 0, to: rep.pixelsHigh, by: 2) {
            for x in stride(from: 0, to: rep.pixelsWide, by: 2) {
                guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                guard c.alphaComponent > 0.02 else { continue }
                stats.painted += 1
                if c.alphaComponent > 0.5, max(c.redComponent, c.greenComponent, c.blueComponent) < 0.15 { stats.black += 1 }
                if c.redComponent > 0.75, c.greenComponent < 0.7, c.blueComponent < 0.55, c.alphaComponent > 0.15 { stats.vermilion += 1 }
            }
        }
        return stats
    }

    private func barView(kind: NotchAnimationKind) -> NotchShutterView {
        let glow = TopGlowGeometry.resolve(style: .auto, screenFrame: ext, notch: nil, zoneMidX: ext.midX)
        XCTAssertEqual(glow.shape, .bar)
        let view = NotchShutterView()
        view.configure(kind: kind, glow: glow,
                       hardware: NotchGeometry.anchor(screenFrame: ext, safeAreaTop: 0, leftAux: nil, rightAux: nil),
                       screenFrame: ext)
        return view
    }

    private func notchView(kind: NotchAnimationKind) -> NotchShutterView {
        let glow = TopGlowGeometry.resolve(style: .auto, screenFrame: mbp, notch: notch)
        XCTAssertEqual(glow.shape, .notch)
        let view = NotchShutterView()
        view.configure(kind: kind, glow: glow, hardware: (notch, true), screenFrame: mbp)
        return view
    }

    func testFlatExternalScreenNeverDrawsAFakeBlackNotch() throws {
        // Even the loud capsule-mode shutter is only the hairline bar here.
        for kind in [NotchAnimationKind.shutter, .gentle] {
            let view = barView(kind: kind)
            XCTAssertEqual(view.kind, .gentle, "a bar screen always plays the ambient breath")
            var sawGlow = false
            for t in stride(from: 0.0, through: NotchFeedback.shutterDuration, by: 0.05) {
                let s = try render(view, at: t)
                XCTAssertEqual(s.black, 0, "black lip pixels on a flat screen at t=\(t) kind=\(kind)")
                if s.vermilion > 0 { sawGlow = true }
            }
            XCTAssertTrue(sawGlow, "the top hairline still breathes vermilion")
        }
        XCTAssertFalse(NotchFeedback.drawsLip(kind: .shutter, shape: .bar))
        XCTAssertFalse(NotchFeedback.drawsLip(kind: .gentle, shape: .bar))
        XCTAssertFalse(NotchFeedback.drawsEmber(kind: .gentle, shape: .bar, hasNotch: false))
        XCTAssertEqual(NotchFeedback.duration(for: .shutter, shape: .bar), NotchFeedback.gentleDuration)
    }

    func testNotchAmbientBreathTracesTheContourWithoutALip() throws {
        let view = notchView(kind: .gentle)
        var sawGlow = false
        for t in stride(from: 0.0, through: NotchFeedback.gentleDuration, by: 0.05) {
            let s = try render(view, at: t)
            XCTAssertEqual(s.black, 0, "the ambient breath never grows a black lip (t=\(t))")
            if s.vermilion > 0 { sawGlow = true }
        }
        XCTAssertTrue(sawGlow)
        XCTAssertTrue(NotchFeedback.drawsEmber(kind: .gentle, shape: .notch, hasNotch: true))
        XCTAssertFalse(NotchFeedback.drawsLip(kind: .gentle, shape: .notch))
        // Dark again once the breath is over.
        XCTAssertEqual(try render(view, at: NotchFeedback.gentleDuration).painted, 0)
    }

    func testCapsuleModeShutterStillUsesThePhysicalNotch() throws {
        // Sanity for the pixel probe: the opt-in shutter does draw its lip on a real notch.
        let view = notchView(kind: .shutter)
        XCTAssertEqual(view.kind, .shutter)
        XCTAssertGreaterThan(try render(view, at: 0.5).black, 50)
        XCTAssertTrue(NotchFeedback.drawsLip(kind: .shutter, shape: .notch))
    }

    func testAmbientBreathIsAboutSixTenthsOfASecond() {
        XCTAssertGreaterThanOrEqual(TopGlowPulse.duration, 0.55)
        XCTAssertLessThanOrEqual(TopGlowPulse.duration, 0.65)
        let start = TopGlowPulse.start(for: .gentle)
        XCTAssertEqual(TopGlowPulse.level(at: start, kind: .gentle), 0)
        XCTAssertGreaterThan(TopGlowPulse.level(at: start + 0.2, kind: .gentle), 0.9)
        XCTAssertEqual(TopGlowPulse.level(at: start + TopGlowPulse.duration, kind: .gentle), 0)
        XCTAssertLessThan(NotchFeedback.gentleDuration, 0.9)
        XCTAssertLessThan(NotchFeedback.ambientPeak, 1)
        // Smooth in, smooth out: no hard steps.
        var prev: CGFloat = 0
        for i in 0...60 {
            let v = TopGlowPulse.level(at: start + Double(i) * 0.01, kind: .gentle)
            XCTAssertLessThan(abs(v - prev), 0.2)
            prev = v
        }
    }

    // MARK: Mode default and mapping

    func testDefaultModeIsBreathOnly() {
        XCTAssertEqual(SyncFeedbackMode.default, .breathOnly)
        XCTAssertEqual(SyncFeedbackMode.breathOnly.label, "顶边微光呼吸（克制）")
        XCTAssertEqual(SyncFeedbackMode.capsule.label, "微光 + 脱敏文字胶囊")
        XCTAssertEqual(SyncFeedbackMode.silent.label, "完全静音")
        let suite = "polaclip.test.ambient.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: suite)!
        defer { d.removePersistentDomain(forName: suite) }
        XCTAssertEqual(PolaSettings(defaults: d).syncFeedbackMode, .breathOnly)
    }

    func testBreathOnlyNeverFiresTheShutter() {
        let events: [DiscreetEvent] = [.localCapture, .localTextCapture, .remoteArrival(device: "Fold", isImage: true),
                                       .otp(code: "482913", ttl: 60, device: "Fold")]
        for e in events {
            XCTAssertEqual(NotchFeedback.kind(for: e, mode: .breathOnly, drawerOpen: false), .gentle, "\(e)")
            XCTAssertNil(NotchFeedback.kind(for: e, mode: .silent, drawerOpen: false), "\(e)")
            XCTAssertNil(DiscreetFeedback.plan(for: e, mode: .breathOnly, showPlaintextOTP: true, drawerOpen: false).capsule)
        }
        // Remote arrivals are always the gentle breath, never the shutter.
        XCTAssertEqual(NotchFeedback.kind(for: .remoteArrival(device: "Fold", isImage: true), mode: .capsule, drawerOpen: false), .gentle)
        // Copied text is a restrained breath even in capsule mode: no capsule, no shutter.
        XCTAssertEqual(NotchFeedback.kind(for: .localTextCapture, mode: .capsule, drawerOpen: false), .gentle)
        XCTAssertNil(DiscreetFeedback.plan(for: .localTextCapture, mode: .capsule, showPlaintextOTP: false, drawerOpen: false).capsule)
        XCTAssertEqual(DiscreetFeedback.plan(for: .localTextCapture, mode: .silent, showPlaintextOTP: false, drawerOpen: false), .none)
    }

    func testOTPInCapsuleModeStaysDesensitized() throws {
        let c = try XCTUnwrap(DiscreetFeedback.plan(for: .otp(code: "482913", ttl: 60, device: "Fold"), mode: .capsule,
                                                    showPlaintextOTP: false, drawerOpen: false).capsule)
        XCTAssertFalse((c.title + (c.detail ?? "")).contains("482913"))
        XCTAssertTrue(DiscreetFeedback.plan(for: .otp(code: "482913", ttl: 60, device: "Fold"), mode: .breathOnly,
                                            showPlaintextOTP: false, drawerOpen: false).absorbPulse)
    }

    // MARK: Triggers

    func testTriggerToggleDefaultsAndPersistence() {
        let suite = "polaclip.test.ambient.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: suite)!
        defer { d.removePersistentDomain(forName: suite) }
        let s = PolaSettings(defaults: d)
        XCTAssertFalse(s.flashOnLocalText)
        XCTAssertTrue(s.flashOnLocalImage)
        XCTAssertTrue(s.flashOnRemoteArrival)
        s.flashOnLocalText = true
        s.flashOnLocalImage = false
        s.flashOnRemoteArrival = false
        let reloaded = PolaSettings(defaults: d)
        XCTAssertTrue(reloaded.flashOnLocalText)
        XCTAssertFalse(reloaded.flashOnLocalImage)
        XCTAssertFalse(reloaded.flashOnRemoteArrival)
    }

    func testTriggerGates() {
        let remote = DiscreetEvent.remoteArrival(device: "Fold", isImage: false)
        let otp = DiscreetEvent.otp(code: "1", ttl: 60, device: "Fold")
        // Defaults: text off, image on, remote on.
        func gate(_ e: DiscreetEvent, _ t: Bool, _ i: Bool, _ r: Bool) -> Bool {
            DiscreetFeedback.isTriggerEnabled(e, flashOnLocalText: t, flashOnLocalImage: i, flashOnRemoteArrival: r)
        }
        XCTAssertFalse(gate(.localTextCapture, false, true, true))
        XCTAssertTrue(gate(.localCapture, false, true, true))
        XCTAssertTrue(gate(remote, false, true, true))
        XCTAssertTrue(gate(.localTextCapture, true, false, false))
        XCTAssertFalse(gate(.localCapture, true, false, true))
        XCTAssertFalse(gate(remote, true, true, false))
        // One-time codes always get their contentless cue.
        XCTAssertTrue(gate(otp, false, false, false))
    }

    // MARK: Multi-monitor scope

    func testScreenScope() {
        XCTAssertEqual(FeedbackScreenScope.default, .mouseScreen)
        XCTAssertEqual(FeedbackScreenScope.mouseScreen.label, "当前鼠标所在屏")
        XCTAssertEqual(FeedbackScreenScope.allScreens.label, "所有屏幕")
        XCTAssertEqual(FeedbackScreenScope.resolve(nil), .mouseScreen)
        XCTAssertEqual(FeedbackScreenScope.resolve("allScreens"), .allScreens)
        XCTAssertEqual(FeedbackScreenScope.resolve("junk"), .mouseScreen)

        XCTAssertEqual(FeedbackScreenScope.mouseScreen.targetIndices(count: 3, pointerIndex: 2), [2])
        XCTAssertEqual(FeedbackScreenScope.mouseScreen.targetIndices(count: 3, pointerIndex: nil, fallbackIndex: 1), [1])
        XCTAssertEqual(FeedbackScreenScope.allScreens.targetIndices(count: 3, pointerIndex: 0), [0, 1, 2])
        XCTAssertEqual(FeedbackScreenScope.allScreens.targetIndices(count: 0, pointerIndex: nil), [])

        let suite = "polaclip.test.ambient.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: suite)!
        defer { d.removePersistentDomain(forName: suite) }
        let s = PolaSettings(defaults: d)
        XCTAssertEqual(s.feedbackScreenScope, .mouseScreen)
        s.feedbackScreenScope = .allScreens
        XCTAssertEqual(PolaSettings(defaults: d).feedbackScreenScope, .allScreens)
    }

    func testAllScreensPlaysAHardwareAdaptedGlowPerScreen() {
        // The notch MacBook breathes along its notch, the monitor along its bar.
        let lid = TopGlowGeometry.resolve(style: .auto, screenFrame: mbp, notch: notch)
        let monitor = TopGlowGeometry.resolve(style: .auto, screenFrame: ext, notch: nil, zoneMidX: ext.midX)
        XCTAssertEqual(lid.shape, .notch)
        XCTAssertEqual(monitor.shape, .bar)
        XCTAssertFalse(NotchFeedback.drawsLip(kind: .gentle, shape: lid.shape))
        XCTAssertFalse(NotchFeedback.drawsLip(kind: .shutter, shape: monitor.shape))

        let overlay = NotchShutterOverlay()
        XCTAssertEqual(overlay.poolSize, 0)
        overlay.scope = { .allScreens }
        let screens = NSScreen.screens
        let targets = NotchShutterOverlay.targetScreens(scope: .allScreens, screens: screens, pointer: .zero)
        XCTAssertEqual(targets.count, screens.count)
        if !screens.isEmpty {
            overlay.play(.gentle)
            XCTAssertEqual(overlay.poolSize, screens.count, "one panel per connected screen")
            overlay.scope = { .mouseScreen }
            overlay.play(.gentle)
            XCTAssertEqual(overlay.poolSize, screens.count, "the pool is reused, never shrunk mid-animation")
            XCTAssertEqual(NotchShutterOverlay.targetScreens(scope: .mouseScreen, screens: screens,
                                                             pointer: NSEvent.mouseLocation).count, 1)
        }
    }

    func testOverlayPanelsAreInvisibleToScreenSharing() {
        let stage = NotchShutterStage()
        XCTAssertEqual(stage.panel.sharingType,
                       ScreenCaptureProtection.sharingType(hide: ScreenCaptureProtection.storedHide()))
        stage.applyScreenCaptureProtection(true)
        XCTAssertEqual(stage.panel.sharingType, .none)
        XCTAssertTrue(stage.panel.ignoresMouseEvents)
    }
}
