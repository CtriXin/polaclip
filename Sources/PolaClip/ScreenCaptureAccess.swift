import AppKit
import ScreenCaptureKit
import SwiftUI
import UserNotifications

/// Live macOS Screen Recording permission check + unified side-by-side Permissions Center
/// with Finder-compatible `.app` drag-to-authorize and top-right notification spotlight ring.
///
/// `CGPreflightScreenCaptureAccess()` caches `false` for the lifetime of a running process
/// even after the user enables PolaClip in System Settings › 录屏与系统录音. Querying
/// `SCShareableContent` hits `tccd` live so enabling the toggle takes effect immediately
/// without restarting PolaClip (and registers the app in the System Settings list).
enum ScreenCaptureAccess {
    /// Checks Screen Recording permission live without relying solely on the cached preflight.
    static func checkLive() async -> Bool {
        if CGPreflightScreenCaptureAccess() { return true }
        do {
            _ = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            return true
        } catch {
            return false
        }
    }

    static func openSystemSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    static func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    static func openNotificationSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    /// True only when running inside a real `.app` bundle (avoids `UNUserNotificationCenter` crash in CLI / `swift test`).
    static var hasAppBundleForNotifications: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    static func notificationAuthorizationStatus() async -> UNAuthorizationStatus {
        guard hasAppBundleForNotifications else { return .notDetermined }
        return await withCheckedContinuation { cont in
            UNUserNotificationCenter.current().getNotificationSettings { settings in
                cont.resume(returning: settings.authorizationStatus)
            }
        }
    }

    @MainActor
    static func relaunchApp() {
        let bundleURL = Bundle.main.bundleURL
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: bundleURL, configuration: cfg) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }
}

// MARK: - 4-Direction Smart Docking & Top-Right Spotlight Geometry (pure & testable)

enum GuideDockEdge: Equatable, CaseIterable {
    case bottom, right, left, top

    /// SF Symbol arrow pointing from the companion card straight toward System Settings.
    var arrowSymbol: String {
        switch self {
        case .bottom: return "arrow.up"
        case .right: return "arrow.left"
        case .left: return "arrow.right"
        case .top: return "arrow.down"
        }
    }

    var shortInstruction: String {
        switch self {
        case .bottom: return L10n.tr("按住上方图标往上拖进「系统设置」列表")
        case .right: return L10n.tr("按住上方图标直接拖进左侧列表")
        case .left: return L10n.tr("按住上方图标直接拖进右侧列表")
        case .top: return L10n.tr("按住上方图标往下拖进「系统设置」列表")
        }
    }
}

struct GuideDockResult: Equatable {
    let frame: CGRect
    let edge: GuideDockEdge
}

enum PermissionGuidePlacement {
    static let gap: CGFloat = 12
    static let screenMargin: CGFloat = 12

