import CryptoKit
import XCTest
@testable import PolaClip

/// AES-256-GCM envelopes and the `polaclip://e2ee` pairing URI.
final class RelayCryptoTests: XCTestCase {
    let room = RelayCrypto.generateRoom()

    func testGeneratedRoomIsWellFormed() {
        XCTAssertEqual(room.relay, "https://polaclip.evilsngx.ccwu.cc")
        XCTAssertEqual(RelayCrypto.defaultPublicRelay, "https://polaclip.evilsngx.ccwu.cc")
        XCTAssertEqual(room.roomID.count, 32)
        XCTAssertTrue(RelayCrypto.isValidRoomID(room.roomID))
        XCTAssertEqual(room.roomID, room.roomID.lowercased())
        XCTAssertEqual(RelayCrypto.base64urlDecode(room.roomAuth)?.count, 32)
        XCTAssertEqual(RelayCrypto.base64urlDecode(room.e2eeKey)?.count, 32)
        for s in [room.roomAuth, room.e2eeKey] {
            XCTAssertFalse(s.contains("="))
            XCTAssertFalse(s.contains("+"))
            XCTAssertFalse(s.contains("/"))
        }
        XCTAssertNotEqual(room.roomAuth, room.e2eeKey)
        XCTAssertEqual(room.roomBaseURL, "https://polaclip.evilsngx.ccwu.cc/r/\(room.roomID)")
        XCTAssertTrue(room.isValid)
        let other = RelayCrypto.generateRoom()
        XCTAssertNotEqual(other.roomID, room.roomID)
        XCTAssertNotEqual(other.e2eeKey, room.e2eeKey)
    }

    func testValidation() {
        XCTAssertFalse(RelayCrypto.isValidRoomID("ABCDEF0123456789abcdef0123456789"))   // upper case
        XCTAssertFalse(RelayCrypto.isValidRoomID("abcdef0123456789abcdef012345678"))    // 31
        XCTAssertFalse(RelayCrypto.isValidRoomID("zzcdef0123456789abcdef0123456789"))   // not hex
        XCTAssertFalse(RelayCrypto.isValidSecret("short"))
        XCTAssertFalse(RelayCrypto.isValidSecret(RelayCrypto.base64url(Data(count: 16))))
        XCTAssertFalse(RelayCrypto.isValidSecret(Data(count: 32).base64EncodedString()))      // padded std base64
        XCTAssertTrue(RelayCrypto.isValidSecret(RelayCrypto.base64url(Data(repeating: 0xFB, count: 32))))
        XCTAssertNil(RelayCrypto.normalizeRelay("ftp://x"))
        XCTAssertNil(RelayCrypto.normalizeRelay("not a url"))
        XCTAssertEqual(RelayCrypto.normalizeRelay(" https://Relay.example.com/ "), "https://Relay.example.com")
    }

    func testPairingURIRoundTrip() throws {
        let uri = room.pairingURI
        XCTAssertTrue(uri.hasPrefix("polaclip://e2ee?relay=https%3A%2F%2Fpolaclip.evilsngx.ccwu.cc&room="), uri)
        XCTAssertTrue(uri.contains("&auth=\(room.roomAuth)"))
        XCTAssertTrue(uri.contains("&key=\(room.e2eeKey)"))
        let parsed = try XCTUnwrap(RelayCrypto.parsePairingURI(uri))
        XCTAssertEqual(parsed, room)
        // Whitespace / quotes from chat apps are tolerated.
        XCTAssertEqual(RelayCrypto.parsePairingURI("  \"\(uri)\"\n"), room)
        // Unencoded relay also parses.
        let loose = "polaclip://e2ee?relay=https://polaclip.evilsngx.ccwu.cc/&room=\(room.roomID)&auth=\(room.roomAuth)&key=\(room.e2eeKey)"
        XCTAssertEqual(RelayCrypto.parsePairingURI(loose), room)
    }

