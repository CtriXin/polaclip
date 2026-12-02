import AppKit
import SwiftUI

// MARK: - Data Model (Normalized [0, 1] Coordinates — Resolution-Independent)

enum AnnotationTool: String, CaseIterable, Identifiable {
    case select
    case rect
    case arrow
    case pen
    case mosaic
    case text

    var id: String { rawValue }

    var title: String {
        switch self {
        case .select: return "选择"
        case .rect: return "红框"
        case .arrow: return "箭头"
        case .pen: return "画笔"
        case .mosaic: return "马赛克"
        case .text: return "文字"
        }
    }

    var symbol: String {
        switch self {
        case .select: return "cursorarrow"
        case .rect: return "rectangle"
        case .arrow: return "arrow.up.right"
        case .pen: return "scribble.variable"
        case .mosaic: return "checkerboard.rectangle"
        case .text: return "textformat"
        }
    }

    var shortcutHint: String {
        switch self {
        case .select: return "V"
        case .rect: return "1"
        case .arrow: return "2"
        case .pen: return "3"
        case .mosaic: return "4"
        case .text: return "5"
        }
    }
}

struct AnnotationColor: Equatable, Identifiable {
    let id: String
    let name: String
    let r: CGFloat
    let g: CGFloat
    let b: CGFloat

    var swiftUIColor: Color { Color(red: r, green: g, blue: b) }
    var cgColor: CGColor { NSColor(red: r, green: g, blue: b, alpha: 1.0).cgColor }

    static let vermilion = AnnotationColor(id: "vermilion", name: "朱红", r: 0.90, g: 0.28, b: 0.18)
    static let amber     = AnnotationColor(id: "amber",     name: "琥珀黄", r: 0.96, g: 0.65, b: 0.14)
    static let azure     = AnnotationColor(id: "azure",     name: "湖蓝", r: 0.18, g: 0.53, b: 0.87)
    static let white     = AnnotationColor(id: "white",     name: "纯白", r: 0.99, g: 0.99, b: 0.99)

    static let presets: [AnnotationColor] = [.vermilion, .amber, .azure, .white]
}

enum AnnotationStrokeWidth: String, CaseIterable, Identifiable {
    case thin
    case medium
    case thick

    var id: String { rawValue }

    /// Base stroke width in a 720px reference coordinate space.
    var referenceWidth: CGFloat {
        switch self {
        case .thin: return 2.4
        case .medium: return 4.0
        case .thick: return 6.4
        }
    }

    var dotDiameter: CGFloat {
        switch self {
        case .thin: return 5
        case .medium: return 7.5
        case .thick: return 10
        }
    }
}

enum AnnotationShapeKind: String, CaseIterable, Identifiable {
    case rectangle
    case square
    case ellipse
    case circle

    var id: String { rawValue }

    var title: String {
        switch self {
        case .rectangle: return "长方形"
        case .square: return "正方形"
        case .ellipse: return "椭圆"
        case .circle: return "正圆"
        }
    }

    var isOval: Bool { self == .ellipse || self == .circle }
    var locksEqualSides: Bool { self == .square || self == .circle }
}

enum AnnotationItem: Equatable, Identifiable {
    case rect(id: UUID, start: CGPoint, end: CGPoint, color: AnnotationColor, width: AnnotationStrokeWidth, shape: AnnotationShapeKind = .rectangle)
    case arrow(id: UUID, start: CGPoint, end: CGPoint, color: AnnotationColor, width: AnnotationStrokeWidth)
    case pen(id: UUID, points: [CGPoint], color: AnnotationColor, width: AnnotationStrokeWidth)
    case mosaic(id: UUID, start: CGPoint, end: CGPoint)
    case text(id: UUID, origin: CGPoint, content: String, color: AnnotationColor, width: AnnotationStrokeWidth, fontScale: CGFloat = 1.0, hasBackground: Bool = false)

    var id: UUID {
        switch self {
        case .rect(let id, _, _, _, _, _),
             .arrow(let id, _, _, _, _),
             .pen(let id, _, _, _),
             .mosaic(let id, _, _),
             .text(let id, _, _, _, _, _, _):
            return id
        }
    }
}

// MARK: - Pure Geometry & Full-Resolution Renderer (Testable, Zero Dependencies)

enum ImageAnnotationRenderer {

    /// Computes the display canvas size inside `maxCanvasSize` while strictly preserving
    /// the original image aspect ratio. Tiny images (e.g. 74×45) are uniformly zoomed up
    /// to 2.5× for comfortable annotation; thin banners (800×45) stay crisp 1:1 with zero stretch.
    static func fittedCanvasSize(imageSize: CGSize, maxCanvasSize: CGSize) -> CGSize {
        let imgW = max(1, imageSize.width)
        let imgH = max(1, imageSize.height)
        let maxW = max(1, maxCanvasSize.width)
        let maxH = max(1, maxCanvasSize.height)
        let fitScale = min(maxW / imgW, maxH / imgH)
        let comfortableUpScale = min(320 / imgW, 220 / imgH)
        let scale = min(fitScale, max(1.0, min(2.5, comfortableUpScale)))
        return CGSize(width: max(1, (imgW * scale).rounded()), height: max(1, (imgH * scale).rounded()))
    }

    /// Normalizes a view-space point into clamped `[0, 1] × [0, 1]` image coordinates.
    static func normalize(_ pt: CGPoint, in size: CGSize) -> CGPoint {
        guard size.width > 0, size.height > 0 else { return .zero }
        return CGPoint(
            x: min(max(pt.x / size.width, 0), 1),
            y: min(max(pt.y / size.height, 0), 1)
        )
    }

    /// Converts normalized `[0, 1]` rect endpoints into a non-negative rect in target `size`.
    static func denormalizedRect(start: CGPoint, end: CGPoint, in size: CGSize) -> CGRect {
        let x1 = start.x * size.width
        let y1 = start.y * size.height
        let x2 = end.x * size.width
        let y2 = end.y * size.height
        return CGRect(x: min(x1, x2), y: min(y1, y2), width: abs(x2 - x1), height: abs(y2 - y1))
    }

    /// Builds a fast, irreversible nearest-neighbor pixelated copy of `source` for 120fps live mosaic
    /// preview and full-res export. Zero CoreImage overhead.
    static func makePixelatedImage(from source: CGImage, blockFraction: CGFloat = 0.022) -> CGImage? {
        let w = source.width
        let h = source.height
        guard w >= 4, h >= 4 else { return source }
        let blockPx = max(6, Int((CGFloat(max(w, h)) * blockFraction).rounded()))
        let smallW = max(2, w / blockPx)
        let smallH = max(2, h / blockPx)
        let cs = CGColorSpaceCreateDeviceRGB()
        let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue

        guard let smallCtx = CGContext(
            data: nil, width: smallW, height: smallH,
            bitsPerComponent: 8, bytesPerRow: smallW * 4,
            space: cs, bitmapInfo: info
        ) else { return nil }
        smallCtx.interpolationQuality = .low
        smallCtx.draw(source, in: CGRect(x: 0, y: 0, width: smallW, height: smallH))
        guard let tiny = smallCtx.makeImage() else { return nil }

        guard let fullCtx = CGContext(
            data: nil, width: w, height: h,
            bitsPerComponent: 8, bytesPerRow: w * 4,
            space: cs, bitmapInfo: info
        ) else { return nil }
        fullCtx.interpolationQuality = .none
        fullCtx.draw(tiny, in: CGRect(x: 0, y: 0, width: w, height: h))
        return fullCtx.makeImage()
    }

    /// Photoshop-style Shift straight-line endpoint calculation in normalized coordinates:
    /// computes the pixel-space vector so aspect ratios never distort angles, gently snapping
    /// within ±7° of horizontal/vertical and ±5° of 45° diagonals while allowing any straight angle.
    static func straightLineEndpoint(from start: CGPoint, to end: CGPoint, in canvasSize: CGSize) -> CGPoint {
        guard canvasSize.width > 1, canvasSize.height > 1 else { return end }
        let p1 = CGPoint(x: start.x * canvasSize.width, y: start.y * canvasSize.height)
        let p2 = CGPoint(x: end.x * canvasSize.width, y: end.y * canvasSize.height)
        let dx = p2.x - p1.x
        let dy = p2.y - p1.y
        let dist = hypot(dx, dy)
        guard dist >= 1 else { return end }

        let deg = atan2(dy, dx) * 180.0 / .pi // -180...180
        let absDeg = abs(deg)
        var snapped = p2
        if absDeg <= 7.0 || abs(absDeg - 180.0) <= 7.0 {
            snapped = CGPoint(x: p2.x, y: p1.y)
        } else if abs(absDeg - 90.0) <= 7.0 {
            snapped = CGPoint(x: p1.x, y: p2.y)
        } else if abs(absDeg - 45.0) <= 5.0 || abs(absDeg - 135.0) <= 5.0 {
            let signX: CGFloat = dx >= 0 ? 1 : -1
            let signY: CGFloat = dy >= 0 ? 1 : -1
            let proj = (abs(dx) + abs(dy)) * 0.5
            snapped = CGPoint(x: p1.x + signX * proj, y: p1.y + signY * proj)
        }
        return normalize(snapped, in: canvasSize)
    }

    /// Constrains a box endpoint in pixel space so 1:1 squares and perfect circles never distort on non-square canvases.
    static func constrainedBoxEndpoint(from start: CGPoint, to end: CGPoint, in canvasSize: CGSize, lockEqualSides: Bool) -> CGPoint {
        guard lockEqualSides, canvasSize.width > 1, canvasSize.height > 1 else { return end }
        let p1 = CGPoint(x: start.x * canvasSize.width, y: start.y * canvasSize.height)
        let p2 = CGPoint(x: end.x * canvasSize.width, y: end.y * canvasSize.height)
        let dx = p2.x - p1.x
        let dy = p2.y - p1.y
        let side = max(abs(dx), abs(dy))
        let sx: CGFloat = dx >= 0 ? 1 : -1
        let sy: CGFloat = dy >= 0 ? 1 : -1
        let clampedX = min(max(p1.x + sx * side, 0), canvasSize.width)
        let clampedY = min(max(p1.y + sy * side, 0), canvasSize.height)
        let actualSide = min(abs(clampedX - p1.x), abs(clampedY - p1.y))
        let snapped = CGPoint(x: p1.x + sx * actualSide, y: p1.y + sy * actualSide)
        return normalize(snapped, in: canvasSize)
    }

