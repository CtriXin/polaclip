import CryptoKit
import Foundation

/// Test-only single owner (a desktop host in production, N1) that talks to
/// the real Go relay with the iOS `ios/Shared` primitives: `room/init`, the
/// SSE `pair` forwarding (`/respond`), SAS entry + enroll + roster mailbox,
/// atomic kick with rekey mailbox, and E2EE send / receive.
@MainActor
final class V3TestOwner {
    struct Member { let id: String; let name: String; let platform: String; let secret: Data; var revoked = false }

    let relay: String
    let name: String
    let clock = V3ClockBox()
    let roomID = V3.randomHex32()
    let deviceID = V3.randomHex32()
    let deviceSecret = V3.random(32)
    let ownerSecret = V3.random(32)
    private(set) var groupSecret = V3.random(32)
    private(set) var epoch: UInt32 = 1
    private(set) var rosterRev: UInt64 = 1
    private(set) var roster: [V3.RosterEntry]
    private(set) var members: [Member] = []
    private(set) var connected = false
    private(set) var receivedTexts: [String] = []
    private(set) var receivedImages: [Data] = []
    private var window: V3PairWindow?
    private var sid = ""
    private var relayWaits: [String: String] = [:]
    private var streamTask: Task<Void, Never>?
    private var replay = V3ReplayGuard()
    private var seq: UInt64 = 0
    private let instanceID = V3.b64u(V3.random(8))
    private(set) var lastMailboxStatus = 0
    /// Optional `lan_url` reported as an encrypted `lan_hint` (§9.2).
    var lanURL = ""

    init(relay: String, name: String = "Owner Mac") {
        self.relay = relay
        self.name = name
        roster = []
        roster = [V3.RosterEntry(deviceID: deviceID, name: name, platform: "macos", role: "owner")]
    }

    var groupKeys: V3.GroupKeys { try! V3.groupKeys(roomID: roomID, groupSecret: groupSecret, epoch: epoch) }

    var endpoint: V3Endpoint {
        let dk = try! V3.deviceKeys(roomID: roomID, deviceID: deviceID, deviceSecret: deviceSecret)
        let ok = try! V3.ownerKeys(roomID: roomID, ownerSecret: ownerSecret)
        return V3Endpoint(base: relay, prefix: "/r/\(roomID)", deviceID: deviceID, devKey: dk.relayAuth, ownerKey: ok.authRelay, clock: clock)
    }

    // MARK: room/init (§10.1)

    func createRoom(adminToken: String?) async throws -> V3Response {
        let dk = try V3.deviceKeys(roomID: roomID, deviceID: deviceID, deviceSecret: deviceSecret)
        let ok = try V3.ownerKeys(roomID: roomID, ownerSecret: ownerSecret)
        let admin = adminToken.flatMap { V3.b64uDecode($0, length: 32) }
        let ep = V3Endpoint(base: relay, prefix: "/r/\(roomID)", deviceID: deviceID, devKey: dk.relayAuth, adminKey: admin, clock: clock)
        let body = Data("{\"owner_auth\":\"\(V3.b64u(ok.authRelay))\",\"device\":{\"device_id\":\"\(deviceID)\",\"relay_auth_key\":\"\(V3.b64u(dk.relayAuth))\"},\"epoch\":1}".utf8)
        return try await ep.call("POST", "room/init", body: body, admin: admin != nil)
    }

    // MARK: SSE

    func connect() {
        streamTask?.cancel()
        streamTask = Task { [weak self] in await self?.runStream() }
    }

    func disconnect() { streamTask?.cancel(); streamTask = nil; connected = false }

