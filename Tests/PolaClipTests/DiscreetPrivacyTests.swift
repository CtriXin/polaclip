import XCTest
import Darwin
@testable import PolaClip

/// DESIGN_SPEC §5: arrivals never open the drawer; capsules carry fixed,
/// desensitized copy only.
final class DiscreetFeedbackTests: XCTestCase {
    let code = "482913"
    let secretText = "password=hunter2-very-secret-9f3k"

    func testDefaults() {
        XCTAssertEqual(SyncFeedbackMode.default, .breathOnly)
        XCTAssertEqual(SyncFeedbackMode.resolve(nil), .breathOnly)
        XCTAssertEqual(SyncFeedbackMode.resolve(""), .breathOnly)
        XCTAssertEqual(SyncFeedbackMode.resolve("bogus"), .breathOnly)
        XCTAssertEqual(SyncFeedbackMode.resolve("capsule"), .capsule)
        XCTAssertEqual(SyncFeedbackMode.resolve("silent"), .silent)
        XCTAssertEqual(SyncFeedbackMode.resolve("breathOnly"), .breathOnly)
        XCTAssertFalse(DiscreetFeedback.showPlaintextOTPDefault)
        XCTAssertEqual(SyncFeedbackMode.allCases.map(\.label), ["顶边微光呼吸（克制）", "微光 + 脱敏文字胶囊", "完全静音"])
    }

    func testLocalCapturePulsesAndShowsOnlyFixedCopy() throws {
        let p = DiscreetFeedback.plan(for: .localCapture, mode: .capsule, showPlaintextOTP: false, drawerOpen: false)
        XCTAssertTrue(p.absorbPulse)
        let c = try XCTUnwrap(p.capsule)
        XCTAssertEqual(c.title, "已收入拍立贴")
        XCTAssertNil(c.detail)
        XCTAssertEqual(c.duration, 1.2)
        XCTAssertEqual(DiscreetFeedback.absorbPulseDuration, 0.8)

        let breath = DiscreetFeedback.plan(for: .localCapture, mode: .breathOnly, showPlaintextOTP: false, drawerOpen: false)
        XCTAssertTrue(breath.absorbPulse)
        XCTAssertNil(breath.capsule)
        XCTAssertEqual(DiscreetFeedback.plan(for: .localCapture, mode: .silent, showPlaintextOTP: false, drawerOpen: false), .none)
    }

    func testRemoteArrivalCopyHasNoContent() throws {
        let text = try XCTUnwrap(DiscreetFeedback.plan(for: .remoteArrival(device: "Office PC", isImage: false),
                                                       mode: .capsule, showPlaintextOTP: true, drawerOpen: false).capsule)
        XCTAssertEqual(text.title, "来自 Office PC · 收到 1 项新内容")
        XCTAssertNil(text.detail)
        XCTAssertEqual(text.duration, 1.8)
        let image = try XCTUnwrap(DiscreetFeedback.plan(for: .remoteArrival(device: "Fold", isImage: true),
                                                        mode: .capsule, showPlaintextOTP: false, drawerOpen: false).capsule)
        XCTAssertEqual(image.title, "来自 Fold · 收到新照片")

        // The other modes and an open drawer add no capsule; the drawer is never opened by a plan.
        for mode in [SyncFeedbackMode.breathOnly, .silent] {
            XCTAssertNil(DiscreetFeedback.plan(for: .remoteArrival(device: "Fold", isImage: true), mode: mode,
                                               showPlaintextOTP: false, drawerOpen: false).capsule)
        }
        XCTAssertNil(DiscreetFeedback.plan(for: .remoteArrival(device: "Fold", isImage: false), mode: .capsule,
                                           showPlaintextOTP: false, drawerOpen: true).capsule)
    }

    func testLongDeviceNamesAreShortened() {
        let t = DiscreetFeedback.remoteTitle(device: "Xin's Extremely Long MacBook Pro 16", isImage: false)
        XCTAssertTrue(t.hasPrefix("来自 Xin's Extre…"), t)
        XCTAssertEqual(DiscreetFeedback.shortDeviceName("  "), "其它设备")
    }

