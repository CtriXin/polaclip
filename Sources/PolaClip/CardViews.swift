import AppKit
import ImageIO
import SwiftUI

// MARK: - Palette

enum Paper {
    /// Warm archival paper: #F9F6F0 light, #272A32 dark.
    static let light = Color(red: 0xF9 / 255, green: 0xF6 / 255, blue: 0xF0 / 255)
    static let dark = Color(red: 0x27 / 255, green: 0x2A / 255, blue: 0x32 / 255)
    static let inkLight = Color(red: 0.16, green: 0.15, blue: 0.14)
    static let inkDark = Color(red: 0.92, green: 0.90, blue: 0.87)
    static let stampRed = Color(red: 0.78, green: 0.16, blue: 0.14)
    static let lineBlue = Color(red: 0.55, green: 0.70, blue: 0.90)
    static let sepia = Color(red: 0.44, green: 0.32, blue: 0.20)
    /// The one PolaClip accent: vermilion #FF5A36, the shutter LED, the COPIED
    /// stamp and the logo's chin dash. Settings, popups, drawer pills, toggles,
    /// sliders and primary buttons all tint with it instead of system blue.
    static let accent = vermilion
    /// The AppKit twin, for NSAlert / NSButton bezels.
    static let accentNS = NSColor(srgbRed: 1.0, green: 0x5A / 255.0, blue: 0x36 / 255.0, alpha: 1)
    /// The accent as a 24-bit hex, shared with the logo, Windows and Android.
    static let accentHex: UInt32 = 0xFF5A36
    /// Shutter LED / COPIED stamp vermilion #FF5A36.
    static let vermilion = Color(.sRGB, red: 1.0, green: 0x5A / 255, blue: 0x36 / 255, opacity: 1)
    static let filmRed = Color(nsColor: .filmRed)
    static let filmAmber = Color(nsColor: .filmAmber)
    static let filmBlue = Color(nsColor: .filmBlue)
    static let ruleWarm = Color(red: 0.80, green: 0.66, blue: 0.48)

    /// The warm index paper inside a text / link photo window.
    static func indexCard(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.20, green: 0.21, blue: 0.25) : Color(red: 1.0, green: 0.992, blue: 0.965)
    }
}

/// Downsampled thumbnails, so a drawer full of 5K screenshots stays light.
@MainActor
enum Thumbnails {
    private static var cache: [URL: NSImage] = [:]

    static func image(for url: URL, maxPixel: Int = 720) -> NSImage? {
        if let hit = cache[url] { return hit }
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                     kCGImageSourceCreateThumbnailWithTransform: true,
                                     kCGImageSourceThumbnailMaxPixelSize: maxPixel]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        if cache.count > 120 { cache.removeAll() }
        cache[url] = img
        return img
    }
}

// MARK: - Platform dot

/// The 6 pt dot on the chin, coloured by the device the card came from.
/// While the card syncs it breathes softly instead of film sprockets
/// running down the border.
struct PlatformDot: View {
    let color: Color
    let syncing: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20, paused: !syncing)) { ctx in
            let breath = syncing ? 0.5 + 0.5 * sin(ctx.date.timeIntervalSinceReferenceDate * 7) : 1
            Circle()
                .fill(color.opacity(0.45 + 0.55 * breath))
                .overlay(Circle().strokeBorder(Color.black.opacity(0.12), lineWidth: 0.5))
                .frame(width: 6, height: 6)
        }
    }
}

// MARK: - The card

/// Holds a card's frame without re-rendering it, so the hover preview can
/// sit right below the hovered card.
final class FrameBox {
    var rect: CGRect = .zero
}

