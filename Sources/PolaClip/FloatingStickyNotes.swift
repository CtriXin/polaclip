import AppKit
import SwiftUI

// MARK: - Fixed Dashed Drop Zone ("收 Pin 虚线框")

/// Compact vermilion dashed drop zone shown directly below the open tray while dragging a card.
/// Dropping onto it pins the card as a freely movable Always-On-Top desktop sticky note;
/// dragging past it into WeChat / T3 / Finder keeps normal external drag-and-drop untouched.
@MainActor
final class StickyDropDockController {
    static let shared = StickyDropDockController()

    static func preferredDockSize(sideLayout: Bool, trayWidth: CGFloat, screenWidth: CGFloat) -> NSSize {
        if sideLayout {
            return NSSize(width: min(350, max(280, screenWidth * 0.28)).rounded(), height: 96)
        }
        let targetW = min(540, max(440, (trayWidth * 0.56).rounded()))
        return NSSize(width: min(targetW, max(320, screenWidth - 40)).rounded(), height: 96)
    }

    private var panel: NSPanel?
    private var dropView: StickyDropDockNSView?
    private var onDropHandler: ((NSPoint) -> Void)?

    var isVisible: Bool { panel?.isVisible == true }
    var panelFrame: NSRect { panel?.isVisible == true ? (panel?.frame ?? .zero) : .zero }

    func applyScreenCaptureProtection(_ hide: Bool) {
        panel?.sharingType = ScreenCaptureProtection.sharingType(hide: hide)
    }

    /// Pre-allocates the borderless NSPanel and its GPU layers while the drawer opens,
    /// eliminating first-drag window creation hitch when the user starts dragging a card.
    func prewarm() {
        ensurePanel(initialSize: NSSize(width: 480, height: 96))
    }

    private func ensurePanel(initialSize: NSSize) {
        guard panel == nil else { return }
        let p = NSPanel(
            contentRect: NSRect(origin: .zero, size: initialSize),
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

        let v = StickyDropDockNSView(frame: NSRect(origin: .zero, size: initialSize))
        v.autoresizingMask = [.width, .height]
        v.onDropAccepted = { [weak self] dropPoint in
            guard let self else { return }
            let handler = self.onDropHandler
            self.hide()
            // Return from performDragOperation immediately so AppKit ends the drag session
            // at 0 ms, then create the sticky note & close the drawer on the next runloop tick.
            DispatchQueue.main.async {
                handler?(dropPoint)
            }
        }
        p.contentView = v
        self.dropView = v
        self.panel = p
    }

    /// Shows the dashed drop dock neatly anchored below `trayFrame` (or beside side drawer).
    /// Positions the window ONCE at `targetFrame` (never animating `setFrame` during an active
    /// `NSDraggingSession`) and runs a pure GPU `CALayer` fade + slide entrance at 120 fps.
    func show(below trayFrame: NSRect, sideLayout: Bool, side: EdgeSide, onDrop: @escaping (NSPoint) -> Void) {
        self.onDropHandler = onDrop
        let screen = NSScreen.screens.first { NSIntersectsRect($0.frame, trayFrame) }
            ?? NSScreen.main ?? NSScreen.screens[0]
        let vis = screen.visibleFrame
        let dockSize = Self.preferredDockSize(sideLayout: sideLayout, trayWidth: trayFrame.width, screenWidth: vis.width)

        ensurePanel(initialSize: dockSize)
        guard let p = panel, let v = dropView else { return }

        let targetFrame: NSRect
        if sideLayout {
            let x = side == .left
                ? min(vis.maxX - dockSize.width - 12, trayFrame.maxX + 12)
                : max(vis.minX + 12, trayFrame.minX - 12 - dockSize.width)
            let y = min(max(vis.minY + 18, trayFrame.midY - dockSize.height / 2), vis.maxY - dockSize.height - 18)
            targetFrame = NSRect(x: x.rounded(), y: y.rounded(), width: dockSize.width, height: dockSize.height)
        } else {
            let x = min(max(vis.minX + 12, trayFrame.midX - dockSize.width / 2), vis.maxX - dockSize.width - 12)
            let y = max(vis.minY + 12, trayFrame.minY - 10 - dockSize.height)
            targetFrame = NSRect(x: x.rounded(), y: y.rounded(), width: dockSize.width, height: dockSize.height)
        }

        if p.frame != targetFrame {
            p.setFrame(targetFrame, display: false)
        }
        v.prepareForShow(size: dockSize, scale: screen.backingScaleFactor)
        p.alphaValue = 1
        p.orderFrontRegardless()
        v.playEntranceAnimation()
    }

    func hide() {
        onDropHandler = nil
        dropView?.resetVisualState()
        panel?.orderOut(nil)
    }
}

/// GPU-composited native AppKit drop target (`CAShapeLayer` + `CATextLayer` + hardware `shadowPath`)
/// so drag enter/exit/drop reacts in <0.1 ms at 120 fps with zero CPU shadow redraws and zero
/// WindowServer frame animation during an active `NSDraggingSession`.
private final class StickyDropDockNSView: NSView {
    var onDropAccepted: ((NSPoint) -> Void)?
    var isTargeted = false {
        didSet {
            if oldValue != isTargeted {
                updateAppearance(animated: true)
            }
        }
    }

    private let contentContainer = CALayer()
    private let bgLayer = CAShapeLayer()
    private let borderLayer = CAShapeLayer()
    private let titleLayer = CATextLayer()
    private let subtitleLayer = CATextLayer()
    private var lastLayoutSize: NSSize = .zero
    private var lastScale: CGFloat = 2.0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        registerForDraggedTypes([.fileURL, .string, .tiff, .png])
        setupLayers()
        layoutLayers(size: frameRect.size, scale: NSScreen.main?.backingScaleFactor ?? 2.0)
        updateAppearance(animated: false)
    }
    required init?(coder: NSCoder) { fatalError() }

