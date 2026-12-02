import Darwin
import Foundation
import Security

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

// MARK: - Signed HTTP endpoint (relay `/r/{room}` or LAN hub)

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
            let (data, resp) = try await V3HTTP.cappedData(for: req, session: session)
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
        let (d, resp) = try await V3HTTP.cappedData(for: r, session: V3HTTP.session(for: base, sse: false))
        guard (resp as? HTTPURLResponse)?.statusCode == 200, let o = V3.parseObject(d) else { throw V3.Failure.format }
        if let ts = V3.int(o["ts"]) { clock?.update(serverTs: ts, sent: sent, received: Date()) }
        return o
    }
}

/// Parsed SSE event.
struct V3SSEEvent: Sendable { let type: String; let data: Data }

enum V3HTTP {
    /// Response bodies and single SSE lines are bounded at the protocol's
    /// own message cap — nothing legitimate is larger.
    static let maxResponseBytes = V3.maxBody + 4096
    static let maxSSELineBytes = V3.maxBody + 4096

    /// Reads a bounded response body (audit #7).
    static func cappedData(for req: URLRequest, session: URLSession, limit: Int = maxResponseBytes) async throws -> (Data, URLResponse) {
        let (bytes, resp) = try await session.bytes(for: req)
        guard resp.expectedContentLength <= limit else { bytes.task.cancel(); throw V3.Failure.format }
        var data = Data()
        data.reserveCapacity(min(limit, 64 * 1024))
        for try await b in bytes {
            guard data.count < limit else { bytes.task.cancel(); throw V3.Failure.format }
            data.append(b)
        }
        return (data, resp)
    }

    static func isDirect(_ base: String) -> Bool {
        guard let host = URL(string: base)?.host?.lowercased() else { return false }
        return V3.isLoopbackHost(host) || V3.lanHostOK(host)
    }

    private static func make(proxy: Bool, sse: Bool) -> URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        if !proxy { cfg.connectionProxyDictionary = [:] }
        cfg.timeoutIntervalForRequest = sse ? 25 : 30
        if sse { cfg.timeoutIntervalForResource = 0 }
        cfg.httpCookieStorage = nil
        cfg.urlCache = nil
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

