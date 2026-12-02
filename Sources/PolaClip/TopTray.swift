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
            if model.shelf == .recent {
                KindSwitcher(model: model, isOpen: $kindMenuOpen)
                    .anchorPreference(key: KindMenuAnchorPreferenceKey.self, value: .bounds) { $0 }
                    .topBarHoverTooltip(title: "类型筛选", detail: "切换全部、文本、图片、链接或密钥")
            }
            if model.shelf == .recent && !store.items.isEmpty {
                Button { model.confirmClearRecent = true } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("清空「最近」全部 \(store.items.count) 项（二次确认，不影响常驻常用与密钥）")
                .topBarHoverTooltip(title: "清空最近", detail: "清空临时记录，不影响常驻常用与密钥")
            }
            TempSessionHeaderButton(iconSize: 12.5)
                .topBarHoverTooltip(title: "临时互联", detail: "纯内存端到端临时会话，不影响永久同步组")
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
                title: updater.topBarPillLabel == nil ? "检查更新" : "发现新版本",
                detail: updater.topBarPillLabel == nil ? "当前已是最新版，点按检查" : "点按查看更新说明并一键升级"
            )
            Button { model.pinned.toggle(); model.onPinChanged?(model.pinned) } label: {
                Image(systemName: model.pinned ? "pin.fill" : "pin")
                    .rotationEffect(.degrees(model.pinned ? 0 : 35))
                    .foregroundStyle(model.pinned ? Paper.vermilion : .secondary)
                    .frame(width: 18, height: 18)
            }
            .buttonStyle(.plain)
            .accessibilityHint(model.pinned ? "已锁钉：暗盒常驻" : "锁钉：保持暗盒展开，便于连续复制")
            .topBarHoverTooltip(
                title: model.pinned ? "取消锁钉" : "锁钉常驻",
                detail: model.pinned ? "移出后自动收起暗盒" : "保持暗盒展开，便于连续复制卡片"
            )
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
            .accessibilityHint(settings.unreadUpdateBadgeCount > 0 ? "设置（有 \(settings.unreadUpdateBadgeCount) 项新改动）" : "设置")
            .topBarHoverTooltip(title: "偏好设置", detail: "管理跨设备同步、快捷键与隐私")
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

    @MainActor
    private func playLensEject(_ cue: LensEjectCue?) async {
        var reset = Transaction()
        reset.disablesAnimations = true
        withTransaction(reset) {
            flyingCue = cue
            ejectPhase = cue != nil ? .flash : .idle
            // Beat 1: Xenon flash blooms & 6-blade iris contracts while print stays hidden inside slot
            filmVisible = false
            shutterFlashing = cue != nil
        }
        guard let cue else { return }
        if model.shelf == .recent, model.visibleItems(store).first?.imageURL == cue.imageURL,
           (model.stripScroller.liveOffset ?? 0) > 0 {
            model.stripScroller.scroll(to: 0, duration: 0.30)
        }
        do {
            // Beat 2: Print slides out FLAT in 3D perspective (76° pitch) straight from the horizontal slot
            try await Task.sleep(for: .milliseconds(95))
            withAnimation(.easeOut(duration: 0.10)) {
                filmVisible = true
            }
            withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                ejectPhase = .emergingFlat
            }
            try await Task.sleep(for: .milliseconds(65))
            shutterFlashing = false

            // Beat 3: Print pitches upright in 3D (76° -> 0°, facing straight forward) as Polaroid develops
            try await Task.sleep(for: .milliseconds(165))
            withAnimation(.spring(response: 0.32, dampingFraction: 0.80)) {
                ejectPhase = .standingUp
            }

            // Beat 4: Print glides smoothly left into Card Slot #1 and settles into the real strip
            try await Task.sleep(for: .milliseconds(250))
            withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
                ejectPhase = .glidingToSlot
            }
            try await Task.sleep(for: .milliseconds(270))
            withAnimation(.easeOut(duration: 0.08)) {
                filmVisible = false
            }
            try await Task.sleep(for: .milliseconds(80))
            flyingCue = nil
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
        return ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .center, spacing: 18) {
                    if let group = model.shelf.groupName {
                        AddPinnedCard(width: card.width, height: card.height) { model.beginManualAdd(group: group) }
                        if items.isEmpty {
                            let sideWord = settings.trayGripSide == .leading ? "左侧" : "右侧"
                            Text("右键「最近」里的卡片 › 收入常驻分组，\n或直接把卡片拖到\(sideWord)的分组标签上")
                                .font(.system(size: 11)).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                                .frame(height: card.height)
                        }
                    } else if items.isEmpty {
                        EmptyDrawer().frame(width: max(200, visibleW - 52), height: card.height)
                    }
                    ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                        PolaroidCardView(item: item, model: model, index: idx, width: card.width, fixedHeight: card.height)
                            .background(DemoAnchor(key: DemoMode.cardAnchor(idx)))
                            .id(item.id)
                            .opacity(model.presented ? 1 : 0)
                            .offset(y: model.presented ? 0 : -6)
                            .scaleEffect(model.presented ? 1 : 0.98, anchor: .top)
                            .animation(.spring(response: 0.22, dampingFraction: 0.86).delay(Double(min(idx, 6)) * 0.014),
                                       value: model.presented)
                            .transition(.asymmetric(insertion: .move(edge: .leading).combined(with: .opacity),
                                                    removal: .opacity))
                    }
                }
                .padding(.horizontal, 22)
                .padding(.top, TrayLayout.stripTopPadding)
                .padding(.bottom, TrayLayout.stripBottomPadding)
                .animation(.spring(response: 0.34, dampingFraction: 0.84), value: items.map(\.id))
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
                    flashPulse: shutterFlashing,
                    lensCapClosed: isSecretVault,
                    cardsOccupiedWidth: occupiedWidth
                )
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
                    onPage: { dir in page(dir, items: items, metrics: stripEdgeState.metrics, proxy: proxy) }
                )
            }
            .overlay(alignment: .bottom) {
                if model.multiSelectedIDs.isEmpty && !items.isEmpty {
                    let sideWord = settings.trayGripSide == .leading ? "左侧" : "右侧"
                    Text("⌘ 点击多选 · ⇧ 连选 · 拖出可贴桌面便利贴 · 拖到\(sideWord)分组可收藏")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(.tertiary)
                        .padding(.bottom, 3.5)
                        .allowsHitTesting(false)
                }
            }
            .onAppear {
                let initial = StripMetrics(
                    offset: model.stripScroller.liveOffset ?? 0,
                    contentWidth: items.isEmpty ? 0 : expectedWidth,
                    visibleWidth: visibleW
                )
                stripEdgeState.update(initial)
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
            .onChange(of: model.selectedID) { _, id in
                guard let id else { return }
                withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(id, anchor: .center) }
            }
        }
    }
}

