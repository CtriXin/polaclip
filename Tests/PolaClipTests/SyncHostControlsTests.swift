import XCTest
import Network
@testable import PolaClip

/// Collects SSE lines from a live stream, and whether it has ended.
actor SSELineLog {
    private(set) var lines: [String] = []
    private(set) var ended = false
    func add(_ line: String) { lines.append(line) }
    func end() { ended = true }
    func contains(_ needle: String) -> Bool { lines.contains { $0.contains(needle) } }
}

private func directSession() -> URLSession {
    let cfg = URLSessionConfiguration.ephemeral
    cfg.connectionProxyDictionary = [:]
    cfg.timeoutIntervalForRequest = 20
    cfg.timeoutIntervalForResource = 60
    return URLSession(configuration: cfg)
}

private func waitUntil(_ timeout: TimeInterval = 5, _ condition: () async -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if await condition() { return true }
        try? await Task.sleep(nanoseconds: 50_000_000)
    }
    return await condition()
}

/// Kick, token reset and the 6-digit PIN exchange on the embedded hub.
final class HubHostControlsTests: XCTestCase {
    let port: UInt16 = 18767
    let token = "host-controls-token"
    let ownerID = "owner-mac"
    var hub: LocalSyncHub!
    var streams: [Task<Void, Never>] = []

    override func setUp() {
        hub = LocalSyncHub(port: port, token: token)
        hub.ownerDeviceID = ownerID
        XCTAssertTrue(hub.start())
        Thread.sleep(forTimeInterval: 0.2)
    }

    override func tearDown() {
        streams.forEach { $0.cancel() }
        streams.removeAll()
        hub.stop()
        Thread.sleep(forTimeInterval: 0.15)
    }

    private var base: String { "http://127.0.0.1:\(port)" }

    private func request(_ path: String, method: String = "GET", json: [String: Any]? = nil,
                         bearer: String?) async throws -> (Int, Data) {
        var req = URLRequest(url: URL(string: base + path)!)
        req.httpMethod = method
        if let bearer { req.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization") }
        if let json {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: json)
        }
        let (data, resp) = try await directSession().data(for: req)
        return ((resp as? HTTPURLResponse)?.statusCode ?? 0, data)
    }

    private func openSSE(deviceID: String, name: String) async -> SSELineLog {
        let log = SSELineLog()
        var comps = URLComponents(string: base + "/api/events")!
        comps.queryItems = [URLQueryItem(name: "device", value: name), URLQueryItem(name: "device_id", value: deviceID),
                            URLQueryItem(name: "platform", value: "macos"), URLQueryItem(name: "meta", value: "1")]
        var req = URLRequest(url: comps.url!)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let task = Task {
            do {
                let (bytes, _) = try await directSession().bytes(for: req)
                for try await line in bytes.lines { await log.add(line) }
            } catch {}
            await log.end()
        }
        streams.append(task)
        let ready = await waitUntil { await log.contains("event: ready") }
        XCTAssertTrue(ready, "SSE for \(name) never got ready")
        return log
    }

