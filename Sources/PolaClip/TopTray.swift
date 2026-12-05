import AppKit
import SwiftUI

@MainActor
final class TopBarTooltipController: ObservableObject {
    static let shared = TopBarTooltipController()
    @Published private(set) var dismissToken: UInt64 = 0
    @Published var suppressed: Bool = false

    private var mountCount = 0
    private var eventMonitor: Any?
    private var menuObserver: NSObjectProtocol?

    func dismissAll() {
        dismissToken &+= 1
    }

    func registerLayer() {
        mountCount += 1
        guard mountCount == 1 else { return }
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { event in
            MainActor.assumeIsolated {
                TopBarTooltipController.shared.dismissAll()
            }
            return event
        }
        menuObserver = NotificationCenter.default.addObserver(
            forName: NSMenu.didBeginTrackingNotification,
            object: nil,
            queue: .main
        ) { _ in
            Task { @MainActor in
                TopBarTooltipController.shared.dismissAll()
            }
        }
    }

    func unregisterLayer() {
        mountCount = max(0, mountCount - 1)
        guard mountCount == 0 else { return }
        if let eventMonitor {
            NSEvent.removeMonitor(eventMonitor)
            self.eventMonitor = nil
        }
        if let menuObserver {
            NotificationCenter.default.removeObserver(menuObserver)
            self.menuObserver = nil
        }
    }
}

struct KindMenuAnchorPreferenceKey: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? = nil

    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        if let next = nextValue() { value = next }
    }
}

struct TopBarHoverTooltipEntry: Equatable {
    let id: UUID
    let title: String
    let detail: String
    let anchor: Anchor<CGRect>

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
}

struct TopBarHoverTooltipPreferenceKey: PreferenceKey {
    static var defaultValue: [TopBarHoverTooltipEntry] = []

    static func reduce(value: inout [TopBarHoverTooltipEntry], nextValue: () -> [TopBarHoverTooltipEntry]) {
        value.append(contentsOf: nextValue())
    }
}

private struct TopBarHoverTooltipModifier: ViewModifier {
    let title: String
    let detail: String
    @ObservedObject private var controller = TopBarTooltipController.shared
    @State private var visible = false
    @State private var hovering = false
    @State private var suppressedUntilExit = false
    @State private var showTask: Task<Void, Never>?
    @State private var id = UUID()

    func body(content: Content) -> some View {
        content
            .onHover { isHovering in
                showTask?.cancel()
                showTask = nil
                hovering = isHovering
                if isHovering {
                    visible = false
                    guard !suppressedUntilExit, !controller.suppressed else { return }
                    showTask = Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 1_200_000_000)
                        guard !Task.isCancelled, hovering, !suppressedUntilExit, !controller.suppressed else { return }
                        withAnimation(.easeOut(duration: 0.14)) { visible = true }
                    }
                } else {
                    suppressedUntilExit = false
                    visible = false
                }
            }
            .onChange(of: controller.dismissToken) { _ in
                showTask?.cancel()
                showTask = nil
                visible = false
                if hovering { suppressedUntilExit = true }
            }
            .onChange(of: controller.suppressed) { isSuppressed in
                if isSuppressed {
                    showTask?.cancel()
                    showTask = nil
                    visible = false
                }
            }
            .simultaneousGesture(TapGesture().onEnded {
                showTask?.cancel()
                showTask = nil
                suppressedUntilExit = true
                visible = false
            })
            .anchorPreference(key: TopBarHoverTooltipPreferenceKey.self, value: .bounds) { anchor in
                (visible && !controller.suppressed) ? [TopBarHoverTooltipEntry(id: id, title: title, detail: detail, anchor: anchor)] : []
            }
            .onDisappear {
                showTask?.cancel()
                showTask = nil
                hovering = false
                suppressedUntilExit = false
                visible = false
            }
    }
}

extension View {
    func topBarHoverTooltip(title: String, detail: String) -> some View {
        modifier(TopBarHoverTooltipModifier(title: title, detail: detail))
    }
}

struct TopBarHoverTooltipLayer: View {
    let entries: [TopBarHoverTooltipEntry]
    @ObservedObject private var controller = TopBarTooltipController.shared
    @Environment(\.colorScheme) private var scheme

    private var fill: Color { scheme == .dark ? color(0x1B1C20) : color(0xFAF8F4) }
    private var edge: Color { scheme == .dark ? .white.opacity(0.18) : .black.opacity(0.16) }
    private var ink: Color { scheme == .dark ? color(0xF5F3EE) : color(0x181715) }
    private var detailInk: Color { scheme == .dark ? color(0xA8A49D) : color(0x4E4A44) }

    var body: some View {
        GeometryReader { proxy in
            if !controller.suppressed, let entry = entries.last, proxy.size.width > 20 {
                let rect = proxy[entry.anchor]
                let titleWidth = (entry.title as NSString).size(withAttributes: [.font: NSFont.boldSystemFont(ofSize: 11)]).width
                let detailWidth = (entry.detail as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 10, weight: .medium)]).width
                let bubbleW = min(204, proxy.size.width - 20, max(116, ceil(max(titleWidth, detailWidth)) + 22))
                let halfW = bubbleW / 2
                let bubbleX = min(max(rect.midX, 10 + halfW), proxy.size.width - 10 - halfW)
                let caretLimit = max(0, halfW - 14)
                let caret = min(max(rect.midX - bubbleX, -caretLimit), caretLimit)
                VStack(spacing: -1) {
                    TooltipCaret()
                        .fill(fill)
                        .overlay(TooltipCaret().stroke(edge, lineWidth: 1))
                        .frame(width: 10, height: 6)
                        .offset(x: caret)
                        .zIndex(1)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.title)
                            .font(.system(size: 11, weight: .bold, design: .rounded))
                            .foregroundStyle(ink)
                        Text(entry.detail)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(detailInk)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .frame(width: bubbleW, alignment: .leading)
                    .background(fill, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(edge, lineWidth: 1))
                }
                .shadow(color: .black.opacity(0.22), radius: 6, y: 3)
                .frame(maxHeight: .infinity, alignment: .top)
                .offset(x: bubbleX - halfW, y: rect.maxY + 2)
                .animation(.spring(response: 0.22, dampingFraction: 0.82), value: rect.midX)
                .transition(.opacity)
            }
        }
        .coordinateSpace(name: "topBarTooltipLayer")
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear { controller.registerLayer() }
        .onDisappear { controller.unregisterLayer() }
    }

    private func color(_ hex: UInt32) -> Color {
        Color(.sRGB, red: Double((hex >> 16) & 255) / 255, green: Double((hex >> 8) & 255) / 255,
              blue: Double(hex & 255) / 255)
    }
}

private struct TooltipCaret: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.midX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        }
    }
}

// MARK: - The floating glass film tray (形态 1)

