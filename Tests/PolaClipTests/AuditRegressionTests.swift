import Network
import XCTest
@testable import PolaClip

/// Fable release-audit regression coverage:
///   #1  relay `revoked` verdicts (owner ignores non-`closed`, member self-only)
///   #2  LocalSyncHub validates headers/ts/nonce/device BEFORE the body
///   #7  bounded server-ts offset, bounded SSE lines / HTTP bodies
///   #8  persist failure → kick reports failure
///   #9  hub.revoke runs before hub.update on kick
/// (#11 is covered by V3LanOnlyGroupTests.testSASMatchDenyRefusesJoin and the
///  interop pairing flow, which now go through confirmSASMatch.)
@MainActor
final class AuditRegressionTests: XCTestCase {
    private var dirs: [URL] = []
    private var syncs: [CrossSync] = []

    override func tearDown() {
        for s in syncs { s.stop() }
        for d in dirs { try? FileManager.default.removeItem(at: d) }
        super.tearDown()
    }

    private func make(_ name: String) -> CrossSync {
        let suite = "polaclip-audit-\(UUID().uuidString)"
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        dirs.append(dir)
        let s = CrossSync(defaults: UserDefaults(suiteName: suite)!, tokenDirectory: dir, observeSystem: false)
        s.deviceName = name
        syncs.append(s)
        return s
    }

