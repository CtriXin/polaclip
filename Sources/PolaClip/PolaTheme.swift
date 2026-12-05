import SwiftUI

// MARK: - Concentric Radii, Motion & Tactile Tokens

/// Concentric border-radius ladder (`outer = inner + padding`) shared across
/// PolaClip's macOS glass tray, floating Permissions sheet, and Settings islands.
enum PolaRadii {
    /// Permissions Center floating companion sheet: `26 = 14 (island) + 12 (inset)`.
    static let permissionsOuter: CGFloat = 26
    static let permissionsInset: CGFloat = 12
    static let permissionsIsland: CGFloat = 14
    /// Top-left circular close button (`24pt`, radius `12`) inset by `14pt` -> `12 + 14 = 26`.
    static let permissionsCloseSize: CGFloat = 24
    static let permissionsCloseInset: CGFloat = 14
    static let permissionsRowIcon: CGFloat = 9

    /// Settings floating island ladder: `22 = 8 (inner control/banner) + 14 (padding)`.
    static let islandOuter: CGFloat = 22
    static let islandPadding: CGFloat = 14
    static let islandCompactOuter: CGFloat = 20
    static let islandCompactPadding: CGFloat = 12
    /// Nested visual choice card: `14 = 6 (mini preview) + 8 (card padding)`.
    static let visualChoiceCard: CGFloat = 14
    static let visualChoicePadding: CGFloat = 8
    static let visualChoicePreview: CGFloat = 6
    /// Inner controls, select menus, keyboard pills, and inset preview boxes inside an island.
    static let control: CGFloat = 8
    static let tag: CGFloat = 6
}

/// Unified optical spec for the 6 monochrome right-hand top-bar tool icons in TopTray.
enum TopBarToolIconSpec {
    static let symbolSize: CGFloat = 13
    static let filterGridSize: CGFloat = 12.5
    static let symbolWeight: Font.Weight = .medium
    static let buttonSize: CGFloat = 22
}

/// Shared spring motion presets respecting both `PolaSettings.shared.reduceAllMotion`
/// and macOS system Accessibility Reduce Motion.
enum PolaMotion {
    /// Interruptible short high-damping spring for UI state switches & pickers.
    static let controlSpring = Animation.spring(response: 0.24, dampingFraction: 0.86)
    /// Crisp camera-shutter press feedback spring for tactile buttons.
    static let pressSpring = Animation.spring(response: 0.18, dampingFraction: 0.82)

    @MainActor
    static func controlAnimation(systemReduceMotion: Bool = false) -> Animation? {
        (PolaSettings.shared.reduceAllMotion || systemReduceMotion) ? nil : controlSpring
    }
}

/// Camera-grade tactile press feedback (`scaleEffect(0.97)` + crisp high-damping spring).
/// Automatically falls back to instant subtle opacity feedback when either PolaClip's
/// `reduceAllMotion` or macOS system Reduce Motion is active.
struct PolaTactileButtonStyle: ButtonStyle {
    var pressedScale: CGFloat = 0.97
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @ObservedObject private var settings = PolaSettings.shared

    private var reduceMotion: Bool {
        settings.reduceAllMotion || systemReduceMotion
    }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(!reduceMotion && configuration.isPressed ? pressedScale : 1.0)
            .opacity(reduceMotion && configuration.isPressed ? 0.78 : 1.0)
            .animation(reduceMotion ? nil : PolaMotion.pressSpring, value: configuration.isPressed)
    }
}

// MARK: - One accent everywhere

private struct ReactivePolaTint: ViewModifier {
    @ObservedObject private var settings = PolaSettings.shared
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let accent = settings.accentTheme.color(for: scheme)
        content
            .tint(accent)
            .accentColor(accent)
            .scrollIndicators(.never)
    }
}

extension View {
    /// Tints every control under this view (Toggle switches, sliders,
    /// pickers, prominent / bordered buttons, links, focus) with the active
    /// PolaClip AccentTheme dynamically.
    func polaTint() -> some View {
        modifier(ReactivePolaTint())
    }
}
