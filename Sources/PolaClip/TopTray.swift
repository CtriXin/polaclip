import AppKit
import SwiftUI

// MARK: - The floating glass film tray (形态 1)

/// The top-centre tray's content: a top bar with the online device ports,
/// the group switcher, 📌 and ⚙, over a horizontally scrolling strip of
/// Polaroids sized by 卡片尺寸 (小 138 × 166 / 中 164 × 198 / 大 192 × 232 pt).
struct TopTrayView: View {
    @ObservedObject var model: DrawerModel
    @ObservedObject var store: ClipStore
    @ObservedObject var sync: CrossSync
    @ObservedObject private var settings = PolaSettings.shared
    let size: CGSize
    var cardSize: CGSize = PolaroidCardView.traySize
    @ObservedObject var pinboard: Pinboard = .shared
    /// The strip's scroll position, for the ‹ › buttons and the indicator.
    @State private var strip = StripMetrics()
    @State private var hoveringStrip = false
    @State private var thumbDragStart: CGFloat?
    @State private var scrollBarPulse = false
    @State private var scrollFadeTask: Task<Void, Never>?
    @State private var shutterFlashing = false

    var body: some View {
        VStack(spacing: 0) {
            topBar
            Rectangle().fill(Color.primary.opacity(0.07)).frame(height: 0.5).padding(.horizontal, 14)
            stripView
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: TrayLayout.cornerRadius, style: .circular))
        // Specular highlight + luminous hairline, drawn inside the glass instead of on the layer.
        .glassRim(RoundedRectangle(cornerRadius: TrayLayout.cornerRadius, style: .circular))
        .overlay {
            if model.showsDropHint {
                RoundedRectangle(cornerRadius: 20)
                    .strokeBorder(Paper.accent, style: StrokeStyle(lineWidth: 2.5, dash: [7, 5]))
                    .padding(5)
                    .overlay(Text("松手放入并同步到全部设备").font(.system(size: 12, weight: .semibold))
                        .padding(8).background(.ultraThinMaterial, in: Capsule()))
                    .allowsHitTesting(false)
            }
        }
        .overlay {
            if model.pinPrompt != nil {
                PinPromptView(model: model, pinboard: pinboard)
                    .padding(.top, TrayLayout.topBarHeight + 6)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 10)
            }
        }
        .overlay(alignment: .bottom) {
            if !model.multiSelectedIDs.isEmpty {
                BatchActionBar(model: model, store: store)
                    .padding(.bottom, 8)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.24, dampingFraction: 0.82), value: model.multiSelectedIDs.isEmpty)
        .animation(.spring(response: 0.26, dampingFraction: 0.85), value: model.pinPrompt != nil)
        .onDrop(of: DrawerView.dropTypes, isTargeted: $model.drawerDropTargeted) { providers in
            guard model.draggingItemID == nil else { return false }
            if let group = model.shelf.groupName { return model.pinProviders(providers, group: group) }
            model.onDropProviders?(providers, nil)
            return true
        }
        .demoAnchorRoot()
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            BrandMark().frame(width: 16, height: 16)
            ShelfTabs(model: model, store: store, pinboard: pinboard)
                .layoutPriority(1)
            Rectangle().fill(Color.primary.opacity(0.12)).frame(width: 0.75, height: 16)
            DevicePortsBar(model: model, sync: sync, store: store)
                .frame(maxWidth: .infinity, alignment: .leading)
            if model.shelf == .recent { KindSwitcher(model: model) }
            if cardsCoverShutter {
                CompactShutterButton(action: triggerShutter)
                    .transition(.opacity.combined(with: .scale(scale: 0.85)))
            }
            SyncDot(state: sync.state,
                    hasLan: sync.otherDevices.contains(where: \.isLanDirect),
                    hasWarning: !sync.incompatiblePinSyncPeers.isEmpty || (sync.group?.isOwner == true && !sync.relayReportedLeft.isEmpty))
            Button { model.pinned.toggle(); model.onPinChanged?(model.pinned) } label: {
                Image(systemName: model.pinned ? "pin.fill" : "pin")
                    .rotationEffect(.degrees(model.pinned ? 0 : 35))
                    .foregroundStyle(model.pinned ? Paper.vermilion : .secondary)
                    .frame(width: 18, height: 18)
            }
            .buttonStyle(.plain)
            .help(model.pinned ? "已锁钉：暗盒常驻" : "锁钉：保持暗盒展开，便于连续复制")
            Button { model.onOpenSettings?() } label: {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: "gearshape").foregroundStyle(.secondary).frame(width: 18, height: 18)
                    if settings.unreadUpdateBadgeCount > 0 {
                        Circle()
                            .fill(Color(nsColor: .systemBlue))
                            .frame(width: 6, height: 6)
                            .offset(x: 1, y: -1)
                    }
                }
            }
            .buttonStyle(.plain)
            .help(settings.unreadUpdateBadgeCount > 0 ? "设置（有 \(settings.unreadUpdateBadgeCount) 项新改动）" : "设置")
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 7)
        .frame(height: TrayLayout.topBarHeight - 0.5)
    }

    /// Deterministic strip width from real item count so `LazyHStack` never hides overflow arrows/scrollbar.
    static func stripContentWidth(itemCount: Int, cardWidth: CGFloat,
                                  spacing: CGFloat = 18, horizontalPadding: CGFloat = 22) -> CGFloat {
        guard itemCount > 0 else { return 0 }
        return CGFloat(itemCount) * cardWidth
            + CGFloat(max(0, itemCount - 1)) * spacing
            + horizontalPadding * 2
    }

    private var currentSlotCount: Int {
        model.visibleItems(store).count + (model.shelf.groupName != nil ? 1 : 0)
    }

    /// True once cards extend into the right-hand camera shutter zone (so the large etched-body
    /// shutter yields cleanly to the compact top-bar shutter button and never overlaps cards).
    private var cardsCoverShutter: Bool {
        Self.stripContentWidth(itemCount: currentSlotCount, cardWidth: cardSize.width) > size.width - 116
    }

    private func triggerShutter() {
        withAnimation(.easeOut(duration: 0.08)) { shutterFlashing = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) {
            withAnimation(.easeOut(duration: 0.16)) { shutterFlashing = false }
            model.onCaptureScreenshot?()
        }
    }

    private var stripView: some View {
        let items = model.visibleItems(store)
        let card = cardSize
        let slotCount = items.count + (model.shelf.groupName != nil ? 1 : 0)
        let expectedWidth = Self.stripContentWidth(itemCount: slotCount, cardWidth: card.width)
        let effectiveStrip = StripMetrics(
            offset: strip.offset,
            contentWidth: max(strip.contentWidth, expectedWidth),
            visibleWidth: size.width
        )
        let mouseControls = model.prefersMouseScrollControls
        let showBodyShutter = !cardsCoverShutter && model.pinPrompt == nil
        return ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .center, spacing: 18) {
                    if let group = model.shelf.groupName {
                        AddPinnedCard(width: card.width, height: card.height) { model.beginManualAdd(group: group) }
                        if items.isEmpty {
                            Text("右键「最近」里的卡片 › 收入常驻分组，\n或直接把卡片拖到上方的分组标签上")
                                .font(.system(size: 11)).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                                .frame(height: card.height)
                        }
                    } else if items.isEmpty {
                        EmptyDrawer().frame(width: size.width - 40, height: card.height)
                    }
                    ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                        PolaroidCardView(item: item, model: model, index: idx, width: card.width, fixedHeight: card.height)
                            .background(DemoAnchor(key: DemoMode.cardAnchor(idx)))
                            .id(item.id)
                            .opacity(model.presented ? 1 : 0)
                            .offset(y: model.presented ? 0 : -16)
                            .scaleEffect(model.presented ? 1 : 0.94, anchor: .top)
                            .animation(.spring(response: 0.32, dampingFraction: 0.74).delay(Double(min(idx, 10)) * 0.035),
                                       value: model.presented)
                            .transition(.asymmetric(insertion: .move(edge: .leading).combined(with: .opacity),
                                                    removal: .opacity))
                    }
                }
                .padding(.horizontal, 22)
                .padding(.top, TrayLayout.stripTopPadding)
                .padding(.bottom, TrayLayout.stripBottomPadding)
                .animation(.spring(response: 0.4, dampingFraction: 0.8), value: items.map(\.id))
                .background(GeometryReader { g in
                    Color.clear.preference(key: StripFrameKey.self, value: g.frame(in: .named(StripFrameKey.space)))
                })
                .background(EnclosingScrollViewFinder { sv in
                    model.stripScroller.onMetricsChange = { offset, contentW, visibleW in
                        let next = StripMetrics(
                            offset: max(0, offset),
                            contentWidth: max(contentW, Self.stripContentWidth(itemCount: model.visibleItems(store).count + (model.shelf.groupName != nil ? 1 : 0), cardWidth: cardSize.width)),
                            visibleWidth: visibleW > 0 ? visibleW : size.width
                        )
                        if abs(next.offset - strip.offset) > 0.5 { pulseScrollBar() }
                        if next != strip { strip = next }
                    }
                    model.stripScroller.attach(sv)
                })
            }
            .coordinateSpace(name: StripFrameKey.space)
            .background {
                PolaroidBodyEtch(
                    itemCount: items.count,
                    limit: store.limit,
                    flashPulse: shutterFlashing
                )
                .allowsHitTesting(false)
            }
            .overlay(alignment: .bottomTrailing) {
                if showBodyShutter {
                    PolaroidShutterButton(action: triggerShutter)
                        .padding(.trailing, 24)
                        .padding(.bottom, 22)
                        .transition(.opacity.combined(with: .scale(scale: 0.9)))
                }
            }
            .animation(.easeOut(duration: 0.18), value: showBodyShutter)
            .onPreferenceChange(StripFrameKey.self) { frame in
                // Keep contentWidth updated from SwiftUI layout while preserving real AppKit scroll offset.
                let realOffset = model.stripScroller.liveOffset ?? max(0, -frame.minX)
                let m = StripMetrics(offset: realOffset, contentWidth: frame.width, visibleWidth: size.width)
                if m != strip { strip = m }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSScroller.preferredScrollerStyleDidChangeNotification)) { _ in
                model.prefersMouseScrollControls = (NSScroller.preferredScrollerStyle == .legacy)
            }
            .overlay(alignment: .leading) {
                if effectiveStrip.canPageBack {
                    TrayPageButton(systemName: "chevron.left", help: "向左翻页（鼠标滚轮也可左右滚动）", prominent: mouseControls) {
                        page(-1, items: items, metrics: effectiveStrip, proxy: proxy)
                    }
                    .padding(.leading, 8)
                    .transition(.opacity.combined(with: .scale(scale: 0.85)))
                }
            }
            .overlay(alignment: .trailing) {
                if effectiveStrip.canPageForward {
                    TrayPageButton(systemName: "chevron.right", help: "向右翻页（鼠标滚轮也可左右滚动）", prominent: mouseControls) {
                        page(1, items: items, metrics: effectiveStrip, proxy: proxy)
                    }
                    .padding(.trailing, 8)
                    .transition(.opacity.combined(with: .scale(scale: 0.85)))
                }
            }
            .overlay(alignment: .bottom) { scrollIndicator(metrics: effectiveStrip) }
            .overlay(alignment: .bottom) {
                if model.multiSelectedIDs.isEmpty && !items.isEmpty {
                    let hideForScroll = effectiveStrip.overflows && (hoveringStrip || thumbDragStart != nil || scrollBarPulse)
                    Text("⌘ 点击多选 · ⇧ 连选 · 拖出可直接发多张")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(.tertiary)
                        .padding(.bottom, 3.5)
                        .opacity(hideForScroll ? 0 : 1)
                        .animation(.easeOut(duration: 0.16), value: hideForScroll)
                        .allowsHitTesting(false)
                }
            }
            .animation(.easeOut(duration: 0.16), value: effectiveStrip.canPageBack)
            .animation(.easeOut(duration: 0.16), value: effectiveStrip.canPageForward)
            .onHover { hoveringStrip = $0 }
            .onDisappear { scrollFadeTask?.cancel(); scrollFadeTask = nil }
            .onChange(of: model.selectedID) { _, id in
                guard let id else { return }
                withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(id, anchor: .center) }
            }
        }
        .help("⌘ 点击多选 · ⇧ 连选 · 鼠标滚轮左右滚动 · ⌘1–9 复制 · ←→ 选择 · Tab / ⇧Tab 或 ⌘[ / ⌘] 切换分组 · ⌥ 翻看密钥 · 右键收入常驻 · Esc 收起")
    }
}

