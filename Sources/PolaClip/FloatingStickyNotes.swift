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
            return NSSize(width: min(420, max(320, screenWidth * 0.34)).rounded(), height: 176)
        }
        // Span 88% of the open top tray (minimum 640pt) with generous 148pt height so pulling
        // straight down from any card — left, middle, or right — lands effortlessly in the zone.
        let targetW = max(640, (trayWidth * 0.88).rounded())
        return NSSize(width: min(targetW, max(360, screenWidth - 32)).rounded(), height: 148)
    }

    private var panel: NSPanel?
    private var dropView: StickyDropDockNSView?
    private var onDropHandler: ((NSPoint) -> Void)?
    private var pendingHideWork: DispatchWorkItem?
    private var showGeneration = 0

    var isVisible: Bool { panel?.isVisible == true }
    var panelFrame: NSRect { panel?.isVisible == true ? (panel?.frame ?? .zero) : .zero }

    func applyScreenCaptureProtection(_ hide: Bool) {
        panel?.sharingType = ScreenCaptureProtection.sharingType(hide: hide)
    }

    /// Pre-allocates the borderless NSPanel and its GPU layers while the drawer opens,
    /// optionally pre-positioning it at the exact target frame so first-drag activation
    /// needs zero WindowServer frame resize/move IPC.
    func prewarm(below trayFrame: NSRect? = nil, sideLayout: Bool = false, side: EdgeSide = .left) {
        guard let trayFrame, trayFrame.width > 0 else {
            ensurePanel(initialSize: NSSize(width: 680, height: 148))
            return
        }
        let screen = NSScreen.screens.first { NSIntersectsRect($0.frame, trayFrame) }
            ?? NSScreen.main ?? NSScreen.screens[0]
        let vis = screen.visibleFrame
        let dockSize = Self.preferredDockSize(sideLayout: sideLayout, trayWidth: trayFrame.width, screenWidth: vis.width)
        ensurePanel(initialSize: dockSize)
        guard let p = panel, let v = dropView, !p.isVisible else { return }
        let targetFrame = Self.targetDockFrame(below: trayFrame, sideLayout: sideLayout, side: side, dockSize: dockSize, visibleFrame: vis)
        if p.frame != targetFrame {
            p.setFrame(targetFrame, display: false)
        }
        v.prepareForShow(size: dockSize, scale: screen.backingScaleFactor)
    }

    static func targetDockFrame(below trayFrame: NSRect, sideLayout: Bool, side: EdgeSide, dockSize: NSSize, visibleFrame vis: NSRect) -> NSRect {
        if sideLayout {
            let x = side == .left
                ? min(vis.maxX - dockSize.width - 8, trayFrame.maxX - 4)
                : max(vis.minX + 8, trayFrame.minX + 4 - dockSize.width)
            let y = min(max(vis.minY + 12, trayFrame.midY - dockSize.height / 2), vis.maxY - dockSize.height - 12)
            return NSRect(x: x.rounded(), y: y.rounded(), width: dockSize.width, height: dockSize.height)
        } else {
            let x = min(max(vis.minX + 8, trayFrame.midX - dockSize.width / 2), vis.maxX - dockSize.width - 8)
            let y = max(vis.minY + 8, trayFrame.minY + 4 - dockSize.height)
            return NSRect(x: x.rounded(), y: y.rounded(), width: dockSize.width, height: dockSize.height)
        }
    }

    /// Magnetic release fallback: if the mouse button goes up while over the dock (or within
    /// `magnetMargin` pt of its edges) before AppKit's `performDragOperation` fires, consume the
    /// drop once cleanly so `EdgeDrawer.poll()` can never kill an in-flight drop mid-release.
    @discardableResult
    func completeDropIfInside(point: NSPoint, magnetMargin: CGFloat = 20) -> Bool {
        guard isVisible, let handler = onDropHandler else { return false }
        let hit = (dropView?.isTargeted == true) || panelFrame.insetBy(dx: -magnetMargin, dy: -magnetMargin).contains(point)
        guard hit else { return false }
        onDropHandler = nil
        hide(animated: true)
        DispatchQueue.main.async {
            handler(point)
        }
        return true
    }

    /// Defers hiding briefly after mouse-up so AppKit's `performDragOperation` always wins the race.
    func scheduleHideAfterDragEnd(delay: TimeInterval = 0.14) {
        pendingHideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.hide(animated: true)
        }
        pendingHideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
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
            guard let self, let handler = self.onDropHandler else { return }
            self.onDropHandler = nil
            self.hide(animated: true)
            // Return from performDragOperation immediately so AppKit ends the drag session
            // at 0 ms, then create the sticky note & close the drawer on the next runloop tick.
            DispatchQueue.main.async {
                handler(dropPoint)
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
        pendingHideWork?.cancel()
        pendingHideWork = nil
        showGeneration += 1
        self.onDropHandler = onDrop
        let screen = NSScreen.screens.first { NSIntersectsRect($0.frame, trayFrame) }
            ?? NSScreen.main ?? NSScreen.screens[0]
        let vis = screen.visibleFrame
        let dockSize = Self.preferredDockSize(sideLayout: sideLayout, trayWidth: trayFrame.width, screenWidth: vis.width)

        ensurePanel(initialSize: dockSize)
        guard let p = panel, let v = dropView else { return }

        let targetFrame = Self.targetDockFrame(below: trayFrame, sideLayout: sideLayout, side: side, dockSize: dockSize, visibleFrame: vis)

        if p.frame != targetFrame {
            p.setFrame(targetFrame, display: false)
        }
        // Start hidden at opacity 0 BEFORE ordering front so frame 0 NEVER flashes at full opacity.
        v.prepareForShow(size: dockSize, scale: screen.backingScaleFactor, hiddenForEntrance: true)
        p.alphaValue = 1
        p.orderFrontRegardless()
        v.playEntranceAnimation()
    }

    func hide(animated: Bool = false) {
        pendingHideWork?.cancel()
        pendingHideWork = nil
        onDropHandler = nil
        showGeneration += 1
        let gen = showGeneration
        guard let p = panel, p.isVisible else {
            dropView?.resetVisualState()
            return
        }
        if !animated {
            dropView?.resetVisualState()
            p.orderOut(nil)
            return
        }
        dropView?.playExitAnimation { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.showGeneration == gen else { return }
                self.dropView?.resetVisualState()
                self.panel?.orderOut(nil)
            }
        }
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
        registerForDraggedTypes([
            .fileURL, .URL, .string, .rtf, .html, .png, .tiff,
            NSPasteboard.PasteboardType("public.utf8-plain-text"),
            NSPasteboard.PasteboardType("public.image"),
            NSPasteboard.PasteboardType("public.jpeg"),
            NSPasteboard.PasteboardType("public.item"),
            NSPasteboard.PasteboardType("public.content"),
        ])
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
        // Constant blur radius eliminates 120Hz Gaussian shadow re-rasterization on drag hover!
        bgLayer.shadowRadius = 10
        contentContainer.addSublayer(bgLayer)

        borderLayer.fillColor = NSColor.clear.cgColor
        borderLayer.lineDashPattern = [6, 4]
        contentContainer.addSublayer(borderLayer)

        titleLayer.alignmentMode = .center
        titleLayer.truncationMode = .end
        titleLayer.isWrapped = false
        titleLayer.font = NSFont.systemFont(ofSize: 13.5, weight: .semibold)
        titleLayer.fontSize = 13.5
        contentContainer.addSublayer(titleLayer)

        subtitleLayer.alignmentMode = .center
        subtitleLayer.truncationMode = .end
        subtitleLayer.isWrapped = false
        subtitleLayer.font = NSFont.systemFont(ofSize: 10.5, weight: .medium)
        subtitleLayer.fontSize = 10.5
        contentContainer.addSublayer(subtitleLayer)
    }

    func prepareForShow(size: NSSize, scale: CGFloat, hiddenForEntrance: Bool = false) {
        contentContainer.removeAllAnimations()
        isTargeted = false
        if frame.size != size {
            frame = NSRect(origin: .zero, size: size)
        }
        layoutLayers(size: size, scale: scale)
        updateAppearance(animated: false)
        if hiddenForEntrance {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            contentContainer.opacity = 0.0
            contentContainer.transform = CATransform3DTranslate(CATransform3DMakeScale(0.975, 0.975, 1), 0, 8, 0)
            CATransaction.commit()
        }
    }

    func playEntranceAnimation() {
        contentContainer.removeAllAnimations()
        let startTransform = CATransform3DTranslate(CATransform3DMakeScale(0.975, 0.975, 1), 0, 8, 0)
        let timing = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)

        let opacity = CABasicAnimation(keyPath: "opacity")
        opacity.fromValue = 0.0
        opacity.toValue = 1.0
        opacity.duration = 0.17
        opacity.timingFunction = timing

        let transform = CABasicAnimation(keyPath: "transform")
        transform.fromValue = NSValue(caTransform3D: startTransform)
        transform.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        transform.duration = 0.17
        transform.timingFunction = timing

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        contentContainer.opacity = 1.0
        contentContainer.transform = CATransform3DIdentity
        CATransaction.commit()

        contentContainer.add(opacity, forKey: "entranceOpacity")
        contentContainer.add(transform, forKey: "entranceTransform")
    }

    func playExitAnimation(completion: @escaping () -> Void) {
        contentContainer.removeAllAnimations()
        let endTransform = CATransform3DTranslate(CATransform3DMakeScale(0.98, 0.98, 1), 0, 5, 0)
        let timing = CAMediaTimingFunction(name: .easeOut)

        let opacity = CABasicAnimation(keyPath: "opacity")
        opacity.fromValue = contentContainer.presentation()?.opacity ?? contentContainer.opacity
        opacity.toValue = 0.0
        opacity.duration = 0.10
        opacity.timingFunction = timing

        let transform = CABasicAnimation(keyPath: "transform")
        transform.fromValue = NSValue(caTransform3D: contentContainer.presentation()?.transform ?? contentContainer.transform)
        transform.toValue = NSValue(caTransform3D: endTransform)
        transform.duration = 0.10
        transform.timingFunction = timing

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        contentContainer.opacity = 0.0
        contentContainer.transform = endTransform
        CATransaction.commit()

        CATransaction.begin()
        CATransaction.setCompletionBlock { completion() }
        contentContainer.add(opacity, forKey: "exitOpacity")
        contentContainer.add(transform, forKey: "exitTransform")
        CATransaction.commit()
    }

    func resetVisualState() {
        contentContainer.removeAllAnimations()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        contentContainer.opacity = 1.0
        contentContainer.transform = CATransform3DIdentity
        CATransaction.commit()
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

        // 14pt invisible magnetic catch margin around the visible dashed box (flush up to tray edge)
        let insetRect = NSRect(origin: .zero, size: size).insetBy(dx: 14, dy: 14)
        let radius: CGFloat = 16
        let bgPath = CGPath(roundedRect: insetRect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        let borderRect = insetRect.insetBy(dx: 1, dy: 1)
        let borderPath = CGPath(roundedRect: borderRect, cornerWidth: radius - 1, cornerHeight: radius - 1, transform: nil)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        contentContainer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        contentContainer.position = CGPoint(x: size.width / 2, y: size.height / 2)
        contentContainer.bounds = NSRect(origin: .zero, size: size)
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
            ? L10n.tr("✨ 松手即贴 · 立即生成桌面置顶便利贴")
            : L10n.tr("📌 拖到这里松手 · 贴成桌面置顶便利贴")
        let subText = isTargeted
            ? L10n.tr("置顶于所有窗口之上 · 支持自由拖动、右下角缩放与逐行阅后即焚")
            : L10n.tr("贴到桌面自由拖动与缩放 · 继续往下拖则正常发送到微信 / T3 / 访达")
        let titleColor = isTargeted
            ? Paper.accentNS
            : (isDark ? NSColor.white.withAlphaComponent(0.94) : NSColor.labelColor)
        let subColor = isTargeted
            ? Paper.accentNS.withAlphaComponent(0.82)
            : (isDark ? NSColor.white.withAlphaComponent(0.56) : NSColor.secondaryLabelColor)

        // Update text strings instantaneously (no Core Text font-weight churn during drag hover)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        titleLayer.foregroundColor = titleColor.cgColor
        titleLayer.string = titleText
        subtitleLayer.foregroundColor = subColor.cgColor
        subtitleLayer.string = subText
        CATransaction.commit()

        // Animate ONLY cheap pure-GPU color & uniform transform properties at 120fps
        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        CATransaction.setAnimationDuration(0.12)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0))
        bgLayer.fillColor = bg.cgColor
        bgLayer.shadowColor = shadowColor
        borderLayer.strokeColor = strokeColor
        borderLayer.lineWidth = isTargeted ? 2.0 : 1.4
        if animated {
            contentContainer.transform = isTargeted
                ? CATransform3DMakeScale(1.016, 1.016, 1)
                : CATransform3DIdentity
        }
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
    var onAnnotate: ((ClipItem) -> Void)?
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
                    if PolaSettings.shared.effectiveStickyBurnAnimation {
                        self?.onToast?("flame.fill", L10n.tr("已复制并阅后即焚"), isSecret ? L10n.tr("原密码本仍安全留在「密钥」") : nil)
                    } else {
                        self?.onToast?("checkmark.circle.fill", L10n.tr("已复制并自动关闭"), isSecret ? L10n.tr("原密码本仍安全留在「密钥」") : nil)
                    }
                }
            },
            onCopyImage: { [weak self] burnAfter in
                ClipboardWatcher.copy(item)
                if burnAfter {
                    if PolaSettings.shared.effectiveStickyBurnAnimation {
                        self?.onToast?("flame.fill", L10n.tr("已复制图片并阅后即焚"), nil)
                    } else {
                        self?.onToast?("checkmark.circle.fill", L10n.tr("已复制图片并自动关闭"), nil)
                    }
                }
            },
            onOCR: item.kind == .image ? { [weak self] in self?.onOCR?(item) } : nil,
            onAnnotate: item.kind == .image ? { [weak self] in self?.onAnnotate?(item) } : nil,
            onToast: { [weak self] symbol, title, detail in
                self?.onToast?(symbol, title, detail)
            },
            onBurnComplete: { [weak self] in
                let fade = !PolaSettings.shared.effectiveStickyBurnAnimation && !PolaSettings.shared.reduceAllMotion
                self?.dismiss(id: noteID, fadeOut: fade)
            }
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .polaTint()
        .polaLocalizedRoot()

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

        // Silky GPU pop-in entrance (respecting motion preferences)
        p.contentView?.wantsLayer = true
        if PolaSettings.shared.reduceAllMotion {
            p.alphaValue = 1
            p.orderFrontRegardless()
        } else {
            p.alphaValue = 0
            p.orderFrontRegardless()
            if PolaSettings.shared.effectiveTrayMicroAnimations, let layer = p.contentView?.layer {
                let b = layer.bounds
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                layer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
                layer.position = CGPoint(x: b.midX, y: b.midY)
                layer.transform = CATransform3DIdentity
                CATransaction.commit()
                let spring = CASpringAnimation(keyPath: "transform")
                spring.fromValue = NSValue(caTransform3D: CATransform3DMakeScale(0.93, 0.93, 1))
                spring.toValue = NSValue(caTransform3D: CATransform3DIdentity)
                spring.mass = 1.0
                spring.stiffness = 380
                spring.damping = 28
                spring.duration = spring.settlingDuration
                layer.add(spring, forKey: "stickyPopIn")
            }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.15
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
                p.animator().alphaValue = 1
            }
        }
        return noteID
    }

    func dismiss(id: UUID, fadeOut: Bool) {
        guard fadeOut, let entry = entries[id] else {
            remove(id: id)
            return
        }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.15
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            entry.panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            Task { @MainActor in
                self?.remove(id: id)
            }
        })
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

