import AppKit
import SwiftUI

/// Which side of the top tray hosts the shelf switcher + shutter control rail.
enum TrayGripSide: String, CaseIterable, Identifiable {
    case leading, trailing
    static let `default`: TrayGripSide = .leading
    var id: String { rawValue }
    var title: String {
        switch self {
        case .leading: return L10n.tr("左侧（推荐 · 近首卡）")
        case .trailing: return L10n.tr("右侧（经典）")
        }
    }
}

/// Visual 2-card selector for the top tray's shelf + shutter rail position (左侧 vs 右侧).
struct TrayGripSideVisualPicker: View {
    @ObservedObject var settings: PolaSettings
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    var body: some View {
        HStack(spacing: 10) {
            PolaVisualChoiceCard(
                title: L10n.tr("功能栏在左侧（推荐）"),
                subtitle: L10n.tr("紧贴第 1 张卡片，切分组即点即用"),
                selected: settings.trayGripSide == .leading,
                action: {
                    withAnimation(PolaMotion.controlAnimation(systemReduceMotion: systemReduceMotion)) {
                        settings.trayGripSide = .leading
                    }
                }
            ) {
                TrayGripMiniPreview(side: .leading)
            }

            PolaVisualChoiceCard(
                title: L10n.tr("功能栏在右侧（经典）"),
                subtitle: L10n.tr("保留拍立得右手快门握持习惯"),
                selected: settings.trayGripSide == .trailing,
                action: {
                    withAnimation(PolaMotion.controlAnimation(systemReduceMotion: systemReduceMotion)) {
                        settings.trayGripSide = .trailing
                    }
                }
            ) {
                TrayGripMiniPreview(side: .trailing)
            }
        }
    }
}

private struct TrayGripMiniPreview: View {
    @Environment(\.colorScheme) private var scheme
    let side: TrayGripSide

    var body: some View {
        HStack(spacing: 0) {
            if side == .leading {
                railPreview
                Rectangle().fill(SettingsCanvasPalette.hairline(scheme)).frame(width: 0.75)
            }
            cardsPreview
            if side == .trailing {
                Rectangle().fill(SettingsCanvasPalette.hairline(scheme)).frame(width: 0.75)
                railPreview
            }
        }
        .frame(height: 58)
        .background(
            RoundedRectangle(cornerRadius: PolaRadii.visualChoicePreview, style: .continuous)
                .fill(scheme == .dark ? Color.white.opacity(0.06) : Color(red: 0.945, green: 0.948, blue: 0.958))
        )
        .clipShape(RoundedRectangle(cornerRadius: PolaRadii.visualChoicePreview, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: PolaRadii.visualChoicePreview, style: .continuous)
                .strokeBorder(SettingsCanvasPalette.hairline(scheme), lineWidth: 0.7)
        )
    }

    private var railPreview: some View {
        VStack(spacing: 3) {
            RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                .fill(Paper.vermilion)
                .frame(height: 8)
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(Color.primary.opacity(0.10))
                .frame(height: 6)
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(Color.primary.opacity(0.10))
                .frame(height: 6)
            Spacer(minLength: 2)
            Circle()
                .fill(Paper.vermilion)
                .frame(width: 11, height: 11)
                .overlay(Circle().strokeBorder(Color.white.opacity(0.85), lineWidth: 1.5))
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 6)
        .frame(width: 44)
        .background(Color.primary.opacity(scheme == .dark ? 0.06 : 0.035))
    }

    private var cardsPreview: some View {
        HStack(spacing: 5) {
            miniPolaroid(isFirst: true)
            miniPolaroid(isFirst: false)
            miniPolaroid(isFirst: false)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity)
    }

    private func miniPolaroid(isFirst: Bool) -> some View {
        VStack(spacing: 3) {
            RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                .fill(isFirst ? Paper.vermilion.opacity(0.22) : Color.primary.opacity(0.09))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack(spacing: 2) {
                RoundedRectangle(cornerRadius: 1).fill(Color.primary.opacity(0.18)).frame(width: 9, height: 2.5)
                Spacer(minLength: 0)
                if isFirst {
                    Text("⌘1")
                        .font(.system(size: 6, weight: .bold, design: .monospaced))
                        .foregroundStyle(Paper.vermilion)
                        .lineLimit(1)
                        .fixedSize()
                }
            }
        }
        .padding(3.5)
        .frame(width: 34, height: 42)
        .background(
            RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                .fill(scheme == .dark ? Color(red: 0.16, green: 0.16, blue: 0.18) : Color.white)
                .shadow(color: .black.opacity(0.06), radius: 2, y: 1)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                .strokeBorder(isFirst ? Paper.vermilion.opacity(0.55) : SettingsCanvasPalette.hairline(scheme), lineWidth: 0.75)
        )
    }
}

// MARK: - Chatterfly-inspired Floating Island Palette (Light & Dark Adaptive)

enum SettingsCanvasPalette {
    static func canvas(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.085, green: 0.086, blue: 0.094)
            : Color(red: 0.961, green: 0.961, blue: 0.969) // #F5F5F7
    }

    static func sidebar(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.105, green: 0.106, blue: 0.115)
            : Color(red: 0.945, green: 0.946, blue: 0.957) // #F1F1F4
    }

    static func island(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.138, green: 0.140, blue: 0.152)
            : Color.white
    }

    static func subtleSurface(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color.white.opacity(0.05)
            : Color(red: 0.973, green: 0.973, blue: 0.980)
    }

    static func hairline(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color.white.opacity(0.08)
            : Color.black.opacity(0.055)
    }

    static func ink(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.96, green: 0.96, blue: 0.97)
            : Color(red: 0.094, green: 0.094, blue: 0.106) // #18181B
    }

    static func muted(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.62, green: 0.62, blue: 0.66)
            : Color(red: 0.443, green: 0.443, blue: 0.478) // #71717A
    }

    static func tagFill(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color.white.opacity(0.08)
            : Color(red: 0.953, green: 0.953, blue: 0.961) // #F3F3F5
    }

    static func cardShadow(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.black.opacity(0.28) : Color.black.opacity(0.036)
    }
}

// MARK: - Shared Floating Island Building Blocks

struct PolaSettingsIsland<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    var padding: CGFloat = PolaRadii.islandPadding
    var cornerRadius: CGFloat = PolaRadii.islandOuter
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            content()
        }
        .padding(padding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(SettingsCanvasPalette.island(scheme))
                .shadow(color: SettingsCanvasPalette.cardShadow(scheme), radius: 10, x: 0, y: 2)
        )
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(SettingsCanvasPalette.hairline(scheme), lineWidth: 0.75)
        )
    }
}

struct PolaSettingsPageHeader: View {
    @Environment(\.colorScheme) private var scheme
    let title: String
    var subtitle: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(SettingsCanvasPalette.ink(scheme))
            if let subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundStyle(SettingsCanvasPalette.muted(scheme))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 2)
        .padding(.bottom, 2)
    }
}

struct PolaSettingsSceneTag: View {
    @Environment(\.colorScheme) private var scheme
    let text: String
    var accented: Bool = false

    var body: some View {
        Text(text)
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(accented ? Paper.vermilion : SettingsCanvasPalette.muted(scheme))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: PolaRadii.tag, style: .continuous)
                    .fill(accented ? Paper.vermilion.opacity(0.11) : SettingsCanvasPalette.tagFill(scheme))
            )
            .fixedSize()
    }
}

struct PolaSettingsKbdPill: View {
    @Environment(\.colorScheme) private var scheme
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .foregroundStyle(SettingsCanvasPalette.ink(scheme).opacity(0.88))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: PolaRadii.control, style: .continuous)
                    .fill(SettingsCanvasPalette.tagFill(scheme))
            )
            .overlay(
                RoundedRectangle(cornerRadius: PolaRadii.control, style: .continuous)
                    .strokeBorder(SettingsCanvasPalette.hairline(scheme), lineWidth: 0.6)
            )
            .fixedSize()
    }
}

struct PolaSettingsDivider: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Rectangle()
            .fill(SettingsCanvasPalette.hairline(scheme))
            .frame(height: 0.75)
    }
}

struct PolaSettingsSectionLabel: View {
    @Environment(\.colorScheme) private var scheme
    let title: String

    var body: some View {
        Text(title)
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(SettingsCanvasPalette.muted(scheme))
            .padding(.horizontal, 4)
            .padding(.top, 4)
    }
}

struct PolaSettingsRow<Trailing: View>: View {
    @Environment(\.colorScheme) private var scheme
    let title: String
    var subtitle: String? = nil
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2.5) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(SettingsCanvasPalette.ink(scheme))
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(SettingsCanvasPalette.muted(scheme))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            trailing()
        }
    }
}

/// Matte charcoal/white switch matching the calm Chatterfly aesthetic.
struct PolaMinimalSwitch: View {
    @Environment(\.colorScheme) private var scheme
    @Binding var isOn: Bool

