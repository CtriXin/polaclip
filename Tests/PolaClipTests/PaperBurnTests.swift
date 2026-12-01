import AppKit
import XCTest
@testable import PolaClip

final class PaperBurnTests: XCTestCase {

    func testBurnFrontSweepsFromBelowBottomToAboveTop() {
        let h: CGFloat = 240
        for nx in stride(from: CGFloat(0), through: 1.0, by: 0.1) {
            let startY = PaperBurnMath.burnFrontY(nx: nx, progress: 0.0, height: h)
            let midY = PaperBurnMath.burnFrontY(nx: nx, progress: 0.5, height: h)
            let endY = PaperBurnMath.burnFrontY(nx: nx, progress: 1.0, height: h)
            XCTAssertGreaterThan(startY, h * 0.95, "At progress=0 paper should be intact near bottom")
            XCTAssertLessThan(midY, startY, "Burn front should advance upward")
            XCTAssertLessThan(endY, 0, "At progress=1 burn front should sweep cleanly past top")
        }
    }

    func testBurnFrontIsOrganicallyJaggedAcrossWidth() {
        let h: CGFloat = 240
        let ys = (0...20).map { i in
            PaperBurnMath.burnFrontY(nx: CGFloat(i) / 20.0, progress: 0.45, height: h)
        }
        let span = (ys.max() ?? 0) - (ys.min() ?? 0)
        XCTAssertGreaterThan(span, 12, "Burn front should have visible organic flame-tongue variation")
    }

    func testMetalPaperBurnShaderCompilesAndRendersOrganicBurnSequence() throws {
        let engine = MetalPaperBurnEngine.shared
        guard engine.isAvailable else {
            throw XCTSkip("No Metal GPU device available in this environment")
        }

        // Draw a realistic cream sticky-note card with crisp text + rounded corners
        let w = 640, h = 420
        let src = makeSampleStickyCard(width: w, height: h)

        let frame0 = try XCTUnwrap(engine.renderOffscreen(source: src, progress: 0.0, time: 0.0, seed: 2.41))
        let frameMid = try XCTUnwrap(engine.renderOffscreen(source: src, progress: 0.45, time: 0.47, seed: 2.41))
        let frameEnd = try XCTUnwrap(engine.renderOffscreen(source: src, progress: 1.0, time: 1.05, seed: 2.41))

        let stats0 = analyzeImage(frame0)
        let statsMid = analyzeImage(frameMid)
        let statsEnd = analyzeImage(frameEnd)

        // At t=0: card interior is intact (high opaque ratio), no glowing ember pixels
        XCTAssertGreaterThan(stats0.opaqueRatio, 0.75, "Card should be intact at progress=0")
        // At t=0.45: real burn holes opened (opaque ratio dropped) AND incandescent glowing ember pixels exist!
        XCTAssertLessThan(statsMid.opaqueRatio, stats0.opaqueRatio - 0.12, "Organic burn holes should open by mid-burn")
        XCTAssertGreaterThan(statsMid.opaqueRatio, 0.12, "Card should still be mid-combustion at progress=0.45")
        XCTAssertGreaterThan(statsMid.emberPixels, 150, "Mid-burn frame should contain visible incandescent ember pixels")
        // At t=1.0: card completely consumed (transparent)
        XCTAssertLessThan(statsEnd.opaqueRatio, 0.01, "Card should be completely vanished at progress=1.0")

        // Verify ALL 5 procedural burn topologies produce intact t=0, glowing mid-burn, and vanished t=1
        for seed in [Float(0.1), Float(0.4), Float(0.75), Float(1.1), Float(1.45)] {
            let mid = try XCTUnwrap(engine.renderOffscreen(source: src, progress: 0.50, time: 0.52, seed: seed))
            let end = try XCTUnwrap(engine.renderOffscreen(source: src, progress: 1.0, time: 1.05, seed: seed))
            let mStats = analyzeImage(mid)
            let eStats = analyzeImage(end)
            XCTAssertGreaterThan(mStats.emberPixels, 120, "Topology seed=\(seed) must render glowing embers mid-burn")
            XCTAssertLessThan(eStats.opaqueRatio, 0.02, "Topology seed=\(seed) must completely vanish at t=1.0")
        }
    }

