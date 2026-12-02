import AppKit
import ApplicationServices
import Combine
import SwiftUI

/// Navigation state shared between `OnboardingController` and `OnboardingView`
/// so deep links (e.g. "试一下" from What's New) can jump directly to any step.
@MainActor
final class OnboardingNavState: ObservableObject {
    @Published var step: Int = OnboardingStep.permissions.rawValue
}

/// First-launch interactive onboarding:
/// 1. Environment & permissions check (preserved)
/// 2. Top/edge trigger practice + shutter preview
/// 3. Hands-on in-place OCR box selection + Big-Bang tokenization playground
/// 4. Hands-on floating sticky note playground (逐行 | 整段 | 分词 + 逐行即焚)
/// 5. Cross-device E2EE pairing (preserved)
@MainActor
final class OnboardingController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private let practice = PracticeModel()
    private let nav = OnboardingNavState()
    var onFinish: (() -> Void)?
    var onPreviewShutter: (() -> Void)?
    var onPinSampleSticky: (() -> Void)?

    /// The real edge handle reports here too, so pulling the actual screen
    /// edge during onboarding counts as practice.
    func realEdgeEvent(state: EdgeZipperTrigger.State, progress: Double) {
        guard window != nil else { return }
        practice.observe(state: state, progress: progress, fromRealEdge: true)
    }

    /// The real top-centre zone reports here as well.
    func realTopEvent(state: TopCenterTrigger.State, progress: Double) {
        guard window != nil else { return }
        practice.observeTop(state: state, progress: progress)
    }

    var isShowing: Bool { window != nil }

    func applyScreenCaptureProtection(_ hide: Bool) {
        window?.sharingType = ScreenCaptureProtection.sharingType(hide: hide)
    }

    func show(screen: NSScreen? = nil, initialStep: OnboardingStep? = nil) {
        if let initialStep {
            nav.step = initialStep.rawValue
        } else if window == nil {
            nav.step = OnboardingStep.permissions.rawValue
        }
        let isNew = window == nil
        if window == nil {
            let root = OnboardingView(
                practice: practice,
                sync: .shared,
                settings: .shared,
                nav: nav,
                onPreviewShutter: { [weak self] in self?.onPreviewShutter?() },
                onPinSampleSticky: { [weak self] in self?.onPinSampleSticky?() },
                onDone: { [weak self] in self?.finish() }
            )
            let size = NSRect(x: 0, y: 0, width: 700, height: 644)
            let w = NSWindow(contentRect: size,
                             styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
            w.titlebarAppearsTransparent = true
            w.title = L10n.tr("欢迎使用 PolaClip")
            w.sharingType = ScreenCaptureProtection.currentSharingType
            w.contentViewController = NSHostingController(rootView: root.polaTint().polaLocalizedRoot())
            w.isReleasedWhenClosed = false
            w.delegate = self
            window = w
        }
        if let w = window { WindowPlacement.present(w, on: screen, isNew: isNew) }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    private func finish() {
        GuideState.completeOnboarding(settings: .shared)
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        GuideState.completeOnboarding(settings: .shared)
        window = nil
        onFinish?()
    }
}

/// The practice pad's own zipper machine, fed by the pointer over the pad.
@MainActor
final class PracticeModel: ObservableObject {
    @Published var state: EdgeZipperTrigger.State = .idle
    @Published var progress: Double = 0
    @Published var successes = 0
    @Published var lastCancel: String?
    @Published var realEdgeUsed = false
    let padSize = CGSize(width: 360, height: 236)
    private let trigger: EdgeZipperTrigger

    // Top-centre practice: the pad's top strip stands in for the menu bar.
    @Published var topState: TopCenterTrigger.State = .idle
    @Published var topProgress: Double = 0
    static let padMenuBar: CGFloat = 18
    private let topTrigger: TopCenterTrigger
    private var topResetWork: DispatchWorkItem?

    init() {
        // A pretend screen the size of the pad, handle on its left edge over the middle 70%.
        let frame = CGRect(origin: .zero, size: padSize)
        var cfg = EdgeHandleConfig.default
        cfg.handleLength = 0.7
        cfg.hitWidth = 22
        trigger = EdgeZipperTrigger(zones: EdgeGeometry.zones(screens: [frame], config: cfg), pullDistance: 56)
        var top = TopTriggerConfig.default
        top.width = 0.42
        // No hard screen edge to rest against inside a pad: the whole strip counts.
        top.hitHeight = Self.padMenuBar
        topTrigger = TopCenterTrigger(zones: TopGeometry.zones(screens: [frame], menuBarHeights: [Self.padMenuBar], config: top))
    }

    /// The top zone in SwiftUI's top-left coordinates of the pad.
    var topZoneRect: CGRect {
        guard let z = topTrigger.zones.first else { return .zero }
        return CGRect(x: z.minX, y: 0, width: z.maxX - z.minX, height: Self.padMenuBar)
    }

    func feedTop(_ location: CGPoint?, dwell: TimeInterval) {
        topTrigger.dwell = dwell
        let now = ProcessInfo.processInfo.systemUptime
        let p = location.map { CGPoint(x: $0.x, y: padSize.height - $0.y) } ?? CGPoint(x: 9999, y: 9999)
        let events = topTrigger.handle(point: p, time: now, buttonsDown: NSEvent.pressedMouseButtons != 0)
        if events.contains(where: { if case .triggered = $0 { return true } else { return false } }) { succeedTop() }
        syncTop()
    }

    func tickTop() {
        for e in topTrigger.tick(time: ProcessInfo.processInfo.systemUptime) {
            if case .triggered = e { succeedTop() }
        }
        syncTop()
    }

    func observeTop(state: TopCenterTrigger.State, progress: Double) {
        if state == .triggered && topState != .triggered {
            realEdgeUsed = true
            successes += 1
        }
        topState = state
        topProgress = progress
    }

    private func succeedTop() {
        successes += 1
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        topResetWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.topTrigger.reset()
            self?.syncTop()
        }
        topResetWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9, execute: work)
    }

    private func syncTop() {
        topState = topTrigger.state
        topProgress = topTrigger.progress
    }

    var handleRect: CGRect { trigger.zones.first?.hitRect ?? .zero }

    /// `location` is SwiftUI's top-left based point inside the pad.
    func feed(_ location: CGPoint?) {
        guard let location else {
            _ = trigger.handle(point: CGPoint(x: 9999, y: 9999), time: ProcessInfo.processInfo.systemUptime, buttonsDown: false)
            sync()
            return
        }
        let p = CGPoint(x: location.x, y: padSize.height - location.y)
        let events = trigger.handle(point: p, time: ProcessInfo.processInfo.systemUptime,
                                    buttonsDown: NSEvent.pressedMouseButtons != 0)
        for e in events {
            if case .cancelled(let r) = e { lastCancel = Self.describe(r) }
            if case .triggered = e { succeed() }
        }
        sync()
    }

    func tick() {
        for e in trigger.tick(time: ProcessInfo.processInfo.systemUptime) {
            if case .triggered = e { succeed() }
        }
        sync()
    }

    func observe(state: EdgeZipperTrigger.State, progress: Double, fromRealEdge: Bool) {
        self.state = state
        self.progress = progress
        if state == .triggered {
            realEdgeUsed = true
            successes += 1
        }
    }

    private func succeed() {
        successes += 1
        lastCancel = nil
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
            self?.trigger.reset()
            self?.sync()
        }
    }

    private func sync() {
        state = trigger.state
        progress = trigger.progress
    }

    static func describe(_ r: EdgeZipperTrigger.CancelReason) -> String {
        switch r {
        case .reversed: return L10n.tr("往回拉超过 20pt，已取消")
        case .horizontalExit: return L10n.tr("横向移出超过 24pt，已取消")
        case .fling: return L10n.tr("甩得太快（>900pt/s），已取消")
        case .mouseDown: return L10n.tr("按下了鼠标键，已取消")
        }
    }
}

