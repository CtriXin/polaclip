import AppKit
import SwiftUI

// MARK: - Fixed Dashed Drop Zone ("收 Pin 虚线框")

/// Compact vermilion dashed drop zone shown directly below the open tray while dragging a card.
/// Dropping onto it pins the card as a freely movable Always-On-Top desktop sticky note;
/// dragging past it into WeChat / T3 / Finder keeps normal external drag-and-drop untouched.
@MainActor
final class StickyDropDockController {
    static let shared = StickyDropDockController()

    private static let dockSize = NSSize(width: 392, height: 66)
    private var panel: NSPanel?
    private var dropView: StickyDropDockNSView?
    private var onDropHandler: (() -> Void)?

    var isVisible: Bool { panel?.isVisible == true }
    var panelFrame: NSRect { panel?.isVisible == true ? (panel?.frame ?? .zero) : .zero }

    func applyScreenCaptureProtection(_ hide: Bool) {
        panel?.sharingType = ScreenCaptureProtection.sharingType(hide: hide)
    }

    /// Shows the dashed drop dock neatly anchored below `trayFrame` (or beside side drawer).
    func show(below trayFrame: NSRect, sideLayout: Bool, side: EdgeSide, onDrop: @escaping () -> Void) {
        self.onDropHandler = onDrop
        if panel == nil {
            let p = NSPanel(
                contentRect: NSRect(origin: .zero, size: Self.dockSize),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = false
            p.level = DemoMode.level(.popUpMenu)
            p.hidesOnDeactivate = false
            p.isMovable = false
            p.isReleasedWhenClosed = false
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
            p.sharingType = ScreenCaptureProtection.currentSharingType

            let v = StickyDropDockNSView(frame: NSRect(origin: .zero, size: Self.dockSize))
            v.onDropAccepted = { [weak self] in
                guard let self else { return }
                let handler = self.onDropHandler
                self.hide()
                handler?()
            }
            p.contentView = v
            self.dropView = v
            self.panel = p
        }

        guard let p = panel, let v = dropView else { return }
        v.isTargeted = false
        let screen = NSScreen.screens.first { NSIntersectsRect($0.frame, trayFrame) }
            ?? NSScreen.main ?? NSScreen.screens[0]
        let vis = screen.visibleFrame
        let targetFrame: NSRect
        if sideLayout {
            let x = side == .left
                ? min(vis.maxX - Self.dockSize.width - 12, trayFrame.maxX + 12)
                : max(vis.minX + 12, trayFrame.minX - 12 - Self.dockSize.width)
            let y = min(max(vis.minY + 18, trayFrame.midY - Self.dockSize.height / 2), vis.maxY - Self.dockSize.height - 18)
            targetFrame = NSRect(x: x.rounded(), y: y.rounded(), width: Self.dockSize.width, height: Self.dockSize.height)
        } else {
            let x = min(max(vis.minX + 12, trayFrame.midX - Self.dockSize.width / 2), vis.maxX - Self.dockSize.width - 12)
            let y = max(vis.minY + 12, trayFrame.minY - 12 - Self.dockSize.height)
            targetFrame = NSRect(x: x.rounded(), y: y.rounded(), width: Self.dockSize.width, height: Self.dockSize.height)
        }

        let startFrame = targetFrame.offsetBy(dx: 0, dy: 10)
        p.setFrame(startFrame, display: true)
        p.alphaValue = 0
        p.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.16
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            p.animator().setFrame(targetFrame, display: true)
            p.animator().alphaValue = 1
        }
    }

    func hide() {
        onDropHandler = nil
        dropView?.isTargeted = false
        panel?.orderOut(nil)
    }
}

