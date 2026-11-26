import Foundation
import Security

/// v3 credentials (`device_secret`, current-epoch `group_secret`, roster,
/// `owner_device_id`; PROTOCOL_V3 §12) live in the dedicated
/// `$(AppIdentifierPrefix)io.github.ctrixin.polaclip.sync` Keychain access
/// group, granted ONLY to the main app (incl. App Intents) and
/// `PolaClipShare` — NEVER to `PolaClipKeyboard` (whose entitlements have no
/// keychain group and which does not even compile this file).
///
/// By omitting `kSecAttrAccessGroup` on `SecItemAdd`, Keychain Services
/// writes into the first entry of `keychain-access-groups` (the sync group),
/// isolated from the shared App Group container the keyboard reads.
///
/// `AfterFirstUnlockThisDeviceOnly` + not synchronizable: available to
/// background reconnects, never synced to iCloud nor restored from backup.
enum PolaClipKeychain {
    static let service = "io.github.ctrixin.polaclip.sync"
    /// v2 / v2.1 accounts, only ever deleted (§15.3 clean migration).
    static let legacyAccounts = ["token", "e2ee_room_auth", "e2ee_key"]
    private static var legacyAppGroup: String { PolaClipSharedStore.groupID }

    private static func baseQuery(account: String, accessGroup: String? = nil) -> [String: Any] {
        var q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        if let accessGroup { q[kSecAttrAccessGroup as String] = accessGroup }
        return q
    }

    static func readData(account: String) -> Data? {
        var q = baseQuery(account: account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data, !d.isEmpty else { return nil }
        return d
    }

    @discardableResult
    static func writeData(_ value: Data, account: String,
                          update: (CFDictionary, CFDictionary) -> OSStatus = SecItemUpdate,
                          add: (CFDictionary, UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus = SecItemAdd) -> Bool {
        guard !value.isEmpty else { return false }
        var query = baseQuery(account: account)
        query[kSecAttrSynchronizable as String] = false
        let attributes: [String: Any] = [
            kSecValueData as String: value,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let status = update(query as CFDictionary, attributes as CFDictionary)
        guard status == errSecItemNotFound else { return status == errSecSuccess }
        let insert = add(query.merging(attributes) { _, new in new } as CFDictionary, nil)
        if insert == errSecDuplicateItem { return update(query as CFDictionary, attributes as CFDictionary) == errSecSuccess }
        return insert == errSecSuccess
    }

    /// Creates a device-local key once, adopting the existing winner of a concurrent creation.
    static func createDataIfAbsent(_ value: Data, account: String) -> Data? {
        var query = baseQuery(account: account)
        query[kSecAttrSynchronizable as String] = false
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        query[kSecValueData as String] = value
        switch SecItemAdd(query as CFDictionary, nil) {
        case errSecSuccess: return value
        case errSecDuplicateItem: return readData(account: account)
        default: return nil
        }
    }

    static func delete(account: String) {
        SecItemDelete(baseQuery(account: account) as CFDictionary)
    }

    /// Removes every v2 hub token / v2.1 relay secret (dedicated group and the
    /// legacy App Group copy). True when anything existed.
    @discardableResult
    static func wipeLegacyV2() -> Bool {
        var found = false
        for account in legacyAccounts {
            if SecItemDelete(baseQuery(account: account) as CFDictionary) == errSecSuccess { found = true }
            if SecItemDelete(baseQuery(account: account, accessGroup: legacyAppGroup) as CFDictionary) == errSecSuccess { found = true }
        }
        return found
    }
}