    @MainActor
    func testLiveFloatingStickySnapshotHasVisiblePixelsAndMetalLayerHostsCorrectly() throws {
        let engine = MetalPaperBurnEngine.shared
        guard engine.isAvailable else {
            throw XCTSkip("No Metal GPU device available in this environment")
        }

        let item = ClipItem(
            kind: .text,
            text: "HOST=relay.polaclip.app:8766\nTOKEN=pk_live_984a2f0c",
            imageURL: nil,
            sender: ClipSender(name: "TestMac", id: "dev-1", platform: "macos"),
            isRemote: false,
            contentHash: "test-sticky-burn"
        )
        let view = FloatingStickyNoteView(
            item: item,
            isSecret: false,
            initiallyOverflowing: false,
            onCopyLine: { _, _ in },
            onCopyImage: { _ in },
            onOCR: nil,
            onToast: { _, _, _ in },
            onBurnComplete: {}
        )
        let snapshot = try XCTUnwrap(view.renderBurnSnapshot(size: CGSize(width: 340, height: 220), scale: 2.0))
        XCTAssertTrue(MetalPaperBurnEngine.hasVisiblePixels(snapshot), "Live FloatingStickyNoteView snapshot MUST NOT be transparent/blank")
        XCTAssertGreaterThanOrEqual(snapshot.width, 600)
        XCTAssertGreaterThanOrEqual(snapshot.height, 400)

        // Verify MetalPaperBurnNSView properly hosts CAMetalLayer inside a real NSWindow
        let metalView = MetalPaperBurnNSView(frame: NSRect(x: 0, y: 0, width: 340, height: 220))
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 340, height: 220),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        win.contentView = metalView
        metalView.layoutSubtreeIfNeeded()
        XCTAssertTrue(metalView.layer === metalView.metalLayer, "MetalPaperBurnNSView must host CAMetalLayer as its backing layer")
        XCTAssertGreaterThan(metalView.metalLayer.drawableSize.width, 200)
        XCTAssertGreaterThan(metalView.metalLayer.drawableSize.height, 150)

        // Verify burning the ACTUAL FloatingStickyNoteView snapshot opens organic holes with glowing embers
        let midBurn = try XCTUnwrap(engine.renderOffscreen(source: snapshot, progress: 0.44, time: 0.46, seed: 3.14))
        let stats = analyzeImage(midBurn)
        XCTAssertGreaterThan(stats.emberPixels, 150, "Real sticky burn frame must show bright incandescent embers")