    /// Chooses the cleanest side around `anchor` (System Settings window) in Cocoa coordinates,
    /// preferring `preferredOrder` (defaults to `.bottom -> .right -> .left -> .top` for legacy
    /// horizontal strip callers, or `.right -> .left -> .bottom -> .top` for the side-by-side
    /// Permissions Center card).
    static func bestPlacement(
        anchor: CGRect,
        panelSize: CGSize,
        visibleFrame: CGRect,
        occludingRects: [CGRect] = [],
        preferredOrder: [GuideDockEdge] = [.bottom, .right, .left, .top],
        alignTopForSides: Bool = false
    ) -> GuideDockResult {
        let safe = visibleFrame.insetBy(dx: screenMargin, dy: screenMargin)
        let order = preferredOrder.isEmpty ? [.bottom, .right, .left, .top] : preferredOrder

        func clampX(_ raw: CGFloat) -> CGFloat {
            let maxX = max(safe.minX, safe.maxX - panelSize.width)
            return min(max(raw, safe.minX), maxX)
        }
        func clampY(_ raw: CGFloat) -> CGFloat {
            let maxY = max(safe.minY, safe.maxY - panelSize.height)
            return min(max(raw, safe.minY), maxY)
        }

        // System Settings puts the Privacy list in the right ~62% of its window.
        let listMidX = anchor.minX + anchor.width * 0.64

        func sideY() -> CGFloat {
            if alignTopForSides {
                return clampY(anchor.maxY - panelSize.height)
            }
            return clampY(anchor.midY - panelSize.height / 2)
        }

        func candidate(for edge: GuideDockEdge) -> (frame: CGRect, fits: Bool) {
            switch edge {
            case .bottom:
                let y = anchor.minY - gap - panelSize.height
                let fits = y >= safe.minY && safe.width >= panelSize.width
                let x = clampX(listMidX - panelSize.width / 2)
                return (CGRect(x: x.rounded(), y: y.rounded(), width: panelSize.width, height: panelSize.height), fits)
            case .right:
                let x = anchor.maxX + gap
                let fits = x + panelSize.width <= safe.maxX && safe.height >= panelSize.height
                return (CGRect(x: x.rounded(), y: sideY().rounded(), width: panelSize.width, height: panelSize.height), fits)
            case .left:
                let x = anchor.minX - gap - panelSize.width
                let fits = x >= safe.minX && safe.height >= panelSize.height
                return (CGRect(x: x.rounded(), y: sideY().rounded(), width: panelSize.width, height: panelSize.height), fits)
            case .top:
                let y = anchor.maxY + gap
                let fits = y + panelSize.height <= safe.maxY && safe.width >= panelSize.width
                let x = clampX(listMidX - panelSize.width / 2)
                return (CGRect(x: x.rounded(), y: y.rounded(), width: panelSize.width, height: panelSize.height), fits)
            }
        }

        func occlusionArea(of rect: CGRect) -> CGFloat {
            var total: CGFloat = 0
            for occ in occludingRects {
                let inter = rect.intersection(occ)
                if !inter.isNull && inter.width > 0 && inter.height > 0 {
                    total += inter.width * inter.height
                }
            }
            return total
        }

        var fitting: [(edge: GuideDockEdge, frame: CGRect, occlusion: CGFloat)] = []
        for edge in order {
            let c = candidate(for: edge)
            if c.fits {
                let occ = occlusionArea(of: c.frame)
                if occ == 0 {
                    return GuideDockResult(frame: c.frame, edge: edge)
                }
                fitting.append((edge, c.frame, occ))
            }
        }

        if let best = fitting.min(by: { $0.occlusion < $1.occlusion }) {
            return GuideDockResult(frame: best.frame, edge: best.edge)
        }

        // Last-resort fallback when System Settings fills almost the entire screen:
        // float cleanly at top-right (side-by-side mode) or bottom-right inside visibleFrame.
        let fallbackY = alignTopForSides ? max(safe.minY, safe.maxY - panelSize.height) : safe.minY
        let fallback = CGRect(
            x: max(safe.minX, safe.maxX - panelSize.width).rounded(),
            y: fallbackY.rounded(),
            width: panelSize.width,
            height: panelSize.height
        )
        return GuideDockResult(frame: fallback, edge: .right)
    }

    /// Computes the Cocoa frame for the click-through glowing spotlight ring around macOS's
    /// top-right notification permission banner (`NotificationCenter` banner sits ~10 pt below
    /// the menu bar, ~12 pt from the right screen edge, ~344 × 74 pt).
    static func topRightNotificationSpotlightRect(for visibleFrame: CGRect) -> CGRect {
        let width: CGFloat = min(378, max(280, visibleFrame.width - 24))
        let height: CGFloat = 104
        let x = (visibleFrame.maxX - width - 6).rounded()
        let y = (visibleFrame.maxY - height - 4).rounded()
        return CGRect(x: x, y: y, width: width, height: height)
    }

    /// Queries macOS WindowServer for the frontmost System Settings window bounds (in Cocoa
    /// bottom-left coordinates) plus any higher-Z windows that could occlude a docked side.
    /// `kCGWindowBounds` and `kCGWindowOwnerPID` are readable even without Screen Recording access.
    @MainActor
    static func systemSettingsAnchor(excludingPID ownPID: pid_t) -> (anchor: CGRect, screen: NSScreen, occluding: [CGRect])? {
        guard let sysApp = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences").first else {
            return nil
        }
        let sysPID = sysApp.processIdentifier
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        let primaryMaxY = NSScreen.screens.first?.frame.maxY ?? NSScreen.main?.frame.maxY ?? 0
        func toCocoa(_ cgRect: CGRect) -> CGRect {
            CGRect(x: cgRect.origin.x, y: primaryMaxY - cgRect.origin.y - cgRect.height,
                   width: cgRect.width, height: cgRect.height)
        }

