import AppKit
import SwiftUI

/// `PolaClip --demo`: the real app on a private stage, driven by a real
/// pointer, for recording the landing page's hero video
/// (`scripts/demo/record-hero.sh`).
///
/// The stage shares nothing with an installed PolaClip:
///
///     preferences   the `io.github.ctrixin.polaclip.demo` suite, wiped on start and exit
///     scratch       `$TMPDIR/PolaClip-Demo-<pid>/`, wiped on start and exit
///     clipboard     a named pasteboard, never `NSPasteboard.general`
///     pinboard      in memory (`Pinboard(vault: nil)`): no vault, no Keychain
///     sync          a mock with scripted peers: no hub, no relay, no Bonjour
///     windows       visible to screen capture, above the real app's panels
///
/// It also registers no hotkey, no menu bar item, no clipboard or screenshot
/// watcher and no login item.
enum DemoMode {
    static let flag = "--demo"
    static let suiteName = AppIdentity.bundleID + ".demo"
    static let cachePrefix = "PolaClip-Demo-"
    static let pasteboardPrefix = AppIdentity.bundleID + ".demo.pasteboard."
    /// This Mac's name on the stage.
    static let deviceName = "MacBook Pro"

    static let isActive = CommandLine.arguments.contains(flag)

    /// The running stage's private preferences, scratch folder and clipboard.
    /// Only ever touched when `isActive`.
    static let live = Environment.make(pid: getpid())
    static let options = Options(arguments: CommandLine.arguments)

    // MARK: Environment

    /// Everything a demo process may write to.
    struct Environment {
        let suiteName: String
        let cacheDir: URL
        let pasteboardName: NSPasteboard.Name
        let defaults: UserDefaults

        /// - `tempRoot`: where the scratch folder goes (tests pass their own).
        static func make(pid: Int32, suiteName: String = DemoMode.suiteName,
                         tempRoot: URL = FileManager.default.temporaryDirectory) -> Environment {
            // Refuse to run rather than fall back onto the installed app's domain.
            precondition(suiteName != AppIdentity.bundleID && suiteName.hasPrefix(DemoMode.suiteName),
                         "demo preferences must stay in the demo suite")
            guard let defaults = UserDefaults(suiteName: suiteName) else {
                preconditionFailure("demo preferences suite unavailable")
            }
            return Environment(suiteName: suiteName,
                               cacheDir: tempRoot.appendingPathComponent("\(DemoMode.cachePrefix)\(pid)", isDirectory: true),
                               pasteboardName: NSPasteboard.Name("\(DemoMode.pasteboardPrefix)\(pid)"),
                               defaults: defaults)
        }

        var clipsFolder: URL { cacheDir.appendingPathComponent("Clips", isDirectory: true) }
        /// Where the mock sync would keep a pairing; it never writes one.
        var tokenDirectory: URL { cacheDir.appendingPathComponent("Sync", isDirectory: true) }
        var pasteboard: NSPasteboard { NSPasteboard(name: pasteboardName) }

        /// Forgets every preference, scratch file and clipboard entry of the
        /// stage. Run on start (a crashed run's leftovers) and on exit.
        func wipe() {
            defaults.removePersistentDomain(forName: suiteName)
            CFPreferencesAppSynchronize(suiteName as CFString)
            if cacheDir.lastPathComponent.hasPrefix(DemoMode.cachePrefix) {
                try? FileManager.default.removeItem(at: cacheDir)
            }
            let pb = pasteboard
            pb.clearContents()
            pb.releaseGlobally()
        }

        /// The stage's preferences: capture-visible windows, the capsule cue,
        /// no sound, no watchers, and the profile's tray.
        @MainActor
        func seedDefaults(_ profile: Profile) {
            let s = PolaSettings(defaults: defaults)
            s.onboardingDone = true
            s.hideFromScreenCapture = false
            s.syncFeedbackMode = .capsule
            s.sound = false
            s.watchClipboard = false
            s.watchScreenshots = false
            s.loadFavicons = false
            s.remoteAutoWriteClipboard = false
            s.edgeEnabled = true
            s.placement = .top
            s.topGlide = false
            s.topGlowStyle = .default
            s.hoverDwellDelay = DemoMode.hoverDwell
            s.trayWidthRatio = profile.trayWidthRatio
            s.cardSize = profile.cardSize
            s.flashOnLocalImage = true
            s.flashOnRemoteArrival = true
            s.feedbackScreenScope = .mouseScreen
            s.maskSecrets = true
            s.livePreview = false
        }
    }

