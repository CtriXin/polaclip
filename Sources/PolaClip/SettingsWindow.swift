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
            w.contentViewController = NSHostingController(rootView: root)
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
                                .fill(active ? Color.accentColor.opacity(0.14) : Color.clear)
                        )
                        .foregroundStyle(active ? Color.accentColor : Color.secondary)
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

struct SyncTab: View {
    @ObservedObject var sync: CrossSync
    @ObservedObject var settings: PolaSettings
    @ObservedObject var lan: LanDiscovery
    @State private var pasteCode = ""
    @State private var pasteResult: String?
    @State private var advancedOpen: Bool
    @State private var pinHost: LanHost?
    @State private var pinInput = ""
    @State private var pinBusy = false
    @State private var pinError: String?
    @State private var confirmReset = false
    @State private var confirmLeave = false
    @ObservedObject private var reveal = PairingRevealState.shared

    /// 隐私与中继说明 (shown calmly at the foot of the Sync tab).
    static let relayDisclaimer = "公共中继服务器（polaclip.evilsngx.ccwu.cc）仅做加密密文转发，不存储、不解密、不拦截任何数据；端到端加密密钥仅保存在你的设备本地，同局域网设备自动优先直连。"

    /// 0 = 云端 E2EE, 1 = 纯局域网主机, 2 = 加入已有设备.
    private var roleIndex: Int { sync.e2eeActive ? 0 : (sync.hostMode ? 1 : 2) }

    init(sync: CrossSync, settings: PolaSettings) {
        self.sync = sync
        self.settings = settings
        self.lan = sync.lanDiscovery
        _advancedOpen = State(initialValue: sync.hasCustomServerURL)
    }

    /// Paired already (as host, or with a hub to join).
    private var configured: Bool {
        sync.hostMode || !sync.hubURL.trimmingCharacters(in: .whitespaces).isEmpty
    }