/// Native AppKit drop target painted as a frosted vermilion dashed pill box so drag enter/exit/drop
/// reacts at 0 ms with zero SwiftUI drop-session quirks.
private final class StickyDropDockNSView: NSView {
    var onDropAccepted: (() -> Void)?
    var isTargeted = false { didSet { if oldValue != isTargeted { needsDisplay = true } } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL, .string, .tiff, .png])
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        isTargeted = true
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        isTargeted = true
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        isTargeted = false
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { true }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        isTargeted = false
        onDropAccepted?()
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let insetRect = bounds.insetBy(dx: 8, dy: 8)
        let radius: CGFloat = 15

        // Soft ambient shadow
        let ctx = NSGraphicsContext.current?.cgContext
        ctx?.saveGState()
        ctx?.setShadow(
            offset: CGSize(width: 0, height: -3),
            blur: isTargeted ? 12 : 8,
            color: (isTargeted ? Paper.accentNS : NSColor.black).withAlphaComponent(isTargeted ? 0.28 : 0.18).cgColor
        )
        let bg = isTargeted
            ? (isDark ? NSColor(srgbRed: 0.28, green: 0.14, blue: 0.11, alpha: 0.96) : NSColor(srgbRed: 1.0, green: 0.95, blue: 0.93, alpha: 0.97))
            : (isDark ? NSColor(srgbRed: 0.16, green: 0.17, blue: 0.20, alpha: 0.93) : NSColor(srgbRed: 0.99, green: 0.985, blue: 0.975, alpha: 0.95))
        bg.setFill()
        NSBezierPath(roundedRect: insetRect, xRadius: radius, yRadius: radius).fill()
        ctx?.restoreGState()

        // Signature vermilion dashed border
        let border = NSBezierPath(roundedRect: insetRect.insetBy(dx: 1, dy: 1), xRadius: radius - 1, yRadius: radius - 1)
        border.lineWidth = isTargeted ? 2.0 : 1.4
        border.setLineDash([6, 4], count: 2, phase: 0)
        Paper.accentNS.withAlphaComponent(isTargeted ? 0.95 : 0.62).setStroke()
        border.stroke()

        // Centered instruction text
        let text = (isTargeted
            ? "✨ 松手即贴 · 置顶成可自由拖动的桌面便利贴"
            : "📌 拖到这里松手 · 贴成桌面置顶便利贴") as NSString
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12.5, weight: isTargeted ? .bold : .semibold),
            .foregroundColor: isTargeted ? Paper.accentNS : (isDark ? NSColor.white.withAlphaComponent(0.92) : NSColor.labelColor),
        ]
        let sz = text.size(withAttributes: attrs)
        let tx = (insetRect.minX + (insetRect.width - sz.width) / 2).rounded()
        let ty = (insetRect.minY + (insetRect.height - sz.height) / 2).rounded()
        text.draw(at: NSPoint(x: tx, y: ty), withAttributes: attrs)
    }
}

// MARK: - Always-On-Top Movable Desktop Sticky Notes

/// Manages all temporary Always-On-Top floating desktop sticky notes.
/// Original cards inside 「最近」「常用」「密钥」 are NEVER modified or deleted when a sticky burns.
@MainActor
final class FloatingStickyNoteManager: NSObject, NSWindowDelegate {
    static let shared = FloatingStickyNoteManager()

    private struct Entry {
        let id: UUID
        let isSecret: Bool
        let panel: NSPanel
    }

    private var entries: [UUID: Entry] = [:]
    private var cascadeIndex = 0
    var onOCR: ((ClipItem) -> Void)?
    var onToast: ((String, String, String?) -> Void)?

    var openCount: Int { entries.count }

    func applyScreenCaptureProtection(_ hide: Bool) {
        let t = ScreenCaptureProtection.sharingType(hide: hide)
        for entry in entries.values {
            entry.panel.sharingType = t
        }
    }

