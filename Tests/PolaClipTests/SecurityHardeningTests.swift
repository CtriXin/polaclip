import AppKit
import CryptoKit
import Darwin
import Network
import XCTest
@testable import PolaClip

// Falbe audit, macOS groups A + C: one test (or more) per finding.

private func waitFor(_ timeout: TimeInterval = 5, _ condition: () async -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if await condition() { return true }
        try? await Task.sleep(nanoseconds: 30_000_000)
    }
    return await condition()
}

/// A raw HTTP exchange over a POSIX socket: lets a test send any `Host`
/// header (URLSession rewrites it) or nothing at all.
private enum RawHTTP {
    /// Connects to 127.0.0.1:port; -1 on failure.
    static func connect(_ port: UInt16) -> Int32 {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return -1 }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if ok != 0 { close(fd); return -1 }
        var tv = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        return fd
    }

    /// Reads until the peer closes (or the 5 s receive timeout).
    static func readAll(_ fd: Int32) -> String {
        var out = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = recv(fd, &buf, buf.count, 0)
            if n <= 0 { break }
            out.append(buf, count: n)
        }
        return String(decoding: out, as: UTF8.self)
    }

    static func exchange(_ port: UInt16, _ request: String) -> String {
        let fd = connect(port)
        guard fd >= 0 else { return "" }
        defer { close(fd) }
        _ = request.withCString { send(fd, $0, strlen($0), 0) }
        return readAll(fd)
    }

    static func status(_ response: String) -> Int {
        let parts = response.split(separator: " ", maxSplits: 2)
        return parts.count >= 2 ? Int(parts[1]) ?? 0 : 0
    }
}

// MARK: - Clipboard, masking, pairing UI (A1, A3, A6, A13, C2)

@MainActor
final class PrivacyHardeningTests: XCTestCase {
    func testSensitivePairingCopyIsConcealedTransientOwnedAndWiped() async throws {
        let pb = NSPasteboard(name: NSPasteboard.Name("polaclip.tests.\(UUID().uuidString)"))
        defer { pb.releaseGlobally() }
        let code = "polaclip://pair?hub=http://192.168.1.2:8766&token=deadbeef"
        let count = CrossSync.copySensitivePairing(code, pasteboard: pb, wipeAfter: 0.3)
        XCTAssertEqual(pb.string(forType: .string), code)
        let types = Set(pb.types ?? [])
        XCTAssertTrue(types.contains(ClipboardWatcher.concealedType))
        XCTAssertTrue(types.contains(ClipboardWatcher.transientType))
        XCTAssertEqual(ClipboardWatcher.ownChangeCount, count, "PolaClip must not capture / broadcast it")
        XCTAssertEqual(count, pb.changeCount)
        let wiped = await waitFor(3) { pb.string(forType: .string) == nil }
        XCTAssertTrue(wiped, "auto-wiped after the lifetime")

        // Something else copied meanwhile: left alone.
        CrossSync.copySensitivePairing("482916", pasteboard: pb, wipeAfter: 0.3)
        pb.clearContents()
        pb.setString("user's own text", forType: .string)
        try await Task.sleep(nanoseconds: 600_000_000)
        XCTAssertEqual(pb.string(forType: .string), "user's own text")
        XCTAssertEqual(CrossSync.sensitiveClipboardLifetime, 60)
    }

