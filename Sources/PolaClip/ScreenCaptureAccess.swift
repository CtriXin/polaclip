import AppKit
import ScreenCaptureKit
import SwiftUI

/// Live macOS Screen Recording permission check + Codex-style smart-docking companion guide.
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

// MARK: - 4-Direction Smart Docking & Occlusion Avoidance (pure & testable)

enum GuideDockEdge: Equatable, CaseIterable {
    case bottom, right, left, top

    /// SF Symbol arrow pointing from the companion bar straight toward System Settings.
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
        case .bottom: return "按住图标往上拖进「录屏与系统录音」列表"
        case .right: return "按住图标往左拖进「录屏与系统录音」列表"
        case .left: return "按住图标往右拖进「录屏与系统录音」列表"
        case .top: return "按住图标往下拖进「录屏与系统录音」列表"
        }
    }
}

struct GuideDockResult: Equatable {
    let frame: CGRect
    let edge: GuideDockEdge
}

enum PermissionGuidePlacement {
    static let gap: CGFloat = 10
    static let screenMargin: CGFloat = 12

    /// Chooses the cleanest side around `anchor` (System Settings window) in Cocoa coordinates,
    /// preferring `.bottom -> .right -> .left -> .top`, rejecting sides that don't fit inside
    /// `visibleFrame` and avoiding sides occluded by higher-Z windows (`occludingRects`).
    static func bestPlacement(
        anchor: CGRect,
        panelSize: CGSize,
        visibleFrame: CGRect,
        occludingRects: [CGRect] = []
    ) -> GuideDockResult {
        let safe = visibleFrame.insetBy(dx: screenMargin, dy: screenMargin)
        let order: [GuideDockEdge] = [.bottom, .right, .left, .top]

        func clampX(_ raw: CGFloat) -> CGFloat {
            let maxX = max(safe.minX, safe.maxX - panelSize.width)
            return min(max(raw, safe.minX), maxX)
        }
        func clampY(_ raw: CGFloat) -> CGFloat {
            let maxY = max(safe.minY, safe.maxY - panelSize.height)
            return min(max(raw, safe.minY), maxY)
        }

        // System Settings puts the Privacy list in the right ~62% of its window; align horizontal
        // center slightly right of window center so the drag target sits straight under the list.
        let listMidX = anchor.minX + anchor.width * 0.64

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
                let y = clampY(anchor.midY - panelSize.height / 2)
                return (CGRect(x: x.rounded(), y: y.rounded(), width: panelSize.width, height: panelSize.height), fits)
            case .left:
                let x = anchor.minX - gap - panelSize.width
                let fits = x >= safe.minX && safe.height >= panelSize.height
                let y = clampY(anchor.midY - panelSize.height / 2)
                return (CGRect(x: x.rounded(), y: y.rounded(), width: panelSize.width, height: panelSize.height), fits)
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
        // float cleanly at bottom-right inside visibleFrame.
        let fallback = CGRect(
            x: max(safe.minX, safe.maxX - panelSize.width).rounded(),
            y: safe.minY.rounded(),
            width: panelSize.width,
            height: panelSize.height
        )
        return GuideDockResult(frame: fallback, edge: .right)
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

// MARK: - Companion Bar Controller

@MainActor
private final class GuideBarModel: ObservableObject {
    @Published var edge: GuideDockEdge = .bottom
    @Published var dragging = false
}

/// Borderless, non-activating Codex-style floating companion bar docked beside/below
/// System Settings › 录屏与系统录音. Never steals focus or disappears on deactivate,
/// tracks System Settings in real time, and lets the user drag `PolaClip.app` straight in.
@MainActor
final class ScreenCapturePermissionGuideController: NSObject {
    static let shared = ScreenCapturePermissionGuideController()

    private static let panelSize = NSSize(width: 446, height: 112)
    private let barModel = GuideBarModel()
    private var panel: NSPanel?
    private var pollTimer: Timer?
    private var trackTimer: Timer?
    private var onGranted: (() -> Void)?
    private var checking = false

    func present(onGranted: @escaping () -> Void) {
        self.onGranted = onGranted
        if let existing = panel {
            reposition(animated: false)
            existing.orderFrontRegardless()
            startTimers()
            return
        }

        let content = ScreenCaptureCompanionBarView(
            model: barModel,
            appURL: Bundle.main.bundleURL,
            onOpenSettings: { ScreenCaptureAccess.openSystemSettings() },
            onRevealFinder: {
                NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
            },
            onRelaunch: { ScreenCaptureAccess.relaunchApp() },
            onClose: { [weak self] in self?.dismiss() }
        )
        .frame(width: Self.panelSize.width, height: Self.panelSize.height)
        .polaTint()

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
        p.isMovable = false
        p.isMovableByWindowBackground = false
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
        // System Settings may take ~250ms to open after URL launch; re-dock cleanly once visible.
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
        panel?.orderOut(nil)
        panel = nil
        onGranted = nil
    }

    private func startTimers() {
        pollTimer?.invalidate()
        let pt = Timer(timeInterval: 1.2, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.pollOnce()
            }
        }
        RunLoop.main.add(pt, forMode: .common)
        pollTimer = pt

        trackTimer?.invalidate()
        let tt = Timer(timeInterval: 0.14, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.reposition(animated: true) }
        }
        RunLoop.main.add(tt, forMode: .common)
        trackTimer = tt
    }