    func testPairingURIRejectsBrokenCodes() {
        let base = "polaclip://e2ee?relay=https%3A%2F%2Fr.example.com"
        XCTAssertNil(RelayCrypto.parsePairingURI("\(base)&room=\(room.roomID)&auth=\(room.roomAuth)"))   // no key
        XCTAssertNil(RelayCrypto.parsePairingURI("\(base)&room=nothex&auth=\(room.roomAuth)&key=\(room.e2eeKey)"))
        XCTAssertNil(RelayCrypto.parsePairingURI("\(base)&room=\(room.roomID)&auth=abc&key=\(room.e2eeKey)"))
        XCTAssertNil(RelayCrypto.parsePairingURI("polaclip://e2ee?relay=ftp%3A%2F%2Fx&room=\(room.roomID)&auth=\(room.roomAuth)&key=\(room.e2eeKey)"))
        XCTAssertNil(RelayCrypto.parsePairingURI("polaclip://pair?hub=http://1.2.3.4:8766&token=abc"))
        XCTAssertNil(RelayCrypto.parsePairingURI(""))
    }

    @MainActor
    func testPairingImportAcceptsE2EEAlongsideLegacyCodes() {
        // The legacy parser still handles its formats; the e2ee URI goes through RelayCrypto.
        XCTAssertNotNil(CrossSync.parsePairing("polaclip://pair?hub=http://192.168.1.5:8766&token=abc"))
        XCTAssertNil(CrossSync.parsePairing(room.pairingURI))
        XCTAssertNotNil(RelayCrypto.parsePairingURI(room.pairingURI))
    }

    // MARK: AES-256-GCM

    func testTextRoundTripAndCiphertextNeverContainsPlaintext() throws {
        let secret = "PLAINTEXT-LEAK-CANARY 你好 🚀 password=hunter2"
        let env = try RelayCrypto.makeEnvelope(.text(secret), roomID: room.roomID, keyB64url: room.e2eeKey,
                                               device: "Mac", deviceID: "mac-1")
        XCTAssertEqual(env.kind, "e2ee")
        XCTAssertEqual(env.alg, "aes-256-gcm")
        XCTAssertEqual(env.meta_kind, "text")
        XCTAssertEqual(env.platform, "macos")
        XCTAssertEqual(env.size_bytes, Data(secret.utf8).count)
        XCTAssertEqual(Data(base64Encoded: env.nonce)?.count, 12)
        // ciphertext = encrypted inner JSON + 16-byte tag.
        let inner = try RelayCrypto.encodeInner(.text(secret))
        XCTAssertEqual(Data(base64Encoded: env.ciphertext)?.count, inner.count + 16)
        XCTAssertEqual(env.hash, RelayCrypto.contentHash(roomID: room.roomID, plaintext: Data(secret.utf8)))
        XCTAssertEqual(env.hash.count, 64)

        let wire = String(data: try RelayCrypto.encodeEnvelope(env), encoding: .utf8)!
        for needle in ["PLAINTEXT", "hunter2", "你好", room.e2eeKey, "\"text\":", "data_base64"] {
            XCTAssertFalse(wire.contains(needle), "wire leaks \(needle): \(wire)")
        }
        let decoded = Data(base64Encoded: env.ciphertext)!
        XCTAssertNil(decoded.range(of: Data("PLAINTEXT".utf8)))

        let out = try RelayCrypto.decryptInner(nonce: env.nonce, ciphertext: env.ciphertext, keyB64url: room.e2eeKey)
        XCTAssertEqual(out, .text(secret))
    }