/// Borderless Always-On-Top sticky panel that stays visible across apps and moves smoothly at 120fps.
/// Uses `hasShadow = false` (shadow is drawn as a hardware vector path inside the 14pt card halo)
/// so macOS WindowServer never recomputes dynamic transparent alpha shadows during window drag/resize.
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

            w.setFrame(NSRect(x: newX.rounded(), y: newY.rounded(), width: newW.rounded(), height: newH.rounded()), display: false)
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

struct FloatingStickyNoteView: View {
    let item: ClipItem
    let isSecret: Bool
    let initiallyOverflowing: Bool
    let onCopyLine: (String, Bool) -> Void
    let onCopyImage: (Bool) -> Void
    let onOCR: (() -> Void)?
    let onAnnotate: (() -> Void)?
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
    @State private var burnStartedAt: Date? = nil
    @State private var burnSnapshot: CGImage? = nil
    @State private var burnSeed: Float = 1.37
    @State private var readCardMetrics: (() -> (size: CGSize, scale: CGFloat)?)? = nil
    @State private var stickyImage: NSImage? = nil
    @State private var localAutoBurn: Bool
    @State private var textMode: StickyTextMode
    @State private var explodeGranularity: TokenGranularity = .character
    @State private var selectedTokenIDs: Set<Int> = []
    @State private var tokenFrames: [Int: CGRect] = [:]
    @State private var dragSelecting: Bool? = nil
    @State private var copiedExploded = false
    // In-place OCR state for floating image sticky notes (Google-Lens style overlay + Big-Bang explode)
    @State private var ocrBlocks: [ImageOCR.LineBlock] = []
    @State private var ocrSelectedBlockIndices: Set<Int> = []
    @State private var ocrRecognizing = false
    @State private var ocrMode: ImageStickyOCRMode = .image
    @State private var ocrMarquee: CGRect? = nil
    // 7x7 Optical Pixel Color Loupe state for floating image sticky notes
    @State private var loupeSampler: OpticalPixelSampler? = nil
    @State private var loupeCursor: CGPoint? = nil
    @State private var loupeReading: OpticalLoupeReading? = nil
    @State private var recentPickedHexes: [String] = []
    /// Live card width so header/footer/OCR controls scale smoothly when the user drags a sticky note larger.
    @State private var cardWidth: CGFloat = 320

