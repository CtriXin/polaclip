import AppKit
import Combine
import SwiftUI

@MainActor
final class SettingsTabState: ObservableObject {
    @Published var selected: SettingsTab
    init(_ initial: SettingsTab) { self.selected = initial }
}

/// The four-tab Settings window.
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    /// The Settings window shows PINs, QR codes, pairing links and Pinboard
    /// secrets, so by default it is invisible to screen sharing and recording
    /// (C2). 防投屏隐身 off (remote desktop use) makes it `.readOnly`.
    static func makeWindow(hide: Bool = ScreenCaptureProtection.storedHide()) -> NSWindow {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 660),
                         styleMask: [.titled, .closable, .miniaturizable],
                         backing: .buffered, defer: false)
        w.title = "PolaClip 设置"
        w.sharingType = ScreenCaptureProtection.sharingType(hide: hide)
        return w
    }

    private var window: NSWindow?
    private let tabState = SettingsTabState(.general)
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
    private var bag = Set<AnyCancellable>()
    var onRerunOnboarding: (() -> Void)?
    var onShortcutChanged: (() -> Void)?
    var onEdgeSettingsChanged: (() -> Void)?
    var onTestShutter: (() -> Void)?

    init(edge: EdgeTriggerController, settings: PolaSettings? = nil) {
        self.edge = edge
        let settings = settings ?? .shared
        self.settings = settings
        super.init()
        // The tab or the toggle changing turns the live dual preview on / off.
        tabState.$selected.removeDuplicates().map { _ in () }
            .merge(with: settings.$livePreview.removeDuplicates().map { _ in () })
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.syncLivePreview() }
            .store(in: &bag)
    }

    /// Whether 触发区域's live dual preview (control bar + real tray) should run.
    static func wantsLivePreview(windowVisible: Bool, tab: SettingsTab, livePreview: Bool) -> Bool {
        windowVisible && tab == .edge && livePreview
    }

    /// Re-applies 防投屏隐身 to the open Settings window at once.
    func applyScreenCaptureProtection(_ hide: Bool) {
        window?.sharingType = ScreenCaptureProtection.sharingType(hide: hide)
    }

    private func syncLivePreview() {
        let visible = window.map { $0.isVisible && !$0.isMiniaturized } ?? false
        if Self.wantsLivePreview(windowVisible: visible, tab: tabState.selected, livePreview: settings.livePreview) {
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
    }

    /// Moves Settings off the preview tray / drawer on the same screen, so
    /// the glowing bar, the tray and the sliders are all visible at once.
    private func stepAside(from tray: NSRect, layout: DrawerLayout, side: EdgeSide) {
        guard previewActive, let w = window,
              let vf = (w.screen ?? NSScreen.screens.first { $0.frame.intersects(tray) })?.visibleFrame,
              let origin = Self.nudgedOrigin(window: w.frame, tray: tray, layout: layout, side: side, visibleFrame: vf)
        else { return }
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
    func show(tab: SettingsTab = .general, screen: NSScreen? = nil) {
        let isNew = window == nil
        tabState.selected = tab
        if window == nil {
            let root = SettingsView(settings: .shared, sync: .shared, tabState: tabState, edge: edge,
                                    onRerunOnboarding: { [weak self] in self?.onRerunOnboarding?() },
                                    onShortcutChanged: { [weak self] in self?.onShortcutChanged?() },
                                    onEdgeChanged: { [weak self] in self?.onEdgeSettingsChanged?() },
                                    onTestShutter: { [weak self] in self?.onTestShutter?() })
            let w = Self.makeWindow(hide: settings.hideFromScreenCapture)
            w.contentViewController = NSHostingController(rootView: root.polaTint())
            w.isReleasedWhenClosed = false
            w.delegate = self
            window = w
        }
        if let w = window { WindowPlacement.present(w, on: screen, isNew: isNew) }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        DispatchQueue.main.async { [weak self] in self?.syncLivePreview() }
    }

    func windowDidMiniaturize(_ notification: Notification) { syncLivePreview() }
    func windowDidDeminiaturize(_ notification: Notification) { syncLivePreview() }

    func windowWillClose(_ notification: Notification) {
        exitLivePreview()
        edge.setAdjusting(false, source: "tab")
        edge.setAdjusting(false, source: "slider")
        window = nil
        NSApp.setActivationPolicy(.accessory)
    }
}

enum SettingsTab: String, CaseIterable, Hashable, Identifiable {
    case general, edge, sync, privacy
    var id: String { rawValue }
    var title: String {
        switch self {
        case .general: return "通用"
        case .edge: return "触发区域"
        case .sync: return "跨设备同步"
        case .privacy: return "隐私与分组"
        }
    }
    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .edge: return "rectangle.tophalf.inset.filled"
        case .sync: return "arrow.triangle.2.circlepath"
        case .privacy: return "lock.shield"
        }
    }
}

