import AppKit
import XCTest
@testable import PolaClip

/// `PolaClip --demo` (the hero-video stage) must leave an installed PolaClip
/// exactly as it found it: its preferences, scratch folder, clipboard and
/// encrypted pinboard are never read into the stage nor written from it,
/// and its sync never touches a network.
@MainActor
final class DemoIsolationTests: XCTestCase {
    private static let testSuite = "\(DemoMode.suiteName).tests"
    private var environments: [DemoMode.Environment] = []
    private var roots: [URL] = []

    override func tearDown() {
        for env in environments { env.wipe() }
        for root in roots { try? FileManager.default.removeItem(at: root) }
        environments = []
        roots = []
        super.tearDown()
    }

    /// A stage environment of its own: a separate suite and temp root, so the
    /// tests never collide with a take being recorded right now. One fixed
    /// suite name (wiped before and after each test) rather than one per
    /// test: a wiped domain still leaves an empty plist in ~/Library/Preferences.
    private func makeEnvironment() -> DemoMode.Environment {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("polaclip-demo-tests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let env = DemoMode.Environment.make(pid: Int32.random(in: 100_000...900_000),
                                            suiteName: Self.testSuite,
                                            tempRoot: root)
        env.wipe()
        environments.append(env)
        roots.append(root)
        return env
    }

    private func realPreferences() -> NSDictionary? {
        UserDefaults.standard.persistentDomain(forName: AppIdentity.bundleID).map { $0 as NSDictionary }
    }

    private func listing(_ dir: URL) -> [String] {
        let fm = FileManager.default
        let names = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
        return names.sorted().map { name in
            let attrs = try? fm.attributesOfItem(atPath: dir.appendingPathComponent(name).path)
            return "\(name)|\(attrs?[.size] ?? 0)|\(attrs?[.modificationDate] ?? Date.distantPast)"
        }
    }

    // MARK: Off by default

    func testDemoModeIsOffWithoutTheFlag() {
        XCTAssertFalse(DemoMode.isActive, "the test runner is not started with --demo")
        XCTAssertEqual(AppIdentity.cacheDir, AppIdentity.realCacheDir)
        XCTAssertEqual(AppIdentity.pasteboard.name, NSPasteboard.general.name)
        // Off the stage every panel keeps its usual level.
        XCTAssertEqual(DemoMode.level(.popUpMenu), .popUpMenu)
        XCTAssertEqual(DrawerPanel().level, .popUpMenu)
        XCTAssertEqual(DrawerPanel().sharingType, ScreenCaptureProtection.currentSharingType)
    }

    func testCommandLineOptions() {
        let none = DemoMode.Options(arguments: ["PolaClip", "--demo"])
        XCTAssertEqual(none.profile, .desktop)
        XCTAssertNil(none.outputDirectory, "no --demo-out: rehearse only, record nothing")
        XCTAssertEqual(none.filter, "app")

        let full = DemoMode.Options(arguments: ["PolaClip", "--demo", "--demo-profile", "mobile", "--demo-out", "/tmp/x",
                                                "--demo-filter", "display"])
        XCTAssertEqual(full.profile, .mobile)
        XCTAssertEqual(full.outputDirectory?.path, "/tmp/x")
        XCTAssertEqual(full.filter, "display")
        XCTAssertEqual(DemoMode.Options(arguments: ["--demo", "--demo-profile", "tv"]).unknownProfile, "tv")
    }

    // MARK: Names never collide with the installed app