        var above: [CGRect] = []
        for info in list {
            let layer = (info[kCGWindowLayer as String] as? Int) ?? 0
            guard layer == 0 else { continue }
            guard let pid = info[kCGWindowOwnerPID as String] as? pid_t,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let cgRect = CGRect(dictionaryRepresentation: boundsDict),
                  cgRect.width >= 120, cgRect.height >= 120 else { continue }
            let cocoaRect = toCocoa(cgRect)
            if pid == sysPID {
                let screen = NSScreen.screens.first { $0.frame.intersects(cocoaRect) } ?? NSScreen.main ?? NSScreen.screens[0]
                return (cocoaRect, screen, above)
            }
            if pid != ownPID {
                above.append(cocoaRect)
            }
        }
        return nil
    }
}

// MARK: - Top-Right Notification Banner Spotlight Ring (Click-Through)

/// Draws a luminous white rounded spotlight ring around macOS's top-right system notification
/// authorization banner so the user's eye snaps straight to the Allow button without blocking clicks.
@MainActor
final class NotificationSpotlightController {
    static let shared = NotificationSpotlightController()

    private var panel: NSPanel?
    private var autoDismissWork: DispatchWorkItem?

    func show(duration: TimeInterval = 12) {
        autoDismissWork?.cancel()

        // macOS always posts system notification banners on the primary menu-bar screen (NSScreen.screens.first).
        let screen = NSScreen.screens.first ?? NSScreen.main
        guard let screen else { return }
        let frame = PermissionGuidePlacement.topRightNotificationSpotlightRect(for: screen.visibleFrame)

        if let existing = panel {
            existing.setFrame(frame, display: true)
            existing.alphaValue = 1
            existing.orderFrontRegardless()
        } else {
            let host = NSHostingController(rootView: NotificationSpotlightRingView())
            host.sizingOptions = []
            let p = NSPanel(
                contentRect: frame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = false
            p.ignoresMouseEvents = true
            p.hidesOnDeactivate = false
            p.level = .screenSaver
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
            p.sharingType = ScreenCaptureProtection.currentSharingType
            p.contentViewController = host
            p.setFrame(frame, display: true)
            p.alphaValue = 0
            p.orderFrontRegardless()
            self.panel = p

            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.22
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                p.animator().alphaValue = 1
            }
        }

        let work = DispatchWorkItem { [weak self] in
            self?.dismiss()
        }
        autoDismissWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }

    func dismiss() {
        autoDismissWork?.cancel()
        autoDismissWork = nil
        guard let p = panel else { return }
        panel = nil
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.22
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            p.animator().alphaValue = 0
        }, completionHandler: {
            Task { @MainActor in p.orderOut(nil) }
        })
    }

    func applyScreenCaptureProtection(_ hide: Bool) {
        panel?.sharingType = ScreenCaptureProtection.sharingType(hide: hide)
    }
}

private struct NotificationSpotlightRingView: View {
    @State private var pulse = false

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(Color.white.opacity(pulse ? 0.96 : 0.72), lineWidth: 3)
                .shadow(color: Color.white.opacity(pulse ? 0.72 : 0.38), radius: pulse ? 10 : 5)
                .shadow(color: Color.black.opacity(0.32), radius: 6, y: 2)
                .padding(8)
                .scaleEffect(pulse ? 1.008 : 0.994)
                .animation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true), value: pulse)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { pulse = true }
    }
}

// MARK: - Unified Guided Permissions Center

enum PolaPermissionKind: String, CaseIterable, Identifiable {
    case screenCapture
    case accessibility
    case notifications

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .screenCapture: return "rectangle.inset.filled.and.person.filled"
        case .accessibility: return "accessibility"
        case .notifications: return "bell"
        }
    }

    var title: String {
        switch self {
        case .screenCapture: return L10n.tr("录屏与系统录音")
        case .accessibility: return L10n.tr("辅助功能")
        case .notifications: return L10n.tr("系统通知")
        }
    }

    var subtitle: String {
        switch self {
        case .screenCapture:
            return L10n.tr("用于暗盒「一键截屏快门」框选截屏与原位 OCR 识字，打开即生效。")
        case .accessibility:
            return L10n.tr("可选。用于增强全局快捷键与直贴；日常滑边唤出与复制无需此权限。")
        case .notifications:
            return L10n.tr("允许在屏幕右上角提示跨设备同步状态、验证码到达与新版本就绪。")
        }
    }

    /// True when macOS System Settings accepts dragging `PolaClip.app` straight into its Privacy list.
    var supportsAppDragIntoSettings: Bool {
        self == .screenCapture || self == .accessibility
    }
}