extension TopTrayView {
    fileprivate func pulseScrollBar() {
        scrollBarPulse = true
        scrollFadeTask?.cancel()
        scrollFadeTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_100_000_000)
            guard !Task.isCancelled else { return }
            scrollBarPulse = false
        }
    }

    /// ‹ / ›: about 75% of the visible strip (3–4 prints), animated.
    fileprivate func page(_ direction: Int, items: [ClipItem], metrics: StripMetrics, proxy: ScrollViewProxy) {
        if model.stripScroller.page(direction) {
            pulseScrollBar()
            return
        }
        // Fallback without the AppKit scroll view: jump by whole cards.
        guard !items.isEmpty else { return }
        let target = StripScroller.pagedOffset(from: metrics.offset, direction: direction, metrics: metrics)
        let pitch = cardSize.width + 18
        let idx = min(max(0, Int((target / pitch).rounded())), items.count - 1)
        pulseScrollBar()
        withAnimation(.easeInOut(duration: 0.3)) { proxy.scrollTo(items[idx].id, anchor: .leading) }
    }

    /// A slim draggable capsule at the bottom of the strip. Auto-hides at rest on all Macs
    /// (never forced permanent by macOS `AppleShowScrollBars = Always`) and smoothly reveals on hover or scroll.
    @ViewBuilder fileprivate func scrollIndicator(metrics: StripMetrics) -> some View {
        if metrics.overflows {
            let showBar = hoveringStrip || thumbDragStart != nil || scrollBarPulse
            let barHeight: CGFloat = thumbDragStart != nil ? 5 : 3.5
            GeometryReader { g in
                let track = max(1, g.size.width)
                let thumb = metrics.thumbWidth(track: track)
                let x = metrics.thumbOffset(track: track)
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.07))
                    Capsule().fill(Color.primary.opacity(thumbDragStart != nil ? 0.52 : 0.32))
                        .frame(width: thumb)
                        .offset(x: x)
                        .animation(thumbDragStart == nil ? .easeOut(duration: 0.16) : nil, value: x)
                        .gesture(DragGesture(minimumDistance: 0)
                            .onChanged { v in
                                let start = thumbDragStart ?? metrics.offset
                                if thumbDragStart == nil { thumbDragStart = start }
                                let travel = max(1, track - thumb)
                                let perPoint = metrics.maxOffset / travel
                                model.stripScroller.scroll(to: start + v.translation.width * perPoint, duration: 0)
                            }
                            .onEnded { _ in thumbDragStart = nil })
                }
                .frame(height: barHeight)
                .frame(maxHeight: .infinity, alignment: .center)
            }
            .frame(height: 12)
            .padding(.horizontal, 48)
            .padding(.bottom, 3)
            .opacity(showBar ? 1 : 0)
            .animation(.easeOut(duration: 0.18), value: showBar)
            .allowsHitTesting(showBar)
            .help("拖动滚动条横向浏览 · 鼠标滚轮也可左右翻看")
        }
    }
}

