import AppKit

/// The backdrop of the demo stage: the landing page's `.hero-stage` colour
/// (#EEF2F6) with a few soft tonal folds, and the MacBook's notch drawn in,
/// since a screen capture has no physical notch. It covers the whole
/// built-in display, above the real desktop, the menu bar and the installed
/// app's panels, and swallows every click so nothing underneath is touched.
@MainActor
final class DemoStage {
    static let backdropHex: UInt32 = 0xEEF2F6

    let screen: NSScreen
    private let panel: StagePanel

    init(screen: NSScreen) {
        self.screen = screen
        panel = StagePanel(frame: screen.frame)
        let view = StageView(frame: NSRect(origin: .zero, size: screen.frame.size))
        view.notch = Self.notchRect(for: screen).map { $0.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY) }
        panel.contentView = view
    }

    /// The built-in display, where the notch is.
    static func builtInScreen() -> NSScreen? {
        NSScreen.screens.first { screen in
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { return false }
            return CGDisplayIsBuiltin(id) != 0
        }
    }

    static func displayID(of screen: NSScreen) -> CGDirectDisplayID? {
        screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }

    /// The physical notch, AppKit global coordinates; nil on a flat screen.
    static func notchRect(for screen: NSScreen) -> CGRect? {
        NotchGeometry.notchRect(screenFrame: screen.frame, safeAreaTop: screen.safeAreaInsets.top,
                                leftAux: screen.auxiliaryTopLeftArea, rightAux: screen.auxiliaryTopRightArea)
    }

    func show() {
        panel.setFrame(screen.frame, display: true)
        panel.orderFrontRegardless()
    }

    func hide() { panel.orderOut(nil) }

    var windowNumber: Int { panel.windowNumber }
}

/// Borderless, never key, free to cover the menu bar.
private final class StagePanel: NSPanel {
    init(frame: NSRect) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = true
        backgroundColor = NSColor(srgbRed: 0xEE / 255.0, green: 0xF2 / 255.0, blue: 0xF6 / 255.0, alpha: 1)
        hasShadow = false
        level = DemoMode.stageLevel
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isMovable = false
        animationBehavior = .none
        sharingType = .readOnly
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    /// Stay exactly where put, over the menu bar too.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

private final class StageView: NSView {
    /// The notch in view coordinates.
    var notch: CGRect? { didSet { needsDisplay = true } }

    override var isOpaque: Bool { true }
    override var isFlipped: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let b = bounds
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
            CGColor(colorSpace: space, components: [CGFloat((hex >> 16) & 0xFF) / 255, CGFloat((hex >> 8) & 0xFF) / 255,
                                                    CGFloat(hex & 0xFF) / 255, a])!
        }
        ctx.setFillColor(rgb(DemoStage.backdropHex))
        ctx.fill(b)

        // A gentle light from the top, falling off toward the bottom.
        let wash = CGGradient(colorsSpace: space, colors: [rgb(0xF7F9FC, 0.9), rgb(0xEEF2F6, 0), rgb(0xE3E9F0, 0.85)] as CFArray,
                              locations: [0, 0.45, 1])!
        ctx.drawLinearGradient(wash, start: CGPoint(x: b.midX, y: b.maxY), end: CGPoint(x: b.midX, y: b.minY), options: [])

        // Tonal folds, like a sheet of soft paper: wide, low-contrast arcs
        // centred under the notch so both framings get them.
        let cx = notch?.midX ?? b.midX
        let top = b.maxY
        let folds: [(dx: CGFloat, dy: CGFloat, r: CGFloat, light: UInt32, dark: UInt32)] = [
            (-520, -1180, 1240, 0xF6F9FC, 0xDFE6EE),
            (640, -1420, 1380, 0xF4F7FB, 0xE2E8F0),
            (-80, -1900, 1660, 0xF8FAFD, 0xE6ECF3),
        ]
        for f in folds {
            let centre = CGPoint(x: cx + f.dx, y: top + f.dy)
            ctx.saveGState()
            ctx.addEllipse(in: CGRect(x: centre.x - f.r, y: centre.y - f.r, width: f.r * 2, height: f.r * 2))
            ctx.clip()
            // Lit along the rim, settling into the backdrop inside.
            let g = CGGradient(colorsSpace: space, colors: [rgb(f.dark, 0), rgb(f.dark, 0.0), rgb(f.light, 0.44)] as CFArray,
                               locations: [0, 0.78, 1])!
            ctx.drawRadialGradient(g, startCenter: centre, startRadius: 0, endCenter: centre, endRadius: f.r, options: [])
            ctx.restoreGState()
            // The fold's shadow just outside the rim.
            ctx.saveGState()
            ctx.addRect(b)
            ctx.addEllipse(in: CGRect(x: centre.x - f.r, y: centre.y - f.r, width: f.r * 2, height: f.r * 2))
            ctx.clip(using: .evenOdd)
            let s = CGGradient(colorsSpace: space, colors: [rgb(f.dark, 0.36), rgb(f.dark, 0)] as CFArray, locations: [0, 1])!
            ctx.drawRadialGradient(s, startCenter: centre, startRadius: f.r, endCenter: centre, endRadius: f.r + 150, options: [])
            ctx.restoreGState()
        }

        // The notch: matte black, flush with the bezel, concave ears on top.
        if let n = notch {
            let r: CGFloat = 9
            let ear: CGFloat = 5
            let path = CGMutablePath()
            path.move(to: CGPoint(x: n.minX - ear, y: n.maxY))
            path.addQuadCurve(to: CGPoint(x: n.minX, y: n.maxY - ear), control: CGPoint(x: n.minX, y: n.maxY))
            path.addLine(to: CGPoint(x: n.minX, y: n.minY + r))
            path.addQuadCurve(to: CGPoint(x: n.minX + r, y: n.minY), control: CGPoint(x: n.minX, y: n.minY))
            path.addLine(to: CGPoint(x: n.maxX - r, y: n.minY))
            path.addQuadCurve(to: CGPoint(x: n.maxX, y: n.minY + r), control: CGPoint(x: n.maxX, y: n.minY))
            path.addLine(to: CGPoint(x: n.maxX, y: n.maxY - ear))
            path.addQuadCurve(to: CGPoint(x: n.maxX + ear, y: n.maxY), control: CGPoint(x: n.maxX, y: n.maxY))
            path.closeSubpath()
            ctx.addPath(path)
            ctx.setFillColor(CGColor(gray: 0, alpha: 1))
            ctx.fillPath()
        }
    }
}