    var body: some View {
        Button {
            withAnimation(.spring(response: 0.22, dampingFraction: 0.82)) {
                isOn.toggle()
            }
        } label: {
            ZStack(alignment: isOn ? .trailing : .leading) {
                Capsule()
                    .fill(trackColor)
                    .frame(width: 38, height: 22)
                Circle()
                    .fill(thumbColor)
                    .frame(width: 18, height: 18)
                    .shadow(color: Color.black.opacity(0.18), radius: 2, y: 1)
                    .padding(2)
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private var trackColor: Color {
        if isOn {
            return scheme == .dark ? Paper.vermilion : Color(red: 0.094, green: 0.094, blue: 0.106)
        }
        return scheme == .dark ? Color.white.opacity(0.16) : Color(red: 0.89, green: 0.89, blue: 0.91)
    }

    private var thumbColor: Color {
        Color.white
    }
}

/// Sculpted floating-capsule segmented tab bar (soft gray track + elevated white active pill).
struct PolaSegmentedPillTabs<Option: Hashable>: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Binding var selection: Option
    let options: [Option]
    let title: (Option) -> String
    var symbol: ((Option) -> String?)? = nil
    var compact: Bool = false
    var fullWidth: Bool = false

    var body: some View {
        let track = HStack(spacing: 2) {
            ForEach(options, id: \.self) { opt in
                let active = selection == opt
                Button {
                    withAnimation(PolaMotion.controlAnimation(systemReduceMotion: systemReduceMotion)) {
                        selection = opt
                    }
                } label: {
                    HStack(spacing: 5) {
                        if let sym = symbol?(opt), !sym.isEmpty {
                            Image(systemName: sym)
                                .font(.system(size: compact ? 10.5 : 11.5, weight: active ? .semibold : .medium))
                        }
                        Text(title(opt))
                            .font(.system(size: compact ? 11.5 : 12.5, weight: active ? .semibold : .medium))
                            .monospacedDigit()
                            .lineLimit(1)
                    }
                    .foregroundStyle(
                        active
                            ? SettingsCanvasPalette.ink(scheme)
                            : SettingsCanvasPalette.muted(scheme)
                    )
                    .frame(maxWidth: fullWidth ? .infinity : nil)
                    .padding(.horizontal, compact ? 11 : 14)
                    .padding(.vertical, compact ? 5 : 6.5)
                    .background(
                        Capsule()
                            .fill(active ? (scheme == .dark ? Color.white.opacity(0.16) : Color.white) : Color.clear)
                            .shadow(
                                color: active ? Color.black.opacity(scheme == .dark ? 0.28 : 0.08) : .clear,
                                radius: 4, y: 1.5
                            )
                    )
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(
            Capsule()
                .fill(scheme == .dark ? Color.white.opacity(0.07) : Color(red: 0.935, green: 0.937, blue: 0.945))
        )

        if fullWidth {
            track.frame(maxWidth: .infinity)
        } else {
            track.fixedSize()
        }
    }
}

/// Full-row clickable collapsible section replacing native macOS DisclosureGroup
/// (where only the tiny leading chevron responds to clicks).
struct PolaDisclosureSection<Header: View, Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    @Binding var isExpanded: Bool
    var headerPadding: EdgeInsets = EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0)
    var contentPadding: EdgeInsets = EdgeInsets(top: 10, leading: 0, bottom: 0, trailing: 0)
    @ViewBuilder let header: () -> Header
    @ViewBuilder let content: () -> Content
    @State private var isHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.spring(response: 0.26, dampingFraction: 0.86)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(alignment: .center, spacing: 8) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(isHovered ? SettingsCanvasPalette.ink(scheme) : SettingsCanvasPalette.muted(scheme))
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .frame(width: 12, height: 12)
                    header()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(headerPadding)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { isHovered = $0 }

            if isExpanded {
                content()
                    .padding(contentPadding)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }
}

/// Sculpted capsule action button matching the calm matte studio language.
struct PolaCapsuleButton: View {
    enum Style {
        case primary
        case secondary
        case subtle
        case destructive
    }

    @Environment(\.colorScheme) private var scheme
    let title: String
    var symbol: String? = nil
    var style: Style = .secondary
    var fullWidth: Bool = false
    var disabled: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let symbol, !symbol.isEmpty {
                    Image(systemName: symbol)
                        .font(.system(size: 11.5, weight: .semibold))
                }
                Text(title)
                    .font(.system(size: 12.5, weight: style == .primary ? .semibold : .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(foregroundColor)
            .padding(.horizontal, 15)
            .frame(minHeight: 30)
            .frame(maxWidth: fullWidth ? .infinity : nil)
            .background(Capsule().fill(backgroundColor))
            .overlay(
                Capsule()
                    .strokeBorder(borderColor, lineWidth: borderWidth)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(PolaTactileButtonStyle())
        .disabled(disabled)
        .opacity(disabled ? 0.45 : 1)
    }

    private var foregroundColor: Color {
        switch style {
        case .primary:
            return scheme == .dark ? Color(red: 0.08, green: 0.08, blue: 0.09) : Color.white
        case .secondary, .subtle:
            return SettingsCanvasPalette.ink(scheme)
        case .destructive:
            return Paper.vermilion
        }
    }

    private var backgroundColor: Color {
        switch style {
        case .primary:
            return scheme == .dark ? Color.white : Color(red: 0.094, green: 0.094, blue: 0.106)
        case .secondary:
            return scheme == .dark ? Color.white.opacity(0.08) : Color.white
        case .subtle:
            return scheme == .dark ? Color.white.opacity(0.10) : Color(red: 0.945, green: 0.947, blue: 0.955)
        case .destructive:
            return Paper.vermilion.opacity(scheme == .dark ? 0.18 : 0.10)
        }
    }

    private var borderColor: Color {
        switch style {
        case .secondary:
            return scheme == .dark ? Color.white.opacity(0.14) : Color(red: 0.87, green: 0.875, blue: 0.89)
        case .destructive:
            return Paper.vermilion.opacity(0.28)
        case .primary, .subtle:
            return .clear
        }
    }

    private var borderWidth: CGFloat {
        (style == .secondary || style == .destructive) ? 0.9 : 0
    }
}

/// Crisp matte-black rounded-square multi-select checkbox.
struct PolaCheckboxRow: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    let title: String
    var subtitle: String? = nil
    @Binding var isOn: Bool

    var body: some View {
        Button {
            withAnimation(PolaMotion.controlAnimation(systemReduceMotion: systemReduceMotion)) {
                isOn.toggle()
            }
        } label: {
            HStack(alignment: .top, spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(isOn
                              ? (scheme == .dark ? Paper.vermilion : Color(red: 0.094, green: 0.094, blue: 0.106))
                              : Color.clear)
                        .frame(width: 17, height: 17)
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(
                            isOn ? Color.clear : SettingsCanvasPalette.ink(scheme).opacity(0.28),
                            lineWidth: 1.2
                        )
                        .frame(width: 17, height: 17)
                    if isOn {
                        Image(systemName: "checkmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                    }
                }
                .padding(.top, 1.5)

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(SettingsCanvasPalette.ink(scheme))
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(SettingsCanvasPalette.muted(scheme))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Click-to-select visual card with a crisp top-right checkmark badge.
struct PolaVisualChoiceCard<Preview: View>: View {
    @Environment(\.colorScheme) private var scheme
    let title: String
    let subtitle: String
    let selected: Bool
    let action: () -> Void
    @ViewBuilder let preview: () -> Preview

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                ZStack(alignment: .topTrailing) {
                    preview()
                    if selected {
                        ZStack {
                            Circle()
                                .fill(scheme == .dark ? Paper.vermilion : Color(red: 0.094, green: 0.094, blue: 0.106))
                                .frame(width: 18, height: 18)
                                .shadow(color: .black.opacity(0.18), radius: 3, y: 1)
                            Image(systemName: "checkmark")
                                .font(.system(size: 9.5, weight: .bold))
                                .foregroundStyle(.white)
                        }
                        .padding(6)
                    }
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(SettingsCanvasPalette.ink(scheme))
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(SettingsCanvasPalette.muted(scheme))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 2)
            }
            .padding(PolaRadii.visualChoicePadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: PolaRadii.visualChoiceCard, style: .continuous)
                    .fill(selected ? SettingsCanvasPalette.island(scheme) : SettingsCanvasPalette.subtleSurface(scheme))
                    .shadow(color: SettingsCanvasPalette.cardShadow(scheme).opacity(selected ? 1 : 0), radius: 8, y: 2)
            )
            .overlay(
                RoundedRectangle(cornerRadius: PolaRadii.visualChoiceCard, style: .continuous)
                    .strokeBorder(
                        selected
                            ? (scheme == .dark ? Paper.vermilion : Color(red: 0.094, green: 0.094, blue: 0.106))
                            : SettingsCanvasPalette.hairline(scheme),
                        lineWidth: selected ? 1.5 : 0.75
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: PolaRadii.visualChoiceCard, style: .continuous))
        }
        .buttonStyle(PolaTactileButtonStyle(pressedScale: 0.98))
    }
}

// MARK: - Miniature Vector Visual Previews (100% Retina Sharp, Zero Asset Bloat)

/// Visual 4-option selector for `TopGlowStyle` (灵动岛 / 经典刘海 / 顶部光条 / 自动).
struct TopGlowVisualPicker: View {
    @ObservedObject var settings: PolaSettings
    var onChanged: () -> Void
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    private struct Option {
        let style: TopGlowStyle
        let title: String
        let subtitle: String
    }

    private let options: [Option] = [
        Option(style: .island, title: L10n.tr("灵动岛"), subtitle: L10n.tr("顶边弹出黑色胶囊，轻扫展开")),
        Option(style: .notch, title: L10n.tr("经典刘海"), subtitle: L10n.tr("贴合屏幕刘海边缘柔和亮起")),
        Option(style: .bar, title: L10n.tr("极简光条"), subtitle: L10n.tr("屏幕顶边一道暖光，零打扰")),
        Option(style: .auto, title: L10n.tr("智能自动"), subtitle: L10n.tr("刘海屏走刘海，外接屏走光条")),
    ]

    var body: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
            ForEach(options, id: \.style) { opt in
                PolaVisualChoiceCard(
                    title: opt.title,
                    subtitle: opt.subtitle,
                    selected: settings.topGlowStyle == opt.style,
                    action: {
                        withAnimation(PolaMotion.controlAnimation(systemReduceMotion: systemReduceMotion)) {
                            settings.topGlowStyle = opt.style
                        }
                        onChanged()
                    }
                ) {
                    TopGlowMiniDesk(style: opt.style)
                }
            }
        }
    }
}

private struct TopGlowMiniDesk: View {
    @Environment(\.colorScheme) private var scheme
    let style: TopGlowStyle

    var body: some View {
        ZStack(alignment: .top) {
            RoundedRectangle(cornerRadius: PolaRadii.visualChoicePreview, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: scheme == .dark
                            ? [Color(red: 0.16, green: 0.17, blue: 0.21), Color(red: 0.13, green: 0.12, blue: 0.15)]
                            : [Color(red: 0.91, green: 0.93, blue: 0.96), Color(red: 0.96, green: 0.92, blue: 0.90)],
                        startPoint: .topLeading, endPoint: .bottomTrailing
                    )
                )

            // Mini macOS menu bar
            VStack(spacing: 0) {
                HStack(spacing: 3) {
                    Circle().fill(Color.primary.opacity(0.22)).frame(width: 3, height: 3)
                    Circle().fill(Color.primary.opacity(0.22)).frame(width: 3, height: 3)
                    Spacer()
                }
                .padding(.horizontal, 6)
                .frame(height: 11)
                .background(scheme == .dark ? Color.black.opacity(0.35) : Color.white.opacity(0.72))

                Spacer()

                // Mini app window skeleton at bottom
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(scheme == .dark ? Color.white.opacity(0.08) : Color.white.opacity(0.78))
                    .overlay(
                        HStack(spacing: 6) {
                            RoundedRectangle(cornerRadius: 2.5).fill(Color.primary.opacity(0.14)).frame(width: 62, height: 5)
                            RoundedRectangle(cornerRadius: 2.5).fill(Color.primary.opacity(0.08)).frame(width: 34, height: 5)
                            Spacer()
                        }
                        .padding(.horizontal, 8)
                    )
                    .frame(height: 28)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 7)
            }

            // Style-specific top glow / island indicator
            switch style {
            case .island:
                HStack(spacing: 5) {
                    Circle()
                        .fill(Paper.vermilion)
                        .frame(width: 5.5, height: 5.5)
                        .shadow(color: Paper.vermilion.opacity(0.85), radius: 3)
                    Text(L10n.tr("已定格 · 截图"))
                        .font(.system(size: 7.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.94))
                }
                .padding(.horizontal, 8)
                .frame(height: 16)
                .background(Capsule().fill(Color(red: 0.08, green: 0.08, blue: 0.09)))
                .shadow(color: .black.opacity(0.25), radius: 4, y: 2)
                .padding(.top, 3)

            case .notch:
                ZStack(alignment: .bottom) {
                    UnevenRoundedRectangle(
                        topLeadingRadius: 0, bottomLeadingRadius: 7,
                        bottomTrailingRadius: 7, topTrailingRadius: 0,
                        style: .continuous
                    )
                    .fill(Color(red: 0.09, green: 0.09, blue: 0.10))
                    .frame(width: 48, height: 14)
                    .overlay(
                        UnevenRoundedRectangle(
                            topLeadingRadius: 0, bottomLeadingRadius: 7,
                            bottomTrailingRadius: 7, topTrailingRadius: 0,
                            style: .continuous
                        )
                        .stroke(Paper.vermilion, lineWidth: 1.5)
                        .shadow(color: Paper.vermilion.opacity(0.7), radius: 4)
                    )
                }

            case .bar:
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [Paper.vermilion.opacity(0.15), Paper.vermilion, Paper.vermilion.opacity(0.15)],
                            startPoint: .leading, endPoint: .trailing
                        )
                    )
                    .frame(width: 88, height: 3)
                    .shadow(color: Paper.vermilion.opacity(0.65), radius: 4, y: 1)
                    .padding(.top, 10)

            case .auto:
                HStack(spacing: 6) {
                    UnevenRoundedRectangle(
                        topLeadingRadius: 0, bottomLeadingRadius: 5,
                        bottomTrailingRadius: 5, topTrailingRadius: 0,
                        style: .continuous
                    )
                    .fill(Color(red: 0.10, green: 0.10, blue: 0.11))
                    .frame(width: 26, height: 11)
                    .overlay(
                        UnevenRoundedRectangle(
                            topLeadingRadius: 0, bottomLeadingRadius: 5,
                            bottomTrailingRadius: 5, topTrailingRadius: 0,
                            style: .continuous
                        )
                        .stroke(Paper.vermilion.opacity(0.85), lineWidth: 1.1)
                    )
                    Image(systemName: "sparkles")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(Paper.vermilion)
                    Capsule()
                        .fill(Paper.vermilion)
                        .frame(width: 34, height: 2.5)
                }
                .padding(.top, 2)
            }
        }
        .frame(height: 64)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(SettingsCanvasPalette.hairline(scheme), lineWidth: 0.6)
        )
    }
}

/// Visual 4-option selector for `PlacementChoice` (顶部正中 / 左侧 / 右侧 / 双侧).
struct PlacementVisualPicker: View {
    @ObservedObject var settings: PolaSettings
    var onChanged: () -> Void

    private struct Option {
        let choice: PlacementChoice
        let title: String
        let subtitle: String
    }