    func testImageRoundTrip() throws {
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) + RelayCrypto.randomBytes(4096)
        let env = try RelayCrypto.makeEnvelope(.image(png), roomID: room.roomID, keyB64url: room.e2eeKey,
                                               device: "Mac", deviceID: "mac-1")
        XCTAssertEqual(env.meta_kind, "image")
        XCTAssertEqual(env.size_bytes, png.count)
        XCTAssertFalse(env.ciphertext.contains(png.base64EncodedString().prefix(40)))
        let out = try RelayCrypto.decryptInner(nonce: env.nonce, ciphertext: env.ciphertext, keyB64url: room.e2eeKey)
        XCTAssertEqual(out.kind, "image")
        XCTAssertEqual(out.mime, "image/png")
        XCTAssertEqual(out.contentBytes, png)
    }

    func testOTPRoundTripIsEphemeralAndItsHashIsNotGuessable() throws {
        let env = try RelayCrypto.makeEnvelope(.otp("482913", ttl: 45), roomID: room.roomID, keyB64url: room.e2eeKey,
                                               device: "Fold", deviceID: "f1")
        XCTAssertEqual(env.meta_kind, "otp")
        XCTAssertEqual(env.ephemeral, true)
        XCTAssertEqual(env.ttl_seconds, 45)
        // A 6-digit code would be brute-forced from sha256(room:code); the hint is nonce-bound instead.
        XCTAssertNotEqual(env.hash, RelayCrypto.contentHash(roomID: room.roomID, plaintext: Data("482913".utf8)))
        XCTAssertFalse(try String(data: RelayCrypto.encodeEnvelope(env), encoding: .utf8)!.contains("482913"))
        let out = try RelayCrypto.decryptInner(nonce: env.nonce, ciphertext: env.ciphertext, keyB64url: room.e2eeKey)
        XCTAssertEqual(out, .otp("482913", ttl: 45))
    }

    func testWrongKeyAndTamperingAreRejected() throws {
        let env = try RelayCrypto.makeEnvelope(.text("hello"), roomID: room.roomID, keyB64url: room.e2eeKey,
                                               device: "Mac", deviceID: "mac-1")
        let wrong = RelayCrypto.generateRoom().e2eeKey
        XCTAssertThrowsError(try RelayCrypto.decryptInner(nonce: env.nonce, ciphertext: env.ciphertext, keyB64url: wrong)) {
            XCTAssertEqual($0 as? RelayCrypto.CryptoError, .authenticationFailed)
        }
        var ct = Data(base64Encoded: env.ciphertext)!
        ct[0] ^= 0x01
        XCTAssertThrowsError(try RelayCrypto.open(nonce: env.nonce, ciphertext: ct.base64EncodedString(), keyB64url: room.e2eeKey))
        XCTAssertThrowsError(try RelayCrypto.open(nonce: "AAAA", ciphertext: env.ciphertext, keyB64url: room.e2eeKey)) {
            XCTAssertEqual($0 as? RelayCrypto.CryptoError, .invalidNonce)
        }
        XCTAssertThrowsError(try RelayCrypto.open(nonce: env.nonce, ciphertext: env.ciphertext, keyB64url: "nope")) {
            XCTAssertEqual($0 as? RelayCrypto.CryptoError, .invalidKey)
        }
        XCTAssertNil(CrossSync.decryptEnvelope(try RelayCrypto.encodeEnvelope(env), key: wrong))
    }

    func testFreshNonceEverySeal() throws {
        let a = try RelayCrypto.makeEnvelope(.text("same"), roomID: room.roomID, keyB64url: room.e2eeKey, device: "M", deviceID: "m")
        let b = try RelayCrypto.makeEnvelope(.text("same"), roomID: room.roomID, keyB64url: room.e2eeKey, device: "M", deviceID: "m")
        XCTAssertNotEqual(a.nonce, b.nonce)
        XCTAssertNotEqual(a.ciphertext, b.ciphertext)
        XCTAssertEqual(a.hash, b.hash, "the content hash is stable for dedup")
    }

    /// Interop with any RFC 5116 implementation (Go / Kotlin / C#): a raw
    /// CryptoKit seal with the documented layout opens through RelayCrypto.
    func testInteropLayout() throws {
        let keyBytes = RelayCrypto.randomBytes(32)
        let nonceBytes = RelayCrypto.randomBytes(12)
        let inner = #"{"kind":"text","text":"from-windows"}"#
        let box = try AES.GCM.seal(Data(inner.utf8), using: SymmetricKey(data: keyBytes),
                                   nonce: AES.GCM.Nonce(data: nonceBytes))
        let ct = (box.ciphertext + box.tag).base64EncodedString()
        let out = try RelayCrypto.decryptInner(nonce: nonceBytes.base64EncodedString(), ciphertext: ct,
                                               keyB64url: RelayCrypto.base64url(keyBytes))
        XCTAssertEqual(out.text, "from-windows")
    }

    func testRoutePlanning() {
        let lanA = CrossSync.RemoteDevice(deviceID: "a", name: "A", platform: "macos", connected_at: nil, lanURL: "http://192.168.1.10:8766")
        let lanB = CrossSync.RemoteDevice(deviceID: "b", name: "B", platform: "windows", connected_at: nil, lanURL: "http://10.0.0.7:8767/")
        let noLan = CrossSync.RemoteDevice(deviceID: "c", name: "C", platform: "android", connected_at: nil)
        let publicLan = CrossSync.RemoteDevice(deviceID: "d", name: "D", platform: "macos", connected_at: nil, lanURL: "http://8.8.8.8:8766")

        XCTAssertEqual(LanFastPath.plan(target: lanA, peers: [lanA, noLan]), .lan(["http://192.168.1.10:8766"]))
        XCTAssertEqual(LanFastPath.plan(target: noLan, peers: [lanA, noLan]), .relay)
        XCTAssertEqual(LanFastPath.plan(target: nil, peers: [lanA, lanB]), .lan(["http://192.168.1.10:8766", "http://10.0.0.7:8767"]))
        XCTAssertEqual(LanFastPath.plan(target: nil, peers: [lanA, noLan]), .relay, "everyone must be on the LAN")
        XCTAssertEqual(LanFastPath.plan(target: nil, peers: []), .relay)
        XCTAssertEqual(LanFastPath.plan(target: publicLan, peers: [publicLan]), .relay, "never post the room auth to a public IP")
        XCTAssertEqual(LanFastPath.plan(target: lanA, peers: [lanA], ownLanURL: "http://192.168.1.10:8766"), .relay)
        XCTAssertEqual(LanFastPath.timeout, 0.25)
        XCTAssertEqual(SyncRoute.lanDirect.label, "⚡ 局域网直连")
        XCTAssertEqual(SyncRoute.e2eeRelay.label, "☁️ E2EE 加密中继")
        XCTAssertEqual(SyncRoute.lanPreferred.label, "⚡ 局域网优先 · ☁️ 中继兜底")
    }

    func testRemoteDeviceParsesLanURL() throws {
        let json = #"[{"id":"w1","name":"Office PC","platform":"windows","connected_at":"2026-11-25T00:00:00Z","lan_url":"http://192.168.1.20:8766"},{"id":"a1","name":"Fold","platform":"android","connected_at":null}]"#
        let devs = try JSONDecoder().decode([CrossSync.RemoteDevice].self, from: Data(json.utf8))
        XCTAssertEqual(devs[0].lanURL, "http://192.168.1.20:8766")
        XCTAssertNil(devs[1].lanURL)
    }
}

