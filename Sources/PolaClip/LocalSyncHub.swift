import Foundation
import Network
import Security

/// Embedded HTTP + SSE hub for host mode (LAN / Tailscale), ported from
/// Clipline's and speaking the same protocol, with PolaClip's additions:
/// - `target_device_id` / `target_device` (body or `X-Target-Device-Id`):
///   the clip is relayed live to that device only and never stored, so
///   neither `/api/history` nor `/api/history/{id}/raw` can ever serve it;
/// - `kind: "otp"`, `ephemeral: true` or `ttl_seconds`: relayed live, never
///   kept in history (nor reachable through `/api/history/{id}/raw`).
/// Authorization is checked before any body byte is buffered, and
/// `Content-Length` must be `0…16 MiB` (400 when invalid, 413 when larger).
/// `GET /api/health` advertises these as `features`.
///
/// Host controls:
/// - `POST /api/devices/kick` (authenticated) sends `event: revoked` to the
///   matching subscribers and closes their streams; the owner never gets kicked;
/// - `revokeAllAndRotateToken(_:)` swaps the token and revokes every remote client;
/// - `POST /api/pair/exchange` (unauthenticated, rate limited, JSON only,
///   `Host` must be an IP literal / `localhost` / `.local`) trades the
///   6-digit pairing PIN shown on the host for `{hub, token}`.
///
/// Hardening: image `mime` is whitelisted (raster only), at most
/// `maxConnections` sockets, a request must arrive within
/// `requestReadTimeout`, and an SSE client that stops reading is dropped
/// once `maxPendingBytesPerSubscriber` is queued for it. `event: ready`
/// carries a per-process `instance_id` so clients notice a restart.
final class LocalSyncHub: @unchecked Sendable {
    private let preferredPort: UInt16
    /// Actual bound TCP port (may differ from `preferredPort` if the preferred port was in use).
    private(set) var port: UInt16
    private var bindAttempt = 0
    private var hasBound = false
    static let maxPortFallbackAttempts = 8
    /// Only read or written on `queue`.
    private var token: String
    /// Largest body accepted on `POST /api/clip` (PROTOCOL.md §1).
    static let maxBodyBytes = 16 * 1024 * 1024
    private let queue = DispatchQueue(label: "io.github.ctrixin.polaclip.sync-hub")
    private var listener: NWListener?
    private var pingTimer: DispatchSourceTimer?

    struct StoredClip: Codable {
        let id: Int64
        let kind: String
        let text: String?
        let mime: String?
        let data_base64: String?
        let size_bytes: Int
        let hash: String
        let device: String
        let device_id: String?
        let platform: String?
        let created_at: String
        let target_device: String?
        let target_device_id: String?
        let ttl_seconds: Double?
        var ephemeral: Bool? = nil

        var isTargeted: Bool { (target_device_id?.isEmpty == false) || (target_device?.isEmpty == false) }

        func with(base64: String?) -> StoredClip {
            StoredClip(id: id, kind: kind, text: text, mime: mime, data_base64: base64, size_bytes: size_bytes,
                       hash: hash, device: device, device_id: device_id, platform: platform, created_at: created_at,
                       target_device: target_device, target_device_id: target_device_id, ttl_seconds: ttl_seconds,
                       ephemeral: ephemeral)
        }
    }

    struct DeviceRecord: Codable {
        let id: String?
        let name: String
        let platform: String
        let connected_at: String
    }

    private final class Subscriber {
        let conn: NWConnection
        let device: DeviceRecord
        let metaOnly: Bool
        var isOwner = false
        /// Bytes handed to `conn.send` whose completion has not fired yet.
        var pendingBytes = 0
        init(conn: NWConnection, device: DeviceRecord, metaOnly: Bool) {
            self.conn = conn
            self.device = device
            self.metaOnly = metaOnly
        }

        func accepts(_ clip: StoredClip) -> Bool {
            if let tid = clip.target_device_id, !tid.isEmpty { return device.id == tid }
            if let tname = clip.target_device, !tname.isEmpty { return device.name == tname }
            return true
        }
    }

    var onListenerReady: ((UInt16) -> Void)?
    var onListenerFailed: ((String) -> Void)?
    /// E2EE LAN fast path ("direct mode"): when set before `start()`, the hub
    /// is a quiet peer inbox authenticated with the room auth. `POST /api/clip`
    /// hands the raw body to this handler (on the hub's queue) and answers
    /// 200 when it returns true, 400 otherwise. Nothing is stored or
    /// broadcast, and every other route except `/api/health` is 404 (no PIN
    /// exchange, no mini web page, no history).
    var directClipHandler: (@Sendable (Data) -> Bool)?
    private var nextID: Int64 = 0
    private let maxHistoryBytes = 48 * 1024 * 1024
    private var totalHistoryBytes = 0
    private var history: [(clip: StoredClip, raw: Data, createdAt: Date)] = []
    private var subscribers: [ObjectIdentifier: Subscriber] = [:]

    /// Random per process: a different one in `ready` means ids restarted.
    let instanceID = UUID().uuidString.lowercased()

    // MARK: Connection limits (all on `queue`)