    func testEnvironmentNamesStayClearOfTheInstalledApp() {
        let live = DemoMode.Environment.make(pid: 4242)
        XCTAssertEqual(live.suiteName, "io.github.ctrixin.polaclip.demo")
        XCTAssertNotEqual(live.suiteName, AppIdentity.bundleID)
        XCTAssertEqual(live.cacheDir.lastPathComponent, "PolaClip-Demo-4242")
        XCTAssertNotEqual(live.cacheDir.standardizedFileURL, AppIdentity.realCacheDir.standardizedFileURL)

        // Neither folder is inside the other, so wiping one can never reach the other.
        let demo = live.cacheDir.standardizedFileURL.path + "/"
        let real = AppIdentity.realCacheDir.standardizedFileURL.path + "/"
        XCTAssertFalse(demo.hasPrefix(real))
        XCTAssertFalse(real.hasPrefix(demo))
        XCTAssertTrue(live.clipsFolder.path.hasPrefix(demo))
        XCTAssertTrue(live.tokenDirectory.path.hasPrefix(demo))

        // Nothing of the stage lives under Application Support (vault, pairing).
        let support = PinboardVault.defaultDirectory.standardizedFileURL.path
        XCTAssertFalse(demo.hasPrefix(support))
        XCTAssertFalse(live.tokenDirectory.standardizedFileURL.path.hasPrefix(SecretFile.defaultDirectory.standardizedFileURL.path))

        XCTAssertNotEqual(live.pasteboardName, NSPasteboard.general.name)
        XCTAssertTrue(live.pasteboardName.rawValue.hasPrefix(DemoMode.pasteboardPrefix))
        XCTAssertNotEqual(DemoMode.Environment.make(pid: 1).pasteboardName, DemoMode.Environment.make(pid: 2).pasteboardName)
    }

    // MARK: Preferences

    func testStagePreferencesNeverReachTheRealDomain() {
        let before = realPreferences()
        let env = makeEnvironment()
        env.seedDefaults(.mobile)

        let stage = PolaSettings(defaults: env.defaults)
        XCTAssertFalse(stage.hideFromScreenCapture, "the stage must be visible to the recorder")
        XCTAssertEqual(stage.windowSharingType, .readOnly)
        XCTAssertFalse(ScreenCaptureProtection.storedHide(env.defaults))
        XCTAssertEqual(stage.syncFeedbackMode, .capsule)
        XCTAssertFalse(stage.sound)
        XCTAssertFalse(stage.watchClipboard, "the stage never reads the real clipboard")
        XCTAssertFalse(stage.watchScreenshots, "the stage never reads the real screenshots folder")
        XCTAssertFalse(stage.loadFavicons, "no favicon requests")
        XCTAssertFalse(stage.remoteAutoWriteClipboard)
        XCTAssertTrue(stage.onboardingDone)
        XCTAssertEqual(stage.placement, .top)
        XCTAssertEqual(stage.hoverDwellDelay, DemoMode.hoverDwell, accuracy: 0.0001)
        XCTAssertEqual(stage.trayWidthRatio, DemoMode.Profile.mobile.trayWidthRatio, accuracy: 0.0001)
        XCTAssertEqual(stage.cardSize, DemoMode.Profile.mobile.cardSize)

        // More writes, as the running stage would make them.
        stage.deviceAliases = ["d": "Stage"]
        stage.excludedApps = ["demo.only"]
        XCTAssertEqual(env.defaults.stringArray(forKey: "privacy.excludedApps"), ["demo.only"])

        XCTAssertEqual(realPreferences(), before, "the installed app's preferences are untouched")
    }

    func testWipeForgetsTheStagePreferences() {
        let env = makeEnvironment()
        env.seedDefaults(.desktop)
        XCTAssertNotNil(env.defaults.object(forKey: ScreenCaptureProtection.defaultsKey))
        env.wipe()
        XCTAssertTrue((UserDefaults.standard.persistentDomain(forName: env.suiteName) ?? [:]).isEmpty,
                      "ephemeral: nothing survives the exit")
        XCTAssertNil(env.defaults.object(forKey: ScreenCaptureProtection.defaultsKey))
        // A fresh start therefore reads the product defaults again, not a previous take's.
        XCTAssertTrue(PolaSettings(defaults: env.defaults).hideFromScreenCapture)
    }

    // MARK: Scratch folder