    private let options: [Option] = [
        Option(choice: .top, title: L10n.tr("顶部正中"), subtitle: L10n.tr("推荐 · 顺手滑入")),
        Option(choice: .left, title: L10n.tr("屏幕左侧"), subtitle: L10n.tr("适合宽屏多窗口")),
        Option(choice: .right, title: L10n.tr("屏幕右侧"), subtitle: L10n.tr("避开左侧导航栏")),
        Option(choice: .both, title: L10n.tr("左右双侧"), subtitle: L10n.tr("双边均可随手拉出")),
    ]

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
            ForEach(options, id: \.choice) { opt in
                PolaVisualChoiceCard(
                    title: opt.title,
                    subtitle: opt.subtitle,
                    selected: settings.placementChoice == opt.choice,
                    action: {
                        withAnimation(PolaMotion.controlAnimation()) {
                            settings.placementChoice = opt.choice
                            settings.markUpdateBadgeSeen(SettingsCatalog.BadgeID.onboardEdgeTrigger)
                        }
                        onChanged()
                    }
                ) {
                    PlacementMiniScreen(choice: opt.choice)
                }
            }
        }
    }
}

private struct PlacementMiniScreen: View {
    @Environment(\.colorScheme) private var scheme
    let choice: PlacementChoice

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: PolaRadii.visualChoicePreview, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: scheme == .dark
                            ? [Color(red: 0.16, green: 0.17, blue: 0.20), Color(red: 0.13, green: 0.13, blue: 0.15)]
                            : [Color(red: 0.925, green: 0.933, blue: 0.950), Color(red: 0.968, green: 0.949, blue: 0.937)],
                        startPoint: .topLeading, endPoint: .bottomTrailing
                    )
                )

            switch choice {
            case .top:
                VStack {
                    dockStrip(horizontal: true)
                        .padding(.horizontal, 12)
                        .padding(.top, 5)
                    Spacer()
                }
            case .left:
                HStack {
                    dockStrip(horizontal: false)
                        .padding(.vertical, 6)
                        .padding(.leading, 5)
                    Spacer()
                }
            case .right:
                HStack {
                    Spacer()
                    dockStrip(horizontal: false)
                        .padding(.vertical, 6)
                        .padding(.trailing, 5)
                }
            case .both:
                HStack {
                    dockStrip(horizontal: false)
                        .padding(.vertical, 6)
                        .padding(.leading, 5)
                    Spacer()
                    dockStrip(horizontal: false)
                        .padding(.vertical, 6)
                        .padding(.trailing, 5)
                }
            }
        }
        .frame(height: 48)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(SettingsCanvasPalette.hairline(scheme), lineWidth: 0.6)
        )
    }

    private func dockStrip(horizontal: Bool) -> some View {
        Group {
            if horizontal {
                HStack(spacing: 3) {
                    miniTile(hot: true)
                    miniTile(hot: false)
                    miniTile(hot: false)
                }
                .padding(.horizontal, 5)
                .padding(.vertical, 3)
            } else {
                VStack(spacing: 2.5) {
                    miniTile(hot: true)
                    miniTile(hot: false)
                    miniTile(hot: false)
                }
                .padding(.horizontal, 3)
                .padding(.vertical, 4)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(scheme == .dark ? Color.white.opacity(0.14) : Color.white.opacity(0.94))
                .overlay(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(Paper.vermilion.opacity(0.55), lineWidth: 0.85)
                )
        )
    }

    private func miniTile(hot: Bool) -> some View {
        RoundedRectangle(cornerRadius: 2, style: .continuous)
            .fill(hot ? Paper.vermilion.opacity(0.20) : Color.primary.opacity(0.08))
            .overlay(
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .strokeBorder(hot ? Paper.vermilion.opacity(0.7) : Color.clear, lineWidth: 0.6)
            )
            .frame(width: 8, height: 8)
    }
}

/// Miniature desktop sticky-note preview reacting live to `autoBurn` (OFF = stays pinned, ON = burns after copy).
struct StickyBurnMiniPreview: View {
    @Environment(\.colorScheme) private var scheme
    var autoBurn: Bool = true
    var showStatusHeader: Bool = true

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if showStatusHeader {
                HStack {
                    Text(autoBurn ? L10n.tr("开启效果：复制完自动火焰焚毁") : L10n.tr("关闭效果：复制完保留在桌面"))
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(autoBurn ? Paper.vermilion : SettingsCanvasPalette.muted(scheme))
                    Spacer()
                    Text(autoBurn ? L10n.tr("阅后即焚") : L10n.tr("保持置顶"))
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(autoBurn ? Paper.vermilion : SettingsCanvasPalette.muted(scheme))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(autoBurn ? Paper.vermilion.opacity(0.13) : SettingsCanvasPalette.tagFill(scheme)))
                }
            }

            VStack(spacing: 0) {
                HStack(spacing: 4) {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 7.5, weight: .bold))
                        .foregroundStyle(autoBurn ? Paper.vermilion : Color(red: 0.42, green: 0.44, blue: 0.48))
                    Text(L10n.tr("临时便利贴"))
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Color(red: 0.11, green: 0.11, blue: 0.12))
                    Spacer()
                    if autoBurn {
                        HStack(spacing: 2) {
                            Image(systemName: "flame.fill").font(.system(size: 7.5, weight: .bold))
                            Text(L10n.tr("复制即焚")).font(.system(size: 8, weight: .bold))
                        }
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Paper.vermilion))
                    } else {
                        Text(L10n.tr("常驻桌面"))
                            .font(.system(size: 8, weight: .semibold))
                            .foregroundStyle(Color(red: 0.42, green: 0.44, blue: 0.48))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.black.opacity(0.06)))
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(autoBurn ? Paper.vermilion.opacity(0.09) : Color.black.opacity(0.04))

                VStack(spacing: 4) {
                    miniLine("HOST relay.polaclip", burned: autoBurn)
                    miniLine("KEY  pk_984a•••", burned: false)
                }
                .padding(7)
            }
            .background(autoBurn ? Color(red: 1.0, green: 0.990, blue: 0.964) : Color.white)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(autoBurn ? Paper.vermilion.opacity(0.36) : Color.black.opacity(0.10), lineWidth: 0.85)
            )
            .shadow(color: .black.opacity(scheme == .dark ? 0.25 : 0.06), radius: 6, y: 2)
        }
    }

    private func miniLine(_ text: String, burned: Bool) -> some View {
        HStack {
            Text(text)
                .font(.system(size: 8.5, weight: .medium, design: .monospaced))
                .foregroundStyle(burned ? Color(red: 0.52, green: 0.48, blue: 0.44) : Color(red: 0.24, green: 0.24, blue: 0.27))
                .strikethrough(burned, color: Paper.vermilion.opacity(0.65))
                .lineLimit(1)
            Spacer()
            Text(burned ? L10n.tr("已焚毁") : L10n.tr("复制"))
                .font(.system(size: 8, weight: .semibold))
                .foregroundStyle(burned ? Color(red: 0.55, green: 0.50, blue: 0.46) : Paper.vermilion)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(burned ? Paper.vermilion.opacity(0.07) : Color.black.opacity(0.045)))
    }
}

/// Miniature darkroom screenshot & annotator preview reacting live to `watchEnabled`.
struct DarkroomAnnotatorMiniPreview: View {
    @Environment(\.colorScheme) private var scheme
    var watchEnabled: Bool = true
    var showStatusHeader: Bool = true

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if showStatusHeader {
                HStack {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(watchEnabled ? Color.green : Color.secondary.opacity(0.45))
                            .frame(width: 6, height: 6)
                        Text(watchEnabled ? L10n.tr("开启效果：系统截图秒入暗盒，悬停可识字标注") : L10n.tr("关闭效果：暂停自动收录，仅手动截屏入盒"))
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(watchEnabled ? SettingsCanvasPalette.ink(scheme) : SettingsCanvasPalette.muted(scheme))
                    }
                    Spacer()
                    Text(watchEnabled ? L10n.tr("自动收录中") : L10n.tr("已暂停"))
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(watchEnabled ? Color.green : SettingsCanvasPalette.muted(scheme))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(watchEnabled ? Color.green.opacity(0.13) : SettingsCanvasPalette.tagFill(scheme)))
                }
            }

            VStack(spacing: 6) {
                HStack(spacing: 4) {
                    HStack(spacing: 3) {
                        toolDot(symbol: "rectangle", active: watchEnabled)
                        toolDot(symbol: "arrow.up.right", active: false)
                        miniMosaicBadge
                        Text("T")
                            .font(.system(size: 8.5, weight: .bold, design: .serif))
                            .foregroundStyle(.white.opacity(0.75))
                            .frame(width: 15, height: 15)
                            .background(RoundedRectangle(cornerRadius: 4).fill(Color.white.opacity(0.08)))
                    }
                    Spacer()
                    Text(watchEnabled ? L10n.tr("✓ 秒入暗盒") : L10n.tr("仅手动截屏"))
                        .font(.system(size: 7.5, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2.5)
                        .background(Capsule().fill(watchEnabled ? Paper.vermilion : Color.white.opacity(0.18)))
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color(red: 0.13, green: 0.13, blue: 0.15)))

                HStack(spacing: 8) {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .strokeBorder(watchEnabled ? Paper.vermilion : Color.gray.opacity(0.45), lineWidth: 1.8)
                        .frame(width: 56, height: 24)
                    Spacer()
                    Canvas { ctx, size in
                        let cell: CGFloat = 5
                        let cols = Int(size.width / cell)
                        let rows = Int(size.height / cell)
                        for r in 0..<rows {
                            for c in 0..<cols {
                                let rect = CGRect(x: CGFloat(c) * cell, y: CGFloat(r) * cell, width: cell, height: cell)
                                ctx.fill(Path(rect), with: .color((r + c) % 2 == 0 ? Color.black.opacity(0.24) : Color.black.opacity(0.06)))
                            }
                        }
                    }
                    .frame(width: 45, height: 20)
                    .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                }
                .padding(.horizontal, 8)
                .frame(height: 36)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.white))
            }
            .padding(6)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(red: 0.08, green: 0.08, blue: 0.09)))
            .opacity(watchEnabled ? 1.0 : 0.52)
            .shadow(color: .black.opacity(0.12), radius: 5, y: 2)
        }
    }

    private func toolDot(symbol: String, active: Bool) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 7.5, weight: .semibold))
            .foregroundStyle(active ? .white : .white.opacity(0.75))
            .frame(width: 15, height: 15)
            .background(RoundedRectangle(cornerRadius: 4).fill(active ? Paper.vermilion : Color.white.opacity(0.08)))
    }

    private var miniMosaicBadge: some View {
        Canvas { ctx, size in
            let cell = size.width / 4
            for r in 0..<4 {
                for c in 0..<4 where (r + c) % 2 == 0 {
                    ctx.fill(Path(CGRect(x: CGFloat(c) * cell, y: CGFloat(r) * cell, width: cell, height: cell)), with: .color(.white.opacity(0.85)))
                }
            }
        }
        .frame(width: 8, height: 8)
        .padding(3.5)
        .background(RoundedRectangle(cornerRadius: 4).fill(Color.white.opacity(0.08)))
    }
}

