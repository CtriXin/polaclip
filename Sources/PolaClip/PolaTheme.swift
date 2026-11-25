import SwiftUI

// MARK: - One accent everywhere

extension View {
    /// Tints every control under this view (Toggle switches, sliders,
    /// pickers, prominent / bordered buttons, links, focus) with the PolaClip
    /// vermilion #FF5A36 instead of the system accent blue.
    func polaTint() -> some View {
        tint(Paper.accent)
    }
}
