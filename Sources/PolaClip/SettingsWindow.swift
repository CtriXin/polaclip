import AppKit
import Carbon
import Combine
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class SettingsTabState: ObservableObject {
    @Published var selected: SettingsTab
    @Published var edgeSubTab: AppearanceEdgeSubTab = .style
    init(_ initial: SettingsTab) { self.selected = initial }
}

/// The four-tab Settings window.
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    /// The Settings window shows PINs, QR codes, pairing links and Pinboard
    /// secrets, so by default it is invisible to screen sharing and recording
    /// (C2). 防投屏隐身 off (remote desktop use) makes it `.readOnly`.
    static func makeWindow(hide: Bool = ScreenCaptureProtection.storedHide()) -> NSWindow {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 880, height: 720),
                         styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
                         backing: .buffered, defer: false)
        w.title = "PolaClip"
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent = true
        w.isMovableByWindowBackground = true
        w.sharingType = ScreenCaptureProtection.sharingType(hide: hide)
        return w
    }

    private var window: NSWindow?
    private let tabState = SettingsTabState(.home)
    private let edge: EdgeTriggerController
    private let settings: PolaSettings
    /// The real tray / drawer, shown live beside 触发区域 (实时联调预览).
    weak var drawer: DrawerController? {
        didSet {
            drawer?.onSettingsPreviewLayout = { [weak self] frame, layout, side in
                self?.stepAside(from: frame, layout: layout, side: side)
            }
        }
    }
    private var previewActive = false
    private var prePreviewOrigin: NSPoint?
    private var lastNudgedOrigin: NSPoint?
    private var bag = Set<AnyCancellable>()
    var onRerunOnboarding: (() -> Void)?
    var onShowWhatsNew: (() -> Void)?
    var onShortcutChanged: (() -> Void)?
    var onEdgeSettingsChanged: (() -> Void)?
    var onTestShutter: (() -> Void)?

    init(edge: EdgeTriggerController, settings: PolaSettings? = nil) {
        self.edge = edge
        let settings = settings ?? .shared
        self.settings = settings
        super.init()
        // The tab, the edge sub-tab, or the toggle changing turns the live dual preview on / off.
        tabState.$selected.removeDuplicates().map { _ in () }
            .merge(with: tabState.$edgeSubTab.removeDuplicates().map { _ in () })
            .merge(with: settings.$livePreview.removeDuplicates().map { _ in () })
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.syncLivePreview() }
            .store(in: &bag)
        // Switching away to another app (e.g. T3 Code) immediately dismisses the top live preview
        // so the red trigger strip and preview tray never linger over other apps.
        let nc = NotificationCenter.default
        nc.publisher(for: NSApplication.didResignActiveNotification)
            .merge(with: nc.publisher(for: NSApplication.didBecomeActiveNotification))
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.syncLivePreview() }
            .store(in: &bag)
    }

    /// Whether 唤出方式's live dual preview (control bar + real tray) should run.
    static func wantsLivePreview(
        windowVisible: Bool,
        tab: SettingsTab,
        edgeSubTab: AppearanceEdgeSubTab = .trigger,
        livePreview: Bool,
        appActive: Bool = true
    ) -> Bool {
        windowVisible && appActive && tab == .edge && edgeSubTab == .trigger && livePreview
    }

    /// Re-applies 防投屏隐身 to the open Settings window at once.
    func applyScreenCaptureProtection(_ hide: Bool) {
        window?.sharingType = ScreenCaptureProtection.sharingType(hide: hide)
    }

    private func syncLivePreview() {
        let visible = window.map { $0.isVisible && !$0.isMiniaturized } ?? false
        let active = NSApp?.isActive ?? true
        if Self.wantsLivePreview(
            windowVisible: visible,
            tab: tabState.selected,
            edgeSubTab: tabState.edgeSubTab,
            livePreview: settings.livePreview,
            appActive: active
        ) {
            enterLivePreview()
        } else {
            exitLivePreview()
        }
    }

    private func enterLivePreview() {
        guard let w = window, let drawer else { return }
        let first = !previewActive
        previewActive = true
        if first { edge.setAdjusting(true, source: "preview") }
        guard let screen = w.screen ?? WindowPlacement.screenUnderMouse() else { return }
        drawer.beginSettingsPreview(screen: screen)
    }

    private func exitLivePreview() {
        guard previewActive else { return }
        previewActive = false
        drawer?.endSettingsPreview()
        edge.setAdjusting(false, source: "preview")
        let restore = prePreviewOrigin
        let nudged = lastNudgedOrigin
        prePreviewOrigin = nil
        lastNudgedOrigin = nil
        if let w = window, w.isVisible, !w.isMiniaturized,
           let restore,
           Self.shouldRestoreOrigin(current: w.frame.origin, nudged: nudged) {
            w.setFrame(NSRect(origin: restore, size: w.frame.size), display: true, animate: true)
        }
    }

    /// Restores the pre-preview origin only if the user hasn't manually dragged Settings elsewhere.
    static func shouldRestoreOrigin(current: NSPoint, nudged: NSPoint?, tolerance: CGFloat = 12) -> Bool {
        guard let nudged else { return false }
        return abs(current.x - nudged.x) <= tolerance && abs(current.y - nudged.y) <= tolerance
    }

    /// Moves Settings off the preview tray / drawer on the same screen, so
    /// the glowing bar, the tray and the sliders are all visible at once.
    private func stepAside(from tray: NSRect, layout: DrawerLayout, side: EdgeSide) {
        guard previewActive, let w = window,
              let vf = (w.screen ?? NSScreen.screens.first { $0.frame.intersects(tray) })?.visibleFrame,
              let origin = Self.nudgedOrigin(window: w.frame, tray: tray, layout: layout, side: side, visibleFrame: vf)
        else { return }
        if prePreviewOrigin == nil {
            prePreviewOrigin = w.frame.origin
        }
        lastNudgedOrigin = origin
        w.setFrame(NSRect(origin: origin, size: w.frame.size), display: true, animate: true)
    }

    /// Where Settings should move to clear the preview, or nil to stay put.
    /// Top: its top edge sits 12 pt under the tray (never below
    /// `visibleFrame.minY + 12`). Side: it slides 12 pt clear of the drawer.
    static func nudgedOrigin(window wf: NSRect, tray: NSRect, layout: DrawerLayout, side: EdgeSide,
                             visibleFrame vf: NSRect, gap: CGFloat = 12) -> NSPoint? {
        var o = wf.origin
        switch layout {
        case .top:
            let limit = tray.minY - gap
            guard wf.maxY > limit else { return nil }
            o.y = max(limit - wf.height, vf.minY + gap)
        case .side:
            guard wf.intersects(tray.insetBy(dx: -gap, dy: 0)) else { return nil }
            o.x = side == .left ? tray.maxX + gap : tray.minX - gap - wf.width
            if wf.width + 2 * gap <= vf.width { o.x = min(max(o.x, vf.minX + gap), vf.maxX - gap - wf.width) }
        }
        o = NSPoint(x: o.x.rounded(), y: o.y.rounded())
        return o == wf.origin ? nil : o
    }

    /// Opens (or re-opens) Settings centred on `screen`, by default the
    /// screen under the pointer, never blindly on the first display.
    /// Passing `tab: nil` keeps the user's current tab when the window is already open.
    func show(tab: SettingsTab? = nil, screen: NSScreen? = nil) {
        let isNew = window == nil
        if let tab {
            tabState.selected = tab
        } else if isNew {
            tabState.selected = .home
        }
        if window == nil {
            let root = SettingsView(settings: .shared, sync: .shared, tabState: tabState, edge: edge,
                                    onRerunOnboarding: { [weak self] in self?.onRerunOnboarding?() },
                                    onShowWhatsNew: { [weak self] in self?.onShowWhatsNew?() },
                                    onShortcutChanged: { [weak self] in self?.onShortcutChanged?() },
                                    onEdgeChanged: { [weak self] in self?.onEdgeSettingsChanged?() },
                                    onTestShutter: { [weak self] in self?.onTestShutter?() })
            let w = Self.makeWindow(hide: settings.hideFromScreenCapture)
            w.contentViewController = NSHostingController(rootView: root.polaTint().polaLocalizedRoot())
            w.setContentSize(NSSize(width: 880, height: 720))
            w.layoutIfNeeded()
            w.isReleasedWhenClosed = false
            w.delegate = self
            window = w
        }
        if let w = window {
            WindowPlacement.present(w, on: screen, isNew: isNew)
            nudgeClearOfOpenDrawer()
            if isNew {
                w.alphaValue = 0
            }
        }
        AppDelegate.applyAppIcon()
        // Stay in `.accessory` policy so opening/closing Settings never makes macOS's menu bar or Dock jump.
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        // Prevent macOS from auto-focusing the left sidebar Search TextField on first open
        // (which flashes a focus ring / system input-source pill on the left side of Settings).
        window?.makeFirstResponder(nil)
        if isNew, let w = window {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.10
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                w.animator().alphaValue = 1
            }
        }
        DispatchQueue.main.async { [weak self] in
            if isNew {
                self?.window?.makeFirstResponder(nil)
            }
            self?.syncLivePreview()
            self?.nudgeClearOfOpenDrawer()
        }
    }

    /// Ensures the Settings window titlebar (traffic lights & drag area) is never covered
    /// underneath a pinned or open TopTray / side drawer.
    func nudgeClearOfOpenDrawer() {
        guard let w = window, let info = drawer?.visibleFrameInfo,
              let vf = (w.screen ?? NSScreen.screens.first { $0.frame.intersects(info.frame) })?.visibleFrame,
              let origin = Self.nudgedOrigin(window: w.frame, tray: info.frame, layout: info.layout, side: info.side, visibleFrame: vf)
        else { return }
        w.setFrame(NSRect(origin: origin, size: w.frame.size), display: true, animate: false)
    }

    func windowDidMiniaturize(_ notification: Notification) { syncLivePreview() }
    func windowDidDeminiaturize(_ notification: Notification) { syncLivePreview() }
    func windowDidBecomeKey(_ notification: Notification) { syncLivePreview() }
    func windowDidResignKey(_ notification: Notification) { syncLivePreview() }

    func windowWillClose(_ notification: Notification) {
        exitLivePreview()
        edge.setAdjusting(false, source: "tab")
        edge.setAdjusting(false, source: "slider")
        window = nil
    }
}

enum SettingsTab: String, CaseIterable, Hashable, Identifiable {
    case home, skills, edge, sync, pinboard, privacy, general, about
    var id: String { rawValue }
    var title: String {
        switch self {
        case .home: return L10n.tr("首页")
        case .skills: return L10n.tr("能力")
        case .edge: return L10n.tr("外观与唤出")
        case .sync: return L10n.tr("多设备")
        case .pinboard: return L10n.tr("钉板")
        case .privacy: return L10n.tr("隐私与排除")
        case .general: return L10n.tr("通用")
        case .about: return L10n.tr("关于")
        }
    }
    var symbol: String {
        switch self {
        case .home: return "house"
        case .skills: return "square.grid.2x2"
        case .edge: return "paintbrush"
        case .sync: return "wifi"
        case .pinboard: return "pin"
        case .privacy: return "lock.shield"
        case .general: return "gearshape"
        case .about: return "info.circle"
        }
    }

    static let primarySidebarTabs: [SettingsTab] = [.home, .skills, .edge, .sync]
    static let systemSidebarTabs: [SettingsTab] = [.pinboard, .general, .about]
}

struct SettingsView: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var settings: PolaSettings
    @ObservedObject var sync: CrossSync
    @ObservedObject var tabState: SettingsTabState
    @ObservedObject private var updater = AppUpdater.shared
    let edge: EdgeTriggerController
    var onRerunOnboarding: () -> Void
    var onShowWhatsNew: () -> Void = {}
    var onShortcutChanged: () -> Void
    var onEdgeChanged: () -> Void
    var onTestShutter: () -> Void = {}
    @State private var searchQuery = ""

    private var searchResults: [SettingsSearchItem] {
        SettingsCatalog.search(searchQuery)
    }

    private var isSearching: Bool {
        !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebarPane
                .frame(width: 204)
            Rectangle()
                .fill(SettingsCanvasPalette.hairline(scheme))
                .frame(width: 1)
                .ignoresSafeArea(.container, edges: .top)
            contentPane
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .ignoresSafeArea(.container, edges: .top)
        }
        .ignoresSafeArea(.container, edges: .top)
        .background(SettingsCanvasPalette.canvas(scheme).ignoresSafeArea(.container, edges: .top))
        .frame(width: 880, height: 720)
    }

    private var sidebarPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Brand header (authentic PolaClip BrandMark)
            HStack(spacing: 9) {
                BrandMark()
                    .frame(width: 22, height: 22)
                Text("PolaClip")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(SettingsCanvasPalette.ink(scheme))
                Spacer()
            }
            .padding(.horizontal, 18)
            .padding(.top, 44)
            .padding(.bottom, 16)

            // Compact inline search field
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundStyle(SettingsCanvasPalette.muted(scheme))
                TextField(L10n.tr("搜索…"), text: $searchQuery)
                    .textFieldStyle(.plain)
                    .focusEffectDisabled()
                    .font(.system(size: 12))
                if !searchQuery.isEmpty {
                    Button { searchQuery = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help(L10n.tr("清空搜索"))
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(scheme == .dark ? Color.white.opacity(0.06) : Color.black.opacity(0.045))
            )
            .padding(.horizontal, 14)
            .padding(.bottom, 16)

            // Primary navigation group
            VStack(spacing: 4) {
                ForEach(SettingsTab.primarySidebarTabs) { tab in
                    sidebarRow(tab)
                }
            }
            .padding(.horizontal, 14)

            Rectangle()
                .fill(SettingsCanvasPalette.hairline(scheme))
                .frame(height: 1)
                .padding(.horizontal, 18)
                .padding(.vertical, 12)

            // System / management group
            VStack(spacing: 4) {
                ForEach(SettingsTab.systemSidebarTabs) { tab in
                    sidebarRow(tab)
                }
            }
            .padding(.horizontal, 14)

            Spacer(minLength: 10)

            // Compact footer: update pill, unread badge jump, advanced mode toggle, status
            VStack(alignment: .leading, spacing: 8) {
                if settings.unreadUpdateBadgeCount > 0 && !isSearching {
                    Button {
                        if let first = SettingsCatalog.unreadEntries(seen: settings.seenUpdateBadges).first {
                            withAnimation(.easeInOut(duration: 0.14)) { tabState.selected = first.tab }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(Color(nsColor: .systemBlue))
                                .frame(width: 6, height: 6)
                            Text(L10n.fmt("%@ 项必看待看", String(describing: settings.unreadUpdateBadgeCount)))
                                .font(.system(size: 11, weight: .semibold))
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9.5, weight: .semibold))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .foregroundStyle(Color(nsColor: .systemBlue))
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(Color(nsColor: .systemBlue).opacity(0.11))
                        )
                    }
                    .buttonStyle(.plain)
                    .help(L10n.tr("点击查看尚未确认的必看/新增设置项"))
                }

                UpdateHeaderPill(updater: updater) {
                    UpdateWindowController.shared.showUpdate(checkNow: false)
                }

                // Subtle Basic / Advanced toggle tucked cleanly in footer — matches top floating-capsule tabs
                PolaSegmentedPillTabs(
                    selection: $settings.advancedSettingsMode,
                    options: [false, true],
                    title: { $0 ? L10n.tr("高级") : L10n.tr("常规") },
                    compact: true,
                    fullWidth: true
                )
                .help(settings.advancedSettingsMode ? L10n.tr("当前：高级设置（已展开全部精细参数）") : L10n.tr("当前：常规设置（仅显示常用项；点击「高级」展开全部参数）"))

                HStack(spacing: 6) {
                    Circle()
                        .fill(Color.green)
                        .frame(width: 6.5, height: 6.5)
                    Text(sync.isEnabled && !sync.otherDevices.isEmpty
                         ? L10n.fmt("已连 %@ 台设备", String(describing: sync.otherDevices.count))
                         : L10n.tr("本机运行中"))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(SettingsCanvasPalette.muted(scheme))
                        .lineLimit(1)
                    Spacer()
                }
                .padding(.top, 2)
                .padding(.horizontal, 4)
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 14)
        }
        .background(SettingsCanvasPalette.sidebar(scheme))
    }

    private func sidebarRow(_ tab: SettingsTab) -> some View {
        let active = (tabState.selected == tab || (tab == .general && tabState.selected == .privacy)) && !isSearching
        let hasNew = settings.hasUnreadUpdateBadges(for: tab)
        let showUpdateDot = tab == .about && updater.hasUpdate
        return Button {
            searchQuery = ""
            tabState.selected = tab
        } label: {
            HStack(spacing: 9) {
                Image(systemName: tab.symbol)
                    .font(.system(size: 13.5, weight: active ? .semibold : .regular))
                    .frame(width: 18)
                    .foregroundStyle(active ? SettingsCanvasPalette.ink(scheme) : SettingsCanvasPalette.muted(scheme))
                Text(tab.title)
                    .font(.system(size: 13.5, weight: active ? .semibold : .medium))
                    .foregroundStyle(active ? SettingsCanvasPalette.ink(scheme) : SettingsCanvasPalette.muted(scheme))
                Spacer()
                if showUpdateDot {
                    Circle()
                        .fill(Paper.vermilion)
                        .frame(width: 6, height: 6)
                        .help(L10n.tr("有新版本可用"))
                } else if hasNew {
                    Circle()
                        .fill(Color(nsColor: .systemBlue))
                        .frame(width: 6, height: 6)
                        .help(L10n.tr("此页有新改动"))
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9.5)
            .background {
                if active {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(SettingsCanvasPalette.island(scheme))
                        .shadow(color: SettingsCanvasPalette.cardShadow(scheme), radius: 3, y: 1)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .transaction { $0.animation = nil }
    }

    private func modeFooterPill(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: active ? .semibold : .medium))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
                .background {
                    if active {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(SettingsCanvasPalette.island(scheme))
                            .shadow(color: Color.black.opacity(0.07), radius: 1.5, y: 0.5)
                    }
                }
                .foregroundStyle(active ? SettingsCanvasPalette.ink(scheme) : SettingsCanvasPalette.muted(scheme))
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .transaction { $0.animation = nil }
    }

    private var contentPane: some View {
        Group {
            if isSearching {
                SettingsSearchResultsView(
                    query: searchQuery,
                    results: searchResults,
                    settings: settings,
                    sync: sync,
                    onEdgeChanged: onEdgeChanged,
                    onJumpToTab: { tab, needsAdvanced in
                        if needsAdvanced && !settings.advancedSettingsMode {
                            settings.advancedSettingsMode = true
                        }
                        searchQuery = ""
                        tabState.selected = tab
                    }
                )
            } else {
                switch tabState.selected {
                case .home:
                    SettingsHomeTab(
                        settings: settings,
                        sync: sync,
                        onJumpToTab: { tab in
                            tabState.selected = tab
                        },
                        onTestShutter: onTestShutter
                    )
                case .skills:
                    SettingsSkillsTab(settings: settings)
                case .general:
                    GeneralTab(settings: settings, sync: sync, initialSubTab: .shortcuts, onShortcutChanged: onShortcutChanged)
                case .edge:
                    EdgeTriggerTab(settings: settings, tabState: tabState, edge: edge, onChanged: onEdgeChanged, onTestShutter: onTestShutter)
                case .sync:
                    SyncTab(sync: sync, settings: settings)
                case .pinboard:
                    PinboardTab(settings: settings, sync: sync)
                case .privacy:
                    GeneralTab(settings: settings, sync: sync, initialSubTab: .privacy, onShortcutChanged: onShortcutChanged)
                case .about:
                    AboutTab(settings: settings, onRerunOnboarding: onRerunOnboarding, onShowWhatsNew: onShowWhatsNew)
                }
            }
        }
        .controlSize(.regular)
    }
}

final class PolaPassthroughAnchorView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

@MainActor
final class PolaMenuAnchorBox: NSObject {
    weak var view: NSView?
    private var handlers: [() -> Void] = []

    func present(titles: [String], symbols: [String]? = nil, selectedIndex: Int?, minWidth: CGFloat, onSelect: @escaping (Int) -> Void) {
        guard let anchor = view else { return }
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.minimumWidth = max(minWidth, anchor.bounds.width)
        handlers = []
        for (idx, itemTitle) in titles.enumerated() {
            let item = NSMenuItem(title: itemTitle, action: #selector(handlePick(_:)), keyEquivalent: "")
            item.target = self
            item.tag = idx
            item.state = (idx == selectedIndex) ? .on : .off
            if let symbols, idx < symbols.count {
                item.image = NSImage(systemSymbolName: symbols[idx], accessibilityDescription: itemTitle)
            }
            handlers.append { onSelect(idx) }
            menu.addItem(item)
        }
        let origin = NSPoint(x: 0, y: anchor.isFlipped ? anchor.bounds.height + 4 : -4)
        menu.popUp(positioning: nil, at: origin, in: anchor)
    }

    @objc private func handlePick(_ sender: NSMenuItem) {
        let idx = sender.tag
        guard idx >= 0, idx < handlers.count else { return }
        handlers[idx]()
    }
}

struct PolaMenuAnchorRepresentable: NSViewRepresentable {
    let box: PolaMenuAnchorBox
    func makeNSView(context: Context) -> NSView {
        let v = PolaPassthroughAnchorView(frame: .zero)
        box.view = v
        return v
    }
    func updateNSView(_ nsView: NSView, context: Context) {
        box.view = nsView
    }
}

struct PolaSelectMenu<Option: Identifiable & Hashable>: View {
    @Binding var selection: Option
    let options: [Option]
    let label: String
    let title: (Option) -> String
    var minWidth: CGFloat = 152

    @ObservedObject private var settings = PolaSettings.shared
    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false
    @State private var anchorBox = PolaMenuAnchorBox()

    var body: some View {
        let accent = settings.accentTheme.color(for: scheme)
        let highContrast = settings.highContrastMode
        Button {
            let titles = options.map(title)
            let selectedIndex = options.firstIndex(of: selection)
            anchorBox.present(titles: titles, selectedIndex: selectedIndex, minWidth: minWidth) { idx in
                guard idx >= 0, idx < options.count else { return }
                selection = options[idx]
            }
        } label: {
            HStack(spacing: 8) {
                Text(title(selection))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(SettingsCanvasPalette.ink(scheme))
                    .lineLimit(1)
                Spacer(minLength: 6)
                Image(systemName: "chevron.right")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(hovering ? accent : SettingsCanvasPalette.muted(scheme))
            }
            .padding(.horizontal, 12)
            .frame(minWidth: minWidth, minHeight: 30, maxHeight: 30, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(scheme == .dark
                          ? Color.white.opacity(hovering ? 0.13 : 0.08)
                          : Color(red: 0.945, green: 0.947, blue: 0.956))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(
                        hovering || highContrast
                            ? accent.opacity(highContrast ? 0.90 : 0.45)
                            : Color.clear,
                        lineWidth: highContrast ? 1.25 : 1
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .background(PolaMenuAnchorRepresentable(box: anchorBox))
        .onHover { hovering = $0 }
        .accessibilityLabel(label)
    }
}

struct PolaSettingsActionButton: View {
    let title: String
    let symbol: String
    let action: () -> Void
    var disabled = false

    @ObservedObject private var settings = PolaSettings.shared
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.system(size: 11, weight: .semibold))
                Text(title)
                    .font(.system(size: 11.5, weight: .medium))
            }
            .foregroundStyle(disabled ? Color.secondary : SettingsCanvasPalette.ink(scheme))
            .frame(minWidth: 62, minHeight: 30)
            .padding(.horizontal, 11)
            .background(
                Capsule()
                    .fill(scheme == .dark ? Color.white.opacity(0.08) : Color.white)
            )
            .overlay(
                Capsule()
                    .strokeBorder(
                        disabled
                            ? Color.primary.opacity(0.08)
                            : (scheme == .dark ? Color.white.opacity(0.14) : Color(red: 0.87, green: 0.875, blue: 0.89)),
                        lineWidth: 0.9
                    )
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.45 : 1)
    }
}

/// Crisp Tesla-style blue dot + "必看/新" badge shown next to unread settings.
/// Clicking the badge itself marks ONLY that individual item as seen.
struct SettingsNewBadge: View {
    var label: String = L10n.tr("新")
    var note: String? = nil
    var onAcknowledge: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(Color(nsColor: .systemBlue))
                .frame(width: 6.5, height: 6.5)
            Text(label)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(Color(nsColor: .systemBlue))
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(Capsule().fill(Color(nsColor: .systemBlue).opacity(0.14)))
        }
        .contentShape(Rectangle())
        .onTapGesture { onAcknowledge?() }
        .help((note ?? L10n.tr("点击此蓝点可标记为已了解")) + (onAcknowledge != nil ? L10n.tr("（点按即可消点）") : ""))
    }
}

