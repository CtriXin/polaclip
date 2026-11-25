import Foundation
import CryptoKit
import Security

/// End-to-end encryption for the public multi-room blind relay (`polaclip-relay`, protocol v2.1).
/// Pure Foundation + CryptoKit so host-side Swift tests verify byte-for-byte interoperability
/// with Android (`RelayCrypto.java`) and Windows (`RelayCrypto.cs`).
///
/// Pairing URI: `polaclip://e2ee?relay=<url-encoded-base>&room=<room_id>&auth=<room_auth>&key=<e2ee_key>`
/// - `room_id`: 32 lowercase hex chars (16 random bytes)
/// - `room_auth`: 32 random bytes, base64url without `=` (43 chars); sent as Bearer token to relay
/// - `e2ee_key`: 32 random bytes, base64url without `=` (43 chars); NEVER sent to relay
///
/// Envelope: RFC 5116 AES-256-GCM, no AAD, 12-byte random nonce (standard base64),
/// `ciphertext || 16-byte tag` (standard base64).
enum PolaClipRelayCrypto {
    static let defaultPublicRelay = "https://polaclip.evilsngx.ccwu.cc"
    static let algorithm = "aes-256-gcm"
    static let nonceLength = 12
    static let tagLength = 16
    static let keyLength = 32

    static let disclaimer = "公共中继服务器（polaclip.evilsngx.ccwu.cc）仅做加密密文转发，不存储、不解密、不拦截任何数据；端到端加密密钥仅保存在你的设备本地。"

    enum CryptoError: LocalizedError {
        case invalidKey, invalidBase64, invalidNonce, ciphertextTooShort, invalidPayload
        var errorDescription: String? {
            switch self {
            case .invalidKey: return "无效的 E2EE 密钥"
            case .invalidBase64: return "密文编码格式无效"
            case .invalidNonce: return "Nonce 长度无效"
            case .ciphertextTooShort: return "密文长度不足"
            case .invalidPayload: return "解密后的载荷格式无效"
            }
        }
    }

    struct RoomConfig: Equatable, Hashable {
        let relay: String
        let roomId: String
        let roomAuth: String
        let e2eeKey: String

        var roomBaseURL: String { "\(relay)/r/\(roomId)" }
        var roomPrefix: String { String(roomId.prefix(8)) }

        var pairingURI: String {
            "polaclip://e2ee?relay=\(PolaClipRelayCrypto.pctEncode(relay))&room=\(PolaClipRelayCrypto.pctEncode(roomId))&auth=\(PolaClipRelayCrypto.pctEncode(roomAuth))&key=\(PolaClipRelayCrypto.pctEncode(e2eeKey))"
        }

        var isValid: Bool {
            PolaClipRelayCrypto.normalizeRelay(relay) != nil
                && PolaClipRelayCrypto.isValidRoomId(roomId)
                && PolaClipRelayCrypto.isValidSecret(roomAuth)
                && PolaClipRelayCrypto.isValidSecret(e2eeKey)
        }
    }

    struct InnerPayload: Equatable {
        let kind: String // "text" | "link" | "image" | "otp"
        let text: String?
        let mime: String?
        let dataBase64: String?
        let ttlSeconds: Double?

        var contentBytes: Data? {
            if kind == "image" {
                guard let b64 = dataBase64, !b64.isEmpty else { return nil }
                return Data(base64Encoded: b64)
            }
            return text.map { Data($0.utf8) }
        }
    }

    struct EnvelopeResult {
        let jsonBytes: Data
        let nonce: String
        let ciphertext: String
        let hash: String
        let sizeBytes: Int
    }

    // MARK: - Room generation & URI parsing

    static func generateRoom(relay: String = defaultPublicRelay) -> RoomConfig {
        let norm = normalizeRelay(relay) ?? defaultPublicRelay
        return RoomConfig(
            relay: norm,
            roomId: hex(randomBytes(16)),
            roomAuth: base64url(randomBytes(keyLength)),
            e2eeKey: base64url(randomBytes(keyLength))
        )
    }

    static func randomBytes(_ count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        if status != errSecSuccess {
            for i in 0..<count { bytes[i] = UInt8.random(in: 0...255) }
        }
        return Data(bytes)
    }