    func testSecretsUseAFixedMaskWithNoPrefixSuffixOrLength() {
        let secrets = ["hunter2isnotsafe!", "sk-proj-abcdefghijklmnopqrstuvwx1234", "x7Kp2mQ9vL4nR8sT1wZ6", "ab",
                       "-----BEGIN RSA PRIVATE KEY-----\nMIIEow\n-----END RSA PRIVATE KEY-----"]
        for s in secrets {
            let shown = Secrets.conceal(s)
            XCTAssertEqual(shown, Secrets.concealedLabel)
            XCTAssertEqual(shown, "CONFIDENTIAL · ••••••••")
            if s.count >= 4 {
                XCTAssertFalse(shown.contains(String(s.prefix(4))), s)
                XCTAssertFalse(shown.contains(String(s.suffix(4))), s)
            }
        }
        // Inside prose: same fixed mask for short and long secrets.
        let (a, _) = Secrets.mask("password=hunter2isnotsafe")
        let (b, _) = Secrets.mask("password=x7Kp2mQ9vL4nR8sT1wZ6abcdefghijklmnop")
        XCTAssertEqual(a, "password=\(Secrets.inlineMask)")
        XCTAssertEqual(b, "password=\(Secrets.inlineMask)")
        XCTAssertFalse(a.contains("hunt"))
        XCTAssertFalse(a.contains("safe"))
        let (c, hid) = Secrets.mask("key: sk-abcdefghijklmnopqrstuvwxyz")
        XCTAssertTrue(hid)
        XCTAssertFalse(c.contains("sk-a"))
        XCTAssertFalse(c.contains("wxyz"))

        let item = ClipItem(kind: .secret, text: "hunter2isnotsafe!", imageURL: nil,
                            sender: ClipSender(name: "Mac", id: nil, platform: "macos"),
                            isRemote: false, sourceApp: nil, contentHash: "h", date: Date())
        XCTAssertEqual(item.displayText, Secrets.concealedLabel)
    }

    func testPinboardSecretTitleCarriesNothingOfTheSecret() {
        let secret = "hunter2-Super-Secret-9431"
        let t1 = Pinboard.suggestedTitle(text: secret, source: nil, secret: true)
        let t2 = Pinboard.suggestedTitle(text: secret, source: "1Password", secret: true)
        XCTAssertEqual(t1, "密钥条目")
        XCTAssertEqual(t2, "1Password · 密钥条目")
        let chars = Array(secret)
        for i in 0...(chars.count - 3) {
            let sub = String(chars[i..<(i + 3)])
            XCTAssertFalse(t1.contains(sub), sub)
            XCTAssertFalse(t2.contains(sub), sub)
        }
    }

    func testPairingLinkConfirmationSummary() throws {
        let invite = V3.random(32)
        let uri = V3.PairURI(via: .relay, relay: RelayConfig.exampleRelayURL, room: V3.randomHex32(), sid: V3.random(16),
                             inviteToken: invite, exp: Int64(Date().timeIntervalSince1970) + 100, name: "Owner Mac").string
        let s = try XCTUnwrap(PairingConfirmationSummary(raw: uri, alreadyConfigured: true))
        XCTAssertFalse(s.isPlaintextHTTP)
        XCTAssertTrue(s.replacesExisting)
        XCTAssertTrue(s.informativeText.contains(RelayConfig.exampleRelayURL))
        XCTAssertTrue(s.informativeText.contains("未验证"))
        XCTAssertTrue(s.informativeText.contains(PairingConfirmationSummary.replaceNotice))
        XCTAssertFalse(s.informativeText.contains(V3.b64u(invite)), "the invite token is never shown")
        let lan = V3.PairURI(via: .lan, hub: "http://192.168.1.9:8766", sid: V3.random(16), inviteToken: invite, exp: 1, name: "M").string
        let l = try XCTUnwrap(PairingConfirmationSummary(raw: lan, alreadyConfigured: false))
        XCTAssertTrue(l.isPlaintextHTTP)
        XCTAssertTrue(l.informativeText.contains("http://"))
        XCTAssertFalse(l.informativeText.contains(PairingConfirmationSummary.replaceNotice))
        // v1 / v2 / v2.1 links are refused (§8.1)
        XCTAssertNil(PairingConfirmationSummary(raw: "polaclip://pair?hub=http://192.168.1.9:8766&token=tok", alreadyConfigured: true))
        XCTAssertNil(PairingConfirmationSummary(raw: "polaclip://e2ee?relay=https://relay.example.com&room=r&auth=a&key=k", alreadyConfigured: true))
        XCTAssertEqual(CrossSync.checkPairingLink("polaclip://pair?hub=http://192.168.1.9:8766&token=tok"), .legacy)
        XCTAssertEqual(CrossSync.checkPairingLink("clipsync://eyJodWIiOiJ4In0="), .legacy)
        XCTAssertNil(PairingConfirmationSummary(raw: "polaclip://open", alreadyConfigured: true))
        XCTAssertNil(PairingConfirmationSummary(raw: "hello", alreadyConfigured: true))
    }

