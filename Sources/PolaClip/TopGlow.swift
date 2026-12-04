import CoreGraphics
import Foundation

// MARK: - Setting

/// 顶部发光形态: which contour the top-edge glow hugs. `.auto` picks per
/// screen from the hardware (notch → U contour, no notch → fixed bar); the
/// explicit choices force one shape everywhere, e.g. to preview it on an
/// external display.
enum TopGlowStyle: String, CaseIterable, Identifiable, Codable {
    case auto, notch, island, bar

    static let `default` = TopGlowStyle.auto
    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto: return L10n.tr("自动")
        case .notch: return L10n.tr("经典刘海")
        case .island: return L10n.tr("灵动岛")
        case .bar: return L10n.tr("顶部光条")
        }
    }

    /// Unknown / missing stored values fall back to `.auto`.
    static func resolve(_ raw: String?) -> TopGlowStyle {
        raw.flatMap(TopGlowStyle.init(rawValue:)) ?? .default
    }

    /// Which tuning sliders apply to this style given the currently connected screens.
    struct VisibleControls: Equatable {
        let showsWingLength: Bool
        let showsBarLength: Bool
        let showsLineWidth: Bool
    }

    func visibleControls(resolvedShapes: [TopGlowShape]) -> VisibleControls {
        switch self {
        case .notch:
            return VisibleControls(showsWingLength: true, showsBarLength: false, showsLineWidth: true)
        case .bar:
            return VisibleControls(showsWingLength: false, showsBarLength: true, showsLineWidth: true)
        case .island:
            return VisibleControls(showsWingLength: false, showsBarLength: false, showsLineWidth: true)
        case .auto:
            guard !resolvedShapes.isEmpty else {
                return VisibleControls(showsWingLength: true, showsBarLength: true, showsLineWidth: true)
            }
            return VisibleControls(
                showsWingLength: resolvedShapes.contains(.notch),
                showsBarLength: resolvedShapes.contains(.bar),
                showsLineWidth: true
            )
        }
    }
}

/// The concrete shape a screen ends up with.
enum TopGlowShape: String, Equatable {
    case notch, island, bar

    var title: String {
        switch self {
        case .notch: return L10n.tr("经典刘海")
        case .island: return L10n.tr("灵动岛")
        case .bar: return L10n.tr("顶部光条")
        }
    }
}

// MARK: - User tuning

/// 刘海两翼长度 / 外接屏光条长度 / 光带粗细: the three user-tunable glow
/// dimensions, in points. Every value is clamped to its range.
struct TopGlowTuning: Equatable {
    var wingLength: CGFloat
    var barLength: CGFloat
    var lineWidth: CGFloat

    static let wingRange: ClosedRange<Double> = 0...80
    static let wingStep: Double = 2
    static let defaultWing: Double = 4
    /// 无翼 / 微翼 / 舒展 quick picks.
    static var wingPresets: [(title: String, value: Double)] { [(L10n.tr("无翼"), 0), (L10n.tr("微翼"), 4), (L10n.tr("舒展"), 24)] }

    static let barRange: ClosedRange<Double> = 80...360
    static let barStep: Double = 4
    static let defaultBar: Double = 148

    static let lineWidthRange: ClosedRange<Double> = 1.5...4.5
    static let lineWidthStep: Double = 0.1
    static let defaultLineWidth: Double = 2.2

    static let `default` = TopGlowTuning(wingLength: CGFloat(defaultWing), barLength: CGFloat(defaultBar),
                                         lineWidth: CGFloat(defaultLineWidth))

    init(wingLength: CGFloat, barLength: CGFloat, lineWidth: CGFloat) {
        self.wingLength = CGFloat(Self.clamp(Double(wingLength), Self.wingRange))
        self.barLength = CGFloat(Self.clamp(Double(barLength), Self.barRange))
        self.lineWidth = CGFloat(Self.clamp(Double(lineWidth), Self.lineWidthRange))
    }

