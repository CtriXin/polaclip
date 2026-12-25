import AppKit
import Carbon
import Combine
import SwiftUI

// MARK: - Rounded glass mask

/// A stretchable 9-slice mask for `NSVisualEffectView.maskImage`: opaque
/// black inside a `cornerRadius` rounded rect, fully transparent outside.
/// Apple's documented way to round a behind-window blur. A layer
/// `cornerRadius` alone does not clip WindowServer's blur or the window
/// shadow, which leaves rectangular white / grey corners outside the glass.
func makeRoundedMaskImage(cornerRadius: CGFloat) -> NSImage {
    let r = max(0, cornerRadius)
    let edge = 2 * r + 1
    let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
        NSColor.clear.setFill()
        rect.fill()
        NSColor.black.setFill()
        NSBezierPath(roundedRect: rect, xRadius: r, yRadius: r).fill()
        return true
    }
    image.capInsets = NSEdgeInsets(top: r, left: r, bottom: r, right: r)
    image.resizingMode = .stretch
    return image
}

/// The morph changes the radius every frame; masks are made once per whole point.
@MainActor
enum RoundedMaskCache {
    private static var cache: [Int: NSImage] = [:]
    static func image(radius: CGFloat) -> NSImage {
        let key = Int(radius.rounded())
        if let hit = cache[key] { return hit }
        let img = makeRoundedMaskImage(cornerRadius: CGFloat(key))
        cache[key] = img
        return img
    }
}

/// Borderless, non-activating, but able to take keys (Esc, Tab, ⌘1–9)
/// without pulling focus from the app you are working in.
final class DrawerPanel: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = DemoMode.level(.popUpMenu)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isMovable = false
        animationBehavior = .none
        // Cards, secrets and codes never show up in screen sharing / recording (C2),
        // unless 防投屏隐身 is turned off for remote-desktop use.
        sharingType = ScreenCaptureProtection.currentSharingType
    }
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// A floating, click-through panel for the hover preview and toasts.
final class FloatingPanel: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        level = DemoMode.level(.popUpMenu)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        animationBehavior = .none
        // Hover preview, toasts and the capsule stay out of screen sharing (C2),
        // unless 防投屏隐身 is turned off for remote-desktop use.
        sharingType = ScreenCaptureProtection.currentSharingType
    }
    override var canBecomeKey: Bool { false }
}

/// Opens, morphs, runs and closes the edge drawer.
@MainActor
final class DrawerController {
    let model = DrawerModel()
    private let lensEjectGhost = LensEjectGhostController()
    private let shutterShowcaseBanner = ShutterShowcaseBannerController()
    private let store: ClipStore
    private let sync: CrossSync
    private let settings: PolaSettings
    private let panel = DrawerPanel()
    private let container = NSView()
    private let effect = NSVisualEffectView()
    private var hosting: NSHostingView<DrawerRootView>!
    private let previewPanel = FloatingPanel()
    private var policy = DrawerDismissPolicy()

    private(set) var isOpen = false
    /// Current screen frame and layout when the drawer/tray is visible (including pinned),
    /// used by Settings to open cleanly below the pinned top tray instead of being covered.
    var visibleFrameInfo: (frame: NSRect, layout: DrawerLayout, side: EdgeSide)? {
        guard isOpen, !closing, panel.isVisible else { return nil }
        return (panel.frame, model.layout, model.side)
    }
    private var closing = false
    private var animGeneration = 0
    private var finalFrame: NSRect = .zero
    private var startFrame: NSRect = .zero
    private var morphTimer: Timer?
    private var pollTimer: Timer?
    private var keyMonitor: Any?
    private var clickMonitors: [Any] = []
    private var scrollMonitor: Any?
    private var pointerHasEntered = false
    private var optionWasDown = false
    private var revealWork: DispatchWorkItem?
    private var previewWork: DispatchWorkItem?
    private var previewItemID: UUID?
    private var previewHost: NSHostingView<AnyView>?
    private var previewGeneration = 0
    private var lastScreenshotFeedback: (hash: String, uptime: TimeInterval)?
    private var dragOutActive = false
    private var lastClosedAt: TimeInterval?
    private var lastClosedShelf: Shelf?
    private var maskRadius: CGFloat = -1
    /// A right-click menu over the tray is being tracked.
    private var menuTracking = false
    private var bag = Set<AnyCancellable>()

    var onClosed: (() -> Void)?
    var onOpened: (() -> Void)?
    /// Settings → 触发区域 实时联调预览 owns this tray / drawer right now:
    /// it opens without taking key focus and never folds itself away.
    private(set) var settingsPreviewMode = false
    /// The preview opened the drawer, so ending the preview closes it again.
    private var previewOwnsDrawer = false
    private var previewScreenFrame: NSRect?
    private var previewBag = Set<AnyCancellable>()
    /// After the preview opens or switches between tray and side drawer:
    /// its final frame and layout, so Settings can step out of the way.
    var onSettingsPreviewLayout: ((NSRect, DrawerLayout, EdgeSide) -> Void)?
    var onOpenSettings: (() -> Void)?
    var onOpenSyncSettings: (() -> Void)?
    var toast: ((String, String, String?) -> Void)?

    static let width: CGFloat = 320

    /// Re-applies 防投屏隐身 to the tray and the hover preview at once.
    func applyScreenCaptureProtection(_ hide: Bool) {
        let t = ScreenCaptureProtection.sharingType(hide: hide)
        panel.sharingType = t
        previewPanel.sharingType = t
        ImageHDPreviewWindow.shared.applyScreenCaptureProtection(hide)
        lensEjectGhost.applyScreenCaptureProtection(hide)
        shutterShowcaseBanner.applyScreenCaptureProtection(hide)
    }

    init(store: ClipStore, sync: CrossSync, settings: PolaSettings) {
        self.store = store
        self.sync = sync
        self.settings = settings

        container.wantsLayer = true
        container.layer?.masksToBounds = false
        container.layer?.backgroundColor = NSColor.clear.cgColor

        effect.material = .popover
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.masksToBounds = true
        // Circular, to match the mask image and the SwiftUI hairline exactly.
        effect.layer?.cornerCurve = .circular
        effect.layer?.borderWidth = 0
        effect.autoresizingMask = [.width, .height]
        setCornerRadius(TrayLayout.cornerRadius)
        container.addSubview(effect)
        panel.contentView = container

        hosting = NSHostingView(rootView: DrawerRootView(model: model, store: store, sync: sync,
                                                         size: CGSize(width: Self.width, height: 600)))
        hosting.autoresizingMask = []
        // No opaque backing behind the SwiftUI content: the glass shows through.
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        effect.addSubview(hosting)

        // 暗盒宽度 / 卡片尺寸 reshape an open tray live.
        settings.$trayWidthRatio.removeDuplicates().map { _ in () }
            .merge(with: settings.$cardSize.removeDuplicates().map { _ in () })
            .dropFirst(2)
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.relayoutTop() }
            .store(in: &bag)

        settings.$screenshotAnimationStyle
            .removeDuplicates()
            .filter { $0 == .off }
            .sink { [weak self] _ in
                self?.model.lensEjectCue = nil
                self?.lensEjectGhost.cancel()
                self?.shutterShowcaseBanner.cancel()
            }
            .store(in: &bag)