struct SettingsView: View {
    @ObservedObject var settings: PolaSettings
    @ObservedObject var sync: CrossSync
    @ObservedObject var tabState: SettingsTabState
    let edge: EdgeTriggerController
    var onRerunOnboarding: () -> Void
    var onShortcutChanged: () -> Void
    var onEdgeChanged: () -> Void
    var onTestShutter: () -> Void = {}

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                ForEach(SettingsTab.allCases) { tab in
                    let active = tabState.selected == tab
                    Button {
                        withAnimation(.easeInOut(duration: 0.14)) { tabState.selected = tab }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: tab.symbol)
                                .font(.system(size: 12, weight: active ? .semibold : .regular))
                            Text(tab.title)
                                .font(.system(size: 12.5, weight: active ? .semibold : .medium))
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(active ? Paper.accent.opacity(0.14) : Color.clear)
                        )
                        .foregroundStyle(active ? Paper.accent : Color.secondary)
                        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity)
            .background(Color(nsColor: .windowBackgroundColor))

            Divider()

            Group {
                switch tabState.selected {
                case .general:
                    GeneralTab(settings: settings, onRerunOnboarding: onRerunOnboarding, onShortcutChanged: onShortcutChanged)
                case .edge:
                    EdgeTriggerTab(settings: settings, edge: edge, onChanged: onEdgeChanged, onTestShutter: onTestShutter)
                case .sync:
                    SyncTab(sync: sync, settings: settings)
                case .privacy:
                    PrivacyTab(settings: settings, sync: sync)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 640, height: 660)
    }
}

// MARK: General

struct GeneralTab: View {
    @ObservedObject var settings: PolaSettings
    var onRerunOnboarding: () -> Void
    var onShortcutChanged: () -> Void

