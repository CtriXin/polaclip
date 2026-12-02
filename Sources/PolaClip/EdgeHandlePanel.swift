import AppKit
import Combine
import QuartzCore

/// Draws one handle: the near-invisible daily bar with its breathing
/// viewfinder dot, the vermilion adjustment band with end ticks and hit-zone
/// outline, and the zipper rail while pulling.
final class EdgeHandleView: NSView {
    var zone: EdgeZone? { didSet { needsDisplay = true } }
    /// Settings → Edge Trigger open, or a slider being dragged.
    var adjusting = false { didSet { needsDisplay = true } }
    var armed = false { didSet { needsDisplay = true } }
    /// 0…1, damped, while pulling.
    var progress: Double = 0 { didSet { needsDisplay = true } }
    /// Where the pull started, in the view's coordinates.
    var armY: CGFloat?
    var pullDistance: CGFloat = 56
    var breathing = false { didSet { needsDisplay = true } }
    var breathPhase: CGFloat = 0 { didSet { if breathing { needsDisplay = true } } }
    /// 0…1 while the 0.8 s absorb pulse runs (a capture slipping into the
    /// bar like film into a pocket); nil otherwise.
    var absorb: CGFloat? { didSet { needsDisplay = true } }
    /// 贴边悬停: 0.08…1 light trail while the pointer rests on the handle.
    var dwellProgress: Double = 0 { didSet { if dwellProgress != oldValue { needsDisplay = true } } }

    static let warmGlow = NSColor(calibratedRed: 1.0, green: 0.76, blue: 0.42, alpha: 1)

    override var isFlipped: Bool { false }
    override var isOpaque: Bool { false }

    /// The live adjust-mode / light-trail colour, synced with the active AccentTheme.
    static var adjustAccent: NSColor { Paper.accentNS }