    private func until(_ what: String, timeout: TimeInterval = 12, _ cond: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !cond() {
            if Date() > deadline { XCTFail("timed out: \(what)"); throw XCTSkip(what) }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    /// Pairs owner + member over the owner hub and returns both joined.
    private func pairedLANGroup() async throws -> (CrossSync, CrossSync) {
        let owner = make("Owner Mac"), member = make("Member Mac")
        let created = await owner.createGroup(relay: "")
        XCTAssertEqual(created, .ok)
        try await until("hub up", timeout: 20) { !owner.lanListenURL.isEmpty }
        await owner.openPairingWindow()
        guard case .v3(let uri) = CrossSync.checkPairingLink(owner.pairingWindow.inviteURI) else {
            throw XCTSkip("no invite")
        }
        member.join(.uri(uri))
        try await until("SAS") { member.joinerSAS != nil }
        _ = await owner.enterSAS(member.joinerSAS!)
        _ = await owner.confirmSASMatch(true)
        try await until("joined") { member.group != nil }
        try await until("member online") {
            owner.onlineDevices.contains { $0.deviceID == member.deviceID }
        }
        return (owner, member)
    }

    func testImageEnvelopeReplay() async throws {
        let (owner, member) = try await pairedLANGroup()
        owner.syncImages = true
        var received: [Data] = []
        owner.onRemoteImage = { data, _ in received.append(data) }
        let raw = Data([0x89, 0x50, 0x4e, 0x47])
        let envelope = try member.makeEnvelope(kind: "image", mime: "image/png", raw: raw, target: owner.deviceID)
        owner.receive(envelope.marshal(), via: .lanDirect)
        owner.receive(envelope.marshal(), via: .e2eeRelay, isCatchUp: true)
        XCTAssertEqual(received, [raw])
    }

    // MARK: #1 — revoked verdicts

    func testRevokedVerdictMatrix() {
        XCTAssertEqual(CrossSync.revokedVerdict(isOwner: true, reason: "closed", deviceID: "aa", selfID: "bb"), .roomClosed)
        XCTAssertEqual(CrossSync.revokedVerdict(isOwner: false, reason: "closed", deviceID: nil, selfID: "bb"), .wipeSelf(reason: "closed"))
        // The owner is the authority: a relay-claimed kick/leave is ignored.
        XCTAssertEqual(CrossSync.revokedVerdict(isOwner: true, reason: "kicked", deviceID: "bb", selfID: "bb"), .ignore)
        XCTAssertEqual(CrossSync.revokedVerdict(isOwner: true, reason: "left", deviceID: nil, selfID: "bb"), .ignore)
        // A member wipes only when the event names THIS device.
        XCTAssertEqual(CrossSync.revokedVerdict(isOwner: false, reason: "kicked", deviceID: "bb", selfID: "bb"), .wipeSelf(reason: "kicked"))
        XCTAssertEqual(CrossSync.revokedVerdict(isOwner: false, reason: "left", deviceID: "bb", selfID: "bb"), .wipeSelf(reason: "left"))
        XCTAssertEqual(CrossSync.revokedVerdict(isOwner: false, reason: "kicked", deviceID: "aa", selfID: "bb"), .ignore)
        XCTAssertEqual(CrossSync.revokedVerdict(isOwner: false, reason: "kicked", deviceID: nil, selfID: "bb"), .ignore)
    }

    // MARK: #7 — bounded clock offset, bounded SSE lines

    func testServerClockOffsetIsClampedToOneWeek() {
        var c = V3Clock()
        let now = Date()
        c.update(serverTs: Int64(now.timeIntervalSince1970) + 30 * 86_400, sent: now, received: now)
        XCTAssertEqual(c.offset, V3Clock.maxOffset)
        c.update(serverTs: Int64(now.timeIntervalSince1970) - 30 * 86_400, sent: now, received: now)
        XCTAssertEqual(c.offset, -V3Clock.maxOffset)
        c.update(serverTs: Int64(now.timeIntervalSince1970) + 42, sent: now, received: now)
        XCTAssertLessThanOrEqual(abs(c.offset - 42), 1, "midpoint rounding may shave a second")
    }

    func testSSELineCapRejectsUnboundedLines() throws {
        var pump = V3HTTP.LinePump()
        for _ in 0..<V3HTTP.maxSSELineBytes { XCTAssertNil(try pump.feed(0x41)) }
        XCTAssertThrowsError(try pump.feed(0x41), "a line beyond the cap must fail")
        // A sane line still parses.
        pump = V3HTTP.LinePump()
        for b in Data("data: hello".utf8) { XCTAssertNil(try pump.feed(b)) }
        XCTAssertEqual(try pump.feed(0x0A), "data: hello")
    }

    func testResponseCapsAreProtocolSized() {
        XCTAssertEqual(V3HTTP.maxResponseBytes, V3.maxBody + 4096)
        XCTAssertEqual(V3HTTP.maxSSELineBytes, V3.maxBody + 4096)
    }

    // MARK: #2 — hub answers 401 before the body bytes arrive

    /// Sends a complete request HEAD (with Content-Length but NO body) over a
    /// raw socket. If the hub validated auth after reading the body it would
    /// keep waiting; a 401 arriving proves §5.2 steps ran pre-body.
    func testHubRejectsBadAuthBeforeReadingBody() async throws {
        let gk = try V3.groupKeys(roomID: V3.randomHex32(), groupSecret: V3.random(32), epoch: 1)
        let ctx = LocalSyncHub.Context(roomID: V3.randomHex32(), selfDeviceID: V3.randomHex32(), ownerDeviceID: V3.randomHex32(),
                                       epoch: 1, rosterRev: 1, groupMac: gk.groupMac, rosterIDs: [], lanKeys: [:])
        let hub = LocalSyncHub(mode: .ownerHub, port: 0, context: ctx, pairBox: V3PairBox())
        let ready = expectation(description: "listening")
        hub.onListenerReady = { _ in ready.fulfill() }
        XCTAssertTrue(hub.start())
        await fulfillment(of: [ready], timeout: 5)
        defer { hub.stop() }

        let gotReply = expectation(description: "pre-body reply")
        var statusLine = ""
        let conn = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: hub.port)!, using: .tcp)
        conn.stateUpdateHandler = { st in
            if case .ready = st {
                // A known authenticated route, forged headers, declared body
                // that is deliberately NEVER sent.
                let head = "POST /api/devices/kick HTTP/1.1\r\nHost: 127.0.0.1\r\n"
                    + "Content-Type: application/json\r\nContent-Length: 4000\r\n"
                    + "X-Pola-Ver: 3\r\nX-Pola-Device: deadbeefdeadbeefdeadbeefdeadbeef\r\n"
                    + "X-Pola-Ts: 1\r\nX-Pola-Nonce: AAAA\r\nX-Pola-Sig: AAAA\r\n\r\n"
                conn.send(content: Data(head.utf8), completion: .idempotent)
                conn.receive(minimumIncompleteLength: 1, maximumLength: 8192) { d, _, _, _ in
                    statusLine = d.map { String(decoding: $0, as: UTF8.self) } ?? ""
                    gotReply.fulfill()
                    conn.cancel()
                }
            }
        }
        conn.start(queue: .global(qos: .userInitiated))
        await fulfillment(of: [gotReply], timeout: 4)
        XCTAssertTrue(statusLine.hasPrefix("HTTP/1.1 401"), "expected a 401 without any body byte, got: \(statusLine)")
    }

    // MARK: #8 — persist failure refuses a successful kick