@MainActor
final class PermissionsCenterModel: ObservableObject {
    @Published var screenCaptureGranted = CGPreflightScreenCaptureAccess()
    @Published var accessibilityGranted = AXIsProcessTrusted()
    @Published var notificationStatus: UNAuthorizationStatus = .notDetermined
    @Published var activeFocus: PolaPermissionKind? = nil
    @Published var systemSettingsDocked = false
    @Published var edge: GuideDockEdge = .right
    @Published var dragging = false
    @Published var spotlightActive = false

    var notificationsGranted: Bool {
        notificationStatus == .authorized || notificationStatus == .provisional
    }

    var grantedCount: Int {
        (screenCaptureGranted ? 1 : 0) + (accessibilityGranted ? 1 : 0) + (notificationsGranted ? 1 : 0)
    }

    func isGranted(_ kind: PolaPermissionKind) -> Bool {
        switch kind {
        case .screenCapture: return screenCaptureGranted
        case .accessibility: return accessibilityGranted
        case .notifications: return notificationsGranted
        }
    }
}

/// Borderless, non-activating side-by-side Permissions Center panel.
/// Automatically pairs beside macOS System Settings (right edge, top-aligned) with a large
/// Finder-compatible draggable PolaClip icon and a top-right spotlight ring for Notifications.
/// Never switches `NSApp.setActivationPolicy` (zero macOS menu bar jump).
@MainActor
final class PermissionsCenterController: NSObject {
    static let shared = PermissionsCenterController()

    static let panelSize = NSSize(width: 424, height: 448)
    let model = PermissionsCenterModel()
    private var panel: NSPanel?
    private var pollTimer: Timer?
    private var trackTimer: Timer?
    private var onScreenCaptureGranted: (() -> Void)?
    private var checking = false
    private var autoDismissOnScreenCaptureGrant = false

