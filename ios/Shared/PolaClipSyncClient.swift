import Foundation
import Combine
import CryptoKit
import UIKit
import UniformTypeIdentifiers

/// PolaClip iOS sync client — supports BOTH:
/// 1. Public/Private E2EE Blind Relay (`polaclip-relay`, protocol v2.1, AES-256-GCM via `PolaClipRelayCrypto`)
/// 2. Classic LAN Hub (`GET /api/events` + `POST /api/clip`, Bearer token)
///
/// Security invariants (Group A/C + Falbe #5):
/// - All secrets (hub `token`, E2EE `roomAuth`, E2EE `e2eeKey`) live in the dedicated
///   `$(AppIdentifierPrefix)io.github.ctrixin.polaclip.sync` Keychain group — unreachable by `PolaClipKeyboard`.
/// - `event: revoked` / HTTP 401 stop the reconnect loop for good; `ready.instance_id` resets cursor.
/// - Every pasteboard write is `localOnly` (no Universal Clipboard echo); secrets/OTP expire in 60 s.
/// - Detected secrets are never sent unless `syncSecrets` is on and never reach the App Group.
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
        // E2EE envelope fields (present when kind == "e2ee")
        let alg: String?
        let nonce: String?
        let ciphertext: String?
        let meta_kind: String?

        var isOneTime: Bool { kind.lowercased() == "otp" || ttl_seconds != nil || ephemeral == true }
        var isImage: Bool { kind == "image" }

        init(
            id: Int64, kind: String, text: String?, mime: String?, data_base64: String?, hash: String?,
            device: String, device_id: String?, platform: String?, target_device: String?,
            target_device_id: String?, ttl_seconds: Double?, ephemeral: Bool?,
            alg: String? = nil, nonce: String? = nil, ciphertext: String? = nil, meta_kind: String? = nil
        ) {
            self.id = id; self.kind = kind; self.text = text; self.mime = mime
            self.data_base64 = data_base64; self.hash = hash; self.device = device
            self.device_id = device_id; self.platform = platform; self.target_device = target_device
            self.target_device_id = target_device_id; self.ttl_seconds = ttl_seconds; self.ephemeral = ephemeral
            self.alg = alg; self.nonce = nonce; self.ciphertext = ciphertext; self.meta_kind = meta_kind
        }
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
        case secretBlocked, unauthorized, notPaired
        var errorDescription: String? {
            switch self {
            case .secretBlocked: return "密钥类内容默认不同步（可在设置「剪贴与隐私」开启）"
            case .unauthorized: return "Token 无效或已被撤销，请重新配对"
            case .notPaired: return "尚未配对同步主机或 E2EE 房间"
            }
        }
    }

    private enum StreamResult { case established, failed, unauthorized }

    typealias Pairing = PolaClipPairing

    static let deviceName = "iPhone"
    static let otpDefaultTTL: TimeInterval = 60
    static let syncSecretsKey = "syncSecrets"
    static let stripMarkdownKey = "stripMarkdown"
    static let deviceNameKey = "customDeviceName"
    private static let e2eeRelayKey = "e2eeRelayURL"
    private static let e2eeRoomIdKey = "e2eeRoomID"
    private static let maxSeenNonces = 256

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
    private var seenNonces: [String] = []
    private var seenNonceSet: Set<String> = []
    private var activeHub: String?
    /// Keyed by the clip's content hash, never the hub's volatile numeric id (a restarted hub renumbers from 1).
    private let imageCache = NSCache<NSString, NSData>()
    private var tokenCache: String?
    private var e2eeRoomCache: PolaClipRelayCrypto.RoomConfig?
    private var e2eeRoomLoaded = false

    // MARK: - Connection & Settings State

    var e2eeRoom: PolaClipRelayCrypto.RoomConfig? {
        if e2eeRoomLoaded { return e2eeRoomCache }
        e2eeRoomLoaded = true
        guard let relay = defaults.string(forKey: Self.e2eeRelayKey), !relay.isEmpty,
              let roomId = defaults.string(forKey: Self.e2eeRoomIdKey), !roomId.isEmpty,
              let auth = PolaClipKeychain.read(account: PolaClipKeychain.e2eeAuthAccount),
              let key = PolaClipKeychain.read(account: PolaClipKeychain.e2eeKeyAccount)
        else {
            e2eeRoomCache = nil
            return nil
        }
        let cfg = PolaClipRelayCrypto.RoomConfig(relay: relay, roomId: roomId, roomAuth: auth, e2eeKey: key)
        e2eeRoomCache = cfg.isValid ? cfg : nil
        return e2eeRoomCache
    }

    var isE2EE: Bool { e2eeRoom != nil }
    var isPaired: Bool { isE2EE || (!hubCandidates.isEmpty && !token.isEmpty) }
    var hubCandidates: [String] { (defaults.string(forKey: "hubURL") ?? "").split(separator: ",").map(String.init) }
    var hubURL: URL? {
        if let room = e2eeRoom { return URL(string: room.roomBaseURL) }
        return URL(string: activeHub ?? hubCandidates.first ?? "")
    }

    var currentConnectionSummary: String {
        if let room = e2eeRoom {
            return "E2EE 房间 \(room.roomPrefix)…（\(room.relay)）"
        }
        return hubCandidates.joined(separator: "、")
    }

    var displayDeviceName: String {
        get {
            let v = defaults.string(forKey: Self.deviceNameKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return v.isEmpty ? Self.deviceName : v
        }
        set {
            let clean = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            defaults.set(clean, forKey: Self.deviceNameKey)
            objectWillChange.send()
        }
    }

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
        set { defaults.set(newValue, forKey: Self.syncSecretsKey); objectWillChange.send() }
    }

    /// Strip Markdown formatting by default on copy (1:1 parity with Android `22a366b`).
    var stripMarkdown: Bool {
        get {
            if defaults.object(forKey: Self.stripMarkdownKey) == nil { return true }
            return defaults.bool(forKey: Self.stripMarkdownKey)
        }
        set { defaults.set(newValue, forKey: Self.stripMarkdownKey); objectWillChange.send() }
    }

    /// The canonical pairing code (`polaclip://e2ee?...` in E2EE mode, or `polaclip://pair?hub=...&token=...` in Hub mode).
    var pairingCode: String {
        if let room = e2eeRoom { return room.pairingURI }
        guard !hubCandidates.isEmpty && !token.isEmpty else { return "" }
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

    /// Stores a confirmed classic Hub pairing (clears any previous E2EE room).
    @discardableResult
    func configure(hub: String, token: String) -> Bool {
        guard let p = PolaClipPairing.make(hub: hub, token: token) else { return false }
        clearE2EECredentials()
        defaults.set(p.hub, forKey: "hubURL")
        if PolaClipKeychain.write(p.token) { defaults.removeObject(forKey: "token") } else { defaults.set(p.token, forKey: "token") }
        tokenCache = nil
        resetSyncSessionState()
        objectWillChange.send()
        return true
    }

    /// Stores a confirmed E2EE blind relay room (clears any previous classic hub).
    /// `roomAuth` and `e2eeKey` are stored strictly in the dedicated Keychain group.
    @discardableResult
    func configureE2EE(_ cfg: PolaClipRelayCrypto.RoomConfig) -> Bool {
        guard cfg.isValid else { return false }
        defaults.removeObject(forKey: "hubURL")
        defaults.removeObject(forKey: "token")
        PolaClipKeychain.delete()
        tokenCache = nil

        defaults.set(cfg.relay, forKey: Self.e2eeRelayKey)
        defaults.set(cfg.roomId, forKey: Self.e2eeRoomIdKey)
        let okAuth = PolaClipKeychain.write(cfg.roomAuth, account: PolaClipKeychain.e2eeAuthAccount)
        let okKey = PolaClipKeychain.write(cfg.e2eeKey, account: PolaClipKeychain.e2eeKeyAccount)
        guard okAuth && okKey else {
            clearE2EECredentials()
            return false
        }
        e2eeRoomCache = cfg
        e2eeRoomLoaded = true
        resetSyncSessionState()
        objectWillChange.send()
        return true
    }

    /// Applies a raw classic hub pairing payload after user confirmation.
    @discardableResult
    func pair(from raw: String) -> Bool {
        if let cfg = PolaClipRelayCrypto.parsePairingURI(raw) {
            return pairE2EE(cfg)
        }
        guard let p = PolaClipPairing.parse(raw), configure(hub: p.hub, token: p.token) else { return false }
        start()
        return true
    }

    @discardableResult
    func pairE2EE(_ cfg: PolaClipRelayCrypto.RoomConfig) -> Bool {
        guard configureE2EE(cfg) else { return false }
        start()
        return true
    }

    /// Creates a brand new E2EE room on the public Sydney blind relay and connects immediately.
    @discardableResult
    func createE2EERoom(relay: String = PolaClipRelayCrypto.defaultPublicRelay) -> PolaClipRelayCrypto.RoomConfig? {
        let cfg = PolaClipRelayCrypto.generateRoom(relay: relay)
        guard pairE2EE(cfg) else { return nil }
        return cfg
    }

    /// Disconnects and wipes local hub/E2EE credentials from Keychain and defaults.
    func unpair() {
        stop()
        clearE2EECredentials()
        defaults.removeObject(forKey: "hubURL")
        defaults.removeObject(forKey: "token")
        PolaClipKeychain.delete()
        tokenCache = nil
        devices = []
        resetSyncSessionState()
        objectWillChange.send()
    }

    private func clearE2EECredentials() {
        defaults.removeObject(forKey: Self.e2eeRelayKey)
        defaults.removeObject(forKey: Self.e2eeRoomIdKey)
        PolaClipKeychain.delete(account: PolaClipKeychain.e2eeAuthAccount)
        PolaClipKeychain.delete(account: PolaClipKeychain.e2eeKeyAccount)
        e2eeRoomCache = nil
        e2eeRoomLoaded = true
    }

    private func resetSyncSessionState() {
        defaults.removeObject(forKey: "lastClipID")
        defaults.removeObject(forKey: "hubInstanceID")
        activeHub = nil
        echo.reset()
        seenNonces.removeAll()
        seenNonceSet.removeAll()
        imageCache.removeAllObjects()
        authProblem = nil
    }

    static func parsePairing(_ raw: String) -> Pairing? { PolaClipPairing.parse(raw) }

    // MARK: Stream lifecycle

    func start() {
        streamTask?.cancel()
        guard authProblem == nil else { streamTask = nil; return } // dead pairing: wait for a re-pair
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
            if let room = e2eeRoom {
                switch await streamOnce(base: room.roomBaseURL, authToken: room.roomAuth) {
                case .established: backoff = 1
                case .failed: break
                case .unauthorized:
                    stopForGood(SyncError.unauthorized.errorDescription ?? "")
                    return
                }
                connected = false
                if Task.isCancelled { break }
                try? await Task.sleep(for: .seconds(backoff))
                backoff = min(backoff * 2, 15)
                continue
            }

            let candidates = hubCandidates
            guard !candidates.isEmpty, !token.isEmpty else {
                connected = false
                try? await Task.sleep(for: .seconds(2))
                continue
            }
            let base = candidates[idx % candidates.count]
            idx += 1
            switch await streamOnce(base: base, authToken: token) {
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
    private func streamOnce(base: String, authToken: String) async -> StreamResult {
        guard var c = URLComponents(string: base + "/api/events") else { return .failed }
        var items = [
            URLQueryItem(name: "device", value: displayDeviceName),
            URLQueryItem(name: "device_id", value: deviceID),
            URLQueryItem(name: "platform", value: "ios"),
            URLQueryItem(name: "meta", value: "1"),
        ]
        if lastClipID > 0 { items.append(URLQueryItem(name: "since", value: String(lastClipID))) }
        c.queryItems = items
        guard let url = c.url else { return .failed }
        var req = URLRequest(url: url)
        req.setValue("Bearer \(authToken)", forHTTPHeaderField: "Authorization")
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

    private func rememberNonce(_ nonce: String) -> Bool {
        guard !seenNonceSet.contains(nonce) else { return false }
        seenNonceSet.insert(nonce)
        seenNonces.append(nonce)
        if seenNonces.count > Self.maxSeenNonces {
            let old = seenNonces.removeFirst()
            seenNonceSet.remove(old)
        }
        return true
    }

    private func route(_ rawClip: Clip) {
        if rawClip.id > lastClipID { lastClipID = rawClip.id }
        if rawClip.device_id == deviceID { return } // our own send
        if let tid = rawClip.target_device_id, !tid.isEmpty {
            if tid != deviceID { return }
        } else if let tn = rawClip.target_device, !tn.isEmpty, tn.caseInsensitiveCompare(displayDeviceName) != .orderedSame {
            return
        }

        var clip = rawClip
        if rawClip.kind.lowercased() == "e2ee" {
            guard let room = e2eeRoom,
                  let nonce = rawClip.nonce, !nonce.isEmpty,
                  let ct = rawClip.ciphertext, !ct.isEmpty,
                  rememberNonce(nonce),
                  let inner = try? PolaClipRelayCrypto.decryptInner(nonceB64: nonce, ciphertextB64: ct, keyB64url: room.e2eeKey)
            else { return }
            let computedHash: String
            if let h = rawClip.hash, !h.isEmpty {
                computedHash = h
            } else {
                computedHash = PolaClipRelayCrypto.contentHash(roomId: room.roomId, plaintext: inner.contentBytes ?? Data())
            }
            clip = Clip(
                id: rawClip.id,
                kind: inner.kind,
                text: inner.text,
                mime: inner.mime,
                data_base64: inner.dataBase64,
                hash: computedHash,
                device: rawClip.device,
                device_id: rawClip.device_id,
                platform: rawClip.platform,
                target_device: rawClip.target_device,
                target_device_id: rawClip.target_device_id,
                ttl_seconds: inner.ttlSeconds ?? rawClip.ttl_seconds,
                ephemeral: inner.kind == "otp" ? true : rawClip.ephemeral
            )
        }

        if clip.isOneTime { // OTP: pasteboard + banner, never history
            receiveOTP(clip)
            return
        }
        guard echo.acceptInbound(clip.hash) else { return } // replay / our own echo, not A → B → A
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

        if let room = e2eeRoom {
            let inner: PolaClipRelayCrypto.InnerPayload
            if kind == "image" {
                guard let data else { throw URLError(.zeroByteResource) }
                inner = .init(kind: "image", text: nil, mime: "image/png", dataBase64: data.base64EncodedString(), ttlSeconds: nil)
            } else {
                // Relay v2.1 inner payload uses "text" (even for links, rendered via URL detection on peers).
                inner = .init(kind: "text", text: text, mime: nil, dataBase64: nil, ttlSeconds: nil)
            }
            let env = try PolaClipRelayCrypto.makeEnvelope(
                inner: inner,
                roomId: room.roomId,
                keyB64url: room.e2eeKey,
                device: displayDeviceName,
                deviceId: deviceID,
                targetId: targetDevice?.id,
                targetName: targetDevice?.name
            )
            guard let base = URL(string: room.roomBaseURL) else { throw URLError(.badURL) }
            var req = URLRequest(url: base.appendingPathComponent("api/clip"))
            req.httpMethod = "POST"
            req.setValue("Bearer \(room.roomAuth)", forHTTPHeaderField: "Authorization")
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = env.jsonBytes
            let (_, response) = try await URLSession.shared.data(for: req)
            if let http = response as? HTTPURLResponse {
                if PolaClipSecurity.isAuthFailure(status: http.statusCode) {
                    stopForGood(SyncError.unauthorized.errorDescription ?? "")
                    throw SyncError.unauthorized
                }
                if !(200..<300).contains(http.statusCode) { throw URLError(.badServerResponse) }
            }
            echo.noteOwn(env.hash)
            return
        }

        guard let base = hubURL else { throw SyncError.notPaired }
        var body: [String: Any] = ["kind": kind, "device": displayDeviceName, "device_id": deviceID, "platform": "ios"]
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
        guard !isE2EE, let base = hubURL else { return nil }
        var req = URLRequest(url: base.appendingPathComponent("api/history/\(clip.id)/raw"))
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        guard let (data, response) = try? await URLSession.shared.data(for: req),
              (response as? HTTPURLResponse)?.statusCode == 200, !data.isEmpty else { return nil }
        if let h = clip.hash, !h.isEmpty, h.lowercased() != Self.contentHash(kind: "image", data) { return nil }
        if let key { imageCache.setObject(data as NSData, forKey: key) }
        return data
    }

    /// Every write is `localOnly` (never handed to Universal Clipboard, so a remote clip cannot echo back out);
    /// secrets additionally expire after 60 s and are never altered by Markdown stripping.
    func copyToPasteboard(_ clip: Clip, raw: Bool = false) async {
        if let text = clip.text {
            let isSecret = PolaClipSecurity.looksSecret(text)
            let outText = (!raw && stripMarkdown && !isSecret) ? PolaClipMarkdownStripper.strip(text) : text
            Self.writePasteboard(text: outText, expiresAfter: isSecret ? PolaClipSecurity.sensitivePasteboardTTL : nil)
            if let room = e2eeRoom {
                echo.noteOwn(PolaClipRelayCrypto.contentHash(roomId: room.roomId, plaintext: Data(outText.utf8)))
            } else {
                echo.noteOwn(Self.contentHash(kind: clip.kind, Data(outText.utf8)))
            }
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

    #if DEBUG
    /// Populates in-memory visual preview cards in Simulator when launched with `-polaclip-demo`.
    /// Compiled out completely in Release / TestFlight builds.
    func loadDebugDemoPreview() {
        stop()
        connected = true
        authProblem = nil
        devices = [
            Device(id: "demo-mac", name: "MacBook Pro", platform: "macos", connected_at: nil),
            Device(id: "demo-win", name: "Workstation Win11", platform: "windows", connected_at: nil),
            Device(id: "demo-fold", name: "Galaxy Z Fold 8", platform: "android", connected_at: nil),
        ]
        lastOTP = "482916"
        otpExpiry = Date().addingTimeInterval(52)
        clips = [
            Clip(id: 101, kind: "text", text: "**构建命令**：`xcodebuild -project PolaClip.xcodeproj -scheme PolaClip -configuration Release archive`", mime: nil, data_base64: nil, hash: "demo-101", device: "MacBook Pro", device_id: "demo-mac", platform: "macos", target_device: nil, target_device_id: nil, ttl_seconds: nil, ephemeral: nil),
            Clip(id: 102, kind: "link", text: "https://appstoreconnect.apple.com/apps/6839066042/testflight/ios", mime: nil, data_base64: nil, hash: "demo-102", device: "Workstation Win11", device_id: "demo-win", platform: "windows", target_device: nil, target_device_id: nil, ttl_seconds: nil, ephemeral: nil),
            Clip(id: 103, kind: "text", text: "sk-proj-9f8e7d6c5b4a3210fedcba9876543210", mime: nil, data_base64: nil, hash: "demo-103", device: "MacBook Pro", device_id: "demo-mac", platform: "macos", target_device: nil, target_device_id: nil, ttl_seconds: nil, ephemeral: nil),
            Clip(id: 104, kind: "text", text: "今晚 8 点测试拍立贴四端局域网直连 + 悉尼盲中继同步体验，确认剪贴板和验证码 60 秒自动焚毁。", mime: nil, data_base64: nil, hash: "demo-104", device: "Galaxy Z Fold 8", device_id: "demo-fold", platform: "android", target_device: nil, target_device_id: nil, ttl_seconds: nil, ephemeral: nil),
        ]
    }
    #endif
}
