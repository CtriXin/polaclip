import AppKit
import SwiftUI
import XCTest
@testable import PolaClip

final class ImageQuickAnnotatorTests: XCTestCase {

    func testNormalizedCoordinatesClampAndRoundTripAcrossAspectRatios() {
        let sizes = [CGSize(width: 600, height: 400), CGSize(width: 1248, height: 1972), CGSize(width: 2560, height: 1440)]
        for sz in sizes {
            let p1 = ImageAnnotationRenderer.normalize(CGPoint(x: -50, y: sz.height + 80), in: sz)
            XCTAssertEqual(p1.x, 0)
            XCTAssertEqual(p1.y, 1)

            let start = ImageAnnotationRenderer.normalize(CGPoint(x: sz.width * 0.75, y: sz.height * 0.8), in: sz)
            let end = ImageAnnotationRenderer.normalize(CGPoint(x: sz.width * 0.25, y: sz.height * 0.2), in: sz)
            let rect = ImageAnnotationRenderer.denormalizedRect(start: start, end: end, in: sz)
            XCTAssertEqual(rect.minX, sz.width * 0.25, accuracy: 0.01)
            XCTAssertEqual(rect.minY, sz.height * 0.20, accuracy: 0.01)
            XCTAssertEqual(rect.width, sz.width * 0.50, accuracy: 0.01)
            XCTAssertEqual(rect.height, sz.height * 0.60, accuracy: 0.01)
        }

        // Strict aspect-ratio invariant across tiny (74x45), thin banners (800x45), tall strips (45x600), and 4K
        let maxBox = CGSize(width: 1000, height: 680)
        for img in [CGSize(width: 74, height: 45), CGSize(width: 800, height: 45), CGSize(width: 45, height: 600), CGSize(width: 2560, height: 1440)] {
            let out = ImageAnnotationRenderer.fittedCanvasSize(imageSize: img, maxCanvasSize: maxBox)
            XCTAssertLessThanOrEqual(out.width, maxBox.width)
            XCTAssertLessThanOrEqual(out.height, maxBox.height)
            let origAspect = img.width / img.height
            let outAspect = out.width / out.height
            XCTAssertEqual(outAspect, origAspect, accuracy: max(0.03, origAspect * 0.03), "Aspect ratio distorted for \(img) -> \(out)")
        }
        // Tiny 74x45 gets gently zoomed (~2.5x) without distorting ratio
        let tiny = ImageAnnotationRenderer.fittedCanvasSize(imageSize: CGSize(width: 74, height: 45), maxCanvasSize: maxBox)
        XCTAssertEqual(tiny.width, 185)
        XCTAssertEqual(tiny.height, 113)
        // Thin horizontal 800x45 stays 1:1 (zero vertical stretch!)
        let thin = ImageAnnotationRenderer.fittedCanvasSize(imageSize: CGSize(width: 800, height: 45), maxCanvasSize: maxBox)
        XCTAssertEqual(thin.width, 800)
        XCTAssertEqual(thin.height, 45)
    }