/// Compact Tesla-style blue banner at the top of a tab that has unseen setting items.
/// Supports per-item independent acknowledgment (click any item to clear only that item;
/// unclicked items stay lit across restarts and future releases).
struct SettingsUpdateBanner: View {
    let tab: SettingsTab
    @ObservedObject var settings: PolaSettings

    private var items: [SettingsSearchItem] {
        SettingsCatalog.unreadEntries(seen: settings.seenUpdateBadges, tab: tab)
    }

    var body: some View {
        if !items.isEmpty {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(Color(nsColor: .systemBlue))
                            .frame(width: 7, height: 7)
                        Text(L10n.fmt("本页待确认提示（%@）", String(describing: items.count)))
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(Color(nsColor: .systemBlue))
                        Spacer()
                        if items.count > 1 {
                            Button(L10n.tr("本页全部已知")) {
                                withAnimation(.easeInOut(duration: 0.16)) {
                                    settings.markTabBadgesSeen(tab)
                                }
                            }
                        }
                    }
                    ForEach(items) { item in
                        HStack(alignment: .top, spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 5) {
                                    Text("· \(item.title)")
                                        .font(.system(size: 12, weight: .medium))
                                    if let tag = item.badgeLabel {
                                        Text(tag)
                                            .font(.system(size: 9.5, weight: .bold))
                                            .foregroundStyle(Color(nsColor: .systemBlue))
                                            .padding(.horizontal, 5).padding(.vertical, 0.5)
                                            .background(Capsule().fill(Color(nsColor: .systemBlue).opacity(0.14)))
                                    }
                                }
                                if let note = item.changeNote {
                                    Text(note)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .padding(.leading, 10)
                                }
                            }
                            Spacer(minLength: 6)
                            Button(L10n.tr("已知")) {
                                if let bid = item.badgeID {
                                    withAnimation(.easeInOut(duration: 0.16)) {
                                        settings.markUpdateBadgeSeen(bid)
                                    }
                                }
                            }
                        }
                        .contentShape(Rectangle())
                        .onTapGesture {
                            if let bid = item.badgeID {
                                withAnimation(.easeInOut(duration: 0.16)) {
                                    settings.markUpdateBadgeSeen(bid)
                                }
                            }
                        }
                    }
                }
                .padding(.vertical, 4)
            }
        }
    }
}

/// Compact 1-click prompt at the bottom of a Basic-mode tab to expand Advanced settings.
struct ExpandAdvancedSectionCard: View {
    @Environment(\.colorScheme) private var scheme
    let summary: String
    @ObservedObject var settings: PolaSettings

    var body: some View {
        if !settings.advancedSettingsMode {
            Section {
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        settings.advancedSettingsMode = true
                    }
                } label: {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L10n.tr("更多高级参数已折叠"))
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(SettingsCanvasPalette.ink(scheme))
                            Text(summary)
                                .font(.caption)
                                .foregroundStyle(SettingsCanvasPalette.muted(scheme))
                        }
                        Spacer()
                        Text(L10n.tr("展开高级设置"))
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(SettingsCanvasPalette.ink(scheme))
                            .padding(.horizontal, 11)
                            .padding(.vertical, 5)
                            .background(
                                Capsule()
                                    .fill(scheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.06))
                            )
                    }
                    .padding(.vertical, 2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// Live search results view with direct 1-click toggles and tab jump buttons.
struct SettingsSearchResultsView: View {
    let query: String
    let results: [SettingsSearchItem]
    @ObservedObject var settings: PolaSettings
    @ObservedObject var sync: CrossSync
    var onEdgeChanged: () -> Void
    var onJumpToTab: (SettingsTab, Bool) -> Void

    var body: some View {
        if results.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 26))
                    .foregroundStyle(.secondary.opacity(0.5))
                Text(L10n.fmt("未找到与「%@」相关的设置项", String(describing: query)))
                    .font(.headline)
                Text(L10n.tr("可尝试搜索：截图、图片、闪电、密钥、防投屏、快捷键、音效、微光"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    PolaSettingsPageHeader(
                        title: L10n.tr("搜索结果"),
                        subtitle: L10n.fmt("找到 %@ 项与「%@」相关的设置", String(describing: results.count), String(describing: query))
                    )
                    PolaSettingsIsland(padding: 16, cornerRadius: 18) {
                        ForEach(Array(results.enumerated()), id: \.element.id) { idx, item in
                            if idx > 0 {
                                PolaSettingsDivider()
                            }
                            HStack(alignment: .center, spacing: 12) {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        if settings.isUpdateBadgeUnread(item.badgeID ?? "") {
                                            SettingsNewBadge(
                                                label: item.badgeLabel ?? L10n.tr("新"),
                                                note: item.changeNote,
                                                onAcknowledge: {
                                                    if let bid = item.badgeID { settings.markUpdateBadgeSeen(bid) }
                                                }
                                            )
                                        }
                                        Text(item.title)
                                            .font(.system(size: 13, weight: .medium))
                                        Text(item.tab.title)
                                            .font(.system(size: 10.5, weight: .medium))
                                            .foregroundStyle(.secondary)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 1.5)
                                            .background(Capsule().fill(Color.primary.opacity(0.06)))
                                        if item.isAdvanced {
                                            Text(L10n.tr("高级"))
                                                .font(.system(size: 9.8, weight: .semibold))
                                                .foregroundStyle(Paper.accent)
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 1)
                                                .background(Capsule().fill(Paper.accent.opacity(0.12)))
                                        }
                                    }
                                    Text(item.changeNote != nil && settings.isUpdateBadgeUnread(item.badgeID ?? "") ? item.changeNote! : item.subtitle)
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    if let bid = item.badgeID { settings.markUpdateBadgeSeen(bid) }
                                }
                                Spacer(minLength: 8)
                                if let key = item.toggleKey {
                                    PolaMinimalSwitch(isOn: toggleBinding(for: key, badgeID: item.badgeID))
                                        .disabled(key == .syncScreenshots && !sync.syncImages)
                                        .opacity(key == .syncScreenshots && !sync.syncImages ? 0.45 : 1)
                                }
                                PolaCapsuleButton(title: L10n.tr("前往"), style: .secondary) {
                                    if let bid = item.badgeID { settings.markUpdateBadgeSeen(bid) }
                                    onJumpToTab(item.tab, item.isAdvanced)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }
                .padding(.horizontal, 32)
                .padding(.top, 38)
                .padding(.bottom, 28)
            }
        }
    }

    private func toggleBinding(for key: SettingsToggleKey, badgeID: String?) -> Binding<Bool> {
        let ack = {
            if let badgeID { settings.markUpdateBadgeSeen(badgeID) }
        }
        switch key {
        case .launchAtLogin:
            return Binding(get: { settings.launchAtLogin }, set: { settings.launchAtLogin = $0; ack() })
        case .hideMenuBarIcon:
            return Binding(get: { settings.hideMenuBarIcon }, set: { settings.hideMenuBarIcon = $0; ack() })
        case .stickyAutoBurnOnCopy:
            return Binding(get: { settings.stickyAutoBurnOnCopy }, set: { settings.stickyAutoBurnOnCopy = $0; ack() })
        case .watchClipboard:
            return Binding(get: { settings.watchClipboard }, set: { settings.watchClipboard = $0; ack() })
        case .watchScreenshots:
            return Binding(get: { settings.watchScreenshots }, set: { settings.watchScreenshots = $0; ack() })
        case .stripMarkdownOnDefaultCopy:
            return Binding(get: { settings.stripMarkdownOnDefaultCopy }, set: { settings.stripMarkdownOnDefaultCopy = $0; ack() })
        case .sound:
            return Binding(get: { settings.sound }, set: { settings.sound = $0; ack() })
        case .edgeEnabled:
            return Binding(get: { settings.edgeEnabled }, set: { settings.edgeEnabled = $0; onEdgeChanged(); ack() })
        case .topGlide:
            return Binding(get: { settings.topGlide }, set: { settings.topGlide = $0; onEdgeChanged(); ack() })
        case .livePreview:
            return Binding(get: { settings.livePreview }, set: { settings.livePreview = $0; ack() })
        case .syncEnabled:
            return Binding(get: { sync.isEnabled }, set: { sync.isEnabled = $0; ack() })
        case .outboundSyncEnabled:
            return Binding(get: { settings.outboundSyncEnabled }, set: { settings.outboundSyncEnabled = $0; ack() })
        case .remoteAutoWriteClipboard:
            return Binding(get: { settings.remoteAutoWriteClipboard }, set: { settings.remoteAutoWriteClipboard = $0; ack() })
        case .syncImages:
            return Binding(get: { sync.syncImages }, set: { sync.syncImages = $0; ack() })
        case .syncScreenshots:
            return Binding(get: { settings.syncScreenshots }, set: { settings.syncScreenshots = $0; ack() })
        case .pinSyncCommon:
            return Binding(get: { settings.pinSyncCommon }, set: { settings.pinSyncCommon = $0; ack() })
        case .pinSyncSecrets:
            return Binding(get: { settings.pinSyncSecrets }, set: { settings.pinSyncSecrets = $0; ack() })
        case .maskSecrets:
            return Binding(get: { settings.maskSecrets }, set: { settings.maskSecrets = $0; ack() })
        case .hideFromScreenCapture:
            return Binding(get: { settings.hideFromScreenCapture }, set: { settings.hideFromScreenCapture = $0; ack() })
        case .syncSecrets:
            return Binding(get: { settings.syncSecrets }, set: { settings.syncSecrets = $0; ack() })
        case .loadFavicons:
            return Binding(get: { settings.loadFavicons }, set: { settings.loadFavicons = $0; ack() })
        case .showPlaintextOTPInToast:
            return Binding(get: { settings.showPlaintextOTPInToast }, set: { settings.showPlaintextOTPInToast = $0; ack() })
        case .flashOnLocalText:
            return Binding(get: { settings.flashOnLocalText }, set: { settings.flashOnLocalText = $0; ack() })
        case .flashOnLocalImage:
            return Binding(get: { settings.flashOnLocalImage }, set: { settings.flashOnLocalImage = $0; ack() })
        case .flashOnRemoteArrival:
            return Binding(get: { settings.flashOnRemoteArrival }, set: { settings.flashOnRemoteArrival = $0; ack() })
        case .reduceAllMotion:
            return Binding(get: { settings.reduceAllMotion }, set: { settings.reduceAllMotion = $0; ack() })
        case .stickyBurnAnimationEnabled:
            return Binding(get: { settings.stickyBurnAnimationEnabled }, set: { settings.stickyBurnAnimationEnabled = $0; ack() })
        case .trayMicroAnimationsEnabled:
            return Binding(get: { settings.trayMicroAnimationsEnabled }, set: { settings.trayMicroAnimationsEnabled = $0; ack() })
        }
    }
}

// MARK: General (Shortcuts · Privacy & Exclusions · Cache)

enum GeneralSubTab: String, CaseIterable, Identifiable {
    case shortcuts, privacy, cache
    var id: String { rawValue }
    var title: String {
        switch self {
        case .shortcuts: return L10n.tr("快捷键与启动")
        case .privacy: return L10n.tr("隐私与排除")
        case .cache: return L10n.tr("临时缓存")
        }
    }
    var symbol: String {
        switch self {
        case .shortcuts: return "command"
        case .privacy: return "lock.shield"
        case .cache: return "internaldrive"
        }
    }
}

struct GeneralTab: View {
    @ObservedObject var settings: PolaSettings
    @ObservedObject var sync: CrossSync
    @ObservedObject private var store = ClipStore.shared
    @Environment(\.colorScheme) private var scheme
    var onShortcutChanged: () -> Void
    @State private var subTab: GeneralSubTab
    @State private var clearedRecent = false
    @State private var cacheBytes: Int64 = 0
    @State private var cacheCleaned = false
    @State private var showClearRecentConfirm = false
    @State private var newApp = ""
    @State private var appDropTargeted = false