    static func isValidRoomId(_ s: String) -> Bool {
        guard s.count == 32 else { return false }
        return s.utf8.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102) }
    }

    static func isValidSecret(_ s: String) -> Bool {
        guard s.count == 43 else { return false }
        let okChars = s.utf8.allSatisfy { b in
            (b >= 65 && b <= 90) || (b >= 97 && b <= 122) || (b >= 48 && b <= 57) || b == 45 || b == 95
        }
        guard okChars, let raw = base64urlDecode(s) else { return false }
        return raw.count == keyLength
    }

    static func normalizeRelay(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, let c = URLComponents(string: t),
              let sch = c.scheme?.lowercased(), sch == "https" || sch == "http",
              let host = c.host, !host.isEmpty,
              c.user == nil, c.password == nil, c.query == nil, c.fragment == nil
        else { return nil }
        let port = c.port.map { ":\($0)" } ?? ""
        var s = "\(sch)://\(host)\(port)\(c.percentEncodedPath)"
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }

    static func parsePairingURI(_ raw: String) -> RoomConfig? {
        let trimChars = CharacterSet(charactersIn: "\"'<>`")
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while let first = s.unicodeScalars.first, trimChars.contains(first) {
            s = String(s.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        while let last = s.unicodeScalars.last, trimChars.contains(last) {
            s = String(s.dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !s.isEmpty, s.count <= 4096 else { return nil }
        let low = s.lowercased()
        let rest: String
        if low.hasPrefix("polaclip://e2ee?") {
            rest = String(s.dropFirst("polaclip://e2ee?".count))
        } else if low.hasPrefix("polaclip://e2ee/?") {
            rest = String(s.dropFirst("polaclip://e2ee/?".count))
        } else {
            return nil
        }
        let query = rest.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? rest
        guard let relayRaw = queryParam(query, "relay"),
              let roomRaw = queryParam(query, "room"),
              let authRaw = queryParam(query, "auth"),
              let keyRaw = queryParam(query, "key"),
              let relay = normalizeRelay(relayRaw)
        else { return nil }
        let cfg = RoomConfig(
            relay: relay,
            roomId: roomRaw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
            roomAuth: authRaw.trimmingCharacters(in: .whitespacesAndNewlines),
            e2eeKey: keyRaw.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        return cfg.isValid ? cfg : nil
    }

    static func confirmMessage(for cfg: RoomConfig, currentSummary: String, currentlyPaired: Bool) -> String {
        var lines: [String] = [
            "中继服务器（完整地址）：\n\(cfg.relay)",
            "加密房间：\(cfg.roomPrefix)…（AES-256-GCM 端到端加密）",
        ]
        if cfg.relay.lowercased().hasPrefix("http://") {
            lines.append("⚠️ 注意：此中继地址使用明文 HTTP 传输，请仅在可信网络内使用。")
        }
        if currentlyPaired {
            let suffix = currentSummary.isEmpty ? "" : "（当前：\(currentSummary)）"
            lines.append("⚠️ 将替换现有配对\(suffix)。")
        }
        lines.append(disclaimer)
        lines.append("确认后，本机剪贴板将在本地加密后同步到此房间。若非您本人发起，请点取消。")
        return lines.joined(separator: "\n\n")
    }

    // MARK: - AES-256-GCM (RFC 5116, no AAD)

    static func seal(plaintext: Data, keyB64url: String) throws -> (nonce: String, ciphertext: String) {
        guard let keyBytes = base64urlDecode(keyB64url), keyBytes.count == keyLength else {
            throw CryptoError.invalidKey
        }
        let key = SymmetricKey(data: keyBytes)
        let nonceData = randomBytes(nonceLength)
        let nonce = try AES.GCM.Nonce(data: nonceData)
        let sealed = try AES.GCM.seal(plaintext, using: key, nonce: nonce)
        var ctAndTag = Data(capacity: sealed.ciphertext.count + sealed.tag.count)
        ctAndTag.append(sealed.ciphertext)
        ctAndTag.append(sealed.tag)
        return (nonceData.base64EncodedString(), ctAndTag.base64EncodedString())
    }

    static func open(nonceB64: String, ciphertextB64: String, keyB64url: String) throws -> Data {
        guard let keyBytes = base64urlDecode(keyB64url), keyBytes.count == keyLength else {
            throw CryptoError.invalidKey
        }
        guard let nonceData = Data(base64Encoded: nonceB64.trimmingCharacters(in: .whitespacesAndNewlines)),
              let ctAndTag = Data(base64Encoded: ciphertextB64.trimmingCharacters(in: .whitespacesAndNewlines))
        else { throw CryptoError.invalidBase64 }
        guard nonceData.count == nonceLength else { throw CryptoError.invalidNonce }
        guard ctAndTag.count >= tagLength else { throw CryptoError.ciphertextTooShort }
        let ct = ctAndTag.prefix(ctAndTag.count - tagLength)
        let tag = ctAndTag.suffix(tagLength)
        let box = try AES.GCM.SealedBox(nonce: try AES.GCM.Nonce(data: nonceData), ciphertext: ct, tag: tag)
        return try AES.GCM.open(box, using: SymmetricKey(data: keyBytes))
    }

    // MARK: - Inner payload & Envelope

    static func encodeInner(_ inner: InnerPayload) throws -> Data {
        var obj: [String: Any] = ["kind": inner.kind]
        if let d = inner.dataBase64 { obj["data_base64"] = d }
        if let m = inner.mime { obj["mime"] = m }
        if let t = inner.text { obj["text"] = t }
        if let ttl = inner.ttlSeconds {
            if ttl.rounded(.towardZero) == ttl && ttl.isFinite { obj["ttl_seconds"] = Int64(ttl) }
            else { obj["ttl_seconds"] = ttl }
        }
        return try JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])
    }

    static func decryptInner(nonceB64: String, ciphertextB64: String, keyB64url: String) throws -> InnerPayload {
        let plain = try open(nonceB64: nonceB64, ciphertextB64: ciphertextB64, keyB64url: keyB64url)
        guard let obj = try JSONSerialization.jsonObject(with: plain) as? [String: Any],
              let kind = obj["kind"] as? String,
              kind == "text" || kind == "link" || kind == "image" || kind == "otp"
        else { throw CryptoError.invalidPayload }
        let text = obj["text"] as? String
        let mime = obj["mime"] as? String
        let dataB64 = obj["data_base64"] as? String
        let ttl = (obj["ttl_seconds"] as? NSNumber)?.doubleValue
        return InnerPayload(kind: kind, text: text, mime: mime, dataBase64: dataB64, ttlSeconds: ttl)
    }

    static func contentHash(roomId: String, plaintext: Data) -> String {
        var h = SHA256()
        h.update(data: Data((roomId + ":").utf8))
        h.update(data: plaintext)
        return h.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func makeEnvelope(
        inner: InnerPayload,
        roomId: String,
        keyB64url: String,
        device: String,
        deviceId: String,
        targetId: String?,
        targetName: String?
    ) throws -> EnvelopeResult {
        let plain = try encodeInner(inner)
        let sealed = try seal(plaintext: plain, keyB64url: keyB64url)
        let content = inner.contentBytes ?? Data()
        let isOtp = inner.kind == "otp"
        let hashInput = isOtp ? Data((sealed.nonce + sealed.ciphertext).utf8) : content
        let hash = contentHash(roomId: roomId, plaintext: hashInput)

        var env: [String: Any] = [
            "alg": algorithm,
            "ciphertext": sealed.ciphertext,
            "device": device,
            "device_id": deviceId,
            "hash": hash,
            "kind": "e2ee",
            "meta_kind": inner.kind,
            "nonce": sealed.nonce,
            "platform": "ios",
            "size_bytes": content.count,
        ]
        if isOtp {
            env["ephemeral"] = true
            env["ttl_seconds"] = Int64(inner.ttlSeconds ?? 60)
        }
        if let tn = targetName, !tn.isEmpty { env["target_device"] = tn }
        if let tid = targetId, !tid.isEmpty { env["target_device_id"] = tid }
        let jsonBytes = try JSONSerialization.data(withJSONObject: env, options: [.sortedKeys])
        return EnvelopeResult(jsonBytes: jsonBytes, nonce: sealed.nonce, ciphertext: sealed.ciphertext, hash: hash, sizeBytes: content.count)
    }

    // MARK: - Encoding helpers

    static func base64url(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func base64urlDecode(_ s: String) -> Data? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, t.count % 4 != 1 else { return nil }
        var std = t.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let rem = std.count % 4
        if rem > 0 { std.append(String(repeating: "=", count: 4 - rem)) }
        return Data(base64Encoded: std)
    }

    static func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    static func pctEncode(_ s: String) -> String {
        var out = ""
        for b in s.utf8 {
            if (b >= 65 && b <= 90) || (b >= 97 && b <= 122) || (b >= 48 && b <= 57)
                || b == 45 || b == 46 || b == 95 || b == 126 {
                out.append(Character(UnicodeScalar(b)))
            } else {
                out.append(String(format: "%%%02X", b))
            }
        }
        return out
    }

    private static func queryParam(_ query: String, _ name: String) -> String? {
        for kv in query.split(separator: "&") {
            let parts = kv.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            if parts.count == 2, String(parts[0]) == name {
                let rawVal = String(parts[1]).replacingOccurrences(of: "+", with: "%2B")
                return rawVal.removingPercentEncoding
            }
        }
        return nil
    }
}