    func testOTPCapsuleHidesDigitsByDefault() throws {
        let c = try XCTUnwrap(DiscreetFeedback.plan(for: .otp(code: code, ttl: 60, device: "Fold"), mode: .capsule,
                                                    showPlaintextOTP: false, drawerOpen: false).capsule)
        XCTAssertEqual(c.title, "验证码已就绪 · 60秒后自动清除")
        XCTAssertEqual(c.detail, "来自 Fold · 按 ⌘V 直接粘贴")
        let shown = c.title + (c.detail ?? "")
        XCTAssertFalse(shown.contains(code))
        // Not even a fragment of the code (other than the "60" countdown).
        XCTAssertFalse(shown.contains("4829") || shown.contains("2913"))

        let opted = try XCTUnwrap(DiscreetFeedback.plan(for: .otp(code: code, ttl: 60, device: "Fold"), mode: .capsule,
                                                        showPlaintextOTP: true, drawerOpen: false).capsule)
        XCTAssertTrue(opted.title.contains(code))
        XCTAssertTrue(opted.title.contains("60秒后自动清除"))

        XCTAssertNil(DiscreetFeedback.plan(for: .otp(code: code, ttl: 60, device: "Fold"), mode: .silent,
                                           showPlaintextOTP: true, drawerOpen: false).capsule)
        XCTAssertNil(DiscreetFeedback.plan(for: .otp(code: code, ttl: 60, device: "Fold"), mode: .breathOnly,
                                           showPlaintextOTP: true, drawerOpen: false).capsule)
    }

    func testNoCapsuleEverCarriesContent() {
        // Whatever arrives, capsule copy is built from fixed strings and the
        // device name only.
        let events: [DiscreetEvent] = [
            .localCapture,
            .localTextCapture,
            .remoteArrival(device: "Fold", isImage: false),
            .remoteArrival(device: "Fold", isImage: true),
            .otp(code: code, ttl: 60, device: "Fold"),
        ]
        for e in events {
            for mode in SyncFeedbackMode.allCases {
                let c = DiscreetFeedback.plan(for: e, mode: mode, showPlaintextOTP: false, drawerOpen: false).capsule
                let shown = (c?.title ?? "") + (c?.detail ?? "")
                XCTAssertFalse(shown.contains(code), "\(e) \(mode)")
                XCTAssertFalse(shown.contains("hunter2"), "\(e) \(mode)")
            }
        }
    }

    @MainActor
    func testEphemeralClipsNeverReachTheDrawer() {
        let f = IncomingClipFields(kind: "text", text: "Your code is 771204", device: "Fold", deviceID: "f1",
                                   platform: "android", ephemeral: true)
        XCTAssertEqual(IncomingRouter.route(f, localDeviceID: "m1", localDeviceName: "Mac"), .otp(code: "771204", ttl: 60))
        let junk = IncomingClipFields(kind: "text", text: secretText, device: "Fold", deviceID: "f1", ephemeral: true)
        XCTAssertEqual(IncomingRouter.route(junk, localDeviceID: "m1", localDeviceName: "Mac"), .ignoreEmpty)
        let store = ClipStore(limit: 10)
        store.ingest(decision: IncomingRouter.route(f, localDeviceID: "m1", localDeviceName: "Mac"),
                     sender: ClipSender(name: "Fold", id: "f1", platform: "android"))
        XCTAssertTrue(store.items.isEmpty)
    }

    func testTargetIDWinsOverName() {
        let f = IncomingClipFields(kind: "text", text: "hi", device: "Fold", deviceID: "f1",
                                   targetDevice: "Mac", targetDeviceID: "other-mac")
        XCTAssertEqual(IncomingRouter.route(f, localDeviceID: "m1", localDeviceName: "Mac"), .ignoreNotForMe)
        let byName = IncomingClipFields(kind: "text", text: "hi", device: "Fold", deviceID: "f1", targetDevice: "Mac")
        XCTAssertEqual(IncomingRouter.route(byName, localDeviceID: "m1", localDeviceName: "Mac"), .text("hi"))
    }

    @MainActor
    func testLongTextKeepsFullOriginal() {
        let long = String(repeating: "长文本 line\n", count: 5000)
        let store = ClipStore(limit: 10)
        let item = store.addText(long, sender: ClipSender(name: "Mac"), isRemote: false)
        XCTAssertEqual(item?.text, long)
    }
}

final class TokenStoreTests: XCTestCase {
    var dir: URL!

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("polaclip-token-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
    }