/// The strip document's frame inside the scroll view.
struct StripFrameKey: PreferenceKey {
    static let space = "PolaClip.trayStrip"
    static let defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) { value = nextValue() }
}

/// Where the film strip is scrolled, in points.
struct StripMetrics: Equatable {
    var offset: CGFloat = 0
    var contentWidth: CGFloat = 0
    var visibleWidth: CGFloat = 0

    /// Slack before the buttons appear, so rounding never flashes them.
    static let slack: CGFloat = 4

    var maxOffset: CGFloat { max(0, contentWidth - visibleWidth) }
    var overflows: Bool { maxOffset > Self.slack }
    var canPageBack: Bool { overflows && offset > Self.slack }
    var canPageForward: Bool { overflows && offset < maxOffset - Self.slack }

    func thumbWidth(track: CGFloat) -> CGFloat {
        guard contentWidth > 0 else { return track }
        return min(track, max(28, track * visibleWidth / contentWidth))
    }

    func thumbOffset(track: CGFloat) -> CGFloat {
        guard maxOffset > 0 else { return 0 }
        return (track - thumbWidth(track: track)) * min(1, max(0, offset / maxOffset))
    }
}

/// Animates the top tray's AppKit scroll view directly: smooth paging for
/// ‹ ›, smooth wheel ticks, and live thumb drags.
@MainActor
final class StripScroller {
    weak var scrollView: NSScrollView?
    /// Called with `(offset, contentWidth, visibleWidth)` whenever AppKit's clip view scrolls.
    var onMetricsChange: ((CGFloat, CGFloat, CGFloat) -> Void)?
    private var boundsObserver: NSObjectProtocol?
    private weak var observedClipView: NSClipView?
    /// Where an in-flight animation is heading, so quick wheel ticks add up
    /// instead of restarting from wherever the animation happens to be.
    private var target: CGFloat?
    private var settlesAt: TimeInterval = 0