/// Live before/after Markdown strip preview reacting directly to `enabled`.
/// OFF: pasted output retains raw `## **...**` markers.
/// ON: pasted output strips symbols into clean plain text.
struct MarkdownStripMiniPreview: View {
    @Environment(\.colorScheme) private var scheme
    let enabled: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(enabled ? L10n.tr("开启效果：粘贴出去自动剥离星号与井号") : L10n.tr("关闭效果：原样保留 Markdown 符号"))
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(enabled ? Paper.vermilion : SettingsCanvasPalette.muted(scheme))
                Spacer()
                Text(enabled ? L10n.tr("已去格式") : L10n.tr("保留原符号"))
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(enabled ? Paper.vermilion : SettingsCanvasPalette.muted(scheme))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(enabled ? Paper.vermilion.opacity(0.13) : SettingsCanvasPalette.tagFill(scheme)))
            }

            HStack(spacing: 8) {
                // Left: original copied Markdown
                VStack(alignment: .leading, spacing: 3) {
                    Text(L10n.tr("复制的原文"))
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(SettingsCanvasPalette.muted(scheme))
                    Text(verbatim: L10n.tr("## **今日重点**\n- `npm run build`"))
                        .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(SettingsCanvasPalette.ink(scheme).opacity(0.82))
                        .lineSpacing(2.5)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(SettingsCanvasPalette.island(scheme))
                        .overlay(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .strokeBorder(SettingsCanvasPalette.hairline(scheme), lineWidth: 0.7)
                        )
                )

                Image(systemName: "arrow.right")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(enabled ? Paper.vermilion : SettingsCanvasPalette.muted(scheme))

                // Right: actual pasted result depending on switch state
                VStack(alignment: .leading, spacing: 3) {
                    Text(L10n.tr("粘贴出去"))
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(enabled ? Paper.vermilion : SettingsCanvasPalette.muted(scheme))
                    if enabled {
                        Text(verbatim: L10n.tr("今日重点\nnpm run build"))
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(SettingsCanvasPalette.ink(scheme))
                            .lineSpacing(2.5)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text(verbatim: L10n.tr("## **今日重点**\n- `npm run build`"))
                            .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(SettingsCanvasPalette.muted(scheme))
                            .lineSpacing(2.5)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(enabled ? Paper.vermilion.opacity(scheme == .dark ? 0.14 : 0.06) : SettingsCanvasPalette.island(scheme))
                        .overlay(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .strokeBorder(enabled ? Paper.vermilion.opacity(0.38) : SettingsCanvasPalette.hairline(scheme), lineWidth: enabled ? 1.0 : 0.7)
                        )
                )
            }
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(SettingsCanvasPalette.subtleSurface(scheme))
            )
        }
    }
}

/// Live interactive secret shield preview: reacts in real time to `settings.maskSecrets`
/// and `settings.hideFromScreenCapture`, and lets users click to test temporary reveal.
struct SecretShieldMiniPreview: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var settings: PolaSettings = .shared
    @State private var previewRevealed = false

    private var showingPlaintext: Bool {
        !settings.maskSecrets || previewRevealed
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(L10n.tr("实时效果预览"))
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(SettingsCanvasPalette.muted(scheme))
                Spacer()
                if settings.maskSecrets {
                    Text(previewRevealed ? L10n.tr("已显影 · 再点隐藏") : L10n.tr("点按卡片试看显影"))
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Paper.vermilion)
                }
            }

            Button {
                guard settings.maskSecrets else { return }
                withAnimation(PolaMotion.controlAnimation()) { previewRevealed.toggle() }
            } label: {
                HStack(spacing: 10) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(settings.maskSecrets
                                  ? Color(red: 0.98, green: 0.68, blue: 0.22).opacity(0.16)
                                  : Color.primary.opacity(0.06))
                            .frame(width: 34, height: 34)
                        Image(systemName: settings.maskSecrets ? "lock.shield.fill" : "lock.open.fill")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(settings.maskSecrets
                                             ? Color(red: 0.88, green: 0.54, blue: 0.08)
                                             : SettingsCanvasPalette.muted(scheme))
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 5) {
                            Text(showingPlaintext ? "sk-proj-9a8f2c4e1b7d" : "sk-proj-••••••••••••")
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .foregroundStyle(SettingsCanvasPalette.ink(scheme))
                            Text(settings.maskSecrets ? (previewRevealed ? L10n.tr("临时显影") : L10n.tr("已打码")) : L10n.tr("明文直显"))
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(settings.maskSecrets
                                                 ? Color(red: 0.82, green: 0.48, blue: 0.06)
                                                 : SettingsCanvasPalette.muted(scheme))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(
                                    Capsule().fill(settings.maskSecrets
                                                   ? Color(red: 0.98, green: 0.68, blue: 0.22).opacity(0.16)
                                                   : SettingsCanvasPalette.tagFill(scheme))
                                )
                            Text(settings.hideFromScreenCapture ? L10n.tr("录屏隐身") : L10n.tr("录屏可见"))
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(settings.hideFromScreenCapture ? Color.green : SettingsCanvasPalette.muted(scheme))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(
                                    Capsule().fill(settings.hideFromScreenCapture
                                                   ? Color.green.opacity(0.13)
                                                   : SettingsCanvasPalette.tagFill(scheme))
                                )
                        }
                        Text(settings.maskSecrets
                             ? L10n.tr("下方拨动开关或点按此卡片，立刻查看密码遮挡与防投屏效果")
                             : L10n.tr("自动遮挡已关闭：暗盒中将直接显示明文密码与 API Key"))
                            .font(.system(size: 10))
                            .foregroundStyle(SettingsCanvasPalette.muted(scheme))
                            .lineLimit(1)
                    }
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(SettingsCanvasPalette.subtleSurface(scheme))
                        .overlay(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .strokeBorder(SettingsCanvasPalette.hairline(scheme), lineWidth: 0.6)
                        )
                )
                .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            }
            .buttonStyle(.plain)
        }
    }
}

/// Visual 3-card selector for `SyncFeedbackMode` (顶边微光呼吸 / 顶部提示胶囊 / 静默无打扰).
struct FeedbackModeVisualPicker: View {
    @ObservedObject var settings: PolaSettings

    private struct Option {
        let mode: SyncFeedbackMode
        let title: String
        let subtitle: String
    }

    private let options: [Option] = [
        Option(mode: .breathOnly, title: L10n.tr("顶边微光呼吸"), subtitle: L10n.tr("克制暖光一闪，零弹窗打扰")),
        Option(mode: .capsule, title: L10n.tr("顶部提示胶囊"), subtitle: L10n.tr("弹出精简胶囊显示来源与摘要")),
        Option(mode: .silent, title: L10n.tr("完全静默"), subtitle: L10n.tr("只悄悄入盒，不显示任何提示")),
    ]

    var body: some View {
        HStack(spacing: 9) {
            ForEach(options, id: \.mode) { opt in
                PolaVisualChoiceCard(
                    title: opt.title,
                    subtitle: opt.subtitle,
                    selected: settings.syncFeedbackMode == opt.mode,
                    action: {
                        settings.syncFeedbackMode = opt.mode
                    }
                ) {
                    FeedbackModeMiniDesk(mode: opt.mode)
                }
            }
        }
    }
}

private struct FeedbackModeMiniDesk: View {
    @Environment(\.colorScheme) private var scheme
    let mode: SyncFeedbackMode

    var body: some View {
        ZStack(alignment: .top) {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: scheme == .dark
                            ? [Color(red: 0.16, green: 0.17, blue: 0.21), Color(red: 0.13, green: 0.13, blue: 0.15)]
                            : [Color(red: 0.92, green: 0.93, blue: 0.96), Color(red: 0.96, green: 0.93, blue: 0.91)],
                        startPoint: .topLeading, endPoint: .bottomTrailing
                    )
                )

            VStack(spacing: 0) {
                HStack(spacing: 2.5) {
                    Circle().fill(Color.primary.opacity(0.20)).frame(width: 2.5, height: 2.5)
                    Circle().fill(Color.primary.opacity(0.20)).frame(width: 2.5, height: 2.5)
                    Spacer()
                }
                .padding(.horizontal, 5)
                .frame(height: 9)
                .background(scheme == .dark ? Color.black.opacity(0.32) : Color.white.opacity(0.72))
                Spacer()
            }

            switch mode {
            case .breathOnly:
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [Paper.vermilion.opacity(0.10), Paper.vermilion, Paper.vermilion.opacity(0.10)],
                            startPoint: .leading, endPoint: .trailing
                        )
                    )
                    .frame(width: 72, height: 3.5)
                    .shadow(color: Paper.vermilion.opacity(0.75), radius: 5, y: 1)
                    .padding(.top, 9)

            case .capsule:
                HStack(spacing: 4) {
                    Circle().fill(Paper.vermilion).frame(width: 5, height: 5)
                    Text(L10n.tr("已复制 · 本机"))
                        .font(.system(size: 7.5, weight: .semibold))
                        .foregroundStyle(Color(red: 0.12, green: 0.12, blue: 0.14))
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 3.5)
                .background(
                    Capsule()
                        .fill(Color.white.opacity(0.95))
                        .shadow(color: .black.opacity(0.14), radius: 4, y: 2)
                )
                .padding(.top, 14)

            case .silent:
                Image(systemName: "bell.slash")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color.primary.opacity(0.28))
                    .padding(.top, 20)
            }
        }
        .frame(height: 52)
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(SettingsCanvasPalette.hairline(scheme), lineWidth: 0.6)
        )
    }
}

// MARK: - 1. Flagship Home Tab (首页)

