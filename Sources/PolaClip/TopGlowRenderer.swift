import AppKit

/// Paints the three contour glows into a CGContext. Geometry must already
/// be in the context's (y-up) coordinates.
enum TopGlowRenderer {
    /// Luminous cyan-white core and its bloom, for the hover dwell.
    static let traceCore = NSColor(srgbRed: 0.90, green: 0.98, blue: 1.0, alpha: 1)
    static let traceBloom = NSColor(srgbRed: 0.42, green: 0.84, blue: 1.0, alpha: 1)
    /// Live capture-pulse accent and bright halo following the active AccentTheme.
    static var pulseAccent: NSColor { Paper.accentNS }
    static var pulseHalo: NSColor {
        let base = Paper.accentNS
        return base.blended(withFraction: 0.35, of: .white) ?? base
    }

    /// Hover dwell: both halves trace outward from the bottom centre (bar:
    /// grows from its centre) to `progress` (0.08 → 1).
    static func drawTrace(_ ctx: CGContext, _ g: TopGlowGeometry, progress: Double) {
        let k = min(max(progress, 0), 1)
        guard k > 0 else { return }
        let strength = CGFloat(0.55 + 0.45 * k)
        if g.shape == .notch, let h = TopGlowPath.halves(for: g) {
            let len = TopGlowPath.tracedLength(halfLength: h.halfLength, progress: k)
            drawTaperedNotch(ctx, g, maxLength: len, core: traceCore, bloom: traceBloom, alpha: strength)
        } else if let h = TopGlowPath.halves(for: g) {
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
        let core = pulseAccent
        let halo = pulseHalo
        if g.shape == .notch {
            drawTaperedNotch(ctx, g, maxLength: nil, core: core, bloom: halo, alpha: level)
        } else if let h = TopGlowPath.halves(for: g) {
            for half in [h.left, h.right] {
                stroke(ctx, half, dash: nil, total: h.halfLength, lineWidth: g.lineWidth,
                       core: core, bloom: halo, alpha: level)
            }
        } else {
            fillBar(ctx, TopGlowPath.barPath(g.rect), lineWidth: g.lineWidth,
                    core: core, bloom: halo, alpha: level)
        }
    }

    /// Settings preview on the real screen: the resolved shape at the
    /// user's live 光带粗细, its bloom scaled to match.
    static func drawOutline(_ ctx: CGContext, _ g: TopGlowGeometry, color: NSColor, alpha: CGFloat) {
        if g.shape == .notch {
            drawTaperedNotch(ctx, g, maxLength: nil, core: color, bloom: color, alpha: alpha,
                             bloomBlurScale: 0.6, bloomExtraWidth: 1.4, bloomAlpha: 0.45)
            return
        }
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

    /// Draws the classic notch contour as a tapered variable-width light ribbon:
    /// constant thickness along the bottom edge and corners, smoothly tapering down
    /// both in width and brightness along the upper walls and wings.
    private static func drawTaperedNotch(_ ctx: CGContext, _ g: TopGlowGeometry, maxLength: CGFloat?,
                                         core: NSColor, bloom: NSColor, alpha: CGFloat,
                                         bloomBlurScale: CGFloat = 1.0, bloomExtraWidth: CGFloat = 2.6,
                                         bloomAlpha: CGFloat = 0.55) {
        if let maxLength, maxLength <= 0.01 { return }
        let leftSamples = TopGlowPath.notchSamples(g.rect, radius: g.cornerRadius, wing: g.wingLength, dir: -1, maxLength: maxLength)
        let rightSamples = TopGlowPath.notchSamples(g.rect, radius: g.cornerRadius, wing: g.wingLength, dir: 1, maxLength: maxLength)
        guard leftSamples.count >= 2, rightSamples.count >= 2 else { return }

        let combinedBloom = CGMutablePath()
        combinedBloom.addPath(TopGlowPath.taperedNotchRibbon(samples: leftSamples, baseWidth: g.lineWidth + bloomExtraWidth))
        combinedBloom.addPath(TopGlowPath.taperedNotchRibbon(samples: rightSamples, baseWidth: g.lineWidth + bloomExtraWidth))

        let combinedCore = CGMutablePath()
        combinedCore.addPath(TopGlowPath.taperedNotchRibbon(samples: leftSamples, baseWidth: g.lineWidth))
        combinedCore.addPath(TopGlowPath.taperedNotchRibbon(samples: rightSamples, baseWidth: g.lineWidth))

        let paint: () -> Void = {
            // Soft tapered outer bloom
            ctx.saveGState()
            ctx.setShadow(offset: .zero, blur: TopGlowPath.bloomBlur(lineWidth: g.lineWidth) * bloomBlurScale,
                          color: bloom.withAlphaComponent(0.95).cgColor)
            ctx.addPath(combinedBloom)
            ctx.setFillColor(bloom.withAlphaComponent(bloomAlpha).cgColor)
            ctx.fillPath()
            ctx.restoreGState()

            // Crisp tapered inner core
            ctx.saveGState()
            ctx.setShadow(offset: .zero, blur: 3 * bloomBlurScale, color: bloom.cgColor)
            ctx.addPath(combinedCore)
            ctx.setFillColor(core.cgColor)
            ctx.fillPath()
            ctx.restoreGState()
        }

        // Apply a gentle alpha fade toward the outer wing / upper tips so the glow dissolves into the bezel
        ctx.saveGState()
        ctx.setAlpha(alpha)
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        paint()

        // Horizontal tip fade for wings, or vertical top fade for wingless U, using destinationIn mask
        if let cs = CGColorSpace(name: CGColorSpace.sRGB) {
            ctx.saveGState()
            ctx.setBlendMode(.destinationIn)
            let box = combinedBloom.boundingBoxOfPath.insetBy(dx: -TopGlowPath.bloomMargin(lineWidth: g.lineWidth),
                                                              dy: -TopGlowPath.bloomMargin(lineWidth: g.lineWidth))
            if g.wingLength > 0.01 {
                let halfSpan = max(1, (g.rect.width * 0.5) + TopGlowPath.notchOutset + min(TopGlowPath.notchShoulderRadius, g.wingLength) + g.wingLength)
                let midX = g.rect.midX
                let innerRatio = min(0.88, max(0.35, (g.rect.width * 0.5 + TopGlowPath.notchOutset) / halfSpan))
                let colors = [
                    CGColor(colorSpace: cs, components: [1, 1, 1, 0.08])!,
                    CGColor(colorSpace: cs, components: [1, 1, 1, 1.0])!,
                    CGColor(colorSpace: cs, components: [1, 1, 1, 1.0])!,
                    CGColor(colorSpace: cs, components: [1, 1, 1, 0.08])!,
                ] as CFArray
                let locs: [CGFloat] = [0.0, (1.0 - innerRatio) * 0.5, 0.5 + innerRatio * 0.5, 1.0]
                if let grad = CGGradient(colorsSpace: cs, colors: colors, locations: locs) {
                    ctx.clip(to: box)
                    ctx.drawLinearGradient(grad,
                                           start: CGPoint(x: midX - halfSpan, y: g.rect.midY),
                                           end: CGPoint(x: midX + halfSpan, y: g.rect.midY),
                                           options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
                }
            } else {
                // Wingless U: keep bottom + corner at 100%, fade cleanly up into the top bezel
                let minY = g.rect.minY - TopGlowPath.notchOutset
                let topY = g.rect.maxY - TopGlowPath.notchTopWingInset
                let colors = [
                    CGColor(colorSpace: cs, components: [1, 1, 1, 1.0])!,
                    CGColor(colorSpace: cs, components: [1, 1, 1, 1.0])!,
                    CGColor(colorSpace: cs, components: [1, 1, 1, 0.10])!,
                ] as CFArray
                let locs: [CGFloat] = [0.0, 0.42, 1.0]
                if let grad = CGGradient(colorsSpace: cs, colors: colors, locations: locs) {
                    ctx.clip(to: box)
                    ctx.drawLinearGradient(grad,
                                           start: CGPoint(x: g.rect.midX, y: minY),
                                           end: CGPoint(x: g.rect.midX, y: topY),
                                           options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
                }
            }
            ctx.restoreGState()
        }

        ctx.endTransparencyLayer()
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