    init(
        settings: PolaSettings,
        sync: CrossSync = CrossSync.shared,
        initialSubTab: GeneralSubTab = .shortcuts,
        onShortcutChanged: @escaping () -> Void
    ) {
        self.settings = settings
        self.sync = sync
        self._subTab = State(initialValue: initialSubTab)
        self.onShortcutChanged = onShortcutChanged
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            generalContent
        }
        .background(SettingsCanvasPalette.canvas(scheme))
        .id(settings.accentTheme)
    }

    var generalContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 12) {
                PolaSettingsPageHeader(
                    title: L10n.tr("通用"),
                    subtitle: L10n.tr("全局快捷键、开机启动、录屏隐私与本机临时缓存")
                )
                Spacer(minLength: 8)
            }

            PolaSegmentedPillTabs(
                selection: $subTab,
                options: GeneralSubTab.allCases,
                title: \.title,
                symbol: { $0.symbol }
            )

            SettingsUpdateBanner(tab: subTab == .privacy ? .privacy : .general, settings: settings)

            switch subTab {
            case .shortcuts:
                shortcutsAndStartupPane
            case .privacy:
                privacyAndExclusionsPane
            case .cache:
                cachePane
            }
        }
        .padding(.horizontal, 32)
        .padding(.top, 38)
        .padding(.bottom, 28)
    }

    @ViewBuilder
    private var shortcutsAndStartupPane: some View {
        PolaSettingsSectionLabel(title: L10n.tr("快捷键与原地唤出"))
        PolaSettingsIsland(padding: 16, cornerRadius: 18) {
            VStack(alignment: .leading, spacing: 10) {
                if settings.isUpdateBadgeUnread(SettingsCatalog.BadgeID.onboardShortcut) {
                    HStack(spacing: 6) {
                        SettingsNewBadge(
                            label: L10n.tr("必看"),
                            note: L10n.tr("点击右侧键帽框即可原地录制快捷键（支持组合键、双击 fn / ⌥、双修饰键与鼠标侧键）"),
                            onAcknowledge: { settings.markUpdateBadgeSeen(SettingsCatalog.BadgeID.onboardShortcut) }
                        )
                    }
                }

                ChatterflyShortcutRow(
                    title: L10n.tr("打开 / 收起暗盒"),
                    subtitle: L10n.tr("全局组合键，随时唤出或收起暗盒（免辅助功能权限）"),
                    binding: Binding(
                        get: { TriggerBinding.from(shortcut: settings.shortcut) },
                        set: { newVal in
                            if let s = newVal.asShortcut {
                                settings.shortcut = s
                            }
                        }
                    ),
                    allowNonCombo: false,
                    allowClear: false,
                    defaultResetBinding: .from(shortcut: .standard),
                    quickPresets: [
                        (L10n.tr("⌃ ⌥ P（默认）"), .from(shortcut: .standard)),
                        ("⌥ Space", .combo(keyCode: kVK_Space, modifiers: optionKey, key: "Space")),
                        ("⌘ ⇧ V", .combo(keyCode: kVK_ANSI_V, modifiers: cmdKey | shiftKey, key: "V")),
                    ],
                    onChanged: {
                        settings.markUpdateBadgeSeen(SettingsCatalog.BadgeID.onboardShortcut)
                        onShortcutChanged()
                    }
                )

                PolaSettingsDivider()

                ChatterflyShortcutRow(
                    title: L10n.tr("原地快捷唤出（大屏推荐）"),
                    subtitle: L10n.tr("支持双击 fn / 左⌥ / 右⌥ / ⌘ / ⌃、双修饰键或鼠标侧键"),
                    binding: $settings.quickOpenBinding,
                    allowNonCombo: true,
                    allowClear: true,
                    quickPresets: [
                        (L10n.tr("双击 左 ⌥"), .doubleTap(.leftOption)),
                        (L10n.tr("双击 右 ⌥"), .doubleTap(.rightOption)),
                        (L10n.tr("双击 fn"), .doubleTap(.fn)),
                        (L10n.tr("左 ⌥ + 左 ⌃"), .normalizedChord([.leftOption, .leftControl])),
                        (L10n.tr("鼠标侧键 4（后退）"), .mouseButton(.sideBack)),
                        (L10n.tr("鼠标侧键 5（前进）"), .mouseButton(.sideForward)),
                        (L10n.tr("鼠标中键长按"), .mouseButton(.middleLongPress)),
                    ],
                    onChanged: {
                        settings.markUpdateBadgeSeen(SettingsCatalog.BadgeID.onboardShortcut)
                        onShortcutChanged()
                    }
                )

                PolaSettingsDivider()

                ChatterflyShortcutRow(
                    title: L10n.tr("一键截屏快门"),
                    subtitle: L10n.tr("无需先打开暗盒，随时随地直接框选截屏并自动入盒"),
                    binding: $settings.screenshotBinding,
                    allowNonCombo: true,
                    allowClear: true,
                    quickPresets: [
                        ("⌃ ⌥ S", .combo(keyCode: kVK_ANSI_S, modifiers: controlKey | optionKey, key: "S")),
                        (L10n.tr("双击 右 ⇧"), .doubleTap(.rightShift)),
                        (L10n.tr("鼠标侧键 5（前进）"), .mouseButton(.sideForward)),
                    ],
                    onChanged: {
                        onShortcutChanged()
                    }
                )
            }
            Text(L10n.tr("暗盒内快捷键：⌘1–9 复制、←→ 选择、Tab / ⇧Tab 或 ⌘[ / ⌘] 切换分组、⌥ 翻看密钥、Esc 收起。"))
                .font(.system(size: 11))
                .foregroundStyle(SettingsCanvasPalette.muted(scheme))
        }

        PolaSettingsSectionLabel(title: L10n.tr("系统与菜单栏"))
        PolaSettingsIsland(padding: 16, cornerRadius: 18) {
            PolaSettingsRow(title: L10n.tr("界面语言"), subtitle: L10n.tr("切换后立即生效，无需重启")) {
                PolaSelectMenu(
                    selection: $settings.appLanguage,
                    options: AppLanguage.allCases,
                    label: L10n.tr("界面语言"),
                    title: \.nativeTitle,
                    minWidth: 148
                )
            }
            PolaSettingsDivider()
            PolaSettingsRow(title: L10n.tr("登录时启动 PolaClip"), subtitle: L10n.tr("开机后安静驻留后台，随时滑边唤出")) {
                PolaMinimalSwitch(isOn: Binding(get: { settings.launchAtLogin }, set: { settings.launchAtLogin = $0 }))
            }
            PolaSettingsDivider()
            PolaSettingsRow(
                title: L10n.tr("隐藏菜单栏图标"),
                subtitle: settings.hideMenuBarIcon
                    ? L10n.tr("已隐藏：可随时通过暗盒右上角 ⚙ 或聚焦搜索重新打开设置")
                    : L10n.tr("保持顶部状态栏图标，方便随时查看同步状态")
            ) {
                PolaMinimalSwitch(isOn: $settings.hideMenuBarIcon)
            }
            PolaSettingsDivider()
            PolaSettingsRow(
                title: L10n.tr("系统权限管理"),
                subtitle: L10n.tr("并排打开系统设置，直接拖入 PolaClip 图标完成录屏、辅助功能与通知授权")
            ) {
                PolaCapsuleButton(title: L10n.tr("管理权限…"), style: .subtle) {
                    PermissionsCenterController.shared.present(focus: nil)
                }
            }
        }
    }

    @ViewBuilder
    private var privacyAndExclusionsPane: some View {
        PolaSettingsSectionLabel(title: L10n.tr("隐私与防窥"))
        PolaSettingsIsland(padding: 16, cornerRadius: 18) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2.5) {
                    HStack(spacing: 6) {
                        Text(L10n.tr("防投屏隐身"))
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(SettingsCanvasPalette.ink(scheme))
                        if settings.isUpdateBadgeUnread(SettingsCatalog.BadgeID.onboardCaptureGuard) {
                            SettingsNewBadge(
                                label: L10n.tr("必看"),
                                note: L10n.tr("会议共享屏幕时保护隐私；用远控软件时请关闭"),
                                onAcknowledge: { settings.markUpdateBadgeSeen(SettingsCatalog.BadgeID.onboardCaptureGuard) }
                            )
                        }
                    }
                    Text(L10n.tr("在录屏、投屏与远程桌面中隐藏窗口，可在顶部菜单栏一键开关（远控时请关闭）。"))
                        .font(.system(size: 11))
                        .foregroundStyle(SettingsCanvasPalette.muted(scheme))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                PolaMinimalSwitch(isOn: Binding(
                    get: { settings.hideFromScreenCapture },
                    set: {
                        settings.hideFromScreenCapture = $0
                        settings.markUpdateBadgeSeen(SettingsCatalog.BadgeID.onboardCaptureGuard)
                    }
                ))
            }
            .contentShape(Rectangle())
            .simultaneousGesture(TapGesture().onEnded {
                settings.markUpdateBadgeSeen(SettingsCatalog.BadgeID.onboardCaptureGuard)
            })

            PolaSettingsDivider()

            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2.5) {
                    HStack(spacing: 6) {
                        Text(L10n.tr("同步密码与密钥到其他设备"))
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(SettingsCanvasPalette.ink(scheme))
                        if settings.isUpdateBadgeUnread(SettingsCatalog.BadgeID.onboardSyncSecrets) {
                            SettingsNewBadge(
                                label: L10n.tr("必看"),
                                note: L10n.tr("密钥默认仅留本机避光保护，按需开启跨设备同步"),
                                onAcknowledge: { settings.markUpdateBadgeSeen(SettingsCatalog.BadgeID.onboardSyncSecrets) }
                            )
                        }
                    }
                    Text(L10n.tr("默认关闭：临时复制的密码与 API Key 仅留本机，不跨设备发送。"))
                        .font(.system(size: 11))
                        .foregroundStyle(SettingsCanvasPalette.muted(scheme))
                }
                Spacer(minLength: 8)
                PolaMinimalSwitch(isOn: Binding(
                    get: { settings.syncSecrets },
                    set: {
                        settings.syncSecrets = $0
                        settings.markUpdateBadgeSeen(SettingsCatalog.BadgeID.onboardSyncSecrets)
                    }
                ))
            }
            .contentShape(Rectangle())
            .simultaneousGesture(TapGesture().onEnded {
                settings.markUpdateBadgeSeen(SettingsCatalog.BadgeID.onboardSyncSecrets)
            })

            if settings.advancedSettingsMode {
                PolaSettingsDivider()
                PolaSettingsRow(title: L10n.tr("链接卡片显示网站图标"), subtitle: L10n.tr("自动拉取链接对应的站点 Favicon")) {
                    PolaMinimalSwitch(isOn: $settings.loadFavicons)
                }
            }
        }

        HStack {
            PolaSettingsSectionLabel(title: L10n.tr("不记录这些 App"))
            Spacer()
            Text(L10n.tr("支持直接把 .app 拖入下方卡片"))
                .font(.system(size: 10.5))
                .foregroundStyle(SettingsCanvasPalette.muted(scheme))
                .padding(.top, 4)
        }
        PolaSettingsIsland(padding: 16, cornerRadius: 18) {
            if settings.excludedApps.isEmpty {
                Text(L10n.tr("当前未排除任何应用；可把密码管理器等 .app 拖到这里或点击下方添加。"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(SettingsCanvasPalette.muted(scheme))
            } else {
                ForEach(Array(settings.excludedApps.enumerated()), id: \.element) { idx, bid in
                    if idx > 0 { PolaSettingsDivider() }
                    let info = ExcludedAppInfo.resolve(bundleID: bid)
                    HStack(spacing: 10) {
                        if let icon = info.icon {
                            Image(nsImage: icon)
                                .resizable()
                                .interpolation(.high)
                                .frame(width: 24, height: 24)
                        } else {
                            Image(systemName: "app.dashed")
                                .font(.system(size: 16))
                                .foregroundStyle(.secondary)
                                .frame(width: 24, height: 24)
                        }
                        VStack(alignment: .leading, spacing: 1) {
                            Text(info.name).font(.callout.weight(.medium))
                            Text(bid).font(.system(.caption2, design: .monospaced)).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(role: .destructive) { settings.excludedApps.removeAll { $0 == bid } } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .help(L10n.tr("移出排除列表"))
                    }
                }
            }
            PolaSettingsDivider()
            HStack(spacing: 8) {
                PolaCapsuleButton(title: L10n.tr("选择 App"), symbol: "plus.app", style: .secondary) {
                    pickExcludedApp()
                }
                TextField("", text: $newApp, prompt: Text(L10n.tr("或拖入 .app / 手填 Bundle ID")))
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(SettingsCanvasPalette.subtleSurface(scheme))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(SettingsCanvasPalette.hairline(scheme), lineWidth: 0.9)
                    )
                    .labelsHidden()
                PolaCapsuleButton(
                    title: L10n.tr("添加"),
                    style: .primary,
                    disabled: newApp.trimmingCharacters(in: .whitespaces).isEmpty
                ) {
                    let t = newApp.trimmingCharacters(in: .whitespaces)
                    if !t.isEmpty && !settings.excludedApps.contains(t) { settings.excludedApps.append(t) }
                    newApp = ""
                }
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $appDropTargeted) { providers in
            handleExcludedAppDrop(providers)
        }
        .overlay {
            if appDropTargeted {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Paper.accent, style: StrokeStyle(lineWidth: 2, dash: [5, 4]))
                    .allowsHitTesting(false)
            }
        }

        if settings.advancedSettingsMode {
            PolaSettingsSectionLabel(title: L10n.tr("已配对设备别名与屏蔽"))
            PolaSettingsIsland(padding: 16, cornerRadius: 18) {
                Text(DeviceGroupRow.subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(SettingsCanvasPalette.muted(scheme))
                if sync.otherDevices.isEmpty && settings.blockedDevices.isEmpty {
                    Text(L10n.tr("连接同步后，这里会列出其他设备。"))
                        .font(.system(size: 12))
                        .foregroundStyle(SettingsCanvasPalette.muted(scheme))
                }
                ForEach(sync.otherDevices) { dev in
                    DeviceGroupRow(settings: settings, key: dev.id, name: dev.name, platform: dev.sourcePlatform)
                }
                ForEach(settings.blockedDevices.filter { key in !sync.otherDevices.contains { $0.id == key } }, id: \.self) { key in
                    HStack {
                        Text(key).font(.system(.caption, design: .monospaced))
                        Spacer()
                        PolaCapsuleButton(title: L10n.tr("解除屏蔽"), style: .secondary) {
                            settings.blockedDevices.removeAll { $0 == key }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var cachePane: some View {
        PolaSettingsSectionLabel(title: L10n.tr("最近记录与临时缓存"))
        PolaSettingsIsland(padding: 16, cornerRadius: 18) {
            PolaSettingsRow(
                title: L10n.fmt("最近临时记录（当前 %@ 项）", String(describing: store.items.count)),
                subtitle: L10n.tr("仅清空本机「最近」，不影响「常用」「密钥」等常驻分组")
            ) {
                PolaCapsuleButton(
                    title: clearedRecent ? L10n.tr("已清空 ✓") : L10n.tr("清空"),
                    style: .secondary,
                    disabled: store.items.isEmpty && !clearedRecent
                ) {
                    showClearRecentConfirm = true
                }
            }
            .alert(L10n.fmt("清空「最近」全部 %@ 项？", String(describing: store.items.count)), isPresented: $showClearRecentConfirm) {
                Button(L10n.tr("取消"), role: .cancel) {}
                Button(L10n.tr("确认清空"), role: .destructive) {
                    store.clear()
                    clearedRecent = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { clearedRecent = false }
                }
            } message: {
                Text(L10n.tr("仅清空本机「最近」临时记录，常驻「常用」「密钥」与自定义分组不会受影响。"))
            }

            PolaSettingsDivider()

            PolaSettingsRow(title: L10n.tr("临时缓存自动清理")) {
                PolaSelectMenu(
                    selection: Binding(
                        get: { CacheRetentionOption(rawValue: settings.cacheRetentionDays) ?? .defaultOption },
                        set: { settings.cacheRetentionDays = $0.rawValue }
                    ),
                    options: CacheRetentionOption.allCases,
                    label: L10n.tr("临时缓存自动清理"),
                    title: \.label,
                    minWidth: 148
                )
            }

            PolaSettingsDivider()

            PolaSettingsRow(
                title: L10n.fmt("当前缓存占用：%@（上限 80 MB）", String(describing: CacheHealthManager.formattedSize(cacheBytes))),
                subtitle: L10n.tr("清理超期临时图片与过期安装包；不影响常驻库与配对配置")
            ) {
                PolaCapsuleButton(title: cacheCleaned ? L10n.tr("已清理 ✓") : L10n.tr("立即清理"), style: .secondary) {
                    store.clear()
                    let report = CacheHealthManager.clearAllTemporaryCaches()
                    cacheBytes = report.remainingBytes
                    cacheCleaned = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { cacheCleaned = false }
                }
            }
            .onAppear {
                cacheBytes = CacheHealthManager.totalCacheBytes()
            }

            if settings.advancedSettingsMode {
                PolaSettingsDivider()
                HistoryLimitControl(settings: settings)
                Text(L10n.tr("所有临时内容仅存于内存与临时缓存目录，不会上传云端。"))
                    .font(.system(size: 11))
                    .foregroundStyle(SettingsCanvasPalette.muted(scheme))
            }
        }
    }

    private func pickExcludedApp() {
        let panel = NSOpenPanel()
        panel.title = L10n.tr("选择不记录剪贴板的 App")
        panel.prompt = L10n.tr("添加到排除列表")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            if let bid = Bundle(url: url)?.bundleIdentifier, !bid.isEmpty, !settings.excludedApps.contains(bid) {
                settings.excludedApps.append(bid)
            }
        }
    }

    private func handleExcludedAppDrop(_ providers: [NSItemProvider]) -> Bool {
        var accepted = false
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            accepted = true
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                let url: URL?
                if let data = item as? Data {
                    url = URL(dataRepresentation: data, relativeTo: nil)
                } else if let direct = item as? URL {
                    url = direct
                } else {
                    url = nil
                }
                guard let appURL = url, let bid = Bundle(url: appURL)?.bundleIdentifier, !bid.isEmpty else { return }
                DispatchQueue.main.async {
                    if !settings.excludedApps.contains(bid) {
                        settings.excludedApps.append(bid)
                    }
                }
            }
        }
        return accepted
    }
}

// MARK: About (Minimal Flagship Brand & Auto-Update Page)

struct AboutTab: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var settings: PolaSettings
    @ObservedObject private var updater = AppUpdater.shared
    var onRerunOnboarding: () -> Void
    var onShowWhatsNew: () -> Void
    @State private var copiedVersion = false

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 18) {
                // Centered brand hero (authentic PolaClip BrandMark)
                VStack(spacing: 10) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .fill(SettingsCanvasPalette.island(scheme))
                            .frame(width: 72, height: 72)
                            .shadow(color: .black.opacity(scheme == .dark ? 0.42 : 0.10), radius: 14, y: 6)
                            .overlay(
                                RoundedRectangle(cornerRadius: 18, style: .continuous)
                                    .strokeBorder(SettingsCanvasPalette.hairline(scheme), lineWidth: 0.9)
                            )
                        BrandMark()
                            .frame(width: 44, height: 44)
                    }
                    Text("PolaClip")
                        .font(.system(size: 26, weight: .bold))
                        .tracking(-0.6)
                        .foregroundStyle(SettingsCanvasPalette.ink(scheme))
                    Text(L10n.tr("像拍立得一样，随手定格每一条灵感与截图"))
                        .font(.system(size: 12.5))
                        .foregroundStyle(SettingsCanvasPalette.muted(scheme))
                }
                .padding(.top, 24)
                .padding(.bottom, 10)

                // Card 1: Version & Silent Resumable Auto-Update
                PolaSettingsIsland(padding: 18, cornerRadius: 18) {
                    HStack(spacing: 12) {
                        Text(L10n.fmt("当前版本：%@", String(describing: AppIdentity.versionDisplay)))
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(SettingsCanvasPalette.ink(scheme))
                            .textSelection(.enabled)
                        Spacer()
                        PolaCapsuleButton(
                            title: updater.hasUpdate ? L10n.tr("发现新版本，查看更新") : L10n.tr("检查并更新"),
                            style: updater.hasUpdate ? .primary : .subtle
                        ) {
                            UpdateWindowController.shared.showUpdate(checkNow: !updater.hasUpdate)
                        }
                    }

                    PolaSettingsDivider()

                    PolaSettingsRow(
                        title: L10n.tr("有新版本时自动静默下载"),
                        subtitle: L10n.tr("后台断点续传预下载并校验签名，就绪后仅在顶栏提示「重启更新」")
                    ) {
                        PolaMinimalSwitch(isOn: Binding(
                            get: { settings.autoDownloadUpdates },
                            set: { enabled in
                                settings.autoDownloadUpdates = enabled
                                updater.handleAutoDownloadPreferenceChanged(enabled: enabled)
                            }
                        ))
                    }

                    PolaSettingsDivider()

                    Button(action: onShowWhatsNew) {
                        HStack {
                            Text(L10n.tr("查看本版更新说明"))
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(SettingsCanvasPalette.ink(scheme))
                            Spacer()
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(SettingsCanvasPalette.muted(scheme))
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                // Card 2: Onboarding & Diagnostics
                PolaSettingsIsland(padding: 18, cornerRadius: 18) {
                    Button(action: onRerunOnboarding) {
                        HStack {
                            Text(L10n.tr("重新观看新手引导"))
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(SettingsCanvasPalette.ink(scheme))
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(SettingsCanvasPalette.muted(scheme))
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    PolaSettingsDivider()

                    PolaSettingsRow(title: L10n.tr("诊断与版本信息"), subtitle: L10n.tr("反馈问题时可一键复制环境摘要")) {
                        PolaCapsuleButton(title: copiedVersion ? L10n.tr("已复制 ✓") : L10n.tr("复制"), style: .secondary) {
                            AppIdentity.pasteboard.clearContents()
                            AppIdentity.pasteboard.setString(AppIdentity.aboutCopyText, forType: .string)
                            copiedVersion = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { copiedVersion = false }
                        }
                    }

                    if settings.advancedSettingsMode {
                        PolaSettingsDivider()
                        PolaSettingsRow(title: L10n.tr("同步协议")) {
                            Text(L10n.tr("Protocol v3 · 端到端加密"))
                                .font(.system(size: 12))
                                .foregroundStyle(SettingsCanvasPalette.muted(scheme))
                        }
                        PolaSettingsDivider()
                        PolaSettingsRow(title: L10n.tr("应用标识")) {
                            Text(AppIdentity.bundleID)
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(SettingsCanvasPalette.muted(scheme))
                                .textSelection(.enabled)
                        }
                    }
                }
            }
            .padding(.horizontal, 36)
            .padding(.top, 38)
            .padding(.bottom, 32)
        }
        .background(SettingsCanvasPalette.canvas(scheme))
    }
}

// MARK: Appearance, Sound & Edge Trigger (外观与唤出)

enum AppearanceEdgeSubTab: String, CaseIterable, Identifiable {
    case style, sound, trigger
    var id: String { rawValue }
    var title: String {
        switch self {
        case .style: return L10n.tr("外观样式")
        case .sound: return L10n.tr("动效与声音")
        case .trigger: return L10n.tr("唤出方式")
        }
    }
    var symbol: String {
        switch self {
        case .style: return "paintbrush"
        case .sound: return "sparkles"
        case .trigger: return "rectangle.tophalf.inset.filled"
        }
    }
}

struct EdgeTriggerTab: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var settings: PolaSettings
    @ObservedObject var tabState: SettingsTabState
    let edge: EdgeTriggerController
    var onChanged: () -> Void
    var onTestShutter: () -> Void = {}
    @State private var showCornersCard = false
    @State private var showTopFineTune = false
    @State private var showOpticalDetail = false

    private var choice: Binding<PlacementChoice> {
        Binding(get: { settings.placementChoice }, set: { settings.placementChoice = $0; onChanged() })
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            edgeContent
        }
        .background(SettingsCanvasPalette.canvas(scheme))
        .id(settings.accentTheme)
    }

    var edgeContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            PolaSettingsPageHeader(
                title: L10n.tr("外观与唤出"),
                subtitle: L10n.tr("主题相纸画框、快门声音动效与暗盒边缘唤出")
            )

            PolaSegmentedPillTabs(
                selection: $tabState.edgeSubTab,
                options: AppearanceEdgeSubTab.allCases,
                title: \.title,
                symbol: { $0.symbol }
            )

            SettingsUpdateBanner(tab: .edge, settings: settings)

            switch tabState.edgeSubTab {
            case .style:
                stylePane
            case .sound:
                soundPane
            case .trigger:
                triggerPane
            }
        }
        .padding(.horizontal, 32)
        .padding(.top, 38)
        .padding(.bottom, 28)
    }

    @ViewBuilder
    private var stylePane: some View {
        // Island 1: Theme & Accent Color
        PolaSettingsSectionLabel(title: L10n.tr("界面主题"))
        PolaSettingsIsland(padding: 16, cornerRadius: 18) {
            PolaSettingsRow(title: L10n.tr("主题模式")) {
                PolaSegmentedPillTabs(
                    selection: $settings.appearance,
                    options: AppAppearance.allCases,
                    title: \.label,
                    compact: true
                )
            }
            PolaSettingsDivider()
            VStack(alignment: .leading, spacing: 8) {
                Text(L10n.tr("主题色"))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(SettingsCanvasPalette.ink(scheme))
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 86), spacing: 7), count: 3), spacing: 7) {
                    ForEach(AccentTheme.allCases) { theme in
                        let selected = settings.accentTheme == theme
                        let swatchColor = theme.color(for: scheme)
                        let fgColor = theme.onAccentForeground(for: scheme)
                        Button {
                            settings.accentTheme = theme
                        } label: {
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(swatchColor)
                                    .frame(width: 14, height: 14)
                                    .overlay {
                                        Circle()
                                            .strokeBorder(selected ? fgColor.opacity(0.88) : Color.primary.opacity(0.14),
                                                          lineWidth: selected ? 1.8 : 0.8)
                                            .padding(selected ? -2.2 : 0)
                                    }
                                Text(theme.displayName)
                                    .font(.system(size: 11.2, weight: selected ? .bold : .medium))
                                    .lineLimit(1)
                                Spacer(minLength: 0)
                                if selected {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 10, weight: .bold))
                                }
                            }
                            .foregroundStyle(selected ? fgColor : SettingsCanvasPalette.ink(scheme))
                            .padding(.horizontal, 9)
                            .frame(height: 30)
                            .background(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .fill(selected ? swatchColor : SettingsCanvasPalette.tagFill(scheme))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .strokeBorder(selected ? swatchColor : SettingsCanvasPalette.hairline(scheme),
                                                  lineWidth: 0.85)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            if settings.advancedSettingsMode {
                PolaSettingsDivider()
                PolaSettingsRow(title: L10n.tr("高对比度增强"), subtitle: L10n.tr("即时作用于暗盒、侧边抽屉、悬浮预览与设置窗口")) {
                    PolaMinimalSwitch(isOn: $settings.highContrastMode)
                }
            }
        }

        // Island 2: Photo Paper Frame & Top Bar Style
        PolaSettingsSectionLabel(title: L10n.tr("相纸画框与暗盒风格"))
        PolaSettingsIsland(padding: 16, cornerRadius: 18) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(L10n.tr("图片相纸画框"))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(SettingsCanvasPalette.ink(scheme))
                    Spacer()
                    Text(L10n.tr("暗盒中图片卡片的装裱风格"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(SettingsCanvasPalette.muted(scheme))
                }
                PhotoPaperStyleVisualPicker(settings: settings)
            }

            if settings.placement == .top {
                PolaSettingsDivider()
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(L10n.tr("暗盒功能栏位置"))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(SettingsCanvasPalette.ink(scheme))
                        Spacer()
                        Text(L10n.tr("分组切换与截屏快门所在的侧边"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(SettingsCanvasPalette.muted(scheme))
                    }
                    TrayGripSideVisualPicker(settings: settings)
                }
            }
        }

        if settings.placement == .top {
            traySection
        }
    }

    @ViewBuilder
    private var triggerPane: some View {
        PolaSettingsSectionLabel(title: L10n.tr("停靠边缘与实景调试"))
        PolaSettingsIsland(padding: 16, cornerRadius: 18) {
            VStack(alignment: .leading, spacing: 10) {
                Text(L10n.tr("暗盒停靠边缘"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(SettingsCanvasPalette.ink(scheme))
                PlacementVisualPicker(settings: settings, onChanged: onChanged)
            }

            PolaSettingsDivider()

            VStack(alignment: .leading, spacing: 10) {
                MiniMonitorView(settings: settings, edge: edge, onChanged: onChanged)
                    .padding(.top, 2)
                HStack(spacing: 10) {
                    PolaCapsuleButton(
                        title: settings.livePreview ? L10n.tr("我来试试") : L10n.tr("试试中… 点此恢复"),
                        symbol: settings.livePreview ? "hand.point.up.left" : "ellipsis.circle.fill",
                        style: settings.livePreview ? .secondary : .primary,
                        fullWidth: true
                    ) {
                        withAnimation(.easeInOut(duration: 0.14)) {
                            settings.livePreview.toggle()
                        }
                        if !settings.livePreview {
                            edge.setAdjusting(true, source: "tryEdge")
                            DispatchQueue.main.asyncAfter(deadline: .now() + 8.0) {
                                edge.setAdjusting(false, source: "tryEdge")
                            }
                        }
                    }
                    .help(settings.livePreview ? L10n.tr("暂时收起预览，把鼠标滑到屏幕边缘亲自试试唤出暗盒") : L10n.tr("已暂停常驻预览，点击恢复"))

                    PolaCapsuleButton(
                        title: L10n.tr("试演收片"),
                        symbol: "rectangle.portrait.on.rectangle.portrait",
                        style: .secondary,
                        fullWidth: true
                    ) {
                        settings.markUpdateBadgeSeen(SettingsCatalog.BadgeID.onboardEdgeTrigger)
                        onTestShutter()
                    }

                    PolaCapsuleButton(title: L10n.tr("恢复默认"), symbol: "arrow.counterclockwise", style: .subtle) {
                        if settings.placement == .top { settings.resetTopDefaults() } else { settings.resetEdgeDefaults() }
                        onChanged()
                    }
                }
                Text(L10n.tr("点迷你屏的顶边或左右边切换位置，拖动橙条可调触发宽窄。"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(SettingsCanvasPalette.muted(scheme))
            }

            PolaSettingsDivider()

            HStack(alignment: .center, spacing: 12) {
                HStack(spacing: 6) {
                    Text(L10n.tr("启用边缘触发"))
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(SettingsCanvasPalette.ink(scheme))
                    if settings.isUpdateBadgeUnread(SettingsCatalog.BadgeID.onboardEdgeTrigger) {
                        SettingsNewBadge(
                            label: L10n.tr("必看"),
                            note: L10n.tr("鼠标触碰屏幕边缘即可无感呼出暗盒"),
                            onAcknowledge: { settings.markUpdateBadgeSeen(SettingsCatalog.BadgeID.onboardEdgeTrigger) }
                        )
                    }
                }
                Spacer(minLength: 8)
                PolaMinimalSwitch(isOn: Binding(
                    get: { settings.edgeEnabled },
                    set: {
                        settings.edgeEnabled = $0
                        settings.markUpdateBadgeSeen(SettingsCatalog.BadgeID.onboardEdgeTrigger)
                        onChanged()
                    }
                ))
            }
            .contentShape(Rectangle())
            .simultaneousGesture(TapGesture().onEnded {
                settings.markUpdateBadgeSeen(SettingsCatalog.BadgeID.onboardEdgeTrigger)
            })

            PolaSettingsDivider()

            let dockInfo = SystemDockInspector.inspectDock()
            PolaSettingsRow(
                title: L10n.tr("底边触发（自动避让 Dock）"),
                subtitle: dockInfo.orientation == .bottom
                    ? L10n.tr("已自动避开底部 Dock 与四角，仅在左右空白区触发")
                    : L10n.fmt("Dock 位于%@，屏幕底边正中可安全触发", String(describing: dockInfo.orientation.label))
            ) {
                PolaMinimalSwitch(isOn: Binding(
                    get: { settings.bottomEdgeEnabled },
                    set: { settings.bottomEdgeEnabled = $0; onChanged() }
                ))
            }

            if settings.advancedSettingsMode {
                PolaSettingsDivider()
                PolaSettingsRow(
                    title: L10n.tr("实时联调预览"),
                    subtitle: settings.livePreview ? L10n.tr("拖动滑杆时真实屏幕控制条与暗盒同步展示") : L10n.tr("仅拖动滑杆时短暂点亮控制条")
                ) {
                    PolaMinimalSwitch(isOn: $settings.livePreview)
                }
            }
        }

        // Collapsible Screen Corners (full-row clickable header)
        PolaSettingsIsland(padding: 0, cornerRadius: 18) {
            PolaDisclosureSection(
                isExpanded: $showCornersCard,
                headerPadding: EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16),
                contentPadding: EdgeInsets(top: 0, leading: 16, bottom: 16, trailing: 16)
            ) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.tr("屏幕四角触发"))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(SettingsCanvasPalette.ink(scheme))
                        Text(L10n.tr("自动避让系统触发角，可按需配置移入角落唤出或截屏"))
                            .font(.system(size: 11))
                            .foregroundStyle(SettingsCanvasPalette.muted(scheme))
                    }
                    Spacer()
                    Text(showCornersCard ? L10n.tr("收起") : L10n.tr("展开配置"))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(SettingsCanvasPalette.muted(scheme))
                }
            } content: {
                SmartScreenCornersCard(settings: settings, onChanged: onChanged)
            }
        }

        if settings.placement == .top && settings.advancedSettingsMode {
            topSection
        } else if settings.placement != .top && settings.advancedSettingsMode {
            sideSection
        }

        if settings.advancedSettingsMode {
            PolaSettingsSectionLabel(title: L10n.tr("手势说明"))
            PolaSettingsIsland(padding: 16, cornerRadius: 18) {
                VStack(alignment: .leading, spacing: 5) {
                    if settings.placement == .top {
                        Text(L10n.fmt("光标一触到顶部正中带并放缓（<180pt/s）光带即刻亮起，停稳 %@ 后向下展开；快速斜穿或刚点击菜单栏不会误触。", String(describing: HoverDwell.label(settings.hoverDwellDelay))))
                        Text(L10n.tr("拖着文件/图片移到顶部 0ms 探头接住；点暗盒外 0ms 收起；Esc 立即收起。"))
                    } else if settings.sideTriggerBehavior == .hover {
                        Text(L10n.fmt("贴边悬停：光标贴住侧边触发条并放缓（<160pt/s），停稳 %@ 后展开。", String(describing: HoverDwell.label(settings.hoverDwellDelay))))
                        Text(L10n.tr("点击抽屉外 0ms 收起；离开 >28pt 0.22s 收起；Esc 立即收起。"))
                    } else {
                        Text(L10n.fmt("停留 ≥120ms 进入待命 → 向下拉 >12pt 出现拉链光条 → 累计下拉 ≥%@pt 展开。", String(describing: Int(settings.pullDistance))))
                    }
                }
                .font(.system(size: 11.5))
                .foregroundStyle(SettingsCanvasPalette.muted(scheme))
                .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            PolaSettingsIsland(padding: 14, cornerRadius: 16) {
                ExpandAdvancedSectionCard(summary: L10n.tr("刘海发光形态、悬停毫秒数、微光线宽、多屏内边排除等精细参数"), settings: settings)
            }
        }
    }

    @ViewBuilder
    private var soundPane: some View {
        MotionVisualChannelsSection(settings: settings, onChanged: onChanged)

        // Island 2: Shutter & Interaction Sounds (交互音效)
        PolaSettingsSectionLabel(title: L10n.tr("交互音效"))
        PolaSettingsIsland(padding: 16, cornerRadius: 18) {
            PolaSettingsRow(title: L10n.tr("触发时播放轻提示音"), subtitle: L10n.tr("截图快门、复制文字与操作反馈提示音")) {
                PolaMinimalSwitch(isOn: $settings.sound)
            }

            if settings.sound {
                PolaSettingsDivider()
                PolaSettingsRow(
                    title: L10n.tr("系统 ⌘⇧4 截屏时不重复播放快门声"),
                    subtitle: L10n.tr("避免与系统自带截屏声叠加双响")
                ) {
                    PolaMinimalSwitch(isOn: $settings.mutePolaShutterOnSystemScreenshot)
                }
                PolaSettingsDivider()
                PolaSettingsRow(title: L10n.tr("截图快门声")) {
                    HStack(spacing: 8) {
                        PolaSelectMenu(selection: $settings.shutterSoundStyle,
                                       options: ShutterSoundStyle.allCases,
                                       label: L10n.tr("截图快门声"),
                                       title: \.title,
                                       minWidth: 156)
                        PolaSettingsActionButton(title: L10n.tr("试听"), symbol: "speaker.wave.2",
                                                action: { SoundEngine.shared.previewShutter() },
                                                disabled: settings.shutterSoundStyle == .none)
                    }
                }
                PolaSettingsDivider()
                PolaSettingsRow(title: L10n.tr("复制内容声")) {
                    HStack(spacing: 8) {
                        PolaSelectMenu(selection: $settings.copySoundStyle,
                                       options: CopySoundStyle.allCases,
                                       label: L10n.tr("复制内容声"),
                                       title: \.title,
                                       minWidth: 156)
                        PolaSettingsActionButton(title: L10n.tr("试听"), symbol: "speaker.wave.2",
                                                action: { SoundEngine.shared.previewCopy() },
                                                disabled: settings.copySoundStyle == .none)
                    }
                }
            }
        }
    }

    private var topSection: some View {
        let resolvedShapes = NSScreen.screens.map { TopGlowGeometry.resolve(style: settings.topGlowStyle, screen: $0).shape }
        let controls = settings.topGlowStyle.visibleControls(resolvedShapes: resolvedShapes)
        return PolaSettingsIsland(padding: 0, cornerRadius: 18) {
            PolaDisclosureSection(
                isExpanded: $showTopFineTune,
                headerPadding: EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16),
                contentPadding: EdgeInsets(top: 0, leading: 16, bottom: 16, trailing: 16)
            ) {
                HStack {
                    Text(L10n.tr("微调触发区域与手感"))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(SettingsCanvasPalette.ink(scheme))
                    Spacer()
                    Text(showTopFineTune ? L10n.tr("收起") : L10n.tr("默认已调好，想微调再点开"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(SettingsCanvasPalette.muted(scheme))
                }
            } content: {
                VStack(alignment: .leading, spacing: 12) {
                    liveSlider(L10n.tr("水平位置"), value: $settings.topCenter, range: TopTriggerConfig.centerRange,
                               text: { let s = settings.topConfig.span; return "\(Int(s.left * 100))% – \(Int(s.right * 100))%" })
                    liveSlider(L10n.tr("触发宽度"), value: $settings.topWidth, range: TopTriggerConfig.widthRange,
                               text: { L10n.fmt("%@%% 屏宽", String(describing: Int(settings.topWidth * 100))) })
                    DwellControl(settings: settings, edge: edge, onChanged: onChanged)
                    PolaSettingsRow(title: L10n.tr("顶边轻划也能展开"), subtitle: L10n.tr("沿顶边横向轻划 ≥56pt")) {
                        PolaMinimalSwitch(isOn: Binding(get: { settings.topGlide }, set: { settings.topGlide = $0; onChanged() }))
                    }

                    PolaDisclosureSection(
                        isExpanded: $showOpticalDetail,
                        headerPadding: EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0),
                        contentPadding: EdgeInsets(top: 8, leading: 0, bottom: 0, trailing: 0)
                    ) {
                        HStack {
                            Text(L10n.tr("进阶光带与外形精调"))
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(SettingsCanvasPalette.ink(scheme))
                            Spacer()
                            Text(L10n.tr("刘海形态 / 光条长宽"))
                                .font(.caption)
                                .foregroundStyle(SettingsCanvasPalette.muted(scheme))
                        }
                    } content: {
                        VStack(alignment: .leading, spacing: 10) {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(L10n.tr("顶部发光形态"))
                                        .font(.system(size: 12.5, weight: .medium))
                                    Spacer()
                                    PolaSegmentedPillTabs(
                                        selection: Binding(
                                            get: { settings.topGlowStyle },
                                            set: { settings.topGlowStyle = $0; onChanged() }
                                        ),
                                        options: TopGlowStyle.allCases,
                                        title: \.title,
                                        compact: true
                                    )
                                }
                                Text(glowSummary)
                                    .font(.caption).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            if controls.showsWingLength {
                                liveSlider(L10n.tr("刘海两翼长度"), value: $settings.notchWingLength, range: TopGlowTuning.wingRange,
                                           step: TopGlowTuning.wingStep, text: { "\(Int(settings.notchWingLength.rounded()))pt" }) {
                                    QuickPills(options: TopGlowTuning.wingPresets.map { ("\($0.title) \(Int($0.value))pt", $0.value) },
                                               isOn: { abs($0 - settings.notchWingLength) < 0.5 },
                                               pick: { v in settings.notchWingLength = v; onChanged() })
                                }
                            }
                            if controls.showsBarLength {
                                let barTitle = settings.topGlowStyle == .bar ? L10n.tr("顶部光条长度") : L10n.tr("外接屏光条长度")
                                liveSlider(barTitle, value: $settings.externalBarLength, range: TopGlowTuning.barRange,
                                           step: TopGlowTuning.barStep, text: { "\(Int(settings.externalBarLength.rounded()))pt" })
                            }
                            liveSlider(L10n.tr("光带粗细"), value: $settings.glowLineWidth, range: TopGlowTuning.lineWidthRange,
                                       step: TopGlowTuning.lineWidthStep, text: { String(format: "%.1fpt", settings.glowLineWidth) })
                        }
                    }
                }
            }
        }
    }

    /// What each connected screen resolves to right now.
    private var glowSummary: String {
        let screens = NSScreen.screens
        let parts = screens.enumerated().map { i, screen -> String in
            let g = TopGlowGeometry.resolve(style: settings.topGlowStyle, screen: screen)
            let name = screens.count > 1 ? (screen.localizedName.isEmpty ? L10n.fmt("屏幕 %@", String(describing: i + 1)) : screen.localizedName) : L10n.tr("当前屏幕")
            return L10n.fmt("%@ → %@%@", String(describing: name), String(describing: g.shape.title), String(describing: g.isPhysical ? L10n.tr("（硬件）") : ""))
        }
        let lead = settings.topGlowStyle == .auto ? L10n.tr("自动按每块屏幕的硬件选择：") : L10n.fmt("已固定为%@（可在任意屏幕预览）：", String(describing: settings.topGlowStyle.title))
        return lead + parts.joined(separator: "；")
    }

    /// 暗盒尺寸: how wide the top tray opens and how big its prints are.
    /// The mini monitor above previews both live.
    private var traySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            PolaSettingsSectionLabel(title: L10n.tr("暗盒尺寸"))
            PolaSettingsIsland(padding: 16, cornerRadius: 18) {
                FullWidthSliderRow(title: L10n.tr("暗盒宽度"), value: L10n.fmt("%@%% 屏宽", String(describing: Int((settings.trayWidthRatio * 100).rounded())))) {
                    Slider(value: $settings.trayWidthRatio, in: TrayLayout.widthRatioRange)
                } below: {
                HStack(spacing: 8) {
                    ForEach(TrayLayout.widthPresets, id: \.ratio) { preset in
                        let on = abs(settings.trayWidthRatio - preset.ratio) < 0.005
                        PolaCapsuleButton(
                            title: "\(preset.title) \(Int(preset.ratio * 100))%",
                            style: on ? .primary : .subtle
                        ) {
                            withAnimation(.spring(response: 0.3)) { settings.trayWidthRatio = preset.ratio }
                        }
                    }
                    Spacer()
                }
            }
            PolaSettingsDivider()
            PolaSettingsRow(title: L10n.tr("卡片尺寸")) {
                PolaSegmentedPillTabs(
                    selection: $settings.cardSize,
                    options: CardSizePreset.allCases,
                    title: \.title,
                    compact: true
                )
            }
            PolaSettingsDivider()
            HStack {
                let card = settings.cardSize.size
                Text(L10n.fmt("卡片 %@×%@pt · 暗盒高 %@pt", String(describing: Int(card.width)), String(describing: Int(card.height)), String(describing: Int(TrayLayout.height(card: settings.cardSize)))))
                    .font(.system(size: 11.5))
                    .foregroundStyle(SettingsCanvasPalette.muted(scheme))
                Spacer()
                PolaCapsuleButton(title: L10n.tr("恢复默认"), style: .secondary) { settings.resetTrayDefaults() }
            }
                Text(L10n.tr("迷你屏中朱红触发条下方的半透明轮廓就是展开后的暗盒；开启实时联调预览时，真实暗盒同步展开，拖动宽度或切换卡片尺寸即时缩放。"))
                    .font(.system(size: 11))
                    .foregroundStyle(SettingsCanvasPalette.muted(scheme))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var sideSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            PolaSettingsSectionLabel(title: settings.sideTriggerBehavior == .hover ? L10n.tr("侧边悬停触发条") : L10n.tr("侧边拉链触发条"))
            PolaSettingsIsland(padding: 16, cornerRadius: 18) {
                if SideTriggerBehavior.isApplicable(to: settings.placementChoice) {
                    PolaSettingsRow(title: L10n.tr("侧边触发方式")) {
                        PolaSegmentedPillTabs(
                            selection: Binding(
                                get: { settings.sideTriggerBehavior },
                                set: { settings.sideTriggerBehavior = $0; onChanged() }
                            ),
                            options: SideTriggerBehavior.allCases,
                            title: \.title,
                            compact: true
                        )
                    }
                    if settings.sideTriggerBehavior == .hover {
                        DwellControl(settings: settings, edge: edge, onChanged: onChanged)
                    }
                    PolaSettingsDivider()
                }
                PolaSettingsRow(title: L10n.tr("关闭多显示器之间的内侧边缘"), subtitle: L10n.tr("防止鼠标跨屏移动时误触")) {
                    PolaMinimalSwitch(isOn: Binding(get: { settings.excludeInnerEdges }, set: { settings.excludeInnerEdges = $0; onChanged() }))
                }
                PolaSettingsDivider()
                liveSlider(L10n.tr("垂直位置"), value: $settings.verticalCenter, range: EdgeHandleConfig.verticalCenterRange,
                           text: { let s = settings.edgeConfig.span; return "\(Int(s.top * 100))% – \(Int(s.bottom * 100))%" })
                liveSlider(L10n.tr("触发条长度"), value: $settings.handleLength, range: EdgeHandleConfig.handleLengthRange,
                           text: { L10n.fmt("%@%% 屏高", String(describing: Int(settings.handleLength * 100))) })
                liveSlider(L10n.tr("命中宽度"), value: $settings.hitWidth, range: EdgeHandleConfig.hitWidthRange, step: 1,
                           text: { L10n.fmt("视觉 %@pt / 有效 %@pt", String(describing: Int(settings.edgeConfig.visualWidth)), String(describing: Int(settings.hitWidth))) })
                if settings.sideTriggerBehavior == .zipper {
                    liveSlider(L10n.tr("下拉距离（灵敏度）"), value: $settings.pullDistance, range: EdgeHandleConfig.pullDistanceRange, step: 2,
                               text: { "\(Int(settings.pullDistance))pt" })
                }
            }
        }
    }

    private func liveSlider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double? = nil,
                            text: @escaping () -> String) -> some View {
        liveSlider(title, value: value, range: range, step: step, text: text) { EmptyView() }
    }

    private func liveSlider<Below: View>(_ title: String, value: Binding<Double>, range: ClosedRange<Double>,
                                         step: Double? = nil, text: @escaping () -> String,
                                         @ViewBuilder below: @escaping () -> Below) -> some View {
        FullWidthSliderRow(title: title, value: text(), pill: true) {
            Group {
                if let step {
                    Slider(value: value, in: range, step: step) { editing in edge.setAdjusting(editing, source: "slider") }
                } else {
                    Slider(value: value, in: range) { editing in edge.setAdjusting(editing, source: "slider") }
                }
            }
            .onChange(of: value.wrappedValue) { _, _ in onChanged() }
        } below: {
            below()
        }
    }
}