    /// Smooth responsive UI chrome scale: 1.0× at narrow/compact widths (<= 360pt),
    /// scaling cleanly up to 1.32× as the sticky note is dragged wide (>= 760pt).
    private var uiScale: CGFloat {
        let t = min(max((cardWidth - 360) / 400, 0), 1)
        return 1.0 + t * 0.32
    }

    private enum ImageStickyOCRMode {
        case image, overlay, explode, paragraph, loupe
    }

    private var ocrStructuredLines: [ImageOCR.StructuredLine] {
        let sel = ocrSelectedBlockIndices.isEmpty ? nil : ocrSelectedBlockIndices
        return ImageOCR.layoutLines(from: ocrBlocks, selectedIndices: sel)
    }

    private var ocrJoinedText: String {
        let sel = ocrSelectedBlockIndices.isEmpty ? nil : ocrSelectedBlockIndices
        return ImageOCR.formatStructuredText(from: ocrBlocks, selectedIndices: sel)
    }

    private var activeBodyText: String {
        item.kind == .image ? ocrJoinedText : (item.text ?? "")
    }

    private func runInPlaceImageOCR() {
        if !ocrBlocks.isEmpty {
            withAnimation(.easeInOut(duration: 0.14)) {
                ocrMode = (ocrMode == .image) ? .overlay : .image
            }
            return
        }
        guard let url = item.imageURL, !ocrRecognizing else { return }
        ocrRecognizing = true
        ImageOCR.recognizeBlocks(url: url) { result in
            Task { @MainActor in
                ocrRecognizing = false
                switch result {
                case .success(let blocks):
                    if blocks.isEmpty {
                        onToast("text.viewfinder", L10n.tr("未在图片中识别到文字"), nil)
                    } else {
                        ocrBlocks = blocks
                        ocrSelectedBlockIndices.removeAll()
                        selectedTokenIDs.removeAll()
                        withAnimation(.easeInOut(duration: 0.16)) {
                            ocrMode = .overlay
                        }
                    }
                case .failure:
                    onToast("exclamationmark.triangle", L10n.tr("无法识别图片文字"), nil)
                }
            }
        }
    }

    init(item: ClipItem, isSecret: Bool, initiallyOverflowing: Bool,
         initialMode: StickyTextMode = .lines,
         onCopyLine: @escaping (String, Bool) -> Void,
         onCopyImage: @escaping (Bool) -> Void,
         onOCR: (() -> Void)?, onAnnotate: (() -> Void)? = nil, onToast: @escaping (String, String, String?) -> Void,
         onBurnComplete: @escaping () -> Void) {
        self.item = item
        self.isSecret = isSecret
        self.initiallyOverflowing = initiallyOverflowing
        self.onCopyLine = onCopyLine
        self.onCopyImage = onCopyImage
        self.onOCR = onOCR
        self.onAnnotate = onAnnotate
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
        if isSecret { return L10n.tr("临时密文便利贴") }
        if item.kind == .image { return L10n.tr("置顶参考图") }
        if item.kind == .link { return L10n.tr("置顶链接") }
        return L10n.tr("临时便利贴")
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
            if burning, let snap = burnSnapshot {
                // Keep exact layout size invisible underneath while 120fps Metal shader burns the live Retina snapshot.
                stickyShell(burnProgress: 0, elapsed: 0)
                    .opacity(0)
                    .allowsHitTesting(false)
                MetalPaperBurnOverlay(snapshot: snap, seed: burnSeed) {
                    onBurnComplete()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .allowsHitTesting(false)
            } else if burning, let start = burnStartedAt {
                TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { timeline in
                    let raw = timeline.date.timeIntervalSince(start) / PaperBurnMath.duration
                    let p = CGFloat(min(max(raw, 0), 1))
                    stickyShell(burnProgress: p, elapsed: timeline.date.timeIntervalSince(start))
                }
            } else {
                stickyShell(burnProgress: 0, elapsed: 0)
                    .background(
                        StickySnapshotAnchor { metrics in
                            readCardMetrics = metrics
                        }
                        .allowsHitTesting(false)
                    )
            }
        }
    }

