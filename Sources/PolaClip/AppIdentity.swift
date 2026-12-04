import AppKit
import os

/// Everything that keeps PolaClip fully separate from Clipline when both are
/// installed: bundle ID, URL scheme, keychain service, preferences domain,
/// scratch folder and default host port.
enum AppIdentity {
    static let bundleID = "io.github.ctrixin.polaclip"
    static let appName = "PolaClip"
    static let urlScheme = "polaclip"
    static let keychainService = "io.github.ctrixin.polaclip"
    /// Clipline hosts on 8765, so a PolaClip host never collides with it.
    static let defaultHostPort = 8766

    static var versionOverrideForTesting: String?
    static var buildOverrideForTesting: String?

    static var version: String {
        if let override = versionOverrideForTesting { return override }
        return Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    }

    static var build: String {
        if let override = buildOverrideForTesting { return override }
        return Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "dev"
    }

    static var buildNumber: Int {
        Int(build) ?? 0
    }

    static var gitCommit: String {
        Bundle.main.object(forInfoDictionaryKey: "PolaClipGitCommit") as? String ?? ""
    }

    static var shortGitCommit: String {
        let c = gitCommit.trimmingCharacters(in: .whitespacesAndNewlines)
        return c.count > 7 ? String(c.prefix(7)) : c
    }

    static var versionDisplay: String {
        "v\(version) (Build \(build))"
    }

    static var aboutCopyText: String {
        "\(appName) \(versionDisplay)\(shortGitCommit.isEmpty ? "" : " (\(shortGitCommit))") · Protocol v3 E2EE · macOS · \(bundleID)"
    }

    /// The app's own preferences domain. Inside the bundle that is simply
    /// `.standard`; run from `swift run` it still writes to the PolaClip
    /// domain instead of a domain named after the bare executable.
    ///
    /// `PolaClip --demo` (the hero-video stage) never reaches it: preferences,
    /// scratch files and the clipboard all come from `DemoMode.live` instead.
    static let defaults: UserDefaults = {
        if DemoMode.isActive { return DemoMode.live.defaults }
        if Bundle.main.bundleIdentifier == bundleID { return .standard }
        return UserDefaults(suiteName: bundleID) ?? .standard
    }()

    /// The installed app's scratch folder.
    static let realCacheDir: URL = FileManager.default.temporaryDirectory
        .appendingPathComponent("PolaClip", isDirectory: true)

    /// Scratch files for copied images. Wiped on launch and quit.
    static let cacheDir: URL = DemoMode.isActive ? DemoMode.live.cacheDir : realCacheDir

    /// The clipboard PolaClip reads and writes: the system one, or the demo
    /// stage's private named pasteboard.
    static var pasteboard: NSPasteboard { DemoMode.isActive ? DemoMode.live.pasteboard : .general }
}

let log = Logger(subsystem: AppIdentity.bundleID, category: "app")