    /// A 250 ms LAN probe session (§9.3).
    static let probe: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.connectionProxyDictionary = [:]
        cfg.timeoutIntervalForRequest = 0.25
        cfg.timeoutIntervalForResource = 1
        return URLSession(configuration: cfg)
    }()

    /// Byte-level SSE line splitter with a hard per-line cap (audit #7):
    /// `bytes.lines` would buffer an unbounded line first.
    struct LinePump {
        var buf = Data()
        mutating func feed(_ b: UInt8) throws -> String? {
            if b == 0x0A {
                let s = String(decoding: buf, as: UTF8.self)
                buf.removeAll(keepingCapacity: true)
                return s.hasSuffix("\r") ? String(s.dropLast()) : s
            }
            buf.append(b)
            if buf.count > V3HTTP.maxSSELineBytes { throw V3.Failure.format }
            return nil
        }
    }

    /// Reads an SSE stream line by line, yielding complete events.
    static func readEvents(_ bytes: URLSession.AsyncBytes, _ onEvent: (V3SSEEvent) async -> Bool) async throws {
        var type = ""
        var data = ""
        var pump = LinePump()
        for try await byte in bytes {
            if Task.isCancelled { return }
            guard let line = try pump.feed(byte) else { continue }
            if line.hasPrefix("event:") {
                type = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
            } else if line.hasPrefix("data:") {
                data += line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                // Dispatch as soon as data is in; blank separators may be absent.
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

// MARK: - Persisted group state (§6.1, §12)

/// Owner-only full roster record (never uploaded).
struct V3MemberRecord: Codable, Equatable, Sendable {
    var deviceID: String
    var name: String
    var platform: String
    var deviceSecret: Data
    var createdAt: String
    var revokedAt: String?

    var deviceSecretHash: String { V3.deviceSecretHash(deviceSecret) }
}

/// Everything this device needs for one v3 group. Stored only in the
/// Keychain (signed builds) or a 0600 file (dev / tests).
struct V3GroupState: Codable, Equatable, Sendable {
    var roomID: String
    var deviceID: String
    var deviceSecret: Data
    var groupSecret: Data
    var epoch: UInt32
    var rosterRev: UInt64
    var roster: [V3.RosterEntry]
    var ownerDeviceID: String
    /// Relay base ("" = LAN-only group). From the grant on members.
    var relay: String
    /// Owner LAN hub base for members ("" on the owner / relay-only).
    var hub: String
    // —— owner only ——
    var ownerSecret: Data? = nil
    var members: [V3MemberRecord] = []
    var revoked: [String] = []
    /// LAN hub mailbox (owner): device_id → latest rekey / roster message JSON.
    var hubRekey: [String: String] = [:]
    var hubRoster: [String: String] = [:]
    /// The relay closed this room (§10.5.3): keep keys, stop relay sync.
    var relayClosed = false

    var isOwner: Bool { ownerSecret != nil && deviceID == ownerDeviceID }

    func groupKeys() throws -> V3.GroupKeys { try V3.groupKeys(roomID: roomID, groupSecret: groupSecret, epoch: epoch) }
    func deviceKeys() throws -> V3.DeviceKeys { try V3.deviceKeys(roomID: roomID, deviceID: deviceID, deviceSecret: deviceSecret) }
    func ownerKeys() throws -> V3.OwnerKeys? {
        guard let s = ownerSecret else { return nil }
        return try V3.ownerKeys(roomID: roomID, ownerSecret: s)
    }

    var activeMembers: [V3MemberRecord] { members.filter { $0.revokedAt == nil } }

    func name(of id: String) -> String? { roster.first { $0.deviceID == id }?.name }
}

enum V3SecureStore {
    static let fileName = "v3-group.json"
    private static let service = AppIdentity.keychainService + ".v3"
    private static let account = "group"

    /// True inside the Developer-ID-signed bundle (stable designated
    /// requirement → no keychain prompts on update). Tests / `swift run` use the 0600 file.
    static let keychainAvailable: Bool = {
        guard Bundle.main.bundleIdentifier == AppIdentity.bundleID else { return false }
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return false }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return false }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as? [String: Any] else { return false }
        return (dict[kSecCodeInfoTeamIdentifier as String] as? String)?.isEmpty == false
    }()

    static func load(directory: URL, keychain: Bool = keychainAvailable) -> V3GroupState? {
        let data = keychain ? keychainRead() : SecretFile.read(directory.appendingPathComponent(fileName))
        guard let data else { return nil }
        return try? JSONDecoder().decode(V3GroupState.self, from: data)
    }

    @discardableResult
    static func save(_ s: V3GroupState, directory: URL, keychain: Bool = keychainAvailable) -> Bool {
        guard let data = try? JSONEncoder().encode(s) else { return false }
        return keychain ? keychainWrite(data) : SecretFile.write(data, to: directory.appendingPathComponent(fileName), dir: directory)
    }

    static func wipe(directory: URL, keychain: Bool = keychainAvailable) {
        if keychain { SecItemDelete(baseQuery as CFDictionary) }
        SecretFile.remove(directory.appendingPathComponent(fileName))
    }

    private static var baseQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    private static func keychainRead() -> Data? {
        var q = baseQuery
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        return SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess ? out as? Data : nil
    }

    private static func keychainWrite(_ data: Data) -> Bool {
        let attrs: [String: Any] = [kSecValueData as String: data,
                                    kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
                                    kSecAttrSynchronizable as String: false]
        if SecItemUpdate(baseQuery as CFDictionary, attrs as CFDictionary) == errSecSuccess { return true }
        var add = baseQuery
        add.merge(attrs) { _, b in b }
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }
}

/// 0600 files in a 0700 folder, atomic rename.
enum SecretFile {
    static var defaultDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("PolaClip", isDirectory: true)
    }

    static func read(_ url: URL) -> Data? {
        guard let d = try? Data(contentsOf: url), !d.isEmpty else { return nil }
        chmod(url.path, 0o600)
        return d
    }

    @discardableResult
    static func write(_ data: Data, to file: URL, dir: URL) -> Bool {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        chmod(dir.path, 0o700)
        let tmp = dir.appendingPathComponent(".tmp.\(UUID().uuidString.prefix(8))")
        let fd = open(tmp.path, O_WRONLY | O_CREAT | O_EXCL | O_TRUNC, 0o600)
        guard fd >= 0 else { return false }
        let written = data.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
        fchmod(fd, 0o600)
        fsync(fd)
        close(fd)
        guard written == data.count, rename(tmp.path, file.path) == 0 else { unlink(tmp.path); return false }
        return true
    }

    static func remove(_ url: URL) {
        if FileManager.default.fileExists(atPath: url.path) { unlink(url.path) }
    }
}

// MARK: - v2 → v3 clean migration (§15.3)

enum V3Migration {
    static var notice: String { L10n.tr("PolaClip 已升级为端到端加密，请重新配对") }
    /// v2 / v2.1 secret files and preference keys.
    static let legacyFiles = ["token", "sync-token", "e2ee-key"]
    static let legacyDefaults = ["sync.hubURL", "sync.lastWorkingHub", "sync.e2eeRelay", "sync.e2eeRoomID", "sync.hostMode",
                                 "sync.hostPort"]

    /// Wipes every v2 pairing artifact. True when anything was found.
    @discardableResult
    static func wipeLegacy(directory: URL, defaults: UserDefaults, keychain: Bool) -> Bool {
        var found = false
        for name in legacyFiles {
            let u = directory.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: u.path) { found = true; SecretFile.remove(u) }
        }
        for k in legacyDefaults where defaults.object(forKey: k) != nil {
            if k == "sync.hubURL", (defaults.string(forKey: k) ?? "").isEmpty { defaults.removeObject(forKey: k); continue }
            if k == "sync.hostMode", !defaults.bool(forKey: k) { defaults.removeObject(forKey: k); continue }
            if k == "sync.hostPort" { defaults.removeObject(forKey: k); continue }
            found = true
            defaults.removeObject(forKey: k)
        }
        if keychain {
            let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: AppIdentity.keychainService,
                                    kSecAttrAccount as String: "sync-token"]
            if SecItemDelete(q as CFDictionary) == errSecSuccess { found = true }
        }
        return found
    }
}
