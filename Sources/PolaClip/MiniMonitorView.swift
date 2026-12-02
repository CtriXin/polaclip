import AppKit
import SwiftUI

/// What the mini monitor mimics: the main screen's proportions, menu bar
/// and notch.
struct MiniScreenInfo: Equatable {
    var size: CGSize
    var menuBar: CGFloat
    /// The notch in screen-local, top-left based points.
    var notch: CGRect?

    @MainActor
    static func current() -> MiniScreenInfo {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else {
            return MiniScreenInfo(size: CGSize(width: 1512, height: 982), menuBar: 37, notch: nil)
        }
        let f = screen.frame
        let notch = NotchGeometry.notchRect(screenFrame: f, safeAreaTop: screen.safeAreaInsets.top,
                                            leftAux: screen.auxiliaryTopLeftArea, rightAux: screen.auxiliaryTopRightArea)
            .map { CGRect(x: $0.minX - f.minX, y: 0, width: $0.width, height: $0.height) }
        return MiniScreenInfo(size: f.size, menuBar: EdgeTriggerController.menuBarHeight(screen), notch: notch)
    }
}

/// Settings → 触发区域: a miniature Mac screen (notch, menu bar, a Chrome
/// vertical tab strip, a translucent Dock) with the live trigger drawn to
/// scale. Click the top / left / right edge to switch modes; drag the
/// vermilion bar to move it and its end handles to resize it. Every change
/// goes straight to the settings, so the real screen edge moves 1:1.
struct MiniMonitorView: View {
    @ObservedObject var settings: PolaSettings
    let edge: EdgeTriggerController
    var onChanged: () -> Void

    @State private var info = MiniScreenInfo.current()
    @State private var drag: DragTarget?
    @State private var dragStart: (center: Double, length: Double) = (0, 0)

    private let width: CGFloat = 500
    private var height: CGFloat { min(300, max(220, width * info.size.height / max(info.size.width, 1) + 18)) }

    private enum DragTarget: Equatable {
        case body, startHandle, endHandle, edgeTap(PlacementChoice), none
    }