    func testWipeRemovesOnlyTheStageScratchFolder() throws {
        let env = makeEnvironment()
        let fm = FileManager.default
        // A sibling standing in for the installed app's `$TMPDIR/PolaClip`.
        let sibling = env.cacheDir.deletingLastPathComponent().appendingPathComponent("PolaClip", isDirectory: true)
        try fm.createDirectory(at: sibling.appendingPathComponent("Clips"), withIntermediateDirectories: true)
        let keep = sibling.appendingPathComponent("Clips/real.png")
        try Data([1, 2, 3]).write(to: keep)

        try fm.createDirectory(at: env.clipsFolder, withIntermediateDirectories: true)
        let scratch = env.clipsFolder.appendingPathComponent("stage.png")
        try Data([4, 5, 6]).write(to: scratch)

        env.wipe()
        XCTAssertFalse(fm.fileExists(atPath: env.cacheDir.path))
        XCTAssertTrue(fm.fileExists(atPath: keep.path), "a neighbouring PolaClip scratch folder survives")
    }

    // MARK: Clipboard

    func testStageClipboardNeverTouchesTheGeneralPasteboard() {
        let env = makeEnvironment()
        let general = NSPasteboard.general.changeCount
        let me = ClipSender(name: DemoMode.deviceName, id: nil, platform: "macos")

        let note = ClipItem(kind: .text, text: DemoSeed.checklist, imageURL: nil, sender: me, isRemote: false,
                            contentHash: "note")
        ClipboardWatcher.copy(note, mode: .plain, pasteboard: env.pasteboard)
        XCTAssertEqual(env.pasteboard.string(forType: .string), DemoSeed.checklist)
        XCTAssertNotNil(note.copiedAt, "the ✓ COPIED stamp still fires")

        let secret = ClipItem(kind: .secret, text: DemoSeed.secretText, imageURL: nil, sender: me, isRemote: false,
                              contentHash: "secret")
        ClipboardWatcher.copy(secret, mode: .plain, pasteboard: env.pasteboard)
        XCTAssertEqual(env.pasteboard.string(forType: .string), DemoSeed.secretText)
        XCTAssertNotNil(env.pasteboard.types?.first { $0 == ClipboardWatcher.concealedType })

        AppDelegate.writeRemoteText("from the stage", concealed: false, pasteboard: env.pasteboard)
        XCTAssertEqual(env.pasteboard.string(forType: .string), "from the stage")

        XCTAssertEqual(NSPasteboard.general.changeCount, general, "the real clipboard was never written")

        env.wipe()
        XCTAssertNil(env.pasteboard.string(forType: .string))
        XCTAssertEqual(NSPasteboard.general.changeCount, general)
    }

    // MARK: Pinboard vault

    func testStagePinboardHasNoVault() {
        let vaultBefore = listing(PinboardVault.defaultDirectory)
        let board = DemoMode.makePinboard()
        XCTAssertNil(board.vault, "in memory only: no pinboard.enc, no key file, no Keychain item")
        XCTAssertEqual(board.groups.map(\.name), [Pinboard.commonGroupName, Pinboard.secretGroupName])
        XCTAssertTrue(board.items.isEmpty, "nothing is read from the real vault")
        XCTAssertNotNil(board.pin(text: DemoSeed.secretText, title: DemoSeed.secretTitle, group: Pinboard.secretGroupName))
        XCTAssertEqual(board.items.count, 1)
        XCTAssertEqual(listing(PinboardVault.defaultDirectory), vaultBefore, "the real vault folder is untouched")
    }

    // MARK: Sync

