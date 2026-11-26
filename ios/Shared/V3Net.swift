import CryptoKit
import Foundation

// iOS transport layer for PROTOCOL_V3 (§5 signed requests, §5.3 clock,
// §5.4 SSE, §7.3 joiner, §12 storage, §15.3 clean migration). Foundation +
// CryptoKit only, so `ios/tests/run-tests.sh` drives exactly this code
// against the real Go `polaclip-relay`. Never compiled into PolaClipKeyboard.

// MARK: - Clock (§5.3)

/// Thread-safe server clock offset shared by every request and envelope.
final class V3ClockBox: @unchecked Sendable {
    private let lock = NSLock()
    private var clock = V3Clock()

    func now() -> Int64 { lock.lock(); defer { lock.unlock() }; return clock.now() }
    var offset: Int64 { lock.lock(); defer { lock.unlock() }; return clock.offset }

    func update(serverTs: Int64, sent: Date, received: Date) {
        lock.lock(); defer { lock.unlock() }
        clock.update(serverTs: serverTs, sent: sent, received: received)
    }
}

// MARK: - Signed HTTP endpoint (relay `/r/{room}` or owner LAN hub / desktop inbox)

struct V3Response: Sendable {
    let status: Int
    let body: Data
    let headers: [String: String]

    var json: V3.JSONObject? { V3.parseObject(body) }
    var error: String? { json?["error"] as? String }
    var isQuota: Bool { status == 429 && error == "quota" }
    var quotaLimit: String? { isQuota ? json?["limit"] as? String : nil }
}

struct V3Endpoint: Sendable {
    /// Normalized service base (§5.1), may include a path prefix that is never signed.
    let base: String
    /// `"/r/<room_id>"` on a relay, `""` on a LAN hub / inbox.
    let prefix: String
    let deviceID: String
    let devKey: Data
    var ownerKey: Data? = nil
    var adminKey: Data? = nil
    var grp = false
    let clock: V3ClockBox

    var session: URLSession { V3HTTP.session(for: base, sse: false) }

    func signedPath(_ route: String) -> String { prefix + "/api/" + route }

    func makeRequest(_ method: String, _ route: String, query: String = "", body: Data? = nil, owner: Bool = false,
                     admin: Bool = false, timeout: TimeInterval = 15, extraHeaders: [String: String] = [:]) -> URLRequest? {
        let path = signedPath(route)
        guard let url = URL(string: base + path + (query.isEmpty ? "" : "?" + query)) else { return nil }
        var r = URLRequest(url: url)
        r.httpMethod = method
        r.timeoutInterval = timeout
        r.assumesHTTP3Capable = false
        let b = body ?? Data()
        if body != nil {
            r.httpBody = b
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let h = V3.signHeaders(method: method, path: path, rawQuery: query, body: b, deviceID: deviceID, deviceKey: devKey,
                               ownerKey: owner ? ownerKey : nil, adminKey: admin ? adminKey : nil, grp: grp, ts: clock.now())
        for (k, v) in h.merging(extraHeaders, uniquingKeysWith: { a, _ in a }) { r.setValue(v, forHTTPHeaderField: k) }
        return r
    }

    /// One signed call; a 401 `stale_ts` corrects the clock and retries once (§5.3).
    func call(_ method: String, _ route: String, query: String = "", body: Data? = nil, owner: Bool = false,
              admin: Bool = false, timeout: TimeInterval = 15) async throws -> V3Response {
        var attempt = 0
        while true {
            guard let req = makeRequest(method, route, query: query, body: body, owner: owner, admin: admin, timeout: timeout) else {
                throw V3.Failure.format
            }
            let sent = Date()
            let (data, resp) = try await V3HTTP.readBody(req, using: session, limit: 18 * 1024 * 1024)
            let http = resp as? HTTPURLResponse
            var headers: [String: String] = [:]
            for (k, v) in http?.allHeaderFields ?? [:] { headers[String(describing: k).lowercased()] = String(describing: v) }
            let r = V3Response(status: http?.statusCode ?? 0, body: data, headers: headers)
            if r.status == 401, r.error == "stale_ts", attempt == 0, let st = headers["x-pola-server-ts"].flatMap({ Int64($0) }) {
                clock.update(serverTs: st, sent: sent, received: Date())
                attempt += 1
                continue
            }
            return r
        }
    }

    /// `GET {base}/api/health` (unsigned).
    static func health(base: String, clock: V3ClockBox?, timeout: TimeInterval = 6) async throws -> V3.JSONObject {
        guard let url = URL(string: base + "/api/health") else { throw V3.Failure.format }
        var r = URLRequest(url: url)
        r.timeoutInterval = timeout
        r.assumesHTTP3Capable = false
        let sent = Date()
        let (d, resp) = try await V3HTTP.readBody(r, using: V3HTTP.session(for: base, sse: false), limit: 64 * 1024)
        guard (resp as? HTTPURLResponse)?.statusCode == 200, let o = V3.parseObject(d) else { throw V3.Failure.format }
        if let ts = V3.int(o["ts"]) { clock?.update(serverTs: ts, sent: sent, received: Date()) }
        return o
    }
}

/// Parsed SSE event.
struct V3SSEEvent: Sendable { let type: String; let data: Data }

enum V3HTTP {
    /// LAN / loopback targets bypass any configured proxy.
    static func isDirect(_ base: String) -> Bool {
        guard let host = URL(string: base)?.host?.lowercased() else { return false }
        return V3.isLoopbackHost(host) || V3.lanHostOK(host)
    }