    /// Photoshop / Figma-style Shift 45°-increment snapping for Arrow in pixel space
    /// (snaps strictly to 0°, 45°, 90°, 135°, 180° while preserving exact pixel length).
    static func snappedArrowEndpoint(from start: CGPoint, to end: CGPoint, in canvasSize: CGSize) -> CGPoint {
        guard canvasSize.width > 1, canvasSize.height > 1 else { return end }
        let p1 = CGPoint(x: start.x * canvasSize.width, y: start.y * canvasSize.height)
        let p2 = CGPoint(x: end.x * canvasSize.width, y: end.y * canvasSize.height)
        let dx = p2.x - p1.x
        let dy = p2.y - p1.y
        let dist = hypot(dx, dy)
        guard dist >= 1 else { return end }
        let step = CGFloat.pi / 4.0 // 45°
        let snappedAngle = (atan2(dy, dx) / step).rounded() * step
        let snapped = CGPoint(
            x: p1.x + cos(snappedAngle) * dist,
            y: p1.y + sin(snappedAngle) * dist
        )
        return normalize(snapped, in: canvasSize)
    }

    /// Unified font-size computation shared by preview, hit-testing, resize handles, and full-res export.
    static func textFontSize(width: AnnotationStrokeWidth, fontScale: CGFloat, scale: CGFloat) -> CGFloat {
        let clampedScale = min(max(fontScale, 0.55), 3.2)
        let base = 15.5 + (width.referenceWidth - 2.4) * 2.1
        return max(10 * scale, base * clampedScale * scale)
    }

    /// Unified bounding-box calculation for a text annotation in either preview or full-res space.
    static func textMetrics(
        origin: CGPoint,
        content: String,
        width: AnnotationStrokeWidth,
        fontScale: CGFloat,
        hasBackground: Bool,
        in canvasSize: CGSize,
        scale: CGFloat
    ) -> (textOrigin: CGPoint, boxRect: CGRect, fontSize: CGFloat)? {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let fontSize = textFontSize(width: width, fontScale: fontScale, scale: scale)
        let font = NSFont.systemFont(ofSize: fontSize, weight: .bold)
        let nsText = trimmed as NSString
        let textSize = nsText.size(withAttributes: [.font: font])
        let padX = (hasBackground ? 7.0 : 4.0) * scale
        let padY = (hasBackground ? 4.0 : 2.0) * scale
        let px = min(max(origin.x * canvasSize.width, padX), max(padX, canvasSize.width - textSize.width - padX))
        let py = min(max(origin.y * canvasSize.height, padY), max(padY, canvasSize.height - textSize.height - padY))
        let box = CGRect(x: px - padX, y: py - padY, width: textSize.width + padX * 2, height: textSize.height + padY * 2)
        return (CGPoint(x: px, y: py), box, fontSize)
    }

    /// Bounding rectangle for any annotation item in `canvasSize` coordinates (used for selection UI & handles).
    static func itemBounds(_ item: AnnotationItem, in canvasSize: CGSize, scale: CGFloat) -> CGRect? {
        switch item {
        case .rect(_, let s, let e, _, _, _), .mosaic(_, let s, let e):
            return denormalizedRect(start: s, end: e, in: canvasSize)
        case .arrow(_, let s, let e, _, _):
            return denormalizedRect(start: s, end: e, in: canvasSize)
        case .pen(_, let pts, _, _):
            guard let first = pts.first else { return nil }
            var minX = first.x * canvasSize.width
            var maxX = minX
            var minY = first.y * canvasSize.height
            var maxY = minY
            for p in pts.dropFirst() {
                let x = p.x * canvasSize.width
                let y = p.y * canvasSize.height
                minX = min(minX, x); maxX = max(maxX, x)
                minY = min(minY, y); maxY = max(maxY, y)
            }
            return CGRect(x: minX, y: minY, width: max(4, maxX - minX), height: max(4, maxY - minY))
        case .text(_, let origin, let content, _, let width, let fontScale, let hasBg):
            return textMetrics(
                origin: origin, content: content, width: width,
                fontScale: fontScale, hasBackground: hasBg, in: canvasSize, scale: scale
            )?.boxRect
        }
    }

    /// Distance from point `p` to line segment `a`-`b`.
    static func distanceToSegment(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x
        let dy = b.y - a.y
        let lenSq = dx * dx + dy * dy
        guard lenSq > 0.0001 else { return hypot(p.x - a.x, p.y - a.y) }
        let t = min(max(((p.x - a.x) * dx + (p.y - a.y) * dy) / lenSq, 0), 1)
        let proj = CGPoint(x: a.x + t * dx, y: a.y + t * dy)
        return hypot(p.x - proj.x, p.y - proj.y)
    }

    /// Topmost annotation hit-test in `canvasSize` coordinates.
    static func hitTestItem(at point: CGPoint, items: [AnnotationItem], in canvasSize: CGSize, scale: CGFloat) -> UUID? {
        for item in items.reversed() {
            switch item {
            case .text:
                if let box = itemBounds(item, in: canvasSize, scale: scale),
                   box.insetBy(dx: -8, dy: -8).contains(point) {
                    return item.id
                }
            case .rect(_, let s, let e, _, _, let shape):
                let r = denormalizedRect(start: s, end: e, in: canvasSize)
                if shape.isOval {
                    let rx = max(r.width * 0.5, 1)
                    let ry = max(r.height * 0.5, 1)
                    let dx = (point.x - r.midX) / rx
                    let dy = (point.y - r.midY) / ry
                    let normDist = hypot(dx, dy)
                    let tol = max(10.0 / min(rx, ry), 0.16)
                    if abs(normDist - 1.0) <= tol {
                        return item.id
                    }
                } else {
                    let outer = r.insetBy(dx: -9, dy: -9)
                    let inner = r.insetBy(dx: 10, dy: 10)
                    if outer.contains(point) && (inner.isNull || inner.width <= 0 || inner.height <= 0 || !inner.contains(point)) {
                        return item.id
                    }
                }
            case .mosaic(_, let s, let e):
                let r = denormalizedRect(start: s, end: e, in: canvasSize)
                if r.insetBy(dx: -6, dy: -6).contains(point) {
                    return item.id
                }
            case .arrow(_, let s, let e, _, _):
                let p1 = CGPoint(x: s.x * canvasSize.width, y: s.y * canvasSize.height)
                let p2 = CGPoint(x: e.x * canvasSize.width, y: e.y * canvasSize.height)
                if distanceToSegment(point, p1, p2) <= 13 {
                    return item.id
                }
            case .pen(_, let pts, _, _):
                guard pts.count >= 2 else { continue }
                for i in 1..<pts.count {
                    let a = CGPoint(x: pts[i - 1].x * canvasSize.width, y: pts[i - 1].y * canvasSize.height)
                    let b = CGPoint(x: pts[i].x * canvasSize.width, y: pts[i].y * canvasSize.height)
                    if distanceToSegment(point, a, b) <= 12 {
                        return item.id
                    }
                }
            }
        }
        return nil
    }

    /// Renders all vector annotations + mosaic blocks onto a full-resolution PNG matching `source` 1:1.
    static func renderAnnotatedPNG(source: CGImage, items: [AnnotationItem], pixelated: CGImage? = nil) -> Data? {
        guard let cg = renderAnnotatedCGImage(source: source, items: items, pixelated: pixelated) else { return nil }
        let rep = NSBitmapImageRep(cgImage: cg)
        return rep.representation(using: .png, properties: [:])
    }

    static func renderAnnotatedCGImage(source: CGImage, items: [AnnotationItem], pixelated: CGImage? = nil) -> CGImage? {
        let w = source.width
        let h = source.height
        guard w > 0, h > 0 else { return nil }

        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )
        guard let rep, let nsCtx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsCtx
        let cg = nsCtx.cgContext
        let fullRect = CGRect(x: 0, y: 0, width: w, height: h)

        // Draw original image in standard AppKit bottom-left coordinates first
        cg.draw(source, in: fullRect)

        // Flip into top-left coordinates to match SwiftUI Canvas 1:1
        cg.saveGState()
        cg.translateBy(x: 0, y: CGFloat(h))
        cg.scaleBy(x: 1, y: -1)

        let canvasSize = CGSize(width: w, height: h)
        let scale = max(0.75, CGFloat(max(w, h)) / 720.0)
        let mosaicSource = items.contains(where: { if case .mosaic = $0 { return true }; return false })
            ? (pixelated ?? makePixelatedImage(from: source))
            : nil