    private func json(_ data: Data) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    private func deviceIDs() async throws -> [String] {
        let (_, data) = try await request("/api/devices", bearer: token)
        let list = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] ?? []
        return list.compactMap { $0["id"] as? String }
    }

    // MARK: Kick

    func testKickSendsRevokedAndClosesOnlyThatStream() async throws {
        let kickee = await openSSE(deviceID: "fold-1", name: "Fold")
        let observer = await openSSE(deviceID: "win-1", name: "Office PC")
        let owner = await openSSE(deviceID: ownerID, name: "Host Mac")
        let before = try await deviceIDs()
        XCTAssertTrue(before.contains("fold-1"))

        let (code, data) = try await request("/api/devices/kick", method: "POST", json: ["device_id": "fold-1"], bearer: token)
        XCTAssertEqual(code, 200)
        XCTAssertEqual(json(data)["kicked"] as? Int, 1)

        let revoked = await waitUntil { await kickee.contains("event: revoked") }
        XCTAssertTrue(revoked, "kicked subscriber never saw event: revoked")
        let lines = await kickee.lines
        let dataLine = try XCTUnwrap(lines.first { $0.hasPrefix("data:") && $0.contains("kicked_by_host") })
        XCTAssertTrue(dataLine.contains("\"device_id\":\"fold-1\""))
        let closed = await waitUntil { await kickee.ended }
        XCTAssertTrue(closed, "kicked SSE stream was not closed")

        let after = try await deviceIDs()
        XCTAssertFalse(after.contains("fold-1"))
        XCTAssertTrue(after.contains("win-1"))
        let observerEnded = await observer.ended
        let observerRevoked = await observer.contains("event: revoked")
        let ownerEnded = await owner.ended
        XCTAssertFalse(observerEnded)
        XCTAssertFalse(observerRevoked)
        XCTAssertFalse(ownerEnded)
        // Everyone else hears the updated device list.
        let updated = await waitUntil {
            await observer.lines.contains { $0.hasPrefix("data: [") && !$0.contains("fold-1") }
        }
        XCTAssertTrue(updated)
    }

    func testKickByNameOwnerProtectionAndAuth() async throws {
        _ = await openSSE(deviceID: ownerID, name: "Host Mac")
        let byName = await openSSE(deviceID: "ipad-1", name: "iPad")

        let (ownerCode, ownerData) = try await request("/api/devices/kick", method: "POST", json: ["device_id": ownerID], bearer: token)
        XCTAssertEqual(ownerCode, 200)
        XCTAssertEqual(json(ownerData)["kicked"] as? Int, 0, "the host's own client must never be kicked")

        let (unauth, _) = try await request("/api/devices/kick", method: "POST", json: ["device_id": "ipad-1"], bearer: nil)
        XCTAssertEqual(unauth, 401)
        let (wrong, _) = try await request("/api/devices/kick", method: "POST", json: ["device_id": "ipad-1"], bearer: "nope")
        XCTAssertEqual(wrong, 401)
        let (empty, _) = try await request("/api/devices/kick", method: "POST", json: [:], bearer: token)
        XCTAssertEqual(empty, 400)

        let (code, data) = try await request("/api/devices/kick", method: "POST", json: ["device": "iPad"], bearer: token)
        XCTAssertEqual(code, 200)
        XCTAssertEqual(json(data)["kicked"] as? Int, 1)
        let closed = await waitUntil { await byName.ended }
        XCTAssertTrue(closed)
    }

    // MARK: Token reset

    func testRevokeAllAndRotateTokenDropsRemotesAndOldToken() async throws {
        let remote = await openSSE(deviceID: "android-1", name: "Fold")
        let owner = await openSSE(deviceID: ownerID, name: "Host Mac")
        let oldPin = hub.currentPairPin().pin

        hub.revokeAllAndRotateToken("rotated-token")

        let revoked = await waitUntil { await remote.contains("token_reset") }
        XCTAssertTrue(revoked)
        let closed = await waitUntil { await remote.ended }
        XCTAssertTrue(closed)
        let ownerEnded = await owner.ended
        XCTAssertFalse(ownerEnded, "the owner keeps its stream across a token reset")

        let (old, _) = try await request("/api/history", bearer: token)
        XCTAssertEqual(old, 401)
        let (new, _) = try await request("/api/history", bearer: "rotated-token")
        XCTAssertEqual(new, 200)
        XCTAssertNotEqual(hub.currentPairPin().pin, oldPin, "a token reset also retires the pairing PIN")
    }

    // MARK: Pairing PIN

    func testPinIsSixDigitsAndNormalizes() {
        for _ in 0..<50 {
            let pin = LocalSyncHub.randomPin()
            XCTAssertEqual(pin.count, 6)
            XCTAssertTrue(pin.allSatisfy { $0.isASCII && $0.isNumber })
        }
        XCTAssertEqual(LocalSyncHub.normalizePin(" 482 916 "), "482916")
        XCTAssertEqual(LocalSyncHub.normalizePin("482-916"), "482916")
        XCTAssertEqual(CrossSync.formatPin("482916"), "482 916")
        let (pin, expires) = hub.currentPairPin()
        XCTAssertEqual(pin.count, 6)
        XCTAssertGreaterThan(expires.timeIntervalSinceNow, LocalSyncHub.pinLifetime - 30)
    }

    func testPairExchangeTradesValidPinAndRejectsInvalid() async throws {
        let pin = hub.currentPairPin().pin
        let spaced = "\(pin.prefix(3)) \(pin.suffix(3))"
        let (code, data) = try await request(LocalSyncHub.pairExchangePath, method: "POST", json: ["pin": spaced], bearer: nil)
        XCTAssertEqual(code, 200)
        XCTAssertEqual(json(data)["token"] as? String, token)
        XCTAssertEqual(json(data)["hub"] as? String, "http://127.0.0.1:\(port)")

        // Still valid right after use, so a second device can pair, but with a shorter fuse.
        let result = await CrossSync.exchangePin(pin, bases: [base])
        XCTAssertEqual(result, .success(hub: "http://127.0.0.1:\(port)", token: token, via: base))
        XCTAssertLessThanOrEqual(hub.currentPairPin().expiresAt.timeIntervalSinceNow, LocalSyncHub.pinGraceAfterUse + 1)

        let wrongPin = pin == "000000" ? "111111" : "000000"
        let (bad, badData) = try await request(LocalSyncHub.pairExchangePath, method: "POST", json: ["pin": wrongPin], bearer: nil)
        XCTAssertEqual(bad, 401)
        XCTAssertNil(json(badData)["token"], "an invalid PIN must never leak the token")
        let wrongResult = await CrossSync.exchangePin(wrongPin, bases: [base])
        XCTAssertEqual(wrongResult, .invalidPin)
    }

    func testPairExchangeIsRateLimited() async throws {
        let pin = hub.currentPairPin().pin
        let wrongPin = pin == "000000" ? "111111" : "000000"
        for i in 0..<LocalSyncHub.pairAttemptsPerMinute {
            let (code, _) = try await request(LocalSyncHub.pairExchangePath, method: "POST", json: ["pin": wrongPin], bearer: nil)
            XCTAssertEqual(code, 401, "attempt \(i + 1)")
        }
        // Over the limit even the right PIN is refused, and the token stays put.
        let (limited, data) = try await request(LocalSyncHub.pairExchangePath, method: "POST", json: ["pin": pin], bearer: nil)
        XCTAssertEqual(limited, 429)
        XCTAssertNil(json(data)["token"])
        let result = await CrossSync.exchangePin(pin, bases: [base])
        XCTAssertEqual(result, .rateLimited)
    }

    func testRotatedPinRetiresTheOldOne() async throws {
        let old = hub.currentPairPin().pin
        var fresh = old
        while fresh == old {
            hub.rotatePairPin()
            fresh = hub.currentPairPin().pin
        }
        let (code, _) = try await request(LocalSyncHub.pairExchangePath, method: "POST", json: ["pin": old], bearer: nil)
        XCTAssertEqual(code, 401)
        let (ok, _) = try await request(LocalSyncHub.pairExchangePath, method: "POST", json: ["pin": fresh], bearer: nil)
        XCTAssertEqual(ok, 200)
    }

    func testBonjourTXTNeverCarriesTheToken() {
        let txt = LanBonjour.txtRecord(name: "Xin MacBook Pro 16", hostID: "host-1")
        XCTAssertEqual(Set(txt.keys), ["name", "id", "v", "proto"])
        let blob = NetService.data(fromTXTRecord: txt)
        XCTAssertNil(String(data: blob, encoding: .utf8)?.range(of: token))
        let parsed = LanBonjour.parseTXT(blob)
        XCTAssertEqual(parsed.name, "Xin MacBook Pro 16")
        XCTAssertEqual(parsed.hostID, "host-1")
        let host = LanHost(id: "x", name: "Xin MacBook Pro 16", hostID: "host-1", hostName: "Xins-MBP.local.", port: 8766,
                           ipv4: ["192.168.1.20"])
        XCTAssertEqual(host.baseURLs, ["http://192.168.1.20:8766", "http://Xins-MBP.local:8766"])
        XCTAssertEqual(host.label, "Xin MacBook Pro 16 · 局域网直连")
    }
}