    private static func make(proxy: Bool, sse: Bool) -> URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        if !proxy { cfg.connectionProxyDictionary = [:] }
        cfg.timeoutIntervalForRequest = sse ? 45 : 30
        if sse { cfg.timeoutIntervalForResource = 0 }
        cfg.httpCookieStorage = nil
        cfg.urlCache = nil
        cfg.waitsForConnectivity = false
        return URLSession(configuration: cfg)
    }

    private static let directSSE = make(proxy: false, sse: true)
    private static let proxySSE = make(proxy: true, sse: true)
    private static let directRest = make(proxy: false, sse: false)
    private static let proxyRest = make(proxy: true, sse: false)

    static func session(for base: String, sse: Bool) -> URLSession {
        let d = isDirect(base)
        return sse ? (d ? directSSE : proxySSE) : (d ? directRest : proxyRest)
    }

    static func readBody(_ request: URLRequest, using session: URLSession, limit: Int) async throws -> (Data, URLResponse) {
        let (stream, response) = try await session.bytes(for: request)
        guard response.expectedContentLength <= Int64(limit) else { throw V3.Failure.format }
        var body = Data()
        for try await byte in stream {
            guard body.count < limit else { throw V3.Failure.format }
            body.append(byte)
        }
        return (body, response)
    }

    /// The 250 ms LAN probe session (§9.3).
    static let probe: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.connectionProxyDictionary = [:]
        cfg.timeoutIntervalForRequest = 0.25
        cfg.timeoutIntervalForResource = 1
        cfg.httpCookieStorage = nil
        cfg.urlCache = nil
        return URLSession(configuration: cfg)
    }()

    /// Reads an SSE stream line by line, yielding complete events.
    static func readEvents(_ bytes: URLSession.AsyncBytes, _ onEvent: (V3SSEEvent) async -> Bool) async throws {
        // A full-size encrypted image is base64url encoded on one SSE data line.
        let maxLineBytes = 18 * 1024 * 1024
        let maxEventBytes = maxLineBytes - 5
        var type = ""
        var data = ""
        var lineBytes = Data()
        for try await byte in bytes {
            if byte != 10 {
                guard lineBytes.count < maxLineBytes else { return }
                lineBytes.append(byte)
                continue
            }
            if lineBytes.last == 13 { lineBytes.removeLast() }
            guard let line = String(data: lineBytes, encoding: .utf8) else { return }
            lineBytes.removeAll(keepingCapacity: true)
            if Task.isCancelled { return }
            if line.hasPrefix("event:") {
                type = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
            } else if line.hasPrefix("data:") {
                data += line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                guard data.utf8.count <= maxEventBytes else { return }
                let keepGoing = await onEvent(V3SSEEvent(type: type.isEmpty ? "message" : type, data: Data(data.utf8)))
                type = ""
                data = ""
                if !keepGoing { return }
            } else if line.isEmpty {
                type = ""
                data = ""
            }
        }
    }
}

