import CryptoKit
import Foundation
import Security

/// End-to-end encryption for the public multi-room blind relay
/// (`polaclip-relay`, protocol v2.1), plus the CrossDesk-style LAN fast path.
///
/// Pairing URI (what the QR code and the copy button carry):
/// `polaclip://e2ee?relay=<url-encoded-base>&room=<room_id>&auth=<room_auth>&key=<e2ee_key>`
/// - `room_id`: 32 lowercase hex chars (16 random bytes);
/// - `room_auth`: 32 random bytes, base64url without `=`. Sent to the relay as
///   the Bearer / SSE token (the relay stores only its SHA-256);
/// - `e2ee_key`: 32 random bytes, base64url without `=`. **Never** sent to the
///   relay; kept in a 0600 file on this Mac (never the keychain).
///
/// Envelope (RFC 5116 AES-256-GCM, no AAD): `nonce` = 12 random bytes and
/// `ciphertext` = ciphertext ‖ 16-byte tag, both standard base64. The
/// plaintext is the UTF-8 inner JSON
/// `{"kind":"text|image|otp","text":…,"mime":…,"data_base64":…,"ttl_seconds":…}`.
enum RelayCrypto {
    static let defaultPublicRelay = "https://polaclip.evilsngx.ccwu.cc"
    static let pairingHost = "e2ee"
    static let algorithm = "aes-256-gcm"
    static let nonceLength = 12
    static let tagLength = 16
    static let keyLength = 32

    enum CryptoError: Error, Equatable {
        case invalidKey, invalidNonce, invalidCiphertext, authenticationFailed, invalidPlaintext
    }

    // MARK: Room configuration

    struct RoomConfig: Equatable {
        /// `https://polaclip.evilsngx.ccwu.cc` (no trailing slash).
        let relay: String
        let roomID: String
        let roomAuth: String
        let e2eeKey: String

        /// `<relay>/r/<room_id>`: the base every `/api/*` path hangs off.
        var roomBaseURL: String { "\(relay)/r/\(roomID)" }

        var pairingURI: String {
            func enc(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: RelayCrypto.unreserved) ?? s }
            return "\(AppIdentity.urlScheme)://\(RelayCrypto.pairingHost)?relay=\(enc(relay))&room=\(enc(roomID))&auth=\(enc(roomAuth))&key=\(enc(e2eeKey))"
        }

