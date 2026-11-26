import Foundation

/// App Group storage shared by the app, keyboard, share extension and intents.
/// Only plain text / link cards live here, so the keyboard can offer them.
/// One-time codes (`otp` / `ephemeral`) and detected secrets are never written here (the container is readable by
/// the keyboard extension and ends up in device backups). The sync token lives in the Keychain, not here.
enum PolaClipSharedStore {
    static let groupID = "group.io.github.ctrixin.polaclip"
    static var defaults: UserDefaults { UserDefaults(suiteName: groupID) ?? .standard }

    struct RecentClip: Codable, Identifiable, Hashable {
        let id: Int64
        let kind: String
        let text: String
        let device: String
    }

    private static let recentKey = "recentTextClips"
    private static let recentLimit = 20
    private static let maxRememberedTextLength = 16_384

    /// Recent text cards, secrets filtered out (also purges any written by an older version).
    static func recent(defaults: UserDefaults = Self.defaults) -> [RecentClip] {
        guard let data = defaults.data(forKey: recentKey) else { return [] }
        let all = (try? JSONDecoder().decode([RecentClip].self, from: data)) ?? []
        let safe = all.filter { !PolaClipSecurity.looksSecret($0.text) }
        if safe.count != all.count, let d = try? JSONEncoder().encode(safe) { defaults.set(d, forKey: recentKey) }
        return safe
    }

    static func remember(_ clip: RecentClip, defaults: UserDefaults = Self.defaults) {
        guard clip.kind == "text" || clip.kind == "link", clip.text.utf8.count <= maxRememberedTextLength,
              !PolaClipSecurity.looksSecret(clip.text) else { return }
        var list = recent(defaults: defaults).filter { $0.id != clip.id && $0.text != clip.text }
        list.insert(clip, at: 0)
        if let data = try? JSONEncoder().encode(Array(list.prefix(recentLimit))) { defaults.set(data, forKey: recentKey) }
    }

    static func wipe(defaults: UserDefaults = Self.defaults) { defaults.removeObject(forKey: recentKey) }
}