struct SettingsHomeTab: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var settings: PolaSettings
    @ObservedObject var sync: CrossSync
    @ObservedObject private var store = ClipStore.shared
    @ObservedObject private var pinboard = Pinboard.shared
    var onJumpToTab: (SettingsTab) -> Void
    var onTestShutter: () -> Void

    private var imageCount: Int {
        store.items.filter { $0.kind == .image }.count
    }

    private var placementShortLabel: String {
        switch settings.placementChoice {
        case .top: return L10n.tr("顶边滑入")
        case .left: return L10n.tr("左侧滑入")
        case .right: return L10n.tr("右侧滑入")
        case .both: return L10n.tr("双侧滑入")
        }
    }

    @State private var walkthroughIndex: Int? = nil

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            pageContent
        }
        .background(homeAmbientBackground)
        .ignoresSafeArea(.container, edges: .top)
        .sheet(isPresented: Binding(get: { walkthroughIndex != nil }, set: { if !$0 { walkthroughIndex = nil } })) {
            PolaScenarioWalkthroughSheet(
                initialIndex: walkthroughIndex ?? 0,
                settings: settings,
                onDismiss: { walkthroughIndex = nil },
                onTryNow: {
                    walkthroughIndex = nil
                    onTestShutter()
                }
            )
        }
    }

    var homeAmbientBackground: some View {
        ZStack(alignment: .top) {
            SettingsCanvasPalette.canvas(scheme)
                .ignoresSafeArea(.container, edges: .top)

            // Airy, weightless gallery morning-mist gradient (soft pearl luminescence, zero heavy saturation)
            ZStack(alignment: .top) {
                LinearGradient(
                    stops: scheme == .dark ? [
                        .init(color: Color(red: 0.44, green: 0.24, blue: 0.20).opacity(0.24), location: 0.0),
                        .init(color: Color(red: 0.24, green: 0.25, blue: 0.30).opacity(0.14), location: 0.48),
                        .init(color: Color.clear, location: 1.0)
                    ] : [
                        .init(color: Color(red: 0.96, green: 0.88, blue: 0.85).opacity(0.55), location: 0.0),
                        .init(color: Color(red: 0.94, green: 0.95, blue: 0.98).opacity(0.45), location: 0.45),
                        .init(color: Color.clear, location: 1.0)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )

                // Soft pearl-coral whisper on top-left corner
                RadialGradient(
                    colors: [
                        Color(red: 0.95, green: 0.62, blue: 0.52).opacity(scheme == .dark ? 0.14 : 0.16),
                        Color.clear
                    ],
                    center: UnitPoint(x: 0.12, y: 0.02),
                    startRadius: 10,
                    endRadius: 300
                )

                // Cool airy silver-sky whisper on top-right corner for gallery balance
                RadialGradient(
                    colors: [
                        Color(red: 0.72, green: 0.83, blue: 0.96).opacity(scheme == .dark ? 0.12 : 0.22),
                        Color.clear
                    ],
                    center: UnitPoint(x: 0.88, y: 0.04),
                    startRadius: 10,
                    endRadius: 310
                )

                // Bright silky center bloom behind title
                RadialGradient(
                    colors: [
                        Color.white.opacity(scheme == .dark ? 0.05 : 0.72),
                        Color.clear
                    ],
                    center: UnitPoint(x: 0.50, y: 0.26),
                    startRadius: 10,
                    endRadius: 220
                )

                // Subtle architectural viewfinder watermark behind title
                homeHeroWatermark
                    .padding(.top, 14)
            }
            .frame(height: 290)
            .allowsHitTesting(false)
        }
    }

    private var homeHeroWatermark: some View {
        ZStack {
            // Soft outer Polaroid frame silhouette
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .fill(Color.white.opacity(scheme == .dark ? 0.045 : 0.34))
                .frame(width: 146, height: 146)
                .blur(radius: 1.5)

            // Crisp subtle inner shutter ring
            Circle()
                .strokeBorder(Color.white.opacity(scheme == .dark ? 0.09 : 0.58), lineWidth: 10)
                .frame(width: 82, height: 82)
                .blur(radius: 0.8)

            // Subtle corner viewfinder ticks
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.white.opacity(scheme == .dark ? 0.06 : 0.42), lineWidth: 2)
                .frame(width: 122, height: 122)
        }
        .opacity(0.82)
        .allowsHitTesting(false)
    }

    var pageContent: some View {
        VStack(alignment: .leading, spacing: 15) {
            // Hero title + spacious gallery aura
            VStack(spacing: 7) {
                Text("PolaClip")
                    .font(.system(size: 36, weight: .bold))
                    .tracking(-1.0)
                    .foregroundStyle(SettingsCanvasPalette.ink(scheme))
                Text(L10n.tr("像拍立得一样，随手定格每一条灵感与截图"))
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(SettingsCanvasPalette.ink(scheme).opacity(scheme == .dark ? 0.68 : 0.62))
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 24)
            .padding(.bottom, 6)

            // Live 4-column flagship KPI stats
            HStack(spacing: 10) {
                statColumn(title: L10n.tr("暗盒记录"), value: L10n.fmt("%@ 条", String(describing: store.items.count)))
                statColumn(title: L10n.tr("截图定格"), value: L10n.fmt("%@ 张", String(describing: imageCount)))
                statColumn(title: L10n.tr("常驻钉板"), value: L10n.fmt("%@ 项", String(describing: pinboard.items.count)))
                statColumn(title: L10n.tr("在线设备"), value: sync.isEnabled ? L10n.fmt("%@ 台", String(describing: sync.otherDevices.count + 1)) : L10n.tr("仅本机"))
            }
            .padding(.vertical, 4)

            // 3 tall, spacious floating feature cards
            HStack(spacing: 14) {
                quickActionCard(
                    title: L10n.tr("唤出暗盒"),
                    subtitle: L10n.tr("滑向边缘或按快捷键"),
                    pills: [placementShortLabel, settings.shortcut.display]
                ) {
                    onJumpToTab(.edge)
                }
                quickActionCard(
                    title: L10n.tr("桌面便利贴"),
                    subtitle: L10n.tr("把卡片拖出暗盒即置顶"),
                    pills: [L10n.tr("拖出松手"), settings.stickyAutoBurnOnCopy ? L10n.tr("复制即焚") : L10n.tr("手动焚毁")]
                ) {
                    onJumpToTab(.skills)
                }
                quickActionCard(
                    title: L10n.tr("截图与轻标注"),
                    subtitle: L10n.tr("截完秒入，悬停可标注"),
                    pills: [settings.watchScreenshots ? L10n.tr("自动收集") : L10n.tr("已暂停"), "OCR"]
                ) {
                    onJumpToTab(.skills)
                }
            }

            // Generous master recording switch island
            PolaSettingsIsland {
                HStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.tr("自动记录剪贴板与新截图"))
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(SettingsCanvasPalette.ink(scheme))
                        Text(L10n.tr("在任意应用中复制文字、链接或系统截屏，自动安静收入暗盒"))
                            .font(.system(size: 12.5))
                            .foregroundStyle(SettingsCanvasPalette.muted(scheme))
                    }
                    Spacer(minLength: 12)
                    PolaMinimalSwitch(
                        isOn: Binding(
                            get: { settings.watchClipboard },
                            set: { enabled in
                                settings.watchClipboard = enabled
                                settings.watchScreenshots = enabled
                            }
                        )
                    )
                }
            }

            // Visual usage scenarios (editorial full-bleed studio cards)
            HStack {
                Text(L10n.tr("常用玩法"))
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(SettingsCanvasPalette.muted(scheme))
                Spacer()
                Button {
                    onTestShutter()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "play.circle.fill")
                            .font(.system(size: 12.5))
                        Text(L10n.tr("试演一次收纸效果"))
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundStyle(Paper.vermilion)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 2)
            .padding(.top, 2)

            HStack(spacing: 16) {
                Button { walkthroughIndex = 0 } label: {
                    scenarioCard(
                        title: L10n.tr("拖成桌面便利贴"),
                        subtitle: L10n.tr("核对截图或账号密码时拖到桌面置顶，原地 OCR 识字，用完一键焚毁。"),
                        stageGradient: scheme == .dark
                            ? [Color(red: 0.28, green: 0.16, blue: 0.14), Color(red: 0.16, green: 0.13, blue: 0.14)]
                            : [Color(red: 0.99, green: 0.87, blue: 0.81), Color(red: 0.98, green: 0.93, blue: 0.88)]
                    ) {
                        StickyBurnMiniPreview(autoBurn: settings.stickyAutoBurnOnCopy, showStatusHeader: false)
                            .padding(.horizontal, 18)
                            .shadow(color: Color.black.opacity(scheme == .dark ? 0.35 : 0.10), radius: 12, y: 5)
                    }
                }
                .buttonStyle(.plain)

                Button { walkthroughIndex = 1 } label: {
                    scenarioCard(
                        title: L10n.tr("发图前顺手标两笔"),
                        subtitle: L10n.tr("不打断默认截图流，悬停卡片点红笔即可框选、打码、拖移无底文字。"),
                        stageGradient: scheme == .dark
                            ? [Color(red: 0.15, green: 0.18, blue: 0.24), Color(red: 0.12, green: 0.13, blue: 0.16)]
                            : [Color(red: 0.84, green: 0.90, blue: 0.97), Color(red: 0.92, green: 0.94, blue: 0.98)]
                    ) {
                        DarkroomAnnotatorMiniPreview(watchEnabled: settings.watchScreenshots, showStatusHeader: false)
                            .padding(.horizontal, 18)
                            .shadow(color: Color.black.opacity(scheme == .dark ? 0.40 : 0.14), radius: 12, y: 5)
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 18)
    }

    private func statColumn(title: String, value: String) -> some View {
        VStack(spacing: 5) {
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(SettingsCanvasPalette.ink(scheme).opacity(scheme == .dark ? 0.62 : 0.56))
            Text(value)
                .font(.system(size: 20, weight: .bold))
                .tracking(-0.4)
                .foregroundStyle(SettingsCanvasPalette.ink(scheme))
        }
        .frame(maxWidth: .infinity)
    }

    private func homeKeycapPill(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(SettingsCanvasPalette.ink(scheme).opacity(0.88))
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(scheme == .dark ? Color.white.opacity(0.08) : Color.white)
                    .shadow(color: Color.black.opacity(scheme == .dark ? 0.25 : 0.06), radius: 2, y: 1)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(SettingsCanvasPalette.hairline(scheme).opacity(1.2), lineWidth: 0.9)
            )
            .fixedSize()
    }

    private func quickActionCard(title: String, subtitle: String, pills: [String], action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(title)
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(SettingsCanvasPalette.ink(scheme))
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(SettingsCanvasPalette.muted(scheme))
                        .lineLimit(1)
                }
                Spacer(minLength: 18)
                HStack(spacing: 7) {
                    ForEach(pills, id: \.self) { p in
                        homeKeycapPill(p)
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, minHeight: 122, alignment: .topLeading)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(SettingsCanvasPalette.island(scheme).opacity(scheme == .dark ? 0.94 : 0.96))
                    .shadow(color: SettingsCanvasPalette.cardShadow(scheme).opacity(1.35), radius: 14, y: 5)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(SettingsCanvasPalette.hairline(scheme), lineWidth: 0.8)
            )
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func scenarioCard<Art: View>(
        title: String,
        subtitle: String,
        stageGradient: [Color],
        @ViewBuilder art: () -> Art
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            // Full-bleed studio-gradient visual showcase header
            ZStack {
                LinearGradient(
                    colors: stageGradient,
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                RadialGradient(
                    colors: [Color.white.opacity(scheme == .dark ? 0.08 : 0.45), Color.clear],
                    center: .topTrailing,
                    startRadius: 8,
                    endRadius: 180
                )
                art()
                    .frame(maxWidth: .infinity)
            }
            .frame(height: 134)
            .clipped()

            VStack(alignment: .leading, spacing: 5) {
                Text(title)
                    .font(.system(size: 14.5, weight: .bold))
                    .foregroundStyle(SettingsCanvasPalette.ink(scheme))
                Text(subtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(SettingsCanvasPalette.muted(scheme))
                    .lineSpacing(2.5)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(SettingsCanvasPalette.island(scheme))
                .shadow(color: SettingsCanvasPalette.cardShadow(scheme).opacity(1.3), radius: 14, y: 4)
        )
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(SettingsCanvasPalette.hairline(scheme), lineWidth: 0.8)
        )
    }
}

// MARK: - Interactive Home Scenario Walkthrough Sheet