struct OnboardingView: View {
    @ObservedObject var practice: PracticeModel
    @ObservedObject var sync: CrossSync
    @ObservedObject var settings: PolaSettings
    @ObservedObject var nav: OnboardingNavState
    var onPreviewShutter: () -> Void = {}
    var onPinSampleSticky: () -> Void = {}
    var onDone: () -> Void

    private let totalSteps = OnboardingStep.allCases.count

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 10) {
                HStack(spacing: 10) {
                    BrandMark().frame(width: 26, height: 26)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(L10n.tr("PolaClip 拍立贴")).font(.system(size: 18, weight: .bold, design: .rounded))
                        Text(settings.placement == .top ? L10n.tr("在屏幕顶部正中唤出你的跨设备拍立得暗盒") : L10n.tr("从屏幕边缘拉开你的跨设备照片栏"))
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    StepDots(step: nav.step, total: totalSteps) { tapped in
                        withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                            nav.step = tapped
                        }
                    }
                }
                HStack(spacing: 6) {
                    ForEach(OnboardingStep.allCases) { s in
                        let active = s.rawValue == nav.step
                        Button {
                            withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                                nav.step = s.rawValue
                            }
                        } label: {
                            Text("\(s.rawValue + 1). \(s.shortTitle)")
                                .font(.system(size: 11, weight: active ? .semibold : .medium))
                                .foregroundStyle(active ? Color.white : .secondary)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(
                                    Capsule().fill(active ? Paper.accent : Color.primary.opacity(0.06))
                                )
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer()
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, 32)
            .padding(.bottom, 12)
            Divider()
            Group {
                switch OnboardingStep(rawValue: nav.step) ?? .permissions {
                case .permissions:
                    EnvironmentStep(settings: settings)
                case .triggerAndShutter:
                    TriggerAndShutterStep(practice: practice, settings: settings, onPreviewShutter: onPreviewShutter)
                case .ocrBigBang:
                    OCRBigBangPlaygroundStep()
                case .floatingSticky:
                    StickyNotePlaygroundStep(onPinSampleSticky: onPinSampleSticky)
                case .pairing:
                    PairingStep(sync: sync)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 28)
            .padding(.vertical, 16)
            Divider()
            HStack {
                if nav.step > 0 {
                    Button(L10n.tr("上一步")) {
                        withAnimation { nav.step -= 1 }
                    }
                }
                Spacer()
                Button(L10n.tr("跳过")) { onDone() }
                    .buttonStyle(.borderless)
                    .keyboardShortcut(.cancelAction)
                Button(nav.step == totalSteps - 1 ? L10n.tr("开始使用") : L10n.tr("下一步")) {
                    if nav.step >= totalSteps - 1 {
                        onDone()
                    } else {
                        withAnimation { nav.step += 1 }
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(Paper.accent)
                .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 28)
            .padding(.top, 14)
            .padding(.bottom, 18)
        }
        .frame(width: 700, height: 644)
    }
}

struct StepDots: View {
    let step: Int
    var total: Int = OnboardingStep.allCases.count
    var onSelect: ((Int) -> Void)? = nil

    var body: some View {
        HStack(spacing: 6) {
            ForEach(0..<total, id: \.self) { i in
                Capsule().fill(i == step ? Paper.accent : Color.primary.opacity(0.15))
                    .frame(width: i == step ? 18 : 7, height: 7)
                    .contentShape(Rectangle())
                    .onTapGesture { onSelect?(i) }
            }
        }
        .animation(.spring(response: 0.3), value: step)
    }
}

// MARK: Step 1 (Preserved)

struct EnvironmentStep: View {
    @ObservedObject var settings: PolaSettings
    @State private var accessibility = AXIsProcessTrusted()
    @State private var screenCaptureOK = CGPreflightScreenCaptureAccess()
    @State private var checkingScreenCapture = false
    @State private var screenshotsOK: Bool?
    @State private var loginOn = PolaSettings.shared.launchAtLogin
    let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Text(L10n.tr("1 · 一键检查权限与环境")).font(.system(size: 15, weight: .semibold))
                Spacer()
                Button {
                    PermissionsCenterController.shared.present(focus: nil)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "hand.draw")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text(L10n.tr("并排拖拽管理权限…"))
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .foregroundStyle(Color.primary.opacity(0.8))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4.5)
                    .background(Capsule().fill(Color.primary.opacity(0.06)))
                }
                .buttonStyle(.plain)
            }
            CheckRow(ok: accessibility, title: L10n.tr("辅助功能"),
                     detail: L10n.tr("可选。用于后续的回车直贴等增强功能；边缘触发、快捷键和复制都无需此权限。"),
                     action: accessibility ? nil : (L10n.tr("去授权"), {
                         let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
                         _ = AXIsProcessTrustedWithOptions(opts)
                         ScreenCaptureAccess.openAccessibilitySettings()
                         PermissionsCenterController.shared.present(focus: .accessibility)
                     }))
            CheckRow(ok: screenCaptureOK, title: L10n.tr("录屏与截图权限"),
                     detail: L10n.tr("用于暗盒右侧红色「截屏快门」直接框选截屏与 OCR 识字，打开开关后实时生效、无需重启。"),
                     action: screenCaptureOK ? nil : (L10n.tr("去授权"), {
                         _ = CGRequestScreenCaptureAccess()
                         ScreenCaptureAccess.openSystemSettings()
                         ScreenCapturePermissionGuideController.shared.present {
                             screenCaptureOK = true
                         }
                     }))
            CheckRow(ok: screenshotsOK ?? false, title: L10n.tr("截图文件夹"),
                     detail: L10n.fmt("读取 %@ 中的新截图，让它们自动上墙。", String(describing: ScreenshotWatcher.screenshotFolder().path)),
                     action: screenshotsOK == true ? nil : (L10n.tr("检查并授权"), {
                         checkScreenshots()
                         if screenshotsOK != true,
                            let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders") {
                             NSWorkspace.shared.open(url)
                         }
                     }))
            CheckRow(ok: loginOn, title: L10n.tr("登录时启动"),
                     detail: L10n.tr("开机后边缘触发条就绪。"),
                     action: loginOn ? nil : (L10n.tr("开启"), {
                         settings.launchAtLogin = true
                         loginOn = settings.launchAtLogin
                         if !loginOn,
                            let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") {
                             NSWorkspace.shared.open(url)
                         }
                     }))
            Spacer(minLength: 4)
            Text(L10n.fmt("快捷键 %@ 随时打开暗盒。", String(describing: settings.shortcut.display)))
                .font(.caption).foregroundStyle(.secondary)
        }
        .onAppear {
            checkScreenshots()
            refreshScreenCapture()
        }
        .onReceive(timer) { _ in
            accessibility = AXIsProcessTrusted()
            if !screenCaptureOK {
                refreshScreenCapture()
            }
        }
    }

    private func refreshScreenCapture() {
        guard !checkingScreenCapture else { return }
        checkingScreenCapture = true
        Task { @MainActor in
            let ok = await ScreenCaptureAccess.checkLive()
            screenCaptureOK = ok
            checkingScreenCapture = false
        }
    }

    private func checkScreenshots() {
        let folder = ScreenshotWatcher.screenshotFolder()
        screenshotsOK = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) != nil
    }
}

