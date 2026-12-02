import AppKit
import SwiftUI

// MARK: - Data Model (Normalized [0, 1] Coordinates — Resolution-Independent)

enum AnnotationTool: String, CaseIterable, Identifiable {
    case rect
    case arrow
    case pen
    case mosaic
    case text

    var id: String { rawValue }

    var title: String {
        switch self {
        case .rect: return "红框"
        case .arrow: return "箭头"
        case .pen: return "画笔"
        case .mosaic: return "马赛克"
        case .text: return "文字"
        }
    }

    var symbol: String {
        switch self {
        case .rect: return "rectangle"
        case .arrow: return "arrow.up.right"
        case .pen: return "scribble.variable"
        case .mosaic: return "checkerboard.rectangle"
        case .text: return "textformat"
        }
    }

    var shortcutHint: String {
        switch self {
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

enum AnnotationItem: Equatable, Identifiable {
    case rect(id: UUID, start: CGPoint, end: CGPoint, color: AnnotationColor, width: AnnotationStrokeWidth)
    case arrow(id: UUID, start: CGPoint, end: CGPoint, color: AnnotationColor, width: AnnotationStrokeWidth)
    case pen(id: UUID, points: [CGPoint], color: AnnotationColor, width: AnnotationStrokeWidth)
    case mosaic(id: UUID, start: CGPoint, end: CGPoint)
    case text(id: UUID, origin: CGPoint, content: String, color: AnnotationColor, width: AnnotationStrokeWidth)

    var id: UUID {
        switch self {
        case .rect(let id, _, _, _, _),
             .arrow(let id, _, _, _, _),
             .pen(let id, _, _, _),
             .mosaic(let id, _, _),
             .text(let id, _, _, _, _):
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

            case .rect(_, let start, let end, let color, let width):
                let r = denormalizedRect(start: start, end: end, in: canvasSize)
                guard r.width >= 2, r.height >= 2 else { continue }
                let lw = width.referenceWidth * scale
                let radius = min(4.0 * scale, min(r.width, r.height) * 0.25)
                let path = CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil)
                cg.saveGState()
                cg.setShadow(offset: CGSize(width: 0, height: 1 * scale), blur: 3 * scale, color: NSColor.black.withAlphaComponent(0.28).cgColor)
                cg.setStrokeColor(color.cgColor)
                cg.setLineWidth(lw)
                cg.setLineJoin(.round)
                cg.addPath(path)
                cg.strokePath()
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

            case .text(_, let origin, let content, let color, let width):
                let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                let fontSize = (15.5 + (width.referenceWidth - 2.4) * 2.1) * scale
                let font = NSFont.systemFont(ofSize: fontSize, weight: .bold)
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: font,
                    .foregroundColor: NSColor(red: color.r, green: color.g, blue: color.b, alpha: 1.0),
                ]
                let nsText = trimmed as NSString
                let textSize = nsText.size(withAttributes: attrs)
                let padX = 7 * scale
                let padY = 4 * scale
                let px = min(max(origin.x * canvasSize.width, padX), max(padX, canvasSize.width - textSize.width - padX))
                let py = min(max(origin.y * canvasSize.height, padY), max(padY, canvasSize.height - textSize.height - padY))
                let pillRect = CGRect(x: px - padX, y: py - padY, width: textSize.width + padX * 2, height: textSize.height + padY * 2)

                cg.saveGState()
                let pillPath = CGPath(roundedRect: pillRect, cornerWidth: 6 * scale, cornerHeight: 6 * scale, transform: nil)
                cg.setFillColor(NSColor(red: 0.08, green: 0.08, blue: 0.09, alpha: 0.76).cgColor)
                cg.addPath(pillPath)
                cg.fillPath()
                cg.restoreGState()

                // Draw text right-side-up in flipped NSGraphicsContext coordinates
                let flippedNS = NSGraphicsContext(cgContext: cg, flipped: true)
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = flippedNS
                nsText.draw(at: CGPoint(x: px, y: py), withAttributes: attrs)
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
        }
    }
    @Published var color: AnnotationColor = .vermilion
    @Published var strokeWidth: AnnotationStrokeWidth = .medium
    @Published var items: [AnnotationItem] = []
    @Published var draftItem: AnnotationItem? = nil
    @Published var isShiftPressed: Bool = false
    /// Clickable straight-line / angle-snap lock (alternates cleanly with holding physical Shift).
    @Published var straightLineLocked: Bool = false

    var isStraightModeActive: Bool { isShiftPressed || straightLineLocked }

    /// Last pen stroke endpoint (normalized) for Photoshop-style Shift+Click straight-line chaining.
    var lastPenEndpoint: CGPoint? = nil

    // Inline text placement state
    @Published var pendingTextOrigin: CGPoint? = nil
    @Published var pendingTextDraft: String = ""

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

    var canUndo: Bool { !items.isEmpty }

    func undo() {
        guard !items.isEmpty else { return }
        items.removeLast()
        if case .pen(_, let pts, _, _) = items.last {
            lastPenEndpoint = pts.last
        } else {
            lastPenEndpoint = nil
        }
    }

    func clearAll() {
        items.removeAll()
        draftItem = nil
        lastPenEndpoint = nil
        pendingTextOrigin = nil
        pendingTextDraft = ""
    }

    func commitPendingText() {
        guard let origin = pendingTextOrigin else { return }
        let trimmed = pendingTextDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            items.append(.text(id: UUID(), origin: origin, content: trimmed, color: color, width: strokeWidth))
        }
        pendingTextOrigin = nil
        pendingTextDraft = ""
    }