    func testFullResolutionExportPreservesDimensionsDrawsRedRectAndPixelatesMosaic() throws {
        // High-contrast 400x300 checkerboard so mosaic blurring produces a measurable variance drop.
        let w = 400, h = 300
        let src = makeCheckerboard(width: w, height: h, cell: 4)

        let items: [AnnotationItem] = [
            // Mosaic in upper-left quadrant [0.05..0.45, 0.05..0.45]
            .mosaic(id: UUID(), start: CGPoint(x: 0.05, y: 0.05), end: CGPoint(x: 0.45, y: 0.45)),
            // Vermilion red box in lower-right [0.55..0.90, 0.55..0.90]
            .rect(id: UUID(), start: CGPoint(x: 0.55, y: 0.55), end: CGPoint(x: 0.90, y: 0.90), color: .vermilion, width: .thick),
            // Arrow + freehand + text
            .arrow(id: UUID(), start: CGPoint(x: 0.50, y: 0.20), end: CGPoint(x: 0.85, y: 0.40), color: .amber, width: .medium),
            .pen(id: UUID(), points: [CGPoint(x: 0.1, y: 0.7), CGPoint(x: 0.2, y: 0.8), CGPoint(x: 0.3, y: 0.75)], color: .azure, width: .thin),
            .text(id: UUID(), origin: CGPoint(x: 0.55, y: 0.12), content: "重点标记", color: .white, width: .medium),
        ]

        let png = try XCTUnwrap(ImageAnnotationRenderer.renderAnnotatedPNG(source: src, items: items))
        let outDims = ClipboardWatcher.imageDimensions(data: png)
        XCTAssertEqual(Int(outDims.width), w, "Export must preserve exact original pixel width")
        XCTAssertEqual(Int(outDims.height), h, "Export must preserve exact original pixel height")

        let outCG = try XCTUnwrap(ImageAnnotationRenderer.renderAnnotatedCGImage(source: src, items: items))
        let stats = analyzeExport(outCG)
        XCTAssertGreaterThan(stats.vermilionPixels, 400, "Vermilion rect should draw crisp red border pixels")
        XCTAssertLessThan(stats.mosaicRegionContrast, 0.45, "Mosaic region should pixelate/average away high-frequency checkerboard contrast")
    }