    private func runStream() async {
        while !Task.isCancelled {
            let ep = endpoint
            var extra: [String: String] = [:]
            if !lanURL.isEmpty, let h = try? V3.sealLanHint(contentKey: groupKeys.content, roomID: roomID, epoch: epoch, deviceID: deviceID, lanURL: lanURL) {
                extra["X-Pola-Lan-Hint"] = h
            }
            guard var req = ep.makeRequest("GET", "events", query: "since=0:0", timeout: 45, extraHeaders: extra) else { return }
            req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
            do {
                let (bytes, resp) = try await V3HTTP.session(for: relay, sse: true).bytes(for: req)
                guard (resp as? HTTPURLResponse)?.statusCode == 200 else { try? await Task.sleep(nanoseconds: 300_000_000); continue }
                let myEpoch = epoch
                try await V3HTTP.readEvents(bytes) { [weak self] ev in
                    guard let self else { return false }
                    return await self.handle(ev, epochAtConnect: myEpoch)
                }
            } catch {
                if Task.isCancelled { return }
            }
            connected = false
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
    }

    private func handle(_ ev: V3SSEEvent, epochAtConnect: UInt32) async -> Bool {
        let o = V3.parseObject(ev.data)
        switch ev.type {
        case "ready":
            if let ts = V3.int(o?["server_ts"]) { clock.update(serverTs: ts, sent: Date(), received: Date()) }
            connected = true
        case "clip":
            receive(ev.data)
        case "pair":
            if let o { await handlePair(o) }
        default: break
        }
        return epoch == epochAtConnect   // reconnect after rotation so the lan_hint uses the new epoch
    }

    /// §4.6 receive (owner side), used for both the relay stream and the LAN inbox.
    @discardableResult
    func receive(_ body: Data) -> Bool {
        guard let e = V3.parseEnvelope(body), e.roomID == roomID, e.keyEpoch == epoch, e.senderDeviceID != deviceID,
              roster.contains(where: { $0.deviceID == e.senderDeviceID }),
              e.targetDeviceID.isEmpty || e.targetDeviceID == deviceID, abs(e.ts - clock.now()) <= 300,
              let inner = try? e.open(contentKey: groupKeys.content),
              let (h, raw) = try? V3.parseInner(inner, metaKind: e.metaKind, ephemeral: e.ephemeral),
              replay.accept(sender: e.senderDeviceID, instance: e.instanceID, seq: e.seq) else { return false }
        if h.kind == "image" { receivedImages.append(raw) } else if let t = String(data: raw, encoding: .utf8) { receivedTexts.append(t) }
        return true
    }

    // MARK: Pairing window (§7.1, §10.1)

    func openWindow() async throws -> String {
        let invite = V3.random(32), sidBytes = V3.random(16)
        let w = V3PairWindow(inviteToken: invite)
        let body = Data("{\"sid\":\"\(V3.b64u(sidBytes))\",\"slot_token_hash\":\"\(V3.slotTokenHash(V3.slotToken(inviteToken: invite)))\",\"expires_in\":\(V3.pairWindowSeconds)}".utf8)
        let r = try await endpoint.call("POST", "pair/slots", body: body, owner: true)
        guard r.status == 201 else { throw V3.Failure.format }
        window = w
        sid = V3.b64u(sidBytes)
        relayWaits.removeAll()
        return V3.PairURI(via: .relay, relay: relay, room: roomID, sid: sidBytes, inviteToken: invite,
                          exp: Int64(w.expiresAt.timeIntervalSince1970), name: name).string
    }

    var windowOpen: Bool { window?.isOpen == true }
    var remainingAttempts: Int { window?.remainingSASAttempts ?? 0 }

    private func handlePair(_ o: V3.JSONObject) async {
        guard let s = o["sid"] as? String, s == sid, let step = o["step"] as? String, let reqID = o["req_id"] as? String,
              let bodyObj = o["body"], var w = window else { return }
        let body = (try? JSONSerialization.data(withJSONObject: bodyObj)) ?? Data()
        var answer: (Int, Data)?
        switch step {
        case "commit": answer = w.commit(body: body, routeMode: "invite", slotToken: w.slotToken, now: Date())
        case "reveal": answer = w.reveal(body: body, routeMode: "invite", now: Date())
        case "wait":
            guard let session = (bodyObj as? V3.JSONObject)?["session_id"] as? String else { return }
            answer = w.waitAnswer(sessionID: session, now: Date())
            if answer == nil { relayWaits[session] = reqID; window = w; return }
        default: return
        }
        window = w
        if let (st, b) = answer { await respond(reqID: reqID, status: st, body: b) }
    }

    private func respond(reqID: String, status: Int, body: Data) async {
        let b = Data("{\"req_id\":\(V3.jsonString(reqID)),\"status\":\(status),\"body\":".utf8) + body + Data("}".utf8)
        _ = try? await endpoint.call("POST", "pair/\(sid)/respond", body: b, owner: true)
    }

    private func flushWaits() async {
        guard let w = window else { return }
        for (session, reqID) in relayWaits {
            if let (st, b) = w.waitAnswer(sessionID: session, now: Date()) {
                relayWaits[session] = nil
                await respond(reqID: reqID, status: st, body: b)
            }
        }
    }

    /// The host types the joiner's 6 digits; on a match: enroll + roster mailbox + sealed grant.
    func enterSAS(_ input: String) async -> Bool {
        guard var w = window else { return false }
        let r = w.enterSAS(input, now: Date())
        window = w
        guard let session = r.matched, let s = w.sessions[session] else {
            if r.closed { await flushWaits() }
            return false
        }
        let id = V3.randomHex32(), secret = V3.random(32)
        let created = ISO8601DateFormatter().string(from: Date())
        let dk = try! V3.deviceKeys(roomID: roomID, deviceID: id, deviceSecret: secret)
        let er = try? await endpoint.call("POST", "devices/enroll",
                                          body: Data("{\"device_id\":\"\(id)\",\"relay_auth_key\":\"\(V3.b64u(dk.relayAuth))\",\"created_at\":\"\(created)\"}".utf8),
                                          owner: true)
        guard er?.status == 201 else { w.deny(sessionID: session); window = w; await flushWaits(); return false }
        members.append(Member(id: id, name: s.name, platform: s.platform, secret: secret))
        roster.append(V3.RosterEntry(deviceID: id, name: s.name, platform: s.platform, role: "member"))
        rosterRev += 1
        // §6.3-4 / §6.5: the relay requires the batch to cover every non-revoked device (owner may be omitted).
        let msgs = mailbox(kind: "roster", groupSecret: nil, includeOwner: false)
        let mr = try? await endpoint.call("POST", "mailbox", body: Data("{\"messages\":[\(msgs.map(\.json).joined(separator: ","))]}".utf8), owner: true)
        lastMailboxStatus = mr?.status ?? 0
        let grant = V3.Grant(roomID: roomID, relay: relay, hub: "", deviceID: id, deviceSecret: secret, keyEpoch: epoch, rosterRev: rosterRev,
                             groupSecret: groupSecret, roster: roster, ownerDeviceID: deviceID, issuedAt: clock.now())
        try? w.attachGrant(sessionID: session, grant: grant)
        window = w
        await flushWaits()
        _ = try? await endpoint.call("DELETE", "pair/slots/\(sid)", owner: true)
        return true
    }

    private func mailbox(kind: String, groupSecret gs: Data?, includeOwner: Bool, excluding: String? = nil) -> [V3.MailboxMsg] {
        var targets: [(String, Data)] = members.filter { !$0.revoked && $0.id != excluding }.map { ($0.id, $0.secret) }
        if includeOwner { targets.append((deviceID, deviceSecret)) }
        let pt = V3.mailboxPlaintext(kind: kind, epoch: epoch, rev: rosterRev, groupSecret: gs, roster: roster, issuedBy: deviceID, ts: clock.now())
        return targets.compactMap { id, secret in
            guard let wrap = try? V3.deviceKeys(roomID: roomID, deviceID: id, deviceSecret: secret).wrap else { return nil }
            var m = V3.MailboxMsg(kind: kind, roomID: roomID, deviceID: id, keyEpoch: epoch, rosterRev: rosterRev)
            try? m.seal(wrapKey: wrap, plaintext: pt)
            return m
        }
    }

    // MARK: Kick (§6.4): atomic revoke + epoch + rekey mailbox

    func kick(_ id: String) async throws -> V3Response {
        if let i = members.firstIndex(where: { $0.id == id }) { members[i].revoked = true }
        roster.removeAll { $0.deviceID == id }
        let newSecret = V3.random(32)
        epoch += 1
        rosterRev += 1
        groupSecret = newSecret
        let msgs = mailbox(kind: "rekey", groupSecret: newSecret, includeOwner: true)
        let body = Data("{\"device_id\":\"\(id)\",\"next_epoch\":\(epoch),\"mailbox\":[\(msgs.map(\.json).joined(separator: ","))]}".utf8)
        replay = V3ReplayGuard()
        return try await endpoint.call("POST", "devices/kick", body: body, owner: true)
    }

    // MARK: Send

    func envelope(kind: String, mime: String? = nil, raw: Data, target: String = "", epochOverride: (UInt32, Data)? = nil,
                  timestamp: Int64? = nil) throws -> V3.Envelope {
        seq += 1
        let ephemeral = kind == "otp" || kind == "pin"
        let (ep, key) = epochOverride ?? (epoch, groupKeys.content)
        var e = V3.Envelope(roomID: roomID, keyEpoch: ep, senderDeviceID: deviceID, instanceID: instanceID, seq: seq, ts: timestamp ?? clock.now(),
                            metaKind: kind == "image" ? "image" : "text", ephemeral: ephemeral, ttlSeconds: ephemeral ? 60 : 0, targetDeviceID: target)
        try e.seal(contentKey: key, nonce: V3.random(12), inner: V3.buildInner(kind: kind, mime: mime, raw: raw))
        return e
    }

    func send(kind: String, mime: String? = nil, raw: Data, target: String = "") async throws -> V3Response {
        try await endpoint.call("POST", "clip", body: envelope(kind: kind, mime: mime, raw: raw, target: target).marshal())
    }
}