struct PolaScenarioWalkthroughSheet: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var settings: PolaSettings
    let onDismiss: () -> Void
    let onTryNow: () -> Void
    @State private var index: Int

    init(initialIndex: Int, settings: PolaSettings, onDismiss: @escaping () -> Void, onTryNow: @escaping () -> Void) {
        self._index = State(initialValue: min(max(initialIndex, 0), 2))
        self.settings = settings
        self.onDismiss = onDismiss
        self.onTryNow = onTryNow
    }

    private struct ScenarioSlide {
        let title: String
        let lead: String
        let bullets: [String]
        let gradient: [Color]
    }

    private var slides: [ScenarioSlide] {
        [
            ScenarioSlide(
                title: L10n.tr("拖成桌面便利贴"),
                lead: L10n.tr("把暗盒里的任意文字或截图直接拖到桌面松手，立刻变成置顶参考贴。"),
                bullets: [
                    L10n.tr("多行账号密码可逐行点选复制，自动划掉已用行"),
                    L10n.tr("开启「复制即焚」后，复制完自动火焰消散不留痕"),
                    L10n.tr("图片便利贴支持原地 OCR 识字与拉伸自适应放大")
                ],
                gradient: scheme == .dark
                    ? [Color(red: 0.28, green: 0.16, blue: 0.14), Color(red: 0.14, green: 0.12, blue: 0.14)]
                    : [Color(red: 0.99, green: 0.86, blue: 0.80), Color(red: 0.97, green: 0.92, blue: 0.88)]
            ),
            ScenarioSlide(
                title: L10n.tr("发图前顺手标两笔"),
                lead: L10n.tr("不打断系统默认截图流，悬停卡片点红笔立刻进入暗房轻标注。"),
                bullets: [
                    L10n.tr("支持长方形、正方形、椭圆、正圆、45° 箭头与直线"),
                    L10n.tr("棋盘马赛克一键打码，无底文字支持拖移与缩放"),
                    L10n.tr("完成自动按原分辨率写入剪贴板，原图照样保留")
                ],
                gradient: scheme == .dark
                    ? [Color(red: 0.14, green: 0.18, blue: 0.25), Color(red: 0.11, green: 0.12, blue: 0.16)]
                    : [Color(red: 0.83, green: 0.90, blue: 0.98), Color(red: 0.92, green: 0.95, blue: 0.99)]
            ),
            ScenarioSlide(
                title: L10n.tr("左图右炸 · 实时 OCR 分词"),
                lead: L10n.tr("点击图片「框选文字」，原图与分词炸词同步出现，一眼对照复制。"),
                bullets: [
                    L10n.tr("按原图段落空行、缩进与 ↵ 换行符精准对应排版"),
                    L10n.tr("涂抹滑选任意中英文词块，悬停行同步高亮原图位置"),
                    L10n.tr("全离线本地识别，截图隐私绝不上传任何服务器")
                ],
                gradient: scheme == .dark
                    ? [Color(red: 0.15, green: 0.22, blue: 0.20), Color(red: 0.11, green: 0.14, blue: 0.15)]
                    : [Color(red: 0.84, green: 0.95, blue: 0.91), Color(red: 0.93, green: 0.97, blue: 0.96)]
            ),
        ]
    }

    var body: some View {
        let slide = slides[index]
        HStack(spacing: 0) {
            // Left: studio visual preview stage
            ZStack(alignment: .topLeading) {
                LinearGradient(colors: slide.gradient, startPoint: .topLeading, endPoint: .bottomTrailing)
                RadialGradient(
                    colors: [Color.white.opacity(scheme == .dark ? 0.08 : 0.45), .clear],
                    center: .topTrailing,
                    startRadius: 10,
                    endRadius: 240
                )
                VStack {
                    Spacer()
                    if index == 0 {
                        StickyBurnMiniPreview(autoBurn: settings.stickyAutoBurnOnCopy, showStatusHeader: false)
                            .padding(.horizontal, 28)
                            .shadow(color: .black.opacity(0.14), radius: 18, y: 8)
                    } else if index == 1 {
                        DarkroomAnnotatorMiniPreview(watchEnabled: settings.watchScreenshots, showStatusHeader: false)
                            .padding(.horizontal, 28)
                            .shadow(color: .black.opacity(0.18), radius: 18, y: 8)
                    } else {
                        SecretShieldMiniPreview(settings: settings)
                            .padding(.horizontal, 24)
                            .shadow(color: .black.opacity(0.14), radius: 16, y: 6)
                    }
                    Spacer()
                }
                Button(action: onDismiss) {
                    Circle()
                        .fill(Color(red: 0.96, green: 0.37, blue: 0.34))
                        .frame(width: 13, height: 13)
                        .padding(14)
                }
                .buttonStyle(.plain)
                .help(L10n.tr("关闭演示"))
            }
            .frame(width: 390)

            // Right: clean editorial copy + jet-black capsule nav buttons
            VStack(alignment: .leading, spacing: 14) {
                Text(L10n.fmt("常用玩法 %@/%@", String(describing: index + 1), String(describing: slides.count)))
                    .font(.system(size: 11.5, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(SettingsCanvasPalette.muted(scheme))
                Text(slide.title)
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(SettingsCanvasPalette.ink(scheme))
                Text(slide.lead)
                    .font(.system(size: 13))
                    .foregroundStyle(SettingsCanvasPalette.muted(scheme))
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)

                VStack(alignment: .leading, spacing: 8) {
                    ForEach(slide.bullets, id: \.self) { bullet in
                        HStack(alignment: .top, spacing: 7) {
                            Text("·")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(Paper.vermilion)
                            Text(bullet)
                                .font(.system(size: 12.5))
                                .foregroundStyle(SettingsCanvasPalette.ink(scheme).opacity(0.84))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(.top, 4)

                Spacer()

                HStack(spacing: 10) {
                    if index > 0 {
                        PolaCapsuleButton(title: L10n.tr("上一个"), style: .subtle, fullWidth: true) {
                            withAnimation(PolaMotion.controlAnimation()) { index -= 1 }
                        }
                    }
                    if index < slides.count - 1 {
                        PolaCapsuleButton(title: L10n.tr("下一个"), style: .primary, fullWidth: true) {
                            withAnimation(PolaMotion.controlAnimation()) { index += 1 }
                        }
                    } else {
                        PolaCapsuleButton(title: L10n.tr("试演收片"), style: .primary, fullWidth: true) {
                            onTryNow()
                        }
                    }
                }
            }
            .padding(28)
            .frame(width: 310)
            .background(SettingsCanvasPalette.island(scheme))
        }
        .frame(width: 700, height: 420)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

// MARK: - 2. Flagship Skills / Capabilities Tab (能力图鉴)

struct SettingsSkillsTab: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @ObservedObject var settings: PolaSettings
    /// Default all previews collapsed so all 5 capabilities fit cleanly in a single airy screen; click any card to expand.
    @State private var expandedIDs: Set<String> = []

    private static let allSkillIDs: Set<String> = ["sticky", "screenshot", "secret", "arrival", "markdown"]
    private var anyExpanded: Bool { !expandedIDs.isEmpty }

    private var arrivalMasterBinding: Binding<Bool> {
        Binding(
            get: { settings.flashOnLocalText || settings.flashOnLocalImage || settings.flashOnRemoteArrival },
            set: { enabled in
                settings.flashOnLocalText = enabled
                settings.flashOnLocalImage = enabled
                settings.flashOnRemoteArrival = enabled
            }
        )
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            pageContent
        }
        .background(SettingsCanvasPalette.canvas(scheme))
    }

    var pageContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .bottom) {
                PolaSettingsPageHeader(
                    title: L10n.tr("能力"),
                    subtitle: L10n.tr("按需开启每一项玩法，点任意卡片的「展开详情」可看实时预览与细项")
                )
                Spacer(minLength: 8)
                PolaCapsuleButton(
                    title: anyExpanded ? L10n.tr("全部收起") : L10n.tr("展开全部预览"),
                    symbol: anyExpanded ? "chevron.up" : "chevron.down",
                    style: .subtle
                ) {
                    withAnimation(PolaMotion.controlAnimation(systemReduceMotion: systemReduceMotion)) {
                        if anyExpanded {
                            expandedIDs.removeAll()
                        } else {
                            expandedIDs = Self.allSkillIDs
                        }
                    }
                }
            }

            // Skill 1: Sticky Note & Auto-Burn
            skillCard(
                id: "sticky",
                title: L10n.tr("桌面便利贴 · 复制后自动阅后即焚"),
                description: settings.effectiveStickyBurnAnimation
                    ? L10n.tr("拖出卡片变成置顶便利贴；开启后复制完自动火焰焚毁，关闭则继续留在桌面。")
                    : L10n.tr("拖出卡片变成置顶便利贴；开启后复制完自动极简收起（已关闭火焰动效），关闭则留在桌面。"),
                tags: [L10n.tr("逐行复制"), L10n.tr("分词炸词"), settings.effectiveStickyBurnAnimation ? L10n.tr("火焰焚毁") : L10n.tr("极简收起")],
                liveBadge: settings.stickyAutoBurnOnCopy
                    ? (settings.effectiveStickyBurnAnimation ? L10n.tr("复制即焚") : L10n.tr("复制即收"))
                    : (settings.effectiveStickyBurnAnimation ? L10n.tr("手动焚毁") : L10n.tr("手动关闭")),
                isOn: $settings.stickyAutoBurnOnCopy
            ) {
                VStack(alignment: .leading, spacing: 12) {
                    StickyBurnMiniPreview(autoBurn: settings.stickyAutoBurnOnCopy)
                        .padding(10)
                        .background(
                            RoundedRectangle(cornerRadius: PolaRadii.control, style: .continuous)
                                .fill(SettingsCanvasPalette.subtleSurface(scheme))
                        )
                    PolaSettingsDivider()
                    PolaSettingsRow(
                        title: L10n.tr("销毁时播放火焰燃烧动效"),
                        subtitle: L10n.tr("关闭后仍保留自动或手动清理能力，视觉改为 0.15s 极简淡出消失")
                    ) {
                        PolaMinimalSwitch(isOn: $settings.stickyBurnAnimationEnabled)
                    }
                    .disabled(settings.reduceAllMotion)
                    .opacity(settings.reduceAllMotion ? 0.5 : 1.0)
                }
            }

            // Skill 2: Screenshot Ingest + OCR & Darkroom Annotator
            skillCard(
                id: "screenshot",
                title: L10n.tr("自动收集新截图 · OCR 炸词与暗房标注"),
                description: L10n.tr("系统截屏自动收入暗盒；支持左图右炸实时分词、圆/方红框、箭头、直线与棋盘打码。"),
                tags: [L10n.tr("自动收集"), L10n.tr("OCR 左图右炸"), L10n.tr("圆/方框选"), L10n.tr("棋盘打码")],
                liveBadge: settings.watchScreenshots ? L10n.tr("秒入暗盒") : L10n.tr("仅手动截屏"),
                isOn: $settings.watchScreenshots
            ) {
                DarkroomAnnotatorMiniPreview(watchEnabled: settings.watchScreenshots)
                    .padding(10)
                    .background(
                        RoundedRectangle(cornerRadius: PolaRadii.control, style: .continuous)
                            .fill(SettingsCanvasPalette.subtleSurface(scheme))
                    )
            }

            // Skill 3: Password & Secret Shield (with inline reveal duration when expanded)
            skillCard(
                id: "secret",
                title: L10n.tr("密码与密钥防窥盾"),
                description: L10n.tr("自动识别密码与 API Key 并打码遮挡，按住 ⌥ 限时显影。"),
                tags: [L10n.tr("自动遮挡"), L10n.tr("限时显影"), L10n.tr("录屏隐身")],
                liveBadge: settings.maskSecrets ? L10n.tr("自动打码") : L10n.tr("明文直显"),
                isOn: $settings.maskSecrets
            ) {
                VStack(alignment: .leading, spacing: 12) {
                    SecretShieldMiniPreview(settings: settings)
                    PolaSettingsDivider()
                    VStack(alignment: .leading, spacing: 6) {
                        PolaSettingsRow(title: L10n.tr("显影后保持时间")) {
                            PolaSegmentedPillTabs(
                                selection: Binding(
                                    get: { SecretRevealDuration(rawValue: settings.secretRevealSeconds) ?? SecretRevealDuration.allCases.first! },
                                    set: { settings.secretRevealSeconds = $0.rawValue }
                                ),
                                options: SecretRevealDuration.allCases,
                                title: \.label,
                                compact: true
                            )
                        }
                        Text(L10n.tr("按住 ⌥ 显影密文；选「永久」后再次按住 ⌥ 可手动隐藏，关闭抽屉时始终恢复封存。"))
                            .font(.system(size: 11))
                            .foregroundStyle(SettingsCanvasPalette.muted(scheme))
                    }
                }
            }

            // Skill 4: New Content Arrival Notifications (moved from Privacy into Capabilities!)
            skillCard(
                id: "arrival",
                title: L10n.tr("新内容到达提示"),
                description: L10n.tr("复制文字、截图或收到跨设备内容时，在屏幕顶边轻闪或弹出极简胶囊提示。"),
                tags: [L10n.tr("复制反馈"), L10n.tr("截图入盒"), L10n.tr("跨端到达")],
                liveBadge: arrivalMasterBinding.wrappedValue ? L10n.tr("已开启") : L10n.tr("静音无打扰"),
                isOn: arrivalMasterBinding
            ) {
                VStack(alignment: .leading, spacing: 10) {
                    PolaCheckboxRow(title: L10n.tr("本机复制文字时提示"), isOn: $settings.flashOnLocalText)
                    PolaCheckboxRow(title: L10n.tr("本机截图或复制图片时提示"), isOn: $settings.flashOnLocalImage)
                    PolaCheckboxRow(title: L10n.tr("远端设备内容到达时提示"), isOn: $settings.flashOnRemoteArrival)
                    PolaSettingsDivider()
                    PolaCheckboxRow(
                        title: L10n.tr("提示胶囊中显示明文验证码"),
                        subtitle: L10n.tr("收到 4–8 位短信验证码时直接显示数字方便抄写"),
                        isOn: $settings.showPlaintextOTPInToast
                    )
                    PolaSettingsDivider()
                    PolaSettingsRow(title: L10n.tr("提示显示在")) {
                        PolaSelectMenu(
                            selection: $settings.feedbackScreenScope,
                            options: FeedbackScreenScope.allCases,
                            label: L10n.tr("提示显示在"),
                            title: \.label,
                            minWidth: 200
                        )
                    }
                }
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: PolaRadii.control, style: .continuous)
                        .fill(SettingsCanvasPalette.subtleSurface(scheme))
                )
            }

            // Skill 5: Markdown Strip
            skillCard(
                id: "markdown",
                title: L10n.tr("Markdown 自动去格式"),
                description: L10n.tr("复制带星号、井号和反引号的文本时，粘贴出去自动变成干净纯文本。"),
                tags: [L10n.tr("纯文本粘贴"), L10n.tr("聊天无乱码")],
                liveBadge: settings.stripMarkdownOnDefaultCopy ? L10n.tr("自动剥离") : L10n.tr("保留原符号"),
                isOn: $settings.stripMarkdownOnDefaultCopy
            ) {
                MarkdownStripMiniPreview(enabled: settings.stripMarkdownOnDefaultCopy)
            }
        }
        .padding(.horizontal, 32)
        .padding(.top, 38)
        .padding(.bottom, 28)
    }

    private func skillCard<Preview: View>(
        id: String,
        title: String,
        description: String,
        tags: [String],
        liveBadge: String,
        isOn: Binding<Bool>,
        @ViewBuilder preview: () -> Preview
    ) -> some View {
        let hasPreview = Preview.self != EmptyView.self
        let isExpanded = expandedIDs.contains(id)
        let expandedPreview: Preview? = (hasPreview && isExpanded) ? preview() : nil
        let toggleExpanded: () -> Void = {
            withAnimation(PolaMotion.controlAnimation(systemReduceMotion: systemReduceMotion)) {
                if isExpanded {
                    expandedIDs.remove(id)
                } else {
                    expandedIDs.insert(id)
                }
            }
        }
        let headerBody = VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 7) {
                Text(title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(SettingsCanvasPalette.ink(scheme))
                Text(liveBadge)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(isOn.wrappedValue ? Paper.vermilion : SettingsCanvasPalette.muted(scheme))
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2)
                    .background(
                        Capsule().fill(isOn.wrappedValue ? Paper.vermilion.opacity(0.10) : SettingsCanvasPalette.tagFill(scheme))
                    )
            }
            Text(description)
                .font(.system(size: 11.5))
                .foregroundStyle(SettingsCanvasPalette.muted(scheme))
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
            if hasPreview {
                HStack(spacing: 4) {
                    Text(isExpanded ? L10n.tr("收起详情") : L10n.tr("展开详情"))
                        .fixedSize()
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8.5, weight: .semibold))
                        .rotationEffect(.degrees(isExpanded ? 180 : 0))
                        .animation(PolaMotion.controlAnimation(systemReduceMotion: systemReduceMotion), value: isExpanded)
                }
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(SettingsCanvasPalette.muted(scheme))
                .padding(.horizontal, 9)
                .padding(.vertical, 3.5)
                .background(Capsule().fill(SettingsCanvasPalette.tagFill(scheme)))
                .padding(.top, 3)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())

        return PolaSettingsIsland {
            // Lock header layout/controls against accordion height animation so switches & buttons never jump or jitter
            HStack(alignment: .top, spacing: 14) {
                if hasPreview {
                    Button(action: toggleExpanded) {
                        headerBody
                    }
                    .buttonStyle(.plain)
                } else {
                    headerBody
                }
                Spacer(minLength: 4)
                PolaMinimalSwitch(isOn: isOn)
                    .padding(.top, 2)
            }
            .transaction { $0.animation = nil }

            if let expandedPreview {
                VStack(alignment: .leading, spacing: 10) {
                    if !tags.isEmpty {
                        HStack(spacing: 6) {
                            ForEach(tags, id: \.self) { tag in
                                PolaSettingsSceneTag(text: tag)
                            }
                        }
                    }
                    expandedPreview
                }
                .transition(.identity)
            }
        }
        .clipped()
    }
}