    func present(
        focus: PolaPermissionKind? = nil,
        autoDismissOnScreenCaptureGrant: Bool = false,
        onScreenCaptureGranted: (() -> Void)? = nil
    ) {
        if let onScreenCaptureGranted {
            self.onScreenCaptureGranted = onScreenCaptureGranted
        }
        self.autoDismissOnScreenCaptureGrant = autoDismissOnScreenCaptureGrant
        if let focus {
            model.activeFocus = focus
        }

        if let existing = panel {
            reposition(animated: false)
            existing.orderFrontRegardless()
            startTimers()
            Task { await refreshStatuses() }
            return
        }

        let content = PermissionsCenterCardView(
            model: model,
            appURL: Bundle.main.bundleURL,
            onGrant: { [weak self] kind in self?.triggerGrant(for: kind) },
            onOpenPane: { [weak self] kind in self?.openSettingsPane(for: kind) },
            onRevealFinder: {
                NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
            },
            onRelaunch: { ScreenCaptureAccess.relaunchApp() },
            onClose: { [weak self] in self?.dismiss() }
        )
        .frame(width: Self.panelSize.width, height: Self.panelSize.height)
        .polaTint()
        .polaLocalizedRoot()

        let hc = NSHostingController(rootView: content)
        hc.sizingOptions = []

        let p = NSPanel(
            contentRect: NSRect(origin: .zero, size: Self.panelSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.isMovable = true
        p.isMovableByWindowBackground = true
        p.hidesOnDeactivate = false
        p.level = .floating
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        p.sharingType = ScreenCaptureProtection.currentSharingType
        p.contentViewController = hc
        p.setContentSize(Self.panelSize)

        self.panel = p
        reposition(animated: false)
        p.orderFrontRegardless()
        startTimers()
        Task { await refreshStatuses() }

        // System Settings may take ~300ms to appear after URL launch; re-dock beside it cleanly.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            self?.reposition(animated: true)
        }
    }

    func dismiss() {
        pollTimer?.invalidate()
        pollTimer = nil
        trackTimer?.invalidate()
        trackTimer = nil
        checking = false
        model.spotlightActive = false
        NotificationSpotlightController.shared.dismiss()
        panel?.orderOut(nil)
        panel = nil
        onScreenCaptureGranted = nil
        autoDismissOnScreenCaptureGrant = false
    }

    func applyScreenCaptureProtection(_ hide: Bool) {
        panel?.sharingType = ScreenCaptureProtection.sharingType(hide: hide)
        NotificationSpotlightController.shared.applyScreenCaptureProtection(hide)
    }

    private func openSettingsPane(for kind: PolaPermissionKind) {
        model.activeFocus = kind
        model.spotlightActive = false
        NotificationSpotlightController.shared.dismiss()
        switch kind {
        case .screenCapture:
            ScreenCaptureAccess.openSystemSettings()
        case .accessibility:
            ScreenCaptureAccess.openAccessibilitySettings()
        case .notifications:
            ScreenCaptureAccess.openNotificationSettings()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            self?.reposition(animated: true)
        }
    }

    private func triggerGrant(for kind: PolaPermissionKind) {
        model.activeFocus = kind
        switch kind {
        case .screenCapture:
            model.spotlightActive = false
            NotificationSpotlightController.shared.dismiss()
            _ = CGRequestScreenCaptureAccess()
            ScreenCaptureAccess.openSystemSettings()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                self?.reposition(animated: true)
            }
        case .accessibility:
            model.spotlightActive = false
            NotificationSpotlightController.shared.dismiss()
            let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(opts)
            ScreenCaptureAccess.openAccessibilitySettings()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                self?.reposition(animated: true)
            }
        case .notifications:
            Task { @MainActor [weak self] in
                guard let self else { return }
                let status = await ScreenCaptureAccess.notificationAuthorizationStatus()
                self.model.notificationStatus = status
                if status == .denied {
                    ScreenCaptureAccess.openNotificationSettings()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                        self?.reposition(animated: true)
                    }
                    return
                }
                guard ScreenCaptureAccess.hasAppBundleForNotifications else {
                    ScreenCaptureAccess.openNotificationSettings()
                    return
                }
                // Highlight the top-right notification banner with a click-through white spotlight ring.
                self.model.spotlightActive = true
                NotificationSpotlightController.shared.show(duration: 14)
                UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { [weak self] _, _ in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        await self.refreshStatuses()
                        if self.model.notificationsGranted {
                            self.model.spotlightActive = false
                            NotificationSpotlightController.shared.dismiss()
                        }
                    }
                }
            }
        }
    }

    private func startTimers() {
        pollTimer?.invalidate()
        let pt = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.refreshStatuses()
            }
        }
        RunLoop.main.add(pt, forMode: .common)
        pollTimer = pt

        trackTimer?.invalidate()
        let tt = Timer(timeInterval: 0.16, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.reposition(animated: true) }
        }
        RunLoop.main.add(tt, forMode: .common)
        trackTimer = tt
    }

    private func refreshStatuses() async {
        guard panel != nil, !checking else { return }
        checking = true
        defer { checking = false }

        let ax = AXIsProcessTrusted()
        if model.accessibilityGranted != ax { model.accessibilityGranted = ax }

        let notif = await ScreenCaptureAccess.notificationAuthorizationStatus()
        if model.notificationStatus != notif {
            model.notificationStatus = notif
            if model.notificationsGranted {
                model.spotlightActive = false
                NotificationSpotlightController.shared.dismiss()
            }
        }

        let sc = await ScreenCaptureAccess.checkLive()
        let wasGranted = model.screenCaptureGranted
        if model.screenCaptureGranted != sc { model.screenCaptureGranted = sc }
        if sc && !wasGranted, let cb = onScreenCaptureGranted {
            onScreenCaptureGranted = nil
            if autoDismissOnScreenCaptureGrant {
                dismiss()
            }
            cb()
        }
    }

    private func reposition(animated: Bool) {
        guard let p = panel, !model.dragging else { return }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let target: GuideDockResult
        if let found = PermissionGuidePlacement.systemSettingsAnchor(excludingPID: ownPID) {
            if !model.systemSettingsDocked { model.systemSettingsDocked = true }
            target = PermissionGuidePlacement.bestPlacement(
                anchor: found.anchor,
                panelSize: Self.panelSize,
                visibleFrame: found.screen.visibleFrame,
                occludingRects: found.occluding,
                preferredOrder: [.right, .left, .bottom, .top],
                alignTopForSides: true
            )
        } else {
            if model.systemSettingsDocked { model.systemSettingsDocked = false }
            // Only center on initial placement when System Settings isn't open (preserve manual drag).
            if p.frame.origin != .zero { return }
            let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }
                ?? NSScreen.main ?? NSScreen.screens[0]
            let vis = screen.visibleFrame
            let frame = CGRect(
                x: (vis.midX - Self.panelSize.width / 2).rounded(),
                y: (vis.midY - Self.panelSize.height / 2).rounded(),
                width: Self.panelSize.width,
                height: Self.panelSize.height
            )
            target = GuideDockResult(frame: frame, edge: .right)
        }

        if model.edge != target.edge {
            model.edge = target.edge
        }
        let cur = p.frame
        if abs(cur.origin.x - target.frame.origin.x) > 1.5 || abs(cur.origin.y - target.frame.origin.y) > 1.5 {
            if animated && cur.origin != .zero {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.18
                    ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    p.animator().setFrame(target.frame, display: true)
                }
            } else {
                p.setFrame(target.frame, display: true)
            }
        }
    }
}