    func testPairingInfoIsHiddenUntilRevealedAndHidesAgain() {
        let state = PairingRevealState()
        XCTAssertFalse(state.isRevealed)
        let now = Date()
        state.reveal(now: now)
        XCTAssertTrue(state.isRevealed(at: now.addingTimeInterval(59)))
        XCTAssertFalse(state.isRevealed(at: now.addingTimeInterval(61)), "auto-hides after 60 s")
        state.hide()
        XCTAssertFalse(state.isRevealed)
        XCTAssertEqual(PairingRevealState.lifetime, 60)
        XCTAssertFalse(PairingRevealState.maskedPin.contains(where: \.isNumber))
    }

    func testWindowsWithSecretsAreHiddenFromScreenSharing() {
        // Default on; compare against the stored choice so a Mac that turned
        // 防投屏隐身 off for remote desktop use does not fail the suite.
        let expected = ScreenCaptureProtection.sharingType(hide: ScreenCaptureProtection.storedHide())
        XCTAssertEqual(DrawerPanel().sharingType, expected, "drawer")
        XCTAssertEqual(FloatingPanel().sharingType, expected, "hover preview / toast")
        XCTAssertEqual(SettingsWindowController.makeWindow().sharingType, expected, "settings")
        XCTAssertEqual(SettingsWindowController.makeWindow(hide: true).sharingType, .none, "settings, hidden")
    }

    func testSaferPrivacyDefaults() {
        XCTAssertFalse(PolaSettings.defaultLoadFavicons)
        // Desktop default ON per user decision; user can toggle off anytime via Settings or Search.
        XCTAssertTrue(PolaSettings.defaultSyncScreenshots)
    }

    func testSettingsCatalogSearchAndUpdateBadges() {
        // Multi-keyword & Chinese search finds screenshot toggle and LAN lightning status.
        let shotHits = SettingsCatalog.search("截图 同步")
        XCTAssertTrue(shotHits.contains(where: { $0.id == "sync.screenshots" }))
        let lanHits = SettingsCatalog.search("闪电")
        XCTAssertTrue(lanHits.contains(where: { $0.id == "sync.deviceStatus" }))
        XCTAssertTrue(SettingsCatalog.search("   ").isEmpty)

        // Fresh suite starts in Basic (simplified) mode with per-item unread badges across tabs.
        let suiteName = "io.github.ctrixin.polaclip.test.badges.\(UUID().uuidString)"
        let ud = UserDefaults(suiteName: suiteName)!
        defer { ud.removePersistentDomain(forName: suiteName) }
        let s = PolaSettings(defaults: ud)
        XCTAssertFalse(s.advancedSettingsMode)
        XCTAssertEqual(s.unreadUpdateBadgeCount, SettingsCatalog.allBadgeIDs.count)
        XCTAssertTrue(s.hasUnreadUpdateBadges(for: .general))
        XCTAssertTrue(s.hasUnreadUpdateBadges(for: .edge))
        XCTAssertTrue(s.hasUnreadUpdateBadges(for: .sync))
        XCTAssertTrue(s.hasUnreadUpdateBadges(for: .privacy))

        // Per-item acknowledgment: clearing 1 & 2 keeps 3 & 4 unread across reload/upgrade!
        s.markUpdateBadgeSeen(SettingsCatalog.BadgeID.onboardShortcut)
        s.markUpdateBadgeSeen(SettingsCatalog.BadgeID.syncScreenshotsDefault)
        XCTAssertFalse(s.isUpdateBadgeUnread(SettingsCatalog.BadgeID.onboardShortcut))
        XCTAssertFalse(s.isUpdateBadgeUnread(SettingsCatalog.BadgeID.syncScreenshotsDefault))
        XCTAssertTrue(s.isUpdateBadgeUnread(SettingsCatalog.BadgeID.lanLightningStatus))
        XCTAssertTrue(s.isUpdateBadgeUnread(SettingsCatalog.BadgeID.onboardCaptureGuard))

        // Reloading from same UserDefaults preserves acknowledged vs still-unread items.
        let reloaded = PolaSettings(defaults: ud)
        XCTAssertFalse(reloaded.isUpdateBadgeUnread(SettingsCatalog.BadgeID.onboardShortcut))
        XCTAssertTrue(reloaded.isUpdateBadgeUnread(SettingsCatalog.BadgeID.lanLightningStatus))
        XCTAssertTrue(reloaded.isUpdateBadgeUnread(SettingsCatalog.BadgeID.onboardCaptureGuard))

        reloaded.markAllUpdateBadgesSeen()
        XCTAssertEqual(reloaded.unreadUpdateBadgeCount, 0)
    }
}

