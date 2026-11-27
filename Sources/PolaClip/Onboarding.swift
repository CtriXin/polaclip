import AppKit
import ApplicationServices
import Combine
import SwiftUI

/// First-launch, three-step onboarding: environment check, zipper practice
/// pad, cross-device pairing.
@MainActor
final class OnboardingController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private let practice = PracticeModel()
    var onFinish: (() -> Void)?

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

    func show(screen: NSScreen? = nil) {
        let isNew = window == nil
        if window == nil {
            let root = OnboardingView(practice: practice, sync: .shared, settings: .shared) { [weak self] in
                self?.finish()
            }
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 576),
                             styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
            w.titlebarAppearsTransparent = true
            w.title = "欢迎使用 PolaClip"
            w.contentViewController = NSHostingController(rootView: root.polaTint())
            w.isReleasedWhenClosed = false
            w.delegate = self
            window = w
        }
        if let w = window { WindowPlacement.present(w, on: screen, isNew: isNew) }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    private func finish() {
        PolaSettings.shared.onboardingDone = true
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        PolaSettings.shared.onboardingDone = true
        window = nil
        NSApp.setActivationPolicy(.accessory)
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
    let padSize = CGSize(width: 360, height: 250)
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
        case .reversed: return "往回拉超过 20pt，已取消"
        case .horizontalExit: return "横向移出超过 24pt，已取消"
        case .fling: return "甩得太快（>900pt/s），已取消"
        case .mouseDown: return "按下了鼠标键，已取消"
        }
    }
}

struct OnboardingView: View {
    @ObservedObject var practice: PracticeModel
    @ObservedObject var sync: CrossSync
    @ObservedObject var settings: PolaSettings
    var onDone: () -> Void
    @State private var step = 0

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                BrandMark().frame(width: 26, height: 26)
                VStack(alignment: .leading, spacing: 0) {
                    Text("PolaClip 拍立贴").font(.system(size: 18, weight: .bold, design: .rounded))
                    Text(settings.placement == .top ? "在屏幕顶部正中唤出你的跨设备拍立得暗盒" : "从屏幕边缘拉开你的跨设备照片栏")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Spacer()
                StepDots(step: step)
            }
            .padding(.horizontal, 28)
            .padding(.top, 34)
            .padding(.bottom, 14)
            Divider()
            Group {
                switch step {
                case 0: EnvironmentStep(settings: settings)
                case 1: PracticeStep(practice: practice, settings: settings)
                default: PairingStep(sync: sync)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 28)
            .padding(.vertical, 16)
            Divider()
            HStack {
                if step > 0 { Button("上一步") { withAnimation { step -= 1 } } }
                Spacer()
                Button("跳过") { onDone() }.buttonStyle(.borderless)
                Button(step == 2 ? "完成" : "下一步") {
                    if step == 2 { onDone() } else { withAnimation { step += 1 } }
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 14)
        }
        .frame(width: 640, height: 576)
    }
}

struct StepDots: View {
    let step: Int
    var body: some View {
        HStack(spacing: 6) {
            ForEach(0..<3, id: \.self) { i in
                Capsule().fill(i == step ? Paper.accent : Color.primary.opacity(0.15))
                    .frame(width: i == step ? 18 : 7, height: 7)
            }
        }
        .animation(.spring(response: 0.3), value: step)
    }
}

// MARK: Step 1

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
            Text("1 · 一键检查权限与环境").font(.system(size: 15, weight: .semibold))
            CheckRow(ok: accessibility, title: "辅助功能",
                     detail: "可选。用于后续的回车直贴等增强功能；边缘触发、快捷键和复制都无需此权限。",
                     action: accessibility ? nil : ("去授权", {
                         let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
                         _ = AXIsProcessTrustedWithOptions(opts)
                         if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                             NSWorkspace.shared.open(url)
                         }
                     }))
            CheckRow(ok: screenCaptureOK, title: "录屏与截图权限",
                     detail: "用于暗盒右侧红色「截屏快门」直接框选截屏与 OCR 识字，打开开关后实时生效、无需重启。",
                     action: screenCaptureOK ? nil : ("去授权", {
                         _ = CGRequestScreenCaptureAccess()
                         ScreenCaptureAccess.openSystemSettings()
                         ScreenCapturePermissionGuideController.shared.present {
                             screenCaptureOK = true
                         }
                     }))
            CheckRow(ok: screenshotsOK ?? false, title: "截图文件夹",
                     detail: "读取 \(ScreenshotWatcher.screenshotFolder().path) 中的新截图，让它们自动上墙。",
                     action: screenshotsOK == true ? nil : ("检查并授权", {
                         checkScreenshots()
                         if screenshotsOK != true,
                            let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders") {
                             NSWorkspace.shared.open(url)
                         }
                     }))
            CheckRow(ok: loginOn, title: "登录时启动",
                     detail: "开机后边缘触发条就绪。",
                     action: loginOn ? nil : ("开启", {
                         settings.launchAtLogin = true
                         loginOn = settings.launchAtLogin
                         if !loginOn,
                            let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") {
                             NSWorkspace.shared.open(url)
                         }
                     }))
            Spacer(minLength: 4)
            Text("快捷键 \(settings.shortcut.display) 随时打开暗盒。")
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