    static func clamp(_ v: Double, _ r: ClosedRange<Double>) -> Double {
        guard v.isFinite else { return r.lowerBound }
        return min(max(v, r.lowerBound), r.upperBound)
    }

    /// The bar's thickness follows the stroke (3.5 pt at the default 2.2 pt).
    var barHeight: CGFloat { lineWidth + 1.3 }
}

// MARK: - Per-screen geometry

/// The resolved glow of one screen, in AppKit global coordinates (origin
/// bottom-left, y up). `rect` is the cutout the glow hugs (notch / island)
/// or the bar itself.
struct TopGlowGeometry: Equatable {
    var shape: TopGlowShape
    var rect: CGRect
    var cornerRadius: CGFloat
    /// True when `rect` is real hardware (the physical notch / island);
    /// false when synthesized for a preview or the external-monitor bar.
    var isPhysical: Bool
    /// 刘海两翼长度: how far the notch contour's wings run along the top edge.
    var wingLength: CGFloat = TopGlowTuning.default.wingLength
    /// 光带粗细: the contour's crisp stroke width; the bloom scales with it.
    var lineWidth: CGFloat = TopGlowTuning.default.lineWidth

    // Synthesized classic notch (a 14"/16" MacBook Pro's, in points).
    static let syntheticNotchSize = CGSize(width: 186, height: 32)
    // Floating Dynamic-Island-style pill.
    static let islandSize = CGSize(width: 156, height: 26)
    static let islandTopInset: CGFloat = 6
    static let islandCornerRadius: CGFloat = 13
    // External-monitor bar.
    static let barSize = CGSize(width: CGFloat(TopGlowTuning.defaultBar), height: TopGlowTuning.default.barHeight)
    static let barTopInset: CGFloat = 2

    /// Resolves one screen from what `NSScreen` reports. `islandCutout` is a
    /// future floating cutout (a gap inside the top auxiliary area); none
    /// ships today, so it is nil in practice. `zoneMidX` centres the bar.
    static func resolve(style: TopGlowStyle, screenFrame sf: CGRect, safeAreaTop: CGFloat,
                        leftAux: CGRect?, rightAux: CGRect?, islandCutout: CGRect? = nil,
                        zoneMidX: CGFloat? = nil, tuning: TopGlowTuning = .default) -> TopGlowGeometry {
        let notch = NotchGeometry.notchRect(screenFrame: sf, safeAreaTop: safeAreaTop, leftAux: leftAux, rightAux: rightAux)
        return resolve(style: style, screenFrame: sf, notch: notch, islandCutout: islandCutout, zoneMidX: zoneMidX,
                       tuning: tuning)
    }

    /// The same, from an already-known physical notch (or nil).
    static func resolve(style: TopGlowStyle, screenFrame sf: CGRect, notch: CGRect?,
                        islandCutout: CGRect? = nil, zoneMidX: CGFloat? = nil,
                        tuning: TopGlowTuning = .default) -> TopGlowGeometry {
        var g = resolveShape(style: style, screenFrame: sf, notch: notch, islandCutout: islandCutout,
                             zoneMidX: zoneMidX, tuning: tuning)
        g.wingLength = tuning.wingLength
        g.lineWidth = tuning.lineWidth
        return g
    }