/// Preserved public entry point used across `EdgeDrawer` and `Onboarding`;
/// delegates seamlessly to the unified side-by-side `PermissionsCenterController`.
@MainActor
final class ScreenCapturePermissionGuideController: NSObject {
    static let shared = ScreenCapturePermissionGuideController()

    func present(onGranted: @escaping () -> Void) {
        PermissionsCenterController.shared.present(
            focus: .screenCapture,
            autoDismissOnScreenCaptureGrant: true,
            onScreenCaptureGranted: onGranted
        )
    }

    func dismiss() {
        PermissionsCenterController.shared.dismiss()
    }
}

// MARK: - Unified Permissions Center Card View (Clean Light / Dark Companion Sheet)

struct PermissionsCenterCardView: View {
    @ObservedObject var model: PermissionsCenterModel
    let appURL: URL
    let onGrant: (PolaPermissionKind) -> Void
    let onOpenPane: (PolaPermissionKind) -> Void
    let onRevealFinder: () -> Void
    let onRelaunch: () -> Void
    let onClose: () -> Void
    var enableAmbientPulse: Bool = true
    @Environment(\.colorScheme) private var scheme
    @State private var pulse = false

    private var surfaceFill: Color {
        scheme == .dark ? Color(red: 0.145, green: 0.148, blue: 0.156) : Color(red: 0.968, green: 0.970, blue: 0.974)
    }

    private var islandFill: Color {
        scheme == .dark ? Color(red: 0.185, green: 0.190, blue: 0.200) : Color.white
    }

    private var showDragHint: Bool {
        if model.spotlightActive { return false }
        if model.systemSettingsDocked { return true }
        if let f = model.activeFocus, f.supportsAppDragIntoSettings, !model.isGranted(f) { return true }
        return false
    }

    private var guidanceHintText: String {
        if model.spotlightActive {
            return L10n.tr("请点击屏幕右上角白框内横幅，选择「允许」")
        }
        if showDragHint {
            return model.edge.shortInstruction
        }
        return L10n.tr("点击「去授权…」，可把上方图标直接拖进左侧系统设置列表")
    }

    private var guidanceHintSymbol: String {
        if model.spotlightActive { return "arrow.up.right" }
        if showDragHint { return model.edge.arrowSymbol }
        return "hand.draw"
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            VStack(spacing: 0) {
                // Hero: large Finder-draggable PolaClip app icon
                DraggableAppBundleTile(
                    appURL: appURL,
                    iconSize: 72,
                    showDragCaption: false,
                    onDragStateChange: { model.dragging = $0 }
                )
                .frame(width: 82, height: 82)
                .scaleEffect(model.dragging ? 0.94 : 1.0)
                .shadow(color: .black.opacity(scheme == .dark ? 0.42 : 0.16), radius: 12, y: 6)
                .animation(.easeOut(duration: 0.14), value: model.dragging)
                .help(L10n.tr("按住直接把 PolaClip 图标拖进系统设置隐私列表"))
                .padding(.top, 20)

                Text(L10n.tr("管理权限"))
                    .font(.system(size: 21, weight: .bold))
                    .foregroundStyle(Color.primary)
                    .padding(.top, 8)

                // Contextual live guidance pill (drag direction toward System Settings, or top-right spotlight cue)
                HStack(spacing: 5) {
                    Image(systemName: guidanceHintSymbol)
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(model.spotlightActive || showDragHint ? Color.primary.opacity(0.78) : Color.secondary)
                        .offset(
                            x: showDragHint && model.edge == .right ? (pulse ? -2.5 : 1)
                                : (showDragHint && model.edge == .left ? (pulse ? 2.5 : -1) : 0),
                            y: model.spotlightActive ? (pulse ? -1.5 : 1) : 0
                        )
                        .animation(.easeInOut(duration: 0.85).repeatForever(autoreverses: true), value: pulse)
                    Text(guidanceHintText)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Color.primary.opacity(showDragHint || model.spotlightActive ? 0.80 : 0.56))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 5)
                .background(
                    Capsule().fill(
                        Color.primary.opacity(showDragHint || model.spotlightActive ? (scheme == .dark ? 0.12 : 0.065) : (scheme == .dark ? 0.07 : 0.04))
                    )
                )
                .padding(.top, 7)

                // Unified rounded permission list island (concentric: outer 26 = island 14 + inset 12)
                VStack(spacing: 0) {
                    ForEach(Array(PolaPermissionKind.allCases.enumerated()), id: \.element.id) { idx, kind in
                        if idx > 0 {
                            Divider()
                                .opacity(scheme == .dark ? 0.45 : 0.65)
                                .padding(.horizontal, 14)
                        }
                        permissionRow(kind)
                    }
                }
                .background(
                    RoundedRectangle(cornerRadius: PolaRadii.permissionsIsland, style: .continuous)
                        .fill(islandFill)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: PolaRadii.permissionsIsland, style: .continuous)
                        .strokeBorder(Color.primary.opacity(scheme == .dark ? 0.10 : 0.075), lineWidth: 1)
                )
                .padding(.horizontal, PolaRadii.permissionsInset)
                .padding(.top, 16)