// MARK: Step 2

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
            VStack(alignment: .leading, spacing: 10) {
                Text("2 · 顶部正中唤出练习").font(.system(size: 15, weight: .semibold))
                Text("把鼠标推到屏幕顶部正中，放慢停稳 \(Int(settings.hoverDwellDelay * 1000))ms，拍立得暗盒就会从刘海下方展开。")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                StateChip(title: "停留 Dwelling \(Int(practice.topProgress * 100))%", on: [.dwelling, .triggered].contains(practice.topState))
                StateChip(title: "展开 Triggered", on: practice.topState == .triggered)
                Text("快速划过、按着鼠标键、刚点过菜单栏都不会误触；拖着文件到顶部正中会 0ms 打开接住。")
                    .font(.caption).foregroundStyle(.secondary)
                if practice.successes > 0 {
                    Label("成功 \(practice.successes) 次\(practice.realEdgeUsed ? "（含真实屏幕顶部）" : "")", systemImage: "checkmark.seal.fill")
                        .foregroundStyle(.green).font(.system(size: 12, weight: .semibold))
                }
                Spacer()
                Text("也可以直接在真实屏幕顶部正中试一次；侧边模式可在 设置 → 触发区域 切换。").font(.caption).foregroundStyle(.secondary)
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
            Text(practice.topState == .triggered ? "✓ 展开！" : "↑ 推到顶部正中停一下")
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .foregroundStyle(practice.topState == .triggered ? .green : .secondary)
                .frame(width: size.width)
                .offset(y: size.height / 2 + 30)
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
            VStack(alignment: .leading, spacing: 10) {
                Text("2 · 拉链手势练习").font(.system(size: 15, weight: .semibold))
                Text("把鼠标移到左边缘停一下，然后沿边缘慢慢向下拉，像拉开拉链。").font(.system(size: 12)).foregroundStyle(.secondary)
                StateChip(title: "待命 Armed", on: [.armed, .pulling, .triggered].contains(practice.state))
                StateChip(title: "拉动 Pulling \(Int(practice.progress * 100))%", on: [.pulling, .triggered].contains(practice.state))
                StateChip(title: "展开 Triggered", on: practice.state == .triggered)
                if let c = practice.lastCancel {
                    Text(c).font(.caption).foregroundStyle(.orange)
                }
                if practice.successes > 0 {
                    Label("成功 \(practice.successes) 次\(practice.realEdgeUsed ? "（含真实屏幕边缘）" : "")", systemImage: "checkmark.seal.fill")
                        .foregroundStyle(.green).font(.system(size: 12, weight: .semibold))
                }
                Spacer()
                Text("也可以直接在真实屏幕\(settings.side.title)边缘试拉。").font(.caption).foregroundStyle(.secondary)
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
            Text(practice.state == .triggered ? "✓ 展开！" : "← 从这里往下拉")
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

// MARK: Step 3

struct PairingStep: View {
    @ObservedObject var sync: CrossSync
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("3 · 跨设备扫码配对").font(.system(size: 15, weight: .semibold))
            Text("在设置 → 跨设备同步里一键创建 E2EE 同步组（默认内置公共中继，同 Wi-Fi 自动局域网 Hub 直连），点「添加新设备」核对 6 位校验码即可绑定多台设备。")
                .font(.system(size: 12)).foregroundStyle(.secondary)
            PairingCard(sync: sync)
            Spacer()
        }
    }
}
