import Foundation
import Combine
import CryptoKit
import UIKit
import UniformTypeIdentifiers

/// PolaClip iOS sync client — Protocol v2 / v2.1 over SSE + REST.
///
/// - `GET /api/events?device=&device_id=&platform=ios&meta=1[&since=<lastClipID>]` (Bearer token)
///   emits `ready`, `devices` and `clip` events. With `meta=1` image clips arrive without
///   `data_base64`; the bytes are fetched lazily with `GET /api/history/{id}/raw`.
/// - `POST /api/clip` sends text / link / image, optionally with `target_device_id` / `target_device`.
/// - `kind == "otp"` (or `ephemeral: true` / `ttl_seconds`) is a one-time code: it goes to the
///   pasteboard with an expiry, is shown in a banner for ≤ 60 s and is never put into history.
/// - Security: the token is in the Keychain; `event: revoked` / HTTP 401 stop the reconnect loop for good;
///   `ready.instance_id` changes reset the clip cursor; every pasteboard write is `localOnly` (no Universal
///   Clipboard echo); detected secrets are never sent unless `syncSecrets` is on and never reach the App Group.
@MainActor
final class PolaClipSyncClient: ObservableObject {
    struct Device: Codable, Identifiable, Hashable {
        let id: String?
        let name: String
        let platform: String
        let connected_at: String?

        var identity: String { (id?.isEmpty == false ? id! : name) }
        var icon: String { ["macos": "💻", "windows": "🖥", "android": "🤖", "ios": "📱"][platform.lowercased()] ?? "⚡" }
    }

    struct Clip: Codable, Identifiable, Hashable {
        let id: Int64
        let kind: String
        let text: String?
        let mime: String?
        let data_base64: String?
        let hash: String?
        let device: String
        let device_id: String?
        let platform: String?
        let target_device: String?
        let target_device_id: String?
        let ttl_seconds: Double?
        let ephemeral: Bool?

        var isOneTime: Bool { kind.lowercased() == "otp" || ttl_seconds != nil || ephemeral == true }
        var isImage: Bool { kind == "image" }
    }

    private struct ReadyPayload: Codable {
        let clients: Int?
        let devices: [Device]?
        let latest_id: Int64?
        let instance_id: String?
    }

    private struct RevokedPayload: Codable {
        let device_id: String?
        let reason: String?
    }

    enum SyncError: LocalizedError {
        case secretBlocked, unauthorized
        var errorDescription: String? {
            switch self {
            case .secretBlocked: return "密钥类内容默认不同步（可在配对页开启「同步密钥」）"
            case .unauthorized: return "Token 无效或已被撤销，请重新配对"
            }
        }
    }

    private enum StreamResult { case established, failed, unauthorized }

    typealias Pairing = PolaClipPairing

    static let deviceName = "iPhone"
    static let otpDefaultTTL: TimeInterval = 60

    @Published private(set) var devices: [Device] = []
    @Published private(set) var clips: [Clip] = []
    @Published private(set) var connected = false
    /// Active one-time code, auto-burned after `ttl_seconds` (default 60 s). Never persisted.
    @Published private(set) var lastOTP: String?
    @Published private(set) var otpExpiry: Date?
    /// Why sync stopped for good (kicked / token revoked / HTTP 401). Cleared by a new pairing.
    @Published private(set) var authProblem: String?

    private let defaults = PolaClipSharedStore.defaults
    private var streamTask: Task<Void, Never>?
    private var otpBurnTask: Task<Void, Never>?
    private var echo = PolaClipSecurity.EchoGuard()
    private var activeHub: String?
    /// Keyed by the clip's content hash, never the hub's volatile numeric id (a restarted hub renumbers from 1).
    private let imageCache = NSCache<NSString, NSData>()
    private var tokenCache: String?