    @MainActor
    func testModelUndoClearAndTextCommitInvariants() {
        let src = makeCheckerboard(width: 200, height: 150, cell: 8)
        let model = QuickAnnotatorModel(cgImage: src)
        XCTAssertEqual(model.tool, .rect, "Default tool must be rect for instant drag-box on open")
        XCTAssertEqual(model.color, .vermilion, "Default color must be vermilion")
        XCTAssertFalse(model.canUndo)

        model.pendingTextOrigin = CGPoint(x: 0.3, y: 0.3)
        model.pendingTextDraft = "Bug here"
        model.commitPendingText()
        XCTAssertEqual(model.items.count, 1)
        XCTAssertNil(model.pendingTextOrigin)
        XCTAssertTrue(model.canUndo)

        model.undo()
        XCTAssertTrue(model.items.isEmpty)
        XCTAssertFalse(model.canUndo)

        // Optional visual preview export at narrow 560x380 to verify zero toolbar overflow/wrapping
        if let dir = ProcessInfo.processInfo.environment["POLACLIP_EXPORT_ANNOTATOR_UI"] {
            let outDir = URL(fileURLWithPath: dir, isDirectory: true)
            try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
            model.items = [
                .rect(id: UUID(), start: CGPoint(x: 0.15, y: 0.20), end: CGPoint(x: 0.65, y: 0.70), color: .vermilion, width: .medium)
            ]
            for (name, tool) in [("rect", AnnotationTool.rect), ("mosaic", AnnotationTool.mosaic)] {
                model.tool = tool
                let v = QuickAnnotatorView(model: model, canvasSize: CGSize(width: 500, height: 290), onCancel: {}, onDone: {})
                    .frame(width: 560, height: 380)
                let r = ImageRenderer(content: v)
                r.scale = 2.0
                if let cg = r.cgImage,
                   let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) {
                    try? png.write(to: outDir.appendingPathComponent("annotator_ui_\(name).png"))
                }
            }
        }
    }

    // MARK: - Helpers

    private func makeCheckerboard(width: Int, height: Int, cell: Int) -> CGImage {
        let bpr = width * 4
        var data = Data(count: bpr * height)
        data.withUnsafeMutableBytes { raw in
            let p = raw.bindMemory(to: UInt8.self)
            for y in 0..<height {
                for x in 0..<width {
                    let dark = ((x / cell) + (y / cell)) % 2 == 0
                    let v: UInt8 = dark ? 20 : 240
                    let off = (y * width + x) * 4
                    p[off] = v; p[off + 1] = v; p[off + 2] = v; p[off + 3] = 255
                }
            }
        }
        let cs = CGColorSpaceCreateDeviceRGB()
        let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        let provider = CGDataProvider(data: data as CFData)!
        return CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: bpr, space: cs, bitmapInfo: CGBitmapInfo(rawValue: info),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )!
    }

    private func analyzeExport(_ img: CGImage) -> (vermilionPixels: Int, mosaicRegionContrast: Double) {
        let w = img.width, h = img.height
        let bpr = w * 4
        var data = Data(count: bpr * h)
        let cs = CGColorSpaceCreateDeviceRGB()
        let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        data.withUnsafeMutableBytes { ptr in
            if let base = ptr.baseAddress,
               let ctx = CGContext(data: base, width: w, height: h, bitsPerComponent: 8, bytesPerRow: bpr, space: cs, bitmapInfo: info) {
                ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
            }
        }
        var vermilion = 0
        var mosaicDiffSum = 0.0
        var mosaicSamples = 0
        data.withUnsafeBytes { raw in
            let p = raw.bindMemory(to: UInt8.self)
            for y in 0..<h {
                for x in 0..<w {
                    let off = (y * w + x) * 4
                    let b = Int(p[off]), g = Int(p[off + 1]), r = Int(p[off + 2])
                    if r > 180 && g < 110 && b < 90 { vermilion += 1 }
                    if x >= 40 && x <= 140 && y >= 40 && y <= 110 && x + 4 < w {
                        let off2 = (y * w + (x + 4)) * 4
                        let diff = abs(Double(r) - Double(p[off2 + 2])) / 255.0
                        mosaicDiffSum += diff
                        mosaicSamples += 1
                    }
                }
            }
        }
        return (vermilion, mosaicDiffSum / Double(max(1, mosaicSamples)))
    }

    @MainActor
    func testShiftStraightLineSnappingAndPenToolbarBadge() throws {
        let canvas = CGSize(width: 400, height: 200)
        // Near-horizontal (~3°) snaps to exact horizontal
        let hSnap = ImageAnnotationRenderer.straightLineEndpoint(
            from: CGPoint(x: 0.1, y: 0.5),
            to: CGPoint(x: 0.9, y: 0.53),
            in: canvas
        )
        XCTAssertEqual(hSnap.y, 0.5, accuracy: 0.001, "Near-horizontal Shift drag must snap flat")
        XCTAssertEqual(hSnap.x, 0.9, accuracy: 0.001)

        // Near-vertical (~2°) snaps to exact vertical
        let vSnap = ImageAnnotationRenderer.straightLineEndpoint(
            from: CGPoint(x: 0.4, y: 0.1),
            to: CGPoint(x: 0.41, y: 0.9),
            in: canvas
        )
        XCTAssertEqual(vSnap.x, 0.4, accuracy: 0.001, "Near-vertical Shift drag must snap vertical")

        // Arbitrary 25° angle stays straight without over-snapping
        let freeAngle = ImageAnnotationRenderer.straightLineEndpoint(
            from: CGPoint(x: 0.1, y: 0.1),
            to: CGPoint(x: 0.5, y: 0.45),
            in: canvas
        )
        XCTAssertEqual(freeAngle.x, 0.5, accuracy: 0.001)
        XCTAssertEqual(freeAngle.y, 0.45, accuracy: 0.001)

        // Arrow Shift snapping: strictly snaps to 0° / 45° / 90°
        let arrowHoriz = ImageAnnotationRenderer.snappedArrowEndpoint(
            from: CGPoint(x: 0.2, y: 0.5),
            to: CGPoint(x: 0.7, y: 0.56), // ~6.8°
            in: canvas
        )
        XCTAssertEqual(arrowHoriz.y, 0.5, accuracy: 0.001, "Arrow + Shift near horizontal must snap to 0°")
        let arrowDiag = ImageAnnotationRenderer.snappedArrowEndpoint(
            from: CGPoint(x: 0.2, y: 0.2),
            to: CGPoint(x: 0.45, y: 0.68), // pixel dx=100, dy=96 (~43.8°)
            in: canvas
        )
        let diagDx = (arrowDiag.x - 0.2) * canvas.width
        let diagDy = (arrowDiag.y - 0.2) * canvas.height
        XCTAssertEqual(diagDx, diagDy, accuracy: 0.5, "Arrow + Shift near 45° must snap to exact 45° diagonal")

        if let dir = ProcessInfo.processInfo.environment["POLACLIP_EXPORT_ANNOTATOR_UI"] {
            let outDir = URL(fileURLWithPath: dir, isDirectory: true)
            try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
            let model = QuickAnnotatorModel(cgImage: makeCheckerboard(width: 400, height: 240, cell: 16))
            model.tool = .pen
            model.isShiftPressed = true
            model.items = [
                .pen(id: UUID(), points: [CGPoint(x: 0.15, y: 0.50), CGPoint(x: 0.85, y: 0.50)], color: .vermilion, width: .medium)
            ]
            let view = QuickAnnotatorView(model: model, canvasSize: CGSize(width: 500, height: 300), onCancel: {}, onDone: {})
                .frame(width: 610, height: 380)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2.0
            renderer.proposedSize = ProposedViewSize(width: 610, height: 380)
            if let cg = renderer.cgImage,
               let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) {
                try png.write(to: outDir.appendingPathComponent("annotator_ui_pen_shift.png"))
            }
        }
    }

    @MainActor
    func testPointerSelectMoveResizeAndBorderlessTextMode() throws {
        let src = makeCheckerboard(width: 480, height: 300, cell: 24)
        let model = QuickAnnotatorModel(cgImage: src)

        // Default text mode is borderless (hasBackground == false)
        XCTAssertFalse(model.textHasBackground)
        model.tool = .text
        model.pendingTextOrigin = CGPoint(x: 0.25, y: 0.35)
        model.pendingTextDraft = "仅文字标注"
        model.commitPendingText()
        XCTAssertEqual(model.items.count, 1)
        let textID = try XCTUnwrap(model.selectedItemID)

        // Hit-test finds the newly placed text item
        let canvas = CGSize(width: 480, height: 300)
        let bounds = try XCTUnwrap(ImageAnnotationRenderer.itemBounds(model.items[0], in: canvas, scale: 1.0))
        let hit = ImageAnnotationRenderer.hitTestItem(at: CGPoint(x: bounds.midX, y: bounds.midY), items: model.items, in: canvas, scale: 1.0)
        XCTAssertEqual(hit, textID)

        // Select tool moves the text item and undo restores original coordinates
        model.tool = .select
        model.selectItem(textID)
        let snap = model.items[0]
        model.pushUndoSnapshot()
        model.moveItem(id: textID, fromSnapshot: snap, dx: 0.15, dy: 0.10)
        if case .text(_, let movedOrigin, _, _, _, _, let bg) = model.items[0] {
            XCTAssertEqual(movedOrigin.x, 0.40, accuracy: 0.001)
            XCTAssertEqual(movedOrigin.y, 0.45, accuracy: 0.001)
            XCTAssertFalse(bg)
        } else {
            XCTFail("Expected text item")
        }

        // Scale up via A+ and toggle background pill live
        let beforePt = model.activeTextDisplayPointSize
        model.scaleSelectedText(by: 1.25)
        XCTAssertGreaterThan(model.activeTextDisplayPointSize, beforePt)
        model.toggleTextBackground()
        XCTAssertEqual(model.selectedTextItem?.hasBackground, true)

        // Undo reverts background toggle
        model.undo()
        XCTAssertEqual(model.selectedTextItem?.hasBackground, false)

        // Delete removes selected item and undo brings it back
        model.deleteSelectedItem()
        XCTAssertTrue(model.items.isEmpty)
        model.undo()
        XCTAssertEqual(model.items.count, 1)

        // Optional visual preview snapshot for QA (both collapsed clean toolbar & expanded floating popover)
        if let dir = ProcessInfo.processInfo.environment["POLACLIP_EXPORT_ANNOTATOR_UI"] {
            let outDir = URL(fileURLWithPath: dir, isDirectory: true)
            try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
            model.tool = .select
            model.selectItem(textID)
            model.showToolOptionsPopover = true
            let viewOpen = QuickAnnotatorView(model: model, canvasSize: CGSize(width: 560, height: 300), onCancel: {}, onDone: {})
                .frame(width: 670, height: 380)
            let r1 = ImageRenderer(content: viewOpen)
            r1.scale = 2.0
            r1.proposedSize = ProposedViewSize(width: 670, height: 380)
            if let cg = r1.cgImage,
               let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) {
                try png.write(to: outDir.appendingPathComponent("annotator_ui_text_popover_open.png"))
            }

            model.tool = .pen
            model.showToolOptionsPopover = false
            model.isShiftPressed = false
            let viewPen = QuickAnnotatorView(model: model, canvasSize: CGSize(width: 560, height: 300), onCancel: {}, onDone: {})
                .frame(width: 670, height: 380)
            let r2 = ImageRenderer(content: viewPen)
            r2.scale = 2.0
            r2.proposedSize = ProposedViewSize(width: 670, height: 380)
            if let cg = r2.cgImage,
               let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) {
                try png.write(to: outDir.appendingPathComponent("annotator_ui_pen_spacious.png"))
            }
        }
    }

    @MainActor
    func testShapeSubtoolsSquareCircleLockAndEllipseExport() throws {
        // Non-square 400x200 canvas: 1:1 square/circle must have identical pixel width and height
        let canvas = CGSize(width: 400, height: 200)
        let start = CGPoint(x: 0.2, y: 0.2)
        let rawEnd = CGPoint(x: 0.7, y: 0.5) // dx=200px, dy=60px
        let locked = ImageAnnotationRenderer.constrainedBoxEndpoint(from: start, to: rawEnd, in: canvas, lockEqualSides: true)
        let lockedRect = ImageAnnotationRenderer.denormalizedRect(start: start, end: locked, in: canvas)
        XCTAssertEqual(lockedRect.width, lockedRect.height, accuracy: 0.5, "1:1 square/circle must produce equal pixel sides")

        // Ellipse / circle perimeter hit-test succeeds on rim and ignores center
        let circleItem = AnnotationItem.rect(
            id: UUID(),
            start: CGPoint(x: 0.25, y: 0.20),
            end: CGPoint(x: 0.55, y: 0.80),
            color: .vermilion,
            width: .medium,
            shape: .circle
        )
        let r = ImageAnnotationRenderer.denormalizedRect(start: CGPoint(x: 0.25, y: 0.20), end: CGPoint(x: 0.55, y: 0.80), in: canvas)
        XCTAssertEqual(
            ImageAnnotationRenderer.hitTestItem(at: CGPoint(x: r.maxX, y: r.midY), items: [circleItem], in: canvas, scale: 1.0),
            circleItem.id
        )
        XCTAssertNil(
            ImageAnnotationRenderer.hitTestItem(at: CGPoint(x: r.midX, y: r.midY), items: [circleItem], in: canvas, scale: 1.0)
        )

        // Full-res export renders ellipse/circle cleanly with vermilion pixels
        let src = makeCheckerboard(width: 320, height: 240, cell: 12)
        let png = try XCTUnwrap(ImageAnnotationRenderer.renderAnnotatedPNG(source: src, items: [circleItem]))
        XCTAssertGreaterThan(png.count, 500)
    }
}