    private func stickyShell(burnProgress: CGFloat, elapsed: TimeInterval) -> some View {
        let isBurning = burning
        let shadowAlpha: Double = isBurning
            ? Double(max(0, 0.24 * (1 - burnProgress)))
            : (scheme == .dark ? 0.36 : 0.18)
        let borderColor: Color = isBurning
            ? Color(red: 0.96, green: 0.42, blue: 0.12).opacity(Double(max(0, 0.75 * (1 - burnProgress))))
            : (isSecret ? Color(red: 0.98, green: 0.68, blue: 0.22).opacity(0.32) : Paper.vermilion.opacity(0.28))

        return ZStack {
            stickyCardInner
                .background(cardFill)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(borderColor, lineWidth: isBurning ? 1.3 : 1.0)
                )
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(cardFill)
                        .shadow(color: .black.opacity(shadowAlpha), radius: isBurning ? 6 : 8, y: isBurning ? 2 : 4)
                )
                // Physical jagged paper disintegration mask: everything below the glowing flame front vanishes!
                .mask {
                    if isBurning {
                        PaperBurnMaskShape(progress: burnProgress)
                    } else {
                        Rectangle().padding(-24)
                    }
                }
                // Multi-layer GPU combustion overlay: scorched paper ahead of fire, charred carbon rim,
                // incandescent flickering white-gold/orange flame line, rising sparks, and drifting ash flakes.
                .overlay {
                    if isBurning {
                        RealisticPaperBurnCanvas(progress: burnProgress, elapsed: elapsed)
                            .allowsHitTesting(false)
                    }
                }
                .scaleEffect(isBurning ? (1.0 - 0.04 * burnProgress) : 1.0, anchor: .top)
                .rotationEffect(.degrees(isBurning ? Double(-1.8 * burnProgress * burnProgress) : 0), anchor: .topLeading)
                .offset(y: isBurning ? (-8 * burnProgress) : 0)
                .padding(8)
                // Outer-halo 8-direction window resize: straddles outside the rounded card border so
                // footer pills (逐行/整段/分词 & 逐行即焚) never collide with resize hit bands or cursors.
                .overlay {
                    if !isBurning {
                        StickyWindowEdgeResizeOverlay()
                    }
                }
        }
        .padding(6)
    }

    private func stickyCardInnerView(forSnapshot: Bool) -> some View {
        VStack(spacing: 0) {
            stickyHeaderBar(forSnapshot: forSnapshot)
            Divider().opacity(isSecret ? 0.18 : 0.12)
            stickyBodyContent(forSnapshot: forSnapshot)
            stickyFooterBar
        }
        .background {
            if !forSnapshot {
                GeometryReader { proxy in
                    Color.clear
                        .onAppear { cardWidth = proxy.size.width }
                        .onChange(of: proxy.size.width) { _, w in cardWidth = w }
                }
            }
        }
    }

    private var stickyCardInner: some View {
        stickyCardInnerView(forSnapshot: false)
    }

    /// Pure SwiftUI card snapshot free of `NSViewRepresentable` children so `ImageRenderer`
    /// renders crisp 2x Retina pixels directly (works even with screen-capture protection on).
    @MainActor
    func renderBurnSnapshot(size: CGSize, scale: CGFloat) -> CGImage? {
        let shadowAlpha: Double = scheme == .dark ? 0.36 : 0.18
        let borderColor: Color = isSecret
            ? Color(red: 0.98, green: 0.68, blue: 0.22).opacity(0.32)
            : Paper.vermilion.opacity(0.28)
        let card = ZStack {
            stickyCardInnerView(forSnapshot: true)
                .background(cardFill)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(borderColor, lineWidth: 1.0)
                )
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(cardFill)
                        .shadow(color: .black.opacity(shadowAlpha), radius: 8, y: 4)
                )
                .padding(8)
        }
        .padding(6)
        .frame(width: size.width, height: size.height)
        .environment(\.colorScheme, scheme)

        let renderer = ImageRenderer(content: card)
        renderer.scale = scale
        renderer.proposedSize = ProposedViewSize(size)
        return renderer.cgImage
    }

    private func stickyHeaderBar(forSnapshot: Bool) -> some View {
        let s = uiScale
        return HStack(spacing: 6 * s) {
            HStack(spacing: 6 * s) {
                Image(systemName: isSecret ? "key.fill" : (item.kind == .image ? "photo.fill" : "pin.fill"))
                    .font(.system(size: 10.5 * s, weight: .bold))
                    .foregroundStyle(isSecret ? Color(red: 0.98, green: 0.68, blue: 0.22) : Paper.vermilion)
                Text(headerTitle)
                    .font(.system(size: 11.5 * s, weight: .bold))
                    .foregroundStyle(cardInk)
                    .lineLimit(1)
            }
            .allowsHitTesting(false)
            Spacer(minLength: 4)
            if item.kind == .image {
                let copyingOCRText = ocrMode != .image && !ocrJoinedText.isEmpty
                headerChip(
                    copiedAll ? L10n.tr("已复制 ✓") : (copyingOCRText ? (ocrSelectedBlockIndices.isEmpty ? L10n.tr("复制文字") : L10n.fmt("复制(%@)", String(describing: ocrSelectedBlockIndices.count))) : L10n.tr("复制")),
                    symbol: "doc.on.doc"
                ) {
                    if copyingOCRText {
                        handleTextCopy(ocrJoinedText, lineID: -1)
                        copiedAll = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copiedAll = false }
                    } else {
                        let autoBurn = localAutoBurn
                        onCopyImage(autoBurn)
                        copiedAll = true
                        if autoBurn {
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { triggerBurn() }
                        } else {
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copiedAll = false }
                        }
                    }
                }
            } else {
                headerChip(copiedAll ? L10n.tr("已复制 ✓") : (lines.count > 1 ? L10n.tr("全部") : L10n.tr("复制")), symbol: "doc.on.doc") {
                    handleTextCopy(item.text ?? "", lineID: -1)
                }
            }
            let fireStyle = settings.effectiveStickyBurnAnimation
            Button { triggerBurn() } label: {
                HStack(spacing: 2.5 * s) {
                    Image(systemName: fireStyle ? "flame.fill" : "xmark")
                        .font(.system(size: (fireStyle ? 10 : 9.2) * s, weight: .bold))
                    Text(fireStyle ? L10n.tr("焚毁") : L10n.tr("关闭"))
                        .font(.system(size: 10 * s, weight: .bold))
                        .lineLimit(1)
                }
                .foregroundStyle(fireStyle ? Paper.vermilion : cardInk.opacity(0.76))
                .padding(.horizontal, 6.5 * s)
                .padding(.vertical, 3 * s)
                .background(
                    Capsule().fill(
                        fireStyle
                            ? Paper.vermilion.opacity(isSecret ? 0.22 : 0.13)
                            : (isSecret ? Color.white.opacity(0.11) : Color.primary.opacity(0.075))
                    )
                )
                .contentShape(Capsule())
                .fixedSize()
            }
            .buttonStyle(.plain)
            .help(fireStyle
                  ? L10n.tr("阅后即焚：立即销毁这张临时便利贴（原内容保留在暗盒中）")
                  : L10n.tr("关闭这张临时便利贴（原内容保留在暗盒中）"))
        }
        .padding(.horizontal, 11 * s)
        .padding(.vertical, 8 * s)
        .background(
            ZStack {
                (isSecret ? Color.white.opacity(0.05) : Paper.vermilion.opacity(scheme == .dark ? 0.10 : 0.06))
                if !forSnapshot {
                    StickyWindowDragArea()
                }
            }
        )
    }

    @ViewBuilder
    private func stickyBodyContent(forSnapshot: Bool) -> some View {
        if item.kind == .image {
            if forSnapshot {
                imageBody(forSnapshot: true)
            } else if ocrMode == .loupe {
                imageLoupeBody
            } else if ocrMode == .explode && !ocrBlocks.isEmpty {
                explodeBody
            } else if ocrMode == .paragraph && !ocrBlocks.isEmpty {
                wholeTextBody
            } else if ocrMode == .overlay && !ocrBlocks.isEmpty {
                imageOCROverlayBody
            } else {
                imageBody(forSnapshot: false)
                    .background(StickyWindowDragArea())
                    .overlay { StickyWindowDragArea() }
            }
        } else if forSnapshot {
            // Pure SwiftUI body without ScrollView (AppKit NSScrollView is skipped by ImageRenderer).
            snapshotTextBody
        } else if textMode == .explode {
            explodeBody
        } else if lines.count > 1 && textMode == .lines {
            textLinesBody
        } else {
            wholeTextBody
        }
    }

    @ViewBuilder
    private var snapshotTextBody: some View {
        if lines.count > 1 && textMode == .lines {
            VStack(alignment: .leading, spacing: 5) {
                ForEach(visibleLines.prefix(12)) { line in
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
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text(L10n.tr("复制"))
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Paper.vermilion)
                            .padding(.horizontal, 7).padding(.vertical, 2.5)
                            .background(Capsule().fill(Paper.vermilion.opacity(isSecret ? 0.20 : 0.12)))
                            .fixedSize()
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(isSecret ? Color.white.opacity(0.055) : Color.black.opacity(scheme == .dark ? 0.18 : 0.04))
                    )
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .clipped()
        } else {
            Text(item.text ?? "")
                .font(.system(size: 12, weight: .regular, design: .monospaced))
                .foregroundStyle(cardInk)
                .lineSpacing(3.5)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .clipped()
        }
    }

    private var stickyFooterBar: some View {
        HStack(spacing: 6) {
            if item.kind != .image {
                HStack(spacing: 1) {
                    if lines.count > 1 {
                        modeSegment(L10n.tr("逐行"), active: textMode == .lines) {
                            withAnimation(.easeInOut(duration: 0.14)) { textMode = .lines }
                        }
                    }
                    modeSegment(L10n.tr("整段"), active: textMode == .paragraph) {
                        withAnimation(.easeInOut(duration: 0.14)) { textMode = .paragraph }
                    }
                    modeSegment(L10n.tr("分词"), active: textMode == .explode) {
                        withAnimation(.easeInOut(duration: 0.14)) { textMode = .explode }
                    }
                }
                .padding(1.5)
                .background(Capsule().fill(Color.primary.opacity(0.06)))
                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.6))
                .fixedSize()
                .help(L10n.tr("切换「逐行」单行卡片、「整段」自由划选、或「分词」涂抹炸词"))
            } else {
                HStack(spacing: 4) {
                    if let onAnnotate {
                        footerActionChip(L10n.tr("标注"), symbol: "pencil.tip", action: onAnnotate)
                            .help(L10n.tr("快速标注（红框 / 箭头 / 马赛克 / 文字）"))
                    }
                    if item.imageURL != nil {
                        footerActionChip(
                            ocrMode == .loupe ? L10n.tr("退出取色") : L10n.tr("取色"),
                            symbol: "eyedropper",
                            active: ocrMode == .loupe
                        ) {
                            withAnimation(.easeInOut(duration: 0.14)) {
                                if ocrMode == .loupe {
                                    ocrMode = .image
                                    loupeCursor = nil
                                    loupeReading = nil
                                } else {
                                    ocrMode = .loupe
                                }
                            }
                        }
                        .help(L10n.tr("原地开启 7×7 光学像素取色镜，悬停查看像素格，点击复制 Hex（按 ⇧ 复制 RGB）"))
                    }
                    if !ocrBlocks.isEmpty {
                        HStack(spacing: 1) {
                            modeSegment(L10n.tr("原图"), active: ocrMode == .image) {
                                withAnimation(.easeInOut(duration: 0.14)) { ocrMode = .image }
                            }
                            modeSegment(L10n.tr("框选"), active: ocrMode == .overlay) {
                                withAnimation(.easeInOut(duration: 0.14)) { ocrMode = .overlay }
                            }
                            modeSegment(L10n.tr("分词"), active: ocrMode == .explode) {
                                selectedTokenIDs.removeAll()
                                withAnimation(.easeInOut(duration: 0.14)) { ocrMode = .explode }
                            }
                            modeSegment(L10n.tr("整段"), active: ocrMode == .paragraph) {
                                withAnimation(.easeInOut(duration: 0.14)) { ocrMode = .paragraph }
                            }
                        }
                        .padding(1.5)
                        .background(Capsule().fill(Color.primary.opacity(0.06)))
                        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.6))
                        .fixedSize()
                        .help(L10n.tr("原地切换：原图 / 图上点选文字框 / 分词炸词 / 整段划选"))
                    } else if onOCR != nil || item.imageURL != nil {
                        footerActionChip(ocrRecognizing ? L10n.tr("识别中…") : "OCR", symbol: "text.viewfinder") {
                            runInPlaceImageOCR()
                        }
                        .disabled(ocrRecognizing)
                        .help(L10n.tr("原地识别图片文字，直接在便利贴内点选复制或分词炸词"))
                    }
                    if isSecret {
                        Text(L10n.tr("密文"))
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(cardSecondary)
                            .lineLimit(1)
                            .fixedSize()
                    }
                }
                .fixedSize()
            }

            Spacer(minLength: 4)

            Button {
                withAnimation(.easeInOut(duration: 0.16)) { localAutoBurn.toggle() }
            } label: {
                let s = uiScale
                let isLineBurn = textMode == .lines && lines.count > 1 && item.kind != .image
                HStack(spacing: 5 * s) {
                    ZStack(alignment: localAutoBurn ? .trailing : .leading) {
                        Capsule()
                            .fill(localAutoBurn ? Paper.vermilion : Color.primary.opacity(0.20))
                            .frame(width: 18 * s, height: 10 * s)
                        Circle()
                            .fill(Color.white)
                            .frame(width: 8 * s, height: 8 * s)
                            .shadow(color: .black.opacity(0.18), radius: 1, y: 0.5)
                            .padding(1 * s)
                    }
                    Text(localAutoBurn
                         ? (isLineBurn ? L10n.fmt("逐行即焚 · 剩 %@ 项", String(describing: visibleLines.count)) : L10n.tr("复制即焚 · 开"))
                         : (isLineBurn ? L10n.tr("逐行即焚 · 关") : L10n.tr("复制即焚 · 关")))
                        .font(.system(size: 8.5 * s, weight: localAutoBurn ? .semibold : .medium))
                        .lineLimit(1)
                }
                .foregroundStyle(localAutoBurn ? Paper.vermilion : cardSecondary)
                .padding(.horizontal, 6 * s)
                .padding(.vertical, 3 * s)
                .background(Capsule().fill(localAutoBurn ? Paper.vermilion.opacity(0.13) : Color.primary.opacity(0.05)))
                .overlay(Capsule().strokeBorder(localAutoBurn ? Paper.vermilion.opacity(0.45) : Color.primary.opacity(0.12), lineWidth: 0.7))
                .fixedSize()
            }
            .buttonStyle(.plain)
            .help(L10n.tr("点击切换（仅对当前便利贴生效）：开启后复制即销毁，关闭则保留原文"))
        }
        .padding(.horizontal, 10 * uiScale)
        .padding(.vertical, 5 * uiScale)
    }

    private func footerActionChip(_ title: String, symbol: String, active: Bool = false, action: @escaping () -> Void) -> some View {
        let s = uiScale
        return Button(action: action) {
            HStack(spacing: 3 * s) {
                Image(systemName: symbol).font(.system(size: 8.5 * s, weight: .semibold))
                Text(title).font(.system(size: 8.5 * s, weight: .semibold)).lineLimit(1)
            }
            .foregroundStyle(active ? Paper.vermilion : cardInk.opacity(0.84))
            .padding(.horizontal, 6.5 * s)
            .padding(.vertical, 3 * s)
            .background(Capsule().fill(active ? Paper.vermilion.opacity(0.14) : (isSecret ? Color.white.opacity(0.10) : Color.primary.opacity(0.06))))
            .overlay(Capsule().strokeBorder(active ? Paper.vermilion.opacity(0.45) : Color.primary.opacity(0.10), lineWidth: 0.6))
            .contentShape(Capsule())
            .fixedSize()
        }
        .buttonStyle(.plain)
    }

    private func copyStickyLoupeColor(_ reading: OpticalLoupeReading) {
        let copyRGB = NSEvent.modifierFlags.contains(.shift)
        let payload = copyRGB ? reading.center.rgbString : reading.center.hexString
        let hex = reading.center.hexString
        let pb = AppIdentity.pasteboard
        pb.clearContents()
        pb.setString(payload, forType: .string)
        ClipboardWatcher.ownChangeCount = pb.changeCount
        SoundEngine.shared.playCopyText()
        onToast("eyedropper", L10n.fmt("已复制色值 %@", payload), L10n.fmt("像素 (%@, %@)", String(reading.pixelX), String(reading.pixelY)))
        recentPickedHexes.removeAll { $0 == hex }
        recentPickedHexes.insert(hex, at: 0)
        if recentPickedHexes.count > 4 {
            recentPickedHexes = Array(recentPickedHexes.prefix(4))
        }
    }

    private static func stickySwatchColor(from hex: String) -> Color {
        let clean = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard clean.count == 6, let val = UInt32(clean, radix: 16) else { return .gray }
        return Color(
            .sRGB,
            red: Double((val >> 16) & 0xFF) / 255.0,
            green: Double((val >> 8) & 0xFF) / 255.0,
            blue: Double(val & 0xFF) / 255.0,
            opacity: 1.0
        )
    }

    /// In-place 7x7 optical pixel color loupe directly inside a floating image sticky note.
    private var imageLoupeBody: some View {
        let displayImg = item.imageURL.flatMap {
            Thumbnails.cachedImage(for: $0, maxPixel: 1000) ?? stickyImage ?? Thumbnails.cachedImage(for: $0, maxPixel: 720) ?? NSImage(contentsOf: $0)
        }
        return GeometryReader { proxy in
            let pad: CGFloat = 6
            let innerSize = CGSize(width: max(1, proxy.size.width - pad * 2), height: max(1, proxy.size.height - pad * 2))
            let imgSize = displayImg?.size ?? item.imageSize
            let fitted = ImageOCR.aspectFitImageRect(
                imageSize: imgSize.width > 0 && imgSize.height > 0 ? imgSize : CGSize(width: 1, height: 1),
                in: CGRect(origin: CGPoint(x: pad, y: pad), size: innerSize)
            )
            ZStack {
                if let img = displayImg {
                    Image(nsImage: img)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(pad)
                }

                if let cursor = loupeCursor, let reading = loupeReading {
                    OpticalColorLoupeView(
                        reading: reading,
                        cursor: cursor,
                        containerSize: proxy.size
                    )
                } else {
                    VStack {
                        HStack(spacing: 5) {
                            Image(systemName: "eyedropper")
                                .font(.system(size: 10, weight: .semibold))
                            Text(L10n.tr("移到图上取色 · 点击复制 Hex（⇧ 复制 RGB）"))
                                .font(.system(size: 10.5, weight: .medium))
                        }
                        .foregroundStyle(.white.opacity(0.92))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            Capsule()
                                .fill(Color.black.opacity(0.76))
                                .overlay(Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.7))
                        )
                        .padding(.top, 10)
                        Spacer()
                    }
                    .allowsHitTesting(false)
                }

                if !recentPickedHexes.isEmpty {
                    VStack {
                        Spacer()
                        HStack(spacing: 5) {
                            ForEach(recentPickedHexes, id: \.self) { hex in
                                Button {
                                    let pb = AppIdentity.pasteboard
                                    pb.clearContents()
                                    pb.setString(hex, forType: .string)
                                    ClipboardWatcher.ownChangeCount = pb.changeCount
                                    SoundEngine.shared.playCopyText()
                                    onToast("eyedropper", L10n.fmt("已复制色值 %@", hex), nil)
                                } label: {
                                    HStack(spacing: 3.5) {
                                        Circle()
                                            .fill(Self.stickySwatchColor(from: hex))
                                            .frame(width: 9, height: 9)
                                            .overlay(Circle().strokeBorder(Color.white.opacity(0.45), lineWidth: 0.6))
                                        Text(hex)
                                            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                                            .foregroundStyle(.white.opacity(0.92))
                                    }
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 3)
                                    .background(Capsule().fill(Color.white.opacity(0.12)))
                                }
                                .buttonStyle(.plain)
                                .help(L10n.fmt("点击重新复制 %@", hex))
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(
                            Capsule()
                                .fill(Color(red: 0.08, green: 0.09, blue: 0.11).opacity(0.90))
                                .overlay(Capsule().strokeBorder(Color.white.opacity(0.15), lineWidth: 0.7))
                        )
                        .padding(.bottom, 8)
                    }
                }
            }
            .contentShape(Rectangle())
            .coordinateSpace(name: "sticky-loupe")
            .onContinuousHover(coordinateSpace: .named("sticky-loupe")) { phase in
                switch phase {
                case .active(let pt):
                    loupeCursor = pt
                    loupeReading = loupeSampler?.sample(at: pt, in: fitted)
                case .ended:
                    loupeCursor = nil
                    loupeReading = nil
                }
            }
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .named("sticky-loupe"))
                    .onChanged { value in
                        loupeCursor = value.location
                        loupeReading = loupeSampler?.sample(at: value.location, in: fitted)
                    }
                    .onEnded { value in
                        if let reading = loupeSampler?.sample(at: value.location, in: fitted) {
                            loupeCursor = value.location
                            loupeReading = reading
                            copyStickyLoupeColor(reading)
                        }
                    }
            )
            .task(id: item.imageURL) {
                guard loupeSampler == nil, let url = item.imageURL else { return }
                let loaded = await Task.detached(priority: .userInitiated) {
                    NSImage(contentsOf: url).flatMap { OpticalPixelSampler(image: $0) }
                }.value
                if !Task.isCancelled {
                    loupeSampler = loaded
                }
            }
        }
    }

    private func imageBody(forSnapshot: Bool) -> some View {
        Group {
            if let url = item.imageURL {
                let displayImg = Thumbnails.cachedImage(for: url, maxPixel: 1000)
                    ?? stickyImage
                    ?? Thumbnails.cachedImage(for: url, maxPixel: 720)
                    ?? (forSnapshot ? NSImage(contentsOf: url) : nil)
                Group {
                    if let img = displayImg {
                        Image(nsImage: img)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .padding(6)
                    } else if forSnapshot {
                        Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ProgressView()
                            .controlSize(.small)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .task(id: url) {
                    if let hit = Thumbnails.cachedImage(for: url, maxPixel: 1000) {
                        if stickyImage == nil { stickyImage = hit }
                        return
                    }
                    let decoded = await Thumbnails.loadAsync(for: url, maxPixel: 1000)
                    if !Task.isCancelled { stickyImage = decoded }
                }
            } else {
                Text(L10n.tr("图片已过期"))
                    .font(.caption)
                    .foregroundStyle(cardSecondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    /// Google-Lens style interactive OCR highlight layer directly inside a floating image sticky note.
    /// Click any text box to select/toggle it, drag to marquee-select multiple blocks, or tap the floating bar to copy / explode.
    private var imageOCROverlayBody: some View {
        let displayImg = item.imageURL.flatMap {
            Thumbnails.cachedImage(for: $0, maxPixel: 1000) ?? stickyImage ?? Thumbnails.cachedImage(for: $0, maxPixel: 720) ?? NSImage(contentsOf: $0)
        }
        return GeometryReader { proxy in
            let pad: CGFloat = 6
            let innerSize = CGSize(width: max(1, proxy.size.width - pad * 2), height: max(1, proxy.size.height - pad * 2))
            let imgSize = displayImg?.size ?? item.imageSize
            let fitted = ImageOCR.aspectFitImageRect(
                imageSize: imgSize.width > 0 && imgSize.height > 0 ? imgSize : CGSize(width: 1, height: 1),
                in: CGRect(origin: CGPoint(x: pad, y: pad), size: innerSize)
            )
            ZStack {
                StickyWindowDragArea()
                if let img = displayImg {
                    Image(nsImage: img)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(pad)
                }

                ForEach(Array(ocrBlocks.enumerated()), id: \.offset) { idx, block in
                    let rect = ImageOCR.topLeftRect(for: block.box, imageRect: fitted)
                    let selected = ocrSelectedBlockIndices.contains(idx)
                    RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                        .fill(selected ? Paper.vermilion.opacity(0.28) : Color.white.opacity(0.20))
                        .overlay(
                            RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                                .stroke(
                                    selected ? Paper.vermilion : Paper.vermilion.opacity(0.68),
                                    lineWidth: selected ? 1.8 : 0.9
                                )
                        )
                        .frame(width: max(6, rect.width), height: max(6, rect.height))
                        .position(x: rect.midX, y: rect.midY)
                        .allowsHitTesting(false)
                }

                if let marquee = ocrMarquee {
                    Rectangle()
                        .fill(Paper.vermilion.opacity(0.14))
                        .overlay(Rectangle().stroke(Paper.vermilion, style: StrokeStyle(lineWidth: 1.2, dash: [4, 3])))
                        .frame(width: marquee.width, height: marquee.height)
                        .position(x: marquee.midX, y: marquee.midY)
                        .allowsHitTesting(false)
                }

                // Floating action bar directly inside the sticky note whenever blocks are selected
                if !ocrSelectedBlockIndices.isEmpty {
                    let s = uiScale
                    VStack {
                        HStack(spacing: 5 * s) {
                            Button {
                                handleTextCopy(ocrJoinedText, lineID: -1)
                                copiedAll = true
                                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copiedAll = false }
                            } label: {
                                Label(L10n.fmt("复制 (%@)", String(describing: ocrSelectedBlockIndices.count)), systemImage: "doc.on.doc")
                                    .font(.system(size: 9.5 * s, weight: .semibold))
                                    .foregroundStyle(Color.white)
                                    .padding(.horizontal, 8 * s)
                                    .padding(.vertical, 3.5 * s)
                                    .background(Capsule().fill(Paper.vermilion))
                            }
                            .buttonStyle(.plain)

                            Button {
                                selectedTokenIDs.removeAll()
                                withAnimation(.easeInOut(duration: 0.14)) { ocrMode = .explode }
                            } label: {
                                Label(L10n.tr("炸词"), systemImage: "sparkles")
                                    .font(.system(size: 9.5 * s, weight: .semibold))
                                    .foregroundStyle(Color(red: 0.12, green: 0.12, blue: 0.14))
                                    .padding(.horizontal, 7.5 * s)
                                    .padding(.vertical, 3.5 * s)
                                    .background(Capsule().fill(Color.black.opacity(0.07)))
                            }
                            .buttonStyle(.plain)

                            Button { ocrSelectedBlockIndices.removeAll() } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 8.5 * s, weight: .bold))
                                    .foregroundStyle(Color(red: 0.42, green: 0.42, blue: 0.46))
                                    .frame(width: 18 * s, height: 18 * s)
                                    .background(Circle().fill(Color.black.opacity(0.07)))
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 6 * s)
                        .padding(.vertical, 4 * s)
                        .background(
                            Capsule()
                                .fill(Color.white.opacity(0.95))
                                .shadow(color: .black.opacity(0.22), radius: 8, y: 3)
                        )
                        .padding(.top, 8 * s)
                        Spacer()
                    }
                }
            }
            .contentShape(Rectangle())
            .coordinateSpace(name: "stickyOCRCanvas")
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .named("stickyOCRCanvas"))
                    .onChanged { value in
                        if hypot(value.translation.width, value.translation.height) >= 5 {
                            ocrMarquee = CGRect(
                                x: min(value.startLocation.x, value.location.x),
                                y: min(value.startLocation.y, value.location.y),
                                width: abs(value.location.x - value.startLocation.x),
                                height: abs(value.location.y - value.startLocation.y)
                            )
                        }
                    }
                    .onEnded { value in
                        let travel = hypot(value.translation.width, value.translation.height)
                        if travel < 5 {
                            ocrMarquee = nil
                            if let hit = ImageOCR.hitBlockIndex(at: value.location, blocks: ocrBlocks, imageRect: fitted) {
                                if ocrSelectedBlockIndices.contains(hit) {
                                    ocrSelectedBlockIndices.remove(hit)
                                } else {
                                    ocrSelectedBlockIndices.insert(hit)
                                }
                            }
                        } else if let marquee = ocrMarquee {
                            let hit = ocrBlocks.indices.filter {
                                ImageOCR.topLeftRect(for: ocrBlocks[$0].box, imageRect: fitted).intersects(marquee)
                            }
                            ocrSelectedBlockIndices.formUnion(hit)
                            ocrMarquee = nil
                        }
                    }
            )
        }
    }

    private var explodeBody: some View {
        let tokens: [ExplodedToken] = (item.kind == .image && !ocrBlocks.isEmpty)
            ? TextTokenizer.explode(structuredLines: ocrStructuredLines, granularity: explodeGranularity)
            : TextTokenizer.explode(activeBodyText, granularity: explodeGranularity)
        let accent = Paper.accent(for: scheme)
        struct ExplodedLineGroup {
            let lineIndex: Int
            let paragraphIndex: Int
            let indentLevel: Int
            let items: [ExplodedToken]
        }
        let groupedLines: [ExplodedLineGroup] = {
            var order: [Int] = []
            var map: [Int: [ExplodedToken]] = [:]
            for t in tokens {
                if map[t.lineIndex] == nil { order.append(t.lineIndex) }
                map[t.lineIndex, default: []].append(t)
            }
            return order.compactMap { idx in
                guard let items = map[idx], let first = items.first else { return nil }
                return ExplodedLineGroup(
                    lineIndex: idx,
                    paragraphIndex: first.paragraphIndex,
                    indentLevel: first.indentLevel,
                    items: items
                )
            }
        }()
        let selectedCount = tokens.reduce(0) { $0 + (selectedTokenIDs.contains($1.id) ? 1 : 0) }

        return VStack(spacing: 0) {
            // Compact Big-Bang toolbar: granularity [字|词], 全选, 清空, 复制已选
            HStack(spacing: 6) {
                HStack(spacing: 1) {
                    modeSegment(L10n.tr("字"), active: explodeGranularity == .character) {
                        explodeGranularity = .character
                        selectedTokenIDs.removeAll()
                        tokenFrames.removeAll()
                    }
                    modeSegment(L10n.tr("词"), active: explodeGranularity == .word) {
                        explodeGranularity = .word
                        selectedTokenIDs.removeAll()
                        tokenFrames.removeAll()
                    }
                }
                .padding(1.5)
                .background(Capsule().fill(Color.primary.opacity(0.06)))
                .help(L10n.tr("「字」：中文逐字、英文整词（涂抹选词）；「词」：智能中英文分词"))

                Button {
                    selectedTokenIDs = Set(tokens.map(\.id))
                } label: {
                    Text(L10n.tr("全选"))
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
                        Text(L10n.tr("清空"))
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
                    Text(copiedExploded ? L10n.tr("已复制 ✓") : (selectedCount > 0 ? L10n.fmt("复制已选 (%@)", String(describing: selectedCount)) : L10n.tr("涂抹或点击选词")))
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

            // Paint-swipeable Big-Bang token canvas (preserving paragraph gaps, indentation & explicit line breaks)
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(groupedLines.enumerated()), id: \.element.lineIndex) { pos, group in
                        let isNewParagraph = pos > 0 && group.paragraphIndex != groupedLines[pos - 1].paragraphIndex
                        let hasSelectedInLine = group.items.contains { selectedTokenIDs.contains($0.id) }
                        let isLastLine = pos == groupedLines.count - 1

                        VStack(alignment: .leading, spacing: 0) {
                            if isNewParagraph {
                                Rectangle()
                                    .fill(Color.primary.opacity(isSecret ? 0.12 : 0.07))
                                    .frame(height: 0.75)
                                    .padding(.top, 5)
                                    .padding(.bottom, 10)
                            }
                            HStack(alignment: .top, spacing: 6) {
                                if groupedLines.count > 1 {
                                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                                        .fill(hasSelectedInLine ? accent.opacity(0.85) : Color.primary.opacity(isSecret ? 0.16 : 0.10))
                                        .frame(width: 2)
                                        .padding(.vertical, 3)
                                }
                                StickyTokenFlowLayout(spacing: 5, lineSpacing: 4) {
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
                                    if groupedLines.count > 1 && !isLastLine {
                                        Text("↵")
                                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                                            .foregroundStyle(cardSecondary.opacity(0.45))
                                            .padding(.horizontal, 2)
                                            .padding(.vertical, 5)
                                            .allowsHitTesting(false)
                                    }
                                }
                            }
                            .padding(.leading, CGFloat(group.indentLevel) * 14)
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
        let fullText = activeBodyText
        return ScrollView(.vertical, showsIndicators: false) {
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
        let s = uiScale
        return Button(action: action) {
            Text(title)
                .font(.system(size: 8.5 * s, weight: active ? .semibold : .medium))
                .foregroundStyle(active ? cardInk : cardSecondary)
                .padding(.horizontal, 6.5 * s)
                .padding(.vertical, 2 * s)
                .background(
                    Capsule().fill(active ? (isSecret || scheme == .dark ? Color.white.opacity(0.14) : Color.white.opacity(0.92)) : Color.clear)
                )
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private var textLinesBody: some View {
        ScrollView(.vertical, showsIndicators: false) {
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
                            Text(isLineBurning ? "🔥" : (copiedLineID == line.id ? "✓" : L10n.tr("复制")))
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
        let s = uiScale
        return Button(action: action) {
            HStack(spacing: 3 * s) {
                Image(systemName: symbol).font(.system(size: 9 * s, weight: .semibold))
                Text(title).font(.system(size: 9.5 * s, weight: .semibold)).lineLimit(1)
            }
            .foregroundStyle(cardInk.opacity(0.85))
            .padding(.horizontal, 6 * s).padding(.vertical, 2.5 * s)
            .background(Capsule().fill(isSecret ? Color.white.opacity(0.10) : Color.primary.opacity(0.07)))
            .contentShape(Capsule())
            .fixedSize()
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
            let delay: TimeInterval = settings.effectiveStickyBurnAnimation ? 0.12 : 0.04
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { triggerBurn() }
        case .burnLineOnly:
            if settings.effectiveStickyBurnAnimation {
                burningLineIDs.insert(lineID)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.30) {
                    burnedLineIDs.insert(lineID)
                    burningLineIDs.remove(lineID)
                    if visibleLines.isEmpty {
                        triggerBurn()
                    }
                }
            } else {
                if settings.reduceAllMotion {
                    var tx = Transaction()
                    tx.disablesAnimations = true
                    withTransaction(tx) { _ = burnedLineIDs.insert(lineID) }
                } else {
                    withAnimation(.easeOut(duration: 0.14)) { _ = burnedLineIDs.insert(lineID) }
                }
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
        guard settings.effectiveStickyBurnAnimation else {
            burning = true
            onBurnComplete()
            return
        }
        burnStartedAt = Date()
        burnSeed = Float.random(in: 0.7...23.9)
        let metrics = readCardMetrics?() ?? (size: CGSize(width: 340, height: 240), scale: NSScreen.main?.backingScaleFactor ?? 2.0)
        if MetalPaperBurnEngine.shared.isAvailable,
           let snap = renderBurnSnapshot(size: metrics.size, scale: metrics.scale),
           MetalPaperBurnEngine.hasVisiblePixels(snap) {
            burnSnapshot = snap
            burning = true
            // Safety fallback timer in case window closes or Metal display drops a frame.
            DispatchQueue.main.asyncAfter(deadline: .now() + MetalPaperBurnEngine.duration + 0.22) {
                onBurnComplete()
            }
        } else {
            burnSnapshot = nil
            burning = true
            DispatchQueue.main.asyncAfter(deadline: .now() + PaperBurnMath.duration + 0.04) {
                onBurnComplete()
            }
        }
    }
}

/// Pure, testable geometry & physics math for the realistic paper-burn disintegration effect.
enum PaperBurnMath {
    static let duration: TimeInterval = 0.82

    /// Returns the organic jagged Y coordinate of the burning front at normalized horizontal
    /// position `nx` (0...1) for normalized burn `progress` (0...1) inside a card of `height`.
    /// Progress 0 starts below the bottom edge (intact paper); progress 1 sweeps cleanly past y = 0.
    static func burnFrontY(nx: CGFloat, progress: CGFloat, height: CGFloat) -> CGFloat {
        let clampedP = min(max(progress, 0), 1)
        // Ease-in-out acceleration: slow ignition at the corner, rapid full-sheet consumption.
        let eased = clampedP < 0.35
            ? (clampedP * clampedP) / 0.35 * 0.32
            : 0.32 + (clampedP - 0.35) / 0.65 * 0.68
        // Slight diagonal ignition bias (bottom-right catches fire slightly earlier than bottom-left).
        let diagonalBias = (1.0 - nx) * 0.14 * height * (1.0 - clampedP * 0.6)
        // Multi-harmonic organic flame-tongue jaggedness (~22pt amplitude peak).
        let amp = min(22, max(10, height * 0.095))
        let w1 = sin(nx * 6.8 + clampedP * 3.2) * 0.52
        let w2 = sin(nx * 15.7 - clampedP * 5.4 + 1.1) * 0.28
        let w3 = sin(nx * 29.3 + clampedP * 7.8 + 2.4) * 0.14
        let w4 = cos(nx * 47.0 - clampedP * 4.0) * 0.06
        let wave = (w1 + w2 + w3 + w4) * amp

        let base = height * (1.14 - eased * 1.38)
        return base + diagonalBias + wave
    }
}

/// Masks the sticky note card ABOVE the organic jagged burn front so burned paper physically vanishes.
private struct PaperBurnMaskShape: Shape {
    var progress: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let steps = 48
        path.move(to: CGPoint(x: rect.minX - 16, y: rect.minY - 16))
        path.addLine(to: CGPoint(x: rect.maxX + 16, y: rect.minY - 16))
        let rightY = PaperBurnMath.burnFrontY(nx: 1.0, progress: progress, height: rect.height)
        path.addLine(to: CGPoint(x: rect.maxX + 16, y: rightY))
        for i in stride(from: steps, through: 0, by: -1) {
            let nx = CGFloat(i) / CGFloat(steps)
            let x = rect.minX + nx * rect.width
            let y = PaperBurnMath.burnFrontY(nx: nx, progress: progress, height: rect.height)
            path.addLine(to: CGPoint(x: x, y: y))
        }
        let leftY = PaperBurnMath.burnFrontY(nx: 0.0, progress: progress, height: rect.height)
        path.addLine(to: CGPoint(x: rect.minX - 16, y: leftY))
        path.closeSubpath()
        return path
    }
}

/// Multi-layer GPU `Canvas` rendering real paper combustion:
/// 1) Warm sepia heat-scorch band browning paper just ahead of the flame
/// 2) Jagged charred carbon crust right at the retreating edge
/// 3) Three-layer incandescent flickering ember core (vermilion bloom -> molten orange -> white-gold hot-spots)
/// 4) 28 rising glowing embers with sinusoidal thermal curl
/// 5) 18 drifting rotating dark charcoal ash flakes detaching from the burned edge
private struct RealisticPaperBurnCanvas: View {
    let progress: CGFloat
    let elapsed: TimeInterval

    private struct SparkSeed {
        let nx: CGFloat
        let birth: CGFloat
        let speed: CGFloat
        let swayAmp: CGFloat
        let swayFreq: CGFloat
        let phase: CGFloat
        let radius: CGFloat
    }

    private struct AshSeed {
        let nx: CGFloat
        let birth: CGFloat
        let driftX: CGFloat
        let driftY: CGFloat
        let width: CGFloat
        let height: CGFloat
        let spin: CGFloat
        let glow: Bool
    }

    private static let sparks: [SparkSeed] = (0..<28).map { i in
        let f = CGFloat(i)
        return SparkSeed(
            nx: ((f * 0.371 + 0.07).truncatingRemainder(dividingBy: 0.92)) + 0.04,
            birth: (f * 0.028).truncatingRemainder(dividingBy: 0.62),
            speed: 38 + (f * 13.7).truncatingRemainder(dividingBy: 52),
            swayAmp: 6 + (f * 4.3).truncatingRemainder(dividingBy: 12),
            swayFreq: 5.0 + (f * 1.9).truncatingRemainder(dividingBy: 5.5),
            phase: f * 1.7,
            radius: 1.4 + (f * 0.73).truncatingRemainder(dividingBy: 2.3)
        )
    }

    private static let ashes: [AshSeed] = (0..<18).map { i in
        let f = CGFloat(i)
        return AshSeed(
            nx: ((f * 0.413 + 0.05).truncatingRemainder(dividingBy: 0.90)) + 0.05,
            birth: (f * 0.041).truncatingRemainder(dividingBy: 0.68),
            driftX: ((i % 2 == 0) ? 1 : -1) * (8 + (f * 5.1).truncatingRemainder(dividingBy: 18)),
            driftY: -18 - (f * 9.3).truncatingRemainder(dividingBy: 34),
            width: 3.5 + (f * 1.4).truncatingRemainder(dividingBy: 4.5),
            height: 2.0 + (f * 0.9).truncatingRemainder(dividingBy: 2.8),
            spin: ((i % 2 == 0) ? 1 : -1) * (1.8 + (f * 0.7).truncatingRemainder(dividingBy: 3.0)),
            glow: i % 3 == 0
        )
    }

    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height
            guard w > 10, h > 10 else { return }

            let steps = 48
            var frontPoints: [CGPoint] = []
            frontPoints.reserveCapacity(steps + 1)
            for i in 0...steps {
                let nx = CGFloat(i) / CGFloat(steps)
                let x = nx * w
                let y = PaperBurnMath.burnFrontY(nx: nx, progress: progress, height: h)
                frontPoints.append(CGPoint(x: x, y: y))
            }

            let flameFade = Double(min(1.0, max(0.0, (1.04 - progress) * 4.2)))
            let flicker = 0.86 + 0.14 * sin(elapsed * 38.0)

            // Build rounded-card clip for the scorch & carbon band so fire hugs the paper silhouette.
            let cardClip = Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 12, style: .continuous)

            if flameFade > 0.01 {
                ctx.drawLayer { layerCtx in
                    layerCtx.clip(to: cardClip)

                    // 1) Pre-combustion toasted sepia scorch ribbon ahead of the fire (~22pt above burn front)
                    var scorchBand = Path()
                    scorchBand.move(to: CGPoint(x: 0, y: frontPoints[0].y - 24))
                    for pt in frontPoints {
                        scorchBand.addLine(to: CGPoint(x: pt.x, y: pt.y - 22))
                    }
                    for pt in frontPoints.reversed() {
                        scorchBand.addLine(to: CGPoint(x: pt.x, y: pt.y + 3))
                    }
                    scorchBand.closeSubpath()
                    layerCtx.fill(
                        scorchBand,
                        with: .color(Color(red: 0.34, green: 0.17, blue: 0.05).opacity(0.36 * flameFade))
                    )

                    // 2) Charred black carbon crust hugging the retreating edge (~7pt thick)
                    var charBand = Path()
                    charBand.move(to: CGPoint(x: 0, y: frontPoints[0].y - 7))
                    for pt in frontPoints {
                        charBand.addLine(to: CGPoint(x: pt.x, y: pt.y - 7))
                    }
                    for pt in frontPoints.reversed() {
                        charBand.addLine(to: CGPoint(x: pt.x, y: pt.y + 2))
                    }
                    charBand.closeSubpath()
                    layerCtx.fill(
                        charBand,
                        with: .color(Color(red: 0.07, green: 0.04, blue: 0.03).opacity(0.92 * flameFade))
                    )

                    // 3) Glowing jagged ember front (3-pass bloom: vermilion -> molten orange -> white-gold hot core)
                    var edgePath = Path()
                    edgePath.move(to: frontPoints[0])
                    for pt in frontPoints.dropFirst() {
                        edgePath.addLine(to: pt)
                    }
                    layerCtx.stroke(
                        edgePath,
                        with: .color(Paper.vermilion.opacity(0.55 * flameFade * flicker)),
                        style: StrokeStyle(lineWidth: 11, lineCap: .round, lineJoin: .round)
                    )
                    layerCtx.stroke(
                        edgePath,
                        with: .color(Color(red: 1.0, green: 0.54, blue: 0.10).opacity(0.92 * flameFade * flicker)),
                        style: StrokeStyle(lineWidth: 4.5, lineCap: .round, lineJoin: .round)
                    )
                    layerCtx.stroke(
                        edgePath,
                        with: .color(Color(red: 1.0, green: 0.96, blue: 0.78).opacity(0.88 * flameFade * flicker)),
                        style: StrokeStyle(lineWidth: 1.7, lineCap: .round, lineJoin: .round)
                    )
                }
            }

            // 4) Drifting charred ash flakes detaching below the burn front (unclipped so they float freely!)
            for a in Self.ashes {
                let age = (progress - a.birth) / max(0.22, 1.0 - a.birth)
                guard age > 0, age < 1 else { continue }
                let originY = PaperBurnMath.burnFrontY(nx: a.nx, progress: a.birth + 0.06, height: h)
                let x = a.nx * w + a.driftX * age
                let y = originY + a.driftY * age
                let alpha = Double(min(1, age * 4) * (1 - age))
                let angle = Angle(radians: Double(a.spin * age * 2.5))
                var flake = Path(roundedRect: CGRect(x: -a.width / 2, y: -a.height / 2, width: a.width, height: a.height), cornerRadius: 1)
                let transform = CGAffineTransform(translationX: x, y: y).rotated(by: angle.radians)
                flake = flake.applying(transform)
                ctx.fill(flake, with: .color(Color(red: 0.11, green: 0.08, blue: 0.07).opacity(0.85 * alpha)))
                if a.glow && age < 0.45 {
                    ctx.stroke(flake, with: .color(Paper.vermilion.opacity(0.8 * (1 - age / 0.45))), lineWidth: 0.8)
                }
            }

            // 5) Rising glowing embers/sparks with sinusoidal thermal curl & cooling color ramp
            for s in Self.sparks {
                let age = (progress - s.birth) / max(0.24, 1.0 - s.birth)
                guard age > 0, age < 1 else { continue }
                let spawnY = PaperBurnMath.burnFrontY(nx: s.nx, progress: min(progress, s.birth + 0.12), height: h)
                let x = s.nx * w + sin(age * s.swayFreq + s.phase) * s.swayAmp
                let y = spawnY - age * s.speed
                let lifeAlpha = Double(min(1, age * 6) * pow(1 - age, 1.3))
                let r = s.radius * (1.0 - 0.45 * age)
                let sparkRect = CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)
                let haloRect = sparkRect.insetBy(dx: -r * 1.4, dy: -r * 1.4)

                // Warm outer ember glow
                ctx.fill(
                    Path(ellipseIn: haloRect),
                    with: .color(Paper.vermilion.opacity(0.42 * lifeAlpha))
                )
                // Cooling core: white-gold -> molten orange -> ember red
                let coreColor: Color = age < 0.35
                    ? Color(red: 1.0, green: 0.96, blue: 0.80)
                    : (age < 0.70 ? Color(red: 1.0, green: 0.58, blue: 0.12) : Paper.vermilion)
                ctx.fill(
                    Path(ellipseIn: sparkRect),
                    with: .color(coreColor.opacity(0.95 * lifeAlpha))
                )
            }
        }
    }
}

enum StickyTextMode: Equatable {
    case lines
    case paragraph
    case explode
}

struct ExplodedTokenFrameKey: PreferenceKey {
    static var defaultValue: [Int: CGRect] = [:]
    static func reduce(value: inout [Int: CGRect], nextValue: () -> [Int: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

struct StickyTokenFlowLayout: Layout {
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