    private func reposition(animated: Bool) {
        guard let p = panel, !barModel.dragging else { return }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let target: GuideDockResult
        if let found = PermissionGuidePlacement.systemSettingsAnchor(excludingPID: ownPID) {
            target = PermissionGuidePlacement.bestPlacement(
                anchor: found.anchor,
                panelSize: Self.panelSize,
                visibleFrame: found.screen.visibleFrame,
                occludingRects: found.occluding
            )
        } else {
            let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }
                ?? NSScreen.main ?? NSScreen.screens[0]
            let vis = screen.visibleFrame
            let frame = CGRect(
                x: (vis.midX - Self.panelSize.width / 2).rounded(),
                y: (vis.minY + 48).rounded(),
                width: Self.panelSize.width,
                height: Self.panelSize.height
            )
            target = GuideDockResult(frame: frame, edge: .bottom)
        }

        if barModel.edge != target.edge {
            barModel.edge = target.edge
        }
        let cur = p.frame
        if abs(cur.origin.x - target.frame.origin.x) > 1.5 || abs(cur.origin.y - target.frame.origin.y) > 1.5 {
            if animated && cur.origin != .zero {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.16
                    ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    p.animator().setFrame(target.frame, display: true)
                }
            } else {
                p.setFrame(target.frame, display: true)
            }
        }
    }

    private func pollOnce() async {
        guard panel != nil, !checking else { return }
        checking = true
        let granted = await ScreenCaptureAccess.checkLive()
        checking = false
        guard granted, panel != nil else { return }
        let callback = onGranted
        dismiss()
        callback?()
    }
}

// MARK: - Companion Bar SwiftUI View

private struct ScreenCaptureCompanionBarView: View {
    @ObservedObject var model: GuideBarModel
    let appURL: URL
    let onOpenSettings: () -> Void
    let onRevealFinder: () -> Void
    let onRelaunch: () -> Void
    let onClose: () -> Void
    @State private var pulse = false