        for item in items {
            switch item {
            case .mosaic(_, let start, let end):
                guard let mImg = mosaicSource else { continue }
                let r = denormalizedRect(start: start, end: end, in: canvasSize)
                guard r.width >= 2, r.height >= 2 else { continue }
                cg.saveGState()
                cg.clip(to: r)
                // Un-flip inside clip so CGImage draws right-side up
                cg.translateBy(x: 0, y: CGFloat(h))
                cg.scaleBy(x: 1, y: -1)
                cg.draw(mImg, in: fullRect)
                cg.restoreGState()

            case .rect(_, let start, let end, let color, let width, let shape):
                let r = denormalizedRect(start: start, end: end, in: canvasSize)
                guard r.width >= 2, r.height >= 2 else { continue }
                let lw = width.referenceWidth * scale
                cg.saveGState()
                cg.setShadow(offset: CGSize(width: 0, height: 1 * scale), blur: 3 * scale, color: NSColor.black.withAlphaComponent(0.28).cgColor)
                cg.setStrokeColor(color.cgColor)
                cg.setLineWidth(lw)
                cg.setLineJoin(.round)
                if shape.isOval {
                    cg.strokeEllipse(in: r)
                } else {
                    let radius = min(4.0 * scale, min(r.width, r.height) * 0.25)
                    let path = CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil)
                    cg.addPath(path)
                    cg.strokePath()
                }
                cg.restoreGState()

            case .arrow(_, let start, let end, let color, let width):
                let p1 = CGPoint(x: start.x * canvasSize.width, y: start.y * canvasSize.height)
                let p2 = CGPoint(x: end.x * canvasSize.width, y: end.y * canvasSize.height)
                let dx = p2.x - p1.x
                let dy = p2.y - p1.y
                let dist = hypot(dx, dy)
                guard dist >= 4 else { continue }
                let lw = width.referenceWidth * scale
                let headLen = min(dist * 0.52, max(14 * scale, lw * 4.2))
                let headHalfW = headLen * 0.46
                let angle = atan2(dy, dx)
                let shaftEnd = CGPoint(
                    x: p2.x - cos(angle) * (headLen * 0.72),
                    y: p2.y - sin(angle) * (headLen * 0.72)
                )
                let leftWing = CGPoint(
                    x: p2.x - cos(angle) * headLen + sin(angle) * headHalfW,
                    y: p2.y - sin(angle) * headLen - cos(angle) * headHalfW
                )
                let rightWing = CGPoint(
                    x: p2.x - cos(angle) * headLen - sin(angle) * headHalfW,
                    y: p2.y - sin(angle) * headLen + cos(angle) * headHalfW
                )

                cg.saveGState()
                cg.setShadow(offset: CGSize(width: 0, height: 1 * scale), blur: 3 * scale, color: NSColor.black.withAlphaComponent(0.30).cgColor)
                cg.setStrokeColor(color.cgColor)
                cg.setFillColor(color.cgColor)
                cg.setLineWidth(lw)
                cg.setLineCap(.round)
                cg.beginPath()
                cg.move(to: p1)
                cg.addLine(to: shaftEnd)
                cg.strokePath()

                cg.beginPath()
                cg.move(to: p2)
                cg.addLine(to: leftWing)
                cg.addLine(to: rightWing)
                cg.closePath()
                cg.fillPath()
                cg.restoreGState()

            case .pen(_, let points, let color, let width):
                guard points.count >= 2 else { continue }
                let lw = width.referenceWidth * scale
                cg.saveGState()
                cg.setStrokeColor(color.cgColor)
                cg.setLineWidth(lw)
                cg.setLineCap(.round)
                cg.setLineJoin(.round)
                cg.beginPath()
                let first = CGPoint(x: points[0].x * canvasSize.width, y: points[0].y * canvasSize.height)
                cg.move(to: first)
                for i in 1..<points.count {
                    let prev = CGPoint(x: points[i - 1].x * canvasSize.width, y: points[i - 1].y * canvasSize.height)
                    let cur = CGPoint(x: points[i].x * canvasSize.width, y: points[i].y * canvasSize.height)
                    let mid = CGPoint(x: (prev.x + cur.x) * 0.5, y: (prev.y + cur.y) * 0.5)
                    cg.addQuadCurve(to: mid, control: prev)
                }
                if let last = points.last {
                    cg.addLine(to: CGPoint(x: last.x * canvasSize.width, y: last.y * canvasSize.height))
                }
                cg.strokePath()
                cg.restoreGState()

            case .text(_, let origin, let content, let color, let width, let fontScale, let hasBackground):
                let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty,
                      let metrics = textMetrics(
                        origin: origin, content: trimmed, width: width,
                        fontScale: fontScale, hasBackground: hasBackground,
                        in: canvasSize, scale: scale
                      ) else { continue }
                let font = NSFont.systemFont(ofSize: metrics.fontSize, weight: .bold)
                var attrs: [NSAttributedString.Key: Any] = [
                    .font: font,
                    .foregroundColor: NSColor(red: color.r, green: color.g, blue: color.b, alpha: 1.0),
                ]
                let nsText = trimmed as NSString

                if hasBackground {
                    cg.saveGState()
                    let pillPath = CGPath(roundedRect: metrics.boxRect, cornerWidth: 6 * scale, cornerHeight: 6 * scale, transform: nil)
                    cg.setFillColor(NSColor(red: 0.08, green: 0.08, blue: 0.09, alpha: 0.76).cgColor)
                    cg.addPath(pillPath)
                    cg.fillPath()
                    cg.restoreGState()
                } else {
                    let shadow = NSShadow()
                    shadow.shadowOffset = NSSize(width: 0, height: -1 * scale)
                    shadow.shadowBlurRadius = (color == .white ? 3.5 : 2.2) * scale
                    shadow.shadowColor = NSColor.black.withAlphaComponent(color == .white ? 0.65 : 0.34)
                    attrs[.shadow] = shadow
                }

                // Draw text right-side-up in flipped NSGraphicsContext coordinates
                let flippedNS = NSGraphicsContext(cgContext: cg, flipped: true)
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = flippedNS
                nsText.draw(at: metrics.textOrigin, withAttributes: attrs)
                NSGraphicsContext.restoreGraphicsState()
            }
        }

        cg.restoreGState()
        NSGraphicsContext.restoreGraphicsState()
        return rep.cgImage
    }
}

// MARK: - View Model

@MainActor
final class QuickAnnotatorModel: ObservableObject {
    @Published var tool: AnnotationTool = .rect {
        didSet {
            if tool != .pen { lastPenEndpoint = nil }
            if tool != .select && tool != .text { selectedItemID = nil }
        }
    }
    @Published var color: AnnotationColor = .vermilion
    @Published var strokeWidth: AnnotationStrokeWidth = .medium
    /// Active shape sub-tool for `.rect` (long-press / right-click to switch: rectangle / square / ellipse / circle).
    @Published var shapeKind: AnnotationShapeKind = .rectangle
    /// Text style: default false (clean borderless text with subtle drop shadow); toggleable to dark pill.
    @Published var textHasBackground: Bool = false
    /// Default font scale for newly placed text (and synchronized when selecting an existing text item).
    @Published var textFontScale: CGFloat = 1.0
    @Published var items: [AnnotationItem] = []
    @Published var draftItem: AnnotationItem? = nil
    @Published var selectedItemID: UUID? = nil
    @Published var isShiftPressed: Bool = false
    /// Clickable straight-line / angle-snap lock (alternates cleanly with holding physical Shift).
    @Published var straightLineLocked: Bool = false
    /// Floating style-options popover right below the toolbar (auto-collapses on canvas drag).
    @Published var showToolOptionsPopover: Bool = false

    private var undoStack: [[AnnotationItem]] = []

    var isStraightModeActive: Bool { isShiftPressed || straightLineLocked }

    var hasStyleOptionsForCurrentContext: Bool {
        switch tool {
        case .rect, .arrow, .pen, .text:
            return true
        case .mosaic:
            return false
        case .select:
            guard let sel = selectedItem else { return false }
            if case .mosaic = sel { return false }
            return true
        }
    }

    var isTextStyleContext: Bool {
        tool == .text || selectedTextItem != nil
    }

    func selectToolFromToolbar(_ t: AnnotationTool) {
        if pendingTextOrigin != nil { commitPendingText() }
        let supportsPopover = (t == .rect || t == .arrow || t == .pen || t == .text)
        if tool == t {
            if supportsPopover {
                showToolOptionsPopover.toggle()
            } else {
                showToolOptionsPopover = false
            }
        } else {
            tool = t
            showToolOptionsPopover = supportsPopover
        }
    }

    /// Last pen stroke endpoint (normalized) for Photoshop-style Shift+Click straight-line chaining.
    var lastPenEndpoint: CGPoint? = nil

    // Inline text placement / re-editing state
    @Published var pendingTextOrigin: CGPoint? = nil
    @Published var pendingTextDraft: String = ""
    @Published var editingTextItemID: UUID? = nil

    let sourceCGImage: CGImage
    let sourceNSImage: NSImage
    let pixelatedNSImage: NSImage?
    let pixelatedCGImage: CGImage?

    init(cgImage: CGImage) {
        self.sourceCGImage = cgImage
        let sz = NSSize(width: cgImage.width, height: cgImage.height)
        self.sourceNSImage = NSImage(cgImage: cgImage, size: sz)
        let pix = ImageAnnotationRenderer.makePixelatedImage(from: cgImage)
        self.pixelatedCGImage = pix
        self.pixelatedNSImage = pix.map { NSImage(cgImage: $0, size: sz) }
    }

    var selectedItem: AnnotationItem? {
        guard let id = selectedItemID else { return nil }
        return items.first(where: { $0.id == id })
    }

    var selectedTextItem: (id: UUID, fontScale: CGFloat, hasBackground: Bool, color: AnnotationColor, width: AnnotationStrokeWidth)? {
        guard case .text(let id, _, _, let c, let w, let fs, let bg) = selectedItem else { return nil }
        return (id, fs, bg, c, w)
    }

    var canUndo: Bool { !undoStack.isEmpty || !items.isEmpty }

    func pushUndoSnapshot() {
        undoStack.append(items)
        if undoStack.count > 60 { undoStack.removeFirst() }
    }

    func appendItem(_ item: AnnotationItem) {
        pushUndoSnapshot()
        items.append(item)
    }

    func undo() {
        if let prev = undoStack.popLast() {
            items = prev
            if let sel = selectedItemID, !items.contains(where: { $0.id == sel }) {
                selectedItemID = nil
            }
        } else if !items.isEmpty {
            items.removeLast()
            if let sel = selectedItemID, !items.contains(where: { $0.id == sel }) {
                selectedItemID = nil
            }
        }
        if case .pen(_, let pts, _, _) = items.last {
            lastPenEndpoint = pts.last
        } else {
            lastPenEndpoint = nil
        }
    }

    func clearAll() {
        if !items.isEmpty { pushUndoSnapshot() }
        items.removeAll()
        draftItem = nil
        selectedItemID = nil
        lastPenEndpoint = nil
        pendingTextOrigin = nil
        pendingTextDraft = ""
        editingTextItemID = nil
    }

    func deleteSelectedItem() {
        guard let id = selectedItemID, let idx = items.firstIndex(where: { $0.id == id }) else { return }
        pushUndoSnapshot()
        items.remove(at: idx)
        selectedItemID = nil
    }

    func selectItem(_ id: UUID?) {
        selectedItemID = id
        guard let item = selectedItem else { return }
        switch item {
        case .rect(_, _, _, let c, let w, let sh):
            color = c
            strokeWidth = w
            shapeKind = sh
        case .arrow(_, _, _, let c, let w),
             .pen(_, _, let c, let w):
            color = c
            strokeWidth = w
        case .text(_, _, _, let c, let w, let fs, let bg):
            color = c
            strokeWidth = w
            textFontScale = fs
            textHasBackground = bg
        case .mosaic:
            break
        }
    }

    func applyColor(_ newColor: AnnotationColor) {
        color = newColor
        guard let id = selectedItemID, let idx = items.firstIndex(where: { $0.id == id }) else { return }
        switch items[idx] {
        case .rect(let i, let s, let e, _, let w, let sh):
            pushUndoSnapshot()
            items[idx] = .rect(id: i, start: s, end: e, color: newColor, width: w, shape: sh)
        case .arrow(let i, let s, let e, _, let w):
            pushUndoSnapshot()
            items[idx] = .arrow(id: i, start: s, end: e, color: newColor, width: w)
        case .pen(let i, let pts, _, let w):
            pushUndoSnapshot()
            items[idx] = .pen(id: i, points: pts, color: newColor, width: w)
        case .text(let i, let o, let t, _, let w, let fs, let bg):
            pushUndoSnapshot()
            items[idx] = .text(id: i, origin: o, content: t, color: newColor, width: w, fontScale: fs, hasBackground: bg)
        case .mosaic:
            break
        }
    }