        NotificationCenter.default.publisher(for: .polaPreviewScreenshotAnimation)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.previewScreenshotAnimation()
            }
            .store(in: &bag)

        model.stripScroller.onScrollActivity = { [weak self] in
            self?.hidePreview(animated: true)
        }
        model.onCopy = { [weak self] item, mode in self?.copy(item, mode: mode) }
        model.onDragStart = { [weak self] item in
            guard let self else { return }
            self.dragOutActive = true
            self.policy.draggingOut = true
            self.hidePreview(animated: true)
            // Defer showing the drop dock panel to the next runloop tick (~1 ms) so
            // AppKit's NSDraggingSession startup snapshot runs completely unblocked.
            let trayFrame = self.panel.frame
            let isSide = self.model.layout == .side
            let edgeSide = self.model.side
            DispatchQueue.main.async { [weak self] in
                guard let self, self.dragOutActive, self.isOpen, !self.closing else { return }
                StickyDropDockController.shared.show(
                    below: trayFrame,
                    sideLayout: isSide,
                    side: edgeSide
                ) { [weak self] dropPoint in
                    guard let self else { return }
                    self.dragOutActive = false
                    self.model.nativeDragActive = false
                    self.policy.draggingOut = false
                    self.model.draggingItemID = nil
                    self.model.dropTargetKey = nil
                    self.pinToDesktop(item, near: dropPoint)
                }
            }
        }
        model.onSingleDragEnd = { [weak self] item, op, screenPoint in
            guard let self else { return }
            let finishedDragID = self.model.draggingItemID
            self.dragOutActive = false
            self.model.nativeDragActive = false
            self.policy.draggingOut = false
            let claimedBySticky = StickyDropDockController.shared.completeDropIfInside(point: screenPoint)
            if claimedBySticky {
                self.model.draggingItemID = nil
                self.model.dropTargetKey = nil
                return
            }
            StickyDropDockController.shared.scheduleHideAfterDragEnd(delay: 0.14)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in
                guard let self else { return }
                if self.model.draggingItemID == finishedDragID {
                    self.model.draggingItemID = nil
                }
                self.model.dropTargetKey = nil
            }
            // Only fold away when the drop actually succeeded outside the tray AND
            // no multi-selection is active. Cancelled drags (op == []) keep the tray open!
            if op != [], self.model.multiSelectedIDs.isEmpty, self.model.layout == .top,
               !self.model.pinned, !self.settingsPreviewMode,
               !self.panel.frame.insetBy(dx: -self.policy.exitBuffer, dy: -self.policy.exitBuffer).contains(screenPoint) {
                self.close()
            }
        }
        model.onBatchDragStart = { [weak self] in self?.dragOutActive = true; self?.policy.draggingOut = true; self?.hidePreview() }
        model.onBatchDragEnd = { [weak self] op, screenPoint in
            guard let self else { return }
            StickyDropDockController.shared.hide()
            self.dragOutActive = false
            self.model.nativeDragActive = false
            self.policy.draggingOut = false
            self.model.draggingItemID = nil
            self.model.dropTargetKey = nil
            // Only clear selection and fold away on a real drop (op != []).
            // If the user missed the drop target / released in empty space (op == []),
            // keep BOTH the tray open AND the multi-selection intact so they can retry immediately.
            if op != [] {
                self.model.clearMultiSelect()
                self.policy.multiSelectActive = false
                if self.model.layout == .top, !self.model.pinned, !self.settingsPreviewMode,
                   !self.panel.frame.insetBy(dx: -self.policy.exitBuffer, dy: -self.policy.exitBuffer).contains(screenPoint) {
                    self.close()
                }
            }
        }
        model.onBatchCopy = { [weak self] items in self?.batchCopy(items) }
        model.onBatchDelete = { [weak self] items in self?.batchDelete(items) }
        model.onOCR = { [weak self] item in self?.recognizeText(item, asMarkdown: false) }
        model.onOCRMarkdown = { [weak self] item in self?.recognizeText(item, asMarkdown: true) }
        model.onOCRBlocks = { [weak self] item in
            guard let self, let url = item.imageURL else { return }
            ImageOCROverlayWindow.shared.present(url: url, toast: self.toast)
        }
        model.onColorLoupe = { [weak self] item in
            guard let self, let url = item.imageURL else { return }
            ImageOCROverlayWindow.shared.present(url: url, initialLoupeEnabled: true, toast: self.toast)
        }
        model.onAnnotateImage = { [weak self] item in self?.annotateImage(item) }
        model.onOpenHDPreview = { [weak self] item in self?.openHDPreview(item) }
        model.onHover = { [weak self] item, inside, frame in self?.hoverChanged(item, inside: inside, cardFrame: frame) }
        model.onSendToDevice = { [weak self] item, dev in self?.send(item, to: dev) }
        model.onDropProviders = { [weak self] providers, dev in self?.ingest(providers, target: dev) }
        model.onPinChanged = { [weak self] pinned in self?.policy.pinned = pinned }
        model.onOpenSettings = { [weak self] in self?.onOpenSettings?() }
        model.onOpenSyncSettings = { [weak self] in self?.onOpenSyncSettings?() }
        model.onOpenUpdater = { [weak self] checkNow in
            self?.close()
            UpdateWindowController.shared.showUpdate(checkNow: checkNow)
        }
        model.onCaptureScreenshot = { [weak self] in self?.captureInteractiveScreenshot() }
        model.onPinToDesktop = { [weak self] item, pt in self?.pinToDesktop(item, near: pt) }
        model.onExplodeText = { [weak self] item in
            guard let self else { return }
            _ = FloatingStickyNoteManager.shared.pin(item, near: nil, initialMode: .explode)
            if !self.model.pinned { self.close() }
        }
        model.onToast = { [weak self] symbol, title, detail in self?.toast?(symbol, title, detail) }

        // Context menus run their own tracking loop: the tray must not fold
        // away while the pointer is on a menu that hangs past its edge.
        let nc = NotificationCenter.default
        nc.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if self?.isOpen == true { self?.menuTracking = true } }
        }
        nc.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.menuTracking = false }
        }
    }

    /// The screen the drawer is on (for opening Settings on the same display).
    var screen: NSScreen? {
        guard isOpen else { return nil }
        return NSScreen.screens.first { NSIntersectsRect($0.frame, panel.frame) }
    }

    var frame: NSRect { panel.frame }

    // MARK: Open / close

    enum Reason { case gesture, hotkey, dragPeek, menu }

    func toggle(reason: Reason) {
        if isOpen && !closing { close() } else { openAtPointer(reason: reason) }
    }

    func openAtPointer(reason: Reason) {
        let p = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(p, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens[0]
        if settings.placement == .top {
            let span = settings.topConfig.span
            let x = screen.frame.minX + screen.frame.width * CGFloat((span.left + span.right) / 2)
            openTop(screen: screen, anchorX: x, reason: reason)
            return
        }
        let side: EdgeSide
        switch settings.side {
        case .left: side = .left
        case .right: side = .right
        case .both: side = p.x > screen.frame.midX ? .right : .left
        }
        open(side: side, anchorY: p.y, screen: screen, reason: reason)
    }

    func open(zone: EdgeZone, anchorY: CGFloat, reason: Reason) {
        let screen = NSScreen.screens.first { $0.frame == zone.screenFrame } ?? NSScreen.main ?? NSScreen.screens[0]
        open(side: zone.side, anchorY: anchorY, screen: screen, reason: reason)
    }

    /// Opens the top floating film tray under the menu bar / notch of the
    /// zone's screen, centred on `anchorX`.
    func openTop(zone: TopZone, anchorX: CGFloat, reason: Reason) {
        let screen = NSScreen.screens.first { $0.frame == zone.screenFrame } ?? NSScreen.main ?? NSScreen.screens[0]
        openTop(screen: screen, anchorX: zone.midX, reason: reason)
    }

    func openTop(screen: NSScreen, anchorX: CGFloat, reason: Reason) {
        if isOpen && !closing { if !settingsPreviewMode { panel.makeKey() }; return }
        prepareOpen(layout: .top, reason: reason)
        finalFrame = topTrayFrame(screen: screen, anchorX: anchorX)
        startFrame = topCapsule(for: finalFrame, screen: screen)
        presentPanel(duration: 0.2)
    }

    private func topTrayFrame(screen: NSScreen, anchorX: CGFloat) -> NSRect {
        TopGeometry.trayFrame(visibleFrame: screen.visibleFrame, screenFrame: screen.frame, anchorX: anchorX,
                              widthRatio: settings.trayWidthRatio, cardSize: settings.cardSize)
    }

    private func rootView(size: CGSize) -> DrawerRootView {
        DrawerRootView(model: model, store: store, sync: sync, size: size, cardSize: settings.cardSize.size)
    }

    /// Re-fits an open top tray after 暗盒宽度 / 卡片尺寸 changed.
    private func relayoutTop() {
        guard isOpen, !closing, model.layout == .top else { return }
        let screen = NSScreen.screens.first { NSIntersectsRect($0.frame, finalFrame) } ?? NSScreen.main ?? NSScreen.screens[0]
        finalFrame = topTrayFrame(screen: screen, anchorX: finalFrame.midX)
        startFrame = topCapsule(for: finalFrame, screen: screen)
        hosting.rootView = rootView(size: finalFrame.size)
        hosting.frame = NSRect(origin: .zero, size: finalFrame.size)
        if morphTimer == nil {
            apply(progress: 1, opening: true)
            panel.invalidateShadow()
        }
    }

    /// Rounds the glass: layer radius for the content, mask image for
    /// WindowServer's blur and the window shadow.
    private func setCornerRadius(_ radius: CGFloat) {
        let r = max(0, radius.rounded())
        effect.layer?.cornerRadius = r
        effect.layer?.masksToBounds = true
        guard r != maskRadius else { return }
        maskRadius = r
        effect.maskImage = RoundedMaskCache.image(radius: r)
    }

    /// The small capsule the tray grows out of and folds back into: the
    /// notch / island width, tucked under the menu bar.
    private func topCapsule(for tray: NSRect, screen: NSScreen?) -> NSRect {
        let w: CGFloat = 176
        let h: CGFloat = 26
        let top = tray.maxY + 6
        return NSRect(x: tray.midX - w / 2, y: top - h, width: w, height: h)
    }

    private func prepareOpen(layout: DrawerLayout, reason: Reason) {
        morphTimer?.invalidate()
        closing = false
        isOpen = true
        model.layout = layout
        model.presented = false
        model.selectedID = reason == .hotkey ? model.visibleItems(store).first?.id : nil
        let now = ProcessInfo.processInfo.systemUptime
        if MultiSelectRetentionPolicy.shouldPreserveSelection(
            closedAt: lastClosedAt,
            reopenedAt: now,
            sameShelf: lastClosedShelf == model.shelf
        ) {
            model.pruneMultiSelect(using: store)
        } else {
            model.clearMultiSelect()
        }
        model.revealedID = nil
        policy = .forDrawer(top: layout == .top, sideHover: settings.sideHoverActive)
        policy.pinned = model.pinned
        policy.multiSelectActive = !model.multiSelectedIDs.isEmpty
        policy.settingsPreview = settingsPreviewMode
        pointerHasEntered = reason == .gesture || reason == .dragPeek
        dragOutActive = false
        model.nativeDragActive = false
        store.drawerIsOpen = true
        store.unreadRemote = 0
        // Pre-decode Tier-1 lightweight card thumbnails off the main thread & pre-allocate
        // the Sticky Drop Dock NSPanel so scrolling and dragging stay at 120 fps.
        let visibleImageURLs = store.items.prefix(12).compactMap(\.imageURL)
        Thumbnails.prewarm(urls: visibleImageURLs, maxPixel: Thumbnails.cardPixelSize)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            guard let self, self.isOpen, !self.closing else { return }
            StickyDropDockController.shared.prewarm(
                below: self.panel.frame,
                sideLayout: self.model.layout == .side,
                side: self.model.side
            )
        }
    }

    private func presentPanel(duration: TimeInterval, takeFocus: Bool = true) {
        lensEjectGhost.cancel()
        let targetRadius = model.layout == .top ? TrayLayout.cornerRadius : DrawerView.cornerRadius
        panel.setFrame(finalFrame, display: false)
        container.frame = NSRect(origin: .zero, size: finalFrame.size)
        effect.frame = container.bounds
        setCornerRadius(targetRadius)
        hosting.rootView = rootView(size: finalFrame.size)
        hosting.frame = NSRect(origin: .zero, size: finalFrame.size)
        hosting.alphaValue = 1
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        // The Settings preview never steals key focus from the sliders.
        if takeFocus && !settingsPreviewMode { panel.makeKey() }
        installMonitors()
        if duration > 0 {
            runMorph(duration: duration, opening: true)
        } else {
            effect.layer?.removeAllAnimations()
            apply(progress: 1, opening: true)
            model.presented = true
            panel.invalidateShadow()
        }
        onOpened?()
    }

    func open(side: EdgeSide, anchorY: CGFloat, screen: NSScreen, reason: Reason) {
        if isOpen && !closing { if !settingsPreviewMode { panel.makeKey() }; return }
        prepareOpen(layout: .side, reason: reason)
        model.side = side
        (finalFrame, startFrame) = sideFrames(side: side, anchorY: anchorY, screen: screen)
        presentPanel(duration: 0.22)
    }

    /// The side drawer's open frame and the edge sliver it grows out of.
    private func sideFrames(side: EdgeSide, anchorY: CGFloat, screen: NSScreen) -> (NSRect, NSRect) {
        let vis = screen.visibleFrame
        let height = min(680, vis.height - 24)
        var y = anchorY - height * 0.45
        y = min(max(y, vis.minY + 12), vis.maxY - 12 - height)
        let x = side == .left ? vis.minX + 10 : vis.maxX - 10 - Self.width
        let final = NSRect(x: x, y: y, width: Self.width, height: height)
        // Grow out of the handle: a thin 2 pt-radius sliver at the edge, at the pointer's height.
        let edgeX = side == .left ? screen.frame.minX : screen.frame.maxX - 6
        let sliverY = min(max(anchorY - 28, final.minY), final.maxY - 56)
        return (final, NSRect(x: edgeX, y: sliverY, width: 6, height: 56))
    }

    // MARK: Settings live preview (实时联调预览)

    /// Shows the real tray / drawer on `screen` for Settings → 触发区域 and
    /// keeps it in step with 暗盒宽度 / 卡片尺寸 / 水平位置 / 垂直位置 /
    /// 触发位置 until `endSettingsPreview()`. Never takes key focus, so the
    /// Settings sliders keep theirs; never folds itself away.
    func beginSettingsPreview(screen: NSScreen) {
        previewScreenFrame = screen.frame
        if !settingsPreviewMode {
            settingsPreviewMode = true
            previewOwnsDrawer = !(isOpen && !closing)
            policy.settingsPreview = true
            previewBag.removeAll()
            // objectWillChange fires before the store; hop a run loop turn.
            settings.objectWillChange
                .receive(on: RunLoop.main)
                .sink { [weak self] _ in self?.refreshSettingsPreview() }
                .store(in: &previewBag)
        }
        refreshSettingsPreview(announce: true)
    }

    /// Leaves preview mode: closes the tray if the preview opened it, and
    /// hands dismissal back to the normal rules.
    func endSettingsPreview() {
        guard settingsPreviewMode else { return }
        settingsPreviewMode = false
        previewBag.removeAll()
        policy.settingsPreview = false
        if previewOwnsDrawer { close() }
        previewOwnsDrawer = false
        previewScreenFrame = nil
    }

    private var previewSide: EdgeSide { settings.side == .right ? .right : .left }

    private func refreshSettingsPreview(announce: Bool = false) {
        guard settingsPreviewMode else { return }
        let screens = NSScreen.screens
        guard let screen = screens.first(where: { $0.frame == previewScreenFrame }) ?? NSScreen.main ?? screens.first else { return }
        let top = settings.placement == .top
        let layout: DrawerLayout = top ? .top : .side
        let side = previewSide
        let target: (NSRect, NSRect)
        if top {
            let span = settings.topConfig.span
            let anchorX = screen.frame.minX + screen.frame.width * CGFloat((span.left + span.right) / 2)
            let f = topTrayFrame(screen: screen, anchorX: anchorX)
            target = (f, topCapsule(for: f, screen: screen))
        } else {
            let anchorY = screen.frame.maxY - screen.frame.height * CGFloat(settings.verticalCenter)
            target = sideFrames(side: side, anchorY: anchorY, screen: screen)
        }
        let switching = !isOpen || closing || model.layout != layout || (layout == .side && model.side != side)
        if switching {
            // (Re)open in the new form: 顶部暗盒 ⇄ 侧边抽屉, or a fresh open.
            prepareOpen(layout: layout, reason: .menu)
            previewOwnsDrawer = true
            if layout == .side { model.side = side }
            (finalFrame, startFrame) = target
            presentPanel(duration: layout == .top ? 0.2 : 0.22)
        } else if target.0 != finalFrame {
            (finalFrame, startFrame) = target
            hosting.rootView = rootView(size: finalFrame.size)
            hosting.frame = NSRect(origin: .zero, size: finalFrame.size)
            if morphTimer == nil {
                apply(progress: 1, opening: true)
                panel.invalidateShadow()
            }
        }
        if switching || announce { onSettingsPreviewLayout?(finalFrame, layout, side) }
    }

    func close() {
        guard isOpen, !closing else { return }
        closing = true
        model.lensEjectCue = nil
        hidePreview()
        removeMonitors()
        startFrame = collapsedFrame()
        runMorph(duration: 0.16, opening: false)
    }

    private func collapsedFrame() -> NSRect {
        let screen = NSScreen.screens.first { NSIntersectsRect($0.frame, finalFrame) } ?? NSScreen.main
        if model.layout == .top { return topCapsule(for: finalFrame, screen: screen) }
        let sf = screen?.frame ?? finalFrame
        let edgeX = model.side == .left ? sf.minX : sf.maxX - 6
        let p = NSEvent.mouseLocation
        let y = min(max(p.y - 28, finalFrame.minY), finalFrame.maxY - 56)
        return NSRect(x: edgeX, y: y, width: 6, height: 56)
    }

    private func finishClose() {
        morphTimer?.invalidate()
        morphTimer = nil
        revealWork?.cancel()
        revealWork = nil
        effect.layer?.removeAllAnimations()
        panel.orderOut(nil)
        isOpen = false
        closing = false
        model.presented = false
        store.drawerIsOpen = false
        model.selectedID = nil
        model.hoveredID = nil
        model.revealedID = nil
        model.draggingItemID = nil
        model.nativeDragActive = false
        model.stripScroller.stopGlide()
        lastClosedAt = ProcessInfo.processInfo.systemUptime
        lastClosedShelf = model.shelf
        model.pinPrompt = nil
        model.confirmClearRecent = false
        model.closeSecretInspector()
        model.shelfDropTarget = nil
        StickyDropDockController.shared.hide()
        menuTracking = false
        policy.holding = false
        onClosed?()
    }

    private func collapsedLayerTransform(closing: Bool) -> CATransform3D {
        if model.layout == .top {
            let sx: CGFloat = closing ? 0.95 : 0.92
            let sy: CGFloat = closing ? 0.88 : 0.82
            let ty: CGFloat = closing ? 14 : 20
            return CATransform3DTranslate(CATransform3DMakeScale(sx, sy, 1), 0, ty, 0)
        }
        let sign: CGFloat = model.side == .left ? -1 : 1
        let tx: CGFloat = sign * (closing ? 20 : 28)
        let sx: CGFloat = closing ? 0.94 : 0.90
        return CATransform3DTranslate(CATransform3DMakeScale(sx, 0.96, 1), tx, 0, 0)
    }

    private func configureEffectAnchor() {
        guard let layer = effect.layer else { return }
        let b = container.bounds
        let anchor: CGPoint
        let pos: CGPoint
        if model.layout == .top {
            anchor = CGPoint(x: 0.5, y: 1.0)
            pos = CGPoint(x: b.midX, y: b.maxY)
        } else if model.side == .left {
            anchor = CGPoint(x: 0.0, y: 0.5)
            pos = CGPoint(x: b.minX, y: b.midY)
        } else {
            anchor = CGPoint(x: 1.0, y: 0.5)
            pos = CGPoint(x: b.maxX, y: b.midY)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.anchorPoint = anchor
        layer.position = pos
        layer.bounds = b
        CATransaction.commit()
    }

    /// Pure GPU Core Animation spring open / crisp ease-in close (120Hz ProMotion smooth):
    /// `panel.frame` and frosted `maskImage` are set once, never resized per frame.
    private func runMorph(duration: TimeInterval, opening: Bool) {
        morphTimer?.invalidate()
        morphTimer = nil
        animGeneration += 1
        let gen = animGeneration
        guard let layer = effect.layer else {
            if opening { model.presented = true } else { finishClose() }
            return
        }
        layer.removeAllAnimations()
        configureEffectAnchor()

        if opening {
            let fromTransform = collapsedLayerTransform(closing: false)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.transform = CATransform3DIdentity
            layer.opacity = 1
            CATransaction.commit()

            let spring = CASpringAnimation(keyPath: "transform")
            spring.fromValue = NSValue(caTransform3D: fromTransform)
            spring.toValue = NSValue(caTransform3D: CATransform3DIdentity)
            spring.mass = 1.0
            spring.stiffness = 440
            spring.damping = 31
            spring.initialVelocity = 0
            spring.duration = spring.settlingDuration

            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0.0
            fade.toValue = 1.0
            fade.duration = 0.11
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)

            CATransaction.begin()
            CATransaction.setCompletionBlock { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.animGeneration == gen, self.isOpen, !self.closing else { return }
                    self.panel.invalidateShadow()
                }
            }
            layer.add(spring, forKey: "polaOpenTransform")
            layer.add(fade, forKey: "polaOpenOpacity")
            CATransaction.commit()
            model.presented = true
        } else {
            let toTransform = collapsedLayerTransform(closing: true)
            let closeDur = min(0.14, max(0.10, duration))

            let shrink = CABasicAnimation(keyPath: "transform")
            shrink.fromValue = NSValue(caTransform3D: layer.presentation()?.transform ?? layer.transform)
            shrink.toValue = NSValue(caTransform3D: toTransform)
            shrink.duration = closeDur
            shrink.timingFunction = CAMediaTimingFunction(name: .easeIn)

            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = layer.presentation()?.opacity ?? layer.opacity
            fade.toValue = 0.0
            fade.duration = closeDur
            fade.timingFunction = CAMediaTimingFunction(name: .easeIn)

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.transform = toTransform
            layer.opacity = 0
            CATransaction.commit()

            CATransaction.begin()
            CATransaction.setCompletionBlock { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.animGeneration == gen else { return }
                    self.finishClose()
                }
            }
            layer.add(shrink, forKey: "polaCloseTransform")
            layer.add(fade, forKey: "polaCloseOpacity")
            CATransaction.commit()
        }
    }

    /// easeOutBack tuned for a ~3% overshoot.
    static func easeOutBack(_ t: Double) -> Double {
        let c1 = 0.9, c3 = c1 + 1
        let u = t - 1
        return 1 + c3 * u * u * u + c1 * u * u
    }

    private func apply(progress f: Double, opening: Bool) {
        let b = finalFrame
        let targetRadius = model.layout == .top ? TrayLayout.cornerRadius : DrawerView.cornerRadius
        panel.setFrame(b, display: true)
        container.frame = NSRect(origin: .zero, size: b.size)
        effect.frame = container.bounds
        setCornerRadius(targetRadius)
        configureEffectAnchor()
        hosting.frame = NSRect(origin: .zero, size: b.size)
        hosting.alphaValue = 1
        if let layer = effect.layer {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.transform = CATransform3DIdentity
            layer.opacity = Float(min(1, max(0, f)))
            CATransaction.commit()
        }
    }

    // MARK: Behaviour while open

    private func installMonitors() {
        removeMonitors()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            let handled = MainActor.assumeIsolated { self?.handleKey(e) ?? false }
            return handled ? nil : e
        }
        // 0 ms outside-click dismissal: clicks in other apps arrive through
        // the global monitor, clicks in our other windows through the local one.
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let g = NSEvent.addGlobalMonitorForEvents(matching: clicks, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.outsideClick(at: NSEvent.mouseLocation) }
        }) { clickMonitors.append(g) }
        if let l = NSEvent.addLocalMonitorForEvents(matching: clicks, handler: { [weak self] e in
            MainActor.assumeIsolated {
                guard let self else { return }
                if e.window === self.panel {
                    // As soon as the user presses down on a card (click or drag start),
                    // smoothly dissolve the hover preview before NSDraggingSession even starts
                    // so it never hard-snaps out or collides with the Sticky Drop Dock.
                    if e.type == .leftMouseDown, self.previewPanel.isVisible || self.previewWork != nil {
                        self.hidePreview(animated: true)
                    }
                } else if e.window !== self.previewPanel {
                    self.outsideClick(at: NSEvent.mouseLocation)
                }
            }
            return e
        }) { clickMonitors.append(l) }
        // In the top tray a plain mouse wheel over the card strip scrolls it sideways,
        // while scrolling over the right-hand camera grip stays vertical for shelf tags.
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] e in
            let num = e.windowNumber, precise = e.hasPreciseScrollingDeltas, point = e.locationInWindow
            let lines = abs(e.scrollingDeltaY) >= abs(e.scrollingDeltaX) ? e.scrollingDeltaY : e.scrollingDeltaX
            let action: WheelAction = MainActor.assumeIsolated {
                guard let self, self.model.layout == .top, num == self.panel.windowNumber else { return .pass }
                guard self.model.inspectedSecretItem == nil, self.model.pinPrompt == nil,
                      self.model.stripScroller.contains(windowPoint: point) else { return .pass }
                // A notched mouse wheel: remember mouse-only ergonomics and glide the strip smoothly.
                if !precise {
                    if !self.model.prefersMouseScrollControls { self.model.prefersMouseScrollControls = true }
                    if lines == 0 || self.model.stripScroller.wheel(lines: lines) { return .consumed }
                }
                return .convert
            }
            switch action {
            case .pass: return e
            case .consumed: return nil
            case .convert: return Self.horizontalScroll(e)
            }
        }
        let t = Timer(timeInterval: 1.0 / 20, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        RunLoop.main.add(t, forMode: .common)
        pollTimer = t
    }

    private func outsideClick(at p: CGPoint) {
        guard isOpen, !closing else { return }
        if ImageHDPreviewWindow.shared.isVisible { return }
        if panel.frame.contains(p)
            || (previewPanel.isVisible && previewPanel.frame.contains(p))
            || (StickyDropDockController.shared.isVisible && StickyDropDockController.shared.panelFrame.contains(p)) {
            return
        }
        policy.outsideClick(draggingCard: dragOutActive)
        if policy.shouldDismiss(at: ProcessInfo.processInfo.systemUptime) { close() }
    }

    private enum WheelAction { case pass, consumed, convert }

    /// Turns a vertical wheel / swipe over the tray into horizontal travel.
    nonisolated private static func horizontalScroll(_ e: NSEvent) -> NSEvent {
        guard abs(e.scrollingDeltaY) > abs(e.scrollingDeltaX), let cg = e.cgEvent?.copy() else { return e }
        let pairs: [(CGEventField, CGEventField)] = [
            (.scrollWheelEventDeltaAxis1, .scrollWheelEventDeltaAxis2),
            (.scrollWheelEventPointDeltaAxis1, .scrollWheelEventPointDeltaAxis2),
        ]
        for (v, h) in pairs {
            cg.setIntegerValueField(h, value: cg.getIntegerValueField(v))
            cg.setIntegerValueField(v, value: 0)
        }
        let fv = CGEventField.scrollWheelEventFixedPtDeltaAxis1, fh = CGEventField.scrollWheelEventFixedPtDeltaAxis2
        cg.setDoubleValueField(fh, value: cg.getDoubleValueField(fv))
        cg.setDoubleValueField(fv, value: 0)
        return NSEvent(cgEvent: cg) ?? e
    }

    private func removeMonitors() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        for m in clickMonitors { NSEvent.removeMonitor(m) }
        clickMonitors = []
        if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor) }
        scrollMonitor = nil
        pollTimer?.invalidate()
        pollTimer = nil
    }

    private func poll() {
        guard isOpen, !closing else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let pressed = NSEvent.pressedMouseButtons != 0

        // While a card drag is active and mouse is still pressed, skip all screen/policy
        // polling so the AppKit drag loop stays 100% uncontended at 120 fps.
        if dragOutActive && pressed {
            policy.draggingOut = true
            return
        }
        // A drag that left the drawer keeps it open until it is dropped.
        // Native AppKit drags (CardDragOverlay / MultiDragHandle) own their exact completion
        // via `draggingSession(_:endedAt:operation:)` so we never race and close on a cancelled drag.
        if dragOutActive && !pressed && !model.nativeDragActive {
            dragOutActive = false
            let releasePoint = NSEvent.mouseLocation
            let finishedDragID = model.draggingItemID
            // First let the sticky drop dock claim the drop if released inside (or within its
            // 20pt magnetic halo), otherwise defer hiding briefly so AppKit's performDragOperation
            // never loses a race to this poll tick.
            let claimedBySticky = StickyDropDockController.shared.completeDropIfInside(point: releasePoint)
            if claimedBySticky {
                model.draggingItemID = nil
                model.dropTargetKey = nil
            } else {
                StickyDropDockController.shared.scheduleHideAfterDragEnd(delay: 0.14)
                // Keep `draggingItemID` alive through the AppKit/SwiftUI `.onDrop` delivery window
                // so shelf-tab pin drops, device drops, and tray self-drop guards never lose the race.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in
                    guard let self else { return }
                    if self.model.draggingItemID == finishedDragID {
                        self.model.draggingItemID = nil
                    }
                    self.model.dropTargetKey = nil
                }
            }
            // Dropped into another app: fold away cleanly (unless multi-select is active).
            if !claimedBySticky, model.multiSelectedIDs.isEmpty, model.layout == .top, !model.pinned, !settingsPreviewMode,
               !panel.frame.insetBy(dx: -policy.exitBuffer, dy: -policy.exitBuffer).contains(releasePoint) {
                close()
                return
            }
        }
        policy.draggingOut = dragOutActive || pressed
        policy.multiSelectActive = !model.multiSelectedIDs.isEmpty
        policy.holding = model.pinPrompt != nil
            || model.inspectedSecretItem != nil
            || model.confirmClearRecent
            || menuTracking
            || ImageHDPreviewWindow.shared.isVisible
        // Holding ⇧ or ⌘ (e.g. clicking Card A then immediately pressing Shift to range-select)
        // or having active multi-selection cancels any pending post-copy auto-dismiss.
        let mods = NSEvent.modifierFlags
        if mods.contains(.shift) || mods.contains(.command) || !model.multiSelectedIDs.isEmpty {
            policy.cancelCopyDismiss()
        }
        if let g = model.shelf.groupName, model.pinboard.group(named: g) == nil { model.shelf = .recent }

        var safe = [panel.frame]
        if previewPanel.isVisible { safe.append(previewPanel.frame) }
        if StickyDropDockController.shared.isVisible { safe.append(StickyDropDockController.shared.panelFrame) }
        if model.layout == .top, let screen = NSScreen.screens.first(where: { NSIntersectsRect($0.frame, panel.frame) }) {
            // The strip from the tray up to the top edge, where the pointer
            // rests right after the dwell, belongs to the tray.
            let f = panel.frame
            safe.append(NSRect(x: f.minX, y: f.maxY, width: f.width, height: max(0, screen.frame.maxY - f.maxY + 1)))
        }
        let p = NSEvent.mouseLocation
        if safe.contains(where: { $0.insetBy(dx: -policy.exitBuffer, dy: -policy.exitBuffer).contains(p) }) {
            pointerHasEntered = true
        }
        if pointerHasEntered { policy.pointer(p, safeAreas: safe, at: now) }

        // ⌥ flips the hovered or selected secret card for 3 s.
        let optionDown = NSEvent.modifierFlags.contains(.option)
        if optionDown && !optionWasDown, let id = model.hoveredID ?? model.selectedID,
           model.item(id: id, store: store)?.isEffectiveSecret == true {
            reveal(id)
        }
        optionWasDown = optionDown

        if policy.shouldDismiss(at: now) { close() }
    }

    private func reveal(_ id: UUID) {
        if settings.secretRevealSeconds == 0, model.revealedID == id {
            model.revealedID = nil
            return
        }
        model.revealedID = id
        revealWork?.cancel()
        guard settings.secretRevealSeconds > 0 else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.model.revealedID == id else { return }
            self.model.revealedID = nil
        }
        revealWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .init(settings.secretRevealSeconds), execute: work)
    }

    private func handleKey(_ e: NSEvent) -> Bool {
        guard isOpen else { return false }
        // While previewing, keys typed in Settings stay in Settings.
        if settingsPreviewMode && !panel.isKeyWindow { return false }
        let flags = e.modifierFlags.intersection([.command, .shift, .option, .control])
        if model.confirmClearRecent {
            switch Int(e.keyCode) {
            case kVK_Escape:
                model.confirmClearRecent = false
                return true
            case kVK_Return, kVK_ANSI_KeypadEnter:
                model.confirmClearRecent = false
                model.clearRecent(store: store)
                return true
            default:
                return true
            }
        }
        if model.inspectedSecretItem != nil {
            if Int(e.keyCode) == kVK_Escape {
                model.closeSecretInspector()
                return true
            }
            // Let ⌘C / ⌘A pass straight to selectable text inside the Secret Inspector.
            return false
        }
        // The in-tray prompt owns the keyboard: Esc cancels, Return confirms,
        // everything else (Tab between fields too) goes to its text fields.
        if model.pinPrompt != nil {
            // Mid-composition (拼音 candidates) Return / Esc belong to the IME.
            if let editor = panel.firstResponder as? NSTextView, editor.hasMarkedText() { return false }
            switch Int(e.keyCode) {
            case kVK_Escape:
                model.pinPrompt = nil
                return true
            case kVK_Return, kVK_ANSI_KeypadEnter:
                model.commitPrompt()
                return true
            default:
                return false
            }
        }
        // Shelves: Tab / ⇧Tab, ⌘] / ⌘[.
        if e.keyCode == UInt16(kVK_Tab) && !flags.contains(.command) {
            model.cycleShelf(back: flags.contains(.shift), store: store)
            pointerHasEntered = true
            return true
        }
        if flags == .command, e.keyCode == UInt16(kVK_ANSI_RightBracket) || e.keyCode == UInt16(kVK_ANSI_LeftBracket) {
            model.cycleShelf(back: e.keyCode == UInt16(kVK_ANSI_LeftBracket), store: store)
            pointerHasEntered = true
            return true
        }
        let items = model.visibleItems(store)
        switch Int(e.keyCode) {
        case kVK_Escape:
            if ImageHDPreviewWindow.shared.isVisible {
                ImageHDPreviewWindow.shared.close()
                return true
            }
            if !model.multiSelectedIDs.isEmpty {
                model.clearMultiSelect()
                return true
            }
            close()
            return true
        case kVK_DownArrow, kVK_UpArrow, kVK_LeftArrow, kVK_RightArrow:
            guard !items.isEmpty else { return true }
            let back = e.keyCode == UInt16(kVK_UpArrow) || e.keyCode == UInt16(kVK_LeftArrow)
            let idx = items.firstIndex { $0.id == model.selectedID }
            if flags.contains(.shift) {
                let startIdx = idx ?? 0
                if model.multiSelectedIDs.isEmpty {
                    model.toggleMultiSelect(items[startIdx], shift: true, store: store, fromKeyboard: true)
                }
                let next = min(max(0, startIdx + (back ? -1 : 1)), items.count - 1)
                model.toggleMultiSelect(items[next], shift: true, store: store, fromKeyboard: true)
            } else {
                let next: Int
                if let idx { next = (idx + (back ? -1 : 1) + items.count) % items.count } else { next = back ? items.count - 1 : 0 }
                model.selectByKeyboard(items[next].id)
            }
            pointerHasEntered = true
            return true
        case kVK_Return, kVK_ANSI_KeypadEnter:
            if !model.multiSelectedIDs.isEmpty {
                model.batchCopy(store: store)
            } else if let id = model.selectedID, let item = model.item(id: id, store: store) {
                copy(item)
            }
            return true
        case kVK_Delete, kVK_ForwardDelete:
            if !model.multiSelectedIDs.isEmpty {
                model.batchDelete(store: store)
                pointerHasEntered = true
                return true
            }
            return false
        case kVK_Space:
            if ImageHDPreviewWindow.shared.isVisible {
                ImageHDPreviewWindow.shared.close()
                return true
            }
            if let id = model.hoveredID ?? model.selectedID, let item = model.item(id: id, store: store) {
                if item.kind == .image, item.imageURL != nil {
                    openHDPreview(item)
                    pointerHasEntered = true
                    return true
                }
                if item.kind != .image, !(item.text ?? "").isEmpty {
                    model.inspectSecret(item)
                    pointerHasEntered = true
                    return true
                }
            }
            return false
        default:
            break
        }
        if flags == .command, let ch = e.charactersIgnoringModifiers, let n = Int(ch), (1...9).contains(n) {
            if n - 1 < items.count { copy(items[n - 1]) }
            return true
        }
        return false
    }

    // MARK: Actions

    /// Dismisses the tray and invokes macOS native interactive crosshair screenshot.
    /// Uses `ScreenCaptureAccess.checkLive()` (`SCShareableContent`) so freshly toggled
    /// Screen Recording permissions work immediately without restarting PolaClip; if still
    /// denied, shows a floating draggable-app guide alongside System Settings.
    func captureInteractiveScreenshot() {
        let pinnedFrame = model.pinned && model.layout == .top && isOpen ? finalFrame : nil
        close()
        Task { @MainActor [weak self] in
            guard let self else { return }
            let allowed = await ScreenCaptureAccess.checkLive()
            guard allowed else {
                _ = CGRequestScreenCaptureAccess()
                ScreenCaptureAccess.openSystemSettings()
                ScreenCapturePermissionGuideController.shared.present { [weak self] in
                    guard let self else { return }
                    self.toast?("checkmark.circle.fill", L10n.tr("录屏权限已实时生效"), L10n.tr("正在启动框选截屏…"))
                    self.launchInteractiveScreencapture(restoring: pinnedFrame)
                }
                return
            }
            self.launchInteractiveScreencapture(restoring: pinnedFrame)
        }
    }

    private func launchInteractiveScreencapture(restoring pinnedFrame: CGRect?) {
        let tmpURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("polaclip-shutter-\(UUID().uuidString).png")
        // Single short 110ms beat just for the tray close animation (down from 400ms stacked sleeps).
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.11) { [weak self] in
            DispatchQueue.global(qos: .userInitiated).async {
                let p = Process()
                let errPipe = Pipe()
                p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                p.arguments = ["-i", "-x", tmpURL.path]
                p.standardError = errPipe
                do {
                    try p.run()
                    p.waitUntilExit()
                } catch {
                    try? FileManager.default.removeItem(at: tmpURL)
                    DispatchQueue.main.async { self?.restorePinnedTray(pinnedFrame) }
                    return
                }
                let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                let errText = String(data: errData, encoding: .utf8) ?? ""
                let png = try? Data(contentsOf: tmpURL)
                try? FileManager.default.removeItem(at: tmpURL)
                // Decode the 720px card thumbnail right here off the main thread so the card
                // renders instantaneously on frame 0 with zero gray placeholder flash.
                let identity = png.map(ImageIdentity.prepare)
                let readyThumb: NSImage? = png.flatMap { Thumbnails.decodeThumbnail(from: $0, maxPixel: 720) }
                DispatchQueue.main.async {
                    guard let self else { return }
                    if let png, let identity, !png.isEmpty {
                        let me = ClipSender(name: self.sync.deviceName, id: self.sync.deviceID, platform: "macos")
                        if let item = self.store.addImage(data: png, sender: me, isRemote: false, identity: identity) {
                            if let url = item.imageURL, let thumb = readyThumb {
                                Thumbnails.storeCached(thumb, for: url, maxPixel: 720)
                            }
                            // Fire shutter sound + flash animation immediately on crosshair release,
                            // before synchronous pasteboard IPC.
                            self.screenshotEnteredStore(item)
                        }
                        // Start outbound E2EE sync immediately (don't wait behind pasteboard XPC).
                        if self.sync.isEnabled && self.settings.outboundSyncEnabled && self.sync.syncImages {
                            self.sync.pushImage(png)
                        }
                        self.restorePinnedTray(pinnedFrame)
                        let pb = AppIdentity.pasteboard
                        pb.clearContents()
                        pb.setData(png, forType: .png)
                        if pb === AppIdentity.pasteboard {
                            ClipboardWatcher.ownChangeCount = pb.changeCount
                            ClipboardWatcher.recordOwnImage(identity.hash)
                        }
                        self.toast?("camera.aperture", L10n.tr("截图已收入暗盒并复制到剪贴板"), nil)
                    } else {
                        self.restorePinnedTray(pinnedFrame)
                        if p.terminationStatus != 0 && !errText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            _ = CGRequestScreenCaptureAccess()
                            ScreenCaptureAccess.openSystemSettings()
                            ScreenCapturePermissionGuideController.shared.present { [weak self] in
                                self?.launchInteractiveScreencapture(restoring: pinnedFrame)
                            }
                        }
                    }
                }
            }
        }
    }

    private func restorePinnedTray(_ frame: CGRect?) {
        guard let frame, model.pinned, !isOpen else { return }
        guard let screen = NSScreen.screens.first(where: { $0.frame.intersects(frame) }) else { return }
        prepareOpen(layout: .top, reason: .menu)
        finalFrame = topTrayFrame(screen: screen, anchorX: frame.midX)
        startFrame = topCapsule(for: finalFrame, screen: screen)
        presentPanel(duration: 0, takeFocus: false)
    }

    func previewScreenshotAnimation() {
        let style = settings.effectiveScreenshotAnimationStyle
        guard style != .off else { return }
        SoundEngine.shared.playShutter()
        let pointer = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) ?? NSScreen.main else { return }
        let sampleURL = store.items.first(where: { $0.kind == .image && $0.imageURL != nil })?.imageURL
        let cue = LensEjectCue(imageURL: sampleURL)
        let openTrayFrame = (style == .ghostLens && isOpen && !closing && model.layout == .top) ? panel.frame : nil
        lensEjectGhost.play(cue, style: style, on: screen, trayFrame: openTrayFrame)
    }

    func screenshotEnteredStore(_ item: ClipItem, playSound: Bool = true) {
        // Remote-synced arrivals must never trigger local shutter sound or local capture flash.
        guard !item.isRemote else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if let last = lastScreenshotFeedback,
           last.hash == item.contentHash, now - last.uptime < 0.6 {
            return
        }
        lastScreenshotFeedback = (item.contentHash, now)
        if playSound {
            SoundEngine.shared.playShutter()
        }
        // When the top Polaroid tray is already open, skip the floating ghost/island overlay completely
        // (and preserve the first-time ghost showcase for a closed-tray capture): simply flash the real
        // camera inside the open tray and let the new card spring directly into the strip.
        if isOpen, !closing, model.layout == .top {
            lensEjectGhost.cancel()
            shutterShowcaseBanner.cancel()
            if settings.effectiveScreenshotAnimationStyle != .off && settings.effectiveTrayMicroAnimations {
                model.lensEjectCue = LensEjectCue(imageURL: item.imageURL)
            } else {
                model.lensEjectCue = nil
            }
            return
        }

        let resolved = settings.resolveScreenshotAnimationForCapture()
        let style = resolved.style
        guard style != .off else {
            model.lensEjectCue = nil
            lensEjectGhost.cancel()
            shutterShowcaseBanner.cancel()
            return
        }
        let cue = LensEjectCue(imageURL: item.imageURL)
        let pointer = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) })
                ?? NSScreen.main else { return }
        if style == .ghostLens {
            lensEjectGhost.play(cue, style: style, on: screen, trayFrame: nil)
            if resolved.isFirstShowcase {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.38) { [weak self] in
                    self?.shutterShowcaseBanner.show(on: screen)
                }
            }
        } else {
            lensEjectGhost.play(cue, style: style, on: screen)
        }
    }

    private func copy(_ item: ClipItem, mode: CopyMode? = nil) {
        let effectiveMode: CopyMode? = mode ?? {
            if item.looksLikeMarkdown && model.isMarkdownStripped(for: item) { return .stripMarkdown }
            if !item.looksLikeMarkdown && model.isConvertedToMarkdown(for: item) { return .toMarkdown }
            return nil
        }()
        ClipboardWatcher.copy(item, mode: effectiveMode)
        model.selectedID = item.id
        if item.isEffectiveSecret {
            toast?("doc.on.doc", L10n.fmt("已复制「%@」· 60 秒后清除", String(describing: item.title ?? L10n.tr("密钥"))), nil)
        }
        // ⇧ keeps the tray open for copying several cards in a row.
        policy.cardCopied(at: ProcessInfo.processInfo.systemUptime, keepOpen: NSEvent.modifierFlags.contains(.shift))
    }

    private func batchCopy(_ items: [ClipItem]) {
        let pb = AppIdentity.pasteboard
        pb.clearContents()
        let imageURLs = items.compactMap { $0.kind == .image ? $0.imageURL : nil }
        let texts = items.compactMap { $0.kind != .image ? $0.text : nil }.filter { !$0.isEmpty }
        var objects: [NSPasteboardWriting] = imageURLs.map { ClipStore.portableDragFile(for: $0) as NSURL }
        if !texts.isEmpty {
            objects.append(texts.joined(separator: "\n") as NSString)
        }
        guard !objects.isEmpty else { return }
        if pb.writeObjects(objects) {
            ClipboardWatcher.ownChangeCount = pb.changeCount
            for item in items where item.kind == .image { ClipboardWatcher.recordOwnImage(item.contentHash) }
            if texts.isEmpty { SoundEngine.shared.playCopyImage() }
            else { SoundEngine.shared.playCopyText() }
        }
        toast?("doc.on.doc", L10n.fmt("已批量复制 %@ 项", String(describing: items.count)), nil)
        model.clearMultiSelect()
        policy.multiSelectActive = false
        policy.cardCopied(at: ProcessInfo.processInfo.systemUptime, keepOpen: false)
    }

    private func batchDelete(_ items: [ClipItem]) {
        hidePreview()
        model.deleteItems(items, store: store)
        policy.cancelCopyDismiss()
    }

    private func pinToDesktop(_ item: ClipItem, near point: CGPoint?) {
        StickyDropDockController.shared.hide()
        close()
        let mgr = FloatingStickyNoteManager.shared
        mgr.onOCR = { [weak self] target in self?.recognizeText(target, asMarkdown: false) }
        mgr.onAnnotate = { [weak self] target in self?.annotateImage(target) }
        mgr.onToast = { [weak self] sym, title, detail in self?.toast?(sym, title, detail) }
        _ = mgr.pin(item, near: point)
    }

    private func annotateImage(_ item: ClipItem) {
        guard item.kind == .image, let url = item.imageURL else { return }
        hidePreview()
        close()
        ImageQuickAnnotatorWindow.shared.present(url: url, onSavePNG: { [weak self] png in
            guard let self else { return }
            let me = ClipSender(name: self.sync.deviceName, id: self.sync.deviceID, platform: "macos")
            Task {
                let identity = await Task.detached(priority: .userInitiated) { ImageIdentity.prepare(png) }.value
                // Save as a new card so the original unedited screenshot is always preserved.
                if let annotated = self.store.addImage(data: png, sender: me, isRemote: false, identity: identity) {
                    ClipboardWatcher.copy(annotated)
                    if self.sync.isEnabled {
                        _ = self.sync.pushImage(png)
                    }
                } else {
                    let pb = AppIdentity.pasteboard
                    pb.clearContents()
                    pb.setData(png, forType: .png)
                    ClipboardWatcher.ownChangeCount = pb.changeCount
                    ClipboardWatcher.recordOwnImage(identity.hash)
                }
                self.toast?("pencil.tip", L10n.tr("已标注并复制到剪贴板"), L10n.tr("原图保留在暗盒中"))
            }
        }, onToast: toast)
    }

    static func writeOCRText(_ text: String, concealed: Bool = true, to pb: NSPasteboard = AppIdentity.pasteboard) {
        pb.clearContents()
        if concealed && Secrets.isSecret(text) {
            pb.declareTypes([.string, ClipboardWatcher.concealedType], owner: nil)
            pb.setString(text, forType: .string)
            pb.setData(Data(), forType: ClipboardWatcher.concealedType)
        } else {
            pb.setString(text, forType: .string)
        }
        if pb === AppIdentity.pasteboard {
            ClipboardWatcher.ownChangeCount = pb.changeCount
        }
    }

    private func recognizeText(_ item: ClipItem, asMarkdown: Bool = false) {
        let id = item.id
        guard item.kind == .image, let url = item.imageURL,
              !model.recognizingIDs.contains(id) else { return }
        model.recognizingIDs.insert(id)
        toast?("text.viewfinder",
               asMarkdown ? L10n.tr("正在识别为 Markdown，稍后将直接复制到剪贴板") : L10n.tr("正在识别中，稍后将会直接复制到剪贴板中"),
               L10n.tr("离线识别中 · 复杂排版偶有误差，建议核对或用「框选文字」核查"))
        let completion: @Sendable (Result<String, Error>) -> Void = { [weak self] result in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.model.recognizingIDs.remove(id)
                switch result {
                case .success(let text):
                    guard !text.isEmpty else {
                        self.toast?("text.viewfinder", L10n.tr("未在图片中识别到文字"), nil)
                        return
                    }
                    let isSecret = Secrets.isSecret(text)
                    Self.writeOCRText(text, concealed: isSecret)
                    let me = ClipSender(name: self.sync.deviceName, id: self.sync.deviceID, platform: "macos")
                    let sourceLabel = asMarkdown ? "OCR · Markdown" : L10n.tr("OCR 识别")
                    self.store.addText(text, sender: me, isRemote: false, sourceApp: sourceLabel)
                    if self.sync.isEnabled && self.settings.outboundSyncEnabled && (!isSecret || self.settings.syncSecrets) {
                        _ = self.sync.pushText(text)
                    }
                    let oneLine = text.replacingOccurrences(of: "\n", with: " ")
                    let snippet = oneLine.count > 36 ? String(oneLine.prefix(36)) + "…" : oneLine
                    self.toast?("text.viewfinder", (asMarkdown ? L10n.tr("已识别为 Markdown 并复制（") : L10n.tr("已识别并复制文字（")) + L10n.fmt("%@ 字）", String(describing: text.count)), snippet)
                case .failure(let err):
                    self.toast?("exclamationmark.triangle", L10n.tr("文字识别失败"), err.localizedDescription)
                }
            }
        }
        if asMarkdown {
            ImageOCR.recognizeMarkdown(url: url, completion: completion)
        } else {
            ImageOCR.recognize(url: url, completion: completion)
        }
    }

    func send(_ item: ClipItem, to device: CrossSync.RemoteDevice) {
        model.draggingItemID = nil
        model.dropTargetKey = nil
        guard sync.isEnabled else {
            toast?("exclamationmark.triangle", L10n.tr("未开启跨设备同步"), L10n.tr("在设置 → 跨设备同步 中开启"))
            return
        }
        let label = device.sourcePlatform.label(deviceName: device.name)
        item.syncing = true
        let noticeBefore = sync.lastActionMessage
        let done: (Bool) -> Void = { [weak self, weak item] ok in
            item?.syncing = false
            guard let self else { return }
            // §4.7: a fresh quota / oversize message just recorded by the
            // failed send becomes the toast detail instead of a bare label.
            let reason = self.sync.lastActionMessage != noticeBefore ? self.sync.lastActionMessage : nil
            self.toast?(ok ? "paperplane.fill" : "xmark.octagon",
                        ok ? L10n.fmt("已定向发送到 %@", String(describing: label)) : (reason ?? L10n.tr("发送失败，已排队重试")), device.name)
        }
        switch item.kind {
        case .text, .link, .secret:
            sync.pushText(item.text ?? "", target: device, completion: done)
        case .image:
            guard let url = item.imageURL else {
                item.syncing = false
                toast?("photo", L10n.tr("图片同步已关闭或图片过大"), nil)
                return
            }
            DispatchQueue.global(qos: .userInitiated).async { [weak self, weak item] in
                let png = (try? Data(contentsOf: url)).flatMap { ClipboardWatcher.pngData($0) }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, let item else { return }
                        guard let png, self.sync.pushImage(png, target: device, completion: done) else {
                            item.syncing = false
                            self.toast?("photo", L10n.tr("图片同步已关闭或图片过大"), nil)
                            return
                        }
                    }
                }
            }
        }
    }

    /// Files, images or text dropped on the drawer (or on a device port).
    func ingest(_ providers: [NSItemProvider], target: CrossSync.RemoteDevice?) {
        let me = ClipSender(name: sync.deviceName, id: sync.deviceID, platform: "macos")
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier("public.file-url") {
                _ = provider.loadObject(ofClass: NSURL.self) { [weak self] obj, _ in
                    guard let url = obj as? URL else { return }
                    let png = (try? Data(contentsOf: url)).flatMap { ClipboardWatcher.pngData($0) }
                    DispatchQueue.main.async { self?.acceptDropped(data: png, preEncodedPNG: true, text: nil, name: url.lastPathComponent, sender: me, target: target) }
                }
            } else if provider.canLoadObject(ofClass: NSImage.self) {
                _ = provider.loadObject(ofClass: NSImage.self) { [weak self] obj, _ in
                    let png = (obj as? NSImage)?.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) }
                    DispatchQueue.main.async { self?.acceptDropped(data: png, preEncodedPNG: true, text: nil, name: nil, sender: me, target: target) }
                }
            } else if provider.canLoadObject(ofClass: NSString.self) {
                _ = provider.loadObject(ofClass: NSString.self) { [weak self] obj, _ in
                    let s = obj as? String
                    DispatchQueue.main.async { self?.acceptDropped(data: nil, preEncodedPNG: false, text: s, name: nil, sender: me, target: target) }
                }
            }
        }
    }

    private func acceptDropped(data: Data?, preEncodedPNG: Bool = false, text: String?, name: String?, sender: ClipSender, target: CrossSync.RemoteDevice?) {
        if let text, !text.isEmpty {
            guard let item = store.addText(text, sender: sender, isRemote: false) else { return }
            pushNew(item, target: target)
        } else if let data {
            Task { [weak self] in
                let prepared = await Task.detached(priority: .userInitiated) { () -> (Data, ImageIdentity)? in
                    guard let png = preEncodedPNG ? data : ClipboardWatcher.pngData(data) else { return nil }
                    return (png, ImageIdentity.prepare(png))
                }.value
                guard let self, let (png, identity) = prepared,
                      let item = self.store.addImage(data: png, sender: sender, isRemote: false, identity: identity) else { return }
                self.pushNew(item, target: target)
            }
        } else {
            toast?("doc", L10n.tr("暂只支持图片与文字"), name)
        }
    }

    private func pushNew(_ item: ClipItem, target: CrossSync.RemoteDevice?) {
        if let target { send(item, to: target); return }
        guard sync.isEnabled else { return }
        item.syncing = true
        let noticeBefore = sync.lastActionMessage
        let done: (Bool) -> Void = { [weak self, weak item] ok in
            item?.syncing = false
            // §4.7: oversize / quota sends record a fresh reason — show it
            // instead of silently dropping the sync while the card stays.
            guard !ok, let self, let reason = self.sync.lastActionMessage, reason != noticeBefore else { return }
            self.toast?("exclamationmark.triangle", L10n.tr("未同步到其他设备"), reason)
        }
        switch item.kind {
        case .image:
            guard let url = item.imageURL else { item.syncing = false; return }
            DispatchQueue.global(qos: .userInitiated).async { [weak self, weak item] in
                let data = try? Data(contentsOf: url)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, let item else { return }
                        guard let data, self.sync.pushImage(data, completion: done) else {
                            item.syncing = false
                            return
                        }
                    }
                }
            }
        default:
            if !sync.pushText(item.text ?? "", completion: done) { item.syncing = false }
        }
    }

    // MARK: Hover preview (Tier 2) & HD Lightbox (Tier 3)

    private func openHDPreview(_ item: ClipItem) {
        guard item.kind == .image, item.imageURL != nil else { return }
        hidePreview(animated: false)
        policy.holding = true
        ImageHDPreviewWindow.shared.toggle(
            item: item,
            actions: .init(
                onCopy: { [weak self] it in self?.copy(it) },
                onOCR: { [weak self] it in self?.recognizeText(it, asMarkdown: false) },
                onColorLoupe: { [weak self] it in
                    guard let self, let url = it.imageURL else { return }
                    ImageOCROverlayWindow.shared.present(url: url, initialLoupeEnabled: true, toast: self.toast)
                },
                onAnnotate: { [weak self] it in self?.annotateImage(it) },
                onPinToDesktop: { [weak self] it in self?.pinToDesktop(it, near: nil) }
            )
        )
    }

    private func hoverChanged(_ item: ClipItem, inside: Bool, cardFrame: CGRect) {
        previewWork?.cancel()
        if inside {
            guard !dragOutActive, model.draggingItemID == nil,
                  NSEvent.pressedMouseButtons == 0,
                  !ImageHDPreviewWindow.shared.isVisible else { return }
            let mods = NSEvent.modifierFlags
            let isMultiSelecting = !model.multiSelectedIDs.isEmpty
                || mods.contains(.command)
                || mods.contains(.shift)
            guard let delay = HoverPreviewTiming.revealDelay(
                isPreviewVisible: previewPanel.isVisible,
                isMultiSelecting: isMultiSelecting,
                isScrollingOrCoolingDown: model.stripScroller.isScrollingOrCoolingDown()
            ) else { return }
            // Tier-2 hover preview only uses lightweight 720px cache (never decodes full HD on hover).
            if item.kind == .image, let url = item.imageURL {
                Thumbnails.prewarm(urls: [url], maxPixel: Thumbnails.previewPixelSize)
            }
            let work = DispatchWorkItem { [weak self] in self?.showPreview(item, cardFrame: cardFrame) }
            previewWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        } else if previewItemID == item.id {
            let work = DispatchWorkItem { [weak self] in self?.hidePreview(animated: true) }
            previewWork = work
            // 220ms grace lets the pointer cross the 18pt inter-card gap without resetting to initial delay.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.22, execute: work)
        }
    }

    private func showPreview(_ item: ClipItem, cardFrame: CGRect) {
        guard isOpen, !closing, !dragOutActive, model.draggingItemID == nil,
              NSEvent.pressedMouseButtons == 0,
              !ImageHDPreviewWindow.shared.isVisible,
              !model.stripScroller.isScrollingOrCoolingDown() else { return }
        previewGeneration += 1
        previewItemID = item.id
        let view = AnyView(PreviewView(item: item, model: model, revealed: model.revealedID == item.id).id(item.id))
        let host: NSHostingView<AnyView>
        if let existing = previewHost {
            existing.rootView = view
            host = existing
        } else {
            let created = NSHostingView(rootView: view)
            previewHost = created
            previewPanel.contentView = created
            host = created
        }
        let size = host.fittingSize
        host.frame = NSRect(origin: .zero, size: size)
        let rawMidX = cardFrame.width > 0 ? panel.frame.minX + hosting.frame.minX + cardFrame.midX : NSEvent.mouseLocation.x
        let cardMidX = min(max(rawMidX, panel.frame.minX), panel.frame.maxX)
        let anchor = CGPoint(x: cardMidX, y: model.layout == .top ? panel.frame.minY : NSEvent.mouseLocation.y)
        // The display the hovered card is on, never blindly the first one.
        let vis = HoverPreviewGeometry.visibleFrame(for: anchor, panelFrame: panel.frame,
                                                    screens: NSScreen.screens.map { ($0.frame, $0.visibleFrame) })
            ?? NSScreen.main?.visibleFrame ?? panel.frame
        let frame: CGRect
        if model.layout == .top {
            // Floating cleanly below the hovered card, under the tray.
            frame = HoverPreviewGeometry.topFrame(size: size, cardMidX: cardMidX, trayMinY: panel.frame.minY, visibleFrame: vis)
        } else {
            frame = HoverPreviewGeometry.sideFrame(size: size, panelFrame: panel.frame, leftSide: model.side == .left,
                                                   pointerY: NSEvent.mouseLocation.y, visibleFrame: vis)
        }
        if frame.size != size { host.frame = NSRect(origin: .zero, size: frame.size) }
        let wasVisible = previewPanel.isVisible && previewPanel.alphaValue > 0.05
        previewPanel.setFrame(frame, display: false)
        if !wasVisible {
            previewPanel.alphaValue = 0
            previewPanel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.09
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                previewPanel.animator().alphaValue = 1
            }
        } else {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.06
                previewPanel.animator().alphaValue = 1
            }
        }
    }

    private func hidePreview(animated: Bool = false) {
        previewWork?.cancel()
        previewWork = nil
        previewItemID = nil
        previewGeneration += 1
        let gen = previewGeneration
        guard previewPanel.isVisible else { return }
        if !animated {
            previewPanel.alphaValue = 0
            previewPanel.orderOut(nil)
            return
        }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.085
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            previewPanel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.previewGeneration == gen else { return }
                self.previewPanel.orderOut(nil)
            }
        })
    }
}