    private static func resolveShape(style: TopGlowStyle, screenFrame sf: CGRect, notch: CGRect?,
                                     islandCutout: CGRect?, zoneMidX: CGFloat?,
                                     tuning: TopGlowTuning) -> TopGlowGeometry {
        let island = islandCutout.flatMap { $0.isEmpty ? nil : $0 }
        switch style {
        case .auto:
            if let notch { return notchGeometry(notch, physical: true) }
            if let island { return islandGeometry(island, physical: true) }
            return bar(screenFrame: sf, midX: zoneMidX, tuning: tuning)
        case .notch:
            if let notch { return notchGeometry(notch, physical: true) }
            let s = syntheticNotchSize
            let r = CGRect(x: (sf.midX - s.width / 2).rounded(), y: sf.maxY - s.height, width: s.width, height: s.height)
            return notchGeometry(r, physical: false)
        case .island:
            if let island { return islandGeometry(island, physical: true) }
            let s = islandSize
            let r = CGRect(x: (sf.midX - s.width / 2).rounded(), y: sf.maxY - islandTopInset - s.height,
                           width: s.width, height: s.height)
            return islandGeometry(r, physical: false)
        case .bar:
            return bar(screenFrame: sf, midX: zoneMidX, tuning: tuning)
        }
    }

    private static func notchGeometry(_ r: CGRect, physical: Bool) -> TopGlowGeometry {
        TopGlowGeometry(shape: .notch, rect: r, cornerRadius: TopGlowPath.notchCornerRadius, isPhysical: physical)
    }

    private static func islandGeometry(_ r: CGRect, physical: Bool) -> TopGlowGeometry {
        TopGlowGeometry(shape: .island, rect: r, cornerRadius: min(islandCornerRadius, r.height / 2), isPhysical: physical)
    }

    private static func bar(screenFrame sf: CGRect, midX: CGFloat?, tuning: TopGlowTuning) -> TopGlowGeometry {
        let s = CGSize(width: min(tuning.barLength, sf.width), height: tuning.barHeight)
        var x = (midX ?? sf.midX) - s.width / 2
        x = min(max(x, sf.minX), sf.maxX - s.width)
        let r = CGRect(x: x, y: sf.maxY - barTopInset - s.height, width: s.width, height: s.height)
        return TopGlowGeometry(shape: .bar, rect: r, cornerRadius: s.height / 2, isPhysical: false)
    }

    /// Everything the glow can paint, bloom included.
    var paintBounds: CGRect {
        let m = TopGlowPath.bloomMargin(lineWidth: lineWidth)
        return TopGlowPath.full(for: self).boundingBoxOfPath.insetBy(dx: -m, dy: -m)
    }

    func offsetBy(dx: CGFloat, dy: CGFloat) -> TopGlowGeometry {
        var g = self
        g.rect = rect.offsetBy(dx: dx, dy: dy)
        return g
    }

    /// The same shape around a different cutout (e.g. the grown shutter lip).
    func with(rect r: CGRect) -> TopGlowGeometry {
        var g = self
        g.rect = r
        if shape == .island { g.cornerRadius = r.height / 2 }
        return g
    }
}

// MARK: - Contour paths (pure CG, y up)

/// The three contour paths. Each is split into two symmetric halves that
/// start at the bottom centre and run outward, so a dwell can trace both
/// sides at once with a plain length cut.
enum TopGlowPath {
    /// Gap between the black hardware and the glow line.
    static let notchOutset: CGFloat = 1.5
    static let notchCornerRadius: CGFloat = 10
    static let islandOutset: CGFloat = 2
    /// The default crisp stroke (光带粗细 default).
    static let innerLineWidth = CGFloat(TopGlowTuning.defaultLineWidth)
    /// Bloom blur scales with the stroke: 4.5 × line width.
    static func bloomBlur(lineWidth: CGFloat) -> CGFloat { lineWidth * 4.5 }
    /// How far the bloom can reach past the path (14 pt at the default stroke).
    static func bloomMargin(lineWidth: CGFloat) -> CGFloat { (bloomBlur(lineWidth: lineWidth) + 4).rounded(.up) }
    static var bloomBlur: CGFloat { bloomBlur(lineWidth: innerLineWidth) }
    static var bloomMargin: CGFloat { bloomMargin(lineWidth: innerLineWidth) }

    struct Halves {
        let left: CGPath
        let right: CGPath
        /// Arc length of each half.
        let halfLength: CGFloat
    }

