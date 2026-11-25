import SwiftUI

/// Visual tokens and reusable Polaroid components for PolaClip iOS.
/// 1:1 aligned with macOS, Windows (`368695f`), and Android (`4c38a4f`) —
/// Warm Archival Paper (#F7F4EE / #181817), Pure Polaroid Card (#FDFCF8 / #242421),
/// Warm Ink (#191816 / #F7F4EE), and single #FF5A36 Polaroid Vermilion brand dash.
enum PolaTheme {
    static let paper = Color("Paper")
    static let card = Color("Card")
    static let ink = Color("Ink")
    static let coral = Color("AccentColor") // #FF5A36
    static let ochre = Color(red: 0.96, green: 0.76, blue: 0.20)
    static let cobalt = Color(red: 0.20, green: 0.45, blue: 0.85)
    static let emerald = Color(red: 0.16, green: 0.68, blue: 0.44)
    static let violet = Color(red: 0.55, green: 0.40, blue: 0.85)
    static let hairline = Color.primary.opacity(0.08)

    static func platformColor(_ platform: String?) -> Color {
        switch platform?.lowercased() {
        case "macos": return Color.primary.opacity(0.55)
        case "windows": return cobalt
        case "android": return violet
        case "ios": return coral
        default: return Color.secondary
        }
    }

    static func platformSymbol(_ platform: String?) -> String {
        switch platform?.lowercased() {
        case "macos": return "laptopcomputer"
        case "windows": return "desktopcomputer"
        case "android": return "smartphone"
        case "ios": return "iphone"
        default: return "bolt.horizontal.fill"
        }
    }

    static func platformLabel(_ platform: String?) -> String {
        switch platform?.lowercased() {
        case "macos": return "macOS"
        case "windows": return "Windows"
        case "android": return "Android"
        case "ios": return "iOS"
        default: return "Device"
        }
    }
}

/// Unified single #FF5A36 Polaroid Vermilion brand dash (aligned with Android `4c38a4f` & Windows `368695f`).
struct PolaColorStripe: View {
    var segmentWidth: CGFloat = 18
    var height: CGFloat = 3
    var spacing: CGFloat = 0

    var body: some View {
        Capsule()
            .fill(PolaTheme.coral)
            .frame(width: max(segmentWidth, 16), height: height)
    }
}

/// Tactile press micro-interaction for Polaroid photo wells / cards: a gentle
/// press-down with a springy release instead of a flat opacity blink.
struct PolaroidPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.972 : 1)
            .opacity(configuration.isPressed ? 0.9 : 1)
            .animation(.snappy(duration: 0.18), value: configuration.isPressed)
    }
}

/// Tactile Polaroid film sprocket dots along the left edge of a card.
struct FilmPerforations: View {
    let color: Color
    var count: Int = 5

    var body: some View {
        VStack(spacing: 6) {
            ForEach(0..<count, id: \.self) { _ in
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(color.opacity(0.65))
                    .frame(width: 4.5, height: 6.5)
            }
        }
    }
}

/// Lightweight local-only pinboard tracker (stores only clip content hashes / IDs, never clipboard contents).
@MainActor
final class PolaPinStore: ObservableObject {
    private static let key = "polaclip.pinned.keys"
    @Published private(set) var pinnedKeys: Set<String> = []

    init() {
        if let saved = UserDefaults.standard.stringArray(forKey: Self.key) {
            pinnedKeys = Set(saved)
        }
    }

    func key(for clip: PolaClipSyncClient.Clip) -> String {
        if let h = clip.hash, !h.isEmpty { return "h:\(h)" }
        return "id:\(clip.id)"
    }

    func isPinned(_ clip: PolaClipSyncClient.Clip) -> Bool {
        pinnedKeys.contains(key(for: clip))
    }

    func toggle(_ clip: PolaClipSyncClient.Clip) {
        let k = key(for: clip)
        if pinnedKeys.contains(k) {
            pinnedKeys.remove(k)
        } else {
            pinnedKeys.insert(k)
        }
        UserDefaults.standard.set(Array(pinnedKeys), forKey: Self.key)
    }
}