    func cancelPendingText() {
        pendingTextOrigin = nil
        pendingTextDraft = ""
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

        let winW = max(610, displayW + chromePad * 2)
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
                self.close()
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
            if mods.isEmpty, let ch = event.charactersIgnoringModifiers {
                switch ch {
                case "1": model.tool = .rect; return nil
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

            // Interactive Canvas Stage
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
        case .rect:
            RoundedRectangle(cornerRadius: 2.2, style: .continuous)
                .stroke(lineWidth: 1.7)
                .frame(width: 13, height: 10)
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
        let hasShiftMode = (t == .pen || t == .arrow)
        let helpCopy: String
        switch t {
        case .pen:
            helpCopy = "画笔（快捷键 3 · 点击右侧「Shift 直线」或按住 Shift 键画直线 / 连线）"
        case .arrow:
            helpCopy = "箭头（快捷键 2 · 点击右侧「Shift 对齐」或按住 Shift 键吸附 0°/45°/90°）"
        default:
            helpCopy = "\(t.title)（快捷键 \(t.shortcutHint)）"
        }
        return Button {
            if model.pendingTextOrigin != nil { model.commitPendingText() }
            model.tool = t
        } label: {
            ZStack {
                toolGlyph(for: t)
                    .foregroundStyle(active ? Color.white : Color.white.opacity(0.76))
                if hasShiftMode {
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
        }
        .buttonStyle(.plain)
        .help(helpCopy)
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

            // 4 high-contrast colors + 3 stroke weights (compact & strictly single-row)
            if model.tool != .mosaic {
                HStack(spacing: 5) {
                    ForEach(AnnotationColor.presets) { c in
                        let selected = model.color == c
                        Button { model.color = c } label: {
                            ZStack(alignment: .center) {
                                Circle()
                                    .fill(c.swiftUIColor)
                                    .frame(width: 14, height: 14)
                                if selected {
                                    Circle()
                                        .strokeBorder(Color.white, lineWidth: 2)
                                        .frame(width: 20, height: 20)
                                }
                            }
                            .frame(width: 20, height: 20)
                            .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .help(c.name)
                    }
                }
                .fixedSize()

                HStack(spacing: 3) {
                    ForEach(AnnotationStrokeWidth.allCases) { w in
                        let selected = model.strokeWidth == w
                        Button { model.strokeWidth = w } label: {
                            Circle()
                                .fill(selected ? Color.white : Color.white.opacity(0.42))
                                .frame(width: w.dotDiameter, height: w.dotDiameter)
                                .frame(width: 20, height: 20)
                                .background(
                                    Circle().fill(selected ? Color.white.opacity(0.16) : Color.clear)
                                )
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .fixedSize()

                if model.tool == .pen || model.tool == .arrow {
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
                        .foregroundStyle(active ? Color.white : Color.white.opacity(0.76))
                        .padding(.horizontal, 7.5)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(active ? Paper.vermilion : Color.white.opacity(0.09))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .strokeBorder(active ? Color.clear : Color.white.opacity(0.16), lineWidth: 0.7)
                                )
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                    .help(isArrow
                          ? "点击锁定角度对齐，或拖拽时按住键盘 Shift 键自动吸附 0° / 45° / 90°"
                          : "点击锁定直线模式，或画线时按住键盘 Shift 键临时变直线（支持 Shift+点击连线）")
                }
            } else {
                Text("拖选打码")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.62))
                    .lineLimit(1)
                    .fixedSize()
            }

            Spacer(minLength: 8)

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
                    drawPreview(item: item, ctx: &ctx, size: size, scale: previewScale)
                }
            }
            .allowsHitTesting(false)

            // Drag/tap gesture surface
            Color.clear
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            handleDragChanged(value)
                        }
                        .onEnded { value in
                            handleDragEnded(value)
                        }
                )

            // Inline text input popover right where user clicked
            if let origin = model.pendingTextOrigin {
                let px = min(max(origin.x * canvasSize.width, 8), max(8, canvasSize.width - 176))
                let py = min(max(origin.y * canvasSize.height, 8), max(8, canvasSize.height - 34))
                TextField("输入标注文字，回车确认", text: $model.pendingTextDraft)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundStyle(model.color.swiftUIColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .frame(width: 170)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color(red: 0.08, green: 0.08, blue: 0.09).opacity(0.88))
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(model.color.swiftUIColor.opacity(0.85), lineWidth: 1.2)
                            )
                    )
                    .focused($textFocused)
                    .onSubmit { model.commitPendingText() }
                    .onAppear { textFocused = true }
                    .position(x: px + 85, y: py + 15)
            }
        }
    }

    private func handleDragChanged(_ value: DragGesture.Value) {
        if model.tool == .text { return }
        if model.pendingTextOrigin != nil { model.commitPendingText() }
        let start = ImageAnnotationRenderer.normalize(value.startLocation, in: canvasSize)
        let cur = ImageAnnotationRenderer.normalize(value.location, in: canvasSize)

        switch model.tool {
        case .rect:
            model.draftItem = .rect(id: UUID(), start: start, end: cur, color: model.color, width: model.strokeWidth)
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
        case .text:
            break
        }
    }

    private func handleDragEnded(_ value: DragGesture.Value) {
        if model.tool == .text {
            if model.pendingTextOrigin != nil { model.commitPendingText() }
            model.pendingTextOrigin = ImageAnnotationRenderer.normalize(value.location, in: canvasSize)
            model.pendingTextDraft = ""
            textFocused = true
            return
        }
        let shiftDown = model.isStraightModeActive || NSEvent.modifierFlags.contains(.shift)
        let cur = ImageAnnotationRenderer.normalize(value.location, in: canvasSize)
        let travelPx = hypot(value.translation.width, value.translation.height)

        // Photoshop-style Shift+Click with Pen: connects a straight line from the previous stroke's endpoint.
        if model.tool == .pen, shiftDown, travelPx < 4, let prevEnd = model.lastPenEndpoint {
            model.draftItem = nil
            let snappedEnd = ImageAnnotationRenderer.straightLineEndpoint(from: prevEnd, to: cur, in: canvasSize)
            let segDist = hypot((snappedEnd.x - prevEnd.x) * canvasSize.width, (snappedEnd.y - prevEnd.y) * canvasSize.height)
            if segDist >= 4 {
                model.items.append(.pen(id: UUID(), points: [prevEnd, snappedEnd], color: model.color, width: model.strokeWidth))
                model.lastPenEndpoint = snappedEnd
            }
            return
        }

        guard let draft = model.draftItem else { return }
        model.draftItem = nil

        switch draft {
        case .rect(_, let s, let e, _, _), .mosaic(_, let s, let e):
            let r = ImageAnnotationRenderer.denormalizedRect(start: s, end: e, in: canvasSize)
            if r.width >= 4 && r.height >= 4 { model.items.append(draft) }
        case .arrow(_, let s, let e, _, _):
            let dist = hypot((e.x - s.x) * canvasSize.width, (e.y - s.y) * canvasSize.height)
            if dist >= 6 { model.items.append(draft) }
        case .pen(_, let pts, _, _):
            if pts.count >= 2 {
                model.items.append(draft)
                model.lastPenEndpoint = pts.last
            }
        case .text:
            break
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
        case .rect(_, let start, let end, let color, let width):
            let r = ImageAnnotationRenderer.denormalizedRect(start: start, end: end, in: size)
            guard r.width >= 2, r.height >= 2 else { return }
            let lw = width.referenceWidth * scale
            let cr = min(4 * scale, min(r.width, r.height) * 0.25)
            ctx.stroke(
                Path(roundedRect: r, cornerRadius: cr),
                with: .color(color.swiftUIColor),
                style: StrokeStyle(lineWidth: lw, lineJoin: .round)
            )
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

        case .text(_, let origin, let content, let color, let width):
            let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            let fontSize = (15.5 + (width.referenceWidth - 2.4) * 2.1) * scale
            let resolved = ctx.resolve(
                Text(trimmed)
                    .font(.system(size: fontSize, weight: .bold))
                    .foregroundStyle(color.swiftUIColor)
            )
            let textSize = resolved.measure(in: CGSize(width: size.width, height: size.height))
            let padX = 7 * scale
            let padY = 4 * scale
            let px = min(max(origin.x * size.width, padX), max(padX, size.width - textSize.width - padX))
            let py = min(max(origin.y * size.height, padY), max(padY, size.height - textSize.height - padY))
            let pill = CGRect(x: px - padX, y: py - padY, width: textSize.width + padX * 2, height: textSize.height + padY * 2)
            ctx.fill(
                Path(roundedRect: pill, cornerRadius: 6 * scale),
                with: .color(Color(red: 0.08, green: 0.08, blue: 0.09).opacity(0.76))
            )
            ctx.draw(resolved, at: CGPoint(x: px, y: py), anchor: .topLeading)
        }
    }
}