    var liveOffset: CGFloat? {
        guard let sv = scrollView else { return nil }
        return max(0, sv.contentView.bounds.origin.x)
    }

    func attach(_ sv: NSScrollView?) {
        scrollView = sv
        let clip = sv?.contentView
        if clip !== observedClipView {
            if let obs = boundsObserver { NotificationCenter.default.removeObserver(obs); boundsObserver = nil }
            observedClipView = clip
            if let clip {
                clip.postsBoundsChangedNotifications = true
                boundsObserver = NotificationCenter.default.addObserver(
                    forName: NSView.boundsDidChangeNotification, object: clip, queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated { self?.emitMetrics() }
                }
            }
        }
        emitMetrics()
    }

    private func emitMetrics(overrideOffset: CGFloat? = nil) {
        guard let sv = scrollView else { return }
        let visible = sv.contentView.bounds.width
        let content = sv.documentView?.frame.width ?? 0
        let offset = overrideOffset ?? max(0, sv.contentView.bounds.origin.x)
        onMetricsChange?(offset, content, visible)
    }

    /// One page = 75% of the visible strip.
    nonisolated static let pageFraction: CGFloat = 0.75
    /// Points per wheel line: one notch ≈ a third of a print.
    nonisolated static let pointsPerWheelLine: CGFloat = 56
    /// How many lines one accelerated tick may count for.
    nonisolated static let maxWheelLines: CGFloat = 8
    nonisolated static let wheelDuration: TimeInterval = 0.16
    nonisolated static let pageDuration: TimeInterval = 0.32

    nonisolated static func pagedOffset(from offset: CGFloat, direction: Int, metrics: StripMetrics) -> CGFloat {
        clamp(offset + CGFloat(direction.signum()) * metrics.visibleWidth * pageFraction, max: metrics.maxOffset)
    }