    /// Long enough for the notch contour to visibly fill before the tray drops.
    static let hoverDwell: TimeInterval = 0.35

    // MARK: Profiles

    /// One framing of the stage. The captured area is flush with the top of
    /// the built-in display and centred on its notch.
    struct Profile: Equatable {
        let name: String
        /// The captured area, in points.
        let cropSize: CGSize
        /// The encoded video, in pixels.
        let outputSize: CGSize
        let trayWidthRatio: Double
        let cardSize: CardSizePreset
        let includesLinkCard: Bool
        /// Where the pointer rests at the loop seam: crop-local, top-left origin.
        let restPoint: CGPoint

        /// 16:9 → 1920 × 1080.
        static let desktop = Profile(name: "desktop", cropSize: CGSize(width: 1152, height: 648),
                                     outputSize: CGSize(width: 1920, height: 1080), trayWidthRatio: 0.56,
                                     cardSize: .standard, includesLinkCard: true,
                                     restPoint: CGPoint(x: 764, y: 476))
        /// 4:5 → 1080 × 1350.
        static let mobile = Profile(name: "mobile", cropSize: CGSize(width: 864, height: 1080),
                                    outputSize: CGSize(width: 1080, height: 1350), trayWidthRatio: 0.45,
                                    cardSize: .standard, includesLinkCard: false,
                                    restPoint: CGPoint(x: 566, y: 640))
        static let all = [desktop, mobile]

        static func named(_ name: String) -> Profile? { all.first { $0.name == name } }

        /// The captured area on a screen, AppKit global coordinates.
        func cropRect(in screenFrame: CGRect) -> CGRect {
            CGRect(x: (screenFrame.midX - cropSize.width / 2).rounded(), y: screenFrame.maxY - cropSize.height,
                   width: cropSize.width, height: cropSize.height)
        }

        func fits(_ screenFrame: CGRect) -> Bool {
            cropSize.width <= screenFrame.width && cropSize.height <= screenFrame.height
        }

        /// The open tray's width on a screen `visibleWidth` wide.
        func trayWidth(visibleWidth: CGFloat) -> CGFloat {
            TrayLayout.width(visibleWidth: visibleWidth, ratio: trayWidthRatio)
        }
    }

    // MARK: Command line

    /// `--demo [--demo-profile desktop|mobile] [--demo-out <dir>] [--demo-filter app|display]`.
    /// Without `--demo-out` the take is rehearsed but not recorded.
    struct Options: Equatable {
        var profile = Profile.desktop
        var outputDirectory: URL?
        var filter = "app"
        var unknownProfile: String?

        init(arguments: [String]) {
            func value(_ name: String) -> String? {
                guard let i = arguments.firstIndex(of: name), i + 1 < arguments.count else { return nil }
                return arguments[i + 1]
            }
            if let name = value("--demo-profile") {
                if let p = Profile.named(name) { profile = p } else { unknownProfile = name }
            }
            if let out = value("--demo-out") { outputDirectory = URL(fileURLWithPath: out, isDirectory: true) }
            if let f = value("--demo-filter") { filter = f }
        }
    }

    // MARK: The mock services

    /// The three other devices on the stage.
    static let peers: [CrossSync.RemoteDevice] = [
        CrossSync.RemoteDevice(deviceID: "d0e0000000000000000000000000a116", name: "iPhone 16 Pro", platform: "ios"),
        CrossSync.RemoteDevice(deviceID: "d0e0000000000000000000000000f01d", name: "Z Fold 8", platform: "android"),
        CrossSync.RemoteDevice(deviceID: "d0e000000000000000000000000000bc", name: "XIN-PC", platform: "windows"),
    ]