/// The top-centre tray's content: a top bar with the online device ports,
/// the group switcher, 📌 and ⚙, over a horizontally scrolling strip of
/// Polaroids sized by 卡片尺寸 (小 138 × 166 / 中 164 × 198 / 大 192 × 232 pt).
struct TopTrayView: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var model: DrawerModel
    @ObservedObject var store: ClipStore
    @ObservedObject var sync: CrossSync
    @State private var kindMenuOpen = false
    @ObservedObject private var settings = PolaSettings.shared
    @ObservedObject private var updater = AppUpdater.shared
    let size: CGSize
    var cardSize: CGSize = PolaroidCardView.traySize
    @ObservedObject var pinboard: Pinboard = .shared
    /// Isolated scroll-edge state observed ONLY by the `<` / `>` chevrons so
    /// horizontal scrolling triggers ZERO re-renders of `TopTrayView` or its cards.
    @StateObject private var stripEdgeState = StripEdgeButtonsState()
    private enum FilmEjectPhase: Int, Equatable {
        case idle
        case flash
        case emergingFlat
        case standingUp
        case glidingToSlot
    }

    @State private var shutterFlashing = false
    @State private var flyingCue: LensEjectCue?
    @State private var ejectPhase: FilmEjectPhase = .idle
    @State private var filmVisible = false
    @State private var showTempSession = false
    @State private var lastLeadingItemID: UUID?
    @State private var unseenWhileScrolled = 0

    /// Fixed width of the right-hand camera control grip (scrollable vertical shelves + permanent shutter).
    static let gripWidth: CGFloat = 98

    private var stripWidth: CGFloat {
        max(200, size.width - Self.gripWidth - 0.75)
    }

    var body: some View {
        let items = model.visibleItems(store)
        VStack(spacing: 0) {
            topBar
            Rectangle().fill(Color.primary.opacity(0.07)).frame(height: 0.5).padding(.horizontal, 14)
            HStack(spacing: 0) {
                if settings.trayGripSide == .leading {
                    CameraControlGrip(
                        model: model,
                        store: store,
                        pinboard: pinboard,
                        itemCount: items.count,
                        limit: store.limit,
                        cardHeight: cardSize.height,
                        onShutter: triggerShutter
                    )
                    .frame(width: Self.gripWidth)
                    Rectangle()
                        .fill(Color.primary.opacity(0.08))
                        .frame(width: 0.75)
                }
                stripView
                    .frame(width: stripWidth)
                    .overlay(alignment: .bottom) {
                        if !model.multiSelectedIDs.isEmpty {
                            BatchActionBar(model: model, store: store)
                                .padding(.bottom, 8)
                                .transition(.move(edge: .bottom).combined(with: .opacity))
                        }
                    }
                    .animation(.spring(response: 0.24, dampingFraction: 0.82), value: model.multiSelectedIDs.isEmpty)
                if settings.trayGripSide == .trailing {
                    Rectangle()
                        .fill(Color.primary.opacity(0.08))
                        .frame(width: 0.75)
                    CameraControlGrip(
                        model: model,
                        store: store,
                        pinboard: pinboard,
                        itemCount: items.count,
                        limit: store.limit,
                        cardHeight: cardSize.height,
                        onShutter: triggerShutter
                    )
                    .frame(width: Self.gripWidth)
                }
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: TrayLayout.cornerRadius, style: .continuous))
        // Specular highlight + luminous hairline, drawn inside the glass instead of on the layer.
        .glassRim(RoundedRectangle(cornerRadius: TrayLayout.cornerRadius, style: .continuous))
        .overlay {
            if model.showsDropHint {
                RoundedRectangle(cornerRadius: TrayLayout.cornerRadius - 5, style: .continuous)
                    .strokeBorder(Paper.accent, style: StrokeStyle(lineWidth: 2.5, dash: [7, 5]))
                    .padding(5)
                    .overlay(Text(L10n.tr("松手放入并同步到全部设备")).font(.system(size: 12, weight: .semibold))
                        .padding(8).background(.ultraThinMaterial, in: Capsule()))
                    .allowsHitTesting(false)
            }
        }
        .overlay {
            if model.confirmClearRecent {
                ZStack {
                    Color.black.opacity(0.32)
                        .contentShape(Rectangle())
                        .onTapGesture { model.confirmClearRecent = false }
                    ClearRecentConfirmCard(count: store.items.count) {
                        model.confirmClearRecent = false
                    } onConfirm: {
                        model.confirmClearRecent = false
                        model.clearRecent(store: store)
                    }
                    .padding(.top, TrayLayout.topBarHeight + 4)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 10)
                }
            } else if model.pinPrompt != nil {
                ZStack {
                    Color.black.opacity(0.30)
                        .contentShape(Rectangle())
                        .onTapGesture { model.pinPrompt = nil }
                    PinPromptView(model: model, pinboard: pinboard)
                        .padding(.top, TrayLayout.topBarHeight + 4)
                        .padding(.horizontal, 20)
                        .padding(.bottom, 10)
                }
            } else if let inspected = model.inspectedSecretItem {
                ZStack {
                    Color.black.opacity(0.32)
                        .contentShape(Rectangle())
                        .onTapGesture { model.closeSecretInspector() }
                    SecretInspectorOverlay(item: inspected, model: model)
                        .padding(.top, TrayLayout.topBarHeight + 4)
                        .padding(.horizontal, 18)
                        .padding(.bottom, 8)
                }
            }
        }
        .animation(.spring(response: 0.24, dampingFraction: 0.85), value: model.confirmClearRecent)
        .animation(.spring(response: 0.24, dampingFraction: 0.85), value: model.pinPrompt != nil)
        .animation(.spring(response: 0.24, dampingFraction: 0.85), value: model.inspectedSecretItem?.id)
        .onDrop(of: DrawerView.dropTypes, isTargeted: Binding(
            get: { model.drawerDropTargeted },
            set: { targeted in
                // Never publish drawerDropTargeted during an internal card drag-out:
                // mutating it on tray exit/enter forces a full TopTray SwiftUI re-render
                // right as the pointer moves down into the Sticky Drop Dock.
                let next = model.draggingItemID == nil ? targeted : false
                if model.drawerDropTargeted != next { model.drawerDropTargeted = next }
            }
        )) { providers in
            guard model.draggingItemID == nil else { return false }
            if let group = model.shelf.groupName { return model.pinProviders(providers, group: group) }
            model.onDropProviders?(providers, nil)
            return true
        }
        .overlayPreferenceValue(KindMenuAnchorPreferenceKey.self) { anchor in
            if kindMenuOpen, let anchor {
                KindFilterDropdownLayer(anchor: anchor, model: model, isOpen: $kindMenuOpen)
            }
        }
        .overlayPreferenceValue(TopBarHoverTooltipPreferenceKey.self) { entries in
            TopBarHoverTooltipLayer(entries: entries)
        }
        .onChange(of: kindMenuOpen) { open in
            if open { TopBarTooltipController.shared.dismissAll() }
            TopBarTooltipController.shared.suppressed = open || model.confirmClearRecent || model.pinPrompt != nil || model.inspectedSecretItem != nil
        }
        .onChange(of: model.confirmClearRecent) { open in
            if open { kindMenuOpen = false; TopBarTooltipController.shared.dismissAll() }
            TopBarTooltipController.shared.suppressed = kindMenuOpen || open || model.pinPrompt != nil || model.inspectedSecretItem != nil
        }
        .onChange(of: model.pinPrompt != nil) { open in
            if open { kindMenuOpen = false; TopBarTooltipController.shared.dismissAll() }
            TopBarTooltipController.shared.suppressed = kindMenuOpen || model.confirmClearRecent || open || model.inspectedSecretItem != nil
        }
        .onChange(of: model.inspectedSecretItem?.id) { id in
            let open = id != nil
            if open { kindMenuOpen = false; TopBarTooltipController.shared.dismissAll() }
            TopBarTooltipController.shared.suppressed = kindMenuOpen || model.confirmClearRecent || model.pinPrompt != nil || open
        }
        .onChange(of: model.shelf) { _ in
            kindMenuOpen = false
        }
        .onDisappear {
            kindMenuOpen = false
            TopBarTooltipController.shared.suppressed = false
        }
        .task(id: model.lensEjectCue?.id) { await playLensEject(model.lensEjectCue) }
        .demoAnchorRoot()
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            BrandMark().frame(width: 16, height: 16)
            DevicePortsBar(model: model, sync: sync, store: store)
                .frame(maxWidth: .infinity, alignment: .leading)
            BackToLatestTopBarPill(
                edgeState: stripEdgeState,
                unseenCount: unseenWhileScrolled
            ) {
                unseenWhileScrolled = 0
                model.stripScroller.scroll(to: 0, duration: 0.28, fallbackMaxOffset: stripEdgeState.metrics.maxOffset)
            }
            HStack(spacing: 6) {
                if model.shelf == .recent {
                    KindSwitcher(model: model, isOpen: $kindMenuOpen)
                        .anchorPreference(key: KindMenuAnchorPreferenceKey.self, value: .bounds) { $0 }
                        .topBarHoverTooltip(title: L10n.tr("类型筛选"), detail: L10n.tr("切换全部、文本、图片、链接或密钥"))
                }
                if model.shelf == .recent && !store.items.isEmpty {
                    Button { model.confirmClearRecent = true } label: {
                        Image(systemName: "trash")
                            .font(.system(size: TopBarToolIconSpec.symbolSize, weight: TopBarToolIconSpec.symbolWeight))
                            .foregroundStyle(.secondary)
                            .frame(width: TopBarToolIconSpec.buttonSize, height: TopBarToolIconSpec.buttonSize)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PolaTactileButtonStyle())
                    .accessibilityHint(L10n.fmt("清空「最近」全部 %@ 项（二次确认，不影响常驻常用与密钥）", String(describing: store.items.count)))
                    .topBarHoverTooltip(title: L10n.tr("清空最近"), detail: L10n.tr("清空临时记录，不影响常驻常用与密钥"))
                }
                TempSessionHeaderButton(iconSize: TopBarToolIconSpec.symbolSize)
                    .topBarHoverTooltip(title: L10n.tr("临时互联"), detail: L10n.tr("纯内存端到端临时会话，不影响永久同步组"))
                let syncHasAlert: Bool = {
                    if case .error = sync.state { return true }
                    return !sync.incompatiblePinSyncPeers.isEmpty || (sync.group?.isOwner == true && !sync.relayReportedLeft.isEmpty)
                }()
                if syncHasAlert {
                    SyncDot(state: sync.state,
                            hasLan: sync.otherDevices.contains(where: \.isLanDirect),
                            hasWarning: true)
                }
                UpdateHeaderButton(updater: updater) { checkNow in
                    if let open = model.onOpenUpdater { open(checkNow) } else { UpdateWindowController.shared.showUpdate(checkNow: checkNow) }
                }
                .topBarHoverTooltip(
                    title: updater.topBarPillLabel == nil ? L10n.tr("检查更新") : L10n.tr("发现新版本"),
                    detail: updater.topBarPillLabel == nil ? L10n.tr("当前已是最新版，点按检查") : L10n.tr("点按查看更新说明并一键升级")
                )
                Button { model.pinned.toggle(); model.onPinChanged?(model.pinned) } label: {
                    Image(systemName: model.pinned ? "pin.fill" : "pin")
                        .font(.system(size: TopBarToolIconSpec.symbolSize, weight: TopBarToolIconSpec.symbolWeight))
                        .rotationEffect(.degrees(model.pinned ? 0 : 35))
                        .foregroundStyle(model.pinned ? Paper.vermilion : .secondary)
                        .frame(width: TopBarToolIconSpec.buttonSize, height: TopBarToolIconSpec.buttonSize)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PolaTactileButtonStyle())
                .accessibilityHint(model.pinned ? L10n.tr("已锁钉：暗盒常驻") : L10n.tr("锁钉：保持暗盒展开，便于连续复制"))
                .topBarHoverTooltip(
                    title: model.pinned ? L10n.tr("取消锁钉") : L10n.tr("锁钉常驻"),
                    detail: model.pinned ? L10n.tr("移出后自动收起暗盒") : L10n.tr("保持暗盒展开，便于连续复制卡片")
                )
                Button { model.onOpenSettings?() } label: {
                    ZStack(alignment: .topTrailing) {
                        Image(systemName: "gearshape")
                            .font(.system(size: TopBarToolIconSpec.symbolSize, weight: TopBarToolIconSpec.symbolWeight))
                            .foregroundStyle(.secondary)
                            .frame(width: TopBarToolIconSpec.buttonSize, height: TopBarToolIconSpec.buttonSize)
                        if settings.unreadUpdateBadgeCount > 0 {
                            Circle()
                                .fill(Color(nsColor: .systemBlue))
                                .frame(width: 6, height: 6)
                                .offset(x: -1.5, y: 1.5)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(PolaTactileButtonStyle())
                .accessibilityHint(settings.unreadUpdateBadgeCount > 0 ? L10n.fmt("设置（有 %@ 项新改动）", String(describing: settings.unreadUpdateBadgeCount)) : L10n.tr("设置"))
                .topBarHoverTooltip(title: L10n.tr("偏好设置"), detail: L10n.tr("管理跨设备同步、快捷键与隐私"))
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 7)
        .frame(height: TrayLayout.topBarHeight - 0.5)
    }

    private var manager: TempSessionManager { TempSessionManager.shared }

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
        model.onCaptureScreenshot?()
    }

    /// When the Polaroid tray is already open during a screenshot, skip any redundant floating card overlay:
    /// simply flash the real Fresnel xenon lamp & softly wink the 6-blade iris while the real card springs into Slot #1.
    @MainActor
    private func playLensEject(_ cue: LensEjectCue?) async {
        var reset = Transaction()
        reset.disablesAnimations = true
        withTransaction(reset) {
            flyingCue = nil
            ejectPhase = cue != nil ? .flash : .idle
            filmVisible = false
            shutterFlashing = cue != nil
        }
        guard let cue else { return }
        // Only nudge back to Slot #1 if the user is already near the start (< 60pt);
        // if they intentionally scrolled deep into history, never yank their viewport away!
        if model.shelf == .recent, model.visibleItems(store).first?.imageURL == cue.imageURL,
           let offset = model.stripScroller.liveOffset, offset > 0, offset < 60 {
            model.stripScroller.scroll(to: 0, duration: 0.24)
        }
        do {
            try await Task.sleep(for: .milliseconds(175))
            shutterFlashing = false
            ejectPhase = .idle
            if model.lensEjectCue?.id == cue.id { model.lensEjectCue = nil }
        } catch { /* The next cue resets every phase before starting. */ }
    }

    private func lensEjectOverlay(_ cue: LensEjectCue, in size: CGSize) -> some View {
        let optics = PolaroidOptics(stripSize: size)
        let targetX = min(size.width * 0.5, 22 + cardSize.width / 2)
        let targetY = size.height / 2

        let pitchX: Double
        let bankY: Double
        let scale: CGFloat
        let posX: CGFloat
        let posY: CGFloat
        let developHaze: Double
        let shadowRadius: CGFloat
        let shadowY: CGFloat

        switch ejectPhase {
        case .idle, .flash:
            pitchX = 78
            bankY = 0
            scale = 0.42
            posX = optics.slotCenter.x
            posY = optics.slotCenter.y - 6
            developHaze = 0.55
            shadowRadius = 4
            shadowY = 2
        case .emergingFlat:
            pitchX = 68
            bankY = 0
            scale = 0.68
            posX = optics.slotCenter.x
            posY = optics.slotCenter.y - 26
            developHaze = 0.28
            shadowRadius = 10
            shadowY = 8
        case .standingUp:
            pitchX = 0
            bankY = -6
            scale = 0.90
            posX = optics.slotCenter.x - 16
            posY = targetY + 4
            developHaze = 0.06
            shadowRadius = 16
            shadowY = 10
        case .glidingToSlot:
            pitchX = 0
            bankY = 0
            scale = 1.0
            posX = targetX
            posY = targetY
            developHaze = 0.0
            shadowRadius = 8
            shadowY = 4
        }

        return ZStack {
            // Subtle warm slot lip glow while film emerges
            Capsule()
                .fill(Paper.accent.opacity(ejectPhase == .emergingFlat ? 0.35 : 0))
                .frame(width: optics.slotWidth * 0.82, height: 3.5)
                .blur(radius: 3)
                .position(optics.slotCenter)
                .animation(.easeOut(duration: 0.2), value: ejectPhase)

            LensEjectPrint(imageURL: cue.imageURL, size: cardSize, rounded: true)
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(Color.white.opacity(developHaze))
                        .allowsHitTesting(false)
                )
                .rotation3DEffect(.degrees(pitchX), axis: (x: 1, y: 0, z: 0), anchor: .top, perspective: 0.58)
                .rotation3DEffect(.degrees(bankY), axis: (x: 0, y: 1, z: 0), anchor: .center, perspective: 0.58)
                .scaleEffect(scale)
                .shadow(color: Color.black.opacity(filmVisible ? 0.22 : 0), radius: shadowRadius, y: shadowY)
                .opacity(filmVisible ? (ejectPhase == .glidingToSlot ? 0.92 : 1.0) : 0)
                .position(x: posX, y: posY)
                .id(cue.id)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var stripView: some View {
        let items = model.visibleItems(store)
        let card = cardSize
        let visibleW = stripWidth
        let slotCount = items.count + (model.shelf.groupName != nil ? 1 : 0)
        let expectedWidth = Self.stripContentWidth(itemCount: slotCount, cardWidth: card.width)
        let mouseControls = model.prefersMouseScrollControls
        let microAnim = settings.effectiveTrayMicroAnimations
        return ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .center, spacing: 18) {
                    if let group = model.shelf.groupName {
                        AddPinnedCard(width: card.width, height: card.height) { model.beginManualAdd(group: group) }
                        if items.isEmpty {
                            let sideWord = settings.trayGripSide == .leading ? L10n.tr("左侧") : L10n.tr("右侧")
                            TopTrayEditorialEmptyState(
                                mode: group == Pinboard.secretGroupName ? .secretVault : .pinnedGroup(name: group, sideWord: sideWord)
                            )
                            .padding(.leading, 8)
                            .frame(height: card.height)
                        }
                    } else if items.isEmpty {
                        TopTrayEditorialEmptyState(mode: .recent(filter: model.kindFilter))
                            .padding(.leading, 14)
                            .frame(height: card.height)
                    }
                    ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                        PolaroidCardView(item: item, model: model, index: idx, width: card.width, fixedHeight: card.height)
                            .background(DemoAnchor(key: DemoMode.cardAnchor(idx)))
                            .id(item.id)
                            .opacity(model.presented ? 1 : 0)
                            .offset(y: microAnim ? (model.presented ? 0 : -6) : 0)
                            .scaleEffect(microAnim ? (model.presented ? 1 : 0.98) : 1, anchor: .top)
                            .animation(microAnim ? .spring(response: 0.22, dampingFraction: 0.86).delay(Double(min(idx, 6)) * 0.014) : nil,
                                       value: model.presented)
                            .transition(microAnim
                                        ? .asymmetric(insertion: .move(edge: .leading).combined(with: .opacity), removal: .opacity)
                                        : .identity)
                    }
                }
                .padding(.horizontal, 22)
                .padding(.top, TrayLayout.stripTopPadding)
                .padding(.bottom, TrayLayout.stripBottomPadding)
                .animation(microAnim ? .spring(response: 0.34, dampingFraction: 0.84) : nil, value: items.map(\.id))
                .background(EnclosingScrollViewFinder { sv in
                    let edgeState = stripEdgeState
                    model.stripScroller.onMetricsChange = { [weak edgeState] offset, contentW, svVisibleW in
                        guard let edgeState else { return }
                        let count = model.visibleItems(store).count + (model.shelf.groupName != nil ? 1 : 0)
                        let expW = Self.stripContentWidth(itemCount: count, cardWidth: cardSize.width)
                        let next = StripMetrics(
                            offset: max(0, offset),
                            contentWidth: max(contentW, expW),
                            visibleWidth: svVisibleW > 0 ? svVisibleW : stripWidth
                        )
                        edgeState.update(next)
                    }
                    model.stripScroller.attach(sv)
                })
            }
            .background {
                let isSecretVault = (model.shelf == .group(Pinboard.secretGroupName))
                    || (model.shelf == .recent && model.kindFilter == .secret)
                let occupiedWidth = slotCount > 0 ? expectedWidth : 0
                PolaroidBodyEtch(
                    itemCount: items.count,
                    limit: store.limit,
                    flashPulse: microAnim && shutterFlashing,
                    lensCapClosed: isSecretVault,
                    cardsOccupiedWidth: occupiedWidth,
                    explicitScheme: colorScheme,
                    animateOptics: microAnim
                )
                .equatable()
                .drawingGroup()
                .allowsHitTesting(false)
            }
            .overlay {
                if let cue = flyingCue {
                    GeometryReader { geometry in lensEjectOverlay(cue, in: geometry.size) }
                        .allowsHitTesting(false)
                        .clipped()
                }
            }
            .overlay {
                StripEdgeArrowsOverlay(
                    edgeState: stripEdgeState,
                    prominent: mouseControls,
                    onPage: { dir in page(dir, items: items, metrics: stripEdgeState.metrics, proxy: proxy) },
                    onBackToStart: {
                        unseenWhileScrolled = 0
                        model.stripScroller.scroll(to: 0, duration: 0.28, fallbackMaxOffset: stripEdgeState.metrics.maxOffset)
                        if let firstID = items.first?.id {
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.30) {
                                if (model.stripScroller.liveOffset ?? 0) > 4 {
                                    withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(firstID, anchor: .leading) }
                                }
                            }
                        }
                    }
                )
            }
            .overlay(alignment: .bottom) {
                if model.multiSelectedIDs.isEmpty && !items.isEmpty {
                    let sideWord = settings.trayGripSide == .leading ? L10n.tr("左侧") : L10n.tr("右侧")
                    Text(L10n.fmt("⌘ 点击多选 · ⇧ 连选 · 拖出可贴桌面便利贴 · 拖到%@分组可收藏", String(describing: sideWord).lowercased()))
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(.tertiary)
                        .padding(.bottom, 3)
                        .allowsHitTesting(false)
                }
            }
            .onAppear {
                lastLeadingItemID = items.first?.id
                unseenWhileScrolled = 0
                let initial = StripMetrics(
                    offset: model.stripScroller.liveOffset ?? 0,
                    contentWidth: items.isEmpty ? 0 : expectedWidth,
                    visibleWidth: visibleW
                )
                stripEdgeState.update(initial)
            }
            .onChange(of: items.first?.id) { _, newLeadingID in
                defer { lastLeadingItemID = newLeadingID }
                guard let newLeadingID, let prev = lastLeadingItemID, newLeadingID != prev else { return }
                if stripEdgeState.canPageBack {
                    unseenWhileScrolled = min(99, unseenWhileScrolled + 1)
                }
            }
            .onChange(of: stripEdgeState.canPageBack) { _, canBack in
                if !canBack && unseenWhileScrolled != 0 {
                    unseenWhileScrolled = 0
                }
            }
            .onChange(of: model.shelf) { _, _ in
                unseenWhileScrolled = 0
                lastLeadingItemID = items.first?.id
            }
            .onChange(of: slotCount) { _, _ in
                let updated = StripMetrics(
                    offset: model.stripScroller.liveOffset ?? 0,
                    contentWidth: items.isEmpty ? 0 : expectedWidth,
                    visibleWidth: visibleW
                )
                stripEdgeState.update(updated)
            }
            .onChange(of: items.isEmpty) { _, empty in
                if empty {
                    stripEdgeState.update(StripMetrics(offset: 0, contentWidth: 0, visibleWidth: visibleW))
                    model.stripScroller.scroll(to: 0, duration: 0)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSScroller.preferredScrollerStyleDidChangeNotification)) { _ in
                model.prefersMouseScrollControls = (NSScroller.preferredScrollerStyle == .legacy)
            }
            .onChange(of: model.scrollRevealRequest) { _, req in
                guard let id = req?.id,
                      let idx = items.firstIndex(where: { $0.id == id }) else { return }
                let slotIdx = idx + (model.shelf.groupName != nil ? 1 : 0)
                if !model.stripScroller.revealCardIfNeeded(
                    slotIndex: slotIdx,
                    cardWidth: card.width,
                    spacing: 18,
                    leadingInset: 22,
                    fallbackContentWidth: expectedWidth
                ) {
                    withAnimation(.easeOut(duration: 0.18)) { proxy.scrollTo(id) }
                }
            }
        }
    }
}

