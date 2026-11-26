import CryptoKit
import Foundation

/// Host side of the §7 pairing window: 120 s, separate 3-commit quotas for
/// `lan` and `invite` (N2), slot-token check for `invite`, 30 s reveal
/// deadline, one SAS input with up to 3 attempts against a single-mode
/// candidate set (N3). Pure state machine; LocalSyncHub and the relay
/// `pair` event handler both drive it. Bound: 3 × 3 / 10⁶ = 9 × 10⁻⁶.
struct V3PairWindow {
    struct Session {
        let id: String              // b64u(session_id)
        let mode: String
        let commit: Data
        let name: String
        let platform: String
        let sid: Data
        let eH: P256.KeyAgreement.PrivateKey
        let nH: Data
        let createdAt: Date
        var verified = false
        var sas = ""
        var th = Data()
        var kSeal = Data()
        var proofH = Data()
        var decision: Decision = .pending
    }

    enum Decision: Equatable { case pending, approved, denied }

    let inviteToken: Data?
    let slotToken: Data?
    let expiresAt: Date
    private(set) var isOpen = true
    private(set) var commits: [String: Int] = ["lan": 0, "invite": 0]
    private(set) var sasFailures = 0
    private(set) var sessions: [String: Session] = [:]
    /// Sealed grant JSON per approved session (served by `wait`).
    private(set) var grants: [String: Data] = [:]
    var lanEnabled = true

    init(inviteToken: Data?, opensAt: Date = Date(), now: Date = Date()) {
        self.inviteToken = inviteToken
        slotToken = inviteToken.map { V3.slotToken(inviteToken: $0) }
        expiresAt = opensAt.addingTimeInterval(TimeInterval(V3.pairWindowSeconds))
    }

    var remainingSASAttempts: Int { max(0, V3.sasAttempts - sasFailures) }

    mutating func tick(now: Date) {
        if now >= expiresAt { close() }
    }

    mutating func close() {
        isOpen = false
        for k in sessions.keys where sessions[k]!.decision == .pending { sessions[k]!.decision = .denied }
    }

    /// Admission for one commit (§7.1). 200 = accepted and quota charged.
    mutating func admitCommit(mode: String, slotToken token: Data?, now: Date) -> Int {
        tick(now: now)
        guard isOpen else { return 404 }
        switch mode {
        case "invite":
            guard let want = slotToken, let token, V3.equal(want, token) else { return 404 }
        case "lan":
            guard lanEnabled else { return 404 }
            if token != nil { return 400 }
        default: return 400
        }
        guard commits[mode, default: 0] < V3.commitQuotaPerMode else { return 429 }
        commits[mode, default: 0] += 1
        return 200
    }

    /// `POST …/commit`. Returns (status, response JSON).
    mutating func commit(body: Data, routeMode: String, slotToken token: Data?, now: Date) -> (Int, Data) {
        guard let o = V3.parseObject(body) else { return (400, Self.err("bad_request")) }
        if o.keys.contains(where: { !["v", "commit", "name", "platform", "mode"].contains($0) }) { return (400, Self.err("unknown_field")) }
        guard V3.int(o["v"]) == 3, let c = (o["commit"] as? String).flatMap({ V3.b64uDecode($0, length: 32) }),
              let name = o["name"] as? String, !name.isEmpty, name.utf8.count <= V3.maxPairName,
              let platform = o["platform"] as? String, V3.platforms.contains(platform),
              let mode = o["mode"] as? String, mode == routeMode else {
            // still 404 when the window / slot would reject (indistinguishable)
            let st = isOpen ? 400 : 404
            return (st, Self.err(st == 404 ? "not_found" : "bad_request"))
        }
        let st = admitCommit(mode: mode, slotToken: token, now: now)
        switch st {
        case 200: break
        case 429: return (429, Self.err("pair_quota"))
        case 404: return (404, Self.err("not_found"))
        default: return (st, Self.err("bad_request"))
        }
        let sid = V3.random(16)
        let eH = P256.KeyAgreement.PrivateKey()
        let nH = V3.random(16)
        let s = Session(id: V3.b64u(sid), mode: mode, commit: c, name: name, platform: platform, sid: sid, eH: eH, nH: nH, createdAt: now)
        sessions[s.id] = s
        let resp = "{\"session_id\":\"\(s.id)\",\"EH\":\"\(V3.b64u(eH.publicKey.x963Representation))\",\"nH\":\"\(V3.b64u(nH))\",\"expires_in\":30}"
        return (200, Data(resp.utf8))
    }