    func applyStrokeWidth(_ newWidth: AnnotationStrokeWidth) {
        strokeWidth = newWidth
        guard let id = selectedItemID, let idx = items.firstIndex(where: { $0.id == id }) else { return }
        switch items[idx] {
        case .rect(let i, let s, let e, let c, _, let sh):
            pushUndoSnapshot()
            items[idx] = .rect(id: i, start: s, end: e, color: c, width: newWidth, shape: sh)
        case .arrow(let i, let s, let e, let c, _):
            pushUndoSnapshot()
            items[idx] = .arrow(id: i, start: s, end: e, color: c, width: newWidth)
        case .pen(let i, let pts, let c, _):
            pushUndoSnapshot()
            items[idx] = .pen(id: i, points: pts, color: c, width: newWidth)
        case .text(let i, let o, let t, let c, _, let fs, let bg):
            pushUndoSnapshot()
            items[idx] = .text(id: i, origin: o, content: t, color: c, width: newWidth, fontScale: fs, hasBackground: bg)
        case .mosaic:
            break
        }
    }

    func toggleTextBackground() {
        textHasBackground.toggle()
        guard let id = selectedItemID,
              let idx = items.firstIndex(where: { $0.id == id }),
              case .text(let i, let o, let t, let c, let w, let fs, _) = items[idx] else { return }
        pushUndoSnapshot()
        items[idx] = .text(id: i, origin: o, content: t, color: c, width: w, fontScale: fs, hasBackground: textHasBackground)
    }

    var activeTextDisplayPointSize: Int {
        let fs = selectedTextItem?.fontScale ?? textFontScale
        let w = selectedTextItem?.width ?? strokeWidth
        return Int(ImageAnnotationRenderer.textFontSize(width: w, fontScale: fs, scale: 1.0).rounded())
    }

    func scaleSelectedText(by factor: CGFloat) {
        if let id = selectedItemID,
           let idx = items.firstIndex(where: { $0.id == id }),
           case .text(let i, let o, let t, let c, let w, let fs, let bg) = items[idx] {
            let next = min(max(fs * factor, 0.55), 3.2)
            guard abs(next - fs) > 0.005 else { return }
            pushUndoSnapshot()
            textFontScale = next
            items[idx] = .text(id: i, origin: o, content: t, color: c, width: w, fontScale: next, hasBackground: bg)
        } else {
            textFontScale = min(max(textFontScale * factor, 0.55), 3.2)
        }
    }

    func beginEditingTextItem(_ id: UUID) {
        guard let idx = items.firstIndex(where: { $0.id == id }),
              case .text(_, let origin, let content, let c, let w, let fs, let bg) = items[idx] else { return }
        color = c
        strokeWidth = w
        textFontScale = fs
        textHasBackground = bg
        editingTextItemID = id
        pendingTextOrigin = origin
        pendingTextDraft = content
        selectedItemID = id
    }

    func moveItem(id: UUID, fromSnapshot snapshot: AnnotationItem, dx: CGFloat, dy: CGFloat) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        func clampPt(_ p: CGPoint) -> CGPoint {
            CGPoint(x: min(max(p.x + dx, 0), 1), y: min(max(p.y + dy, 0), 1))
        }
        switch snapshot {
        case .rect(let i, let s, let e, let c, let w, let sh):
            items[idx] = .rect(id: i, start: clampPt(s), end: clampPt(e), color: c, width: w, shape: sh)
        case .arrow(let i, let s, let e, let c, let w):
            items[idx] = .arrow(id: i, start: clampPt(s), end: clampPt(e), color: c, width: w)
        case .mosaic(let i, let s, let e):
            items[idx] = .mosaic(id: i, start: clampPt(s), end: clampPt(e))
        case .pen(let i, let pts, let c, let w):
            items[idx] = .pen(id: i, points: pts.map(clampPt), color: c, width: w)
        case .text(let i, let o, let t, let c, let w, let fs, let bg):
            items[idx] = .text(id: i, origin: clampPt(o), content: t, color: c, width: w, fontScale: fs, hasBackground: bg)
        }
    }

    func resizeItem(id: UUID, fromSnapshot snapshot: AnnotationItem, toNormalized cur: CGPoint, handle: SelectionDragMode, origBounds: CGRect, canvasSize: CGSize) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        switch (snapshot, handle) {
        case (.text(let i, let o, let t, let c, let w, let origScale, let bg), .resizeBottomRight):
            let curPx = CGPoint(x: cur.x * canvasSize.width, y: cur.y * canvasSize.height)
            let origDiag = max(24, hypot(origBounds.width, origBounds.height))
            let newDx = max(14, curPx.x - origBounds.minX)
            let newDy = max(10, curPx.y - origBounds.minY)
            let ratio = hypot(newDx, newDy) / origDiag
            let nextScale = min(max(origScale * ratio, 0.55), 3.2)
            textFontScale = nextScale
            items[idx] = .text(id: i, origin: o, content: t, color: c, width: w, fontScale: nextScale, hasBackground: bg)
        case (.rect(let i, let s, let e, let c, let w, let sh), .resizeBottomRight):
            let topLeft = CGPoint(x: min(s.x, e.x), y: min(s.y, e.y))
            let endPt = ImageAnnotationRenderer.constrainedBoxEndpoint(
                from: topLeft, to: cur, in: canvasSize,
                lockEqualSides: sh.locksEqualSides || isShiftPressed
            )
            items[idx] = .rect(id: i, start: topLeft, end: endPt, color: c, width: w, shape: sh)
        case (.mosaic(let i, let s, let e), .resizeBottomRight):
            let topLeft = CGPoint(x: min(s.x, e.x), y: min(s.y, e.y))
            items[idx] = .mosaic(id: i, start: topLeft, end: cur)
        case (.arrow(let i, _, let e, let c, let w), .arrowStart):
            items[idx] = .arrow(id: i, start: cur, end: e, color: c, width: w)
        case (.arrow(let i, let s, _, let c, let w), .arrowEnd):
            items[idx] = .arrow(id: i, start: s, end: cur, color: c, width: w)
        default:
            break
        }
    }

    func commitPendingText() {
        guard let origin = pendingTextOrigin else { return }
        let trimmed = pendingTextDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if let editID = editingTextItemID, let idx = items.firstIndex(where: { $0.id == editID }) {
            if trimmed.isEmpty {
                pushUndoSnapshot()
                items.remove(at: idx)
                selectedItemID = nil
            } else if case .text(_, let origO, _, _, _, let fs, _) = items[idx] {
                pushUndoSnapshot()
                items[idx] = .text(id: editID, origin: origO, content: trimmed, color: color, width: strokeWidth, fontScale: fs, hasBackground: textHasBackground)
                selectedItemID = editID
            }
        } else if !trimmed.isEmpty {
            let newID = UUID()
            appendItem(.text(id: newID, origin: origin, content: trimmed, color: color, width: strokeWidth, fontScale: textFontScale, hasBackground: textHasBackground))
            selectedItemID = newID
        }
        pendingTextOrigin = nil
        pendingTextDraft = ""
        editingTextItemID = nil
    }

    func cancelPendingText() {
        pendingTextOrigin = nil
        pendingTextDraft = ""
        editingTextItemID = nil
    }

    func exportPNG() -> Data? {
        commitPendingText()
        return ImageAnnotationRenderer.renderAnnotatedPNG(
            source: sourceCGImage,
            items: items,
            pixelated: pixelatedCGImage
        )
    }
}

enum SelectionDragMode: Equatable {
    case move
    case resizeBottomRight
    case arrowStart
    case arrowEnd
}

// MARK: - Floating Darkroom Annotator Window Controller (Lazy, Zero Idle RAM)

@MainActor
final class ImageQuickAnnotatorWindow {
    static let shared = ImageQuickAnnotatorWindow()

    private final class KeyPanel: NSPanel {
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { true }
    }

    private var panel: KeyPanel?
    private var keyMonitor: Any?

    func present(url: URL, onSavePNG: @escaping (Data) -> Void, onToast: ((String, String, String?) -> Void)? = nil) {
        close()
        guard let data = try? Data(contentsOf: url),
              let src = CGImageSourceCreateWithData(data as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            onToast?("exclamationmark.triangle", "无法打开图片标注", "图片文件可能已过期")
            return
        }

        let model = QuickAnnotatorModel(cgImage: cgImage)
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main
        let vis = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)

        let toolbarH: CGFloat = 48
        let chromePad: CGFloat = 20
        let maxCanvasW = min(vis.width * 0.78, 1080) - chromePad * 2
        let maxCanvasH = min(vis.height * 0.78, 760) - toolbarH - chromePad * 2
        let imgW = CGFloat(cgImage.width)
        let imgH = CGFloat(cgImage.height)
        let fitted = ImageAnnotationRenderer.fittedCanvasSize(
            imageSize: CGSize(width: imgW, height: imgH),
            maxCanvasSize: CGSize(width: maxCanvasW, height: maxCanvasH)
        )
        let displayW = fitted.width
        let displayH = fitted.height

        let winW = max(670, displayW + chromePad * 2)
        let winH = max(320, displayH + toolbarH + chromePad * 2)
        let origin = CGPoint(
            x: (vis.midX - winW / 2).rounded(),
            y: (vis.midY - winH / 2).rounded()
        )

        let p = KeyPanel(
            contentRect: NSRect(origin: origin, size: CGSize(width: winW, height: winH)),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.isMovableByWindowBackground = true
        p.sharingType = PolaSettings.shared.windowSharingType

        let finish: () -> Void = { [weak self, weak model] in
            guard let self, let model else { return }
            let png = model.exportPNG()
            self.close()
            if let png {
                onSavePNG(png)
            }
        }
        let cancel: () -> Void = { [weak self] in
            self?.close()
        }

        let root = QuickAnnotatorView(
            model: model,
            canvasSize: CGSize(width: displayW, height: displayH),
            onCancel: cancel,
            onDone: finish
        )
        p.contentView = NSHostingView(rootView: root)
        p.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        panel = p

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self, weak model] event in
            guard let self, let model, self.panel?.isKeyWindow == true else { return event }
            let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let shiftDown = mods.contains(.shift)
            if model.isShiftPressed != shiftDown {
                model.isShiftPressed = shiftDown
            }
            if event.type == .flagsChanged { return event }