/// A busy preferred port (another service, or another hub) must not stop the hub:
/// it falls back to the next free port and reports the real one once `.ready`.
final class HubPortFallbackTests: XCTestCase {
    private let preferred: UInt16 = 18781
    private var blockers: [NWListener] = []
    private var hubs: [LocalSyncHub] = []

    override func tearDown() {
        blockers.forEach { $0.cancel() }
        blockers.removeAll()
        hubs.forEach { $0.stop() }
        hubs.removeAll()
        Thread.sleep(forTimeInterval: 0.2)
    }

    private func occupyWithNWListener(_ port: UInt16) throws {
        let l = try NWListener(using: .tcp, on: NWEndpoint.Port(rawValue: port)!)
        let ready = expectation(description: "blocker ready")
        l.stateUpdateHandler = { if case .ready = $0 { ready.fulfill() } }
        l.newConnectionHandler = { $0.cancel() }
        l.start(queue: DispatchQueue(label: "test.blocker.\(port)"))
        blockers.append(l)
        wait(for: [ready], timeout: 5)
    }

    private func startHub(port: UInt16, token: String) -> (hub: LocalSyncHub, ready: XCTestExpectation, actual: () -> UInt16?) {
        let hub = LocalSyncHub(port: port, token: token)
        let exp = expectation(description: "hub ready on fallback port")
        exp.assertForOverFulfill = false
        let box = NSLock()
        var value: UInt16?
        hub.onListenerReady = { p in box.lock(); value = p; box.unlock(); exp.fulfill() }
        hub.onListenerFailed = { XCTFail("listener failed instead of falling back: \($0)") }
        hubs.append(hub)
        XCTAssertTrue(hub.start())
        return (hub, exp, { box.lock(); defer { box.unlock() }; return value })
    }