/// Left-aligned gallery-style empty state inside `TopTrayView` so 14-inch screens keep
/// generous breathing room on the right for the frosted Polaroid camera silhouette without collision.
struct TopTrayEditorialEmptyState: View {
    enum Mode: Equatable {
        case recent(filter: ClipKind?)
        case secretVault
        case pinnedGroup(name: String, sideWord: String)
    }

    let mode: Mode
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let spec = contentSpec
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Paper.accent)
                        .frame(width: 22, height: 22)
                    Image(systemName: spec.symbol)
                        .font(.system(size: 11.5, weight: .bold))
                        .foregroundStyle(PolaSettings.shared.accentTheme.onAccentForeground(for: scheme))
                }
                Text(spec.title)
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.primary.opacity(0.88))
            }

            Text(spec.body)
                .font(.system(size: 12, weight: .regular))
                .lineSpacing(3.2)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 7) {
                ForEach(spec.tags, id: \.text) { tag in
                    Text(tag.text)
                        .font(.system(size: 10.5, weight: .semibold, design: tag.monospaced ? .monospaced : .default))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 9.5)
                        .padding(.vertical, 4)
                        .background(
                            Capsule()
                                .fill(Color.primary.opacity(scheme == .dark ? 0.11 : 0.055))
                        )
                }
            }
            .padding(.top, 2)
        }
        .frame(maxWidth: 420, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private struct TagItem: Hashable {
        let text: String
        var monospaced: Bool = false
    }

    private struct Spec {
        let symbol: String
        let title: String
        let body: String
        let tags: [TagItem]
    }

    private var contentSpec: Spec {
        switch mode {
        case .recent(let filter):
            switch filter {
            case .none:
                return Spec(
                    symbol: "camera.aperture",
                    title: L10n.tr("还没有拍立贴 · 随时定格灵感"),
                    body: L10n.tr("复制文字、屏幕截图，或直接把图片与文件拖进来；\n其它已连接设备复制的内容也会自动出现在这里。"),
                    tags: [
                        TagItem(text: L10n.tr("⌘C 复制即入盒")),
                        TagItem(text: L10n.tr("截屏自动收集")),
                        TagItem(text: L10n.tr("跨设备端到端同步"))
                    ]
                )
            case .some(.secret):
                return Spec(
                    symbol: "lock.shield.fill",
                    title: L10n.tr("最近记录中暂无密钥"),
                    body: L10n.tr("复制 API Key、Token 或密码时会自动识别打码；\n按住 ⌥ 键可临时显影查看明文。"),
                    tags: [
                        TagItem(text: L10n.tr("自动打码防窥")),
                        TagItem(text: L10n.tr("按住 ⌥ 预览明文"))
                    ]
                )
            case .some(.image):
                return Spec(
                    symbol: "photo.on.rectangle.angled",
                    title: L10n.tr("还没有图片拍立贴"),
                    body: L10n.tr("系统截屏、复制图片或把图片文件拖入暗盒，\n即可直接进行原地 OCR 炸词或暗房标注。"),
                    tags: [
                        TagItem(text: L10n.tr("截屏秒入盒")),
                        TagItem(text: L10n.tr("OCR 分词炸词")),
                        TagItem(text: L10n.tr("暗房标注"))
                    ]
                )
            case .some(.link):
                return Spec(
                    symbol: "link",
                    title: L10n.tr("还没有链接拍立贴"),
                    body: L10n.tr("在浏览器或聊天中复制网址链接，会自动归类到这里方便随时回查。"),
                    tags: [
                        TagItem(text: L10n.tr("自动识别链接")),
                        TagItem(text: L10n.tr("双击直接打开"))
                    ]
                )
            case .some(.text):
                return Spec(
                    symbol: "doc.plaintext",
                    title: L10n.tr("还没有文本拍立贴"),
                    body: L10n.tr("在任意应用中按 ⌘C 复制文字片段，即可自动留存并支持拖出贴在桌面。"),
                    tags: [
                        TagItem(text: L10n.tr("⌘C 自动留存")),
                        TagItem(text: L10n.tr("拖出变桌面便利贴"))
                    ]
                )
            }
        case .secretVault:
            return Spec(
                symbol: "lock.shield.fill",
                title: L10n.tr("密钥保险库 · 端到端加密"),
                body: L10n.tr("切入密钥分组后，6 叶光学光圈平滑闭合为加密锁态；\n默认打码防窥，按住 ⌥ 键瞬间翻看明文，也可点击左侧「+」手动录入。"),
                tags: [
                    TagItem(text: "ENCRYPT · E2EE", monospaced: true),
                    TagItem(text: "6-Blade Iris Lock", monospaced: true),
                    TagItem(text: L10n.tr("按住 ⌥ 预览明文"))
                ]
            )
        case .pinnedGroup(let name, let sideWord):
            let displayGroup = L10n.pinGroup(name)
            return Spec(
                symbol: "pin.fill",
                title: L10n.fmt("「%@」还没有常驻卡片", displayGroup),
                body: L10n.fmt("右键「最近」里的卡片选择收入分组，\n或直接把卡片拖到%@的「%@」标签上即可长期留存。", sideWord.lowercased(), displayGroup),
                tags: [
                    TagItem(text: L10n.tr("点击左侧 + 新建")),
                    TagItem(text: L10n.tr("拖拽卡片归档")),
                    TagItem(text: L10n.tr("清空最近不受影响"))
                ]
            )
        }
    }
}

/// Holds live scroll metrics off `TopTrayView` and publishes ONLY when discrete
/// edge-button or deep-scroll thresholds flip — keeping horizontal scrolling completely
/// free of SwiftUI body re-evaluations.
@MainActor
final class StripEdgeButtonsState: ObservableObject {
    @Published private(set) var canPageBack = false
    @Published private(set) var canPageForward = false
    @Published private(set) var isDeepScrolled = false
    var metrics = StripMetrics()

    func update(_ next: StripMetrics) {
        metrics = next
        let back = next.canPageBack
        let fwd = next.canPageForward
        let deep = next.overflows && next.offset > 180
        if canPageBack != back { canPageBack = back }
        if canPageForward != fwd { canPageForward = fwd }
        if isDeepScrolled != deep { isDeepScrolled = deep }
    }
}

/// Compact top-bar pill docked cleanly in the open toolbar space (zero card overlap, zero drift):
/// ONLY appears when new captures actually arrive while the user is scrolled away (`● N 条新内容`),
/// never duplicating the left-edge `⇤` back-to-start button.
private struct BackToLatestTopBarPill: View {
    @ObservedObject var edgeState: StripEdgeButtonsState
    let unseenCount: Int
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false

    private var visible: Bool {
        edgeState.canPageBack && unseenCount > 0
    }