/// Visual 4-card selector for `PhotoPaperStyle` (徕卡画廊白 / 暗房胶片黑 / 复古拍立得 / 柔彩相纸).
struct PhotoPaperStyleVisualPicker: View {
    @ObservedObject var settings: PolaSettings

    var body: some View {
        HStack(spacing: 8) {
            ForEach(PhotoPaperStyle.allCases) { style in
                PolaVisualChoiceCard(
                    title: style.title,
                    subtitle: style.subtitle,
                    selected: settings.photoPaperStyle == style,
                    action: {
                        settings.photoPaperStyle = style
                    }
                ) {
                    PhotoPaperStyleMiniPrint(style: style)
                }
            }
        }
    }
}

private struct PhotoPaperStyleMiniPrint: View {
    @Environment(\.colorScheme) private var scheme
    let style: PhotoPaperStyle

    private var isDarkPaper: Bool { style == .darkroomFilm }

    var body: some View {
        ZStack {
            // Gallery display mat backdrop
            RoundedRectangle(cornerRadius: PolaRadii.visualChoicePreview, style: .continuous)
                .fill(
                    scheme == .dark
                        ? Color(red: 0.14, green: 0.145, blue: 0.165)
                        : Color(red: 0.915, green: 0.922, blue: 0.942)
                )

            // Miniature framed photo print
            ZStack(alignment: .top) {
                paperFill
                if isDarkPaper {
                    HStack(spacing: 3) {
                        ForEach(0..<8, id: \.self) { _ in
                            RoundedRectangle(cornerRadius: 0.5)
                                .fill(Color.white.opacity(0.18))
                                .frame(width: 3.5, height: 1.8)
                        }
                    }
                    .padding(.top, 1.5)
                }

                VStack(spacing: 0) {
                    // Miniature scenic seascape inside aperture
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
                        // Distant cliff silhouette + surf highlight
                        Path { p in
                            p.move(to: CGPoint(x: 0, y: 24))
                            p.addLine(to: CGPoint(x: 16, y: 20))
                            p.addLine(to: CGPoint(x: 28, y: 23))
                            p.addLine(to: CGPoint(x: 28, y: 26))
                            p.addLine(to: CGPoint(x: 0, y: 26))
                            p.closeSubpath()
                        }
                        .fill(Color(red: 0.22, green: 0.28, blue: 0.34).opacity(0.65))
                        Rectangle()
                            .fill(Color.white.opacity(0.55))
                            .frame(height: 1.2)
                            .padding(.bottom, 6)
                    }
                    .frame(width: 48, height: 34)
                    .clipped()
                    .overlay(
                        Rectangle().strokeBorder(
                            isDarkPaper ? Color.white.opacity(0.12) : Color.black.opacity(0.08),
                            lineWidth: 0.5
                        )
                    )
                    .padding(.top, isDarkPaper ? 4.5 : 3.5)

                    // Miniature Leica red-dot + divider chin
                    HStack(spacing: 2.5) {
                        VStack(alignment: .leading, spacing: 1) {
                            RoundedRectangle(cornerRadius: 0.5)
                                .fill(isDarkPaper ? Color.white.opacity(0.85) : Color.black.opacity(0.72))
                                .frame(width: 14, height: 1.8)
                            RoundedRectangle(cornerRadius: 0.5)
                                .fill(isDarkPaper ? Color.white.opacity(0.35) : Color.black.opacity(0.28))
                                .frame(width: 10, height: 1.2)
                        }
                        Spacer(minLength: 1)
                        Circle()
                            .fill(Paper.vermilion)
                            .frame(width: 4.5, height: 4.5)
                        Rectangle()
                            .fill(isDarkPaper ? Color.white.opacity(0.22) : Color.black.opacity(0.18))
                            .frame(width: 0.5, height: 5.5)
                        VStack(alignment: .leading, spacing: 1) {
                            RoundedRectangle(cornerRadius: 0.5)
                                .fill(isDarkPaper ? Color(red: 0.87, green: 0.72, blue: 0.42) : Color.black.opacity(0.62))
                                .frame(width: 11, height: 1.5)
                            RoundedRectangle(cornerRadius: 0.5)
                                .fill(isDarkPaper ? Color.white.opacity(0.30) : Color.black.opacity(0.26))
                                .frame(width: 8, height: 1.1)
                        }
                    }
                    .padding(.horizontal, 3.5)
                    .frame(height: 13)
                }
            }
            .frame(width: 55, height: 52)
            .clipShape(RoundedRectangle(cornerRadius: 1.8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 1.8, style: .continuous)
                    .strokeBorder(
                        isDarkPaper ? Color.white.opacity(0.18) : Color.black.opacity(0.12),
                        lineWidth: 0.5
                    )
            )
            .shadow(color: .black.opacity(scheme == .dark ? 0.45 : 0.16), radius: 3, y: 1.5)
        }
        .frame(height: 62)
    }

    @ViewBuilder
    private var paperFill: some View {
        switch style {
        case .leicaWhite:
            Color.white
        case .darkroomFilm:
            LinearGradient(
                colors: [Color(red: 0.14, green: 0.145, blue: 0.16), Color(red: 0.08, green: 0.085, blue: 0.095)],
                startPoint: .top, endPoint: .bottom
            )
        case .vintagePolaroid:
            LinearGradient(
                colors: [Color(red: 0.984, green: 0.973, blue: 0.945), Color(red: 0.945, green: 0.929, blue: 0.894)],
                startPoint: .top, endPoint: .bottom
            )
        case .pastelDream:
            LinearGradient(
                colors: [
                    Color(red: 0.988, green: 0.925, blue: 0.949),
                    Color(red: 0.988, green: 0.969, blue: 0.922),
                    Color(red: 0.902, green: 0.953, blue: 0.992)
                ],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
        }
    }
}

// MARK: - Unified Motion Master & Per-Channel Visual Controls

struct MotionVisualChannelsSection: View {
    @ObservedObject var settings: PolaSettings
    var onChanged: () -> Void = {}
    @Environment(\.colorScheme) private var scheme

    private var arrivalGlowMasterBinding: Binding<Bool> {
        Binding(
            get: { settings.flashOnLocalText || settings.flashOnLocalImage || settings.flashOnRemoteArrival },
            set: { enabled in
                settings.flashOnLocalText = enabled
                settings.flashOnLocalImage = enabled
                settings.flashOnRemoteArrival = enabled
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            masterSwitchIsland
            perChannelIsland
        }
    }

    private var masterSwitchIsland: some View {
        VStack(alignment: .leading, spacing: 8) {
            PolaSettingsSectionLabel(title: L10n.tr("动效总控"))
            PolaSettingsIsland {
                PolaSettingsRow(
                    title: L10n.tr("关闭全部视觉动效（极简模式）"),
                    subtitle: L10n.tr("一键关闭拍照收片、便利贴火焰燃烧、相纸显影与顶边流光，仅保留核心功能与瞬时切换")
                ) {
                    PolaMinimalSwitch(isOn: $settings.reduceAllMotion)
                }
            }
        }
    }

    private var perChannelIsland: some View {
        VStack(alignment: .leading, spacing: 8) {
            PolaSettingsSectionLabel(title: L10n.tr("分项视觉动效"))
            PolaSettingsIsland {
                VStack(alignment: .leading, spacing: 14) {
                    if settings.reduceAllMotion {
                        reducedMotionBanner
                    }
                    channelControlsStack
                        .disabled(settings.reduceAllMotion)
                        .opacity(settings.reduceAllMotion ? 0.45 : 1.0)
                }
            }
        }
    }

    private var reducedMotionBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "sparkles.slash")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(SettingsCanvasPalette.muted(scheme))
            Text(L10n.tr("已开启全局「极简模式」，下方所有视觉动画均已静默暂停；关闭上方总控即可单独开启任意动效。"))
                .font(.system(size: 11.5))
                .foregroundStyle(SettingsCanvasPalette.muted(scheme))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: PolaRadii.control, style: .continuous)
                .fill(SettingsCanvasPalette.subtleSurface(scheme))
        )
    }

    private var channelControlsStack: some View {
        VStack(alignment: .leading, spacing: 14) {
            ScreenshotAnimationVisualSection(settings: settings)
            PolaSettingsDivider()
            individualSwitchRows
            topGlowStyleSubsection
        }
    }

    private var individualSwitchRows: some View {
        VStack(alignment: .leading, spacing: 14) {
            PolaSettingsRow(
                title: L10n.tr("桌面便利贴火焰燃烧动效"),
                subtitle: L10n.tr("关闭后保留「阅后即焚」与手动关闭，改为干净的 0.15s 极简淡出，不冒火飘灰")
            ) {
                PolaMinimalSwitch(isOn: $settings.stickyBurnAnimationEnabled)
            }
            PolaSettingsDivider()
            PolaSettingsRow(
                title: L10n.tr("拍立得显影与镜头微动效"),
                subtitle: L10n.tr("控制新卡片 0.38s 相纸显影、暗盒闪光灯脉冲、6 叶光圈旋转闭合与卡片入场弹性")
            ) {
                PolaMinimalSwitch(isOn: $settings.trayMicroAnimationsEnabled)
            }
            PolaSettingsDivider()
            PolaSettingsRow(
                title: L10n.tr("新内容到达顶边流光提示"),
                subtitle: L10n.tr("复制文字、截图或收到跨设备内容时在屏幕顶边轻闪反馈")
            ) {
                PolaMinimalSwitch(isOn: arrivalGlowMasterBinding)
            }
        }
    }

    @ViewBuilder
    private var topGlowStyleSubsection: some View {
        if settings.placement == .top && arrivalGlowMasterBinding.wrappedValue {
            PolaSettingsDivider()
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(L10n.tr("顶边提示样式"))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(SettingsCanvasPalette.ink(scheme))
                    Spacer()
                    Text(L10n.tr("截图或复制入盒时的顶边反馈形态"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(SettingsCanvasPalette.muted(scheme))
                }
                TopGlowVisualPicker(settings: settings, onChanged: onChanged)
            }
        }
        if settings.advancedSettingsMode {
            PolaSettingsDivider()
            FeedbackModePicker(settings: settings)
        }
    }
}

