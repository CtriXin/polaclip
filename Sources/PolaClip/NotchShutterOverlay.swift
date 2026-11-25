import AppKit
import QuartzCore

// MARK: - Geometry (pure, tested)

/// Where the shutter animation anchors: the MacBook's physical notch, or a
/// centred Dynamic Island capsule flush with the top of a notch-less screen.
enum NotchGeometry {
    static let islandSize = CGSize(width: 176, height: 28)
    /// How far the lip grows down and out on each side.
    static let lipDrop: CGFloat = 16
    static let lipSpread: CGFloat = 16

    /// The notch from `safeAreaInsets.top` and the two auxiliary top areas.
    /// Nil when the screen has no notch. The auxiliary areas are usually in
    /// global coordinates; screen-local ones are shifted onto the screen.
    static func notchRect(screenFrame sf: CGRect, safeAreaTop: CGFloat,
                          leftAux: CGRect?, rightAux: CGRect?) -> CGRect? {
        guard safeAreaTop > 0, var l = leftAux, var r = rightAux, !l.isEmpty, !r.isEmpty else { return nil }
        let isLocal = l.maxX < sf.minX - 1 || r.maxX > sf.maxX + 1 || (sf.minX != 0 && l.minX < sf.minX - 1)
        if isLocal {
            l = l.offsetBy(dx: sf.minX, dy: 0)
            r = r.offsetBy(dx: sf.minX, dy: 0)
        }
        let width = r.minX - l.maxX
        guard width > 20, width < sf.width / 2 else { return nil }
        return CGRect(x: l.maxX, y: sf.maxY - safeAreaTop, width: width, height: safeAreaTop)
    }

    /// The fallback capsule on screens without a notch.
    static func islandRect(screenFrame sf: CGRect) -> CGRect {
        CGRect(x: (sf.midX - islandSize.width / 2).rounded(), y: sf.maxY - islandSize.height,
               width: islandSize.width, height: islandSize.height)
    }

    static func anchor(screenFrame sf: CGRect, safeAreaTop: CGFloat,
                       leftAux: CGRect?, rightAux: CGRect?) -> (rect: CGRect, hasNotch: Bool) {
        if let n = notchRect(screenFrame: sf, safeAreaTop: safeAreaTop, leftAux: leftAux, rightAux: rightAux) {
            return (n, true)
        }
        return (islandRect(screenFrame: sf), false)
    }

    /// The black lip at `amount` (0…1): grown `lipDrop` down and
    /// `lipSpread` out on each side at 1, the top kept flush with the bezel.
    static func lip(anchor a: CGRect, amount: CGFloat) -> CGRect {
        let k = min(max(amount, 0), 1)
        return CGRect(x: a.minX - lipSpread * k, y: a.minY - lipDrop * k,
                      width: a.width + 2 * lipSpread * k, height: a.height + lipDrop * k)
    }
}

/// Which notch animation an event earns. Silent mode gets none.
enum NotchAnimationKind: Equatable {
    /// Local screenshot / copied image: red shutter flash + blank card sucked in.
    case shutter
    /// Remote arrival: a gentle breathing dot in the notch / top strip.
    case gentle
}

enum NotchFeedback {
    static let shutterDuration: TimeInterval = 1.1
    static let gentleDuration: TimeInterval = 1.4
    /// The 「收纸 / Print」 LED inside the notch under-lip: one crisp 160 ms
    /// pulse, 4 px, no glow ring, no repeat. Nothing ever blinks on the menu
    /// bar status item, so PolaClip never mimics the system's orange mic /
    /// green camera privacy indicators.
    static let printLEDPulseDuration: TimeInterval = 0.16
    static let printLEDDiameter: CGFloat = 4
    static let printLEDStart: TimeInterval = 0.10
    /// The status item never flashes.
    static let flashesStatusItem = false

    /// 0…1 brightness of the Print LED at `t`: a crisp on, a short ease-off,
    /// dark outside its single 160 ms window.
    static func printLEDLevel(at t: TimeInterval) -> CGFloat {
        let k = (t - printLEDStart) / printLEDPulseDuration
        guard k >= 0, k <= 1 else { return 0 }
        if k < 0.15 { return CGFloat(k / 0.15) }
        if k < 0.6 { return 1 }
        let off = (k - 0.6) / 0.4
        return CGFloat(1 - off * off)
    }
    static let vermilionHex: UInt32 = 0xFF5A36