struct CheckRow: View {
    let ok: Bool
    let title: String
    let detail: String
    let action: (String, () -> Void)?

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: ok ? "checkmark.circle.fill" : "circle.dashed")
                .font(.system(size: 20)).foregroundStyle(ok ? .green : .secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(detail).font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if let action { Button(action.0, action: action.1) }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.04)))
    }
}

// MARK: Step 2 (Preserved PracticeStep + Shutter Demo Strip)

private struct TriggerAndShutterStep: View {
    @ObservedObject var practice: PracticeModel
    @ObservedObject var settings: PolaSettings
    let onPreviewShutter: () -> Void
    @State private var shutterPlayedCount = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PracticeStep(practice: practice, settings: settings)
            Divider()
            HStack(spacing: 12) {
                Image(systemName: "camera.aperture")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Paper.accent)
                    .frame(width: 34, height: 34)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Paper.accent.opacity(0.12)))
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.tr("一键截图 & 快门拍照动效"))
                        .font(.system(size: 13, weight: .semibold))
                    Text(L10n.tr("打开暗盒点击右侧红色快门（或系统截图），即可伴随着真实机械快门声自动入盒。"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if shutterPlayedCount > 0 {
                    Label(L10n.tr("已体验"), systemImage: "checkmark.circle.fill")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.green)
                }
                Button(L10n.tr("试拍示例快门")) {
                    shutterPlayedCount += 1
                    onPreviewShutter()
                }
                .buttonStyle(.bordered)
                .tint(Paper.accent)
            }
            .padding(11)
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Color.primary.opacity(0.04)))
        }
    }
}