// MARK: Sync

/// Protocol v3 sync settings: clear 3-card onboarding (Cloud E2EE + LAN Hub,
/// LAN-only Hub, Join), explicit built-in relay visibility, Polaroid QR +
/// 2-step SAS pairing wizard, and collapsed Advanced custom-relay controls.
struct SyncTab: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var sync: CrossSync
    @ObservedObject var settings: PolaSettings
    @ObservedObject var lan: LanDiscovery
    @ObservedObject private var reveal = PairingRevealState.shared
    @ObservedObject private var tempSession = TempSessionManager.shared
    @State private var adminToken = ""
    @State private var creatingMode: CreateMode?
    @State private var pasteCode = ""
    @State private var pasteResult: String?
    @State private var pasteIsError = false
    @State private var sasInput = ""
    @FocusState private var sasFocused: Bool
    @State private var confirmKick: CrossSync.RemoteDevice?
    @State private var confirmLeave = false
    @State private var advancedRelayOpen: Bool
    @State private var setupScenario: SetupScenario = .lan
    @State private var showPublicRelayTerms = true
    @State private var selfHostRelayInput = ""
    @State private var copiedSelfHostCmd = false
    @State private var copiedAIPromptKind: SyncAISetupPromptKind? = nil
    @State private var tempTTL = 1800
    @State private var tempJoinInput = ""
    @State private var tempCopiedNote: String?

    private enum CreateMode { case cloudE2EE, lanOnly }
    private enum SetupScenario: String, CaseIterable, Identifiable {
        case lan, crossNet
        var id: String { rawValue }
    }

    /// 隐私与中继说明: the E2EE blind-relay disclaimer (§16.2).
    static var relayDisclaimer: String { L10n.tr("中继只转发端到端加密的密文：看不到剪贴内容、设备名或局域网地址，也无法判断两条内容是否相同；clip 只在中继内存中短暂停留。组密钥只保存在本机（Keychain），同一 Wi-Fi 下的设备优先局域网直连，不经中继。") }

    init(sync: CrossSync, settings: PolaSettings) {
        self.sync = sync
        self.settings = settings
        self.lan = sync.lanDiscovery
        _advancedRelayOpen = State(initialValue: !sync.relayURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    private var customRelayTrimmed: String {
        sync.relayURL.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var activeRelayURL: String {
        if let g = sync.group { return g.relay }
        return sync.effectiveRelay
    }

    private func relayHostLabel(_ raw: String) -> String {
        guard !raw.isEmpty else { return L10n.tr("未配置") }
        if let host = URL(string: raw)?.host, !host.isEmpty { return host }
        return raw
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                PolaSettingsPageHeader(
                    title: L10n.tr("多设备"),
                    subtitle: L10n.tr("端到端加密跨端同步、局域网直连、临时快传与设备管理")
                )
                SettingsUpdateBanner(tab: .sync, settings: settings)
                statusSection
                if !sync.isPaired {
                    setupCardsSection
                    joinSection
                } else if sync.isOwner {
                    addDeviceSection
                } else {
                    memberSection
                    if let g = sync.group, !g.relay.isEmpty {
                        addDeviceSection
                    }
                }
                if sync.isPaired { devicesSection }
                tempSessionSection

                PolaSettingsSectionLabel(title: L10n.tr("同步偏好"))
                PolaSettingsIsland(padding: 16, cornerRadius: 18) {
                    if settings.advancedSettingsMode {
                        PolaSettingsRow(title: L10n.tr("本机名称")) {
                            TextField("", text: $sync.deviceName, prompt: Text(L10n.tr("输入本机设备名")))
                                .textFieldStyle(.plain)
                                .font(.system(size: 13))
                                .multilineTextAlignment(.leading)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5.5)
                                .frame(width: 220)
                                .background(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .fill(Color(nsColor: .textBackgroundColor))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
                                )
                        }
                        PolaSettingsDivider()
                    }
                    PolaSettingsRow(title: L10n.tr("将本机复制同步到其他设备"), subtitle: L10n.tr("关闭后仍可接收远端内容，但不再主动上传本机剪贴板")) {
                        PolaMinimalSwitch(isOn: $settings.outboundSyncEnabled)
                    }
                    if settings.advancedSettingsMode {
                        PolaSettingsDivider()
                        PolaSettingsRow(title: L10n.tr("远端内容自动写入本机剪贴板"), subtitle: L10n.tr("收到其他设备复制后可直接 ⌘V 粘贴")) {
                            PolaMinimalSwitch(isOn: $settings.remoteAutoWriteClipboard)
                        }
                    }
                    PolaSettingsDivider()
                    PolaSettingsRow(title: L10n.tr("同步图片"), subtitle: L10n.tr("在同步组内端到端加密传输图片与相纸卡片")) {
                        PolaMinimalSwitch(isOn: $sync.syncImages)
                    }
                    PolaSettingsDivider()
                    HStack(alignment: .center, spacing: 12) {
                        HStack(spacing: 6) {
                            Text(L10n.tr("自动同步本机截图到其他设备"))
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(SettingsCanvasPalette.ink(scheme))
                            if settings.isUpdateBadgeUnread(SettingsCatalog.BadgeID.syncScreenshotsDefault) {
                                SettingsNewBadge(
                                    label: L10n.tr("新"),
                                    note: L10n.tr("电脑端现已默认开启截图自动同步，可随时关闭"),
                                    onAcknowledge: { settings.markUpdateBadgeSeen(SettingsCatalog.BadgeID.syncScreenshotsDefault) }
                                )
                            }
                        }
                        Spacer(minLength: 8)
                        PolaMinimalSwitch(isOn: Binding(
                            get: { settings.syncScreenshots },
                            set: {
                                settings.syncScreenshots = $0
                                settings.markUpdateBadgeSeen(SettingsCatalog.BadgeID.syncScreenshotsDefault)
                            }
                        ))
                        .disabled(!sync.syncImages)
                        .opacity(!sync.syncImages ? 0.45 : 1)
                    }
                    .contentShape(Rectangle())
                    .simultaneousGesture(TapGesture().onEnded {
                        settings.markUpdateBadgeSeen(SettingsCatalog.BadgeID.syncScreenshotsDefault)
                    })
                }

                if settings.advancedSettingsMode {
                    advancedRelaySection
                    PolaSettingsSectionLabel(title: L10n.tr("隐私与中继说明"))
                    PolaSettingsIsland(padding: 16, cornerRadius: 18) {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "lock.shield").foregroundStyle(.secondary)
                            Text(Self.relayDisclaimer)
                                .font(.system(size: 11.5))
                                .foregroundStyle(SettingsCanvasPalette.muted(scheme))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                } else {
                    PolaSettingsIsland(padding: 14, cornerRadius: 16) {
                        ExpandAdvancedSectionCard(summary: L10n.tr("自定义私有中继、本机设备名、远端自动覆盖剪贴板等"), settings: settings)
                    }
                }
            }
            .padding(.horizontal, 32)
            .padding(.top, 38)
            .padding(.bottom, 28)
        }
        .background(SettingsCanvasPalette.canvas(scheme))
        .onAppear {
            guard !sync.isPaired else { return }
            lan.start()
            // Pre-warm the built-in relay badge (§4.7 limits), so the green
            // pill shows profile + size caps immediately, not after a send.
            let stale = sync.relayLimits.map { Date().timeIntervalSince($0.fetchedAt) > 3600 } ?? true
            if stale, !sync.effectiveRelay.isEmpty {
                Task { await sync.refreshRelayHealth(base: sync.effectiveRelay) }
            }
        }
        .onDisappear { lan.stop(); reveal.hide() }
        .onChange(of: sync.isPaired) { _, paired in if paired { lan.stop() } else { lan.start() } }
        .onChange(of: sync.pairingWindow.open) { _, open in
            guard open else { return }
            sasInput = ""
            // The field only exists once the window opens; focus after layout.
            DispatchQueue.main.async { sasFocused = true }
        }
        .alert(L10n.fmt("断开 %@？", String(describing: confirmKick?.name ?? "")), isPresented: Binding(get: { confirmKick != nil }, set: { if !$0 { confirmKick = nil } })) {
            Button(L10n.tr("断开并轮换组密钥"), role: .destructive) {
                if let d = confirmKick { Task { await sync.kickDevice(d) } }
                confirmKick = nil
            }
            Button(L10n.tr("取消"), role: .cancel) { confirmKick = nil }
        } message: {
            Text(L10n.tr("该设备的凭据会被永久吊销，组密钥立即轮换；它之后无法再解密任何内容，需要重新配对才能加入。"))
        }
        .alert(sync.isOwner ? L10n.tr("解散此组？") : L10n.tr("退出同步？"), isPresented: $confirmLeave) {
            Button(sync.isOwner ? L10n.tr("解散并删除本机组数据") : L10n.tr("退出并删除本机密钥"), role: .destructive) { sync.leaveSyncGroup() }
            Button(L10n.tr("取消"), role: .cancel) {}
        } message: {
            Text(sync.isOwner ? L10n.tr("本机是组主机（内置局域网 Hub）：解散后无法再添加或断开设备，其它设备需要加入新的组。") : L10n.tr("本机的组密钥与凭据会被删除，需要重新配对才能加入。"))
        }
    }

    // MARK: Status

    private var statusSection: some View {
        PolaSettingsIsland(padding: 16, cornerRadius: 18) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    SyncDot(state: sync.state)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(statusHeadline).font(.headline)
                        Text(statusSubtitle).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    PolaMinimalSwitch(isOn: $sync.isEnabled)
                        .disabled(!sync.isPaired && !sync.isEnabled)
                        .opacity(!sync.isPaired && !sync.isEnabled ? 0.45 : 1)
                }

                if let g = sync.group {
                    // Paired capability pills: make E2EE, LAN Hub & relay domain unmistakable.
                    HStack(spacing: 6) {
                        SyncBadge(icon: "lock.fill", text: L10n.tr("E2EE 端到端加密"), tint: Paper.accent)
                        if g.relay.isEmpty || sync.lastRoute == .lanDirect || !sync.lanListenURL.isEmpty {
                            SyncBadge(
                                icon: "bolt.fill",
                                text: sync.lastRoute == .lanDirect ? L10n.tr("局域网 Hub 直连中") : (g.isOwner ? L10n.tr("本机局域网 Hub 已开启") : L10n.tr("支持局域网直连")),
                                tint: .green
                            )
                        }
                        if !g.relay.isEmpty {
                            SyncBadge(
                                icon: sync.crossNetworkUnavailable ? "exclamationmark.icloud" : "icloud.fill",
                                text: relayHostLabel(g.relay),
                                tint: sync.crossNetworkUnavailable ? .orange : .secondary
                            )
                        }
                        Spacer(minLength: 0)
                    }
                } else {
                    // Unpaired: explain E2EE & guide LAN / self-host first instead of pushing public relay upfront.
                    HStack(spacing: 6) {
                        Image(systemName: "lock.shield.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.green)
                        Text(L10n.tr("全模式默认端到端加密（E2EE）· 推荐优先使用局域网直连、Tailscale 内网或自建中继"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                    }
                }

                ForEach([sync.upgradeNotice, sync.clockSkewNotice, sync.lastActionMessage].compactMap { $0 }, id: \.self) { msg in
                    let isError = msg.contains(L10n.tr("失败")) || msg.contains("HTTP") || msg.contains(L10n.tr("错误")) || msg.contains(L10n.tr("过旧")) || msg.contains(L10n.tr("口令"))
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: isError ? "exclamationmark.triangle.fill" : "info.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(isError ? Color.orange : Color.secondary)
                            .padding(.top, 1)
                        Text(msg)
                            .font(.caption)
                            .foregroundStyle(isError ? Color.primary : Color.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(isError ? Color.orange.opacity(0.12) : Color.primary.opacity(0.05))
                    )
                }
            }
            .padding(.vertical, 2)
        }
    }

    private var statusHeadline: String {
        guard let g = sync.group else { return L10n.tr("跨设备 E2EE 同步（未绑定）") }
        if !sync.isEnabled { return L10n.tr("同步已暂停") }
        if sync.state == .connected {
            return g.relay.isEmpty ? L10n.tr("纯局域网 Hub · 已连接") : L10n.tr("E2EE 同步已连接")
        }
        return sync.state.label
    }

    private var statusSubtitle: String {
        guard let g = sync.group else {
            return L10n.tr("全模式默认端到端加密（Protocol v3）：在下方选一种方式，30 秒配通多台设备")
        }
        let others = sync.otherDevices.count
        let role = g.isOwner ? L10n.tr("本机是组主机（内置局域网 Hub）") : L10n.fmt("已加入「%@」的同步组", String(describing: g.name(of: g.ownerDeviceID) ?? L10n.tr("主设备")))
        let onlineText = others > 0 ? L10n.fmt(" · %@ 台其他设备在线", String(describing: others)) : L10n.tr(" · 等待其它设备上线")
        return role + onlineText
    }

    // MARK: Guided setup wizard (unpaired)

    private var setupCardsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            PolaSettingsSectionLabel(title: L10n.tr("开启跨设备同步（三步引导）"))
            PolaSettingsIsland(padding: 16, cornerRadius: 18) {
                VStack(alignment: .leading, spacing: 12) {
                    // Step 1: Ask whether devices are on the same LAN or need cross-network sync
                    StepLabel(number: "1", title: L10n.tr("你的设备通常在什么网络环境下同步？"))

                HStack(alignment: .top, spacing: 10) {
                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) { setupScenario = .lan }
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 5) {
                                Image(systemName: "wifi")
                                    .foregroundStyle(setupScenario == .lan ? Paper.accent : .secondary)
                                Text(L10n.tr("同一 Wi-Fi / 局域网"))
                                    .font(.callout.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Text(L10n.tr("推荐"))
                                    .font(.system(size: 9.5, weight: .bold))
                                    .padding(.horizontal, 5).padding(.vertical, 1)
                                    .background(Capsule().fill(Paper.accent.opacity(0.16)))
                                    .foregroundStyle(Paper.accent)
                                Spacer(minLength: 0)
                            }
                            Text(L10n.tr("零服务器、不限流量、极速直连；开一台主机，手机扫码或电脑点一下即可配对。"))
                                .font(.caption).foregroundStyle(.secondary)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(setupScenario == .lan ? Paper.accent.opacity(0.08) : Color.primary.opacity(0.03))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(setupScenario == .lan ? Paper.accent.opacity(0.55) : Color.primary.opacity(0.10), lineWidth: setupScenario == .lan ? 1.4 : 0.8)
                        )
                    }
                    .buttonStyle(.plain)

                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) { setupScenario = .crossNet }
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 5) {
                                Image(systemName: "globe")
                                    .foregroundStyle(setupScenario == .crossNet ? Paper.accent : .secondary)
                                Text(L10n.tr("跨网络随时同步"))
                                    .font(.callout.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Spacer(minLength: 0)
                            }
                            Text(L10n.tr("出门、公司、家里任意网络互通；支持 Tailscale 内网、自建服务器或官方体验中继。"))
                                .font(.caption).foregroundStyle(.secondary)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(setupScenario == .crossNet ? Paper.accent.opacity(0.08) : Color.primary.opacity(0.03))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(setupScenario == .crossNet ? Paper.accent.opacity(0.55) : Color.primary.opacity(0.10), lineWidth: setupScenario == .crossNet ? 1.4 : 0.8)
                        )
                    }
                    .buttonStyle(.plain)
                }

                Divider()

                if setupScenario == .lan {
                    // Step 2 (LAN): 1-click host creation + clear owner hint + member join shortcut
                    VStack(alignment: .leading, spacing: 8) {
                        StepLabel(number: "2", title: L10n.tr("开启本机局域网主机（建议用最常开机的主力电脑）"))
                        Text(L10n.tr("开启后本机作为组主机（仅主机可添加/管理其他设备）。同 Wi-Fi 的 Mac 可在下方直接点击发现的主机，手机扫二维码即可加密入组。"))
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 10) {
                            PolaCapsuleButton(
                                title: creatingMode == .lanOnly ? L10n.tr("开启中…") : L10n.tr("开启本机局域网主机"),
                                symbol: creatingMode == .lanOnly ? "hourglass" : "wifi",
                                style: .primary,
                                disabled: creatingMode != nil
                            ) {
                                create(relay: "", mode: .lanOnly)
                            }

                            PolaCapsuleButton(
                                title: L10n.tr("本机是副机：从剪贴板导入链接"),
                                style: .secondary,
                                disabled: creatingMode != nil
                            ) {
                                importFromClipboard()
                            }
                        }
                    }
                } else {
                    // Step 2 (Cross-Network): Built-in Official E2EE Relay upfront + AI-assisted Tailscale & Self-Hosted VPS
                    VStack(alignment: .leading, spacing: 10) {
                        StepLabel(number: "2", title: L10n.tr("选择你的跨网络连接方式"))

                        // Option 1 (Most accessible): Built-in Official E2EE Relay (zero config, scan & go)
                        VStack(alignment: .leading, spacing: 8) {
                            Button {
                                withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) { showPublicRelayTerms.toggle() }
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "bolt.shield.fill").foregroundStyle(Paper.accent)
                                    Text(L10n.tr("方式 1 · 官方内置 E2EE 体验中继（免配置 · 扫码即用）"))
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    Text(L10n.tr("最省心"))
                                        .font(.system(size: 9.5, weight: .bold))
                                        .padding(.horizontal, 5).padding(.vertical, 1)
                                        .background(Capsule().fill(Paper.accent.opacity(0.16)))
                                        .foregroundStyle(Paper.accent)
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(.secondary)
                                        .rotationEffect(.degrees(showPublicRelayTerms ? 90 : 0))
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            Text(L10n.tr("已内置好端到端加密中继，无需买服务器或配置任何东西；建组后手机扫码、电脑输 8 位短码即可跨网同步。"))
                                .font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)

                            if showPublicRelayTerms {
                                VStack(alignment: .leading, spacing: 7) {
                                    Text(L10n.fmt("1. 真·端到端加密：仅转发本机加密后的密文，服务器无法解密你的文字与图片；剪贴内容仅在内存中暂存最多 10 分钟、不写入硬盘。\n2. 免费体验配额：当前体验节点（%@）单图 ≤ 5 MB、单组 ≤ 6 台、每日流量上限 200 MB；同 Wi-Fi 下仍会自动走局域网直连。\n3. 非永久免费承诺：官方公共中继为公益体验服务，不提供永久免费或高可用 SLA 承诺，未来用户增多时可能限流或转为自建。", String(describing: relayHostLabel(sync.effectiveRelay))))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                    PolaCheckboxRow(
                                        title: L10n.tr("我已阅读并同意服务条款，了解官方体验中继的免费边界"),
                                        isOn: $settings.acceptedPublicRelayTerms
                                    )

                                    HStack(spacing: 8) {
                                        PolaCapsuleButton(
                                            title: creatingMode == .cloudE2EE ? L10n.tr("创建中…") : L10n.tr("同意条款并使用官方体验中继建组"),
                                            symbol: creatingMode == .cloudE2EE ? "hourglass" : "bolt.shield",
                                            style: .primary,
                                            disabled: creatingMode != nil || !settings.acceptedPublicRelayTerms || sync.effectiveRelay.isEmpty
                                        ) {
                                            create(relay: sync.effectiveRelay, mode: .cloudE2EE)
                                        }
                                        Spacer()
                                    }
                                }
                                .padding(9)
                                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.orange.opacity(0.06)))
                                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.orange.opacity(0.24), lineWidth: 0.8))
                            }
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Paper.accent.opacity(0.05)))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Paper.accent.opacity(0.25), lineWidth: 0.9))

                        // AI One-Click Prompt Banner (English-first for Claude / Codex / Cursor / OpenClaw)
                        HStack(spacing: 8) {
                            Image(systemName: "sparkles")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(Paper.accent)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(L10n.tr("想用自己的 VPS 或 Tailscale，但不想手动敲命令？"))
                                    .font(.caption.weight(.semibold))
                                Text(L10n.tr("一键复制英文配置 Prompt，粘贴给你的 AI 助手（Claude / Codex / Cursor 等）即可自动部署并生成填入地址。"))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 4)
                            PolaCapsuleButton(
                                title: copiedAIPromptKind == .autoChoose ? L10n.tr("已复制 Prompt ✓") : L10n.tr("复制通用 Prompt (EN)"),
                                symbol: copiedAIPromptKind == .autoChoose ? "checkmark" : "sparkles",
                                style: .secondary
                            ) {
                                copyAIPrompt(.autoChoose)
                            }
                        }
                        .padding(9)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.035)))

                        // Option A: Tailscale / ZeroTier virtual LAN
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                Image(systemName: "network").foregroundStyle(.green)
                                Text(L10n.tr("方式 2 · Tailscale / ZeroTier 虚拟内网（零服务器 · 无限流量）"))
                                    .font(.caption.weight(.semibold))
                            }
                            Text(L10n.tr("开启纯局域网主机即可：在另一台已连入同一 Tailscale 网的设备上直接填本机 Tailscale 地址，全程端到端直连，不经任何第三方服务器。"))
                                .font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            HStack(spacing: 8) {
                                PolaCapsuleButton(
                                    title: L10n.tr("开启主机（用于 Tailscale / 内网直连）"),
                                    style: .secondary,
                                    disabled: creatingMode != nil
                                ) {
                                    create(relay: "", mode: .lanOnly)
                                }

                                PolaCapsuleButton(
                                    title: copiedAIPromptKind == .tailscaleDirect ? L10n.tr("已复制英文 Prompt ✓") : L10n.tr("复制给 AI 配 Tailscale (EN)"),
                                    symbol: copiedAIPromptKind == .tailscaleDirect ? "checkmark" : "sparkles",
                                    style: .secondary
                                ) {
                                    copyAIPrompt(.tailscaleDirect)
                                }
                                .help(L10n.tr("复制英文配置提示词，粘贴给你的 AI 助手自动检查/配置 Tailscale 与 8766 端口直连"))
                            }
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.03)))

                        // Option B: Self-hosted private relay
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                Image(systemName: "server.rack").foregroundStyle(Paper.accent)
                                Text(L10n.tr("方式 3 · 使用自己的云服务器自建私有中继（长期稳定 · 无公共配额限制）"))
                                    .font(.caption.weight(.semibold))
                                Spacer()
                                PolaCapsuleButton(
                                    title: copiedAIPromptKind == .vpsRelay ? L10n.tr("已复制英文 Prompt ✓") : L10n.tr("复制给 AI 部署 VPS (EN)"),
                                    symbol: copiedAIPromptKind == .vpsRelay ? "checkmark" : "sparkles",
                                    style: .secondary
                                ) {
                                    copyAIPrompt(.vpsRelay)
                                }
                                .help(L10n.tr("复制完整英文部署 Prompt，粘贴给你的 AI 助手自动编译 polaclip-relay、配置 systemd 与 HTTPS/SSE 反代"))
                            }
                            Text(L10n.tr("单二进制零依赖，服务器仅转发密文无法解密。在你的 VPS 上运行一条命令即可部署（或点右上角复制英文 Prompt 交给 AI 自动完成）："))
                                .font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            HStack(spacing: 6) {
                                Text("polaclip-relay -profile private -admin-token-file ./admin.token")
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer()
                                PolaCapsuleButton(title: copiedSelfHostCmd ? L10n.tr("已复制 ✓") : L10n.tr("复制命令"), style: .subtle) {
                                    AppIdentity.pasteboard.clearContents()
                                    AppIdentity.pasteboard.setString("polaclip-relay -profile private -admin-token-file ./admin.token -state-file ./state.json", forType: .string)
                                    ClipboardWatcher.ownChangeCount = AppIdentity.pasteboard.changeCount
                                    SoundEngine.shared.playCopyText()
                                    copiedSelfHostCmd = true
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copiedSelfHostCmd = false }
                                }
                            }
                            .padding(.horizontal, 8).padding(.vertical, 5)
                            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(0.05)))

                            HStack(spacing: 8) {
                                TextField("", text: $selfHostRelayInput, prompt: Text(L10n.tr("填入你的中继地址，例如 https://relay.yourdomain.com")))
                                    .textFieldStyle(.roundedBorder)
                                    .labelsHidden()
                                PolaCapsuleButton(
                                    title: L10n.tr("用我的服务器建组"),
                                    style: .primary,
                                    disabled: creatingMode != nil || selfHostRelayInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                ) {
                                    let url = selfHostRelayInput.trimmingCharacters(in: .whitespacesAndNewlines)
                                    guard !url.isEmpty else { return }
                                    sync.relayURL = url
                                    create(relay: url, mode: .cloudE2EE)
                                }
                            }
                            if settings.advancedSettingsMode || !selfHostRelayInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                SecureField(L10n.tr("私有中继管理口令（若中继启用 -rooms=token 请填写）"), text: $adminToken)
                                    .textFieldStyle(.roundedBorder)
                            }
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.03)))
                    }
                }
            }
            .padding(.vertical, 4)
            }
        }
    }

    private func copyAIPrompt(_ kind: SyncAISetupPromptKind) {
        let prompt = SyncAISetupPrompts.prompt(
            for: kind,
            deviceName: sync.deviceName,
            tailscaleIP: CrossSync.detectTailscaleIP()
        )
        let pb = AppIdentity.pasteboard
        pb.clearContents()
        pb.setString(prompt, forType: .string)
        ClipboardWatcher.ownChangeCount = pb.changeCount
        SoundEngine.shared.playCopyText()
        copiedAIPromptKind = kind
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            if copiedAIPromptKind == kind { copiedAIPromptKind = nil }
        }
    }

    private func create(relay: String, mode: CreateMode) {
        creatingMode = mode
        sync.lastActionMessage = nil
        Task {
            let r = await sync.createGroup(relay: relay, adminToken: adminToken)
            creatingMode = nil
            adminToken = ""
            switch r {
            case .ok:
                break
            case .needsRelay:
                sync.lastActionMessage = RelayConfig.missingRelayNotice
                advancedRelayOpen = true
            case .adminRequired:
                sync.lastActionMessage = L10n.tr("该私有中继需要填写管理口令才能建组（已在下方展开「高级设置」）")
                advancedRelayOpen = true
            case .quota:
                break
            case .protocolMismatch:
                sync.lastActionMessage = L10n.tr("中继版本过旧（需要 Protocol v3），请升级 polaclip-relay")
            case .failed(let s):
                sync.lastActionMessage = L10n.fmt("建组失败：%@", String(describing: s))
            }
        }
    }

    // MARK: Join (member)

    private var joinSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            PolaSettingsSectionLabel(title: L10n.tr("加入附近局域网主机或粘贴链接"))
            PolaSettingsIsland(padding: 16, cornerRadius: 18) {
                if let sas = sync.joinerSAS {
                VStack(spacing: 8) {
                    Text(L10n.tr("请在组主机（主力设备）上输入下方 6 位校验码"))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Text(V3.formatSAS(sas))
                        .font(.system(size: 36, weight: .bold, design: .monospaced))
                        .kerning(3)
                        .foregroundStyle(Paper.accent)
                    Text(L10n.tr("核对一致后主机会自动放行，本机随即完成加密绑定。"))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                    Button(L10n.tr("取消配对")) { sync.cancelJoin() }
                }
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Paper.accent.opacity(0.08))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Paper.accent.opacity(0.32), lineWidth: 1)
                )
            } else if let s = sync.joinStatus {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text(s).font(.caption).foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(L10n.tr("附近局域网主机（同一 Wi-Fi）")).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    if lan.isBrowsing { ProgressView().controlSize(.mini) }
                }
                let hosts = lan.hosts.filter(\.pairOpen)
                if hosts.isEmpty {
                    Text(lan.isBrowsing
                         ? L10n.tr("正在发现附近已点开「添加新设备」的 PolaClip 主机…")
                         : L10n.tr("未在搜索附近主机"))
                        .font(.caption).foregroundStyle(.tertiary)
                } else {
                    ForEach(hosts) { host in
                        HStack(spacing: 8) {
                            Image(systemName: "desktopcomputer").foregroundStyle(Paper.accent)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(host.name).font(.callout.weight(.medium))
                                Text(L10n.tr("⚡ 局域网发现 · 配对窗口已开启")).font(.caption2).foregroundStyle(.secondary)
                            }
                            Spacer()
                            PolaCapsuleButton(
                                title: L10n.tr("加入"),
                                style: .primary,
                                disabled: sync.joinerSAS != nil || host.baseURLs.isEmpty
                            ) {
                                joinLan(host)
                            }
                        }
                        .padding(.vertical, 3)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.tr("万能加入框（8 位短码 / 自建地址#短码 / Tailscale 主机名 / 邀请链接）")).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    TextField("", text: $pasteCode, prompt: Text(L10n.tr("如 7K3M-9X2Q · relay.me.com#7K3M-9X2Q · macmini-m4 · 完整链接")))
                        .textFieldStyle(.roundedBorder)
                        .labelsHidden()
                        .onSubmit { joinRaw(pasteCode) }
                    PolaCapsuleButton(
                        title: L10n.tr("加入"),
                        style: .primary,
                        disabled: pasteCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ) {
                        joinRaw(pasteCode)
                    }
                    PolaCapsuleButton(title: L10n.tr("粘贴"), style: .secondary) {
                        importFromClipboard()
                    }
                }
                if let r = pasteResult {
                    Text(r)
                        .font(.caption)
                        .foregroundStyle(pasteIsError ? Color.orange : Color.secondary)
                }
            }
            }
        }
    }

    private func importFromClipboard() {
        let clip = AppIdentity.pasteboard.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if clip.isEmpty {
            pasteIsError = true
            pasteResult = L10n.tr("剪贴板里没有文字：请先在已入组设备点「添加新设备」获取 8 位短码或配对链接")
            return
        }
        pasteCode = clip
        joinRaw(clip)
    }

    private func joinLan(_ host: LanHost) {
        let alert = NSAlert()
        alert.messageText = L10n.fmt("加入「%@」的同步组？", String(describing: host.name))
        alert.informativeText = L10n.tr("主机名由局域网广播提供，未验证。确认后本机会显示 6 位校验码，请在该主机上输入它；只有输入正确才会加入。")
        let ok = alert.addButton(withTitle: L10n.tr("确认并配对"))
        let cancel = alert.addButton(withTitle: L10n.tr("取消"))
        ok.keyEquivalent = ""
        cancel.keyEquivalent = "\r"
        alert.window.sharingType = PolaSettings.shared.windowSharingType
        guard alert.runModal() == .alertFirstButtonReturn, let base = host.baseURLs.first else { return }
        sync.join(.lanHost(base: base, name: host.name))
    }

    private func joinRaw(_ rawInput: String) {
        let raw = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return }
        switch CrossSync.parseSmartJoin(raw, defaultRelay: sync.effectiveRelay) {
        case .legacy:
            pasteIsError = true
            pasteResult = PairingConfirmationSummary.legacyNotice
        case .invalid:
            pasteIsError = true
            pasteResult = L10n.tr("无法识别输入格式：可填 8 位短码（如 7K3M-9X2Q）、自建地址#短码、局域网/Tailscale 主机地址或 polaclip://v3/pair 链接")
        case .v3URI(let uriRaw):
            confirmAndJoinV3URI(uriRaw)
        case .shortCode(let relayBase, let code):
            pasteIsError = false
            pasteResult = L10n.fmt("正在向 %@ 兑换 8 位短码…", String(describing: relayHostLabel(relayBase)))
            Task {
                let res = await sync.resolvePairCode(base: relayBase, code: code)
                switch res {
                case .success(let uriRaw):
                    pasteResult = nil
                    confirmAndJoinV3URI(uriRaw)
                case .failure(let err):
                    pasteIsError = true
                    pasteResult = err.localizedDescription
                }
            }
        case .lanHost(let baseURL, let hostName):
            let alert = NSAlert()
            alert.messageText = L10n.fmt("直连「%@」加入同步组？", String(describing: hostName))
            alert.informativeText = L10n.fmt("将直接连接 %@（局域网 / Tailscale 内网直连，不经公网中继）。确认后本机会显示 6 位校验码，请在对方设备上输入并放行。", String(describing: baseURL))
            let ok = alert.addButton(withTitle: L10n.tr("连接并配对"))
            let cancel = alert.addButton(withTitle: L10n.tr("取消"))
            ok.keyEquivalent = ""
            cancel.keyEquivalent = "\r"
            alert.window.sharingType = PolaSettings.shared.windowSharingType
            guard alert.runModal() == .alertFirstButtonReturn else {
                pasteIsError = false
                pasteResult = L10n.tr("已取消")
                return
            }
            pasteCode = ""
            pasteIsError = false
            pasteResult = nil
            sync.join(.lanHost(base: baseURL, name: hostName))
        }
    }

    private func confirmAndJoinV3URI(_ raw: String) {
        guard case .v3(let uri) = CrossSync.checkPairingLink(raw) else {
            pasteIsError = true
            pasteResult = L10n.tr("兑换到的配对链接无效")
            return
        }
        guard let summary = PairingConfirmationSummary(raw: raw, alreadyConfigured: sync.isPaired),
              PairingConfirmation.confirm(summary) else {
            pasteIsError = false
            pasteResult = L10n.tr("已取消")
            return
        }
        pasteCode = ""
        pasteIsError = false
        pasteResult = nil
        sync.join(.uri(uri))
    }

    // MARK: Ephemeral Co-Work Session (🤝 临时互联)

    private var tempSessionSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            PolaSettingsSectionLabel(title: L10n.tr("临时互联（临时会话邀请）"))
            PolaSettingsIsland(padding: 16, cornerRadius: 18) {
                if tempSession.isActive {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 8) {
                        Circle().fill(Color.green).frame(width: 8, height: 8)
                        Text(tempSession.isHost ? L10n.tr("临时会话房间已开启") : L10n.tr("已加入临时会话房间"))
                            .font(.callout.weight(.semibold))
                        if let exp = tempSession.expiresAt {
                            TimelineView(.periodic(from: .now, by: 15)) { ctx in
                                let mins = max(1, Int(ceil(exp.timeIntervalSince(ctx.date) / 60)))
                                Text(L10n.fmt("剩余约 %@ 分钟", String(describing: mins)))
                                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                    .padding(.horizontal, 8).padding(.vertical, 2)
                                    .background(Capsule().fill(Color.green.opacity(0.14)))
                                    .foregroundStyle(.green)
                            }
                        }
                        Spacer()
                        Button(tempSession.isHost ? L10n.tr("结束房间") : L10n.tr("退出房间"), role: .destructive) {
                            Task { await tempSession.leaveOrClose() }
                        }
                    }

                    HStack(alignment: .top, spacing: 16) {
                        if !tempSession.inviteLink.isEmpty,
                           let qr = TempSessionPopover.qrImage(tempSession.inviteLink) {
                            Image(nsImage: qr)
                                .interpolation(.none)
                                .resizable()
                                .frame(width: 112, height: 112)
                                .padding(6)
                                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white))
                                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(0.10), lineWidth: 1))
                        }

                        VStack(alignment: .leading, spacing: 8) {
                            Text(L10n.tr("6 位临时邀请码"))
                                .font(.caption).foregroundStyle(.secondary)
                            HStack(spacing: 8) {
                                Text(TempCrypto.formatCode(tempSession.code))
                                    .font(.system(size: 24, weight: .bold, design: .monospaced))
                                    .textSelection(.enabled)
                                Button {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(TempCrypto.formatCode(tempSession.code), forType: .string)
                                    flashTempCopied(L10n.tr("已复制 6 位邀请码"))
                                } label: {
                                    Label(L10n.tr("复制邀请码"), systemImage: "doc.on.doc")
                                }
                                .controlSize(.small)
                            }

                            if !tempSession.inviteLink.isEmpty {
                                HStack(spacing: 8) {
                                    Button {
                                        NSPasteboard.general.clearContents()
                                        NSPasteboard.general.setString(tempSession.inviteLink, forType: .string)
                                        flashTempCopied(L10n.tr("已复制临时邀请链接"))
                                    } label: {
                                        Label(L10n.tr("复制邀请链接"), systemImage: "link")
                                    }
                                    .controlSize(.small)

                                    Button {
                                        sendCurrentClipboardToTempSession()
                                    } label: {
                                        Label(L10n.tr("发当前剪贴板"), systemImage: "paperplane")
                                    }
                                    .controlSize(.small)
                                }
                            }

                            if let note = tempCopiedNote {
                                Text(note)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.green)
                            } else if !tempSession.statusMessage.isEmpty {
                                Text(tempSession.statusMessage)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 0)
                    }

                    if !tempSession.members.isEmpty {
                        Divider()
                        VStack(alignment: .leading, spacing: 6) {
                            Text(L10n.fmt("当前房间成员（%@）", String(describing: tempSession.members.count)))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            ForEach(tempSession.members) { member in
                                HStack(spacing: 8) {
                                    Circle()
                                        .fill(member.online ? Color.green : Color.secondary.opacity(0.4))
                                        .frame(width: 7, height: 7)
                                    Text(member.name)
                                        .font(.callout)
                                    if member.isHost {
                                        Text(L10n.tr("房主"))
                                            .font(.caption2.weight(.semibold))
                                            .padding(.horizontal, 6).padding(.vertical, 1)
                                            .background(Capsule().fill(Paper.accent.opacity(0.14)))
                                            .foregroundStyle(Paper.accent)
                                    }
                                    Spacer()
                                    Text(member.platform)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }

                    PolaSettingsDivider()
                    PolaSettingsRow(
                        title: L10n.tr("双向自动互传（自动拦截密钥与密码）"),
                        subtitle: L10n.tr("纯内存端到端加密：不影响永久同步组，也不会同步「常用」「密钥」常驻库；到期或退出后立即清空。")
                    ) {
                        PolaMinimalSwitch(isOn: $tempSession.autoBidirectional)
                    }
                }
                .padding(.vertical, 4)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    Text(L10n.tr("无需退出或合并各自永久同步组，临时生成一个纯内存端到端加密会话房间，通过 6 位邀请码或二维码即可与同事 / 朋友跨设备互传文本与截图。"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 10) {
                        PolaSegmentedPillTabs(
                            selection: $tempTTL,
                            options: [1800, 7200],
                            title: { $0 == 1800 ? L10n.tr("30 分钟") : L10n.tr("2 小时") },
                            compact: true
                        )

                        PolaCapsuleButton(
                            title: tempSession.isConnecting ? L10n.tr("正在创建…") : L10n.tr("发起临时会话邀请"),
                            symbol: "person.2.wave.2.fill",
                            style: .primary,
                            disabled: tempSession.isConnecting
                        ) {
                            tempSession.createSession(ttlSeconds: tempTTL)
                        }

                        Spacer()
                    }

                    Divider()

                    HStack(spacing: 8) {
                        TextField("", text: $tempJoinInput, prompt: Text(L10n.tr("输入 6 位临时邀请码（如 K7P-4M9）或粘贴 polaclip://temp 链接")))
                            .textFieldStyle(.plain)
                            .font(.system(size: 13, design: .monospaced))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(Color(nsColor: .textBackgroundColor))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
                            )

                        Button(L10n.tr("粘贴")) {
                            if let str = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines), !str.isEmpty {
                                tempJoinInput = str
                            }
                        }

                        Button(L10n.tr("加入")) {
                            joinTempSessionSmart(tempJoinInput)
                        }
                        .disabled(tempJoinInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || tempSession.isConnecting)
                    }

                    if let err = tempSession.lastError {
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
                .padding(.vertical, 4)
            }
            }
        }
    }

    private func joinTempSessionSmart(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if TempCrypto.parseInviteLink(trimmed) != nil || trimmed.lowercased().hasPrefix("polaclip://temp") {
            tempSession.joinByLink(trimmed)
        } else {
            tempSession.joinByCode(trimmed)
        }
    }

    private func sendCurrentClipboardToTempSession() {
        if let text = NSPasteboard.general.string(forType: .string), !text.isEmpty {
            tempSession.sendText(text, manual: true)
            flashTempCopied(L10n.tr("已发送当前文本到临时房间"))
        } else if let img = NSImage(pasteboard: .general),
                  let tiff = img.tiffRepresentation,
                  let rep = NSBitmapImageRep(data: tiff),
                  let png = rep.representation(using: .png, properties: [:]) {
            tempSession.sendImage(png, mime: "image/png", manual: true)
            flashTempCopied(L10n.tr("已发送当前图片到临时房间"))
        } else {
            flashTempCopied(L10n.tr("当前剪贴板没有可发送的文本或图片"))
        }
    }

    private func flashTempCopied(_ message: String) {
        tempCopiedNote = message
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.2))
            if tempCopiedNote == message { tempCopiedNote = nil }
        }
    }

    // MARK: Owner: add device (2-step guided wizard)

    private var addDeviceSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            PolaSettingsSectionLabel(title: L10n.tr("绑定新设备"))
            PolaSettingsIsland(padding: 16, cornerRadius: 18) {
                let w = sync.pairingWindow
            // Always surface the allow/deny confirmation card at the very top whenever SAS matched,
            // so buttons can never vanish even if the countdown ticks or the user scrolls.
            if let c = w.sasConfirm {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.shield.fill").foregroundStyle(.green)
                        Text(L10n.fmt("校验码一致：是否允许「%@」加入同步组？", String(describing: c.deviceName)))
                            .font(.callout.weight(.semibold))
                    }
                    Text(L10n.tr("仅当新设备上显示的 6 位数字与本机完全一致时才允许（倒计时已暂停等待你确认）。"))
                        .font(.caption).foregroundStyle(.secondary)
                    HStack(spacing: 10) {
                        PolaCapsuleButton(
                            title: L10n.fmt("允许「%@」加入", String(describing: c.deviceName)),
                            symbol: "checkmark.circle.fill",
                            style: .primary
                        ) {
                            Task { await sync.confirmSASMatch(true) }
                        }
                        .keyboardShortcut(.defaultAction)

                        PolaCapsuleButton(title: L10n.tr("拒绝"), style: .destructive) {
                            Task { await sync.confirmSASMatch(false) }
                        }
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.green.opacity(0.10)))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.green.opacity(0.38), lineWidth: 1))
            } else if w.open, let exp = w.expiresAt {
                VStack(alignment: .leading, spacing: 12) {
                    // Window live header + countdown
                    HStack(spacing: 8) {
                        Circle().fill(Paper.accent).frame(width: 8, height: 8)
                        Text(L10n.tr("配对窗口已开启")).font(.callout.weight(.semibold))
                        TimelineView(.periodic(from: .now, by: 1)) { ctx in
                            let left = max(0, Int(exp.timeIntervalSince(ctx.date)))
                            Text(L10n.fmt("剩余 %@ 秒", String(describing: left)))
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .padding(.horizontal, 8).padding(.vertical, 2)
                                .background(Capsule().fill(Paper.accent.opacity(0.14)))
                                .foregroundStyle(Paper.accent)
                        }
                        Spacer()
                        Button(L10n.tr("关闭窗口")) { sync.closePairingWindow() }
                    }

                    // Step 1: QR + Link + LAN discovery hint
                    VStack(alignment: .leading, spacing: 8) {
                        StepLabel(number: "1", title: L10n.tr("在新设备上发起加入（同网电脑直接点附近主机，手机扫二维码）"))
                        if !w.inviteURI.isEmpty {
                            PairingCard(sync: sync)
                        } else {
                            Text(L10n.tr("同一 Wi-Fi 下的 Mac 可直接在「加入附近局域网主机」列表中点击本机，无需复制链接。"))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }

                    Divider()

                    // Step 2: Enter 6-digit SAS shown on the new device
                    VStack(alignment: .leading, spacing: 8) {
                        StepLabel(number: "2", title: L10n.tr("输入新设备上显示的 6 位校验码完成绑定"))
                        if !w.pending.isEmpty {
                            HStack(spacing: 6) {
                                Image(systemName: "person.badge.clock.fill").foregroundStyle(Paper.accent)
                                Text(L10n.tr("等待核对：") + w.pending.joined(separator: "、"))
                                    .font(.caption.weight(.semibold))
                            }
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Paper.accent.opacity(0.12)))
                        }
                        HStack(spacing: 8) {
                            TextField("", text: $sasInput, prompt: Text(L10n.tr("输入 6 位数字，如 482 916")))
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 15, weight: .semibold, design: .monospaced))
                                .labelsHidden()
                                .focused($sasFocused)
                                .onChange(of: sasInput) { _, v in
                                    let clean = Self.sanitizeSAS(v)
                                    if clean != v { sasInput = clean }
                                }
                                .onSubmit { submitSAS() }
                            PolaCapsuleButton(
                                title: L10n.tr("核对校验码"),
                                style: .primary,
                                disabled: V3.normalizeSAS(sasInput) == nil
                            ) {
                                submitSAS()
                            }
                            Text(L10n.fmt("剩余 %@ 次", String(describing: w.remainingAttempts)))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if let m = w.message {
                        Text(m).font(.caption).foregroundStyle(.orange)
                    }
                }
                .padding(.vertical, 4)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    Text(L10n.tr("点下方按钮打开 2 分钟配对窗口：同一 Wi-Fi 下的电脑可直接自动发现本机免复制链接，手机扫码即可；核对新设备的 6 位校验码即加密入组。"))
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 12) {
                        PolaCapsuleButton(
                            title: L10n.tr("添加新设备"),
                            symbol: "plus.circle.fill",
                            style: .primary
                        ) {
                            Task {
                                await sync.openPairingWindow()
                                if sync.pairingWindow.open { reveal.reveal() }
                            }
                        }

                        Spacer()

                        if sync.isOwner {
                            PolaCapsuleButton(title: L10n.tr("解散同步组"), style: .destructive) {
                                confirmLeave = true
                            }
                        }
                    }
                    if let m = w.message {
                        Text(m).font(.caption).foregroundStyle(.orange)
                    }
                }
                .padding(.vertical, 2)
            }
            }
        }
    }

    /// Digits only, ≤ 6, grouped "482 916" — pasted "482-916" / "482,916"
    /// cleans up the same way; `V3.normalizeSAS` strips the display space.
    static func sanitizeSAS(_ raw: String) -> String {
        let d = String(raw.filter { $0.isASCII && $0.isNumber }.prefix(6))
        return d.count > 3 ? "\(d.prefix(3)) \(d.dropFirst(3))" : d
    }

    private func submitSAS() {
        let input = sasInput
        sasInput = ""
        Task { await sync.enterSAS(input) }
    }

    // MARK: Member summary

    private var memberSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            PolaSettingsSectionLabel(title: L10n.tr("已加入同步组"))
            PolaSettingsIsland(padding: 16, cornerRadius: 18) {
                if let g = sync.group {
                    HStack(spacing: 10) {
                        Image(systemName: "checkmark.shield.fill")
                            .font(.system(size: 20))
                            .foregroundStyle(Paper.accent)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L10n.fmt("组主机：%@", String(describing: g.name(of: g.ownerDeviceID) ?? L10n.tr("主设备")))).font(.callout.weight(.semibold))
                            Text(L10n.fmt("端到端加密密钥轮次 epoch %@ · 名册 v%@", String(describing: g.epoch), String(describing: g.rosterRev)))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(role: .destructive) { confirmLeave = true } label: { Text(L10n.tr("退出同步组")) }
                            .controlSize(.regular)
                    }
                    .padding(.vertical, 2)
                    Text(g.relay.isEmpty
                         ? L10n.fmt("纯局域网组需在组主机（%@）上点击「添加新设备」。", String(describing: g.name(of: g.ownerDeviceID) ?? L10n.tr("主设备")))
                         : L10n.tr("已开启成员邀请权：即使组主机离线，本机也可直接点击下方「添加新设备」邀请你的其他电脑或手机。"))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: Devices

    private var devicesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                PolaSettingsSectionLabel(title: L10n.fmt("组内设备（%@）", String(describing: sync.group?.roster.count ?? 0)))
                if settings.isUpdateBadgeUnread(SettingsCatalog.BadgeID.lanLightningStatus) {
                    SettingsNewBadge(
                        label: L10n.tr("新"),
                        note: L10n.tr("局域网直连设备显示绿色闪电 ⚡，E2EE 为绿点，异常为黄点，离线为灰点"),
                        onAcknowledge: { settings.markUpdateBadgeSeen(SettingsCatalog.BadgeID.lanLightningStatus) }
                    )
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                settings.markUpdateBadgeSeen(SettingsCatalog.BadgeID.lanLightningStatus)
            }

            PolaSettingsIsland(padding: 16, cornerRadius: 18) {
                if let g = sync.group {
                    let selfHasLan = sync.otherDevices.contains(where: \.isLanDirect) || sync.lastRoute == .lanDirect || g.relay.isEmpty
                    ForEach(Array(g.roster.enumerated()), id: \.element.deviceID) { idx, r in
                        if idx > 0 {
                            PolaSettingsDivider()
                        }
                        let online = sync.onlineDevices.first { $0.deviceID == r.deviceID }
                        let isSelf = r.deviceID == g.deviceID
                        let isOnline = online != nil || isSelf
                        let isIncompat = sync.incompatiblePinSyncPeers.contains(r.deviceID)
                        let isReportedLeft = g.isOwner && sync.relayReportedLeft.contains(r.deviceID)
                        let hasWarning = isIncompat || isReportedLeft
                        let isLan = isSelf ? selfHasLan : (online?.isLanDirect == true)
                        HStack(spacing: 8) {
                            Group {
                                if hasWarning {
                                    Circle()
                                        .fill(Color.orange)
                                        .frame(width: 7.5, height: 7.5)
                                        .help(isReportedLeft ? L10n.tr("中继报告已退出") : L10n.tr("对方版本过旧，常驻条目未同步"))
                                } else if !isOnline {
                                    Circle()
                                        .fill(Color.secondary.opacity(0.35))
                                        .frame(width: 7, height: 7)
                                        .help(L10n.tr("离线"))
                                } else if isLan {
                                    Image(systemName: "bolt.fill")
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundStyle(Color.green)
                                        .help(L10n.tr("局域网高速直连"))
                                } else {
                                    Circle()
                                        .fill(Color.green)
                                        .frame(width: 7, height: 7)
                                        .help(L10n.tr("端到端加密在线"))
                                }
                            }
                            .frame(width: 11)
                            Image(systemName: platformSymbol(r.platform))
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
                                .frame(width: 16)
                            Text(r.name).font(.callout.weight(isSelf ? .semibold : .regular))
                            if let alias = settings.deviceAliases[r.deviceID]?.trimmingCharacters(in: .whitespacesAndNewlines),
                               !alias.isEmpty, alias != r.name {
                                Text("(\(alias))")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                            }
                            if r.role == "owner" {
                                SyncBadge(icon: "crown.fill", text: L10n.tr("组主机 · Hub"), tint: Paper.accent)
                            }
                            if isSelf {
                                SyncBadge(icon: nil, text: L10n.tr("本机"), tint: .secondary)
                            }
                            if sync.incompatiblePinSyncPeers.contains(r.deviceID) {
                                SyncBadge(icon: nil, text: L10n.tr("对方版本过旧，常驻条目未同步"), tint: .orange)
                            }
                            if isLan {
                                SyncBadge(icon: "bolt.fill", text: L10n.tr("局域网"), tint: .green)
                            }
                            Spacer()
                            if g.isOwner && sync.relayReportedLeft.contains(r.deviceID) {
                                SyncBadge(icon: nil, text: L10n.tr("中继报告已退出"), tint: .orange)
                                Button(L10n.tr("移除")) { Task { await sync.kick(deviceID: r.deviceID) } }
                            } else if g.isOwner && r.role != "owner" {
                                Button(L10n.tr("断开")) {
                                    confirmKick = CrossSync.RemoteDevice(deviceID: r.deviceID, name: r.name, platform: r.platform)
                                }
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
    }

    private func platformSymbol(_ platform: String) -> String {
        switch platform.lowercased() {
        case "macos": return "laptopcomputer"
        case "windows": return "pc"
        case "ios": return "iphone"
        case "android": return "smartphone"
        default: return "desktopcomputer"
        }
    }

    // MARK: Advanced relay (collapsed by default)

    private var advancedRelaySection: some View {
        PolaSettingsIsland(padding: 16, cornerRadius: 18) {
            VStack(alignment: .leading, spacing: 0) {
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) { advancedRelayOpen.toggle() }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .rotationEffect(.degrees(advancedRelayOpen ? 90 : 0))
                            .frame(width: 12)
                        Text(L10n.tr("高级设置 · 中继服务器与自建私有中继"))
                            .foregroundStyle(.primary)
                        Spacer()
                        Text(activeRelayURL.isEmpty ? L10n.tr("纯局域网") : relayHostLabel(activeRelayURL))
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if advancedRelayOpen {
                    VStack(alignment: .leading, spacing: 10) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(L10n.tr("中继服务器地址")).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                            HStack(spacing: 8) {
                                TextField("", text: $sync.relayURL, prompt: Text(L10n.fmt("留空即使用默认：%@", String(describing: RelayConfig.defaultRelayURL))))
                                    .textFieldStyle(.plain)
                                    .font(.system(size: 12.5))
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 5.5)
                                    .background(
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .fill(Color(nsColor: .textBackgroundColor))
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
                                    )
                                    .labelsHidden()
                                if !customRelayTrimmed.isEmpty {
                                    Button(L10n.tr("恢复默认")) { sync.relayURL = "" }
                                        .controlSize(.regular)
                                }
                            }
                            HStack(spacing: 8) {
                                PolaCapsuleButton(
                                    title: copiedAIPromptKind == .vpsRelay ? L10n.tr("已复制 VPS Prompt ✓") : L10n.tr("复制给 AI 部署 VPS (EN)"),
                                    symbol: copiedAIPromptKind == .vpsRelay ? "checkmark" : "sparkles",
                                    style: .secondary
                                ) {
                                    copyAIPrompt(.vpsRelay)
                                }

                                PolaCapsuleButton(
                                    title: copiedAIPromptKind == .tailscaleDirect ? L10n.tr("已复制 Tailscale Prompt ✓") : L10n.tr("复制给 AI 配 Tailscale (EN)"),
                                    symbol: copiedAIPromptKind == .tailscaleDirect ? "checkmark" : "network",
                                    style: .secondary
                                ) {
                                    copyAIPrompt(.tailscaleDirect)
                                }
                                Spacer()
                            }
                            .padding(.top, 2)
                        }

                        if !sync.isPaired {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(L10n.tr("私有中继管理口令（仅自建 -profile private 需要）"))
                                    .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                                SecureField("", text: $adminToken, prompt: Text(L10n.tr("使用默认公共中继请留空")))
                                    .textFieldStyle(.plain)
                                    .font(.system(size: 12.5))
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 5.5)
                                    .background(
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .fill(Color(nsColor: .textBackgroundColor))
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
                                    )
                                    .labelsHidden()
                            }
                        }

                        if let g = sync.group {
                            Text(g.relay.isEmpty ? L10n.tr("当前为纯局域网 Hub 组（不使用公网中继）") : L10n.fmt("当前组绑定中继：%@ · %@", String(describing: g.relay), String(describing: sync.relayStatusLine)))
                                .font(.caption).foregroundStyle(.secondary)
                        } else if let l = sync.relayLimits {
                            Text(L10n.fmt("已探测中继：%@ · %@ 档（文本 ≤ %@ · 图片 ≤ %@）", String(describing: sync.effectiveRelay), String(describing: l.profile), String(describing: CrossSync.formatSize(l.maxText)), String(describing: CrossSync.formatSize(l.maxImage))))
                                .font(.caption).foregroundStyle(.secondary)
                        } else if sync.effectiveRelay.isEmpty {
                            Text(RelayConfig.missingRelayNotice).font(.caption).foregroundStyle(.orange)
                        }
                    }
                    .padding(.top, 10)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
        }
    }
}

