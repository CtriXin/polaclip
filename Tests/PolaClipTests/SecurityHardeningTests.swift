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

// MARK: - LocalSyncHub (A7, A8, A10)

final class HubHardeningTests: XCTestCase {
    let token = "hard-token"

    private func startHub(_ port: UInt16, configure: (LocalSyncHub) -> Void = { _ in }) -> LocalSyncHub {
        let hub = LocalSyncHub(port: port, token: token)
        configure(hub)
        XCTAssertTrue(hub.start())
        Thread.sleep(forTimeInterval: 0.25)
        return hub
    }

    private func request(_ port: UInt16, _ path: String, method: String = "GET", json: [String: Any]? = nil,
                         contentType: String? = nil, body: Data? = nil) async throws -> (Int, Data, HTTPURLResponse?) {
        var req = URLRequest(url: URL(string: "http://127.0.0.1:\(port)\(path)")!)
        req.httpMethod = method
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let json {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: json)
        }
        if let contentType { req.setValue(contentType, forHTTPHeaderField: "Content-Type") }
        if let body { req.httpBody = body }
        let (data, resp) = try await URLSession.shared.data(for: req)
        let http = resp as? HTTPURLResponse
        return (http?.statusCode ?? 0, data, http)
    }

    func testTargetedClipIsNeverInHistoryNorRaw() async throws {
        let port: UInt16 = 18851
        let hub = startHub(port)
        defer { hub.stop() }
        _ = try await request(port, "/api/clip", method: "POST",
                              json: ["kind": "text", "text": "shared one", "device": "Mac", "device_id": "m1"])
        _ = try await request(port, "/api/clip", method: "POST",
                              json: ["kind": "text", "text": "private for w1", "device": "Mac", "device_id": "m1",
                                     "target_device_id": "w1"])
        _ = try await request(port, "/api/clip", method: "POST",
                              json: ["kind": "text", "text": "private by name", "device": "Mac", "device_id": "m1",
                                     "target_device": "Win"])
        let (c1, d1, _) = try await request(port, "/api/history/1/raw")
        XCTAssertEqual(c1, 200)
        XCTAssertEqual(String(decoding: d1, as: UTF8.self), "shared one")
        for id in 2...3 {
            let (code, data, _) = try await request(port, "/api/history/\(id)/raw")
            XCTAssertEqual(code, 404, "targeted clip #\(id) must not be served")
            XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("private"))
        }
        let (_, list, _) = try await request(port, "/api/history")
        XCTAssertFalse(String(decoding: list, as: UTF8.self).contains("private"))
    }

    func testImageMimeWhitelist() async throws {
        XCTAssertEqual(LocalSyncHub.sanitizedImageMime("image/png"), "image/png")
        XCTAssertEqual(LocalSyncHub.sanitizedImageMime("IMAGE/JPEG; q=1"), "image/jpeg")
        XCTAssertEqual(LocalSyncHub.sanitizedImageMime("image/jpg"), "image/jpeg")
        for bad in ["image/svg+xml", "text/html", "image/png\r\nSet-Cookie: x=1", "application/octet-stream", "", "anything"] {
            XCTAssertNil(LocalSyncHub.sanitizedImageMime(bad), bad)
        }

        let port: UInt16 = 18852
        let hub = startHub(port)
        defer { hub.stop() }
        let png = Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3]).base64EncodedString()
        for bad in ["image/svg+xml", "text/html"] {
            let (code, _, _) = try await request(port, "/api/clip", method: "POST",
                                                 json: ["kind": "image", "data_base64": png, "mime": bad, "device": "X"])
            XCTAssertEqual(code, 415, bad)
        }
        let (rawSVG, _, _) = try await request(port, "/api/clip", method: "POST", contentType: "image/svg+xml",
                                               body: Data("<svg onload=alert(1)>".utf8))
        XCTAssertEqual(rawSVG, 415)
        let (ok, _, _) = try await request(port, "/api/clip", method: "POST",
                                           json: ["kind": "image", "data_base64": png, "mime": "image/webp", "device": "X"])
        XCTAssertEqual(ok, 200)
        let (code, _, resp) = try await request(port, "/api/history/1/raw")
        XCTAssertEqual(code, 200)
        XCTAssertEqual(resp?.value(forHTTPHeaderField: "Content-Type"), "image/webp")
    }

    func testPairExchangeRequiresJSONAndALocalHost() async throws {
        XCTAssertTrue(LocalSyncHub.isAllowedPairingHost("192.168.1.20:8766"))
        XCTAssertTrue(LocalSyncHub.isAllowedPairingHost("127.0.0.1"))
        XCTAssertTrue(LocalSyncHub.isAllowedPairingHost("localhost:8766"))
        XCTAssertTrue(LocalSyncHub.isAllowedPairingHost("Xins-Mac-mini.local:8766"))
        XCTAssertTrue(LocalSyncHub.isAllowedPairingHost("[fe80::1]:8766"))
        XCTAssertFalse(LocalSyncHub.isAllowedPairingHost("evil.example.com"))
        XCTAssertFalse(LocalSyncHub.isAllowedPairingHost("evil.example.com:8766"))
        XCTAssertFalse(LocalSyncHub.isAllowedPairingHost("127.0.0.1.evil.com"))
        XCTAssertFalse(LocalSyncHub.isAllowedPairingHost(nil))
        XCTAssertFalse(LocalSyncHub.isAllowedPairingHost(""))

        let port: UInt16 = 18853
        let hub = startHub(port)
        defer { hub.stop() }
        let pin = hub.currentPairPin().pin
        let body = #"{"pin":"\#(pin)"}"#

        // A form post (what a cross-site page can send without preflight): 415.
        let form = RawHTTP.exchange(port, "POST /api/pair/exchange HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\n"
            + "Content-Type: text/plain\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)")
        XCTAssertEqual(RawHTTP.status(form), 415, form)
        XCTAssertFalse(form.contains(token))

        // DNS rebinding: right PIN, attacker's domain in Host: 403.
        let rebound = RawHTTP.exchange(port, "POST /api/pair/exchange HTTP/1.1\r\nHost: evil.example.com:\(port)\r\n"
            + "Content-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)")
        XCTAssertEqual(RawHTTP.status(rebound), 403, rebound)
        XCTAssertFalse(rebound.contains(token))

        // The real thing still works.
        let good = RawHTTP.exchange(port, "POST /api/pair/exchange HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\n"
            + "Content-Type: application/json; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)")
        XCTAssertEqual(RawHTTP.status(good), 200, good)
        XCTAssertTrue(good.contains(token))
    }

    func testReadyCarriesInstanceIDThatDiffersPerHub() async throws {
        let port: UInt16 = 18854
        let a = LocalSyncHub(port: port, token: token)
        let b = LocalSyncHub(port: port + 1, token: token)
        XCTAssertNotEqual(a.instanceID, b.instanceID)
        XCTAssertTrue(a.start())
        defer { a.stop() }
        try await Task.sleep(nanoseconds: 250_000_000)
        let fd = RawHTTP.connect(port)
        XCTAssertGreaterThanOrEqual(fd, 0)
        defer { close(fd) }
        let req = "GET /api/events?device=t&device_id=t1 HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer \(token)\r\n\r\n"
        _ = req.withCString { send(fd, $0, strlen($0), 0) }
        var buf = [UInt8](repeating: 0, count: 8192)
        let n = recv(fd, &buf, buf.count, 0)
        let head = String(decoding: buf.prefix(max(n, 0)), as: UTF8.self)
        XCTAssertTrue(head.contains("event: ready"), head)
        XCTAssertTrue(head.contains("\"instance_id\":\"\(a.instanceID)\""), head)
    }

    func testIdleClientIsDroppedAfterTheReadDeadline() async throws {
        let port: UInt16 = 18856
        let hub = startHub(port) { $0.requestReadTimeout = 0.4 }
        defer { hub.stop() }
        let fd = RawHTTP.connect(port)
        XCTAssertGreaterThanOrEqual(fd, 0)
        defer { close(fd) }
        // Half a request head, then silence (slowloris).
        _ = "GET /api/health HTTP/1.1\r\nHost: x".withCString { send(fd, $0, strlen($0), 0) }
        let started = Date()
        var byte: UInt8 = 0
        let n = recv(fd, &byte, 1, 0)
        XCTAssertLessThanOrEqual(n, 0, "the hub must close the stalled socket")
        XCTAssertLessThan(Date().timeIntervalSince(started), 3)
        let gone = await waitFor(2) { hub.openConnectionCount == 0 }
        XCTAssertTrue(gone)
    }

    func testConnectionCapAnswers503() async throws {
        let port: UInt16 = 18857
        let hub = startHub(port) { $0.maxConnections = 2; $0.requestReadTimeout = 5 }
        defer { hub.stop() }
        let a = RawHTTP.connect(port), b = RawHTTP.connect(port)
        defer { close(a); close(b) }
        let held = await waitFor(2) { hub.openConnectionCount == 2 }
        XCTAssertTrue(held)
        let third = RawHTTP.exchange(port, "GET /api/health HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n")
        XCTAssertEqual(RawHTTP.status(third), 503, third)
    }
}