    /// `POST …/reveal`.
    mutating func reveal(body: Data, routeMode: String, now: Date) -> (Int, Data) {
        tick(now: now)
        guard isOpen else { return (404, Self.err("not_found")) }
        guard let o = V3.parseObject(body) else { return (400, Self.err("bad_request")) }
        if o.keys.contains(where: { !["session_id", "EJ", "nJ", "proof_J"].contains($0) }) { return (400, Self.err("unknown_field")) }
        guard let sidS = o["session_id"] as? String, var s = sessions[sidS], s.mode == routeMode,
              let EJ = (o["EJ"] as? String).flatMap({ V3.b64uDecode($0, length: 65) }),
              let nJ = (o["nJ"] as? String).flatMap({ V3.b64uDecode($0, length: 16) }),
              let pj = (o["proof_J"] as? String).flatMap({ V3.b64uDecode($0, length: 32) }) else { return (400, Self.err("bad_request")) }
        guard !s.verified, s.decision == .pending, now.timeIntervalSince(s.createdAt) <= 30 else {
            sessions[sidS]?.decision = .denied
            return (410, Self.err("expired"))
        }
        guard V3.equal(V3.pairCommit(EJ: EJ, nJ: nJ), s.commit), let (_, dh) = try? V3.ecdh(s.eH, peer: EJ) else {
            sessions[sidS]?.decision = .denied
            return (401, Self.err("auth"))
        }
        let EH = s.eH.publicKey.x963Representation
        let th = V3.transcript(sid: s.sid, EH: EH, nH: s.nH, EJ: EJ, nJ: nJ, name: s.name, platform: s.platform, mode: s.mode)
        let S: Data = s.mode == "invite" ? (inviteToken ?? Data()) : Data()
        let k = V3.pairKeys(th: th, dh: dh, s: S)
        guard V3.equal(V3.proofJ(kConfirm: k.confirm, th: th), pj) else {
            sessions[sidS]?.decision = .denied
            return (401, Self.err("auth"))
        }
        s.verified = true
        s.th = th
        s.kSeal = k.seal
        s.sas = V3.sas(th: th, dh: dh)
        s.proofH = V3.proofH(kConfirm: k.confirm, th: th)
        sessions[sidS] = s
        return (202, Data("{\"status\":\"awaiting_confirmation\",\"proof_H\":\"\(V3.b64u(s.proofH))\"}".utf8))
    }

    struct SASResult: Equatable { let matched: String?; let closed: Bool; let remaining: Int }

    /// Host enters the 6 digits shown on the new device (§7.3, N3).
    mutating func enterSAS(_ input: String, now: Date) -> SASResult {
        tick(now: now)
        guard isOpen, let sas = V3.normalizeSAS(input) else {
            return SASResult(matched: nil, closed: !isOpen, remaining: remainingSASAttempts)
        }
        let live = sessions.values.filter { $0.verified && $0.decision == .pending }
        let invites = live.filter { $0.mode == "invite" }
        let candidates = invites.isEmpty ? live.filter { $0.mode == "lan" } : invites
        let matches = candidates.filter { V3.equal(Data($0.sas.utf8), Data(sas.utf8)) }
        if matches.count == 1 {
            let id = matches[0].id
            sessions[id]?.decision = .approved
            isOpen = false
            for k in sessions.keys where k != id && sessions[k]!.decision == .pending { sessions[k]!.decision = .denied }
            return SASResult(matched: id, closed: true, remaining: remainingSASAttempts)
        }
        if matches.count >= 2 {
            close()
            return SASResult(matched: nil, closed: true, remaining: 0)
        }
        sasFailures += 1
        if sasFailures >= V3.sasAttempts { close() }
        return SASResult(matched: nil, closed: !isOpen, remaining: remainingSASAttempts)
    }

