import XCTest
@testable import PolaClip

/// The Swift v3 LAN hub (§9.5, §10.3) over real loopback HTTP: v2 paths gone,
/// §5 HMAC auth, strict schema, DNS-rebinding checks, and §7 pairing in both
/// `lan` and `invite` (slot-token) modes.
final class V3HubTests: XCTestCase {
    let room = V3.randomHex32()
    let owner = V3.randomHex32()
    let member = V3.randomHex32()
    let memberSecret = V3.random(32)
    let groupSecret = V3.random(32)
    var hub: LocalSyncHub!
    var box = V3PairBox()
    var base = ""
    let clock = V3ClockBox()
    var received: [Data] = []
    let lock = NSLock()

    override func setUp() async throws {
        let gk = try V3.groupKeys(roomID: room, groupSecret: groupSecret, epoch: 1)
        let dk = try V3.deviceKeys(roomID: room, deviceID: member, deviceSecret: memberSecret)
        let ctx = LocalSyncHub.Context(roomID: room, selfDeviceID: owner, ownerDeviceID: owner, epoch: 1, rosterRev: 2, groupMac: gk.groupMac,
                                       rosterIDs: [owner, member], lanKeys: [member: dk.lanAuth], ownerAuthLan: V3.random(32))
        box = V3PairBox()
        hub = LocalSyncHub(mode: .ownerHub, port: 0, context: ctx, pairBox: box)
        let ready = expectation(description: "listening")
        hub.onListenerReady = { _ in ready.fulfill() }
        hub.onClip = { [weak self] d, _ in self?.lock.lock(); self?.received.append(d); self?.lock.unlock(); return true }
        XCTAssertTrue(hub.start())
        await fulfillment(of: [ready], timeout: 5)
        base = "http://127.0.0.1:\(hub.port)"
    }

    override func tearDown() async throws { hub.stop() }

    private func raw(_ method: String, _ path: String, headers: [String: String] = [:], body: Data? = nil) async throws -> (Int, Data) {
        var r = URLRequest(url: URL(string: base + path)!)
        r.httpMethod = method
        r.httpBody = body
        for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
        let (d, resp) = try await URLSession.shared.data(for: r)
        return ((resp as! HTTPURLResponse).statusCode, d)
    }

    private var memberEP: V3Endpoint {
        V3Endpoint(base: base, prefix: "", deviceID: member, devKey: try! V3.deviceKeys(roomID: room, deviceID: member, deviceSecret: memberSecret).lanAuth, clock: clock)
    }

    private func envelope(_ text: String, seq: UInt64, epoch: UInt32 = 1, target: String = "", ephemeral: Bool = false) throws -> V3.Envelope {
        var e = V3.Envelope(roomID: room, keyEpoch: epoch, senderDeviceID: member, instanceID: V3.b64u(V3.random(8)), seq: seq, ts: clock.now(),
                            metaKind: "text", ephemeral: ephemeral, ttlSeconds: ephemeral ? 60 : 0, targetDeviceID: target)
        try e.seal(contentKey: V3.groupKeys(roomID: room, groupSecret: groupSecret, epoch: 1).content, nonce: V3.random(12),
                   inner: V3.buildInner(kind: "text", mime: nil, raw: Data(text.utf8)))
        return e
    }

    func testHealthAndRemovedV2Surface() async throws {
        let (st, d) = try await raw("GET", "/api/health")
        XCTAssertEqual(st, 200)
        XCTAssertEqual(V3.int(V3.parseObject(d)?["protocol"]), 3)
        XCTAssertNotNil(V3.parseObject(d)?["limits"])
        do { let got = try await raw("GET", "/").0; XCTAssertEqual(got, 404, "no embedded web page (D7)") }
        do { let got = try await raw("POST", "/api/pair/exchange", headers: ["Content-Type": "application/json"], body: Data("{\"pin\":\"123456\"}".utf8)).0; XCTAssertEqual(got, 404) }
        do { let got = try await raw("GET", "/api/devices?token=abc").0; XCTAssertEqual(got, 401) }
        do { let got = try await raw("GET", "/api/devices", headers: ["Authorization": "Bearer abc"]).0; XCTAssertEqual(got, 401) }
        do { let got = try await raw("GET", "/api/devices", headers: ["X-Token": "abc"]).0; XCTAssertEqual(got, 401) }
        for p in ["/api/devices/role", "/api/owner/rotate", "/api/registry"] {
            do { let got = try await raw("GET", p).0; XCTAssertEqual(got, 404, p) }
        }
        do { let got = try await raw("GET", "/api/health", headers: ["Host": "evil.example.com"]).0; XCTAssertEqual(got, 421) }
        do { let got = try await raw("GET", "/api/health", headers: ["Origin": "https://evil.example.com"]).0; XCTAssertEqual(got, 403) }
        do { let got = try await raw("POST", "/api/clip", headers: ["Content-Type": "text/plain"], body: Data("hi".utf8)).0; XCTAssertEqual(got, 422) }
        let closed = try await raw("POST", "/api/pair/commit", headers: ["Content-Type": "application/json"], body: Data("{}".utf8)).0
        XCTAssertEqual(closed, 404, "pairing closed by default (§7.1)")
    }