    override func draw(_ dirtyRect: NSRect) {
        guard let zone, let window else { return }
        let wf = window.frame
        // Convert the zone's global rects into this view.
        func local(_ r: CGRect) -> CGRect { r.offsetBy(dx: -wf.minX, dy: -wf.minY) }
        let visual = local(zone.visualRect)
        let hit = local(zone.hitRect).intersection(bounds)
        let isLeft = zone.side == .left
        let ctx = NSGraphicsContext.current?.cgContext

        if adjusting {
            // 10 pt translucent vermilion band, glowing.
            let band = CGRect(x: isLeft ? bounds.minX : bounds.maxX - 10, y: visual.minY, width: 10, height: visual.height)
            ctx?.saveGState()
            ctx?.setShadow(offset: .zero, blur: 14, color: Self.adjustAccent.withAlphaComponent(0.9).cgColor)
            Self.adjustAccent.withAlphaComponent(0.42).setFill()
            NSBezierPath(roundedRect: band, xRadius: 5, yRadius: 5).fill()
            ctx?.restoreGState()
            Self.adjustAccent.withAlphaComponent(0.85).setFill()
            NSBezierPath(roundedRect: band.insetBy(dx: 3.5, dy: 2), xRadius: 1.5, yRadius: 1.5).fill()

            // End ticks.
            Self.adjustAccent.setStroke()
            for y in [visual.minY, visual.maxY] {
                let tick = NSBezierPath()
                tick.lineWidth = 2
                tick.lineCapStyle = .round
                let x0 = isLeft ? bounds.minX + 1 : bounds.maxX - 1
                let x1 = isLeft ? bounds.minX + 22 : bounds.maxX - 22
                tick.move(to: NSPoint(x: x0, y: y))
                tick.line(to: NSPoint(x: x1, y: y))
                tick.stroke()
            }
            // Small mid tick: where the breathing dot sits.
            let mid = NSBezierPath()
            mid.lineWidth = 1
            mid.move(to: NSPoint(x: isLeft ? bounds.minX + 10 : bounds.maxX - 10, y: visual.midY))
            mid.line(to: NSPoint(x: isLeft ? bounds.minX + 16 : bounds.maxX - 16, y: visual.midY))
            mid.stroke()

            // Hit-zone outline.
            let outline = NSBezierPath(rect: hit.insetBy(dx: 0.5, dy: 0.5))
            outline.lineWidth = 1
            outline.setLineDash([3, 3], count: 2, phase: 0)
            Self.adjustAccent.withAlphaComponent(0.55).setStroke()
            outline.stroke()
        } else {
            // Daily: 8% bar, nearly invisible; a touch brighter when armed.
            let alpha: CGFloat = armed || progress > 0 || dwellProgress > 0 ? 0.22 : 0.08
            NSColor.labelColor.withAlphaComponent(alpha).setFill()
            NSBezierPath(roundedRect: visual.insetBy(dx: visual.width > 4 ? 1 : 0, dy: 0),
                         xRadius: visual.width / 2, yRadius: visual.width / 2).fill()
        }

        // 贴边悬停 light trail: grows from the handle's middle out to both
        // ends over the dwell, lit from the very first tick.
        if dwellProgress > 0, !adjusting {
            let k = CGFloat(min(1, dwellProgress))
            let h = max(6, visual.height * k)
            let w = max(3, visual.width)
            let x = isLeft ? visual.minX : visual.maxX - w
            let trail = CGRect(x: x, y: visual.midY - h / 2, width: w, height: h)
            ctx?.saveGState()
            ctx?.setShadow(offset: .zero, blur: 6 + 8 * k, color: Self.adjustAccent.withAlphaComponent(0.9).cgColor)
            Self.adjustAccent.withAlphaComponent(0.45 + 0.5 * k).setFill()
            NSBezierPath(roundedRect: trail, xRadius: w / 2, yRadius: w / 2).fill()
            ctx?.restoreGState()
        }

        // Absorb pulse: a warm sliver of light drifts in from the screen
        // toward the edge and melts into the bar, which glows briefly.
        if let a = absorb, !adjusting {
            let t = min(max(a, 0), 1)
            let ease = t < 0.5 ? 2 * t * t : 1 - pow(-2 * t + 2, 2) / 2
            let glow = sin(.pi * t)
            let drift = (1 - ease) * 22
            let x = isLeft ? visual.minX + drift : visual.maxX - drift - 4
            let sliver = CGRect(x: x, y: visual.minY + visual.height * 0.1, width: 4, height: visual.height * 0.8)
            ctx?.saveGState()
            ctx?.setShadow(offset: .zero, blur: 10 + 8 * glow, color: Self.warmGlow.withAlphaComponent(0.9 * glow).cgColor)
            Self.warmGlow.withAlphaComponent(0.65 * glow).setFill()
            NSBezierPath(roundedRect: sliver, xRadius: 2, yRadius: 2).fill()
            Self.warmGlow.withAlphaComponent(0.55 * glow * ease).setFill()
            NSBezierPath(roundedRect: visual, xRadius: visual.width / 2, yRadius: visual.width / 2).fill()
            ctx?.restoreGState()
        }

        // The 3 pt viewfinder dot, breathing while unread remote clips wait.
        let pulse = breathing ? 0.5 + 0.5 * sin(breathPhase) : 0
        let dotSize: CGFloat = 3 + 2 * pulse
        let dotX = isLeft ? visual.midX : visual.midX
        let dot = CGRect(x: dotX - dotSize / 2, y: visual.midY - dotSize / 2, width: dotSize, height: dotSize)
        if breathing {
            ctx?.saveGState()
            ctx?.setShadow(offset: .zero, blur: 6 + 6 * pulse, color: Self.adjustAccent.withAlphaComponent(0.9).cgColor)
            Self.adjustAccent.withAlphaComponent(0.55 + 0.45 * pulse).setFill()
            NSBezierPath(ovalIn: dot).fill()
            ctx?.restoreGState()
        } else {
            NSColor.labelColor.withAlphaComponent(adjusting ? 0.9 : 0.28).setFill()
            NSBezierPath(ovalIn: dot).fill()
        }

        // The zipper rail: a track the length of the pull distance from the
        // arm point down, filled to the damped progress, with a pull tab.
        if let armY, armed || progress > 0 {
            let x = isLeft ? bounds.minX + 2 : bounds.maxX - 6
            let track = CGRect(x: x, y: armY - pullDistance, width: 4, height: pullDistance)
            NSColor.labelColor.withAlphaComponent(0.12).setFill()
            NSBezierPath(roundedRect: track, xRadius: 2, yRadius: 2).fill()
            let fillH = pullDistance * CGFloat(progress)
            let fill = CGRect(x: x, y: armY - fillH, width: 4, height: fillH)
            ctx?.saveGState()
            ctx?.setShadow(offset: .zero, blur: 8, color: Self.adjustAccent.cgColor)
            Self.adjustAccent.withAlphaComponent(0.75 + 0.25 * CGFloat(progress)).setFill()
            NSBezierPath(roundedRect: fill, xRadius: 2, yRadius: 2).fill()
            ctx?.restoreGState()
            // Zipper teeth along the filled part.
            NSColor.white.withAlphaComponent(0.55).setFill()
            var ty = armY - 4
            while ty > armY - fillH + 2 {
                NSBezierPath(rect: CGRect(x: x + 1, y: ty, width: 2, height: 1)).fill()
                ty -= 4
            }
            // Pull tab.
            let tab = CGRect(x: x - 2, y: armY - fillH - 5, width: 8, height: 8)
            NSColor.white.setFill()
            NSBezierPath(roundedRect: tab, xRadius: 2.5, yRadius: 2.5).fill()
            Self.adjustAccent.setStroke()
            let tabPath = NSBezierPath(roundedRect: tab, xRadius: 2.5, yRadius: 2.5)
            tabPath.lineWidth = 1.2
            tabPath.stroke()
        }
    }
}

