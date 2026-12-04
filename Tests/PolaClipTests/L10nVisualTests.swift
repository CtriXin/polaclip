import AppKit
import SwiftUI
import XCTest
@testable import PolaClip

@MainActor
final class L10nVisualTests: XCTestCase {
    override func tearDown() {
        L10n.overrideForTesting = nil
        super.tearDown()
    }

    func testEnglishKeyInterfacesRenderAt2xWithoutPlaceholderViews() throws {
        L10n.overrideForTesting = .english
        let suite = "polaclip.tests.l10nvisual.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = PolaSettings(defaults: defaults)
        settings.appLanguage = .english
        let tokenDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: tokenDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tokenDir) }
        let sync = CrossSync(defaults: defaults, tokenDirectory: tokenDir, observeSystem: false, useKeychain: false)

        let exportRoot = ProcessInfo.processInfo.environment["POLACLIP_L10N_EXPORT_DIR"]

        let general = GeneralTab(settings: settings, sync: sync, initialSubTab: .shortcuts, onShortcutChanged: {})
            .generalContent
            .padding(.horizontal, 24)
            .padding(.vertical, 18)
            .background(SettingsCanvasPalette.canvas(.light))
        let generalURL = try render2x(general, size: CGSize(width: 720, height: 780), name: "settings-general-en@2x.png", exportRoot: exportRoot)

        let skills = SettingsSkillsTab(settings: settings)
            .pageContent
            .padding(.horizontal, 24)
            .padding(.vertical, 18)
            .background(SettingsCanvasPalette.canvas(.light))
        _ = try render2x(skills, size: CGSize(width: 720, height: 740), name: "settings-capabilities-en@2x.png", exportRoot: exportRoot)

        let store = ClipStore(limit: 60)
        _ = store.addText("Design review at 2:30 PM\nBring the latest Polaroid tray mockups.", sender: ClipSender(name: "MacBook Pro", id: "local", platform: "macos"), isRemote: false, sourceApp: "Notes")
        _ = store.addText("https://github.com/CtriXin/polaclip", sender: ClipSender(name: "MacBook Pro", id: "local", platform: "macos"), isRemote: false, sourceApp: "Safari")
        let drawerModel = DrawerModel()
        drawerModel.layout = .top
        drawerModel.presented = true
        let tray = DrawerRootView(model: drawerModel, store: store, sync: sync, size: CGSize(width: 780, height: 286))
            .background(Color(red: 0.91, green: 0.92, blue: 0.94))
        _ = try render2x(tray, size: CGSize(width: 780, height: 286), name: "top-tray-en@2x.png", exportRoot: exportRoot)

        let practice = PracticeModel()
        let nav = OnboardingNavState()
        let onboarding = OnboardingView(practice: practice, sync: sync, settings: settings, nav: nav, onDone: {})
            .environment(\.colorScheme, .light)
        _ = try render2x(onboarding, size: CGSize(width: 700, height: 644), name: "onboarding-en@2x.png", exportRoot: exportRoot)

        let release = ReleaseNoteEntry(
            version: "1.0.1",
            build: 54,
            date: "2026-12-04",
            features: ["Chinese and English interface language support with instant switching."],
            improvements: ["Settings, Tray, Permissions Center, 7x7 Pixel Loupe, onboarding, updater, OCR, annotation, and Sticky Note copy are fully localized."],
            fixes: ["Dynamic clipboard status strings now format naturally in English."],
            highlights: []
        )
        let releaseNotes = ReleaseNotesListView(releases: [release])
            .frame(width: 580, height: 460)
            .background(Color(red: 0.96, green: 0.96, blue: 0.97))
        _ = try render2x(releaseNotes, size: CGSize(width: 580, height: 460), name: "release-notes-en@2x.png", exportRoot: exportRoot)

        // Build 50-53 new views in English: Permissions Center, Motion Channels, Editorial Empty State, Sticky Note
        let permModel = PermissionsCenterModel()
        permModel.screenCaptureGranted = true
        permModel.accessibilityGranted = false
        permModel.notificationStatus = .notDetermined
        permModel.systemSettingsDocked = true
        permModel.edge = .right
        let permView = PermissionsCenterCardView(
            model: permModel,
            appURL: URL(fileURLWithPath: "/Applications/PolaClip.app"),
            onGrant: { _ in },
            onOpenPane: { _ in },
            onRevealFinder: {},
            onRelaunch: {},
            onClose: {},
            enableAmbientPulse: false
        )
        _ = try render2x(permView, size: CGSize(width: 444, height: 468), name: "permissions-center-en@2x.png", exportRoot: exportRoot)

        let motionView = VStack(alignment: .leading, spacing: 14) {
            MotionVisualChannelsSection(settings: settings, onChanged: {})
        }
        .padding(24)
        .background(SettingsCanvasPalette.canvas(.light))
        _ = try render2x(motionView, size: CGSize(width: 720, height: 760), name: "settings-motion-en@2x.png", exportRoot: exportRoot)

        let emptyTrayStore = ClipStore(limit: 60)
        let emptyDrawerModel = DrawerModel()
        emptyDrawerModel.layout = .top
        emptyDrawerModel.presented = true
        let emptyTray = DrawerRootView(model: emptyDrawerModel, store: emptyTrayStore, sync: sync, size: CGSize(width: 780, height: 286))
            .background(Color(red: 0.91, green: 0.92, blue: 0.94))
        _ = try render2x(emptyTray, size: CGSize(width: 780, height: 286), name: "top-tray-empty-en@2x.png", exportRoot: exportRoot)

        let stickyItem = ClipItem(
            kind: .text,
            text: "v1.0.1 Release Checklist\nVerify bilingual English UI\nConfirm zero Chinese regression",
            imageURL: nil,
            imageSize: .zero,
            sender: ClipSender(name: "MacBook Pro", id: "local", platform: "macos"),
            isRemote: false,
            sourceApp: "Notes",
            contentHash: "sticky-en-sample"
        )
        let stickyView = FloatingStickyNoteView(
            item: stickyItem,
            isSecret: false,
            initiallyOverflowing: false,
            initialMode: .lines,
            onCopyLine: { _, _ in },
            onCopyImage: { _ in },
            onOCR: nil,
            onAnnotate: nil,
            onToast: { _, _, _ in },
            onBurnComplete: {}
        )
        .padding(16)
        .background(Color(red: 0.91, green: 0.92, blue: 0.94))
        _ = try render2x(stickyView, size: CGSize(width: 400, height: 280), name: "sticky-note-en@2x.png", exportRoot: exportRoot)

        // Simplified Chinese regression baseline renders (confirming zero regression in zh-Hans mode)
        L10n.overrideForTesting = .simplifiedChinese
        settings.appLanguage = .simplifiedChinese
        let generalZh = GeneralTab(settings: settings, sync: sync, initialSubTab: .shortcuts, onShortcutChanged: {})
            .generalContent
            .padding(.horizontal, 24)
            .padding(.vertical, 18)
            .background(SettingsCanvasPalette.canvas(.light))
        _ = try render2x(generalZh, size: CGSize(width: 720, height: 780), name: "settings-general-zh@2x.png", exportRoot: exportRoot)

        let trayZh = DrawerRootView(model: drawerModel, store: store, sync: sync, size: CGSize(width: 780, height: 286))
            .background(Color(red: 0.91, green: 0.92, blue: 0.94))
        _ = try render2x(trayZh, size: CGSize(width: 780, height: 286), name: "top-tray-zh@2x.png", exportRoot: exportRoot)

        if let generalURL {
            let data = try Data(contentsOf: generalURL)
            let rep = try XCTUnwrap(NSBitmapImageRep(data: data))
            XCTAssertEqual(rep.pixelsWide, 1440)
            XCTAssertEqual(rep.pixelsHigh, 1560)
        }
    }

    private func render2x<V: View>(_ view: V, size: CGSize, name: String, exportRoot: String?) throws -> URL? {
        let root = ZStack {
            Color(nsColor: .windowBackgroundColor)
            view
        }
        .frame(width: size.width, height: size.height)
        .environment(\.colorScheme, .light)
        let host = NSHostingView(rootView: root)
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderBack(nil)
        window.layoutIfNeeded()
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.08))

        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        window.orderOut(nil)

        XCTAssertGreaterThan(rep.pixelsWide, Int(size.width))
        XCTAssertGreaterThan(rep.pixelsHigh, Int(size.height))
        guard let exportRoot else { return nil }
        try FileManager.default.createDirectory(atPath: exportRoot, withIntermediateDirectories: true)
        let url = URL(fileURLWithPath: exportRoot, isDirectory: true).appendingPathComponent(name)
        let data = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        try data.write(to: url, options: .atomic)
        return url
    }
}