    /// Horizontal travel for a line-based (mouse wheel) delta: never a
    /// dead tick, never a wild jump.
    nonisolated static func wheelTravel(lines: CGFloat) -> CGFloat {
        guard lines != 0 else { return 0 }
        let n = min(max(abs(lines), 0.6), maxWheelLines)
        return (lines > 0 ? -1 : 1) * n * pointsPerWheelLine
    }

    nonisolated static func clamp(_ x: CGFloat, max maxOffset: CGFloat) -> CGFloat { min(max(0, x), max(0, maxOffset)) }

    private var maxOffset: CGFloat {
        guard let sv = scrollView, let doc = sv.documentView else { return 0 }
        return max(0, doc.frame.width - sv.contentView.bounds.width)
    }

    private var current: CGFloat {
        let now = ProcessInfo.processInfo.systemUptime
        if let target, now < settlesAt { return target }
        return scrollView?.contentView.bounds.origin.x ?? 0
    }

    /// Pages left (-1) or right (+1). False when there is no scroll view.
    @discardableResult
    func page(_ direction: Int) -> Bool {
        guard let sv = scrollView else { return false }
        let visible = sv.contentView.bounds.width
        scroll(to: current + CGFloat(direction.signum()) * visible * Self.pageFraction, duration: Self.pageDuration)
        return true
    }

    /// A mouse-wheel tick over the strip. False when not handled.
    func wheel(lines: CGFloat) -> Bool {
        guard scrollView != nil, maxOffset > 0 else { return false }
        scroll(to: current + Self.wheelTravel(lines: lines), duration: Self.wheelDuration)
        return true
    }

    /// Whether a window point lies over the strip.
    func contains(windowPoint p: CGPoint) -> Bool {
        guard let sv = scrollView, sv.window != nil else { return false }
        return sv.bounds.contains(sv.convert(p, from: nil))
    }

    func scroll(to x: CGFloat, duration: TimeInterval) {
        guard let sv = scrollView else { return }
        let clip = sv.contentView
        let goal = Self.clamp(x, max: maxOffset).rounded()
        let origin = NSPoint(x: goal, y: clip.bounds.origin.y)
        if duration <= 0 {
            target = nil
            clip.setBoundsOrigin(origin)
            sv.reflectScrolledClipView(clip)
            emitMetrics(overrideOffset: goal)
            return
        }
        target = goal
        settlesAt = ProcessInfo.processInfo.systemUptime + duration
        emitMetrics(overrideOffset: goal)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = duration
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            ctx.allowsImplicitAnimation = true
            clip.animator().setBoundsOrigin(origin)
        } completionHandler: {
            MainActor.assumeIsolated {
                sv.reflectScrolledClipView(clip)
                self.emitMetrics()
            }
        }
    }
}

/// Finds the AppKit scroll view SwiftUI's `ScrollView` is hosted in.
struct EnclosingScrollViewFinder: NSViewRepresentable {
    let found: (NSScrollView?) -> Void

    func makeNSView(context: Context) -> NSView { Probe(found: found) }
    func updateNSView(_ view: NSView, context: Context) {
        (view as? Probe)?.found = found
        DispatchQueue.main.async { found(view.enclosingScrollView) }
    }

    final class Probe: NSView {
        var found: (NSScrollView?) -> Void
        init(found: @escaping (NSScrollView?) -> Void) {
            self.found = found
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { fatalError() }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window != nil else { return }
                self.found(self.enclosingScrollView)
            }
        }
    }
}

/// The frosted ‹ / › paging button on the strip's inner edge.
struct TrayPageButton: View {
    let systemName: String
    let help: String
    var prominent: Bool = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(Color.primary.opacity(hovering ? 0.92 : (prominent ? 0.82 : 0.62)))
                .frame(width: prominent ? 32 : 30, height: prominent ? 32 : 30)
                .background(.regularMaterial, in: Circle())
                .overlay(Circle().strokeBorder(Color.primary.opacity(prominent ? 0.22 : 0.14), lineWidth: 0.8))
                .shadow(color: .black.opacity(hovering ? 0.24 : (prominent ? 0.18 : 0.14)), radius: hovering ? 6 : 3.5, y: 1.5)
                .scaleEffect(hovering ? 1.06 : 1)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .help(help)
    }
}

/// The group switcher: every kind, or just photos / text / links / secrets.
struct KindSwitcher: View {
    @ObservedObject var model: DrawerModel

    private static let options: [(ClipKind?, String, String)] = [
        (nil, "全部", "square.grid.2x2"),
        (.image, "照片", "photo"),
        (.text, "文字", "text.alignleft"),
        (.link, "链接", "link"),
        (.secret, "密钥", "key"),
    ]