    static func kind(for event: DiscreetEvent, mode: SyncFeedbackMode, drawerOpen: Bool) -> NotchAnimationKind? {
        guard mode != .silent else { return nil }
        switch event {
        case .localCapture: return .shutter
        case .remoteArrival, .otp: return drawerOpen ? nil : .gentle
        }
    }
}

extension NSColor {
    static let shutterVermilion = NSColor(srgbRed: 1.0, green: 0x5A / 255.0, blue: 0x36 / 255.0, alpha: 1)
    static let filmAmber = NSColor(srgbRed: 0.98, green: 0.72, blue: 0.22, alpha: 1)
    static let filmRed = NSColor(srgbRed: 0.92, green: 0.30, blue: 0.22, alpha: 1)
    static let filmBlue = NSColor(srgbRed: 0.20, green: 0.50, blue: 0.92, alpha: 1)
}

// MARK: - The overlay

/// Draws one frame of the lip, LED, stripes and the blank mini polaroid.
/// Never anything from the real screenshot.
final class NotchShutterView: NSView {
    var anchor: CGRect = .zero           // in view coordinates
    var hasNotch = false
    /// A floating island (not flush with the bezel): drawn as a capsule.
    var floating = false
    /// The contour that pulses vermilion with the Print LED (view coordinates).
    var glow: TopGlowGeometry?
    var kind: NotchAnimationKind = .shutter
    var t: TimeInterval = 0 { didSet { needsDisplay = true } }

    override var isFlipped: Bool { false }
    override var isOpaque: Bool { false }

    private static func smooth(_ x: Double) -> CGFloat {
        let k = min(max(x, 0), 1)
        return CGFloat(k * k * (3 - 2 * k))
    }
    private static func easeInOut(_ x: Double) -> CGFloat {
        let k = min(max(x, 0), 1)
        return CGFloat(k < 0.5 ? 4 * k * k * k : 1 - pow(-2 * k + 2, 3) / 2)
    }

    /// 0…1 lip amount over time.
    private var lipAmount: CGFloat {
        switch kind {
        case .shutter:
            if t < 0.22 { return Self.smooth(t / 0.22) }
            if t < 0.78 { return 1 }
            return 1 - Self.smooth((t - 0.78) / 0.32)
        case .gentle:
            if t < 0.25 { return 0.5 * Self.smooth(t / 0.25) }
            if t < 1.1 { return 0.5 }
            return 0.5 * (1 - Self.smooth((t - 1.1) / 0.3))
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let amount = lipAmount
        var lip = NotchGeometry.lip(anchor: anchor, amount: amount)
        var alpha: CGFloat = 1
        if !hasNotch {
            // No notch to grow out of: the island itself fades and swells in.
            alpha = min(1, amount * (kind == .gentle ? 4 : 2.2))
            let s = 0.72 + 0.28 * min(1, amount * 1.6)
            lip = CGRect(x: lip.midX - lip.width * s / 2, y: lip.maxY - lip.height * s, width: lip.width * s, height: lip.height * s)
        }
        guard alpha > 0.01, lip.height > 0.5 else { return }

        // The matte black lip, flush with the bezel, soft concave ears at the
        // top; a floating island is a plain capsule.
        let r = min(14, lip.height / 2)
        let ear: CGFloat = 6
        let path = CGMutablePath()
        if floating {
            path.addRoundedRect(in: lip, cornerWidth: lip.height / 2, cornerHeight: lip.height / 2)
        } else {
        path.move(to: CGPoint(x: lip.minX - ear, y: lip.maxY))
        path.addQuadCurve(to: CGPoint(x: lip.minX, y: lip.maxY - ear), control: CGPoint(x: lip.minX, y: lip.maxY))
        path.addLine(to: CGPoint(x: lip.minX, y: lip.minY + r))
        path.addQuadCurve(to: CGPoint(x: lip.minX + r, y: lip.minY), control: CGPoint(x: lip.minX, y: lip.minY))
        path.addLine(to: CGPoint(x: lip.maxX - r, y: lip.minY))
        path.addQuadCurve(to: CGPoint(x: lip.maxX, y: lip.minY + r), control: CGPoint(x: lip.maxX, y: lip.minY))
        path.addLine(to: CGPoint(x: lip.maxX, y: lip.maxY - ear))
        path.addQuadCurve(to: CGPoint(x: lip.maxX + ear, y: lip.maxY), control: CGPoint(x: lip.maxX, y: lip.maxY))
        path.closeSubpath()
        }
        ctx.saveGState()
        ctx.setAlpha(alpha)
        ctx.setShadow(offset: CGSize(width: 0, height: -2), blur: 8, color: NSColor.black.withAlphaComponent(0.35).cgColor)
        ctx.addPath(path)
        ctx.setFillColor(NSColor(white: 0.02, alpha: 1).cgColor)
        ctx.fillPath()
        ctx.restoreGState()
        // A whisper of a bottom highlight so it reads as a physical lip.
        ctx.saveGState()
        ctx.setAlpha(alpha * 0.5)
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.10).cgColor)
        ctx.setLineWidth(0.6)
        ctx.move(to: CGPoint(x: lip.minX + r, y: lip.minY + 0.5))
        ctx.addLine(to: CGPoint(x: lip.maxX - r, y: lip.minY + 0.5))
        ctx.strokePath()
        ctx.restoreGState()