    var body: some View {
        HStack(spacing: 12) {
            // Directly draggable PolaClip.app icon chip (native Finder-compatible file-url drag)
            DraggableAppBundleTile(
                appURL: appURL,
                onDragStateChange: { model.dragging = $0 }
            )
            .frame(width: 64, height: 64)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Paper.vermilion.opacity(0.08))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Paper.vermilion.opacity(0.55), style: StrokeStyle(lineWidth: 1.3, dash: [4, 3]))
            )
            .help("按住直接拖进「录屏与系统录音」列表")

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Image(systemName: model.edge.arrowSymbol)
                        .font(.system(size: 11, weight: .heavy))
                        .foregroundStyle(Paper.vermilion)
                        .offset(
                            x: model.edge == .right ? (pulse ? -2.5 : 1) : (model.edge == .left ? (pulse ? 2.5 : -1) : 0),
                            y: model.edge == .bottom ? (pulse ? -2.5 : 1) : (model.edge == .top ? (pulse ? 2.5 : -1) : 0)
                        )
                        .animation(.easeInOut(duration: 0.75).repeatForever(autoreverses: true), value: pulse)
                    Text(model.edge.shortInstruction)
                        .font(.system(size: 12.5, weight: .bold))
                        .lineLimit(1)
                }
                Text("打开即生效 · 新系统若不支持直拖列表，点左下角「+」再把图标拖进选框")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                HStack(spacing: 6) {
                    miniAction("访达定位", symbol: "folder", action: onRevealFinder)
                    miniAction("系统设置", symbol: "gearshape", action: onOpenSettings)
                    miniAction("重启生效", symbol: "arrow.clockwise", action: onRelaunch)
                }
                .padding(.top, 2)
            }

            Spacer(minLength: 0)

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(Color.primary.opacity(0.07)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("关闭引导")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(.regularMaterial)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Paper.vermilion.opacity(0.32), lineWidth: 1.1)
        )
        .shadow(color: .black.opacity(0.22), radius: 12, y: 4)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .onAppear { pulse = true }
    }

    private func miniAction(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: symbol).font(.system(size: 9.5, weight: .semibold))
                Text(title).font(.system(size: 10.5, weight: .medium))
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Capsule().fill(Color.primary.opacity(0.07)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Finder-Compatible Native AppKit Drag Source

/// Native AppKit drag source that exports `Bundle.main.bundleURL` with BOTH `public.file-url`
/// and legacy `NSFilenamesPboardType` + `.every` operation mask (identical to Finder), with
/// `mouseDownCanMoveWindow = false` so dragging starts immediately and drops cleanly into
/// macOS System Settings › 录屏与系统录音.
struct DraggableAppBundleTile: NSViewRepresentable {
    let appURL: URL
    var onDragStateChange: ((Bool) -> Void)? = nil

    func makeNSView(context: Context) -> DragTileView {
        let v = DragTileView()
        v.appURL = appURL
        v.onDragStateChange = onDragStateChange
        return v
    }

    func updateNSView(_ nsView: DragTileView, context: Context) {
        nsView.appURL = appURL
        nsView.onDragStateChange = onDragStateChange
        nsView.needsDisplay = true
    }

    final class DragTileView: NSView, NSDraggingSource {
        var appURL: URL = Bundle.main.bundleURL
        var onDragStateChange: ((Bool) -> Void)?
        private var downPoint: NSPoint?

        override var isFlipped: Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .openHand)
        }

        override func draw(_ dirtyRect: NSRect) {
            let icon = NSWorkspace.shared.icon(forFile: appURL.path)
            let iconSize: CGFloat = 42
            icon.size = NSSize(width: iconSize, height: iconSize)
            let ix = ((bounds.width - iconSize) / 2).rounded()
            let iy: CGFloat = 5
            icon.draw(in: NSRect(x: ix, y: iy, width: iconSize, height: iconSize))

            let label = "拖我" as NSString
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 9.5, weight: .bold),
                .foregroundColor: Paper.accentNS,
            ]
            let sz = label.size(withAttributes: attrs)
            label.draw(at: NSPoint(x: ((bounds.width - sz.width) / 2).rounded(), y: bounds.height - sz.height - 3), withAttributes: attrs)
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
            let icon = NSWorkspace.shared.icon(forFile: resolved.path)
            icon.size = NSSize(width: 56, height: 56)
            dragItem.setDraggingFrame(NSRect(x: cur.x - 28, y: cur.y - 28, width: 56, height: 56), contents: icon)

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