// MARK: - CrossSync (urgent port fix, A10, A11, A12)

@MainActor
final class CrossSyncHardeningTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suiteName = ""
    private var tokenDir: URL!
    private var syncs: [CrossSync] = []

    override func setUp() async throws {
        suiteName = "io.github.ctrixin.polaclip.tests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        tokenDir = FileManager.default.temporaryDirectory.appendingPathComponent("polaclip-hard-\(UUID().uuidString)")
    }

    override func tearDown() async throws {
        for s in syncs { s.isEnabled = false; s.stop() }
        syncs.removeAll()
        defaults.removePersistentDomain(forName: suiteName)
        if let tokenDir { try? FileManager.default.removeItem(at: tokenDir) }
    }

    private func makeSync() -> CrossSync {
        let s = CrossSync(defaults: defaults, tokenDirectory: tokenDir, observeSystem: false)
        syncs.append(s)
        return s
    }

    private func historyTexts(port: Int, token: String) async throws -> [String] {
        var req = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/history")!)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, _) = try await URLSession.shared.data(for: req)
        let list = (try JSONSerialization.jsonObject(with: data) as? [[String: Any]]) ?? []
        return list.compactMap { $0["text"] as? String }
    }

    func testOutboundBasesUseTheBoundHostPort() {
        XCTAssertEqual(CrossSync.outboundBases(hostMode: true, effectivePort: 8767, activeHub: "http://x:1",
                                               candidates: ["http://y:2"]), ["http://127.0.0.1:8767"])
        XCTAssertEqual(CrossSync.outboundBases(hostMode: false, effectivePort: 8767, activeHub: "http://a:1",
                                               candidates: ["http://b:2", "http://a:1"]), ["http://a:1", "http://b:2"])
    }

    /// The real-machine bug: 8766 held by another service, the hub binds
    /// 8767, and every local copy must go to 8767 (not to whoever owns 8766).
    func testHostModePushesToTheFallbackPortWhenPreferredIsTaken() async throws {
        let preferred: UInt16 = 18861
        let squatter = LocalSyncHub(port: preferred, token: "someone-else")
        XCTAssertTrue(squatter.start())
        defer { squatter.stop() }
        try await Task.sleep(nanoseconds: 250_000_000)

        let sync = makeSync()
        sync.hostPort = Int(preferred)
        sync.becomeHost()
        let bound = await waitFor(5) { sync.activeHostPort > 0 && sync.state == .connected }
        XCTAssertTrue(bound, sync.state.label)
        XCTAssertNotEqual(sync.activeHostPort, Int(preferred))
        XCTAssertEqual(sync.effectiveHostPort, sync.activeHostPort)
        XCTAssertEqual(sync.outboundBases, ["http://127.0.0.1:\(sync.activeHostPort)"])

        var ok: Bool?
        XCTAssertTrue(sync.pushText("to the right hub") { ok = $0 })
        let done = await waitFor(5) { ok != nil }
        XCTAssertTrue(done)
        XCTAssertEqual(ok, true)
        let mine = try await historyTexts(port: sync.activeHostPort, token: sync.token)
        XCTAssertEqual(mine, ["to the right hub"])
        let theirs = try await historyTexts(port: Int(preferred), token: "someone-else")
        XCTAssertTrue(theirs.isEmpty, "nothing may leak to the service squatting on the preferred port")
    }

    func testABARecopyIsPushedAgainButRemoteEchoIsNot() async throws {
        let port: UInt16 = 18863
        let hub = LocalSyncHub(port: port, token: "aba")
        XCTAssertTrue(hub.start())
        defer { hub.stop() }
        try await Task.sleep(nanoseconds: 250_000_000)
        let sync = makeSync()
        sync.hubURL = "http://127.0.0.1:\(port)"
        sync.token = "aba"
        sync.isEnabled = true
        let connected = await waitFor(6) { sync.state == .connected }
        XCTAssertTrue(connected, sync.state.label)

        for text in ["A", "B", "A"] {
            var ok: Bool?
            XCTAssertTrue(sync.pushText(text) { ok = $0 }, "local copy \(text) must be pushed")
            let done = await waitFor(5) { ok != nil }
            XCTAssertTrue(done)
            XCTAssertEqual(ok, true)
        }
        let texts = try await historyTexts(port: Int(port), token: "aba")
        XCTAssertEqual(texts, ["A", "B", "A"], "A → B → A: the other devices must end on A")

        // A clip that just arrived from another device is not bounced back.
        sync.handleSSEEvent(type: "clip",
                            jsonString: #"{"id":99,"kind":"text","text":"from phone","device":"Phone","device_id":"p1","platform":"android"}"#,
                            localDevice: sync.deviceName, localDeviceID: sync.deviceID, activeBase: "", authToken: "aba")
        XCTAssertFalse(sync.pushText("from phone"), "echo of a remote arrival must be suppressed")
        XCTAssertTrue(sync.isRemoteEcho(CrossSync.computeHash(kind: "text", raw: Data("from phone".utf8))))
        XCTAssertFalse(sync.isRemoteEcho(CrossSync.computeHash(kind: "text", raw: Data("A".utf8))))
    }

    func testHubRestartResetsLastClipID() {
        let sync = makeSync()
        func ready(_ inst: String, _ latest: Int) {
            sync.handleSSEEvent(type: "ready", jsonString: #"{"clients":1,"devices":[],"latest_id":\#(latest),"instance_id":"\#(inst)"}"#,
                                localDevice: "Mac", localDeviceID: sync.deviceID, activeBase: "", authToken: "")
        }
        ready("hub-a", 50)
        XCTAssertEqual(sync.lastClipID, 50)
        XCTAssertEqual(sync.lastHubInstanceID, "hub-a")
        ready("hub-a", 3)
        XCTAssertEqual(sync.lastClipID, 50, "same hub: the high-water mark stays")
        ready("hub-b", 3)
        XCTAssertEqual(sync.lastClipID, 3, "restarted hub: ids start over, so the mark resets")
        XCTAssertEqual(sync.lastHubInstanceID, "hub-b")
        // A hub without instance_id (relay, old hubs) changes nothing.
        sync.handleSSEEvent(type: "ready", jsonString: #"{"latest_id":1}"#, localDevice: "Mac",
                            localDeviceID: sync.deviceID, activeBase: "", authToken: "")
        XCTAssertEqual(sync.lastClipID, 3)
    }

    func test401StopsTheSSELoopInsteadOfRetrying() async throws {
        let port: UInt16 = 18865
        let hub = LocalSyncHub(port: port, token: "the-right-one")
        XCTAssertTrue(hub.start())
        defer { hub.stop() }
        try await Task.sleep(nanoseconds: 250_000_000)
        let sync = makeSync()
        sync.hubURL = "http://127.0.0.1:\(port)"
        sync.token = "a-wrong-one"
        sync.isEnabled = true
        let stopped = await waitFor(6) { !sync.isEnabled }
        XCTAssertTrue(stopped, "401 must stop the loop")
        XCTAssertEqual(sync.state, .error("Token 无效，请重新配对"))
        XCTAssertNotNil(sync.lastActionMessage)
        XCTAssertFalse(defaults.bool(forKey: "sync.enabled"))
        XCTAssertEqual(sync.token, "a-wrong-one", "the pairing stays so the user can see what to fix")
        try await Task.sleep(nanoseconds: 1_000_000_000)
        XCTAssertFalse(sync.isEnabled)
        XCTAssertEqual(sync.state, .error("Token 无效，请重新配对"))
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
        let plain = try XCTUnwrap(PairingConfirmationSummary(
            raw: "polaclip://pair?hub=http://192.168.1.9:8766&token=tok-SECRET-123", alreadyConfigured: true))
        XCTAssertFalse(plain.isE2EE)
        XCTAssertTrue(plain.isPlaintextHTTP)
        XCTAssertTrue(plain.replacesExisting)
        XCTAssertEqual(plain.target, "http://192.168.1.9:8766")
        XCTAssertTrue(plain.informativeText.contains("http://192.168.1.9:8766"))
        XCTAssertTrue(plain.informativeText.contains("http://"))
        XCTAssertTrue(plain.informativeText.contains("确认后将替换本机现有的同步配对并开启同步"))
        XCTAssertTrue(plain.informativeText.contains("明文"))
        XCTAssertFalse(plain.informativeText.contains("tok-SECRET-123"), "the token is never shown")

        let room = RelayCrypto.generateRoom(relay: "https://relay.example.com")
        let e2ee = try XCTUnwrap(PairingConfirmationSummary(raw: room.pairingURI, alreadyConfigured: false))
        XCTAssertTrue(e2ee.isE2EE)
        XCTAssertFalse(e2ee.isPlaintextHTTP)
        XCTAssertFalse(e2ee.replacesExisting)
        XCTAssertTrue(e2ee.informativeText.contains("https://relay.example.com"))
        XCTAssertTrue(e2ee.informativeText.contains("E2EE"))
        XCTAssertFalse(e2ee.informativeText.contains(room.e2eeKey))
        XCTAssertFalse(e2ee.informativeText.contains(room.roomAuth))
        XCTAssertFalse(e2ee.informativeText.contains(PairingConfirmationSummary.replaceNotice))

        let legacy = try XCTUnwrap(PairingConfirmationSummary(
            raw: "clipsync://" + Data(#"{"hub":"https://hub.example.com","token":"t0k"}"#.utf8).base64EncodedString(),
            alreadyConfigured: false))
        XCTAssertEqual(legacy.target, "https://hub.example.com")
        XCTAssertFalse(legacy.isPlaintextHTTP)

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
        XCTAssertFalse(PolaSettings.defaultSyncScreenshots)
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