    /// The device the photo is dragged onto, and the one the last clip arrives from.
    static var phone: CrossSync.RemoteDevice { peers[0] }

    /// A `CrossSync` that is "connected" to `peers` without ever opening a
    /// socket: no group, no hub, no relay stream, no keychain, no observers.
    @MainActor
    static func makeSync(_ env: Environment) -> CrossSync {
        let sync = CrossSync(defaults: env.defaults, tokenDirectory: env.tokenDirectory, observeSystem: false,
                             useKeychain: false)
        sync.installDemoMock(deviceName: deviceName, peers: peers)
        return sync
    }

    /// In memory only: nothing is read from or written to the encrypted vault.
    @MainActor
    static func makePinboard() -> Pinboard { Pinboard(vault: nil) }

    // MARK: Window levels

    /// The installed app's tray sits at `.popUpMenu`; the stage and every
    /// demo panel sit above it, and below the system's drag image.
    static let windowElevation = 150

    static func elevated(_ base: NSWindow.Level) -> NSWindow.Level {
        NSWindow.Level(rawValue: base.rawValue + windowElevation)
    }

    /// `base` normally; lifted above the real app on the stage.
    static func level(_ base: NSWindow.Level) -> NSWindow.Level { isActive ? elevated(base) : base }

    /// The backdrop: above the real tray, below every lifted demo panel.
    static var stageLevel: NSWindow.Level { NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 1) }

    // MARK: Lifecycle

    private static var signalSources: [DispatchSourceSignal] = []

    /// Before anything reads a preference: a clean, seeded environment.
    @MainActor
    static func bootstrap(_ app: NSApplication) {
        live.wipe()
        try? FileManager.default.createDirectory(at: live.clipsFolder, withIntermediateDirectories: true)
        live.seedDefaults(options.profile)
        // The stage is lit like the landing page, whatever this Mac is set to.
        app.appearance = NSAppearance(named: .aqua)
        // Ctrl-C / kill still leave nothing behind.
        for sig in [SIGINT, SIGTERM] {
            signal(sig, SIG_IGN)
            let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            src.setEventHandler { MainActor.assumeIsolated { finish(code: 130) } }
            src.resume()
            signalSources.append(src)
        }
    }

    /// Hooks run just before the stage exits (pointer back where it was, …).
    @MainActor static var onFinish: [() -> Void] = []

    /// Leaves nothing behind, then exits.
    @MainActor
    static func finish(code: Int32) -> Never {
        for hook in onFinish { hook() }
        onFinish = []
        shutdown()
        exit(code)
    }

    static func shutdown() {
        guard isActive else { return }
        live.wipe()
    }

    // MARK: Anchors

    /// Where the tray's controls sit, in the tray's own top-left coordinate
    /// space, so the director can aim the real pointer at them.
    @MainActor static var anchors: [String: CGRect] = [:]

    static func cardAnchor(_ index: Int) -> String { "card:\(index)" }
    static func portAnchor(_ deviceName: String) -> String { "port:\(deviceName)" }
}

// MARK: - Anchor plumbing (renders nothing off the stage)

struct DemoAnchorKey: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

/// A control the director may aim at. Empty unless `--demo`.
struct DemoAnchor: View {
    static let space = "PolaClip.demoTray"
    let key: String

    var body: some View {
        if DemoMode.isActive {
            GeometryReader { g in
                Color.clear.preference(key: DemoAnchorKey.self, value: [key: g.frame(in: .named(Self.space))])
            }
        }
    }
}

extension View {
    /// The tray root: collects the anchors below it. Unchanged unless `--demo`.
    @ViewBuilder func demoAnchorRoot() -> some View {
        if DemoMode.isActive {
            coordinateSpace(name: DemoAnchor.space)
                .onPreferenceChange(DemoAnchorKey.self) { anchors in
                    MainActor.assumeIsolated { DemoMode.anchors = anchors }
                }
        } else {
            self
        }
    }
}
