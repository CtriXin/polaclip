import Foundation

enum SecretRevealDuration: Int, CaseIterable, Identifiable {
    case three = 3, five = 5, seven = 7, permanent = 0
    static let preferenceKey = "privacy.secretRevealDuration"
    var id: Int { rawValue }
    var title: String { self == .permanent ? "永久" : "\(rawValue) 秒" }
    var actionTitle: String { self == .permanent ? "验证后显影" : "验证后显影 \(title)" }
    var autoHideDelay: TimeInterval? { self == .permanent ? nil : TimeInterval(rawValue) }
    static func resolved(_ raw: Int) -> Self { Self(rawValue: raw) ?? .three }
    static func load(from defaults: UserDefaults = PolaClipSharedStore.defaults) -> Self {
        guard defaults.object(forKey: preferenceKey) != nil else { return .three }
        return resolved(defaults.integer(forKey: preferenceKey))
    }
}