    var body: some View {
        Group {
            if visible {
                HStack(spacing: 5) {
                    Circle()
                        .fill(Paper.vermilion)
                        .frame(width: 5.5, height: 5.5)
                    Text(unseenCount == 1 ? L10n.tr("1 条新内容") : L10n.fmt("%@ 条新内容", String(describing: unseenCount)))
                        .font(.system(size: 10.5, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(Paper.vermilion)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(
                    Capsule().fill(
                        Paper.vermilion.opacity(hovering ? (scheme == .dark ? 0.22 : 0.14) : (scheme == .dark ? 0.16 : 0.10))
                    )
                )
                .overlay(
                    Capsule().strokeBorder(Paper.vermilion.opacity(0.28), lineWidth: 0.7)
                )
                .overlay {
                    FirstMouseClickCatcher(action: action)
                }
                .onHover { hovering = $0 }
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.16), value: visible)
    }
}

private struct StripEdgeArrowsOverlay: View {
    @ObservedObject var edgeState: StripEdgeButtonsState
    let prominent: Bool
    let onPage: (Int) -> Void
    var onBackToStart: () -> Void = {}

    var body: some View {
        ZStack {
            HStack {
                if edgeState.canPageBack {
                    HStack(spacing: 6) {
                        if edgeState.isDeepScrolled {
                            TrayPageButton(systemName: "arrow.left.to.line", help: L10n.tr("一键回到最左侧（最新卡片）"), prominent: prominent) {
                                onBackToStart()
                            }
                            .transition(.opacity.combined(with: .scale(scale: 0.85)))
                        }
                        TrayPageButton(systemName: "chevron.left", help: L10n.tr("向左翻页（鼠标滚轮也可左右滚动）"), prominent: prominent) {
                            onPage(-1)
                        }
                    }
                    .padding(.leading, 8)
                    .transition(.opacity.combined(with: .scale(scale: 0.85)))
                }
                Spacer(minLength: 0)
                if edgeState.canPageForward {
                    TrayPageButton(systemName: "chevron.right", help: L10n.tr("向右翻页（鼠标滚轮也可左右滚动）"), prominent: prominent) {
                        onPage(1)
                    }
                    .padding(.trailing, 8)
                    .transition(.opacity.combined(with: .scale(scale: 0.85)))
                }
            }
        }
        .animation(.easeOut(duration: 0.16), value: edgeState.canPageBack)
        .animation(.easeOut(duration: 0.16), value: edgeState.isDeepScrolled)
        .animation(.easeOut(duration: 0.16), value: edgeState.canPageForward)
    }
}

extension TopTrayView {
    /// ‹ / ›: about 75% of the visible strip (3–4 prints), animated.
    fileprivate func page(_ direction: Int, items: [ClipItem], metrics: StripMetrics, proxy: ScrollViewProxy) {
        let startOffset = model.stripScroller.liveOffset ?? metrics.offset
        let target = StripScroller.pagedOffset(from: startOffset, direction: direction, metrics: metrics)
        if model.stripScroller.page(direction, fallbackMaxOffset: metrics.maxOffset) {
            // Verify the AppKit scroll animation actually took effect (guards against SwiftUI
            // HostingScrollView absorbing setBoundsOrigin after trackpad momentum).
            if !items.isEmpty {
                let pitch = cardSize.width + 18
                let idx = min(max(0, Int((target / pitch).rounded())), items.count - 1)
                let fallbackID = items[idx].id
                DispatchQueue.main.asyncAfter(deadline: .now() + StripScroller.pageDuration + 0.04) {
                    if let actual = model.stripScroller.liveOffset,
                       abs(actual - startOffset) < 2,
                       abs(target - startOffset) > 12 {
                        withAnimation(.easeInOut(duration: 0.24)) {
                            proxy.scrollTo(fallbackID, anchor: .leading)
                        }
                    }
                }
            }
            return
        }
        // Fallback without the AppKit scroll view: jump by whole cards.
        guard !items.isEmpty else { return }
        let pitch = cardSize.width + 18
        let idx = min(max(0, Int((target / pitch).rounded())), items.count - 1)
        withAnimation(.easeInOut(duration: 0.3)) { proxy.scrollTo(items[idx].id, anchor: .leading) }
    }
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
    /// Called whenever horizontal scroll begins/continues so hover previews dismiss quietly.
    var onScrollActivity: (() -> Void)?
    private var boundsObserver: NSObjectProtocol?
    private weak var observedClipView: NSClipView?
    /// Continuous exponential-damping glide target so mouse wheel ticks and paging
    /// blend smoothly at 120 Hz without hard-cutting animations or stepping.
    private var target: CGFloat?
    private var glideTimer: Timer?
    private var lastFrameTime: TimeInterval = 0
    private var lastObservedOffset: CGFloat = 0
    private var lastScrollActivityTime: TimeInterval = 0
    private var glideFallbackMaxOffset: CGFloat = 0

    var liveOffset: CGFloat? {
        guard let sv = scrollView else { return nil }
        return max(0, sv.contentView.bounds.origin.x)
    }

    func noteScrollActivity(at now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        let wasActive = (now - lastScrollActivityTime) < HoverPreviewTiming.scrollCooldown
        lastScrollActivityTime = now
        if !wasActive {
            onScrollActivity?()
        }
    }

    func isScrollingOrCoolingDown(now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        if glideTimer != nil { return true }
        return (now - lastScrollActivityTime) < HoverPreviewTiming.scrollCooldown
    }

    func attach(_ sv: NSScrollView?) {
        let sameView = (scrollView === sv)
        scrollView = sv
        let clip = sv?.contentView
        if clip !== observedClipView {
            if let obs = boundsObserver { NotificationCenter.default.removeObserver(obs); boundsObserver = nil }
            observedClipView = clip
            lastObservedOffset = clip.map { max(0, $0.bounds.origin.x) } ?? 0
            if let clip {
                clip.postsBoundsChangedNotifications = true
                boundsObserver = NotificationCenter.default.addObserver(
                    forName: NSView.boundsDidChangeNotification, object: clip, queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated { self?.handleBoundsChanged() }
                }
            }
        }
        if !sameView {
            emitMetrics()
        }
    }

    private func handleBoundsChanged() {
        guard let sv = scrollView else { return }
        let cur = max(0, sv.contentView.bounds.origin.x)
        if abs(cur - lastObservedOffset) > 0.5 {
            lastObservedOffset = cur
            // External trackpad/scrollbar movement cancels any lingering wheel glide target.
            if glideTimer == nil {
                target = nil
            }
            noteScrollActivity()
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
    nonisolated static let wheelDuration: TimeInterval = 0.18
    nonisolated static let pageDuration: TimeInterval = 0.28

    nonisolated static func pagedOffset(from offset: CGFloat, direction: Int, metrics: StripMetrics) -> CGFloat {
        clamp(offset + CGFloat(direction.signum()) * metrics.visibleWidth * pageFraction, max: metrics.maxOffset)
    }

    /// Computes the minimal horizontal offset needed to reveal `[cardMinX, cardMaxX]`.
    /// Returns `nil` if the card is already comfortably inside the visible viewport
    /// so the strip never shifts unnecessarily.
    nonisolated static func minimalRevealOffset(
        currentOffset: CGFloat,
        visibleWidth: CGFloat,
        cardMinX: CGFloat,
        cardMaxX: CGFloat,
        contentWidth: CGFloat,
        edgePadding: CGFloat = 22
    ) -> CGFloat? {
        guard visibleWidth > 0 else { return nil }
        let maxOff = max(0, contentWidth - visibleWidth)
        let leftEdge = currentOffset + edgePadding
        let rightEdge = currentOffset + visibleWidth - edgePadding
        if cardMinX < leftEdge {
            return clamp(cardMinX - edgePadding, max: maxOff)
        }
        if cardMaxX > rightEdge {
            return clamp(cardMaxX - visibleWidth + edgePadding, max: maxOff)
        }
        return nil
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
        if let target, glideTimer != nil { return target }
        return scrollView?.contentView.bounds.origin.x ?? 0
    }

    /// Minimally scrolls the strip only if the card at `slotIndex` is outside the visible area.
    @discardableResult
    func revealCardIfNeeded(
        slotIndex: Int,
        cardWidth: CGFloat,
        spacing: CGFloat,
        leadingInset: CGFloat,
        fallbackContentWidth: CGFloat
    ) -> Bool {
        guard let sv = scrollView else { return false }
        let visible = sv.contentView.bounds.width
        guard visible > 0 else { return false }
        let docW = max(sv.documentView?.frame.width ?? 0, fallbackContentWidth)
        let cardMinX = leadingInset + CGFloat(slotIndex) * (cardWidth + spacing)
        let cardMaxX = cardMinX + cardWidth
        let cur = max(0, sv.contentView.bounds.origin.x)
        if let goal = Self.minimalRevealOffset(
            currentOffset: cur,
            visibleWidth: visible,
            cardMinX: cardMinX,
            cardMaxX: cardMaxX,
            contentWidth: docW,
            edgePadding: leadingInset
        ) {
            scroll(to: goal, duration: 0.22, fallbackMaxOffset: max(0, docW - visible))
        }
        return true
    }

    /// Pages left (-1) or right (+1). False when there is no scroll view.
    @discardableResult
    func page(_ direction: Int, fallbackMaxOffset: CGFloat = 0) -> Bool {
        guard let sv = scrollView else { return false }
        let visible = sv.contentView.bounds.width
        scroll(to: current + CGFloat(direction.signum()) * visible * Self.pageFraction,
               duration: Self.pageDuration,
               fallbackMaxOffset: fallbackMaxOffset)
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

    func stopGlide() {
        glideTimer?.invalidate()
        glideTimer = nil
        target = nil
    }

    func scroll(to x: CGFloat, duration: TimeInterval, fallbackMaxOffset: CGFloat = 0) {
        guard let sv = scrollView else { return }
        let clip = sv.contentView
        let effectiveMax = max(maxOffset, fallbackMaxOffset)
        let goal = Self.clamp(x, max: effectiveMax)
        if duration <= 0 {
            stopGlide()
            let snapped = NSPoint(x: goal.rounded(), y: clip.bounds.origin.y)
            clip.scroll(to: snapped)
            sv.reflectScrolledClipView(clip)
            lastObservedOffset = snapped.x
            emitMetrics(overrideOffset: snapped.x)
            return
        }
        target = goal
        glideFallbackMaxOffset = fallbackMaxOffset
        noteScrollActivity()
        if glideTimer == nil {
            lastFrameTime = CACurrentMediaTime()
            let t = Timer(timeInterval: 1.0 / 120.0, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.stepGlide() }
            }
            RunLoop.main.add(t, forMode: .common)
            glideTimer = t
        }
    }

    private func stepGlide() {
        guard let sv = scrollView, let rawGoal = target else {
            stopGlide()
            return
        }
        let clip = sv.contentView
        let effectiveMax = max(maxOffset, glideFallbackMaxOffset)
        let goal = Self.clamp(rawGoal, max: effectiveMax)
        let cur = clip.bounds.origin.x
        let now = CACurrentMediaTime()
        let dt = min(max(now - lastFrameTime, 1.0 / 240.0), 1.0 / 20.0)
        lastFrameTime = now

        let diff = goal - cur
        if abs(diff) <= 0.6 {
            let finalOrigin = NSPoint(x: goal.rounded(), y: clip.bounds.origin.y)
            clip.scroll(to: finalOrigin)
            sv.reflectScrolledClipView(clip)
            lastObservedOffset = finalOrigin.x
            stopGlide()
            emitMetrics(overrideOffset: finalOrigin.x)
            return
        }

        // Critically damped exponential smoothing: silky responsive launch + soft settle.
        let factor = CGFloat(1.0 - exp(-dt * 18.0))
        let nextX = Self.clamp(cur + diff * factor, max: effectiveMax)
        clip.scroll(to: NSPoint(x: nextX, y: clip.bounds.origin.y))
        sv.reflectScrolledClipView(clip)
        lastObservedOffset = nextX
        noteScrollActivity()
        emitMetrics(overrideOffset: nextX)
    }
}

/// Finds the AppKit scroll view SwiftUI's `ScrollView` is hosted in.
struct EnclosingScrollViewFinder: NSViewRepresentable {
    let found: (NSScrollView?) -> Void

    func makeNSView(context: Context) -> NSView { Probe(found: found) }
    func updateNSView(_ view: NSView, context: Context) {
        guard let probe = view as? Probe else { return }
        probe.found = found
        if probe.lastReported !== view.enclosingScrollView {
            DispatchQueue.main.async { [weak probe] in
                guard let probe, probe.window != nil else { return }
                let sv = probe.enclosingScrollView
                if probe.lastReported !== sv {
                    probe.lastReported = sv
                    probe.found(sv)
                }
            }
        }
    }

    final class Probe: NSView {
        var found: (NSScrollView?) -> Void
        weak var lastReported: NSScrollView?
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
                let sv = self.enclosingScrollView
                self.lastReported = sv
                self.found(sv)
            }
        }
    }
}

/// Native AppKit first-mouse click catcher for overlay buttons floating over `ScrollView`
/// cards inside `.nonactivatingPanel`: guarantees 100% reliable clicks even when another
/// app is active (`NSApp.isActive == false`) and never lets clicks bleed through to cards below.
private struct FirstMouseClickCatcher: NSViewRepresentable {
    var onHover: ((Bool) -> Void)? = nil
    let action: () -> Void

    func makeNSView(context: Context) -> ClickView {
        let v = ClickView()
        v.onHover = onHover
        v.action = action
        return v
    }

    func updateNSView(_ nsView: ClickView, context: Context) {
        nsView.onHover = onHover
        nsView.action = action
    }

    final class ClickView: NSView {
        var onHover: ((Bool) -> Void)?
        var action: (() -> Void)?
        private var trackingArea: NSTrackingArea?
        private var isPressed = false

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let existing = trackingArea { removeTrackingArea(existing) }
            let area = NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
            addTrackingArea(area)
            trackingArea = area
        }

        override func mouseEntered(with event: NSEvent) {
            onHover?(true)
        }

        override func mouseExited(with event: NSEvent) {
            onHover?(false)
        }

        override func mouseDown(with event: NSEvent) {
            isPressed = true
        }

        override func mouseDragged(with event: NSEvent) {
            // Swallow micro-drags over the paging button so underlying cards never start dragging.
        }

        override func mouseUp(with event: NSEvent) {
            defer { isPressed = false }
            guard isPressed else { return }
            let pt = convert(event.locationInWindow, from: nil)
            // Generous 10pt forgiveness margin around the button circle.
            if bounds.insetBy(dx: -10, dy: -10).contains(pt) {
                action?()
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
        let diameter: CGFloat = prominent ? 34 : 32
        Image(systemName: systemName)
            .font(.system(size: 13, weight: .bold))
            .foregroundStyle(Color.primary.opacity(hovering ? 0.94 : (prominent ? 0.84 : 0.66)))
            .frame(width: diameter, height: diameter)
            .background(.regularMaterial, in: Circle())
            .overlay(Circle().strokeBorder(Color.primary.opacity(prominent ? 0.22 : 0.14), lineWidth: 0.8))
            .shadow(color: .black.opacity(hovering ? 0.24 : (prominent ? 0.18 : 0.14)), radius: hovering ? 6 : 3.5, y: 1.5)
            .scaleEffect(hovering ? 1.06 : 1)
            .overlay {
                FirstMouseClickCatcher(onHover: { hovering = $0 }, action: action)
            }
            .animation(.easeOut(duration: 0.12), value: hovering)
            .help(help)
    }
}

/// The group switcher: every kind, or just photos / text / links / secrets.
/// Uses a crisp custom PolaClip dropdown overlay (no AppKit/Liquid Glass double-bezel hover artifact)
/// and immediately suppresses top-bar hover tooltips on press.
struct KindSwitcher: View {
    @ObservedObject var model: DrawerModel
    @Binding var isOpen: Bool
    @ObservedObject private var settings = PolaSettings.shared
    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false

    init(model: DrawerModel, isOpen: Binding<Bool> = .constant(false)) {
        self.model = model
        self._isOpen = isOpen
    }

    static var options: [(ClipKind?, String, String)] { [
        (nil, L10n.tr("全部类型"), "square.grid.2x2"),
        (.image, L10n.tr("照片"), "photo"),
        (.text, L10n.tr("文字"), "text.alignleft"),
        (.link, L10n.tr("链接"), "link"),
        (.secret, L10n.tr("密钥"), "key"),
    ] }

    var body: some View {
        let currentIndex = Self.options.firstIndex { $0.0 == model.kindFilter } ?? 0
        let current = Self.options[currentIndex]
        let isFiltered = model.kindFilter != nil
        let color = settings.accentTheme.color(for: scheme)
        let fg: Color = isFiltered ? color : (hovering || isOpen ? Color.primary.opacity(0.86) : Color.secondary)
        let bgOpacity: Double = isFiltered
            ? (isOpen ? (scheme == .dark ? 0.20 : 0.14) : (hovering ? (scheme == .dark ? 0.14 : 0.10) : (scheme == .dark ? 0.10 : 0.06)))
            : (isOpen ? (scheme == .dark ? 0.12 : 0.08) : (hovering ? (scheme == .dark ? 0.08 : 0.05) : 0))
        Button {
            TopBarTooltipController.shared.dismissAll()
            withAnimation(.spring(response: 0.20, dampingFraction: 0.86)) {
                isOpen.toggle()
            }
        } label: {
            HStack(spacing: isFiltered ? 3.5 : 2.5) {
                Image(systemName: current.2)
                    .font(.system(size: isFiltered ? 10.5 : TopBarToolIconSpec.filterGridSize, weight: isFiltered ? .semibold : TopBarToolIconSpec.symbolWeight))
                if isFiltered {
                    Text(current.1)
                        .font(.system(size: 11.5, weight: .semibold))
                }
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .bold))
                    .rotationEffect(.degrees(isOpen ? 180 : 0))
            }
            .foregroundStyle(fg)
            .padding(.horizontal, isFiltered ? 6.5 : 4.5)
            .frame(minHeight: TopBarToolIconSpec.buttonSize)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill((isFiltered ? color : Color.primary).opacity(bgOpacity))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(PolaTactileButtonStyle())
        .onHover { hovering = $0 }
        .fixedSize()
        .accessibilityHint(L10n.tr("按类型分组查看"))
    }
}

/// Crisp custom dropdown menu for KindSwitcher rendered inside the tray overlay.
/// Avoids macOS Liquid Glass NSMenu concave highlight glitches and overlaps cleanly above cards.
private struct KindFilterDropdownLayer: View {
    let anchor: Anchor<CGRect>
    @ObservedObject var model: DrawerModel
    @Binding var isOpen: Bool
    @ObservedObject private var settings = PolaSettings.shared
    @Environment(\.colorScheme) private var scheme
    @State private var hoveredIdx: Int?

    private var surface: Color {
        scheme == .dark
            ? Color(.sRGB, red: 0.125, green: 0.129, blue: 0.145, opacity: 0.98)
            : Color(.sRGB, red: 0.985, green: 0.980, blue: 0.968, opacity: 0.98)
    }
    private var border: Color {
        scheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.11)
    }

    var body: some View {
        GeometryReader { proxy in
            let rect = proxy[anchor]
            let menuW: CGFloat = 124
            let menuX = min(max(rect.midX - menuW / 2, 10), max(10, proxy.size.width - menuW - 10))
            let menuY = rect.maxY + 5
            let accent = settings.accentTheme.color(for: scheme)

            ZStack(alignment: .topLeading) {
                Color.black.opacity(0.001)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        withAnimation(.easeOut(duration: 0.12)) { isOpen = false }
                    }

                VStack(spacing: 2) {
                    ForEach(Array(KindSwitcher.options.enumerated()), id: \.offset) { idx, option in
                        let selected = option.0 == model.kindFilter
                        let hovered = hoveredIdx == idx
                        Button {
                            model.kindFilter = option.0
                            withAnimation(.easeOut(duration: 0.12)) { isOpen = false }
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: option.2)
                                    .font(.system(size: 11.5, weight: selected ? .semibold : .medium))
                                    .frame(width: 15, alignment: .center)
                                Text(option.1)
                                    .font(.system(size: 12, weight: selected ? .semibold : .regular))
                                Spacer(minLength: 4)
                                if selected {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 9.5, weight: .bold))
                                }
                            }
                            .foregroundStyle(selected ? accent : (scheme == .dark ? Color.white.opacity(0.90) : Color.black.opacity(0.86)))
                            .padding(.horizontal, 9)
                            .frame(height: 27)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                                    .fill(
                                        selected
                                            ? accent.opacity(scheme == .dark ? 0.22 : 0.13)
                                            : (hovered ? (scheme == .dark ? Color.white.opacity(0.09) : Color.black.opacity(0.06)) : Color.clear)
                                    )
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .onHover { inside in
                            if inside { hoveredIdx = idx }
                            else if hoveredIdx == idx { hoveredIdx = nil }
                        }
                    }
                }
                .padding(5)
                .frame(width: menuW)
                .background(surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(border, lineWidth: 1)
                )
                .shadow(color: .black.opacity(scheme == .dark ? 0.42 : 0.16), radius: 10, y: 5)
                .offset(x: menuX, y: menuY)
                .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
            }
        }
        .zIndex(50)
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

            // Breathing viewfinder dot under the bar's centre in the active theme colour.
            let pulse = 0.5 + 0.5 * sin(phase)
            let d: CGFloat = 5 + 2 * pulse
            let c = CGPoint(x: bar.midX, y: bounds.maxY - 14)
            let color = accent.blended(withFraction: pulse * 0.35, of: .white) ?? accent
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
/// Shared industrial-design geometry for the right-hand Polaroid camera silhouette,
/// horizontal Fresnel flash lamp, machined 6-blade optical lens, and bottom film ejection slot.
struct PolaroidOptics {
    let stripSize: CGSize
    var h: CGFloat { max(140, stripSize.height) }
    var lensDiam: CGFloat { (h * 0.745).rounded() }
    var trailingPad: CGFloat { max(56, (h * 0.27).rounded()) }
    var lensCenter: CGPoint {
        CGPoint(
            x: stripSize.width - trailingPad - lensDiam / 2,
            y: (h * 0.425).rounded()
        )
    }
    var flashSize: CGSize {
        CGSize(width: max(46, (lensDiam * 0.45).rounded()), height: max(20, (lensDiam * 0.205).rounded()))
    }
    var flashCenter: CGPoint {
        CGPoint(
            x: lensCenter.x - (lensDiam * 0.93).rounded(),
            y: lensCenter.y - (lensDiam * 0.145).rounded()
        )
    }
    var flashLeftX: CGFloat {
        flashCenter.x - flashSize.width / 2
    }
    var viewfinderSize: CGFloat {
        max(16, (lensDiam * 0.155).rounded())
    }
    var viewfinderCenter: CGPoint {
        CGPoint(
            x: flashCenter.x - flashSize.width * 0.10,
            y: lensCenter.y + (lensDiam * 0.185).rounded()
        )
    }
    /// Bottom film ejection slot shifted cleanly lower & left so there is generous breathing room
    /// below the larger flagship lens barrel and wide-open air before the bottom-right PolaClip version stamp.
    var slotWidth: CGFloat {
        max(106, (lensDiam * 0.94).rounded())
    }
    var slotCenter: CGPoint {
        CGPoint(
            x: lensCenter.x - (lensDiam * 0.56).rounded(),
            y: h - 19
        )
    }
}

struct PolaroidBodyEtch: View, Equatable {
    let itemCount: Int
    let limit: Int
    let flashPulse: Bool
    var lensCapClosed = false
    var cardsOccupiedWidth: CGFloat = 0
    var showSpec = true
    var explicitScheme: ColorScheme? = nil
    var animateOptics = true
    @Environment(\.colorScheme) private var envScheme