/// Compact capsule badge for E2EE / LAN Hub / relay host / device roles.
private struct SyncBadge: View {
    let icon: String?
    let text: String
    let tint: Color

    var body: some View {
        HStack(spacing: 4) {
            if let icon {
                Image(systemName: icon).font(.system(size: 9.5, weight: .semibold))
            }
            Text(text).font(.system(size: 10.5, weight: .medium))
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(Capsule().fill(tint.opacity(0.13)))
        .foregroundStyle(tint)
    }
}

/// Numbered step header inside the 2-step pairing wizard.
private struct StepLabel: View {
    let number: String
    let title: String

    var body: some View {
        HStack(spacing: 6) {
            Text(number)
                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                .frame(width: 18, height: 18)
                .background(Circle().fill(Paper.accent))
                .foregroundStyle(.white)
            Text(title)
                .font(.caption.weight(.semibold))
        }
    }
}

/// Polaroid-framed invite QR + copyable link while the 「添加新设备」 window is open (§8).
struct PairingCard: View {
    @ObservedObject var sync: CrossSync
    @ObservedObject private var reveal = PairingRevealState.shared

    var body: some View {
        let uri = sync.pairingWindow.inviteURI
        if uri.isEmpty {
            Text(sync.isOwner ? L10n.tr("在设置 → 跨设备同步中点「添加新设备」后显示二维码") : L10n.tr("在组主机上打开「添加新设备」，然后扫描它显示的二维码"))
                .font(.caption).foregroundStyle(.secondary)
        } else {
            HStack(alignment: .top, spacing: 14) {
                // Polaroid paper card framing the QR code
                VStack(spacing: 7) {
                    if reveal.isRevealed, let qr = CrossSync.makeQRCode(for: uri, size: 156) {
                        Image(nsImage: qr)
                            .interpolation(.none)
                            .resizable()
                            .frame(width: 156, height: 156)
                            .clipShape(RoundedRectangle(cornerRadius: 2))
                    } else {
                        ZStack {
                            RoundedRectangle(cornerRadius: 2)
                                .fill(Color.black.opacity(0.08))
                                .frame(width: 156, height: 156)
                            VStack(spacing: 6) {
                                Image(systemName: "eye.slash")
                                    .font(.system(size: 22))
                                    .foregroundStyle(Paper.inkLight.opacity(0.55))
                                Text(L10n.tr("已遮挡保护"))
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(Paper.inkLight.opacity(0.65))
                            }
                        }
                    }
                    HStack {
                        Text("POLACLIP · V3")
                            .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Paper.inkLight.opacity(0.55))
                        Spacer()
                        Capsule()
                            .fill(Paper.accent)
                            .frame(width: 16, height: 2.5)
                    }
                    .frame(width: 156)
                }
                .padding(.top, 8)
                .padding(.horizontal, 8)
                .padding(.bottom, 10)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Paper.light)
                        .shadow(color: .black.opacity(0.22), radius: 6, y: 2)
                )