/// Holds live scroll metrics off `TopTrayView` and publishes ONLY when the
/// left/right overflow chevron visibility actually flips — keeping horizontal
/// scrolling completely free of SwiftUI body re-evaluations.
@MainActor
final class StripEdgeButtonsState: ObservableObject {
    @Published private(set) var canPageBack = false
    @Published private(set) var canPageForward = false
    var metrics = StripMetrics()

    func update(_ next: StripMetrics) {
        metrics = next
        let back = next.canPageBack
        let fwd = next.canPageForward
        if canPageBack != back { canPageBack = back }
        if canPageForward != fwd { canPageForward = fwd }
    }
}

private struct StripEdgeArrowsOverlay: View {
    @ObservedObject var edgeState: StripEdgeButtonsState
    let prominent: Bool
    let onPage: (Int) -> Void

    var body: some View {
        ZStack {
            HStack {
                if edgeState.canPageBack {
                    TrayPageButton(systemName: "chevron.left", help: "向左翻页（鼠标滚轮也可左右滚动）", prominent: prominent) {
                        onPage(-1)
                    }
                    .padding(.leading, 8)
                    .transition(.opacity.combined(with: .scale(scale: 0.85)))
                }
                Spacer(minLength: 0)
                if edgeState.canPageForward {
                    TrayPageButton(systemName: "chevron.right", help: "向右翻页（鼠标滚轮也可左右滚动）", prominent: prominent) {
                        onPage(1)
                    }
                    .padding(.trailing, 8)
                    .transition(.opacity.combined(with: .scale(scale: 0.85)))
                }
            }
        }
        .animation(.easeOut(duration: 0.16), value: edgeState.canPageBack)
        .animation(.easeOut(duration: 0.16), value: edgeState.canPageForward)
    }
}