// MARK: - Screenshot Eject Animation Visual Picker (Toggle + 2 Illustrated Cards)

/// Master toggle + 2-card visual selector (`灵动岛收片` / `快门拍照动效`) + live preview button.
/// Shared by 外观样式 and 声音动效 so users can find and preview it immediately.
struct ScreenshotAnimationVisualSection: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var settings: PolaSettings
    @State private var lastActiveStyle: ScreenshotAnimationStyle = .dynamicIsland

    private var isEnabled: Bool {
        settings.screenshotAnimationStyle != .off
    }

    private var enabledBinding: Binding<Bool> {
        Binding(
            get: { settings.screenshotAnimationStyle != .off },
            set: { turnOn in
                withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                    if turnOn {
                        settings.screenshotAnimationStyle = lastActiveStyle == .off ? .dynamicIsland : lastActiveStyle
                    } else {
                        if settings.screenshotAnimationStyle != .off {
                            lastActiveStyle = settings.screenshotAnimationStyle
                        }
                        settings.screenshotAnimationStyle = .off
                    }
                }
            }
        )
    }

    private var activeSubtitle: String {
        switch settings.screenshotAnimationStyle {
        case .dynamicIsland:
            return L10n.tr("克制默认：仅在刘海/顶栏展示拍立得小图与朱红快门点（新安装首次截屏会自动体验一次幽灵快门）")
        case .ghostLens:
            return L10n.tr("沉浸仪式：幽灵机身闪光 → 底部 3D 吐片 → 缩小划弧收进刘海")
        case .off:
            return L10n.tr("已关闭，截图静默收纳进暗盒（打开开关即可选择灵动岛或快门拍照动效）")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2.5) {
                    Text(L10n.tr("截屏出片动效"))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(SettingsCanvasPalette.ink(scheme))
                    Text(activeSubtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(SettingsCanvasPalette.muted(scheme))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                if isEnabled {
                    PolaSettingsActionButton(
                        title: L10n.tr("试看"),
                        symbol: "camera.aperture",
                        action: {
                            NotificationCenter.default.post(name: .polaPreviewScreenshotAnimation, object: nil)
                        }
                    )
                }
                PolaMinimalSwitch(isOn: enabledBinding)
            }

            if isEnabled {
                HStack(spacing: 10) {
                    PolaVisualChoiceCard(
                        title: L10n.tr("灵动岛收片"),
                        subtitle: L10n.tr("克制推荐 · 仅显拍立得小图与小红点，轻巧不打扰"),
                        selected: settings.screenshotAnimationStyle == .dynamicIsland,
                        action: {
                            withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                                lastActiveStyle = .dynamicIsland
                                settings.screenshotAnimationStyle = .dynamicIsland
                            }
                        }
                    ) {
                        ScreenshotDynamicIslandMiniPreview()
                    }

                    PolaVisualChoiceCard(
                        title: L10n.tr("快门拍照动效"),
                        subtitle: L10n.tr("幽灵机身闪光吐片，缩小划弧直飞顶部刘海收片"),
                        selected: settings.screenshotAnimationStyle == .ghostLens,
                        action: {
                            withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                                lastActiveStyle = .ghostLens
                                settings.screenshotAnimationStyle = .ghostLens
                            }
                        }
                    ) {
                        ScreenshotShutterCameraMiniPreview()
                    }
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .onAppear {
            if settings.screenshotAnimationStyle != .off {
                lastActiveStyle = settings.screenshotAnimationStyle
            }
        }
        .onChange(of: settings.screenshotAnimationStyle) { _, newValue in
            if newValue != .off {
                lastActiveStyle = newValue
            }
        }
    }
}

/// Miniature Retina vector preview of the Dynamic Island screenshot intake animation.
struct ScreenshotDynamicIslandMiniPreview: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack(alignment: .top) {
            // Soft desktop monitor canvas
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: scheme == .dark
                            ? [Color(red: 0.14, green: 0.15, blue: 0.18), Color(red: 0.10, green: 0.11, blue: 0.14)]
                            : [Color(red: 0.90, green: 0.92, blue: 0.95), Color(red: 0.95, green: 0.96, blue: 0.98)],
                        startPoint: .top, endPoint: .bottom
                    )
                )

            // Subtle desktop menu bar strip
            Rectangle()
                .fill(scheme == .dark ? Color.white.opacity(0.05) : Color.white.opacity(0.62))
                .frame(height: 12)
                .clipShape(UnevenRoundedRectangle(topLeadingRadius: 10, topTrailingRadius: 10))

            // Subtle ambient intake halo under the expanded island
            Capsule()
                .fill(Paper.vermilion.opacity(scheme == .dark ? 0.24 : 0.16))
                .frame(width: 112, height: 14)
                .blur(radius: 7)
                .padding(.top, 16)

            // Expanded Dynamic Island pill docked at screen top (red dot on LEFT, Polaroid thumbnail on RIGHT)
            HStack(spacing: 14) {
                // Left wing: single signature vermilion shutter dot
                Circle()
                    .fill(Paper.vermilion)
                    .frame(width: 6.5, height: 6.5)
                    .shadow(color: Paper.vermilion.opacity(0.65), radius: 3)

                // Subtle center notch gap
                Color.clear.frame(width: 18, height: 1)

                // Incoming mini Polaroid screenshot thumbnail on the right wing (never occluded by notch)
                VStack(spacing: 0) {
                    LinearGradient(
                        colors: [
                            Color(red: 0.45, green: 0.72, blue: 0.94),
                            Color(red: 0.24, green: 0.44, blue: 0.68)
                        ],
                        startPoint: .topLeading, endPoint: .bottomTrailing
                    )
                    .frame(width: 19, height: 12)
                    .clipShape(RoundedRectangle(cornerRadius: 1.5, style: .continuous))
                    .padding(.top, 1.5)
                    Spacer(minLength: 0)
                }
                .frame(width: 22, height: 16)
                .background(Color.white)
                .clipShape(RoundedRectangle(cornerRadius: 2.5, style: .continuous))
            }
            .padding(.horizontal, 9)
            .frame(height: 24)
            .background(
                UnevenRoundedRectangle(
                    topLeadingRadius: 0,
                    bottomLeadingRadius: 10,
                    bottomTrailingRadius: 10,
                    topTrailingRadius: 0
                )
                .fill(Color(red: 0.06, green: 0.065, blue: 0.075))
                .shadow(color: .black.opacity(0.24), radius: 5, y: 2)
            )
            .padding(.top, 0)

            // Subtle intake motion arcs below the pill
            VStack(spacing: 3) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(scheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.06))
                    .frame(width: 72, height: 4)
                RoundedRectangle(cornerRadius: 2)
                    .fill(scheme == .dark ? Color.white.opacity(0.05) : Color.black.opacity(0.04))
                    .frame(width: 48, height: 4)
            }
            .padding(.top, 48)
        }
        .frame(height: 82)
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(SettingsCanvasPalette.hairline(scheme), lineWidth: 0.6)
        )
    }
}

/// Miniature Retina preview of the real Polaroid/Leica 4-beat ghost-lens eject animation (`d9e39e6`).
/// Reuses the live `PolaroidBodyEtch` chassis with the right-to-left atmospheric fade and the crisp
/// Polaroid print resting cleanly to the left of the camera shoulder.
struct ScreenshotShutterCameraMiniPreview: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack(alignment: .top) {
            // Soft studio desktop canvas
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: scheme == .dark
                            ? [Color(red: 0.14, green: 0.15, blue: 0.18), Color(red: 0.10, green: 0.11, blue: 0.14)]
                            : [Color(red: 0.90, green: 0.92, blue: 0.95), Color(red: 0.95, green: 0.96, blue: 0.98)],
                        startPoint: .top, endPoint: .bottom
                    )
                )

            // Subtle desktop menu bar strip
            Rectangle()
                .fill(scheme == .dark ? Color.white.opacity(0.05) : Color.white.opacity(0.62))
                .frame(height: 11)
                .clipShape(UnevenRoundedRectangle(topLeadingRadius: 10, topTrailingRadius: 10))

            // Real sculpted Polaroid/Leica camera chassis with right-to-left atmospheric opacity gradient
            PolaroidBodyEtch(itemCount: 0, limit: 0, flashPulse: true, showSpec: false)
                .frame(width: 420, height: 176)
                .compositingGroup()
                .mask(
                    LinearGradient(
                        stops: [
                            .init(color: .white.opacity(1.0), location: 0.0),
                            .init(color: .white.opacity(0.95), location: 0.56),
                            .init(color: .white.opacity(0.46), location: 0.78),
                            .init(color: .white.opacity(0.10), location: 0.94),
                            .init(color: .white.opacity(0.0), location: 1.0)
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                .scaleEffect(0.36)
                .frame(width: 156, height: 66)
                .offset(x: 24, y: 12)
                .opacity(0.86)

            // Top Notch / Dynamic Island receiver waiting cleanly at top center (red dot on LEFT flank, photo docks on RIGHT)
            HStack(spacing: 12) {
                Circle()
                    .fill(Paper.vermilion)
                    .frame(width: 4.5, height: 4.5)
                Color.clear.frame(width: 14, height: 1)
                Color.clear.frame(width: 12, height: 1)
            }
            .padding(.horizontal, 7)
            .frame(height: 15)
            .background(
                UnevenRoundedRectangle(
                    topLeadingRadius: 0,
                    bottomLeadingRadius: 7,
                    bottomTrailingRadius: 7,
                    topTrailingRadius: 0
                )
                .fill(Color(red: 0.07, green: 0.075, blue: 0.085))
            )

            // Subtle warm arc hint: bottom slot -> left-shoulder hero print -> curving up cleanly into RIGHT notch flank!
            GeometryReader { geo in
                let cx = geo.size.width / 2
                Path { p in
                    p.move(to: CGPoint(x: cx + 14, y: 71))
                    p.addQuadCurve(to: CGPoint(x: cx - 44, y: 49), control: CGPoint(x: cx - 14, y: 73))
                    p.addQuadCurve(to: CGPoint(x: cx + 21, y: 11), control: CGPoint(x: cx - 12, y: 16))
                }
                .stroke(
                    LinearGradient(
                        colors: [Paper.vermilion.opacity(0.36), Paper.vermilion.opacity(0.16), Paper.vermilion.opacity(0.45)],
                        startPoint: .bottom, endPoint: .top
                    ),
                    style: StrokeStyle(lineWidth: 1.3, lineCap: .round, dash: [2.5, 2.5])
                )
            }

            // Hero Polaroid print standing cleanly clear to the left of the camera's left shoulder
            VStack(spacing: 0) {
                LinearGradient(
                    colors: [
                        Color(red: 0.72, green: 0.80, blue: 0.89),
                        Color(red: 0.42, green: 0.58, blue: 0.72),
                        Color(red: 0.21, green: 0.34, blue: 0.46)
                    ],
                    startPoint: .top, endPoint: .bottom
                )
                .frame(width: 34, height: 27)
                .clipShape(RoundedRectangle(cornerRadius: 1.5, style: .continuous))
                .padding(.top, 3.5)

                Spacer(minLength: 0)

                HStack(spacing: 3) {
                    RoundedRectangle(cornerRadius: 0.5)
                        .fill(Color.black.opacity(0.45))
                        .frame(width: 12, height: 1.4)
                    Spacer()
                    Circle()
                        .fill(Paper.vermilion)
                        .frame(width: 3.5, height: 3.5)
                }
                .padding(.horizontal, 4)
                .padding(.bottom, 4)
            }
            .frame(width: 41, height: 43)
            .background(Color.white)
            .clipShape(RoundedRectangle(cornerRadius: 3.5, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                    .strokeBorder(Color.black.opacity(0.10), lineWidth: 0.5)
            )
            .shadow(color: .black.opacity(0.18), radius: 5, y: 2.5)
            .offset(x: -54, y: 24)
        }
        .frame(height: 82)
        .clipped()
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(SettingsCanvasPalette.hairline(scheme), lineWidth: 0.6)
        )
    }
}