    /// Open sockets allowed at once; the next one gets 503 and is closed.
    var maxConnections = 64
    /// Seconds a client gets to send the full request head, and then the body.
    var requestReadTimeout: TimeInterval = 10
    var bodyReadTimeout: TimeInterval = 60
    /// Unsent SSE bytes allowed per subscriber before it is dropped as stalled.
    var maxPendingBytesPerSubscriber = 32 * 1024 * 1024
    private final class ConnInfo {
        let conn: NWConnection
        var deadline: DispatchWorkItem?
        init(conn: NWConnection) { self.conn = conn }
    }
    private var connections: [ObjectIdentifier: ConnInfo] = [:]
    /// Open sockets right now (tests).
    var openConnectionCount: Int { queue.sync { connections.count } }

    /// Raster formats a client may label an image with. Anything else
    /// (`image/svg+xml`, `text/html`, header-injection attempts) is refused,
    /// because the hub echoes `mime` back as `Content-Type`.
    static let allowedImageMimes: Set<String> = [
        "image/png", "image/jpeg", "image/gif", "image/webp", "image/heic", "image/heif", "image/tiff",
    ]

    /// The canonical whitelisted mime, or nil when not allowed.
    static func sanitizedImageMime(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let base = (raw.split(separator: ";", maxSplits: 1).first.map(String.init) ?? "")
            .trimmingCharacters(in: .whitespaces).lowercased()
        let canonical = base == "image/jpg" ? "image/jpeg" : base
        return allowedImageMimes.contains(canonical) ? canonical : nil
    }

    /// DNS-rebinding guard for the unauthenticated pairing route: the `Host`
    /// header must name this machine the way a LAN client would, i.e. an IP
    /// literal, `localhost`, a Bonjour `.local` name or a Tailscale `.ts.net`
    /// name. A browser tricked into calling us carries the attacker's domain.
    static func isAllowedPairingHost(_ header: String?) -> Bool {
        guard var h = header?.trimmingCharacters(in: .whitespaces).lowercased(), !h.isEmpty else { return false }
        if h.hasPrefix("[") {
            // [v6]:port
            guard let end = h.firstIndex(of: "]") else { return false }
            let inner = String(h[h.index(after: h.startIndex)..<end])
            return IPv6Address(inner.split(separator: "%").first.map(String.init) ?? inner) != nil
        }
        if let colon = h.lastIndex(of: ":") {
            let port = h[h.index(after: colon)...]
            guard !port.isEmpty, port.allSatisfy(\.isNumber) else { return false }
            h = String(h[..<colon])
        }
        if h.hasSuffix(".") { h.removeLast() }
        if h == "localhost" || h.hasSuffix(".local") || h.hasSuffix(".ts.net") { return true }
        if h.split(separator: ".").count == 4, IPv4Address(h) != nil { return true }
        return false
    }

    // MARK: Pairing PIN state (all on `queue`)

    /// How long a fresh PIN stays valid, and how long it survives once used
    /// (long enough to pair a second device in the same sitting).
    static let pinLifetime: TimeInterval = 10 * 60
    static let pinGraceAfterUse: TimeInterval = 5 * 60
    /// `/api/pair/exchange` attempts allowed per client address per minute,
    /// and across all addresses per minute.
    static let pairAttemptsPerMinute = 5
    static let pairAttemptsGlobalPerMinute = 30
    private var pairPin = ""
    private var pairPinExpiresAt = Date.distantPast
    private var pairAttempts: [String: [Date]] = [:]
    private var pairAttemptsGlobal: [Date] = []
    /// Called on the hub's queue whenever the PIN changes.
    var onPairPinChanged: ((String, Date) -> Void)?
    /// The host's own device id: never kicked nor revoked by token resets.
    var ownerDeviceID: String? {
        get { queue.sync { _ownerDeviceID } }
        set { queue.sync { _ownerDeviceID = newValue } }
    }
    private var _ownerDeviceID: String?
    /// Host advertised in `/api/pair/exchange` when the request did not arrive on IPv4.
    var advertisedHost: String? {
        get { queue.sync { _advertisedHost } }
        set { queue.sync { _advertisedHost = newValue } }
    }
    private var _advertisedHost: String?

    init(port: UInt16, token: String) {
        self.preferredPort = port
        self.port = port
        self.token = token
        queue.sync { rotatePinLocked() }
    }

    func start() -> Bool {
        queue.sync {
            bindAttempt = 0
            hasBound = false
            return startListenerLocked(on: preferredPort)
        }
    }

    private func startListenerLocked(on candidate: UInt16) -> Bool {
        do {
            let l: NWListener
            if candidate == 0 {
                l = try NWListener(using: .tcp)
            } else {
                guard let nwPort = NWEndpoint.Port(rawValue: candidate) else { return false }
                l = try NWListener(using: .tcp, on: nwPort)
            }
            l.stateUpdateHandler = { [weak self, weak l] state in
                guard let self, let l, self.listener === l else { return }
                switch state {
                case .ready:
                    self.hasBound = true
                    let actual = l.port?.rawValue ?? candidate
                    self.port = actual
                    if self.pingTimer == nil {
                        let t = DispatchSource.makeTimerSource(queue: self.queue)
                        t.schedule(deadline: .now() + 20, repeating: 20)
                        t.setEventHandler { [weak self] in
                            self?.sendPingAll()
                            self?.rotatePinIfExpiredLocked()
                        }
                        t.resume()
                        self.pingTimer = t
                    }
                    self.onListenerReady?(actual)
                case .failed(let err):
                    l.cancel()
                    if self.listener === l { self.listener = nil }
                    if !self.hasBound && self.preferredPort > 0 && self.bindAttempt < Self.maxPortFallbackAttempts {
                        let next = UInt32(self.preferredPort) + UInt32(self.bindAttempt + 1)
                        if next <= UInt32(UInt16.max) {
                            self.bindAttempt += 1
                            if self.startListenerLocked(on: UInt16(next)) { return }
                        }
                    }
                    self.onListenerFailed?(err.localizedDescription)
                default:
                    break
                }
            }
            l.newConnectionHandler = { [weak self] conn in self?.accept(conn) }
            l.start(queue: queue)
            listener = l
            return true
        } catch {
            return false
        }
    }