extension TopTrayView {
    /// ‹ / ›: about 75% of the visible strip (3–4 prints), animated.
    fileprivate func page(_ direction: Int, items: [ClipItem], metrics: StripMetrics, proxy: ScrollViewProxy) {
        if model.stripScroller.page(direction) {
            return
        }
        // Fallback without the AppKit scroll view: jump by whole cards.
        guard !items.isEmpty else { return }
        let target = StripScroller.pagedOffset(from: metrics.offset, direction: direction, metrics: metrics)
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

    static let options: [(ClipKind?, String, String)] = [
        (nil, "全部类型", "square.grid.2x2"),
        (.image, "照片", "photo"),
        (.text, "文字", "text.alignleft"),
        (.link, "链接", "link"),
        (.secret, "密钥", "key"),
    ]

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
                    .font(.system(size: isFiltered ? 10.5 : 12, weight: isFiltered ? .semibold : .medium))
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
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill((isFiltered ? color : Color.primary).opacity(bgOpacity))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .fixedSize()
        .accessibilityHint("按类型分组查看")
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
    var lensDiam: CGFloat { (h * 0.67).rounded() }
    var trailingPad: CGFloat { max(56, (h * 0.29).rounded()) }
    var lensCenter: CGPoint {
        CGPoint(
            x: stripSize.width - trailingPad - lensDiam / 2,
            y: (h * 0.425).rounded()
        )
    }
    var flashSize: CGSize {
        CGSize(width: max(46, (lensDiam * 0.48).rounded()), height: max(20, (lensDiam * 0.215).rounded()))
    }
    var flashCenter: CGPoint {
        CGPoint(
            x: lensCenter.x - (lensDiam * 0.98).rounded(),
            y: lensCenter.y - (lensDiam * 0.14).rounded()
        )
    }
    var flashLeftX: CGFloat {
        flashCenter.x - flashSize.width / 2
    }
    var viewfinderSize: CGFloat {
        max(16, (lensDiam * 0.165).rounded())
    }
    var viewfinderCenter: CGPoint {
        CGPoint(
            x: flashCenter.x - flashSize.width * 0.10,
            y: lensCenter.y + (lensDiam * 0.19).rounded()
        )
    }
    /// Bottom film ejection slot shifted cleanly lower & left so there is generous breathing room
    /// below the lens barrel and 30pt+ clear air before the bottom-right PolaClip version stamp.
    var slotWidth: CGFloat {
        max(104, (lensDiam * 0.96).rounded())
    }
    var slotCenter: CGPoint {
        CGPoint(
            x: lensCenter.x - (lensDiam * 0.58).rounded(),
            y: h - 14
        )
    }
}

struct PolaroidBodyEtch: View {
    let itemCount: Int
    let limit: Int
    let flashPulse: Bool
    var lensCapClosed = false
    var cardsOccupiedWidth: CGFloat = 0
    var showSpec = true
    @Environment(\.colorScheme) private var scheme

    private var strokeTint: Color { scheme == .dark ? Color.white : Color.black }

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

                // 3. Minimalist viewfinder square + self-timer indicator dot beneath the flash
                HStack(spacing: max(6, (optics.viewfinderSize * 0.38).rounded())) {
                    RoundedRectangle(cornerRadius: max(4, (optics.viewfinderSize * 0.24).rounded()), style: .continuous)
                        .fill(strokeTint.opacity(scheme == .dark ? 0.05 : 0.025))
                        .overlay(
                            RoundedRectangle(cornerRadius: max(4, (optics.viewfinderSize * 0.24).rounded()), style: .continuous)
                                .strokeBorder(strokeTint.opacity(scheme == .dark ? 0.22 : 0.16), lineWidth: 0.9)
                        )
                        .frame(width: optics.viewfinderSize, height: optics.viewfinderSize)

                    Circle()
                        .fill(strokeTint.opacity(scheme == .dark ? 0.06 : 0.03))
                        .overlay(
                            Circle()
                                .strokeBorder(strokeTint.opacity(scheme == .dark ? 0.22 : 0.16), lineWidth: 0.85)
                        )
                        .frame(width: max(5.5, (optics.viewfinderSize * 0.28).rounded()),
                               height: max(5.5, (optics.viewfinderSize * 0.28).rounded()))
                }
                .position(x: optics.viewfinderCenter.x + 4, y: optics.viewfinderCenter.y)
                .opacity(flashOpacity)