            // When typing inline text, only intercept Escape and Cmd+Enter
            if model.pendingTextOrigin != nil {
                if event.keyCode == 53 { // Esc
                    model.cancelPendingText()
                    return nil
                }
                if event.keyCode == 36 && mods.contains(.command) {
                    finish()
                    return nil
                }
                return event
            }

            if event.keyCode == 53 { // Esc
                if model.selectedItemID != nil {
                    model.selectedItemID = nil
                    return nil
                }
                self.close()
                return nil
            }
            if (event.keyCode == 51 || event.keyCode == 117), model.selectedItemID != nil { // Backspace / Forward Delete
                model.deleteSelectedItem()
                return nil
            }
            if event.keyCode == 36 || event.keyCode == 76 { // Return / Enter
                finish()
                return nil
            }
            if mods.contains(.command), event.charactersIgnoringModifiers?.lowercased() == "z" {
                model.undo()
                return nil
            }
            if mods.isEmpty, let ch = event.charactersIgnoringModifiers?.lowercased() {
                switch ch {
                case "v", "0": model.tool = .select; return nil
                case "1": model.tool = .rect; return nil
                case "o": model.tool = .rect; model.shapeKind = .circle; return nil
                case "2": model.tool = .arrow; return nil
                case "3": model.tool = .pen; return nil
                case "4": model.tool = .mosaic; return nil
                case "5": model.tool = .text; return nil
                default: break
                }
            }
            return event
        }
    }

    func close() {
        if let m = keyMonitor {
            NSEvent.removeMonitor(m)
            keyMonitor = nil
        }
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
    }
}

// MARK: - SwiftUI Darkroom Annotator View

struct QuickAnnotatorView: View {
    @ObservedObject var model: QuickAnnotatorModel
    let canvasSize: CGSize
    let onCancel: () -> Void
    let onDone: () -> Void

    @FocusState private var textFocused: Bool
    @State private var activeSelectionDrag: (id: UUID, mode: SelectionDragMode, snapshot: AnnotationItem, origBounds: CGRect, startNorm: CGPoint, pushedUndo: Bool)? = nil
    @State private var lastTextTapInfo: (id: UUID, at: Date)? = nil
    /// Classic desktop-studio long-press flyout submenu for tools with bottom-right corner triangles (.pen / .arrow).
    @State private var flyoutTool: AnnotationTool? = nil

    var body: some View {
        VStack(spacing: 0) {
            // Single-row fixed-height Leica darkroom studio toolbar (~450pt natural width)
            toolbar
                .padding(.horizontal, 12)
                .frame(height: 48)
                .background(Color(red: 0.115, green: 0.115, blue: 0.125))

            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(height: 1)

            // Interactive Canvas Stage + floating auto-collapsing tool-options popover
            ZStack {
                Color(red: 0.075, green: 0.075, blue: 0.085)
                canvasStage
                    .frame(width: canvasSize.width, height: canvasSize.height)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
                    )
                    .shadow(color: .black.opacity(0.45), radius: 14, y: 6)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .topLeading) {
                if model.showToolOptionsPopover && model.hasStyleOptionsForCurrentContext {
                    toolOptionsPopover
                        .padding(.top, 10)
                        .padding(.leading, 14)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
            .animation(.easeOut(duration: 0.15), value: model.showToolOptionsPopover)
        }
        .background(Color(red: 0.095, green: 0.095, blue: 0.105))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
        )
    }

    @ViewBuilder
    private func toolGlyph(for tool: AnnotationTool) -> some View {
        let straightActive = model.isStraightModeActive && model.tool == tool
        switch tool {
        case .select:
            Image(systemName: "cursorarrow")
                .font(.system(size: 13, weight: .semibold))
        case .rect:
            switch model.shapeKind {
            case .rectangle:
                RoundedRectangle(cornerRadius: 2.2, style: .continuous)
                    .stroke(lineWidth: 1.7)
                    .frame(width: 14, height: 9.5)
            case .square:
                RoundedRectangle(cornerRadius: 2.2, style: .continuous)
                    .stroke(lineWidth: 1.7)
                    .frame(width: 11.5, height: 11.5)
            case .ellipse:
                Ellipse()
                    .stroke(lineWidth: 1.7)
                    .frame(width: 14.5, height: 9.5)
            case .circle:
                Circle()
                    .stroke(lineWidth: 1.7)
                    .frame(width: 12.5, height: 12.5)
            }
        case .arrow:
            Image(systemName: straightActive ? "arrow.right" : "arrow.up.right")
                .font(.system(size: 13, weight: .semibold))
        case .pen:
            Image(systemName: straightActive ? "line.diagonal" : "scribble.variable")
                .font(.system(size: 13, weight: straightActive ? .bold : .semibold))
        case .mosaic:
            MosaicCheckerboardGlyph()
                .frame(width: 14, height: 14)
        case .text:
            Text("T")
                .font(.system(size: 14, weight: .bold, design: .serif))
        }
    }

    /// Tiny bottom-right corner triangle (like desktop graphics suites) indicating a Shift alternate mode.
    private struct ToolCornerIndicator: View {
        var body: some View {
            Path { p in
                p.move(to: CGPoint(x: 4.5, y: 0))
                p.addLine(to: CGPoint(x: 4.5, y: 4.5))
                p.addLine(to: CGPoint(x: 0, y: 4.5))
                p.closeSubpath()
            }
            .frame(width: 4.5, height: 4.5)
        }
    }

    /// Classic WeChat-style flush 4×4 alternating checkerboard mosaic icon (exact 3pt tiles inside a 14×14 frame).
    private struct MosaicCheckerboardGlyph: View {
        var body: some View {
            ZStack {
                Canvas { ctx, size in
                    let inset: CGFloat = 1.0
                    let gridRect = CGRect(x: inset, y: inset, width: size.width - inset * 2, height: size.height - inset * 2)
                    let cols = 4
                    let cellW = gridRect.width / CGFloat(cols)
                    let cellH = gridRect.height / CGFloat(cols)
                    for r in 0..<cols {
                        for c in 0..<cols where (r + c) % 2 == 0 {
                            let tile = CGRect(
                                x: gridRect.minX + CGFloat(c) * cellW,
                                y: gridRect.minY + CGFloat(r) * cellH,
                                width: cellW,
                                height: cellH
                            )
                            ctx.fill(Path(tile), with: .foreground)
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 2.5, style: .continuous))
                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                    .strokeBorder(lineWidth: 1.25)
            }
        }
    }

    private func toolButton(for t: AnnotationTool) -> some View {
        let active = model.tool == t
        let hasSubmenu = (t == .rect || t == .pen || t == .arrow)
        let helpCopy: String
        switch t {
        case .select:
            helpCopy = "选择指针（快捷键 V · 点选标注拖拽移动、拖角点缩放、双击文字重编辑、⌫ 删除）"
        case .rect:
            helpCopy = "框选（快捷键 1 / O · 长按或右键切换「长方形 / 正方形 / 椭圆 / 正圆」，按住 Shift 可临时锁 1:1）"
        case .pen:
            helpCopy = "画笔（快捷键 3 · 长按或右键弹出「自由画笔 / 直线」子菜单，或按住 Shift 键）"
        case .arrow:
            helpCopy = "箭头（快捷键 2 · 长按或右键弹出「自由箭头 / 45° 对齐」子菜单，或按住 Shift 键）"
        default:
            helpCopy = "\(t.title)（快捷键 \(t.shortcutHint)）"
        }
        let iconFace = ZStack {
            toolGlyph(for: t)
                .foregroundStyle(active ? Color.white : Color.white.opacity(0.76))
            if hasSubmenu {
                ToolCornerIndicator()
                    .foregroundStyle(active ? Color.white.opacity(0.82) : Color.white.opacity(0.36))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .padding(3)
            }
        }
        .frame(width: 30, height: 30)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(active ? Paper.vermilion : Color.clear)
        )
        .contentShape(Rectangle())

        return Group {
            if hasSubmenu {
                iconFace
                    .onTapGesture {
                        flyoutTool = nil
                        model.selectToolFromToolbar(t)
                    }
                    .onLongPressGesture(minimumDuration: 0.28) {
                        model.tool = t
                        model.showToolOptionsPopover = false
                        flyoutTool = t
                    }
                    .contextMenu {
                        if t == .rect {
                            ForEach(AnnotationShapeKind.allCases) { sh in
                                Button {
                                    model.tool = .rect
                                    model.shapeKind = sh
                                } label: {
                                    Text(sh.title)
                                }
                            }
                        } else if t == .pen {
                            Button {
                                model.tool = .pen
                                model.straightLineLocked = false
                            } label: {
                                Label("自由画笔", systemImage: "scribble.variable")
                            }
                            Button {
                                model.tool = .pen
                                model.straightLineLocked = true
                            } label: {
                                Label("直线 / 连线（Shift）", systemImage: "line.diagonal")
                            }
                        } else if t == .arrow {
                            Button {
                                model.tool = .arrow
                                model.straightLineLocked = false
                            } label: {
                                Label("自由箭头", systemImage: "arrow.up.right")
                            }
                            Button {
                                model.tool = .arrow
                                model.straightLineLocked = true
                            } label: {
                                Label("45° 对齐箭头（Shift）", systemImage: "arrow.right")
                            }
                        }
                    }
                    .popover(
                        isPresented: Binding(
                            get: { flyoutTool == t },
                            set: { open in if !open && flyoutTool == t { flyoutTool = nil } }
                        ),
                        arrowEdge: .bottom
                    ) {
                        toolSubmenuFlyout(for: t)
                    }
            } else {
                Button {
                    flyoutTool = nil
                    model.selectToolFromToolbar(t)
                } label: {
                    iconFace
                }
                .buttonStyle(.plain)
            }
        }
        .help(helpCopy)
    }