/// A clean archival Polaroid print (DESIGN_SPEC §3.2): true 1:1.2 chassis,
/// 7 pt paper border on top and sides, the signature 32 pt chin carrying a
/// 6 pt platform dot, the device and the time over the single vermilion chin dash,
/// a recessed photo window with a diagonal glass sheen, the vermilion
/// #FF5A36 corner that peels back on hover, and a ✓ COPIED rubber stamp.
/// No film sprockets: text, code and links read as paper, not a camera app.
struct PolaroidCardView: View {
    @ObservedObject var item: ClipItem
    @ObservedObject var model: DrawerModel
    let index: Int
    let width: CGFloat
    /// Fixed print height (the top tray's 卡片尺寸); nil sizes by content.
    var fixedHeight: CGFloat? = nil

    @Environment(\.colorScheme) private var scheme
    @ObservedObject private var settings = PolaSettings.shared
    @State private var hovering = false
    @State private var stampVisible = false
    @State private var frameBox = FrameBox()

    static let border: CGFloat = 7
    static let chinHeight: CGFloat = 32
    /// Polaroid 600 / i-Type proportions.
    static let aspect: CGFloat = 1.22
    /// The default (中) top tray print.
    static var traySize: CGSize { CardSizePreset.default.size }
    /// The vermilion corner: a flat 6 pt tab at rest, peeled to 16 pt on hover.
    static let peelRest: CGFloat = 6
    static let peelHover: CGFloat = 16

    private var paper: Color { scheme == .dark ? Paper.dark : Paper.light }
    private var ink: Color { scheme == .dark ? Paper.inkDark : Paper.inkLight }
    private var compact: Bool { width < 200 }

    /// A natural ±1.6°, alternating and slightly varied per card; straight on hover.
    private var tilt: Double {
        if hovering || model.selectedID == item.id { return 0 }
        let base = index.isMultiple(of: 2) ? -1.6 : 1.6
        let wobble = Double(abs(item.id.hashValue) % 5) / 10.0 - 0.2
        return base * (1 - abs(wobble) * 0.5)
    }
    private var effectiveSecret: Bool { item.isEffectiveSecret }
    private var isMultiSelected: Bool { model.multiSelectedIDs.contains(item.id) }
    private var revealed: Bool { model.revealedID == item.id }
    private var peel: CGFloat { hovering ? Self.peelHover : Self.peelRest }
    private var innerWidth: CGFloat { width - Self.border * 2 }