                // Quiet utility footer (capsule radius 12 + inset 14 = outer 26)
                HStack(spacing: 10) {
                    footerUtilityButton(L10n.tr("访达定位"), symbol: "folder", action: onRevealFinder)
                    footerUtilityButton(L10n.tr("重启生效"), symbol: "arrow.clockwise", action: onRelaunch)
                    Spacer()
                    Text(L10n.fmt("已就绪 %@ / %@", String(model.grantedCount), String(PolaPermissionKind.allCases.count)))
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, PolaRadii.permissionsCloseInset)
                .padding(.top, 12)
                .padding(.bottom, PolaRadii.permissionsCloseInset)
            }
            .background(
                RoundedRectangle(cornerRadius: PolaRadii.permissionsOuter, style: .continuous)
                    .fill(surfaceFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: PolaRadii.permissionsOuter, style: .continuous)
                    .strokeBorder(Color.primary.opacity(scheme == .dark ? 0.14 : 0.09), lineWidth: 1)
            )
            .shadow(color: .black.opacity(scheme == .dark ? 0.48 : 0.18), radius: 22, y: 10)

            // Top-left subtle circular close button (concentric: radius 12 + inset 14 = outer 26)
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Color.primary.opacity(0.55))
                    .frame(width: PolaRadii.permissionsCloseSize, height: PolaRadii.permissionsCloseSize)
                    .background(Circle().fill(Color.primary.opacity(scheme == .dark ? 0.14 : 0.09)))
                    .contentShape(Circle())
            }
            .buttonStyle(PolaTactileButtonStyle())
            .padding(.leading, PolaRadii.permissionsCloseInset)
            .padding(.top, PolaRadii.permissionsCloseInset)
            .help(L10n.tr("关闭权限引导"))
        }
        .padding(14)
        .onAppear { if enableAmbientPulse { pulse = true } }
    }

    private func permissionRow(_ kind: PolaPermissionKind) -> some View {
        let granted = model.isGranted(kind)
        return HStack(alignment: .center, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: PolaRadii.permissionsRowIcon, style: .continuous)
                    .fill(Color.primary.opacity(scheme == .dark ? 0.09 : 0.055))
                    .frame(width: 34, height: 34)
                Image(systemName: kind.symbol)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Color.primary.opacity(0.76))
            }

            VStack(alignment: .leading, spacing: 2.5) {
                HStack(spacing: 4) {
                    Text(kind.title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(Color.primary)
                    Button {
                        onOpenPane(kind)
                    } label: {
                        Image(systemName: "arrow.up.right.circle")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Color.primary.opacity(0.42))
                    }
                    .buttonStyle(PolaTactileButtonStyle())
                    .help(L10n.tr("打开对应系统设置页面"))
                }
                Text(kind.subtitle)
                    .font(.system(size: 11.2))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .lineSpacing(1.5)
            }

            Spacer(minLength: 8)

            if granted {
                HStack(spacing: 4) {
                    Image(systemName: "checkmark.circle")
                        .font(.system(size: 11.5, weight: .semibold))
                    Text(L10n.tr("已授权"))
                        .font(.system(size: 12, weight: .semibold))
                }
                .foregroundStyle(Color(red: 0.11, green: 0.56, blue: 0.25))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    Capsule().fill(Color(red: 0.14, green: 0.68, blue: 0.30).opacity(scheme == .dark ? 0.20 : 0.11))
                )
            } else {
                Button {
                    onGrant(kind)
                } label: {
                    Text(L10n.tr("去授权…"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.primary.opacity(0.84))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5.5)
                        .background(
                            Capsule().fill(Color.primary.opacity(scheme == .dark ? 0.12 : 0.065))
                        )
                        .overlay(
                            Capsule().strokeBorder(Color.primary.opacity(scheme == .dark ? 0.14 : 0.08), lineWidth: 0.8)
                        )
                        .contentShape(Capsule())
                }
                .buttonStyle(PolaTactileButtonStyle())
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private func footerUtilityButton(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 10, weight: .medium))
                Text(title).font(.system(size: 11, weight: .medium))
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Capsule().fill(Color.primary.opacity(scheme == .dark ? 0.08 : 0.045)))
            .contentShape(Capsule())
        }
        .buttonStyle(PolaTactileButtonStyle())
    }
}