// MARK: - Joiner (§7.3)

/// New-device side of §7.3 over any transport: relay invite slot
/// (`{relay}/r/{room}/api/pair/{sid}`), LAN hub invite (`{hub}/api/pair/{sid}`)
/// or LAN hub `lan` mode (`{hub}/api/pair`). iOS is always the joiner.
struct V3Joiner {
    struct Transport: Sendable {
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

    init(name: String, platform: String = "ios", mode: String, inviteToken: Data?) {
        var clean = ""
        for ch in name where clean.utf8.count + String(ch).utf8.count <= V3.maxPairName { clean.append(ch) }
        self.name = clean.isEmpty ? "iPhone" : clean
        self.platform = platform
        self.mode = mode
        secret = mode == "invite" ? (inviteToken ?? Data()) : Data()
    }

    private func request(_ t: Transport, _ method: String, _ suffix: String, body: Data?) async throws -> (Int, Data) {
        guard let url = URL(string: t.pairBase + suffix) else { throw V3.Failure.format }
        var r = URLRequest(url: url)
        r.httpMethod = method
        r.timeoutInterval = method == "GET" ? 40 : 15
        r.assumesHTTP3Capable = false
        if let body { r.httpBody = body; r.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        if let s = t.slotToken { r.setValue(V3.b64u(s), forHTTPHeaderField: "X-Pola-Slot-Token") }
        let (d, resp) = try await V3HTTP.readBody(r, using: t.session, limit: 256 * 1024)
        return ((resp as? HTTPURLResponse)?.statusCode ?? 0, d)
    }

    typealias Wait = @Sendable () async -> Outcome

    /// commit → reveal (verifies `proof_H`); on success returns the 6-digit
    /// SAS to display plus a continuation that long-polls `wait` and opens the grant.
    func start(_ t: Transport) async -> Result<(sas: String, wait: Wait), Outcome> {
        let EJ = eJ.publicKey.x963Representation
        let commit = V3.pairCommit(EJ: EJ, nJ: nJ)
        let cbody = Data(("{\"v\":3,\"commit\":\"\(V3.b64u(commit))\",\"name\":\(V3.jsonString(name)),"
            + "\"platform\":\"\(platform)\",\"mode\":\"\(mode)\"}").utf8)
        do {
            let (st, d) = try await request(t, "POST", "/commit", body: cbody)
            if st == 429 { return .failure(.quota) }
            if st == 404 { return .failure(.notFound) }
            guard st == 200, let o = V3.parseObject(d), let sidS = o["session_id"] as? String,
                  let sid = V3.b64uDecode(sidS, length: 16),
                  let EH = (o["EH"] as? String).flatMap({ V3.b64uDecode($0, length: 65) }),
                  let nH = (o["nH"] as? String).flatMap({ V3.b64uDecode($0, length: 16) }) else {
                return .failure(.failed("commit HTTP \(st)"))
            }
            let (_, dh) = try V3.ecdh(eJ, peer: EH)
            let th = V3.transcript(sid: sid, EH: EH, nH: nH, EJ: EJ, nJ: nJ, name: name, platform: platform, mode: mode)
            let k = V3.pairKeys(th: th, dh: dh, s: secret)
            let pj = V3.proofJ(kConfirm: k.confirm, th: th)
            let rbody = Data("{\"session_id\":\"\(sidS)\",\"EJ\":\"\(V3.b64u(EJ))\",\"nJ\":\"\(V3.b64u(nJ))\",\"proof_J\":\"\(V3.b64u(pj))\"}".utf8)
            let (rst, rd) = try await request(t, "POST", "/reveal", body: rbody)
            if rst == 404 { return .failure(.notFound) }
            if rst == 429 { return .failure(.quota) }
            guard rst == 202, let ro = V3.parseObject(rd),
                  let ph = (ro["proof_H"] as? String).flatMap({ V3.b64uDecode($0, length: 32) }),
                  V3.equal(ph, V3.proofH(kConfirm: k.confirm, th: th)) else {
                return .failure(.failed("reveal HTTP \(rst)"))
            }
            let sas = V3.sas(th: th, dh: dh)
            let kSeal = k.seal
            let wait: Wait = {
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

// MARK: - Member group state (§6.1, §12)

/// Everything this phone holds for its one v3 group. iOS is always a
/// `member` (the single owner is a desktop host, N1), so there is no
/// `owner_secret` and no full roster of device secrets here.
struct V3GroupState: Codable, Equatable, Sendable {
    var roomID: String
    var deviceID: String
    var deviceSecret: Data
    /// Current epoch only (§3.3): replaced, never accumulated, on rekey.
    var groupSecret: Data
    var epoch: UInt32
    var rosterRev: UInt64
    var roster: [V3.RosterEntry]
    var ownerDeviceID: String
    /// Relay base from the grant ("" = LAN-only group). The grant always wins (§7.4, §11.1).
    var relay: String
    /// Owner LAN hub base from the grant ("" = relay-only).
    var hub: String
    /// The relay closed this room (§10.5.3): keep keys, stop relay sync.
    var relayClosed = false

    init(grant g: V3.Grant) {
        roomID = g.roomID
        deviceID = g.deviceID
        deviceSecret = g.deviceSecret
        groupSecret = g.groupSecret
        epoch = g.keyEpoch
        rosterRev = g.rosterRev
        roster = g.roster
        ownerDeviceID = g.ownerDeviceID
        relay = g.relay
        hub = g.hub
    }

    func groupKeys() throws -> V3.GroupKeys { try V3.groupKeys(roomID: roomID, groupSecret: groupSecret, epoch: epoch) }
    func deviceKeys() throws -> V3.DeviceKeys { try V3.deviceKeys(roomID: roomID, deviceID: deviceID, deviceSecret: deviceSecret) }
    func name(of id: String) -> String? { roster.first { $0.deviceID == id }?.name }
    var ownerName: String { name(of: ownerDeviceID) ?? "主机" }
}

/// Where v3 credentials live. Production: the main-app Keychain group
/// (`AfterFirstUnlockThisDeviceOnly`, never synced, unreachable by the
/// keyboard extension). Tests: memory.
protocol V3CredentialStore: AnyObject {
    func load() -> V3GroupState?
    @discardableResult func save(_ s: V3GroupState) -> Bool
    func wipe()
}

final class V3KeychainStore: V3CredentialStore {
    static let account = "v3-group"

    func load() -> V3GroupState? {
        guard let d = PolaClipKeychain.readData(account: Self.account) else { return nil }
        return try? JSONDecoder().decode(V3GroupState.self, from: d)
    }

    @discardableResult
    func save(_ s: V3GroupState) -> Bool {
        guard let d = try? JSONEncoder().encode(s) else { return false }
        return PolaClipKeychain.writeData(d, account: Self.account)
    }

    func wipe() { PolaClipKeychain.delete(account: Self.account) }
}

final class V3MemoryStore: V3CredentialStore {
    private(set) var state: V3GroupState?
    func load() -> V3GroupState? { state }
    @discardableResult func save(_ s: V3GroupState) -> Bool { state = s; return true }
    func wipe() { state = nil }
}

// MARK: - v2 → v3 clean migration (§15.3)

enum V3Migration {
    static let notice = "PolaClip 已升级为端到端加密，请重新配对"
    /// v2 hub / v2.1 relay preference keys in the App Group defaults.
    static let legacyDefaults = ["hubURL", "token", "e2eeRelayURL", "e2eeRoomID", "lastClipID", "hubInstanceID", "deviceID"]

    /// Wipes every v2 / v2.1 pairing artifact (defaults + Keychain via
    /// `legacyKeychainWipe`). Returns true when anything was found.
    @discardableResult
    static func wipeLegacy(defaults: UserDefaults, legacyKeychainWipe: () -> Bool) -> Bool {
        var found = false
        for k in legacyDefaults where defaults.object(forKey: k) != nil {
            // An empty hub list / zero cursor / a bare UUID was not a pairing.
            let pairingKey = ["hubURL", "token", "e2eeRelayURL", "e2eeRoomID"].contains(k)
            if pairingKey, !(defaults.string(forKey: k) ?? "").isEmpty { found = true }
            defaults.removeObject(forKey: k)
        }
        if legacyKeychainWipe() { found = true }
        return found
    }
}