    func testSignedClipRulesAndHistory() async throws {
        let ep = memberEP
        let devs = try await ep.call("GET", "devices")
        XCTAssertEqual(devs.status, 200)
        // unknown device / bad signature → 401
        let stranger = V3Endpoint(base: base, prefix: "", deviceID: V3.randomHex32(), devKey: V3.random(32), clock: clock)
        do { let got = try await stranger.call("GET", "devices").status; XCTAssertEqual(got, 401) }
        let forged = V3Endpoint(base: base, prefix: "", deviceID: member, devKey: V3.random(32), clock: clock)
        do { let got = try await forged.call("GET", "devices").status; XCTAssertEqual(got, 401) }

        let ok = try await ep.call("POST", "clip", body: try envelope("hello", seq: 1).marshal())
        XCTAssertEqual(ok.status, 200)
        var o = try XCTUnwrap(V3.parseObject(try envelope("x", seq: 2).marshal())); o["dedup_tag"] = "t"
        let unk = try await ep.call("POST", "clip", body: try JSONSerialization.data(withJSONObject: o))
        XCTAssertEqual(unk.status, 400); XCTAssertEqual(unk.error, "unknown_field")
        o = try XCTUnwrap(V3.parseObject(try envelope("x", seq: 3).marshal())); o["kind"] = "text"
        do { let got = try await ep.call("POST", "clip", body: try JSONSerialization.data(withJSONObject: o)).status; XCTAssertEqual(got, 422) }
        let stale = try await ep.call("POST", "clip", body: try envelope("old", seq: 4, epoch: 2).marshal())
        XCTAssertEqual(stale.status, 409); XCTAssertEqual(stale.error, "stale_epoch")
        _ = try await ep.call("POST", "clip", body: try envelope("secret", seq: 5, target: owner).marshal())
        _ = try await ep.call("POST", "clip", body: try envelope("otp", seq: 6, ephemeral: true).marshal())
        let hist = try await ep.call("GET", "history")
        let items = hist.json?["items"] as? [Any] ?? []
        XCTAssertEqual(items.count, 1, "targeted and ephemeral envelopes never enter history (§4.5)")
        let n = lock.withLock { received.count }
        XCTAssertEqual(n, 3, "owner got the broadcast, the targeted and the ephemeral clip")
        // revoked device → 403 forever
        hub.revoke(deviceID: member, reason: "kicked")
        var ctx = LocalSyncHub.Context(roomID: room, selfDeviceID: owner, ownerDeviceID: owner, epoch: 2, rosterRev: 3,
                                       groupMac: V3.random(32), rosterIDs: [owner])
        ctx.revoked = [member]
        hub.update(context: ctx)
        try await Task.sleep(nanoseconds: 100_000_000)
        let rv = try await ep.call("GET", "devices")
        XCTAssertEqual(rv.status, 403); XCTAssertEqual(rv.error, "revoked")
    }

    func testLanHelloProof() async throws {
        let n = V3.b64u(V3.random(16))
        let (st, d) = try await raw("GET", "/api/lan/hello?n=\(n)")
        XCTAssertEqual(st, 200)
        let gm = try V3.groupKeys(roomID: room, groupSecret: groupSecret, epoch: 1).groupMac
        XCTAssertEqual(V3.parseObject(d)?["proof"] as? String, V3.lanHelloProof(groupMac: gm, roomID: room, deviceID: owner, n: n))
        let ok = await CrossSync.hello(url: base, groupMac: gm, roomID: room, peerID: owner)
        XCTAssertTrue(ok)
    }