// MARK: - Finder-Compatible Native AppKit Drag Source

/// Native AppKit drag source that exports `Bundle.main.bundleURL` with security-scoped `NSURL`
/// (identical to Finder), with `mouseDownCanMoveWindow = false` so dragging starts immediately
/// and drops cleanly into macOS System Settings › 录屏与系统录音 / 辅助功能.
struct DraggableAppBundleTile: NSViewRepresentable {
    let appURL: URL
    var iconSize: CGFloat = 42
    var showDragCaption: Bool = true
    var onDragStateChange: ((Bool) -> Void)? = nil

    func makeNSView(context: Context) -> DragTileView {
        let v = DragTileView()
        v.appURL = appURL
        v.iconSize = iconSize
        v.showDragCaption = showDragCaption
        v.onDragStateChange = onDragStateChange
        return v
    }

    func updateNSView(_ nsView: DragTileView, context: Context) {
        nsView.appURL = appURL
        nsView.iconSize = iconSize
        nsView.showDragCaption = showDragCaption
        nsView.onDragStateChange = onDragStateChange
        nsView.needsDisplay = true
    }

    final class DragTileView: NSView, NSDraggingSource {
        var appURL: URL = Bundle.main.bundleURL
        var iconSize: CGFloat = 42
        var showDragCaption: Bool = true
        var onDragStateChange: ((Bool) -> Void)?
        private var downPoint: NSPoint?

        override var isFlipped: Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .openHand)
        }

        private func resolvedAppIcon() -> NSImage {
            if let appIcon = NSApp?.applicationIconImage, appURL.pathExtension != "app" {
                return appIcon
            }
            return NSWorkspace.shared.icon(forFile: appURL.path)
        }

        override func draw(_ dirtyRect: NSRect) {
            let icon = resolvedAppIcon()
            let dim = min(iconSize, min(bounds.width, bounds.height) - (showDragCaption ? 16 : 4))
            icon.size = NSSize(width: dim, height: dim)
            let ix = ((bounds.width - dim) / 2).rounded()
            let iy: CGFloat = showDragCaption ? 5 : ((bounds.height - dim) / 2).rounded()
            icon.draw(in: NSRect(x: ix, y: iy, width: dim, height: dim))

            if showDragCaption {
                let label = L10n.tr("拖我") as NSString
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: 9.5, weight: .bold),
                    .foregroundColor: Paper.accentNS,
                ]
                let sz = label.size(withAttributes: attrs)
                label.draw(at: NSPoint(x: ((bounds.width - sz.width) / 2).rounded(), y: bounds.height - sz.height - 3), withAttributes: attrs)
            }
        }

        override func mouseDown(with event: NSEvent) {
            downPoint = convert(event.locationInWindow, from: nil)
        }

        override func mouseDragged(with event: NSEvent) {
            guard let start = downPoint else { return }
            let cur = convert(event.locationInWindow, from: nil)
            guard hypot(cur.x - start.x, cur.y - start.y) >= 2 else { return }
            downPoint = nil

            let resolved = appURL.standardizedFileURL
            // Pass NSURL directly as the pasteboardWriter so macOS Pasteboard Manager
            // attaches a security-scoped sandbox file-read extension for sandboxed
            // System Settings XPC panes and open-panel sheets (identical to Finder).
            let dragItem = NSDraggingItem(pasteboardWriter: resolved as NSURL)
            let icon = resolvedAppIcon()
            icon.size = NSSize(width: 64, height: 64)
            dragItem.setDraggingFrame(NSRect(x: cur.x - 32, y: cur.y - 32, width: 64, height: 64), contents: icon)

            onDragStateChange?(true)
            beginDraggingSession(with: [dragItem], event: event, source: self)
        }

        override func mouseUp(with event: NSEvent) {
            downPoint = nil
        }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            context == .outsideApplication ? [.copy, .link, .generic] : .copy
        }

        func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            onDragStateChange?(false)
        }
    }
}