    private func setupLayers() {
        guard let root = layer else { return }
        root.masksToBounds = false
        contentContainer.masksToBounds = false
        root.addSublayer(contentContainer)

        bgLayer.shadowOffset = CGSize(width: 0, height: -3)
        bgLayer.shadowOpacity = 1.0
        contentContainer.addSublayer(bgLayer)

        borderLayer.fillColor = NSColor.clear.cgColor
        borderLayer.lineDashPattern = [6, 4]
        contentContainer.addSublayer(borderLayer)

        titleLayer.alignmentMode = .center
        titleLayer.truncationMode = .end
        titleLayer.isWrapped = false
        contentContainer.addSublayer(titleLayer)

        subtitleLayer.alignmentMode = .center
        subtitleLayer.truncationMode = .end
        subtitleLayer.isWrapped = false
        contentContainer.addSublayer(subtitleLayer)
    }

    func prepareForShow(size: NSSize, scale: CGFloat) {
        isTargeted = false
        if frame.size != size {
            frame = NSRect(origin: .zero, size: size)
        }
        layoutLayers(size: size, scale: scale)
        updateAppearance(animated: false)
    }

    func playEntranceAnimation() {
        contentContainer.removeAllAnimations()
        let opacity = CABasicAnimation(keyPath: "opacity")
        opacity.fromValue = 0.0
        opacity.toValue = 1.0
        opacity.duration = 0.14
        opacity.timingFunction = CAMediaTimingFunction(name: .easeOut)

        let slide = CABasicAnimation(keyPath: "transform.translation.y")
        slide.fromValue = 10.0
        slide.toValue = 0.0
        slide.duration = 0.14
        slide.timingFunction = CAMediaTimingFunction(name: .easeOut)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        contentContainer.opacity = 1.0
        contentContainer.transform = CATransform3DIdentity
        CATransaction.commit()

        contentContainer.add(opacity, forKey: "entranceOpacity")
        contentContainer.add(slide, forKey: "entranceSlide")
    }

    func resetVisualState() {
        contentContainer.removeAllAnimations()
        isTargeted = false
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance(animated: false)
    }

    override func layout() {
        super.layout()
        let scale = window?.backingScaleFactor ?? lastScale
        if bounds.size != lastLayoutSize || scale != lastScale {
            layoutLayers(size: bounds.size, scale: scale)
            updateAppearance(animated: false)
        }
    }