    var body: some View {
        Form {
            statusSection
            if !configured {
                Section("选择本机角色") { setupCards }
            } else {
                Section {
                    Picker("同步方式", selection: Binding(
                        get: { roleIndex },
                        set: { v in
                            switch v {
                            case 0:
                                if !sync.e2eeActive {
                                    if sync.e2eeConfig == nil || sync.hostMode { sync.createE2EERoom() } else { sync.hostMode = false }
                                }
                            case 1:
                                sync.becomeHost()
                            default:
                                if sync.e2eeActive {
                                    sync.leaveSyncGroup()
                                } else {
                                    sync.hostMode = false
                                }
                            }
                        })) {
                        Text("云端 E2EE").tag(0)
                        Text("纯局域网主机").tag(1)
                        Text("加入已有设备").tag(2)
                    }
                    .pickerStyle(.segmented)
                }
            }
            if sync.e2eeActive {
                e2eeSection
                joinSection
            } else if sync.hostMode {
                hostSection
            } else {
                joinSection
            }
            devicesSection
            Section("偏好") {
                TextField("本机名称", text: $sync.deviceName)
                Toggle("远端内容自动写入本机剪贴板", isOn: $settings.remoteAutoWriteClipboard)
                Text("默认关闭：其它设备的内容只进抽屉，不覆盖本机剪贴板，避免双机互冲。验证码始终直达剪贴板，60 秒后自动清除且不进历史。")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("同步图片", isOn: $sync.syncImages)
                Toggle("自动同步本机截图到其他设备", isOn: $settings.syncScreenshots)
                    .disabled(!sync.syncImages)
                Text("默认关闭：新截图只进本机抽屉；需要时右键卡片单独发送。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                DisclosureGroup("高级设置 · 手动配置 / 自建服务器", isExpanded: $advancedOpen) {
                    advancedContent.padding(.top, 6)
                }
            }
            Section {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "lock.shield").foregroundStyle(.secondary)
                    Text(Self.relayDisclaimer)
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } header: {
                Text("隐私与中继说明")
            }
        }
        .formStyle(.grouped)
        .onAppear { updateBrowsing() }
        .onDisappear {
            lan.stop()
            reveal.hide()
        }
        .onChange(of: sync.hostMode) { _, _ in updateBrowsing() }
        .sheet(item: $pinHost) { host in pinSheet(host) }
    }

    private func updateBrowsing() {
        if sync.hostMode { lan.stop() } else { lan.start() }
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
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .disabled(!configured && !sync.isEnabled)
            }
            if let msg = sync.lastActionMessage {
                Text(msg).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var statusSubtitle: String {
        if !configured { return "还没配对：推荐一键创建 E2EE 同步房间，30 秒搞定" }
        if sync.e2eeActive {
            let others = sync.otherDevices.count
            let head = sync.state == .connected ? "云端 E2EE 已连接" : "云端 E2EE"
            return "\(head) · \(sync.lastRoute.label)" + (others > 0 ? " · \(others) 台在线" : "")
        }
        if sync.hostMode {
            let others = sync.otherDevices.count
            return others > 0 ? "本机是主机 · \(others) 台设备在线" : "本机是主机 · 等待其它设备连接"
        }
        if sync.state == .connected {
            return sync.hubSupportsTargets ? "已加入 · 支持定向发送" : "已加入 · 旧版 hub：定向发送会退化为广播"
        }
        return "已配对 · 加入其它设备的同步组"
    }

    // MARK: Setup cards

    private var setupCards: some View {
        HStack(alignment: .top, spacing: 12) {
            SetupCard(symbol: "lock.icloud", title: "云端 E2EE 同步（免配置 · 局域网优先）",
                      detail: "端到端加密，经公共中继转发密文；同一局域网的设备自动直连，不经云端。推荐。") {
                Button("一键创建 E2EE 同步房间") { sync.createE2EERoom() }
                    .buttonStyle(.borderedProminent)
            }
            SetupCard(symbol: "desktopcomputer", title: "纯局域网主机",
                      detail: "本机内置 Hub，无需任何服务器。开启后显示 6 位配对码，同网设备输入即可加入。") {
                Button("设为主机并开启") { sync.becomeHost() }
            }
            SetupCard(symbol: "link", title: "加入已有设备",
                      detail: "导入 polaclip://e2ee 邀请链接或主机配对码；也可在下方「附近局域网主机」输入 6 位码。") {
                Button("从剪贴板导入配对码") { importFromClipboard() }
            }
        }
    }

    // MARK: E2EE

    @ViewBuilder
    private var e2eeSection: some View {
        Section("云端 E2EE 同步房间") {
            HStack(spacing: 8) {
                Image(systemName: sync.lastRoute == .lanDirect ? "bolt.fill" : "lock.icloud")
                    .foregroundStyle(sync.lastRoute == .lanDirect ? Color.orange : Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text("当前线路：\(sync.lastRoute.label)").font(.callout.weight(.semibold))
                    Text(sync.lanListenURL.isEmpty ? "局域网直连未就绪 · 全部走 E2EE 加密中继"
                         : "本机局域网直连入口已开启 · 同网设备优先直连")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }
            Text("在其它设备扫码，或复制下面的 polaclip://e2ee 邀请链接导入。链接含端到端密钥，请只发给自己的设备。")
                .font(.caption).foregroundStyle(.secondary)
        }
        Section("邀请其它设备") {
            PairingCard(sync: sync)
        }
    }

    // MARK: Host

    @ViewBuilder
    private var hostSection: some View {
        Section("本机是主机") {
            if sync.isEnabled && !sync.pairPin.isEmpty {
                VStack(spacing: 6) {
                    Text("在其它设备输入这 6 位配对码").font(.caption).foregroundStyle(.secondary)
                    // Hidden until asked for, so opening Settings with someone
                    // behind you never flashes the PIN (C2).
                    Text(reveal.isRevealed ? CrossSync.formatPin(sync.pairPin) : PairingRevealState.maskedPin)
                        .font(.system(size: 40, weight: .bold, design: .monospaced))
                        .kerning(2)
                        .textSelection(.disabled)
                        .foregroundStyle(reveal.isRevealed ? Color.primary : Color.secondary)
                    PairingRevealButton(reveal: reveal)
                    HStack(spacing: 10) {
                        if let exp = sync.pairPinExpiresAt {
                            Text(exp, style: .relative).font(.caption).foregroundStyle(.secondary)
                            + Text(" 后自动更换").font(.caption).foregroundStyle(.secondary)
                        }
                        Button("复制配对码") { CrossSync.copySensitivePairing(sync.pairPin) }
                        Button("换一个") { sync.rotatePairPin() }
                    }
                    .controlSize(.small)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
                Text("附近的 Mac 打开 设置 → 跨设备同步，会在「附近局域网主机」里看到本机。手机等其它设备可扫下方二维码。")
                    .font(.caption).foregroundStyle(.secondary)
            } else if !sync.isEnabled {
                Button("开启主机") { sync.becomeHost() }
            } else {
                Text(sync.state.label).foregroundStyle(.secondary)
            }
        }
        Section("扫码配对") {
            PairingCard(sync: sync)
        }
    }

    // MARK: Join

    private var joinSection: some View {
        Section("加入已有设备") {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text("附近局域网主机").font(.caption).foregroundStyle(.secondary)
                    if lan.isBrowsing { ProgressView().controlSize(.mini) }
                }
                if lan.hosts.isEmpty {
                    Text("正在查找同一局域网内开启了「作为主机」的 PolaClip…")
                        .font(.caption).foregroundStyle(.tertiary)
                } else {
                    ForEach(lan.hosts) { host in
                        HStack {
                            Image(systemName: "desktopcomputer").foregroundStyle(.secondary)
                            Text(host.label)
                            Spacer()
                            Button("连接") {
                                pinInput = ""
                                pinError = nil
                                pinHost = host
                            }
                            .disabled(host.baseURLs.isEmpty)
                        }
                    }
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("或粘贴配对码").font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    TextField("", text: $pasteCode, prompt: Text("polaclip://e2ee、polaclip://pair、clipsync:// 或网页配对链接"))
                        .textFieldStyle(.roundedBorder)
                        .labelsHidden()
                    Button("导入") { importCode(pasteCode, fromClipboard: false) }
                    Button("从剪贴板导入配对码") { importFromClipboard() }
                }
                if let pasteResult {
                    Text(pasteResult)
                        .font(.caption)
                        .foregroundStyle(pasteResult.hasPrefix("已") ? Color.green : Color.orange)
                }
            }
        }
    }

    /// Whether this Mac already has a pairing an import would replace.
    private var hasExistingPairing: Bool {
        sync.hostMode || sync.e2eeActive
            || !sync.hubURL.trimmingCharacters(in: .whitespaces).isEmpty
            || !sync.token.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private func importFromClipboard() {
        let clip = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if clip.isEmpty {
            pasteResult = "剪贴板里没有文字"
            return
        }
        importCode(clip, fromClipboard: true)
    }

    private func importCode(_ raw: String, fromClipboard: Bool) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            pasteResult = "请先粘贴配对码，或直接点「从剪贴板导入配对码」"
            return
        }
        // A bare 6-digit PIN goes to the only nearby host, if there is one.
        let digits = LocalSyncHub.normalizePin(trimmed)
        if digits.count == 6, trimmed.count <= 9 {
            if lan.hosts.count == 1, let host = lan.hosts.first {
                pinInput = digits
                pinError = nil
                pinHost = host
            } else {
                pasteResult = lan.hosts.isEmpty ? "这是 6 位配对码：请先在上方找到主机后点「连接」" : "请在上方选择要连接的主机"
            }
            return
        }
        // Same gate as a polaclip:// link (A1): show the full target, E2EE vs
        // plaintext, any http:// warning and the replace notice; Cancel is default.
        if let summary = PairingConfirmationSummary(raw: trimmed, alreadyConfigured: hasExistingPairing) {
            guard PairingConfirmation.confirm(summary) else {
                pasteResult = "已取消导入配对"
                return
            }
        }
        if sync.importPairing(trimmed) {
            let what = sync.e2eeActive ? "E2EE 房间" : "配对码"
            pasteResult = fromClipboard ? "已从剪贴板导入\(what)并连接" : "已导入\(what)并连接"
            pasteCode = ""
        } else {
            pasteResult = fromClipboard ? "剪贴板内容不是有效配对码" : "无法识别的配对码（支持 polaclip://e2ee、polaclip://pair、clipsync://、/#pair= 链接、JSON 或 6 位局域网码）"
        }
    }

    private func pinSheet(_ host: LanHost) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("连接到 \(host.name)").font(.headline)
            Text("输入主机「设置 → 跨设备同步」里显示的 6 位配对码。").font(.caption).foregroundStyle(.secondary)
            TextField("", text: $pinInput, prompt: Text("482 916"))
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 22, weight: .semibold, design: .monospaced))
                .multilineTextAlignment(.center)
                .frame(width: 220)
                .onSubmit { submitPin(host) }
            if let pinError {
                Text(pinError).font(.caption).foregroundStyle(.orange)
            }
            HStack {
                Spacer()
                Button("取消") { pinHost = nil }.keyboardShortcut(.cancelAction)
                Button(pinBusy ? "连接中…" : "连接") { submitPin(host) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(pinBusy || LocalSyncHub.normalizePin(pinInput).count != 6)
            }
        }
        .padding(20)
        .frame(width: 320)
    }

    private func submitPin(_ host: LanHost) {
        guard !pinBusy, LocalSyncHub.normalizePin(pinInput).count == 6 else { return }
        pinBusy = true
        pinError = nil
        sync.pairWithLanHost(host, pin: pinInput) { ok, message in
            pinBusy = false
            if ok {
                pinHost = nil
                pasteResult = message
            } else {
                pinError = message
            }
        }
    }

    // MARK: Devices

    private var devicesSection: some View {
        Section("在线设备") {
            if sync.onlineDevices.isEmpty {
                Text("暂无").foregroundStyle(.secondary)
            } else {
                ForEach(sync.onlineDevices) { dev in
                    HStack {
                        Image(systemName: dev.sourcePlatform.symbol)
                            .foregroundStyle(dev.sourcePlatform.sprocketColor)
                        Text(dev.name)
                        if dev.id == sync.deviceID { Text("本机").font(.caption).foregroundStyle(.secondary) }
                        Spacer()
                        Text(dev.sourcePlatform.label(deviceName: dev.name)).font(.caption).foregroundStyle(.secondary)
                        if dev.id != sync.deviceID {
                            Button("断开") { sync.kickDevice(dev) }
                                .controlSize(.small)
                        }
                    }
                }
            }
        }
    }

    // MARK: Advanced

    @ViewBuilder
    private var advancedContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle("本机作为主机（内置 Hub，无需服务器）", isOn: $sync.hostMode)
            if sync.hostMode {
                HStack {
                    Text("主机端口")
                    TextField("", value: $sync.hostPort, format: .number.grouping(.never))
                        .textFieldStyle(.roundedBorder)
                        .labelsHidden()
                        .frame(width: 80)
                }
                Text("默认 8766，与 Clipline 的 8765 互不冲突。修改后请关闭再开启同步。").font(.caption).foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Hub 地址（可用逗号分隔多个备用）").font(.caption).foregroundStyle(.secondary)
                    TextField("", text: $sync.hubURL, prompt: Text("例如 http://100.x.y.z:8766 或 https://example.com"))
                        .textFieldStyle(.roundedBorder)
                        .labelsHidden()
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("Token").font(.caption).foregroundStyle(.secondary)
                    SecureField("", text: $sync.token, prompt: Text("输入或通过配对码导入"))
                        .textFieldStyle(.roundedBorder)
                        .labelsHidden()
                }
            }
            HStack(spacing: 8) {
                Button("复制诊断信息") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(sync.diagnosticReport(), forType: .string)
                }
                Spacer()
                if sync.hostMode && !sync.e2eeActive {
                    Button("重置 Token（全部下线）", role: .destructive) { confirmReset = true }
                } else if configured {
                    Button("退出同步并清除配对", role: .destructive) { confirmLeave = true }
                }
            }
        }
        .confirmationDialog("重置 Token？", isPresented: $confirmReset) {
            Button("重置并让所有设备下线", role: .destructive) { sync.resetHostToken() }
        } message: {
            Text("所有其它设备会立刻断开，需要重新输入配对码或扫码才能再连接。")
        }
        .confirmationDialog("退出同步？", isPresented: $confirmLeave) {
            Button("退出并清除配对", role: .destructive) { sync.leaveSyncGroup() }
        } message: {
            Text("本机将停止同步，并清除 Hub 地址、Token 与本机保存的端到端密钥。")
        }
    }
}