    var body: some View {
        let _ = settings.notSecretTags.count
        ZStack {
            if effectiveSecret {
                // Face down until ⌥ flips it; flips back by itself after 3 s.
                front
                    .opacity(revealed ? 1 : 0)
                    .rotation3DEffect(.degrees(revealed ? 0 : -180), axis: (x: 0, y: 1, z: 0), perspective: 0.5)
                SecretBackFace(width: width, height: frontHeight, title: item.title, tint: pinTint,
                               showNotSecret: hovering && item.canMarkNotSecret,
                               onNotSecret: { model.markNotSecret(item) })
                    .opacity(revealed ? 0 : 1)
                    .rotation3DEffect(.degrees(revealed ? 180 : 0), axis: (x: 0, y: 1, z: 0), perspective: 0.5)
            } else {
                front
            }
        }
        .animation(.spring(response: 0.42, dampingFraction: 0.8), value: revealed)
        // The vermilion corner: the paper is cut along the fold and
        // the flap lifts up-left, its ink side showing.
        .mask(PeeledCardShape(peel: peel))
        .overlay(PeelFlap(peel: peel, lifted: hovering).allowsHitTesting(false))
        .overlay(alignment: .topLeading) {
            if isMultiSelected {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(.white, Paper.accent)
                    .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                    .padding(5)
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .topTrailing) {
            if stampVisible {
                CopiedStamp(compact: compact)
                    .padding(.top, compact ? 14 : 12)
                    .padding(.trailing, compact ? 8 : 14)
                    .transition(.scale(scale: 1.7).combined(with: .opacity))
            }
        }
        .overlay {
            if model.selectedID == item.id || isMultiSelected {
                RoundedRectangle(cornerRadius: 3).strokeBorder(Paper.accent, lineWidth: isMultiSelected ? 2.4 : 2)
            }
        }
        .background(GeometryReader { g in
            let _ = { frameBox.rect = g.frame(in: .global) }()
            Color.clear
        })
        .rotationEffect(.degrees(tilt))
        .offset(y: hovering ? -5 : 0)
        // Layered shadow: a tight contact shadow plus a soft ambient one that deepens on lift.
        .shadow(color: .black.opacity(hovering ? 0.22 : 0.16), radius: 1.2, y: hovering ? 1.5 : 1)
        .shadow(color: .black.opacity(hovering ? 0.30 : 0.14), radius: hovering ? 12 : 5, y: hovering ? 9 : 3)
        .animation(.spring(response: 0.28, dampingFraction: 0.72), value: hovering)
        .animation(.spring(response: 0.28, dampingFraction: 0.72), value: model.selectedID)
        .contentShape(Rectangle())
        .onHover { inside in
            hovering = inside
            model.hover(item, inside: inside, frame: frameBox.rect)
        }
        .onTapGesture {
            let flags = NSEvent.modifierFlags
            if flags.contains(.command) {
                model.toggleMultiSelect(item, shift: false, store: ClipStore.shared)
            } else if flags.contains(.shift) && !model.multiSelectedIDs.isEmpty {
                model.toggleMultiSelect(item, shift: true, store: ClipStore.shared)
            } else {
                model.copy(item)
            }
        }
        .onDrag { model.beginDrag(item) }
        .contextMenu { CardPinMenu(item: item, model: model) }
        .onChange(of: item.copiedAt) { _, newValue in
            guard newValue != nil else { return }
            withAnimation(.spring(response: 0.22, dampingFraction: 0.5)) { stampVisible = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.3) {
                withAnimation(.easeOut(duration: 0.3)) { stampVisible = false }
            }
        }
        .help(helpText)
    }

    private var helpText: String {
        let n = index < 9 ? "⌘\(index + 1) · " : ""
        if item.isPinned {
            return n + "「\(item.title ?? "")」· 点击复制 · 拖到其他分组标签移动 · 右键重命名 / 移动 / 移出常驻"
        }
        return n + "点击复制（按住 ⇧ 连续复制）· 拖出到任意 App · 拖到分组标签收入常驻 · 向上拖到设备口定向发送"
    }

    /// The 常驻分组 colour, for pinned cards.
    private var pinTint: Color? { item.pinColorHex.map { Color(hex: $0) } }
    /// Pinned cards carry a slim title header across the photo window.
    static let headerHeight: CGFloat = 17
    private var headerInset: CGFloat { item.title == nil ? 0 : Self.headerHeight }

    /// The pinned card's readable title, across the top of the photo window.
    @ViewBuilder private var titleHeader: some View {
        if let title = item.title {
            PinTitleHeader(title: title, tint: pinTint ?? Paper.vermilion, width: innerWidth)
        }
    }

    // MARK: Chassis

    @ViewBuilder private var front: some View {
        ZStack(alignment: .topLeading) {
            paperBackground
            VStack(spacing: 0) {
                photoWindow
                    .padding(.top, Self.border)
                    .padding(.horizontal, Self.border)
                chin
                    .frame(width: innerWidth, height: Self.chinHeight)
                    .padding(.horizontal, Self.border)
            }
        }
        .frame(width: width, height: frontHeight, alignment: .topLeading)
        .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 3, style: .continuous).strokeBorder(Color.black.opacity(scheme == .dark ? 0.48 : 0.14), lineWidth: 1))
    }

    private var paperBackground: some View {
        ZStack {
            paper
            // Matte archival grain: a faint top light and a warm bottom falloff.
            LinearGradient(colors: [.white.opacity(scheme == .dark ? 0.04 : 0.45), .clear, .black.opacity(scheme == .dark ? 0.10 : 0.035)],
                           startPoint: .top, endPoint: .bottom)
        }
    }

    /// The photo window: recessed by a 1 pt inner shadow, glazed by a
    /// diagonal specular sheen, developing from sepia on fresh arrivals.
    private var photoWindow: some View {
        content
            .frame(width: innerWidth, height: contentHeight)
            .clipped()
            .developing(since: item.arrivedAt)
            .overlay(alignment: .top) { titleHeader }
            .overlay(PhotoSheen().allowsHitTesting(false))
            .overlay(RecessedInset().allowsHitTesting(false))
    }

    private var contentHeight: CGFloat {
        if let fixedHeight { return max(40, fixedHeight - Self.border - Self.chinHeight) }
        switch item.kind {
        case .image:
            let s = item.imageSize
            let ratio = s.width > 0 ? s.height / s.width : 0.75
            return innerWidth * min(max(ratio, 0.5), 1.1)
        case .text: return 74
        case .link: return 66
        case .secret: return 66
        }
    }
    private var frontHeight: CGFloat { Self.border + contentHeight + Self.chinHeight }

    @ViewBuilder private var content: some View {
        switch item.kind {
        case .image: imageBody
        case .text: textBody
        case .link: linkBody
        case .secret:
            if effectiveSecret { secretFrontBody } else { textBody }
        }
    }

    private var imageBody: some View {
        Group {
            if let url = item.imageURL, let img = Thumbnails.image(for: url) {
                Image(nsImage: img).resizable().aspectRatio(contentMode: .fill)
            } else {
                Rectangle().fill(Color.gray.opacity(0.3))
                    .overlay(Image(systemName: "photo").foregroundStyle(.secondary))
            }
        }
        .frame(width: innerWidth, height: contentHeight)
        .clipped()
        .overlay(alignment: .bottomLeading) {
            let recognizing = model.recognizingIDs.contains(item.id)
            if hovering || recognizing {
                Button {
                    model.recognizeText(item)
                } label: {
                    Label(recognizing ? "识别中…" : "识别文字", systemImage: "text.viewfinder")
                        .font(.system(size: 9.5, weight: .semibold))
                        .padding(.horizontal, 7).padding(.vertical, 3.5)
                        .background(.ultraThinMaterial, in: Capsule())
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.3), lineWidth: 0.6))
                        .foregroundStyle(.primary)
                }
                .buttonStyle(.plain)
                .disabled(recognizing)
                .padding(6)
                .help("离线识别图片中的文字并复制到剪贴板")
                .transition(.opacity)
            }
        }
    }

    /// Warm ruled index paper inside the photo window, SF Mono on the lines.
    private var textBody: some View {
        let lineGap: CGFloat = 14
        return ZStack(alignment: .topLeading) {
            Paper.indexCard(scheme)
            Canvas { ctx, size in
                var y: CGFloat = 16
                while y < size.height {
                    ctx.fill(Path(CGRect(x: 0, y: y, width: size.width, height: 0.6)), with: .color(Paper.ruleWarm.opacity(scheme == .dark ? 0.28 : 0.55)))
                    y += lineGap
                }
                // The red margin rule.
                ctx.fill(Path(CGRect(x: 9, y: 0, width: 0.7, height: size.height)), with: .color(Paper.stampRed.opacity(0.35)))
            }
            Text(item.displayText.replacingOccurrences(of: "\t", with: "  "))
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(ink)
                .lineSpacing(1.6)
                .lineLimit(max(1, Int((contentHeight - 6 - headerInset) / lineGap)))
                .padding(.leading, 13)
                .padding(.trailing, 5)
                .padding(.top, 4 + headerInset)
        }
        .frame(width: innerWidth, height: contentHeight, alignment: .topLeading)
    }

    private var linkTint: Color? {
        guard let host = item.link?.host else { return nil }
        return Color(hue: Double(abs(host.hashValue) % 360) / 360, saturation: 0.7, brightness: 0.85)
    }

    /// Clean typography on an 8% brand tint.
    private var linkBody: some View {
        let url = item.link
        let host = url?.host.map { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 } ?? ""
        let path = url.map { String($0.absoluteString.dropFirst(($0.scheme?.count ?? 0) + 3 + ($0.host?.count ?? 0))) } ?? ""
        let tint = linkTint ?? .gray
        return ZStack {
            Paper.indexCard(scheme)
            LinearGradient(colors: [tint.opacity(0.08), tint.opacity(0.03)], startPoint: .topLeading, endPoint: .bottomTrailing)
            if compact {
                VStack(alignment: .leading, spacing: 6) {
                    Favicon(host: url?.host ?? "", tint: tint, load: PolaSettings.shared.loadFavicons)
                        .frame(width: 26, height: 26)
                    Spacer(minLength: 0)
                    Text(host).font(.system(size: 15, weight: .bold, design: .rounded)).foregroundStyle(ink)
                        .lineLimit(2).minimumScaleFactor(0.7)
                    Text(path.isEmpty ? "/" : path).font(.system(size: 9, design: .monospaced)).foregroundStyle(ink.opacity(0.55))
                        .lineLimit(2)
                }
                .padding(9)
                .padding(.top, headerInset)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                HStack(spacing: 10) {
                    Favicon(host: url?.host ?? "", tint: tint, load: PolaSettings.shared.loadFavicons)
                        .frame(width: 30, height: 30)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(host).font(.system(size: 17, weight: .bold, design: .rounded)).foregroundStyle(ink).lineLimit(1)
                        Text(path).font(.system(size: 10, design: .monospaced)).foregroundStyle(ink.opacity(0.55)).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 8)
                .padding(.top, headerInset)
            }
        }
        .frame(width: innerWidth, height: contentHeight)
    }

    private var secretFrontBody: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("已翻面 · 3 秒后自动翻回", systemImage: "eye")
                .font(.system(size: 9, weight: .semibold)).foregroundStyle(Paper.vermilion)
            Text(revealed ? (item.text ?? "") : item.displayText)
                .font(.system(size: 11, design: .monospaced)).foregroundStyle(ink)
                .lineLimit(compact ? 6 : 3)
                .textSelection(.disabled)
        }
        .padding(7)
        .padding(.top, headerInset)
        .frame(width: innerWidth, height: contentHeight, alignment: .topLeading)
        .background(Paper.indexCard(scheme))
    }

    /// The thick chin: platform dot, device and time on the first line; the
    /// single vermilion chin dash and the count / shortcut on the second. The
    /// bottom-right corner stays clear for the vermilion peel.
    private var chin: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center, spacing: 4) {
                PlatformDot(color: item.sender.sourcePlatform.sprocketColor, syncing: item.syncing)
                Text(deviceLabel)
                    .font(.system(size: 9, weight: item.title == nil ? .semibold : .bold))
                    .foregroundStyle(ink.opacity(0.68))
                    .lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 3)
                Text(Self.time(item.date))
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(ink.opacity(0.62))
                    .fixedSize()
            }
            HStack(alignment: .center, spacing: 4) {
                ChinDashMark()
                Spacer(minLength: 2)
                if item.kind == .text || (item.kind == .secret && revealed), let t = item.text {
                    Text("\(t.count) 字").font(.system(size: 7.5, weight: .medium, design: .monospaced)).foregroundStyle(ink.opacity(0.38))
                } else if index < 9 {
                    Text("⌘\(index + 1)").font(.system(size: 7.5, weight: .semibold, design: .monospaced)).foregroundStyle(ink.opacity(0.34))
                }
            }
            .padding(.trailing, Self.peelRest + 4)
        }
        .padding(.top, 1)
    }

    private var deviceLabel: String {
        if let title = item.title { return title }
        if !item.isRemote { return item.sourceApp ?? "本机" }
        return PolaSettings.shared.deviceAliases[item.sender.key] ?? item.sender.name
    }

    static func time(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = Calendar.current.isDateInToday(d) ? "HH:mm" : "M/d HH:mm"
        return f.string(from: d)
    }
}

