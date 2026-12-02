import Foundation

/// Gate 2: real iOS `ios/Shared` (`V3SyncEngine`, the code the app ships) ↔
/// Go `polaclip-relay` v3, spawned on a free loopback port. A test-only
/// desktop owner (`V3TestOwner`) creates the room; the iOS engine joins with
/// ECDH + the 6-digit SAS, exchanges E2EE text / image / OTP, survives an
/// atomic kick + epoch rotation with offline mailbox catch-up, uses the LAN
/// fast path, and hits the `public` profile 429 quota without retrying.
@MainActor
final class V3RelayInteropTests {
    let s = Suite("V3RelayInteropTests")
    let relayBinary: String
    private var relays: [Process] = []
    private var servers: [TestHTTPServer] = []
    private var engines: [V3SyncEngine] = []
    private var owners: [V3TestOwner] = []
    private let tmp: URL

    init(relayBinary: String) {
        self.relayBinary = relayBinary
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("polaclip-ios-v3-\(UUID().uuidString.prefix(8))")
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    // MARK: Relay process

    static func freePort() -> Int {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_port = 0
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, len) } }
        _ = withUnsafeMutablePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) } }
        return Int(UInt16(bigEndian: addr.sin_port))
    }

    /// Starts the relay; returns (base URL, admin token b64u or nil, process).
    private func startRelay(profile: String) async throws -> (String, String?, Process) {
        let port = Self.freePort()
        var args = ["-listen", "127.0.0.1:\(port)", "-profile", profile, "-state-file", tmp.appendingPathComponent("state-\(port).json").path]
        var admin: String?
        if profile == "private" {
            let tok = V3.b64u(V3.random(32))
            let f = tmp.appendingPathComponent("admin-\(port).token")
            FileManager.default.createFile(atPath: f.path, contents: Data(tok.utf8), attributes: [.posixPermissions: 0o600])
            args += ["-admin-token-file", f.path]
            admin = tok
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: relayBinary)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        relays.append(p)
        let base = "http://127.0.0.1:\(port)"
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            if let o = try? await V3Endpoint.health(base: base, clock: nil, timeout: 1), V3.int(o["protocol"]) == 3 { return (base, admin, p) }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        throw TestTimeout(what: "relay start")
    }

    private func makeEngine(_ name: String, store: V3MemoryStore = V3MemoryStore(), defaults: UserDefaults? = nil) -> V3SyncEngine {
        let suite = "polaclip-ios-v3-\(UUID().uuidString)"
        let d = defaults ?? UserDefaults(suiteName: suite)!
        let e = V3SyncEngine(store: store, defaults: d, deviceName: name)
        engines.append(e)
        return e
    }

    private func makeOwner(relay: String, admin: String?) async throws -> V3TestOwner {
        let o = V3TestOwner(relay: relay)
        owners.append(o)
        let r = try await o.createRoom(adminToken: admin)
        s.eq(r.status, 201, "room/init → 201")
        o.connect()
        try await until("owner SSE ready") { o.connected }
        return o
    }

    /// Owner opens the window; iOS takes the invite through the §8.2 intake, shows the SAS; the owner types it.
    private func pair(_ owner: V3TestOwner, _ e: V3SyncEngine) async throws {
        let uri = try await owner.openWindow()
        s.check(uri.hasPrefix("polaclip://v3/pair?via=relay"), "invite URI shape")
        guard case .pending(let p) = PairingIntake.evaluate(uri), case .invite(let u) = p.payload else {
            s.check(false, "invite passes the v3 intake"); throw TestTimeout(what: "intake")
        }
        let msg = PolaClipSecurity.confirmMessage(invite: u, now: Int64(Date().timeIntervalSince1970), currentlyPaired: e.isPaired)
        s.check(msg.contains(owner.relay) && msg.contains("由链接提供，未验证") && msg.contains("剩余有效时间") && msg.contains("明文 HTTP"),
                "confirmation shows relay, unverified name, remaining time, http warning")
        var done: (Bool, String)?
        e.join(p.target) { ok, m in done = (ok, m) }
        try await until("iOS joiner SAS", timeout: 20) { e.joinerSAS != nil || done != nil }
        guard let sas = e.joinerSAS else { s.check(false, "join failed early: \(done?.1 ?? "?")"); throw TestTimeout(what: "sas") }
        s.check(sas.count == 6 && sas.allSatisfy(\.isNumber), "6-digit SAS displayed")
        let wrong = String(sas.map { Character(String((Int(String($0))! + 1) % 10)) })
        let missed = await owner.enterSAS(wrong)
        s.check(!missed && owner.windowOpen && owner.remainingAttempts == 2, "N3: one SAS miss keeps the window (2 left)")
        let ok = await owner.enterSAS(V3.formatSAS(sas))
        s.check(ok, "owner accepts the matching SAS")
        try await until("grant adopted", timeout: 20) { done != nil }
        s.check(done?.0 == true, "join succeeded: \(done?.1 ?? "")")
        try await until("iOS connected") { e.isConnected }
    }

    // MARK: 1 private profile: room/init, pairing, E2EE text / image / OTP, LAN fast path, kick + rotation + offline catch-up

    func testPrivateRelayEndToEnd() async throws {
        let (relay, admin, _) = try await startRelay(profile: "private")
        let health = try await V3Endpoint.health(base: relay, clock: nil)
        s.check(V3.int(health["protocol"]) == 3 && health["profile"] as? String == "private" && health["rooms"] as? String == "token", "health: protocol 3, private, rooms=token")

        let noAdmin = V3TestOwner(relay: relay)
        let denied = try await noAdmin.createRoom(adminToken: nil)
        s.check(denied.status == 403 && denied.error == "admin_required", "room/init without admin signature → 403 admin_required")

        // optional LAN inbox standing in for the owner desktop (§9.5)
        let lanIP = TestHTTPServer.privateIPv4()
        let owner = V3TestOwner(relay: relay)
        owners.append(owner)
        var inboxHits = 0
        if let ip = lanIP {
            let box = InboxBox()
            let srv = TestHTTPServer(bindAll: true) { req in box.handle(req) }
            if let srv {
                servers.append(srv)
                owner.lanURL = "http://\(ip):\(srv.port)"
                box.owner = owner
                box.onClip = { _ in inboxHits += 1 }
            }
        }
        let init201 = try await owner.createRoom(adminToken: admin)
        s.eq(init201.status, 201, "room/init with admin signature → 201")
        owner.connect()
        try await until("owner SSE ready") { owner.connected }

        let phoneDefaults = UserDefaults(suiteName: "polaclip-ios-private-\(UUID())")!
        let phone = makeEngine("Test iPhone", defaults: phoneDefaults)
        var phoneTexts: [String] = [], phoneOTPs: [(String, TimeInterval, Bool)] = [], phoneImages: [Data] = []
        phone.onText = { t, _ in phoneTexts.append(t) }
        phone.onEphemeral = { t, ttl, otp, _ in phoneOTPs.append((t, ttl, otp)) }
        phone.onImage = { d, _, _ in phoneImages.append(d) }
        try await pair(owner, phone)
        s.eq(phone.group?.relay, relay, "grant relay wins (§7.4)")
        s.eq(phone.group?.ownerDeviceID, owner.deviceID, "owner_device_id from the grant")
        s.eq(phone.group?.roster.count, 2, "roster has owner + iPhone")
        s.eq(phone.group?.roster.first { $0.deviceID == phone.group?.deviceID }?.platform, "ios", "iPhone enrolled as platform ios")
        s.check(phone.relayLimits?.profile == "private", "limits cached from /api/health")
        phone.networkChanged(pathSatisfied: true)
        try await Task.sleep(for: .milliseconds(350))
        phone.foregrounded()
        try await until("network/foreground reconnect remains healthy") { phone.isConnected }
        s.check(phone.isConnected && !phone.crossNetworkUnavailable,
                "networkChanged(pathSatisfied:) and foregrounded reconnect against the real relay")
        try testAuthenticatedTimestampExtremesAreRejected(phone, owner: owner)
        s.check(phoneTexts.isEmpty, "testAuthenticatedTimestampExtremesAreRejected: neither extreme reaches the clipboard")

        // 2) E2EE text / binary-framed image / ephemeral OTP over the relay only
        phone.lanDirectEnabled = false
        let r1 = await phone.send(kind: "text", mime: nil, raw: Data("hello polaclip".utf8), target: nil)
        s.eq(r1, .sent(.relay), "iOS text → relay")
        try await until("owner got iOS text") { owner.receivedTexts.contains("hello polaclip") }
        let png = Data([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]) + V3.random(200_000)
        let r2 = await phone.send(kind: "image", mime: "image/png", raw: png, target: owner.deviceID)
        s.eq(r2, .sent(.relay), "iOS targeted image → relay")
        try await until("owner got iOS image") { owner.receivedImages.first == png }
        let latest = try await owner.endpoint.call("GET", "clip")
        let latestBody = String(data: latest.body, encoding: .utf8) ?? ""
        s.check(latest.status == 200 && latestBody.contains("\"kind\":\"e2ee\"") && !latestBody.contains("hello polaclip"),
                "relay only holds the e2ee envelope (no plaintext); targeted image not in shared history")
        _ = try await owner.send(kind: "otp", raw: Data("482916".utf8))
        try await until("iOS got OTP") { !phoneOTPs.isEmpty }
        s.check(phoneOTPs.first?.0 == "482916" && phoneOTPs.first?.1 == 60 && phoneOTPs.first?.2 == true, "OTP: ephemeral, ttl 60, inner kind otp")
        _ = try await owner.send(kind: "text", raw: Data("从主机发来".utf8))
        try await until("iOS got owner text") { phoneTexts == ["从主机发来"] }
        s.check(phone.clockSkewNotice == nil, "fresh live clip from owner clears clockSkewNotice")
        _ = try await owner.send(kind: "text", raw: Data("从主机发来".utf8), target: phone.group!.deviceID)
        _ = try await owner.send(kind: "image", mime: "image/png", raw: png, target: phone.group!.deviceID)
        try await until("iOS got owner image") { phoneImages.count == 1 }
        try await Task.sleep(nanoseconds: 400_000_000)
        s.eq(phoneTexts.count, 1, "same content twice is ingested once (§4.4)")
        s.check(phoneImages.first == png, "image bytes round-trip (binary inner framing)")
        let catchUp = try owner.envelope(kind: "text", raw: Data("catch-up 7m ago".utf8),
                                         timestamp: Int64(Date().timeIntervalSince1970) - 420)
        phone.receive(catchUp.marshal(), via: .relay, isCatchUp: true)
        s.check(phoneTexts.contains("catch-up 7m ago") && phone.clockSkewNotice == nil,
                "past catch-up clip (>5 min old) is delivered without tripping clockSkewNotice")
        // parseStreamID boundary checks
        s.check(V3SyncEngine.parseStreamID("bootA:42")?.seq == 42 && V3SyncEngine.parseStreamID("bootA:0")?.seq == 0,
                "parseStreamID accepts non-negative seq")
        s.check(V3SyncEngine.parseStreamID("bootA:-1") == nil && V3SyncEngine.parseStreamID(":5") == nil
                && V3SyncEngine.parseStreamID("nocolon") == nil && V3SyncEngine.parseStreamID(nil) == nil,
                "parseStreamID rejects malformed / negative ids")
        // Past catch-up older than 24h is silently skipped without triggering clockSkewNotice
        let tooOldCatchUp = try owner.envelope(kind: "text", raw: Data("catch-up 25h ago".utf8),
                                               timestamp: Int64(Date().timeIntervalSince1970) - 90_000)
        phone.receive(tooOldCatchUp.marshal(), via: .relay, isCatchUp: true)
        s.check(!phoneTexts.contains("catch-up 25h ago") && phone.clockSkewNotice == nil,
                "past catch-up clip (>24h old) is silently dropped without clockSkewNotice")
        // Future >5 min (even when isCatchUp == true) triggers clockSkewNotice after 2 failures
        let future1 = try owner.envelope(kind: "text", raw: Data("future 1".utf8),
                                         timestamp: Int64(Date().timeIntervalSince1970) + 420)
        let future2 = try owner.envelope(kind: "text", raw: Data("future 2".utf8),
                                         timestamp: Int64(Date().timeIntervalSince1970) + 421)
        phone.receive(future1.marshal(), via: .relay, isCatchUp: true)
        phone.receive(future2.marshal(), via: .relay, isCatchUp: true)
        s.check(phone.clockSkewNotice != nil && !phoneTexts.contains("future 1") && !phoneTexts.contains("future 2"),
                "future >5 min clips are strictly rejected and surface clockSkewNotice")
        // A fresh live clip from the same sender clears clockSkewNotice
        let freshRecovery = try owner.envelope(kind: "text", raw: Data("fresh recovery".utf8),
                                               timestamp: Int64(Date().timeIntervalSince1970))
        phone.receive(freshRecovery.marshal(), via: .relay, isCatchUp: false)
        s.check(phoneTexts.contains("fresh recovery") && phone.clockSkewNotice == nil,
                "fresh live clip clears sender clockSkewNotice")
        // Past ephemeral / OTP clip (>5 min old, even during catch-up) is strictly rejected
        let staleOtp1 = try owner.envelope(kind: "otp", raw: Data("112233".utf8),
                                           timestamp: Int64(Date().timeIntervalSince1970) - 420)
        let staleOtp2 = try owner.envelope(kind: "otp", raw: Data("445566".utf8),
                                           timestamp: Int64(Date().timeIntervalSince1970) - 421)
        phone.receive(staleOtp1.marshal(), via: .relay, isCatchUp: true)
        phone.receive(staleOtp2.marshal(), via: .relay, isCatchUp: true)
        s.check(phone.clockSkewNotice != nil && !phoneOTPs.contains(where: { $0.0 == "112233" || $0.0 == "445566" }),
                "ephemeral OTP >5 min old is strictly rejected even on catch-up")
        // stop() resets clockSkewNotice cleanly, then restart to continue interop suite
        phone.stop()
        s.check(phone.clockSkewNotice == nil, "stop() resets clockSkewNotice")
        phone.start()
        try await until("phone reconnected after stop/start") { phone.isConnected }

        // 3) CrossDesk LAN fast path: encrypted lan_hint → 250 ms hello → direct E2EE delivery
        if lanIP != nil, !owner.lanURL.isEmpty {
            try await until("iOS decrypts the owner's lan_hint") { phone.peers.first { $0.deviceID == owner.deviceID }?.lanURL == owner.lanURL }
            let k = owner.groupKeys
            let okHello = await V3SyncEngine.hello(url: owner.lanURL, groupMac: k.groupMac, roomID: owner.roomID, peerID: owner.deviceID)
            s.check(okHello, "LAN hello proof (X10 construction) verifies")
            let badHello = await V3SyncEngine.hello(url: owner.lanURL, groupMac: V3.random(32), roomID: owner.roomID, peerID: owner.deviceID)
            s.check(!badHello, "wrong group key → not our device")
            phone.lanDirectEnabled = true
            let r5 = await phone.send(kind: "text", mime: nil, raw: Data("⚡ lan".utf8), target: owner.deviceID)
            s.eq(r5, .sent(.lanDirect), "targeted clip delivered LAN-direct (no relay)")
            try await until("owner inbox got LAN text") { owner.receivedTexts.contains("⚡ lan") }
            s.check(inboxHits >= 1, "inbox received a grp-signed POST /api/clip")
            phone.lanDirectEnabled = false
        } else {
            s.skip("no private IPv4 on this host — LAN-direct leg skipped")
        }

        // 4) third device, roster mailbox, then atomic kick + epoch rotation while it is offline
        let survivorDefaults = UserDefaults(suiteName: "polaclip-ios-private-\(UUID())")!
        let survivor = makeEngine("Office iPad", defaults: survivorDefaults)
        var survivorTexts: [String] = []
        survivor.onText = { t, _ in survivorTexts.append(t) }
        try await pair(owner, survivor)
        s.eq(owner.lastMailboxStatus, 200, "roster mailbox accepted by the relay (covers every device)")
        try await until("iPhone sees 3-device roster via the roster mailbox") { phone.group?.roster.count == 3 }
        let survivorEpoch = survivor.group!.epoch
        survivor.stop()                                    // offline during the kick
        try await Task.sleep(nanoseconds: 200_000_000)
        let kickedCreds = phone.group!

        PolaClipSharedStore.remember(.init(id: 1, kind: "text", text: "before kick", device: "test"), defaults: phoneDefaults)
        let kr = try await owner.kick(kickedCreds.deviceID)
        s.check(kr.status == 200 && V3.int(kr.json?["epoch"]) == Int64(survivorEpoch + 1), "atomic kick → 200, epoch \(survivorEpoch + 1)")
        try await until("kicked iPhone wiped its keys") { phone.group == nil }
        s.eq(phone.stopReason, V3SyncEngine.kickedMessage, "kicked copy 已被移出该组，需要重新配对")

        s.check(PolaClipSharedStore.recent(defaults: phoneDefaults).isEmpty, "testSharedHistoryWipeOnKickAndLeave: kick clears App Group history")
        let dk = try kickedCreds.deviceKeys()
        let kickedEp = V3Endpoint(base: relay, prefix: "/r/\(kickedCreds.roomID)", deviceID: kickedCreds.deviceID, devKey: dk.relayAuth, clock: V3ClockBox())
        let rv = try await kickedEp.call("GET", "devices")
        s.check(rv.status == 403 && rv.error == "revoked", "revoked credentials → 403 revoked")
        let ko = try await owner.endpoint.call("POST", "devices/kick", body: Data("{\"device_id\":\"\(owner.deviceID)\",\"next_epoch\":9,\"mailbox\":[]}".utf8), owner: true)
        s.check(ko.status == 409 && ko.error == "owner_cannot_be_kicked", "owner cannot be kicked → 409")
        let role = try await owner.endpoint.call("POST", "devices/role", body: Data("{}".utf8), owner: true)
        s.eq(role.status, 404, "withdrawn rc2 route devices/role → 404")
        let stale = try owner.envelope(kind: "text", raw: Data("x".utf8), epochOverride: (kickedCreds.epoch, try kickedCreds.groupKeys().content))
        let st = try await owner.endpoint.call("POST", "clip", body: stale.marshal())
        s.check(st.status == 409 && st.error == "stale_epoch", "old-epoch envelope → 409 stale_epoch")
        // v2 bearer / ?token= paths are gone
        var bearer = URLRequest(url: URL(string: "\(relay)/r/\(owner.roomID)/api/devices?token=abc")!)
        bearer.setValue("Bearer abcdefghijklmnopqrstuvwxyz", forHTTPHeaderField: "Authorization")
        let (_, br) = try await URLSession.shared.data(for: bearer)
        s.eq((br as? HTTPURLResponse)?.statusCode, 401, "Bearer / ?token= → 401")

        // survivor comes back: ready.epoch > local → mailbox rekey before any clip
        survivor.start()
        try await until("survivor applied rekey (offline mailbox catch-up)", timeout: 20) { survivor.group?.epoch == survivorEpoch + 1 }
        s.eq(survivor.group?.groupSecret, owner.groupSecret, "survivor holds the new group_secret")
        s.check(survivor.group?.roster.contains { $0.deviceID == kickedCreds.deviceID } == false, "kicked device removed from roster")
        try await until("survivor reconnected") { survivor.isConnected }
        try await Task.sleep(nanoseconds: 300_000_000)
        _ = try await owner.send(kind: "text", raw: Data("after rotation".utf8))
        try await until("survivor got post-rotation text") { survivorTexts.contains("after rotation") }
        survivor.lanDirectEnabled = false
        let r6 = await survivor.send(kind: "text", mime: nil, raw: Data("survivor at epoch 2".utf8), target: nil)
        s.eq(r6, .sent(.relay), "survivor sends at the new epoch")
        try await until("owner got epoch-2 text") { owner.receivedTexts.contains("survivor at epoch 2") }

        try await testPinSyncOutboundOffSuppressesAllFourPaths(survivor, owner: owner, defaults: survivorDefaults)

        // leave (§6.6): credentials revoked, keys wiped
        PolaClipSharedStore.remember(.init(id: 2, kind: "text", text: "before leave", device: "test"), defaults: survivorDefaults)
        try await testIOSPinSyncRejectsRepeatedWantAfterHashMismatch(survivor, owner: owner, defaults: survivorDefaults)
        let beforeLeave = owner.receivedTexts.count
        let result = await survivor.leave()
        s.eq(result, .left, "testIOSAuthenticatedLeaveEnvelopeAndDevicesLeftHint: real relay accepts leave")
        try await until("owner receives authenticated leave via real relay") {
            owner.receivedTexts.dropFirst(beforeLeave).contains {
                V3.parseObject(Data($0.utf8))?["proof"] is String
            }
        }
        s.check(PolaClipSharedStore.recent(defaults: survivorDefaults).isEmpty, "testSharedHistoryWipeOnKickAndLeave: leave clears App Group history")
        s.check(survivor.group == nil && survivor.stopReason != nil, "leave wipes local keys")
        print("V3RelayInteropTests: private profile — room/init, SAS pairing, text/image/OTP, LAN, kick+rekey+catch-up OK")
    }

    private func testAuthenticatedTimestampExtremesAreRejected(_ engine: V3SyncEngine, owner: V3TestOwner) throws {
        for timestamp in [Int64.min, Int64.max, Int64.max] {
            let envelope = try owner.envelope(kind: "text", raw: Data("extreme timestamp".utf8),
                                              timestamp: timestamp)
            engine.receive(envelope.marshal(), via: .relay)
        }
        s.check(engine.clockSkewNotice != nil, "testAuthenticatedTimestampExtremesAreRejected: authenticated freshness rejection handles extreme skew")
    }

    /// The actual PinboardSync transport is attached to a live engine with a real relay peer.
    private func testPinSyncOutboundOffSuppressesAllFourPaths(_ engine: V3SyncEngine, owner: V3TestOwner, defaults: UserDefaults) async throws {
        defaults.set(false, forKey: V3SyncEngine.outboundSyncEnabledKey)
        let board = PinboardStore(vault: nil, prefs: defaults, sharedDefaults: defaults)
        let sync = PinboardSync(prefs: defaults)
        sync.attach(engine, store: board)
        let clip = board.pin(text: "local pin for pause test", title: "", gid: "common").item!
        let remote = PinItem(id: PinboardIDs.newID(), rev: clip.rev, by: owner.deviceID,
                             gid: "common", title: "", text: "remote pin for pause test", secret: false, cat: 1, ord: 1)
        let emptyStamp: [String: Any] = ["n": 0, "h": PinSyncCore.hash("")]
        let sender = V3SyncEngine.Sender(deviceID: owner.deviceID, name: "test owner", platform: "macos", instanceID: "test")
        var targeted = sender
        targeted.targetDeviceID = engine.group!.deviceID

        func control(_ body: [String: Any], from sender: V3SyncEngine.Sender) throws {
            engine.onControl?("pin", try JSONSerialization.data(withJSONObject: body), sender)
        }
        let before = owner.receivedTexts.count
        // digest scheduling, digest-triggered index, index-triggered push, and want reply.
        try control(["v": PinSyncCore.version, "t": "digest", "sc": ["c": emptyStamp, "k": emptyStamp]], from: sender)
        try control(PinSyncCore.index(.init(), scope: "c"), from: targeted)
        let delta = PinSyncCore.deltaChunks(groups: [], items: [remote], want: .init(i: [clip.id])).messages[0]
        let sent = try await owner.send(kind: "pin", raw: delta, target: targeted.targetDeviceID)
        s.eq(sent.status, 200, "testPinSyncOutboundOffSuppressesAllFourPaths: owner sends encrypted inbound pin via relay")
        try await until("inbound pin is applied during outbound pause") { board.item(remote.id) != nil }
        let denied = await engine.sendControl(kind: "pin", raw: delta, target: owner.deviceID)
        s.eq(denied, .failed, "testPinSyncOutboundOffSuppressesAllFourPaths: final transport gate")
        try await Task.sleep(for: .seconds(5.5))
        s.eq(owner.receivedTexts.count, before, "testPinSyncOutboundOffSuppressesAllFourPaths: no digest, index, proactive delta or want reply")
        s.check(board.item(remote.id) != nil, "testPinSyncOutboundOffSuppressesAllFourPaths: inbound pin still applies")

        func messages(after offset: Int) -> [[String: Any]] {
            owner.receivedTexts.dropFirst(offset).compactMap { V3.parseObject(Data($0.utf8)) }
        }
        engine.outboundSyncEnabled = true
        try await until("testIOSPinSyncBroadcastsDigestOnResumeAndVaultImport: immediate resume", timeout: 2) {
            messages(after: before).contains { $0["t"] as? String == "digest" && V3.int($0["v"]) == 2 }
        }
        s.check(true, "testIOSPinSyncBroadcastsDigestOnResumeAndVaultImport: resume emits v2 digest")
        let secret = board.pin(text: "local pin that belongs only to secret scope", title: "", gid: "secret").item!
        let wantBoth = PinSyncCore.deltaChunks(groups: [], items: [], want: .init(i: [clip.id, secret.id])).messages[0]
        engine.onControl?("pin", wantBoth, targeted)
        try await until("positive control: peer receives resumed PinSync delta") {
            messages(after: before).contains { $0["t"] as? String == "delta" }
        }
        let reply = messages(after: before).first { $0["t"] as? String == "delta" }
        let ids = (reply?["i"] as? [[String: Any]])?.compactMap { $0["id"] as? String }
        s.eq(ids, [clip.id], "testPinSyncOutboundOffSuppressesAllFourPaths: resume sends common wants only with local k disabled")
        s.check(reply?["fk"] == nil, "testPinSyncOutboundOffSuppressesAllFourPaths: local k disabled excludes secret floor")

        let importAt = owner.receivedTexts.count
        _ = try board.applyImport(.init(items: [clip])).get()
        try await until("testIOSPinSyncBroadcastsDigestOnResumeAndVaultImport: immediate import", timeout: 2) {
            messages(after: importAt).contains { $0["t"] as? String == "digest" && V3.int($0["v"]) == 2 }
        }
        s.check(true, "testIOSPinSyncBroadcastsDigestOnResumeAndVaultImport: import emits v2 digest")
        try await testIOSPinSyncV2SkipsIncompatiblePeerVersion(engine, sync: sync, board: board, owner: owner)
    }

    private func testIOSPinSyncV2SkipsIncompatiblePeerVersion(_ engine: V3SyncEngine, sync: PinboardSync,
                                                             board: PinboardStore, owner: V3TestOwner) async throws {
        let name = "testIOSPinSyncV2SkipsIncompatiblePeerVersion"
        let secret = board.pin(text: "secret for version negotiation test", title: "", gid: "secret").item!
        sync.setSecrets(true)
        let peer = V3SyncEngine.Sender(deviceID: owner.deviceID, name: "owner", platform: "macos")
        var targeted = peer
        targeted.targetDeviceID = engine.group!.deviceID
        let askForSecret = PinSyncCore.deltaChunks(groups: [], items: [], want: .init(i: [secret.id])).messages[0]
        let stamp: [String: Any] = ["n": 0, "h": PinSyncCore.hash("")]
        func advertise(_ version: Int, secret: Bool = true) throws {
            let scopes = secret ? ["c": stamp, "k": stamp] : ["c": stamp]
            let raw = try JSONSerialization.data(withJSONObject: ["v": version, "t": "digest", "sc": scopes])
            engine.onControl?("pin", raw, peer)
        }
        let obsolete = PinItem(id: PinboardIDs.newID(), rev: secret.rev, by: owner.deviceID, gid: "common",
                               title: "", text: "obsolete payload", secret: false, cat: 1, ord: 1)
        var v1 = V3.parseObject(PinSyncCore.deltaChunks(groups: [], items: [obsolete]).messages[0])!
        v1["v"] = 1
        try advertise(2, secret: false)
        try advertise(1)
        engine.onControl?("pin", try JSONSerialization.data(withJSONObject: v1), targeted)
        engine.onControl?("pin", askForSecret, targeted)
        func receivedSecret() -> Bool {
            owner.receivedTexts.compactMap { V3.parseObject(Data($0.utf8)) }.contains {
                ($0["i"] as? [[String: Any]])?.contains { $0["id"] as? String == secret.id } == true
            }
        }
        try await Task.sleep(for: .milliseconds(300))
        s.check(board.item(obsolete.id) == nil && !receivedSecret(), "\(name): v1 delta skipped and v1 digest never authorizes secret response")
        try advertise(2)
        engine.onControl?("pin", askForSecret, targeted)
        try await until("\(name): v2 capability enables targeted secret reply", timeout: 3, receivedSecret)
        s.check(receivedSecret(), "\(name): v2 positive control sends targeted secret")

    }

    private func testIOSPinSyncRejectsRepeatedWantAfterHashMismatch(_ engine: V3SyncEngine, owner: V3TestOwner,
                                                                    defaults: UserDefaults) async throws {
        let name = "testIOSPinSyncRejectsRepeatedWantAfterHashMismatch"
        let board = PinboardStore(vault: nil, prefs: defaults, sharedDefaults: defaults)
        let sync = PinboardSync(prefs: defaults)
        sync.attach(engine, store: board)
        let sender = V3SyncEngine.Sender(deviceID: owner.deviceID, name: "owner", platform: "macos", instanceID: "want",
                                         targetDeviceID: engine.group!.deviceID)
        let id = PinboardIDs.newID(), rev = board.syncTime!()
        let offered = PinItem(id: id, rev: rev, by: owner.deviceID, gid: "common", title: "", text: "offered hash",
                              secret: false, cat: 0, ord: 0)
        let start = owner.receivedTexts.count
        func wants() -> Int {
            owner.receivedTexts.dropFirst(start).compactMap { V3.parseObject(Data($0.utf8)) }.filter {
                (($0["want"] as? [String: Any])?["i"] as? [String])?.contains(id) == true
            }.count
        }
        func index(_ item: PinItem) throws {
            let remote = PinSyncCore.index(.init(items: [item]), scope: "c")
            let raw = try JSONSerialization.data(withJSONObject: remote)
            engine.onControl?("pin", raw, sender)
        }
        try index(offered)
        try await until("\(name): first index is requested", timeout: 3) { wants() == 1 }
        try index(offered)
        var different = offered
        different.rev -= 1
        different.text = "actual hash"
        let delta = PinSyncCore.deltaChunks(groups: [], items: [different]).messages[0]
        engine.onControl?("pin", delta, sender)
        try index(offered)
        try await Task.sleep(for: .milliseconds(250))
        s.eq(wants(), 1, "\(name): same hash skipped while inflight and after mismatching delta")
        var newer = offered
        newer.rev += 1
        newer.text = "changed advertised hash"
        try index(newer)
        try await until("\(name): a changed hash can be wanted", timeout: 3) { wants() == 2 }
        s.eq(wants(), 2, "\(name): hash suppression is scoped to the advertised hash")
    }

    // MARK: 2 public profile: pre-check + 429 quota without retry, then relay down → 跨网络暂不可用

    func testPublicRelayQuota() async throws {
        let (relay, _, proc) = try await startRelay(profile: "public")
        let owner = try await makeOwner(relay: relay, admin: nil)
        let phone = makeEngine("Phone")
        try await pair(owner, phone)
        s.check(phone.relayLimits?.profile == "public" && phone.relayLimits?.maxImage == 5_242_880 && phone.relayLimits?.maxText == 262_144,
                "public limits cached (5 MiB image / 256 KiB text)")
        phone.lanDirectEnabled = false

        let big = V3.random(6 * 1024 * 1024)
        let pre = await phone.send(kind: "image", mime: "image/png", raw: big, target: nil)
        s.eq(pre, .tooLarge("image"), "§4.7 pre-check blocks a 6 MiB image before any request")
        s.check(phone.lastActionMessage?.contains("请在同一 Wi-Fi 下发送或自建中继") == true, "pre-check copy: \(phone.lastActionMessage ?? "-")")
        let bigText = Data(String(repeating: "a", count: 300_000).utf8)
        let preT = await phone.send(kind: "text", mime: nil, raw: bigText, target: nil)
        s.eq(preT, .tooLarge("text"), "§4.7 pre-check blocks 300 KB text")

        phone.testClearRelayLimits()
        await phone.ensureRelayLimits()   // share-extension path: limits fetched before sending
        s.check(phone.relayLimits?.maxImage == 5_242_880, "ensureRelayLimits refetches /api/health limits")
        phone.testClearRelayLimits()   // stale cache → the relay's 429 is the backstop
        phone.lastActionMessage = nil
        let q = await phone.send(kind: "image", mime: "image/png", raw: big + Data([1]), target: nil)
        s.eq(q, .quota("max_image_bytes"), "relay 429 {\"error\":\"quota\",\"limit\":\"max_image_bytes\"}")
        s.eq(phone.lastActionMessage, V3SyncEngine.quotaMessage("max_image_bytes", limits: nil), "429 copy shown, not retried")
        try await Task.sleep(nanoseconds: 500_000_000)
        s.eq(owner.receivedImages.count, 0, "no automatic resend after 429")
        try await until("limits refreshed after 429") { phone.relayLimits?.profile == "public" }
        let small = V3.random(1000)
        let ok = await phone.send(kind: "image", mime: "image/png", raw: small, target: nil)
        s.eq(ok, .sent(.relay), "small image still goes through")
        try await until("owner got small image") { owner.receivedImages == [small] }

        // relay unreachable → LAN-only + 「跨网络暂不可用」, credentials kept (§11.1)
        proc.terminate()
        proc.waitUntilExit()
        try await until("stream notices the relay is gone", timeout: 20) { phone.crossNetworkUnavailable }
        let down = await phone.send(kind: "text", mime: nil, raw: Data("offline".utf8), target: nil)
        s.eq(down, .failed, "send fails without relay / LAN peer")
        s.eq(phone.lastActionMessage, RelayConfig.crossNetworkUnavailableNotice, "「跨网络暂不可用」 shown")
        s.check(phone.group != nil, "credentials are kept while the relay is down")
        print("V3RelayInteropTests: public profile — pre-check + 429 quota + 跨网络暂不可用 OK")
    }

    // MARK: 3 §15.3: protocol != 3 is refused; v2 state wiped on upgrade

    func testProtocolGateAndMigration() async throws {
        guard let legacy = TestHTTPServer(bindAll: false, handler: { req in
            req.path == "/api/health" ? (200, Data("{\"ok\":true,\"protocol\":2}".utf8)) : (404, Data("{}".utf8))
        }) else { s.check(false, "legacy server"); return }
        servers.append(legacy)
        let e = makeEngine("Old Hub Joiner")
        var done: (Bool, String)?
        e.join(.lanHost(base: "http://127.0.0.1:\(legacy.port)", name: "Old Hub")) { ok, m in done = (ok, m) }
        try await until("protocol gate") { done != nil }
        s.check(done?.0 == false && done?.1 == V3SyncEngine.protocolMismatch, "health.protocol != 3 → refused: \(done?.1 ?? "-")")
        let ok2 = await e.refreshRelayHealth(base: "http://127.0.0.1:\(legacy.port)")
        s.check(!ok2 && e.state == .error(V3SyncEngine.protocolMismatch), "relay with protocol 2 rejected")

        let suite = "polaclip-ios-v3-migrate-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: suite)!
        d.set("http://192.168.1.9:8765", forKey: "hubURL")
        d.set("https://relay.example.com", forKey: "e2eeRelayURL")
        d.set("00112233445566778899aabbccddeeff", forKey: "e2eeRoomID")
        d.set(42, forKey: "lastClipID")
        let store = V3MemoryStore()
        var keychainWiped = false
        let m = V3SyncEngine(store: store, defaults: d, deviceName: "x", legacyKeychainWipe: { keychainWiped = true; return true })
        s.eq(m.stopReason, "PolaClip 已升级为端到端加密，请重新配对", "upgrade notice")
        s.check(keychainWiped && m.group == nil, "legacy keychain items wiped, no group")
        s.check(d.object(forKey: "hubURL") == nil && d.object(forKey: "e2eeRelayURL") == nil && d.object(forKey: "lastClipID") == nil, "legacy defaults removed")
        let again = V3SyncEngine(store: store, defaults: d, deviceName: "x", legacyKeychainWipe: { false })
        s.check(again.stopReason == nil, "second launch: nothing left to migrate")
        d.removePersistentDomain(forName: suite)
    }

    func run() async -> Suite {
        for (name, t) in [("private", testPrivateRelayEndToEnd), ("public", testPublicRelayQuota), ("gate", testProtocolGateAndMigration)] as [(String, () async throws -> Void)] {
            do { try await t() } catch { s.check(false, "\(name) scenario threw: \(error)") }
            for e in engines { e.stop() }
            for o in owners { o.disconnect() }
        }
        for p in relays where p.isRunning { p.terminate(); p.waitUntilExit() }
        for srv in servers { srv.stop() }
        try? FileManager.default.removeItem(at: tmp)
        return s
    }
}