    var isPaired: Bool { !hubCandidates.isEmpty && !token.isEmpty }
    var hubCandidates: [String] { (defaults.string(forKey: "hubURL") ?? "").split(separator: ",").map(String.init) }
    var hubURL: URL? { URL(string: activeHub ?? hubCandidates.first ?? "") }
    /// Keychain-backed. A legacy plaintext App Group `token` is moved into the Keychain (and erased) on first read.
    var token: String {
        if let t = tokenCache { return t }
        if let legacy = defaults.string(forKey: "token"), !legacy.isEmpty, PolaClipKeychain.write(legacy) {
            defaults.removeObject(forKey: "token")
        }
        let t = PolaClipKeychain.read() ?? defaults.string(forKey: "token") ?? ""
        tokenCache = t
        return t
    }
    /// Detected secrets are sent to other devices only when this is on (default off, like macOS `syncSecrets`).
    var syncSecrets: Bool {
        get { defaults.bool(forKey: Self.syncSecretsKey) }
        set { defaults.set(newValue, forKey: Self.syncSecretsKey) }
    }
    static let syncSecretsKey = "syncSecrets"
    /// The canonical `polaclip://pair?hub=…&token=…` code, for pairing another device to the same hub.
    var pairingCode: String {
        guard isPaired else { return "" }
        var c = URLComponents()
        c.scheme = "polaclip"
        c.host = "pair"
        c.queryItems = [URLQueryItem(name: "hub", value: hubCandidates.joined(separator: ",")), URLQueryItem(name: "token", value: token)]
        return c.string ?? ""
    }
    var deviceID: String {
        if let v = defaults.string(forKey: "deviceID") { return v }
        let v = UUID().uuidString.lowercased()
        defaults.set(v, forKey: "deviceID")
        return v
    }
    private var lastClipID: Int64 {
        get { Int64(defaults.integer(forKey: "lastClipID")) }
        set { defaults.set(Int(newValue), forKey: "lastClipID") }
    }

    // MARK: Pairing

    /// Stores a pairing the user CONFIRMED (see `PairingConfirmation`). Everything tied to the old hub is dropped.
    @discardableResult
    func configure(hub: String, token: String) -> Bool {
        guard let p = PolaClipPairing.make(hub: hub, token: token) else { return false }
        defaults.set(p.hub, forKey: "hubURL")
        if PolaClipKeychain.write(p.token) { defaults.removeObject(forKey: "token") } else { defaults.set(p.token, forKey: "token") }
        tokenCache = nil
        defaults.removeObject(forKey: "lastClipID")
        defaults.removeObject(forKey: "hubInstanceID")
        activeHub = nil
        echo.reset()
        imageCache.removeAllObjects()
        authProblem = nil
        return true
    }

    /// Applies a raw pairing payload. UI code calls this only after the confirmation alert was accepted.
    @discardableResult
    func pair(from raw: String) -> Bool {
        guard let p = PolaClipPairing.parse(raw), configure(hub: p.hub, token: p.token) else { return false }
        start()
        return true
    }

    static func parsePairing(_ raw: String) -> Pairing? { PolaClipPairing.parse(raw) }

    // MARK: Stream lifecycle

    func start() {
        streamTask?.cancel()
        guard authProblem == nil else { streamTask = nil; return }      // dead pairing: wait for a re-pair
        streamTask = Task { [weak self] in await self?.runLoop() }
    }

    /// Kicked / revoked / 401: stop reconnecting for good and tell the user to re-pair.
    private func stopForGood(_ reason: String) {
        authProblem = reason
        stop()
    }

    func stop() {
        streamTask?.cancel()
        streamTask = nil
        connected = false
    }

    private func runLoop() async {
        var idx = 0
        var backoff: Double = 1
        while !Task.isCancelled {
            let candidates = hubCandidates
            guard !candidates.isEmpty, !token.isEmpty else {
                connected = false
                try? await Task.sleep(for: .seconds(2))
                continue
            }
            let base = candidates[idx % candidates.count]
            idx += 1
            switch await streamOnce(base: base) {
            case .established: backoff = 1
            case .failed: break
            case .unauthorized:
                stopForGood(SyncError.unauthorized.errorDescription ?? "")
                return
            }
            connected = false
            if Task.isCancelled { break }
            try? await Task.sleep(for: .seconds(candidates.count > 1 && idx % candidates.count != 0 ? 0.5 : backoff))
            if idx % candidates.count == 0 { backoff = min(backoff * 2, 15) }
        }
    }