/// The chin's only mark: one short #FF5A36 vermilion dash, the same dash
/// as the logo, README, docs, Windows and Android.
struct ChinDashMark: View {
    static let size = CGSize(width: 12, height: 2)
    var body: some View {
        Capsule()
            .fill(Paper.vermilion)
            .frame(width: Self.size.width, height: Self.size.height)
            .accessibilityHidden(true)
    }
}

// MARK: - The vermilion peel corner

/// The print with its bottom-right corner cut along the fold line.
struct PeeledCardShape: Shape {
    var peel: CGFloat
    var animatableData: CGFloat {
        get { peel }
        set { peel = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let p = min(max(0, peel), min(rect.width, rect.height) / 2)
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - p))
        path.addLine(to: CGPoint(x: rect.maxX - p, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

/// The folded-back flap: a crisp vermilion #FF5A36 triangle mirrored over
/// the fold, a hairline highlight on the crease and a soft contact shadow
/// that deepens as it lifts.
struct PeelFlap: View {
    var peel: CGFloat
    var lifted: Bool

    var body: some View {
        FlapTriangle(peel: peel)
            .fill(LinearGradient(colors: [Paper.vermilion, Color(red: 0.86, green: 0.27, blue: 0.16)],
                                 startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay(FoldCrease(peel: peel).stroke(Color.white.opacity(0.55), lineWidth: 0.6))
            .shadow(color: .black.opacity(lifted ? 0.28 : 0.12), radius: lifted ? 2.5 : 0.8, x: -0.5, y: lifted ? -1 : 0)
            .animation(.spring(response: 0.26, dampingFraction: 0.78), value: peel)
    }
}

/// The flap lies over the card: corner (maxX, maxY) mirrored across the fold.
struct FlapTriangle: Shape {
    var peel: CGFloat
    var animatableData: CGFloat {
        get { peel }
        set { peel = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let p = min(max(0, peel), min(rect.width, rect.height) / 2)
        var path = Path()
        path.move(to: CGPoint(x: rect.maxX, y: rect.maxY - p))
        path.addLine(to: CGPoint(x: rect.maxX - p, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX - p, y: rect.maxY - p))
        path.closeSubpath()
        return path
    }
}

/// The crease along the fold line.
struct FoldCrease: Shape {
    var peel: CGFloat
    var animatableData: CGFloat {
        get { peel }
        set { peel = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let p = min(max(0, peel), min(rect.width, rect.height) / 2)
        var path = Path()
        path.move(to: CGPoint(x: rect.maxX, y: rect.maxY - p))
        path.addLine(to: CGPoint(x: rect.maxX - p, y: rect.maxY))
        return path
    }
}

/// A delicate diagonal glare across the photo's glass.
struct PhotoSheen: View {
    var body: some View {
        LinearGradient(stops: [
            .init(color: .white.opacity(0), location: 0.0),
            .init(color: .white.opacity(0), location: 0.32),
            .init(color: .white.opacity(0.20), location: 0.42),
            .init(color: .white.opacity(0.05), location: 0.5),
            .init(color: .white.opacity(0), location: 0.62),
            .init(color: .white.opacity(0.08), location: 1.0),
        ], startPoint: .topLeading, endPoint: .bottomTrailing)
        .blendMode(.screen)
    }
}

/// The 1 pt recess where the photo meets the paper.
struct RecessedInset: View {
    var body: some View {
        ZStack {
            Rectangle()
                .stroke(Color.black.opacity(0.32), lineWidth: 2)
                .blur(radius: 1)
                .offset(x: 0.4, y: 0.8)
                .mask(Rectangle())
            Rectangle().strokeBorder(Color.black.opacity(0.14), lineWidth: 0.5)
        }
    }
}

/// A secret print that has not been developed: archival paper around a
/// warm matte grey 「未显影」 fog window, a CONFIDENTIAL rubber stamp, and
/// nothing of the secret itself until ⌥ reveals it.
struct SecretBackFace: View {
    let width: CGFloat
    let height: CGFloat
    /// 常驻 secrets show their readable label, never the secret.
    var title: String? = nil
    var tint: Color? = nil
    var showNotSecret: Bool = false
    var onNotSecret: (() -> Void)? = nil
    @Environment(\.colorScheme) private var scheme

    private var paper: Color { scheme == .dark ? Paper.dark : Paper.light }
    private var fog: [Color] {
        scheme == .dark
            ? [Color(red: 0.31, green: 0.30, blue: 0.29), Color(red: 0.25, green: 0.245, blue: 0.24)]
            : [Color(red: 0.84, green: 0.81, blue: 0.77), Color(red: 0.76, green: 0.73, blue: 0.69)]
    }
    private var ink: Color { scheme == .dark ? Paper.inkDark : Paper.inkLight }

    var body: some View {
        let border = PolaroidCardView.border
        let chin = PolaroidCardView.chinHeight
        let window = CGSize(width: width - 2 * border, height: max(30, height - border - chin))
        VStack(spacing: 0) {
            ZStack {
                LinearGradient(colors: fog, startPoint: .top, endPoint: .bottom)
                Canvas { ctx, size in
                    // A faint matte grain, crisp and quiet.
                    var x: CGFloat = -size.height
                    while x < size.width {
                        var p = Path()
                        p.move(to: CGPoint(x: x, y: size.height))
                        p.addLine(to: CGPoint(x: x + size.height, y: 0))
                        ctx.stroke(p, with: .color(.white.opacity(scheme == .dark ? 0.03 : 0.10)), lineWidth: 1)
                        x += 7
                    }
                }
                Text("CONFIDENTIAL")
                    .font(.system(size: width < 200 ? 12 : 16, weight: .black, design: .monospaced))
                    .tracking(1.4)
                    .foregroundStyle(Paper.vermilion.opacity(0.88))
                    .padding(.horizontal, 6).padding(.vertical, 3)
                    .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Paper.vermilion.opacity(0.88), lineWidth: 1.8))
                    .rotationEffect(.degrees(-7))
                    .minimumScaleFactor(0.6)
            }
            .frame(width: window.width, height: window.height)
            .overlay(alignment: .bottomLeading) {
                if showNotSecret, let onNotSecret {
                    Button(action: onNotSecret) {
                        Label("非密码", systemImage: "eye")
                            .font(.system(size: 8.5, weight: .semibold))
                            .padding(.horizontal, 6.5).padding(.vertical, 3)
                            .background(Capsule().fill(Paper.accent.opacity(0.18)))
                            .overlay(Capsule().strokeBorder(Paper.accent.opacity(0.45), lineWidth: 0.6))
                            .foregroundStyle(Paper.accent)
                    }
                    .buttonStyle(.plain)
                    .padding(6)
                    .help("这不是密码：永久解除隐藏并显示原文")
                }
            }
            .overlay(alignment: .bottomTrailing) {
                Label("复制", systemImage: "doc.on.doc")
                    .font(.system(size: 9, weight: .semibold))
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(Capsule().fill(ink.opacity(0.12)))
                    .foregroundStyle(ink.opacity(0.75))
                    .padding(6)
            }
            .overlay(alignment: .top) {
                if let title { PinTitleHeader(title: title, tint: tint ?? Paper.vermilion, width: window.width) }
            }
            .overlay(RecessedInset())
            .padding(.top, border)
            VStack(alignment: .leading, spacing: 2) {
                Text(title ?? "未显影").font(.system(size: 10, weight: .bold)).foregroundStyle(ink.opacity(0.7))
                    .lineLimit(1).truncationMode(.tail)
                Text(title == nil ? "按住 ⌥ 显影 · 点击直接复制" : "未显影 · ⌥ 显影 · 点击复制")
                    .font(.system(size: 8, weight: .medium)).foregroundStyle(ink.opacity(0.45))
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
            .frame(width: window.width, height: chin, alignment: .leading)
        }
        .frame(width: width, height: height, alignment: .top)
        .background(paper)
        .clipShape(RoundedRectangle(cornerRadius: 2.5, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 2.5, style: .continuous).strokeBorder(Color.black.opacity(scheme == .dark ? 0.35 : 0.07), lineWidth: 0.5))
    }
}

/// The tilted vermilion rubber-ink stamp. Multiply only on light paper: on
/// the dark card it would multiply down to near-black and go unreadable.
struct CopiedStamp: View {
    var compact = false
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        Text("✓ COPIED")
            .font(.system(size: compact ? 12.5 : 15, weight: .black, design: .monospaced))
            .tracking(1.4)
            .foregroundStyle(Paper.vermilion)
            .padding(.horizontal, compact ? 7 : 9).padding(.vertical, 3.5)
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Paper.vermilion, lineWidth: 2.2))
            .rotationEffect(.degrees(-7))
            .opacity(0.9)
            .blendMode(scheme == .dark ? .normal : .multiply)
            .allowsHitTesting(false)
    }
}

struct Favicon: View {
    let host: String
    let tint: Color
    let load: Bool

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 7).fill(tint.opacity(0.18))
            Text(String(host.replacingOccurrences(of: "www.", with: "").prefix(1)).uppercased())
                .font(.system(size: 15, weight: .heavy, design: .rounded)).foregroundStyle(tint)
            if load, let url = URL(string: "https://\(host)/favicon.ico") {
                AsyncImage(url: url) { phase in
                    if case .success(let image) = phase {
                        image.resizable().interpolation(.high).aspectRatio(contentMode: .fit).padding(4)
                            .background(RoundedRectangle(cornerRadius: 7).fill(Color.white))
                    }
                }
            }
        }
    }
}

