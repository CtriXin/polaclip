import AppKit

/// Paints the three contour glows into a CGContext. Geometry must already
/// be in the context's (y-up) coordinates.
enum TopGlowRenderer {
    /// Luminous cyan-white core and its bloom, for the hover dwell.
    static let traceCore = NSColor(srgbRed: 0.90, green: 0.98, blue: 1.0, alpha: 1)
    static let traceBloom = NSColor(srgbRed: 0.42, green: 0.84, blue: 1.0, alpha: 1)
    /// Warm halo around the vermilion capture pulse.
    static let pulseHalo = NSColor.shutterVermilion.blended(withFraction: 0.35, of: .filmAmber) ?? .shutterVermilion

    /// Hover dwell: both halves trace outward from the bottom centre (bar:
    /// grows from its centre) to `progress` (0.08 → 1).
    static func drawTrace(_ ctx: CGContext, _ g: TopGlowGeometry, progress: Double) {
        let k = min(max(progress, 0), 1)
        guard k > 0 else { return }
        let strength = CGFloat(0.55 + 0.45 * k)
        if let h = TopGlowPath.halves(for: g) {
            let len = TopGlowPath.tracedLength(halfLength: h.halfLength, progress: k)
            for half in [h.left, h.right] {
                stroke(ctx, half, dash: len, total: h.halfLength, lineWidth: g.lineWidth,
                       core: traceCore, bloom: traceBloom, alpha: strength)
            }
        } else {
            fillBar(ctx, TopGlowPath.barPath(g.rect, progress: k), lineWidth: g.lineWidth,
                    core: traceCore, bloom: traceBloom, alpha: strength)
        }
    }

    /// Capture / remote arrival: the whole contour pulses vermilion with a
    /// warm halo at `level` (0…1).
    static func drawPulse(_ ctx: CGContext, _ g: TopGlowGeometry, level: CGFloat) {
        guard level > 0.01 else { return }
        if let h = TopGlowPath.halves(for: g) {
            for half in [h.left, h.right] {
                stroke(ctx, half, dash: nil, total: h.halfLength, lineWidth: g.lineWidth,
                       core: .shutterVermilion, bloom: pulseHalo, alpha: level)
            }
        } else {
            fillBar(ctx, TopGlowPath.barPath(g.rect), lineWidth: g.lineWidth,
                    core: .shutterVermilion, bloom: pulseHalo, alpha: level)
        }
    }

    /// Settings preview on the real screen: the resolved shape at the
    /// user's live 光带粗细, its bloom scaled to match.
    static func drawOutline(_ ctx: CGContext, _ g: TopGlowGeometry, color: NSColor, alpha: CGFloat) {
        ctx.saveGState()
        ctx.setAlpha(alpha)
        ctx.setShadow(offset: .zero, blur: TopGlowPath.bloomBlur(lineWidth: g.lineWidth) * 0.6,
                      color: color.withAlphaComponent(0.8).cgColor)
        if g.shape == .bar {
            ctx.addPath(TopGlowPath.barPath(g.rect))
            ctx.setFillColor(color.cgColor)
            ctx.fillPath()
        } else {
            ctx.addPath(TopGlowPath.full(for: g))
            ctx.setStrokeColor(color.cgColor)
            ctx.setLineWidth(g.lineWidth)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.strokePath()
        }
        ctx.restoreGState()
    }

    private static func stroke(_ ctx: CGContext, _ path: CGPath, dash: CGFloat?, total: CGFloat, lineWidth: CGFloat,
                               core: NSColor, bloom: NSColor, alpha: CGFloat) {
        if let dash, dash <= 0.01 { return }
        func apply() {
            ctx.addPath(path)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            if let dash { ctx.setLineDash(phase: 0, lengths: [dash, total * 2 + 10]) }
        }
        // Soft outer bloom.
        ctx.saveGState()
        ctx.setAlpha(alpha)
        apply()
        ctx.setShadow(offset: .zero, blur: TopGlowPath.bloomBlur(lineWidth: lineWidth), color: bloom.withAlphaComponent(0.95).cgColor)
        ctx.setStrokeColor(bloom.withAlphaComponent(0.55).cgColor)
        ctx.setLineWidth(lineWidth + 2.6)
        ctx.strokePath()
        ctx.restoreGState()
        // Crisp bright inner stroke.
        ctx.saveGState()
        ctx.setAlpha(alpha)
        apply()
        ctx.setShadow(offset: .zero, blur: 3, color: bloom.cgColor)
        ctx.setStrokeColor(core.cgColor)
        ctx.setLineWidth(lineWidth)
        ctx.strokePath()
        ctx.restoreGState()
    }

    private static func fillBar(_ ctx: CGContext, _ path: CGPath, lineWidth: CGFloat,
                                core: NSColor, bloom: NSColor, alpha: CGFloat) {
        guard !path.boundingBoxOfPath.isEmpty else { return }
        ctx.saveGState()
        ctx.setAlpha(alpha)
        ctx.setShadow(offset: .zero, blur: TopGlowPath.bloomBlur(lineWidth: lineWidth), color: bloom.withAlphaComponent(0.95).cgColor)
        ctx.addPath(path)
        ctx.setFillColor(bloom.withAlphaComponent(0.7).cgColor)
        ctx.fillPath()
        ctx.restoreGState()
        ctx.saveGState()
        ctx.setAlpha(alpha)
        ctx.setShadow(offset: .zero, blur: 3, color: bloom.cgColor)
        ctx.addPath(path)
        ctx.setFillColor(core.cgColor)
        ctx.fillPath()
        ctx.restoreGState()
    }
}

extension TopGlowGeometry {
    /// Resolves an actual screen.
    @MainActor
    static func resolve(style: TopGlowStyle, screen: NSScreen, zoneMidX: CGFloat? = nil,
                        tuning: TopGlowTuning = .default) -> TopGlowGeometry {
        resolve(style: style, screenFrame: screen.frame, safeAreaTop: screen.safeAreaInsets.top,
                leftAux: screen.auxiliaryTopLeftArea, rightAux: screen.auxiliaryTopRightArea, zoneMidX: zoneMidX,
                tuning: tuning)
    }
}
