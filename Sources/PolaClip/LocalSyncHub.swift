import Foundation
import Network

/// Thread-safe holder of the current §7 pairing window, shared by the LAN
/// hub (its own queue) and the relay `pair` event handler (main actor).
final class V3PairBox: @unchecked Sendable {
    private let lock = NSLock()
    private var window: V3PairWindow?
    /// `sid` of the invite slot (relay or `via=lan`), b64u.
    private(set) var inviteSID: String = ""
    var onChange: (@Sendable () -> Void)?

    func open(_ w: V3PairWindow, sid: String) {
        lock.lock(); window = w; inviteSID = sid; lock.unlock()
        onChange?()
    }

    func close() {
        lock.lock(); window?.close(); lock.unlock()
        onChange?()
    }

    func clear() { lock.lock(); window = nil; inviteSID = ""; lock.unlock(); onChange?() }

    func with<T>(_ f: (inout V3PairWindow?) -> T) -> T {
        lock.lock()
        let r = f(&window)
        lock.unlock()
        onChange?()
        return r
    }

    func read<T>(_ f: (V3PairWindow?) -> T) -> T { lock.lock(); defer { lock.unlock() }; return f(window) }
}

/// PolaClip Protocol v3 LAN server (§9.5, §10.3), Network.framework only.
/// - `.ownerHub`: the single owner's LAN hub — per-device `lan_auth_key`
///   HMAC auth, owner-sig verification, SSE, in-memory history, mailbox,
///   windowed pairing (`lan` + `invite` with slot token), plus the
///   `grp`-signed direct inbox for the owner itself.
/// - `.inbox`: a member's direct LAN inbox — only `/api/health`,
///   `/api/lan/hello` and a `grp`-signed `POST /api/clip`.
/// There is no web page, no `?token=`, no Bearer, no plaintext clip path,
/// no PIN and no v2 `/api/pair/exchange`.
final class LocalSyncHub: @unchecked Sendable {
    enum Mode: Sendable { case ownerHub, inbox }

    /// Everything the hub needs to authenticate, refreshed by CrossSync on
    /// every epoch / roster change.
    struct Context: Sendable {
        var roomID: String
        var selfDeviceID: String
        var ownerDeviceID: String
        var epoch: UInt32
        var rosterRev: UInt64
        var groupMac: Data
        var rosterIDs: Set<String>
        /// owner hub: device_id → lan_auth_key of every non-revoked member.
        var lanKeys: [String: Data] = [:]
        var ownerAuthLan: Data? = nil
        var revoked: Set<String> = []
        var rekey: [String: String] = [:]
        var roster: [String: String] = [:]
    }