        let stripY = lip.minY + min(8, lip.height / 2)
        switch kind {
        case .shutter: drawShutter(ctx, lip: lip, stripY: stripY, alpha: alpha)
        case .gentle: drawGentle(ctx, lip: lip, stripY: stripY, alpha: alpha)
        }

        // The whole contour pulses vermilion (~0.6 s bloom) around the notch /
        // island as it grows, or along the fixed bar.
        if let glow {
            let level = TopGlowPulse.level(at: t, kind: kind)
            let g = glow.shape == .bar ? glow : glow.with(rect: lip.union(glow.rect))
            TopGlowRenderer.drawPulse(ctx, g, level: level)
        }
    }

    private func drawShutter(_ ctx: CGContext, lip: CGRect, stripY: CGFloat, alpha: CGFloat) {
        // The 4 px vermilion Print / 收纸 LED inside the under-lip: one crisp
        // 160 ms pulse, no glow ring, no repeat.
        let led = NotchFeedback.printLEDLevel(at: t)
        if led > 0.01 {
            let d = NotchFeedback.printLEDDiameter
            let c = CGPoint(x: lip.minX + 14, y: stripY)
            ctx.saveGState()
            ctx.setAlpha(alpha * led)
            ctx.setFillColor(NSColor.shutterVermilion.cgColor)
            ctx.fillEllipse(in: CGRect(x: c.x - d / 2, y: c.y - d / 2, width: d, height: d))
            ctx.restoreGState()
        }

        // Polaroid three-colour micro-stripe on the right, a highlight sweeping it.
        if t > 0.12, t < 1.0 {
            let colors: [NSColor] = [.filmRed, .filmAmber, .filmBlue]
            let sweep = CGFloat((t - 0.12) / 0.5)
            for (i, color) in colors.enumerated() {
                let x = lip.maxX - 14 - CGFloat(2 - i) * 7 - 6
                let shimmer = max(0, 1 - abs(sweep * 3 - CGFloat(i)) * 0.8)
                ctx.saveGState()
                ctx.setAlpha(alpha)
                ctx.setShadow(offset: .zero, blur: 4 * shimmer, color: color.withAlphaComponent(shimmer).cgColor)
                ctx.setFillColor(color.withAlphaComponent(0.55 + 0.45 * shimmer).cgColor)
                ctx.fill(CGRect(x: x, y: stripY - 1.2, width: 6, height: 2.4))
                ctx.restoreGState()
            }
        }

        // The sanitized blank mini polaroid gliding up and shrinking into the slot.
        let k = (t - 0.2) / 0.55
        if k >= 0, k <= 1 {
            let e = Self.easeInOut(k)
            let start = CGPoint(x: lip.midX, y: lip.minY - 50)
            let end = CGPoint(x: lip.midX, y: lip.minY + 6)
            let c = CGPoint(x: start.x, y: start.y + (end.y - start.y) * e)
            let scale = 1 - 0.62 * e
            let size = CGSize(width: 30 * scale, height: 36 * scale)
            let rect = CGRect(x: c.x - size.width / 2, y: c.y - size.height / 2, width: size.width, height: size.height)
            let fade = CGFloat(k < 0.85 ? 1 : max(0, 1 - (k - 0.85) / 0.15))
            ctx.saveGState()
            // Above the lip only: the slot swallows it.
            ctx.clip(to: CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: max(0, lip.minY + 3 - bounds.minY)))
            ctx.translateBy(x: c.x, y: c.y)
            ctx.rotate(by: (1 - e) * -0.08)
            ctx.translateBy(x: -c.x, y: -c.y)
            ctx.setAlpha(fade)
            ctx.setShadow(offset: CGSize(width: 0, height: -1.5), blur: 5, color: NSColor.black.withAlphaComponent(0.35).cgColor)
            ctx.setFillColor(NSColor(srgbRed: 0.976, green: 0.965, blue: 0.94, alpha: 1).cgColor)
            ctx.addPath(CGPath(roundedRect: rect, cornerWidth: 1.6 * scale, cornerHeight: 1.6 * scale, transform: nil))
            ctx.fillPath()
            ctx.setShadow(offset: .zero, blur: 0, color: nil)
            let inset = 3 * scale
            let photo = CGRect(x: rect.minX + inset, y: rect.minY + 8 * scale, width: rect.width - 2 * inset, height: rect.height - 8 * scale - inset)
            ctx.setFillColor(NSColor(srgbRed: 0.86, green: 0.84, blue: 0.80, alpha: 1).cgColor)
            ctx.fill(photo)
            // The R2-01 vermilion corner at the print's bottom-right.
            let corner = 6 * scale
            ctx.setFillColor(NSColor.shutterVermilion.cgColor)
            ctx.move(to: CGPoint(x: rect.maxX - corner, y: rect.minY))
            ctx.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            ctx.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + corner))
            ctx.closePath()
            ctx.fillPath()
            // A sheen across the blank photo window.
            ctx.setFillColor(NSColor.white.withAlphaComponent(0.35).cgColor)
            ctx.move(to: CGPoint(x: photo.minX, y: photo.minY + photo.height * 0.35))
            ctx.addLine(to: CGPoint(x: photo.minX + photo.width * 0.55, y: photo.maxY))
            ctx.addLine(to: CGPoint(x: photo.minX + photo.width * 0.75, y: photo.maxY))
            ctx.addLine(to: CGPoint(x: photo.minX, y: photo.minY + photo.height * 0.05))
            ctx.fillPath()
            ctx.restoreGState()
        }

        // 「已拍立贴」 inside the lip once the card is in.
        let labelK = (t - 0.62) / 0.12
        if labelK > 0, t < 0.95 {
            let a = min(1, labelK) * max(0, min(1, (0.95 - t) / 0.15)) * alpha
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 9, weight: .semibold),
                .foregroundColor: NSColor.white.withAlphaComponent(0.9 * a),
                .kern: 0.6,
            ]
            let s = NSAttributedString(string: "已拍立贴", attributes: attrs)
            let sz = s.size()
            s.draw(at: CGPoint(x: lip.midX - sz.width / 2, y: stripY - sz.height / 2))
        }
    }

    private func drawGentle(_ ctx: CGContext, lip: CGRect, stripY: CGFloat, alpha: CGFloat) {
        // One soft breath of the same 4 px LED: no glow ring, no repeat.
        let phase = min(1, max(0, (t - 0.2) / 0.8))
        guard phase > 0, phase < 1 else { return }
        let breath = CGFloat(sin(phase * .pi))
        let d = NotchFeedback.printLEDDiameter
        let c = CGPoint(x: lip.midX, y: hasNotch ? lip.minY + 4 : stripY)
        ctx.saveGState()
        ctx.setAlpha(alpha * breath)
        ctx.setFillColor(NSColor.shutterVermilion.cgColor)
        ctx.fillEllipse(in: CGRect(x: c.x - d / 2, y: c.y - d / 2, width: d, height: d))
        ctx.restoreGState()
    }
}