/// LAN inbox standing in for the owner desktop (§9.5): `GET /api/lan/hello`,
/// `POST /api/clip` with `X-Pola-Auth: grp` signature verification.
final class InboxBox: @unchecked Sendable {
    nonisolated(unsafe) var owner: V3TestOwner?
    nonisolated(unsafe) var onClip: (@MainActor (Data) -> Void)?
    private let lock = NSLock()
    private var snapshot: (room: String, id: String, mac: Data, members: Set<String>)?

    func handle(_ req: TestHTTPServer.Request) -> (Int, Data) {
        let snap: (room: String, id: String, mac: Data, members: Set<String>)? = DispatchQueue.main.sync {
            MainActor.assumeIsolated {
                guard let o = owner else { return nil }
                return (o.roomID, o.deviceID, o.groupKeys.groupMac, Set(o.roster.map(\.deviceID)))
            }
        }
        guard let snap else { return (404, Data()) }
        if req.method == "GET", req.path == "/api/lan/hello" {
            let n = req.query.hasPrefix("n=") ? String(req.query.dropFirst(2)) : ""
            guard V3.b64uDecode(n, length: 16) != nil else { return (400, Data()) }
            return (200, Data("{\"proof\":\"\(V3.lanHelloProof(groupMac: snap.mac, roomID: snap.room, deviceID: snap.id, n: n))\"}".utf8))
        }
        if req.method == "POST", req.path == "/api/clip" {
            let h = req.headers
            guard h["x-pola-auth"] == "grp", h["x-pola-ver"] == "3", let dev = h["x-pola-device"], snap.members.contains(dev),
                  let ts = h["x-pola-ts"].flatMap({ Int64($0) }), let nonce = h["x-pola-nonce"], let sig = h["x-pola-sig"],
                  V3.skewOK(ts, now: Int64(Date().timeIntervalSince1970)) else { return (400, Data("{\"error\":\"rejected\"}".utf8)) }
            let want = V3.sign(key: snap.mac, V3.canonical(.req, method: "POST", path: "/api/clip", rawQuery: "", deviceID: dev, ts: ts, nonce: nonce, body: req.body))
            guard V3.equal(Data(want.utf8), Data(sig.utf8)), case .ok(let env) = V3.parseEnvelopeStrict(req.body), env.senderDeviceID == dev else {
                return (400, Data("{\"error\":\"rejected\"}".utf8))
            }
            let body = req.body
            let accepted: Bool = DispatchQueue.main.sync {
                MainActor.assumeIsolated {
                    let ok = owner?.receive(body) ?? false
                    if ok { onClip?(body) }
                    return ok
                }
            }
            return accepted ? (200, Data("{\"ok\":true}".utf8)) : (400, Data("{\"error\":\"rejected\"}".utf8))
        }
        return (404, Data())
    }
}