        if let dir = ProcessInfo.processInfo.environment["POLACLIP_EXPORT_LIVE_STICKY"] {
            let outDir = URL(fileURLWithPath: dir, isDirectory: true)
            try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
            for (name, cg) in [("live_snapshot.png", compositeOnDarkDesktop(snapshot)),
                               ("live_midburn.png", compositeOnDarkDesktop(midBurn))] {
                if let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) {
                    try png.write(to: outDir.appendingPathComponent(name))
                }
            }
        }
    }

    /// Regression test: narrow image sticky note (268×220, matching min width for small banners)
    /// must render cleanly with 标注/OCR in the footer bar and never crush the title or wrap 焚毁.
    @MainActor
    func testNarrowImageStickyLayoutRendersCleanlyAtMinimumWidth() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let bannerURL = tmpDir.appendingPathComponent("banner.png")
        let bannerCG = makeSampleStickyCard(width: 320, height: 80)
        let png = try XCTUnwrap(NSBitmapImageRep(cgImage: bannerCG).representation(using: .png, properties: [:]))
        try png.write(to: bannerURL)

        let item = ClipItem(
            kind: .image,
            text: nil,
            imageURL: bannerURL,
            imageSize: CGSize(width: 320, height: 80),
            sender: ClipSender(name: "TestMac", id: "dev-1", platform: "macos"),
            isRemote: false,
            contentHash: "test-narrow-image-sticky"
        )
        let view = FloatingStickyNoteView(
            item: item,
            isSecret: false,
            initiallyOverflowing: false,
            onCopyLine: { _, _ in },
            onCopyImage: { _ in },
            onOCR: {},
            onAnnotate: {},
            onToast: { _, _, _ in },
            onBurnComplete: {}
        )
        let snapshot = try XCTUnwrap(view.renderBurnSnapshot(size: CGSize(width: 268, height: 220), scale: 2.0))
        XCTAssertTrue(MetalPaperBurnEngine.hasVisiblePixels(snapshot))

        if let dir = ProcessInfo.processInfo.environment["POLACLIP_EXPORT_LIVE_STICKY"] {
            let outDir = URL(fileURLWithPath: dir, isDirectory: true)
            try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
            let comp = compositeOnDarkDesktop(snapshot)
            if let outPNG = NSBitmapImageRep(cgImage: comp).representation(using: .png, properties: [:]) {
                try outPNG.write(to: outDir.appendingPathComponent("narrow_image_sticky.png"))
            }
        }
    }

    // MARK: - Helpers

    private func makeSampleStickyCard(width: Int, height: Int) -> CGImage {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!
        NSGraphicsContext.saveGraphicsState()
        let ctx = NSGraphicsContext(bitmapImageRep: rep)!
        NSGraphicsContext.current = ctx
        let cg = ctx.cgContext

        cg.clear(CGRect(x: 0, y: 0, width: width, height: height))
        let cardRect = CGRect(x: 24, y: 24, width: width - 48, height: height - 48)
        let path = CGPath(roundedRect: cardRect, cornerWidth: 24, cornerHeight: 24, transform: nil)
        cg.setFillColor(NSColor(red: 1.0, green: 0.985, blue: 0.94, alpha: 1.0).cgColor)
        cg.addPath(path)
        cg.fillPath()
        cg.setStrokeColor(NSColor(red: 0.90, green: 0.35, blue: 0.22, alpha: 0.35).cgColor)
        cg.setLineWidth(2)
        cg.addPath(path)
        cg.strokePath()

        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 28, weight: .bold),
            .foregroundColor: NSColor(red: 0.14, green: 0.13, blue: 0.12, alpha: 1.0)
        ]
        ("临时便利贴 · PolaClip" as NSString).draw(at: CGPoint(x: 56, y: height - 96), withAttributes: titleAttrs)

        let bodyAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 22, weight: .medium),
            .foregroundColor: NSColor(red: 0.20, green: 0.19, blue: 0.17, alpha: 1.0)
        ]
        ("API_KEY = pk_live_9f4a2e8c...\nHOST = relay.polaclip.app:8766\n点击逐行复制 · 阅后即焚" as NSString)
            .draw(in: CGRect(x: 56, y: 80, width: width - 112, height: height - 210), withAttributes: bodyAttrs)

        NSGraphicsContext.restoreGraphicsState()
        return rep.cgImage!
    }

    private func compositeOnDarkDesktop(_ fg: CGImage) -> CGImage {
        let w = fg.width, h = fg.height
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!
        let ctx = NSGraphicsContext(bitmapImageRep: rep)!.cgContext
        ctx.setFillColor(NSColor(red: 0.11, green: 0.13, blue: 0.17, alpha: 1.0).cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.draw(fg, in: CGRect(x: 0, y: 0, width: w, height: h))
        return rep.cgImage!
    }

    private func analyzeImage(_ img: CGImage) -> (opaqueRatio: Double, emberPixels: Int) {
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
        var opaque = 0
        var embers = 0
        let total = w * h
        data.withUnsafeBytes { raw in
            let p = raw.bindMemory(to: UInt8.self)
            for i in stride(from: 0, to: total * 4, by: 4) {
                let b = Int(p[i]), g = Int(p[i + 1]), r = Int(p[i + 2]), a = Int(p[i + 3])
                if a > 200 { opaque += 1 }
                if a > 80 && r > 180 && r > b + 90 && g < 235 { embers += 1 }
            }
        }
        return (Double(opaque) / Double(max(1, total)), embers)
    }
}
