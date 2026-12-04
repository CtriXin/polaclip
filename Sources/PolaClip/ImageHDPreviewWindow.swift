import AppKit
import SwiftUI

/// Tier-3 on-demand full HD lightbox for image cards (QuickLook style).
/// Opened ONLY on explicit user intent (pressing `Space` on a hovered/selected image card
/// or clicking the expand badge) so everyday scrolling and hover previews stay ultra-light.
/// Strictly avoids `NSApp.setActivationPolicy` changes (macOS design guardrail).
@MainActor
final class ImageHDPreviewWindow {
    static let shared = ImageHDPreviewWindow()

    var isVisible: Bool { panel?.isVisible == true }
    private(set) var currentItemID: UUID?

    private var panel: NSPanel?
    private var keyMonitor: Any?
    private var dismissHandler: (() -> Void)?

    func applyScreenCaptureProtection(_ hide: Bool) {
        panel?.sharingType = ScreenCaptureProtection.sharingType(hide: hide)
    }

    struct Actions {
        let onCopy: (ClipItem) -> Void
        let onOCR: (ClipItem) -> Void
        let onColorLoupe: (ClipItem) -> Void
        let onAnnotate: (ClipItem) -> Void
        let onPinToDesktop: (ClipItem) -> Void
    }

    func toggle(item: ClipItem, actions: Actions, onDismiss: (() -> Void)? = nil) {
        if isVisible, currentItemID == item.id {
            close()
            return
        }
        present(item: item, actions: actions, onDismiss: onDismiss)
    }

    func present(item: ClipItem, actions: Actions, onDismiss: (() -> Void)? = nil) {
        guard item.kind == .image, let url = item.imageURL else { return }
        close(notify: false)
        currentItemID = item.id
        dismissHandler = onDismiss

        let mouseScreen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
        let vis = mouseScreen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let maxW = min(vis.width * 0.84, 1180)
        let maxH = min(vis.height * 0.84, 820)
        let rawSize = item.imageSize
        let toolbarH: CGFloat = 56
        let chromePad: CGFloat = 28

        let contentW: CGFloat
        let contentH: CGFloat
        if rawSize.width > 0 && rawSize.height > 0 {
            let availW = max(420, maxW - chromePad)
            let availH = max(320, maxH - toolbarH - chromePad)
            let scale = min(availW / rawSize.width, availH / rawSize.height, 1.0)
            contentW = max(520, min(maxW, (rawSize.width * scale).rounded() + chromePad))
            contentH = max(380, min(maxH, (rawSize.height * scale).rounded() + toolbarH + chromePad))
        } else {
            contentW = min(780, maxW)
            contentH = min(580, maxH)
        }

        let frame = NSRect(
            x: vis.midX - contentW * 0.5,
            y: vis.midY - contentH * 0.5,
            width: contentW,
            height: contentH
        )

        let p = NSPanel(
            contentRect: frame,
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.titleVisibility = .hidden
        p.titlebarAppearsTransparent = true
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.isMovableByWindowBackground = true
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.hidesOnDeactivate = false
        p.sharingType = ScreenCaptureProtection.sharingType(hide: PolaSettings.shared.hideFromScreenCapture)
        p.minSize = NSSize(width: 460, height: 340)
        p.standardWindowButton(.miniaturizeButton)?.isHidden = true
        p.standardWindowButton(.zoomButton)?.isHidden = true

        let root = ImageHDPreviewRootView(
            item: item,
            imageURL: url,
            onCopy: { [weak self] in
                actions.onCopy(item)
                self?.close()
            },
            onOCR: { [weak self] in
                self?.close()
                actions.onOCR(item)
            },
            onColorLoupe: { [weak self] in
                self?.close()
                actions.onColorLoupe(item)
            },
            onAnnotate: { [weak self] in
                self?.close()
                actions.onAnnotate(item)
            },
            onPinToDesktop: { [weak self] in
                self?.close()
                actions.onPinToDesktop(item)
            },
            onClose: { [weak self] in
                self?.close()
            }
        )
        p.contentView = NSHostingView(rootView: root.polaTint().polaLocalizedRoot())
        p.alphaValue = 0
        p.makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.14
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            p.animator().alphaValue = 1
        }
        panel = p

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self, self.isVisible else { return e }
            let code = Int(e.keyCode)
            if code == 53 || code == 49 { // Esc or Space
                self.close()
                return nil
            }
            return e
        }
    }

    func close(notify: Bool = true) {
        if let m = keyMonitor {
            NSEvent.removeMonitor(m)
            keyMonitor = nil
        }
        if let p = panel {
            p.orderOut(nil)
            panel = nil
        }
        currentItemID = nil
        let cb = dismissHandler
        dismissHandler = nil
        if notify { cb?() }
    }
}

private struct ImageHDPreviewRootView: View {
    let item: ClipItem
    let imageURL: URL
    let onCopy: () -> Void
    let onOCR: () -> Void
    let onColorLoupe: () -> Void
    let onAnnotate: () -> Void
    let onPinToDesktop: () -> Void
    let onClose: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var hdImage: NSImage?
    @State private var isLoadingHD = true
    @State private var zoomScale: CGFloat = 1.0