    /// `.established` when the stream was up (so the caller resets its backoff); `.unauthorized` on HTTP 401.
    private func streamOnce(base: String) async -> StreamResult {
        guard var c = URLComponents(string: base + "/api/events") else { return .failed }
        var items = [
            URLQueryItem(name: "device", value: Self.deviceName),
            URLQueryItem(name: "device_id", value: deviceID),
            URLQueryItem(name: "platform", value: "ios"),
            URLQueryItem(name: "meta", value: "1"),
        ]
        if lastClipID > 0 { items.append(URLQueryItem(name: "since", value: String(lastClipID))) }
        c.queryItems = items
        guard let url = c.url else { return .failed }
        var req = URLRequest(url: url)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        req.timeoutInterval = 3600
        do {
            let (bytes, response) = try await URLSession.shared.bytes(for: req)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if PolaClipSecurity.isAuthFailure(status: status) { return .unauthorized }
            guard status == 200 else { return .failed }
            activeHub = base
            connected = true
            var event = ""
            for try await line in bytes.lines {
                if line.hasPrefix("event:") {
                    event = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
                } else if line.hasPrefix("data:") {
                    handle(event, line.dropFirst(5).trimmingCharacters(in: .whitespaces))
                } else if line.isEmpty {
                    event = ""
                }
            }
            return .established
        } catch {
            return .failed
        }
    }

    // MARK: Inbound routing

    private func handle(_ event: String, _ json: String) {
        guard let data = json.data(using: .utf8) else { return }
        switch event {
        case "ready":
            if let r = try? JSONDecoder().decode(ReadyPayload.self, from: data) {
                if let d = r.devices { devices = d }
                let known = defaults.string(forKey: "hubInstanceID")
                if PolaClipSecurity.instanceChanged(known: known, received: r.instance_id) {
                    // Hub restarted: its ids start again, so the old cursor / id-keyed state means nothing.
                    lastClipID = r.latest_id ?? 0
                    echo.reset()
                    imageCache.removeAllObjects()
                } else if let id = r.latest_id, id > lastClipID {
                    lastClipID = id
                }
                if let inst = r.instance_id, !inst.isEmpty { defaults.set(inst, forKey: "hubInstanceID") }
            }
        case "revoked":
            let r = try? JSONDecoder().decode(RevokedPayload.self, from: data)
            if let target = r?.device_id, !target.isEmpty, target.caseInsensitiveCompare(deviceID) != .orderedSame { return }
            stopForGood(r?.reason == "token_reset" ? "已被主机断开连接（Token 已重置），请重新配对" : "已被主机断开连接，请重新配对")
        case "devices":
            if let d = try? JSONDecoder().decode([Device].self, from: data) { devices = d }
        case "clip":
            if let clip = try? JSONDecoder().decode(Clip.self, from: data) { route(clip) }
        default:
            break
        }
    }

    private func route(_ clip: Clip) {
        if clip.id > lastClipID { lastClipID = clip.id }
        if clip.device_id == deviceID { return }                       // our own send
        if let tid = clip.target_device_id, !tid.isEmpty {              // targeted at someone else
            if tid != deviceID { return }
        } else if let tn = clip.target_device, !tn.isEmpty, tn.caseInsensitiveCompare(Self.deviceName) != .orderedSame {
            return
        }
        if clip.isOneTime {                                             // OTP: pasteboard + banner, never history
            receiveOTP(clip)
            return
        }
        guard echo.acceptInbound(clip.hash) else { return }          // replay / our own echo, not A → B → A
        clips.insert(clip, at: 0)
        clips = Array(clips.prefix(80))
        // Secrets never reach the App Group container (keyboard / intents / backups).
        if let text = clip.text, !PolaClipSecurity.looksSecret(text) {
            PolaClipSharedStore.remember(.init(id: clip.id, kind: clip.kind, text: text, device: clip.device))
        }
    }