/// A click-through, screen-share-proof panel over the notch / top centre.
@MainActor
final class NotchShutterOverlay {
    private let panel: NSPanel
    private let view = NotchShutterView()
    private var timer: Timer?
    /// The top-glow shape of a screen (set from the settings); `.auto` otherwise.
    var geometryFor: ((NSScreen) -> TopGlowGeometry)?

    init() {
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.sharingType = .none
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        view.wantsLayer = true
        panel.contentView = view
    }

    static func anchor(for screen: NSScreen) -> (rect: CGRect, hasNotch: Bool) {
        NotchGeometry.anchor(screenFrame: screen.frame, safeAreaTop: screen.safeAreaInsets.top,
                             leftAux: screen.auxiliaryTopLeftArea, rightAux: screen.auxiliaryTopRightArea)
    }

    /// Where the black lip grows from: the (real or preview) notch, the
    /// floating island, or — for the bar — the hardware anchor with the
    /// fallback capsule centred over the bar.
    static func stage(for glow: TopGlowGeometry, hardware: (rect: CGRect, hasNotch: Bool),
                      screenFrame sf: CGRect) -> (rect: CGRect, hasNotch: Bool, floating: Bool) {
        switch glow.shape {
        case .notch: return (glow.rect, true, false)
        case .island: return (glow.rect, false, true)
        case .bar:
            if hardware.hasNotch { return (hardware.rect, true, false) }
            let w = NotchGeometry.islandSize.width
            let x = min(max(glow.rect.midX - w / 2, sf.minX), sf.maxX - w)
            return (CGRect(x: x.rounded(), y: hardware.rect.minY, width: w, height: hardware.rect.height), false, false)
        }
    }