    /// Pins any ClipItem (text, link, multi-line secret, or image) as a freely movable
    /// Always-On-Top desktop sticky note.
    @discardableResult
    func pin(_ item: ClipItem, near anchorPoint: CGPoint? = nil) -> UUID {
        let noteID = UUID()
        let isSecret = item.isEffectiveSecret
        let size = Self.idealSize(for: item)

        let view = FloatingStickyNoteView(
            item: item,
            isSecret: isSecret,
            onCopyLine: { [weak self] text, burnAfter in
                if isSecret {
                    ClipboardWatcher.copyConcealedSecret(text)
                } else {
                    let pb = AppIdentity.pasteboard
                    pb.clearContents()
                    pb.setString(text, forType: .string)
                    ClipboardWatcher.ownChangeCount = pb.changeCount
                }
                if burnAfter {
                    self?.onToast?("flame.fill", "已复制并阅后即焚", isSecret ? "原密码本仍安全留在「密钥」" : nil)
                }
            },
            onCopyImage: { [weak self] burnAfter in
                ClipboardWatcher.copy(item)
                if burnAfter {
                    self?.onToast?("flame.fill", "已复制图片并阅后即焚", nil)
                }
            },
            onOCR: item.kind == .image ? { [weak self] in self?.onOCR?(item) } : nil,
            onBurnComplete: { [weak self] in
                self?.remove(id: noteID)
            }
        )
        .frame(width: size.width, height: size.height)
        .polaTint()

        let hc = NSHostingController(rootView: view)
        hc.sizingOptions = []

        let p = StickyNotePanel(contentRect: NSRect(origin: .zero, size: size))
        p.delegate = self
        p.sharingType = ScreenCaptureProtection.currentSharingType
        p.contentViewController = hc
        p.minSize = size
        p.maxSize = size
        p.setContentSize(size)

        // Position neatly near drop point (or cascaded near upper-right of active screen).
        let pt = anchorPoint ?? NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(pt, $0.frame, false) }
            ?? NSScreen.main ?? NSScreen.screens[0]
        let vis = screen.visibleFrame
        let offset = CGFloat(cascadeIndex % 6) * 24
        cascadeIndex += 1
        let rawX = anchorPoint != nil ? (pt.x - size.width / 2) : (vis.maxX - size.width - 36 - offset)
        let rawY = anchorPoint != nil ? (pt.y - size.height * 0.65) : (vis.maxY - size.height - 64 - offset)
        let x = min(max(vis.minX + 12, rawX), vis.maxX - size.width - 12).rounded()
        let y = min(max(vis.minY + 12, rawY), vis.maxY - size.height - 12).rounded()
        p.setFrameOrigin(NSPoint(x: x, y: y))

        entries[noteID] = Entry(id: noteID, isSecret: isSecret, panel: p)

        // Pop-in entrance
        p.alphaValue = 0
        p.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            p.animator().alphaValue = 1
        }
        return noteID
    }

    func remove(id: UUID) {
        guard let entry = entries.removeValue(forKey: id) else { return }
        entry.panel.orderOut(nil)
        refreshSecretCaptureSuppression()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        refreshSecretCaptureSuppression()
    }

    func windowDidResignKey(_ notification: Notification) {
        refreshSecretCaptureSuppression()
    }

    func windowWillClose(_ notification: Notification) {
        guard let w = notification.object as? NSWindow,
              let hit = entries.values.first(where: { $0.panel === w }) else { return }
        entries.removeValue(forKey: hit.id)
        refreshSecretCaptureSuppression()
    }

    private func refreshSecretCaptureSuppression() {
        let keyIsSecretSticky = entries.values.contains { $0.isSecret && $0.panel.isKeyWindow }
        if keyIsSecretSticky {
            ClipboardWatcher.suppressSecretInspectorCapture = true
        } else if !entries.values.contains(where: { $0.isSecret && $0.panel.isKeyWindow }) {
            // Only clear if drawer's inspector isn't active (DrawerModel manages its own didSet).
            ClipboardWatcher.suppressSecretInspectorCapture = false
        }
    }

    /// Computes a comfortable floating sticky size including transparent shadow padding (`28 × 28`).
    static func idealSize(for item: ClipItem) -> NSSize {
        if item.kind == .image {
            let maxW: CGFloat = 330
            let maxH: CGFloat = 280
            let img = item.imageSize
            if img.width > 0 && img.height > 0 {
                let scale = min(maxW / img.width, maxH / img.height, 1.0)
                let w = max(210, (img.width * scale).rounded())
                let h = max(140, (img.height * scale).rounded())
                return NSSize(width: w + 28, height: h + 68)
            }
            return NSSize(width: 310, height: 260)
        }
        let lines = SecretLineParser.parse(item.text ?? "")
        let rowCount = max(1, min(lines.count, 6))
        let contentH = CGFloat(rowCount) * 34 + (lines.count > 6 ? 14 : 0)
        let totalH = min(340, max(148, contentH + 104))
        return NSSize(width: 348, height: totalH)
    }
}

