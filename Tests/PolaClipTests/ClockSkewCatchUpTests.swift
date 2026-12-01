import Foundation
import XCTest
@testable import PolaClip

@MainActor
final class ClockSkewCatchUpTests: XCTestCase {
    private let ownerID = String(repeating: "a", count: 32)
    private let memberID = String(repeating: "b", count: 32)
    private let senderInstance = V3.b64u(V3.random(8))

    private func withGroup(_ body: (CrossSync, V3GroupState) async throws -> Void) async throws {
        let suite = "PolaClipTests.ClockSkewCatchUp.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: dir)
        }
        defaults.set(true, forKey: "sync.enabled")
        let state = V3GroupState(
            roomID: V3.randomHex32(),
            deviceID: memberID,
            deviceSecret: V3.random(32),
            groupSecret: V3.random(32),
            epoch: 4,
            rosterRev: 1,
            roster: [
                .init(deviceID: ownerID, name: "Macmini-24G-Home", platform: "mac", role: "owner"),
                .init(deviceID: memberID, name: "ThisMac", platform: "mac", role: "member"),
            ],
            ownerDeviceID: ownerID,
            relay: "",
            hub: "",
            ownerSecret: nil,
            members: []
        )
        XCTAssertTrue(V3SecureStore.save(state, directory: dir, keychain: false))
        let sync = CrossSync(defaults: defaults, tokenDirectory: dir, observeSystem: false)
        sync.pinboardOverride = Pinboard(vault: nil)
        defer { sync.stop() }
        try await body(sync, state)
    }

    private func makeClipData(
        state: V3GroupState,
        seq: UInt64,
        ts: Int64,
        text: String,
        ephemeral: Bool = false,
        streamID: String? = nil
    ) throws -> Data {
        var env = V3.Envelope(
            roomID: state.roomID,
            keyEpoch: state.epoch,
            senderDeviceID: ownerID,
            instanceID: senderInstance,
            seq: seq,
            ts: ts,
            metaKind: "text",
            ephemeral: ephemeral,
            ttlSeconds: ephemeral ? 60 : 0,
            targetDeviceID: ""
        )
        try env.seal(
            contentKey: state.groupKeys().content,
            nonce: V3.random(12),
            inner: V3.buildInner(kind: ephemeral ? "otp" : "text", mime: nil, raw: Data(text.utf8))
        )
        let raw = env.marshal()
        guard let streamID else { return raw }
        guard var obj = V3.parseObject(raw) else { return raw }
        obj["id"] = streamID
        return try JSONSerialization.data(withJSONObject: obj)
    }

    func testParseStreamID() {
        XCTAssertEqual(CrossSync.parseStreamID("abc123:42")?.boot, "abc123")
        XCTAssertEqual(CrossSync.parseStreamID("abc123:42")?.seq, 42)
        XCTAssertEqual(CrossSync.parseStreamID("boot:0")?.seq, 0)
        XCTAssertNil(CrossSync.parseStreamID(nil))
        XCTAssertNil(CrossSync.parseStreamID(""))
        XCTAssertNil(CrossSync.parseStreamID(":10"))
        XCTAssertNil(CrossSync.parseStreamID("boot:-1"))
        XCTAssertNil(CrossSync.parseStreamID("no-colon"))
    }

    func testCatchUpHistoryOlderThanFiveMinutesDoesNotFalseTriggerClockSkew() async throws {
        try await withGroup { sync, state in
            var received: [String] = []
            sync.onRemoteText = { text, _ in received.append(text) }

            let ep = V3Endpoint(base: "http://127.0.0.1", prefix: "", deviceID: state.deviceID,
                                devKey: V3.random(32), clock: V3ClockBox())
            let now = Int64(Date().timeIntervalSince1970)

            // 1. SSE ready announces latest_id = "bootA:10"
            let readyJSON = "{\"devices\":[],\"latest_id\":\"bootA:10\",\"epoch\":4,\"roster_rev\":1,\"server_ts\":\(now)}"
            let keepOpen = await sync.handleStreamEvent(V3SSEEvent(type: "ready", data: Data(readyJSON.utf8)), endpoint: ep, viaRelay: true)
            XCTAssertTrue(keepOpen)

            // 2. Two 7-minute-old catch-up clips (bootA:9, bootA:10) should be delivered with NO clock-skew notice
            let c1 = try makeClipData(state: state, seq: 1, ts: now - 420, text: "offline clip 1", streamID: "bootA:9")
            let c2 = try makeClipData(state: state, seq: 2, ts: now - 430, text: "offline clip 2", streamID: "bootA:10")
            _ = await sync.handleStreamEvent(V3SSEEvent(type: "clip", data: c1), endpoint: ep, viaRelay: true)
            _ = await sync.handleStreamEvent(V3SSEEvent(type: "clip", data: c2), endpoint: ep, viaRelay: true)

            XCTAssertEqual(received, ["offline clip 1", "offline clip 2"])
            XCTAssertNil(sync.clockSkewNotice)

            // 3. Subsequent LIVE clips (bootA:11, bootA:12) skewed by ~7.5 min MUST still be rejected & trigger notice
            let live1 = try makeClipData(state: state, seq: 3, ts: now - 450, text: "skewed live 1", streamID: "bootA:11")
            let live2 = try makeClipData(state: state, seq: 4, ts: now - 450, text: "skewed live 2", streamID: "bootA:12")
            _ = await sync.handleStreamEvent(V3SSEEvent(type: "clip", data: live1), endpoint: ep, viaRelay: true)
            _ = await sync.handleStreamEvent(V3SSEEvent(type: "clip", data: live2), endpoint: ep, viaRelay: true)

            XCTAssertEqual(received, ["offline clip 1", "offline clip 2"])
            XCTAssertNotNil(sync.clockSkewNotice)
            XCTAssertTrue(sync.clockSkewNotice?.contains("Macmini-24G-Home") == true)
            XCTAssertTrue(sync.clockSkewNotice?.contains("7 分钟") == true)

            // 4. Fresh live clip from the same sender auto-clears the skew notice
            let fresh = try makeClipData(state: state, seq: 5, ts: now, text: "fresh live clip", streamID: "bootA:13")
            _ = await sync.handleStreamEvent(V3SSEEvent(type: "clip", data: fresh), endpoint: ep, viaRelay: true)

            XCTAssertEqual(received, ["offline clip 1", "offline clip 2", "fresh live clip"])
            XCTAssertNil(sync.clockSkewNotice)
        }
    }

    func testFutureAndEphemeralCatchUpStillEnforceFreshness() async throws {
        try await withGroup { sync, state in
            var received: [String] = []
            var receivedOTP: [String] = []
            sync.onRemoteText = { text, _ in received.append(text) }
            sync.onOTP = { code, _, _ in receivedOTP.append(code) }

            let now = Int64(Date().timeIntervalSince1970)
            // Ephemeral OTP 7 min old during catch-up must still be rejected
            let oldOTP = try makeClipData(state: state, seq: 1, ts: now - 420, text: "123456", ephemeral: true)
            sync.receive(oldOTP, via: .e2eeRelay, isCatchUp: true)
            XCTAssertTrue(receivedOTP.isEmpty)

            // Future timestamp (+7 min) even during catch-up must be rejected and trip notice on 2nd failure
            let future = try makeClipData(state: state, seq: 2, ts: now + 420, text: "future clip")
            sync.receive(future, via: .e2eeRelay, isCatchUp: true)
            XCTAssertTrue(received.isEmpty)
            XCTAssertNotNil(sync.clockSkewNotice)
        }
    }
}