struct PracticeStep: View {
    @ObservedObject var practice: PracticeModel
    @ObservedObject var settings: PolaSettings
    let ticker = Timer.publish(every: 1.0 / 60, on: .main, in: .common).autoconnect()

    var body: some View {
        if settings.placement == .top { topBody } else { sideBody }
    }

    // MARK: Top-centre practice (default)

    private var topBody: some View {
        HStack(alignment: .top, spacing: 20) {
            topPad
            VStack(alignment: .leading, spacing: 9) {
                Text(L10n.tr("2 · 顶部正中唤出练习")).font(.system(size: 15, weight: .semibold))
                Text(L10n.fmt("把鼠标推到屏幕顶部正中，放慢停稳 %@ms，拍立得暗盒就会从刘海下方展开。", String(describing: Int(settings.hoverDwellDelay * 1000))))
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                StateChip(title: L10n.fmt("停留 Dwelling %@%%", String(describing: Int(practice.topProgress * 100))), on: [.dwelling, .triggered].contains(practice.topState))
                StateChip(title: L10n.tr("展开 Triggered"), on: practice.topState == .triggered)
                Text(L10n.tr("快速划过、按着鼠标键、刚点过菜单栏都不会误触；拖着文件到顶部正中会 0ms 打开接住。"))
                    .font(.caption).foregroundStyle(.secondary)
                if practice.successes > 0 {
                    Label(L10n.fmt("成功 %@ 次%@", String(describing: practice.successes), String(describing: practice.realEdgeUsed ? L10n.tr("（含真实屏幕顶部）") : "")), systemImage: "checkmark.seal.fill")
                        .foregroundStyle(.green).font(.system(size: 12, weight: .semibold))
                }
                Spacer(minLength: 0)
                Text(L10n.tr("也可以直接在真实屏幕顶部正中试一次；侧边模式可在 设置 → 触发区域 切换。")).font(.caption).foregroundStyle(.secondary)
            }
        }
        .onReceive(ticker) { _ in practice.tickTop() }
    }

    private var topPad: some View {
        let size = practice.padSize
        let zone = practice.topZoneRect
        let on = practice.topState == .dwelling || practice.topState == .triggered
        return ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 14).fill(Color.primary.opacity(0.05))
            RoundedRectangle(cornerRadius: 14).strokeBorder(Color.primary.opacity(0.1))
            // Pretend menu bar with a notch in the middle.
            Rectangle().fill(Color.primary.opacity(0.08)).frame(width: size.width, height: PracticeModel.padMenuBar)
                .clipShape(UnevenRoundedRectangle(topLeadingRadius: 14, topTrailingRadius: 14))
            RoundedRectangle(cornerRadius: 5).fill(Color.black.opacity(0.85))
                .frame(width: 64, height: PracticeModel.padMenuBar).offset(x: size.width / 2 - 32)
            // The zone and its dwell fill.
            RoundedRectangle(cornerRadius: 3)
                .strokeBorder(Paper.accent.opacity(0.7), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                .frame(width: zone.width, height: zone.height)
                .offset(x: zone.minX)
            Capsule().fill(Paper.accent)
                .frame(width: max(4, zone.width * practice.topProgress), height: 4)
                .offset(x: zone.midX - zone.width * practice.topProgress / 2, y: zone.maxY + 2)
                .shadow(color: on ? Paper.accent : .clear, radius: 6)
            if practice.topState == .triggered {
                // A miniature tray dropping down.
                RoundedRectangle(cornerRadius: 10).fill(.regularMaterial)
                    .overlay(HStack(spacing: 8) {
                        ForEach(0..<4, id: \.self) { i in
                            RoundedRectangle(cornerRadius: 2).fill(Paper.light).frame(width: 34, height: 41)
                                .shadow(color: .black.opacity(0.2), radius: 2, y: 1)
                                .rotationEffect(.degrees(i.isMultiple(of: 2) ? -1.6 : 1.6))
                        }
                    })
                    .frame(width: 220, height: 64)
                    .offset(x: size.width / 2 - 110, y: PracticeModel.padMenuBar + 6)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            Text(practice.topState == .triggered ? L10n.tr("✓ 展开！") : L10n.tr("↑ 推到顶部正中停一下"))
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .foregroundStyle(practice.topState == .triggered ? .green : .secondary)
                .frame(width: size.width)
                .offset(y: size.height / 2 + 26)
        }
        .animation(.spring(response: 0.25, dampingFraction: 0.8), value: practice.topState)
        .frame(width: size.width, height: size.height)
        .contentShape(Rectangle())
        .onContinuousHover(coordinateSpace: .local) { phase in
            switch phase {
            case .active(let p): practice.feedTop(p, dwell: settings.hoverDwellDelay)
            case .ended: practice.feedTop(nil, dwell: settings.hoverDwellDelay)
            }
        }
    }