    /// §7.3 end to end against the hub: lan mode and invite (slot token) mode.
    func testPairingOnHubBothModes() async throws {
        let invite = V3.random(32), sid = V3.b64u(V3.random(16))
        box.open(V3PairWindow(inviteToken: invite), sid: sid)
        let session = URLSession.shared

        // invite without / with wrong slot token → 404, no quota (N2)
        let bad = V3Joiner(name: "Pixel", platform: "android", mode: "invite", inviteToken: invite)
        let noSlot = await bad.start(.init(pairBase: "\(base)/api/pair/\(sid)", slotToken: nil, session: session))
        guard case .failure(.notFound) = noSlot else { return XCTFail("missing slot token must be 404") }
        let wrong = await bad.start(.init(pairBase: "\(base)/api/pair/\(sid)", slotToken: V3.random(32), session: session))
        guard case .failure(.notFound) = wrong else { return XCTFail("wrong slot token must be 404") }
        XCTAssertEqual(box.read { $0?.commits["invite"] }, 0)
        // lan with a slot token → 400
        let (st, _) = try await raw("POST", "/api/pair/commit", headers: ["Content-Type": "application/json", "X-Pola-Slot-Token": V3.b64u(V3.slotToken(inviteToken: invite))],
                                    body: Data("{}".utf8))
        XCTAssertEqual(st, 400)

        // a LAN-mode session is verified, then an invite session; SAS candidates are invite-only (N3)
        let lanJ = V3Joiner(name: "Neighbour", mode: "lan", inviteToken: nil)
        guard case .success(let (lanSAS, _)) = await lanJ.start(.init(pairBase: "\(base)/api/pair", slotToken: nil, session: session)) else {
            return XCTFail("lan commit/reveal")
        }
        let j = V3Joiner(name: "Pixel", platform: "android", mode: "invite", inviteToken: invite)
        guard case .success(let (sas, wait)) = await j.start(.init(pairBase: "\(base)/api/pair/\(sid)", slotToken: V3.slotToken(inviteToken: invite), session: session)) else {
            return XCTFail("invite commit/reveal")
        }
        let waiter = Task { await wait() }
        var w = box.read { $0! }
        XCTAssertEqual(w.pendingNames.count, 2)
        if lanSAS != sas {
            let miss = box.with { $0!.enterSAS(lanSAS, now: Date()) }
            XCTAssertNil(miss.matched, "lan session is not a candidate while an invite session exists")
            XCTAssertEqual(miss.remaining, 2)
        }
        let hit = box.with { $0!.enterSAS(V3.formatSAS(sas), now: Date()) }
        let id = try XCTUnwrap(hit.matched)
        w = box.read { $0! }
        XCTAssertFalse(w.isOpen, "one success closes the window")
        let grant = V3.Grant(roomID: room, relay: "", hub: base, deviceID: V3.randomHex32(), deviceSecret: V3.random(32), keyEpoch: 1, rosterRev: 3,
                             groupSecret: groupSecret, roster: [V3.RosterEntry(deviceID: owner, name: "Owner Mac", platform: "macos", role: "owner")],
                             ownerDeviceID: owner, issuedAt: clock.now())
        var g2 = grant
        g2.roster.append(V3.RosterEntry(deviceID: grant.deviceID, name: "Pixel", platform: "android", role: "member"))
        box.with { try? $0!.attachGrant(sessionID: id, grant: g2) }
        let outcome = await waiter.value
        XCTAssertEqual(outcome, .granted(g2))
        // after the window closed, further commits are 404
        let late = await V3Joiner(name: "Late", mode: "lan", inviteToken: nil).start(.init(pairBase: "\(base)/api/pair", slotToken: nil, session: session))
        guard case .failure(.notFound) = late else { return XCTFail("closed window must be 404") }
    }

    func testSecretFileIs0600AndStoreRoundTrips() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("polaclip-v3-store-\(UUID().uuidString.prefix(6))")
        defer { try? FileManager.default.removeItem(at: dir) }
        let g = V3GroupState(roomID: room, deviceID: member, deviceSecret: memberSecret, groupSecret: groupSecret, epoch: 1, rosterRev: 2,
                             roster: [], ownerDeviceID: owner, relay: "", hub: base)
        XCTAssertTrue(V3SecureStore.save(g, directory: dir, keychain: false))
        let attrs = try FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent(V3SecureStore.fileName).path)
        XCTAssertEqual((attrs[.posixPermissions] as? Int).map { $0 & 0o777 }, 0o600)
        XCTAssertEqual(V3SecureStore.load(directory: dir, keychain: false), g)
        V3SecureStore.wipe(directory: dir, keychain: false)
        XCTAssertNil(V3SecureStore.load(directory: dir, keychain: false))
    }
}