    private func get(_ url: String) async throws -> (Int, [String: Any]) {
        let (data, resp) = try await directSession().data(from: URL(string: url)!)
        let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        return ((resp as? HTTPURLResponse)?.statusCode ?? 0, obj)
    }

    private func assertServesOnFallback(_ hub: LocalSyncHub, token: String, fallback: UInt16) async throws {
        XCTAssertEqual(hub.port, fallback)
        let (health, _) = try await get("http://127.0.0.1:\(fallback)/api/health")
        XCTAssertEqual(health, 200)

        let pin = hub.currentPairPin().pin
        var req = URLRequest(url: URL(string: "http://127.0.0.1:\(fallback)\(LocalSyncHub.pairExchangePath)")!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["pin": pin])
        let (data, resp) = try await directSession().data(for: req)
        XCTAssertEqual((resp as? HTTPURLResponse)?.statusCode, 200)
        let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        XCTAssertEqual(body["token"] as? String, token)
        XCTAssertEqual(body["hub"] as? String, "http://127.0.0.1:\(fallback)",
                       "pair exchange must advertise the actual fallback port, not the busy preferred one")
    }

    func testFallsBackToNextPortWhenPreferredIsHeldByAnotherListener() async throws {
        try occupyWithNWListener(preferred)
        let token = "fallback-token-a"
        let (hub, ready, actual) = startHub(port: preferred, token: token)
        await fulfillment(of: [ready], timeout: 8)
        XCTAssertEqual(actual(), preferred + 1)
        try await assertServesOnFallback(hub, token: token, fallback: preferred + 1)
    }

    func testSecondHubOnSamePreferredPortFallsBack() async throws {
        let firstToken = "fallback-token-first"
        let first = startHub(port: preferred + 10, token: firstToken)
        await fulfillment(of: [first.ready], timeout: 8)
        XCTAssertEqual(first.actual(), preferred + 10, "a free preferred port is used as-is")

        let secondToken = "fallback-token-second"
        let second = startHub(port: preferred + 10, token: secondToken)
        await fulfillment(of: [second.ready], timeout: 8)
        XCTAssertEqual(second.actual(), preferred + 11)
        try await assertServesOnFallback(second.hub, token: secondToken, fallback: preferred + 11)

        // The first hub is untouched on its own port.
        XCTAssertEqual(first.hub.port, preferred + 10)
        let (code, _) = try await get("http://127.0.0.1:\(preferred + 10)/api/health")
        XCTAssertEqual(code, 200)
    }
}

