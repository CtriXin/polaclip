import XCTest
@testable import PolaClip

final class PairingTests: XCTestCase {
    @MainActor
    func testParsesAllPairingFormats() throws {
        let p1 = try XCTUnwrap(CrossSync.parsePairing("polaclip://pair?hub=http%3A%2F%2F100.64.0.2%3A8766&token=abc123"))
        XCTAssertEqual(p1.hub, "http://100.64.0.2:8766")
        XCTAssertEqual(p1.token, "abc123")

        let json = #"{"hub":"http://192.168.1.5:8765","token":"tok"}"#
        let legacy = "clipsync://" + Data(json.utf8).base64EncodedString()
        let p2 = try XCTUnwrap(CrossSync.parsePairing(legacy))
        XCTAssertEqual(p2.hub, "http://192.168.1.5:8765")

        let p3 = try XCTUnwrap(CrossSync.parsePairing("http://10.0.0.3:8766/#pair=xyz"))
        XCTAssertEqual(p3.hub, "http://10.0.0.3:8766")
        XCTAssertEqual(p3.token, "xyz")

        XCTAssertNil(CrossSync.parsePairing("hello"))
    }

    func testPushPayloadCarriesTargetOnlyWhenTargeted() throws {
        let dev = CrossSync.RemoteDevice(deviceID: "win-1", name: "Office PC", platform: "windows", connected_at: nil)
        let targeted = CrossSync.makePayload(.init(kind: "text", raw: Data("hi".utf8), target: dev), device: "Mac", deviceID: "mac-1")
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(targeted)) as? [String: Any])
        XCTAssertEqual(obj["target_device_id"] as? String, "win-1")
        XCTAssertEqual(obj["target_device"] as? String, "Office PC")
        XCTAssertEqual(obj["platform"] as? String, "macos")

        let broadcast = CrossSync.makePayload(.init(kind: "text", raw: Data("hi".utf8), target: nil), device: "Mac", deviceID: "mac-1")
        let obj2 = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(broadcast)) as? [String: Any])
        XCTAssertNil(obj2["target_device_id"])   // v1 hubs see exactly the v2 shape
    }
}

/// Runs the embedded hub on a spare port and checks the PolaClip additions.
final class LocalSyncHubTests: XCTestCase {
    let port: UInt16 = 18766
    let token = "test-token"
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

    private func request(_ path: String, method: String = "GET", json: [String: Any]? = nil, auth: Bool = true) async throws -> (Int, Data) {
        var req = URLRequest(url: URL(string: "http://127.0.0.1:\(port)\(path)")!)
        req.httpMethod = method
        if auth { req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let json {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: json)
        }
        let (data, resp) = try await URLSession.shared.data(for: req)
        return ((resp as? HTTPURLResponse)?.statusCode ?? 0, data)
    }

    func testHealthAdvertisesFeaturesAndAuthIsRequired() async throws {
        let (code, data) = try await request("/api/health", auth: false)
        XCTAssertEqual(code, 200)
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(obj["features"] as? [String], ["target_device", "otp", "meta", "ephemeral", "kick", "pair_pin"])
        let (denied, _) = try await request("/api/history", auth: false)
        XCTAssertEqual(denied, 401)
    }

    func testOTPAndTargetedClipsStayOutOfSharedHistory() async throws {
        _ = try await request("/api/clip", method: "POST",
                              json: ["kind": "text", "text": "shared", "device": "Mac", "device_id": "m1", "platform": "macos"])
        _ = try await request("/api/clip", method: "POST",
                              json: ["kind": "otp", "text": "482913", "ttl_seconds": 60, "device": "Fold", "device_id": "f1", "platform": "android"])
        _ = try await request("/api/clip", method: "POST",
                              json: ["kind": "text", "text": "just for win", "device": "Mac", "device_id": "m1",
                                     "platform": "macos", "target_device_id": "w1"])
        let (code, data) = try await request("/api/history")
        XCTAssertEqual(code, 200)
        let list = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        XCTAssertEqual(list.compactMap { $0["text"] as? String }, ["shared"])
    }
}