                // 4. Machined Polaroid/Leica optical lens barrel + animated 6-blade iris + crisp curved typography
                PolaroidLensBarrelView(
                    diameter: optics.lensDiam,
                    irisOpenness: targetIrisOpenness,
                    isSecretVault: lensCapClosed,
                    scheme: scheme
                )
                .position(optics.lensCenter)
                .opacity(chassisScaleOpacity)

                // 5. Recessed double-bevel film ejection slot (shifted slightly lower & left)
                filmEjectionSlot(width: optics.slotWidth)
                    .position(optics.slotCenter)
                    .opacity(chassisScaleOpacity)

                // 6. Debossed PolaClip brand + version stamp in bottom-right corner
                if showSpec {
                    VStack(alignment: .trailing, spacing: 1.5) {
                        Text("PolaClip")
                            .font(.system(size: 11.5, weight: .heavy, design: .rounded))
                            .foregroundStyle(strokeTint.opacity(scheme == .dark ? 0.22 : 0.18))
                        Text(
                            lensCapClosed
                                ? "ENCRYPT · \(compactVersionLabel)"
                                : String(format: "%@ · %02d/%02d", compactVersionLabel, itemCount, limit)
                        )
                        .font(.system(size: 8.2, weight: .semibold, design: .monospaced))
                        .tracking(0.55)
                        .foregroundStyle(strokeTint.opacity(scheme == .dark ? 0.30 : 0.26))
                    }
                    .padding(.trailing, 16)
                    .padding(.bottom, 10)
                    .opacity(lensOccluded ? 0.45 : 1.0)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
            .animation(.spring(response: 0.44, dampingFraction: 0.80), value: targetIrisOpenness)
            .animation(.easeOut(duration: 0.22), value: flashOccluded)
            .animation(.easeOut(duration: 0.22), value: lensOccluded)
        }
    }

    private func cameraShoulderSilhouette(optics: PolaroidOptics, canvasSize: CGSize) -> some View {
        let topY = max(8, optics.lensCenter.y - optics.lensDiam * 0.56)
        let leftX = max(20, optics.flashLeftX - optics.lensDiam * 0.36)
        let cornerR = min(56, optics.lensDiam * 0.38)
        return Path { p in
            p.move(to: CGPoint(x: leftX, y: canvasSize.height - 6))
            p.addLine(to: CGPoint(x: leftX, y: topY + cornerR))
            p.addQuadCurve(
                to: CGPoint(x: leftX + cornerR, y: topY),
                control: CGPoint(x: leftX, y: topY)
            )
            p.addLine(to: CGPoint(x: canvasSize.width, y: topY))
        }
        .stroke(
            LinearGradient(
                colors: [
                    strokeTint.opacity(0.0),
                    strokeTint.opacity(scheme == .dark ? 0.14 : 0.11),
                    strokeTint.opacity(scheme == .dark ? 0.12 : 0.09),
                    strokeTint.opacity(0.03)
                ],
                startPoint: .bottomLeading,
                endPoint: .topTrailing
            ),
            style: StrokeStyle(lineWidth: 0.95, lineCap: .round, lineJoin: .round)
        )
    }

