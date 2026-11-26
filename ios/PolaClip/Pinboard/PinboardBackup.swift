import CommonCrypto
import CryptoKit
import Foundation

// PolaClip iOS 常驻库 — `.pcvault` passphrase-encrypted export / import. MAIN APP TARGET ONLY.
//
// This is the escape hatch for a lost vault key (the key is `ThisDeviceOnly`, so a new phone or a wiped
// Keychain cannot open `pinboard2.enc`). The container is one UTF-8 JSON object:
//
//     {"format":"pcvault","v":1,"kdf":"PBKDF2-SHA256","iterations":600000,
//      "salt":"<b64u, 16 bytes>","nonce":"<b64u, 12 bytes>","payload":"<b64u>"}
//
//   key       = PBKDF2-HMAC-SHA256(NFC(passphrase) as UTF-8, salt, iter, 32 bytes)
//   AAD       = "PCVAULT1" (UTF-8)
//   b64u      = base64url without padding
//
// Changing the iteration count or salt changes the key, so the tag check fails.

enum PinboardBackupError: Error, Equatable {
    case weakPassphrase
    case confirmationMismatch
    case fileTooLarge
    case notABackup
    case unsupported(String)
    /// Wrong passphrase, or the file was altered.
    case wrongPassphraseOrDamaged
    case unreadableContents

    var message: String {
        switch self {
        case .confirmationMismatch: return "两次输入不一致"
        case .fileTooLarge: return "备份文件超过 64 MiB"
        case .weakPassphrase: return "口令至少 \(PinboardBackup.minPassphraseLength) 个字符"
        case .notABackup: return "这不是 PolaClip 的 .pcvault 加密备份"
        case .unsupported(let what): return "不支持的备份格式（\(what)）"
        case .wrongPassphraseOrDamaged: return "口令不对，或备份文件已损坏"
        case .unreadableContents: return "备份内容无法解析"
        }
    }
}

enum PinboardBackup {
    static let fileExtension = "pcvault"
    static let format = "pcvault"
    static let version = 1
    static let kdf = "PBKDF2-SHA256"
    static let iterations = 600_000
    static let saltLength = 16
    static let minPassphraseLength = 8
    static let aad = Data("PCVAULT1".utf8)
    /// Bounds accepted on import, so a hostile file can neither weaken the KDF to nothing nor stall the app.
    static let maxIterations = 2_000_000
    static let maxFileBytes = 64 * 1024 * 1024
    static let acceptedIterations = iterations...maxIterations
    typealias DeriveKey = @Sendable (String, Data, Int, Int) -> Data?

    static func validateExportPassphrase(_ passphrase: String, confirmation: String) throws {
        guard passphrase.count >= minPassphraseLength else { throw PinboardBackupError.weakPassphrase }
        guard passphrase.utf8.elementsEqual(confirmation.utf8) else { throw PinboardBackupError.confirmationMismatch }
    }

    static func readFile(_ url: URL) throws -> Data {
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard values.isRegularFile == true, let size = values.fileSize, size > 0 else { throw PinboardBackupError.notABackup }
        guard size <= maxFileBytes else { throw PinboardBackupError.fileTooLarge }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        guard let data = try file.read(upToCount: maxFileBytes + 1), !data.isEmpty else { throw PinboardBackupError.notABackup }
        guard data.count <= maxFileBytes else { throw PinboardBackupError.fileTooLarge }
        return data
    }

    static func export(_ snapshot: PinboardSnapshot, passphrase: String, confirmation: String,
                       deriveKey: @escaping DeriveKey = { pbkdf2(passphrase: $0, salt: $1, iterations: $2, length: $3) }) async throws -> Data {
        try validateExportPassphrase(passphrase, confirmation: confirmation)
        return try await Task.detached(priority: .userInitiated) {
            try seal(snapshot, passphrase: passphrase, deriveKey: deriveKey)
        }.value
    }

    static func restore(_ data: Data, passphrase: String,
                        deriveKey: @escaping DeriveKey = { pbkdf2(passphrase: $0, salt: $1, iterations: $2, length: $3) }) async throws -> PinboardSnapshot {
        try await Task.detached(priority: .userInitiated) {
            try open(data, passphrase: passphrase, deriveKey: deriveKey)
        }.value
    }