    private func perms(_ url: URL) -> Int {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.posixPermissions] as? Int) ?? -1
    }

    func testSavesTokenAs0600File() {
        TokenStore.save("  abc123  ", directory: dir)
        let file = TokenStore.tokenURL(in: dir)
        XCTAssertEqual(file.lastPathComponent, "token")
        XCTAssertEqual(perms(file), 0o600)
        XCTAssertEqual(perms(dir), 0o700)
        XCTAssertEqual(TokenStore.load(directory: dir, migrateKeychain: false), "abc123")
        TokenStore.save("", directory: dir)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(TokenStore.load(directory: dir, migrateKeychain: false), "")
    }

    func testMigratesLegacyFileAndTightensPermissions() throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let legacy = dir.appendingPathComponent("sync-token")
        try "old-token\n".write(to: legacy, atomically: true, encoding: .utf8)
        XCTAssertEqual(TokenStore.load(directory: dir, migrateKeychain: false), "old-token")
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacy.path))
        XCTAssertEqual(perms(TokenStore.tokenURL(in: dir)), 0o600)

        chmod(TokenStore.tokenURL(in: dir).path, 0o644)
        XCTAssertEqual(TokenStore.load(directory: dir, migrateKeychain: false), "old-token")
        XCTAssertEqual(perms(TokenStore.tokenURL(in: dir)), 0o600)
    }
}

final class PairingFormatTests: XCTestCase {
    @MainActor
    func testLegacyQueryAndSchemes() throws {
        let q = try XCTUnwrap(CrossSync.parsePairing("https://example.com/clipsync/?pair=tok1"))
        XCTAssertEqual(q.hub, "https://example.com/clipsync")
        XCTAssertEqual(q.token, "tok1")
        let frag = try XCTUnwrap(CrossSync.parsePairing("http://192.168.1.9:8766/#pair=tok2"))
        XCTAssertEqual(frag.hub, "http://192.168.1.9:8766")
        XCTAssertEqual(frag.token, "tok2")
        let json = #"{"hub":"http://10.0.0.7:8766","token":"tok3"}"#
        let b64 = try XCTUnwrap(CrossSync.parsePairing("polaclip://" + Data(json.utf8).base64EncodedString()))
        XCTAssertEqual(b64.token, "tok3")
    }
}

/// Talks raw HTTP to the embedded hub, to send what URLSession refuses to
/// (bad Content-Length, a body that never comes) and to read SSE frames.
final class LocalSyncHubHardeningTests: XCTestCase {
    let port: UInt16 = 18767
    let token = "hard-token"
    var hub: LocalSyncHub!

    override func setUp() {
        hub = LocalSyncHub(port: port, token: token)
        XCTAssertTrue(hub.start())
        Thread.sleep(forTimeInterval: 0.2)
    }

    override func tearDown() {
        hub.stop()
        Thread.sleep(forTimeInterval: 0.1)
    }

    /// Opens a socket, sends `request`, reads until `readFor` elapses or the peer closes.
    private func raw(_ request: String, readFor: TimeInterval = 1.0, keep: ((Int32) -> Void)? = nil) -> String {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return "" }
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard ok == 0 else { return "" }
        var tv = timeval(tv_sec: 0, tv_usec: 100_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        let bytes = Array(request.utf8)
        _ = bytes.withUnsafeBytes { send(fd, $0.baseAddress, $0.count, 0) }
        keep?(fd)
        var out = Data()
        let deadline = Date().addingTimeInterval(readFor)
        var buf = [UInt8](repeating: 0, count: 64 * 1024)
        while Date() < deadline {
            let n = recv(fd, &buf, buf.count, 0)
            if n > 0 { out.append(contentsOf: buf[0..<n]) } else if n == 0 { break }
        }
        return String(decoding: out, as: UTF8.self)
    }