// MARK: - Pinboard key storage (C1)

private final class FakeKeyBackend: PinboardKeyBackend {
    var stored: Data?
    var works = true
    func read() -> Data? { works ? stored : nil }
    func store(_ key: Data) -> Bool {
        guard works else { return false }
        stored = key
        return true
    }
}

@MainActor
final class PinboardKeyStorageTests: XCTestCase {
    private var dir: URL!

    override func setUp() {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PolaClipKeyTests-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("PolaClip", isDirectory: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir.deletingLastPathComponent())
    }

    func testTestProcessNeverUsesTheKeychain() {
        XCTAssertFalse(KeychainPinboardKeyBackend.isAvailableForThisProcess)
        XCTAssertNil(PinboardVault.defaultKeyBackend)
        XCTAssertNil(PinboardVault(directory: dir).keyBackend)
    }

    func testExistingKeyFileMigratesIntoTheBackendAndIsRemoved() throws {
        // Written by an older build: key file + vault.
        Pinboard(vault: PinboardVault(directory: dir, keyBackend: nil)).pin(text: "keep me", title: "t", group: "常用")
        let vaultFile = PinboardVault(directory: dir, keyBackend: nil)
        let oldKey = try Data(contentsOf: vaultFile.keyURL)

        let backend = FakeKeyBackend()
        let board = Pinboard(vault: PinboardVault(directory: dir, keyBackend: backend))
        XCTAssertEqual(board.items.first?.text, "keep me")
        XCTAssertEqual(backend.stored, oldKey)
        XCTAssertFalse(FileManager.default.fileExists(atPath: vaultFile.keyURL.path),
                       "the key must no longer sit next to the ciphertext")

        // Saves and relaunches keep working from the backend alone.
        board.pin(text: "second", title: "t2", group: "常用")
        let again = Pinboard(vault: PinboardVault(directory: dir, keyBackend: backend))
        XCTAssertEqual(Set(again.items.map(\.text)), ["keep me", "second"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: vaultFile.keyURL.path))
    }

    func testUnavailableBackendFallsBackToTheKeyFile() throws {
        let backend = FakeKeyBackend()
        backend.works = false
        let vault = PinboardVault(directory: dir, keyBackend: backend)
        Pinboard(vault: vault).pin(text: "fallback", title: "t", group: "常用")
        XCTAssertTrue(FileManager.default.fileExists(atPath: vault.keyURL.path))
        XCTAssertEqual(Pinboard(vault: vault).items.first?.text, "fallback")
    }

    func testVaultWithoutAnyKeyIsLockedNotQuarantinedOrOverwritten() throws {
        let backend = FakeKeyBackend()
        Pinboard(vault: PinboardVault(directory: dir, keyBackend: backend)).pin(text: "in keychain", title: "t", group: "常用")
        let vault = PinboardVault(directory: dir, keyBackend: nil)
        let sealed = try Data(contentsOf: vault.dataURL)

        // A dev build without Keychain access: nothing is destroyed.
        let dev = Pinboard(vault: vault)
        XCTAssertTrue(dev.isLocked)
        dev.pin(text: "would overwrite", title: "x", group: "常用")
        XCTAssertEqual(try Data(contentsOf: vault.dataURL), sealed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: vault.keyURL.path))
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertFalse(names.contains { $0.contains("unreadable") }, "\(names)")

        // The signed build reads it again.
        XCTAssertEqual(Pinboard(vault: PinboardVault(directory: dir, keyBackend: backend)).items.first?.text, "in keychain")
    }
}