    /// Stores the sealed grant for an approved session.
    mutating func attachGrant(sessionID: String, grant: V3.Grant) throws {
        guard let s = sessions[sessionID], s.decision == .approved else { throw V3.Failure.format }
        let nonce = V3.random(12)
        let sealed = try V3.sealGrant(kSeal: s.kSeal, th: s.th, nonce: nonce, grant: grant.json())
        grants[sessionID] = Data("{\"nonce\":\"\(V3.b64u(nonce))\",\"sealed\":\"\(V3.b64u(sealed))\"}".utf8)
    }

    mutating func deny(sessionID: String) { sessions[sessionID]?.decision = .denied }

    /// `GET …/wait?session_id=` answer *now*, or nil while still pending.
    func waitAnswer(sessionID: String, now: Date) -> (Int, Data)? {
        guard let s = sessions[sessionID] else { return (404, Self.err("not_found")) }
        switch s.decision {
        case .approved:
            if let g = grants[sessionID] { return (200, g) }
            return nil
        case .denied: return (403, Self.err("denied"))
        case .pending:
            if now >= expiresAt { return (410, Self.err("expired")) }
            return isOpen ? nil : (403, Self.err("denied"))
        }
    }

    /// Verified sessions awaiting the host's SAS (for the UI list).
    var pendingNames: [String] {
        sessions.values.filter { $0.verified && $0.decision == .pending }.sorted { $0.createdAt < $1.createdAt }
            .map { "\($0.name) (\($0.platform))" }
    }

    static func err(_ code: String) -> Data { Data("{\"error\":\"\(code)\"}".utf8) }

    /// Test hook mirroring `cases.pair_window` sessions.
    mutating func testInsertSession(mode: String, sas: String, verified: Bool) -> String {
        let sid = V3.random(16)
        var s = Session(id: V3.b64u(sid), mode: mode, commit: Data(), name: "t", platform: "macos", sid: sid,
                        eH: P256.KeyAgreement.PrivateKey(), nH: Data(), createdAt: Date())
        s.verified = verified
        s.sas = sas
        sessions[s.id] = s
        return s.id
    }
}

/// Joiner side of §7.3 over any transport (relay invite slot, LAN hub
/// `lan` endpoints, LAN hub `invite` endpoints).
struct V3Joiner {
    struct Transport: Sendable {
        /// e.g. `https://relay.example.com/r/<room>/api/pair/<sid>` or `http://192.168.1.20:8766/api/pair`
        let pairBase: String
        let slotToken: Data?
        let session: URLSession
    }

    enum Outcome: Error, Equatable {
        case granted(V3.Grant)
        case denied, expired, quota, notFound, failed(String)
    }

    let name: String
    let platform: String
    let mode: String                // "lan" | "invite"
    let secret: Data                // S: "" for lan, invite_token for invite

    private let eJ = P256.KeyAgreement.PrivateKey()
    private let nJ = V3.random(16)

    init(name: String, platform: String = "macos", mode: String, inviteToken: Data?) {
        self.name = String(name.prefix(64))
        self.platform = platform
        self.mode = mode
        secret = mode == "invite" ? (inviteToken ?? Data()) : Data()
    }

    static let maxResponseBytes = 64 * 1024