                VStack(alignment: .leading, spacing: 8) {
                    let shortDisplay = sync.pairingWindow.shareCodeDisplay
                    if !shortDisplay.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(L10n.tr("另一台电脑直接输入短码（免复制长链接）"))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            HStack(spacing: 8) {
                                Text(reveal.isRevealed ? shortDisplay : "••••-••••")
                                    .font(.system(size: 18, weight: .bold, design: .monospaced))
                                    .kerning(1.2)
                                    .foregroundStyle(Paper.accent)
                                    .textSelection(.enabled)
                                Button {
                                    CrossSync.copySensitivePairing(shortDisplay)
                                } label: {
                                    Label(L10n.tr("复制短码"), systemImage: "doc.on.doc")
                                }
                            }
                        }
                        .padding(.horizontal, 10).padding(.vertical, 7)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Paper.accent.opacity(0.08)))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Paper.accent.opacity(0.28), lineWidth: 0.8))
                    }
                    Text(L10n.tr("手机扫左侧二维码 · 同 Wi-Fi 电脑点附近主机"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if reveal.isRevealed {
                        Text(uri)
                            .font(.system(size: 9.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .textSelection(.disabled)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.05)))
                    } else {
                        Text(PairingRevealState.maskedPayload)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    HStack(spacing: 8) {
                        Button {
                            CrossSync.copySensitivePairing(uri)
                        } label: {
                            Label(L10n.tr("复制完整链接（60s 清除）"), systemImage: "link")
                        }
                        PairingRevealButton(reveal: reveal)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 4)
        }
    }
}