    var body: some View {
        let fallback = Thumbnails.cachedImage(for: imageURL, maxPixel: Thumbnails.previewPixelSize)
            ?? Thumbnails.cachedImage(for: imageURL, maxPixel: Thumbnails.cardPixelSize)
        let display = hdImage ?? fallback

        VStack(spacing: 0) {
            // Top subtle status header
            HStack(spacing: 8) {
                Spacer().frame(width: 24) // breathing room for macOS close button
                Image(systemName: "photo")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text(item.title ?? item.sourceApp ?? L10n.tr("高清原图预览"))
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                if item.imageSize.width > 0 && item.imageSize.height > 0 {
                    Text("\(Int(item.imageSize.width)) × \(Int(item.imageSize.height))")
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.primary.opacity(0.07)))
                }
                if isLoadingHD {
                    ProgressView()
                        .controlSize(.mini)
                        .scaleEffect(0.75)
                } else {
                    Text("HD")
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(Paper.accent)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Capsule().fill(Paper.accent.opacity(0.14)))
                }
                Spacer()
                // Zoom controls
                HStack(spacing: 4) {
                    zoomButton("minus.magnifyingglass", disabled: zoomScale <= 0.5) {
                        withAnimation(.easeOut(duration: 0.14)) { zoomScale = max(0.5, zoomScale - 0.25) }
                    }
                    Button {
                        withAnimation(.easeOut(duration: 0.14)) { zoomScale = 1.0 }
                    } label: {
                        Text("\(Int((zoomScale * 100).rounded()))%")
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 38)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(Color.primary.opacity(0.06)))
                    }
                    .buttonStyle(.plain)
                    .help(L10n.tr("重置为自适应窗口大小"))
                    zoomButton("plus.magnifyingglass", disabled: zoomScale >= 3.0) {
                        withAnimation(.easeOut(duration: 0.14)) { zoomScale = min(3.0, zoomScale + 0.25) }
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)

            Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 0.5)

            // Main zoomable HD canvas
            GeometryReader { geo in
                ScrollView([.horizontal, .vertical], showsIndicators: zoomScale > 1.01) {
                    ZStack {
                        if let img = display {
                            let fitSize = aspectFit(img.size, in: CGSize(width: max(100, geo.size.width - 24), height: max(100, geo.size.height - 24)))
                            Image(nsImage: img)
                                .resizable()
                                .interpolation(.high)
                                .aspectRatio(contentMode: .fit)
                                .frame(width: fitSize.width * zoomScale, height: fitSize.height * zoomScale)
                                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                .shadow(color: .black.opacity(scheme == .dark ? 0.42 : 0.16), radius: 12, y: 4)
                        } else {
                            ProgressView()
                        }
                    }
                    .frame(minWidth: geo.size.width, minHeight: geo.size.height)
                }
            }
            .background(scheme == .dark ? Color.black.opacity(0.26) : Color.black.opacity(0.04))

            Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 0.5)

            // Bottom quick action bar
            HStack(spacing: 8) {
                actionButton("doc.on.doc", L10n.tr("复制图片"), prominent: true, action: onCopy)
                actionButton("text.viewfinder", L10n.tr("OCR 识字"), action: onOCR)
                actionButton("eyedropper", L10n.tr("取色镜"), action: onColorLoupe)
                actionButton("pencil.tip", L10n.tr("标注"), action: onAnnotate)
                actionButton("pin", L10n.tr("贴便利贴"), action: onPinToDesktop)
                Spacer()
                Text(L10n.tr("空格 / Esc 关闭"))
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.tertiary)
                Button(L10n.tr("关闭"), action: onClose)
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4.5)
                    .background(Capsule().fill(Color.primary.opacity(0.07)))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .glassRim(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .task(id: imageURL) {
            isLoadingHD = true
            let loaded: NSImage? = await Task.detached(priority: .userInitiated) {
                if let full = NSImage(contentsOf: imageURL), full.size.width > 0 {
                    return full
                }
                return Thumbnails.decodeSync(for: imageURL, maxPixel: Thumbnails.hdPixelSize)
            }.value
            if !Task.isCancelled {
                hdImage = loaded
                isLoadingHD = false
            }
        }
    }

    private func aspectFit(_ size: CGSize, in bounds: CGSize) -> CGSize {
        guard size.width > 0, size.height > 0 else { return bounds }
        let scale = min(bounds.width / size.width, bounds.height / size.height, 1.0)
        return CGSize(width: max(40, size.width * scale), height: max(40, size.height * scale))
    }

    private func zoomButton(_ symbol: String, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(disabled ? Color.secondary.opacity(0.35) : Color.secondary)
                .frame(width: 24, height: 22)
                .background(Capsule().fill(Color.primary.opacity(0.06)))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }

    private func actionButton(_ symbol: String, _ title: String, prominent: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4.5) {
                Image(systemName: symbol)
                    .font(.system(size: 10.5, weight: .semibold))
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
            }
            .foregroundStyle(prominent ? Color.white : Color.primary.opacity(0.86))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Capsule().fill(prominent ? Paper.accent : Color.primary.opacity(0.07)))
        }
        .buttonStyle(.plain)
    }
}