    private func request(_ t: Transport, _ method: String, _ suffix: String, body: Data?) async throws -> (Int, Data) {
        guard let url = URL(string: t.pairBase + suffix) else { throw V3.Failure.format }
        var r = URLRequest(url: url)
        r.httpMethod = method
        r.timeoutInterval = method == "GET" ? 40 : 15
        r.assumesHTTP3Capable = false
        if let body { r.httpBody = body; r.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        if let s = t.slotToken { r.setValue(V3.b64u(s), forHTTPHeaderField: "X-Pola-Slot-Token") }
        let (d, resp) = try await V3HTTP.cappedData(for: r, session: t.session, limit: Self.maxResponseBytes)
        return ((resp as? HTTPURLResponse)?.statusCode ?? 0, d)
    }

    /// Runs commit → reveal; on success returns the SAS to display plus a
    /// continuation that waits for the host's decision and opens the grant.
    func start(_ t: Transport) async -> Result<(sas: String, wait: @Sendable () async -> Outcome), Outcome> {
        let EJ = eJ.publicKey.x963Representation
        let commit = V3.pairCommit(EJ: EJ, nJ: nJ)
        let cbody = Data("{\"v\":3,\"commit\":\"\(V3.b64u(commit))\",\"name\":\(V3.jsonString(name)),\"platform\":\"\(platform)\",\"mode\":\"\(mode)\"}".utf8)
        do {
            let (st, d) = try await request(t, "POST", "/commit", body: cbody)
            if st == 429 { return .failure(.quota) }
            if st == 404 { return .failure(.notFound) }
            guard st == 200, let o = V3.parseObject(d), let sidS = o["session_id"] as? String,
                  let sid = V3.b64uDecode(sidS, length: 16),
                  let EH = (o["EH"] as? String).flatMap({ V3.b64uDecode($0, length: 65) }),
                  let nH = (o["nH"] as? String).flatMap({ V3.b64uDecode($0, length: 16) }) else { return .failure(.failed("commit HTTP \(st)")) }
            let (_, dh) = try V3.ecdh(eJ, peer: EH)
            let th = V3.transcript(sid: sid, EH: EH, nH: nH, EJ: EJ, nJ: nJ, name: name, platform: platform, mode: mode)
            let k = V3.pairKeys(th: th, dh: dh, s: secret)
            let pj = V3.proofJ(kConfirm: k.confirm, th: th)
            let rbody = Data("{\"session_id\":\"\(sidS)\",\"EJ\":\"\(V3.b64u(EJ))\",\"nJ\":\"\(V3.b64u(nJ))\",\"proof_J\":\"\(V3.b64u(pj))\"}".utf8)
            let (rst, rd) = try await request(t, "POST", "/reveal", body: rbody)
            if rst == 404 { return .failure(.notFound) }
            guard rst == 202, let ro = V3.parseObject(rd),
                  let ph = (ro["proof_H"] as? String).flatMap({ V3.b64uDecode($0, length: 32) }),
                  V3.equal(ph, V3.proofH(kConfirm: k.confirm, th: th)) else { return .failure(.failed("reveal HTTP \(rst)")) }
            let sas = V3.sas(th: th, dh: dh)
            let kSeal = k.seal
            let wait: @Sendable () async -> Outcome = {
                let deadline = Date().addingTimeInterval(TimeInterval(V3.pairWindowSeconds + 10))
                while Date() < deadline && !Task.isCancelled {
                    guard let (ws, wd) = try? await request(t, "GET", "/wait?session_id=\(sidS)", body: nil) else {
                        try? await Task.sleep(nanoseconds: 500_000_000)
                        continue
                    }
                    switch ws {
                    case 200:
                        guard let wo = V3.parseObject(wd), let n = (wo["nonce"] as? String).flatMap({ V3.b64uDecode($0, length: 12) }),
                              let sealed = (wo["sealed"] as? String).flatMap({ V3.b64uDecode($0) }),
                              let pt = try? V3.openGrant(kSeal: kSeal, th: th, nonce: n, sealed: sealed),
                              let g = V3.Grant.parse(pt) else { return .failed("grant rejected") }
                        return .granted(g)
                    case 403: return .denied
                    case 410: return .expired
                    case 404: return .notFound
                    case 504, 503, 202: continue   // relay long-poll timeout / owner busy: re-poll
                    default:
                        try? await Task.sleep(nanoseconds: 500_000_000)
                    }
                }
                return .expired
            }
            return .success((sas, wait))
        } catch {
            return .failure(.failed(error.localizedDescription))
        }
    }
}