    var body: some View {
        let current = Self.options.first { $0.0 == model.kindFilter } ?? Self.options[0]
        Menu {
            ForEach(Self.options, id: \.1) { opt in
                Button { model.kindFilter = opt.0 } label: { Label(opt.1, systemImage: opt.2) }
            }
        } label: {
            HStack(spacing: 3) {
                Image(systemName: current.2).font(.system(size: 10, weight: .semibold))
                Text(current.1).font(.system(size: 11, weight: .semibold))
            }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.visible)
        .fixedSize()
        .help("按类型分组查看")
    }
}

// MARK: - The top-centre zone on the real screen

/// The top zone, drawn on the real screen: invisible day to day except a
/// thin dwell fill; in Settings a vermilion translucent bar, its dashed hit
/// area, resize ticks and a breathing red/orange viewfinder dot.
final class TopHandleView: NSView {
    var zone: TopZone? { didSet { needsDisplay = true } }
    /// The contour this screen's glow hugs (notch U / island ring / bar),
    /// global coordinates.
    var glow: TopGlowGeometry? { didSet { needsDisplay = true } }
    var adjusting = false { didSet { needsDisplay = true } }
    /// 0…1 while the pointer dwells.
    var progress: Double = 0 { didSet { needsDisplay = true } }
    var phase: CGFloat = 0 { didSet { if adjusting { needsDisplay = true } } }

    override var isFlipped: Bool { false }
    override var isOpaque: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        guard let zone, let window else { return }
        let wf = window.frame
        func local(_ r: CGRect) -> CGRect { r.offsetBy(dx: -wf.minX, dy: -wf.minY) }
        let ctx = NSGraphicsContext.current?.cgContext
        let accent = EdgeHandleView.adjustAccent
        let bar = local(zone.visualRect)

        if adjusting {
            let band = CGRect(x: bar.minX, y: bounds.maxY - 8, width: bar.width, height: 8)
            ctx?.saveGState()
            ctx?.setShadow(offset: .zero, blur: 14, color: accent.withAlphaComponent(0.9).cgColor)
            accent.withAlphaComponent(0.42).setFill()
            NSBezierPath(roundedRect: band, xRadius: 4, yRadius: 4).fill()
            ctx?.restoreGState()
            accent.withAlphaComponent(0.88).setFill()
            NSBezierPath(roundedRect: band.insetBy(dx: 3, dy: 2.5), xRadius: 1.5, yRadius: 1.5).fill()

            // Resize ticks at both ends.
            accent.setStroke()
            for x in [bar.minX, bar.maxX] {
                let tick = NSBezierPath()
                tick.lineWidth = 2
                tick.lineCapStyle = .round
                tick.move(to: NSPoint(x: x, y: bounds.maxY - 1))
                tick.line(to: NSPoint(x: x, y: bounds.maxY - 22))
                tick.stroke()
            }
            // Dashed hit area (plus the drag catch reach below it).
            let hit = local(zone.hitRect).intersection(bounds)
            let outline = NSBezierPath(rect: CGRect(x: hit.minX + 0.5, y: hit.minY - 22, width: hit.width - 1, height: hit.height + 21))
            outline.lineWidth = 1
            outline.setLineDash([3, 3], count: 2, phase: 0)
            accent.withAlphaComponent(0.55).setStroke()
            outline.stroke()

            // Breathing red/orange viewfinder dot under the bar's centre.
            let pulse = 0.5 + 0.5 * sin(phase)
            let d: CGFloat = 5 + 2 * pulse
            let c = CGPoint(x: bar.midX, y: bounds.maxY - 14)
            let color = NSColor.shutterVermilion.blended(withFraction: pulse * 0.6, of: .filmAmber) ?? .shutterVermilion
            ctx?.saveGState()
            ctx?.setShadow(offset: .zero, blur: 5 + 5 * pulse, color: color.withAlphaComponent(0.9).cgColor)
            color.setFill()
            NSBezierPath(ovalIn: CGRect(x: c.x - d / 2, y: c.y - d / 2, width: d, height: d)).fill()
            ctx?.restoreGState()
            // The resolved top-glow shape (notch U / island ring / bar), faint.
            if let glow, let ctx {
                TopGlowRenderer.drawOutline(ctx, glow.offsetBy(dx: -wf.minX, dy: -wf.minY),
                                            color: TopGlowRenderer.traceBloom, alpha: 0.55 + 0.25 * pulse)
            }
        } else if progress > 0 {
            if let glow, let ctx {
                // The contour glow traces outward from the bottom centre.
                TopGlowRenderer.drawTrace(ctx, glow.offsetBy(dx: -wf.minX, dy: -wf.minY), progress: progress)
            } else {
                // A whisper-thin fill growing out from the centre while dwelling.
                let w = bar.width * CGFloat(progress)
                let fill = CGRect(x: bar.midX - w / 2, y: bounds.maxY - 2.5, width: w, height: 2.5)
                ctx?.saveGState()
                ctx?.setShadow(offset: .zero, blur: 6, color: accent.withAlphaComponent(0.8).cgColor)
                accent.withAlphaComponent(0.35 + 0.5 * CGFloat(progress)).setFill()
                NSBezierPath(roundedRect: fill, xRadius: 1.25, yRadius: 1.25).fill()
                ctx?.restoreGState()
            }
        }
    }
}

