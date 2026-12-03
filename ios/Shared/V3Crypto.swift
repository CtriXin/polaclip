import CryptoKit
import Foundation
import Security

/// PolaClip Sync Protocol v3 (PROTOCOL_V3.md v3.0-rc3) primitives and wire
/// formats for iOS, §2–§9. Pure, Foundation + CryptoKit + Security only (no
/// UIKit), mirroring the macOS `Sources/PolaClip/V3Crypto.swift` design byte
/// for byte. Every function is checked against `spec/v3/vectors.json`
/// (87/87 + 20 negative cases) by `ios/tests/run-tests.sh`.
///
/// Replaces the v2.1 `PolaClipRelayCrypto` prototype (no AAD, standard
/// base64, bearer `room_auth`, plaintext content hash) entirely.
///
/// NOTE: never compiled into `PolaClipKeyboard` (§12: the keyboard extension
/// MUST NOT obtain any key material).
enum V3 {
    // MARK: Constants (§4.7, §5.2, §7.1, §10.5)

    static let version = 3
    static let maxBody = 16_777_216
    static let maxHeader = 4096
    static let maxRawBytes = 12_574_720
    static let envelopeOverhead = 4 + 4096 + 16
    static let maxSeq: UInt64 = (1 << 53) - 1
    static let maxTTLSeconds = 3600
    static let maxLanHint = 256
    static let skewSeconds: Int64 = 60
    static let pairWindowSeconds = 120
    static let commitQuotaPerMode = 3
    static let sasAttempts = 3
    static let maxPairName = 64
    static let platforms: Set<String> = ["macos", "windows", "android", "ios"]
    static let imageMimes: Set<String> = ["image/png", "image/jpeg", "image/gif", "image/webp", "image/heic", "image/tiff"]

    enum Failure: Error, Equatable { case format, auth, inner }

    // MARK: Encoding (§2)

    static func b64u(_ d: Data) -> String {
        d.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
    static func b64u(_ b: [UInt8]) -> String { b64u(Data(b)) }

    /// Strict unpadded base64url: rejects '=', '+', '/', whitespace,
    /// impossible lengths and non-canonical trailing bits. `length` >= 0
    /// additionally requires that many decoded bytes.
    static func b64uDecode(_ s: String, length: Int = -1) -> Data? {
        let u = Array(s.utf8)
        for c in u {
            let ok = (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || (c >= 48 && c <= 57) || c == 45 || c == 95
            if !ok { return nil }
        }
        if u.count % 4 == 1 { return nil }
        var std = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let rem = std.count % 4
        if rem != 0 { std += String(repeating: "=", count: 4 - rem) }
        guard let d = Data(base64Encoded: std) else { return nil }
        guard b64u(d) == s else { return nil }   // canonical trailing bits only
        if length >= 0 && d.count != length { return nil }
        return d
    }

    static func hex(_ d: Data) -> String { d.map { String(format: "%02x", $0) }.joined() }

    static func hexDecode(_ s: String) -> Data? {
        let u = Array(s.utf8)
        guard u.count % 2 == 0 else { return nil }
        var out = Data(capacity: u.count / 2)
        func nib(_ c: UInt8) -> UInt8? {
            switch c {
            case 48...57: return c - 48
            case 97...102: return c - 87
            case 65...70: return c - 55
            default: return nil
            }
        }
        var i = 0
        while i < u.count {
            guard let h = nib(u[i]), let l = nib(u[i + 1]) else { return nil }
            out.append(h << 4 | l)
            i += 2
        }
        return out
    }

    /// `^[0-9a-f]{32}$` (room_id / device_id).
    static func isHex32(_ s: String) -> Bool {
        let u = Array(s.utf8)
        return u.count == 32 && u.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102) }
    }

    static func u32be(_ x: UInt32) -> Data { Data([UInt8(x >> 24 & 0xff), UInt8(x >> 16 & 0xff), UInt8(x >> 8 & 0xff), UInt8(x & 0xff)]) }
    static func lp(_ x: Data) -> Data { var d = Data([UInt8(x.count >> 8 & 0xff), UInt8(x.count & 0xff)]); d.append(x); return d }
    static func lines(_ parts: [String]) -> Data { Data(parts.joined(separator: "\n").utf8) }

    // MARK: Hash / MAC / KDF / AEAD

    static func sha256(_ d: Data) -> Data { Data(SHA256.hash(data: d)) }

    static func hmac(_ key: Data, _ parts: Data...) -> Data {
        var h = HMAC<SHA256>(key: SymmetricKey(data: key))
        for p in parts { h.update(data: p) }
        return Data(h.finalize())
    }

    static func hkdfExtract(salt: Data, ikm: Data) -> Data { hmac(salt, ikm) }

    static func hkdfExpand(prk: Data, info: Data, length: Int) -> Data {
        var out = Data()
        var t = Data()
        var i: UInt8 = 1
        while out.count < length {
            t = hmac(prk, t, info, Data([i]))
            out.append(t)
            i &+= 1
        }
        return out.prefix(length)
    }

    /// Constant-time equality.
    static func equal(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count else { return false }
        var acc: UInt8 = 0
        for (x, y) in zip(a, b) { acc |= x ^ y }
        return acc == 0
    }

    static func random(_ n: Int) -> Data {
        var b = [UInt8](repeating: 0, count: n)
        let rc = SecRandomCopyBytes(kSecRandomDefault, n, &b)
        precondition(rc == errSecSuccess, "CSPRNG failure")
        return Data(b)
    }

    static func randomHex32() -> String { hex(random(16)) }