    @ViewBuilder
    private func toolSubmenuFlyout(for t: AnnotationTool) -> some View {
        if t == .rect {
            VStack(alignment: .leading, spacing: 3) {
                flyoutRow(icon: "rectangle", title: "长方形", shortcut: "1", selected: model.tool == .rect && model.shapeKind == .rectangle) {
                    model.tool = .rect; model.shapeKind = .rectangle; flyoutTool = nil
                }
                flyoutRow(icon: "square", title: "正方形（1:1）", shortcut: "Shift", selected: model.tool == .rect && model.shapeKind == .square) {
                    model.tool = .rect; model.shapeKind = .square; flyoutTool = nil
                }
                flyoutRow(icon: "oval", title: "椭圆", shortcut: "1", selected: model.tool == .rect && model.shapeKind == .ellipse) {
                    model.tool = .rect; model.shapeKind = .ellipse; flyoutTool = nil
                }
                flyoutRow(icon: "circle", title: "正圆（1:1）", shortcut: "O", selected: model.tool == .rect && model.shapeKind == .circle) {
                    model.tool = .rect; model.shapeKind = .circle; flyoutTool = nil
                }
            }
            .padding(6)
            .frame(width: 176)
            .background(Color(red: 0.14, green: 0.14, blue: 0.155))
        } else {
            let isPen = (t == .pen)
            let primaryTitle = isPen ? "自由画笔" : "自由箭头"
            let primaryIcon = isPen ? "scribble.variable" : "arrow.up.right"
            let primaryHint = isPen ? "3" : "2"
            let altTitle = isPen ? "直线 / 连线" : "45° 对齐箭头"
            let altIcon = isPen ? "line.diagonal" : "arrow.right"
            let altActive = model.tool == t && model.straightLineLocked
            let primaryActive = model.tool == t && !model.straightLineLocked

            VStack(alignment: .leading, spacing: 3) {
                flyoutRow(icon: primaryIcon, title: primaryTitle, shortcut: primaryHint, selected: primaryActive) {
                    model.tool = t
                    model.straightLineLocked = false
                    flyoutTool = nil
                }
                flyoutRow(icon: altIcon, title: altTitle, shortcut: "Shift", selected: altActive) {
                    model.tool = t
                    model.straightLineLocked = true
                    flyoutTool = nil
                }
            }
            .padding(6)
            .frame(width: 176)
            .background(Color(red: 0.14, green: 0.14, blue: 0.155))
        }
    }