    // MARK: Side zipper practice

    private var sideBody: some View {
        HStack(alignment: .top, spacing: 20) {
            pad
            VStack(alignment: .leading, spacing: 9) {
                Text(L10n.tr("2 · 拉链手势练习")).font(.system(size: 15, weight: .semibold))
                Text(L10n.tr("把鼠标移到左边缘停一下，然后沿边缘慢慢向下拉，像拉开拉链。")).font(.system(size: 12)).foregroundStyle(.secondary)
                StateChip(title: L10n.tr("待命 Armed"), on: [.armed, .pulling, .triggered].contains(practice.state))
                StateChip(title: L10n.fmt("拉动 Pulling %@%%", String(describing: Int(practice.progress * 100))), on: [.pulling, .triggered].contains(practice.state))
                StateChip(title: L10n.tr("展开 Triggered"), on: practice.state == .triggered)
                if let c = practice.lastCancel {
                    Text(c).font(.caption).foregroundStyle(.orange)
                }
                if practice.successes > 0 {
                    Label(L10n.fmt("成功 %@ 次%@", String(describing: practice.successes), String(describing: practice.realEdgeUsed ? L10n.tr("（含真实屏幕边缘）") : "")), systemImage: "checkmark.seal.fill")
                        .foregroundStyle(.green).font(.system(size: 12, weight: .semibold))
                }
                Spacer(minLength: 0)
                Text(L10n.fmt("也可以直接在真实屏幕%@边缘试拉。", String(describing: settings.side.title))).font(.caption).foregroundStyle(.secondary)
            }
        }
        .onReceive(ticker) { _ in practice.tick() }
    }

    private var pad: some View {
        let size = practice.padSize
        let hit = practice.handleRect
        // To SwiftUI's top-left coordinates.
        let barTop = size.height - hit.maxY
        return ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 14).fill(Color.primary.opacity(0.05))
            RoundedRectangle(cornerRadius: 14).strokeBorder(Color.primary.opacity(0.1))
            // The handle.
            RoundedRectangle(cornerRadius: 3)
                .fill(practice.state == .idle || practice.state == .cancelled ? Color.primary.opacity(0.18) : Paper.accent)
                .frame(width: 6, height: hit.height)
                .offset(x: 2, y: barTop)
                .shadow(color: practice.state == .idle ? .clear : Paper.accent, radius: 8)
            // The zipper rail.
            if practice.state == .pulling || practice.state == .triggered {
                RoundedRectangle(cornerRadius: 2)
                    .fill(Paper.accent)
                    .frame(width: 4, height: 56 * practice.progress)
                    .offset(x: 12, y: barTop + hit.height / 2)
                    .shadow(color: Paper.accent, radius: 6)
            }
            Text(practice.state == .triggered ? L10n.tr("✓ 展开！") : L10n.tr("← 从这里往下拉"))
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .foregroundStyle(practice.state == .triggered ? .green : .secondary)
                .offset(x: 40, y: size.height / 2 - 10)
        }
        .frame(width: size.width, height: size.height)
        .contentShape(Rectangle())
        .onContinuousHover(coordinateSpace: .local) { phase in
            switch phase {
            case .active(let p): practice.feed(p)
            case .ended: practice.feed(nil)
            }
        }
    }
}

struct StateChip: View {
    let title: String
    let on: Bool
    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(on ? Paper.accent : Color.primary.opacity(0.15)).frame(width: 10, height: 10)
                .shadow(color: on ? Paper.accent : .clear, radius: 5)
            Text(title).font(.system(size: 12.5, weight: .medium, design: .monospaced))
        }
        .animation(.easeOut(duration: 0.15), value: on)
    }
}

// MARK: Step 3 · Hands-On OCR Box Selection + Big-Bang Playground

private struct GuideTokenFrameKey: PreferenceKey {
    static var defaultValue: [Int: CGRect] = [:]
    static func reduce(value: inout [Int: CGRect], nextValue: () -> [Int: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

private struct GuideChipFlowLayout: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? 280
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowH: CGFloat = 0
        for sub in subviews {
            let sz = sub.sizeThatFits(.unspecified)
            if x > 0 && x + sz.width > maxW {
                x = 0
                y += rowH + lineSpacing
                rowH = 0
            }
            rowH = max(rowH, sz.height)
            x += sz.width + spacing
        }
        return CGSize(width: maxW, height: y + rowH)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowH: CGFloat = 0
        for sub in subviews {
            let sz = sub.sizeThatFits(.unspecified)
            if x > bounds.minX && x + sz.width > bounds.maxX {
                x = bounds.minX
                y += rowH + lineSpacing
                rowH = 0
            }
            sub.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(sz))
            rowH = max(rowH, sz.height)
            x += sz.width + spacing
        }
    }
}