    /// Room for the lip, the gliding print and the glow bloom, flush with
    /// the top of the screen.
    static func panelFrame(anchor a: CGRect, glow: TopGlowGeometry, screenFrame sf: CGRect) -> CGRect {
        var f = CGRect(x: a.minX - 70, y: a.minY - 90, width: a.width + 140, height: sf.maxY - (a.minY - 90))
        f = f.union(glow.paintBounds)
        f.size.height = sf.maxY - f.minY
        return f.intersection(sf.insetBy(dx: 0, dy: -1)).integral
    }

    /// Plays on the screen under the pointer unless one is given.
    func play(_ kind: NotchAnimationKind, on screen: NSScreen? = nil) {
        let p = NSEvent.mouseLocation
        guard let screen = screen ?? NSScreen.screens.first(where: { NSMouseInRect(p, $0.frame, false) }) ?? NSScreen.main else { return }
        let glow = geometryFor?(screen) ?? TopGlowGeometry.resolve(style: .auto, screen: screen)
        let a = Self.stage(for: glow, hardware: Self.anchor(for: screen), screenFrame: screen.frame)
        let frame = Self.panelFrame(anchor: a.rect, glow: glow, screenFrame: screen.frame)
        panel.setFrame(frame, display: false)
        view.frame = CGRect(origin: .zero, size: frame.size)
        view.anchor = a.rect.offsetBy(dx: -frame.minX, dy: -frame.minY)
        view.hasNotch = a.hasNotch
        view.floating = a.floating
        view.glow = glow.offsetBy(dx: -frame.minX, dy: -frame.minY)
        view.kind = kind
        view.t = 0
        panel.alphaValue = 1
        panel.orderFrontRegardless()

        timer?.invalidate()
        let duration = kind == .shutter ? NotchFeedback.shutterDuration : NotchFeedback.gentleDuration
        let start = CACurrentMediaTime()
        let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { timer.invalidate(); return }
                let elapsed = CACurrentMediaTime() - start
                if elapsed >= duration {
                    timer.invalidate()
                    if self.timer === timer { self.timer = nil }
                    self.panel.orderOut(nil)
                } else {
                    self.view.t = elapsed
                }
            }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }
}