    private func fresnelFlashLamp(size: CGSize, occluded: Bool) -> some View {
        let firing = flashPulse && !occluded
        let ribCount = 15
        return ZStack {
            // Soft recessed reflector well
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: scheme == .dark
                            ? [Color.white.opacity(firing ? 0.72 : 0.10), Color.white.opacity(firing ? 0.35 : 0.04)]
                            : [Color.black.opacity(0.065), Color.white.opacity(0.42), Color.black.opacity(0.045)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )

            // Warm xenon lamp glow core (suppressed when occluded so it never looks like a stray artifact)
            if !occluded {
                Ellipse()
                    .fill(
                        RadialGradient(
                            colors: firing
                                ? [Color(red: 1.0, green: 0.98, blue: 0.92).opacity(0.95), Color(red: 1.0, green: 0.88, blue: 0.70).opacity(0.45), .clear]
                                : [Color(red: 1.0, green: 0.97, blue: 0.91).opacity(scheme == .dark ? 0.24 : 0.80),
                                   Color(red: 1.0, green: 0.92, blue: 0.80).opacity(scheme == .dark ? 0.08 : 0.25),
                                   .clear],
                            center: .center,
                            startRadius: 2,
                            endRadius: size.width * 0.44
                        )
                    )
                    .frame(width: size.width * 0.86, height: size.height * 0.82)
            }

            // Fine vertical Fresnel prism ribs
            HStack(spacing: max(1.8, (size.width - 14) / CGFloat(ribCount))) {
                ForEach(0..<ribCount, id: \.self) { _ in
                    Capsule()
                        .fill(strokeTint.opacity(scheme == .dark ? (firing ? 0.35 : 0.14) : (firing ? 0.06 : 0.10)))
                        .frame(width: 0.75)
                }
            }
            .padding(.horizontal, 5)
            .padding(.vertical, 3.5)

            // Subtle horizontal xenon tube glint across center
            Capsule()
                .fill(Color.white.opacity(firing ? 0.95 : (occluded ? 0.05 : (scheme == .dark ? 0.16 : 0.55))))
                .frame(width: size.width * 0.58, height: 2.2)
                .blur(radius: firing ? 2.5 : 1.0)

            // Machined outer bezel rim + inner specular bevel
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            strokeTint.opacity(scheme == .dark ? 0.26 : 0.18),
                            strokeTint.opacity(scheme == .dark ? 0.12 : 0.09)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.95
                )
        }
        .frame(width: size.width, height: size.height)
        .shadow(color: firing ? Color(red: 1.0, green: 0.94, blue: 0.82).opacity(0.82) : .clear, radius: 18)
        .animation(.easeOut(duration: firing ? 0.03 : 0.18), value: firing)
    }

    private func filmEjectionSlot(width: CGFloat) -> some View {
        ZStack {
            // Outer machined pill bezel
            Capsule()
                .fill(scheme == .dark ? Color.white.opacity(0.04) : Color.white.opacity(0.45))
                .overlay(
                    Capsule()
                        .strokeBorder(
                            LinearGradient(
                                colors: [
                                    strokeTint.opacity(scheme == .dark ? 0.22 : 0.16),
                                    Color.white.opacity(scheme == .dark ? 0.08 : 0.65)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 0.9
                        )
                )
                .frame(width: width, height: 10.5)

            // Inner deep recessed dark slot opening
            Capsule()
                .fill(
                    LinearGradient(
                        colors: scheme == .dark
                            ? [Color.black.opacity(0.65), Color.black.opacity(0.32)]
                            : [Color.black.opacity(0.24), Color.black.opacity(0.11)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .frame(width: max(24, width - 10), height: 4.2)
        }
    }
}

/// Animatable machined optical lens barrel with 96-tick radial knurling, crisp curved arc engravings
/// (`POLACLIP LENS` / `f/2.8 · 28mm`), 6-blade smoothly opening/closing mechanical iris, and dynamic glass specular highlight.
private struct PolaroidLensBarrelView: View, Animatable {
    let diameter: CGFloat
    var irisOpenness: CGFloat
    let isSecretVault: Bool
    let scheme: ColorScheme

    var animatableData: CGFloat {
        get { irisOpenness }
        set { irisOpenness = newValue }
    }

    private var ink: Color { scheme == .dark ? Color.white : Color.black }

    var body: some View {
        let d = diameter
        let outerR = d * 0.50
        let tickOuterR = d * 0.455
        let tickInnerMajor = d * 0.415
        let tickInnerMinor = d * 0.428
        let midBezelD = d * 0.785
        let glassD = d * 0.635
        let open = min(max(irisOpenness, 0), 1)

        return ZStack {
            // 1. Sculpted outer lens housing rings + 96 precision radial ticks + crisp curved arc engravings
            Canvas { ctx, size in
                let center = CGPoint(x: size.width / 2, y: size.height / 2)

                // Soft outer ambient rim ring
                let outerPath = Path(ellipseIn: CGRect(x: center.x - outerR, y: center.y - outerR, width: outerR * 2, height: outerR * 2))
                ctx.stroke(outerPath, with: .color(ink.opacity(scheme == .dark ? 0.16 : 0.12)), lineWidth: 1.0)

                // Secondary subtle step ring just inside outer edge
                let stepR = outerR - 3.5
                let stepPath = Path(ellipseIn: CGRect(x: center.x - stepR, y: center.y - stepR, width: stepR * 2, height: stepR * 2))
                ctx.stroke(stepPath, with: .color(ink.opacity(scheme == .dark ? 0.08 : 0.06)), lineWidth: 0.7)

                // 96 precision radial knurling ticks (leaving clean breathing arcs for top/bottom text)
                let tickCount = 96
                for i in 0..<tickCount {
                    let deg = Double(i) * (360.0 / Double(tickCount))
                    // Leave clean arc windows at top (238°..302°) and bottom (62°..118°)
                    let inTopGap = (deg >= 238 && deg <= 302)
                    let inBottomGap = (deg >= 62 && deg <= 118)
                    if inTopGap || inBottomGap { continue }

                    let rad = deg * .pi / 180.0
                    let isMajor = (i % 4 == 0)
                    let r1 = isMajor ? tickInnerMajor : tickInnerMinor
                    let r2 = tickOuterR
                    var p = Path()
                    p.move(to: CGPoint(x: center.x + CGFloat(cos(rad)) * r1, y: center.y + CGFloat(sin(rad)) * r1))
                    p.addLine(to: CGPoint(x: center.x + CGFloat(cos(rad)) * r2, y: center.y + CGFloat(sin(rad)) * r2))
                    ctx.stroke(
                        p,
                        with: .color(ink.opacity(isMajor ? (scheme == .dark ? 0.28 : 0.23) : (scheme == .dark ? 0.14 : 0.11))),
                        style: StrokeStyle(lineWidth: isMajor ? 0.9 : 0.55, lineCap: .round)
                    )
                }

                // Crisp curved top engraving: "POLACLIP LENS"
                drawArcText(
                    "POLACLIP LENS",
                    in: &ctx,
                    center: center,
                    radius: d * 0.436,
                    centerAngleDeg: -90,
                    stepDeg: 4.5,
                    flipBottom: false,
                    fontSize: max(6.8, d * 0.044),
                    color: ink.opacity(scheme == .dark ? 0.34 : 0.30)
                )

                // Crisp curved bottom engraving: "f/2.8 · 28mm" (or "ENCRYPT · E2EE" in Secret Vault)
                drawArcText(
                    isSecretVault ? "ENCRYPT · E2EE" : "f/2.8 · 28mm",
                    in: &ctx,
                    center: center,
                    radius: d * 0.436,
                    centerAngleDeg: 90,
                    stepDeg: 4.4,
                    flipBottom: true,
                    fontSize: max(6.6, d * 0.042),
                    color: ink.opacity(scheme == .dark ? 0.32 : 0.28)
                )
            }
            .frame(width: d, height: d)

            // 2. Machined mid-barrel 3D bevel ring (top-left bright rim, bottom-right soft shadow)
            Circle()
                .fill(
                    LinearGradient(
                        colors: scheme == .dark
                            ? [Color.white.opacity(0.08), Color.black.opacity(0.22)]
                            : [Color.white.opacity(0.68), Color.black.opacity(0.055)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .overlay(
                    Circle()
                        .strokeBorder(
                            LinearGradient(
                                colors: scheme == .dark
                                    ? [Color.white.opacity(0.26), Color.white.opacity(0.07)]
                                    : [Color.white.opacity(0.92), Color.black.opacity(0.18)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 1.5
                        )
                )
                .frame(width: midBezelD, height: midBezelD)
                .shadow(color: Color.black.opacity(scheme == .dark ? 0.28 : 0.07), radius: 5, x: 1.5, y: 2.5)

            // 3. Recessed optical well + true animated 6-blade curved aperture iris + dynamic glass specular highlight
            ZStack {
                // Deep optical glass cavity
                Circle()
                    .fill(
                        RadialGradient(
                            colors: scheme == .dark
                                ? [Color.white.opacity(0.08 * open + 0.04), Color.black.opacity(0.45)]
                                : [Color.black.opacity(0.02), Color.black.opacity(0.08 + 0.04 * (1 - open))],
                            center: .center,
                            startRadius: 2,
                            endRadius: glassD * 0.52
                        )
                    )

                // 6-Blade Mechanical Curved Iris Aperture (physically sweeps open <-> closed!)
                Canvas { ctx, size in
                    let c = CGPoint(x: size.width / 2, y: size.height / 2)
                    let R = min(size.width, size.height) * 0.50
                    // Pupil radius smoothly shrinks from 34% (open) down to 0% (closed shutter!)
                    let pupilR = R * 0.34 * open
                    let twist = Double(1.0 - open) * 0.52 // ~30° mechanical iris blade rotation as it closes

                    for i in 0..<6 {
                        let a0 = Double(i) * (.pi / 3.0) + twist
                        let a1 = a0 + (.pi / 3.0) * 1.18
                        let innerPt = CGPoint(x: c.x + CGFloat(cos(a0)) * pupilR, y: c.y + CGFloat(sin(a0)) * pupilR)
                        let nextInnerPt = CGPoint(
                            x: c.x + CGFloat(cos(a0 + .pi / 3.0)) * pupilR,
                            y: c.y + CGFloat(sin(a0 + .pi / 3.0)) * pupilR
                        )
                        let outerPt1 = CGPoint(x: c.x + CGFloat(cos(a1)) * R * 1.04, y: c.y + CGFloat(sin(a1)) * R * 1.04)
                        let outerPt0 = CGPoint(x: c.x + CGFloat(cos(a0 + 0.25)) * R * 1.04, y: c.y + CGFloat(sin(a0 + 0.25)) * R * 1.04)

                        // Curved shutter leaf shape
                        var blade = Path()
                        blade.move(to: innerPt)
                        blade.addQuadCurve(
                            to: outerPt1,
                            control: CGPoint(
                                x: (nextInnerPt.x + outerPt1.x) * 0.52 + CGFloat(cos(a0 + 1.1)) * R * 0.08,
                                y: (nextInnerPt.y + outerPt1.y) * 0.52 + CGFloat(sin(a0 + 1.1)) * R * 0.08
                            )
                        )
                        blade.addLine(to: outerPt0)
                        blade.closeSubpath()

                        let shadeOffset = (i % 2 == 0) ? 0.015 : 0.0
                        let bladeFill: Color = scheme == .dark
                            ? Color.white.opacity(0.09 + 0.05 * (1 - open) + shadeOffset)
                            : Color.black.opacity(0.045 + 0.045 * (1 - open) + shadeOffset)
                        ctx.fill(blade, with: .color(bladeFill))

                        // Crisp overlapping curved blade lip edge
                        var lip = Path()
                        lip.move(to: innerPt)
                        lip.addQuadCurve(
                            to: outerPt1,
                            control: CGPoint(
                                x: (nextInnerPt.x + outerPt1.x) * 0.52 + CGFloat(cos(a0 + 1.1)) * R * 0.08,
                                y: (nextInnerPt.y + outerPt1.y) * 0.52 + CGFloat(sin(a0 + 1.1)) * R * 0.08
                            )
                        )
                        ctx.stroke(
                            lip,
                            with: .color(ink.opacity(scheme == .dark ? (0.24 + 0.12 * (1 - open)) : (0.17 + 0.10 * (1 - open)))),
                            style: StrokeStyle(lineWidth: 0.85, lineCap: .round)
                        )
                    }

                    // Soft recessed optical glass pupil when iris is open (subtle depth, never a solid opaque ball)
                    if open > 0.06 {
                        let pupilRect = CGRect(x: c.x - pupilR, y: c.y - pupilR, width: pupilR * 2, height: pupilR * 2)
                        ctx.fill(
                            Path(ellipseIn: pupilRect),
                            with: .radialGradient(
                                Gradient(colors: scheme == .dark
                                    ? [Color.black.opacity(0.42 * open), Color.white.opacity(0.08 * open)]
                                    : [Color.black.opacity(0.06 * open), Color.black.opacity(0.14 * open)]),
                                center: CGPoint(x: c.x + pupilR * 0.18, y: c.y + pupilR * 0.18),
                                startRadius: 1,
                                endRadius: max(4, pupilR * 1.15)
                            )
                        )
                        ctx.stroke(
                            Path(ellipseIn: pupilRect),
                            with: .color(ink.opacity(0.16 * open)),
                            lineWidth: 0.75
                        )
                    }
                }
                .clipShape(Circle())

                // Dynamic Curved Glass Specular Crescent Highlight (bright glossy dome when open, soft matte satin when closed!)
                Canvas { ctx, size in
                    let c = CGPoint(x: size.width / 2, y: size.height / 2)
                    let r = min(size.width, size.height) * 0.38
                    let gloss = 0.28 + 0.72 * open

                    // Main upper-left curved glass reflection arc
                    var crescent = Path()
                    crescent.addArc(center: c, radius: r, startAngle: .degrees(198), endAngle: .degrees(262), clockwise: false)
                    ctx.stroke(
                        crescent,
                        with: .color(Color.white.opacity((scheme == .dark ? 0.34 : 0.88) * gloss)),
                        style: StrokeStyle(lineWidth: max(4.5, size.width * 0.082), lineCap: .round)
                    )

                    // Soft outer glass dome bloom on top-left
                    let domeRect = CGRect(x: c.x - r * 1.05, y: c.y - r * 1.05, width: r * 1.35, height: r * 1.05)
                    ctx.fill(
                        Path(ellipseIn: domeRect),
                        with: .radialGradient(
                            Gradient(colors: [
                                Color.white.opacity((scheme == .dark ? 0.14 : 0.45) * gloss),
                                Color.clear
                            ]),
                            center: CGPoint(x: c.x - r * 0.38, y: c.y - r * 0.44),
                            startRadius: 2,
                            endRadius: r * 0.85
                        )
                    )

                    // Subtle cool bottom-right bounce specular
                    var bounce = Path()
                    bounce.addArc(center: c, radius: r * 1.04, startAngle: .degrees(22), endAngle: .degrees(68), clockwise: false)
                    ctx.stroke(
                        bounce,
                        with: .color(Color.white.opacity((scheme == .dark ? 0.14 : 0.42) * gloss)),
                        style: StrokeStyle(lineWidth: max(2.2, size.width * 0.036), lineCap: .round)
                    )
                }
                .clipShape(Circle())
                .blur(radius: 0.6)

                // Whisper-quiet closed-eye privacy icon centered ONLY when shutter blades are closed (密钥)
                Image(systemName: "eye.slash.fill")
                    .font(.system(size: max(14, glassD * 0.21), weight: .semibold))
                    .foregroundStyle(ink.opacity(scheme == .dark ? 0.38 : 0.30))
                    .scaleEffect(0.72 + 0.28 * (1 - open))
                    .opacity(Double(max(0, 1 - open * 2.2)))

                // Crisp inner metallic glass rim bevel
                Circle()
                    .strokeBorder(
                        LinearGradient(
                            colors: scheme == .dark
                                ? [Color.black.opacity(0.45), Color.white.opacity(0.24)]
                                : [Color.black.opacity(0.24), Color.white.opacity(0.85)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1.5
                    )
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
                        shelfRow(.recent, label: "最近", symbol: "clock", color: Paper.vermilion, count: nil)
                        ForEach(pinboard.groups) { g in
                            shelfRow(
                                .group(g.name),
                                label: g.name,
                                symbol: g.isSecretGroup ? "key.fill" : (g.isBuiltIn ? "star.fill" : "tag.fill"),
                                color: g.color,
                                count: pinboard.count(in: g.name)
                            )
                        }
                        Button { model.beginNewGroup() } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "plus")
                                    .font(.system(size: 9.5, weight: .semibold))
                                Text("新建")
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
                        .help("新建常驻分组（名称 + 颜色）")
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
            Button(settings.trayGripSide == .leading ? "将功能栏移到右侧（经典）" : "将功能栏移到左侧（推荐 · 近首卡）") {
                withAnimation(.easeInOut(duration: 0.16)) {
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
                    Text("截屏")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(Color.primary.opacity(shutterHover ? 1.0 : 0.82))
                    Text(String(format: "%02d/%02d", itemCount, limit))
                        .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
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
        .help("快门截图：自动收起暗盒并呼出系统十字框选截屏，松手即入盒并同步")
    }
}
