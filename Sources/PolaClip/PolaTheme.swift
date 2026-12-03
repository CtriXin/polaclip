import SwiftUI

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