    func stop() {
        queue.async { [weak self] in
            self?.pingTimer?.cancel()
            self?.pingTimer = nil
            self?.listener?.cancel()
            self?.listener = nil
            for (_, sub) in self?.subscribers ?? [:] { sub.conn.cancel() }
            self?.subscribers.removeAll()
            for (_, info) in self?.connections ?? [:] {
                info.deadline?.cancel()
                info.conn.cancel()
            }
            self?.connections.removeAll()
        }
    }

    private func accept(_ conn: NWConnection) {
        let key = ObjectIdentifier(conn)
        guard connections.count < maxConnections else {
            conn.start(queue: queue)
            writeResponse(conn, status: "503 Service Unavailable", contentType: "text/plain", body: Data("busy".utf8))
            return
        }
        connections[key] = ConnInfo(conn: conn)
        conn.stateUpdateHandler = { [weak self] state in
            switch state {
            case .cancelled, .failed: self?.connectionClosed(key)
            default: break
            }
        }
        conn.start(queue: queue)
        armDeadline(key, after: requestReadTimeout)
        receiveRequest(conn: conn, buffer: Data())
    }

    /// (Re)arms the read deadline: a client that has not finished sending
    /// its request by then is disconnected (slowloris).
    private func armDeadline(_ key: ObjectIdentifier, after seconds: TimeInterval) {
        guard let info = connections[key] else { return }
        info.deadline?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, let info = self.connections[key] else { return }
            info.deadline = nil
            info.conn.cancel()
        }
        info.deadline = work
        queue.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func disarmDeadline(_ key: ObjectIdentifier) {
        connections[key]?.deadline?.cancel()
        connections[key]?.deadline = nil
    }

    private func connectionClosed(_ key: ObjectIdentifier) {
        if let info = connections.removeValue(forKey: key) { info.deadline?.cancel() }
        removeSubscriber(key)
    }