    /// The screen area inside the bezel.
    private var screenRect: CGRect { CGRect(x: 10, y: 10, width: width - 20, height: height - 30) }
    private var scale: CGFloat { screenRect.width / max(info.size.width, 1) }
    private var menuBarH: CGFloat { max(7, info.menuBar * scale) }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { ctx in
            let phase = ctx.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.6) / 1.6
            Canvas { g, _ in draw(&g, phase: phase) }
        }
        .frame(width: width, height: height)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { v in dragChanged(v) }
            .onEnded { v in dragEnded(v) })
        .onHover { inside in if inside { info = MiniScreenInfo.current() } }
        .help(L10n.tr("点击顶边 / 左边 / 右边切换模式；拖动朱红触发条调整位置，拖动两端把手调整宽度"))
        .frame(maxWidth: .infinity)
    }

    // MARK: Geometry of the bar in view space

    private var isTop: Bool { settings.placement == .top }

    private var topBar: CGRect {
        let s = screenRect
        let span = settings.topConfig.span
        return CGRect(x: s.minX + s.width * span.left, y: s.minY, width: s.width * (span.right - span.left), height: 5)
    }

    private func sideBars() -> [CGRect] {
        let s = screenRect
        let span = settings.edgeConfig.span
        let y0 = s.minY + s.height * span.top, y1 = s.minY + s.height * span.bottom
        return settings.side.sides.map { side in
            CGRect(x: side == .left ? s.minX : s.maxX - 5, y: y0, width: 5, height: y1 - y0)
        }
    }

    private func handles() -> [(DragTarget, CGRect)] {
        if isTop {
            let b = topBar
            return [(.startHandle, CGRect(x: b.minX - 5, y: b.minY, width: 10, height: 16)),
                    (.endHandle, CGRect(x: b.maxX - 5, y: b.minY, width: 10, height: 16))]
        }
        return sideBars().flatMap { b in
            [(DragTarget.startHandle, CGRect(x: b.midX - 8, y: b.minY - 5, width: 16, height: 10)),
             (DragTarget.endHandle, CGRect(x: b.midX - 8, y: b.maxY - 5, width: 16, height: 10))]
        }
    }

    // MARK: Drawing

    private func draw(_ g: inout GraphicsContext, phase: Double) {
        let baseNS = settings.accentTheme.nsColor()
        let accent = Color(nsColor: baseNS)
        let s = screenRect
        // Bezel and stand.
        g.fill(Path(roundedRect: CGRect(x: 0, y: 0, width: width, height: height - 12), cornerRadius: 14),
               with: .color(Color(white: 0.12)))
        g.fill(Path(roundedRect: CGRect(x: width / 2 - 40, y: height - 12, width: 80, height: 8), cornerRadius: 3),
               with: .color(Color(white: 0.55)))
        // Wallpaper.
        g.fill(Path(roundedRect: s, cornerRadius: 5),
               with: .linearGradient(Gradient(colors: [Color(red: 0.36, green: 0.42, blue: 0.62), Color(red: 0.78, green: 0.58, blue: 0.55)]),
                                     startPoint: CGPoint(x: s.minX, y: s.minY), endPoint: CGPoint(x: s.maxX, y: s.maxY)))
        // Menu bar with menus on the left and status icons on the right.
        let mb = CGRect(x: s.minX, y: s.minY, width: s.width, height: menuBarH)
        g.fill(Path(mb), with: .color(.white.opacity(0.32)))
        for i in 0..<5 {
            g.fill(Path(roundedRect: CGRect(x: s.minX + 10 + CGFloat(i) * 20, y: mb.midY - 1.5, width: i == 0 ? 8 : 14, height: 3), cornerRadius: 1.5),
                   with: .color(.black.opacity(0.45)))
        }
        for i in 0..<6 {
            g.fill(Path(ellipseIn: CGRect(x: s.maxX - 14 - CGFloat(i) * 11, y: mb.midY - 2.5, width: 5, height: 5)),
                   with: .color(.black.opacity(0.45)))
        }
        // Physical notch.
        if let n = info.notch {
            let r = CGRect(x: s.minX + n.minX * scale, y: s.minY, width: n.width * scale, height: max(6, n.height * scale))
            g.fill(Path(roundedRect: r, cornerRadius: 3), with: .color(.black))
        }
        // A Chrome-style vertical tab strip down the left.
        let tabs = CGRect(x: s.minX, y: mb.maxY, width: s.width * 0.07, height: s.height - menuBarH)
        // A light ghost, so the vermilion bar, the viewfinder dot and the tray outline stay the focus.
        g.fill(Path(tabs), with: .color(Color.black.opacity(0.24)))
        var ty = tabs.minY + 8
        while ty < tabs.maxY - 40 {
            g.fill(Path(roundedRect: CGRect(x: tabs.minX + 5, y: ty, width: tabs.width - 10, height: 6), cornerRadius: 2),
                   with: .color(.white.opacity(0.14)))
            ty += 12
        }
        // Translucent Dock.
        let dock = CGRect(x: s.midX - s.width * 0.22, y: s.maxY - 18, width: s.width * 0.44, height: 14)
        g.fill(Path(roundedRect: dock, cornerRadius: 5), with: .color(.white.opacity(0.35)))
        for i in 0..<9 {
            let x = dock.minX + 6 + CGFloat(i) * (dock.width - 12) / 9
            g.fill(Path(roundedRect: CGRect(x: x, y: dock.minY + 3, width: 8, height: 8), cornerRadius: 2), with: .color(.white.opacity(0.7)))
        }

        // Clickable edge hints for the modes not in use.
        let hint = Color.white.opacity(0.10)
        if !isTop { g.fill(Path(CGRect(x: s.midX - 60, y: s.minY, width: 120, height: 3)), with: .color(hint)) }

        // The expanded tray (暗盒尺寸), to scale, under the top trigger.
        if isTop { drawTrayPreview(&g) }

        // The live trigger, to scale.
        let pulse = 0.5 + 0.5 * sin(phase * 2 * .pi)
        let dotColor = Color(nsColor: baseNS.blended(withFraction: pulse * 0.35, of: .white) ?? baseNS)
        if isTop {
            let b = topBar
            var hit = CGRect(x: b.minX, y: s.minY, width: b.width, height: max(10, CGFloat(settings.topConfig.hitHeight) * scale + 8))
            hit = hit.insetBy(dx: 0.5, dy: 0.5)
            g.stroke(Path(hit), with: .color(accent.opacity(0.7)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            g.fill(Path(hit), with: .color(accent.opacity(0.12)))
            var glow = g
            glow.addFilter(.shadow(color: accent.opacity(0.9), radius: 6))
            glow.fill(Path(roundedRect: b, cornerRadius: 2.5), with: .color(accent.opacity(0.9)))
            let dot = CGRect(x: b.midX - 3 - pulse, y: hit.maxY + 4, width: 6 + 2 * pulse, height: 6 + 2 * pulse)
            var dg = g
            dg.addFilter(.shadow(color: dotColor, radius: 4))
            dg.fill(Path(ellipseIn: dot), with: .color(dotColor))
            drawGlowPreview(&g, pulse: pulse)
        } else {
            for b in sideBars() {
                let hitW = max(8, CGFloat(settings.hitWidth) * scale + 4)
                let hit = CGRect(x: b.minX < s.midX ? s.minX : s.maxX - hitW, y: b.minY, width: hitW, height: b.height).insetBy(dx: 0.5, dy: 0.5)
                g.stroke(Path(hit), with: .color(accent.opacity(0.7)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                g.fill(Path(hit), with: .color(accent.opacity(0.12)))
                var glow = g
                glow.addFilter(.shadow(color: accent.opacity(0.9), radius: 6))
                glow.fill(Path(roundedRect: b, cornerRadius: 2.5), with: .color(accent.opacity(0.9)))
                let dx: CGFloat = b.minX < s.midX ? hitW + 5 : -hitW - 11
                let dot = CGRect(x: b.minX + dx, y: b.midY - 3 - pulse, width: 6 + 2 * pulse, height: 6 + 2 * pulse)
                var dg = g
                dg.addFilter(.shadow(color: dotColor, radius: 4))
                dg.fill(Path(ellipseIn: dot), with: .color(dotColor))
            }
        }
        for (_, r) in handles() {
            g.fill(Path(roundedRect: r, cornerRadius: 3), with: .color(.white))
            g.stroke(Path(roundedRect: r, cornerRadius: 3), with: .color(accent), lineWidth: 1.5)
        }

        // Mode label.
        let label = Text(isTop ? L10n.fmt("顶部正中 · 停留 %@ms · %@", String(describing: Int(settings.hoverDwellDelay * 1000)), String(describing: miniGlow.shape.title)) : L10n.fmt("%@拉链 · 下拉 %@pt", String(describing: settings.side.title), String(describing: Int(settings.pullDistance))))
            .font(.system(size: 10, weight: .semibold, design: .rounded)).foregroundColor(.white)
        g.draw(label, at: CGPoint(x: s.maxX - 8, y: s.maxY - 30), anchor: .trailing)
    }

    /// The top glow the main screen resolves to, in the mini screen's
    /// AppKit-style (y up, origin bottom-left) local points.
    var miniGlow: TopGlowGeometry {
        let h = info.size.height
        let notch = info.notch.map { CGRect(x: $0.minX, y: h - $0.height, width: $0.width, height: $0.height) }
        let span = settings.topConfig.span
        return TopGlowGeometry.resolve(style: settings.topGlowStyle, screenFrame: CGRect(origin: .zero, size: info.size),
                                       notch: notch, zoneMidX: info.size.width * CGFloat((span.left + span.right) / 2),
                                       tuning: settings.glowTuning)
    }

    /// The matching notch U / island ring / bar, subtle, to scale.
    private func drawGlowPreview(_ g: inout GraphicsContext, pulse: Double) {
        let s = screenRect
        let glow = miniGlow
        var t = CGAffineTransform(a: scale, b: 0, c: 0, d: -scale, tx: s.minX, ty: s.minY + info.size.height * scale)
        let core = Color(nsColor: TopGlowRenderer.traceCore)
        let bloom = Color(nsColor: TopGlowRenderer.traceBloom)
        // A preview cutout where the hardware has none.
        if !glow.isPhysical, glow.shape != .bar {
            let r = glow.rect
            let cut: CGPath
            if glow.shape == .island {
                cut = CGPath(roundedRect: r, cornerWidth: r.height / 2, cornerHeight: r.height / 2, transform: nil)
            } else {
                let m = CGMutablePath()
                let k = min(8, r.height / 2)
                m.move(to: CGPoint(x: r.minX, y: r.maxY))
                m.addLine(to: CGPoint(x: r.minX, y: r.minY + k))
                m.addArc(tangent1End: CGPoint(x: r.minX, y: r.minY), tangent2End: CGPoint(x: r.minX + k, y: r.minY), radius: k)
                m.addLine(to: CGPoint(x: r.maxX - k, y: r.minY))
                m.addArc(tangent1End: CGPoint(x: r.maxX, y: r.minY), tangent2End: CGPoint(x: r.maxX, y: r.minY + k), radius: k)
                m.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
                m.closeSubpath()
                cut = m
            }
            if let p = cut.copy(using: &t) { g.fill(Path(p), with: .color(.black.opacity(0.92))) }
        }
        guard let contour = TopGlowPath.full(for: glow).copy(using: &t) else { return }
        var gg = g
        gg.opacity = 0.55 + 0.35 * pulse
        // 光带粗细 to scale, never thinner than a hairline in the mini screen.
        let stroke = max(0.8, glow.lineWidth * 0.6)
        gg.addFilter(.shadow(color: bloom.opacity(0.95), radius: max(2, stroke * 2.2)))
        if glow.shape == .bar {
            gg.fill(Path(contour), with: .color(core))
            gg.stroke(Path(contour), with: .color(core), lineWidth: stroke * 0.75)
        } else {
            gg.stroke(Path(contour), with: .color(core), style: StrokeStyle(lineWidth: stroke, lineCap: .round, lineJoin: .round))
        }
    }

    /// The tray's frame in view space: the real `TopGeometry.trayFrame` on a
    /// screen of the mini monitor's proportions, centred on the trigger.
    var trayPreviewRect: CGRect {
        let s = screenRect
        let screen = CGRect(origin: .zero, size: info.size)
        let vis = CGRect(x: 0, y: 0, width: info.size.width, height: max(1, info.size.height - info.menuBar))
        let span = settings.topConfig.span
        let anchor = info.size.width * CGFloat((span.left + span.right) / 2)
        let f = TopGeometry.trayFrame(visibleFrame: vis, screenFrame: screen, anchorX: anchor,
                                      widthRatio: settings.trayWidthRatio, cardSize: settings.cardSize)
        // AppKit y grows upwards; the canvas grows downwards.
        return CGRect(x: s.minX + f.minX * scale, y: s.minY + (info.size.height - f.maxY) * scale,
                      width: f.width * scale, height: f.height * scale)
    }

    private func drawTrayPreview(_ g: inout GraphicsContext) {
        let r = trayPreviewRect
        let radius = max(3, TrayLayout.cornerRadius * scale)
        let shape = Path(roundedRect: r, cornerRadius: radius)
        g.fill(shape, with: .color(.white.opacity(0.16)))
        g.stroke(shape, with: .color(.white.opacity(0.7)), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
        // The top bar hairline and one row of mini prints.
        let bar = TrayLayout.topBarHeight * scale
        g.fill(Path(CGRect(x: r.minX + 4, y: r.minY + bar, width: r.width - 8, height: 0.5)), with: .color(.white.opacity(0.45)))
        let card = settings.cardSize.size
        let cw = card.width * scale, ch = card.height * scale
        let gap = 18 * scale
        var x = r.minX + 22 * scale
        let y = r.minY + bar + TrayLayout.stripTopPadding * scale
        while x + cw <= r.maxX - 8 * scale {
            let c = CGRect(x: x, y: y, width: cw, height: ch)
            g.fill(Path(roundedRect: c, cornerRadius: 1), with: .color(Color(white: 0.97).opacity(0.85)))
            let inset = max(1, PolaroidCardView.border * scale)
            g.fill(Path(CGRect(x: c.minX + inset, y: c.minY + inset, width: c.width - 2 * inset,
                               height: max(1, c.height - inset - PolaroidCardView.chinHeight * scale))),
                   with: .color(Color(white: 0.72).opacity(0.85)))
            var corner = Path()
            let k = max(1.5, PolaroidCardView.peelHover * scale * 0.6)
            corner.move(to: CGPoint(x: c.maxX - k, y: c.maxY))
            corner.addLine(to: CGPoint(x: c.maxX, y: c.maxY))
            corner.addLine(to: CGPoint(x: c.maxX, y: c.maxY - k))
            corner.closeSubpath()
            g.fill(corner, with: .color(settings.accentTheme.color(for: .light)))
            x += cw + gap
        }
        let label = Text(L10n.fmt("暗盒 %@%% · %@卡", String(describing: Int((settings.trayWidthRatio * 100).rounded())), String(describing: settings.cardSize.title)))
            .font(.system(size: 9, weight: .semibold, design: .rounded)).foregroundColor(.white.opacity(0.9))
        g.draw(label, at: CGPoint(x: r.maxX - 6, y: r.maxY + 8), anchor: .trailing)
    }

    // MARK: Interaction

    private func target(at p: CGPoint) -> DragTarget {
        for (t, r) in handles() where r.insetBy(dx: -5, dy: -5).contains(p) { return t }
        let s = screenRect
        if isTop {
            if topBar.insetBy(dx: 0, dy: -12).offsetBy(dx: 0, dy: 6).contains(p) { return .body }
        } else {
            for b in sideBars() where b.insetBy(dx: -12, dy: 0).contains(p) { return .body }
        }
        if p.y < s.minY + max(18, menuBarH + 6), p.x > s.minX + 30, p.x < s.maxX - 30 { return .edgeTap(.top) }
        if p.x < s.minX + 22 { return .edgeTap(.left) }
        if p.x > s.maxX - 22 { return .edgeTap(.right) }
        return .none
    }

    private func dragChanged(_ v: DragGesture.Value) {
        if drag == nil {
            drag = target(at: v.startLocation)
            dragStart = isTop ? (settings.topCenter, settings.topWidth) : (settings.verticalCenter, settings.handleLength)
            edge.setAdjusting(true, source: "mini")
        }
        let s = screenRect
        switch drag {
        case .body:
            if isTop {
                let w = settings.topWidth
                let lo = max(TopTriggerConfig.centerRange.lowerBound, w / 2), hi = min(TopTriggerConfig.centerRange.upperBound, 1 - w / 2)
                settings.topCenter = clamp(dragStart.center + Double(v.translation.width / s.width), lo, max(lo, hi))
            } else {
                settings.verticalCenter = clamp(dragStart.center + Double(v.translation.height / s.height), EdgeHandleConfig.verticalCenterRange)
            }
        case .startHandle, .endHandle:
            let start = drag == .startHandle
            if isTop {
                let left0 = dragStart.center - dragStart.length / 2, right0 = dragStart.center + dragStart.length / 2
                let x = Double((v.location.x - s.minX) / s.width)
                var left = start ? x : left0, right = start ? right0 : x
                let r = TopTriggerConfig.widthRange
                if right - left < r.lowerBound { if start { left = right - r.lowerBound } else { right = left + r.lowerBound } }
                if right - left > r.upperBound { if start { left = right - r.upperBound } else { right = left + r.upperBound } }
                left = max(0, left); right = min(1, right)
                settings.topWidth = clamp(right - left, r)
                settings.topCenter = clamp((left + right) / 2, TopTriggerConfig.centerRange)
            } else {
                let top0 = dragStart.center - dragStart.length / 2, bottom0 = dragStart.center + dragStart.length / 2
                let y = Double((v.location.y - s.minY) / s.height)
                var top = start ? y : top0, bottom = start ? bottom0 : y
                let r = EdgeHandleConfig.handleLengthRange
                if bottom - top < r.lowerBound { if start { top = bottom - r.lowerBound } else { bottom = top + r.lowerBound } }
                top = max(0, top); bottom = min(1, bottom)
                settings.handleLength = clamp(bottom - top, r)
                settings.verticalCenter = clamp((top + bottom) / 2, EdgeHandleConfig.verticalCenterRange)
            }
        default:
            break
        }
        onChanged()
    }

    private func dragEnded(_ v: DragGesture.Value) {
        defer {
            drag = nil
            edge.setAdjusting(false, source: "mini")
        }
        let tap = hypot(v.translation.width, v.translation.height) < 4
        if tap, case .edgeTap(let choice) = drag {
            var next = choice
            // Clicking the other side while one side is active offers 双侧 on a second click.
            if !isTop, choice != .top, settings.placementChoice != choice, settings.placementChoice != .both,
               NSEvent.modifierFlags.contains(.shift) { next = .both }
            withAnimation(.spring(response: 0.3)) { settings.placementChoice = next }
            onChanged()
        }
    }

    private func clamp(_ x: Double, _ r: ClosedRange<Double>) -> Double { min(max(x, r.lowerBound), r.upperBound) }
    private func clamp(_ x: Double, _ lo: Double, _ hi: Double) -> Double { min(max(x, lo), hi) }
}
