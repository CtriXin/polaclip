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
    /// The live accent selected in Settings, shared by all macOS surfaces.
    static var accent: Color { accent(for: currentScheme) }
    static var vermilion: Color { accent }
    static var accentNS: NSColor { accentTheme.nsColor(for: currentAppearance) }
    static var accentHex: UInt32 { accentTheme.baseHex }

    static func accent(for scheme: ColorScheme) -> Color {
        accentTheme.color(for: scheme)
    }

    static func accentSoft(for scheme: ColorScheme) -> Color {
        accent(for: scheme).opacity(scheme == .dark ? 0.18 : 0.13)
    }

    static func accentBorder(for scheme: ColorScheme) -> Color {
        accent(for: scheme).opacity(scheme == .dark ? 0.42 : 0.34)
    }

    static func accentForeground(for scheme: ColorScheme) -> Color {
        accentTheme.onAccentForeground(for: scheme)
    }

    private static var accentTheme: AccentTheme {
        MainActor.assumeIsolated { PolaSettings.shared.accentTheme }
    }

    private static var currentScheme: ColorScheme {
        let dark = NSApp?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return dark ? .dark : .light
    }

    private static var currentAppearance: NSAppearance.Name? {
        NSApp?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) ?? .aqua
    }

    /// Shutter LED / COPIED stamp follows the selected accent.
    static let filmRed = Color(nsColor: .filmRed)
    static let filmAmber = Color(nsColor: .filmAmber)
    static let filmBlue = Color(nsColor: .filmBlue)
    static let ruleWarm = Color(red: 0.80, green: 0.66, blue: 0.48)

    /// The warm index paper inside a text / link photo window.
    static func indexCard(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.20, green: 0.21, blue: 0.25) : Color(red: 1.0, green: 0.992, blue: 0.965)
    }

    /// Photo-lab work slip warm cotton paper (#F3EDE0 light / #26231F dark).
    static func ticketBg(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0x26 / 255, green: 0x23 / 255, blue: 0x1F / 255)
                        : Color(red: 0xF3 / 255, green: 0xED / 255, blue: 0xE0 / 255)
    }

    /// Ticket stub header slightly deeper warm stock (#ECE6D8 light / #1B1A17 dark).
    static func ticketStub(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0x1B / 255, green: 0x1A / 255, blue: 0x17 / 255)
                        : Color(red: 0xEC / 255, green: 0xE6 / 255, blue: 0xD8 / 255)
    }

    /// Cool archival slate paper for link index cards.
    static func linkBg(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0x1D / 255, green: 0x22 / 255, blue: 0x2B / 255)
                        : Color(red: 0xF4 / 255, green: 0xF6 / 255, blue: 0xFA / 255)
    }
}

/// Downsampled thumbnails with LRU `NSCache` + async off-main-thread decoding,
/// so scrolling a drawer full of 5K screenshots stays locked at 120 fps.
enum Thumbnails {
    /// Tier 1: Lightweight card thumbnail for 120 fps horizontal scrolling & zero-lag drag pickup.
    static let cardPixelSize: Int = 480
    /// Tier 2: Calm T3-style hover preview card (fast memory-cached decode).
    static let previewPixelSize: Int = 720
    /// Tier 3: On-demand full HD lightbox (Space / expand button only).
    static let hdPixelSize: Int = 2400

    private static let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 220
        return c
    }()

    private static func key(for url: URL, maxPixel: Int) -> NSString {
        "\(url.path)|\(maxPixel)" as NSString
    }

    static func cachedImage(for url: URL, maxPixel: Int = 720) -> NSImage? {
        cache.object(forKey: key(for: url, maxPixel: maxPixel))
    }

    static func storeCached(_ image: NSImage, for url: URL, maxPixel: Int = 720) {
        cache.setObject(image, forKey: key(for: url, maxPixel: maxPixel))
    }

    static func decodeThumbnail(from data: Data, maxPixel: Int = 720) -> NSImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                     kCGImageSourceCreateThumbnailWithTransform: true,
                                     kCGImageSourceThumbnailMaxPixelSize: maxPixel]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    static func decodeSync(for url: URL, maxPixel: Int = 720) -> NSImage? {
        let k = key(for: url, maxPixel: maxPixel)
        if let hit = cache.object(forKey: k) { return hit }
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                     kCGImageSourceCreateThumbnailWithTransform: true,
                                     kCGImageSourceThumbnailMaxPixelSize: maxPixel]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        cache.setObject(img, forKey: k)
        return img
    }

    static func image(for url: URL, maxPixel: Int = 720) -> NSImage? {
        decodeSync(for: url, maxPixel: maxPixel)
    }

    static func loadAsync(for url: URL, maxPixel: Int = 720) async -> NSImage? {
        if let hit = cachedImage(for: url, maxPixel: maxPixel) { return hit }
        return await Task.detached(priority: .userInitiated) {
            decodeSync(for: url, maxPixel: maxPixel)
        }.value
    }

    static func prewarm(urls: [URL], maxPixel: Int = 720) {
        let missing = urls.filter { cachedImage(for: $0, maxPixel: maxPixel) == nil }
        guard !missing.isEmpty else { return }
        Task.detached(priority: .utility) {
            for url in missing {
                _ = decodeSync(for: url, maxPixel: maxPixel)
            }
        }
    }
}

/// Renders a cached thumbnail synchronously on frame 0 (zero flicker) and decodes
/// uncached screenshots off the main thread so horizontal scrolling never hitches.
private struct AsyncCardThumbnail: View {
    let url: URL
    var maxPixel: Int = Thumbnails.cardPixelSize
    @State private var loaded: NSImage?
    @State private var loadedURL: URL?