/// Where the hover preview goes: always fully inside the hovered card's
/// screen, `visibleFrame.insetBy(dx: 12, dy: 12)`, on any display.
enum HoverPreviewGeometry {
    static let inset: CGFloat = 12

    /// The visible frame of the screen holding `point`, else the one that
    /// overlaps `panelFrame` the most.
    static func visibleFrame(for point: CGPoint, panelFrame: CGRect, screens: [(frame: CGRect, visible: CGRect)]) -> CGRect? {
        if let hit = screens.first(where: { $0.frame.contains(point) }) { return hit.visible }
        let best = screens.max { a, b in
            let ia = a.frame.intersection(panelFrame), ib = b.frame.intersection(panelFrame)
            return (ia.isNull ? 0 : ia.width * ia.height) < (ib.isNull ? 0 : ib.width * ib.height)
        }
        guard let best, !best.frame.intersection(panelFrame).isNull else { return screens.first?.visible }
        return best.visible
    }

    /// Fits `frame` inside the inset visible frame, shrinking it only when
    /// it is larger than the screen itself.
    static func clamp(_ frame: CGRect, into visibleFrame: CGRect) -> CGRect {
        let bounds = visibleFrame.insetBy(dx: inset, dy: inset)
        let w = min(frame.width, max(0, bounds.width)), h = min(frame.height, max(0, bounds.height))
        let x = min(max(frame.minX, bounds.minX), bounds.maxX - w)
        let y = min(max(frame.minY, bounds.minY), bounds.maxY - h)
        return CGRect(x: x.rounded(), y: y.rounded(), width: w, height: h)
    }