// MARK: Pinboard & Privacy

struct PinboardTab: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var settings: PolaSettings
    @ObservedObject var sync: CrossSync

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                PolaSettingsPageHeader(
                    title: L10n.tr("钉板"),
                    subtitle: L10n.tr("管理常驻分组、密钥收藏、跨端同步与加密备份")
                )
                PinboardSettingsSection(pinboard: .shared, settings: settings, sync: sync)
            }
            .padding(.horizontal, 32)
            .padding(.top, 38)
            .padding(.bottom, 28)
        }
        .background(SettingsCanvasPalette.canvas(scheme))
        .id(settings.accentTheme)
    }
}

struct PrivacyTab: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var settings: PolaSettings
    @ObservedObject var sync: CrossSync
    @State private var newApp = ""
    @State private var appDropTargeted = false

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            privacyContent
        }
        .background(SettingsCanvasPalette.canvas(scheme))
    }

    var privacyContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            PolaSettingsPageHeader(
                title: L10n.tr("隐私与安全"),
                subtitle: L10n.tr("密码自动遮挡、录屏防窥保护与到达提醒方式")
            )
            SettingsUpdateBanner(tab: .privacy, settings: settings)

            // Island 1: Core Privacy & Secret Shield
            PolaSettingsSectionLabel(title: L10n.tr("密码与防窥保护"))
            PolaSettingsIsland(padding: 16, cornerRadius: 18) {
                SecretShieldMiniPreview(settings: settings)

                PolaSettingsRow(title: L10n.tr("自动遮挡密码与密钥"), subtitle: L10n.tr("自动识别密码、API Key 与私钥，默认打码显示")) {
                    PolaMinimalSwitch(isOn: $settings.maskSecrets)
                }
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
                    Text(L10n.tr("按住 ⌥ 显影密文；选择「永久」后再次按住 ⌥ 可手动隐藏，关闭抽屉时始终恢复封存。"))
                        .font(.system(size: 11))
                        .foregroundStyle(SettingsCanvasPalette.muted(scheme))
                }
                PolaSettingsDivider()
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2.5) {
                        HStack(spacing: 6) {
                            Text(L10n.tr("防投屏隐身"))
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(SettingsCanvasPalette.ink(scheme))
                            if settings.isUpdateBadgeUnread(SettingsCatalog.BadgeID.onboardCaptureGuard) {
                                SettingsNewBadge(
                                    label: L10n.tr("必看"),
                                    note: L10n.tr("会议共享屏幕时保护隐私；用 UU 远程 / ToDesk 等远控请关闭"),
                                    onAcknowledge: { settings.markUpdateBadgeSeen(SettingsCatalog.BadgeID.onboardCaptureGuard) }
                                )
                            }
                        }
                        Text(L10n.tr("在录屏、投屏与远程桌面中隐藏窗口，可在顶部菜单栏一键开关（远控时请关闭）。"))
                            .font(.system(size: 11))
                            .foregroundStyle(SettingsCanvasPalette.muted(scheme))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    PolaMinimalSwitch(isOn: Binding(
                        get: { settings.hideFromScreenCapture },
                        set: {
                            settings.hideFromScreenCapture = $0
                            settings.markUpdateBadgeSeen(SettingsCatalog.BadgeID.onboardCaptureGuard)
                        }
                    ))
                }
                .contentShape(Rectangle())
                .simultaneousGesture(TapGesture().onEnded {
                    settings.markUpdateBadgeSeen(SettingsCatalog.BadgeID.onboardCaptureGuard)
                })
                PolaSettingsDivider()
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2.5) {
                        HStack(spacing: 6) {
                            Text(L10n.tr("同步密码与密钥到其他设备"))
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(SettingsCanvasPalette.ink(scheme))
                            if settings.isUpdateBadgeUnread(SettingsCatalog.BadgeID.onboardSyncSecrets) {
                                SettingsNewBadge(
                                    label: L10n.tr("必看"),
                                    note: L10n.tr("密钥默认仅留本机避光保护，按需开启跨设备同步"),
                                    onAcknowledge: { settings.markUpdateBadgeSeen(SettingsCatalog.BadgeID.onboardSyncSecrets) }
                                )
                            }
                        }
                        Text(L10n.tr("默认关闭：密码与密钥仅留本机，避免误同步到其他终端"))
                            .font(.system(size: 11))
                            .foregroundStyle(SettingsCanvasPalette.muted(scheme))
                    }
                    Spacer(minLength: 8)
                    PolaMinimalSwitch(isOn: Binding(
                        get: { settings.syncSecrets },
                        set: {
                            settings.syncSecrets = $0
                            settings.markUpdateBadgeSeen(SettingsCatalog.BadgeID.onboardSyncSecrets)
                        }
                    ))
                }
                .contentShape(Rectangle())
                .simultaneousGesture(TapGesture().onEnded {
                    settings.markUpdateBadgeSeen(SettingsCatalog.BadgeID.onboardSyncSecrets)
                })
                PolaSettingsDivider()
                PolaSettingsRow(
                    title: L10n.tr("同步常驻「密钥」分组"),
                    subtitle: L10n.tr("同步「密钥」标签内收藏的密码底片，需发送与接收端均开启（与「钉板」页联动）")
                ) {
                    PolaMinimalSwitch(isOn: $settings.pinSyncSecrets)
                }
                if settings.advancedSettingsMode {
                    PolaSettingsDivider()
                    PolaSettingsRow(title: L10n.tr("链接卡片显示网站图标")) {
                        PolaMinimalSwitch(isOn: $settings.loadFavicons)
                    }
                }
            }

            // Island 2: Arrival feedback
            PolaSettingsSectionLabel(title: L10n.tr("到达提示"))
            PolaSettingsIsland(padding: 16, cornerRadius: 18) {
                FeedbackModePicker(settings: settings)
                if settings.advancedSettingsMode {
                    if settings.syncFeedbackMode == .capsule {
                        PolaSettingsDivider()
                        PolaSettingsRow(title: L10n.tr("提示胶囊中显示明文验证码")) {
                            PolaMinimalSwitch(isOn: $settings.showPlaintextOTPInToast)
                        }
                    }
                    if settings.syncFeedbackMode != .silent {
                        PolaSettingsDivider()
                        PolaSettingsRow(title: L10n.tr("本机复制文字时提示")) {
                            PolaMinimalSwitch(isOn: $settings.flashOnLocalText)
                        }
                        PolaSettingsDivider()
                        PolaSettingsRow(title: L10n.tr("本机截图或复制图片时提示")) {
                            PolaMinimalSwitch(isOn: $settings.flashOnLocalImage)
                        }
                        PolaSettingsDivider()
                        PolaSettingsRow(title: L10n.tr("远端内容到达时提示")) {
                            PolaMinimalSwitch(isOn: $settings.flashOnRemoteArrival)
                        }
                        PolaSettingsDivider()
                        PolaSettingsRow(title: L10n.tr("提示显示在")) {
                            PolaSelectMenu(selection: $settings.feedbackScreenScope,
                                           options: FeedbackScreenScope.allCases,
                                           label: L10n.tr("提示显示在"),
                                           title: \.label,
                                           minWidth: 220)
                        }
                    }
                }
            }

            if settings.advancedSettingsMode {
                // Island 3: Excluded Apps
                HStack {
                    PolaSettingsSectionLabel(title: L10n.tr("不记录这些 App"))
                    Spacer()
                    Text(L10n.tr("支持直接把 .app 拖入下方卡片"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(SettingsCanvasPalette.muted(scheme))
                        .padding(.top, 4)
                }
                PolaSettingsIsland(padding: 16, cornerRadius: 18) {
                    ForEach(settings.excludedApps, id: \.self) { bid in
                        let info = ExcludedAppInfo.resolve(bundleID: bid)
                        HStack(spacing: 10) {
                            if let icon = info.icon {
                                Image(nsImage: icon)
                                    .resizable()
                                    .interpolation(.high)
                                    .frame(width: 24, height: 24)
                            } else {
                                Image(systemName: "app.dashed")
                                    .font(.system(size: 16))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 24, height: 24)
                            }
                            VStack(alignment: .leading, spacing: 1) {
                                Text(info.name)
                                    .font(.callout.weight(.medium))
                                Text(bid)
                                    .font(.system(.caption2, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button(role: .destructive) { settings.excludedApps.removeAll { $0 == bid } } label: { Image(systemName: "minus.circle") }
                                .buttonStyle(.borderless)
                                .help(L10n.tr("移出排除列表"))
                        }
                    }
                    HStack(spacing: 8) {
                        Button {
                            pickExcludedApp()
                        } label: {
                            Label(L10n.tr("选择 App…"), systemImage: "plus.app")
                        }
                        .controlSize(.regular)

                        TextField("", text: $newApp, prompt: Text(L10n.tr("或拖入 .app / 手填 Bundle ID")))
                            .textFieldStyle(.plain)
                            .font(.system(size: 12.5))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(SettingsCanvasPalette.subtleSurface(scheme))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(SettingsCanvasPalette.hairline(scheme), lineWidth: 0.9)
                            )
                            .labelsHidden()
                        Button(L10n.tr("添加")) {
                            let t = newApp.trimmingCharacters(in: .whitespaces)
                            if !t.isEmpty && !settings.excludedApps.contains(t) { settings.excludedApps.append(t) }
                            newApp = ""
                        }
                        .disabled(newApp.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                .onDrop(of: [.fileURL], isTargeted: $appDropTargeted) { providers in
                    handleExcludedAppDrop(providers)
                }
                .overlay {
                    if appDropTargeted {
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .strokeBorder(Paper.accent, style: StrokeStyle(lineWidth: 2, dash: [5, 4]))
                            .allowsHitTesting(false)
                    }
                }

                // Island 4: Paired devices aliases/blocking
                PolaSettingsSectionLabel(title: L10n.tr("已配对设备"))
                PolaSettingsIsland(padding: 16, cornerRadius: 18) {
                    Text(DeviceGroupRow.subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(SettingsCanvasPalette.muted(scheme))
                    if sync.otherDevices.isEmpty && settings.blockedDevices.isEmpty {
                        Text(L10n.tr("连接同步后，这里会列出其他设备。"))
                            .font(.system(size: 12))
                            .foregroundStyle(SettingsCanvasPalette.muted(scheme))
                    }
                    ForEach(sync.otherDevices) { dev in
                        DeviceGroupRow(settings: settings, key: dev.id, name: dev.name, platform: dev.sourcePlatform)
                    }
                    ForEach(settings.blockedDevices.filter { key in !sync.otherDevices.contains { $0.id == key } }, id: \.self) { key in
                        HStack {
                            Text(key).font(.system(.caption, design: .monospaced))
                            Spacer()
                            Button(L10n.tr("解除屏蔽")) { settings.blockedDevices.removeAll { $0 == key } }
                        }
                    }
                }
            } else {
                PolaSettingsIsland(padding: 14, cornerRadius: 16) {
                    ExpandAdvancedSectionCard(summary: L10n.tr("3 项独立轻闪开关、明文验证码提示、Favicon、忽略 App 列表、设备别名与屏蔽"), settings: settings)
                }
            }
        }
        .padding(.horizontal, 32)
        .padding(.top, 38)
        .padding(.bottom, 28)
    }

    private func pickExcludedApp() {
        let panel = NSOpenPanel()
        panel.title = L10n.tr("选择不记录剪贴板的 App")
        panel.prompt = L10n.tr("添加到排除列表")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            if let bid = Bundle(url: url)?.bundleIdentifier, !bid.isEmpty, !settings.excludedApps.contains(bid) {
                settings.excludedApps.append(bid)
            }
        }
    }

    private func handleExcludedAppDrop(_ providers: [NSItemProvider]) -> Bool {
        var accepted = false
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            accepted = true
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                let url: URL?
                if let data = item as? Data {
                    url = URL(dataRepresentation: data, relativeTo: nil)
                } else if let direct = item as? URL {
                    url = direct
                } else {
                    url = nil
                }
                guard let appURL = url, let bid = Bundle(url: appURL)?.bundleIdentifier, !bid.isEmpty else { return }
                DispatchQueue.main.async {
                    if !settings.excludedApps.contains(bid) {
                        settings.excludedApps.append(bid)
                    }
                }
            }
        }
        return accepted
    }
}

/// Resolves a macOS Bundle ID into its real localized App display name and icon.
enum ExcludedAppInfo {
    private static let fallbackNames: [String: String] = [
        "com.agilebits.onepassword7": "1Password 7",
        "com.1password.1password": "1Password",
        "com.apple.keychainaccess": L10n.tr("钥匙串访问"),
        "com.bitwarden.desktop": "Bitwarden",
        "org.keepassxc.keepassxc": "KeePassXC",
        "com.dashlane.Dashlane": "Dashlane",
        "com.apple.Passwords": L10n.tr("密码"),
    ]

    static func resolve(bundleID: String) -> (name: String, icon: NSImage?) {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            let icon = NSWorkspace.shared.icon(forFile: url.path)
            let bundle = Bundle(url: url)
            let display = (bundle?.localizedInfoDictionary?["CFBundleDisplayName"] as? String)
                ?? (bundle?.infoDictionary?["CFBundleDisplayName"] as? String)
                ?? (bundle?.localizedInfoDictionary?["CFBundleName"] as? String)
                ?? FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
            return (display.isEmpty ? bundleID : display, icon)
        }
        return (fallbackNames[bundleID] ?? bundleID, nil)
    }
}

