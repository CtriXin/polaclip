import Foundation
import Network

/// Embedded HTTP + SSE hub for host mode (LAN / Tailscale), ported from
/// Clipline's and speaking the same protocol, with PolaClip's additions:
/// - `target_device_id` / `target_device` (body or `X-Target-Device-Id`):
///   the clip goes only to that device and stays out of shared history;
/// - `kind: "otp"`, `ephemeral: true` or `ttl_seconds`: relayed live, never
///   kept in history (nor reachable through `/api/history/{id}/raw`).
/// Authorization is checked before any body byte is buffered, and
/// `Content-Length` must be `0…16 MiB` (400 when invalid, 413 when larger).
/// `GET /api/health` advertises these as `features`.
final class LocalSyncHub: @unchecked Sendable {
    private let port: UInt16
    private let token: String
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

    var onListenerFailed: ((String) -> Void)?
    private var nextID: Int64 = 0
    private let maxHistoryBytes = 48 * 1024 * 1024
    private var totalHistoryBytes = 0
    private var history: [(clip: StoredClip, raw: Data, createdAt: Date)] = []
    private var subscribers: [ObjectIdentifier: Subscriber] = [:]

    init(port: UInt16, token: String) {
        self.port = port
        self.token = token
    }

    func start() -> Bool {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { return false }
        do {
            let l = try NWListener(using: .tcp, on: nwPort)
            l.stateUpdateHandler = { [weak self] state in
                if case .failed(let err) = state { self?.onListenerFailed?(err.localizedDescription) }
            }
            l.newConnectionHandler = { [weak self] conn in self?.accept(conn) }
            l.start(queue: queue)
            listener = l
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now() + 20, repeating: 20)
            t.setEventHandler { [weak self] in self?.sendPingAll() }
            t.resume()
            pingTimer = t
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
        }
    }

    private func accept(_ conn: NWConnection) {
        conn.start(queue: queue)
        receiveRequest(conn: conn, buffer: Data())
    }

    private func receiveRequest(conn: NWConnection, buffer: Data) {
        let maxBodyBytes = Self.maxBodyBytes
        conn.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if error != nil { conn.cancel(); return }
            var buf = buffer
            if let data { buf.append(data) }
            if let headerRange = buf.range(of: Data("\r\n\r\n".utf8)) {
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
                if path != "/api/health" && path != "/" && !self.isAuthorized(headers: headers, query: query) {
                    self.writeResponse(conn, status: "401 Unauthorized", contentType: "text/plain", body: Data("unauthorized".utf8))
                    return
                }
                var contentLength = 0
                if let clRaw = headers["content-length"] {
                    guard let parsed = Self.parseContentLength(clRaw) else {
                        self.writeResponse(conn, status: "400 Bad Request", contentType: "text/plain", body: Data("bad content-length".utf8))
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
        guard !got.isEmpty, got.utf8.count == token.utf8.count else { return false }
        // Constant-time compare.
        return zip(got.utf8, token.utf8).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
    }

    private var sharedHistory: [(clip: StoredClip, raw: Data, createdAt: Date)] {
        history.filter { !$0.clip.isTargeted }
    }

    private func handle(conn: NWConnection, method: String, path: String, query: [String: String],
                        headers: [String: String], body: Data) {
        if path == "/api/health" {
            let health = #"{"ok":true,"app":"PolaClip","protocol":3,"features":["target_device","otp","meta","ephemeral"]}"#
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
                writeResponse(conn, status: "200 OK", contentType: first.clip.mime ?? "text/plain; charset=utf-8", body: first.raw)
            } else {
                let full = inline(first.clip, raw: first.raw, metaOnly: false)
                writeResponse(conn, status: "200 OK", contentType: "application/json",
                              body: (try? JSONEncoder().encode(full)) ?? Data("{}".utf8))
            }
        case ("POST", "/api/clip"):
            handlePostClip(conn: conn, headers: headers, body: body)
        case ("GET", "/api/events"):
            handleSSE(conn: conn, headers: headers, query: query)
        default:
            if method == "GET", path.hasPrefix("/api/history/"), path.hasSuffix("/raw") {
                let idStr = path.replacingOccurrences(of: "/api/history/", with: "").replacingOccurrences(of: "/raw", with: "")
                if let id = Int64(idStr), let found = history.first(where: { $0.clip.id == id }) {
                    writeResponse(conn, status: "200 OK", contentType: found.clip.mime ?? "application/octet-stream", body: found.raw,
                                  extraHeaders: ["X-Clip-Kind": found.clip.kind, "X-Clip-Hash": found.clip.hash])
                    return
                }
            }
            writeResponse(conn, status: "404 Not Found", contentType: "text/plain", body: Data("not found".utf8))
        }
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
                mime = (obj["mime"] as? String) ?? "image/png"
            } else {
                if kind != "otp" { kind = "text" }
                raw = Data(((obj["text"] as? String) ?? "").utf8)
            }
        } else if ct.hasPrefix("image/") {
            kind = "image"
            mime = ct.components(separatedBy: ";").first ?? "image/png"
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

        // One-time codes are relayed live only: never history, never replay.
        if !isOTP {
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
        let key = ObjectIdentifier(conn)
        subscribers[key] = sub
        conn.stateUpdateHandler = { [weak self] state in
            if case .cancelled = state { self?.removeSubscriber(key) }
            if case .failed = state { self?.removeSubscriber(key) }
        }
        let devs = currentDevices()
        let devsJSON = (try? JSONEncoder().encode(devs)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        var head = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-cache\r\nConnection: keep-alive\r\n\r\nevent: ready\ndata: {\"clients\":\(devs.count),\"devices\":\(devsJSON),\"latest_id\":\(nextID)}\n\n"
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
        conn.send(content: Data(head.utf8), completion: .contentProcessed { [weak self] err in
            if err != nil { self?.removeSubscriber(key) }
        })
        if let data = try? JSONEncoder().encode(devs) { broadcast(event: "devices", data: data) }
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

    private func broadcastClip(clip: StoredClip, raw: Data) {
        var metaFrame: Data?
        var fullFrame: Data?
        for (key, sub) in subscribers where sub.accepts(clip) {
            let frame: Data?
            if sub.metaOnly || clip.kind != "image" {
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
            sub.conn.send(content: out, completion: .contentProcessed { [weak self] err in
                if err != nil { self?.removeSubscriber(key) }
            })
        }
    }

    private func broadcast(event: String, data: Data) {
        guard let str = String(data: data, encoding: .utf8) else { return }
        let frame = Data("event: \(event)\ndata: \(str)\n\n".utf8)
        for (key, sub) in subscribers {
            sub.conn.send(content: frame, completion: .contentProcessed { [weak self] err in
                if err != nil { self?.removeSubscriber(key) }
            })
        }
    }

    private func sendPingAll() {
        let ping = Data(": ping\n\n".utf8)
        for (key, sub) in subscribers {
            sub.conn.send(content: ping, completion: .contentProcessed { [weak self] err in
                if err != nil { self?.removeSubscriber(key) }
            })
        }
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