    func testStageSyncIsAScriptedMockWithoutANetwork() async {
        let env = makeEnvironment()
        let before = realPreferences()
        let sync = DemoMode.makeSync(env)

        XCTAssertTrue(sync.isDemoMock)
        XCTAssertTrue(sync.isEnabled)
        XCTAssertEqual(sync.state, .connected)
        XCTAssertFalse(sync.isPaired, "no group, no keys, no pairing")
        XCTAssertNil(sync.group)
        XCTAssertEqual(sync.lanListenURL, "", "no LAN listener")
        XCTAssertEqual(sync.deviceName, DemoMode.deviceName)
        XCTAssertEqual(sync.otherDevices.map(\.name), ["iPhone 16 Pro", "Z Fold 8", "XIN-PC"])
        XCTAssertEqual(sync.otherDevices.map(\.sourcePlatform), [.iphone, .android, .windows])

        // Lifecycle calls that would normally open sockets do nothing.
        sync.restart()
        sync.startIfEnabled()
        sync.stop()
        XCTAssertEqual(sync.state, .connected)
        XCTAssertEqual(sync.otherDevices.count, 3)
        XCTAssertEqual(sync.lanListenURL, "")

        // Sends are acknowledged locally.
        let sentText = expectation(description: "text acknowledged")
        let sentImage = expectation(description: "image acknowledged")
        XCTAssertTrue(sync.pushText("hello", completion: { ok in XCTAssertTrue(ok); sentText.fulfill() }))
        XCTAssertTrue(sync.pushImage(Data([0x89, 0x50]), target: DemoMode.phone,
                                     completion: { ok in XCTAssertTrue(ok); sentImage.fulfill() }))
        XCTAssertFalse(sync.pushText(""))
        await fulfillment(of: [sentText, sentImage], timeout: 3)
        XCTAssertEqual(sync.demoSends, [
            CrossSync.DemoSend(kind: "text", bytes: 5, target: nil),
            CrossSync.DemoSend(kind: "image", bytes: 2, target: "iPhone 16 Pro"),
        ])

        // Nothing was persisted as a pairing, and nothing reached the real domain.
        XCTAssertFalse(FileManager.default.fileExists(atPath: env.tokenDirectory.path))
        XCTAssertEqual(realPreferences(), before)
    }

    func testARealSyncInstanceIsNeverAMock() {
        let env = makeEnvironment()
        let sync = CrossSync(defaults: env.defaults, tokenDirectory: env.tokenDirectory, observeSystem: false)
        XCTAssertFalse(sync.isDemoMock)
        XCTAssertFalse(sync.pushText("hello"), "an unpaired real instance still refuses to send")
        XCTAssertTrue(sync.demoSends.isEmpty)
    }

    // MARK: Window levels

    func testStageLevelsSitAboveTheRealAppAndBelowTheDragImage() {
        let handle = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        let drag = Int(CGWindowLevelForKey(.draggingWindow))
        // The installed app's tray, preview, toast and capsule are at .popUpMenu.
        XCTAssertGreaterThan(DemoMode.stageLevel.rawValue, NSWindow.Level.popUpMenu.rawValue)
        for base in [handle, NSWindow.Level.popUpMenu] {
            XCTAssertGreaterThan(DemoMode.elevated(base).rawValue, DemoMode.stageLevel.rawValue, "above the backdrop")
            XCTAssertLessThan(DemoMode.elevated(base).rawValue, drag, "the dragged print stays on top")
        }
        XCTAssertLessThan(DemoMode.elevated(handle).rawValue, DemoMode.elevated(.popUpMenu).rawValue, "order is kept")
    }

    // MARK: The cards