    private func layoutLayers(size: NSSize, scale: CGFloat) {
        guard size.width > 0, size.height > 0 else { return }
        lastLayoutSize = size
        lastScale = max(1.0, scale)

        let insetRect = NSRect(origin: .zero, size: size).insetBy(dx: 8, dy: 8)
        let radius: CGFloat = 15
        let bgPath = CGPath(roundedRect: insetRect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        let borderRect = insetRect.insetBy(dx: 1, dy: 1)
        let borderPath = CGPath(roundedRect: borderRect, cornerWidth: radius - 1, cornerHeight: radius - 1, transform: nil)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        contentContainer.frame = NSRect(origin: .zero, size: size)
        bgLayer.frame = NSRect(origin: .zero, size: size)
        bgLayer.path = bgPath
        bgLayer.shadowPath = bgPath

        borderLayer.frame = NSRect(origin: .zero, size: size)
        borderLayer.path = borderPath

        let titleH: CGFloat = 20
        let subH: CGFloat = 16
        let gap: CGFloat = 5
        let totalH = titleH + gap + subH
        let baseY = (insetRect.minY + (insetRect.height - totalH) / 2).rounded()

        subtitleLayer.contentsScale = lastScale
        subtitleLayer.frame = CGRect(x: insetRect.minX + 10, y: baseY, width: max(40, insetRect.width - 20), height: subH)

        titleLayer.contentsScale = lastScale
        titleLayer.frame = CGRect(x: insetRect.minX + 10, y: baseY + subH + gap, width: max(40, insetRect.width - 20), height: titleH)
        CATransaction.commit()
    }

    private func updateAppearance(animated: Bool) {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let bg = isTargeted
            ? (isDark ? NSColor(srgbRed: 0.28, green: 0.14, blue: 0.11, alpha: 0.96) : NSColor(srgbRed: 1.0, green: 0.95, blue: 0.93, alpha: 0.97))
            : (isDark ? NSColor(srgbRed: 0.16, green: 0.17, blue: 0.20, alpha: 0.93) : NSColor(srgbRed: 0.99, green: 0.985, blue: 0.975, alpha: 0.95))
        let shadowColor = (isTargeted ? Paper.accentNS : NSColor.black)
            .withAlphaComponent(isTargeted ? 0.28 : 0.18).cgColor
        let strokeColor = Paper.accentNS.withAlphaComponent(isTargeted ? 0.95 : 0.62).cgColor
        let titleText = isTargeted
            ? "✨ 松手即贴 · 立即生成桌面置顶便利贴"
            : "📌 拖到这里松手 · 贴成桌面置顶便利贴"
        let subText = isTargeted
            ? "置顶于所有窗口之上 · 支持自由拖动、右下角缩放与逐行阅后即焚"
            : "贴到桌面自由拖动与缩放 · 继续往下拖则正常发送到微信 / T3 / 访达"
        let titleColor = isTargeted
            ? Paper.accentNS
            : (isDark ? NSColor.white.withAlphaComponent(0.94) : NSColor.labelColor)
        let subColor = isTargeted
            ? Paper.accentNS.withAlphaComponent(0.82)
            : (isDark ? NSColor.white.withAlphaComponent(0.56) : NSColor.secondaryLabelColor)

        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        CATransaction.setAnimationDuration(0.08)
        bgLayer.fillColor = bg.cgColor
        bgLayer.shadowColor = shadowColor
        bgLayer.shadowRadius = isTargeted ? 12 : 8

        borderLayer.strokeColor = strokeColor
        borderLayer.lineWidth = isTargeted ? 2.0 : 1.4

        titleLayer.font = NSFont.systemFont(ofSize: 13.5, weight: isTargeted ? .bold : .semibold)
        titleLayer.fontSize = 13.5
        titleLayer.foregroundColor = titleColor.cgColor
        titleLayer.string = titleText

        subtitleLayer.font = NSFont.systemFont(ofSize: 10.5, weight: .medium)
        subtitleLayer.fontSize = 10.5
        subtitleLayer.foregroundColor = subColor.cgColor
        subtitleLayer.string = subText
        CATransaction.commit()
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        isTargeted = true
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        if !isTargeted { isTargeted = true }
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        isTargeted = false
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { true }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let dropPoint = NSEvent.mouseLocation
        isTargeted = false
        onDropAccepted?(dropPoint)
        return true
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
    func pin(_ item: ClipItem, near anchorPoint: CGPoint? = nil, initialMode: StickyTextMode = .lines) -> UUID {
        let noteID = UUID()
        let isSecret = item.isEffectiveSecret
        let pt = anchorPoint ?? NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(pt, $0.frame, false) }
            ?? NSScreen.main ?? NSScreen.screens[0]
        let vis = screen.visibleFrame
        let layout = Self.idealLayout(for: item, screenVisibleSize: vis.size)
        let size: NSSize
        if initialMode == .explode {
            size = NSSize(
                width: min(min(520, vis.width - 32), max(412, layout.size.width)),
                height: min(min(540, vis.height - 48), max(288, layout.size.height + 56))
            )
        } else {
            size = layout.size
        }

        let view = FloatingStickyNoteView(
            item: item,
            isSecret: isSecret,
            initiallyOverflowing: layout.needsScroll || initialMode == .explode,
            initialMode: initialMode,
            onCopyLine: { [weak self] text, burnAfter in
                if isSecret {
                    ClipboardWatcher.copyConcealedSecret(text)
                } else {
                    let pb = AppIdentity.pasteboard
                    pb.clearContents()
                    pb.setString(text, forType: .string)
                    ClipboardWatcher.ownChangeCount = pb.changeCount
                    SoundEngine.shared.playCopyText()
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
            onToast: { [weak self] symbol, title, detail in
                self?.onToast?(symbol, title, detail)
            },
            onBurnComplete: { [weak self] in
                self?.remove(id: noteID)
            }
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .polaTint()

        let hc = NSHostingController(rootView: view)
        hc.sizingOptions = []

        let p = StickyNotePanel(contentRect: NSRect(origin: .zero, size: size))
        p.delegate = self
        p.sharingType = ScreenCaptureProtection.currentSharingType
        p.contentViewController = hc
        p.minSize = NSSize(width: 260, height: 140)
        p.maxSize = NSSize(
            width: max(size.width, min(860, vis.width - 32)),
            height: max(size.height, min(860, vis.height - 32))
        )
        p.setContentSize(size)

        // Position neatly near drop point (or cascaded near upper-right of active screen).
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

    /// Computes a comfortable floating sticky size including transparent shadow padding (`28 × 28`),
    /// measuring actual wrapped text bounds so non-essay notes display completely without scrolling.
    static func idealSize(for item: ClipItem) -> NSSize {
        let vis = NSScreen.main?.visibleFrame.size ?? NSSize(width: 1440, height: 900)
        return idealLayout(for: item, screenVisibleSize: vis).size
    }

    static func idealLayout(for item: ClipItem, screenVisibleSize: NSSize) -> (size: NSSize, needsScroll: Bool) {
        let maxScreenW = max(380, min(520, (screenVisibleSize.width * 0.40).rounded()))
        let maxScreenH = max(420, min(680, (screenVisibleSize.height * 0.72).rounded()))

        if item.kind == .image {
            let maxW = min(460, maxScreenW - 28)
            let maxH = min(420, maxScreenH - 88)
            let img = item.imageSize
            if img.width > 0 && img.height > 0 {
                let scale = min(maxW / img.width, maxH / img.height, 1.0)
                let w = max(240, (img.width * scale).rounded())
                let h = max(160, (img.height * scale).rounded())
                return (NSSize(width: w + 28, height: h + 88), false)
            }
            return (NSSize(width: 340, height: 280), false)
        }

        let lines = SecretLineParser.parse(item.text ?? "")
        let bodyFont = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .medium)
        let labelFont = NSFont.systemFont(ofSize: 9.5, weight: .semibold)
        let bodyAttrs: [NSAttributedString.Key: Any] = [.font: bodyFont]
        let labelAttrs: [NSAttributedString.Key: Any] = [.font: labelFont]

        // Choose compact width (348pt) for short snippets, expanding up to ~468pt for wrapped paragraphs/code.
        // Cap width scan to first 80 lines so huge multi-hundred-line pastes never block drop layout.
        var maxSingleLineNeeded: CGFloat = 0
        for line in lines.prefix(80) {
            let display = line.label != nil ? line.copyValue : line.rawLine
            let textW = (display as NSString).size(withAttributes: bodyAttrs).width
            let labelW = line.label.map { ($0 as NSString).size(withAttributes: labelAttrs).width + 18 } ?? 0
            maxSingleLineNeeded = max(maxSingleLineNeeded, textW + labelW + 124)
            if maxSingleLineNeeded >= 468 { break }
        }
        let targetWidth: CGFloat
        if maxSingleLineNeeded <= 348 {
            targetWidth = 348
        } else {
            targetWidth = min(min(468, maxScreenW), ceil(maxSingleLineNeeded / 12) * 12)
        }

        // Measure actual wrapped height of every row at targetWidth, stopping as soon as
        // content exceeds maxScreenH so long logs open instantly with scrolling enabled.
        var rowsTotalH: CGFloat = 0
        var measuredRows = 0
        let heightBudget = maxScreenH + 24
        for line in lines {
            let display = line.label != nil ? line.copyValue : line.rawLine
            let labelExtra = line.label.map { ($0 as NSString).size(withAttributes: labelAttrs).width + 18 } ?? 0
            // 28 outer shadow + 18 list horiz padding + 16 row horiz padding + 54 copy pill & gap
            let textColW = max(140, targetWidth - 116 - labelExtra)
            let rect = (display as NSString).boundingRect(
                with: NSSize(width: textColW, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: bodyAttrs
            )
            // SwiftUI monospaced mixed CJK/Latin text is slightly taller than raw NSAttributedString metrics.
            let textH = max(16, ceil(rect.height * 1.18) + 4)
            let rowH = max(28, textH + 10)
            rowsTotalH += rowH
            measuredRows += 1
            if rowsTotalH + CGFloat(max(0, measuredRows - 1)) * 5 + 119 > heightBudget {
                break
            }
        }
        let interRowGaps = CGFloat(max(0, measuredRows - 1)) * 5
        // Chrome: 28 shadow + 38 header + 1 divider + 16 list vert padding + 26 footer + 10 cushion = 119
        let idealTotalH = ceil(rowsTotalH + interRowGaps + 119)
        let clampedH = min(maxScreenH, max(148, idealTotalH))
        let needsScroll = measuredRows < lines.count || idealTotalH > maxScreenH + 2
        return (NSSize(width: targetWidth, height: clampedH), needsScroll)
    }
    enum StickyCopyBurnOutcome: Equatable {
        case keep
        case burnLineOnly
        case burnWholeCard
    }

    /// Pure decision rule for sticky burn-after-copy:
    /// - When `autoBurn` is off → keep.
    /// - Copying all (`copiedAll`) or copying the last remaining line (`remainingVisibleLines <= 1`) → burn whole card.
    /// - Copying one line while more lines remain → burn that line only.
    static func copyBurnOutcome(remainingVisibleLines: Int, copiedAll: Bool, autoBurn: Bool) -> StickyCopyBurnOutcome {
        guard autoBurn else { return .keep }
        if copiedAll || remainingVisibleLines <= 1 {
            return .burnWholeCard
        }
        return .burnLineOnly
    }
}

/// Borderless Always-On-Top sticky panel that stays visible across apps and moves smoothly when dragged.
private final class StickyNotePanel: NSPanel {
    init(contentRect: NSRect) {
        super.init(contentRect: contentRect, styleMask: [.borderless], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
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

/// Explicit native AppKit window drag handle mounted ONLY on the sticky header bar
/// (never on the footer or card background, so footer pills keep clean arrow cursors and hits).
private struct StickyWindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> DragSurfaceView { DragSurfaceView() }
    func updateNSView(_ nsView: DragSurfaceView, context: Context) {}

    final class DragSurfaceView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) {
            window?.performDrag(with: event)
        }
    }
}

/// Native 8-direction edge & corner resize overlay mounted slightly OUTSIDE the card's border
/// (flipped Y coordinate space: y=0 at top, y=maxY at bottom) so resize bands never overlap
/// footer controls like 「逐行 / 整段 / 分词」 or 「逐行即焚」 and cursors always match visually.
private struct StickyWindowEdgeResizeOverlay: NSViewRepresentable {
    func makeNSView(context: Context) -> EdgeResizeNSView { EdgeResizeNSView() }
    func updateNSView(_ nsView: EdgeResizeNSView, context: Context) {}

    final class EdgeResizeNSView: NSView {
        struct EdgeMask: OptionSet {
            let rawValue: Int
            static let left   = EdgeMask(rawValue: 1 << 0)
            static let right  = EdgeMask(rawValue: 1 << 1)
            static let top    = EdgeMask(rawValue: 1 << 2)
            static let bottom = EdgeMask(rawValue: 1 << 3)
        }

        // Overlay sits 8pt outside the visible rounded card border, so 10pt edgeBand only kisses
        // 2pt of the hairline rim and 16pt cornerBand stays strictly on the outer corner halo.
        private let edgeBand: CGFloat = 10
        private let cornerBand: CGFloat = 16
        private var activeEdges: EdgeMask = []
        private var dragStartMouse: NSPoint = .zero
        private var dragStartFrame: NSRect = .zero

        override var isFlipped: Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        private func edges(at localPoint: NSPoint) -> EdgeMask {
            let b = bounds
            guard b.width > cornerBand * 2, b.height > cornerBand * 2 else { return [] }
            let nearL = localPoint.x <= edgeBand
            let nearR = localPoint.x >= b.maxX - edgeBand
            let nearT = localPoint.y <= edgeBand
            let nearB = localPoint.y >= b.maxY - edgeBand

            let cornerL = localPoint.x <= cornerBand
            let cornerR = localPoint.x >= b.maxX - cornerBand
            let cornerT = localPoint.y <= cornerBand
            let cornerB = localPoint.y >= b.maxY - cornerBand

            if cornerL && cornerT { return [.left, .top] }
            if cornerR && cornerT { return [.right, .top] }
            if cornerL && cornerB { return [.left, .bottom] }
            if cornerR && cornerB { return [.right, .bottom] }

            var m: EdgeMask = []
            if nearL { m.insert(.left) }
            if nearR { m.insert(.right) }
            if nearT { m.insert(.top) }
            if nearB { m.insert(.bottom) }
            return m
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            let local = convert(point, from: superview)
            return edges(at: local).isEmpty ? nil : self
        }

        private func cursor(for mask: EdgeMask) -> NSCursor {
            if #available(macOS 15.0, *) {
                if mask == [.left, .top] { return .frameResize(position: .topLeft, directions: .all) }
                if mask == [.right, .top] { return .frameResize(position: .topRight, directions: .all) }
                if mask == [.left, .bottom] { return .frameResize(position: .bottomLeft, directions: .all) }
                if mask == [.right, .bottom] { return .frameResize(position: .bottomRight, directions: .all) }
                if mask == .left { return .frameResize(position: .left, directions: .all) }
                if mask == .right { return .frameResize(position: .right, directions: .all) }
                if mask == .top { return .frameResize(position: .top, directions: .all) }
                if mask == .bottom { return .frameResize(position: .bottom, directions: .all) }
            }
            if mask.contains(.left) || mask.contains(.right) {
                if !mask.contains(.top) && !mask.contains(.bottom) { return .resizeLeftRight }
            }
            if mask.contains(.top) || mask.contains(.bottom) {
                if !mask.contains(.left) && !mask.contains(.right) { return .resizeUpDown }
            }
            return .resizeLeftRight
        }

        override func resetCursorRects() {
            let b = bounds
            guard b.width > cornerBand * 2, b.height > cornerBand * 2 else { return }
            let c = cornerBand
            let e = edgeBand
            // Flipped coordinates: y = 0 is TOP, y = b.maxY is BOTTOM
            addCursorRect(NSRect(x: 0, y: 0, width: c, height: c), cursor: cursor(for: [.left, .top]))
            addCursorRect(NSRect(x: b.maxX - c, y: 0, width: c, height: c), cursor: cursor(for: [.right, .top]))
            addCursorRect(NSRect(x: 0, y: b.maxY - c, width: c, height: c), cursor: cursor(for: [.left, .bottom]))
            addCursorRect(NSRect(x: b.maxX - c, y: b.maxY - c, width: c, height: c), cursor: cursor(for: [.right, .bottom]))
            // 4 edges (between corners)
            addCursorRect(NSRect(x: 0, y: c, width: e, height: b.height - 2 * c), cursor: cursor(for: .left))
            addCursorRect(NSRect(x: b.maxX - e, y: c, width: e, height: b.height - 2 * c), cursor: cursor(for: .right))
            addCursorRect(NSRect(x: c, y: 0, width: b.width - 2 * c, height: e), cursor: cursor(for: .top))
            addCursorRect(NSRect(x: c, y: b.maxY - e, width: b.width - 2 * c, height: e), cursor: cursor(for: .bottom))
        }

        override func mouseDown(with event: NSEvent) {
            guard let w = window else { return }
            let local = convert(event.locationInWindow, from: nil)
            activeEdges = edges(at: local)
            guard !activeEdges.isEmpty else { return }
            dragStartMouse = NSEvent.mouseLocation
            dragStartFrame = w.frame
            cursor(for: activeEdges).push()
        }

        override func mouseDragged(with event: NSEvent) {
            guard let w = window, !activeEdges.isEmpty else { return }
            let cur = NSEvent.mouseLocation
            let dx = cur.x - dragStartMouse.x
            let dy = cur.y - dragStartMouse.y
            let minS = w.minSize
            let maxS = w.maxSize

            var newX = dragStartFrame.origin.x
            var newY = dragStartFrame.origin.y
            var newW = dragStartFrame.width
            var newH = dragStartFrame.height

            if activeEdges.contains(.right) {
                newW = min(max(minS.width, dragStartFrame.width + dx), maxS.width)
            } else if activeEdges.contains(.left) {
                newW = min(max(minS.width, dragStartFrame.width - dx), maxS.width)
                newX = dragStartFrame.maxX - newW
            }

            if activeEdges.contains(.top) {
                newH = min(max(minS.height, dragStartFrame.height + dy), maxS.height)
            } else if activeEdges.contains(.bottom) {
                newH = min(max(minS.height, dragStartFrame.height - dy), maxS.height)
                newY = dragStartFrame.maxY - newH
            }

            w.setFrame(NSRect(x: newX.rounded(), y: newY.rounded(), width: newW.rounded(), height: newH.rounded()), display: true)
            w.invalidateShadow()
        }

        override func mouseUp(with event: NSEvent) {
            if !activeEdges.isEmpty {
                NSCursor.pop()
                activeEdges = []
                window?.invalidateCursorRects(for: self)
            }
        }
    }
}

// MARK: - Sticky Note View with Ember Burn-After-Reading Animation

private struct FloatingStickyNoteView: View {
    let item: ClipItem
    let isSecret: Bool
    let initiallyOverflowing: Bool
    let onCopyLine: (String, Bool) -> Void
    let onCopyImage: (Bool) -> Void
    let onOCR: (() -> Void)?
    let onToast: (String, String, String?) -> Void
    let onBurnComplete: () -> Void

    @ObservedObject private var settings = PolaSettings.shared
    @ObservedObject private var speaker = SystemSpeechSpeaker.shared
    @Environment(\.colorScheme) private var scheme
    @State private var copiedLineID: Int?
    @State private var copiedAll = false
    @State private var burningLineIDs: Set<Int> = []
    @State private var burnedLineIDs: Set<Int> = []
    @State private var burning = false
    @State private var burnProgress: CGFloat = 0
    @State private var localAutoBurn: Bool
    @State private var textMode: StickyTextMode
    @State private var explodeGranularity: TokenGranularity = .character
    @State private var selectedTokenIDs: Set<Int> = []
    @State private var tokenFrames: [Int: CGRect] = [:]
    @State private var dragSelecting: Bool? = nil
    @State private var copiedExploded = false

    init(item: ClipItem, isSecret: Bool, initiallyOverflowing: Bool,
         initialMode: StickyTextMode = .lines,
         onCopyLine: @escaping (String, Bool) -> Void,
         onCopyImage: @escaping (Bool) -> Void,
         onOCR: (() -> Void)?, onToast: @escaping (String, String, String?) -> Void,
         onBurnComplete: @escaping () -> Void) {
        self.item = item
        self.isSecret = isSecret
        self.initiallyOverflowing = initiallyOverflowing
        self.onCopyLine = onCopyLine
        self.onCopyImage = onCopyImage
        self.onOCR = onOCR
        self.onToast = onToast
        self.onBurnComplete = onBurnComplete
        _localAutoBurn = State(initialValue: PolaSettings.shared.stickyAutoBurnOnCopy)
        let parsedCount = SecretLineParser.parse(item.text ?? "").count
        let resolvedInitial: StickyTextMode = (initialMode == .lines && parsedCount <= 1) ? .paragraph : initialMode
        _textMode = State(initialValue: resolvedInitial)
    }

    private var lines: [SecretLine] {
        SecretLineParser.parse(item.text ?? "")
    }

    private var visibleLines: [SecretLine] {
        lines.filter { !burnedLineIDs.contains($0.id) }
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
                            let autoBurn = localAutoBurn
                            onCopyImage(autoBurn)
                            copiedAll = true
                            if autoBurn {
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { triggerBurn() }
                            } else {
                                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copiedAll = false }
                            }
                        }
                    } else {
                        headerChip(copiedAll ? "已复制 ✓" : (lines.count > 1 ? "全部" : "复制"), symbol: "doc.on.doc") {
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
                } else if textMode == .explode {
                    explodeBody
                } else if lines.count > 1 && textMode == .lines {
                    textLinesBody
                } else {
                    wholeTextBody
                }

                // Clean footer: [逐行 | 整段 | 分词 switch] ... [mini auto-burn toggle]
                HStack(spacing: 6) {
                    if item.kind != .image {
                        HStack(spacing: 1) {
                            if lines.count > 1 {
                                modeSegment("逐行", active: textMode == .lines) {
                                    withAnimation(.easeInOut(duration: 0.14)) { textMode = .lines }
                                }
                            }
                            modeSegment("整段", active: textMode == .paragraph) {
                                withAnimation(.easeInOut(duration: 0.14)) { textMode = .paragraph }
                            }
                            modeSegment("分词", active: textMode == .explode) {
                                withAnimation(.easeInOut(duration: 0.14)) { textMode = .explode }
                            }
                        }
                        .padding(1.5)
                        .background(Capsule().fill(Color.primary.opacity(0.06)))
                        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.6))
                        .help("切换「逐行」单行卡片、「整段」自由划选、或「分词」涂抹炸词")
                    } else if isSecret {
                        Text("密文")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(cardSecondary)
                    }

                    Spacer(minLength: 4)

                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) { localAutoBurn.toggle() }
                    } label: {
                        let isLineBurn = textMode == .lines && lines.count > 1 && item.kind != .image
                        HStack(spacing: 5) {
                            // Tactile mini toggle track so OFF vs ON is unmistakable at a glance
                            ZStack(alignment: localAutoBurn ? .trailing : .leading) {
                                Capsule()
                                    .fill(localAutoBurn ? Paper.vermilion : Color.primary.opacity(0.20))
                                    .frame(width: 18, height: 10)
                                Circle()
                                    .fill(Color.white)
                                    .frame(width: 8, height: 8)
                                    .shadow(color: .black.opacity(0.18), radius: 1, y: 0.5)
                                    .padding(1)
                            }
                            Text(localAutoBurn
                                 ? (isLineBurn ? "逐行即焚 · 剩 \(visibleLines.count) 项" : "复制即焚 · 开")
                                 : (isLineBurn ? "逐行即焚 · 关" : "复制即焚 · 关"))
                                .font(.system(size: 8.5, weight: localAutoBurn ? .semibold : .medium))
                        }
                        .foregroundStyle(localAutoBurn ? Paper.vermilion : cardSecondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(localAutoBurn ? Paper.vermilion.opacity(0.13) : Color.primary.opacity(0.05)))
                        .overlay(Capsule().strokeBorder(localAutoBurn ? Paper.vermilion.opacity(0.45) : Color.primary.opacity(0.12), lineWidth: 0.7))
                    }
                    .buttonStyle(.plain)
                    .help("点击切换（仅对当前便利贴生效）：开启后复制即销毁，关闭则保留原文")
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
            }
            .background(cardFill)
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
            .shadow(color: burning ? Paper.vermilion.opacity(0.35) : .clear, radius: burning ? 6 : 0, y: 0)
            .scaleEffect(burning ? (1.0 - 0.14 * burnProgress) : 1.0)
            .rotationEffect(.degrees(burning ? Double(-2.8 * burnProgress) : 0))
            .offset(y: burning ? (-16 * burnProgress) : 0)
            .blur(radius: burning ? (2.6 * burnProgress) : 0)
            .opacity(burning ? Double(max(0, 1.0 - burnProgress * 1.15)) : 1.0)
            .padding(8)
            // Outer-halo 8-direction window resize: straddles outside the rounded card border so
            // footer pills (逐行/整段/分词 & 逐行即焚) never collide with resize hit bands or cursors.
            .overlay {
                if !burning {
                    StickyWindowEdgeResizeOverlay()
                }
            }
        }
        .padding(6)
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

    private var explodeBody: some View {
        let tokens = TextTokenizer.explode(item.text ?? "", granularity: explodeGranularity)
        let accent = Paper.accent(for: scheme)
        let groupedLines: [(lineIndex: Int, items: [ExplodedToken])] = {
            var order: [Int] = []
            var map: [Int: [ExplodedToken]] = [:]
            for t in tokens {
                if map[t.lineIndex] == nil { order.append(t.lineIndex) }
                map[t.lineIndex, default: []].append(t)
            }
            return order.map { ($0, map[$0] ?? []) }
        }()
        let selectedCount = tokens.reduce(0) { $0 + (selectedTokenIDs.contains($1.id) ? 1 : 0) }

        return VStack(spacing: 0) {
            // Compact Big-Bang toolbar: granularity [字|词], 全选, 清空, 复制已选
            HStack(spacing: 6) {
                HStack(spacing: 1) {
                    modeSegment("字", active: explodeGranularity == .character) {
                        explodeGranularity = .character
                        selectedTokenIDs.removeAll()
                        tokenFrames.removeAll()
                    }
                    modeSegment("词", active: explodeGranularity == .word) {
                        explodeGranularity = .word
                        selectedTokenIDs.removeAll()
                        tokenFrames.removeAll()
                    }
                }
                .padding(1.5)
                .background(Capsule().fill(Color.primary.opacity(0.06)))
                .help("「字」：中文逐字、英文整词（涂抹选词）；「词」：智能中英文分词")

                Button {
                    selectedTokenIDs = Set(tokens.map(\.id))
                } label: {
                    Text("全选")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(cardSecondary)
                        .padding(.horizontal, 6).padding(.vertical, 2.5)
                        .background(Capsule().fill(Color.primary.opacity(0.05)))
                }
                .buttonStyle(.plain)

                if selectedCount > 0 {
                    Button {
                        selectedTokenIDs.removeAll()
                    } label: {
                        Text("清空")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(cardSecondary)
                            .padding(.horizontal, 6).padding(.vertical, 2.5)
                            .background(Capsule().fill(Color.primary.opacity(0.05)))
                    }
                    .buttonStyle(.plain)
                }

                Spacer(minLength: 4)

                Button {
                    let joined = TextTokenizer.joinSelected(tokens, selectedIDs: selectedTokenIDs)
                    guard !joined.isEmpty else { return }
                    handleTextCopy(joined, lineID: -1)
                    copiedExploded = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copiedExploded = false }
                } label: {
                    Text(copiedExploded ? "已复制 ✓" : (selectedCount > 0 ? "复制已选 (\(selectedCount))" : "涂抹或点击选词"))
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(selectedCount > 0 || copiedExploded ? Color.white : cardSecondary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3.5)
                        .background(
                            Capsule().fill(
                                copiedExploded ? Color.green : (selectedCount > 0 ? accent : Color.primary.opacity(0.07))
                            )
                        )
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(selectedCount == 0 && !copiedExploded)
                let speakMeta = PolaCastQuickAction.compactButtonLabel(isSpeaking: speaker.isSpeaking)
                Button {
                    let joined = TextTokenizer.joinSelected(tokens, selectedIDs: selectedTokenIDs)
                    if speaker.isSpeaking {
                        PolaCastQuickAction.speak("", toast: onToast)
                    } else {
                        guard !joined.isEmpty else { return }
                        PolaCastQuickAction.speak(joined, toast: onToast)
                    }
                } label: {
                    Label(speakMeta.title, systemImage: speakMeta.symbol)
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(speaker.isSpeaking ? accent : cardSecondary)
                }
                .buttonStyle(.plain)
                .disabled(selectedCount == 0 && !speaker.isSpeaking)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)

            Divider().opacity(isSecret ? 0.14 : 0.08)

            // Paint-swipeable Big-Bang token canvas
            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(groupedLines, id: \.lineIndex) { group in
                        StickyTokenFlowLayout(spacing: 5, lineSpacing: 5) {
                            ForEach(group.items) { tok in
                                let isSelected = selectedTokenIDs.contains(tok.id)
                                Text(tok.text)
                                    .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium, design: tok.isASCIIWord ? .rounded : .default))
                                    .foregroundStyle(isSelected ? Paper.accentForeground(for: scheme) : cardInk)
                                    .padding(.horizontal, tok.text.count == 1 && !tok.isASCIIWord ? 6.5 : 8)
                                    .padding(.vertical, 4)
                                    .background(
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .fill(
                                                isSelected
                                                    ? accent
                                                    : (isSecret ? Color.white.opacity(0.08) : Color.primary.opacity(scheme == .dark ? 0.10 : 0.055))
                                            )
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .strokeBorder(
                                                isSelected ? Color.white.opacity(0.25) : Color.primary.opacity(0.06),
                                                lineWidth: 0.7
                                            )
                                    )
                                    .background(
                                        GeometryReader { geo in
                                            Color.clear.preference(
                                                key: ExplodedTokenFrameKey.self,
                                                value: [tok.id: geo.frame(in: .named("explodeCanvas"))]
                                            )
                                        }
                                    )
                            }
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .coordinateSpace(name: "explodeCanvas")
                .onPreferenceChange(ExplodedTokenFrameKey.self) { frames in
                    tokenFrames = frames
                }
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .named("explodeCanvas"))
                        .onChanged { value in
                            guard let hitID = hitToken(at: value.location) else { return }
                            if dragSelecting == nil {
                                dragSelecting = !selectedTokenIDs.contains(hitID)
                            }
                            if let mode = dragSelecting {
                                if mode {
                                    selectedTokenIDs.insert(hitID)
                                } else {
                                    selectedTokenIDs.remove(hitID)
                                }
                            }
                        }
                        .onEnded { _ in
                            dragSelecting = nil
                        }
                )
            }
            .frame(maxHeight: .infinity)
        }
    }

    private func hitToken(at point: CGPoint) -> Int? {
        for (id, rect) in tokenFrames {
            if rect.insetBy(dx: -2, dy: -2).contains(point) {
                return id
            }
        }
        return nil
    }

    private var wholeTextBody: some View {
        let fullText = item.text ?? ""
        return ScrollView(.vertical, showsIndicators: initiallyOverflowing) {
            VStack(alignment: .leading, spacing: 8) {
                Text(fullText)
                    .font(.system(size: 12, weight: .regular, design: .monospaced))
                    .foregroundStyle(cardInk)
                    .lineSpacing(3.5)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
        }
        .frame(maxHeight: .infinity)
    }

    private func modeSegment(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 8.5, weight: active ? .semibold : .medium))
                .foregroundStyle(active ? cardInk : cardSecondary)
                .padding(.horizontal, 6.5)
                .padding(.vertical, 2)
                .background(
                    Capsule().fill(active ? (isSecret || scheme == .dark ? Color.white.opacity(0.14) : Color.white.opacity(0.92)) : Color.clear)
                )
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private var textLinesBody: some View {
        ScrollView(.vertical, showsIndicators: initiallyOverflowing) {
            VStack(alignment: .leading, spacing: 5) {
                ForEach(visibleLines) { line in
                    let isLineBurning = burningLineIDs.contains(line.id)
                    HStack(alignment: .top, spacing: 6) {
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
                                .padding(.top, 1)
                        }
                        Text(line.label != nil ? line.copyValue : line.rawLine)
                            .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(cardInk)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button {
                            handleTextCopy(line.copyValue, lineID: line.id)
                        } label: {
                            Text(isLineBurning ? "🔥" : (copiedLineID == line.id ? "✓" : "复制"))
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(copiedLineID == line.id ? Color.white : Paper.vermilion)
                                .padding(.horizontal, 7).padding(.vertical, 2.5)
                                .background(
                                    Capsule().fill(
                                        isLineBurning
                                            ? Paper.vermilion.opacity(0.32)
                                            : (copiedLineID == line.id
                                                ? Color.green
                                                : Paper.vermilion.opacity(isSecret ? 0.20 : 0.12))
                                    )
                                )
                                .fixedSize()
                        }
                        .buttonStyle(.plain)
                        .disabled(isLineBurning)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(
                                isLineBurning
                                    ? Paper.vermilion.opacity(0.28)
                                    : (isSecret ? Color.white.opacity(0.055) : Color.black.opacity(scheme == .dark ? 0.18 : 0.04))
                            )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(Paper.vermilion.opacity(isLineBurning ? 0.9 : 0), lineWidth: 1.1)
                    )
                    .scaleEffect(isLineBurning ? 0.94 : 1.0)
                    .offset(y: isLineBurning ? -4 : 0)
                    .blur(radius: isLineBurning ? 1.8 : 0)
                    .opacity(isLineBurning ? 0.08 : 1.0)
                    .animation(.easeIn(duration: 0.28), value: isLineBurning)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 8)
            .animation(.easeOut(duration: 0.20), value: burnedLineIDs)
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
        let autoBurn = localAutoBurn
        let remainingNow = visibleLines.filter { !burningLineIDs.contains($0.id) }.count
        let outcome = FloatingStickyNoteManager.copyBurnOutcome(
            remainingVisibleLines: remainingNow,
            copiedAll: lineID == -1,
            autoBurn: autoBurn
        )
        onCopyLine(text, outcome == .burnWholeCard)
        if lineID == -1 {
            copiedAll = true
            copiedLineID = nil
        } else {
            copiedLineID = lineID
            copiedAll = false
        }
        switch outcome {
        case .burnWholeCard:
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { triggerBurn() }
        case .burnLineOnly:
            burningLineIDs.insert(lineID)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.30) {
                burnedLineIDs.insert(lineID)
                burningLineIDs.remove(lineID)
                if visibleLines.isEmpty {
                    triggerBurn()
                }
            }
        case .keep:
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

enum StickyTextMode: Equatable {
    case lines
    case paragraph
    case explode
}

private struct ExplodedTokenFrameKey: PreferenceKey {
    static var defaultValue: [Int: CGRect] = [:]
    static func reduce(value: inout [Int: CGRect], nextValue: () -> [Int: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

private struct StickyTokenFlowLayout: Layout {
    var spacing: CGFloat = 5
    var lineSpacing: CGFloat = 5

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? 380
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowH: CGFloat = 0
        var usedW: CGFloat = 0

        for sub in subviews {
            let s = sub.sizeThatFits(.unspecified)
            if x > 0 && x + s.width > maxW {
                x = 0
                y += rowH + lineSpacing
                rowH = 0
            }
            usedW = max(usedW, x + s.width)
            rowH = max(rowH, s.height)
            x += s.width + spacing
        }
        return CGSize(width: min(maxW, usedW), height: y + rowH)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowH: CGFloat = 0

        for sub in subviews {
            let s = sub.sizeThatFits(.unspecified)
            if x > bounds.minX && x + s.width > bounds.maxX {
                x = bounds.minX
                y += rowH + lineSpacing
                rowH = 0
            }
            sub.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
            rowH = max(rowH, s.height)
            x += s.width + spacing
        }
    }
}
