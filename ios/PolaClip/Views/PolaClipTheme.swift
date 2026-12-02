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

// MARK: - 4 Gallery Photo Paper Styles (aligned with macOS PhotoPaperStyle)

/// 卡片的 4 款画廊相纸画框风格（徕卡画廊白默认 / 暗房胶片黑 / 复古拍立得 / 柔彩相纸）。
enum PhotoPaperStyle: String, CaseIterable, Identifiable, Hashable {
    case leicaWhite
    case darkroomFilm
    case vintagePolaroid
    case pastelDream

    static let `default`: PhotoPaperStyle = .leicaWhite
    static let storageKey = "tray.photoPaperStyle"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .leicaWhite: return "徕卡画廊白"
        case .darkroomFilm: return "暗房胶片黑"
        case .vintagePolaroid: return "复古拍立得"
        case .pastelDream: return "柔彩相纸"
        }
    }

    var subtitle: String {
        switch self {
        case .leicaWhite: return "纯白装裱 · 红标竖线"
        case .darkroomFilm: return "哑光炭黑 · 胶片微孔"
        case .vintagePolaroid: return "暖象牙纸 · 经典留白"
        case .pastelDream: return "轻透淡虹 · 彩边相纸"
        }
    }

    var isDarkPaper: Bool { self == .darkroomFilm }

    var primaryInk: Color {
        isDarkPaper
            ? Color(red: 0.94, green: 0.93, blue: 0.90)
            : Color(red: 0.11, green: 0.11, blue: 0.12)
    }

    var mutedInk: Color {
        switch self {
        case .darkroomFilm: return Color(red: 0.68, green: 0.66, blue: 0.62)
        case .vintagePolaroid: return Color(red: 0.49, green: 0.45, blue: 0.40)
        case .leicaWhite, .pastelDream: return Color(red: 0.46, green: 0.46, blue: 0.49)
        }
    }

    var specInk: Color {
        isDarkPaper
            ? Color(red: 0.87, green: 0.72, blue: 0.42)
            : primaryInk.opacity(0.84)
    }

    var dividerColor: Color {
        switch self {
        case .darkroomFilm: return Color.white.opacity(0.16)
        case .vintagePolaroid: return Color(red: 0.53, green: 0.49, blue: 0.43).opacity(0.32)
        case .pastelDream: return Color(red: 0.42, green: 0.46, blue: 0.56).opacity(0.20)
        case .leicaWhite: return Color.black.opacity(0.12)
        }
    }

    var barcodeInk: Color {
        switch self {
        case .darkroomFilm: return Color(red: 0.87, green: 0.72, blue: 0.42).opacity(0.58)
        case .vintagePolaroid: return Color(red: 0.34, green: 0.29, blue: 0.24).opacity(0.34)
        case .pastelDream: return Color(red: 0.24, green: 0.27, blue: 0.36).opacity(0.28)
        case .leicaWhite: return Color.black.opacity(0.26)
        }
    }

    /// Subtle inner pocket tint for text / link archival sleeve cards.
    var sleeveTint: Color {
        switch self {
        case .leicaWhite: return Color(red: 0.975, green: 0.975, blue: 0.970)
        case .darkroomFilm: return Color.white.opacity(0.045)
        case .vintagePolaroid: return Color(red: 0.955, green: 0.938, blue: 0.902)
        case .pastelDream: return Color.white.opacity(0.55)
        }
    }

    var frameCornerRadius: CGFloat {
        self == .leicaWhite ? 10 : 12
    }

    @ViewBuilder
    var paperBackground: some View {
        switch self {
        case .leicaWhite:
            LinearGradient(
                colors: [Color.white, Color(red: 0.988, green: 0.988, blue: 0.984)],
                startPoint: .top,
                endPoint: .bottom
            )
        case .darkroomFilm:
            LinearGradient(
                colors: [
                    Color(red: 0.125, green: 0.130, blue: 0.145),
                    Color(red: 0.082, green: 0.085, blue: 0.095)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        case .vintagePolaroid:
            LinearGradient(
                colors: [
                    Color(red: 0.984, green: 0.973, blue: 0.945),
                    Color(red: 0.945, green: 0.929, blue: 0.894)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        case .pastelDream:
            LinearGradient(
                colors: [
                    Color(red: 0.988, green: 0.925, blue: 0.949),
                    Color(red: 0.988, green: 0.969, blue: 0.922),
                    Color(red: 0.902, green: 0.953, blue: 0.992)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
    }

    func outlineGradient(scheme: ColorScheme) -> LinearGradient {
        switch self {
        case .darkroomFilm:
            return LinearGradient(
                colors: [Color.white.opacity(0.20), Color.black.opacity(0.65)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        case .leicaWhite:
            return LinearGradient(
                colors: [Color.white.opacity(0.95), Color.black.opacity(scheme == .dark ? 0.28 : 0.11)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        case .vintagePolaroid, .pastelDream:
            return LinearGradient(
                colors: [Color.white.opacity(scheme == .dark ? 0.34 : 0.92), Color.black.opacity(scheme == .dark ? 0.34 : 0.12)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
    }
}

/// Ultra-restrained 35mm darkroom sprocket perforations along the top edge of `.darkroomFilm`.
struct PhotoPaperFilmSprocketRow: View {
    var count: Int = 14

    var body: some View {
        HStack(spacing: 0) {
            ForEach(0..<count, id: \.self) { idx in
                RoundedRectangle(cornerRadius: 1.0, style: .continuous)
                    .fill(Color.white.opacity(0.16))
                    .frame(width: 9, height: 4.5)
                if idx < count - 1 { Spacer(minLength: 4) }
            }
        }
        .allowsHitTesting(false)
    }
}

/// Delicate single-pixel archival tear hairline for photo-sleeve text cards.
struct PhotoPaperDashedHairline: View {
    let color: Color

    var body: some View {
        GeometryReader { geo in
            Path { p in
                p.move(to: CGPoint(x: 0, y: 0.5))
                p.addLine(to: CGPoint(x: geo.size.width, y: 0.5))
            }
            .stroke(color, style: StrokeStyle(lineWidth: 0.75, dash: [3.2, 2.6]))
        }
        .frame(height: 1)
        .allowsHitTesting(false)
    }
}

/// Minimalist deterministic archival micro-barcode for photo-sleeve text cards.
struct PhotoPaperMicroBarcode: View {
    let seed: String
    let color: Color
    var barCount: Int = 22
    var height: CGFloat = 10

    private var weights: [CGFloat] {
        var h: UInt64 = 1469598103934665603
        for b in seed.utf8 {
            h ^= UInt64(b)
            h &*= 1099511628211
        }
        var out: [CGFloat] = []
        out.reserveCapacity(barCount)
        for i in 0..<barCount {
            if i == 0 || i == barCount - 1 {
                out.append(1.6)
            } else {
                h ^= h >> 12
                h ^= h << 25
                h ^= h >> 27
                let v = (h &* 2685821657736338717) >> 60
                switch v % 4 {
                case 0: out.append(0.8)
                case 1: out.append(1.4)
                case 2: out.append(2.1)
                default: out.append(1.0)
                }
            }
        }
        return out
    }

    var body: some View {
        HStack(alignment: .center, spacing: 1.4) {
            ForEach(Array(weights.enumerated()), id: \.offset) { idx, w in
                RoundedRectangle(cornerRadius: 0.4, style: .continuous)
                    .fill(color)
                    .frame(width: w, height: idx % 5 == 0 ? height : height * 0.82)
            }
        }
        .frame(height: height)
        .allowsHitTesting(false)
    }
}

/// 4-in-1 visual selector for `PhotoPaperStyle` (徕卡画廊白 / 暗房胶片黑 / 复古拍立得 / 柔彩相纸).
struct PhotoPaperStylePicker: View {
    @Binding var selectionRaw: String
    @Environment(\.colorScheme) private var scheme

    private var selectedStyle: PhotoPaperStyle {
        PhotoPaperStyle(rawValue: selectionRaw) ?? .default
    }

    private let columns = [
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10)
    ]

    var body: some View {
        LazyVGrid(columns: columns, spacing: 10) {
            ForEach(PhotoPaperStyle.allCases) { style in
                let isSelected = selectedStyle == style
                Button {
                    withAnimation(.snappy(duration: 0.18)) {
                        selectionRaw = style.rawValue
                    }
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                } label: {
                    VStack(alignment: .leading, spacing: 8) {
                        PhotoPaperStyleMiniPrint(style: style)

                        HStack(alignment: .center, spacing: 4) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(style.title)
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(PolaTheme.ink)
                                    .lineLimit(1)
                                Text(style.subtitle)
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 2)
                            if isSelected {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(PolaTheme.coral)
                            }
                        }
                        .padding(.horizontal, 2)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(isSelected ? PolaTheme.card : PolaTheme.paper.opacity(0.75))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(
                                isSelected ? PolaTheme.coral : PolaTheme.hairline,
                                lineWidth: isSelected ? 1.6 : 0.9
                            )
                    )
                    .shadow(color: .black.opacity(isSelected ? (scheme == .dark ? 0.30 : 0.08) : 0), radius: 8, y: 2)
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// Miniature vector framed gallery photo print for `PhotoPaperStylePicker`.
private struct PhotoPaperStyleMiniPrint: View {
    @Environment(\.colorScheme) private var scheme
    let style: PhotoPaperStyle

    private var isDarkPaper: Bool { style.isDarkPaper }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(
                    scheme == .dark
                        ? Color(red: 0.14, green: 0.145, blue: 0.165)
                        : Color(red: 0.915, green: 0.922, blue: 0.942)
                )

            ZStack(alignment: .top) {
                style.paperBackground
                if isDarkPaper {
                    HStack(spacing: 3) {
                        ForEach(0..<8, id: \.self) { _ in
                            RoundedRectangle(cornerRadius: 0.5)
                                .fill(Color.white.opacity(0.20))
                                .frame(width: 4, height: 2)
                        }
                    }
                    .padding(.top, 2)
                }

                VStack(spacing: 0) {
                    ZStack(alignment: .bottom) {
                        LinearGradient(
                            colors: [
                                Color(red: 0.72, green: 0.79, blue: 0.87),
                                Color(red: 0.45, green: 0.60, blue: 0.71),
                                Color(red: 0.17, green: 0.31, blue: 0.41)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        Path { p in
                            p.move(to: CGPoint(x: 0, y: 28))
                            p.addLine(to: CGPoint(x: 20, y: 23))
                            p.addLine(to: CGPoint(x: 34, y: 26))
                            p.addLine(to: CGPoint(x: 34, y: 31))
                            p.addLine(to: CGPoint(x: 0, y: 31))
                            p.closeSubpath()
                        }
                        .fill(Color(red: 0.22, green: 0.28, blue: 0.34).opacity(0.65))
                        Rectangle()
                            .fill(Color.white.opacity(0.55))
                            .frame(height: 1.2)
                            .padding(.bottom, 7)
                    }
                    .frame(width: 58, height: 40)
                    .clipped()
                    .overlay(
                        Rectangle().strokeBorder(
                            isDarkPaper ? Color.white.opacity(0.12) : Color.black.opacity(0.08),
                            lineWidth: 0.5
                        )
                    )
                    .padding(.top, isDarkPaper ? 5.5 : 4)

                    HStack(spacing: 3) {
                        VStack(alignment: .leading, spacing: 1.2) {
                            RoundedRectangle(cornerRadius: 0.5)
                                .fill(isDarkPaper ? Color.white.opacity(0.85) : Color.black.opacity(0.72))
                                .frame(width: 16, height: 2)
                            RoundedRectangle(cornerRadius: 0.5)
                                .fill(isDarkPaper ? Color.white.opacity(0.35) : Color.black.opacity(0.28))
                                .frame(width: 11, height: 1.3)
                        }
                        Spacer(minLength: 1)
                        Circle()
                            .fill(PolaTheme.coral)
                            .frame(width: 5, height: 5)
                        Rectangle()
                            .fill(isDarkPaper ? Color.white.opacity(0.22) : Color.black.opacity(0.18))
                            .frame(width: 0.6, height: 6.5)
                        VStack(alignment: .leading, spacing: 1.2) {
                            RoundedRectangle(cornerRadius: 0.5)
                                .fill(isDarkPaper ? Color(red: 0.87, green: 0.72, blue: 0.42) : Color.black.opacity(0.62))
                                .frame(width: 13, height: 1.6)
                            RoundedRectangle(cornerRadius: 0.5)
                                .fill(isDarkPaper ? Color.white.opacity(0.30) : Color.black.opacity(0.26))
                                .frame(width: 9, height: 1.2)
                        }
                    }
                    .padding(.horizontal, 4)
                    .frame(height: 15)
                }
            }
            .frame(width: 66, height: 61)
            .clipShape(RoundedRectangle(cornerRadius: 2.2, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 2.2, style: .continuous)
                    .strokeBorder(
                        isDarkPaper ? Color.white.opacity(0.18) : Color.black.opacity(0.12),
                        lineWidth: 0.6
                    )
            )
            .shadow(color: .black.opacity(scheme == .dark ? 0.45 : 0.16), radius: 3.5, y: 1.5)
        }
        .frame(height: 74)
    }
}