    /// Default wing (刘海两翼长度); the live value rides on the geometry.
    static let notchWingLength = CGFloat(TopGlowTuning.defaultWing)
    static let notchShoulderRadius: CGFloat = 8
    /// Keeps the top wings just inside the screen edge so they never clip.
    static let notchTopWingInset: CGFloat = 2

    /// The winged contour 1.5 pt outside the notch (`──╰───────╯──`): round
    /// the bottom corners, up the walls, a concave shoulder, then a wing
    /// running outward along the top screen edge.
    static func notchHalves(_ notch: CGRect, radius: CGFloat = notchCornerRadius,
                            wing: CGFloat = notchWingLength) -> Halves {
        let wing = max(0, wing)
        let o = notchOutset
        let minX = notch.minX - o, maxX = notch.maxX + o
        let minY = notch.minY - o, topY = notch.maxY - notchTopWingInset
        let r = max(0, min(radius, (maxX - minX) / 2, topY - minY))
        // No wing → a pure U: the shoulder flare shrinks away with the wing.
        let sr = max(0, min(notchShoulderRadius, wing, topY - minY - r))
        let mid = (minX + maxX) / 2
        func half(_ wallX: CGFloat, _ dir: CGFloat) -> CGPath {
            let p = CGMutablePath()
            p.move(to: CGPoint(x: mid, y: minY))
            p.addLine(to: CGPoint(x: wallX - dir * r, y: minY))
            p.addArc(tangent1End: CGPoint(x: wallX, y: minY), tangent2End: CGPoint(x: wallX, y: minY + r), radius: r)
            p.addLine(to: CGPoint(x: wallX, y: topY - sr))
            if sr > 0 {
                p.addArc(tangent1End: CGPoint(x: wallX, y: topY), tangent2End: CGPoint(x: wallX + dir * sr, y: topY), radius: sr)
            }
            if wing > 0 { p.addLine(to: CGPoint(x: wallX + dir * (sr + wing), y: topY)) }
            return p
        }
        let length = ((maxX - minX) / 2 - r) + .pi * r / 2 + (topY - sr - minY - r) + .pi * sr / 2 + wing
        return Halves(left: half(minX, -1), right: half(maxX, 1), halfLength: length)
    }

    /// The closed stadium 2 pt outside a floating island, corner radius
    /// (island.height + 4) / 2.
    static func islandHalves(_ island: CGRect) -> Halves {
        let ring = island.insetBy(dx: -islandOutset, dy: -islandOutset)
        let R = min(ring.height / 2, ring.width / 2)
        let mid = ring.midX
        func half(_ dir: CGFloat) -> CGPath {
            let p = CGMutablePath()
            let cx = dir < 0 ? ring.minX + R : ring.maxX - R
            p.move(to: CGPoint(x: mid, y: ring.minY))
            p.addLine(to: CGPoint(x: cx, y: ring.minY))
            // Bottom → outer side → top, around the end cap (y up).
            p.addArc(center: CGPoint(x: cx, y: ring.midY), radius: R,
                     startAngle: -.pi / 2, endAngle: .pi / 2, clockwise: dir < 0)
            p.addLine(to: CGPoint(x: mid, y: ring.maxY))
            return p
        }
        let length = (ring.width - 2 * R) + .pi * R
        return Halves(left: half(-1), right: half(1), halfLength: length)
    }

    static func halves(for g: TopGlowGeometry) -> Halves? {
        switch g.shape {
        case .notch: return notchHalves(g.rect, radius: g.cornerRadius, wing: g.wingLength)
        case .island: return islandHalves(g.rect)
        case .bar: return nil
        }
    }

    /// The fixed bar lit to `progress` (0…1), growing from its centre.
    static func barRect(_ bar: CGRect, progress: Double) -> CGRect {
        let k = CGFloat(min(max(progress, 0), 1))
        let w = bar.width * k
        return CGRect(x: bar.midX - w / 2, y: bar.minY, width: w, height: bar.height)
    }