    func testSeedCardsAreMadeUpAndStayInTheStageFolder() throws {
        let env = makeEnvironment()
        let me = ClipSender(name: DemoMode.deviceName, id: "me", platform: "macos")
        let desktop = try DemoSeed.makeItems(profile: .desktop, clipsFolder: env.clipsFolder, me: me)
        XCTAssertEqual(desktop.map(\.kind), [.image, .text, .secret, .link, .text])
        XCTAssertEqual(desktop.map(\.isRemote), [false, false, false, false, true])

        let photo = try XCTUnwrap(desktop[0].imageURL)
        XCTAssertTrue(photo.path.hasPrefix(env.clipsFolder.path + "/"))
        let rep = try XCTUnwrap(NSBitmapImageRep(data: try Data(contentsOf: photo)))
        XCTAssertEqual(CGSize(width: rep.pixelsWide, height: rep.pixelsHigh), DemoSeed.photoPixelSize)
        XCTAssertEqual(try DemoSeed.landscapePNG(), try DemoSeed.landscapePNG(), "the same print on every take")

        XCTAssertTrue(desktop[1].looksLikeMarkdown)
        XCTAssertEqual(desktop[2].title, "Staging API key")
        XCTAssertEqual(desktop[2].displayText, Secrets.conceal(DemoSeed.secretText), "the secret is never legible")
        XCTAssertEqual(desktop[3].link?.host, "github.com")
        XCTAssertEqual(desktop[4].sender.name, "iPhone 16 Pro")
        XCTAssertEqual(desktop[4].sender.sourcePlatform, .iphone)

        let mobile = try DemoSeed.makeItems(profile: .mobile, clipsFolder: env.clipsFolder, me: me)
        XCTAssertEqual(mobile.map(\.kind), [.image, .text, .secret, .text])

        // Seeding replaces the strip as given and keeps the shared print on disk.
        let store = ClipStore(limit: 3)
        store.seed(desktop)
        store.unreadRemote = 2
        store.seed(mobile)
        XCTAssertEqual(store.items.map(\.id), mobile.map(\.id))
        XCTAssertEqual(store.unreadRemote, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: photo.path))
    }

    // MARK: Framing and timing

    func testProfilesFrameTheNotchAndFitTheirTray() {
        let screen = CGRect(x: 0, y: 0, width: 1728, height: 1117)   // 16" MacBook Pro
        XCTAssertEqual(DemoMode.Profile.desktop.outputSize, CGSize(width: 1920, height: 1080))
        XCTAssertEqual(DemoMode.Profile.mobile.outputSize, CGSize(width: 1080, height: 1350))
        for p in DemoMode.Profile.all {
            XCTAssertTrue(p.fits(screen), p.name)
            let crop = p.cropRect(in: screen)
            XCTAssertEqual(crop.maxY, screen.maxY, "\(p.name): flush with the top edge")
            XCTAssertEqual(crop.midX, screen.midX, accuracy: 0.5, "\(p.name): centred on the notch")
            XCTAssertTrue(screen.contains(crop), p.name)
            XCTAssertEqual(p.cropSize.width / p.cropSize.height, p.outputSize.width / p.outputSize.height, accuracy: 0.0001)
            XCTAssertGreaterThanOrEqual(p.cropSize.width * 2, p.outputSize.width, "\(p.name): never upscaled from a Retina capture")

            // The whole tray is in frame, and every card is on it without paging.
            let tray = p.trayWidth(visibleWidth: screen.width)
            XCTAssertLessThanOrEqual(tray + 2 * 24, p.cropSize.width, p.name)
            let cards = CGFloat(p.includesLinkCard ? 5 : 4)
            XCTAssertLessThanOrEqual(cards * p.cardSize.size.width + (cards - 1) * 18 + 44, tray, p.name)

            // The pointer rests in frame, clear of the tray.
            XCTAssertTrue(CGRect(origin: .zero, size: p.cropSize).insetBy(dx: 40, dy: 40).contains(p.restPoint), p.name)
            XCTAssertGreaterThan(p.restPoint.y, 38 + TrayLayout.height(card: p.cardSize) + 60, p.name)
        }
        XCTAssertFalse(DemoMode.Profile.desktop.fits(CGRect(x: 0, y: 0, width: 1024, height: 640)))
    }

    func testTimelineIsOneEightSecondLoop() {
        let t = DemoDirector.Timeline.self
        XCTAssertEqual(t.duration, 8.0)
        // Strictly ordered beats.
        let beats = [t.shutterAt, t.approach.lowerBound, t.approach.upperBound, t.planAt, t.toPhoto.lowerBound,
                     t.toPhoto.upperBound, t.grabAt, t.tug.lowerBound, t.tug.upperBound, t.dragDeadline, t.dragArrive,
                     t.dropAt, t.toChecklist.lowerBound, t.toChecklist.upperBound, t.clickAt,
                     t.clickAt + t.clickHold, t.leave.lowerBound, t.remoteAt.lowerBound, t.remoteAt.upperBound,
                     t.leave.upperBound, t.duration]
        XCTAssertEqual(beats, beats.sorted())
        XCTAssertEqual(Set(beats).count, beats.count)
        XCTAssertGreaterThanOrEqual(t.dragArrive - (t.dragDeadline + t.dragLead), 0.25, "even a late drag gets a real glide")

        // The seam: by 8.0 the pointer is back at rest and the capsule has faded out.
        XCTAssertLessThan(t.leave.upperBound, t.duration)
        XCTAssertLessThanOrEqual(t.remoteAt.upperBound + DiscreetFeedback.remoteCapsuleDuration + 0.3, t.duration - 0.05)
        XCTAssertLessThan(NotchFeedback.shutterDuration, t.planAt)
        // "已定向发送" is gone before the arrival is announced.
        XCTAssertLessThan(t.dropAt + CrossSync.demoSendDelay + t.toastDuration, t.remoteAt.lowerBound)
        XCTAssertTrue(t.rotateRange.contains(t.planAt))
    }

    func testPointerPathIsMinimumJerk() {
        let f = DemoDirector.Timeline.minimumJerk
        XCTAssertEqual(f(0), 0)
        XCTAssertEqual(f(1), 1)
        XCTAssertEqual(f(0.5), 0.5, accuracy: 1e-12)
        XCTAssertEqual(f(-1), 0)
        XCTAssertEqual(f(2), 1)
        var last = 0.0
        for i in 1...200 {
            let v = f(Double(i) / 200)
            XCTAssertGreaterThanOrEqual(v, last)
            last = v
        }
        // Starts and ends at rest: next to no travel in the first and last 5%.
        XCTAssertLessThan(f(0.05), 0.002)
        XCTAssertGreaterThan(f(0.95), 0.998)

        let seg = DemoPointer.Segment(start: 1, end: 2, from: CGPoint(x: 10, y: 20), to: CGPoint(x: 310, y: 120), bend: 0.12)
        XCTAssertEqual(seg.point(at: 1), CGPoint(x: 10, y: 20))
        XCTAssertEqual(seg.point(at: 2).x, 310, accuracy: 1e-9)
        XCTAssertEqual(seg.point(at: 2).y, 120, accuracy: 1e-9)
        // The arc bulges off the straight line mid-way.
        let mid = seg.point(at: 1.5)
        XCTAssertGreaterThan(abs((mid.y - 20) * 300 - (mid.x - 10) * 100) / hypot(300, 100), 10)

        let pointer = DemoPointer()
        XCTAssertNil(pointer.planned(at: 1.5))
        pointer.move(from: .zero, to: CGPoint(x: 100, y: 0), during: 1...2)
        XCTAssertEqual(pointer.planned(at: 1.5)?.x ?? 0, 50, accuracy: 1e-9)
        XCTAssertNil(pointer.planned(at: 2.5))
        XCTAssertEqual(pointer.maxDeviation, 0)
    }

    // MARK: Behaviour the take relies on

    func testDropHintIsOnlyForThingsDraggedInFromOutside() {
        let model = DrawerModel()
        XCTAssertFalse(model.showsDropHint)
        model.drawerDropTargeted = true
        XCTAssertTrue(model.showsDropHint, "a file dragged in from another app")
        model.draggingItemID = UUID()
        XCTAssertFalse(model.showsDropHint, "one of our own cards on its way to a device port")
    }

    func testAnchorNames() {
        XCTAssertEqual(DemoMode.cardAnchor(1), "card:1")
        XCTAssertEqual(DemoMode.portAnchor(DemoMode.phone.name), "port:iPhone 16 Pro")
        XCTAssertEqual(DemoAnchorKey.defaultValue, [:])
        var merged = ["a": CGRect(x: 0, y: 0, width: 1, height: 1)]
        DemoAnchorKey.reduce(value: &merged) { ["b": CGRect(x: 2, y: 2, width: 3, height: 3)] }
        XCTAssertEqual(Set(merged.keys), ["a", "b"])
    }
}
