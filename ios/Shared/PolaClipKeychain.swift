import Foundation
import Security

/// The sync token lives in the iOS Keychain (never in UserDefaults / the App Group container), in the App Group's
/// access group so the share extension and intents can send; the keyboard never reads it.
/// `AfterFirstUnlockThisDeviceOnly`: available to background reconnects, never migrated to another device / backup.
enum PolaClipKeychain {
    static let service = "io.github.ctrixin.polaclip.sync"
    static let account = "token"
    static var accessGroup: String { PolaClipSharedStore.groupID }

    private static func baseQuery(group: Bool) -> [String: Any] {
        var q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        if group { q[kSecAttrAccessGroup as String] = accessGroup }
        return q
    }

    static func read() -> String? {
        for group in [true, false] {
            var q = baseQuery(group: group)
            q[kSecReturnData as String] = true
            q[kSecMatchLimit as String] = kSecMatchLimitOne
            var out: CFTypeRef?
            if SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data,
               let s = String(data: d, encoding: .utf8), !s.isEmpty { return s }
        }
        return nil
    }

    @discardableResult
    static func write(_ token: String) -> Bool {
        delete()
        guard !token.isEmpty else { return true }
        for group in [true, false] {
            var q = baseQuery(group: group)
            q[kSecValueData as String] = Data(token.utf8)
            q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let st = SecItemAdd(q as CFDictionary, nil)
            if st == errSecSuccess { return true }
            // errSecMissingEntitlement (unsigned simulator build): fall back to the app's default access group.
            if st != errSecMissingEntitlement && st != errSecNoAccessForItem { return false }
        }
        return false
    }

    static func delete() {
        for group in [true, false] { SecItemDelete(baseQuery(group: group) as CFDictionary) }
    }
}