private struct OCRBigBangPlaygroundStep: View {
    @State private var selectionRect: CGRect?
    @State private var dragStart: CGPoint?
    @State private var extractedText: String = ""
    @State private var granularity: TokenGranularity = .word
    @State private var tokens: [ExplodedToken] = []
    @State private var selectedIDs: Set<Int> = []
    @State private var tokenFrames: [Int: CGRect] = [:]
    @State private var smearSelecting: Bool?
    @State private var smearedIDs: Set<Int> = []
    @State private var copiedFeedback: String?

    private let cardSize = CGSize(width: 298, height: 244)

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(OnboardingStep.ocrBigBang.fullTitle)
                        .font(.system(size: 15, weight: .semibold))
                    Text(L10n.tr("在左侧拍立得示例图上拖出一个方框，右侧即刻炸开词块；点击或涂抹词块后点「复制选中词」。"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(L10n.tr("看演示")) {
                    runDemoSequence()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(Paper.accent)
            }

            HStack(alignment: .top, spacing: 16) {
                samplePhotoCard
                explodedTokensPane
            }
            .frame(maxHeight: .infinity)

            HStack(spacing: 10) {
                if let copiedFeedback {
                    Label(L10n.fmt("已复制「%@」· 体验闭环完成！", String(describing: copiedFeedback)), systemImage: "checkmark.seal.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.green)
                        .lineLimit(1)
                } else {
                    Text(L10n.tr("提示：示例图完全离线生成，不会污染你的真实剪贴板历史。"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
        }
    }

    private var samplePhotoCard: some View {
        VStack(spacing: 6) {
            ZStack(alignment: .topLeading) {
                // Polaroid warm paper frame
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Paper.light)
                    .shadow(color: .black.opacity(0.14), radius: 7, y: 3)

                VStack(alignment: .leading, spacing: 0) {
                    // Inner photo surface with crisp mock text lines
                    ZStack(alignment: .topLeading) {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [Color(red: 0.14, green: 0.15, blue: 0.18), Color(red: 0.21, green: 0.19, blue: 0.22)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )

                        ForEach(GuideSampleOCRCard.lines) { line in
                            let r = line.normalizedRect
                            HStack(spacing: 6) {
                                Text(line.badge)
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundStyle(Paper.accent)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(Paper.accent.opacity(0.18)))
                                Text(line.text)
                                    .font(.system(size: 11.5, weight: .medium, design: .rounded))
                                    .foregroundStyle(.white.opacity(0.95))
                                    .lineLimit(1)
                            }
                            .frame(width: (cardSize.width - 24) * r.width, alignment: .leading)
                            .offset(
                                x: (cardSize.width - 24) * r.minX,
                                y: (cardSize.height - 44) * r.minY
                            )
                        }

                        if let rect = selectionRect {
                            let w = cardSize.width - 24
                            let h = cardSize.height - 44
                            let px = CGRect(
                                x: rect.minX * w,
                                y: rect.minY * h,
                                width: rect.width * w,
                                height: rect.height * h
                            )
                            Rectangle()
                                .fill(Paper.accent.opacity(0.16))
                                .overlay(
                                    Rectangle()
                                        .strokeBorder(Paper.accent, style: StrokeStyle(lineWidth: 1.8, dash: [5, 3]))
                                )
                                .frame(width: max(8, px.width), height: max(8, px.height))
                                .offset(x: px.minX, y: px.minY)
                        }
                    }
                    .frame(width: cardSize.width - 24, height: cardSize.height - 44)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 2)
                            .onChanged { value in
                                let w = cardSize.width - 24
                                let h = cardSize.height - 44
                                let start = dragStart ?? value.startLocation
                                dragStart = start
                                let r = CGRect(
                                    x: min(start.x, value.location.x) / w,
                                    y: min(start.y, value.location.y) / h,
                                    width: abs(value.location.x - start.x) / w,
                                    height: abs(value.location.y - start.y) / h
                                ).intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
                                selectionRect = r
                            }
                            .onEnded { _ in
                                dragStart = nil
                                if let rect = selectionRect {
                                    applyOCRSelection(rect)
                                }
                            }
                    )
                    .padding(.top, 12)
                    .padding(.horizontal, 12)

                    HStack {
                        Text(selectionRect == nil ? L10n.tr("↘ 按住拖动框选上方任意文字") : L10n.tr("✓ 已框选，可继续重框"))
                            .font(.system(size: 10.5, weight: .medium, design: .rounded))
                            .foregroundStyle(Color(red: 0.35, green: 0.32, blue: 0.30))
                        Spacer()
                        Text("SAMPLE #01")
                            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Color(red: 0.55, green: 0.50, blue: 0.46))
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 8)
                }
            }
            .frame(width: cardSize.width, height: cardSize.height)
        }
    }