        var isValid: Bool {
            RelayCrypto.normalizeRelay(relay) != nil && RelayCrypto.isValidRoomID(roomID)
                && RelayCrypto.isValidSecret(roomAuth) && RelayCrypto.isValidSecret(e2eeKey)
        }
    }

    /// RFC 3986 unreserved characters: everything else is percent-encoded.
    static let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    /// A fresh room: new id, new relay auth, new end-to-end key.
    static func generateRoom(relay: String = defaultPublicRelay) -> RoomConfig {
        RoomConfig(relay: normalizeRelay(relay) ?? defaultPublicRelay,
                   roomID: randomBytes(16).map { String(format: "%02x", $0) }.joined(),
                   roomAuth: base64url(randomBytes(32)),
                   e2eeKey: base64url(randomBytes(32)))
    }

    static func randomBytes(_ n: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: n)
        let status = SecRandomCopyBytes(kSecRandomDefault, n, &bytes)
        precondition(status == errSecSuccess, "SecRandomCopyBytes failed")
        return Data(bytes)
    }

    static func isValidRoomID(_ s: String) -> Bool {
        s.count == 32 && s.utf8.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102) }
    }

    /// `room_auth` and `e2ee_key`: base64url (no padding) of exactly 32 bytes.
    static func isValidSecret(_ s: String) -> Bool {
        guard s.count == 43, s.utf8.allSatisfy({ isBase64URLByte($0) }) else { return false }
        return base64urlDecode(s)?.count == keyLength
    }

    private static func isBase64URLByte(_ b: UInt8) -> Bool {
        (b >= 65 && b <= 90) || (b >= 97 && b <= 122) || (b >= 48 && b <= 57) || b == 45 || b == 95
    }

    /// `http(s)://host[:port][/path]`, without a trailing slash, query or fragment.
    static func normalizeRelay(_ raw: String) -> String? {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var comps = URLComponents(string: t), let scheme = comps.scheme?.lowercased(),
              scheme == "https" || scheme == "http", let host = comps.host, !host.isEmpty else { return nil }
        comps.scheme = scheme
        comps.query = nil
        comps.fragment = nil
        comps.user = nil
        comps.password = nil
        guard var s = comps.string else { return nil }
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }

    /// Parses `polaclip://e2ee?relay=…&room=…&auth=…&key=…`. Nil for anything
    /// malformed, so a broken code never half-configures sync.
    static func parsePairingURI(_ raw: String) -> RoomConfig? {
        let s = raw.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'<>`")))
        guard s.lowercased().hasPrefix("\(AppIdentity.urlScheme)://\(pairingHost)"),
              let comps = URLComponents(string: s), comps.host?.lowercased() == pairingHost else { return nil }
        let items = comps.queryItems ?? []
        func value(_ name: String) -> String? {
            items.first(where: { $0.name == name })?.value?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let relay = value("relay").flatMap(normalizeRelay), let room = value("room")?.lowercased(),
              let auth = value("auth"), let key = value("key") else { return nil }
        let cfg = RoomConfig(relay: relay, roomID: room, roomAuth: auth, e2eeKey: key)
        return cfg.isValid ? cfg : nil
    }

    // MARK: base64url

    static func base64url(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func base64urlDecode(_ s: String) -> Data? {
        var b64 = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let rem = b64.count % 4
        if rem == 1 { return nil }
        if rem != 0 { b64 += String(repeating: "=", count: 4 - rem) }
        return Data(base64Encoded: b64)
    }

    // MARK: AES-256-GCM

    /// The inner (encrypted) JSON.
    struct InnerPayload: Codable, Equatable {
        let kind: String
        var text: String?
        var mime: String?
        var data_base64: String?
        var ttl_seconds: Double?

        static func text(_ s: String) -> InnerPayload { InnerPayload(kind: "text", text: s) }
        static func image(_ png: Data, mime: String = "image/png") -> InnerPayload {
            InnerPayload(kind: "image", mime: mime, data_base64: png.base64EncodedString())
        }
        static func otp(_ code: String, ttl: Double) -> InnerPayload { InnerPayload(kind: "otp", text: code, ttl_seconds: ttl) }

        /// The clip's own bytes (text / code UTF-8, or the image), for hashing and dedup.
        var contentBytes: Data? {
            if kind == "image" { return data_base64.flatMap { Data(base64Encoded: $0) } }
            return text.map { Data($0.utf8) }
        }
    }

    /// The outer JSON posted to `/r/{room}/api/clip` or straight to a LAN peer.
    struct Envelope: Codable, Equatable {
        var kind = "e2ee"
        var alg = RelayCrypto.algorithm
        let nonce: String
        let ciphertext: String
        let meta_kind: String
        let size_bytes: Int
        let hash: String
        let device: String
        let device_id: String
        var platform = "macos"
        var target_device: String?
        var target_device_id: String?
        var ephemeral: Bool?
        var ttl_seconds: Double?
    }

    static func symmetricKey(_ keyB64url: String) throws -> SymmetricKey {
        guard let raw = base64urlDecode(keyB64url.trimmingCharacters(in: .whitespacesAndNewlines)),
              raw.count == keyLength else { throw CryptoError.invalidKey }
        return SymmetricKey(data: raw)
    }

    /// Seals `plaintext` with a fresh random 12-byte nonce.
    static func seal(_ plaintext: Data, keyB64url: String) throws -> (nonce: String, ciphertext: String) {
        let key = try symmetricKey(keyB64url)
        let box = try AES.GCM.seal(plaintext, using: key, nonce: AES.GCM.Nonce())
        var ct = Data(box.ciphertext)
        ct.append(box.tag)
        return (Data(box.nonce).base64EncodedString(), ct.base64EncodedString())
    }

    static func open(nonce: String, ciphertext: String, keyB64url: String) throws -> Data {
        let key = try symmetricKey(keyB64url)
        guard let n = Data(base64Encoded: nonce), n.count == nonceLength,
              let gcmNonce = try? AES.GCM.Nonce(data: n) else { throw CryptoError.invalidNonce }
        guard let ct = Data(base64Encoded: ciphertext), ct.count >= tagLength else { throw CryptoError.invalidCiphertext }
        do {
            let box = try AES.GCM.SealedBox(nonce: gcmNonce, ciphertext: ct.prefix(ct.count - tagLength),
                                            tag: ct.suffix(tagLength))
            return try AES.GCM.open(box, using: key)
        } catch {
            throw CryptoError.authenticationFailed
        }
    }

    static func encodeInner(_ inner: InnerPayload) throws -> Data {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try enc.encode(inner)
    }

    static func decryptInner(nonce: String, ciphertext: String, keyB64url: String) throws -> InnerPayload {
        let plain = try open(nonce: nonce, ciphertext: ciphertext, keyB64url: keyB64url)
        guard let inner = try? JSONDecoder().decode(InnerPayload.self, from: plain),
              ["text", "image", "otp"].contains(inner.kind) else { throw CryptoError.invalidPlaintext }
        return inner
    }

    /// `sha256(room_id + ':' + plaintext)` (hex). The relay recomputes its own
    /// `hash` anyway; receivers dedup on the decrypted content and the nonce.
    /// One-time codes are low-entropy (10^6 values), so their hint is bound
    /// to the random nonce instead and cannot be brute-forced back.
    static func contentHash(roomID: String, plaintext: Data) -> String {
        var h = SHA256()
        h.update(data: Data("\(roomID):".utf8))
        h.update(data: plaintext)
        return h.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Encrypts once: the same envelope goes to LAN peers and to the relay.
    static func makeEnvelope(_ inner: InnerPayload, roomID: String, keyB64url: String, device: String,
                             deviceID: String, target: (name: String?, id: String?)? = nil) throws -> Envelope {
        let plain = try encodeInner(inner)
        let sealed = try seal(plain, keyB64url: keyB64url)
        let content = inner.contentBytes ?? Data()
        let isOTP = inner.kind == "otp"
        let hash = isOTP ? contentHash(roomID: roomID, plaintext: Data((sealed.nonce + sealed.ciphertext).utf8))
                         : contentHash(roomID: roomID, plaintext: content)
        return Envelope(nonce: sealed.nonce, ciphertext: sealed.ciphertext, meta_kind: inner.kind,
                        size_bytes: content.count, hash: hash, device: device, device_id: deviceID,
                        target_device: target?.name, target_device_id: target?.id,
                        ephemeral: isOTP ? true : nil, ttl_seconds: isOTP ? (inner.ttl_seconds ?? 60) : nil)
    }

    static func encodeEnvelope(_ env: Envelope) throws -> Data {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try enc.encode(env)
    }
}

// MARK: - Routing (LAN first, relay as the safety net)

/// Which path the last clip took, shown in Settings → 跨设备同步.
enum SyncRoute: String, Equatable {
    /// Every recipient answered over the LAN: zero payload bytes touched the relay.
    case lanDirect
    /// Sent through the public relay as an end-to-end encrypted envelope.
    case e2eeRelay
    /// E2EE mode before anything was sent: LAN first, relay as fallback.
    case lanPreferred

    var label: String {
        switch self {
        case .lanDirect: return "⚡ 局域网直连"
        case .e2eeRelay: return "☁️ E2EE 加密中继"
        case .lanPreferred: return "⚡ 局域网优先 · ☁️ 中继兜底"
        }
    }
}

enum LanFastPath {
    /// A LAN peer that does not answer within this window is skipped.
    static let timeout: TimeInterval = 0.25

    enum Plan: Equatable {
        /// Try these `lan_url`s in parallel; any failure falls back to the relay.
        case lan([String])
        case relay
    }

    /// A `lan_url` we are willing to post the room auth to: private,
    /// CGNAT / Tailscale, link-local or `.local` only, and not our own.
    static func usableLanURL(_ raw: String?, ownLanURL: String = "") -> String? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty,
              let comps = URLComponents(string: raw), let scheme = comps.scheme?.lowercased(),
              scheme == "http" || scheme == "https", comps.host?.isEmpty == false else { return nil }
        var s = raw
        while s.hasSuffix("/") { s.removeLast() }
        guard CrossSync.isDirectLANOrTailscale(s) || (comps.host?.hasPrefix("169.254.") ?? false) else { return nil }
        if !ownLanURL.isEmpty, s == ownLanURL { return nil }
        return s
    }

    /// - targeted: that device's `lan_url`, else the relay;
    /// - broadcast: LAN only when **every** online peer has a usable
    ///   `lan_url`; otherwise the relay (nobody may miss the clip).
    static func plan(target: CrossSync.RemoteDevice?, peers: [CrossSync.RemoteDevice], ownLanURL: String = "") -> Plan {
        if let target {
            let match = peers.first { $0.id == target.id } ?? target
            if let url = usableLanURL(match.lanURL ?? target.lanURL, ownLanURL: ownLanURL) { return .lan([url]) }
            return .relay
        }
        guard !peers.isEmpty else { return .relay }
        var urls: [String] = []
        for p in peers {
            guard let url = usableLanURL(p.lanURL, ownLanURL: ownLanURL) else { return .relay }
            if !urls.contains(url) { urls.append(url) }
        }
        return .lan(urls)
    }

    static let session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.connectionProxyDictionary = [:]
        cfg.timeoutIntervalForRequest = timeout
        cfg.timeoutIntervalForResource = 8
        cfg.waitsForConnectivity = false
        cfg.httpMaximumConnectionsPerHost = 4
        return URLSession(configuration: cfg)
    }()

    /// One `POST <lan_url>/api/clip` with the room auth; true on 2xx.
    static func post(lanURL: String, body: Data, auth: String, deviceName: String = "", deviceID: String = "",
                     session: URLSession = LanFastPath.session) async -> Bool {
        guard let url = URL(string: "\(lanURL)/api/clip") else { return false }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        req.httpMethod = "POST"
        req.assumesHTTP3Capable = false
        req.setValue("Bearer \(auth)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !deviceName.isEmpty { req.setValue(deviceName, forHTTPHeaderField: "X-Device") }
        if !deviceID.isEmpty { req.setValue(deviceID, forHTTPHeaderField: "X-Device-Id") }
        req.setValue("macos", forHTTPHeaderField: "X-Platform")
        req.httpBody = body
        do {
            let (_, resp) = try await session.data(for: req)
            return (resp as? HTTPURLResponse).map { (200..<300).contains($0.statusCode) } ?? false
        } catch {
            return false
        }
    }

    /// LAN first per `plan`; any miss sends the same envelope through the
    /// relay (receivers drop the duplicate by nonce / content hash).
    static func deliver(body: Data, plan: Plan, auth: String, deviceName: String = "", deviceID: String = "",
                        relay: () async -> Bool) async -> (ok: Bool, route: SyncRoute) {
        if case .lan(let urls) = plan, !urls.isEmpty {
            let results = await withTaskGroup(of: Bool.self) { group -> [Bool] in
                for u in urls {
                    group.addTask { await post(lanURL: u, body: body, auth: auth, deviceName: deviceName, deviceID: deviceID) }
                }
                var out: [Bool] = []
                for await r in group { out.append(r) }
                return out
            }
            if results.count == urls.count, results.allSatisfy({ $0 }) { return (true, .lanDirect) }
        }
        return (await relay(), .e2eeRelay)
    }
}