/// Borderless Always-On-Top sticky panel that stays visible across apps and moves smoothly when dragged.
private final class StickyNotePanel: NSPanel {
    init(contentRect: NSRect) {
        super.init(contentRect: contentRect, styleMask: [.borderless], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .floating
        hidesOnDeactivate = false
        isMovable = true
        isMovableByWindowBackground = true
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    }
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Explicit native AppKit window drag handle so borderless SwiftUI `NSHostingController`
/// sticky notes move smoothly on the very first drag (bypassing SwiftUI's `mouseDownCanMoveWindow` swallow).
private struct StickyWindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> DragSurfaceView { DragSurfaceView() }
    func updateNSView(_ nsView: DragSurfaceView, context: Context) {}

    final class DragSurfaceView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .openHand)
        }
        override func mouseDown(with event: NSEvent) {
            window?.performDrag(with: event)
        }
    }
}

// MARK: - Sticky Note View with Ember Burn-After-Reading Animation

private struct FloatingStickyNoteView: View {
    let item: ClipItem
    let isSecret: Bool
    let onCopyLine: (String, Bool) -> Void
    let onCopyImage: (Bool) -> Void
    let onOCR: (() -> Void)?
    let onBurnComplete: () -> Void

    @ObservedObject private var settings = PolaSettings.shared
    @Environment(\.colorScheme) private var scheme
    @State private var copiedLineID: Int?
    @State private var copiedAll = false
    @State private var burning = false
    @State private var burnProgress: CGFloat = 0

    private var lines: [SecretLine] {
        SecretLineParser.parse(item.text ?? "")
    }

    private var headerTitle: String {
        if let t = item.title, !t.isEmpty { return t }
        if isSecret { return "临时密文便利贴" }
        if item.kind == .image { return "置顶参考图" }
        if item.kind == .link { return "置顶链接" }
        return "临时便利贴"
    }

    private var cardFill: Color {
        if isSecret {
            return Color(red: 0x1E / 255, green: 0x1D / 255, blue: 0x1B / 255)
        }
        return scheme == .dark
            ? Color(red: 0x26 / 255, green: 0x25 / 255, blue: 0x22 / 255)
            : Color(red: 1.0, green: 0.992, blue: 0.960)
    }

    private var cardInk: Color {
        (isSecret || scheme == .dark) ? Color(red: 0.95, green: 0.93, blue: 0.89) : Paper.inkLight
    }

