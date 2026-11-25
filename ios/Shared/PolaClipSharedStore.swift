import Foundation

/// App Group storage shared by the app, keyboard, share extension and intents.
/// Only plain text / link cards live here, so the keyboard can offer them.
/// One-time codes (`otp` / `ephemeral`) are never written to disk.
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

    static func recent() -> [RecentClip] {
        guard let data = defaults.data(forKey: recentKey) else { return [] }
        return (try? JSONDecoder().decode([RecentClip].self, from: data)) ?? []
    }

    static func remember(_ clip: RecentClip) {
        guard clip.kind == "text" || clip.kind == "link" else { return }
        var list = recent().filter { $0.id != clip.id && $0.text != clip.text }
        list.insert(clip, at: 0)
        if let data = try? JSONEncoder().encode(Array(list.prefix(recentLimit))) { defaults.set(data, forKey: recentKey) }
    }
}