struct DeviceGroupRow: View {
    @ObservedObject var settings: PolaSettings
    let key: String
    let name: String
    let platform: SourcePlatform

    static var subtitle: String { L10n.tr("为配对设备设置友好显示名（如把型号改为 Fold 8），或单独关闭接收某台设备的剪贴板。") }
    static let aliasFieldWidth: CGFloat = 130

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: platform.symbol).foregroundStyle(platform.sprocketColor)
                .frame(width: 18)
            Text(name)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(name)
            Spacer(minLength: 8)
            TextField("", text: Binding(
                get: { settings.deviceAliases[key] ?? "" },
                set: { v in
                    let t = v.trimmingCharacters(in: .whitespaces)
                    settings.deviceAliases[key] = t.isEmpty ? nil : v
                }), prompt: Text(L10n.tr("备注名（可选）")))
                .textFieldStyle(.roundedBorder)
                .labelsHidden()
                .frame(width: Self.aliasFieldWidth)
            Text(L10n.tr("接收")).font(.callout).foregroundStyle(.secondary)
            PolaMinimalSwitch(isOn: Binding(
                get: { !settings.blockedDevices.contains(key) },
                set: { on in
                    if on { settings.blockedDevices.removeAll { $0 == key } } else if !settings.blockedDevices.contains(key) { settings.blockedDevices.append(key) }
                }))
        }
    }
}

/// 顶边微光呼吸 / 微光 + 脱敏文字胶囊 / 完全静音, shared by General and Privacy.
struct FeedbackModePicker: View {
    @ObservedObject var settings: PolaSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.tr("新内容到达提示"))
                .font(.system(size: 13, weight: .medium))
            FeedbackModeVisualPicker(settings: settings)
        }
    }
}

// MARK: - Modern controls (no Stepper anywhere)

/// 抽屉保留上限: a header with a monospace pill, four quick picks and a
/// 20…300 slider in steps of 10.
struct HistoryLimitControl: View {
    @ObservedObject var settings: PolaSettings

    var body: some View {
        FullWidthSliderRow(title: L10n.tr("抽屉保留上限"), value: L10n.fmt("%@ 张", String(describing: settings.historyLimit)), pill: true) {
            Slider(value: Binding(get: { Double(settings.historyLimit) },
                                  set: { settings.historyLimit = HistoryLimit.clamp(Int($0.rounded())) }),
                   in: Double(HistoryLimit.range.lowerBound)...Double(HistoryLimit.range.upperBound),
                   step: Double(HistoryLimit.step))
        } below: {
            QuickPills(options: HistoryLimit.presets.map { (L10n.fmt("%@ 张", String(describing: $0)), Double($0)) },
                       isOn: { Int($0) == settings.historyLimit },
                       pick: { v in withAnimation(.spring(response: 0.3)) { settings.historyLimit = Int(v) } })
        }
    }
}

/// 停留时长: 极速 / 跟手 / 稳妥 pills plus a fine 0.05…0.60 s slider,
/// shared by the top-centre zone and the side-edge hover mode.
struct DwellControl: View {
    @ObservedObject var settings: PolaSettings
    let edge: EdgeTriggerController
    var onChanged: () -> Void

    var body: some View {
        FullWidthSliderRow(title: L10n.tr("停留时长"), value: HoverDwell.label(settings.hoverDwellDelay), pill: true) {
            Slider(value: $settings.hoverDwellDelay, in: HoverDwell.range, step: HoverDwell.step) { editing in
                edge.setAdjusting(editing, source: "slider")
            }
            .onChange(of: settings.hoverDwellDelay) { _, _ in onChanged() }
        } below: {
            QuickPills(options: HoverDwell.presets.map { ("\($0.title) \(HoverDwell.label($0.delay))", $0.delay) },
                       isOn: { abs($0 - settings.hoverDwellDelay) < 0.005 },
                       pick: { v in settings.hoverDwellDelay = v; onChanged() })
            Text(L10n.tr("光带在光标触到触发区的第一帧即亮起（60fps），满格即展开。"))
                .font(.caption).foregroundStyle(.secondary)
                .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// A slider row a grouped `Form` cannot squeeze into its right column: the
/// title on the left and the monospace value on the right, a full-width
/// label-less slider below, then any quick picks under that.
struct FullWidthSliderRow<SliderContent: View, Below: View>: View {
    let title: String
    let value: String
    var pill = false
    @ViewBuilder var slider: () -> SliderContent
    @ViewBuilder var below: () -> Below

    init(title: String, value: String, pill: Bool = false,
         @ViewBuilder slider: @escaping () -> SliderContent,
         @ViewBuilder below: @escaping () -> Below = { EmptyView() }) {
        self.title = title
        self.value = value
        self.pill = pill
        self.slider = slider
        self.below = below
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                Spacer(minLength: 8)
                if pill {
                    Text(value)
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .padding(.horizontal, 8).padding(.vertical, 2)
                        .background(Capsule().fill(Paper.accent.opacity(0.14)))
                        .foregroundStyle(Paper.accent)
                } else {
                    Text(value).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                }
            }
            slider()
                .labelsHidden()
                .frame(maxWidth: .infinity)
            below()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A row of compact segmented-style quick-pick buttons.
struct QuickPills: View {
    let options: [(String, Double)]
    let isOn: (Double) -> Bool
    let pick: (Double) -> Void

    var body: some View {
        HStack(spacing: 6) {
            ForEach(options, id: \.1) { opt in
                let on = isOn(opt.1)
                Button { pick(opt.1) } label: {
                    Text(opt.0)
                        .font(.system(size: 11, weight: on ? .semibold : .regular, design: .rounded))
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .frame(minWidth: 64)
                        .foregroundStyle(on ? Color.white : Color.primary)
                        .background(Capsule().fill(on ? Paper.accent : Color.primary.opacity(0.07)))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 0)
        }
    }
}

// MARK: - Multi-monitor window placement

/// Centres Settings / Onboarding on the display the user is looking at.
enum WindowPlacement {
    /// The screen under the pointer, else the main screen.
    @MainActor
    static func screenUnderMouse() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
    }

    /// The origin that centres a `size` window inside `visibleFrame`,
    /// nudged so it stays fully inside when it fits.
    static func centeredOrigin(size: CGSize, in vf: CGRect) -> CGPoint {
        var x = vf.midX - size.width / 2
        var y = vf.midY - size.height / 2
        if size.width <= vf.width { x = min(max(x, vf.minX), vf.maxX - size.width) }
        if size.height <= vf.height { y = min(max(y, vf.minY), vf.maxY - size.height) }
        return CGPoint(x: x.rounded(), y: y.rounded())
    }

    /// Whether `present` should reposition the window. Once open and visible,
    /// keep it on the display where the user placed it (even when clicking the Dock on another screen).
    static func shouldReposition(isNew: Bool, isVisible: Bool) -> Bool {
        isNew || !isVisible
    }

    /// Centres `w` on `screen` (default: under the pointer) when it is new
    /// or currently closed/hidden; never teleports an already-visible window across displays.
    @MainActor
    static func present(_ w: NSWindow, on screen: NSScreen?, isNew: Bool) {
        guard shouldReposition(isNew: isNew, isVisible: w.isVisible) else { return }
        w.layoutIfNeeded()
        guard let target = screen ?? screenUnderMouse() else { w.center(); return }
        w.setFrameOrigin(centeredOrigin(size: w.frame.size, in: target.visibleFrame))
    }
}