    /// AES-256-GCM, output = C ‖ tag16.
    static func gcmSeal(key: Data, nonce: Data, plaintext: Data, aad: Data) throws -> Data {
        guard key.count == 32, nonce.count == 12 else { throw Failure.format }
        let box = try AES.GCM.seal(plaintext, using: SymmetricKey(data: key), nonce: AES.GCM.Nonce(data: nonce), authenticating: aad)
        return box.ciphertext + box.tag
    }

    static func gcmOpen(key: Data, nonce: Data, sealed: Data, aad: Data) throws -> Data {
        guard key.count == 32, nonce.count == 12, sealed.count >= 16 else { throw Failure.format }
        do {
            let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: nonce), ciphertext: sealed.prefix(sealed.count - 16),
                                            tag: sealed.suffix(16))
            return try AES.GCM.open(box, using: SymmetricKey(data: key), authenticating: aad)
        } catch { throw Failure.auth }
    }

    // MARK: Key hierarchy (§3.2) — no registry_key (N1)

    struct GroupKeys: Equatable, Sendable { let prk: Data; let content: Data; let groupMac: Data; let epoch: UInt32 }
    struct OwnerKeys: Equatable, Sendable { let prk: Data; let authRelay: Data; let authLan: Data }
    struct DeviceKeys: Equatable, Sendable { let prk: Data; let relayAuth: Data; let lanAuth: Data; let wrap: Data }

    static func groupKeys(roomID: String, groupSecret: Data, epoch: UInt32) throws -> GroupKeys {
        guard let room = isHex32(roomID) ? hexDecode(roomID) : nil, groupSecret.count == 32, epoch >= 1 else { throw Failure.format }
        let prk = hkdfExtract(salt: room, ikm: groupSecret)
        return GroupKeys(prk: prk,
                         content: hkdfExpand(prk: prk, info: Data("polaclip/v3/content".utf8) + u32be(epoch), length: 32),
                         groupMac: hkdfExpand(prk: prk, info: Data("polaclip/v3/group-mac".utf8) + u32be(epoch), length: 32),
                         epoch: epoch)
    }

    static func ownerKeys(roomID: String, ownerSecret: Data) throws -> OwnerKeys {
        guard let room = isHex32(roomID) ? hexDecode(roomID) : nil, ownerSecret.count == 32 else { throw Failure.format }
        let prk = hkdfExtract(salt: room, ikm: ownerSecret)
        return OwnerKeys(prk: prk,
                         authRelay: hkdfExpand(prk: prk, info: Data("polaclip/v3/owner-auth/relay".utf8), length: 32),
                         authLan: hkdfExpand(prk: prk, info: Data("polaclip/v3/owner-auth/lan".utf8), length: 32))
    }

    static func deviceKeys(roomID: String, deviceID: String, deviceSecret: Data) throws -> DeviceKeys {
        guard isHex32(roomID), isHex32(deviceID), let room = hexDecode(roomID), let dev = hexDecode(deviceID),
              deviceSecret.count == 32 else { throw Failure.format }
        let prk = hkdfExtract(salt: room + dev, ikm: deviceSecret)
        return DeviceKeys(prk: prk,
                          relayAuth: hkdfExpand(prk: prk, info: Data("polaclip/v3/device/relay-auth".utf8), length: 32),
                          lanAuth: hkdfExpand(prk: prk, info: Data("polaclip/v3/device/lan-auth".utf8), length: 32),
                          wrap: hkdfExpand(prk: prk, info: Data("polaclip/v3/device/wrap".utf8), length: 32))
    }

    static func deviceSecretHash(_ secret: Data) -> String { b64u(sha256(secret)) }

    // MARK: Minimal JSON writer (deterministic field order) / reader

    static func jsonString(_ s: String) -> String {
        var out = "\""
        for u in s.unicodeScalars {
            switch u {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "\u{2028}": out += "\\u2028"
            case "\u{2029}": out += "\\u2029"
            default:
                if u.value < 0x20 { out += String(format: "\\u%04x", u.value) } else { out.unicodeScalars.append(u) }
            }
        }
        return out + "\""
    }

    typealias JSONObject = [String: Any]

    static func parseObject(_ d: Data) -> JSONObject? {
        (try? JSONSerialization.jsonObject(with: d, options: [])) as? JSONObject
    }

    static func isBool(_ v: Any?) -> Bool {
        guard let n = v as? NSNumber else { return false }
        return CFGetTypeID(n) == CFBooleanGetTypeID()
    }

    /// A JSON integer (not a bool, not a fraction).
    static func int(_ v: Any?) -> Int64? {
        guard let n = v as? NSNumber, !isBool(n) else { return nil }
        let t = String(cString: n.objCType)
        if t == "d" || t == "f" {
            let d = n.doubleValue
            guard d == d.rounded(), abs(d) < 9.0e15 else { return nil }
            return Int64(d)
        }
        return n.int64Value
    }

    static func bool(_ v: Any?) -> Bool? { isBool(v) ? (v as! NSNumber).boolValue : nil }

    // MARK: Envelope (§4.1, §4.2, §4.5)

    static let envelopeFields = ["v", "kind", "alg", "room_id", "key_epoch", "sender_device_id", "instance_id", "seq", "ts",
                                 "meta_kind", "ephemeral", "ttl_seconds", "target_device_id", "nonce", "ciphertext"]

    struct Envelope: Equatable, Sendable {
        var roomID: String
        var keyEpoch: UInt32
        var senderDeviceID: String
        var instanceID: String
        var seq: UInt64
        var ts: Int64
        var metaKind: String
        var ephemeral: Bool
        var ttlSeconds: Int
        var targetDeviceID: String
        var nonce: String = ""
        var ciphertext: String = ""
        /// relay-added (`id`, never in AAD).
        var relayID: String? = nil

        /// §4.2: 11 lines, no trailing newline.
        var aad: Data {
            V3.lines(["POLA3-AAD", roomID, String(keyEpoch), senderDeviceID, instanceID, String(seq), String(ts), metaKind,
                      ephemeral ? "1" : "0", String(ttlSeconds), targetDeviceID])
        }

        /// Exact §14 E8 byte layout.
        func marshal() -> Data {
            let s = "{\"v\":3,\"kind\":\"e2ee\",\"alg\":\"A256GCM\",\"room_id\":\(V3.jsonString(roomID)),\"key_epoch\":\(keyEpoch),"
                + "\"sender_device_id\":\(V3.jsonString(senderDeviceID)),\"instance_id\":\(V3.jsonString(instanceID)),"
                + "\"seq\":\(seq),\"ts\":\(ts),\"meta_kind\":\(V3.jsonString(metaKind)),\"ephemeral\":\(ephemeral),"
                + "\"ttl_seconds\":\(ttlSeconds),\"target_device_id\":\(V3.jsonString(targetDeviceID)),"
                + "\"nonce\":\(V3.jsonString(nonce)),\"ciphertext\":\(V3.jsonString(ciphertext))}"
            return Data(s.utf8)
        }

        /// Charset / range checks (§4.1). Receivers MUST run this before building the AAD.
        func validate() -> Bool {
            guard V3.isHex32(roomID), keyEpoch >= 1, V3.isHex32(senderDeviceID), seq >= 1, seq <= V3.maxSeq, ts >= 0,
                  metaKind == "text" || metaKind == "image",
                  targetDeviceID.isEmpty || V3.isHex32(targetDeviceID),
                  V3.b64uDecode(instanceID, length: 8) != nil, V3.b64uDecode(nonce, length: 12) != nil,
                  ciphertext.count >= 22, V3.b64uDecode(ciphertext) != nil else { return false }
            if ephemeral { return ttlSeconds >= 1 && ttlSeconds <= V3.maxTTLSeconds }
            return ttlSeconds == 0
        }

        mutating func seal(contentKey: Data, nonce n: Data, inner: Data) throws {
            nonce = V3.b64u(n)
            ciphertext = V3.b64u(try V3.gcmSeal(key: contentKey, nonce: n, plaintext: inner, aad: aad))
        }

        func open(contentKey: Data) throws -> Data {
            guard validate(), let n = V3.b64uDecode(nonce, length: 12), let ct = V3.b64uDecode(ciphertext) else { throw Failure.format }
            return try V3.gcmOpen(key: contentKey, nonce: n, sealed: ct, aad: aad)
        }

        var ciphertextDecodedLength: Int { ciphertext.count * 3 / 4 }
    }

    enum EnvelopeParse: Equatable { case ok(Envelope), badRequest, unknownField, e2eeRequired }

    /// Server-side strict parse (§4.5 rules 2–4, S11): unknown top-level
    /// fields → unknown_field; kind ≠ e2ee → e2ee_required.
    static func parseEnvelopeStrict(_ body: Data) -> EnvelopeParse {
        guard let o = parseObject(body) else { return .badRequest }
        guard let kind = o["kind"] as? String else { return .badRequest }
        if kind != "e2ee" { return .e2eeRequired }
        if o.keys.contains(where: { !envelopeFields.contains($0) }) { return .unknownField }
        guard let e = envelope(from: o), e.validate() else { return .badRequest }
        return .ok(e)
    }

    /// Receiver-side parse (§4.6-1): unknown fields are ignored.
    static func parseEnvelope(_ body: Data) -> Envelope? {
        guard let o = parseObject(body), let e = envelope(from: o), e.validate() else { return nil }
        return e
    }

    static func envelope(from o: JSONObject) -> Envelope? {
        guard int(o["v"]) == 3, o["kind"] as? String == "e2ee", o["alg"] as? String == "A256GCM",
              let room = o["room_id"] as? String, let ep = int(o["key_epoch"]), ep >= 1, ep <= Int64(UInt32.max),
              let sender = o["sender_device_id"] as? String, let inst = o["instance_id"] as? String,
              let seq = int(o["seq"]), seq >= 1, let ts = int(o["ts"]), let mk = o["meta_kind"] as? String,
              let eph = bool(o["ephemeral"]), let ttl = int(o["ttl_seconds"]), ttl >= 0, ttl <= 3600,
              let target = o["target_device_id"] as? String, let nonce = o["nonce"] as? String,
              let ct = o["ciphertext"] as? String else { return nil }
        return Envelope(roomID: room, keyEpoch: UInt32(ep), senderDeviceID: sender, instanceID: inst, seq: UInt64(seq), ts: ts,
                        metaKind: mk, ephemeral: eph, ttlSeconds: Int(ttl), targetDeviceID: target, nonce: nonce,
                        ciphertext: ct, relayID: o["id"] as? String)
    }

    // MARK: Inner framing (§4.3)

    struct InnerHeader: Equatable, Sendable { let kind: String; let mime: String?; let len: Int; let sha256: String }

    static func innerHeaderJSON(kind: String, mime: String?, raw: Data) -> Data {
        var s = "{\"v\":3,\"kind\":\(jsonString(kind)),"
        if let mime { s += "\"mime\":\(jsonString(mime))," }
        s += "\"len\":\(raw.count),\"sha256\":\(jsonString(b64u(sha256(raw))))}"
        return Data(s.utf8)
    }

    /// `u32be(len(header)) ‖ header ‖ raw ‖ 0x00 pad`. `padTo` 0 = no padding.
    static func buildInner(kind: String, mime: String?, raw: Data, padTo: Int = 0) throws -> Data {
        guard raw.count <= maxRawBytes else { throw Failure.format }
        let header = innerHeaderJSON(kind: kind, mime: mime, raw: raw)
        guard header.count <= maxHeader else { throw Failure.format }
        var out = u32be(UInt32(header.count)) + header + raw
        if padTo > 0 {
            guard padTo >= out.count else { throw Failure.format }
            out.append(Data(count: padTo - out.count))
        }
        return out
    }

    /// §4.3 SHOULD: pad text/otp to 256 B / 1 KiB / 4 KiB / 16 KiB / 64 KiB …,
    /// capped (§4.7) so `len(inner) + 16 ≤ cap + ENVELOPE_OVERHEAD`.
    static func paddedLength(for innerLength: Int, relayTextCap: Int?) -> Int {
        var bucket = 256
        while bucket < innerLength { bucket *= 4 }
        if let cap = relayTextCap, cap > 0 { bucket = min(bucket, cap + envelopeOverhead - 16) }
        return max(bucket, innerLength)
    }

    /// Strict receiver parse incl. inner/outer consistency (§4.3 table).
    static func parseInner(_ inner: Data, metaKind: String, ephemeral: Bool) throws -> (InnerHeader, Data) {
        let b = [UInt8](inner)
        guard b.count >= 4 else { throw Failure.inner }
        let hl = Int(b[0]) << 24 | Int(b[1]) << 16 | Int(b[2]) << 8 | Int(b[3])
        guard hl >= 2, hl <= maxHeader, 4 + hl <= b.count,
              let o = parseObject(Data(b[4..<(4 + hl)])), int(o["v"]) == 3, let kind = o["kind"] as? String,
              let len = int(o["len"]), len >= 0, len <= Int64(maxRawBytes), let sha = o["sha256"] as? String else { throw Failure.inner }
        let restStart = 4 + hl
        guard Int(len) <= b.count - restStart else { throw Failure.inner }
        let rawEnd = restStart + Int(len)
        for i in rawEnd..<b.count where b[i] != 0 { throw Failure.inner }
        let raw = Data(b[restStart..<rawEnd])
        guard sha == b64u(sha256(raw)) else { throw Failure.inner }
        let mime = o["mime"] as? String
        if o["mime"] != nil && mime == nil { throw Failure.inner }
        switch kind {
        case "text": guard metaKind == "text", mime == nil else { throw Failure.inner }
        case "otp", "pin", "leave": guard metaKind == "text", ephemeral, mime == nil else { throw Failure.inner }
        case "image": guard metaKind == "image", let m = mime, imageMimes.contains(m) else { throw Failure.inner }
        default: throw Failure.inner
        }
        return (InnerHeader(kind: kind, mime: mime, len: Int(len), sha256: sha), raw)
    }

    static func leaveProof(wrapKey: Data, roomID: String, deviceID: String, epoch: UInt32) -> String {
        b64u(hmac(wrapKey, lines(["POLA3-LEAVE", roomID, deviceID, String(epoch)])))
    }

    // MARK: Request signing (§5)

    enum Label: String { case req = "POLA3-REQ", owner = "POLA3-OWNER", admin = "POLA3-ADMIN" }

    static func canonical(_ label: Label, method: String, path: String, rawQuery: String, deviceID: String, ts: Int64,
                          nonce: String, body: Data) -> Data {
        lines([label.rawValue, method, path, rawQuery, deviceID, String(ts), nonce, hex(sha256(body))])
    }

    static func sign(key: Data, _ canonical: Data) -> String { b64u(hmac(key, canonical)) }

    /// §5.1 S6: the signed path is the request path with the base's path prefix removed.
    static func signedPath(base: String, fullURL: String) -> String? {
        guard let b = URLComponents(string: base), let f = URLComponents(string: fullURL) else { return nil }
        var prefix = b.percentEncodedPath
        while prefix.hasSuffix("/") { prefix.removeLast() }
        let p = f.percentEncodedPath
        guard p.hasPrefix(prefix + "/") else { return nil }
        return String(p.dropFirst(prefix.count))
    }

    static func timestampSkew(_ ts: Int64, now: Int64) -> Int64 {
        let (difference, overflow) = ts.subtractingReportingOverflow(now)
        return overflow ? (ts < now ? Int64.min : Int64.max) : difference
    }

    static func skewOK(_ ts: Int64, now: Int64) -> Bool {
        timestampSkew(ts, now: now).magnitude <= UInt64(skewSeconds)
    }

    struct SignedHeaders: Equatable, Sendable {
        var fields: [String: String]
    }

    /// Builds the §5 header set. `deviceKey` nil → no X-Pola-Device/Sig (admin-only).
    static func signHeaders(method: String, path: String, rawQuery: String, body: Data, deviceID: String, deviceKey: Data?,
                            ownerKey: Data? = nil, adminKey: Data? = nil, grp: Bool = false, ts: Int64,
                            nonce: Data = V3.random(16)) -> [String: String] {
        let n = b64u(nonce)
        var h = ["X-Pola-Ver": "3", "X-Pola-Ts": String(ts), "X-Pola-Nonce": n]
        if !deviceID.isEmpty { h["X-Pola-Device"] = deviceID }
        if let k = deviceKey {
            h["X-Pola-Sig"] = sign(key: k, canonical(.req, method: method, path: path, rawQuery: rawQuery, deviceID: deviceID, ts: ts, nonce: n, body: body))
        }
        if let k = ownerKey {
            h["X-Pola-Owner-Sig"] = sign(key: k, canonical(.owner, method: method, path: path, rawQuery: rawQuery, deviceID: deviceID, ts: ts, nonce: n, body: body))
        }
        if let k = adminKey {
            h["X-Pola-Admin-Sig"] = sign(key: k, canonical(.admin, method: method, path: path, rawQuery: rawQuery, deviceID: deviceID, ts: ts, nonce: n, body: body))
        }
        if grp { h["X-Pola-Auth"] = "grp" }
        return h
    }

    // MARK: Mailbox (§6.5)

    struct RosterEntry: Equatable, Hashable, Sendable, Codable {
        var deviceID: String
        var name: String
        var platform: String
        var role: String

        enum CodingKeys: String, CodingKey { case deviceID = "device_id", name, platform, role }

        var json: String {
            "{\"device_id\":\(V3.jsonString(deviceID)),\"name\":\(V3.jsonString(name)),\"platform\":\(V3.jsonString(platform)),\"role\":\(V3.jsonString(role))}"
        }

        static func from(_ v: Any?) -> RosterEntry? {
            guard let o = v as? JSONObject, let id = o["device_id"] as? String, V3.isHex32(id), let n = o["name"] as? String,
                  let p = o["platform"] as? String, let r = o["role"] as? String else { return nil }
            return RosterEntry(deviceID: id, name: n, platform: p, role: r)
        }
    }

    static func rosterJSON(_ r: [RosterEntry]) -> String { "[" + r.map(\.json).joined(separator: ",") + "]" }

    struct MailboxMsg: Equatable, Sendable {
        var kind: String
        var roomID: String
        var deviceID: String
        var keyEpoch: UInt32
        var rosterRev: UInt64
        var nonce: String = ""
        var ciphertext: String = ""

        var aad: Data { V3.mailboxAAD(kind: kind, roomID: roomID, deviceID: deviceID, epoch: keyEpoch, rev: rosterRev) }

        var json: String {
            "{\"v\":3,\"kind\":\(V3.jsonString(kind)),\"room_id\":\(V3.jsonString(roomID)),\"device_id\":\(V3.jsonString(deviceID)),"
                + "\"key_epoch\":\(keyEpoch),\"roster_rev\":\(rosterRev),\"nonce\":\(V3.jsonString(nonce)),\"ciphertext\":\(V3.jsonString(ciphertext))}"
        }

        static func from(_ v: Any?) -> MailboxMsg? {
            guard let o = v as? JSONObject, V3.int(o["v"]) == 3, let k = o["kind"] as? String, k == "rekey" || k == "roster",
                  let room = o["room_id"] as? String, V3.isHex32(room), let dev = o["device_id"] as? String, V3.isHex32(dev),
                  let ep = V3.int(o["key_epoch"]), ep >= 1, ep <= Int64(UInt32.max), let rev = V3.int(o["roster_rev"]), rev >= 1,
                  let n = o["nonce"] as? String, let ct = o["ciphertext"] as? String else { return nil }
            return MailboxMsg(kind: k, roomID: room, deviceID: dev, keyEpoch: UInt32(ep), rosterRev: UInt64(rev), nonce: n, ciphertext: ct)
        }

        mutating func seal(wrapKey: Data, nonce n: Data = V3.random(12), plaintext: Data) throws {
            nonce = V3.b64u(n)
            ciphertext = V3.b64u(try V3.gcmSeal(key: wrapKey, nonce: n, plaintext: plaintext, aad: aad))
        }

        func open(wrapKey: Data) throws -> Data {
            guard let n = V3.b64uDecode(nonce, length: 12), let ct = V3.b64uDecode(ciphertext) else { throw Failure.format }
            return try V3.gcmOpen(key: wrapKey, nonce: n, sealed: ct, aad: aad)
        }
    }

    static func mailboxAAD(kind: String, roomID: String, deviceID: String, epoch: UInt32, rev: UInt64) -> Data {
        lines(["POLA3-MBOX", kind, roomID, deviceID, String(epoch), String(rev)])
    }

    /// Exact §14 X2 / X5 layout.
    static func mailboxPlaintext(kind: String, epoch: UInt32, rev: UInt64, groupSecret: Data?, roster: [RosterEntry],
                                 issuedBy: String, ts: Int64) -> Data {
        var s = "{\"v\":3,\"kind\":\(jsonString(kind)),\"key_epoch\":\(epoch),\"roster_rev\":\(rev),"
        if let g = groupSecret { s += "\"group_secret\":\(jsonString(b64u(g)))," }
        s += "\"roster\":\(rosterJSON(roster)),\"issued_by\":\(jsonString(issuedBy)),\"ts\":\(ts)}"
        return Data(s.utf8)
    }

    struct MailboxPlain: Equatable, Sendable {
        let kind: String
        let keyEpoch: UInt32
        let rosterRev: UInt64
        let groupSecret: Data?
        let roster: [RosterEntry]
        let issuedBy: String
    }

    /// §6.5 receiver checks: fields match the outer message, issued by the
    /// grant's owner, exactly one owner (== owner_device_id), self present,
    /// no `owner_secret` / `registry`.
    static func checkMailboxPlain(_ m: MailboxMsg, plaintext: Data, ownerID: String, selfID: String) -> MailboxPlain? {
        guard let o = parseObject(plaintext), o["owner_secret"] == nil, o["registry"] == nil, int(o["v"]) == 3,
              o["kind"] as? String == m.kind, int(o["key_epoch"]) == Int64(m.keyEpoch), int(o["roster_rev"]) == Int64(m.rosterRev),
              o["issued_by"] as? String == ownerID, let arr = o["roster"] as? [Any] else { return nil }
        var gs: Data?
        if m.kind == "rekey" {
            guard let g = o["group_secret"] as? String, let d = b64uDecode(g, length: 32) else { return nil }
            gs = d
        } else if o["group_secret"] != nil { return nil }
        let roster = arr.compactMap(RosterEntry.from)
        guard roster.count == arr.count, validRoster(roster, ownerID: ownerID, selfID: selfID) else { return nil }
        return MailboxPlain(kind: m.kind, keyEpoch: m.keyEpoch, rosterRev: m.rosterRev, groupSecret: gs, roster: roster, issuedBy: ownerID)
    }

    static func validRoster(_ roster: [RosterEntry], ownerID: String, selfID: String) -> Bool {
        var owners = 0
        var me = false
        var seen = Set<String>()
        for r in roster {
            guard seen.insert(r.deviceID).inserted else { return false }
            switch r.role {
            case "owner": owners += 1; if r.deviceID != ownerID { return false }
            case "member": break
            default: return false
            }
            if r.deviceID == selfID { me = true }
        }
        return owners == 1 && me
    }

    // MARK: LAN (§9)

    static func lanHintAAD(roomID: String, epoch: UInt32, deviceID: String) -> Data {
        lines(["POLA3-LANHINT", roomID, String(epoch), deviceID])
    }

    static func sealLanHint(contentKey: Data, roomID: String, epoch: UInt32, deviceID: String, lanURL: String,
                            nonce: Data = V3.random(12)) throws -> String {
        let ct = try gcmSeal(key: contentKey, nonce: nonce, plaintext: Data(lanURL.utf8),
                             aad: lanHintAAD(roomID: roomID, epoch: epoch, deviceID: deviceID))
        return b64u(nonce) + "." + b64u(ct)
    }

    static func openLanHint(contentKey: Data, roomID: String, epoch: UInt32, deviceID: String, hint: String) throws -> String {
        guard hint.count <= maxLanHint else { throw Failure.format }
        let parts = hint.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, let n = b64uDecode(String(parts[0]), length: 12), let ct = b64uDecode(String(parts[1])) else { throw Failure.format }
        let pt = try gcmOpen(key: contentKey, nonce: n, sealed: ct, aad: lanHintAAD(roomID: roomID, epoch: epoch, deviceID: deviceID))
        guard let s = String(data: pt, encoding: .utf8) else { throw Failure.format }
        return s
    }

    /// §9.3: `n_b64u` is the b64u ASCII as sent, not the decoded bytes.
    static func lanHelloProof(groupMac: Data, roomID: String, deviceID: String, n: String) -> String {
        b64u(hmac(groupMac, lines(["POLA3-LAN-HELLO", roomID, deviceID, n])))
    }

    static func mdnsTag(groupMac: Data, roomID: String, unix: Int64) -> String {
        b64u(hmac(groupMac, lines(["POLA3-MDNS", roomID, String(unix / 86400)])).prefix(8))
    }

    /// §9.2 address rules (the old relay `sanitizeLanURL` / `lanHostOK`, now client-side).
    static func sanitizeLanURL(_ raw: String) -> String? {
        guard let c = URLComponents(string: raw), let scheme = c.scheme?.lowercased(), scheme == "http" || scheme == "https",
              c.user == nil, c.password == nil, c.query == nil, c.fragment == nil, c.path.isEmpty || c.path == "/",
              let host = c.host?.lowercased(), !host.isEmpty, !raw.contains("@") else { return nil }
        guard lanHostOK(host) else { return nil }
        var out = "\(scheme)://\(host.contains(":") ? "[\(host)]" : host)"
        if let p = c.port { out += ":\(p)" }
        return out
    }

    static func lanHostOK(_ host: String) -> Bool {
        if host.hasSuffix(".local") || host.hasSuffix(".ts.net") { return true }
        let p = host.split(separator: ".").compactMap { Int($0) }
        if p.count == 4, host.split(separator: ".").count == 4, p.allSatisfy({ $0 >= 0 && $0 <= 255 }) {
            return p[0] == 10 || (p[0] == 172 && (16...31).contains(p[1])) || (p[0] == 192 && p[1] == 168)
                || (p[0] == 100 && (64...127).contains(p[1])) || (p[0] == 169 && p[1] == 254)
        }
        let h = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if h.contains(":") {
            let first = h.split(separator: ":").first.map(String.init) ?? ""
            guard let v = UInt16(first, radix: 16) else { return false }
            return (v & 0xffc0) == 0xfe80 || (v & 0xfe00) == 0xfc00
        }
        return false
    }

    // MARK: Pairing (§7)

    static func pairCommit(EJ: Data, nJ: Data) -> Data { sha256(Data("POLA3-COMMIT".utf8) + lp(EJ) + lp(nJ)) }

    static func transcript(sid: Data, EH: Data, nH: Data, EJ: Data, nJ: Data, name: String, platform: String, mode: String) -> Data {
        sha256(Data("POLA3-PAIR".utf8) + lp(sid) + lp(EH) + lp(nH) + lp(EJ) + lp(nJ)
               + lp(Data(name.utf8)) + lp(Data(platform.utf8)) + lp(Data(mode.utf8)))
    }

    /// `Z` (X coordinate) and `dh = SHA-256(Z)`. The peer key is validated on import.
    static func ecdh(_ priv: P256.KeyAgreement.PrivateKey, peer: Data) throws -> (z: Data, dh: Data) {
        guard peer.count == 65, peer.first == 4, let pub = try? P256.KeyAgreement.PublicKey(x963Representation: peer) else { throw Failure.format }
        let ss = try priv.sharedSecretFromKeyAgreement(with: pub)
        let z = ss.withUnsafeBytes { Data($0) }
        return (z, sha256(z))
    }

    static func pairKeys(th: Data, dh: Data, s: Data) -> (seal: Data, confirm: Data) {
        let okm = hkdfExpand(prk: hkdfExtract(salt: th, ikm: dh + s), info: Data("polaclip/v3/pair/keys".utf8), length: 64)
        return (okm.prefix(32), okm.suffix(32))
    }

    static func proofJ(kConfirm: Data, th: Data) -> Data { hmac(kConfirm, Data("POLA3-J".utf8), th) }
    static func proofH(kConfirm: Data, th: Data) -> Data { hmac(kConfirm, Data("POLA3-H".utf8), th) }

    static func sas(th: Data, dh: Data) -> String {
        let b = [UInt8](hkdfExpand(prk: hkdfExtract(salt: th, ikm: dh), info: Data("polaclip/v3/pair/sas6".utf8), length: 8))
        var v: UInt64 = 0
        for x in b { v = v << 8 | UInt64(x) }
        return String(format: "%06llu", v % 1_000_000)
    }

    /// "806394" → "806 394"; input ignores spaces.
    static func formatSAS(_ s: String) -> String { s.count == 6 ? "\(s.prefix(3)) \(s.suffix(3))" : s }
    static func normalizeSAS(_ s: String) -> String? {
        let d = s.filter { !$0.isWhitespace }
        return d.count == 6 && d.allSatisfy { $0.isASCII && $0.isNumber } ? d : nil
    }

    static func slotToken(inviteToken: Data) -> Data { hmac(inviteToken, Data("POLA3-SLOT-TOKEN".utf8)) }
    static func slotTokenHash(_ slot: Data) -> String { b64u(sha256(slot)) }

    static func grantAAD(th: Data) -> Data { Data("POLA3-GRANT".utf8) + th }
    static func sealGrant(kSeal: Data, th: Data, nonce: Data, grant: Data) throws -> Data {
        try gcmSeal(key: kSeal, nonce: nonce, plaintext: grant, aad: grantAAD(th: th))
    }
    static func openGrant(kSeal: Data, th: Data, nonce: Data, sealed: Data) throws -> Data {
        try gcmOpen(key: kSeal, nonce: nonce, sealed: sealed, aad: grantAAD(th: th))
    }

    // MARK: Grant (§7.4)

    struct Grant: Equatable, Sendable {
        var roomID: String
        var relay: String
        var hub: String
        var deviceID: String
        var deviceSecret: Data
        var keyEpoch: UInt32
        var rosterRev: UInt64
        var groupSecret: Data
        var roster: [RosterEntry]
        var ownerDeviceID: String
        var issuedAt: Int64

        func json() -> Data {
            let s = "{\"v\":3,\"room_id\":\(V3.jsonString(roomID)),\"relay\":\(V3.jsonString(relay)),\"hub\":\(V3.jsonString(hub)),"
                + "\"device_id\":\(V3.jsonString(deviceID)),\"device_secret\":\(V3.jsonString(V3.b64u(deviceSecret))),"
                + "\"key_epoch\":\(keyEpoch),\"roster_rev\":\(rosterRev),\"group_secret\":\(V3.jsonString(V3.b64u(groupSecret))),"
                + "\"roster\":\(V3.rosterJSON(roster)),\"owner_device_id\":\(V3.jsonString(ownerDeviceID)),\"issued_at\":\(issuedAt)}"
            return Data(s.utf8)
        }

        /// Rejects grants carrying `owner_secret`, `registry` or `role` (N1).
        static func parse(_ d: Data) -> Grant? {
            guard let o = V3.parseObject(d), o["owner_secret"] == nil, o["registry"] == nil, o["role"] == nil,
                  V3.int(o["v"]) == 3, let room = o["room_id"] as? String, V3.isHex32(room),
                  let relay = o["relay"] as? String, let hub = o["hub"] as? String,
                  let dev = o["device_id"] as? String, V3.isHex32(dev),
                  let ds = (o["device_secret"] as? String).flatMap({ V3.b64uDecode($0, length: 32) }),
                  let ep = V3.int(o["key_epoch"]), ep >= 1, ep <= Int64(UInt32.max), let rev = V3.int(o["roster_rev"]), rev >= 1,
                  let gs = (o["group_secret"] as? String).flatMap({ V3.b64uDecode($0, length: 32) }),
                  let arr = o["roster"] as? [Any], let owner = o["owner_device_id"] as? String, V3.isHex32(owner),
                  let issued = V3.int(o["issued_at"]) else { return nil }
            let roster = arr.compactMap(RosterEntry.from)
            guard roster.count == arr.count, V3.validRoster(roster, ownerID: owner, selfID: dev),
                  roster.first(where: { $0.deviceID == dev })?.role == "member" else { return nil }
            if !relay.isEmpty && V3.normalizeBase(relay) == nil { return nil }
            if !hub.isEmpty && V3.normalizeBase(hub) == nil { return nil }
            return Grant(roomID: room, relay: relay, hub: hub, deviceID: dev, deviceSecret: ds, keyEpoch: UInt32(ep),
                         rosterRev: UInt64(rev), groupSecret: gs, roster: roster, ownerDeviceID: owner, issuedAt: issued)
        }
    }

    // MARK: Service base URLs (§5.1)

    /// `http(s)://host[:port][/prefix]`, no userinfo / query / fragment, no trailing slash.
    static func normalizeBase(_ raw: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        guard !s.isEmpty, let c = URLComponents(string: s), let scheme = c.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = c.host, !host.isEmpty, c.user == nil, c.password == nil, c.query == nil, c.fragment == nil else { return nil }
        let authority = s.dropFirst(scheme.count + 3).prefix(while: { $0 != "/" })
        return authority.contains("@") ? nil : s
    }

    static func isLoopbackHost(_ host: String?) -> Bool {
        guard let h = host?.lowercased() else { return false }
        return h == "127.0.0.1" || h == "localhost" || h == "::1" || h == "[::1]"
    }

    // MARK: Pairing URI (§8.1)

    enum Via: String, Sendable { case lan, relay }

    struct PairURI: Equatable, Sendable {
        var via: Via
        var hub: String = ""
        var relay: String = ""
        var room: String = ""
        var sid: Data
        var inviteToken: Data
        var exp: Int64
        var name: String

        private static let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        private static func pct(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: allowed) ?? "" }

        var string: String {
            var q = "via=\(via.rawValue)"
            if via == .lan { q += "&hub=\(Self.pct(hub))" } else { q += "&relay=\(Self.pct(relay))&room=\(room)" }
            q += "&sid=\(V3.b64u(sid))&it=\(V3.b64u(inviteToken))&exp=\(exp)&n=\(Self.pct(name))"
            return "polaclip://v3/pair?" + q
        }

        /// Strict parser: exact parameter set, no duplicates, ≤ 512 chars,
        /// `http`/`https` without userinfo; relay MUST be https (loopback http
        /// is tolerated only for local development / tests).
        static func parse(_ raw: String) -> PairURI? {
            let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard s.count <= 512, let qi = s.firstIndex(of: "?") else { return nil }
            let head = String(s[..<qi])
            guard head.lowercased().hasPrefix("polaclip://"), head.dropFirst("polaclip://".count) == "v3/pair" else { return nil }
            var params: [String: String] = [:]
            for pair in s[s.index(after: qi)...].split(separator: "&", omittingEmptySubsequences: false) {
                let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                guard kv.count == 2, let v = String(kv[1]).removingPercentEncoding else { return nil }
                let k = String(kv[0])
                guard params[k] == nil else { return nil }
                params[k] = v
            }
            guard let viaS = params["via"], let via = Via(rawValue: viaS), let sidS = params["sid"], let sid = V3.b64uDecode(sidS, length: 16),
                  let itS = params["it"], let it = V3.b64uDecode(itS, length: 32), let expS = params["exp"], let exp = Int64(expS),
                  expS == String(exp), exp > 0, let n = params["n"], n.utf8.count <= 64 else { return nil }
            var u = PairURI(via: via, sid: sid, inviteToken: it, exp: exp, name: n)
            switch via {
            case .lan:
                guard Set(params.keys) == ["via", "hub", "sid", "it", "exp", "n"], let hub = params["hub"],
                      let norm = V3.normalizeBase(hub), let c = URLComponents(string: norm), c.path.isEmpty,
                      V3.lanHostOK(c.host?.lowercased() ?? "") || V3.isLoopbackHost(c.host) else { return nil }
                u.hub = norm
            case .relay:
                guard Set(params.keys) == ["via", "relay", "room", "sid", "it", "exp", "n"], let r = params["relay"],
                      let norm = V3.normalizeBase(r), let room = params["room"], V3.isHex32(room),
                      let c = URLComponents(string: norm) else { return nil }
                guard c.scheme?.lowercased() == "https" || V3.isLoopbackHost(c.host) else { return nil }
                u.relay = norm
                u.room = room
            }
            return u
        }

        /// v2 / v2.1 / rc1 shapes that must be rejected with 「该配对码来自旧版本」.
        static func isLegacy(_ raw: String) -> Bool {
            let s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if s.hasPrefix("polaclip://v3/") { return false }
            return s.hasPrefix("polaclip://") || s.hasPrefix("clipsync://")
        }
    }
}

