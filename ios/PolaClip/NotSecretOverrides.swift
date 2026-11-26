import CryptoKit
import Foundation

/// Feed overrides last for this session. Only the random key is persisted.
enum NotSecretOverrides {
    static let account = "privacy.notSecret.hmac.v1"
    static let legacyKeys = ["privacy.notSecretHashes", "polaclip.notSecretKeys", "notSecretKeys"]

    static func removeLegacyPreferences(_ defaults: UserDefaults = .standard) {
        for key in legacyKeys { defaults.removeObject(forKey: key) }
    }

    static func loadKey(read: () -> Data? = { PolaClipKeychain.readData(account: account) },
                        create: (Data) -> Data? = { PolaClipKeychain.createDataIfAbsent($0, account: account) }) -> Data? {
        let value = read() ?? create(SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) })
        guard let value, value.count == 32 else { return nil }
        return value
    }

    static func tag(_ text: String, key: Data) -> String {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let message = Data(("POLACLIP-NOT-SECRET\n" + value).utf8)
        return V3.b64u(Data(HMAC<SHA256>.authenticationCode(for: message, using: SymmetricKey(data: key))))
    }
}