/// A click-through, all-Spaces strip along one screen edge holding the
/// handle view. It never takes mouse events, so whatever is underneath
/// stays clickable.
final class EdgeHandlePanel: NSPanel {
    static let stripWidth: CGFloat = 44
    let handleView = EdgeHandleView()

    init(zone: EdgeZone) {
        super.init(contentRect: Self.frame(for: zone), styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        level = DemoMode.level(NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1))
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        handleView.frame = NSRect(origin: .zero, size: frame.size)
        handleView.autoresizingMask = [.width, .height]
        contentView = handleView
        handleView.zone = zone
    }

    func update(zone: EdgeZone) {
        setFrame(Self.frame(for: zone), display: false)
        handleView.zone = zone
    }

    static func frame(for zone: EdgeZone) -> NSRect {
        let s = zone.screenFrame
        let x = zone.side == .left ? s.minX : s.maxX - stripWidth
        return NSRect(x: x, y: s.minY, width: stripWidth, height: s.height)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Watches the pointer, runs the zipper machine and drives the handle panels.
@MainActor
final class EdgeTriggerController {
    var onTrigger: ((EdgeZone, CGFloat) -> Void)?
    var onDragPeek: ((EdgeZone, CGFloat) -> Void)?
    /// While the drawer is open, the gesture rests.
    var isSuspended: () -> Bool = { false }
    /// Fired for every state change; the onboarding practice pad listens.
    var onStateChange: ((EdgeZipperTrigger.State, Double) -> Void)?
    /// Top-centre mode: the zone and the x to centre the tray on. The Bool
    /// is true for the 0 ms external-drag catch.
    var onTopTrigger: ((TopZone, CGFloat, Bool) -> Void)?
    var onTopStateChange: ((TopCenterTrigger.State, Double) -> Void)?

    private let settings: PolaSettings
    private let trigger = EdgeZipperTrigger()
    private let topTrigger = TopCenterTrigger()
    private let hoverTrigger = EdgeHoverTrigger()
    private lazy var dragPasteboard = NSPasteboard(name: .drag)
    private var panels: [EdgeHandlePanel] = []
    private var topPanels: [TopHandlePanel] = []
    private var adjustTimer: Timer?
    private var monitors: [Any] = []
    private var tickTimer: Timer?
    private var pollTimer: Timer?
    private var breathTimer: Timer?
    private var absorbTimer: Timer?
    private var themeCancellable: AnyCancellable?
    private var dragPBCountAtPress: Int?
    private var lastDragPeek: TimeInterval = 0
    private var buttonsWereDown = false

    private(set) var adjusting = false
    private var adjustingSources: Set<String> = []
    var breathing = false { didSet { if breathing != oldValue { updateBreathing() } } }

    init(settings: PolaSettings) {
        self.settings = settings
        self.themeCancellable = settings.$accentTheme
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.refreshAppearance()
            }
    }

    /// Repaints live edge / top handle panels immediately (e.g. after AccentTheme changes).
    func refreshAppearance() {
        for p in panels { p.handleView.needsDisplay = true }
        for p in topPanels { p.handleView.needsDisplay = true }
    }

    var zones: [EdgeZone] { trigger.zones }
    var topZones: [TopZone] { topTrigger.zones }
    var isTopMode: Bool { settings.placement == .top }
    /// 贴边悬停: the side handles open on a plain dwell instead of the zipper.
    var isSideHover: Bool { !isTopMode && settings.sideTriggerBehavior == .hover }

    func start() {
        rebuild()
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.rebuild() }
        }
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let g = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] e in
            MainActor.assumeIsolated { self?.handle(e) }
        }) { monitors.append(g) }
        if let l = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] e in
            MainActor.assumeIsolated { self?.handle(e) }
            return e
        }) { monitors.append(l) }
        // A 60 fps tracker: still-pointer dwells and the light trail advance
        // every frame, and it catches drags from other apps (system drag
        // sessions do not reach event monitors) and button state.
        let poll = Timer(timeInterval: HoverDwell.trackerInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        RunLoop.main.add(poll, forMode: .common)
        pollTimer = poll
    }

    /// Recomputes zones and panels from the current screens and settings.
    func rebuild() {
        let screens = NSScreen.screens.map(\.frame)
        let live = settings.edgeEnabled || adjusting
        let zones = live && !isTopMode ? EdgeGeometry.zones(screens: screens, config: settings.edgeConfig) : []
        rebuildTop(active: live && isTopMode)
        trigger.zones = zones
        trigger.pullDistance = CGFloat(settings.pullDistance)
        hoverTrigger.zones = isSideHover ? zones : []
        hoverTrigger.dwell = settings.hoverDwellDelay
        while panels.count > zones.count { panels.removeLast().orderOut(nil) }
        for (i, zone) in zones.enumerated() {
            if i < panels.count {
                panels[i].update(zone: zone)
            } else {
                panels.append(EdgeHandlePanel(zone: zone))
            }
            panels[i].handleView.pullDistance = CGFloat(settings.pullDistance)
            panels[i].handleView.adjusting = adjusting
            panels[i].handleView.breathing = breathing
            panels[i].orderFrontRegardless()
        }
        resetVisuals()
    }

    private func rebuildTop(active: Bool) {
        let cfg = settings.topConfig
        let zones = active ? TopGeometry.zones(screens: NSScreen.screens.map(\.frame),
                                               menuBarHeights: NSScreen.screens.map(Self.menuBarHeight),
                                               config: cfg) : []
        topTrigger.zones = zones
        topTrigger.dwell = cfg.dwell
        topTrigger.glide = cfg.glide
        while topPanels.count > zones.count { topPanels.removeLast().orderOut(nil) }
        let screens = NSScreen.screens
        for (i, zone) in zones.enumerated() {
            // Per screen: the notch U on a notched MacBook, the bar on an
            // external display (or the explicit override).
            let screen = i < screens.count ? screens[i] : nil
            let glow = screen.map { TopGlowGeometry.resolve(style: settings.topGlowStyle, screen: $0, zoneMidX: zone.midX,
                                                             tuning: settings.glowTuning) }
            let safeTop = screen?.safeAreaInsets.top ?? 0
            if i < topPanels.count {
                topPanels[i].update(zone: zone, glow: glow, safeAreaTop: safeTop)
            } else {
                topPanels.append(TopHandlePanel(zone: zone, glow: glow, safeAreaTop: safeTop))
            }
            topPanels[i].handleView.adjusting = adjusting
            topPanels[i].handleView.progress = 0
            topPanels[i].orderFrontRegardless()
        }
        adjustTimer?.invalidate()
        adjustTimer = nil
        if adjusting && !zones.isEmpty {
            let t = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    let phase = CGFloat(ProcessInfo.processInfo.systemUptime.truncatingRemainder(dividingBy: 1.6) / 1.6) * 2 * .pi
                    for p in self?.topPanels ?? [] { p.handleView.phase = phase }
                }
            }
            RunLoop.main.add(t, forMode: .common)
            adjustTimer = t
        }
    }

    /// The menu bar strip of a screen; notched screens report it as the top inset.
    static func menuBarHeight(_ screen: NSScreen) -> CGFloat {
        let h = screen.frame.maxY - screen.visibleFrame.maxY
        if h > 0 { return h }
        return max(screen.safeAreaInsets.top, TopGeometry.fallbackMenuBarHeight)
    }

    /// Adjustment mode: shows the real handle in vermilion. Several sources
    /// (the tab being open, a slider being dragged) can hold it on.
    func setAdjusting(_ on: Bool, source: String) {
        if on { adjustingSources.insert(source) } else { adjustingSources.remove(source) }
        let now = !adjustingSources.isEmpty
        guard now != adjusting else { return }
        adjusting = now
        rebuild()
    }

    private func handle(_ event: NSEvent) {
        if !topTrigger.zones.isEmpty {
            handleTop(event)
            return
        }
        guard !isSuspended(), !trigger.zones.isEmpty else { return }
        let buttons = event.type != .mouseMoved || NSEvent.pressedMouseButtons != 0
        if isSideHover {
            applyHover(hoverTrigger.handle(point: NSEvent.mouseLocation, time: event.timestamp, buttonsDown: buttons))
            return
        }
        feed(point: NSEvent.mouseLocation, time: event.timestamp, buttons: buttons)
    }

    // MARK: Top-centre mode

    private func handleTop(_ event: NSEvent) {
        let p = NSEvent.mouseLocation
        if event.type != .mouseMoved {
            // Menu bar clicks silence the zone even while the tray is open.
            applyTop(topTrigger.mouseDown(at: p, time: event.timestamp))
            return
        }
        guard !isSuspended() else { return }
        applyTop(topTrigger.handle(point: p, time: event.timestamp, buttonsDown: NSEvent.pressedMouseButtons != 0))
    }

    private func applyTop(_ events: [TopCenterTrigger.Event]) {
        guard !events.isEmpty else { return }
        for e in events {
            switch e {
            case .dwellBegan, .progress:
                if let z = topTrigger.activeZone, z < topPanels.count {
                    for (i, p) in topPanels.enumerated() { p.handleView.progress = i == z ? topTrigger.progress : 0 }
                }
            case .triggered(let zone, let x):
                for p in topPanels { p.handleView.progress = 0 }
                feedback()
                onTopTrigger?(topTrigger.zones[zone], x, false)
            case .suppressed, .reset:
                for p in topPanels { p.handleView.progress = 0 }
            }
        }
        onTopStateChange?(topTrigger.state, topTrigger.progress)
    }

    // MARK: Side hover mode

    private func applyHover(_ events: [EdgeHoverTrigger.Event]) {
        guard !events.isEmpty else { return }
        for e in events {
            switch e {
            case .dwellBegan, .progress:
                let z = hoverTrigger.activeZone
                for (i, p) in panels.enumerated() { p.handleView.dwellProgress = i == z ? hoverTrigger.progress : 0 }
            case .triggered(let zone, let anchorY):
                for p in panels { p.handleView.dwellProgress = 0 }
                feedback()
                onTrigger?(hoverTrigger.zones[zone], anchorY)
            case .cancelled:
                for p in panels { p.handleView.dwellProgress = 0 }
            }
        }
    }

    private func pollHover(pressed: Bool, now: TimeInterval) {
        guard !isSuspended() else { return }
        let p = NSEvent.mouseLocation
        if hoverTrigger.state == .dwelling || hoverTrigger.zones.contains(where: { $0.contains(p) }) {
            applyHover(hoverTrigger.handle(point: p, time: now, buttonsDown: pressed))
            applyHover(hoverTrigger.tick(time: now))
        }
    }

    private func feed(point: CGPoint, time: TimeInterval, buttons: Bool) {
        let events = trigger.handle(point: point, time: time, buttonsDown: buttons)
        apply(events)
    }

    private func apply(_ events: [EdgeZipperTrigger.Event]) {
        guard !events.isEmpty else { return }
        for e in events {
            switch e {
            case .armed(let zone):
                showArmed(zone: zone)
                startTicking()
            case .pullingBegan, .progress:
                updateProgress()
            case .triggered(let zone, let anchorY):
                stopTicking()
                feedback()
                let z = trigger.zones[zone]
                resetVisuals()
                onTrigger?(z, anchorY)
            case .cancelled, .reset:
                stopTicking()
                resetVisuals()
            }
        }
        onStateChange?(trigger.state, trigger.progress)
    }

    /// Lets a pull that hit the distance early, or a still pointer's dwell, complete.
    private func startTicking() {
        guard tickTimer == nil else { return }
        let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.apply(self.trigger.tick(time: ProcessInfo.processInfo.systemUptime))
            }
        }
        RunLoop.main.add(t, forMode: .common)
        tickTimer = t
    }

    private func stopTicking() {
        tickTimer?.invalidate()
        tickTimer = nil
    }

    private var lastIdlePollPoint: CGPoint = .zero

    private func poll() {
        // When the drawer/tray is open (`isSuspended()`), skip all 60Hz pasteboard XPC
        // and pointer polling so internal card drags and animations stay 100% uncontended.
        if isSuspended() {
            buttonsWereDown = false
            dragPBCountAtPress = nil
            return
        }
        let pressed = NSEvent.pressedMouseButtons != 0
        let dragPB: NSPasteboard? = (pressed || buttonsWereDown) ? dragPasteboard : nil
        if pressed && !buttonsWereDown { dragPBCountAtPress = dragPB?.changeCount }
        if !pressed { dragPBCountAtPress = nil }
        buttonsWereDown = pressed

        if !topTrigger.zones.isEmpty {
            pollTop(pressed: pressed, dragPB: dragPB)
            return
        }

        if isSideHover {
            if pressed || hoverTrigger.state == .dwelling {
                pollHover(pressed: pressed, now: ProcessInfo.processInfo.systemUptime)
            } else {
                let p = NSEvent.mouseLocation
                if p != lastIdlePollPoint {
                    lastIdlePollPoint = p
                    pollHover(pressed: false, now: ProcessInfo.processInfo.systemUptime)
                }
            }
        } else if trigger.state == .idle, !pressed, !isSuspended(), !trigger.zones.isEmpty {
            let p = NSEvent.mouseLocation
            if p != lastIdlePollPoint {
                lastIdlePollPoint = p
                if trigger.zones.contains(where: { $0.contains(p) }) {
                    feed(point: p, time: ProcessInfo.processInfo.systemUptime, buttons: false)
                }
            }
        }

        // External drag exception: an image or file dragged from another app
        // near a handle peeks the drawer open to catch the drop.
        guard pressed, let dragPB, let start = dragPBCountAtPress, dragPB.changeCount != start, !isSuspended() else { return }
        let types = dragPB.types ?? []
        guard types.contains(.fileURL) || types.contains(.png) || types.contains(.tiff) || types.contains(.string) else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastDragPeek > 1.0, let hit = trigger.externalDragTarget(point: NSEvent.mouseLocation) else { return }
        lastDragPeek = now
        onDragPeek?(trigger.zones[hit.zone], hit.y)
    }

    private func pollTop(pressed: Bool, dragPB: NSPasteboard?) {
        guard !isSuspended() else { return }
        if !pressed {
            let p = NSEvent.mouseLocation
            if topTrigger.state == .dwelling {
                let now = ProcessInfo.processInfo.systemUptime
                applyTop(topTrigger.handle(point: p, time: now, buttonsDown: false))
                applyTop(topTrigger.tick(time: now))
            } else if topTrigger.state == .suppressed {
                applyTop(topTrigger.handle(point: p, time: ProcessInfo.processInfo.systemUptime, buttonsDown: false))
            } else if p != lastIdlePollPoint {
                lastIdlePollPoint = p
                if topTrigger.zones.contains(where: { $0.contains(p) }) {
                    applyTop(topTrigger.handle(point: p, time: ProcessInfo.processInfo.systemUptime, buttonsDown: false))
                }
            }
            return
        }
        // External drag exception: a file or image dragged into the zone opens
        // the tray in 0 ms to catch the drop.
        guard let dragPB, let start = dragPBCountAtPress, dragPB.changeCount != start else { return }
        let types = dragPB.types ?? []
        guard types.contains(.fileURL) || types.contains(.png) || types.contains(.tiff) || types.contains(.string) else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastDragPeek > 1.0, let hit = topTrigger.externalDragTarget(point: NSEvent.mouseLocation) else { return }
        lastDragPeek = now
        onTopTrigger?(topTrigger.zones[hit.zone], hit.x, true)
    }

    private func showArmed(zone: Int) {
        for (i, p) in panels.enumerated() {
            p.handleView.armed = i == zone
            if i == zone, let arm = trigger.armPoint {
                p.handleView.armY = arm.y - p.frame.minY
            }
        }
    }

    private func updateProgress() {
        guard let zone = trigger.activeZone, zone < panels.count else { return }
        panels[zone].handleView.progress = trigger.progress
    }

    private func resetVisuals() {
        for p in panels {
            p.handleView.armed = false
            p.handleView.progress = 0
            p.handleView.dwellProgress = 0
            p.handleView.armY = nil
        }
    }

    /// The drawer closed: the gesture may start again.
    func resetGesture() {
        trigger.reset()
        hoverTrigger.reset()
        topTrigger.reset()
        for p in topPanels { p.handleView.progress = 0 }
        resetVisuals()
    }

    /// The notch, or the top-centre island, of the screen under the pointer:
    /// where top-mode capsules and toasts dock.
    var topAnchor: CGRect? {
        guard isTopMode else { return nil }
        let p = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(p, $0.frame, false) }) ?? NSScreen.main else { return nil }
        return NotchShutterOverlay.anchor(for: screen).rect
    }

    private func feedback() {
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
    }

    /// The zone the user is most likely looking at: the one on the screen
    /// under the pointer, else the first.
    var activeZoneIndex: Int? {
        let zs = trigger.zones
        guard !zs.isEmpty else { return nil }
        let p = NSEvent.mouseLocation
        return zs.firstIndex { $0.screenFrame.contains(p) } ?? 0
    }

    /// Where the discreet capsule docks.
    var activeAnchor: (side: EdgeSide, rect: CGRect, screen: CGRect)? {
        guard let i = activeZoneIndex else { return nil }
        let z = trigger.zones[i]
        return (z.side, z.visualRect, z.screenFrame)
    }

    /// DESIGN_SPEC §5: a 0.8 s warm pulse flowing into the active bar.
    /// Never opens anything.
    func absorbPulse(duration: TimeInterval = DiscreetFeedback.absorbPulseDuration) {
        guard let i = activeZoneIndex, i < panels.count else { return }
        let view = panels[i].handleView
        absorbTimer?.invalidate()
        for p in panels where p.handleView !== view { p.handleView.absorb = nil }
        let start = ProcessInfo.processInfo.systemUptime
        view.absorb = 0
        let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self, weak view] timer in
            MainActor.assumeIsolated {
                let k = (ProcessInfo.processInfo.systemUptime - start) / duration
                if k >= 1 {
                    view?.absorb = nil
                    timer.invalidate()
                    if self?.absorbTimer === timer { self?.absorbTimer = nil }
                } else {
                    view?.absorb = CGFloat(k)
                }
            }
        }
        RunLoop.main.add(t, forMode: .common)
        absorbTimer = t
    }

    private func updateBreathing() {
        for p in panels { p.handleView.breathing = breathing }
        breathTimer?.invalidate()
        breathTimer = nil
        guard breathing else { return }
        let t = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                // A slow 2.4 s breath.
                let phase = CGFloat(ProcessInfo.processInfo.systemUptime.truncatingRemainder(dividingBy: 2.4) / 2.4) * 2 * .pi
                for p in self.panels { p.handleView.breathPhase = phase }
            }
        }
        RunLoop.main.add(t, forMode: .common)
        breathTimer = t
    }
}