// MARK: - Developing

/// New cards develop in a snappy 0.38 s: a subtle saturation rise from a
/// warm matte grey to the original colour. Never blurred; clicks and drags
/// work all the while.
struct DevelopingModifier: ViewModifier {
    let since: Date
    static let duration: TimeInterval = 0.38
    /// Where the saturation starts: matte, not black and white.
    static let startSaturation: Double = 0.18
    static let warmGrey = Color(red: 0.72, green: 0.68, blue: 0.63)

    func body(content: Content) -> some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: Date().timeIntervalSince(since) > Self.duration)) { ctx in
            let t = min(1, max(0, ctx.date.timeIntervalSince(since) / Self.duration))
            let eased = 1 - (1 - t) * (1 - t)
            content
                .saturation(Self.startSaturation + (1 - Self.startSaturation) * eased)
                .overlay(Self.warmGrey.opacity((1 - eased) * 0.32).blendMode(.multiply).allowsHitTesting(false))
        }
    }
}

extension View {
    func developing(since: Date) -> some View { modifier(DevelopingModifier(since: since)) }
}

/// The slim tinted band carrying a pinned card's readable title.
struct PinTitleHeader: View {
    let title: String
    let tint: Color
    let width: CGFloat

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "pin.fill").font(.system(size: 7.5, weight: .bold)).rotationEffect(.degrees(30))
            Text(title).font(.system(size: 9.5, weight: .bold, design: .rounded)).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 0)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 6)
        .frame(width: width, height: PolaroidCardView.headerHeight)
        .background(LinearGradient(colors: [tint.opacity(0.95), tint.opacity(0.78)], startPoint: .leading, endPoint: .trailing))
        .allowsHitTesting(false)
    }
}