@MainActor
final class PublicRelayConsentSettingsTests: XCTestCase {
    func testAcceptedPublicRelayTermsDefaultsFalseAndPersists() throws {
        let suite = "polaclip.tests.relayterms.\(UUID().uuidString)"
        let d = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { d.removePersistentDomain(forName: suite) }
        let s = PolaSettings(defaults: d)
        XCTAssertFalse(s.acceptedPublicRelayTerms)
        s.acceptedPublicRelayTerms = true
        XCTAssertTrue(PolaSettings(defaults: d).acceptedPublicRelayTerms)
    }
}

final class SmartJoinParserTests: XCTestCase {
    private let defRelay = "https://polaclip.evilsngx.ccwu.cc"

    func testParsesBareShortCodeAgainstDefaultRelay() {
        let t = CrossSync.parseSmartJoin("7k3m-9x2q", defaultRelay: defRelay)
        XCTAssertEqual(t, .shortCode(relayBase: defRelay, code: "7K3M9X2Q"))
    }

    func testParsesSelfHostedRelayHashShortCode() {
        let t1 = CrossSync.parseSmartJoin("relay.example.com#7K3M-9X2Q", defaultRelay: defRelay)
        XCTAssertEqual(t1, .shortCode(relayBase: "https://relay.example.com", code: "7K3M9X2Q"))
        let t2 = CrossSync.parseSmartJoin("http://10.0.0.5:8080#ab23 cd45", defaultRelay: defRelay)
        XCTAssertEqual(t2, .shortCode(relayBase: "http://10.0.0.5:8080", code: "AB23CD45"))
    }

    func testParsesLanAndTailscaleHostsWithDefaultPort() {
        let t1 = CrossSync.parseSmartJoin("100.64.1.25", defaultRelay: defRelay)
        XCTAssertEqual(t1, .lanHost(baseURL: "http://100.64.1.25:8766", displayName: "100.64.1.25"))
        let t2 = CrossSync.parseSmartJoin("macmini-m4", defaultRelay: defRelay)
        XCTAssertEqual(t2, .lanHost(baseURL: "http://macmini-m4:8766", displayName: "macmini-m4"))
        let t3 = CrossSync.parseSmartJoin("http://192.168.1.20:8766", defaultRelay: defRelay)
        XCTAssertEqual(t3, .lanHost(baseURL: "http://192.168.1.20:8766", displayName: "192.168.1.20"))
    }

    func testParsesV3UriAndRejectsLegacyAndEmpty() {
        let uri = "polaclip://v3/pair?via=relay&relay=https%3A%2F%2Frelay.example.com&room=0123456789abcdef0123456789abcdef&sid=AAAAAAAAAAAAAAAAAAAAAA&it=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA&exp=2000000000&n=Mac"
        XCTAssertEqual(CrossSync.parseSmartJoin(uri, defaultRelay: defRelay), .v3URI(uri))
        XCTAssertEqual(CrossSync.parseSmartJoin("polaclip://pair?host=1.2.3.4", defaultRelay: defRelay), .legacy)
        XCTAssertEqual(CrossSync.parseSmartJoin("   ", defaultRelay: defRelay), .invalid)
    }
}

@MainActor
final class AppearanceAndExcludedAppTests: XCTestCase {
    func testAppearanceDefaultsSystemAndPersists() throws {
        let suite = "polaclip.tests.appearance.\(UUID().uuidString)"
        let d = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { d.removePersistentDomain(forName: suite) }
        let s = PolaSettings(defaults: d)
        XCTAssertEqual(s.appearance, .system)
        s.appearance = .dark
        XCTAssertEqual(PolaSettings(defaults: d).appearance, .dark)
        s.appearance = .light
        XCTAssertEqual(PolaSettings(defaults: d).appearance, .light)
    }

    func testExcludedAppInfoResolvesKnownNames() {
        let onePass = ExcludedAppInfo.resolve(bundleID: "com.1password.1password")
        XCTAssertTrue(onePass.name.contains("1Password"))
        let unknown = ExcludedAppInfo.resolve(bundleID: "com.example.nonexistent.testapp")
        XCTAssertEqual(unknown.name, "com.example.nonexistent.testapp")
    }
}