/// LAN-only group (no relay): invite pairing over the owner hub (`via=lan`),
/// clips both ways through the hub / inbox, kick + epoch rotation.
@MainActor
final class V3LanOnlyGroupTests: XCTestCase {
    private var syncs: [CrossSync] = []
    private var dirs: [URL] = []

    override func tearDown() async throws {
        for s in syncs { s.stop() }
        for d in dirs { try? FileManager.default.removeItem(at: d) }
    }

    private func make(_ name: String) -> CrossSync {
        let suite = "polaclip-v3-lan-\(UUID().uuidString)"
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

    func testLanOnlyGroupPairSyncKick() async throws {
        guard CrossSync.detectLANIP() != nil else { throw XCTSkip("no LAN IPv4 on this host") }
        let owner = make("Owner Mac"), member = make("Member Mac")
        let created = await owner.createGroup(relay: "")
        XCTAssertEqual(created, .ok)
        try await until("hub up") { !owner.lanListenURL.isEmpty }
        XCTAssertEqual(owner.relayStatusLine, RelayConfig.missingRelayNotice)
        await owner.openPairingWindow()
        guard case .v3(let uri) = CrossSync.checkPairingLink(owner.pairingWindow.inviteURI) else { return XCTFail("no via=lan invite") }
        XCTAssertEqual(uri.via, .lan)
        member.join(.uri(uri))
        try await until("SAS") { member.joinerSAS != nil }
        let ok = await owner.enterSAS(member.joinerSAS!)
        XCTAssertTrue(ok)
        // §7.3: a matching SAS awaits the owner's allow/deny decision.
        XCTAssertNotNil(owner.pairingWindow.sasConfirm)
        XCTAssertNil(member.group, "matched SAS must not enroll by itself")
        let allowed = await owner.confirmSASMatch(true)
        XCTAssertTrue(allowed)
        try await until("joined") { member.group != nil }
        XCTAssertEqual(member.group?.relay, "")
        XCTAssertEqual(member.group?.hub, owner.lanListenURL)
        try await until("member on hub") { member.state == .connected && owner.onlineDevices.contains { $0.deviceID == member.deviceID } }

        var atOwner: [String] = [], atMember: [String] = []
        owner.onRemoteText = { t, _ in atOwner.append(t) }
        member.onRemoteText = { t, _ in atMember.append(t) }
        _ = await member.send(kind: "text", mime: nil, raw: Data("to owner".utf8), target: nil)
        try await until("owner got it") { atOwner == ["to owner"] }
        _ = await owner.send(kind: "text", mime: nil, raw: Data("to member".utf8), target: nil)
        try await until("member got it") { atMember == ["to member"] }

        let kicked = await owner.kick(deviceID: member.deviceID)
        XCTAssertTrue(kicked)
        XCTAssertEqual(owner.group?.epoch, 2)
        try await until("member wiped by hub revoked event") { member.group == nil }
    }

    /// §7.3 / audit #11: the owner must be able to DENY a matched SAS; the
    /// joiner then gets `denied` and no grant is ever sealed.
    func testSASMatchDenyRefusesJoin() async throws {
        guard CrossSync.detectLANIP() != nil else { throw XCTSkip("no LAN IPv4 on this host") }
        let owner = make("Owner Mac"), member = make("Member Mac")
        let created = await owner.createGroup(relay: "")
        XCTAssertEqual(created, .ok)
        try await until("hub up", timeout: 20) { !owner.lanListenURL.isEmpty }
        await owner.openPairingWindow()
        guard case .v3(let uri) = CrossSync.checkPairingLink(owner.pairingWindow.inviteURI) else { return XCTFail("no invite") }
        member.join(.uri(uri))
        try await until("SAS") { member.joinerSAS != nil }
        let ok = await owner.enterSAS(member.joinerSAS!)
        XCTAssertTrue(ok)
        XCTAssertNotNil(owner.pairingWindow.sasConfirm)
        XCTAssertNil(member.group, "no grant before the owner decides")
        let denied = await owner.confirmSASMatch(false)
        XCTAssertFalse(denied)
        XCTAssertNil(owner.pairingWindow.sasConfirm)
        XCTAssertNil(member.group)
        try await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertNil(member.group, "a denied session never receives the grant")
    }
}
