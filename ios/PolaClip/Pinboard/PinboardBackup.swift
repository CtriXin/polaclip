import CommonCrypto
import CryptoKit
import Foundation

// PolaClip iOS 常驻库 — `.pcvault` passphrase-encrypted export / import. MAIN APP TARGET ONLY.
//
// This is the escape hatch for a lost vault key (the key is `ThisDeviceOnly`, so a new phone or a wiped
// Keychain cannot open `pinboard2.enc`). The container is one UTF-8 JSON object:
//
//     {"fmt":"polaclip-pcvault","v":1,
//      "kdf":"PBKDF2-HMAC-SHA256","iter":600000,"salt":"<b64u, 16 bytes>",
//      "cipher":"AES-256-GCM","nonce":"<b64u, 12 bytes>","ct":"<b64u, ciphertext ‖ 16-byte tag>",
//      "app":"ios","created":<unix seconds>}
//
//   key       = PBKDF2-HMAC-SHA256(NFC(passphrase) as UTF-8, salt, iter, 32 bytes)
//   AAD       = "polaclip-pcvault-v1" (UTF-8)
//   plaintext = the PinboardSnapshot JSON: {"v":2,"groups":[…],"items":[…]} (records as in PinboardModel.swift)
//   b64u      = base64url without padding
//
// `app` and `created` are informational and not authenticated. `iter` and `salt` need no AAD binding: changing
// either changes the key and the tag check fails.

enum PinboardBackupError: Error, Equatable {
    case weakPassphrase
    case notABackup
    case unsupported(String)
    /// Wrong passphrase, or the file was altered.
    case wrongPassphraseOrDamaged
    case unreadableContents

    var message: String {
        switch self {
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
    static let format = "polaclip-pcvault"
    static let version = 1
    static let kdf = "PBKDF2-HMAC-SHA256"
    static let cipher = "AES-256-GCM"
    static let iterations = 600_000
    static let saltLength = 16
    static let minPassphraseLength = 8
    static let aad = Data("polaclip-pcvault-v1".utf8)
    /// Bounds accepted on import, so a hostile file can neither weaken the KDF to nothing nor stall the app.
    static let acceptedIterations = 100_000...5_000_000

    struct Container: Codable, Equatable {
        var fmt: String
        var v: Int
        var kdf: String
        var iter: Int
        var salt: String
        var cipher: String
        var nonce: String
        var ct: String
        var app: String?
        var created: Int64?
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
                     salt fixedSalt: Data? = nil, nonce fixedNonce: Data? = nil) throws -> Data {
        guard passphrase.count >= minPassphraseLength else { throw PinboardBackupError.weakPassphrase }
        let salt = fixedSalt ?? SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }
        guard let keyData = pbkdf2(passphrase: passphrase, salt: salt, iterations: iterations) else {
            throw PinboardBackupError.unsupported("kdf")
        }
        let nonce = try fixedNonce.map { try AES.GCM.Nonce(data: $0) } ?? AES.GCM.Nonce()
        let box = try AES.GCM.seal(try snapshot.encoded(), using: SymmetricKey(data: keyData), nonce: nonce, authenticating: aad)
        let container = Container(fmt: format, v: version, kdf: kdf, iter: iterations, salt: PinCodec.b64u(salt),
                                  cipher: cipher, nonce: PinCodec.b64u(Data(nonce)),
                                  ct: PinCodec.b64u(box.ciphertext + box.tag), app: "ios",
                                  created: Int64(now.timeIntervalSince1970))
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        return try enc.encode(container)
    }

    static func open(_ data: Data, passphrase: String) throws -> PinboardSnapshot {
        guard let c = try? JSONDecoder().decode(Container.self, from: data), c.fmt == format else {
            throw PinboardBackupError.notABackup
        }
        guard c.v == version else { throw PinboardBackupError.unsupported("v\(c.v)") }
        guard c.kdf == kdf else { throw PinboardBackupError.unsupported(c.kdf) }
        guard c.cipher == cipher else { throw PinboardBackupError.unsupported(c.cipher) }
        guard acceptedIterations.contains(c.iter) else { throw PinboardBackupError.unsupported("iter \(c.iter)") }
        guard let salt = PinCodec.fromB64u(c.salt), salt.count >= 8,
              let nonceData = PinCodec.fromB64u(c.nonce), let nonce = try? AES.GCM.Nonce(data: nonceData),
              let ct = PinCodec.fromB64u(c.ct), ct.count >= 16 else {
            throw PinboardBackupError.notABackup
        }
        guard !passphrase.isEmpty else { throw PinboardBackupError.wrongPassphraseOrDamaged }
        guard let keyData = pbkdf2(passphrase: passphrase, salt: salt, iterations: c.iter) else {
            throw PinboardBackupError.unsupported("kdf")
        }
        let json: Data
        do {
            let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: ct.dropLast(16), tag: ct.suffix(16))
            json = try AES.GCM.open(box, using: SymmetricKey(data: keyData), authenticating: aad)
        } catch {
            throw PinboardBackupError.wrongPassphraseOrDamaged
        }
        if let v = PinboardSnapshot.peekVersion(json), v > PinboardSnapshot.currentVersion {
            throw PinboardBackupError.unsupported("内容 v\(v)，请先升级 PolaClip")
        }
        guard let snapshot = try? JSONDecoder().decode(PinboardSnapshot.self, from: json) else {
            throw PinboardBackupError.unreadableContents
        }
        return snapshot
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