    /// Top tray: centred under the hovered card, 10 pt below the tray.
    static func topFrame(size: CGSize, cardMidX: CGFloat, trayMinY: CGFloat, visibleFrame: CGRect) -> CGRect {
        clamp(CGRect(x: cardMidX - size.width / 2, y: trayMinY - 10 - size.height, width: size.width, height: size.height),
              into: visibleFrame)
    }

    /// Side drawer: beside the drawer, level with the pointer.
    static func sideFrame(size: CGSize, panelFrame: CGRect, leftSide: Bool, pointerY: CGFloat, visibleFrame: CGRect) -> CGRect {
        let x = leftSide ? panelFrame.maxX + 12 : panelFrame.minX - 12 - size.width
        return clamp(CGRect(x: x, y: pointerY - size.height / 2, width: size.width, height: size.height), into: visibleFrame)
    }
}

/// Small, non-intrusive notes that slide in by the active edge.
@MainActor
final class ToastController {
    private let panel = FloatingPanel()
    private var hideWork: DispatchWorkItem?
    var side: () -> EdgeSide = { .left }

    func applyScreenCaptureProtection(_ hide: Bool) {
        panel.sharingType = ScreenCaptureProtection.sharingType(hide: hide)
    }
    /// Top-centre mode: the notch / island the toast drops down from.
    var topAnchor: () -> CGRect? = { nil }