    let mode: Mode
    private let queue = DispatchQueue(label: "io.github.ctrixin.polaclip.v3-hub")
    private var listener: NWListener?
    private let preferredPort: UInt16
    private var bindAttempt = 0
    private var hasBound = false
    static let maxPortFallbackAttempts = 8
    private(set) var port: UInt16 = 0
    private var ctx: Context
    private var pingTimer: DispatchSourceTimer?
    private let bootID = V3.b64u(V3.random(6))
    private let instanceID = V3.b64u(V3.random(8))
    private var nextN: Int64 = 0
    private var history: [(id: String, n: Int64, at: Date, sender: String, full: Data)] = []
    private var nonces: [String: [String: Date]] = [:]
    /// Queue-confined ISO-8601 formatter: avoids ~100x per-clip/per-subscriber ICU allocation cost.
    private let isoFormatter = ISO8601DateFormatter()
    /// Lock-guarded RFC-7231 HTTP date formatter reused across all replies (thread-safe).
    private static let httpDateLock = NSLock()
    private static let sharedHTTPDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "GMT")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        return f
    }()
    /// Reference-backed byte accumulator so multi-MB chunked reads append in-place O(N) without CoW reallocation.
    private final class BodyBuffer {
        var data: Data
        init(_ initial: Data = Data()) { self.data = initial }
    }

    let pairBox: V3PairBox?

    static let maxConnections = 64
    static let maxHistory = 24
    static let historyWindow: TimeInterval = 600
    static let requestReadTimeout: TimeInterval = 10
    static let bodyReadTimeout: TimeInterval = 60
    static let maxPendingBytesPerSubscriber = 48 << 20

    // —— callbacks (called on the hub queue) ——
    var onListenerReady: (@Sendable (UInt16) -> Void)?
    var onListenerFailed: (@Sendable (String) -> Void)?
    /// A clip for this device. `grp`: arrived via the direct inbox. Return
    /// true when it decrypted and passed §4.6 (inbox answers 200 / 400).
    var onClip: (@Sendable (Data, Bool) -> Bool)?
    /// A request was authenticated with a per-device key.
    var onAuthenticated: (@Sendable (String) -> Void)?
    /// owner hub: a member left (§6.6) → the owner rotates the epoch.
    var onLeave: (@Sendable (String) -> Void)?
    /// online devices changed (owner hub).
    var onDevicesChanged: (@Sendable ([LocalSyncHub.DeviceView]) -> Void)?

    struct DeviceView: Sendable, Equatable {
        let deviceID: String
        let role: String
        let online: Bool
        let connectedAt: String
        let lanHint: String
        var json: String {
            "{\"device_id\":\"\(deviceID)\",\"role\":\"\(role)\",\"online\":\(online),\"connected_at\":\(V3.jsonString(connectedAt)),\"lan_hint\":\(V3.jsonString(lanHint))}"
        }
    }

    private final class Conn {
        let conn: NWConnection
        var deadline: DispatchWorkItem?
        init(_ c: NWConnection) { conn = c }
    }
    private var connections: [ObjectIdentifier: Conn] = [:]

    private final class Sub {
        let conn: NWConnection
        let deviceID: String
        let lanHint: String
        let connectedAt: String
        var pending = 0
        init(conn: NWConnection, deviceID: String, lanHint: String, connectedAt: String) {
            self.conn = conn
            self.deviceID = deviceID
            self.lanHint = lanHint
            self.connectedAt = connectedAt
        }
    }
    private var subs: [ObjectIdentifier: Sub] = [:]

    init(mode: Mode, port: UInt16, context: Context, pairBox: V3PairBox? = nil) {
        self.mode = mode
        preferredPort = port
        ctx = context
        self.pairBox = mode == .ownerHub ? pairBox : nil
    }

    var openConnectionCount: Int { queue.sync { connections.count } }

    // MARK: Lifecycle

    func start() -> Bool {
        queue.sync {
            bindAttempt = 0
            hasBound = false
            return startListener(on: preferredPort)
        }
    }

    private func startListener(on candidate: UInt16) -> Bool {
        do {
            let l: NWListener
            if candidate == 0 { l = try NWListener(using: .tcp) } else {
                guard let p = NWEndpoint.Port(rawValue: candidate) else { return false }
                l = try NWListener(using: .tcp, on: p)
            }
            l.stateUpdateHandler = { [weak self, weak l] state in
                guard let self, let l, self.listener === l else { return }
                switch state {
                case .ready:
                    self.hasBound = true
                    self.port = l.port?.rawValue ?? candidate
                    if self.pingTimer == nil {
                        let t = DispatchSource.makeTimerSource(queue: self.queue)
                        t.schedule(deadline: .now() + 20, repeating: 20)
                        t.setEventHandler { [weak self] in self?.broadcastRaw(Data(": ping\n\n".utf8)) }
                        t.resume()
                        self.pingTimer = t
                    }
                    self.onListenerReady?(self.port)
                case .failed(let err):
                    l.cancel()
                    if self.listener === l { self.listener = nil }
                    if !self.hasBound, self.preferredPort > 0, self.bindAttempt < Self.maxPortFallbackAttempts {
                        let next = UInt32(self.preferredPort) + UInt32(self.bindAttempt + 1)
                        if next <= UInt32(UInt16.max) {
                            self.bindAttempt += 1
                            if self.startListener(on: UInt16(next)) { return }
                        }
                    }
                    self.onListenerFailed?(err.localizedDescription)
                default: break
                }
            }
            l.newConnectionHandler = { [weak self] c in self?.accept(c) }
            l.start(queue: queue)
            listener = l
            return true
        } catch { return false }
    }

    func stop() {
        // Teardown must complete before the owner can start another hub.  In
        // particular, XCTest creates successive LAN groups on the same fixed
        // port; an asynchronous cancel leaves the old listener bound long
        // enough for the next group to miss its ready callback.
        queue.sync { [weak self] in
            guard let self else { return }
            self.pingTimer?.cancel(); self.pingTimer = nil
            self.listener?.cancel(); self.listener = nil
            for (_, s) in self.subs { s.conn.cancel() }
            self.subs.removeAll()
            for (_, c) in self.connections { c.deadline?.cancel(); c.conn.cancel() }
            self.connections.removeAll()
            self.pendingAuth.removeAll()
        }
    }

    /// New keys / roster / epoch. Clears history from older epochs.
    func update(context: Context) {
        queue.async { [weak self] in
            guard let self else { return }
            if context.epoch != self.ctx.epoch { self.history.removeAll() }
            self.ctx = context
            // Drop streams of devices no longer allowed and broadcast updated roster
            // (removing from `subs` before `cancel()` previously prevented the cancel
            // handler from triggering `broadcastDevices`, leaving ghost online peers).
            var droppedAny = false
            for (k, s) in self.subs where context.lanKeys[s.deviceID] == nil {
                s.conn.cancel()
                self.subs.removeValue(forKey: k)
                droppedAny = true
            }
            // Prune nonce caches for revoked or removed devices to prevent unbounded map growth.
            self.pruneNonceMap(now: Date())
            if droppedAny { self.broadcastDevices(left: nil) }
        }
    }

    /// owner: kick / leave → `event: revoked` to that device's streams (§6.4-6).
    func revoke(deviceID: String, reason: String) {
        queue.async { [weak self] in
            guard let self else { return }
            let frame = Self.frame("revoked", "{\"reason\":\"\(reason)\",\"device_id\":\"\(deviceID)\"}")
            for (k, s) in self.subs where s.deviceID == deviceID {
                s.conn.send(content: frame, completion: .contentProcessed { _ in s.conn.cancel() })
                self.subs.removeValue(forKey: k)
            }
            self.nonces.removeValue(forKey: "d:" + deviceID)
            self.nonces.removeValue(forKey: "g:" + deviceID)
            self.broadcastDevices(left: deviceID)
        }
    }

    private func pruneNonceMap(now: Date) {
        for (scope, entries) in nonces {
            let dev = String(scope.dropFirst(2))
            if ctx.revoked.contains(dev) || (!ctx.rosterIDs.contains(dev) && ctx.lanKeys[dev] == nil) {
                nonces.removeValue(forKey: scope)
                continue
            }
            let live = entries.filter { $0.value > now }
            if live.isEmpty { nonces.removeValue(forKey: scope) }
            else if live.count != entries.count { nonces[scope] = live }
        }
    }

    /// owner: an envelope this Mac sent (or received from the relay) to the
    /// hub's LAN subscribers, plus history when shared.
    func publish(envelope e: V3.Envelope, from sender: String) {
        queue.async { [weak self] in self?.store(e, sender: sender) }
    }

    /// owner: tells subscribed members to fetch `/api/mailbox`.
    func notifyMailbox(deviceIDs: [String], epoch: UInt32, rosterRev: UInt64) {
        queue.async { [weak self] in
            guard let self else { return }
            let f = Self.frame("mailbox", "{\"key_epoch\":\(epoch),\"roster_rev\":\(rosterRev)}")
            for s in self.subs.values where deviceIDs.contains(s.deviceID) { self.send(f, to: s) }
        }
    }

    func devices() -> [DeviceView] { queue.sync { deviceList() } }

    // MARK: Connections

    private func accept(_ c: NWConnection) {
        let key = ObjectIdentifier(c)
        guard connections.count < Self.maxConnections else {
            c.start(queue: queue)
            reply(c, 503, "{\"error\":\"busy\"}")
            return
        }
        connections[key] = Conn(c)
        c.stateUpdateHandler = { [weak self] st in
            switch st {
            case .cancelled, .failed:
                self?.connections.removeValue(forKey: key)?.deadline?.cancel()
                self?.pendingAuth.remove(key)
                if self?.subs.removeValue(forKey: key) != nil { self?.broadcastDevices(left: nil) }
            default: break
            }
        }
        c.start(queue: queue)
        arm(key, Self.requestReadTimeout)
        receive(c, BodyBuffer())
    }

    private func arm(_ key: ObjectIdentifier, _ secs: TimeInterval) {
        guard let info = connections[key] else { return }
        info.deadline?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.connections[key]?.conn.cancel() }
        info.deadline = w
        queue.asyncAfter(deadline: .now() + secs, execute: w)
    }

    private func disarm(_ key: ObjectIdentifier) { connections[key]?.deadline?.cancel(); connections[key]?.deadline = nil }

    struct Request {
        let method: String
        let path: String
        let rawQuery: String
        let headers: [String: String]
        var body = Data()
        func h(_ k: String) -> String? { headers[k.lowercased()] }
        var query: [String: String] {
            var q: [String: String] = [:]
            for i in URLComponents(string: "x://x?" + rawQuery)?.queryItems ?? [] { q[i.name] = i.value ?? "" }
            return q
        }
    }

    private static let headerTerminator = Data("\r\n\r\n".utf8)

    private func receive(_ c: NWConnection, _ buffer: BodyBuffer) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self] data, _, done, err in
            guard let self else { return }
            if err != nil { c.cancel(); return }
            let prevCount = buffer.data.count
            if let data { buffer.data.append(data) }
            // Only need to scan starting 3 bytes before the previous end to catch split "\r\n\r\n".
            let scanStart = max(0, prevCount - 3)
            guard let hr = buffer.data.range(of: Self.headerTerminator, options: [], in: scanStart..<buffer.data.count) else {
                if buffer.data.count > 64 * 1024 { self.reply(c, 431, "{\"error\":\"headers\"}"); return }
                if done { c.cancel(); return }
                self.receive(c, buffer)
                return
            }
            self.arm(ObjectIdentifier(c), Self.bodyReadTimeout)
            guard let head = String(data: buffer.data.subdata(in: 0..<hr.lowerBound), encoding: .utf8) else { c.cancel(); return }
            let lines = head.components(separatedBy: "\r\n")
            let parts = lines.first?.split(separator: " ") ?? []
            guard parts.count >= 2 else { c.cancel(); return }
            var headers: [String: String] = [:]
            for line in lines.dropFirst() {
                if let i = line.firstIndex(of: ":") {
                    headers[line[..<i].trimmingCharacters(in: .whitespaces).lowercased()] = line[line.index(after: i)...].trimmingCharacters(in: .whitespaces)
                }
            }
            let target = String(parts[1])
            let qi = target.firstIndex(of: "?")
            var req = Request(method: String(parts[0]), path: qi.map { String(target[..<$0]) } ?? target,
                              rawQuery: qi.map { String(target[target.index(after: $0)...]) } ?? "", headers: headers)
            var cl = 0
            if let raw = headers["content-length"] {
                guard let n = Self.parseContentLength(raw) else { self.reply(c, 400, "{\"error\":\"bad_request\"}"); return }
                guard n <= V3.maxBody else { self.reply(c, 413, "{\"error\":\"too_large\"}"); return }
                cl = n
            }
            // §5.2 steps 1–4 and DNS-rebinding checks before any body byte.
            if let early = self.preflight(req) { self.reply(c, early.0, early.1); return }
            // §5.2: version / device / ts / nonce / revocation are verified
            // before a single body byte is consumed (audit #2); only the
            // body-dependent HMAC runs afterwards, in `auth`.
            if let early = self.authPreflight(req, connection: ObjectIdentifier(c)) { self.reply(c, early.0, early.1, extra: early.2); return }
            let start = hr.upperBound
            if buffer.data.count - start >= cl {
                req.body = cl == 0 ? Data() : buffer.data.subdata(in: start..<(start + cl))
                self.disarm(ObjectIdentifier(c))
                self.route(c, req)
                return
            }
            if done { c.cancel(); return }
            if cl > buffer.data.count - start {
                buffer.data.reserveCapacity(start + cl)
            }
            self.receiveMore(c, req, buffer, start, cl)
        }
    }

    private func receiveMore(_ c: NWConnection, _ req: Request, _ buffer: BodyBuffer, _ start: Int, _ cl: Int) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, done, err in
            guard let self else { return }
            if err != nil { c.cancel(); return }
            if let data { buffer.data.append(data) }
            if buffer.data.count - start >= cl {
                var r = req
                r.body = buffer.data.subdata(in: start..<(start + cl))
                self.disarm(ObjectIdentifier(c))
                self.route(c, r)
                return
            }
            if done { c.cancel(); return }
            self.receiveMore(c, req, buffer, start, cl)
        }
    }

    static func parseContentLength(_ raw: String) -> Int? {
        let t = raw.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, t.count <= 19, t.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }), let n = Int(t) else { return nil }
        return n
    }

    /// §7.1 anti-DNS-rebinding: Host must be an IP literal / localhost / `.local`.
    static func isAllowedHost(_ header: String?) -> Bool {
        guard var h = header?.lowercased(), !h.isEmpty else { return false }
        if h.hasPrefix("[") {
            guard let end = h.firstIndex(of: "]") else { return false }
            return IPv6Address(String(h[h.index(after: h.startIndex)..<end])) != nil
        }
        if let colon = h.lastIndex(of: ":") { h = String(h[..<colon]) }
        if h == "localhost" || h.hasSuffix(".local") { return true }
        return IPv4Address(h) != nil && h.split(separator: ".").count == 4
    }

    // MARK: Routing

    private func preflight(_ r: Request) -> (Int, String)? {
        if !Self.isAllowedHost(r.h("host")) { return (421, "{\"error\":\"misdirected\"}") }
        if r.h("origin") != nil { return (403, "{\"error\":\"origin\"}") }
        if r.method == "POST" {
            let ct = (r.h("content-type") ?? "").split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces).lowercased() } ?? ""
            if ct != "application/json" {
                if r.path == "/api/clip" && (ct == "text/plain" || ct.hasPrefix("image/")) { return (422, "{\"error\":\"e2ee_required\"}") }
                return (415, "{\"error\":\"unsupported_media_type\"}")
            }
        }
        return nil
    }

    private func route(_ c: NWConnection, _ r: Request) {
        switch (r.method, r.path) {
        case ("GET", "/api/health"):
            let body = "{\"ok\":true,\"service\":\"polaclip-hub\",\"protocol\":3,\"ts\":\(Int64(Date().timeIntervalSince1970)),"
                + "\"role\":\"\(mode == .ownerHub ? "hub" : "inbox")\",\"limits\":{\"max_text_bytes\":\(V3.maxRawBytes),\"max_image_bytes\":\(V3.maxRawBytes),"
                + "\"max_devices_per_room\":0,\"max_clips_per_min\":0,\"max_bytes_per_day\":0,\"history_ttl_seconds\":600}}"
            return reply(c, 200, body)
        case ("GET", "/api/lan/hello"):
            guard let n = r.query["n"], V3.b64uDecode(n, length: 16) != nil else { return reply(c, 400, "{\"error\":\"bad_request\"}") }
            return reply(c, 200, "{\"proof\":\"\(V3.lanHelloProof(groupMac: ctx.groupMac, roomID: ctx.roomID, deviceID: ctx.selfDeviceID, n: n))\"}")
        case ("POST", "/api/clip"):
            return handleClip(c, r)
        default: break
        }
        guard mode == .ownerHub else { return reply(c, 404, "{\"error\":\"not_found\"}") }
        if r.path.hasPrefix("/api/pair/") { return handlePair(c, r) }
        switch (r.method, r.path) {
        case ("GET", "/api/devices"):
            guard auth(c, r) != nil else { return }
            reply(c, 200, "[" + deviceList().map(\.json).joined(separator: ",") + "]")
        case ("GET", "/api/events"):
            guard let dev = auth(c, r) else { return }
            openSSE(c, r, dev)
        case ("GET", "/api/mailbox"):
            guard let dev = auth(c, r) else { return }
            let msgs = [ctx.rekey[dev], ctx.roster[dev]].compactMap { $0 }
            reply(c, 200, "{\"messages\":[\(msgs.joined(separator: ","))],\"epoch\":\(ctx.epoch),\"roster_rev\":\(ctx.rosterRev)}")
        case ("POST", "/api/devices/leave"):
            guard let dev = auth(c, r) else { return }
            if dev == ctx.ownerDeviceID { return reply(c, 409, "{\"error\":\"owner_cannot_leave\"}") }
            ctx.lanKeys[dev] = nil
            ctx.revoked.insert(dev)
            reply(c, 200, "{\"left\":true}")
            revoke(deviceID: dev, reason: "left")
            onLeave?(dev)
        case ("POST", "/api/devices/kick"), ("POST", "/api/epoch"), ("POST", "/api/mailbox"):
            // The single owner is this Mac: owner operations run in-process (§6.2).
            guard auth(c, r, owner: true) != nil else { return }
            reply(c, 409, "{\"error\":\"conflict\"}")
        case ("GET", "/api/clip"):
            guard auth(c, r) != nil else { return }
            pruneHistory()
            if let last = history.last { reply(c, 200, data: last.full) } else { reply(c, 204, "") }
        case ("GET", "/api/history"):
            guard auth(c, r) != nil else { return }
            pruneHistory()
            reply(c, 200, "{\"items\":[" + history.reversed().map { String(data: $0.full, encoding: .utf8) ?? "" }.joined(separator: ",") + "],\"epoch\":\(ctx.epoch)}")
        default:
            let p = r.path.split(separator: "/")
            if r.method == "GET", p.count == 4, p[0] == "api", p[1] == "history", p[3] == "raw" {
                guard auth(c, r) != nil else { return }
                pruneHistory()
                if let h = history.first(where: { $0.id == p[2] }) { return reply(c, 200, data: h.full) }
            }
            reply(c, 404, "{\"error\":\"not_found\"}")
        }
    }

    // MARK: §5.2 verification

    /// Connections that passed preflight and are still reading a signed body.
    private var pendingAuth: Set<ObjectIdentifier> = []
    var pendingAuthCount: Int { queue.sync { pendingAuth.count } }

    /// Only routes the hub actually implements carry an X-Pola-* signature;
    /// unknown paths fall through to routing and answer 404, never 401.
    private func requiresAuth(_ r: Request) -> Bool {
        if r.path == "/api/health" || r.path == "/api/lan/hello" || r.path.hasPrefix("/api/pair/") { return false }
        if mode == .inbox { return r.path == "/api/clip" }
        switch (r.method, r.path) {
        case ("GET", "/api/devices"), ("GET", "/api/events"), ("GET", "/api/mailbox"),
             ("POST", "/api/devices/leave"), ("POST", "/api/devices/kick"),
             ("POST", "/api/epoch"), ("POST", "/api/mailbox"),
             ("GET", "/api/clip"), ("POST", "/api/clip"), ("GET", "/api/history"):
            return true
        default:
            let p = r.path.split(separator: "/")
            return r.method == "GET" && p.count == 4 && p[0] == "api" && p[1] == "history" && p[3] == "raw"
        }
    }

    /// §5.2 steps 2–4, before any body byte: header shape, ts skew, nonce
    /// freshness, revocation and device registration.
    /// Returns the reply (status, body, extra headers) on rejection.
    private func authPreflight(_ r: Request, connection: ObjectIdentifier) -> (Int, String, [String: String])? {
        guard requiresAuth(r) else { return nil }
        guard r.h("X-Pola-Ver") == "3", let dev = r.h("X-Pola-Device"), V3.isHex32(dev),
              let tsS = r.h("X-Pola-Ts"), let ts = Int64(tsS), tsS == String(ts),
              let nonce = r.h("X-Pola-Nonce"), V3.b64uDecode(nonce, length: 16) != nil,
              r.h("X-Pola-Sig").flatMap({ V3.b64uDecode($0, length: 32) }) != nil else {
            return (401, "{\"error\":\"auth\"}", [:])
        }
        let now = Int64(Date().timeIntervalSince1970)
        guard V3.skewOK(ts, now: now) else {
            return (401, "{\"error\":\"stale_ts\"}", ["X-Pola-Server-Ts": String(now)])
        }
        let grp = r.h("X-Pola-Auth") == "grp"
        if ctx.revoked.contains(dev) { return (403, "{\"error\":\"revoked\"}", [:]) }
        let registered = grp ? ctx.rosterIDs.contains(dev) : (mode == .ownerHub && ctx.lanKeys[dev] != nil)
        guard registered else { return (401, "{\"error\":\"auth\"}", [:]) }
        let scope = (grp ? "g:" : "d:") + dev
        let nowDate = Date()
        let seen = (nonces[scope] ?? [:]).filter { $0.value > nowDate }
        guard seen[nonce] == nil else { return (401, "{\"error\":\"auth\"}", [:]) }
        guard seen.count < 4096 else { return (429, "{\"error\":\"rate_limited\"}", [:]) }
        // Track the connection while it reads the body. Only auth consumes the nonce.
        pendingAuth.insert(connection)
        return nil
    }

    /// Returns the authenticated device id or writes the error.
    private func auth(_ c: NWConnection, _ r: Request, owner: Bool = false, allowGrp: Bool = false) -> String? {
        pendingAuth.remove(ObjectIdentifier(c))
        guard r.h("X-Pola-Ver") == "3", let dev = r.h("X-Pola-Device"), V3.isHex32(dev),
              let tsS = r.h("X-Pola-Ts"), let ts = Int64(tsS), tsS == String(ts),
              let nonce = r.h("X-Pola-Nonce"), V3.b64uDecode(nonce, length: 16) != nil,
              let sig = r.h("X-Pola-Sig").flatMap({ V3.b64uDecode($0, length: 32) }) else {
            reply(c, 401, "{\"error\":\"auth\"}"); return nil
        }
        let nowDate = Date()
        let now = Int64(nowDate.timeIntervalSince1970)
        guard V3.skewOK(ts, now: now) else {
            reply(c, 401, "{\"error\":\"stale_ts\"}", extra: ["X-Pola-Server-Ts": String(now)]); return nil
        }
        let grp = r.h("X-Pola-Auth") == "grp"
        if ctx.revoked.contains(dev) { reply(c, 403, "{\"error\":\"revoked\"}"); return nil }
        let key: Data?
        if grp {
            key = allowGrp && ctx.rosterIDs.contains(dev) ? ctx.groupMac : nil
        } else {
            key = mode == .ownerHub ? ctx.lanKeys[dev] : nil
        }
        guard let key else { reply(c, 401, "{\"error\":\"auth\"}"); return nil }
        let scope = (grp ? "g:" : "d:") + dev
        var seen = (nonces[scope] ?? [:]).filter { $0.value > nowDate }
        let canon = V3.canonical(.req, method: r.method, path: r.path, rawQuery: r.rawQuery, deviceID: dev, ts: ts, nonce: nonce, body: r.body)
        guard V3.equal(V3.hmac(key, canon), sig) else { reply(c, 401, "{\"error\":\"auth\"}"); return nil }
        if owner {
            guard dev == ctx.ownerDeviceID, let ok = ctx.ownerAuthLan,
                  let os = r.h("X-Pola-Owner-Sig").flatMap({ V3.b64uDecode($0, length: 32) }),
                  V3.equal(V3.hmac(ok, V3.canonical(.owner, method: r.method, path: r.path, rawQuery: r.rawQuery, deviceID: dev, ts: ts, nonce: nonce, body: r.body)), os) else {
                reply(c, 403, "{\"error\":\"owner_required\"}"); return nil
            }
        }
        guard seen[nonce] == nil else { reply(c, 401, "{\"error\":\"auth\"}"); return nil }
        guard seen.count < 4096 else { reply(c, 429, "{\"error\":\"rate_limited\"}"); return nil }
        seen[nonce] = nowDate.addingTimeInterval(120)
        nonces[scope] = seen
        // Only per-device authentication establishes who sent this request.
        if !grp { onAuthenticated?(dev) }
        return dev
    }

    // MARK: Clips (§4.5, §9.5)

    private func handleClip(_ c: NWConnection, _ r: Request) {
        let grp = r.h("X-Pola-Auth") == "grp"
        if mode == .inbox && !grp { return reply(c, 401, "{\"error\":\"auth\"}") }
        guard let dev = auth(c, r, allowGrp: true) else { return }
        let rejected = "{\"error\":\"rejected\"}"
        switch V3.parseEnvelopeStrict(r.body) {
        case .e2eeRequired: return reply(c, grp ? 400 : 422, grp ? rejected : "{\"error\":\"e2ee_required\"}")
        case .unknownField: return reply(c, 400, grp ? rejected : "{\"error\":\"unknown_field\"}")
        case .badRequest: return reply(c, 400, grp ? rejected : "{\"error\":\"bad_request\"}")
        case .ok(let e):
            guard e.roomID == ctx.roomID else { return reply(c, 400, grp ? rejected : "{\"error\":\"bad_request\"}") }
            guard e.senderDeviceID == dev else { return reply(c, grp ? 400 : 403, grp ? rejected : "{\"error\":\"sender_mismatch\"}") }
            guard e.keyEpoch == ctx.epoch else {
                return reply(c, grp ? 400 : 409, grp ? rejected : "{\"error\":\"stale_epoch\",\"epoch\":\(ctx.epoch)}")
            }
            if grp {
                // direct inbox: local delivery only, never stored or re-broadcast
                let ok = onClip?(r.body, true) ?? false
                return reply(c, ok ? 200 : 400, ok ? "{\"ok\":true}" : rejected)
            }
            nextN += 1
            let id = "\(bootID):\(nextN)"
            let delivered = store(e, sender: dev, id: id)
            if e.targetDeviceID.isEmpty || e.targetDeviceID == ctx.selfDeviceID { _ = onClip?(e.marshal(), false) }
            reply(c, 200, "{\"id\":\"\(id)\",\"delivered\":\(delivered)}")
        }
    }

    @discardableResult
    private func store(_ e: V3.Envelope, sender: String, id: String? = nil) -> Int {
        let theID: String
        if let id { theID = id } else { nextN += 1; theID = "\(bootID):\(nextN)" }
        var full = e.marshal()
        full.removeLast()
        full.append(Data(",\"id\":\"\(theID)\",\"created_at\":\"\(isoFormatter.string(from: Date()))\"}".utf8))
        let f = Self.frame("clip", data: full)
        var n = 0
        for s in subs.values where s.deviceID != sender && (e.targetDeviceID.isEmpty || e.targetDeviceID == s.deviceID) {
            send(f, to: s)
            n += 1
        }
        if !e.ephemeral && e.targetDeviceID.isEmpty {
            history.append((theID, nextN, Date(), sender, full))
            pruneHistory()
        }
        return n
    }

    private func pruneHistory() {
        let now = Date()
        history.removeAll { now.timeIntervalSince($0.at) > Self.historyWindow }
        if history.count > Self.maxHistory { history.removeFirst(history.count - Self.maxHistory) }
    }

    // MARK: SSE (§10.4)

    private func deviceList() -> [DeviceView] {
        var online: [String: Sub] = [:]
        for s in subs.values { online[s.deviceID] = s }
        var ids = Array(ctx.lanKeys.keys)
        if !ids.contains(ctx.ownerDeviceID) { ids.append(ctx.ownerDeviceID) }
        return ids.sorted().map { id in
            if id == ctx.ownerDeviceID {
                return DeviceView(deviceID: id, role: "owner", online: true, connectedAt: "", lanHint: "")
            }
            let s = online[id]
            return DeviceView(deviceID: id, role: "member", online: s != nil, connectedAt: s?.connectedAt ?? "", lanHint: s?.lanHint ?? "")
        }
    }

    private func broadcastDevices(left: String?) {
        let list = deviceList()
        var body = "{\"devices\":[" + list.map(\.json).joined(separator: ",") + "]"
        if let left { body += ",\"left\":\"\(left)\"" }
        body += "}"
        let f = Self.frame("devices", body)
        for s in subs.values { send(f, to: s) }
        onDevicesChanged?(list)
    }

    private func openSSE(_ c: NWConnection, _ r: Request, _ dev: String) {
        let q = r.query
        if q.keys.contains(where: { $0 != "meta" && $0 != "since" }) { return reply(c, 400, "{\"error\":\"bad_request\"}") }
        let hint = r.h("X-Pola-Lan-Hint") ?? ""
        if hint.count > V3.maxLanHint { return reply(c, 400, "{\"error\":\"bad_request\"}") }
        for (k, s) in subs where s.deviceID == dev { s.conn.cancel(); subs.removeValue(forKey: k) }
        let head = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\n"
            + "Date: \(Self.httpDate())\r\nConnection: keep-alive\r\n\r\n"
        let sub = Sub(conn: c, deviceID: dev, lanHint: hint, connectedAt: isoFormatter.string(from: Date()))
        subs[ObjectIdentifier(c)] = sub
        c.send(content: Data(head.utf8), completion: .contentProcessed { _ in })
        pruneHistory()
        let ready = "{\"devices\":[" + deviceList().map(\.json).joined(separator: ",") + "],\"latest_id\":\(V3.jsonString(history.last?.id ?? "")),"
            + "\"epoch\":\(ctx.epoch),\"roster_rev\":\(ctx.rosterRev),\"server_ts\":\(Int64(Date().timeIntervalSince1970)),\"instance_id\":\"\(instanceID)\"}"
        send(Self.frame("ready", ready), to: sub)
        if let since = q["since"], !since.isEmpty {
            let parts = since.split(separator: ":")
            let after: Int64 = parts.count == 2 && String(parts[0]) == bootID ? Int64(parts[1]) ?? -1 : -1
            for h in history where h.sender != dev && h.n > after { send(Self.frame("clip", data: h.full), to: sub) }
        }
        broadcastDevices(left: nil)
    }

    private func send(_ frame: Data, to s: Sub) {
        guard s.pending + frame.count <= Self.maxPendingBytesPerSubscriber else { s.conn.cancel(); return }
        s.pending += frame.count
        s.conn.send(content: frame, completion: .contentProcessed { [weak self, weak s] err in
            self?.queue.async { s?.pending -= frame.count }
            if err != nil { s?.conn.cancel() }
        })
    }

    private func broadcastRaw(_ d: Data) { for s in subs.values { send(d, to: s) } }

    static func frame(_ event: String, _ json: String) -> Data { frame(event, data: Data(json.utf8)) }
    static func frame(_ event: String, data: Data) -> Data {
        var d = Data("event: \(event)\ndata: ".utf8)
        d.append(data)
        d.append(Data("\n\n".utf8))
        return d
    }

    // MARK: Pairing (§7, §10.3)

    private func handlePair(_ c: NWConnection, _ r: Request) {
        guard let box = pairBox else { return reply(c, 404, "{\"error\":\"not_found\"}") }
        let comps = r.path.split(separator: "/").map(String.init) // ["api","pair",...]
        var mode = "lan"
        var step = ""
        var slot: Data? = nil
        let rawSlot = r.h("X-Pola-Slot-Token")
        if comps.count == 3 {
            step = comps[2]
            if rawSlot != nil { return reply(c, box.read({ $0?.isOpen == true }) ? 400 : 404, "{\"error\":\"bad_request\"}") }
        } else if comps.count == 4 {
            mode = "invite"
            step = comps[3]
            // missing / wrong slot token or unknown sid → 404, no quota (N2)
            guard comps[2] == box.inviteSID, !box.inviteSID.isEmpty,
                  let s = rawSlot.flatMap({ V3.b64uDecode($0, length: 32) }),
                  box.read({ w in w?.slotToken.map { V3.equal($0, s) } ?? false }) else {
                return reply(c, 404, "{\"error\":\"not_found\"}")
            }
            slot = s
        } else { return reply(c, 404, "{\"error\":\"not_found\"}") }
        let open = box.read { $0?.isOpen == true }
        let now = Date()
        switch (r.method, step) {
        case ("POST", "commit"):
            guard open else { return reply(c, 404, "{\"error\":\"not_found\"}") }
            let (st, body) = box.with { w -> (Int, Data) in
                guard w != nil else { return (404, V3PairWindow.err("not_found")) }
                return w!.commit(body: r.body, routeMode: mode, slotToken: slot, now: now)
            }
            reply(c, st, data: body)
        case ("POST", "reveal"):
            let (st, body) = box.with { w -> (Int, Data) in
                guard w != nil else { return (404, V3PairWindow.err("not_found")) }
                return w!.reveal(body: r.body, routeMode: mode, now: now)
            }
            reply(c, st, data: body)
        case ("GET", "wait"):
            guard let sid = r.query["session_id"], V3.b64uDecode(sid, length: 16) != nil else { return reply(c, 400, "{\"error\":\"bad_request\"}") }
            pollWait(c, box, sid, until: now.addingTimeInterval(25))
        default:
            reply(c, 404, "{\"error\":\"not_found\"}")
        }
    }

    private func pollWait(_ c: NWConnection, _ box: V3PairBox, _ sid: String, until: Date) {
        let ans = box.read { w -> (Int, Data)? in
            guard let w else { return (404, V3PairWindow.err("not_found")) }
            return w.waitAnswer(sessionID: sid, now: Date())
        }
        if let (st, body) = ans { return reply(c, st, data: body) }
        if Date() >= until { return reply(c, 504, "{\"error\":\"timeout\"}") }
        queue.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.pollWait(c, box, sid, until: until) }
    }

    // MARK: Responses

    static func httpDate() -> String {
        httpDateLock.lock()
        defer { httpDateLock.unlock() }
        return sharedHTTPDateFormatter.string(from: Date())
    }

    private static let reasons: [Int: String] = [200: "OK", 201: "Created", 202: "Accepted", 204: "No Content", 400: "Bad Request",
        401: "Unauthorized", 403: "Forbidden", 404: "Not Found", 409: "Conflict", 410: "Gone", 413: "Payload Too Large",
        415: "Unsupported Media Type", 421: "Misdirected Request", 422: "Unprocessable Entity", 429: "Too Many Requests",
        431: "Request Header Fields Too Large", 503: "Service Unavailable", 504: "Gateway Timeout"]

    private func reply(_ c: NWConnection, _ status: Int, _ body: String, extra: [String: String] = [:]) {
        reply(c, status, data: Data(body.utf8), extra: extra)
    }

    private func reply(_ c: NWConnection, _ status: Int, data: Data, extra: [String: String] = [:]) {
        var head = "HTTP/1.1 \(status) \(Self.reasons[status] ?? "Status")\r\n"
        if status != 204 { head += "Content-Type: application/json\r\nContent-Length: \(data.count)\r\n" }
        head += "Cache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\nReferrer-Policy: no-referrer\r\nDate: \(Self.httpDate())\r\n"
        for (k, v) in extra { head += "\(k): \(v)\r\n" }
        head += "Connection: close\r\n\r\n"
        var out = Data(head.utf8)
        if status != 204 { out.append(data) }
        c.send(content: out, completion: .contentProcessed { _ in c.cancel() })
    }
}
