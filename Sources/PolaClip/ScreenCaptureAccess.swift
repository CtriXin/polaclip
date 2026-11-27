import AppKit
import ScreenCaptureKit
import SwiftUI

/// Live macOS Screen Recording permission check + draggable-app onboarding guide.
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

/// Floating guide card shown when Screen Recording permission is missing, offering a
/// directly draggable `PolaClip.app` icon (native `public.file-url` drag source for
/// dropping straight into System Settings › 录屏与系统录音) plus live 1.2 s auto-detection.
@MainActor
final class ScreenCapturePermissionGuideController: NSObject, NSWindowDelegate {
    static let shared = ScreenCapturePermissionGuideController()

    private var panel: NSPanel?
    private var pollTimer: Timer?
    private var onGranted: (() -> Void)?
    private var checking = false

    func present(onGranted: @escaping () -> Void) {
        self.onGranted = onGranted
        if let existing = panel {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            startPolling()
            return
        }

        let content = ScreenCapturePermissionGuideView(
            appURL: Bundle.main.bundleURL,
            onOpenSettings: { ScreenCaptureAccess.openSystemSettings() },
            onRevealFinder: {
                NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
            },
            onRelaunch: { ScreenCaptureAccess.relaunchApp() },
            onClose: { [weak self] in self?.dismiss() }
        )
        let host = NSHostingView(rootView: content)
        let size = NSSize(width: 372, height: 328)
        host.frame = NSRect(origin: .zero, size: size)

        let p = NSPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        p.title = "开启快门截图权限"
        p.titlebarAppearsTransparent = true
        p.isMovableByWindowBackground = true
        p.level = .floating
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.sharingType = ScreenCaptureProtection.currentSharingType
        p.delegate = self
        p.contentView = host

        // Position neatly to the right of screen center so System Settings stays unobstructed.
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }
            ?? NSScreen.main ?? NSScreen.screens.first
        if let vis = screen?.visibleFrame {
            let x = min(vis.maxX - size.width - 28, vis.midX + 120)
            let y = vis.midY - size.height / 2 + 24
            p.setFrameOrigin(NSPoint(x: max(vis.minX + 20, x), y: max(vis.minY + 20, y)))
        } else {
            p.center()
        }

        self.panel = p
        p.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        startPolling()
    }

    func dismiss() {
        pollTimer?.invalidate()
        pollTimer = nil
        checking = false
        panel?.orderOut(nil)
        panel = nil
        onGranted = nil
    }

    func windowWillClose(_ notification: Notification) {
        pollTimer?.invalidate()
        pollTimer = nil
        checking = false
        panel = nil
        onGranted = nil
    }

    private func startPolling() {
        pollTimer?.invalidate()
        let t = Timer(timeInterval: 1.2, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.pollOnce()
            }
        }
        RunLoop.main.add(t, forMode: .common)
        pollTimer = t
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

private struct ScreenCapturePermissionGuideView: View {
    let appURL: URL
    let onOpenSettings: () -> Void
    let onRevealFinder: () -> Void
    let onRelaunch: () -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "camera.aperture")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(Paper.vermilion)
                    .frame(width: 34, height: 34)
                    .background(Paper.vermilion.opacity(0.12), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text("授予「录屏与系统录音」权限")
                        .font(.system(size: 14, weight: .bold))
                    Text("macOS 有时不会自动把应用加入列表，直接拖进去即可")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }

            // Directly draggable PolaClip.app tile (native NSDraggingSession file-url)
            DraggableAppBundleTile(appURL: appURL)
                .frame(height: 82)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.primary.opacity(0.04))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Paper.vermilion.opacity(0.45), style: StrokeStyle(lineWidth: 1.2, dash: [5, 4]))
                )

            VStack(alignment: .leading, spacing: 6) {
                stepRow("1", "按住上方 PolaClip 图标，直接拖进「录屏与系统录音」列表（或点列表左下角 + 添加）")
                stepRow("2", "打开 PolaClip 开关后会自动检测生效，无需手动重启")
            }

            Spacer(minLength: 2)

            HStack(spacing: 8) {
                Button("在访达中定位", action: onRevealFinder)
                    .controlSize(.small)
                Button("打开系统设置", action: onOpenSettings)
                    .controlSize(.small)
                Spacer()
                Button("重启生效", action: onRelaunch)
                    .controlSize(.small)
                    .help("若开启开关后系统仍未立即放行，可一键重启 PolaClip")
                Button("关闭", action: onClose)
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 36)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .polaTint()
    }

    private func stepRow(_ num: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 7) {
            Text(num)
                .font(.system(size: 10, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .frame(width: 16, height: 16)
                .background(Paper.vermilion, in: Circle())
            Text(text)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Native AppKit drag source that exports `Bundle.main.bundleURL` as a real `NSURL` file-URL
/// dragging item so macOS System Settings › 录屏与系统录音 accepts drops directly.
struct DraggableAppBundleTile: NSViewRepresentable {
    let appURL: URL

    func makeNSView(context: Context) -> DragTileView {
        let v = DragTileView()
        v.appURL = appURL
        return v
    }

    func updateNSView(_ nsView: DragTileView, context: Context) {
        nsView.appURL = appURL
        nsView.needsDisplay = true
    }

    final class DragTileView: NSView, NSDraggingSource {
        var appURL: URL = Bundle.main.bundleURL
        private var downPoint: NSPoint?

        override var isFlipped: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .openHand)
        }

        override func draw(_ dirtyRect: NSRect) {
            let icon = NSWorkspace.shared.icon(forFile: appURL.path)
            icon.size = NSSize(width: 48, height: 48)
            let iconRect = NSRect(x: 16, y: (bounds.height - 48) / 2, width: 48, height: 48)
            icon.draw(in: iconRect)

            let title = appURL.lastPathComponent as NSString
            let titleAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 13.5, weight: .semibold),
                .foregroundColor: NSColor.labelColor,
            ]
            title.draw(at: NSPoint(x: 76, y: 20), withAttributes: titleAttrs)

            let sub = "按住此处拖进「录屏与系统录音」列表" as NSString
            let subAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 11, weight: .medium),
                .foregroundColor: NSColor.secondaryLabelColor,
            ]
            sub.draw(at: NSPoint(x: 76, y: 42), withAttributes: subAttrs)
        }

        override func mouseDown(with event: NSEvent) {
            downPoint = convert(event.locationInWindow, from: nil)
        }

        override func mouseDragged(with event: NSEvent) {
            guard let start = downPoint else { return }
            let cur = convert(event.locationInWindow, from: nil)
            guard hypot(cur.x - start.x, cur.y - start.y) >= 3 else { return }
            downPoint = nil

            let item = NSDraggingItem(pasteboardWriter: appURL as NSURL)
            let icon = NSWorkspace.shared.icon(forFile: appURL.path)
            icon.size = NSSize(width: 56, height: 56)
            item.setDraggingFrame(NSRect(x: cur.x - 28, y: cur.y - 28, width: 56, height: 56), contents: icon)
            beginDraggingSession(with: [item], event: event, source: self)
        }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            [.copy, .link]
        }
    }
}