    private var cardSecondary: Color {
        (isSecret || scheme == .dark) ? Color.white.opacity(0.55) : Color.black.opacity(0.48)
    }

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                // Draggable sticky header bar
                HStack(spacing: 6) {
                    HStack(spacing: 6) {
                        Image(systemName: isSecret ? "key.fill" : (item.kind == .image ? "photo.fill" : "pin.fill"))
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundStyle(isSecret ? Color(red: 0.98, green: 0.68, blue: 0.22) : Paper.vermilion)
                        Text(headerTitle)
                            .font(.system(size: 11.5, weight: .bold))
                            .foregroundStyle(cardInk)
                            .lineLimit(1)
                    }
                    .allowsHitTesting(false)
                    Spacer(minLength: 4)
                    if item.kind == .image {
                        if let onOCR {
                            headerChip("OCR", symbol: "text.viewfinder", action: onOCR)
                        }
                        headerChip(copiedAll ? "已复制 ✓" : "复制", symbol: "doc.on.doc") {
                            let autoBurn = settings.stickyAutoBurnOnCopy
                            onCopyImage(autoBurn)
                            copiedAll = true
                            if autoBurn {
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { triggerBurn() }
                            } else {
                                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copiedAll = false }
                            }
                        }
                    } else if lines.count > 1 {
                        headerChip(copiedAll ? "已复制 ✓" : "全部", symbol: "doc.on.doc") {
                            handleTextCopy(item.text ?? "", lineID: -1)
                        }
                    }
                    Button { triggerBurn() } label: {
                        HStack(spacing: 2.5) {
                            Image(systemName: "flame.fill")
                                .font(.system(size: 10, weight: .bold))
                            Text("焚毁")
                                .font(.system(size: 10, weight: .bold))
                        }
                        .foregroundStyle(Paper.vermilion)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Paper.vermilion.opacity(isSecret ? 0.22 : 0.13)))
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("阅后即焚：立即销毁这张临时便利贴（原内容保留在暗盒中）")
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 8)
                .background(
                    ZStack {
                        (isSecret ? Color.white.opacity(0.05) : Paper.vermilion.opacity(scheme == .dark ? 0.10 : 0.06))
                        StickyWindowDragArea()
                    }
                )

                Divider().opacity(isSecret ? 0.18 : 0.12)

                // Body content
                if item.kind == .image {
                    imageBody
                        .background(StickyWindowDragArea())
                        .overlay { StickyWindowDragArea() }
                } else {
                    textLinesBody
                }

                // Subtle footer
                HStack(spacing: 4) {
                    Text(isSecret ? "密文复制不入「最近」· 拖顶部/底部可移动" : "拖顶部/底部可自由移动 · 置顶显示")
                        .font(.system(size: 9))
                        .foregroundStyle(cardSecondary)
                    Spacer()
                    if settings.stickyAutoBurnOnCopy {
                        Text("复制即焚")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(Paper.vermilion.opacity(0.85))
                    }
                }
                .allowsHitTesting(false)
                .padding(.horizontal, 11)
                .padding(.vertical, 5)
                .background(StickyWindowDragArea())
            }
            .background(
                ZStack {
                    cardFill
                    StickyWindowDragArea()
                }
            )
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        burning
                            ? Paper.vermilion.opacity(0.95)
                            : (isSecret ? Color(red: 0.98, green: 0.68, blue: 0.22).opacity(0.32) : Paper.vermilion.opacity(0.28)),
                        lineWidth: burning ? 1.8 : 1.0
                    )
            )
            // Ember sweep glow overlay during burn-after-reading animation
            .overlay {
                if burning {
                    BurnEmberOverlay(progress: burnProgress)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .allowsHitTesting(false)
                }
            }
            .shadow(color: (burning ? Paper.vermilion : Color.black).opacity(burning ? 0.42 : 0.26), radius: burning ? 16 : 12, y: 5)
            .scaleEffect(burning ? (1.0 - 0.14 * burnProgress) : 1.0)
            .rotationEffect(.degrees(burning ? Double(-2.8 * burnProgress) : 0))
            .offset(y: burning ? (-16 * burnProgress) : 0)
            .blur(radius: burning ? (2.6 * burnProgress) : 0)
            .opacity(burning ? Double(max(0, 1.0 - burnProgress * 1.15)) : 1.0)
        }
        .padding(14)
    }

    private var imageBody: some View {
        Group {
            if let url = item.imageURL, let img = Thumbnails.image(for: url, maxPixel: 1000) {
                Image(nsImage: img)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(6)
            } else {
                Text("图片已过期")
                    .font(.caption)
                    .foregroundStyle(cardSecondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private var textLinesBody: some View {
        ScrollView(.vertical, showsIndicators: lines.count > 5) {
            VStack(alignment: .leading, spacing: 5) {
                ForEach(lines) { line in
                    HStack(alignment: .center, spacing: 6) {
                        if let label = line.label {
                            Text(label)
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(cardSecondary)
                                .padding(.horizontal, 5).padding(.vertical, 1.5)
                                .background(
                                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                                        .fill(isSecret ? Color.white.opacity(0.08) : Color.primary.opacity(0.06))
                                )
                                .fixedSize()
                        }
                        Text(line.label != nil ? line.copyValue : line.rawLine)
                            .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(cardInk)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button {
                            handleTextCopy(line.copyValue, lineID: line.id)
                        } label: {
                            Text(copiedLineID == line.id ? "✓" : "复制")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(copiedLineID == line.id ? Color.white : Paper.vermilion)
                                .padding(.horizontal, 7).padding(.vertical, 2.5)
                                .background(
                                    Capsule().fill(
                                        copiedLineID == line.id
                                            ? Color.green
                                            : Paper.vermilion.opacity(isSecret ? 0.20 : 0.12)
                                    )
                                )
                                .fixedSize()
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4.5)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(isSecret ? Color.white.opacity(0.055) : Color.black.opacity(scheme == .dark ? 0.18 : 0.04))
                    )
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 8)
        }
        .frame(maxHeight: .infinity)
    }

    private func headerChip(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: symbol).font(.system(size: 9, weight: .semibold))
                Text(title).font(.system(size: 9.5, weight: .semibold))
            }
            .foregroundStyle(cardInk.opacity(0.85))
            .padding(.horizontal, 6).padding(.vertical, 2.5)
            .background(Capsule().fill(isSecret ? Color.white.opacity(0.10) : Color.primary.opacity(0.07)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func handleTextCopy(_ text: String, lineID: Int) {
        let autoBurn = settings.stickyAutoBurnOnCopy
        onCopyLine(text, autoBurn)
        if lineID == -1 {
            copiedAll = true
            copiedLineID = nil
        } else {
            copiedLineID = lineID
            copiedAll = false
        }
        if autoBurn {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { triggerBurn() }
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                if copiedLineID == lineID { copiedLineID = nil }
                if lineID == -1 { copiedAll = false }
            }
        }
    }

    private func triggerBurn() {
        guard !burning else { return }
        burning = true
        withAnimation(.easeIn(duration: 0.42)) {
            burnProgress = 1.0
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.44) {
            onBurnComplete()
        }
    }
}

/// Sweeping vermilion-to-amber ember wave + rising sparks rendered during burn-after-reading.
private struct BurnEmberOverlay: View {
    let progress: CGFloat

    private static let sparkSeeds: [(x: CGFloat, delay: CGFloat, size: CGFloat)] = [
        (0.14, 0.00, 4.5), (0.28, 0.08, 3.5), (0.41, 0.04, 5.0),
        (0.54, 0.10, 3.8), (0.67, 0.03, 4.6), (0.79, 0.09, 3.4),
        (0.88, 0.05, 4.0), (0.35, 0.14, 3.0)
    ]

    var body: some View {
        GeometryReader { geo in
            let h = geo.size.height
            let w = geo.size.width
            let burnLineY = h * (1.0 - progress * 1.15)
            ZStack {
                // Charred bottom sweep with glowing vermilion-amber leading edge
                LinearGradient(
                    colors: [
                        .clear,
                        Color(red: 1.0, green: 0.62, blue: 0.15).opacity(0.65),
                        Paper.vermilion.opacity(0.88),
                        Color(red: 0.18, green: 0.07, blue: 0.04).opacity(0.92)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: max(36, h * 0.55))
                .position(x: w / 2, y: burnLineY + h * 0.18)

                // Rising glowing embers
                ForEach(Array(Self.sparkSeeds.enumerated()), id: \.offset) { _, s in
                    let p = max(0, min(1, (progress - s.delay) / max(0.2, 1.0 - s.delay)))
                    Circle()
                        .fill(
                            RadialGradient(
                                colors: [.white, Color(red: 1.0, green: 0.72, blue: 0.22), Paper.vermilion],
                                center: .center, startRadius: 0.5, endRadius: s.size
                            )
                        )
                        .frame(width: s.size, height: s.size)
                        .position(x: w * s.x, y: burnLineY - p * 36)
                        .opacity(Double(p > 0 ? (1.0 - p) : 0))
                }
            }
        }
    }
}