    func testPersistFailureFailsKick() async throws {
        guard CrossSync.detectLANIP() != nil else { throw XCTSkip("no LAN IPv4 on this host") }
        let (owner, member) = try await pairedLANGroup()
        // Sabotage the token store: replace the directory with a plain file.
        try FileManager.default.removeItem(at: owner.tokenDirectory)
        try Data("not a directory".utf8).write(to: owner.tokenDirectory)
        let kicked = await owner.kick(deviceID: member.deviceID)
        XCTAssertFalse(kicked, "a kick that cannot persist must not report success")
    }

    // MARK: PinSync v1 transport — dedicated pin path over the v3 envelope

    /// Two in-memory pinboards attached to a paired LAN group; edits must
    /// arrive via digest/delta — never through the clipboard path.
    func testPinSyncCommonScopeFlowsBetweenPeers() async throws {
        guard CrossSync.detectLANIP() != nil else { throw XCTSkip("no LAN IPv4 on this host") }
        let (owner, member) = try await pairedLANGroup()
        let op = Pinboard(vault: nil), mp = Pinboard(vault: nil)
        owner.pinboardOverride = op; member.pinboardOverride = mp
        op.onLocalChange = { owner.pinLocalEdit() }
        mp.onLocalChange = { member.pinLocalEdit() }
        // §18.2: PinSync frames must never surface as clipboard text.
        var clipboardTexts: [String] = []
        member.onRemoteText = { t, _ in clipboardTexts.append(t) }
        owner.onRemoteText = { t, _ in clipboardTexts.append(t) }

        op.pin(text: "shared note", title: "便签", group: Pinboard.commonGroupName)
        try await until("member got pin") { mp.items.contains { $0.text == "shared note" } }
        XCTAssertEqual(mp.items.first { $0.text == "shared note" }?.title, "便签")
        XCTAssertTrue(clipboardTexts.isEmpty, "pin frames must not reach the clipboard path")

        mp.pin(text: "from member", title: "m", group: Pinboard.commonGroupName)
        try await until("owner got pin") { op.items.contains { $0.text == "from member" } }

        // Deletions propagate as tombstones.
        let victim = try XCTUnwrap(mp.items.first { $0.text == "shared note" })
        mp.remove(victim.id)
        try await until("delete arrived") { !op.items.contains { $0.text == "shared note" } }

        // Scope "k" never leaks to a device with secret sync off (member default).
        op.pin(text: "ghp_" + String(repeating: "a1B2", count: 9), title: "tok", group: Pinboard.secretGroupName)
        try await Task.sleep(nanoseconds: 2_000_000_000)
        XCTAssertFalse(mp.items.contains { $0.text.hasPrefix("ghp_") })
    }

    /// The pin gate: a bulk-delete lands behind 应用 / 忽略并恢复.
    func testPinGateHoldsBulkDeletes() async throws {
        let by = String(repeating: "a", count: 32)   // writer ids are hex32
        var live: [PinSyncCore.Item] = []
        for n in 0..<8 {
            var r = PinSyncCore.Item()
            r.id = UUID().uuidString.lowercased(); r.rev = 10; r.by = by
            r.gid = PinSyncCore.groupCommon; r.title = "t\(n)"; r.text = "x\(n)"; r.cat = 5; r.ord = Int64(n)
            live.append(r)
        }
        var incoming = PinSyncCore.State()
        for (n, r) in live.enumerated() {
            // Valid tombstones are BARE: id/rev/by/del only (§18.3).
            var t = PinSyncCore.Item()
            t.id = r.id; t.rev = 20; t.by = r.by; t.del = true
            if n < 6 { incoming.i.append(t) } else { incoming.i.append(r) }
        }
        let res = PinSyncCore.applyBatch(local: PinSyncCore.State(i: live), incoming, nowMS: 100, kEnabled: true)
        XCTAssertTrue(res.triggered, "≥5 deletions ≥25%% must trip the gate")
        XCTAssertEqual(res.quarantined.count, 6)
        XCTAssertEqual(res.state.i.filter { !$0.del }.count, 8, "gated deletes are restored")
    }

    // MARK: #9 — kicked device is revoked before the roster update

    func testKickRevokesBeforeContextUpdate() async throws {
        guard CrossSync.detectLANIP() != nil else { throw XCTSkip("no LAN IPv4 on this host") }
        let (owner, member) = try await pairedLANGroup()
        let kicked = await owner.kick(deviceID: member.deviceID)
        XCTAssertTrue(kicked)
        let ops = owner.testHubOps
        XCTAssertGreaterThanOrEqual(ops.count, 2)
        XCTAssertEqual(Array(ops.suffix(2)), ["revoke", "update"], "revoke must precede update so the kick lands")
        try await until("member wiped") { member.group == nil }
    }
}
