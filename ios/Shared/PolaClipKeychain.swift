import Foundation
import Security

/// The sync token lives in the dedicated `$(AppIdentifierPrefix)io.github.ctrixin.polaclip.sync` Keychain access group,
/// granted ONLY to the main app (including App Intents) and `PolaClipShare` — NEVER to `PolaClipKeyboard`.
///
/// By omitting `kSecAttrAccessGroup` on `SecItemAdd`, iOS Keychain Services deterministically writes into the first
/// entry of `keychain-access-groups` (`$(AppIdentifierPrefix)io.github.ctrixin.polaclip.sync`), completely isolating
/// sync credentials from the shared App Group (`group.io.github.ctrixin.polaclip`) that `PolaClipKeyboard` reads for
/// non-sensitive recent text clips.
///
/// `AfterFirstUnlockThisDeviceOnly`: available to background reconnects, never migrated to another device / backup.
enum PolaClipKeychain {
    static let service = "io.github.ctrixin.polaclip.sync"
    static let account = "token"
    private static var legacyAppGroup: String { PolaClipSharedStore.groupID }

    private static func baseQuery(accessGroup: String? = nil) -> [String: Any] {
        var q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        if let accessGroup { q[kSecAttrAccessGroup as String] = accessGroup }
        return q
    }

    static func read() -> String? {
        var q = baseQuery()
        q[kSecReturnData as String] = true
        q[kSecReturnAttributes as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess,
              let dict = out as? [String: Any],
              let d = dict[kSecValueData as String] as? Data,
              let s = String(data: d, encoding: .utf8), !s.isEmpty
        else { return nil }

        // If the token was stored in the legacy App Group Keychain by an older build,
        // migrate it into the dedicated sync Keychain group and purge the legacy copy.
        if (dict[kSecAttrAccessGroup as String] as? String) == legacyAppGroup {
            write(s)
        }
        return s
    }

    @discardableResult
    static func write(_ token: String) -> Bool {
        delete()
        guard !token.isEmpty else { return true }
        var q = baseQuery()
        q[kSecValueData as String] = Data(token.utf8)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }

    static func delete() {
        // Delete from both the dedicated sync Keychain group and any legacy App Group Keychain entry.
        SecItemDelete(baseQuery() as CFDictionary)
        SecItemDelete(baseQuery(accessGroup: legacyAppGroup) as CFDictionary)
    }
}