    static func barPath(_ bar: CGRect, progress: Double = 1) -> CGPath {
        let r = barRect(bar, progress: progress)
        let radius = min(r.height / 2, r.width / 2)
        return CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil)
    }

    /// The whole contour (both halves, or the full bar).
    static func full(for g: TopGlowGeometry) -> CGPath {
        guard let h = halves(for: g) else { return barPath(g.rect) }
        let p = CGMutablePath()
        p.addPath(h.left)
        p.addPath(h.right)
        return p
    }

    /// Length of each half drawn at `progress`.
    static func tracedLength(halfLength: CGFloat, progress: Double) -> CGFloat {
        halfLength * CGFloat(min(max(progress, 0), 1))
    }

    // MARK: - Tapered notch ribbon (constant bottom, smooth taper on vertical sides / wings)

    struct NotchSample {
        let distance: CGFloat
        let point: CGPoint
        let normal: CGPoint
        /// 1.0 along the bottom edge and bottom corner, smoothly tapering toward 0.10 at the upper/wing tip.
        let widthFactor: CGFloat
    }

    /// Pure width taper factor (0.10...1.0) at arc length `s` along one half of the notch contour.
    /// The bottom edge + bottom rounded corner (`s <= cornerEnd`) stay full thickness (1.0);
    /// ascending walls and any horizontal wing taper smoothly so neither a pure U nor a long wing looks abruptly cut off.
    static func notchWidthFactor(at s: CGFloat, cornerEnd: CGFloat, wallLength: CGFloat,
                                 halfLength: CGFloat, wing: CGFloat) -> CGFloat {
        guard halfLength > cornerEnd + 0.5 else { return 1.0 }
        let taperStart: CGFloat = wing <= 0.01 ? cornerEnd : (cornerEnd + wallLength * 0.30)
        guard s > taperStart else { return 1.0 }
        let span = max(1, halfLength - taperStart)
        let u = min(max((s - taperStart) / span, 0), 1)
        let smooth = u * u * (3 - 2 * u)
        // Ease down to a delicate hair-fine tip (0.10× of base width)
        return max(0.10, 1.0 - 0.90 * pow(smooth, 0.92))
    }

    /// Analytic samples along one half (`dir = -1` left, `dir = +1` right) of the notch contour up to `maxLength`.
    static func notchSamples(_ notch: CGRect, radius: CGFloat = notchCornerRadius,
                             wing: CGFloat = notchWingLength, dir: CGFloat,
                             maxLength: CGFloat? = nil, steps: Int = 56) -> [NotchSample] {
        let wing = max(0, wing)
        let o = notchOutset
        let minX = notch.minX - o, maxX = notch.maxX + o
        let minY = notch.minY - o, topY = notch.maxY - notchTopWingInset
        let r = max(0, min(radius, (maxX - minX) / 2, topY - minY))
        let sr = max(0, min(notchShoulderRadius, wing, topY - minY - r))
        let mid = (minX + maxX) / 2
        let wallX = dir < 0 ? minX : maxX

        let l1 = max(0, (maxX - minX) / 2 - r)          // bottom horizontal
        let l2 = CGFloat.pi * r / 2                      // bottom corner quarter arc
        let l3 = max(0, (topY - sr) - (minY + r))        // vertical side wall
        let l4 = sr > 0 ? CGFloat.pi * sr / 2 : 0        // concave top shoulder quarter arc
        let l5 = wing                                    // horizontal wing along top edge
        let total = l1 + l2 + l3 + l4 + l5
        let limit = min(total, max(0, maxLength ?? total))
        guard limit > 0.01 else { return [] }
        let cornerEnd = l1 + l2

        func sample(at s: CGFloat) -> NotchSample {
            let pt: CGPoint
            let tangent: CGPoint
            if s <= l1 {
                pt = CGPoint(x: mid + dir * s, y: minY)
                tangent = CGPoint(x: dir, y: 0)
            } else if s <= l1 + l2, r > 0 {
                let t = (s - l1) / r // 0..pi/2
                let cx = wallX - dir * r
                let cy = minY + r
                pt = CGPoint(x: cx + dir * r * sin(t), y: cy - r * cos(t))
                tangent = CGPoint(x: dir * cos(t), y: sin(t))
            } else if s <= l1 + l2 + l3 {
                let d = s - l1 - l2
                pt = CGPoint(x: wallX, y: minY + r + d)
                tangent = CGPoint(x: 0, y: 1)
            } else if s <= l1 + l2 + l3 + l4, sr > 0 {
                let t = (s - l1 - l2 - l3) / sr // 0..pi/2
                let cx = wallX + dir * sr
                let cy = topY - sr
                pt = CGPoint(x: cx - dir * sr * cos(t), y: cy + sr * sin(t))
                tangent = CGPoint(x: dir * sin(t), y: cos(t))
            } else {
                let d = s - l1 - l2 - l3 - l4
                pt = CGPoint(x: wallX + dir * (sr + d), y: topY)
                tangent = CGPoint(x: dir, y: 0)
            }
            // Outward unit normal
            let normal = CGPoint(x: -tangent.y, y: tangent.x)
            let factor = notchWidthFactor(at: s, cornerEnd: cornerEnd, wallLength: l3, halfLength: total, wing: wing)
            return NotchSample(distance: s, point: pt, normal: normal, widthFactor: factor)
        }

        let n = max(12, steps)
        var out: [NotchSample] = []
        out.reserveCapacity(n + 1)
        for i in 0...n {
            let s = limit * CGFloat(i) / CGFloat(n)
            out.append(sample(at: s))
        }
        return out
    }

    /// Builds a single closed variable-width ribbon path for one half of the notch contour.
    static func taperedNotchRibbon(samples: [NotchSample], baseWidth: CGFloat) -> CGPath {
        let path = CGMutablePath()
        guard samples.count >= 2 else { return path }
        let leftPts = samples.map { s -> CGPoint in
            let hw = max(0.12, baseWidth * s.widthFactor * 0.5)
            return CGPoint(x: s.point.x + s.normal.x * hw, y: s.point.y + s.normal.y * hw)
        }
        let rightPts = samples.map { s -> CGPoint in
            let hw = max(0.12, baseWidth * s.widthFactor * 0.5)
            return CGPoint(x: s.point.x - s.normal.x * hw, y: s.point.y - s.normal.y * hw)
        }
        path.move(to: leftPts[0])
        for p in leftPts.dropFirst() { path.addLine(to: p) }
        // Tapered tip point at the end
        if let last = samples.last {
            path.addLine(to: last.point)
        }
        for p in rightPts.reversed() { path.addLine(to: p) }
        path.closeSubpath()
        return path
    }
}

// MARK: - Capture / arrival pulse

enum TopGlowPulse {
    /// The vermilion contour bloom alongside the Print LED.
    static let duration: TimeInterval = 0.6

    static func start(for kind: NotchAnimationKind) -> TimeInterval {
        // The ambient breath starts almost at once and is over in ~0.65 s.
        kind == .shutter ? 0.04 : 0.05
    }

    /// 0…1: a quick smooth rise, a short hold, a soft fade, dark outside
    /// its single 0.6 s window.
    static func level(at t: TimeInterval, kind: NotchAnimationKind) -> CGFloat {
        let k = (t - start(for: kind)) / duration
        guard k > 0, k < 1 else { return 0 }
        func smooth(_ x: Double) -> Double { let c = min(max(x, 0), 1); return c * c * (3 - 2 * c) }
        let v: Double
        if k < 0.22 { v = smooth(k / 0.22) } else if k < 0.4 { v = 1 } else { v = 1 - smooth((k - 0.4) / 0.6) }
        return CGFloat(v)
    }
}