/// Client side: leaving the group, and stopping for good when revoked.
/// Every instance uses its own defaults suite and token folder, so the real
/// PolaClip settings and token on this Mac are never touched.
@MainActor
final class CrossSyncHostControlsTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!
    private var tokenDir: URL!

    override func setUp() async throws {
        suiteName = "io.github.ctrixin.polaclip.tests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        tokenDir = FileManager.default.temporaryDirectory.appendingPathComponent("polaclip-tests-\(UUID().uuidString)")
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
        if let tokenDir { try? FileManager.default.removeItem(at: tokenDir) }
    }

    private func makeSync() -> CrossSync {
        CrossSync(defaults: defaults, tokenDirectory: tokenDir, observeSystem: false)
    }

    func testLeaveSyncGroupClearsPairingAndDisables() throws {
        defaults.set("http://127.0.0.1:9", forKey: "sync.lastWorkingHub")
        let sync = makeSync()
        sync.hubURL = "http://127.0.0.1:9"
        sync.token = "secret-token"
        let file = TokenStore.tokenURL(in: tokenDir)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        sync.isEnabled = true

        sync.leaveSyncGroup()

        XCTAssertFalse(sync.isEnabled)
        XCTAssertEqual(sync.hubURL, "")
        XCTAssertEqual(sync.token, "")
        XCTAssertEqual(sync.state, .disabled)
        XCTAssertTrue(sync.onlineDevices.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "the 0600 token file must be deleted")
        XCTAssertNil(defaults.string(forKey: "sync.lastWorkingHub"))
        XCTAssertFalse(defaults.bool(forKey: "sync.enabled"))
        XCTAssertEqual(defaults.string(forKey: "sync.hubURL"), "")

        // A fresh launch stays out of the group.
        let reloaded = makeSync()
        XCTAssertFalse(reloaded.isEnabled)
        XCTAssertEqual(reloaded.hubURL, "")
        XCTAssertEqual(reloaded.token, "")
        XCTAssertEqual(reloaded.deviceID, sync.deviceID)
    }

    func testRevokedEventStopsSyncWithoutReconnecting() {
        let sync = makeSync()
        sync.hubURL = "http://127.0.0.1:9"
        sync.token = "t"
        sync.isEnabled = true

        // Aimed at another device: ignored.
        sync.handleSSEEvent(type: "revoked", jsonString: #"{"reason":"kicked_by_host","device_id":"someone-else"}"#,
                            localDevice: "Mac", localDeviceID: sync.deviceID, activeBase: "", authToken: "t")
        XCTAssertTrue(sync.isEnabled)

        sync.handleSSEEvent(type: "revoked", jsonString: "{\"reason\":\"kicked_by_host\",\"device_id\":\"\(sync.deviceID)\"}",
                            localDevice: "Mac", localDeviceID: sync.deviceID, activeBase: "", authToken: "t")
        XCTAssertFalse(sync.isEnabled)
        XCTAssertEqual(sync.state, .error("已被主机断开连接"))
        XCTAssertFalse(defaults.bool(forKey: "sync.enabled"))
        XCTAssertEqual(sync.token, "t", "a kick keeps the pairing; only leaving clears it")
    }

    func testKickedClientStopsAndStaysOff() async throws {
        let port: UInt16 = 18768
        let hub = LocalSyncHub(port: port, token: "e2e-token")
        hub.ownerDeviceID = "host-owner"
        XCTAssertTrue(hub.start())
        defer { hub.stop() }
        try await Task.sleep(nanoseconds: 200_000_000)

        let sync = makeSync()
        sync.hubURL = "http://127.0.0.1:\(port)"
        sync.token = "e2e-token"
        sync.isEnabled = true
        let connected = await waitUntil(8) { sync.state == .connected }
        XCTAssertTrue(connected, "client never connected: \(sync.state.label)")

        let kicked = hub.kick(deviceID: sync.deviceID, name: nil)
        XCTAssertEqual(kicked, 1)
        let stopped = await waitUntil(5) { !sync.isEnabled }
        XCTAssertTrue(stopped)
        XCTAssertEqual(sync.state, .error("已被主机断开连接"))

        // No auto-reconnect.
        try await Task.sleep(nanoseconds: 1_500_000_000)
        XCTAssertFalse(sync.isEnabled)
        XCTAssertEqual(sync.state, .error("已被主机断开连接"))
        XCTAssertEqual(hub.kick(deviceID: sync.deviceID, name: nil), 0, "the kicked client must not have reconnected")
    }
}