    private func post(_ json: [String: Any]) async throws -> Int {
        var req = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/clip")!)
        req.httpMethod = "POST"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: json)
        let (_, resp) = try await URLSession.shared.data(for: req)
        return (resp as? HTTPURLResponse)?.statusCode ?? 0
    }

    func testUnauthenticatedIsRejectedBeforeAnyBody() {
        // Claims 1 MiB but sends none of it: the hub must answer 401 at once
        // instead of waiting to buffer the body.
        let start = Date()
        let resp = raw("POST /api/clip HTTP/1.1\r\nHost: x\r\nContent-Type: application/json\r\nContent-Length: 1048576\r\n\r\n")
        XCTAssertTrue(resp.hasPrefix("HTTP/1.1 401"), resp)
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.5)
        let wrong = raw("POST /api/clip HTTP/1.1\r\nAuthorization: Bearer nope-token\r\nContent-Length: 20000000\r\n\r\n")
        XCTAssertTrue(wrong.hasPrefix("HTTP/1.1 401"), wrong)
    }

    func testContentLengthIsValidated() {
        let auth = "Authorization: Bearer \(token)\r\n"
        for bad in ["-1", "-99999999999", "abc", "+5", "1e3", "99999999999999999999999"] {
            let r = raw("POST /api/clip HTTP/1.1\r\n\(auth)Content-Length: \(bad)\r\n\r\n")
            XCTAssertTrue(r.hasPrefix("HTTP/1.1 400"), "\(bad): \(r)")
        }
        let big = raw("POST /api/clip HTTP/1.1\r\n\(auth)Content-Length: \(16 * 1024 * 1024 + 1)\r\n\r\n")
        XCTAssertTrue(big.hasPrefix("HTTP/1.1 413"), big)
        // Exactly at the limit is allowed (it then waits for the body).
        XCTAssertNotNil(LocalSyncHub.parseContentLength("16777216"))
        XCTAssertEqual(LocalSyncHub.parseContentLength("0"), 0)
        XCTAssertNil(LocalSyncHub.parseContentLength(""))
        let body = #"{"kind":"text","text":"ok"}"#
        let good = raw("POST /api/clip HTTP/1.1\r\n\(auth)Content-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)")
        XCTAssertTrue(good.hasPrefix("HTTP/1.1 200"), good)
    }

    func testTargetDeviceIDRoutesOnlyToThatDevice() async throws {
        let auth = "Authorization: Bearer \(token)\r\n"
        let target = Task.detached { [self] in
            raw("GET /api/events?device=Win&device_id=w1&platform=windows&meta=1 HTTP/1.1\r\n\(auth)\r\n", readFor: 1.6)
        }
        let other = Task.detached { [self] in
            raw("GET /api/events?device=Win&device_id=w2&platform=windows&meta=1 HTTP/1.1\r\n\(auth)\r\n", readFor: 1.6)
        }
        try await Task.sleep(nanoseconds: 400_000_000)
        // Same display name on both, so only the id can tell them apart.
        let code = try await post(["kind": "text", "text": "only-for-w1", "device": "Mac", "device_id": "m1",
                                   "platform": "macos", "target_device_id": "w1", "target_device": "Win"])
        XCTAssertEqual(code, 200)
        let a = await target.value
        let b = await other.value
        XCTAssertTrue(a.contains("only-for-w1"), a)
        XCTAssertFalse(b.contains("only-for-w1"), b)
    }

    func testEphemeralAndOTPNeverEnterHistoryOrRaw() async throws {
        let auth = "Authorization: Bearer \(token)\r\n"
        let listener = Task.detached { [self] in
            raw("GET /api/events?device=Mac2&device_id=m2&platform=macos&meta=1 HTTP/1.1\r\n\(auth)\r\n", readFor: 1.4)
        }
        try await Task.sleep(nanoseconds: 400_000_000)
        _ = try await post(["kind": "otp", "text": "661204", "ephemeral": true, "ttl_seconds": 60,
                            "device": "Fold", "device_id": "f1", "platform": "android"])
        _ = try await post(["kind": "text", "text": "Your code 551203", "ephemeral": true,
                            "device": "Fold", "device_id": "f1", "platform": "android"])
        let live = await listener.value
        XCTAssertTrue(live.contains("661204"), live)          // relayed live
        XCTAssertTrue(live.contains("\"ephemeral\":true"), live)

        let hist = raw("GET /api/history HTTP/1.1\r\n\(auth)\r\n")
        XCTAssertFalse(hist.contains("661204"), hist)
        XCTAssertFalse(hist.contains("551203"), hist)
        for id in 1...2 {
            let r = raw("GET /api/history/\(id)/raw HTTP/1.1\r\n\(auth)\r\n")
            XCTAssertTrue(r.hasPrefix("HTTP/1.1 404"), r)
        }
        // A reconnect with since=0… never replays them either.
        let replay = raw("GET /api/events?device=Mac3&device_id=m3&since=1 HTTP/1.1\r\n\(auth)\r\n", readFor: 0.5)
        XCTAssertFalse(replay.contains("661204"))
    }

    func testRawEndpointCarriesKindAndHash() async throws {
        _ = try await post(["kind": "text", "text": "raw-me", "device": "Mac", "device_id": "m1", "platform": "macos"])
        let r = raw("GET /api/history/1/raw HTTP/1.1\r\nAuthorization: Bearer \(token)\r\n\r\n")
        XCTAssertTrue(r.hasPrefix("HTTP/1.1 200"), r)
        XCTAssertTrue(r.contains("X-Clip-Kind: text"), r)
        XCTAssertTrue(r.contains("X-Clip-Hash: "), r)
        XCTAssertTrue(r.hasSuffix("raw-me"), r)
    }
}
