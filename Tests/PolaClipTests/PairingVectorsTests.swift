import XCTest
@testable import PolaClip

/// The cross-platform pairing vectors (`android/tests/pairing_vectors.tsv`) are
/// the contract every client's `parsePairing` must satisfy; macOS runs the same file.
final class PairingVectorsTests: XCTestCase {
    private struct Vector { let name: String; let input: String; let hub: String; let token: String }

    private func loadVectors() throws -> [Vector] {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let file = root.appendingPathComponent("android/tests/pairing_vectors.tsv")
        let text = try String(contentsOf: file, encoding: .utf8)
        var out: [Vector] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            if line.hasPrefix("#") { continue }
            let cols = line.split(separator: "\t", maxSplits: 3, omittingEmptySubsequences: false).map(String.init)
            guard cols.count >= 3 else { continue }
            out.append(Vector(name: cols[0],
                              input: cols[1].replacingOccurrences(of: "\\n", with: "\n"),
                              hub: cols[2],
                              token: cols.count > 3 ? cols[3] : ""))
        }
        return out
    }

    func testAllSharedPairingVectors() throws {
        let vectors = try loadVectors()
        XCTAssertEqual(vectors.count, 29, "the shared vector file should carry 29 vectors")
        for v in vectors {
            let parsed = CrossSync.parsePairing(v.input)
            let e2ee = RelayCrypto.parsePairingURI(v.input)
            switch v.hub {
            case "NULL":
                XCTAssertNil(parsed, "\(v.name): must be rejected")
                XCTAssertFalse(CrossSync.isE2EEInvite(v.input), "\(v.name): must not be an E2EE invite")
                _ = e2ee
            case "E2EE":
                XCTAssertTrue(CrossSync.isE2EEInvite(v.input), "\(v.name): must be recognised as a relay invite")
                XCTAssertNil(parsed, "\(v.name): a relay invite is not a hub pairing")
            default:
                XCTAssertEqual(parsed?.hub, v.hub, "\(v.name): hub")
                XCTAssertEqual(parsed?.token, v.token, "\(v.name): token")
            }
        }
    }

    func testRejectsNonHttpSchemesAndUserinfo() {
        for hub in ["file:///etc/passwd", "javascript:alert(1)", "ftp://h.example", "ws://h.example:1"] {
            let enc = hub.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? hub
            XCTAssertNil(CrossSync.parsePairing("polaclip://pair?hub=\(enc)&token=abc123"), hub)
            XCTAssertNil(CrossSync.parsePairing("{\"hub\":\"\(hub)\",\"token\":\"abc123\"}"), hub)
        }
        for hub in ["http://user@192.168.1.2:8765", "https://user:pw@hub.example.com", "http://a@b@c"] {
            let enc = hub.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? hub
            XCTAssertNil(CrossSync.parsePairing("polaclip://pair?hub=\(enc)&token=abc123"), hub)
            XCTAssertNil(CrossSync.parsePairing("{\"hub\":\"\(hub)\",\"token\":\"abc123\"}"), hub)
        }
        XCTAssertNotNil(CrossSync.parsePairing("{\"hub\":\"HTTPS://hub.example.com\",\"token\":\"abc123\"}"))
    }
}

/// Inbound dedup is echo-only, and remote secrets land concealed.
@MainActor
final class InboundDedupAndSecretWriteTests: XCTestCase {
    func testRemoteRepeatSendIsNotDroppedButReplayIs() {
        let suite = "polaclip.dedup.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: suite)!
        d.removePersistentDomain(forName: suite)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let sync = CrossSync(defaults: d, tokenDirectory: dir, observeSystem: false)
        var got: [String] = []
        sync.onRemoteText = { (t: String, _: ClipSender) in got.append(t) }
        func clip(_ id: Int, _ text: String) {
            sync.handleSSEEvent(type: "clip",
                                jsonString: #"{"id":\#(id),"kind":"text","text":"\#(text)","device":"Phone","device_id":"p1","platform":"android"}"#,
                                localDevice: sync.deviceName, localDeviceID: sync.deviceID, activeBase: "", authToken: "t")
        }
        clip(1, "same")
        clip(2, "other")
        clip(3, "same")          // A → B → A from another device: a genuine repeat
        clip(3, "same")          // SSE replay of the same clip id: applied once
        XCTAssertEqual(got, ["same", "other", "same"])

    }

    func testRemoteSecretIsWrittenConcealedAndTransient() {
        let pb = NSPasteboard(name: NSPasteboard.Name("polaclip.test.\(UUID().uuidString)"))
        defer { pb.releaseGlobally() }
        AppDelegate.writeRemoteText("sk-proj-abcdefghijklmnopqrstuvwx1234", concealed: true, pasteboard: pb)
        let types = pb.types ?? []
        XCTAssertTrue(types.contains(ClipboardWatcher.concealedType))
        XCTAssertTrue(types.contains(ClipboardWatcher.transientType))
        XCTAssertEqual(pb.string(forType: .string), "sk-proj-abcdefghijklmnopqrstuvwx1234")

        AppDelegate.writeRemoteText("hello", concealed: false, pasteboard: pb)
        XCTAssertFalse((pb.types ?? []).contains(ClipboardWatcher.concealedType))
    }
}