/// One of the two 「选择本机角色」 cards.
struct SetupCard<Action: View>: View {
    let symbol: String
    let title: String
    let detail: String
    @ViewBuilder var action: () -> Action

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(systemName: symbol).font(.system(size: 20)).foregroundStyle(Color.accentColor)
            Text(title).font(.headline)
            Text(detail).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            action()
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 150, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.04)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
    }
}

/// QR code plus copyable codes for pairing phones and other computers.
struct PairingCard: View {
    @ObservedObject var sync: CrossSync
    @ObservedObject private var reveal = PairingRevealState.shared
    @State private var mode = 0

    private var payload: String {
        if sync.e2eeActive { return sync.pairingCode }
        switch mode {
        case 0: return sync.pairingCode
        case 1: return sync.pairingWebURL
        default: return sync.legacyPairingCode
        }
    }

    var body: some View {
        let ready = !sync.token.trimmingCharacters(in: .whitespaces).isEmpty && (sync.hostMode || !sync.hubURL.isEmpty)
        HStack(alignment: .top, spacing: 16) {
            ZStack {
                RoundedRectangle(cornerRadius: 6).fill(Paper.light)
                    .shadow(color: .black.opacity(0.2), radius: 4, y: 2)
                VStack(spacing: 6) {
                    if ready, !reveal.isRevealed {
                        Rectangle().fill(Color.gray.opacity(0.15)).frame(width: 150, height: 150)
                            .overlay(VStack(spacing: 6) {
                                Image(systemName: "eye.slash").font(.system(size: 22))
                                Text("二维码已隐藏").font(.caption)
                            }.foregroundStyle(.secondary))
                    } else if ready, let qr = CrossSync.makeQRCode(for: payload, size: 150) {
                        Image(nsImage: qr).interpolation(.none).resizable().frame(width: 150, height: 150)
                    } else {
                        Rectangle().fill(Color.gray.opacity(0.15)).frame(width: 150, height: 150)
                            .overlay(Text("先开启主机\n或填写 Hub").font(.caption).multilineTextAlignment(.center).foregroundStyle(.secondary))
                    }
                    Text("PolaClip · 扫我配对").font(.custom("Noteworthy", size: 11).weight(.bold)).foregroundStyle(Paper.inkLight)
                }
                .padding(.top, 8).padding(.bottom, 4)
            }
            .frame(width: 166, height: 190)
            VStack(alignment: .leading, spacing: 8) {
                if sync.e2eeActive {
                    Text("E2EE 邀请链接").font(.caption.weight(.semibold))
                    Text("用 PolaClip 扫码或导入 polaclip://e2ee 链接即可加入；中继只见密文。")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                Picker("", selection: $mode) {
                    Text("PolaClip App").tag(0)
                    Text("浏览器").tag(1)
                    Text("旧版").tag(2)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                Text(mode == 0 ? "用 PolaClip 手机/电脑端扫码，或复制下面的 polaclip:// 配对码。"
                     : mode == 1 ? "手机浏览器扫码即可打开迷你网页收发（Token 放在 # 片段里，不进服务器日志）。"
                     : "兼容 Clipline 时代的 clipsync:// 配对码。")
                    .font(.caption).foregroundStyle(.secondary)
                }
                Text(!ready ? "—" : reveal.isRevealed ? payload : PairingRevealState.maskedPayload)
                    .font(.system(size: 10, design: .monospaced)).lineLimit(3)
                    .textSelection(.disabled)
                if ready { PairingRevealButton(reveal: reveal) }
                // Concealed + not captured by PolaClip + wiped after 60 s (A3).
                Button(sync.e2eeActive ? "复制邀请链接" : "复制配对码") { CrossSync.copySensitivePairing(payload) }
                    .disabled(!ready)
                if !sync.isEnabled && !sync.e2eeActive {
                    Button("本机作为主机并开启同步") {
                        sync.hostMode = true
                        sync.isEnabled = true
                    }
                }
            }
        }
        .padding(.vertical, 4)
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