    private func receiveRequest(conn: NWConnection, buffer: Data) {
        let maxBodyBytes = Self.maxBodyBytes
        conn.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if error != nil { conn.cancel(); return }
            var buf = buffer
            if let data { buf.append(data) }
            if let headerRange = buf.range(of: Data("\r\n\r\n".utf8)) {
                // The head is in; the body gets its own, longer allowance.
                if buffer.range(of: Data("\r\n\r\n".utf8)) == nil {
                    self.armDeadline(ObjectIdentifier(conn), after: self.bodyReadTimeout)
                }
                let headerData = buf.subdata(in: 0..<headerRange.lowerBound)
                let bodyStart = headerRange.upperBound
                guard let headerText = String(data: headerData, encoding: .utf8) else { conn.cancel(); return }
                let lines = headerText.components(separatedBy: "\r\n")
                guard let reqLine = lines.first else { conn.cancel(); return }
                let parts = reqLine.split(separator: " ")
                guard parts.count >= 2 else { conn.cancel(); return }
                let method = String(parts[0])
                let target = String(parts[1])
                var headers: [String: String] = [:]
                for line in lines.dropFirst() {
                    if let idx = line.firstIndex(of: ":") {
                        let k = line[..<idx].trimmingCharacters(in: .whitespaces).lowercased()
                        headers[k] = line[line.index(after: idx)...].trimmingCharacters(in: .whitespaces)
                    }
                }
                // Authorize before reading any body on protected routes.
                let comps = URLComponents(string: "http://local" + target)
                let path = comps?.path ?? target
                var query: [String: String] = [:]
                for item in comps?.queryItems ?? [] { query[item.name] = item.value ?? "" }
                let isPublic = path == "/api/health" || path == "/" || path == Self.pairExchangePath
                if !isPublic && !self.isAuthorized(headers: headers, query: query) {
                    self.writeResponse(conn, status: "401 Unauthorized", contentType: "text/plain", body: Data("unauthorized".utf8))
                    return
                }
                var contentLength = 0
                if let clRaw = headers["content-length"] {
                    guard let parsed = Self.parseContentLength(clRaw) else {
                        self.writeResponse(conn, status: "400 Bad Request", contentType: "text/plain", body: Data("bad content-length".utf8))
                        return
                    }
                    // The unauthenticated pairing route only ever takes a tiny JSON body.
                    if path == Self.pairExchangePath && parsed > 1024 {
                        self.writeResponse(conn, status: "413 Payload Too Large", contentType: "text/plain", body: Data("too large".utf8))
                        return
                    }
                    guard parsed <= maxBodyBytes else {
                        self.writeResponse(conn, status: "413 Payload Too Large", contentType: "text/plain", body: Data("too large".utf8))
                        return
                    }
                    contentLength = parsed
                }
                if buf.count - bodyStart > maxBodyBytes {
                    self.writeResponse(conn, status: "413 Payload Too Large", contentType: "text/plain", body: Data("too large".utf8))
                    return
                }
                if buf.count - bodyStart >= contentLength {
                    let body = contentLength == 0 ? Data() : buf.subdata(in: bodyStart..<(bodyStart + contentLength))
                    self.disarmDeadline(ObjectIdentifier(conn))
                    self.handle(conn: conn, method: method, path: path, query: query, headers: headers, body: body)
                    return
                }
            } else if buf.count > 64 * 1024 {
                self.writeResponse(conn, status: "431 Request Header Fields Too Large", contentType: "text/plain", body: Data("headers too large".utf8))
                return
            }
            if isComplete { conn.cancel(); return }
            self.receiveRequest(conn: conn, buffer: buf)
        }
    }

    /// A strict decimal `Content-Length`: digits only, no sign, no spaces,
    /// no overflow. Nil means 400. The 16 MiB cap is checked by the caller.
    static func parseContentLength(_ raw: String) -> Int? {
        let t = raw.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, t.count <= 19, t.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }), let n = Int(t), n >= 0 else { return nil }
        return n
    }

    private func isAuthorized(headers: [String: String], query: [String: String]) -> Bool {
        var got = ""
        if let auth = headers["authorization"], auth.hasPrefix("Bearer ") {
            got = String(auth.dropFirst(7)).trimmingCharacters(in: .whitespaces)
        } else if let x = headers["x-token"] {
            got = x.trimmingCharacters(in: .whitespaces)
        } else if let q = query["token"] {
            got = q.trimmingCharacters(in: .whitespaces)
        }
        return Self.constantTimeEquals(got, token)
    }

    static func constantTimeEquals(_ a: String, _ b: String) -> Bool {
        guard !a.isEmpty, a.utf8.count == b.utf8.count else { return false }
        return zip(a.utf8, b.utf8).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
    }

    private var sharedHistory: [(clip: StoredClip, raw: Data, createdAt: Date)] {
        history.filter { !$0.clip.isTargeted }
    }

    private func handle(conn: NWConnection, method: String, path: String, query: [String: String],
                        headers: [String: String], body: Data) {
        if let direct = directClipHandler {
            if path == "/api/health" {
                writeResponse(conn, status: "200 OK", contentType: "application/json",
                              body: Data(#"{"ok":true,"app":"PolaClip","mode":"e2ee-lan","features":["e2ee","lan_direct"]}"#.utf8))
            } else if method == "POST", path == "/api/clip" {
                if direct(body) {
                    writeResponse(conn, status: "200 OK", contentType: "application/json", body: Data(#"{"ok":true}"#.utf8))
                } else {
                    writeResponse(conn, status: "400 Bad Request", contentType: "application/json", body: Data(#"{"error":"rejected"}"#.utf8))
                }
            } else {
                writeResponse(conn, status: "404 Not Found", contentType: "text/plain", body: Data("not found".utf8))
            }
            return
        }
        if path == "/api/health" {
            let health = #"{"ok":true,"app":"PolaClip","protocol":3,"features":["target_device","otp","meta","ephemeral","kick","pair_pin"]}"#
            writeResponse(conn, status: "200 OK", contentType: "application/json", body: Data(health.utf8))
            return
        }
        if path == "/" {
            writeResponse(conn, status: "200 OK", contentType: "text/html; charset=utf-8", body: Data(Self.miniWebHTML.utf8))
            return
        }
        switch (method, path) {
        case ("GET", "/api/devices"):
            writeResponse(conn, status: "200 OK", contentType: "application/json",
                          body: (try? JSONEncoder().encode(currentDevices())) ?? Data("[]".utf8))
        case ("GET", "/api/history"):
            writeResponse(conn, status: "200 OK", contentType: "application/json",
                          body: (try? JSONEncoder().encode(sharedHistory.map { $0.clip })) ?? Data("[]".utf8))
        case ("GET", "/api/clip"):
            guard let first = sharedHistory.first else {
                writeResponse(conn, status: "204 No Content", contentType: "text/plain", body: Data())
                return
            }
            if query["raw"] == "1" {
                writeResponse(conn, status: "200 OK", contentType: Self.responseContentType(first.clip), body: first.raw)
            } else {
                let full = inline(first.clip, raw: first.raw, metaOnly: false)
                writeResponse(conn, status: "200 OK", contentType: "application/json",
                              body: (try? JSONEncoder().encode(full)) ?? Data("{}".utf8))
            }
        case ("POST", "/api/clip"):
            handlePostClip(conn: conn, headers: headers, body: body)
        case ("GET", "/api/events"):
            handleSSE(conn: conn, headers: headers, query: query)
        case ("POST", "/api/devices/kick"):
            handleKick(conn: conn, body: body)
        case ("POST", Self.pairExchangePath):
            guard (headers["content-type"] ?? "").lowercased().hasPrefix("application/json") else {
                writeResponse(conn, status: "415 Unsupported Media Type", contentType: "application/json",
                              body: Data(#"{"error":"json_required"}"#.utf8))
                return
            }
            guard Self.isAllowedPairingHost(headers["host"]) else {
                writeResponse(conn, status: "403 Forbidden", contentType: "application/json",
                              body: Data(#"{"error":"bad_host"}"#.utf8))
                return
            }
            handlePairExchange(conn: conn, body: body)
        default:
            if method == "GET", path.hasPrefix("/api/history/"), path.hasSuffix("/raw") {
                let idStr = path.replacingOccurrences(of: "/api/history/", with: "").replacingOccurrences(of: "/raw", with: "")
                // Targeted and one-time clips are never stored; filter anyway.
                if let id = Int64(idStr), let found = sharedHistory.first(where: { $0.clip.id == id }) {
                    writeResponse(conn, status: "200 OK", contentType: Self.responseContentType(found.clip), body: found.raw,
                                  extraHeaders: ["X-Clip-Kind": found.clip.kind, "X-Clip-Hash": found.clip.hash])
                    return
                }
            }
            writeResponse(conn, status: "404 Not Found", contentType: "text/plain", body: Data("not found".utf8))
        }
    }

    /// Only ever a whitelisted image type or plain text: never the raw label.
    static func responseContentType(_ clip: StoredClip) -> String {
        if clip.kind == "image" { return sanitizedImageMime(clip.mime) ?? "application/octet-stream" }
        return "text/plain; charset=utf-8"
    }

    private func inline(_ clip: StoredClip, raw: Data, metaOnly: Bool) -> StoredClip {
        if metaOnly || clip.kind != "image" { return clip }
        return clip.with(base64: raw.base64EncodedString())
    }

    private func handlePostClip(conn: NWConnection, headers: [String: String], body: Data) {
        let ct = (headers["content-type"] ?? "").lowercased()
        var device = headers["x-device"] ?? "unknown"
        var deviceID = headers["x-device-id"]
        var platform = headers["x-platform"] ?? "other"
        var targetID = headers["x-target-device-id"].flatMap { $0.isEmpty ? nil : $0 }
        var targetName = headers["x-target-device"].flatMap { $0.isEmpty ? nil : $0 }
        var ttl: Double?
        var ephemeral = false
        var kind = "text"
        var mime = "text/plain; charset=utf-8"
        var raw = body

        if ct.hasPrefix("application/json"), let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
            if let d = obj["device"] as? String, !d.isEmpty { device = d }
            if let did = obj["device_id"] as? String, !did.isEmpty { deviceID = did }
            if let p = obj["platform"] as? String, !p.isEmpty { platform = p }
            if let t = obj["target_device_id"] as? String, !t.isEmpty { targetID = t }
            if let t = obj["target_device"] as? String, !t.isEmpty { targetName = t }
            if let s = obj["ttl_seconds"] as? Double { ttl = s } else if let s = obj["ttl_seconds"] as? Int { ttl = Double(s) }
            if let e = obj["ephemeral"] as? Bool { ephemeral = e }
            kind = (obj["kind"] as? String) ?? ((obj["data_base64"] as? String) != nil ? "image" : "text")
            if kind == "image", let b64 = obj["data_base64"] as? String, let d = Data(base64Encoded: b64) {
                raw = d
                guard let safe = Self.sanitizedImageMime((obj["mime"] as? String) ?? "image/png") else {
                    writeResponse(conn, status: "415 Unsupported Media Type", contentType: "text/plain", body: Data("unsupported mime".utf8))
                    return
                }
                mime = safe
            } else {
                if kind != "otp" { kind = "text" }
                raw = Data(((obj["text"] as? String) ?? "").utf8)
            }
        } else if ct.hasPrefix("image/") {
            kind = "image"
            guard let safe = Self.sanitizedImageMime(ct) else {
                writeResponse(conn, status: "415 Unsupported Media Type", contentType: "text/plain", body: Data("unsupported mime".utf8))
                return
            }
            mime = safe
        }
        guard !raw.isEmpty else {
            writeResponse(conn, status: "400 Bad Request", contentType: "text/plain", body: Data("empty".utf8))
            return
        }
        let isOTP = IncomingRouter.isOTP(kind: kind, ttlSeconds: ttl, ephemeral: ephemeral)
        let hash = CrossSync.computeHash(kind: kind, raw: raw)
        if !isOTP, let latest = history.first, latest.clip.hash == hash, !latest.clip.isTargeted, targetID == nil, targetName == nil {
            writeResponse(conn, status: "200 OK", contentType: "application/json", body: Data("{\"duplicate\":true}".utf8))
            return
        }
        nextID += 1
        let now = Date()
        let clip = StoredClip(
            id: nextID, kind: kind,
            text: kind == "image" ? nil : String(data: raw, encoding: .utf8),
            mime: mime, data_base64: nil, size_bytes: raw.count, hash: hash,
            device: device, device_id: deviceID, platform: platform,
            created_at: ISO8601DateFormatter().string(from: now),
            target_device: targetName, target_device_id: targetID, ttl_seconds: isOTP ? (ttl ?? 60) : nil,
            ephemeral: isOTP ? true : nil)

        // One-time codes and targeted clips are relayed live only: never
        // history, never replay, never `/api/history/{id}/raw`.
        if !isOTP && !clip.isTargeted {
            history.insert((clip, raw, now), at: 0)
            totalHistoryBytes += raw.count
            while history.count > 30 || (history.count > 1 && totalHistoryBytes > maxHistoryBytes) {
                totalHistoryBytes -= history.removeLast().raw.count
            }
        }
        broadcastClip(clip: clip, raw: raw)
        writeResponse(conn, status: "200 OK", contentType: "application/json", body: Data("{\"duplicate\":false}".utf8))
    }

    private func handleSSE(conn: NWConnection, headers: [String: String], query: [String: String]) {
        let devName = query["device"] ?? headers["x-device"] ?? "client"
        let devID = query["device_id"] ?? headers["x-device-id"]
        let plat = query["platform"] ?? headers["x-platform"] ?? "other"
        let metaOnly = query["meta"] == "1"
        let since = Int64(query["since"] ?? "") ?? 0
        let sub = Subscriber(conn: conn,
                             device: DeviceRecord(id: devID, name: devName, platform: plat,
                                                  connected_at: ISO8601DateFormatter().string(from: Date())),
                             metaOnly: metaOnly)
        if let did = devID, !did.isEmpty, did == _ownerDeviceID { sub.isOwner = true }
        let key = ObjectIdentifier(conn)
        subscribers[key] = sub
        // Closing is noticed by the handler `accept` installed (connectionClosed).
        let devs = currentDevices()
        let devsJSON = (try? JSONEncoder().encode(devs)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        var head = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-cache\r\nConnection: keep-alive\r\n\r\nevent: ready\ndata: {\"clients\":\(devs.count),\"devices\":\(devsJSON),\"latest_id\":\(nextID),\"instance_id\":\"\(instanceID)\"}\n\n"
        if since > 0, let latest = history.first(where: { sub.accepts($0.clip) }), latest.clip.id > since,
           Date().timeIntervalSince(latest.createdAt) <= 600 {
            let isSelf: Bool
            if let did = devID, !did.isEmpty, let ldid = latest.clip.device_id, !ldid.isEmpty {
                isSelf = did == ldid
            } else {
                isSelf = latest.clip.device == devName
            }
            if !isSelf, let json = (try? JSONEncoder().encode(inline(latest.clip, raw: latest.raw, metaOnly: metaOnly)))
                .flatMap({ String(data: $0, encoding: .utf8) }) {
                head += "event: clip\ndata: \(json)\n\n"
            }
        }
        send(Data(head.utf8), to: key)
        if let data = try? JSONEncoder().encode(devs) { broadcast(event: "devices", data: data) }
    }

    // MARK: Kick & token reset

    /// Kicks every subscriber whose device id (or, failing that, name)
    /// matches. The owner is never kicked. Returns the number kicked.
    @discardableResult
    func kick(deviceID: String?, name: String?) -> Int {
        queue.sync { kickLocked(deviceID: deviceID, name: name) }
    }

    private func kickLocked(deviceID: String?, name: String?) -> Int {
        let id = deviceID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let nm = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !id.isEmpty || !nm.isEmpty else { return 0 }
        let matched = subscribers.filter { _, sub in
            guard !sub.isOwner else { return false }
            if !id.isEmpty { return sub.device.id == id || (sub.device.id?.isEmpty != false && sub.device.name == id) }
            return sub.device.name == nm || sub.device.id == nm
        }
        for (key, sub) in matched {
            revoke(key: key, sub: sub, reason: "kicked_by_host")
        }
        if !matched.isEmpty, let data = try? JSONEncoder().encode(currentDevices()) { broadcast(event: "devices", data: data) }
        return matched.count
    }

    private func handleKick(conn: NWConnection, body: Data) {
        let obj = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
        let id = obj["device_id"] as? String
        let name = obj["device"] as? String
        guard (id?.isEmpty == false) || (name?.isEmpty == false) else {
            writeResponse(conn, status: "400 Bad Request", contentType: "application/json", body: Data(#"{"error":"device_id or device required"}"#.utf8))
            return
        }
        let n = kickLocked(deviceID: id, name: name)
        writeResponse(conn, status: "200 OK", contentType: "application/json", body: Data("{\"kicked\":\(n)}".utf8))
    }

    /// Swaps the token, then revokes and disconnects every subscriber except
    /// the owner. Requests carrying the old token are refused from now on.
    func revokeAllAndRotateToken(_ newToken: String) {
        queue.sync {
            let trimmed = newToken.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { token = trimmed }
            let remote = subscribers.filter { !$0.value.isOwner }
            for (key, sub) in remote { revoke(key: key, sub: sub, reason: "token_reset") }
            rotatePinLocked()
            if let data = try? JSONEncoder().encode(currentDevices()) { broadcast(event: "devices", data: data) }
        }
    }

    /// Removes the subscriber first (so no `devices` storm), sends the
    /// `revoked` frame, then closes the stream once it is flushed.
    private func revoke(key: ObjectIdentifier, sub: Subscriber, reason: String) {
        subscribers.removeValue(forKey: key)
        var payload: [String: String] = ["reason": reason]
        if let id = sub.device.id, !id.isEmpty { payload["device_id"] = id }
        let json = (try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "{\"reason\":\"\(reason)\"}"
        let conn = sub.conn
        conn.send(content: Data("event: revoked\ndata: \(json)\n\n".utf8), completion: .contentProcessed { _ in
            conn.cancel()
        })
    }

    // MARK: Pairing PIN

    static let pairExchangePath = "/api/pair/exchange"

    /// The PIN shown on the host, and when it expires.
    func currentPairPin() -> (pin: String, expiresAt: Date) {
        queue.sync {
            rotatePinIfExpiredLocked()
            return (pairPin, pairPinExpiresAt)
        }
    }

    /// A fresh PIN on demand (the 「换一个」 button).
    func rotatePairPin() {
        queue.sync { rotatePinLocked() }
    }

    private func rotatePinLocked() {
        pairPin = Self.randomPin()
        pairPinExpiresAt = Date().addingTimeInterval(Self.pinLifetime)
        onPairPinChanged?(pairPin, pairPinExpiresAt)
    }

    private func rotatePinIfExpiredLocked() {
        if Date() >= pairPinExpiresAt { rotatePinLocked() }
    }

    /// Six uniformly random digits (rejection sampling over a secure source).
    static func randomPin() -> String {
        while true {
            var raw: UInt32 = 0
            _ = withUnsafeMutableBytes(of: &raw) { SecRandomCopyBytes(kSecRandomDefault, 4, $0.baseAddress!) }
            let limit = UInt32.max - (UInt32.max % 1_000_000)
            if raw < limit { return String(format: "%06u", raw % 1_000_000) }
        }
    }

    /// Digits only: "482 916" and "482-916" both read as "482916".
    static func normalizePin(_ raw: String) -> String {
        String(raw.unicodeScalars.filter { CharacterSet.decimalDigits.contains($0) && $0.isASCII }.map(Character.init))
    }

    /// True when the attempt is allowed; records it either way.
    private func allowPairAttempt(from client: String, now: Date = Date()) -> Bool {
        let window = now.addingTimeInterval(-60)
        pairAttemptsGlobal = pairAttemptsGlobal.filter { $0 > window }
        var mine = (pairAttempts[client] ?? []).filter { $0 > window }
        pairAttempts = pairAttempts.filter { !$0.value.allSatisfy { $0 <= window } }
        let allowed = mine.count < Self.pairAttemptsPerMinute && pairAttemptsGlobal.count < Self.pairAttemptsGlobalPerMinute
        mine.append(now)
        pairAttempts[client] = mine
        pairAttemptsGlobal.append(now)
        return allowed
    }

    private func handlePairExchange(conn: NWConnection, body: Data) {
        let client = Self.remoteHost(of: conn) ?? "unknown"
        guard allowPairAttempt(from: client) else {
            writeResponse(conn, status: "429 Too Many Requests", contentType: "application/json",
                          body: Data(#"{"error":"too_many_attempts"}"#.utf8), extraHeaders: ["Retry-After": "60"])
            return
        }
        rotatePinIfExpiredLocked()
        let obj = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
        let rawPin = (obj["pin"] as? String) ?? (obj["pin"] as? Int).map { String(format: "%06d", $0) } ?? ""
        let pin = Self.normalizePin(rawPin)
        guard pin.count == 6, Self.constantTimeEquals(pin, pairPin) else {
            writeResponse(conn, status: "401 Unauthorized", contentType: "application/json", body: Data(#"{"error":"invalid_pin"}"#.utf8))
            return
        }
        // Still valid for a few minutes so a second device can pair too.
        let grace = Date().addingTimeInterval(Self.pinGraceAfterUse)
        if grace < pairPinExpiresAt {
            pairPinExpiresAt = grace
            onPairPinChanged?(pairPin, pairPinExpiresAt)
        }
        let host = Self.localIPv4(of: conn) ?? _advertisedHost ?? "127.0.0.1"
        let payload: [String: String] = ["hub": "http://\(host):\(port)", "token": token]
        let data = (try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])) ?? Data("{}".utf8)
        writeResponse(conn, status: "200 OK", contentType: "application/json", body: data)
    }

    private static func ipv4String(_ host: NWEndpoint.Host) -> String? {
        switch host {
        case .ipv4(let a):
            return a.rawValue.map(String.init).joined(separator: ".")
        case .ipv6(let a):
            return a.asIPv4.map { $0.rawValue.map(String.init).joined(separator: ".") }
        default:
            return nil
        }
    }

    /// The IPv4 address the client reached us on: by definition reachable for it.
    private static func localIPv4(of conn: NWConnection) -> String? {
        guard case .hostPort(let host, _)? = conn.currentPath?.localEndpoint else { return nil }
        return ipv4String(host)
    }

    private static func remoteHost(of conn: NWConnection) -> String? {
        guard case .hostPort(let host, _) = conn.endpoint else { return nil }
        if let v4 = ipv4String(host) { return v4 }
        return "\(host)"
    }

    private func removeSubscriber(_ key: ObjectIdentifier) {
        guard subscribers.removeValue(forKey: key) != nil else { return }
        if let data = try? JSONEncoder().encode(currentDevices()) { broadcast(event: "devices", data: data) }
    }

    private func currentDevices() -> [DeviceRecord] {
        var map: [String: DeviceRecord] = [:]
        for sub in subscribers.values {
            map[sub.device.id?.isEmpty == false ? sub.device.id! : sub.device.name] = sub.device
        }
        return map.values.sorted { $0.name < $1.name }
    }

    /// Sends one SSE frame with backpressure: a subscriber that has more
    /// than `maxPendingBytesPerSubscriber` unsent is stalled and dropped, so
    /// it can neither grow the hub's memory nor hold up the others.
    private func send(_ frame: Data, to key: ObjectIdentifier) {
        guard let sub = subscribers[key] else { return }
        if sub.pendingBytes + frame.count > maxPendingBytesPerSubscriber {
            removeSubscriber(key)
            sub.conn.cancel()
            return
        }
        sub.pendingBytes += frame.count
        let n = frame.count
        sub.conn.send(content: frame, completion: .contentProcessed { [weak self, weak sub] err in
            sub?.pendingBytes -= n
            if err != nil { self?.removeSubscriber(key) }
        })
    }

    private func broadcastClip(clip: StoredClip, raw: Data) {
        var metaFrame: Data?
        var fullFrame: Data?
        for (key, sub) in subscribers where sub.accepts(clip) {
            let frame: Data?
            // A targeted image is never stored, so it cannot be fetched later:
            // it always travels inline, even to `meta=1` subscribers.
            if (sub.metaOnly && !clip.isTargeted) || clip.kind != "image" {
                if metaFrame == nil, let d = try? JSONEncoder().encode(clip), let s = String(data: d, encoding: .utf8) {
                    metaFrame = Data("event: clip\ndata: \(s)\n\n".utf8)
                }
                frame = metaFrame
            } else {
                if fullFrame == nil, let d = try? JSONEncoder().encode(inline(clip, raw: raw, metaOnly: false)),
                   let s = String(data: d, encoding: .utf8) {
                    fullFrame = Data("event: clip\ndata: \(s)\n\n".utf8)
                }
                frame = fullFrame
            }
            guard let out = frame else { continue }
            send(out, to: key)
        }
    }

    private func broadcast(event: String, data: Data) {
        guard let str = String(data: data, encoding: .utf8) else { return }
        let frame = Data("event: \(event)\ndata: \(str)\n\n".utf8)
        for key in Array(subscribers.keys) { send(frame, to: key) }
    }

    private func sendPingAll() {
        let ping = Data(": ping\n\n".utf8)
        for key in Array(subscribers.keys) { send(ping, to: key) }
    }

    private func writeResponse(_ conn: NWConnection, status: String, contentType: String, body: Data,
                               extraHeaders: [String: String] = [:]) {
        let extra = extraHeaders.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)\r\n" }.joined()
        let head = "HTTP/1.1 \(status)\r\nContent-Type: \(contentType)\r\nContent-Length: \(body.count)\r\n\(extra)Connection: close\r\n\r\n"
        var out = Data(head.utf8)
        out.append(body)
        conn.send(content: out, completion: .contentProcessed { _ in conn.cancel() })
    }

    private static let miniWebHTML = """
    <!doctype html><html lang="zh-CN"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
    <title>PolaClip Sync</title><style>body{font-family:-apple-system,sans-serif;max-width:680px;margin:0 auto;padding:16px;background:#1b1a18;color:#eee}
    textarea{width:100%;padding:10px;border-radius:10px;border:1px solid #333;background:#26241f;color:#fff;box-sizing:border-box}
    button{padding:10px 14px;border-radius:10px;border:0;background:#4c8dff;color:#fff;font-weight:600;margin:6px 6px 6px 0}
    .card{background:#f7f4ee;color:#222;border-radius:4px;padding:10px 10px 22px;margin:12px 0;white-space:pre-wrap;word-break:break-word;box-shadow:0 2px 8px #0006}
    small{color:#888}</style></head>
    <body><h3>PolaClip 拍立贴 · 跨设备剪贴板</h3><textarea id="t" rows="3" placeholder="输入或粘贴文字发送..."></textarea>
    <div><button onclick="send()">发送到电脑</button><button onclick="pull()">复制最新</button></div><div id="h"></div>
    <script>const hp=new URLSearchParams(location.hash.replace(/^#/,'')),sp=new URLSearchParams(location.search),pt=hp.get('pair')||sp.get('pair');if(pt){localStorage.pc_tok=pt;history.replaceState(null,'',location.pathname);}
    const tok=localStorage.pc_tok||prompt('Token')||'';localStorage.pc_tok=tok;
    const esc=s=>String(s||'').replace(/&/g,'&amp;').replace(/</g,'&lt;').replace(/>/g,'&gt;');
    const hdr={'Authorization':'Bearer '+tok,'X-Device':'mobile-web','X-Platform':'web'};
    async function load(){const r=await fetch('api/history',{headers:hdr});if(!r.ok)return;const a=await r.json();
    document.getElementById('h').innerHTML=a.map(x=>'<div class="card">'+(x.kind==='text'?esc(x.text):'[图片]')+'<br><small>'+esc(x.device)+'</small></div>').join('');}
    async function send(){const v=document.getElementById('t').value;if(!v)return;await fetch('api/clip',{method:'POST',headers:hdr,body:v});document.getElementById('t').value='';load();}
    async function pull(){const r=await fetch('api/clip?raw=1',{headers:hdr});if(r.ok){const s=await r.text();navigator.clipboard&&navigator.clipboard.writeText(s);alert('已获取: '+s.slice(0,60));}}
    load();new EventSource('api/events?token='+encodeURIComponent(tok)+'&device=mobile-web&platform=web').addEventListener('clip',load);
    </script></body></html>
    """
}