/// A click-through strip over the top of one screen holding the zone view.
/// Tall enough to reach below a notch with its bloom, at `.statusBar + 1`
/// so it paints crisply over the menu bar beside the notch.
final class TopHandlePanel: NSPanel {
    /// Minimum strip height; notched screens get `safeAreaTop + 22`.
    static let minStripHeight: CGFloat = 52
    static let windowLevel = DemoMode.level(NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1))
    let handleView = TopHandleView()

    init(zone: TopZone, glow: TopGlowGeometry? = nil, safeAreaTop: CGFloat = 0) {
        super.init(contentRect: Self.frame(for: zone, glow: glow, safeAreaTop: safeAreaTop),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        level = Self.windowLevel
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        animationBehavior = .none
        handleView.frame = NSRect(origin: .zero, size: frame.size)
        handleView.autoresizingMask = [.width, .height]
        contentView = handleView
        handleView.zone = zone
        handleView.glow = glow
    }

    func update(zone: TopZone, glow: TopGlowGeometry? = nil, safeAreaTop: CGFloat = 0) {
        setFrame(Self.frame(for: zone, glow: glow, safeAreaTop: safeAreaTop), display: false)
        handleView.zone = zone
        handleView.glow = glow
    }

    static func stripHeight(safeAreaTop: CGFloat) -> CGFloat {
        max(minStripHeight, safeAreaTop + 22)
    }

    /// The zone span (±30 pt) united with the glow and its bloom, kept on
    /// the screen, flush with its top.
    static func frame(for zone: TopZone, glow: TopGlowGeometry? = nil, safeAreaTop: CGFloat = 0) -> NSRect {
        let s = zone.screenFrame
        var minX = zone.minX - 30
        var maxX = zone.maxX + 30
        var height = stripHeight(safeAreaTop: safeAreaTop)
        if let glow {
            let b = glow.paintBounds
            minX = min(minX, b.minX)
            maxX = max(maxX, b.maxX)
            height = max(height, s.maxY - b.minY)
        }
        minX = max(s.minX, minX)
        maxX = min(s.maxX, maxX)
        return NSRect(x: minX, y: s.maxY - height, width: maxX - minX, height: height)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

// MARK: - Borderless full-body frosted Polaroid etch & interactive shutter

/// Borderless translucent camera body etch integrated directly onto the frosted TopTray glass
/// (no inner card box, no rainbow stripe). Adapts naturally to light/dark/colored backgrounds,
/// and cards seamlessly float over it as the strip fills.
struct PolaroidBodyEtch: View {
    let itemCount: Int
    let limit: Int
    let flashPulse: Bool
    @Environment(\.colorScheme) private var scheme

    private var strokeTint: Color { scheme == .dark ? Color.white : Color.black }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .trailing) {
                // Subtle translucent Fresnel flash glass ribs + large architectural etched lens
                // (outer barrel bleeds gracefully past the tray's top/bottom edges for full-body scale).
                HStack(spacing: 26) {
                    fresnelFlash
                    etchedLens
                }
                .padding(.trailing, 108)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)

                // Far right: viewfinder with live frame count + debossed PolaClip spec mark
                VStack(alignment: .trailing, spacing: 0) {
                    viewfinder
                    Spacer(minLength: 6)
                    VStack(alignment: .trailing, spacing: 1) {
                        Text("PolaClip")
                            .font(.system(size: 12, weight: .heavy, design: .rounded))
                            .foregroundStyle(strokeTint.opacity(scheme == .dark ? 0.16 : 0.14))
                        Text(String(format: "I-TYPE · %02d/%02d", itemCount, limit))
                            .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                            .tracking(0.8)
                            .foregroundStyle(strokeTint.opacity(scheme == .dark ? 0.24 : 0.22))
                    }
                    .padding(.trailing, 62)
                }
                .padding(.top, 16)
                .padding(.bottom, 18)
                .padding(.trailing, 22)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
        }
    }

    private var fresnelFlash: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(flashPulse ? Color.white.opacity(0.75) : strokeTint.opacity(scheme == .dark ? 0.045 : 0.035))
            HStack(spacing: 3) {
                ForEach(0..<6, id: \.self) { _ in
                    Capsule()
                        .fill(scheme == .dark ? Color.white.opacity(flashPulse ? 0.85 : 0.12) : Color.black.opacity(flashPulse ? 0.05 : 0.065))
                        .frame(width: 1.5)
                }
            }
            .padding(.vertical, 6)
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(strokeTint.opacity(scheme == .dark ? 0.15 : 0.11), lineWidth: 1.0)
        }
        .frame(width: 34, height: 92)
        .shadow(color: flashPulse ? Color.white.opacity(0.65) : .clear, radius: 16)
        .animation(.easeOut(duration: 0.14), value: flashPulse)
    }

    private var etchedLens: some View {
        ZStack {
            Circle()
                .strokeBorder(strokeTint.opacity(scheme == .dark ? 0.12 : 0.085), lineWidth: 1.6)
                .frame(width: 196, height: 196)
            Circle()
                .strokeBorder(
                    strokeTint.opacity(scheme == .dark ? 0.12 : 0.085),
                    style: StrokeStyle(lineWidth: 1.0, dash: [4, 4])
                )
                .background(
                    Circle().fill(
                        RadialGradient(
                            colors: [
                                Color.white.opacity(scheme == .dark ? 0.08 : 0.28),
                                strokeTint.opacity(scheme == .dark ? 0.12 : 0.03),
                                .clear
                            ],
                            center: .topLeading, startRadius: 6, endRadius: 74
                        )
                    )
                )
                .frame(width: 142, height: 142)
            Circle()
                .strokeBorder(strokeTint.opacity(scheme == .dark ? 0.15 : 0.10), lineWidth: 1.1)
                .background(
                    Circle().fill(
                        RadialGradient(
                            colors: [
                                Color.white.opacity(scheme == .dark ? 0.15 : 0.44),
                                strokeTint.opacity(scheme == .dark ? 0.18 : 0.055)
                            ],
                            center: .topLeading, startRadius: 3, endRadius: 40
                        )
                    )
                )
                .frame(width: 76, height: 76)
        }
        .frame(width: 196, height: 196)
    }

    private var viewfinder: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(strokeTint.opacity(scheme == .dark ? 0.22 : 0.06))
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(strokeTint.opacity(scheme == .dark ? 0.16 : 0.11), lineWidth: 1.1)
                )
            RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                .strokeBorder(strokeTint.opacity(scheme == .dark ? 0.18 : 0.12), lineWidth: 0.9)
                .frame(width: 22, height: 22)
                .overlay {
                    Text(String(format: "%02d", itemCount))
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundStyle(strokeTint.opacity(scheme == .dark ? 0.48 : 0.40))
                }
        }
        .frame(width: 38, height: 38)
    }
}