    var body: some View {
        let cached = Thumbnails.cachedImage(for: url, maxPixel: maxPixel)
        let img = cached ?? (loadedURL == url ? loaded : nil)
        Group {
            if let img {
                Image(nsImage: img).resizable().aspectRatio(contentMode: .fill)
            } else {
                Rectangle().fill(Color.gray.opacity(0.18))
                    .overlay(Image(systemName: "photo").foregroundStyle(.tertiary))
            }
        }
        .onAppear {
            if let hit = Thumbnails.cachedImage(for: url, maxPixel: maxPixel),
               loadedURL != url || loaded == nil {
                loaded = hit
                loadedURL = url
            }
        }
        .task(id: url) {
            if let hit = Thumbnails.cachedImage(for: url, maxPixel: maxPixel) {
                loaded = hit
                loadedURL = url
                return
            }
            let decoded = await Thumbnails.loadAsync(for: url, maxPixel: maxPixel)
            if !Task.isCancelled {
                loaded = decoded
                loadedURL = url
            }
        }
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

    /// Upright 0° Polaroid alignment so dense text/UI screenshots stay razor-sharp.
    private var tilt: Double { 0 }
    private var effectiveSecret: Bool { item.isEffectiveSecret }
    private var isMultiSelected: Bool { model.multiSelectedIDs.contains(item.id) }
    private var revealed: Bool { model.revealedID == item.id }
    private var markdownStripped: Bool { model.isMarkdownStripped(for: item) }
    private var convertedToMarkdown: Bool { model.isConvertedToMarkdown(for: item) }
    private var richMarkdownText: String? { RichToMarkdown.convert(item) }
    private var displayedText: String {
        if item.looksLikeMarkdown, markdownStripped, let text = item.text {
            return MarkdownStripper.strip(text)
        }
        if convertedToMarkdown, let md = richMarkdownText {
            return md
        }
        return item.displayText
    }
    private var peel: CGFloat {
        if item.kind == .image || item.kind == .text {
            return hovering ? Self.peelHover : 0
        }
        return hovering ? Self.peelHover : Self.peelRest
    }
    private var innerWidth: CGFloat { width - Self.border * 2 }

    var body: some View {
        let _ = (settings.notSecretTags, settings.forcedSecretTags)
        cardBody
            // The vermilion corner: the paper is cut along the fold and
            // the flap lifts up-left, its ink side showing (photo prints stay gallery-clean at rest and peel on hover).
            .mask(PeeledCardShape(peel: effectiveSecret ? 0 : peel))
            .overlay {
                if !effectiveSecret && peel > 0 {
                    PeelFlap(peel: peel, lifted: hovering).allowsHitTesting(false)
                }
            }
            .overlay(alignment: .topLeading) {
                if isMultiSelected || hovering || !model.multiSelectedIDs.isEmpty {
                    Button {
                        let shift = NSEvent.modifierFlags.contains(.shift)
                        model.toggleMultiSelect(item, shift: shift, store: ClipStore.shared)
                    } label: {
                        if isMultiSelected {
                            ZStack(alignment: .center) {
                                Circle()
                                    .fill(Color.white)
                                    .frame(width: 22, height: 22)
                                Circle()
                                    .fill(Paper.accent)
                                    .frame(width: 18, height: 18)
                                CenteredCheckmarkGlyph()
                                    .stroke(Color.white, style: StrokeStyle(lineWidth: 2.0, lineCap: .round, lineJoin: .round))
                                    .frame(width: 10, height: 10)
                            }
                            .frame(width: 22, height: 22)
                            .shadow(color: .black.opacity(0.28), radius: 2.5, x: 0, y: 0.5)
                        } else {
                            ZStack(alignment: .center) {
                                Circle()
                                    .fill(Color.black.opacity(hovering ? 0.46 : 0.30))
                                    .overlay(
                                        Circle().strokeBorder(Color.white.opacity(hovering ? 0.95 : 0.78), lineWidth: 2.0)
                                    )
                                    .frame(width: 20, height: 20)
                                CenteredCheckmarkGlyph()
                                    .stroke(Color.white.opacity(hovering ? 0.82 : 0.38), style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
                                    .frame(width: 10, height: 10)
                            }
                            .frame(width: 20, height: 20)
                            .shadow(color: .black.opacity(0.24), radius: 2.5, x: 0, y: 0.5)
                        }
                    }
                    .buttonStyle(.plain)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
                    .padding(.top, effectiveSecret ? 4 : 9)
                    .padding(.leading, effectiveSecret ? 5 : 9)
                    .help(isMultiSelected ? L10n.tr("取消勾选（按住 ⇧ 可连选）") : L10n.tr("勾选多选（不会收起暗盒，按住 ⇧ 可连选）"))
                }
            }
            .overlay(alignment: .topTrailing) {
                if stampVisible {
                    CopiedStamp(compact: compact)
                        .padding(.top, compact ? 14 : 12)
                        .padding(.trailing, compact ? 8 : 14)
                        .transition(.scale(scale: 1.7).combined(with: .opacity))
                } else if item.kind == .image && hovering && !isMultiSelected && model.multiSelectedIDs.isEmpty {
                    HStack(spacing: 4.5) {
                        Button {
                            model.openHDPreview(item)
                        } label: {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.system(size: 9.5, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 22, height: 22)
                                .background(Circle().fill(Color.black.opacity(0.56)))
                                .overlay(Circle().strokeBorder(Color.white.opacity(0.82), lineWidth: 1.5))
                                .shadow(color: .black.opacity(0.28), radius: 2.5, x: 0, y: 0.5)
                        }
                        .buttonStyle(.plain)
                        .help(L10n.tr("高清大图预览（也可以悬停或选中后按 空格 键）"))

                        Button {
                            model.openColorLoupe(item)
                        } label: {
                            Image(systemName: "eyedropper")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 22, height: 22)
                                .background(Circle().fill(Color.black.opacity(0.56)))
                                .overlay(Circle().strokeBorder(Color.white.opacity(0.82), lineWidth: 1.5))
                                .shadow(color: .black.opacity(0.28), radius: 2.5, x: 0, y: 0.5)
                        }
                        .buttonStyle(.plain)
                        .help(L10n.tr("7×7 光学像素取色镜（点击复制 Hex，按 ⇧ 复制 RGB）"))

                        Button {
                            model.annotateImage(item)
                        } label: {
                            Image(systemName: "pencil.tip")
                                .font(.system(size: 10.5, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 22, height: 22)
                                .background(Circle().fill(Color.black.opacity(0.56)))
                                .overlay(Circle().strokeBorder(Color.white.opacity(0.82), lineWidth: 1.5))
                                .shadow(color: .black.opacity(0.28), radius: 2.5, x: 0, y: 0.5)
                        }
                        .buttonStyle(.plain)
                        .help(L10n.tr("快速标注（红框 / 箭头 / 马赛克 / 文字）"))
                    }
                    .padding(.top, 11)
                    .padding(.trailing, 11)
                    .transition(.opacity.combined(with: .scale(scale: 0.92)))
                }
            }
            .overlay {
                if model.selectedID == item.id || isMultiSelected {
                    RoundedRectangle(cornerRadius: effectiveSecret ? 7 : 4)
                        .strokeBorder(Paper.accent, lineWidth: isMultiSelected ? 2.4 : 2)
                        .allowsHitTesting(false)
                }
            }
            .background(
                RoundedRectangle(cornerRadius: effectiveSecret ? 7 : 4, style: .continuous)
                    .fill(effectiveSecret ? Color.black : (scheme == .dark ? Paper.dark : Paper.light))
                    .shadow(
                        color: .black.opacity(hovering ? 0.28 : 0.15),
                        radius: hovering ? 9 : 4.5,
                        y: hovering ? 6 : 2.5
                    )
            )
            .background(GeometryReader { g in
                let _ = { frameBox.rect = g.frame(in: .global) }()
                Color.clear
            })
            .rotationEffect(.degrees(tilt))
            .offset(y: hovering ? -5 : 0)
            .animation(.spring(response: 0.20, dampingFraction: 0.78), value: hovering)
            .animation(.spring(response: 0.22, dampingFraction: 0.80), value: model.selectedID == item.id)
            .contentShape(Rectangle())
            .onHover { inside in
                // Never trigger hover-lift spring animations mid-drag or mid-scroll:
                // they fight AppKit's NSDraggingSession and drop frames when gliding down the strip.
                if model.draggingItemID != nil || (inside && model.stripScroller.isScrollingOrCoolingDown()) {
                    if !inside && hovering {
                        var tx = Transaction()
                        tx.disablesAnimations = true
                        withTransaction(tx) { hovering = false }
                    }
                    return
                }
                hovering = inside
                model.hover(item, inside: inside, frame: frameBox.rect)
            }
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

    private func handleCardTap(modifiers: NSEvent.ModifierFlags? = nil) {
        let flags = modifiers ?? NSEvent.modifierFlags
        if flags.contains(.command) {
            model.toggleMultiSelect(item, shift: false, store: ClipStore.shared)
        } else if flags.contains(.shift) {
            model.toggleMultiSelect(item, shift: true, store: ClipStore.shared)
        } else {
            model.copy(item)
        }
    }

    @ViewBuilder private var cardBody: some View {
        if effectiveSecret {
            SecretFilmCanisterCard(
                width: width,
                height: frontHeight,
                title: item.title,
                secretText: item.text ?? "",
                dateText: Self.time(item.date),
                shortcutLabel: index < 9 ? "⌘\(index + 1)" : nil,
                optionRevealed: revealed,
                showNotSecret: hovering && item.canMarkNotSecret,
                showInspectButton: hovering,
                showSelectInset: isMultiSelected || hovering || !model.multiSelectedIDs.isEmpty,
                onCopy: { handleCardTap() },
                onNotSecret: { model.markNotSecret(item) },
                onInspect: { model.inspectSecret(item) },
                dragPreviewItem: item,
                onDragProvider: { model.beginDrag(item) }
            )
        } else {
            front
                .overlay {
                    CardDragOverlay(
                        itemsProvider: {
                            if model.multiSelectedIDs.contains(item.id) {
                                let selected = model.selectedItems(in: ClipStore.shared)
                                return selected.isEmpty ? [item] : selected
                            }
                            return [item]
                        },
                        passthroughRects: cardInternalButtonRects,
                        onTap: { flags in handleCardTap(modifiers: flags) },
                        onStart: { draggedItems in
                            model.draggingItemID = item.id
                            model.nativeDragActive = true
                            if draggedItems.count > 1 {
                                model.onBatchDragStart?()
                            } else {
                                model.onDragStart?(draggedItems.first ?? item)
                            }
                        },
                        onEnd: { draggedItems, op, screenPoint in
                            model.nativeDragActive = false
                            if draggedItems.count > 1 {
                                model.onBatchDragEnd?(op, screenPoint)
                            } else {
                                model.onSingleDragEnd?(draggedItems.first ?? item, op, screenPoint)
                            }
                        }
                    )
                }
        }
    }

    /// Local top-left-origin rects of interactive SwiftUI buttons rendered INSIDE `front`
    /// so `CardDragOverlay.hitTest` lets clicks on them pass straight through.
    private var cardInternalButtonRects: [CGRect] {
        var rects: [CGRect] = []
        switch item.kind {
        case .image:
            let recognizing = model.recognizingIDs.contains(item.id)
            if hovering || recognizing {
                let pillW: CGFloat = min(innerWidth, 148)
                let pillH: CGFloat = 34
                let x = (width - pillW) * 0.5
                let y = Self.border + contentHeight - pillH - 2
                rects.append(CGRect(x: x, y: y, width: pillW, height: pillH))
            }
        case .text, .secret:
            if !effectiveSecret && hovering {
                let hasAction = item.looksLikeMarkdown || richMarkdownText != nil
                    || !(item.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                if hasAction {
                    rects.append(CGRect(x: 4, y: frontHeight - 24 - 36, width: 132, height: 34))
                }
            }
        case .link:
            if hovering {
                rects.append(CGRect(x: 4, y: frontHeight - 22 - 36, width: 112, height: 34))
            }
        }
        return rects
    }

    private var helpText: String {
        let n = index < 9 ? "⌘\(index + 1) · " : ""
        if item.isPinned {
            return n + L10n.fmt("「%@」· 点击复制 · ⌘ 点击多选 · 拖到其他分组标签移动 · 右键重命名 / 移动 / 移出常驻", String(describing: item.title ?? ""))
        }
        return n + L10n.tr("点击复制 · ⌘ 点击多选（多选后可直接拖出多张）· 拖出到任意 App · 拖到分组标签收入常驻 · 向上拖到设备口定向发送")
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

    // MARK: Chassis — Photo Lab Studio System (Polaroid Print / Work Ticket / Index Tag)

    @ViewBuilder private var front: some View {
        switch item.kind {
        case .image:
            photoCardFront
        case .link:
            linkCardFront
        case .text, .secret:
            ticketCardFront
        }
    }

    /// 1. IMAGE: Gallery photo print supporting 4 selectable frame styles
    /// (Leica Gallery White default, Darkroom Film Black, Vintage Polaroid Ivory, Soft Pastel Dream).
    private var photoCardFront: some View {
        let style = settings.photoPaperStyle
        let topBorder: CGFloat = style == .darkroomFilm ? 9 : Self.border
        let bottomChin: CGFloat = style == .darkroomFilm ? Self.chinHeight - 2 : Self.chinHeight

        return ZStack(alignment: .topLeading) {
            photoPaperBackground(for: style)
            if style == .darkroomFilm {
                filmSprocketRow
                    .padding(.top, 2.5)
                    .padding(.horizontal, Self.border)
            }
            VStack(spacing: 0) {
                photoWindow
                    .padding(.top, topBorder)
                    .padding(.horizontal, Self.border)
                photoWatermarkChin(for: style)
                    .frame(width: innerWidth, height: bottomChin)
                    .padding(.horizontal, Self.border)
            }
        }
        .frame(width: width, height: frontHeight, alignment: .topLeading)
        .clipShape(RoundedRectangle(cornerRadius: style == .leicaWhite ? 2.0 : 2.5, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: style == .leicaWhite ? 2.0 : 2.5, style: .continuous)
                .strokeBorder(
                    photoFrameOutline(for: style),
                    lineWidth: style == .darkroomFilm ? 0.75 : 0.65
                )
        )
    }

    @ViewBuilder
    private func photoPaperBackground(for style: PhotoPaperStyle) -> some View {
        switch style {
        case .leicaWhite:
            // Pure luminous gallery white print cardstock (Xiaomi Leica / Classic print reference)
            LinearGradient(
                colors: [Color.white, Color(red: 0.988, green: 0.988, blue: 0.984)],
                startPoint: .top,
                endPoint: .bottom
            )
        case .darkroomFilm:
            // Matte charcoal darkroom print stock with whisper-soft obsidian top sheen
            LinearGradient(
                colors: [
                    Color(red: 0.125, green: 0.130, blue: 0.145),
                    Color(red: 0.082, green: 0.085, blue: 0.095)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        case .vintagePolaroid:
            // Classic Polaroid 600 / i-Type warm archival ivory stock
            LinearGradient(
                colors: [
                    Color(red: 0.984, green: 0.973, blue: 0.945),
                    Color(red: 0.945, green: 0.929, blue: 0.894)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        case .pastelDream:
            // Soft misty pastel gradient photo frame (Instax / Xiaomi pastel swatch)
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

    private func photoFrameOutline(for style: PhotoPaperStyle) -> LinearGradient {
        switch style {
        case .darkroomFilm:
            return LinearGradient(
                colors: [Color.white.opacity(0.18), Color.black.opacity(0.65)],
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

    /// Ultra-restrained 35mm darkroom sprocket perforations along the top edge of `.darkroomFilm`.
    private var filmSprocketRow: some View {
        HStack(spacing: 0) {
            ForEach(0..<12, id: \.self) { idx in
                RoundedRectangle(cornerRadius: 0.7, style: .continuous)
                    .fill(Color.white.opacity(0.13))
                    .frame(width: 5.5, height: 3.0)
                if idx < 11 { Spacer(minLength: 2) }
            }
        }
        .frame(width: innerWidth)
        .allowsHitTesting(false)
    }

    /// Xiaomi-Leica inspired gallery watermark chin:
    /// Left: crisp title/app + tiny light source/time.
    /// Right: miniature red P badge + 0.75pt hairline divider + crisp technical dimensions & format/hotkey.
    private func photoWatermarkChin(for style: PhotoPaperStyle) -> some View {
        let isDarkPaper = style == .darkroomFilm
        let primaryInk = isDarkPaper
            ? Color(red: 0.94, green: 0.93, blue: 0.90)
            : Color(red: 0.11, green: 0.11, blue: 0.12)
        let mutedInk = isDarkPaper
            ? Color(red: 0.68, green: 0.66, blue: 0.62)
            : Color(red: 0.50, green: 0.50, blue: 0.52)
        let specInk = isDarkPaper
            ? Color(red: 0.87, green: 0.72, blue: 0.42) // warm Kodak/Leica gold on darkroom film
            : primaryInk.opacity(0.84)
        let dividerColor = isDarkPaper
            ? Color.white.opacity(0.16)
            : Color.black.opacity(0.13)
        let extLabel = (item.imageURL?.pathExtension.uppercased()).flatMap { $0.isEmpty ? nil : $0 } ?? "IMG"
        let titleText: String = {
            if let custom = item.title, !custom.isEmpty { return custom }
            if let app = item.sourceApp, !app.isEmpty { return app }
            return "PolaClip"
        }()

        return HStack(alignment: .center, spacing: 5) {
            VStack(alignment: .leading, spacing: 1.5) {
                Text(titleText)
                    .font(.system(size: 8.6, weight: .bold))
                    .tracking(0.15)
                    .foregroundStyle(primaryInk)
                    .lineLimit(1)
                    .truncationMode(.tail)

                HStack(spacing: 3.5) {
                    Circle()
                        .fill(item.sender.sourcePlatform.sprocketColor)
                        .frame(width: 4.5, height: 4.5)
                        .opacity(isDarkPaper ? 0.90 : 0.85)
                    Text("\(photoOriginShortLabel) · \(Self.time(item.date))")
                        .font(.system(size: 6.8, weight: .medium, design: .monospaced))
                        .tracking(0.15)
                        .foregroundStyle(mutedInk)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .layoutPriority(1)

            Spacer(minLength: 4)

            HStack(alignment: .center, spacing: 4.5) {
                // Miniature Leica-style PolaClip red emblem
                ZStack {
                    Circle()
                        .fill(Paper.vermilion)
                        .frame(width: 12.5, height: 12.5)
                    Text("P")
                        .font(.system(size: 7.4, weight: .heavy, design: .serif))
                        .italic()
                        .foregroundStyle(Color.white)
                }

                Rectangle()
                    .fill(dividerColor)
                    .frame(width: 0.75, height: 14.5)

                VStack(alignment: .leading, spacing: 1.5) {
                    if item.imageSize.width > 0 && item.imageSize.height > 0 {
                        Text("\(Int(item.imageSize.width))×\(Int(item.imageSize.height))")
                            .font(.system(size: 7.4, weight: .semibold, design: .monospaced))
                            .tracking(-0.15)
                            .foregroundStyle(specInk)
                            .lineLimit(1)
                            .fixedSize()
                    }
                    Text(index < 9 ? "\(extLabel) · ⌘\(index + 1)" : extLabel)
                        .font(.system(size: 6.5, weight: .medium, design: .monospaced))
                        .tracking(0.2)
                        .foregroundStyle(mutedInk.opacity(0.92))
                        .lineLimit(1)
                        .fixedSize()
                }
            }
        }
        .padding(.horizontal, 1.5)
    }

    private var photoOriginShortLabel: String {
        if !item.isRemote { return L10n.tr("本机") }
        return PolaSettings.shared.deviceAliases[item.sender.key] ?? item.sender.name
    }

    private var photoSourceLabel: String {
        if !item.isRemote { return item.sourceApp ?? L10n.tr("本机") }
        return PolaSettings.shared.deviceAliases[item.sender.key] ?? item.sender.name
    }

    /// 2. TEXT / OCR (Photo Pocket Archival Label): synced cleanly with all 4 `PhotoPaperStyle`s,
    /// crisp archival header + hairline separator + readable body + miniature archival barcode footer.
    private var ticketCardFront: some View {
        let style = settings.photoPaperStyle
        let isDarkPaper = style == .darkroomFilm
        let stubHeight: CGFloat = 25
        let footHeight: CGFloat = 24
        let bodyHeight = max(36, frontHeight - stubHeight - footHeight)
        let primaryText = isDarkPaper ? Color(red: 0.96, green: 0.96, blue: 0.94) : Color(red: 0.08, green: 0.08, blue: 0.09)
        let mutedText = isDarkPaper ? Color(red: 0.72, green: 0.70, blue: 0.66) : Color(red: 0.44, green: 0.44, blue: 0.47)
        let dashColor = isDarkPaper ? Color.white.opacity(0.18) : Color.black.opacity(0.12)
        let stampTint = pinTint ?? (isDarkPaper ? Color(red: 0.94, green: 0.78, blue: 0.45) : Paper.vermilion)

        return ZStack(alignment: .topLeading) {
            photoPaperBackground(for: style)
            VStack(spacing: 0) {
                HStack(alignment: .center, spacing: 4.5) {
                    PlatformDot(color: item.sender.sourcePlatform.sprocketColor, syncing: item.syncing)
                    Text(deviceLabel)
                        .font(.system(size: 8.6, weight: .bold, design: .monospaced))
                        .tracking(0.25)
                        .foregroundStyle(stampTint)
                        .lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 2)
                    Text(String(format: "NO.%02d", min(99, index + 1)))
                        .font(.system(size: 7.4, weight: .semibold, design: .monospaced))
                        .foregroundStyle(mutedText.opacity(0.85))
                        .fixedSize()
                }
                .padding(.horizontal, 10)
                .frame(width: width, height: stubHeight)

                DashedHairline(color: dashColor)
                    .frame(width: width, height: 1)

                ZStack(alignment: .topLeading) {
                    Text(displayedText.replacingOccurrences(of: "\t", with: "  "))
                        .font(.system(size: compact ? 10.4 : 11.0, weight: .regular))
                        .foregroundStyle(primaryText)
                        .lineSpacing(2.6)
                        .multilineTextAlignment(.leading)
                        .lineLimit(max(2, Int((bodyHeight - 10) / 15.5)))
                        .padding(.horizontal, 10)
                        .padding(.top, 8)
                        .padding(.bottom, 5)
                }
                .frame(width: width, height: bodyHeight, alignment: .topLeading)
                .clipped()
                .overlay(alignment: .bottomLeading) {
                    if !effectiveSecret && hovering {
                        let accent = Paper.accent(for: scheme)
                        let solidSurface = scheme == .dark
                            ? Color(.sRGB, red: 0.12, green: 0.14, blue: 0.18)
                            : Color.white
                        if item.looksLikeMarkdown {
                            Button {
                                model.toggleMarkdownStrip(for: item)
                            } label: {
                                Label(markdownStripped ? L10n.tr("已去 MD · 还原") : L10n.tr("去 MD 格式"),
                                      systemImage: markdownStripped ? "arrow.uturn.backward" : "sparkles")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(markdownStripped ? Paper.accentForeground(for: scheme) : accent)
                                    .padding(.horizontal, 9.5)
                                    .padding(.vertical, 4.5)
                                    .background(
                                        Capsule().fill(markdownStripped ? accent : solidSurface)
                                    )
                                    .overlay(
                                        Capsule().strokeBorder(
                                            markdownStripped ? Color.white.opacity(0.35) : accent.opacity(0.92),
                                            lineWidth: 1.2
                                        )
                                    )
                                    .shadow(color: .black.opacity(scheme == .dark ? 0.55 : 0.22), radius: 6, y: 2)
                            }
                            .buttonStyle(.plain)
                            .padding(.leading, 7)
                            .padding(.bottom, 6)
                            .help(markdownStripped ? L10n.tr("还原 Markdown 原文") : L10n.tr("去除 Markdown 标记"))
                        } else if richMarkdownText != nil {
                            Button {
                                model.toggleRichToMarkdown(for: item)
                            } label: {
                                Label(convertedToMarkdown ? L10n.tr("已转 MD · 还原") : L10n.tr("转 MD 格式"),
                                      systemImage: convertedToMarkdown ? "arrow.uturn.backward" : "doc.richtext")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(convertedToMarkdown ? Paper.accentForeground(for: scheme) : accent)
                                    .padding(.horizontal, 9.5)
                                    .padding(.vertical, 4.5)
                                    .background(
                                        Capsule().fill(convertedToMarkdown ? accent : solidSurface)
                                    )
                                    .overlay(
                                        Capsule().strokeBorder(
                                            convertedToMarkdown ? Color.white.opacity(0.35) : accent.opacity(0.92),
                                            lineWidth: 1.2
                                        )
                                    )
                                    .shadow(color: .black.opacity(scheme == .dark ? 0.55 : 0.22), radius: 6, y: 2)
                            }
                            .buttonStyle(.plain)
                            .padding(.leading, 7)
                            .padding(.bottom, 6)
                            .help(convertedToMarkdown ? L10n.tr("还原原始文本") : L10n.tr("将富文本 / 表格高保真转为 Markdown"))
                        } else if let t = item.text, !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Button {
                                model.explodeText(item)
                            } label: {
                                Label(L10n.tr("分词炸开"), systemImage: "sparkles")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(accent)
                                    .padding(.horizontal, 9.5)
                                    .padding(.vertical, 4.5)
                                    .background(Capsule().fill(solidSurface))
                                    .overlay(
                                        Capsule().strokeBorder(accent.opacity(0.92), lineWidth: 1.2)
                                    )
                                    .shadow(color: .black.opacity(scheme == .dark ? 0.55 : 0.22), radius: 6, y: 2)
                            }
                            .buttonStyle(.plain)
                            .padding(.leading, 7)
                            .padding(.bottom, 6)
                            .help(L10n.tr("大爆炸分词选词：弹出悬浮小便利贴，涂抹或点选任意词块复制"))
                        }
                    }
                }

                Rectangle()
                    .fill(isDarkPaper ? Color.white.opacity(0.08) : Color.black.opacity(0.06))
                    .frame(width: width - 20, height: 0.5)

                HStack(alignment: .center, spacing: 5) {
                    if let t = item.text {
                        Text(((item.looksLikeMarkdown || convertedToMarkdown) ? "MD · " : "") + L10n.fmt("%@ 字", String(describing: t.count)))
                            .font(.system(size: 7.4, weight: .semibold, design: .monospaced))
                            .foregroundStyle(mutedText)
                            .lineLimit(1)
                    }
                    Text(Self.time(item.date))
                        .font(.system(size: 7.4, weight: .medium, design: .monospaced))
                        .foregroundStyle(mutedText.opacity(0.82))
                        .fixedSize()
                    Spacer(minLength: 3)
                    MicroBarcodeGlyph(seed: item.id.hashValue)
                        .foregroundStyle(primaryText.opacity(isDarkPaper ? 0.36 : 0.26))
                        .frame(width: 28, height: 9)
                    if index < 9 {
                        Text("⌘\(index + 1)")
                            .font(.system(size: 7.2, weight: .semibold, design: .monospaced))
                            .foregroundStyle(mutedText.opacity(0.86))
                            .fixedSize()
                    }
                }
                .padding(.horizontal, 10)
                .frame(width: width, height: footHeight)
            }
        }
        .frame(width: width, height: frontHeight, alignment: .topLeading)
        .clipShape(RoundedRectangle(cornerRadius: style == .leicaWhite ? 2.0 : 2.5, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: style == .leicaWhite ? 2.0 : 2.5, style: .continuous)
                .strokeBorder(photoFrameOutline(for: style), lineWidth: style == .darkroomFilm ? 0.75 : 0.65)
        )
    }

    /// Subtle archival barcode glyph inspired by photo-pocket sleeves & lab tickets.
    private struct MicroBarcodeGlyph: View {
        let seed: Int
        private static let pattern: [CGFloat] = [1.2, 0.6, 1.8, 0.7, 0.7, 1.5, 0.6, 1.1, 1.6, 0.7, 0.9, 1.4]

        var body: some View {
            Canvas { ctx, size in
                let shift = abs(seed) % Self.pattern.count
                var x: CGFloat = 0
                for i in 0..<Self.pattern.count {
                    let w = Self.pattern[(i + shift) % Self.pattern.count]
                    if x + w > size.width { break }
                    ctx.fill(Path(CGRect(x: x, y: 0, width: w, height: size.height)), with: .foreground)
                    x += w + (i % 3 == 0 ? 1.3 : 0.9)
                }
            }
            .allowsHitTesting(false)
        }
    }

    /// 3. LINK: Clean darkroom cobalt index tag card.
    private var linkCardFront: some View {
        let url = item.link
        let host = url?.host.map { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 } ?? ""
        let path = url.map { String($0.absoluteString.dropFirst(($0.scheme?.count ?? 0) + 3 + ($0.host?.count ?? 0))) } ?? ""
        let tint = Color(red: 0.23, green: 0.51, blue: 0.96)
        let headerH: CGFloat = 24
        let footH: CGFloat = 22
        let bodyH = max(36, frontHeight - headerH - footH)

        return ZStack(alignment: .topLeading) {
            Paper.linkBg(scheme)
            VStack(spacing: 0) {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(tint)
                    Text(item.title ?? (host.isEmpty ? L10n.tr("链接") : host))
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundStyle(tint)
                        .lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 2)
                    Text("LINK")
                        .font(.system(size: 7.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(tint.opacity(0.75))
                }
                .padding(.horizontal, 9)
                .frame(width: width, height: headerH)
                .background(tint.opacity(scheme == .dark ? 0.14 : 0.08))

                Rectangle().fill(tint.opacity(0.22)).frame(height: 0.7)

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 7) {
                        Favicon(host: url?.host ?? "", tint: linkTint ?? tint, load: PolaSettings.shared.loadFavicons)
                            .frame(width: 24, height: 24)
                        Text(host.isEmpty ? (item.text ?? "") : host)
                            .font(.system(size: compact ? 12 : 13.5, weight: .bold, design: .rounded))
                            .foregroundStyle(ink)
                            .lineLimit(2)
                    }
                    Text(path.isEmpty ? (item.text ?? "/") : path)
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundStyle(ink.opacity(0.55))
                        .lineLimit(compact ? 3 : 2)
                        .truncationMode(.middle)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 9)
                .padding(.top, 9)
                .padding(.bottom, 6)
                .frame(width: width, height: bodyH, alignment: .topLeading)
                .overlay(alignment: .bottomLeading) {
                    if hovering, let url {
                        Button {
                            NSWorkspace.shared.open(url)
                        } label: {
                            Label(L10n.tr("打开链接"), systemImage: "arrow.up.right")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 9.5)
                                .padding(.vertical, 4.5)
                                .background(Capsule().fill(tint))
                                .overlay(
                                    Capsule().strokeBorder(Color.white.opacity(0.35), lineWidth: 1.1)
                                )
                                .shadow(color: .black.opacity(scheme == .dark ? 0.55 : 0.24), radius: 6, y: 2)
                        }
                        .buttonStyle(.plain)
                        .padding(.leading, 7)
                        .padding(.bottom, 6)
                        .help(L10n.tr("在默认浏览器中打开链接（点击卡片主体则复制链接）"))
                    }
                }

                Rectangle().fill(tint.opacity(0.16)).frame(height: 0.6)

                HStack(spacing: 4) {
                    PlatformDot(color: item.sender.sourcePlatform.sprocketColor, syncing: item.syncing)
                    Text(deviceLabel)
                        .font(.system(size: 8.5, weight: .medium))
                        .foregroundStyle(ink.opacity(0.58))
                        .lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 2)
                    Text(Self.time(item.date))
                        .font(.system(size: 8.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(ink.opacity(0.55))
                    if index < 9 {
                        Text("⌘\(index + 1)")
                            .font(.system(size: 7.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(ink.opacity(0.38))
                    }
                }
                .padding(.leading, 9)
                .padding(.trailing, Self.peelRest + 7)
                .frame(width: width, height: footH)
            }
        }
        .frame(width: width, height: frontHeight, alignment: .topLeading)
        .developing(since: item.arrivedAt)
        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .strokeBorder(tint.opacity(scheme == .dark ? 0.30 : 0.24), lineWidth: 0.9)
        )
    }

    private var paperBackground: some View {
        ZStack {
            paper
            // Matte archival grain: a faint top light and a warm bottom falloff.
            LinearGradient(colors: [.white.opacity(scheme == .dark ? 0.04 : 0.45), .clear, .black.opacity(scheme == .dark ? 0.10 : 0.035)],
                           startPoint: .top, endPoint: .bottom)
        }
    }

    /// Authentic Polaroid recessed photo aperture: keeps the image 100% crisp and un-fogged
    /// (zero milky glare smear across dark screenshots), framed by a subtle physical top/side
    /// paper-mat recess shadow and whisper-fine bottom paper lip catchlight.
    private var photoWindow: some View {
        content
            .frame(width: innerWidth, height: contentHeight)
            .clipped()
            .developing(since: item.arrivedAt)
            .overlay(alignment: .top) { titleHeader }
            .overlay(
                // Real recessed paper-aperture depth: subtle dark shadow cast under top & left mat edge
                ZStack {
                    VStack(spacing: 0) {
                        LinearGradient(
                            colors: [
                                Color.black.opacity(settings.photoPaperStyle == .vintagePolaroid ? 0.20 : 0.08),
                                .clear
                            ],
                            startPoint: .top, endPoint: .bottom
                        )
                        .frame(height: settings.photoPaperStyle == .vintagePolaroid ? 3.0 : 1.5)
                        Spacer()
                        Rectangle()
                            .fill(Color.white.opacity(settings.photoPaperStyle == .darkroomFilm ? 0.08 : 0.35))
                            .frame(height: 0.5)
                    }
                    if settings.photoPaperStyle == .vintagePolaroid {
                        HStack(spacing: 0) {
                            LinearGradient(
                                colors: [Color.black.opacity(0.12), .clear],
                                startPoint: .leading, endPoint: .trailing
                            )
                            .frame(width: 2.0)
                            Spacer()
                            LinearGradient(
                                colors: [.clear, Color.black.opacity(0.06)],
                                startPoint: .leading, endPoint: .trailing
                            )
                            .frame(width: 1.5)
                        }
                    }
                    Rectangle()
                        .strokeBorder(
                            settings.photoPaperStyle == .darkroomFilm
                                ? Color.white.opacity(0.11)
                                : Color.black.opacity(settings.photoPaperStyle == .leicaWhite ? 0.08 : 0.14),
                            lineWidth: 0.5
                        )
                }
                .allowsHitTesting(false)
            )
    }

    private var contentHeight: CGFloat {
        if let fixedHeight { return max(40, fixedHeight - Self.border - Self.chinHeight) }
        switch item.kind {
        case .image:
            let s = item.imageSize
            let ratio = s.width > 0 ? s.height / s.width : 0.75
            return innerWidth * min(max(ratio, 0.5), 1.1)
        case .text: return 86
        case .link: return 74
        case .secret: return 92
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
            if let url = item.imageURL {
                AsyncCardThumbnail(url: url)
            } else {
                Rectangle().fill(Color.gray.opacity(0.3))
                    .overlay(Image(systemName: "photo").foregroundStyle(.secondary))
            }
        }
        .frame(width: innerWidth, height: contentHeight)
        .clipped()
        .overlay(alignment: .bottom) {
            let recognizing = model.recognizingIDs.contains(item.id)
            if hovering || recognizing {
                ImageCardBottomActionPill(
                    recognizing: recognizing,
                    onQuickOCR: { model.recognizeText(item) },
                    onExpandWorkbench: { model.recognizeBlocks(item) }
                )
                .padding(.bottom, 7)
                .transition(.opacity.combined(with: .scale(scale: 0.94)))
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
            Label(settings.secretRevealSeconds == 0 ? L10n.tr("已翻面 · 手动隐藏") : L10n.fmt("已翻面 · %@ 秒后自动翻回", String(describing: settings.secretRevealSeconds)), systemImage: "eye")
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
                    Text(L10n.fmt("%@ 字", String(describing: t.count))).font(.system(size: 7.5, weight: .medium, design: .monospaced)).foregroundStyle(ink.opacity(0.38))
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
        if !item.isRemote { return item.sourceApp ?? L10n.tr("本机") }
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
    @ObservedObject private var settings = PolaSettings.shared

    var body: some View {
        let stops = settings.accentTheme.shutterGradientColors
        FlapTriangle(peel: peel)
            .fill(LinearGradient(colors: [Color(nsColor: stops[1]), Color(nsColor: stops[2])],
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
    @ObservedObject private var settings = PolaSettings.shared
    @State private var finished: Bool

    init(since: Date) {
        self.since = since
        _finished = State(initialValue: Date().timeIntervalSince(since) >= Self.duration)
    }

    func body(content: Content) -> some View {
        if finished || !settings.effectiveTrayMicroAnimations {
            content
        } else {
            TimelineView(.animation(paused: finished)) { ctx in
                let t = min(1, max(0, ctx.date.timeIntervalSince(since) / Self.duration))
                let eased = 1 - (1 - t) * (1 - t)
                content
                    .saturation(Self.startSaturation + (1 - Self.startSaturation) * eased)
                    .overlay(Self.warmGrey.opacity((1 - eased) * 0.32).blendMode(.multiply).allowsHitTesting(false))
            }
            .task(id: since) {
                let remaining = Self.duration - Date().timeIntervalSince(since)
                if remaining > 0 {
                    try? await Task.sleep(for: .milliseconds(Int((remaining * 1000).rounded(.up)) + 20))
                }
                finished = true
            }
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

// MARK: - Photo Lab Ticket Shapes & 35mm Film Canister Secret Card

/// Horizontal dashed perforation rule used on Photo Lab work ticket cards.
struct DashedHairline: View {
    let color: Color
    var body: some View {
        Canvas { ctx, size in
            var p = Path()
            p.move(to: CGPoint(x: 5, y: size.height / 2))
            p.addLine(to: CGPoint(x: max(5, size.width - 5), y: size.height / 2))
            ctx.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: 0.9, dash: [3, 2.5]))
        }
        .allowsHitTesting(false)
    }
}

/// Unified 1:1.2 Darkroom Negative Sleeve with Pull-DOWN 35mm Celluloid Film Strip:
/// - Matches the exact calm archival card silhouette of Leica photo prints & lab slips.
/// - Upper matte-black archival pocket holds the remark label + click-to-copy (concealed, 60s burn) + drag-out.
/// - Lower backlit darkroom bay reveals a translucent brown 35mm C-41 celluloid strip with vertical KS-1870 sprocket holes;
///   dragging the curved bottom leader tongue DOWNWARDS (natural top-tray motion, zero neighbor collision) illuminates the
///   secret in amber darkroom glow, and releasing snaps it straight back up into the dark pocket. Holding ⌥ also slides it out.
struct SecretFilmCanisterCard: View {
    let width: CGFloat
    let height: CGFloat
    var title: String? = nil
    let secretText: String
    let dateText: String
    var shortcutLabel: String? = nil
    let optionRevealed: Bool
    var showNotSecret: Bool = false
    var showInspectButton: Bool = false
    var showSelectInset: Bool = false
    let onCopy: () -> Void
    var onNotSecret: (() -> Void)? = nil
    var onInspect: (() -> Void)? = nil
    var dragPreviewItem: ClipItem? = nil
    let onDragProvider: () -> NSItemProvider

    @Environment(\.colorScheme) private var scheme
    @State private var dragPull: CGFloat = 0
    @State private var isDraggingFilm = false

    private var pocketHeight: CGFloat { min(72, max(54, height * 0.37)) }
    private var bayHeight: CGFloat { max(60, height - pocketHeight) }
    private var tonguePeek: CGFloat { min(34, max(26, bayHeight * 0.30)) }
    private var stripHeight: CGFloat { max(64, bayHeight - 10) }
    private var maxPull: CGFloat { max(34, stripHeight - tonguePeek) }
    private var effectivePull: CGFloat {
        optionRevealed ? maxPull : dragPull
    }
    private var pullRatio: CGFloat {
        maxPull > 0 ? min(1, max(0, effectivePull / maxPull)) : 0
    }
    private var isPeeking: Bool { pullRatio > 0.28 }

    var body: some View {
        let cream = Color(red: 0.96, green: 0.94, blue: 0.89)
        let amber = Color(red: 0.96, green: 0.65, blue: 0.14)

        VStack(spacing: 0) {
            // Upper darkroom archival negative sleeve pocket (click to copy, draggable as card)
            ZStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 0) {
                    let compactHeaderActions = showSelectInset || (showInspectButton && onInspect != nil) || (showNotSecret && onNotSecret != nil)
                    HStack(spacing: 4) {
                        if !compactHeaderActions {
                            Circle()
                                .fill(Paper.vermilion)
                                .frame(width: 5, height: 5)
                            Text("POLA 400")
                                .font(.system(size: 7.4, weight: .heavy, design: .monospaced))
                                .tracking(0.6)
                                .foregroundStyle(Color(red: 1.0, green: 0.47, blue: 0.34))
                                .lineLimit(1)
                                .fixedSize()
                        }
                        Spacer(minLength: 2)
                        if let otp = Secrets.extractOTP(secretText) {
                            Button {
                                ClipboardWatcher.copyConcealedSecret(otp)
                            } label: {
                                Text(L10n.tr("复制验证码"))
                                    .font(.system(size: 7.5, weight: .bold))
                                    .lineLimit(1)
                                    .fixedSize()
                                    .foregroundStyle(Color.black.opacity(0.88))
                                    .padding(.horizontal, 5.5)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(Color(red: 1.0, green: 0.76, blue: 0.28)))
                            }
                            .buttonStyle(.plain)
                        } else if let value = Secrets.extractSecretValue(secretText) {
                            Button {
                                ClipboardWatcher.copyConcealedSecret(value)
                            } label: {
                                Text(L10n.tr("仅复制密文"))
                                    .font(.system(size: 7.5, weight: .bold))
                                    .lineLimit(1)
                                    .fixedSize()
                                    .foregroundStyle(Color.black.opacity(0.88))
                                    .padding(.horizontal, 5.5)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(Color(red: 1.0, green: 0.76, blue: 0.28)))
                            }
                            .buttonStyle(.plain)
                        }
                        if showInspectButton, let onInspect {
                            Button(action: onInspect) {
                                HStack(spacing: 2) {
                                    Image(systemName: "eye")
                                        .font(.system(size: 7.5, weight: .bold))
                                    Text(L10n.tr("查看"))
                                        .font(.system(size: 7.5, weight: .semibold))
                                        .lineLimit(1)
                                        .fixedSize()
                                }
                                .foregroundStyle(Color(red: 1.0, green: 0.85, blue: 0.56))
                                .padding(.horizontal, 5.5).padding(.vertical, 2)
                                .background(Capsule().fill(Color.white.opacity(0.16)))
                            }
                            .buttonStyle(.plain)
                            .fixedSize()
                            .help(L10n.tr("临时展开逐行查看与复制（复制不进入「最近」，关闭即恢复隐藏）"))
                        } else if showNotSecret, let onNotSecret {
                            Button(action: onNotSecret) {
                                Text(L10n.tr("非密码"))
                                    .font(.system(size: 7.5, weight: .semibold))
                                    .lineLimit(1)
                                    .fixedSize()
                                    .foregroundStyle(Paper.accent)
                                    .padding(.horizontal, 5.5).padding(.vertical, 1.5)
                                    .background(Capsule().fill(Paper.accent.opacity(0.22)))
                            }
                            .buttonStyle(.plain)
                            .fixedSize()
                            .help(L10n.tr("这不是密码：永久解除隐藏并显示原文"))
                        } else {
                            Text("35MM")
                                .font(.system(size: 7.4, weight: .bold, design: .monospaced))
                                .lineLimit(1)
                                .fixedSize()
                                .foregroundStyle(Color(red: 0.83, green: 0.61, blue: 0.29))
                        }
                    }
                    .padding(.leading, showSelectInset ? 25 : 0)
                    .animation(.easeOut(duration: 0.14), value: showSelectInset)

                    Spacer(minLength: 2)

                    Text(title ?? L10n.tr("密钥底片"))
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(cream)
                        .lineLimit(1).truncationMode(.tail)
                        .padding(.leading, showSelectInset ? 25 : 0)
                        .animation(.easeOut(duration: 0.14), value: showSelectInset)

                    Spacer(minLength: 2)

                    HStack(spacing: 3) {
                        Text(L10n.tr("点击任意处复制"))
                            .font(.system(size: 7.3, weight: .medium))
                            .foregroundStyle(cream.opacity(0.48))
                        Spacer(minLength: 2)
                        Text(dateText)
                            .font(.system(size: 7.4, weight: .medium, design: .monospaced))
                            .foregroundStyle(cream.opacity(0.48))
                        if let shortcutLabel {
                            Text(shortcutLabel)
                                .font(.system(size: 7.2, weight: .semibold, design: .monospaced))
                                .foregroundStyle(cream.opacity(0.36))
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.top, 8)
                .padding(.bottom, 8)
                .frame(width: width, height: pocketHeight)
                .background(
                    LinearGradient(
                        colors: [Color(red: 0x27 / 255, green: 0x25 / 255, blue: 0x22 / 255),
                                 Color(red: 0x1B / 255, green: 0x1A / 255, blue: 0x18 / 255)],
                        startPoint: .top, endPoint: .bottom
                    )
                )
                .shadow(color: .black.opacity(0.55), radius: 5, y: 3)

                // Plush velvet light-trap slot along the bottom lip
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(Color.black.opacity(0.92))
                    .frame(width: max(40, width - 16), height: 3.5)
                    .overlay(alignment: .bottom) {
                        Rectangle().fill(Color.white.opacity(0.10)).frame(height: 0.6)
                    }
                    .offset(y: 1.5)
            }
            .zIndex(6)
            .contentShape(Rectangle())
            .onTapGesture(perform: onCopy)
            .onDrag(onDragProvider) {
                if let dragPreviewItem {
                    DragCardThumbnailPreview(item: dragPreviewItem, scheme: scheme)
                } else {
                    Text(title ?? L10n.tr("密钥"))
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color(red: 0x1E / 255, green: 0x1D / 255, blue: 0x1B / 255)))
                        .foregroundStyle(Color(red: 0.96, green: 0.94, blue: 0.89))
                }
            }

            // Lower backlit light-table bay: pull 35mm translucent brown celluloid strip DOWNWARDS
            filmBayView(amber: amber, cream: cream)
                .frame(width: width, height: bayHeight)
        }
        .frame(width: width, height: height, alignment: .topLeading)
        .background(Color(red: 0x1C / 255, green: 0x1B / 255, blue: 0x19 / 255))
        .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.8)
        )
        .animation(.spring(response: 0.34, dampingFraction: 0.74), value: optionRevealed)
    }

    private func filmBayView(amber: Color, cream: Color) -> some View {
        let stripW = max(60, width - 20)
        let baseOffset = -(stripHeight - tonguePeek)

        return ZStack(alignment: .top) {
            // Subtle warm backlit darkroom light-table glow
            RadialGradient(
                colors: [amber.opacity(0.10 + pullRatio * 0.08), Color(red: 0x15 / 255, green: 0x14 / 255, blue: 0x12 / 255)],
                center: .init(x: 0.5, y: 0.62), startRadius: 4, endRadius: max(width, bayHeight) * 0.72
            )

            // Subtle bottom hint when wound
            VStack {
                Spacer(minLength: 0)
                Text(L10n.tr("向下拉出底片显影"))
                    .font(.system(size: 8, weight: .medium))
                    .foregroundStyle(cream.opacity(0.34))
                    .opacity(max(0, 1 - pullRatio * 1.6))
                    .padding(.bottom, 7)
            }
            .allowsHitTesting(false)

            // Translucent warm brown C-41 35mm negative strip pulling DOWNWARDS
            VStack(spacing: 4) {
                HStack(alignment: .center, spacing: 4) {
                    verticalSprockets(amber: amber)
                    // Backlit negative exposure frame carrying the secret
                    VStack(alignment: .leading, spacing: 2) {
                        Text("▸ 24A · SECRET")
                            .font(.system(size: 6.5, weight: .bold, design: .monospaced))
                            .tracking(0.5)
                            .foregroundStyle(amber.opacity(0.75))
                        Text(secretText)
                            .font(.system(size: 9.2, weight: .bold, design: .monospaced))
                            .foregroundStyle(Color(red: 1.0, green: 0.88, blue: 0.66))
                            .lineLimit(3)
                            .truncationMode(.tail)
                            .opacity(0.05 + pullRatio * 0.95)
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .background(Color(red: 0.08, green: 0.04, blue: 0.02).opacity(0.55), in: RoundedRectangle(cornerRadius: 2))
                    .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(amber.opacity(0.24), lineWidth: 0.6))
                    verticalSprockets(amber: amber)
                }
                .padding(.horizontal, 4)

                // Curved 35mm leader bottom pull-tab
                Text(isPeeking ? L10n.tr("松手自动回卷") : L10n.tr("▾ 下拉显影"))
                    .font(.system(size: 7.8, weight: .bold, design: .monospaced))
                    .tracking(0.4)
                    .foregroundStyle(Color(red: 1.0, green: 0.79, blue: 0.48))
                    .padding(.bottom, 5)
            }
            .padding(.top, 5)
            .frame(width: stripW, height: stripHeight)
            .background(
                LinearGradient(
                    colors: [
                        Color(red: 0.20, green: 0.11, blue: 0.05).opacity(0.96),
                        Color(red: 0.36, green: 0.20, blue: 0.08).opacity(0.92),
                        Color(red: 0.41, green: 0.23, blue: 0.09).opacity(0.90),
                        Color(red: 0.28, green: 0.16, blue: 0.06).opacity(0.93),
                        Color(red: 0.18, green: 0.10, blue: 0.04).opacity(0.96)
                    ],
                    startPoint: .leading, endPoint: .trailing
                ),
                in: UnevenRoundedRectangle(topLeadingRadius: 0, bottomLeadingRadius: 6, bottomTrailingRadius: 16, topTrailingRadius: 0)
            )
            .overlay(
                UnevenRoundedRectangle(topLeadingRadius: 0, bottomLeadingRadius: 6, bottomTrailingRadius: 16, topTrailingRadius: 0)
                    .strokeBorder(amber.opacity(isDraggingFilm || optionRevealed ? 0.60 : 0.34), lineWidth: 0.8)
            )
            .shadow(color: .black.opacity(0.52), radius: 7, y: 4)
            .offset(y: baseOffset + effectivePull)
            .contentShape(Rectangle())
            .highPriorityGesture(
                DragGesture(minimumDistance: 6, coordinateSpace: .named("filmBay"))
                    .onChanged { value in
                        isDraggingFilm = true
                        dragPull = min(maxPull, max(0, value.translation.height))
                    }
                    .onEnded { _ in
                        isDraggingFilm = false
                        withAnimation(.spring(response: 0.36, dampingFraction: 0.74)) {
                            dragPull = 0
                        }
                    }
            )
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onCopy)
        .coordinateSpace(name: "filmBay")
        .clipped()
    }

    private func verticalSprockets(amber: Color) -> some View {
        VStack(spacing: 5) {
            ForEach(0..<6, id: \.self) { _ in
                RoundedRectangle(cornerRadius: 1.2)
                    .fill(Color(red: 0.08, green: 0.07, blue: 0.06))
                    .overlay(RoundedRectangle(cornerRadius: 1.2).strokeBorder(amber.opacity(0.24), lineWidth: 0.45))
                    .frame(width: 5.5, height: 6.5)
            }
        }
        .padding(.vertical, 2)
    }
}

/// Ultra-lightweight flat Polaroid mini-card used as the `.onDrag` preview snapshot.
/// Uses already-cached thumbnails with zero GeometryReader, zero offscreen shadows, and
/// zero interactive controls so AppKit grabs the drag bitmap in <0.2 ms with zero hitch.
private struct DragCardThumbnailPreview: View {
    let item: ClipItem
    let scheme: ColorScheme

    var body: some View {
        let paper = scheme == .dark ? Paper.dark : Paper.light
        let ink = scheme == .dark ? Paper.inkDark : Paper.inkLight
        VStack(spacing: 4) {
            Group {
                if item.kind == .image, let url = item.imageURL,
                   let img = Thumbnails.cachedImage(for: url, maxPixel: 720) {
                    Image(nsImage: img)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else {
                    ZStack(alignment: .topLeading) {
                        Paper.indexCard(scheme)
                        Text(item.isEffectiveSecret ? "•••• ••••" : (item.text ?? ""))
                            .font(.system(size: 8.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(ink)
                            .lineLimit(5)
                            .padding(6)
                    }
                }
            }
            .frame(width: 96, height: 82)
            .clipShape(RoundedRectangle(cornerRadius: 2.5, style: .continuous))

            HStack(spacing: 4) {
                Circle()
                    .fill(item.sender.sourcePlatform.sprocketColor)
                    .frame(width: 5, height: 5)
                Text(item.kind == .image ? L10n.tr("图片") : (item.isEffectiveSecret ? L10n.tr("密钥") : L10n.tr("拍立贴")))
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .frame(width: 96)
        }
        .padding(.horizontal, 6)
        .padding(.top, 6)
        .padding(.bottom, 7)
        .background(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(paper)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .strokeBorder(Color.black.opacity(scheme == .dark ? 0.35 : 0.14), lineWidth: 0.75)
        )
    }
}

/// Symmetric, neutral velvet-dark frosted hover pill centered at the bottom of image Polaroids:
/// Left = instant full-image OCR copy into clipboard/tray; Right = expand full image workbench
/// (region OCR, word-split, 7x7 color loupe, and read-aloud).
private struct ImageCardBottomActionPill: View {
    let recognizing: Bool
    let onQuickOCR: () -> Void
    let onExpandWorkbench: () -> Void
    @State private var hoveredSlot: Int? = nil

    var body: some View {
        HStack(spacing: 0) {
            Button(action: onQuickOCR) {
                HStack(spacing: 3.5) {
                    Image(systemName: "text.viewfinder")
                        .font(.system(size: 10, weight: .semibold))
                    if recognizing {
                        Text(L10n.tr("识别中"))
                            .font(.system(size: 10.2, weight: .semibold))
                            .lineLimit(1)
                            .fixedSize()
                        OcrWaveDots()
                    } else {
                        Text(L10n.tr("识字"))
                            .font(.system(size: 10.2, weight: .semibold))
                            .lineLimit(1)
                            .fixedSize()
                    }
                }
                .foregroundStyle(Color.white.opacity(0.95))
                .padding(.horizontal, 9)
                .padding(.vertical, 4.5)
                .background(
                    recognizing
                        ? Color.white.opacity(0.18)
                        : (hoveredSlot == 0 ? Color.white.opacity(0.14) : Color.clear)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(recognizing)
            .onHover { inside in hoveredSlot = inside ? 0 : (hoveredSlot == 0 ? nil : hoveredSlot) }
            .help(L10n.tr("一键离线识字并直接复制到剪贴板与暗盒"))

            Rectangle()
                .fill(Color.white.opacity(0.22))
                .frame(width: 0.75, height: 11)

            Button(action: onExpandWorkbench) {
                HStack(spacing: 3.5) {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 9.5, weight: .semibold))
                    Text(L10n.tr("展开"))
                        .font(.system(size: 10.2, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize()
                }
                .foregroundStyle(Color.white.opacity(0.95))
                .padding(.horizontal, 9)
                .padding(.vertical, 4.5)
                .background(hoveredSlot == 1 ? Color.white.opacity(0.14) : Color.clear)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { inside in hoveredSlot = inside ? 1 : (hoveredSlot == 1 ? nil : hoveredSlot) }
            .help(L10n.tr("展开图片工作台：框选识字 · 炸词 · 7×7 拾色 · 朗读"))
        }
        .background(Color(red: 0.10, green: 0.11, blue: 0.13).opacity(0.76))
        .clipShape(Capsule())
        .overlay(
            Capsule().strokeBorder(
                Color.white.opacity(recognizing ? 0.62 : 0.28),
                lineWidth: 0.85
            )
        )
        .shadow(color: .black.opacity(0.34), radius: 6, y: 2)
        .fixedSize()
    }
}

/// Three-dot wave loading indicator for the OCR "识别中" badge.
struct OcrWaveDots: View {
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            HStack(spacing: 2.5) {
                ForEach(0..<3, id: \.self) { i in
                    let phase = sin(t * 5.2 - Double(i) * 0.72)
                    let lift = CGFloat(max(0, phase)) * -2.6
                    let alpha = 0.42 + 0.58 * ((phase + 1) * 0.5)
                    Circle()
                        .fill(i == 1 ? Paper.accent : Color.white)
                        .frame(width: 3.4, height: 3.4)
                        .opacity(alpha)
                        .offset(y: lift)
                }
            }
            .frame(height: 9)
        }
    }
}

/// Mathematically centered checkmark vector path (zero SF Symbol font-baseline drift).
private struct CenteredCheckmarkGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.minX + rect.width * 0.16, y: rect.minY + rect.height * 0.52))
        p.addLine(to: CGPoint(x: rect.minX + rect.width * 0.42, y: rect.minY + rect.height * 0.78))
        p.addLine(to: CGPoint(x: rect.minX + rect.width * 0.86, y: rect.minY + rect.height * 0.24))
        return p
    }
}