    private var explodedTokensPane: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(L10n.tr("分词大爆炸"), systemImage: "sparkles")
                    .font(.system(size: 12.5, weight: .semibold))
                Spacer()
                PolaSegmentedPillTabs(
                    selection: $granularity,
                    options: TokenGranularity.allCases,
                    title: \.title,
                    compact: true
                )
                .onChange(of: granularity) { _, _ in
                    rebuildTokens(autoSelectDefault: false)
                }
            }

            if tokens.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "text.viewfinder")
                        .font(.system(size: 26))
                        .foregroundStyle(Paper.accent.opacity(0.65))
                    Text(L10n.tr("在左侧样图拖框，或点右上角「看演示」"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.04)))
            } else {
                ScrollView(showsIndicators: false) {
                    GuideChipFlowLayout(spacing: 6, lineSpacing: 6) {
                        ForEach(tokens) { tok in
                            let picked = selectedIDs.contains(tok.id)
                            Text(tok.text)
                                .font(.system(size: 12, weight: picked ? .semibold : .medium, design: .rounded))
                                .foregroundStyle(picked ? Color.white : Color.primary)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .fill(picked ? Paper.accent : Color.primary.opacity(0.08))
                                )
                                .background(
                                    GeometryReader { geo in
                                        Color.clear.preference(
                                            key: GuideTokenFrameKey.self,
                                            value: [tok.id: geo.frame(in: .named("guideTokenCanvas"))]
                                        )
                                    }
                                )
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .coordinateSpace(name: "guideTokenCanvas")
                .onPreferenceChange(GuideTokenFrameKey.self) { tokenFrames = $0 }
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .named("guideTokenCanvas"))
                        .onChanged { value in
                            guard let hit = tokenFrames.first(where: { $0.value.contains(value.location) })?.key else { return }
                            if smearSelecting == nil {
                                smearSelecting = !selectedIDs.contains(hit)
                            }
                            guard !smearedIDs.contains(hit), let mode = smearSelecting else { return }
                            smearedIDs.insert(hit)
                            if mode { selectedIDs.insert(hit) } else { selectedIDs.remove(hit) }
                        }
                        .onEnded { _ in
                            smearSelecting = nil
                            smearedIDs.removeAll()
                        }
                )
                .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.04)))

                HStack(spacing: 8) {
                    Text(selectedIDs.isEmpty ? L10n.tr("点击或横向涂抹词块挑选") : L10n.fmt("已选 %@ 块", String(describing: selectedIDs.count)))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if !selectedIDs.isEmpty {
                        Button(L10n.tr("清空")) { selectedIDs.removeAll() }
                            .buttonStyle(.borderless)
                            .font(.caption)
                    }
                    Button(L10n.tr("复制选中词")) {
                        copyPickedTokens()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .tint(Paper.accent)
                    .disabled(selectedIDs.isEmpty)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func applyOCRSelection(_ rect: CGRect) {
        let text = GuideSampleOCRCard.extractText(in: rect)
        extractedText = text
        rebuildTokens(autoSelectDefault: false)
    }

    private func rebuildTokens(autoSelectDefault: Bool) {
        tokens = TextTokenizer.explode(extractedText, granularity: granularity)
        selectedIDs.removeAll()
        if autoSelectDefault {
            // Highlight the OTP code + coffee name so the user immediately sees smart selection.
            for tok in tokens where tok.text == "849201" || tok.text == "Oat" || tok.text == "Latte" {
                selectedIDs.insert(tok.id)
            }
            if selectedIDs.isEmpty, let first = tokens.first {
                selectedIDs.insert(first.id)
            }
        }
    }

    private func runDemoSequence() {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
            selectionRect = GuideSampleOCRCard.defaultDemoRect
        }
        extractedText = GuideSampleOCRCard.extractText(in: GuideSampleOCRCard.defaultDemoRect)
        rebuildTokens(autoSelectDefault: true)
    }

    private func copyPickedTokens() {
        let joined = TextTokenizer.joinSelected(tokens, selectedIDs: selectedIDs)
        guard !joined.isEmpty else { return }
        let pb = AppIdentity.pasteboard
        pb.clearContents()
        pb.setString(joined, forType: .string)
        ClipboardWatcher.ownChangeCount = pb.changeCount
        SoundEngine.shared.playCopyText()
        withAnimation { copiedFeedback = joined }
    }
}

// MARK: Step 4 · Hands-On Floating Sticky Note Playground

private struct StickyNotePlaygroundStep: View {
    let onPinSampleSticky: () -> Void
    @State private var sticky = GuideSampleStickyState()
    @State private var explodeSelected: Set<Int> = []
    @State private var poppedRealSticky = false