/// Large tactile vermilion shutter button shown on the right camera body when space is open.
struct PolaroidShutterButton: View {
    let action: () -> Void
    @State private var hovering = false
    @State private var pressed = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button {
            pressed = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.09) {
                pressed = false
                action()
            }
        } label: {
            VStack(spacing: 4) {
                ZStack {
                    Circle()
                        .fill(scheme == .dark ? Color.white.opacity(0.08) : Color.white.opacity(0.45))
                        .overlay(
                            Circle().strokeBorder(
                                (scheme == .dark ? Color.white : Color.black).opacity(hovering ? 0.22 : 0.11),
                                lineWidth: 1.1
                            )
                        )
                        .frame(width: 38, height: 38)
                        .shadow(color: .black.opacity(scheme == .dark ? 0.35 : 0.10), radius: 5, y: 2)
                    Circle()
                        .fill(
                            RadialGradient(
                                colors: [Color(red: 1.0, green: 0.48, blue: 0.35), Paper.vermilion, Color(red: 0.85, green: 0.25, blue: 0.12)],
                                center: .topLeading, startRadius: 2, endRadius: 20
                            )
                        )
                        .frame(width: 26, height: 26)
                        .scaleEffect(pressed ? 0.88 : (hovering ? 1.05 : 1.0))
                        .shadow(color: Paper.vermilion.opacity(hovering ? 0.45 : 0.28), radius: hovering ? 6 : 3, y: 1)
                }
                Text("截屏")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary.opacity(hovering ? 0.9 : 0.55))
            }
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.spring(response: 0.2, dampingFraction: 0.65), value: hovering)
        .animation(.spring(response: 0.16, dampingFraction: 0.6), value: pressed)
        .help("快门截图：自动收起暗盒并呼出系统十字框选截屏，松手即入盒并同步")
    }
}

/// Compact vermilion shutter circle with crisp outer camera ring shown in the top bar once cards fill the tray.
struct CompactShutterButton: View {
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .strokeBorder(Color.primary.opacity(hovering ? 0.68 : 0.42), lineWidth: 1.5)
                    .background(Circle().fill(Color.primary.opacity(hovering ? 0.08 : 0.02)))
                    .frame(width: 19, height: 19)
                Circle()
                    .fill(Paper.vermilion)
                    .frame(width: 11, height: 11)
                    .scaleEffect(hovering ? 1.1 : 1.0)
                    .shadow(color: Paper.vermilion.opacity(hovering ? 0.45 : 0.2), radius: 2.5)
            }
            .frame(width: 22, height: 22)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.14), value: hovering)
        .help("快门截图：自动收起暗盒并呼出系统框选截屏，松手即入盒并同步")
    }
}