    private func receiveOTP(_ clip: Clip) {
        let raw = (clip.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard let code = Self.extractCode(from: raw) ?? (!raw.isEmpty && raw.count <= 12 ? raw : nil) else { return }
        let ttl = min(max(clip.ttl_seconds ?? Self.otpDefaultTTL, 5), Self.otpDefaultTTL)
        lastOTP = code
        otpExpiry = Date().addingTimeInterval(ttl)
        Self.writePasteboard(text: code, expiresAfter: ttl)
        otpBurnTask?.cancel()
        otpBurnTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(ttl))
            guard !Task.isCancelled, let self, self.lastOTP == code else { return }
            self.burnOTP()
        }
    }

    func burnOTP() {
        otpBurnTask?.cancel()
        lastOTP = nil
        otpExpiry = nil
    }

    static func extractCode(from text: String) -> String? {
        text.range(of: #"(?<!\d)\d{4,8}(?!\d)"#, options: .regularExpression).map { String(text[$0]) }
    }

    // MARK: Outbound

    func send(text: String, kind: String = "text", targetDevice: Device? = nil, data: Data? = nil) async throws {
        if kind != "image", PolaClipSecurity.looksSecret(text), !syncSecrets { throw SyncError.secretBlocked }
        guard authProblem == nil else { throw SyncError.unauthorized }
        guard let base = hubURL else { throw URLError(.badURL) }
        var body: [String: Any] = ["kind": kind, "device": Self.deviceName, "device_id": deviceID, "platform": "ios"]
        if kind == "image" {
            guard let data else { throw URLError(.zeroByteResource) }
            body["mime"] = "image/png"
            body["data_base64"] = data.base64EncodedString()
        } else {
            body["text"] = text
        }
        if let targetDevice {
            body["target_device"] = targetDevice.name
            if let id = targetDevice.id, !id.isEmpty { body["target_device_id"] = id }
        }
        var req = URLRequest(url: base.appendingPathComponent("api/clip"))
        req.httpMethod = "POST"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (_, response) = try await URLSession.shared.data(for: req)
        if let http = response as? HTTPURLResponse {
            if PolaClipSecurity.isAuthFailure(status: http.statusCode) {
                stopForGood(SyncError.unauthorized.errorDescription ?? "")
                throw SyncError.unauthorized
            }
            if !(200..<300).contains(http.statusCode) { throw URLError(.badServerResponse) }
        }
        if kind == "image", let data { echo.noteOwn(Self.contentHash(kind: "image", data)) }
        else { echo.noteOwn(Self.contentHash(kind: kind, Data(text.utf8))) }
    }

    /// SHA-256 of `kind \0 raw` — the hash every PolaClip hub assigns to a clip.
    nonisolated static func contentHash(kind: String, _ raw: Data) -> String {
        var h = SHA256()
        h.update(data: Data((kind + "\u{0}").utf8))
        h.update(data: raw)
        return h.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Images (lazy) & pasteboard

    /// Inline `data_base64` if present, otherwise `GET /api/history/{id}/raw`, cached in memory.
    func imageData(for clip: Clip) async -> Data? {
        if let raw = clip.data_base64, let d = Data(base64Encoded: raw) { return d }
        let key = clip.hash.flatMap { $0.isEmpty ? nil : $0 as NSString }
        if let key, let cached = imageCache.object(forKey: key) { return cached as Data }
        guard let base = hubURL else { return nil }
        var req = URLRequest(url: base.appendingPathComponent("api/history/\(clip.id)/raw"))
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        guard let (data, response) = try? await URLSession.shared.data(for: req),
              (response as? HTTPURLResponse)?.statusCode == 200, !data.isEmpty else { return nil }
        // The id may now name another clip (hub restarted): never show the wrong picture.
        if let h = clip.hash, !h.isEmpty, h.lowercased() != Self.contentHash(kind: "image", data) { return nil }
        if let key { imageCache.setObject(data as NSData, forKey: key) }
        return data
    }

    /// Every write is `localOnly` (never handed to Universal Clipboard, so a remote clip cannot echo back out);
    /// secrets additionally expire after 60 s.
    func copyToPasteboard(_ clip: Clip) async {
        if let text = clip.text {
            Self.writePasteboard(text: text, expiresAfter: PolaClipSecurity.looksSecret(text) ? PolaClipSecurity.sensitivePasteboardTTL : nil)
            echo.noteOwn(Self.contentHash(kind: clip.kind, Data(text.utf8)))
        } else if clip.isImage, let data = await imageData(for: clip) {
            UIPasteboard.general.setItems([[clip.mime ?? UTType.png.identifier: data]], options: [.localOnly: true])
        }
    }

    /// Pairing code copy: local-only and gone from the pasteboard after 60 s.
    @discardableResult
    func copyPairingCode() -> Bool {
        let code = pairingCode
        guard !code.isEmpty else { return false }
        Self.writePasteboard(text: code, expiresAfter: PolaClipSecurity.sensitivePasteboardTTL)
        return true
    }

    nonisolated static func writePasteboard(text: String, expiresAfter ttl: TimeInterval?) {
        var options: [UIPasteboard.OptionsKey: Any] = [.localOnly: true]
        if let ttl { options[.expirationDate] = Date().addingTimeInterval(ttl) }
        UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: text]], options: options)
    }
}
