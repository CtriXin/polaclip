import Darwin
import XCTest
@testable import PolaClip

/// Gate 2: real Swift ↔ Go interoperability. Builds
/// `relay/cmd/polaclip-relay` once, runs it on a free loopback port
/// (`-profile private` with an admin token, and `-profile public`), and drives
/// two / three real `CrossSync` instances through it end to end.
@MainActor
final class V3RelayInteropTests: XCTestCase {
    nonisolated static let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    nonisolated(unsafe) static var binary: URL?
    nonisolated(unsafe) static var buildError: String?

    private var relays: [Process] = []
    private var tmp: URL!
    private var syncs: [CrossSync] = []
    private var suites: [String] = []

    // MARK: Relay process

    nonisolated static func buildRelay() -> URL? {
        if let b = binary { return b }
        if buildError != nil { return nil }
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("polaclip-relay-\(getpid())")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = ["go", "build", "-o", out.path, "./cmd/polaclip-relay"]
        p.currentDirectoryURL = repo.appendingPathComponent("relay")
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/opt/homebrew/bin:/usr/local/go/bin:/usr/local/bin:" + (env["PATH"] ?? "/usr/bin:/bin")
        env["GOFLAGS"] = "-mod=mod"
        p.environment = env
        let pipe = Pipe()
        p.standardError = pipe
        p.standardOutput = pipe
        do { try p.run() } catch { buildError = "go not runnable: \(error)"; return nil }
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            buildError = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "go build failed"
            return nil
        }
        binary = out
        return out
    }

    nonisolated static func freePort() -> Int {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_port = 0
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, len) } }
        _ = withUnsafeMutablePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) } }
        return Int(UInt16(bigEndian: addr.sin_port))
    }

    /// Starts the relay; returns (base URL, admin token b64u or nil).
    private func startRelay(profile: String, extra: [String] = []) async throws -> (String, String?) {
        guard let bin = Self.buildRelay() else { throw XCTSkip("cannot build polaclip-relay: \(Self.buildError ?? "?")") }
        let port = Self.freePort()
        var args = ["-listen", "127.0.0.1:\(port)", "-profile", profile, "-state-file", tmp.appendingPathComponent("state-\(port).json").path]
        var admin: String?
        if profile == "private" {
            let tok = V3.b64u(V3.random(32))
            let f = tmp.appendingPathComponent("admin-\(port).token")
            XCTAssertTrue(SecretFile.write(Data(tok.utf8), to: f, dir: tmp))
            args += ["-admin-token-file", f.path]
            admin = tok
        }
        let p = Process()
        p.executableURL = bin
        p.arguments = args + extra
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        relays.append(p)
        let base = "http://127.0.0.1:\(port)"
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            if let o = try? await V3Endpoint.health(base: base, clock: nil, timeout: 1), V3.int(o["protocol"]) == 3 { return (base, admin) }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        throw XCTSkip("relay did not start")
    }

    override func setUp() async throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("polaclip-v3-interop-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        for s in syncs { s.stop() }
        syncs.removeAll()
        for p in relays where p.isRunning { p.terminate(); p.waitUntilExit() }
        relays.removeAll()
        for s in suites { UserDefaults(suiteName: s)?.removePersistentDomain(forName: s) }
        if let tmp { try? FileManager.default.removeItem(at: tmp) }
    }

    private func makeSync(_ name: String) -> CrossSync {
        let suite = "polaclip-v3-interop-\(UUID().uuidString)"
        suites.append(suite)
        let d = UserDefaults(suiteName: suite)!
        let dir = tmp.appendingPathComponent(name)
        let s = CrossSync(defaults: d, tokenDirectory: dir, observeSystem: false)
        s.deviceName = name
        syncs.append(s)
        return s
    }

    private func until(_ what: String, timeout: TimeInterval = 15, _ cond: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !cond() {
            if Date() > deadline { XCTFail("timed out: \(what)"); throw XCTSkip("timeout: \(what)") }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    /// Owner opens the window, the joiner scans the relay invite, the owner types the SAS.
    private func pair(_ owner: CrossSync, _ joiner: CrossSync) async throws {
        await owner.openPairingWindow()
        let uriString = owner.pairingWindow.inviteURI
        XCTAssertTrue(uriString.hasPrefix("polaclip://v3/pair?via=relay"), uriString)
        guard case .v3(let uri) = CrossSync.checkPairingLink(uriString) else { return XCTFail("invite does not parse") }
        joiner.join(.uri(uri))
        do { try await until("joiner SAS") { joiner.joinerSAS != nil } } catch {
            print("JOIN DEBUG status=\(joiner.joinStatus ?? "-") msg=\(joiner.lastActionMessage ?? "-")\n\(owner.diagnosticReport())")
            throw error
        }
        let sas = joiner.joinerSAS!
        XCTAssertEqual(sas.count, 6)
        let wrong = String(sas.map { $0 == "9" ? "0" : Character(String((Int(String($0))! + 1) % 10)) })
        let missed = await owner.enterSAS(wrong)                  // N3: a miss keeps the window
        XCTAssertFalse(missed)
        XCTAssertTrue(owner.pairingWindow.open)
        XCTAssertEqual(owner.pairingWindow.remainingAttempts, 2)
        let ok = await owner.enterSAS(V3.formatSAS(sas))
        XCTAssertTrue(ok)
        // §7.3: a matching SAS only ASKS — the owner must explicitly allow.
        XCTAssertNotNil(owner.pairingWindow.sasConfirm)
        XCTAssertNil(joiner.group, "a matched SAS must not enroll by itself")
        let allowed = await owner.confirmSASMatch(true)
        XCTAssertTrue(allowed)
        XCTAssertNil(owner.pairingWindow.sasConfirm)
        try await until("grant adopted") { joiner.group != nil }
        try await until("joiner connected") { joiner.state == .connected }
    }

    private func ownerGroup(relay: String, admin: String?) async throws -> CrossSync {
        let owner = makeSync("Owner Mac")
        let r = await owner.createGroup(relay: relay, adminToken: admin)
        XCTAssertEqual(r, .ok)
        XCTAssertTrue(owner.isOwner)
        try await until("owner connected") { owner.state == .connected }
        try await Task.sleep(nanoseconds: 300_000_000)
        return owner
    }

    // MARK: 1–4 private profile: pairing, E2EE clips, LAN direct, kick + rekey

    func testPrivateRelayEndToEnd() async throws {
        let (relay, admin) = try await startRelay(profile: "private")

        // room/init in token mode needs the admin signature
        let noAdmin = makeSync("NoAdmin")
        let denied = await noAdmin.createGroup(relay: relay, adminToken: nil)
        XCTAssertEqual(denied, .adminRequired)

        let owner = try await ownerGroup(relay: relay, admin: admin)
        let member = makeSync("Test Pixel")
        try await pair(owner, member)
        XCTAssertEqual(member.group?.relay, relay, "grant relay wins (§7.4)")
        XCTAssertEqual(member.group?.ownerDeviceID, owner.deviceID)
        XCTAssertEqual(owner.group?.roster.count, 2)
        XCTAssertNil(V3.Grant.parse(Data("{\"v\":3,\"owner_secret\":\"x\"}".utf8)))

        var ownerTexts: [String] = [], memberTexts: [String] = [], ownerImages: [Data] = [], memberOTPs: [String] = []
        owner.onRemoteText = { t, _ in ownerTexts.append(t) }
        owner.onRemoteImage = { d, _ in ownerImages.append(d) }
        member.onRemoteText = { t, _ in memberTexts.append(t) }
        member.onOTP = { c, _, _ in memberOTPs.append(c) }

        // 2) E2EE text / binary-framed image / ephemeral OTP over the relay only
        member.lanDirectEnabled = false
        owner.lanDirectEnabled = false
        let r1 = await member.send(kind: "text", mime: nil, raw: Data("hello polaclip".utf8), target: nil)
        XCTAssertEqual(r1, .sent(.e2eeRelay))
        try await until("owner got text") { ownerTexts == ["hello polaclip"] }
        let png = Data([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]) + V3.random(200_000)
        let r2 = await member.send(kind: "image", mime: "image/png", raw: png, target: owner.deviceID)
        XCTAssertEqual(r2, .sent(.e2eeRelay))
        try await until("owner got image") { ownerImages.first == png }
        let r3 = await owner.send(kind: "otp", mime: nil, raw: Data("482916".utf8), target: nil)
        XCTAssertEqual(r3, .sent(.e2eeRelay))
        try await until("member got otp") { memberOTPs == ["482916"] }
        let r4 = await owner.send(kind: "text", mime: nil, raw: Data("从主机发来".utf8), target: nil)
        XCTAssertEqual(r4, .sent(.e2eeRelay))
        try await until("member got text") { memberTexts == ["从主机发来"] }
        // same content twice is ingested once (§4.4)
        _ = await owner.send(kind: "text", mime: nil, raw: Data("从主机发来".utf8), target: member.deviceID)
        try await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertEqual(memberTexts.count, 1)

        // 3) encrypted lan_hint + 250 ms hello + LAN direct
        if !owner.lanListenURL.isEmpty, let g = owner.group, let k = try? g.groupKeys() {
            try await until("member sees owner lan_url") { member.onlineDevices.first { $0.deviceID == owner.deviceID }?.lanURL != nil }
            let ok = await CrossSync.hello(url: owner.lanListenURL, groupMac: k.groupMac, roomID: g.roomID, peerID: g.deviceID)
            XCTAssertTrue(ok, "hello proof verifies")
            let bad = await CrossSync.hello(url: owner.lanListenURL, groupMac: V3.random(32), roomID: g.roomID, peerID: g.deviceID)
            XCTAssertFalse(bad, "wrong group key → not our device")
            member.lanDirectEnabled = true
            let r5 = await member.send(kind: "text", mime: nil, raw: Data("⚡ lan".utf8), target: owner.deviceID)
            XCTAssertEqual(r5, .sent(.lanDirect))
            try await until("owner got LAN text") { ownerTexts.last == "⚡ lan" }
            XCTAssertEqual(member.lastRoute, .lanDirect)
            member.lanDirectEnabled = false
        } else {
            print("V3RelayInteropTests: no LAN IPv4 on this host — LAN-direct leg skipped")
        }

        // 4) third device, then atomic kick + epoch rotation while it is offline
        let survivor = makeSync("Office PC")
        try await pair(owner, survivor)
        try await until("member sees 3-device roster via mailbox") { member.group?.roster.count == 3 }
        let survivorEpoch = survivor.group!.epoch
        survivor.isEnabled = false                               // offline during the kick
        let kickedCreds = member.group!
        var ownerSentToSurvivor: [String] = []
        survivor.onRemoteText = { t, _ in ownerSentToSurvivor.append(t) }

        let kicked = await owner.kick(deviceID: member.deviceID)
        XCTAssertTrue(kicked)
        XCTAssertEqual(owner.group?.epoch, survivorEpoch + 1)
        try await until("kicked member wiped") { member.group == nil }
        XCTAssertFalse(member.isEnabled)

        // revoked credentials are permanently rejected (403)
        let dk = try kickedCreds.deviceKeys()
        let ep = V3Endpoint(base: relay, prefix: "/r/\(kickedCreds.roomID)", deviceID: kickedCreds.deviceID, devKey: dk.relayAuth, clock: V3ClockBox())
        let r = try await ep.call("GET", "devices")
        XCTAssertEqual(r.status, 403)
        XCTAssertEqual(r.error, "revoked")
        // owner cannot be kicked (relay 409)
        let ownerEp = V3Endpoint(base: relay, prefix: "/r/\(owner.group!.roomID)", deviceID: owner.deviceID,
                                 devKey: try owner.group!.deviceKeys().relayAuth, ownerKey: try owner.group!.ownerKeys()!.authRelay, clock: owner.clock)
        let ko = try await ownerEp.call("POST", "devices/kick", body: Data("{\"device_id\":\"\(owner.deviceID)\",\"next_epoch\":9,\"mailbox\":[]}".utf8), owner: true)
        XCTAssertEqual(ko.status, 409)
        XCTAssertEqual(ko.error, "owner_cannot_be_kicked")
        // withdrawn rc2 routes → 404
        let role = try await ownerEp.call("POST", "devices/role", body: Data("{}".utf8), owner: true)
        XCTAssertEqual(role.status, 404)
        // an envelope at the old epoch is refused by the relay (409 stale_epoch)
        var stale = V3.Envelope(roomID: kickedCreds.roomID, keyEpoch: kickedCreds.epoch, senderDeviceID: owner.deviceID, instanceID: V3.b64u(V3.random(8)),
                                seq: 1, ts: owner.clock.now(), metaKind: "text", ephemeral: false, ttlSeconds: 0, targetDeviceID: "")
        try stale.seal(contentKey: kickedCreds.groupKeys().content, nonce: V3.random(12), inner: V3.buildInner(kind: "text", mime: nil, raw: Data("x".utf8)))
        let st = try await ownerEp.call("POST", "clip", body: stale.marshal())
        XCTAssertEqual(st.status, 409)
        XCTAssertEqual(st.error, "stale_epoch")

        // survivor comes back: ready.epoch > local → mailbox rekey before clips
        survivor.isEnabled = true
        try await until("survivor rekeyed") { survivor.group?.epoch == survivorEpoch + 1 }
        XCTAssertEqual(survivor.group?.groupSecret, owner.group?.groupSecret)
        XCTAssertFalse(survivor.group!.roster.contains { $0.deviceID == kickedCreds.deviceID })
        try await until("survivor connected") { survivor.state == .connected }
        try await Task.sleep(nanoseconds: 300_000_000)
        let r6 = await owner.send(kind: "text", mime: nil, raw: Data("after rotation".utf8), target: nil)
        XCTAssertEqual(r6, .sent(.e2eeRelay))
        try await until("survivor got post-rotation text") { ownerSentToSurvivor.contains("after rotation") }
        // A member voluntarily leaving over the relay rotates the owner once.
        survivor.lanDirectEnabled = false
        let departedID = survivor.deviceID
        let ownerEpoch = try XCTUnwrap(owner.group?.epoch)
        await survivor.leaveGroup()
        XCTAssertNil(survivor.group)
        try await until("owner rotated after the member left") { owner.group?.epoch == ownerEpoch + 1 }
        XCTAssertFalse(owner.group?.roster.contains { $0.deviceID == departedID } ?? true)
        XCTAssertFalse(owner.relayReportedLeft.contains(departedID))
        XCTAssertEqual(ownerTexts.filter { $0.contains("\"proof\"") }, [])
        print("V3RelayInteropTests: private profile — pairing, text/image/otp, LAN, kick+rekey, authenticated leave OK")
    }

    // MARK: 5 public profile: pre-check + 429 quota without retry

    func testPublicRelayQuota() async throws {
        let (relay, _) = try await startRelay(profile: "public")
        let owner = try await ownerGroup(relay: relay, admin: nil)
        XCTAssertEqual(owner.relayLimits?.profile, "public")
        XCTAssertEqual(owner.relayLimits?.maxImage, 5_242_880)
        let member = makeSync("Phone")
        try await pair(owner, member)
        member.lanDirectEnabled = false
        owner.lanDirectEnabled = false
        var images = 0
        owner.onRemoteImage = { _, _ in images += 1 }

        let big = V3.random(6 * 1024 * 1024)
        // pre-check (§4.7): no network request, actionable copy
        let pre = await member.send(kind: "image", mime: "image/png", raw: big, target: nil)
        XCTAssertEqual(pre, .tooLarge("image"))
        XCTAssertTrue(member.lastActionMessage?.contains("请在同一 Wi-Fi 下发送或自建中继") == true, member.lastActionMessage ?? "")
        // expired limits cache → the relay's 429 quota is surfaced, never retried
        member.testClearRelayLimits()
        member.lastActionMessage = nil
        let q = await member.send(kind: "image", mime: "image/png", raw: big + Data([1]), target: nil)
        XCTAssertEqual(q, .quota("max_image_bytes"))
        XCTAssertEqual(member.lastActionMessage, CrossSync.quotaMessage("max_image_bytes", limits: nil))
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(images, 0)
        try await until("limits refreshed after 429") { member.relayLimits?.profile == "public" }
        // a small image still goes through
        let ok = await member.send(kind: "image", mime: "image/png", raw: V3.random(1000), target: nil)
        XCTAssertEqual(ok, .sent(.e2eeRelay))
        try await until("owner got small image") { images == 1 }
        print("V3RelayInteropTests: public profile — pre-check + 429 quota OK")
    }

    // MARK: 6 clean migration

    func testCleanMigrationWipesV2State() throws {
        let suite = "polaclip-v3-migrate-\(UUID().uuidString)"
        suites.append(suite)
        let d = UserDefaults(suiteName: suite)!
        let dir = tmp.appendingPathComponent("legacy")
        XCTAssertTrue(SecretFile.write(Data("old-bearer-token".utf8), to: dir.appendingPathComponent("token"), dir: dir))
        XCTAssertTrue(SecretFile.write(Data("old-e2ee-key".utf8), to: dir.appendingPathComponent("e2ee-key"), dir: dir))
        d.set("http://192.168.1.9:8766", forKey: "sync.hubURL")
        d.set("https://relay.example.com", forKey: "sync.e2eeRelay")
        d.set(true, forKey: "sync.enabled")
        let s = CrossSync(defaults: d, tokenDirectory: dir, observeSystem: false)
        XCTAssertEqual(s.upgradeNotice, "PolaClip 已升级为端到端加密，请重新配对")
        XCTAssertFalse(s.isEnabled)
        XCTAssertNil(s.group)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("token").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("e2ee-key").path))
        XCTAssertNil(d.string(forKey: "sync.hubURL"))
        XCTAssertNil(d.string(forKey: "sync.e2eeRelay"))
        // second launch: nothing left to migrate
        XCTAssertNil(CrossSync(defaults: d, tokenDirectory: dir, observeSystem: false).upgradeNotice)
        XCTAssertEqual(RelayConfig.defaultRelayURL, "https://polaclip.evilsngx.ccwu.cc", "built-in public relay (§16.1)")
    }
}