    private func flyoutRow(icon: String, title: String, shortcut: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 16)
                    .foregroundStyle(selected ? .white : Color.white.opacity(0.78))
                Text(title)
                    .font(.system(size: 12, weight: selected ? .semibold : .medium))
                    .foregroundStyle(selected ? .white : Color.white.opacity(0.88))
                Spacer(minLength: 6)
                Text(shortcut)
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(selected ? Color.white.opacity(0.85) : Color.white.opacity(0.45))
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(selected ? Paper.vermilion : Color.white.opacity(0.05))
            )
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            // 5 crisp 30x30 icon-only tools inside a recessed darkroom capsule
            HStack(spacing: 2) {
                ForEach(AnnotationTool.allCases) { t in
                    toolButton(for: t)
                }
            }
            .padding(2)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.white.opacity(0.06))
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.75)
                    )
            )
            .fixedSize()

            Rectangle()
                .fill(Color.white.opacity(0.12))
                .frame(width: 1, height: 18)

            // Spacious single-row context strip: compact style trigger pill + Shift guide (only when Pen/Arrow)
            if model.hasStyleOptionsForCurrentContext {
                Button {
                    model.showToolOptionsPopover.toggle()
                } label: {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(model.color.swiftUIColor)
                            .frame(width: 11, height: 11)
                            .overlay(Circle().strokeBorder(Color.white.opacity(0.45), lineWidth: 0.8))
                        if model.isTextStyleContext {
                            Text("\(model.activeTextDisplayPointSize)")
                                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(Color.white.opacity(0.86))
                        } else {
                            Circle()
                                .fill(Color.white.opacity(0.85))
                                .frame(width: model.strokeWidth.dotDiameter * 0.72, height: model.strokeWidth.dotDiameter * 0.72)
                        }
                        Image(systemName: model.showToolOptionsPopover ? "chevron.up" : "chevron.down")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(Color.white.opacity(0.62))
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 26)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(model.showToolOptionsPopover ? Color.white.opacity(0.14) : Color.white.opacity(0.06))
                            .overlay(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .strokeBorder(model.showToolOptionsPopover ? Paper.vermilion.opacity(0.7) : Color.white.opacity(0.10), lineWidth: 0.8)
                            )
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)
                .fixedSize()
                .help(model.isTextStyleContext ? "展开/收起文字颜色、字号与底色设置" : "展开/收起颜色与线宽设置")
            }

            if model.tool == .rect {
                Button {
                    model.showToolOptionsPopover = false
                    flyoutTool = (flyoutTool == .rect ? nil : .rect)
                } label: {
                    HStack(spacing: 4) {
                        Text(model.shapeKind.title)
                            .font(.system(size: 10.5, weight: .semibold))
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(Color.white.opacity(0.62))
                    }
                    .foregroundStyle(Color.white.opacity(0.84))
                    .padding(.horizontal, 8)
                    .frame(height: 26)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(flyoutTool == .rect ? Paper.vermilion : Color.white.opacity(0.08))
                            .overlay(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .strokeBorder(flyoutTool == .rect ? Color.clear : Color.white.opacity(0.15), lineWidth: 0.7)
                            )
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)
                .fixedSize()
                .help("切换框选形状：长方形 / 正方形 / 椭圆 / 正圆（也可长按或右键点击框选图标）")
            } else if model.tool == .pen || model.tool == .arrow {
                let isArrow = model.tool == .arrow
                let active = model.isStraightModeActive
                Button {
                    model.straightLineLocked.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: isArrow ? "arrow.right" : "line.diagonal")
                            .font(.system(size: 9.5, weight: .bold))
                        Text(isArrow ? "Shift 对齐" : "Shift 直线")
                            .font(.system(size: 10.5, weight: .semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(active ? Color.white : Color.white.opacity(0.78))
                    .padding(.horizontal, 8)
                    .frame(height: 26)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(active ? Paper.vermilion : Color.white.opacity(0.08))
                            .overlay(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .strokeBorder(active ? Color.clear : Color.white.opacity(0.15), lineWidth: 0.7)
                            )
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)
                .fixedSize()
                .help(isArrow
                      ? "点击锁定角度对齐，或拖拽时按住键盘 Shift 键自动吸附 0° / 45° / 90°"
                      : "点击锁定直线模式，或画线时按住键盘 Shift 键临时变直线（支持 Shift+点击连线）")
            } else if model.tool == .mosaic {
                Text("拖选打码")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.58))
                    .lineLimit(1)
                    .fixedSize()
            } else if model.tool == .select && model.selectedItem == nil {
                Text("点选可移动 · 拖角点缩放 · ⌫ 删除")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.58))
                    .lineLimit(1)
                    .fixedSize()
            }

            Spacer(minLength: 12)

            // Action icons: Undo, Clear, Cancel, and crisp Done capsule
            HStack(spacing: 5) {
                Button { model.undo() } label: {
                    Image(systemName: "arrow.uturn.backward")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(model.canUndo ? Color.white.opacity(0.86) : Color.white.opacity(0.28))
                        .frame(width: 28, height: 28)
                        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.white.opacity(0.06)))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!model.canUndo)
                .help("撤销（⌘Z）")

                if model.canUndo {
                    Button { model.clearAll() } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.72))
                            .frame(width: 28, height: 28)
                            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.white.opacity(0.06)))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("清空全部标注")
                }

                Button(action: onCancel) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.72))
                        .frame(width: 28, height: 28)
                        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.white.opacity(0.06)))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("取消（Esc）")

                Button(action: onDone) {
                    HStack(spacing: 4) {
                        Image(systemName: "checkmark")
                            .font(.system(size: 10.5, weight: .bold))
                        Text("完成")
                            .font(.system(size: 12, weight: .bold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .frame(height: 28)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Paper.vermilion))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .fixedSize()
                .help("原分辨率导出并复制到剪贴板、保留原图同步到暗盒（Enter）")
            }
            .fixedSize()
        }
        .frame(maxWidth: .infinity)
    }

    /// Floating tool-options sub-bar hovered cleanly below the toolbar (auto-collapses on canvas drag).
    private var toolOptionsPopover: some View {
        HStack(spacing: 10) {
            // 4 high-contrast color swatches
            HStack(spacing: 6) {
                ForEach(AnnotationColor.presets) { c in
                    let selected = model.color == c
                    Button { model.applyColor(c) } label: {
                        ZStack {
                            Circle()
                                .fill(c.swiftUIColor)
                                .frame(width: 15, height: 15)
                            if selected {
                                Circle()
                                    .strokeBorder(Color.white, lineWidth: 2)
                                    .frame(width: 21, height: 21)
                            }
                        }
                        .frame(width: 22, height: 22)
                        .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help(c.name)
                }
            }

            Rectangle()
                .fill(Color.white.opacity(0.14))
                .frame(width: 1, height: 18)

            if model.isTextStyleContext {
                // Font-size stepper (A- [20] A+)
                HStack(spacing: 3) {
                    Button { model.scaleSelectedText(by: 0.88) } label: {
                        Text("A-")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(Color.white.opacity(0.88))
                            .frame(width: 26, height: 24)
                            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.white.opacity(0.08)))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("减小字号")

                    Text("\(model.activeTextDisplayPointSize)")
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Color.white.opacity(0.94))
                        .frame(minWidth: 24)

                    Button { model.scaleSelectedText(by: 1.14) } label: {
                        Text("A+")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(Color.white.opacity(0.88))
                            .frame(width: 26, height: 24)
                            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.white.opacity(0.08)))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("增大字号")
                }

                Rectangle()
                    .fill(Color.white.opacity(0.14))
                    .frame(width: 1, height: 18)

                let hasBg = model.selectedTextItem?.hasBackground ?? model.textHasBackground
                Button {
                    model.toggleTextBackground()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: hasBg ? "rectangle.fill" : "rectangle.dashed")
                            .font(.system(size: 10, weight: .semibold))
                        Text(hasBg ? "胶囊底" : "仅文字")
                            .font(.system(size: 11, weight: .semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(hasBg ? Color.white : Color.white.opacity(0.88))
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(hasBg ? Paper.vermilion : Color.white.opacity(0.09))
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(hasBg ? Color.clear : Color.white.opacity(0.16), lineWidth: 0.7)
                            )
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .help(hasBg ? "当前带深色底块，点击切换为「仅文字无底」" : "当前为仅文字无底，点击切换为「深色胶囊底」")
            } else {
                // Labeled stroke weights (细 / 中 / 粗)
                HStack(spacing: 4) {
                    ForEach(AnnotationStrokeWidth.allCases) { w in
                        let selected = model.strokeWidth == w
                        let label = w == .thin ? "细" : (w == .medium ? "中" : "粗")
                        Button { model.applyStrokeWidth(w) } label: {
                            HStack(spacing: 4) {
                                Circle()
                                    .fill(selected ? Color.white : Color.white.opacity(0.5))
                                    .frame(width: w.dotDiameter * 0.85, height: w.dotDiameter * 0.85)
                                Text(label)
                                    .font(.system(size: 10.5, weight: selected ? .bold : .medium))
                                    .foregroundStyle(selected ? Color.white : Color.white.opacity(0.72))
                            }
                            .padding(.horizontal, 7)
                            .frame(height: 24)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(selected ? Color.white.opacity(0.18) : Color.white.opacity(0.05))
                            )
                            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Rectangle()
                .fill(Color.white.opacity(0.12))
                .frame(width: 1, height: 16)

            Button {
                model.showToolOptionsPopover = false
            } label: {
                Image(systemName: "chevron.up")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Color.white.opacity(0.68))
                    .frame(width: 22, height: 22)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.white.opacity(0.06)))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("收起样式条（在画布上开始绘制时也会自动收起）")
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Color(red: 0.135, green: 0.135, blue: 0.15).opacity(0.96))
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.9)
                )
        )
        .shadow(color: .black.opacity(0.42), radius: 14, y: 6)
        .fixedSize()
    }

    private var canvasStage: some View {
        let allItems = model.items + (model.draftItem.map { [$0] } ?? [])
        let previewScale = max(0.55, max(canvasSize.width, canvasSize.height) / 720.0)

        return ZStack(alignment: .topLeading) {
            // Base image
            Image(nsImage: model.sourceNSImage)
                .resizable()
                .interpolation(.high)
                .frame(width: canvasSize.width, height: canvasSize.height)
                .allowsHitTesting(false)

            // Real-time pixelated mosaic regions clipped from precomputed pixelated image
            if let pixImg = model.pixelatedNSImage {
                ForEach(allItems) { item in
                    if case .mosaic(_, let start, let end) = item {
                        let r = ImageAnnotationRenderer.denormalizedRect(start: start, end: end, in: canvasSize)
                        Image(nsImage: pixImg)
                            .resizable()
                            .interpolation(.none)
                            .frame(width: canvasSize.width, height: canvasSize.height)
                            .clipShape(Rectangle().path(in: r))
                            .allowsHitTesting(false)
                    }
                }
            }

            // Crisp vector annotations layer (rects, arrows, freehand pen, committed text)
            Canvas { ctx, size in
                for item in allItems {
                    if let editID = model.editingTextItemID, item.id == editID { continue }
                    drawPreview(item: item, ctx: &ctx, size: size, scale: previewScale)
                }
                if let sel = model.selectedItem, model.editingTextItemID != sel.id {
                    drawSelectionOverlay(item: sel, ctx: &ctx, size: size, scale: previewScale)
                }
            }
            .allowsHitTesting(false)

            // Drag/tap gesture surface
            Color.clear
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            handleDragChanged(value, previewScale: previewScale)
                        }
                        .onEnded { value in
                            handleDragEnded(value, previewScale: previewScale)
                        }
                )

            // Inline text input popover right where user clicked
            if let origin = model.pendingTextOrigin {
                let px = min(max(origin.x * canvasSize.width, 8), max(8, canvasSize.width - 186))
                let py = min(max(origin.y * canvasSize.height, 8), max(8, canvasSize.height - 34))
                let fontSize = ImageAnnotationRenderer.textFontSize(width: model.strokeWidth, fontScale: model.textFontScale, scale: previewScale)
                TextField("输入标注文字，回车确认", text: $model.pendingTextDraft)
                    .textFieldStyle(.plain)
                    .font(.system(size: min(max(fontSize, 13), 26), weight: .bold))
                    .foregroundStyle(model.color.swiftUIColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .frame(width: 180)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(model.textHasBackground ? Color(red: 0.08, green: 0.08, blue: 0.09).opacity(0.84) : Color.black.opacity(0.18))
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(model.color.swiftUIColor.opacity(0.85), style: StrokeStyle(lineWidth: 1.2, dash: model.textHasBackground ? [] : [4, 2]))
                            )
                    )
                    .focused($textFocused)
                    .onSubmit { model.commitPendingText() }
                    .onAppear { textFocused = true }
                    .position(x: px + 90, y: py + 15)
            }
        }
    }

    private func detectSelectionDragStart(at point: CGPoint, previewScale: CGFloat) -> (id: UUID, mode: SelectionDragMode, snapshot: AnnotationItem, origBounds: CGRect)? {
        // 1. Check resize / endpoint handles of currently selected item first
        if let sel = model.selectedItem {
            switch sel {
            case .arrow(_, let s, let e, _, _):
                let p1 = CGPoint(x: s.x * canvasSize.width, y: s.y * canvasSize.height)
                let p2 = CGPoint(x: e.x * canvasSize.width, y: e.y * canvasSize.height)
                if hypot(point.x - p2.x, point.y - p2.y) <= 14 {
                    return (sel.id, .arrowEnd, sel, ImageAnnotationRenderer.denormalizedRect(start: s, end: e, in: canvasSize))
                }
                if hypot(point.x - p1.x, point.y - p1.y) <= 14 {
                    return (sel.id, .arrowStart, sel, ImageAnnotationRenderer.denormalizedRect(start: s, end: e, in: canvasSize))
                }
            case .text, .rect, .mosaic:
                if let bounds = ImageAnnotationRenderer.itemBounds(sel, in: canvasSize, scale: previewScale) {
                    let handlePt = CGPoint(x: bounds.maxX, y: bounds.maxY)
                    if hypot(point.x - handlePt.x, point.y - handlePt.y) <= 14 {
                        return (sel.id, .resizeBottomRight, sel, bounds)
                    }
                }
            case .pen:
                break
            }
        }
        // 2. Otherwise hit-test topmost item body to select + move
        if let hitID = ImageAnnotationRenderer.hitTestItem(at: point, items: model.items, in: canvasSize, scale: previewScale),
           let item = model.items.first(where: { $0.id == hitID }),
           let bounds = ImageAnnotationRenderer.itemBounds(item, in: canvasSize, scale: previewScale) {
            return (hitID, .move, item, bounds)
        }
        return nil
    }

    private func handleDragChanged(_ value: DragGesture.Value, previewScale: CGFloat) {
        if model.tool == .select || model.tool == .text {
            if model.pendingTextOrigin != nil {
                // Only commit when user actually clicks outside the active text field
                model.commitPendingText()
            }
            if activeSelectionDrag == nil {
                if let hit = detectSelectionDragStart(at: value.startLocation, previewScale: previewScale) {
                    // In Text tool, allow direct grab/resize of existing text items so users don't even have to switch tools!
                    let allowInTextTool: Bool = {
                        if case .text = hit.snapshot { return true }
                        return false
                    }()
                    if model.tool == .select || allowInTextTool {
                        model.selectItem(hit.id)
                        let startNorm = ImageAnnotationRenderer.normalize(value.startLocation, in: canvasSize)
                        activeSelectionDrag = (hit.id, hit.mode, hit.snapshot, hit.origBounds, startNorm, false)
                    }
                } else if model.tool == .select {
                    model.selectItem(nil)
                    model.showToolOptionsPopover = false
                }
            }

            if var drag = activeSelectionDrag {
                let travelPx = hypot(value.translation.width, value.translation.height)
                if travelPx >= 2.5 {
                    if model.showToolOptionsPopover {
                        model.showToolOptionsPopover = false
                    }
                    if !drag.pushedUndo {
                        model.pushUndoSnapshot()
                        drag.pushedUndo = true
                        activeSelectionDrag = drag
                    }
                    let curNorm = ImageAnnotationRenderer.normalize(value.location, in: canvasSize)
                    switch drag.mode {
                    case .move:
                        let dx = curNorm.x - drag.startNorm.x
                        let dy = curNorm.y - drag.startNorm.y
                        model.moveItem(id: drag.id, fromSnapshot: drag.snapshot, dx: dx, dy: dy)
                    case .resizeBottomRight, .arrowStart, .arrowEnd:
                        model.resizeItem(
                            id: drag.id,
                            fromSnapshot: drag.snapshot,
                            toNormalized: curNorm,
                            handle: drag.mode,
                            origBounds: drag.origBounds,
                            canvasSize: canvasSize
                        )
                    }
                }
            }
            return
        }

        if model.showToolOptionsPopover {
            model.showToolOptionsPopover = false
        }
        if model.pendingTextOrigin != nil { model.commitPendingText() }
        let start = ImageAnnotationRenderer.normalize(value.startLocation, in: canvasSize)
        let cur = ImageAnnotationRenderer.normalize(value.location, in: canvasSize)

        switch model.tool {
        case .rect:
            let shiftDown = model.isShiftPressed || NSEvent.modifierFlags.contains(.shift)
            let lockSquare = model.shapeKind.locksEqualSides || shiftDown
            let endPt = ImageAnnotationRenderer.constrainedBoxEndpoint(from: start, to: cur, in: canvasSize, lockEqualSides: lockSquare)
            model.draftItem = .rect(id: UUID(), start: start, end: endPt, color: model.color, width: model.strokeWidth, shape: model.shapeKind)
        case .arrow:
            let shiftDown = model.isStraightModeActive || NSEvent.modifierFlags.contains(.shift)
            let endPt = shiftDown ? ImageAnnotationRenderer.snappedArrowEndpoint(from: start, to: cur, in: canvasSize) : cur
            model.draftItem = .arrow(id: UUID(), start: start, end: endPt, color: model.color, width: model.strokeWidth)
        case .mosaic:
            model.draftItem = .mosaic(id: UUID(), start: start, end: cur)
        case .pen:
            let shiftDown = model.isStraightModeActive || NSEvent.modifierFlags.contains(.shift)
            if shiftDown {
                let anchor: CGPoint
                let draftID: UUID
                if case .pen(let id, let pts, _, _) = model.draftItem, let first = pts.first {
                    anchor = first
                    draftID = id
                } else {
                    anchor = start
                    draftID = UUID()
                }
                let snappedEnd = ImageAnnotationRenderer.straightLineEndpoint(from: anchor, to: cur, in: canvasSize)
                model.draftItem = .pen(id: draftID, points: [anchor, snappedEnd], color: model.color, width: model.strokeWidth)
            } else if case .pen(let id, var pts, let c, let w) = model.draftItem {
                if let last = pts.last, hypot(cur.x - last.x, cur.y - last.y) > 0.002 {
                    pts.append(cur)
                }
                model.draftItem = .pen(id: id, points: pts, color: c, width: w)
            } else {
                model.draftItem = .pen(id: UUID(), points: [start, cur], color: model.color, width: model.strokeWidth)
            }
        case .select, .text:
            break
        }
    }

    private func handleDragEnded(_ value: DragGesture.Value, previewScale: CGFloat) {
        let travelPx = hypot(value.translation.width, value.translation.height)
        if let drag = activeSelectionDrag {
            activeSelectionDrag = nil
            // Click (no drag) on an item opens its floating style options; double-click on text edits inline
            if travelPx < 4 {
                if case .text = drag.snapshot {
                    let now = Date()
                    if let prev = lastTextTapInfo, prev.id == drag.id, now.timeIntervalSince(prev.at) < 0.42 {
                        lastTextTapInfo = nil
                        model.showToolOptionsPopover = false
                        model.beginEditingTextItem(drag.id)
                        textFocused = true
                        return
                    } else {
                        lastTextTapInfo = (drag.id, now)
                    }
                }
                if model.hasStyleOptionsForCurrentContext {
                    model.showToolOptionsPopover = true
                }
            }
            return
        }

        if model.tool == .select {
            if travelPx < 4 {
                let hit = ImageAnnotationRenderer.hitTestItem(at: value.location, items: model.items, in: canvasSize, scale: previewScale)
                model.selectItem(hit)
                model.showToolOptionsPopover = (hit != nil && model.hasStyleOptionsForCurrentContext)
            }
            return
        }

        if model.tool == .text {
            if model.pendingTextOrigin != nil { model.commitPendingText() }
            model.selectItem(nil)
            model.editingTextItemID = nil
            model.showToolOptionsPopover = false
            model.pendingTextOrigin = ImageAnnotationRenderer.normalize(value.location, in: canvasSize)
            model.pendingTextDraft = ""
            textFocused = true
            return
        }

        let shiftDown = model.isStraightModeActive || NSEvent.modifierFlags.contains(.shift)
        let cur = ImageAnnotationRenderer.normalize(value.location, in: canvasSize)

        // Photoshop-style Shift+Click with Pen: connects a straight line from the previous stroke's endpoint.
        if model.tool == .pen, shiftDown, travelPx < 4, let prevEnd = model.lastPenEndpoint {
            model.draftItem = nil
            let snappedEnd = ImageAnnotationRenderer.straightLineEndpoint(from: prevEnd, to: cur, in: canvasSize)
            let segDist = hypot((snappedEnd.x - prevEnd.x) * canvasSize.width, (snappedEnd.y - prevEnd.y) * canvasSize.height)
            if segDist >= 4 {
                model.appendItem(.pen(id: UUID(), points: [prevEnd, snappedEnd], color: model.color, width: model.strokeWidth))
                model.lastPenEndpoint = snappedEnd
            }
            return
        }

        guard let draft = model.draftItem else { return }
        model.draftItem = nil

        switch draft {
        case .rect(_, let s, let e, _, _, _), .mosaic(_, let s, let e):
            let r = ImageAnnotationRenderer.denormalizedRect(start: s, end: e, in: canvasSize)
            if r.width >= 4 && r.height >= 4 { model.appendItem(draft) }
        case .arrow(_, let s, let e, _, _):
            let dist = hypot((e.x - s.x) * canvasSize.width, (e.y - s.y) * canvasSize.height)
            if dist >= 6 { model.appendItem(draft) }
        case .pen(_, let pts, _, _):
            if pts.count >= 2 {
                model.appendItem(draft)
                model.lastPenEndpoint = pts.last
            }
        case .text:
            break
        }
    }

    private func drawSelectionOverlay(item: AnnotationItem, ctx: inout GraphicsContext, size: CGSize, scale: CGFloat) {
        let handleRadius: CGFloat = 5.5
        func drawHandle(at pt: CGPoint) {
            let circle = Path(ellipseIn: CGRect(x: pt.x - handleRadius, y: pt.y - handleRadius, width: handleRadius * 2, height: handleRadius * 2))
            ctx.fill(circle, with: .color(.white))
            ctx.stroke(circle, with: .color(Paper.vermilion), style: StrokeStyle(lineWidth: 2))
        }

        switch item {
        case .arrow(_, let s, let e, _, _):
            let p1 = CGPoint(x: s.x * size.width, y: s.y * size.height)
            let p2 = CGPoint(x: e.x * size.width, y: e.y * size.height)
            var guide = Path()
            guide.move(to: p1); guide.addLine(to: p2)
            ctx.stroke(guide, with: .color(.white.opacity(0.55)), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            drawHandle(at: p1)
            drawHandle(at: p2)
        case .text, .rect, .mosaic:
            guard let bounds = ImageAnnotationRenderer.itemBounds(item, in: size, scale: scale) else { return }
            let outline = bounds.insetBy(dx: -3, dy: -3)
            let rectPath = Path(roundedRect: outline, cornerRadius: 5)
            ctx.stroke(rectPath, with: .color(Color.white.opacity(0.92)), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
            ctx.stroke(rectPath, with: .color(Paper.vermilion.opacity(0.95)), style: StrokeStyle(lineWidth: 1.1, dash: [4, 3], dashPhase: 4))
            drawHandle(at: CGPoint(x: bounds.maxX, y: bounds.maxY))
        case .pen:
            guard let bounds = ImageAnnotationRenderer.itemBounds(item, in: size, scale: scale) else { return }
            let outline = bounds.insetBy(dx: -4, dy: -4)
            ctx.stroke(Path(roundedRect: outline, cornerRadius: 5), with: .color(Paper.vermilion.opacity(0.9)), style: StrokeStyle(lineWidth: 1.2, dash: [4, 3]))
        }
    }

    private func drawPreview(item: AnnotationItem, ctx: inout GraphicsContext, size: CGSize, scale: CGFloat) {
        switch item {
        case .mosaic(_, let start, let end):
            // Subtle dashed outline while actively dragging a mosaic box
            if model.draftItem?.id == item.id {
                let r = ImageAnnotationRenderer.denormalizedRect(start: start, end: end, in: size)
                ctx.stroke(
                    Path(r),
                    with: .color(.white.opacity(0.85)),
                    style: StrokeStyle(lineWidth: 1.2, dash: [4, 3])
                )
            }
        case .rect(_, let start, let end, let color, let width, let shape):
            let r = ImageAnnotationRenderer.denormalizedRect(start: start, end: end, in: size)
            guard r.width >= 2, r.height >= 2 else { return }
            let lw = width.referenceWidth * scale
            if shape.isOval {
                ctx.stroke(
                    Path(ellipseIn: r),
                    with: .color(color.swiftUIColor),
                    style: StrokeStyle(lineWidth: lw)
                )
            } else {
                let cr = min(4 * scale, min(r.width, r.height) * 0.25)
                ctx.stroke(
                    Path(roundedRect: r, cornerRadius: cr),
                    with: .color(color.swiftUIColor),
                    style: StrokeStyle(lineWidth: lw, lineJoin: .round)
                )
            }
        case .arrow(_, let start, let end, let color, let width):
            let p1 = CGPoint(x: start.x * size.width, y: start.y * size.height)
            let p2 = CGPoint(x: end.x * size.width, y: end.y * size.height)
            let dx = p2.x - p1.x
            let dy = p2.y - p1.y
            let dist = hypot(dx, dy)
            guard dist >= 4 else { return }
            let lw = width.referenceWidth * scale
            let headLen = min(dist * 0.52, max(14 * scale, lw * 4.2))
            let headHalfW = headLen * 0.46
            let angle = atan2(dy, dx)
            let shaftEnd = CGPoint(
                x: p2.x - cos(angle) * (headLen * 0.72),
                y: p2.y - sin(angle) * (headLen * 0.72)
            )
            let leftWing = CGPoint(
                x: p2.x - cos(angle) * headLen + sin(angle) * headHalfW,
                y: p2.y - sin(angle) * headLen - cos(angle) * headHalfW
            )
            let rightWing = CGPoint(
                x: p2.x - cos(angle) * headLen - sin(angle) * headHalfW,
                y: p2.y - sin(angle) * headLen + cos(angle) * headHalfW
            )
            var shaft = Path()
            shaft.move(to: p1)
            shaft.addLine(to: shaftEnd)
            ctx.stroke(shaft, with: .color(color.swiftUIColor), style: StrokeStyle(lineWidth: lw, lineCap: .round))

            var head = Path()
            head.move(to: p2)
            head.addLine(to: leftWing)
            head.addLine(to: rightWing)
            head.closeSubpath()
            ctx.fill(head, with: .color(color.swiftUIColor))

        case .pen(_, let points, let color, let width):
            guard points.count >= 2 else { return }
            let lw = width.referenceWidth * scale
            var path = Path()
            let first = CGPoint(x: points[0].x * size.width, y: points[0].y * size.height)
            path.move(to: first)
            for i in 1..<points.count {
                let prev = CGPoint(x: points[i - 1].x * size.width, y: points[i - 1].y * size.height)
                let cur = CGPoint(x: points[i].x * size.width, y: points[i].y * size.height)
                let mid = CGPoint(x: (prev.x + cur.x) * 0.5, y: (prev.y + cur.y) * 0.5)
                path.addQuadCurve(to: mid, control: prev)
            }
            if let last = points.last {
                path.addLine(to: CGPoint(x: last.x * size.width, y: last.y * size.height))
            }
            ctx.stroke(path, with: .color(color.swiftUIColor), style: StrokeStyle(lineWidth: lw, lineCap: .round, lineJoin: .round))

        case .text(_, let origin, let content, let color, let width, let fontScale, let hasBackground):
            let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  let metrics = ImageAnnotationRenderer.textMetrics(
                    origin: origin, content: trimmed, width: width,
                    fontScale: fontScale, hasBackground: hasBackground,
                    in: size, scale: scale
                  ) else { return }
            let resolved = ctx.resolve(
                Text(trimmed)
                    .font(.system(size: metrics.fontSize, weight: .bold))
                    .foregroundStyle(color.swiftUIColor)
            )
            if hasBackground {
                ctx.fill(
                    Path(roundedRect: metrics.boxRect, cornerRadius: 6 * scale),
                    with: .color(Color(red: 0.08, green: 0.08, blue: 0.09).opacity(0.76))
                )
                ctx.draw(resolved, at: metrics.textOrigin, anchor: .topLeading)
            } else {
                var shadowed = ctx
                shadowed.addFilter(
                    .shadow(
                        color: Color.black.opacity(color == .white ? 0.65 : 0.32),
                        radius: (color == .white ? 3.2 : 1.8) * scale,
                        x: 0,
                        y: 1 * scale
                    )
                )
                shadowed.draw(resolved, at: metrics.textOrigin, anchor: .topLeading)
            }
        }
    }
}
