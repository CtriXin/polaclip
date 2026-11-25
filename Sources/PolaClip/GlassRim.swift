import SwiftUI

// MARK: - Liquid glass rim

/// The finishing layer over every PolaClip glass surface (top tray, side
/// drawer, hover preview, capsule, toast): a top-edge specular highlight
/// that fades down into the frost, plus a crisp 0.75 pt luminous inner
/// hairline. It is drawn inside the SwiftUI content, so the AppKit 9-slice
/// `maskImage` stays the only thing shaping WindowServer's blur and shadow:
/// no white corner bleed, no shadow artefacts.
enum GlassSpec {
    /// Specular highlight stops (top → fade) for each appearance.
    static func specular(_ scheme: ColorScheme) -> (top: Double, fade: Double) {
        scheme == .dark ? (0.16, 0.02) : (0.30, 0.04)
    }
    /// The inner rim hairline width.
    static let rimWidth: CGFloat = 0.75
    /// How far down the specular highlight reaches before it is gone.
    static let specularDepth: CGFloat = 0.42
}

struct GlassRim<S: InsettableShape>: ViewModifier {
    let shape: S
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let spec = GlassSpec.specular(scheme)
        content
            .overlay {
                shape
                    .fill(LinearGradient(stops: [
                        .init(color: .white.opacity(spec.top), location: 0),
                        .init(color: .white.opacity(spec.fade), location: GlassSpec.specularDepth),
                        .init(color: .white.opacity(0), location: 1),
                    ], startPoint: .top, endPoint: .bottom))
                    .blendMode(.plusLighter)
                    .allowsHitTesting(false)
            }
            .overlay {
                // Luminous top, darker bottom: light catching the glass edge.
                shape
                    .strokeBorder(LinearGradient(colors: [
                        .white.opacity(scheme == .dark ? 0.28 : 0.70),
                        .white.opacity(scheme == .dark ? 0.06 : 0.22),
                        .black.opacity(scheme == .dark ? 0.30 : 0.10),
                    ], startPoint: .top, endPoint: .bottom), lineWidth: GlassSpec.rimWidth)
                    .allowsHitTesting(false)
            }
    }
}

extension View {
    /// Adds the PolaClip specular highlight + luminous hairline to a glass surface.
    func glassRim<S: InsettableShape>(_ shape: S) -> some View {
        modifier(GlassRim(shape: shape))
    }
}