    private var scheme: ColorScheme { explicitScheme ?? envScheme }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.itemCount == rhs.itemCount &&
        lhs.limit == rhs.limit &&
        lhs.flashPulse == rhs.flashPulse &&
        lhs.lensCapClosed == rhs.lensCapClosed &&
        lhs.cardsOccupiedWidth == rhs.cardsOccupiedWidth &&
        lhs.showSpec == rhs.showSpec &&
        lhs.animateOptics == rhs.animateOptics &&
        lhs.explicitScheme == rhs.explicitScheme
    }

    /// Soft muted celadon-graphite ink (never stark #000000) for calm, non-sharp porcelain relief.
    private var strokeTint: Color {
        scheme == .dark ? Color.white : Color(red: 0.34, green: 0.41, blue: 0.40)
    }

    private var compactVersionLabel: String {
        let ver = AppIdentity.version
        let bld = AppIdentity.build
        if bld.isEmpty || bld == "dev" {
            return "v\(ver)"
        }
        return "v\(ver) · b\(bld)"
    }

    private var targetIrisOpenness: CGFloat {
        if lensCapClosed { return 0.0 }
        if flashPulse { return 0.36 }
        return 1.0
    }

    var body: some View {
        GeometryReader { geo in
            let optics = PolaroidOptics(stripSize: geo.size)
            // Smart occlusion attenuation: smoothly dim the flash & chassis contrast when cards overlap them
            let flashOccluded = cardsOccupiedWidth > 0 && cardsOccupiedWidth >= optics.flashLeftX - 16
            let lensOccluded = cardsOccupiedWidth > 0 && cardsOccupiedWidth >= (optics.lensCenter.x - optics.lensDiam * 0.48)
            let chassisScaleOpacity: Double = lensOccluded ? 0.30 : (flashOccluded ? 0.62 : 1.0)
            let flashOpacity: Double = flashOccluded ? 0.16 : 1.0

            ZStack(alignment: .bottomTrailing) {
                // 1. Subtle sculpted camera shoulder silhouette melting seamlessly into the frosted glass
                cameraShoulderSilhouette(optics: optics, canvasSize: geo.size)
                    .opacity(chassisScaleOpacity)

                // 2. Realistic horizontal Fresnel xenon flash lamp (dims cleanly when cards overlap)
                fresnelFlashLamp(size: optics.flashSize, occluded: flashOccluded)
                    .position(optics.flashCenter)
                    .opacity(flashOpacity)

                // 3. Minimalist viewfinder square + self-timer dot (open hand-drawn directional strokes)
                viewfinderAndTimer(size: optics.viewfinderSize)
                    .position(x: optics.viewfinderCenter.x + 6, y: optics.viewfinderCenter.y)
                    .opacity(flashOpacity)

                // 4. Machined + hand-sketched Polaroid optical lens barrel + animated 6-blade iris
                PolaroidLensBarrelView(
                    diameter: optics.lensDiam,
                    irisOpenness: targetIrisOpenness,
                    isSecretVault: lensCapClosed,
                    scheme: scheme
                )
                .position(optics.lensCenter)
                .opacity(chassisScaleOpacity)

                // 5. Sleek recessed film ejection slit with feathered whisker ends (shifted cleanly lower & left)
                filmEjectionSlot(width: optics.slotWidth)
                    .position(optics.slotCenter)
                    .opacity(chassisScaleOpacity)

                // 6. Debossed PolaClip brand + version stamp in bottom-right corner
                if showSpec {
                    VStack(alignment: .trailing, spacing: 1.5) {
                        Text("PolaClip")
                            .font(.system(size: 11.5, weight: .heavy, design: .rounded))
                            .foregroundStyle(strokeTint.opacity(scheme == .dark ? 0.22 : 0.19))
                        Text(
                            lensCapClosed
                                ? "ENCRYPT · \(compactVersionLabel)"
                                : String(format: "%@ · %02d/%02d", compactVersionLabel, itemCount, limit)
                        )
                        .font(.system(size: 8.2, weight: .semibold, design: .monospaced))
                        .monospacedDigit()
                        .tracking(0.55)
                        .foregroundStyle(strokeTint.opacity(scheme == .dark ? 0.28 : 0.24))
                    }
                    .padding(.trailing, 16)
                    .padding(.bottom, 10)
                    .opacity(lensOccluded ? 0.45 : 1.0)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
            .animation(animateOptics ? .spring(response: 0.44, dampingFraction: 0.80) : nil, value: targetIrisOpenness)
            .animation(animateOptics ? .easeOut(duration: 0.22) : nil, value: flashOccluded)
            .animation(animateOptics ? .easeOut(duration: 0.22) : nil, value: lensOccluded)
        }
    }

    /// Open sculpted camera shoulder silhouette drawn as a single continuous variable-width ribbon
    /// (zero segmented dots): rises softly on the left, swells organically around the wide shoulder curve,
    /// and fades smoothly into the frosted glass along the top without closing into a rigid box.
    private func cameraShoulderSilhouette(optics: PolaroidOptics, canvasSize: CGSize) -> some View {
        let topY = max(8, optics.lensCenter.y - optics.lensDiam * 0.58)
        let leftX = max(18, optics.flashLeftX - optics.lensDiam * 0.42)
        let cornerR = min(78, optics.lensDiam * 0.56)
        let endX = canvasSize.width - 12
        let bottomY = canvasSize.height - 4
        let dark = scheme == .dark

        return Canvas { ctx, _ in
            // Sample one smooth continuous shoulder spine (slight gentle taper inward as it rises)
            var pts: [CGPoint] = []
            let climbSteps = 14
            let climbEndY = topY + cornerR
            for i in 0..<climbSteps {
                let t = CGFloat(i) / CGFloat(climbSteps)
                pts.append(CGPoint(x: leftX, y: bottomY + (climbEndY - bottomY) * t))
            }
            let arcSteps = 24
            for i in 0...arcSteps {
                let t = CGFloat(i) / CGFloat(arcSteps)
                let a = Double.pi + Double(t) * (Double.pi / 2.0) // 180° -> 270°
                pts.append(CGPoint(
                    x: leftX + cornerR + CGFloat(cos(a)) * cornerR,
                    y: topY + cornerR + CGFloat(sin(a)) * cornerR
                ))
            }
            let topSteps = 24
            let topStartX = leftX + cornerR
            for i in 1...topSteps {
                let t = CGFloat(i) / CGFloat(topSteps)
                pts.append(CGPoint(x: topStartX + (endX - topStartX) * t, y: topY))
            }

            let widths: [CGFloat] = pts.enumerated().map { idx, _ in
                let u = Double(idx) / Double(max(1, pts.count - 1))
                let fadeIn = min(1.0, u / 0.22)
                let fadeOut = min(1.0, (1.0 - u) / 0.26)
                let elbowSwell = 0.72 + 0.28 * exp(-pow((u - 0.36) / 0.20, 2))
                let breath = 0.92 + 0.08 * sin(u * 11.0 + 0.6)
                return CGFloat(1.55 * pow(fadeIn * fadeOut, 0.68) * elbowSwell * breath)
            }

            // Soft raised matte porcelain highlight right inside the curved shoulder
            let innerPts = pts.map { CGPoint(x: $0.x + 1.2, y: $0.y + 1.2) }
            let innerWidths = widths.map { $0 * 0.85 }
            PolaroidBrush.fillRibbon(
                in: &ctx,
                points: innerPts,
                widths: innerWidths,
                shading: .linearGradient(
                    Gradient(colors: [
                        Color.white.opacity(0),
                        Color.white.opacity(dark ? 0.09 : 0.72),
                        Color.white.opacity(dark ? 0.05 : 0.42),
                        Color.white.opacity(0)
                    ]),
                    startPoint: CGPoint(x: leftX, y: bottomY),
                    endPoint: CGPoint(x: endX, y: topY)
                )
            )

            // Main continuous calligraphic shoulder contour (clearly readable soft celadon-graphite relief)
            PolaroidBrush.fillRibbon(
                in: &ctx,
                points: pts,
                widths: widths,
                shading: .linearGradient(
                    Gradient(colors: [
                        strokeTint.opacity(0),
                        strokeTint.opacity(dark ? 0.28 : 0.34),
                        strokeTint.opacity(dark ? 0.22 : 0.26),
                        strokeTint.opacity(dark ? 0.04 : 0.06)
                    ]),
                    startPoint: CGPoint(x: leftX, y: bottomY),
                    endPoint: CGPoint(x: endX, y: topY)
                )
            )
        }
    }

    /// Sculpted recessed viewfinder dimple + self-timer dot: smooth continuous variable-width
    /// open top-left shadow ribbon + luminous lower-right porcelain rim (no boxy closed border).
    private func viewfinderAndTimer(size vf: CGFloat) -> some View {
        let dotD = max(5.5, (vf * 0.28).rounded())
        let gap = max(6.5, (vf * 0.44).rounded())
        let totalW = vf + gap + dotD + 6
        let totalH = vf + 6
        let dark = scheme == .dark

        return Canvas { ctx, _ in
            let rect = CGRect(x: 3, y: 3, width: vf, height: vf)
            let cr = max(4.5, (vf * 0.27).rounded())

            // Soft recessed ceramic well fill (top-left subtle shade -> bottom-right airy light)
            let well = Path(roundedRect: rect, cornerRadius: cr, style: .continuous)
            ctx.fill(
                well,
                with: .linearGradient(
                    Gradient(colors: dark
                        ? [Color.black.opacity(0.24), Color.white.opacity(0.05)]
                        : [Color.black.opacity(0.052), Color.black.opacity(0.014), Color.white.opacity(0.45)]),
                    startPoint: CGPoint(x: rect.minX, y: rect.minY),
                    endPoint: CGPoint(x: rect.maxX, y: rect.maxY)
                )
            )

            // Continuous smooth open top-left recessed edge (tapers cleanly off before bottom-right)
            PolaroidBrush.fillOpenRoundedRectRibbon(
                in: &ctx,
                rect: rect,
                cornerRadius: cr,
                startFraction: 0.62,
                endFraction: 1.38,
                maxWidth: 1.25,
                shading: .linearGradient(
                    Gradient(colors: [
                        strokeTint.opacity(dark ? 0.30 : 0.23),
                        strokeTint.opacity(dark ? 0.12 : 0.08)
                    ]),
                    startPoint: CGPoint(x: rect.minX, y: rect.minY),
                    endPoint: CGPoint(x: rect.maxX, y: rect.maxY)
                )
            )

            // Luminous porcelain catch-light on the open lower-right corner
            PolaroidBrush.fillOpenRoundedRectRibbon(
                in: &ctx,
                rect: rect.offsetBy(dx: 0.45, dy: 0.45),
                cornerRadius: cr,
                startFraction: 0.24,
                endFraction: 0.60,
                maxWidth: 1.05,
                shading: .color(Color.white.opacity(dark ? 0.14 : 0.78))
            )

            // Self-timer recessed porcelain dimple
            let dotCenter = CGPoint(x: rect.maxX + gap + dotD / 2, y: rect.midY)
            let dotRect = CGRect(x: dotCenter.x - dotD / 2, y: dotCenter.y - dotD / 2, width: dotD, height: dotD)
            ctx.fill(
                Path(ellipseIn: dotRect),
                with: .radialGradient(
                    Gradient(colors: dark
                        ? [Color.black.opacity(0.32), Color.white.opacity(0.06)]
                        : [Color.black.opacity(0.09), Color.black.opacity(0.025)]),
                    center: CGPoint(x: dotCenter.x - dotD * 0.16, y: dotCenter.y - dotD * 0.16),
                    startRadius: 0.5,
                    endRadius: dotD * 0.65
                )
            )
            PolaroidBrush.fillTaperedArcRibbon(
                in: &ctx,
                center: dotCenter,
                radius: dotD / 2,
                startDeg: 130,
                endDeg: 350,
                maxWidth: 1.0,
                shading: .color(strokeTint.opacity(dark ? 0.30 : 0.22)),
                steps: 24
            )
            PolaroidBrush.fillTaperedArcRibbon(
                in: &ctx,
                center: dotCenter,
                radius: dotD / 2 + 0.45,
                startDeg: 14,
                endDeg: 112,
                maxWidth: 0.85,
                shading: .color(Color.white.opacity(dark ? 0.14 : 0.78)),
                steps: 14
            )
        }
        .frame(width: totalW, height: totalH)
    }

    /// Sculpted recessed Fresnel xenon flash pocket (no hard rectangular box border):
    /// soft top-left inner shadow + 18 uneven organic vertical prism flutes with paired specular ridges.
    private func fresnelFlashLamp(size: CGSize, occluded: Bool) -> some View {
        let firing = flashPulse && !occluded
        let dark = scheme == .dark

        return ZStack {
            Canvas { ctx, sz in
                let rect = CGRect(x: 1.5, y: 1.5, width: sz.width - 3, height: sz.height - 3)
                let cr: CGFloat = 6.5
                let well = Path(roundedRect: rect, cornerRadius: cr, style: .continuous)

                // Soft recessed optical glass pocket fill
                ctx.fill(
                    well,
                    with: .linearGradient(
                        Gradient(colors: dark
                            ? [Color.black.opacity(firing ? 0.05 : 0.32), Color.white.opacity(firing ? 0.65 : 0.07), Color.white.opacity(firing ? 0.32 : 0.03)]
                            : [Color.black.opacity(0.095), Color.black.opacity(0.032), Color.white.opacity(0.42)]),
                        startPoint: CGPoint(x: rect.midX, y: rect.minY),
                        endPoint: CGPoint(x: rect.midX, y: rect.maxY)
                    )
                )

                // Soft xenon glass bloom inside pocket
                if !occluded {
                    let glowRect = CGRect(
                        x: rect.midX - rect.width * 0.44,
                        y: rect.midY - rect.height * 0.46,
                        width: rect.width * 0.88,
                        height: rect.height * 0.92
                    )
                    ctx.fill(
                        Path(ellipseIn: glowRect),
                        with: .radialGradient(
                            Gradient(colors: firing
                                ? [Color(red: 1.0, green: 0.98, blue: 0.92).opacity(0.96),
                                   Color(red: 1.0, green: 0.89, blue: 0.72).opacity(0.44),
                                   .clear]
                                : [Color.white.opacity(dark ? 0.24 : 0.92),
                                   Color(red: 0.98, green: 0.99, blue: 0.97).opacity(dark ? 0.08 : 0.32),
                                   .clear]),
                            center: CGPoint(x: rect.midX, y: rect.midY - 0.5),
                            startRadius: 1,
                            endRadius: rect.width * 0.44
                        )
                    )
                }

                // 18 organic uneven vertical Fresnel prism flutes (varying width, height, shade + paired bright ridge)
                let ribCount = 18
                let insetX: CGFloat = 5.0
                let usableW = max(10, rect.width - insetX * 2)
                for i in 0..<ribCount {
                    let u = Double(i) / Double(max(1, ribCount - 1))
                    let x = rect.minX + insetX + usableW * CGFloat(u)
                    let org = sin(Double(i) * 1.43 + 0.4) * 0.55 + cos(Double(i) * 3.17) * 0.45
                    let centerLight = exp(-pow((u - 0.50) / 0.28, 2)) // brightest glow across middle xenon tube
                    let topPad = CGFloat(2.2 + max(0, org) * 1.6)
                    let botPad = CGFloat(2.4 + max(0, -org) * 1.8)
                    let orgNorm: Double = 0.5 + 0.5 * org
                    let dimCenter: Double = 1.0 - 0.35 * centerLight
                    let ribWidth: CGFloat = CGFloat(0.42 + 0.52 * orgNorm * dimCenter)
                    let baseAlpha: Double = dark ? (firing ? 0.26 : 0.19) : (firing ? 0.05 : 0.18)
                    let centerMod: Double = 0.42 + 0.58 * (1.0 - centerLight * 0.65)
                    let orgMod: Double = 0.68 + 0.32 * orgNorm
                    let ribAlpha: Double = baseAlpha * centerMod * orgMod

                    // Shadow valley of prism flute
                    var shadowRib = Path()
                    shadowRib.move(to: CGPoint(x: x, y: rect.minY + topPad))
                    shadowRib.addLine(to: CGPoint(x: x, y: rect.maxY - botPad))
                    ctx.stroke(
                        shadowRib,
                        with: .linearGradient(
                            Gradient(colors: [
                                strokeTint.opacity(ribAlpha * 0.18),
                                strokeTint.opacity(ribAlpha),
                                strokeTint.opacity(ribAlpha * 0.80),
                                strokeTint.opacity(ribAlpha * 0.12)
                            ]),
                            startPoint: CGPoint(x: x, y: rect.minY + topPad),
                            endPoint: CGPoint(x: x, y: rect.maxY - botPad)
                        ),
                        style: StrokeStyle(lineWidth: ribWidth, lineCap: .round)
                    )

                    // Paired bright glass crest sliver right beside each flute
                    var brightRib = Path()
                    brightRib.move(to: CGPoint(x: x + 0.9, y: rect.minY + topPad + 0.8))
                    brightRib.addLine(to: CGPoint(x: x + 0.9, y: rect.maxY - botPad - 0.8))
                    ctx.stroke(
                        brightRib,
                        with: .linearGradient(
                            Gradient(colors: [
                                Color.white.opacity(0),
                                Color.white.opacity((dark ? 0.14 : 0.62) * (0.45 + 0.55 * centerLight)),
                                Color.white.opacity(0)
                            ]),
                            startPoint: CGPoint(x: x + 0.9, y: rect.minY + topPad),
                            endPoint: CGPoint(x: x + 0.9, y: rect.maxY - botPad)
                        ),
                        style: StrokeStyle(lineWidth: 0.65, lineCap: .round)
                    )
                }

                // Soft open top-left recessed pocket lip (smooth ribbon, melts cleanly away along bottom-right)
                PolaroidBrush.fillOpenRoundedRectRibbon(
                    in: &ctx,
                    rect: rect,
                    cornerRadius: cr,
                    startFraction: 0.66,
                    endFraction: 1.34,
                    maxWidth: 1.35,
                    shading: .linearGradient(
                        Gradient(colors: [
                            strokeTint.opacity(dark ? 0.30 : 0.24),
                            strokeTint.opacity(dark ? 0.10 : 0.06)
                        ]),
                        startPoint: CGPoint(x: rect.minX, y: rect.minY),
                        endPoint: CGPoint(x: rect.maxX, y: rect.maxY)
                    )
                )

                // Soft luminous lower-right porcelain rim catch-light
                PolaroidBrush.fillOpenRoundedRectRibbon(
                    in: &ctx,
                    rect: rect.offsetBy(dx: 0.4, dy: 0.5),
                    cornerRadius: cr,
                    startFraction: 0.22,
                    endFraction: 0.60,
                    maxWidth: 1.15,
                    shading: .color(Color.white.opacity(dark ? 0.14 : 0.82))
                )
            }
        }
        .frame(width: size.width, height: size.height)
        .shadow(color: firing ? Color(red: 1.0, green: 0.94, blue: 0.82).opacity(0.82) : .clear, radius: 18)
        .animation(.easeOut(duration: firing ? 0.03 : 0.18), value: firing)
    }

    /// Whisper-sleek recessed film ejection slit with feathered horizontal ambient whiskers.
    private func filmEjectionSlot(width: CGFloat) -> some View {
        let dark = scheme == .dark
        return Canvas { ctx, sz in
            let midY = sz.height / 2
            let whiskerPad: CGFloat = 16
            let slotX0 = whiskerPad
            let slotX1 = sz.width - whiskerPad
            let slotW = max(32, slotX1 - slotX0)

            // Soft horizontal ambient shadow feathering cleanly past both ends of the slit
            var whisker = Path()
            whisker.move(to: CGPoint(x: 2, y: midY))
            whisker.addLine(to: CGPoint(x: sz.width - 2, y: midY))
            ctx.stroke(
                whisker,
                with: .linearGradient(
                    Gradient(colors: [
                        strokeTint.opacity(0),
                        strokeTint.opacity(dark ? 0.13 : 0.085),
                        strokeTint.opacity(dark ? 0.13 : 0.085),
                        strokeTint.opacity(0)
                    ]),
                    startPoint: CGPoint(x: 2, y: midY),
                    endPoint: CGPoint(x: sz.width - 2, y: midY)
                ),
                style: StrokeStyle(lineWidth: 0.85, lineCap: .round)
            )

            // Sleek recessed dark slit opening
            let slitRect = CGRect(x: slotX0, y: midY - 1.75, width: slotW, height: 3.5)
            ctx.fill(
                Path(roundedRect: slitRect, cornerRadius: 1.75),
                with: .linearGradient(
                    Gradient(colors: dark
                        ? [Color.black.opacity(0.72), Color.black.opacity(0.30)]
                        : [Color.black.opacity(0.28), Color.black.opacity(0.11)]),
                    startPoint: CGPoint(x: slitRect.midX, y: slitRect.minY),
                    endPoint: CGPoint(x: slitRect.midX, y: slitRect.maxY)
                )
            )

            // Open tapered upper shadow lip
            var topLip = Path()
            topLip.move(to: CGPoint(x: slotX0 + 2, y: slitRect.minY - 0.1))
            topLip.addLine(to: CGPoint(x: slotX1 - 2, y: slitRect.minY - 0.1))
            ctx.stroke(
                topLip,
                with: .linearGradient(
                    Gradient(colors: [
                        strokeTint.opacity(dark ? 0.08 : 0.06),
                        strokeTint.opacity(dark ? 0.30 : 0.24),
                        strokeTint.opacity(dark ? 0.08 : 0.06)
                    ]),
                    startPoint: CGPoint(x: slotX0, y: slitRect.minY),
                    endPoint: CGPoint(x: slotX1, y: slitRect.minY)
                ),
                style: StrokeStyle(lineWidth: 0.9, lineCap: .round)
            )

            // Whisper-light lower ceramic catch-light lip
            var botLip = Path()
            botLip.move(to: CGPoint(x: slotX0 + 4, y: slitRect.maxY + 0.55))
            botLip.addLine(to: CGPoint(x: slotX1 - 4, y: slitRect.maxY + 0.55))
            ctx.stroke(
                botLip,
                with: .linearGradient(
                    Gradient(colors: [
                        Color.white.opacity(0),
                        Color.white.opacity(dark ? 0.12 : 0.80),
                        Color.white.opacity(0)
                    ]),
                    startPoint: CGPoint(x: slotX0, y: slitRect.maxY),
                    endPoint: CGPoint(x: slotX1, y: slitRect.maxY)
                ),
                style: StrokeStyle(lineWidth: 0.85, lineCap: .round)
            )
        }
        .frame(width: width + 32, height: 12)
    }
}

/// Smooth calligraphic filled-ribbon primitives for organic hand-drawn variable line width
/// and open breathing gaps inside SwiftUI `Canvas` — fills ONE continuous closed outline path
/// so translucent strokes are 100% velvety-smooth with ZERO segmented joint dots!
private enum PolaroidBrush {
    /// Fills a single continuous variable-width ribbon along `points` with matching `widths`.
    static func fillRibbon(
        in ctx: inout GraphicsContext,
        points: [CGPoint],
        widths: [CGFloat],
        shading: GraphicsContext.Shading
    ) {
        let n = points.count
        guard n >= 2, widths.count == n else { return }
        var left: [CGPoint] = []
        var right: [CGPoint] = []
        left.reserveCapacity(n)
        right.reserveCapacity(n)

        for i in 0..<n {
            let pPrev = points[max(0, i - 1)]
            let pNext = points[min(n - 1, i + 1)]
            let dx = pNext.x - pPrev.x
            let dy = pNext.y - pPrev.y
            let len = max(0.0001, hypot(dx, dy))
            let nx = -dy / len
            let ny = dx / len
            let hw = max(0, widths[i]) * 0.5
            left.append(CGPoint(x: points[i].x + nx * hw, y: points[i].y + ny * hw))
            right.append(CGPoint(x: points[i].x - nx * hw, y: points[i].y - ny * hw))
        }

        var path = Path()
        path.move(to: left[0])
        for i in 1..<n { path.addLine(to: left[i]) }
        for i in stride(from: n - 1, through: 0, by: -1) { path.addLine(to: right[i]) }
        path.closeSubpath()
        ctx.fill(path, with: shading)
    }

    /// Fills one smooth variable-width open circular arc ribbon (razor-tapered ends, directional light modulation,
    /// subtle hand-drawn organic radial breath, zero bead dots).
    static func fillTaperedArcRibbon(
        in ctx: inout GraphicsContext,
        center: CGPoint,
        radius: CGFloat,
        startDeg: Double,
        endDeg: Double,
        maxWidth: CGFloat,
        minWidth: CGFloat = 0.0,
        shading: GraphicsContext.Shading,
        lightAngleDeg: Double? = nil,
        organicAmp: CGFloat = 0.24,
        steps: Int = 64
    ) {
        guard steps >= 2 else { return }
        var pts: [CGPoint] = []
        var ws: [CGFloat] = []
        pts.reserveCapacity(steps + 1)
        ws.reserveCapacity(steps + 1)
        let span = endDeg - startDeg

        for i in 0...steps {
            let t = Double(i) / Double(steps)
            let deg = startDeg + span * t
            let rad = deg * .pi / 180.0
            let r = radius + organicAmp * CGFloat(sin(rad * 3.0 + 0.5) * 0.6 + cos(rad * 7.0 - 0.3) * 0.4)
            pts.append(CGPoint(x: center.x + CGFloat(cos(rad)) * r, y: center.y + CGFloat(sin(rad)) * r))

            let taper = pow(sin(.pi * t), 0.58)
            let handPressure = 0.86 + 0.14 * sin(rad * 4.0 + 0.8)
            let dirMod: Double
            if let light = lightAngleDeg {
                let delta = (deg - light) * .pi / 180.0
                dirMod = 0.42 + 0.58 * (0.5 - 0.5 * cos(delta))
            } else {
                dirMod = 1.0
            }
            let w = minWidth + (maxWidth - minWidth) * CGFloat(taper * dirMod * handPressure)
            ws.append(w)
        }
        fillRibbon(in: &ctx, points: pts, widths: ws, shading: shading)
    }

    /// Fills one smooth tapered quadratic Bézier ribbon (crisp at `from`, feathering smoothly to zero at `to`).
    static func fillTaperedQuadRibbon(
        in ctx: inout GraphicsContext,
        from p0: CGPoint,
        control p1: CGPoint,
        to p2: CGPoint,
        startWidth: CGFloat,
        endWidth: CGFloat,
        shading: GraphicsContext.Shading,
        steps: Int = 26
    ) {
        var pts: [CGPoint] = []
        var ws: [CGFloat] = []
        pts.reserveCapacity(steps + 1)
        ws.reserveCapacity(steps + 1)
        for i in 0...steps {
            let t = CGFloat(i) / CGFloat(steps)
            let mt = 1 - t
            pts.append(CGPoint(
                x: mt * mt * p0.x + 2 * mt * t * p1.x + t * t * p2.x,
                y: mt * mt * p0.y + 2 * mt * t * p1.y + t * t * p2.y
            ))
            let u = Double(t)
            let entry = min(1.0, u / 0.10)
            let w = (startWidth + (endWidth - startWidth) * CGFloat(pow(u, 0.78))) * CGFloat(0.45 + 0.55 * entry)
            ws.append(w)
        }
        fillRibbon(in: &ctx, points: pts, widths: ws, shading: shading)
    }

    /// Fills one smooth open portion `[startFraction, endFraction]` of a rounded rectangle's clockwise perimeter
    /// (fractions wrap modulo 1.0, starting from top-left straight edge). Smoothly tapers to 0pt at both open tips.
    static func fillOpenRoundedRectRibbon(
        in ctx: inout GraphicsContext,
        rect: CGRect,
        cornerRadius r: CGFloat,
        startFraction: Double,
        endFraction: Double,
        maxWidth: CGFloat,
        shading: GraphicsContext.Shading
    ) {
        let cr = min(r, min(rect.width, rect.height) / 2)
        var ring: [CGPoint] = []
        func appendLine(_ a: CGPoint, _ b: CGPoint, n: Int) {
            for i in 0..<n {
                let t = CGFloat(i) / CGFloat(n)
                ring.append(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
            }
        }
        func appendCorner(_ c: CGPoint, startDeg: Double, endDeg: Double, n: Int) {
            for i in 0..<n {
                let a = (startDeg + (endDeg - startDeg) * Double(i) / Double(n)) * .pi / 180.0
                ring.append(CGPoint(x: c.x + CGFloat(cos(a)) * cr, y: c.y + CGFloat(sin(a)) * cr))
            }
        }
        appendLine(CGPoint(x: rect.minX + cr, y: rect.minY), CGPoint(x: rect.maxX - cr, y: rect.minY), n: 18)
        appendCorner(CGPoint(x: rect.maxX - cr, y: rect.minY + cr), startDeg: -90, endDeg: 0, n: 10)
        appendLine(CGPoint(x: rect.maxX, y: rect.minY + cr), CGPoint(x: rect.maxX, y: rect.maxY - cr), n: 12)
        appendCorner(CGPoint(x: rect.maxX - cr, y: rect.maxY - cr), startDeg: 0, endDeg: 90, n: 10)
        appendLine(CGPoint(x: rect.maxX - cr, y: rect.maxY), CGPoint(x: rect.minX + cr, y: rect.maxY), n: 18)
        appendCorner(CGPoint(x: rect.minX + cr, y: rect.maxY - cr), startDeg: 90, endDeg: 180, n: 10)
        appendLine(CGPoint(x: rect.minX, y: rect.maxY - cr), CGPoint(x: rect.minX, y: rect.minY + cr), n: 12)
        appendCorner(CGPoint(x: rect.minX + cr, y: rect.minY + cr), startDeg: 180, endDeg: 270, n: 10)

        let total = ring.count
        guard total >= 8, endFraction > startFraction else { return }
        let sampleCount = max(16, Int((endFraction - startFraction) * Double(total)))
        var pts: [CGPoint] = []
        var ws: [CGFloat] = []
        pts.reserveCapacity(sampleCount + 1)
        ws.reserveCapacity(sampleCount + 1)

        for i in 0...sampleCount {
            let t = Double(i) / Double(sampleCount)
            var frac = (startFraction + (endFraction - startFraction) * t).truncatingRemainder(dividingBy: 1.0)
            if frac < 0 { frac += 1.0 }
            let exact = frac * Double(total)
            let idx0 = Int(floor(exact)) % total
            let idx1 = (idx0 + 1) % total
            let f = CGFloat(exact - floor(exact))
            let p0 = ring[idx0]
            let p1 = ring[idx1]
            pts.append(CGPoint(x: p0.x + (p1.x - p0.x) * f, y: p0.y + (p1.y - p0.y) * f))

            let taper = pow(sin(.pi * t), 0.62)
            let breath = 0.88 + 0.12 * sin(t * 7.5 + 0.3)
            ws.append(maxWidth * CGFloat(taper * breath))
        }
        fillRibbon(in: &ctx, points: pts, widths: ws, shading: shading)
    }
}

/// Animatable sculpted-porcelain & hand-sketched optical lens barrel:
/// - Smooth continuous variable-width open ribbons (zero beaded dots!)
/// - 128 3D directionally-lit organic knurling grooves (varying width, contrast, length + paired highlight ridges)
/// - Silky 6-blade sweeping curved optical iris with soft inter-blade shadows & smooth tapered overlap lips
/// - Cool crystal glass dome with vivid feathered crescent specular highlight & airy flat center opening
private struct PolaroidLensBarrelView: View, Animatable {
    let diameter: CGFloat
    var irisOpenness: CGFloat
    let isSecretVault: Bool
    let scheme: ColorScheme

    var animatableData: CGFloat {
        get { irisOpenness }
        set { irisOpenness = newValue }
    }

    /// Soft muted celadon-graphite ink so every ring, tick, and iris seam stays velvety rather than laser-sharp.
    private var ink: Color {
        scheme == .dark ? Color.white : Color(red: 0.34, green: 0.41, blue: 0.40)
    }

    var body: some View {
        let d = diameter
        let dark = scheme == .dark
        let outerR = d * 0.486
        let stepR = d * 0.456
        let tickOuterR = d * 0.438
        let tickInnerR = d * 0.388
        let midBezelR = d * 0.372
        let glassD = d * 0.646
        let open = min(max(irisOpenness, 0), 1)

        return ZStack {
            // 1. Soft diffused barrel relief + open variable-width ribbons + gentle 3D-lit organic knurling
            Canvas { ctx, size in
                let center = CGPoint(x: size.width / 2, y: size.height / 2)

                // Soft ambient occlusion halo cast gently toward bottom-right by the raised porcelain lens barrel
                let aoRect = CGRect(
                    x: center.x - outerR + 2.5,
                    y: center.y - outerR + 3.5,
                    width: outerR * 2,
                    height: outerR * 2
                )
                ctx.fill(
                    Path(ellipseIn: aoRect),
                    with: .radialGradient(
                        Gradient(colors: dark
                            ? [Color.black.opacity(0.22), Color.black.opacity(0.07), .clear]
                            : [ink.opacity(0.07), ink.opacity(0.025), .clear]),
                        center: CGPoint(x: center.x + 2.5, y: center.y + 3.5),
                        startRadius: midBezelR * 0.85,
                        endRadius: outerR * 1.08
                    )
                )

                // Outermost open soft porcelain contour ribbon — breaks freely across top `POLACLIP LENS` brow
                PolaroidBrush.fillTaperedArcRibbon(
                    in: &ctx,
                    center: center,
                    radius: outerR,
                    startDeg: -46,
                    endDeg: 226,
                    maxWidth: 1.35,
                    minWidth: 0.0,
                    shading: .linearGradient(
                        Gradient(colors: [
                            ink.opacity(dark ? 0.07 : 0.06),
                            ink.opacity(dark ? 0.19 : 0.17)
                        ]),
                        startPoint: CGPoint(x: center.x - outerR, y: center.y - outerR),
                        endPoint: CGPoint(x: center.x + outerR, y: center.y + outerR)
                    ),
                    lightAngleDeg: -132,
                    organicAmp: 0.26,
                    steps: 84
                )

                // Secondary subtle broken inner step arcs (soft low-contrast relief)
                PolaroidBrush.fillTaperedArcRibbon(
                    in: &ctx,
                    center: center,
                    radius: stepR,
                    startDeg: 142,
                    endDeg: 234,
                    maxWidth: 0.95,
                    shading: .color(ink.opacity(dark ? 0.12 : 0.11)),
                    organicAmp: 0.20,
                    steps: 36
                )
                PolaroidBrush.fillTaperedArcRibbon(
                    in: &ctx,
                    center: center,
                    radius: stepR,
                    startDeg: -38,
                    endDeg: 122,
                    maxWidth: 1.10,
                    shading: .linearGradient(
                        Gradient(colors: [
                            ink.opacity(dark ? 0.06 : 0.05),
                            ink.opacity(dark ? 0.18 : 0.15)
                        ]),
                        startPoint: CGPoint(x: center.x, y: center.y - stepR),
                        endPoint: CGPoint(x: center.x + stepR, y: center.y + stepR)
                    ),
                    lightAngleDeg: -132,
                    organicAmp: 0.20,
                    steps: 48
                )

                // 128 soft 3D directionally-lit organic milled knurling grooves (gentle pastel relief, never stark black)
                let tickCount = 128
                for i in 0..<tickCount {
                    let deg = Double(i) * (360.0 / Double(tickCount))
                    if (deg >= 232 && deg <= 308) || (deg >= 56 && deg <= 124) { continue }

                    let distTop = min(abs(deg - 232), abs(deg - 308))
                    let distBot = min(abs(deg - 56), abs(deg - 124))
                    let windowFade = min(1.0, min(distTop, distBot) / 18.0)

                    let rad = deg * .pi / 180.0
                    let lightFacing = cos((deg - (-132.0)) * .pi / 180.0)
                    let shadowFactor = 0.28 + 0.72 * pow(0.5 - 0.5 * lightFacing, 0.85)
                    let grazingFactor = 0.58 + 0.42 * abs(sin((deg - (-132.0)) * .pi / 180.0))

                    let orgA = sin(Double(i) * 0.87 + 0.3)
                    let orgB = cos(Double(i) * 2.19 - 0.5)
                    let orgC = sin(Double(i) * 4.71 + 1.1)
                    let cluster = 0.5 + 0.5 * (orgA * 0.48 + orgB * 0.34 + orgC * 0.18)

                    let alpha = (dark ? 0.28 : 0.28) * windowFade * shadowFactor * grazingFactor * (0.30 + 0.70 * cluster)
                    guard alpha > 0.015 else { continue }

                    let lw = CGFloat(0.38 + 0.72 * cluster * (0.38 + 0.62 * shadowFactor))
                    let innerJitter = CGFloat(orgB * 1.05)
                    let outerJitter = CGFloat(orgC * 0.90)
                    let spanScale = CGFloat(0.68 + 0.32 * windowFade * (0.74 + 0.26 * cluster))
                    let midR = (tickOuterR + tickInnerR) * 0.5
                    let halfSpan = (tickOuterR - tickInnerR) * 0.5 * spanScale
                    let r1 = midR - halfSpan + innerJitter
                    let r2 = midR + halfSpan + outerJitter

                    let p1 = CGPoint(x: center.x + CGFloat(cos(rad)) * r1, y: center.y + CGFloat(sin(rad)) * r1)
                    let p2 = CGPoint(x: center.x + CGFloat(cos(rad)) * r2, y: center.y + CGFloat(sin(rad)) * r2)
                    var groove = Path()
                    groove.move(to: p1)
                    groove.addLine(to: p2)
                    ctx.stroke(
                        groove,
                        with: .linearGradient(
                            Gradient(colors: [
                                ink.opacity(alpha * 0.30),
                                ink.opacity(alpha),
                                ink.opacity(alpha * 0.38)
                            ]),
                            startPoint: p1,
                            endPoint: p2
                        ),
                        style: StrokeStyle(lineWidth: lw, lineCap: .round)
                    )
                }

                // Soft matte porcelain mid-barrel collar (diffused gentle tonal step, zero harsh chrome wire)
                let midRect = CGRect(x: center.x - midBezelR, y: center.y - midBezelR, width: midBezelR * 2, height: midBezelR * 2)
                ctx.fill(
                    Path(ellipseIn: midRect),
                    with: .linearGradient(
                        Gradient(colors: dark
                            ? [Color.white.opacity(0.06), Color.black.opacity(0.18)]
                            : [Color.white.opacity(0.54), ink.opacity(0.07)]),
                        startPoint: CGPoint(x: midRect.minX, y: midRect.minY),
                        endPoint: CGPoint(x: midRect.maxX, y: midRect.maxY)
                    )
                )
                PolaroidBrush.fillTaperedArcRibbon(
                    in: &ctx,
                    center: center,
                    radius: midBezelR,
                    startDeg: 152,
                    endDeg: 322,
                    maxWidth: 1.50,
                    shading: .linearGradient(
                        Gradient(colors: [
                            ink.opacity(dark ? 0.08 : 0.08),
                            ink.opacity(dark ? 0.22 : 0.22),
                            ink.opacity(dark ? 0.08 : 0.07)
                        ]),
                        startPoint: CGPoint(x: center.x - midBezelR, y: center.y + midBezelR * 0.4),
                        endPoint: CGPoint(x: center.x + midBezelR * 0.6, y: center.y - midBezelR)
                    ),
                    organicAmp: 0.18,
                    steps: 56
                )
                PolaroidBrush.fillTaperedArcRibbon(
                    in: &ctx,
                    center: center,
                    radius: midBezelR,
                    startDeg: -14,
                    endDeg: 130,
                    maxWidth: 1.65,
                    shading: .linearGradient(
                        Gradient(colors: [
                            ink.opacity(dark ? 0.08 : 0.07),
                            ink.opacity(dark ? 0.24 : 0.24),
                            ink.opacity(dark ? 0.09 : 0.08)
                        ]),
                        startPoint: CGPoint(x: center.x + midBezelR, y: center.y - midBezelR * 0.2),
                        endPoint: CGPoint(x: center.x - midBezelR * 0.4, y: center.y + midBezelR)
                    ),
                    organicAmp: 0.18,
                    steps: 52
                )
            }
            .frame(width: d, height: d)
            .blur(radius: 0.35)

            // Crisp-yet-soft curved barrel typography rendered unblurred above the softly feathered rings
            Canvas { ctx, size in
                let center = CGPoint(x: size.width / 2, y: size.height / 2)
                drawArcText(
                    "POLACLIP LENS",
                    in: &ctx,
                    center: center,
                    radius: d * 0.460,
                    centerAngleDeg: -90,
                    stepDeg: 4.35,
                    flipBottom: false,
                    fontSize: max(6.8, d * 0.044),
                    color: ink.opacity(dark ? 0.36 : 0.48)
                )
                drawArcText(
                    isSecretVault ? "ENCRYPT · E2EE" : "f/2.8 · · 28mm",
                    in: &ctx,
                    center: center,
                    radius: d * 0.416,
                    centerAngleDeg: 90,
                    stepDeg: 4.15,
                    flipBottom: true,
                    fontSize: max(6.4, d * 0.041),
                    color: ink.opacity(dark ? 0.32 : 0.44)
                )
            }
            .frame(width: d, height: d)

            // 2. Soft frosted optical crystal dome + calm open ~70° curved 6-blade iris (velvety low contrast, ZERO sharp chrome!)
            ZStack {
                // Misty cool celadon-glass optical cavity
                Circle()
                    .fill(
                        RadialGradient(
                            colors: dark
                                ? [Color(red: 0.62, green: 0.72, blue: 0.74).opacity(0.09 * open + 0.03),
                                   Color.black.opacity(0.42)]
                                : [Color(red: 0.86, green: 0.90, blue: 0.90).opacity(0.55),
                                   Color(red: 0.66, green: 0.73, blue: 0.73).opacity(0.24 + 0.08 * (1 - open))],
                            center: UnitPoint(x: 0.42, y: 0.40),
                            startRadius: 2,
                            endRadius: glassD * 0.54
                        )
                    )

                // 6-Blade Calm Wide-Arc Optical Iris (`rho = 1.04R` -> open serene ~68° Leica diaphragm arcs, NOT a tight turbofan!)
                Canvas { ctx, size in
                    let c = CGPoint(x: size.width / 2, y: size.height / 2)
                    let R = min(size.width, size.height) * 0.50
                    let pupilR = R * 0.39 * open
                    let rho = R * 1.04
                    // Exact internal tangency to center pupil: (rho - dc) == pupilR!
                    // At open = 1: dc = 0.65R (wide, serene ~68° sweeping curves matching the reference lens).
                    // At open = 0: dc = 1.04R (all 6 gentle curves meet cleanly at the dead center!).
                    let dc = rho - pupilR
                    let rimR = R * 1.03
                    let cosPhi = max(-0.98, min(0.98, (dc * dc + rho * rho - rimR * rimR) / max(0.001, 2.0 * dc * rho)))
                    let phi = acos(Double(cosPhi))
                    let twist = Double(1.0 - open) * 0.45 - 0.32

                    for i in 0..<6 {
                        let alpha = Double(i) * (.pi / 3.0) + twist
                        let arcCenter = CGPoint(
                            x: c.x + CGFloat(cos(alpha)) * dc,
                            y: c.y + CGFloat(sin(alpha)) * dc
                        )
                        let aStart = alpha + .pi
                        let aEnd = aStart + phi
                        let startPt = CGPoint(
                            x: arcCenter.x + CGFloat(cos(aStart)) * rho,
                            y: arcCenter.y + CGFloat(sin(aStart)) * rho
                        )
                        let endPt = CGPoint(
                            x: arcCenter.x + CGFloat(cos(aEnd)) * rho,
                            y: arcCenter.y + CGFloat(sin(aEnd)) * rho
                        )
                        let endAngleFromLens = atan2(Double(endPt.y - c.y), Double(endPt.x - c.x))

                        let nextAlpha = alpha + (.pi / 3.0)
                        let nextArcCenter = CGPoint(
                            x: c.x + CGFloat(cos(nextAlpha)) * dc,
                            y: c.y + CGFloat(sin(nextAlpha)) * dc
                        )
                        let nextStart = nextAlpha + .pi
                        let nextEnd = nextStart + phi
                        let nextEndPt = CGPoint(
                            x: nextArcCenter.x + CGFloat(cos(nextEnd)) * rho,
                            y: nextArcCenter.y + CGFloat(sin(nextEnd)) * rho
                        )
                        let nextEndAngleFromLens = atan2(Double(nextEndPt.y - c.y), Double(nextEndPt.x - c.x))

                        var petal = Path()
                        petal.addArc(center: arcCenter, radius: rho, startAngle: Angle(radians: aStart), endAngle: Angle(radians: aEnd), clockwise: false)
                        petal.addArc(center: c, radius: rimR, startAngle: Angle(radians: endAngleFromLens), endAngle: Angle(radians: nextEndAngleFromLens), clockwise: false)
                        petal.addArc(center: nextArcCenter, radius: rho, startAngle: Angle(radians: nextEnd), endAngle: Angle(radians: nextStart), clockwise: true)
                        if pupilR > 0.5 {
                            petal.addArc(center: c, radius: pupilR, startAngle: Angle(radians: nextAlpha + .pi), endAngle: Angle(radians: alpha + .pi), clockwise: true)
                        }
                        petal.closeSubpath()

                        // Ultra-soft misty petal shading (gentle translucent celadon mist, zero metallic contrast!)
                        let leafLight = 0.5 + 0.5 * cos(alpha + 2.1)
                        ctx.fill(
                            petal,
                            with: .linearGradient(
                                Gradient(colors: dark
                                    ? [Color.white.opacity(0.05 + 0.05 * (1 - open) + 0.03 * leafLight),
                                       Color.black.opacity(0.09)]
                                    : [Color.white.opacity(0.26 + 0.14 * leafLight),
                                       ink.opacity(0.07 + 0.05 * (1 - open))]),
                                startPoint: startPt,
                                endPoint: nextEndPt
                            )
                        )

                        // Single whisper-soft curved seam arc (NO harsh dark shadow band, NO glaring white chrome edge!)
                        let aStartDeg = aStart * 180.0 / .pi
                        let aEndDeg = aEnd * 180.0 / .pi
                        PolaroidBrush.fillTaperedArcRibbon(
                            in: &ctx,
                            center: arcCenter,
                            radius: rho,
                            startDeg: aStartDeg,
                            endDeg: aEndDeg,
                            maxWidth: 0.95,
                            shading: .linearGradient(
                                Gradient(colors: [
                                    ink.opacity(dark ? (0.24 + 0.12 * (1 - open)) : (0.24 + 0.12 * (1 - open))),
                                    ink.opacity(dark ? 0.10 : 0.11),
                                    ink.opacity(dark ? 0.03 : 0.03)
                                ]),
                                startPoint: startPt,
                                endPoint: endPt
                            ),
                            organicAmp: 0.0,
                            steps: 36
                        )
                    }

                    // Serene frosted pearl optical center (flat soft mist, subtle single open contour)
                    if open > 0.06 {
                        let pupilRect = CGRect(x: c.x - pupilR, y: c.y - pupilR, width: pupilR * 2, height: pupilR * 2)
                        ctx.fill(
                            Path(ellipseIn: pupilRect),
                            with: .linearGradient(
                                Gradient(colors: dark
                                    ? [Color.white.opacity(0.07 * open), Color.black.opacity(0.22 * open)]
                                    : [Color.white.opacity(0.46 * open), ink.opacity(0.06 * open)]),
                                startPoint: CGPoint(x: pupilRect.minX, y: pupilRect.minY),
                                endPoint: CGPoint(x: pupilRect.maxX, y: pupilRect.maxY)
                            )
                        )
                        PolaroidBrush.fillTaperedArcRibbon(
                            in: &ctx,
                            center: c,
                            radius: pupilR,
                            startDeg: 138,
                            endDeg: 350,
                            maxWidth: 0.85,
                            shading: .color(ink.opacity((dark ? 0.18 : 0.18) * Double(open))),
                            organicAmp: 0.05,
                            steps: 32
                        )
                    }
                }
                .clipShape(Circle())
                .blur(radius: 0.55) // Soft optical veil so blades sit dreamily BEHIND frosted curved glass!

                // Dreamy Frosted-Glass Dome Reflection (soft generously blurred curved sheen, ZERO sharp edges!)
                Canvas { ctx, size in
                    let c = CGPoint(x: size.width / 2, y: size.height / 2)
                    let R = min(size.width, size.height) * 0.50
                    let gloss = 0.26 + 0.74 * Double(open)

                    // Broad milky frosted-glass light wash sweeping across upper-left dome into center pupil
                    let domeRect = CGRect(x: c.x - R * 0.96, y: c.y - R * 0.96, width: R * 1.38, height: R * 1.18)
                    ctx.fill(
                        Path(ellipseIn: domeRect),
                        with: .radialGradient(
                            Gradient(colors: [
                                Color.white.opacity((dark ? 0.20 : 0.66) * gloss),
                                Color.white.opacity((dark ? 0.06 : 0.24) * gloss),
                                Color.clear
                            ]),
                            center: CGPoint(x: c.x - R * 0.30, y: c.y - R * 0.38),
                            startRadius: 2,
                            endRadius: R * 0.86
                        )
                    )

                    // Soft luminous curved crescent sheen nestled inside the upper-left dome wash
                    let outerArcR = R * 0.84
                    let innerArcR = R * 0.56
                    let startA = 198.0 * .pi / 180.0
                    let endA = 266.0 * .pi / 180.0
                    let steps = 30
                    var crescent = Path()
                    for i in 0...steps {
                        let t = Double(i) / Double(steps)
                        let a = startA + (endA - startA) * t
                        let bulge = pow(sin(.pi * t), 0.90)
                        let rOut = outerArcR - (outerArcR - innerArcR) * 0.16 * CGFloat(1 - bulge)
                        let pt = CGPoint(x: c.x + CGFloat(cos(a)) * rOut, y: c.y + CGFloat(sin(a)) * rOut)
                        if i == 0 { crescent.move(to: pt) } else { crescent.addLine(to: pt) }
                    }
                    for i in (0...steps).reversed() {
                        let t = Double(i) / Double(steps)
                        let a = startA + (endA - startA) * t
                        let bulge = pow(sin(.pi * t), 0.90)
                        let rIn = outerArcR - (outerArcR - innerArcR) * CGFloat(bulge)
                        let pt = CGPoint(x: c.x + CGFloat(cos(a)) * rIn, y: c.y + CGFloat(sin(a)) * rIn)
                        crescent.addLine(to: pt)
                    }
                    crescent.closeSubpath()

                    ctx.fill(
                        crescent,
                        with: .radialGradient(
                            Gradient(colors: [
                                Color.white.opacity((dark ? 0.40 : 0.92) * gloss),
                                Color.white.opacity((dark ? 0.18 : 0.48) * gloss),
                                Color.white.opacity(0.0)
                            ]),
                            center: CGPoint(x: c.x - R * 0.40, y: c.y - R * 0.46),
                            startRadius: 2,
                            endRadius: R * 0.62
                        )
                    )

                    // Soft misty lower-right glass rim bounce
                    PolaroidBrush.fillTaperedArcRibbon(
                        in: &ctx,
                        center: c,
                        radius: R * 0.80,
                        startDeg: 18,
                        endDeg: 82,
                        maxWidth: max(3.2, size.width * 0.052),
                        shading: .color(Color.white.opacity((dark ? 0.14 : 0.56) * gloss)),
                        organicAmp: 0.0,
                        steps: 24
                    )
                }
                .clipShape(Circle())
                .blur(radius: 2.4)

                // Whisper-quiet closed-eye privacy icon centered ONLY when shutter blades are closed (密钥)
                Image(systemName: "eye.slash.fill")
                    .font(.system(size: max(14, glassD * 0.21), weight: .semibold))
                    .foregroundStyle(ink.opacity(dark ? 0.36 : 0.42))
                    .scaleEffect(0.72 + 0.28 * (1 - open))
                    .opacity(Double(max(0, 1 - open * 2.2)))

                // Softly diffused inner glass cavity shadow (velvety ceramic depth, ZERO sharp wire ring!)
                Circle()
                    .strokeBorder(
                        LinearGradient(
                            colors: dark
                                ? [Color.black.opacity(0.45), Color.white.opacity(0.14)]
                                : [ink.opacity(0.30), ink.opacity(0.10), Color.white.opacity(0.55)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 3.6
                    )
                    .blur(radius: 2.0)
                    .clipShape(Circle())

                // Subtle soft matte edge grounding the glass well
                Circle()
                    .strokeBorder(
                        LinearGradient(
                            colors: dark
                                ? [Color.white.opacity(0.16), Color.white.opacity(0.05)]
                                : [ink.opacity(0.28), ink.opacity(0.12), ink.opacity(0.20)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1.05
                    )
                    .blur(radius: 0.45)
            }
            .frame(width: glassD, height: glassD)
        }
        .frame(width: d, height: d)
    }

    /// Draws razor-sharp character-by-character curved text along a circular lens barrel arc.
    private func drawArcText(
        _ text: String,
        in ctx: inout GraphicsContext,
        center: CGPoint,
        radius: CGFloat,
        centerAngleDeg: Double,
        stepDeg: Double,
        flipBottom: Bool,
        fontSize: CGFloat,
        color: Color
    ) {
        let chars = Array(text)
        guard !chars.isEmpty else { return }
        let totalSpan = Double(chars.count - 1) * stepDeg
        let startDeg = flipBottom
            ? (centerAngleDeg + totalSpan / 2.0)
            : (centerAngleDeg - totalSpan / 2.0)

        for (idx, ch) in chars.enumerated() {
            if ch == " " { continue }
            let angleDeg = flipBottom
                ? (startDeg - Double(idx) * stepDeg)
                : (startDeg + Double(idx) * stepDeg)
            let rad = angleDeg * .pi / 180.0
            let pt = CGPoint(
                x: center.x + CGFloat(cos(rad)) * radius,
                y: center.y + CGFloat(sin(rad)) * radius
            )
            let rotationRad = flipBottom ? (rad - .pi / 2.0) : (rad + .pi / 2.0)
            var glyphCtx = ctx
            glyphCtx.translateBy(x: pt.x, y: pt.y)
            glyphCtx.rotate(by: Angle(radians: rotationRad))
            let resolved = glyphCtx.resolve(
                Text(String(ch))
                    .font(.system(size: fontSize, weight: .semibold, design: .rounded))
                    .foregroundStyle(color)
            )
            glyphCtx.draw(resolved, at: .zero, anchor: .center)
        }
    }
}

/// Fixed right-hand camera control grip in `TopTrayView`:
/// - Upper zone: fixed-height vertical shelf pills (`最近`, `常用`, `密钥`, custom groups, `+ 新建`)
///   that smoothly scroll vertically when exceeding 4–6 items (and accept card drops to pin).
/// - Lower zone: permanent vermilion shutter button + live frame counter, always clickable even
///   in compact (小) mode with 60 overflowing cards.
struct CameraControlGrip: View {
    @ObservedObject var model: DrawerModel
    @ObservedObject var store: ClipStore
    @ObservedObject var pinboard: Pinboard
    let itemCount: Int
    let limit: Int
    let cardHeight: CGFloat
    let onShutter: () -> Void

    @State private var shutterHover = false
    @State private var shutterPressed = false
    @Environment(\.colorScheme) private var scheme
    @ObservedObject private var settings = PolaSettings.shared

    private var isCompact: Bool { cardHeight <= 170 }
    private var isLarge: Bool { cardHeight >= 220 }
    private var rowHeight: CGFloat { isCompact ? 26 : (isLarge ? 28 : 27) }
    private var rowSpacing: CGFloat { isCompact ? 4 : 4.5 }
    private var shutterRingSize: CGFloat { isCompact ? 32 : 36 }
    // Strictly even diameter so (shutterRingSize - shutterCoreSize) / 2 is an exact integer (5pt / 6pt) with zero subpixel drift.
    private var shutterCoreSize: CGFloat { isCompact ? 22 : 24 }
    private var shutterZoneHeight: CGFloat { isCompact ? 50 : (isLarge ? 58 : 54) }
    private var maxVisibleRowsWithoutScroll: Int { isCompact ? 4 : (isLarge ? 6 : 5) }

    var body: some View {
        let totalRows = 1 + pinboard.groups.count + 1 // 最近 + groups + 新建
        let needsScrollHint = totalRows > maxVisibleRowsWithoutScroll
        VStack(spacing: 0) {
            ZStack(alignment: .bottom) {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: rowSpacing) {
                        shelfRow(.recent, label: L10n.tr("最近"), symbol: "clock", color: Paper.vermilion, count: nil)
                        ForEach(pinboard.groups) { g in
                            shelfRow(
                                .group(g.name),
                                label: L10n.pinGroup(g.name),
                                symbol: g.isSecretGroup ? "key.fill" : (g.isBuiltIn ? "star.fill" : "tag.fill"),
                                color: g.color,
                                count: pinboard.count(in: g.name)
                            )
                        }
                        Button { model.beginNewGroup() } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "plus")
                                    .font(.system(size: 9.5, weight: .semibold))
                                Text(L10n.tr("新建"))
                                    .font(.system(size: 10.5, weight: .medium))
                            }
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .frame(height: rowHeight)
                            .background(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .fill(Color.primary.opacity(scheme == .dark ? 0.05 : 0.035))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                                            .strokeBorder(Color.primary.opacity(scheme == .dark ? 0.10 : 0.08), lineWidth: 0.75)
                                    )
                            )
                            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .help(L10n.tr("新建常驻分组（名称 + 颜色）"))
                    }
                    .padding(.horizontal, 8)
                    .padding(.top, 8)
                    .padding(.bottom, needsScrollHint ? 12 : 6)
                }

                if needsScrollHint {
                    LinearGradient(
                        colors: [.clear, (scheme == .dark ? Color.black : Color.white).opacity(0.28)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: 16)
                    .allowsHitTesting(false)
                }
            }
            .frame(maxHeight: .infinity)

            Rectangle()
                .fill(Color.primary.opacity(0.08))
                .frame(height: 0.75)
                .padding(.horizontal, 10)

            shutterButton
                .frame(maxWidth: .infinity)
                .frame(height: shutterZoneHeight)
                .padding(.horizontal, 6)
                .padding(.bottom, isCompact ? 3 : 5)
        }
        .background(Color.primary.opacity(scheme == .dark ? 0.045 : 0.028))
        .contextMenu {
            Button(settings.trayGripSide == .leading ? L10n.tr("将功能栏移到右侧（经典）") : L10n.tr("将功能栏移到左侧（推荐 · 近首卡）")) {
                withAnimation(PolaMotion.controlAnimation()) {
                    settings.trayGripSide = settings.trayGripSide == .leading ? .trailing : .leading
                }
            }
        }
    }

    @ViewBuilder
    private func shelfRow(_ shelf: Shelf, label: String, symbol: String, color: Color, count: Int?) -> some View {
        let selected = model.shelf == shelf
        let targeted = shelf.groupName != nil && model.shelfDropTarget == shelf.groupName
        HStack(spacing: 5) {
            Image(systemName: symbol)
                .font(.system(size: 9.5, weight: selected ? .bold : .semibold))
                .foregroundStyle(selected ? Color.white : color.opacity(0.88))
                .frame(width: 12)
            Text(label)
                .font(.system(size: 11, weight: selected ? .semibold : .medium))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 2)
            if let count, count > 0 {
                Text("\(count)")
                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
                    .opacity(selected ? 0.92 : 0.50)
            }
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity)
        .frame(height: rowHeight)
        .foregroundStyle(selected ? Color.white : Color.primary.opacity(0.78))
        .background {
            if selected {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(color)
                    .shadow(color: color.opacity(scheme == .dark ? 0.30 : 0.22), radius: 4, y: 1.5)
            } else if targeted {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(color.opacity(0.14))
            }
        }
        .overlay {
            if targeted {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(color, lineWidth: 1.75)
            }
        }
        .scaleEffect(targeted ? 1.05 : 1.0)
        .animation(.spring(response: 0.24, dampingFraction: 0.65), value: targeted)
        .transaction { tx in
            if !targeted { tx.animation = nil }
        }
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onTapGesture { model.selectShelf(shelf, store: store) }
        .onDrop(of: DrawerView.dropTypes, isTargeted: Binding(
            get: { targeted },
            set: { on in
                guard let name = shelf.groupName else { return }
                if on { model.shelfDropTarget = name } else if model.shelfDropTarget == name { model.shelfDropTarget = nil }
            })) { providers in
            guard let group = shelf.groupName else { return false }
            model.shelfDropTarget = nil
            if let id = model.draggingItemID, let item = model.item(id: id, store: store) {
                model.pinDirect(item, group: group)
                return true
            }
            return model.pinProviders(providers, group: group)
        }
    }

    private var shutterButton: some View {
        Button {
            shutterPressed = true
            onShutter()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                shutterPressed = false
            }
        } label: {
            HStack(spacing: 7) {
                ZStack(alignment: .center) {
                    Circle()
                        .fill(scheme == .dark ? Color.white.opacity(0.08) : Color.white.opacity(0.55))
                        .overlay(
                            Circle().strokeBorder(
                                (scheme == .dark ? Color.white : Color.black).opacity(shutterHover ? 0.28 : 0.14),
                                lineWidth: 1.0
                            )
                        )
                        .frame(width: shutterRingSize, height: shutterRingSize)
                        .shadow(color: .black.opacity(scheme == .dark ? 0.32 : 0.10), radius: 3.5, x: 0, y: 0.5)
                    Circle()
                        .fill(
                            RadialGradient(
                                colors: settings.accentTheme.shutterGradientColors.map(Color.init(nsColor:)),
                                center: UnitPoint(x: 0.38, y: 0.34), startRadius: 1, endRadius: 18
                            )
                        )
                        .frame(width: shutterCoreSize, height: shutterCoreSize)
                        .scaleEffect(shutterPressed ? 0.88 : (shutterHover ? 1.06 : 1.0))
                        .shadow(color: Paper.vermilion.opacity(shutterHover ? 0.48 : 0.26), radius: shutterHover ? 5 : 2.5, x: 0, y: 0)
                }
                .frame(width: shutterRingSize, height: shutterRingSize)
                VStack(alignment: .leading, spacing: 1) {
                    Text(L10n.tr("快门"))
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(Color.primary.opacity(shutterHover ? 1.0 : 0.82))
                    Text(String(format: "%02d/%02d", itemCount, limit))
                        .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { shutterHover = $0 }
        .animation(.spring(response: 0.2, dampingFraction: 0.65), value: shutterHover)
        .animation(.spring(response: 0.15, dampingFraction: 0.6), value: shutterPressed)
        .help(L10n.tr("快门截图：自动收起暗盒并呼出系统十字框选截屏，松手即入盒并同步"))
    }
}