// MARK: - Receiver state (§4.4, §4.6-4)

/// 64-bit sliding replay window per `(sender, instance)`; 8 instances per sender (LRU).
struct V3ReplayGuard {
    private struct Win { var top: UInt64 = 0; var bits: UInt64 = 0 }
    private var windows: [String: [(String, Win)]] = [:]

    /// True (and records it) when `seq` is fresh.
    mutating func accept(sender: String, instance: String, seq: UInt64) -> Bool {
        var list = windows[sender] ?? []
        var w = Win()
        if let i = list.firstIndex(where: { $0.0 == instance }) { w = list.remove(at: i).1 }
        defer {
            list.append((instance, w))
            if list.count > 8 { list.removeFirst(list.count - 8) }
            windows[sender] = list
        }
        if seq > w.top {
            let shift = seq - w.top
            w.bits = shift >= 64 ? 1 : (w.bits << shift) | 1
            w.top = seq
            return true
        }
        let back = w.top - seq
        if back >= 64 { return false }
        let mask: UInt64 = 1 << back
        if w.bits & mask != 0 { return false }
        w.bits |= mask
        return true
    }
}

/// Consecutive `(kind, sha256)` content dedup: suppresses an identical
/// back-to-back delivery within 15 s (§4.4) while allowing `A -> B -> A`
/// and intentional re-copies after 15 s to reach this device live.
struct V3ContentDedup {
    static let windowSeconds: TimeInterval = 15
    private var lastKey: String?
    private var lastAt: Date = .distantPast

    mutating func seen(kind: String, sha256: String, now: Date = Date()) -> Bool {
        let k = kind == "otp" ? "otp:" + sha256 : (kind == "image" ? "image:" : "text:") + sha256
        if lastKey == k, now.timeIntervalSince(lastAt) <= Self.windowSeconds {
            return true
        }
        lastKey = k
        lastAt = now
        return false
    }
}

/// §5.3 server clock offset: `now_corr = local_now + offset`.
struct V3Clock: Sendable {
    var offset: Int64 = 0
    func now(_ local: Date = Date()) -> Int64 { Int64(local.timeIntervalSince1970.rounded(.down)) + offset }
    mutating func update(serverTs: Int64, sent: Date, received: Date) {
        let mid = (sent.timeIntervalSince1970 + received.timeIntervalSince1970) / 2
        let local = mid.rounded()
        let boundedServer = max(-9_223_372_036.0, min(9_223_372_036.0, Double(serverTs)))
        let raw = boundedServer - local
        offset = Int64(max(-31_536_000.0, min(31_536_000.0, raw)))
    }
}