/// The quiet LAN inbox and the LAN-first delivery, end to end on loopback.
@MainActor
final class E2EELanFastPathTests: XCTestCase {
    var defaults: UserDefaults!
    var suite = ""
    var tokenDir: URL!
    var hubs: [LocalSyncHub] = []

    override func setUp() async throws {
        suite = "polaclip.test.e2ee.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        tokenDir = FileManager.default.temporaryDirectory.appendingPathComponent("polaclip-e2ee-\(UUID().uuidString)")
    }

    override func tearDown() async throws {
        for h in hubs { h.stop() }
        hubs = []
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: tokenDir)
    }

    private func makeSync(_ name: String = "Receiver") -> CrossSync {
        let d = UserDefaults(suiteName: suite + name)!
        d.removePersistentDomain(forName: suite + name)
        let dir = tokenDir.appendingPathComponent(name)
        let s = CrossSync(defaults: d, tokenDirectory: dir, observeSystem: false)
        s.deviceName = name
        return s
    }

    /// A direct-mode hub on a free port, wired like `startE2EE()` wires it.
    private func startInbox(for sync: CrossSync, auth: String, key: String) async throws -> String {
        let hub = LocalSyncHub(port: 0, token: auth)
        hub.directClipHandler = sync.directLanHandler(key: key)
        let ready = expectation(description: "listener ready")
        nonisolated(unsafe) var bound: UInt16 = 0
        hub.onListenerReady = { port in bound = port; ready.fulfill() }
        XCTAssertTrue(hub.start())
        hubs.append(hub)
        await fulfillment(of: [ready], timeout: 5)
        return "http://127.0.0.1:\(bound)"
    }

    private func waitUntil(_ timeout: TimeInterval = 3, _ cond: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if cond() { return true }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return cond()
    }

    func testDirectLanInboxDecryptsAnE2EEClipEndToEnd() async throws {
        let room = RelayCrypto.generateRoom()
        let receiver = makeSync()
        receiver.applyE2EE(room, connect: false)
        XCTAssertTrue(receiver.e2eeActive)
        var got: [(String, ClipSender)] = []
        var images: [Data] = []
        receiver.onRemoteText = { got.append(($0, $1)) }
        receiver.onRemoteImage = { d, _ in images.append(d) }
        let lan = try await startInbox(for: receiver, auth: room.roomAuth, key: room.e2eeKey)

        let env = try RelayCrypto.makeEnvelope(.text("LAN 直连 ⚡ hello"), roomID: room.roomID, keyB64url: room.e2eeKey,
                                               device: "Sender Mac", deviceID: "sender-1")
        let body = try RelayCrypto.encodeEnvelope(env)
        let ok = await LanFastPath.post(lanURL: lan, body: body, auth: room.roomAuth)
        XCTAssertTrue(ok)
        let arrived = await waitUntil { got.count == 1 }
        XCTAssertTrue(arrived)
        XCTAssertEqual(got.first?.0, "LAN 直连 ⚡ hello")
        XCTAssertEqual(got.first?.1.name, "Sender Mac")

        // The same envelope arriving again (e.g. via the relay) is dropped by nonce.
        XCTAssertTrue(receiver.onDirectLanClip(body))
        receiver.handleSSEEvent(type: "clip", jsonString: String(data: body, encoding: .utf8)!, localDevice: "Receiver",
                                localDeviceID: receiver.deviceID, activeBase: "", authToken: room.roomAuth)
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(got.count, 1, "no duplicate history")

        // Images travel the same way.
        let png = RelayCrypto.randomBytes(2048)
        let imgEnv = try RelayCrypto.makeEnvelope(.image(png), roomID: room.roomID, keyB64url: room.e2eeKey,
                                                  device: "Sender Mac", deviceID: "sender-1")
        let imgOK = await LanFastPath.post(lanURL: lan, body: try RelayCrypto.encodeEnvelope(imgEnv), auth: room.roomAuth)
        XCTAssertTrue(imgOK)
        let imgArrived = await waitUntil { images.count == 1 }
        XCTAssertTrue(imgArrived)
        XCTAssertEqual(images.first, png)
    }

    func testDirectLanInboxRejectsWrongAuthWrongKeyAndPlaintext() async throws {
        let room = RelayCrypto.generateRoom()
        let receiver = makeSync()
        receiver.applyE2EE(room, connect: false)
        var got: [String] = []
        receiver.onRemoteText = { t, _ in got.append(t) }
        let lan = try await startInbox(for: receiver, auth: room.roomAuth, key: room.e2eeKey)
        let env = try RelayCrypto.makeEnvelope(.text("hi"), roomID: room.roomID, keyB64url: room.e2eeKey,
                                               device: "S", deviceID: "s")
        let body = try RelayCrypto.encodeEnvelope(env)

        let wrongAuth = await LanFastPath.post(lanURL: lan, body: body, auth: RelayCrypto.generateRoom().roomAuth)
        XCTAssertFalse(wrongAuth)
        let other = RelayCrypto.generateRoom()
        let foreign = try RelayCrypto.encodeEnvelope(try RelayCrypto.makeEnvelope(.text("hi"), roomID: room.roomID,
                                                                                  keyB64url: other.e2eeKey, device: "S", deviceID: "s"))
        let wrongKey = await LanFastPath.post(lanURL: lan, body: foreign, auth: room.roomAuth)
        XCTAssertFalse(wrongKey)
        let plain = try JSONSerialization.data(withJSONObject: ["kind": "text", "text": "plaintext", "device": "S"])
        let plainOK = await LanFastPath.post(lanURL: lan, body: plain, auth: room.roomAuth)
        XCTAssertFalse(plainOK, "the LAN inbox only takes authenticated envelopes")

        // No PIN exchange, history or SSE on the quiet inbox.
        var req = URLRequest(url: URL(string: "\(lan)\(LocalSyncHub.pairExchangePath)")!)
        req.httpMethod = "POST"
        req.httpBody = Data(#"{"pin":"000000"}"#.utf8)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let (_, resp) = try await LanFastPath.session.data(for: req)
        XCTAssertEqual((resp as? HTTPURLResponse)?.statusCode, 404)

        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertTrue(got.isEmpty)
    }

    func testBroadcastGoesLanDirectWhenEveryPeerAnswers() async throws {
        let room = RelayCrypto.generateRoom()
        let a = makeSync("PeerA"), b = makeSync("PeerB")
        a.applyE2EE(room, connect: false)
        b.applyE2EE(room, connect: false)
        var gotA: [String] = [], gotB: [String] = []
        a.onRemoteText = { t, _ in gotA.append(t) }
        b.onRemoteText = { t, _ in gotB.append(t) }
        let lanA = try await startInbox(for: a, auth: room.roomAuth, key: room.e2eeKey)
        let lanB = try await startInbox(for: b, auth: room.roomAuth, key: room.e2eeKey)
        let peers = [CrossSync.RemoteDevice(deviceID: "a", name: "PeerA", platform: "macos", connected_at: nil, lanURL: lanA),
                     CrossSync.RemoteDevice(deviceID: "b", name: "PeerB", platform: "macos", connected_at: nil, lanURL: lanB)]
        let plan = LanFastPath.plan(target: nil, peers: peers)
        XCTAssertEqual(plan, .lan([lanA, lanB]))

        let body = try RelayCrypto.encodeEnvelope(try RelayCrypto.makeEnvelope(.text("broadcast"), roomID: room.roomID,
                                                                               keyB64url: room.e2eeKey, device: "Sender", deviceID: "sender"))
        var relayCalls = 0
        let started = Date()
        let result = await LanFastPath.deliver(body: body, plan: plan, auth: room.roomAuth) {
            relayCalls += 1
            return true
        }
        XCTAssertEqual(result.route, .lanDirect)
        XCTAssertTrue(result.ok)
        XCTAssertEqual(relayCalls, 0, "zero payload bytes to the relay")
        XCTAssertLessThan(Date().timeIntervalSince(started), 1.0)
        let both = await waitUntil { gotA == ["broadcast"] && gotB == ["broadcast"] }
        XCTAssertTrue(both)
    }

    func testUnreachablePeerFallsBackToTheRelayFast() async throws {
        let room = RelayCrypto.generateRoom()
        let a = makeSync("PeerA")
        a.applyE2EE(room, connect: false)
        var gotA: [String] = []
        a.onRemoteText = { t, _ in gotA.append(t) }
        let lanA = try await startInbox(for: a, auth: room.roomAuth, key: room.e2eeKey)
        // A closed loopback port answers nothing.
        let dead = "http://127.0.0.1:9"
        let plan = LanFastPath.Plan.lan([lanA, dead])
        let env = try RelayCrypto.makeEnvelope(.text("fallback"), roomID: room.roomID, keyB64url: room.e2eeKey,
                                               device: "Sender", deviceID: "sender")
        let body = try RelayCrypto.encodeEnvelope(env)
        var relayCalls = 0
        let started = Date()
        let result = await LanFastPath.deliver(body: body, plan: plan, auth: room.roomAuth) {
            relayCalls += 1
            return true
        }
        XCTAssertEqual(result.route, .e2eeRelay)
        XCTAssertTrue(result.ok)
        XCTAssertEqual(relayCalls, 1)
        XCTAssertLessThan(Date().timeIntervalSince(started), 1.5)
        // The LAN-reached peer then sees the relay copy of the same envelope and ignores it.
        _ = await waitUntil { gotA.count == 1 }
        a.handleSSEEvent(type: "clip", jsonString: String(data: body, encoding: .utf8)!, localDevice: "PeerA",
                         localDeviceID: a.deviceID, activeBase: "", authToken: room.roomAuth)
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(gotA, ["fallback"])

        // A targeted send to a device without lan_url goes straight to the relay.
        let relayOnly = await LanFastPath.deliver(body: body, plan: .relay, auth: room.roomAuth) { true }
        XCTAssertEqual(relayOnly.route, .e2eeRelay)
    }

    func testRelayEnvelopeDecryptsAndForeignPlaintextIsIgnored() throws {
        let room = RelayCrypto.generateRoom()
        let sync = makeSync()
        sync.applyE2EE(room, connect: false)
        var got: [String] = []
        var codes: [String] = []
        sync.onRemoteText = { t, _ in got.append(t) }
        sync.onOTP = { c, _, _ in codes.append(c) }
        // What the relay forwards: our envelope plus its own id / hash / created_at.
        var env = try JSONSerialization.jsonObject(with: try RelayCrypto.encodeEnvelope(
            try RelayCrypto.makeEnvelope(.text("via sydney"), roomID: room.roomID, keyB64url: room.e2eeKey,
                                         device: "Office PC", deviceID: "w1"))) as! [String: Any]
        env["id"] = 7
        env["hash"] = "relay-owned"
        env["created_at"] = "2026-11-25T00:00:00Z"
        let json = String(data: try JSONSerialization.data(withJSONObject: env), encoding: .utf8)!
        sync.handleSSEEvent(type: "clip", jsonString: json, localDevice: "Receiver", localDeviceID: sync.deviceID,
                            activeBase: room.roomBaseURL, authToken: room.roomAuth)
        XCTAssertEqual(got, ["via sydney"])

        let otp = try RelayCrypto.encodeEnvelope(try RelayCrypto.makeEnvelope(.otp("771204", ttl: 60), roomID: room.roomID,
                                                                              keyB64url: room.e2eeKey, device: "Fold", deviceID: "f1"))
        sync.handleSSEEvent(type: "clip", jsonString: String(data: otp, encoding: .utf8)!, localDevice: "Receiver",
                            localDeviceID: sync.deviceID, activeBase: "", authToken: "")
        XCTAssertEqual(codes, ["771204"])

        // A forged clear-text clip (a malicious relay) is ignored in E2EE mode.
        sync.handleSSEEvent(type: "clip", jsonString: #"{"id":8,"kind":"text","text":"forged","hash":"x","device":"evil"}"#,
                            localDevice: "Receiver", localDeviceID: sync.deviceID, activeBase: "", authToken: "")
        // A wrong-key envelope is silently ignored.
        let foreign = try RelayCrypto.encodeEnvelope(try RelayCrypto.makeEnvelope(.text("other room"), roomID: room.roomID,
                                                                                  keyB64url: RelayCrypto.generateRoom().e2eeKey,
                                                                                  device: "x", deviceID: "x"))
        sync.handleSSEEvent(type: "clip", jsonString: String(data: foreign, encoding: .utf8)!, localDevice: "Receiver",
                            localDeviceID: sync.deviceID, activeBase: "", authToken: "")
        XCTAssertEqual(got, ["via sydney"])
        XCTAssertTrue(sync.diagnosticReport().contains("ignored"))
    }

    func testE2EEStateRoundTripsAndLeaveClearsIt() throws {
        let room = RelayCrypto.generateRoom()
        let sync = makeSync("Leaver")
        sync.applyE2EE(room, connect: false)
        XCTAssertEqual(sync.pairingCode, room.pairingURI)
        XCTAssertEqual(sync.hubURL, room.roomBaseURL)
        XCTAssertEqual(sync.token, room.roomAuth)
        XCTAssertEqual(sync.e2eeConfig, room)
        XCTAssertFalse(sync.hasCustomServerURL)
        let keyFile = TokenStore.fileURL(in: sync.tokenDirectory, name: CrossSync.e2eeKeyFileName)
        let attrs = try FileManager.default.attributesOfItem(atPath: keyFile.path)
        XCTAssertEqual((attrs[.posixPermissions] as? Int).map { $0 & 0o777 }, 0o600)
        XCTAssertEqual(try String(contentsOf: keyFile, encoding: .utf8), room.e2eeKey)
        XCTAssertFalse(sync.diagnosticReport().contains(room.e2eeKey), "the key never appears in diagnostics")

        // Survives a relaunch.
        let d = UserDefaults(suiteName: suite + "Leaver")!
        let reloaded = CrossSync(defaults: d, tokenDirectory: sync.tokenDirectory, observeSystem: false)
        XCTAssertEqual(reloaded.e2eeConfig, room)

        sync.leaveSyncGroup()
        XCTAssertFalse(sync.e2eeActive)
        XCTAssertEqual(sync.e2eeKey, "")
        XCTAssertEqual(sync.e2eeRelay, "")
        XCTAssertEqual(sync.e2eeRoomID, "")
        XCTAssertEqual(sync.lastRoute, .lanPreferred)
        XCTAssertFalse(FileManager.default.fileExists(atPath: keyFile.path))
        let after = CrossSync(defaults: d, tokenDirectory: sync.tokenDirectory, observeSystem: false)
        XCTAssertNil(after.e2eeConfig)
        XCTAssertEqual(after.e2eeKey, "")
    }

    func testImportingAPlainPairingCodeLeavesE2EEMode() {
        let sync = makeSync("Switcher")
        sync.applyE2EE(RelayCrypto.generateRoom(), connect: false)
        XCTAssertTrue(sync.e2eeActive)
        XCTAssertTrue(sync.importPairing("polaclip://pair?hub=http://127.0.0.1:9&token=abcdef"))
        XCTAssertFalse(sync.e2eeActive)
        XCTAssertEqual(sync.hubURL, "http://127.0.0.1:9")
        sync.leaveSyncGroup()
        // And an e2ee URI switches back in (a dead loopback relay: tests never touch the public one).
        let room = RelayCrypto.generateRoom(relay: "http://127.0.0.1:9")
        let s2 = makeSync("Switcher2")
        s2.isEnabled = false
        XCTAssertTrue(s2.importPairing(room.pairingURI))
        XCTAssertTrue(s2.e2eeActive)
        XCTAssertEqual(s2.e2eeConfig, room)
        s2.leaveSyncGroup()
    }
}