    private var explodeTokens: [ExplodedToken] {
        TextTokenizer.explode(sticky.fullParagraph, granularity: .word)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(OnboardingStep.floatingSticky.fullTitle)
                        .font(.system(size: 15, weight: .semibold))
                    Text(L10n.tr("将常用资料贴在桌面最前；支持随时切换「逐行｜整段｜分词」，逐行模式下点一下即复制并燃毁。"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if !sticky.burnedIDs.isEmpty {
                    Button(L10n.tr("重置示例")) {
                        withAnimation(.spring(response: 0.25)) { sticky.reset() }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }

            // Embedded miniature Polaroid sticky card
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label(L10n.tr("📌 桌面置顶便利贴 · 试玩台"), systemImage: "pin.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Paper.accent)
                    Spacer()
                    PolaSegmentedPillTabs(
                        selection: $sticky.mode,
                        options: GuideSampleStickyState.Mode.allCases,
                        title: \.title,
                        compact: true
                    )
                }

                Divider()

                switch sticky.mode {
                case .lines:
                    VStack(spacing: 8) {
                        ForEach(sticky.allLines) { item in
                            let burned = sticky.burnedIDs.contains(item.id)
                            HStack(spacing: 10) {
                                Text(item.label)
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(burned ? .secondary : Paper.accent)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2.5)
                                    .background(Capsule().fill((burned ? Color.secondary : Paper.accent).opacity(0.14)))
                                Text(item.value)
                                    .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                                    .strikethrough(burned, color: .secondary)
                                    .foregroundStyle(burned ? .secondary : .primary)
                                Spacer()
                                if burned {
                                    Label(L10n.tr("已复制即焚"), systemImage: "flame.fill")
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(.orange)
                                } else {
                                    Button(L10n.tr("点我复制并即焚")) {
                                        if let copied = sticky.copyAndBurn(lineID: item.id) {
                                            writeSilentlyToClipboard(copied)
                                        }
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                    .tint(Paper.accent)
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(RoundedRectangle(cornerRadius: 9).fill(Color.primary.opacity(burned ? 0.025 : 0.05)))
                            .opacity(burned ? 0.65 : 1)
                        }
                    }
                    .animation(.spring(response: 0.25, dampingFraction: 0.85), value: sticky.burnedIDs)

                case .paragraph:
                    VStack(alignment: .leading, spacing: 10) {
                        Text(sticky.fullParagraph)
                            .font(.system(size: 12.5, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                            .background(RoundedRectangle(cornerRadius: 9).fill(Color.primary.opacity(0.05)))
                        HStack {
                            Spacer()
                            Button(L10n.tr("一键复制整段")) {
                                sticky.lastCopied = L10n.tr("整段内容")
                                writeSilentlyToClipboard(sticky.fullParagraph)
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .tint(Paper.accent)
                        }
                    }

                case .explode:
                    VStack(alignment: .leading, spacing: 8) {
                        ScrollView(showsIndicators: false) {
                            GuideChipFlowLayout(spacing: 6, lineSpacing: 6) {
                                ForEach(explodeTokens) { tok in
                                    let picked = explodeSelected.contains(tok.id)
                                    Button {
                                        if picked { explodeSelected.remove(tok.id) } else { explodeSelected.insert(tok.id) }
                                    } label: {
                                        Text(tok.text)
                                            .font(.system(size: 12, weight: picked ? .semibold : .medium, design: .rounded))
                                            .foregroundStyle(picked ? Color.white : Color.primary)
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 4.5)
                                            .background(RoundedRectangle(cornerRadius: 7).fill(picked ? Paper.accent : Color.primary.opacity(0.08)))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(height: 112)
                        .background(RoundedRectangle(cornerRadius: 9).fill(Color.primary.opacity(0.04)))

                        HStack {
                            Text(L10n.tr("点选任意词块即可快速拼词复制"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button(L10n.tr("复制选中词")) {
                                let text = TextTokenizer.joinSelected(explodeTokens, selectedIDs: explodeSelected)
                                guard !text.isEmpty else { return }
                                sticky.lastCopied = text
                                writeSilentlyToClipboard(text)
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .tint(Paper.accent)
                            .disabled(explodeSelected.isEmpty)
                        }
                    }
                }
            }
            .padding(14)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.primary.opacity(0.035))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(Paper.accent.opacity(0.28), lineWidth: 1)
                    )
            )

            Spacer(minLength: 0)

            HStack {
                if let last = sticky.lastCopied {
                    Label(L10n.fmt("已复制：%@%@", String(describing: last), String(describing: sticky.isAllBurned ? L10n.tr("（本张全部焚毁 ✓）") : "")), systemImage: "checkmark.circle.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.green)
                        .lineLimit(1)
                } else {
                    Text(L10n.tr("提示：也可在暗盒里把卡片拖入下方虚线框贴成桌面置顶便利贴。"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(poppedRealSticky ? L10n.tr("已弹出桌面便利贴 ✓") : L10n.tr("弹出一张真实悬浮便利贴试玩")) {
                    poppedRealSticky = true
                    onPinSampleSticky()
                }
                .buttonStyle(.bordered)
                .tint(Paper.accent)
            }
        }
    }

    private func writeSilentlyToClipboard(_ text: String) {
        let pb = AppIdentity.pasteboard
        pb.clearContents()
        pb.setString(text, forType: .string)
        ClipboardWatcher.ownChangeCount = pb.changeCount
        SoundEngine.shared.playCopyText()
    }
}

// MARK: Step 5 (Preserved PairingStep)

struct PairingStep: View {
    @ObservedObject var sync: CrossSync
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(OnboardingStep.pairing.fullTitle).font(.system(size: 15, weight: .semibold))
            Text(L10n.tr("在设置 → 跨设备同步里一键创建 E2EE 同步组（默认内置公共中继，同 Wi-Fi 自动局域网 Hub 直连），点「添加新设备」核对 6 位校验码即可绑定多台设备。"))
                .font(.system(size: 12)).foregroundStyle(.secondary)
            PairingCard(sync: sync)
            Spacer()
        }
    }
}