    var body: some View {
        Form {
            Section("启动") {
                Toggle("登录时启动 PolaClip", isOn: Binding(get: { settings.launchAtLogin }, set: { settings.launchAtLogin = $0 }))
                Button("重新运行新手引导…", action: onRerunOnboarding)
            }
            Section("快捷键") {
                LabeledContent("打开抽屉") {
                    HStack {
                        Text(settings.shortcut.display).font(.system(.body, design: .monospaced)).padding(.horizontal, 8)
                            .padding(.vertical, 2).background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.08)))
                        Button("更改…") {
                            if let s = recordShortcut(current: settings.shortcut) {
                                settings.shortcut = s
                                onShortcutChanged()
                            }
                        }
                    }
                }
                Text("默认 ⌃⌥P，不与 Clipline 的 ⌃⌥T 冲突。抽屉内：⌘1–9 复制、←→ 选择、Tab / ⇧Tab 或 ⌘[ / ⌘] 切换分组、⌥ 翻看密钥、Esc 收起。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("收集") {
                Toggle("记录剪贴板", isOn: $settings.watchClipboard)
                Toggle("收集新截图（系统截图文件夹）", isOn: $settings.watchScreenshots)
                Toggle("复制 Markdown 文本时默认去除标记", isOn: $settings.stripMarkdownOnDefaultCopy)
                HistoryLimitControl(settings: settings)
                Text("所有内容只在内存与临时目录中，退出即清空。文字卡片右键可选「复制原文（含原格式）」「仅复制纯文字」「去 Markdown 标记复制」。")
                    .font(.caption).foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
            }
            Section("反馈") {
                Toggle("触发时播放轻提示音", isOn: $settings.sound)
                FeedbackModePicker(settings: settings)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: Edge trigger (live WYSIWYG)

struct EdgeTriggerTab: View {
    @ObservedObject var settings: PolaSettings
    let edge: EdgeTriggerController
    var onChanged: () -> Void
    var onTestShutter: () -> Void = {}

    private var choice: Binding<PlacementChoice> {
        Binding(get: { settings.placementChoice }, set: { settings.placementChoice = $0; onChanged() })
    }

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    MiniMonitorView(settings: settings, edge: edge, onChanged: onChanged)
                        .padding(.top, 4)
                    // The monitor's action row: balanced, never beside a toggle.
                    HStack(spacing: 10) {
                        Button {
                            onTestShutter()
                        } label: {
                            Label("试演一次：收纸入刘海", systemImage: "rectangle.portrait.on.rectangle.portrait")
                                .frame(maxWidth: .infinity)
                        }
                        Button {
                            if settings.placement == .top { settings.resetTopDefaults() } else { settings.resetEdgeDefaults() }
                            onChanged()
                        } label: {
                            Label("恢复默认", systemImage: "arrow.counterclockwise")
                                .frame(maxWidth: .infinity)
                        }
                    }
                    .controlSize(.regular)
                    .frame(maxWidth: .infinity)
                    Text("点击迷你屏的顶边 / 左边 / 右边即可切换模式（⇧ 点击另一侧 = 双侧）；直接拖动蓝色触发条与两端把手调整位置和宽窄。")
                        .font(.caption).foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Picker("触发位置", selection: choice) {
                    ForEach(PlacementChoice.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                Toggle("启用触发区域", isOn: $settings.edgeEnabled)
                    .onChange(of: settings.edgeEnabled) { _, _ in onChanged() }
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("实时联调预览（同时展示控制条与暗盒）", isOn: $settings.livePreview)
                    Text(settings.livePreview
                         ? "此页打开时，真实屏幕的顶部 / 侧边控制条持续亮起，并在本窗口所在屏幕展开真实暗盒 / 侧边抽屉；拖动下方滑杆即时生效。切换到其他页、关闭此开关或关闭设置即收起。"
                         : "已关闭：仅在拖动滑杆时短暂点亮真实屏幕的控制条。")
                        .font(.caption).foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if settings.placement == .top {
                topSection
                traySection
            } else {
                sideSection
            }
            Section("手势") {
                VStack(alignment: .leading, spacing: 4) {
                    if settings.placement == .top {
                        Text("光标一触到顶部正中带并放缓（<180pt/s）光带即刻亮起，停稳 \(HoverDwell.label(settings.hoverDwellDelay)) 后向下展开；快速斜穿、按着鼠标键、或刚点击过菜单栏（离开菜单栏前）都不会触发。")
                        Text("拖着外部文件 / 图片移到顶部正中 0ms 探头接住。点击暗盒外 0ms 收起；向下离开 >28pt 0.22s 收起；点卡片复制 0.35s 收起（按住 ⇧ 或 📌 锁钉常驻）；Esc 立即收起。")
                    } else if settings.sideTriggerBehavior == .hover {
                        Text("贴边悬停：光标贴住侧边触发条并放缓（<160pt/s），光条即刻沿把手亮起，停稳 \(HoverDwell.label(settings.hoverDwellDelay)) 后展开；快速划过、按着鼠标键或离开触发区都会无声取消。")
                        Text("点击抽屉外 0ms 收起；离开 >28pt 0.22s 收起；点卡片复制 0.35s 收起（按住 ⇧ 或 📌 锁钉常驻）；Esc 立即收起。")
                    } else {
                        Text("停留 ≥120ms 进入待命 → 向下拉 >12pt 出现拉链光条 → 累计下拉 ≥\(Int(settings.pullDistance))pt 且 ≥180ms 展开。")
                        Text("反向 >20pt、横向移出 >24pt、猛甩 >900pt/s 或按下鼠标键会立即无声取消。拖着外部图片/文件靠近边缘会自动探出抽屉接住。")
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private var topSection: some View {
        Section("顶部正中触发带") {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("顶部发光形态")
                    Spacer()
                    Picker("", selection: Binding(get: { settings.topGlowStyle },
                                                  set: { settings.topGlowStyle = $0; onChanged() })) {
                        ForEach(TopGlowStyle.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 300)
                }
                Text(glowSummary)
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            liveSlider("水平位置", value: $settings.topCenter, range: TopTriggerConfig.centerRange,
                       text: { let s = settings.topConfig.span; return "\(Int(s.left * 100))% – \(Int(s.right * 100))%" })
            liveSlider("触发宽度", value: $settings.topWidth, range: TopTriggerConfig.widthRange,
                       text: { "\(Int(settings.topWidth * 100))% 屏宽" })
            liveSlider("刘海两翼长度", value: $settings.notchWingLength, range: TopGlowTuning.wingRange,
                       step: TopGlowTuning.wingStep, text: { "\(Int(settings.notchWingLength.rounded()))pt" }) {
                QuickPills(options: TopGlowTuning.wingPresets.map { ("\($0.title) \(Int($0.value))pt", $0.value) },
                           isOn: { abs($0 - settings.notchWingLength) < 0.5 },
                           pick: { v in settings.notchWingLength = v; onChanged() })
                Text("经典刘海轮廓沿屏幕顶边向两侧延伸的长度：0pt 为纯 U 形，14pt 为细微唇边，最长 80pt。")
                    .font(.caption).foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
            }
            liveSlider("外接屏光条长度", value: $settings.externalBarLength, range: TopGlowTuning.barRange,
                       step: TopGlowTuning.barStep, text: { "\(Int(settings.externalBarLength.rounded()))pt" }) {
                Text("无刘海的外接显示器（以及「顶部光条」形态）顶边光条的固定宽度。")
                    .font(.caption).foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
            }
            liveSlider("光带粗细", value: $settings.glowLineWidth, range: TopGlowTuning.lineWidthRange,
                       step: TopGlowTuning.lineWidthStep, text: { String(format: "%.1fpt", settings.glowLineWidth) }) {
                Text("发光轮廓的描边粗细，外圈柔光随之等比缩放。")
                    .font(.caption).foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
            }
            DwellControl(settings: settings, edge: edge, onChanged: onChanged)
            Toggle("顶边轻划：沿顶边水平轻划 ≥56pt 也可展开", isOn: $settings.topGlide)
                .onChange(of: settings.topGlide) { _, _ in onChanged() }
        }
    }

    /// What each connected screen resolves to right now.
    private var glowSummary: String {
        let screens = NSScreen.screens
        let parts = screens.enumerated().map { i, screen -> String in
            let g = TopGlowGeometry.resolve(style: settings.topGlowStyle, screen: screen)
            let name = screens.count > 1 ? (screen.localizedName.isEmpty ? "屏幕 \(i + 1)" : screen.localizedName) : "当前屏幕"
            return "\(name) → \(g.shape.title)\(g.isPhysical ? "（硬件）" : "")"
        }
        let lead = settings.topGlowStyle == .auto ? "自动按每块屏幕的硬件选择：" : "已固定为\(settings.topGlowStyle.title)（可在任意屏幕预览）："
        return lead + parts.joined(separator: "；")
    }

    /// 暗盒尺寸: how wide the top tray opens and how big its prints are.
    /// The mini monitor above previews both live.
    private var traySection: some View {
        Section {
            FullWidthSliderRow(title: "暗盒宽度", value: "\(Int((settings.trayWidthRatio * 100).rounded()))% 屏宽") {
                Slider(value: $settings.trayWidthRatio, in: TrayLayout.widthRatioRange)
            } below: {
                HStack(spacing: 8) {
                    ForEach(TrayLayout.widthPresets, id: \.ratio) { preset in
                        let on = abs(settings.trayWidthRatio - preset.ratio) < 0.005
                        Button {
                            withAnimation(.spring(response: 0.3)) { settings.trayWidthRatio = preset.ratio }
                        } label: {
                            Text("\(preset.title) \(Int(preset.ratio * 100))%")
                                .font(.system(size: 11, weight: on ? .semibold : .regular))
                                .frame(minWidth: 72)
                        }
                        .buttonStyle(.bordered)
                        .tint(on ? Paper.accent : nil)
                    }
                    Spacer()
                }
            }
            HStack {
                Text("卡片尺寸")
                Spacer()
                Picker("", selection: $settings.cardSize) {
                    ForEach(CardSizePreset.allCases) { preset in
                        Text(preset.title).tag(preset)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 180)
            }
            HStack {
                let card = settings.cardSize.size
                Text("卡片 \(Int(card.width))×\(Int(card.height))pt · 暗盒高 \(Int(TrayLayout.height(card: settings.cardSize)))pt")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("恢复默认") { settings.resetTrayDefaults() }
            }
        } header: {
            Text("暗盒尺寸")
        } footer: {
            Text("迷你屏中蓝色触发条下方的半透明轮廓就是展开后的暗盒；开启实时联调预览时，真实暗盒同步展开，拖动宽度或切换卡片尺寸即时缩放。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var sideSection: some View {
        Section(settings.sideTriggerBehavior == .hover ? "侧边悬停触发条" : "侧边拉链触发条") {
            if SideTriggerBehavior.isApplicable(to: settings.placementChoice) {
                HStack {
                    Text("侧边触发方式")
                    Spacer()
                    Picker("", selection: Binding(get: { settings.sideTriggerBehavior },
                                                  set: { settings.sideTriggerBehavior = $0; onChanged() })) {
                        ForEach(SideTriggerBehavior.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 280)
                }
                if settings.sideTriggerBehavior == .hover {
                    DwellControl(settings: settings, edge: edge, onChanged: onChanged)
                }
            }
            Toggle("关闭多显示器之间的内侧边缘（防跨屏误触）", isOn: $settings.excludeInnerEdges)
                .onChange(of: settings.excludeInnerEdges) { _, _ in onChanged() }
            liveSlider("垂直位置", value: $settings.verticalCenter, range: EdgeHandleConfig.verticalCenterRange,
                       text: { let s = settings.edgeConfig.span; return "\(Int(s.top * 100))% – \(Int(s.bottom * 100))%" })
            liveSlider("触发条长度", value: $settings.handleLength, range: EdgeHandleConfig.handleLengthRange,
                       text: { "\(Int(settings.handleLength * 100))% 屏高" })
            liveSlider("命中宽度", value: $settings.hitWidth, range: EdgeHandleConfig.hitWidthRange, step: 1,
                       text: { "视觉 \(Int(settings.edgeConfig.visualWidth))pt / 有效 \(Int(settings.hitWidth))pt" })
            if settings.sideTriggerBehavior == .zipper {
                liveSlider("下拉距离（灵敏度）", value: $settings.pullDistance, range: EdgeHandleConfig.pullDistanceRange, step: 2,
                           text: { "\(Int(settings.pullDistance))pt" })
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

/// Protocol v3 sync settings: single-owner E2EE group, 120 s 「添加设备」
/// window with a 6-digit SAS typed here, nearby / link joining, devices.
struct SyncTab: View {
    @ObservedObject var sync: CrossSync
    @ObservedObject var settings: PolaSettings
    @ObservedObject var lan: LanDiscovery
    @ObservedObject private var reveal = PairingRevealState.shared
    @State private var adminToken = ""
    @State private var creating = false
    @State private var pasteCode = ""
    @State private var pasteResult: String?
    @State private var sasInput = ""
    @State private var confirmKick: CrossSync.RemoteDevice?
    @State private var confirmLeave = false

    /// 隐私与中继说明: the E2EE blind-relay disclaimer (§16.2).
    static let relayDisclaimer = "中继只转发端到端加密的密文：看不到剪贴内容、设备名或局域网地址，也无法判断两条内容是否相同；clip 只在中继内存中短暂停留。组密钥只保存在本机（Keychain），同一 Wi-Fi 下的设备优先局域网直连，不经中继。"

    init(sync: CrossSync, settings: PolaSettings) {
        self.sync = sync
        self.settings = settings
        self.lan = sync.lanDiscovery
    }

    var body: some View {
        Form {
            statusSection
            if !sync.isPaired {
                createSection
                joinSection
            } else if sync.isOwner {
                addDeviceSection
            } else {
                memberSection
            }
            if sync.isPaired { devicesSection }
            relaySection
            Section("偏好") {
                TextField("本机名称", text: $sync.deviceName)
                Toggle("远端内容自动写入本机剪贴板", isOn: $settings.remoteAutoWriteClipboard)
                Text("默认关闭：其它设备的内容只进抽屉，不覆盖本机剪贴板，避免双机互冲。验证码始终直达剪贴板，60 秒后自动清除且不进历史。")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("同步图片", isOn: $sync.syncImages)
                Toggle("自动同步本机截图到其他设备", isOn: $settings.syncScreenshots)
                    .disabled(!sync.syncImages)
            }
            Section {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "lock.shield").foregroundStyle(.secondary)
                    Text(Self.relayDisclaimer).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } header: { Text("隐私与中继说明") }
        }
        .formStyle(.grouped)
        .onAppear { if !sync.isPaired { lan.start() } }
        .onDisappear { lan.stop(); reveal.hide() }
        .onChange(of: sync.isPaired) { _, paired in if paired { lan.stop() } else { lan.start() } }
        .alert("断开 \(confirmKick?.name ?? "")？", isPresented: Binding(get: { confirmKick != nil }, set: { if !$0 { confirmKick = nil } })) {
            Button("断开并轮换组密钥", role: .destructive) {
                if let d = confirmKick { Task { await sync.kickDevice(d) } }
                confirmKick = nil
            }
            Button("取消", role: .cancel) { confirmKick = nil }
        } message: {
            Text("该设备的凭据会被永久吊销，组密钥立即轮换；它之后无法再解密任何内容，需要重新配对才能加入。")
        }
        .alert(sync.isOwner ? "解散此组？" : "退出同步？", isPresented: $confirmLeave) {
            Button(sync.isOwner ? "解散并删除本机组数据" : "退出并删除本机密钥", role: .destructive) { sync.leaveSyncGroup() }
            Button("取消", role: .cancel) {}
        } message: {
            Text(sync.isOwner ? "本机是组主机：解散后无法再添加或断开设备，其它设备需要加入新的组。" : "本机的组密钥与凭据会被删除，需要重新配对才能加入。")
        }
    }

    // MARK: Status

    private var statusSection: some View {
        Section {
            HStack(spacing: 8) {
                SyncDot(state: sync.state)
                VStack(alignment: .leading, spacing: 2) {
                    Text(sync.state.label).font(.headline)
                    Text(statusSubtitle).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("开启跨设备同步", isOn: $sync.isEnabled)
                    .toggleStyle(.switch).labelsHidden()
                    .disabled(!sync.isPaired && !sync.isEnabled)
            }
            ForEach([sync.upgradeNotice, sync.clockSkewNotice, sync.lastActionMessage].compactMap { $0 }, id: \.self) { msg in
                Text(msg).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var statusSubtitle: String {
        guard let g = sync.group else { return "尚未加入同步组：创建一个端到端加密的组，或加入附近的组" }
        let others = sync.otherDevices.count
        let role = g.isOwner ? "本机是组主机" : "已加入同步组"
        let path = g.relay.isEmpty ? "⚡ 局域网" : sync.relayStatusLine
        return "\(role) · \(path) · \(sync.lastRoute.label)" + (others > 0 ? " · \(others) 台在线" : "")
    }

    // MARK: Create (owner)

    private var createSection: some View {
        Section("创建同步组（本机作为组主机）") {
            Text("本机生成组密钥并作为唯一的组主机；之后在这里「添加设备」，新设备上显示的 6 位校验码在本机输入即可加入。")
                .font(.caption).foregroundStyle(.secondary)
            if !sync.effectiveRelay.isEmpty {
                SecureField("中继管理口令（private 中继建组时需要，可留空）", text: $adminToken)
            }
            HStack {
                Button("创建局域网同步组") { create(relay: "") }
                Button("创建中继 + 局域网同步组") { create(relay: sync.effectiveRelay) }
                    .disabled(sync.effectiveRelay.isEmpty)
                if creating { ProgressView().controlSize(.small) }
            }
            .disabled(creating)
            if sync.effectiveRelay.isEmpty {
                Text("跨网络同步：\(RelayConfig.missingRelayNotice)（见下方「中继」）").font(.caption).foregroundStyle(.orange)
            }
        }
    }

    private func create(relay: String) {
        creating = true
        Task {
            let r = await sync.createGroup(relay: relay, adminToken: adminToken)
            creating = false
            adminToken = ""
            switch r {
            case .ok: break
            case .needsRelay: sync.lastActionMessage = RelayConfig.missingRelayNotice
            case .adminRequired: sync.lastActionMessage = "该中继需要管理口令才能建组（private 档位）"
            case .quota: break
            case .protocolMismatch: sync.lastActionMessage = "中继版本过旧（需要 Protocol v3），请升级 polaclip-relay"
            case .failed(let s): sync.lastActionMessage = "建组失败：\(s)"
            }
        }
    }

    // MARK: Join (member)

    private var joinSection: some View {
        Section("加入已有同步组") {
            if let sas = sync.joinerSAS {
                VStack(alignment: .leading, spacing: 6) {
                    Text("请在组主机上输入校验码").font(.caption).foregroundStyle(.secondary)
                    Text(V3.formatSAS(sas)).font(.system(size: 34, weight: .semibold, design: .monospaced))
                    Button("取消配对") { sync.cancelJoin() }.controlSize(.small)
                }
            } else if let s = sync.joinStatus {
                Text(s).font(.caption).foregroundStyle(.secondary)
            }
            let hosts = lan.hosts.filter(\.pairOpen)
            if hosts.isEmpty {
                Text(lan.isBrowsing ? "附近没有打开「添加设备」窗口的主机" : "未在搜索附近主机").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(hosts) { host in
                HStack {
                    Image(systemName: "desktopcomputer")
                    Text(host.name)
                    Text("（名称未验证）").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("加入") { joinLan(host) }.disabled(sync.joinerSAS != nil || host.baseURLs.isEmpty)
                }
            }
            HStack {
                TextField("粘贴配对链接 polaclip://v3/pair?…", text: $pasteCode)
                Button("加入") { joinPasted() }.disabled(pasteCode.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if let r = pasteResult { Text(r).font(.caption).foregroundStyle(.secondary) }
        }
    }

    private func joinLan(_ host: LanHost) {
        let alert = NSAlert()
        alert.messageText = "加入「\(host.name)」的同步组？"
        alert.informativeText = "主机名由局域网广播提供，未验证。确认后本机会显示 6 位校验码，请在该主机上输入它；只有输入正确才会加入。"
        let ok = alert.addButton(withTitle: "确认并配对")
        let cancel = alert.addButton(withTitle: "取消")
        ok.keyEquivalent = ""
        cancel.keyEquivalent = "\r"
        alert.window.sharingType = PolaSettings.shared.windowSharingType
        guard alert.runModal() == .alertFirstButtonReturn, let base = host.baseURLs.first else { return }
        sync.join(.lanHost(base: base, name: host.name))
    }

    private func joinPasted() {
        let raw = pasteCode.trimmingCharacters(in: .whitespacesAndNewlines)
        switch CrossSync.checkPairingLink(raw) {
        case .legacy: pasteResult = PairingConfirmationSummary.legacyNotice
        case .invalid: pasteResult = "无法识别的配对链接"
        case .v3(let uri):
            guard let summary = PairingConfirmationSummary(raw: raw, alreadyConfigured: sync.isPaired),
                  PairingConfirmation.confirm(summary) else { pasteResult = "已取消"; return }
            pasteCode = ""
            pasteResult = nil
            sync.join(.uri(uri))
        }
    }

    // MARK: Owner: add device

    private var addDeviceSection: some View {
        Section("添加设备") {
            let w = sync.pairingWindow
            if w.open, let exp = w.expiresAt {
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    Text("添加窗口剩余 \(max(0, Int(exp.timeIntervalSince(ctx.date)))) 秒").font(.caption).foregroundStyle(.secondary)
                }
                if !w.inviteURI.isEmpty { PairingCard(sync: sync) }
                if !w.pending.isEmpty {
                    Text("请求加入：" + w.pending.joined(separator: "、")).font(.caption)
                }
                HStack {
                    TextField("输入新设备上显示的 6 位校验码", text: $sasInput)
                        .font(.system(.body, design: .monospaced))
                        .onSubmit { submitSAS() }
                    Button("确认") { submitSAS() }.disabled(V3.normalizeSAS(sasInput) == nil)
                }
                Text("还可尝试 \(w.remainingAttempts) 次").font(.caption).foregroundStyle(.secondary)
                Button("关闭添加窗口") { sync.closePairingWindow() }.controlSize(.small)
            } else {
                Text("打开 2 分钟的添加窗口：同一 Wi-Fi 的新设备可在附近列表中找到本机，其它网络可扫描二维码 / 打开链接。")
                    .font(.caption).foregroundStyle(.secondary)
                Button("添加设备") { Task { await sync.openPairingWindow() } }
            }
            if let m = w.message { Text(m).font(.caption).foregroundStyle(.orange) }
            Button(role: .destructive) { confirmLeave = true } label: { Text("解散此组") }.controlSize(.small)
        }
    }

    private func submitSAS() {
        let input = sasInput
        sasInput = ""
        Task { await sync.enterSAS(input) }
    }

    private var memberSection: some View {
        Section("同步组") {
            if let g = sync.group {
                Text("组主机：\(g.name(of: g.ownerDeviceID) ?? "未知")").font(.caption)
                Text("密钥轮次 epoch \(g.epoch) · 名册版本 \(g.rosterRev)").font(.caption).foregroundStyle(.secondary)
            }
            Button(role: .destructive) { confirmLeave = true } label: { Text("退出同步") }
        }
    }

    // MARK: Devices

    private var devicesSection: some View {
        Section("组内设备") {
            if let g = sync.group {
                ForEach(g.roster, id: \.deviceID) { r in
                    let online = sync.onlineDevices.first { $0.deviceID == r.deviceID }
                    HStack {
                        Circle().fill(online != nil || r.deviceID == g.deviceID ? Color.green : Color.secondary.opacity(0.4)).frame(width: 7, height: 7)
                        Text(r.name)
                        Text(r.role == "owner" ? "组主机" : r.platform).font(.caption).foregroundStyle(.secondary)
                        if r.deviceID == g.deviceID { Text("本机").font(.caption).foregroundStyle(.secondary) }
                        if online?.lanURL != nil { Text("⚡").font(.caption) }
                        Spacer()
                        if g.isOwner && r.role != "owner" {
                            Button("断开") {
                                confirmKick = CrossSync.RemoteDevice(deviceID: r.deviceID, name: r.name, platform: r.platform)
                            }.controlSize(.small)
                        }
                    }
                }
            }
        }
    }

    // MARK: Relay

    private var relaySection: some View {
        Section("中继（跨网络同步）") {
            TextField("中继地址，例如 \(RelayConfig.exampleRelayURL)", text: $sync.relayURL)
            if let g = sync.group {
                Text(g.relay.isEmpty ? "本组为纯局域网组" : "本组中继：\(g.relay) · \(sync.relayStatusLine)")
                    .font(.caption).foregroundStyle(.secondary)
            } else if sync.effectiveRelay.isEmpty {
                Text(RelayConfig.missingRelayNotice).font(.caption).foregroundStyle(.orange)
            }
            if let l = sync.relayLimits {
                Text("中继档位 \(l.profile) · 文本 ≤ \(CrossSync.formatSize(l.maxText)) · 图片 ≤ \(CrossSync.formatSize(l.maxImage))")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// The masked invite QR + link while the 「添加设备」 window is open (§8).
struct PairingCard: View {
    @ObservedObject var sync: CrossSync
    @ObservedObject private var reveal = PairingRevealState.shared

    var body: some View {
        let uri = sync.pairingWindow.inviteURI
        VStack(alignment: .leading, spacing: 8) {
            if uri.isEmpty {
                Text(sync.isOwner ? "在设置 → 同步中点「添加设备」后显示二维码" : "在组主机上打开「添加设备」，然后扫描它显示的二维码")
                    .font(.caption).foregroundStyle(.secondary)
            } else if reveal.isRevealed, let qr = CrossSync.makeQRCode(for: uri, size: 160) {
                Image(nsImage: qr).interpolation(.none).resizable().frame(width: 160, height: 160)
                Text(uri).font(.system(size: 10, design: .monospaced)).textSelection(.disabled).lineLimit(3)
                Button("复制配对链接（60 秒后自动清除）") { CrossSync.copySensitivePairing(uri) }.controlSize(.small)
            } else {
                Text(PairingRevealState.maskedPayload).font(.caption).foregroundStyle(.secondary)
            }
            if !uri.isEmpty { PairingRevealButton(reveal: reveal) }
        }
    }
}

// MARK: Privacy & groups

struct PrivacyTab: View {
    @ObservedObject var settings: PolaSettings
    @ObservedObject var sync: CrossSync
    @State private var newApp = ""

    var body: some View {
        Form {
            Section("到达提示（防投屏 / 防旁窥）") {
                FeedbackModePicker(settings: settings)
                Toggle("提示胶囊中显示明文验证码", isOn: $settings.showPlaintextOTPInToast)
                    .disabled(settings.syncFeedbackMode != .capsule)
                Text("提醒，但不要太明确：默认只在屏幕顶边（或刘海边缘）轻轻亮起一次朱红微光，约 0.6 秒淡入淡出；外接屏不会画假刘海、不飞卡片、不显示文字。抽屉从不自动弹出；胶囊模式也只显示「已收入拍立贴」或「来自 <设备> · 收到 1 项新内容」，验证码默认不显示数字。")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("本机复制文字时轻闪", isOn: $settings.flashOnLocalText)
                Toggle("本机截图 / 复制图片时轻闪", isOn: $settings.flashOnLocalImage)
                Toggle("远端同步到达时轻闪", isOn: $settings.flashOnRemoteArrival)
                Picker("提示显示在", selection: $settings.feedbackScreenScope) {
                    ForEach(FeedbackScreenScope.allCases) { Text($0.label).tag($0) }
                }
                Text("「所有屏幕」会让每块屏幕按各自硬件同时呼吸：MacBook 沿刘海边缘，外接屏是顶边细光条。屏幕共享与录屏中不可见。")
                    .font(.caption).foregroundStyle(.secondary)
                    .disabled(settings.syncFeedbackMode == .silent)
            }
            Section("隐私") {
                Toggle("在卡片与预览中遮挡密钥", isOn: $settings.maskSecrets)
                Toggle("防投屏隐身（在录屏、投屏与远程桌面中隐藏窗口）", isOn: $settings.hideFromScreenCapture)
                Text("默认开启；通过屏幕共享、UU远程或 RustDesk 远程控制 Mac 时，可在顶部菜单栏图标中一键关闭。")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("同步密钥卡到其它设备", isOn: $settings.syncSecrets)
                Text("密钥卡（Token、密码、私钥）默认只留在本机；复制时会带 Concealed 标记，其它剪贴板工具不会记录。")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("链接卡加载网站图标", isOn: $settings.loadFavicons)
            }
            PinboardSettingsSection(pinboard: .shared)
            Section("不记录这些 App") {
                ForEach(settings.excludedApps, id: \.self) { bid in
                    HStack {
                        Text(bid).font(.system(.body, design: .monospaced))
                        Spacer()
                        Button(role: .destructive) { settings.excludedApps.removeAll { $0 == bid } } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless)
                    }
                }
                HStack(spacing: 8) {
                    TextField("", text: $newApp, prompt: Text("Bundle ID，如 com.example.app"))
                        .textFieldStyle(.roundedBorder)
                        .labelsHidden()
                    Button("添加") {
                        let t = newApp.trimmingCharacters(in: .whitespaces)
                        if !t.isEmpty && !settings.excludedApps.contains(t) { settings.excludedApps.append(t) }
                        newApp = ""
                    }
                }
            }
            Section {
                if sync.otherDevices.isEmpty && settings.blockedDevices.isEmpty {
                    Text("连接同步后，这里会列出其它设备。").foregroundStyle(.secondary)
                }
                ForEach(sync.otherDevices) { dev in
                    DeviceGroupRow(settings: settings, key: dev.id, name: dev.name, platform: dev.sourcePlatform)
                }
                ForEach(settings.blockedDevices.filter { key in !sync.otherDevices.contains { $0.id == key } }, id: \.self) { key in
                    HStack {
                        Text(key).font(.system(.caption, design: .monospaced))
                        Spacer()
                        Button("解除屏蔽") { settings.blockedDevices.removeAll { $0 == key } }
                    }
                }
            } header: {
                VStack(alignment: .leading, spacing: 3) {
                    Text("设备分组")
                    Text(DeviceGroupRow.subtitle)
                        .font(.caption).fontWeight(.regular).foregroundStyle(.secondary)
                        .textCase(nil)
                }
            }
        }
        .formStyle(.grouped)
    }
}

struct DeviceGroupRow: View {
    @ObservedObject var settings: PolaSettings
    let key: String
    let name: String
    let platform: SourcePlatform

    static let subtitle = "为配对设备设置友好显示名（如把型号改为 Fold 8），或单独关闭接收某台设备的剪贴板。"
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
                }), prompt: Text("备注名（可选）"))
                .textFieldStyle(.roundedBorder)
                .labelsHidden()
                .frame(width: Self.aliasFieldWidth)
            Text("接收").font(.callout).foregroundStyle(.secondary)
            Toggle("接收", isOn: Binding(
                get: { !settings.blockedDevices.contains(key) },
                set: { on in
                    if on { settings.blockedDevices.removeAll { $0 == key } } else if !settings.blockedDevices.contains(key) { settings.blockedDevices.append(key) }
                }))
                .toggleStyle(.switch)
                .controlSize(.small)
                .labelsHidden()
        }
    }
}

/// 顶边微光呼吸 / 微光 + 脱敏文字胶囊 / 完全静音, shared by General and Privacy.
struct FeedbackModePicker: View {
    @ObservedObject var settings: PolaSettings

    var body: some View {
        Picker("新内容到达提示", selection: $settings.syncFeedbackMode) {
            ForEach(SyncFeedbackMode.allCases) { Text($0.label).tag($0) }
        }
    }
}

// MARK: - Modern controls (no Stepper anywhere)

/// 抽屉保留上限: a header with a monospace pill, four quick picks and a
/// 20…300 slider in steps of 10.
struct HistoryLimitControl: View {
    @ObservedObject var settings: PolaSettings

    var body: some View {
        FullWidthSliderRow(title: "抽屉保留上限", value: "\(settings.historyLimit) 张", pill: true) {
            Slider(value: Binding(get: { Double(settings.historyLimit) },
                                  set: { settings.historyLimit = HistoryLimit.clamp(Int($0.rounded())) }),
                   in: Double(HistoryLimit.range.lowerBound)...Double(HistoryLimit.range.upperBound),
                   step: Double(HistoryLimit.step))
        } below: {
            QuickPills(options: HistoryLimit.presets.map { ("\($0) 张", Double($0)) },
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
        FullWidthSliderRow(title: "停留时长", value: HoverDwell.label(settings.hoverDwellDelay), pill: true) {
            Slider(value: $settings.hoverDwellDelay, in: HoverDwell.range, step: HoverDwell.step) { editing in
                edge.setAdjusting(editing, source: "slider")
            }
            .onChange(of: settings.hoverDwellDelay) { _, _ in onChanged() }
        } below: {
            QuickPills(options: HoverDwell.presets.map { ("\($0.title) \(HoverDwell.label($0.delay))", $0.delay) },
                       isOn: { abs($0 - settings.hoverDwellDelay) < 0.005 },
                       pick: { v in settings.hoverDwellDelay = v; onChanged() })
            Text("光带在光标触到触发区的第一帧即亮起（60fps），满格即展开。")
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

    /// Centres `w` on `screen` (default: under the pointer) when it is new
    /// or currently sits on a different display.
    @MainActor
    static func present(_ w: NSWindow, on screen: NSScreen?, isNew: Bool) {
        guard let target = screen ?? screenUnderMouse() else { w.center(); return }
        let onTarget = w.screen.map { $0.frame == target.frame } ?? false
        guard isNew || !onTarget || !w.isVisible else { return }
        w.setFrameOrigin(centeredOrigin(size: w.frame.size, in: target.visibleFrame))
    }
}