    func show(symbol: String, title: String, detail: String?, duration: TimeInterval = 3.2) {
        let host = NSHostingView(rootView: ToastView(symbol: symbol, title: title, detail: detail))
        let size = host.fittingSize
        host.frame = NSRect(origin: .zero, size: size)
        panel.contentView = host
        if let a = topAnchor() {
            let screen = NSScreen.screens.first { $0.frame.contains(CGPoint(x: a.midX, y: a.midY)) } ?? NSScreen.main
            let vis = screen?.visibleFrame ?? .zero
            let x = (a.midX - size.width / 2).rounded()
            let finalY = vis.maxY - 10 - size.height + ToastView.shadowTopInset
            panel.setFrame(NSRect(x: x, y: finalY + 14, width: size.width, height: size.height), display: true)
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.22
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().setFrame(NSRect(x: x, y: finalY, width: size.width, height: size.height), display: true)
                panel.animator().alphaValue = 1
            }
            scheduleHide(after: duration)
            return
        }
        let p = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(p, $0.frame, false) } ?? NSScreen.main
        let vis = screen?.visibleFrame ?? .zero
        let left = side() == .left
        let y = vis.midY + vis.height * 0.18
        let finalX = left ? vis.minX + 18 - ToastView.shadowHorizontalInset
                          : vis.maxX - 18 - size.width + ToastView.shadowHorizontalInset
        let startX = left ? vis.minX - size.width : vis.maxX
        panel.setFrame(NSRect(x: startX, y: y, width: size.width, height: size.height), display: true)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.24
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().setFrame(NSRect(x: finalX, y: y, width: size.width, height: size.height), display: true)
            panel.animator().alphaValue = 1
        }
        scheduleHide(after: duration)
    }

    private func scheduleHide(after duration: TimeInterval) {
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.25
                self.panel.animator().alphaValue = 0
            }, completionHandler: { [weak self] in
                MainActor.assumeIsolated { self?.panel.orderOut(nil) }
            })
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }
}