    struct Container: Codable, Equatable {
        var format: String
        var v: Int
        var kdf: String
        var iterations: Int
        var salt: String
        var nonce: String
        var payload: String
    }

    private static func quote(_ value: String) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
            .replacingOccurrences(of: "<", with: "\\u003c").replacingOccurrences(of: ">", with: "\\u003e")
            .replacingOccurrences(of: "&", with: "\\u0026").replacingOccurrences(of: "\u{2028}", with: "\\u2028")
            .replacingOccurrences(of: "\u{2029}", with: "\\u2029")
    }

    static func suggestedFileName(now: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmm"
        return "PolaClip-\(f.string(from: now)).\(fileExtension)"
    }

    /// `salt` / `nonce` are random unless a test pins them to produce a known-answer vector.
    static func seal(_ snapshot: PinboardSnapshot, passphrase: String, now: Date = Date(),
                     iterations: Int = PinboardBackup.iterations,
                     salt fixedSalt: Data? = nil, nonce fixedNonce: Data? = nil,
                     deriveKey: DeriveKey = { pbkdf2(passphrase: $0, salt: $1, iterations: $2, length: $3) }) throws -> Data {
        guard passphrase.count >= minPassphraseLength else { throw PinboardBackupError.weakPassphrase }
        guard iterations == Self.iterations else { throw PinboardBackupError.unsupported("iterations") }
        let salt = fixedSalt ?? SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }
        guard salt.count == saltLength, let keyData = deriveKey(passphrase, salt, iterations, 32) else {
            throw PinboardBackupError.unsupported("kdf")
        }
        let nonce = try fixedNonce.map { try AES.GCM.Nonce(data: $0) } ?? AES.GCM.Nonce()
        guard Data(nonce).count == 12 else { throw PinboardBackupError.notABackup }
        let hasSecrets = snapshot.backupScopes?.contains("k") ?? snapshot.liveItems.contains(where: \.secret)
        let groups = snapshot.liveGroups.filter { !$0.isBuiltIn }.sorted { $0.id < $1.id }
        let items = snapshot.liveItems.filter { hasSecrets || !$0.secret }.sorted { $0.id < $1.id }
        guard groups.allSatisfy(PinSyncCore.valid), items.allSatisfy(PinSyncCore.valid) else {
            throw PinboardBackupError.unreadableContents
        }
        let g = try groups.map { g in
            "{\"id\":\(try quote(g.id)),\"rev\":\(g.rev),\"by\":\(try quote(g.by)),\"del\":false,\"name\":\(try quote(g.name)),\"color\":\(try quote(g.color)),\"ord\":\(g.ord)}"
        }.joined(separator: ",")
        let i = try items.map { i in
            "{\"id\":\(try quote(i.id)),\"rev\":\(i.rev),\"by\":\(try quote(i.by)),\"del\":false,\"gid\":\(try quote(i.gid)),\"title\":\(try quote(i.title)),\"text\":\(try quote(i.text)),\"secret\":\(i.secret),\"src\":\(try quote(i.src ?? "")),\"cat\":\(i.cat),\"ord\":\(i.ord)}"
        }.joined(separator: ",")
        let at = Int64((now.timeIntervalSince1970 * 1000).rounded())
        let scopes = hasSecrets ? "\"c\",\"k\"" : "\"c\""
        let plain = Data("{\"v\":1,\"exported_at\":\(at),\"sc\":[\(scopes)],\"g\":[\(g)],\"i\":[\(i)]}".utf8)
        let box = try AES.GCM.seal(plain, using: SymmetricKey(data: keyData), nonce: nonce, authenticating: aad)
        let file = Data("{\"format\":\"pcvault\",\"v\":1,\"kdf\":\"PBKDF2-SHA256\",\"iterations\":\(iterations),\"salt\":\"\(PinCodec.b64u(salt))\",\"nonce\":\"\(PinCodec.b64u(Data(nonce)))\",\"payload\":\"\(PinCodec.b64u(box.ciphertext + box.tag))\"}".utf8)
        guard file.count <= maxFileBytes else { throw PinboardBackupError.fileTooLarge }
        return file
    }

    static func open(_ data: Data, passphrase: String,
                     deriveKey: DeriveKey = { pbkdf2(passphrase: $0, salt: $1, iterations: $2, length: $3) }) throws -> PinboardSnapshot {
        guard data.count <= maxFileBytes else { throw PinboardBackupError.fileTooLarge }
        guard data.first != 0xef, !data.contains(0),
              String(data: data, encoding: .utf8) != nil,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(object.keys) == Set(["format", "v", "kdf", "iterations", "salt", "nonce", "payload"]),
              let c = try? JSONDecoder().decode(Container.self, from: data), c.format == format else {
            throw PinboardBackupError.notABackup
        }
        guard c.v == version else { throw PinboardBackupError.unsupported("v\(c.v)") }
        guard c.kdf == kdf else { throw PinboardBackupError.unsupported(c.kdf) }
        guard acceptedIterations.contains(c.iterations) else { throw PinboardBackupError.unsupported("iter \(c.iterations)") }
        guard isCanonicalB64u(c.salt), isCanonicalB64u(c.nonce), isCanonicalB64u(c.payload),
              let salt = PinCodec.fromB64u(c.salt), salt.count == 16,
              let nonceData = PinCodec.fromB64u(c.nonce), let nonce = try? AES.GCM.Nonce(data: nonceData),
              nonceData.count == 12, let ct = PinCodec.fromB64u(c.payload), ct.count >= 16 else {
            throw PinboardBackupError.notABackup
        }
        guard !passphrase.isEmpty else { throw PinboardBackupError.wrongPassphraseOrDamaged }
        guard let keyData = deriveKey(passphrase, salt, c.iterations, 32) else {
            throw PinboardBackupError.unsupported("kdf")
        }
        let json: Data
        do {
            let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: ct.dropLast(16), tag: ct.suffix(16))
            json = try AES.GCM.open(box, using: SymmetricKey(data: keyData), authenticating: aad)
        } catch {
            throw PinboardBackupError.wrongPassphraseOrDamaged
        }
        guard let p = try? JSONSerialization.jsonObject(with: json) as? [String: Any], V3.int(p["v"]) == 1,
              let at = V3.int(p["exported_at"]), (0...PinSyncCore.maxInteger).contains(at),
              let scopes = p["sc"] as? [String], scopes == ["c"] || Set(scopes) == ["c", "k"] && scopes.count == 2,
              let g = p["g"] as? [Any], let i = p["i"] as? [Any] else {
            throw PinboardBackupError.unreadableContents
        }
        let groups = g.compactMap(PinSyncCore.group).filter { !$0.del && PinSyncCore.valid($0) }
        let items = i.compactMap(PinSyncCore.item).filter { !$0.del && PinSyncCore.valid($0) && (!$0.secret || scopes.contains("k")) }
        var snapshot = PinboardSnapshot(groups: groups, items: items)
        snapshot.backupScopes = scopes
        snapshot.skippedBackupRecords = g.count + i.count - groups.count - items.count
        return snapshot
    }

    private static func isCanonicalB64u(_ s: String) -> Bool {
        !s.isEmpty && PinCodec.fromB64u(s).map(PinCodec.b64u) == s
    }

    /// PBKDF2-HMAC-SHA256 over the NFC-normalised UTF-8 passphrase.
    static func pbkdf2(passphrase: String, salt: Data, iterations: Int, length: Int = 32) -> Data? {
        let password = Array(passphrase.precomposedStringWithCanonicalMapping.utf8)
        guard iterations > 0, iterations <= Int(UInt32.max), length > 0, !salt.isEmpty else { return nil }
        var derived = [UInt8](repeating: 0, count: length)
        let status = password.withUnsafeBufferPointer { pw in
            salt.withUnsafeBytes { (saltBytes: UnsafeRawBufferPointer) in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2),
                                     UnsafeRawPointer(pw.baseAddress)?.assumingMemoryBound(to: CChar.self), pw.count,
                                     saltBytes.bindMemory(to: UInt8.self).baseAddress, salt.count,
                                     CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(iterations),
                                     &derived, length)
            }
        }
        return status == kCCSuccess ? Data(derived) : nil
    }
}
