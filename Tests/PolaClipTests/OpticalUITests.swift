import AppKit
import CoreGraphics
import SwiftUI
import XCTest
@testable import PolaClip

final class OpticalUITests: XCTestCase {
    /// Creates a deterministic 8x8 sRGB test bitmap with distinct quadrants and a known center pixel.
    private func makeTestCGImage() -> CGImage {
        let w = 8
        let h = 8
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let info = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs, bitmapInfo: info)!
        // Fill background vermilion #FF5A36
        ctx.setFillColor(CGColor(colorSpace: cs, components: [1.0, 90.0 / 255.0, 54.0 / 255.0, 1.0])!)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        // Paint top-left (in CG bottom-left coords, y = h - 1 - topLeftY) pixel (2, 1) pure sky-blue #2080FF
        ctx.setFillColor(CGColor(colorSpace: cs, components: [32.0 / 255.0, 128.0 / 255.0, 1.0, 1.0])!)
        ctx.fill(CGRect(x: 2, y: h - 1 - 1, width: 1, height: 1))
        // Paint corner (0, 0) pure white #FFFFFF
        ctx.setFillColor(CGColor(colorSpace: cs, components: [1.0, 1.0, 1.0, 1.0])!)
        ctx.fill(CGRect(x: 0, y: h - 1, width: 1, height: 1))
        return ctx.makeImage()!
    }

    func testOpticalPixelSamplerReadsExactHexAnd7x7Grid() throws {
        let img = makeTestCGImage()
        let sampler = try XCTUnwrap(OpticalPixelSampler(cgImage: img))
        XCTAssertEqual(sampler.width, 8)
        XCTAssertEqual(sampler.height, 8)

        let reading = sampler.samplePixel(x: 2, y: 1, gridSize: 7)
        XCTAssertEqual(reading.gridSize, 7)
        XCTAssertEqual(reading.pixels.count, 49)
        XCTAssertEqual(reading.center.hexString, "#2080FF")
        XCTAssertEqual(reading.center.rgbString, "rgb(32, 128, 255)")
        XCTAssertFalse(reading.center.isLight)

        // Neighbor (0, 0) lies at (dx = -2, dy = -1) -> row = 2, col = 1 in 7x7 grid
        let whiteNeighbor = reading.pixels[2 * 7 + 1]
        XCTAssertEqual(whiteNeighbor.hexString, "#FFFFFF")
        XCTAssertTrue(whiteNeighbor.isLight)

        // Out-of-bounds top-left corner of 7x7 grid around (2, 1) has x = -1, y = -2
        XCTAssertFalse(reading.pixels[0].inBounds)
    }

    func testOpticalPixelSamplerMapsViewCoordinatesAndRejectsOutsideRect() throws {
        let img = makeTestCGImage()
        let sampler = try XCTUnwrap(OpticalPixelSampler(cgImage: img))
        let imageRect = CGRect(x: 100, y: 50, width: 80, height: 80)

        // Outside letterbox returns nil
        XCTAssertNil(sampler.sample(at: CGPoint(x: 20, y: 20), in: imageRect))

        // Inside pixel (2, 1): x in [120, 130), y in [60, 70)
        let reading = try XCTUnwrap(sampler.sample(at: CGPoint(x: 125, y: 65), in: imageRect))
        XCTAssertEqual(reading.pixelX, 2)
        XCTAssertEqual(reading.pixelY, 1)
        XCTAssertEqual(reading.center.hexString, "#2080FF")
    }

    @MainActor
    private func renderOffscreen2x<V: View>(_ view: V, size: CGSize, dark: Bool = false) throws -> Data {
        let win = NSWindow(
            contentRect: NSRect(origin: CGPoint(x: -4000, y: -4000), size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        win.isOpaque = false
        win.backgroundColor = .clear
        win.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let host = NSHostingView(rootView: view.environment(\.colorScheme, dark ? .dark : .light))
        host.frame = NSRect(origin: .zero, size: size)
        win.contentView = host
        win.orderBack(nil)
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.08))
        host.layoutSubtreeIfNeeded()

        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(size.width * 2),
            pixelsHigh: Int(size.height * 2),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        rep.size = size
        host.cacheDisplay(in: host.bounds, to: rep)
        win.orderOut(nil)
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }

    /// Generates a crisp sample palette graphic for demonstrating the 7x7 optical pixel loupe.
    private func makeShowcasePaletteImage(width: Int = 560, height: Int = 310) -> CGImage {
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let info = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: cs, bitmapInfo: info)!
        let wf = CGFloat(width), hf = CGFloat(height)

        // Warm gallery ivory backdrop
        ctx.setFillColor(CGColor(colorSpace: cs, components: [0.975, 0.965, 0.945, 1.0])!)
        ctx.fill(CGRect(x: 0, y: 0, width: wf, height: hf))

        // Editorial Polaroid color blocks (crisp multi-color edges so 7x7 pixel grid pops!)
        let blocks: [(CGRect, [CGFloat])] = [
            (CGRect(x: 28, y: 120, width: 170, height: 156), [1.0, 90.0 / 255.0, 54.0 / 255.0, 1.0]),      // #FF5A36
            (CGRect(x: 198, y: 120, width: 165, height: 156), [245.0 / 255.0, 166.0 / 255.0, 35.0 / 255.0, 1.0]), // #F5A623
            (CGRect(x: 363, y: 120, width: 169, height: 156), [32.0 / 255.0, 128.0 / 255.0, 1.0, 1.0]),    // #2080FF
            (CGRect(x: 28, y: 32, width: 248, height: 80), [29.0 / 255.0, 28.0 / 255.0, 26.0 / 255.0, 1.0]), // #1D1C1A
            (CGRect(x: 284, y: 32, width: 248, height: 80), [42.0 / 255.0, 157.0 / 255.0, 143.0 / 255.0, 1.0]) // #2A9D8F
        ]
        for (rect, rgba) in blocks {
            ctx.setFillColor(CGColor(colorSpace: cs, components: rgba)!)
            ctx.fill(rect)
        }

        // Crisp 2px white accent seam crossing the vermilion/amber junction so 7x7 magnification shows all 3 colors
        ctx.setFillColor(CGColor(colorSpace: cs, components: [1.0, 1.0, 1.0, 1.0])!)
        ctx.fill(CGRect(x: 196, y: 120, width: 2, height: 156))
        ctx.fill(CGRect(x: 150, y: 190, width: 96, height: 2))
        return ctx.makeImage()!
    }

    @MainActor
    func testExportBuild51VisualHighlights() throws {
        guard let outDir = ProcessInfo.processInfo.environment["POLACLIP_EXPORT_B51_DIR"], !outDir.isEmpty else {
            return
        }
        try FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)

        // 1. 7x7 Optical Pixel Color Loupe showcase
        let cg = makeShowcasePaletteImage()
        let nsImg = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        let sampler = try XCTUnwrap(OpticalPixelSampler(cgImage: cg))
        // Sample right at the vermilion (#FF5A36) edge next to the crisp 1px white & amber (#F5A623) seam!
        let reading = sampler.samplePixel(x: 194, y: 120, gridSize: 7)
        let loupeCanvasSize = CGSize(width: 720, height: 440)
        let loupeStage = ZStack {
            Color(red: 0.08, green: 0.085, blue: 0.095)
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "eyedropper")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Paper.vermilion)
                    Text("光学 7×7 取色镜 · 原图 1:1 像素取样 · 单击复制 Hex（按 ⇧ 复制 RGB）")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.82))
                    Spacer()
                    Text("⌘I")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.72))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.white.opacity(0.12)))
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .background(Color.white.opacity(0.04))

                ZStack {
                    Image(nsImage: nsImg)
                        .resizable()
                        .scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .padding(.horizontal, 48)
                        .padding(.vertical, 24)

                    OpticalColorLoupeView(
                        reading: reading,
                        cursor: CGPoint(x: 280, y: 215),
                        containerSize: CGSize(width: 720, height: 392)
                    )

                    VStack {
                        Spacer()
                        HStack(spacing: 7) {
                            Image(systemName: "eyedropper")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.65))
                            ForEach([("#FF5A36", Color(red: 1, green: 90/255, blue: 54/255)),
                                     ("#F5A623", Color(red: 245/255, green: 166/255, blue: 35/255)),
                                     ("#2080FF", Color(red: 32/255, green: 128/255, blue: 1)),
                                     ("#2A9D8F", Color(red: 42/255, green: 157/255, blue: 143/255))], id: \.0) { hex, col in
                                HStack(spacing: 4.5) {
                                    Circle().fill(col).frame(width: 10, height: 10)
                                        .overlay(Circle().strokeBorder(Color.white.opacity(0.45), lineWidth: 0.7))
                                    Text(hex)
                                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                        .foregroundStyle(.white.opacity(0.92))
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Capsule().fill(Color.white.opacity(0.11)))
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(
                            Capsule()
                                .fill(Color(red: 0.08, green: 0.09, blue: 0.11).opacity(0.94))
                                .overlay(Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.8))
                                .shadow(color: .black.opacity(0.4), radius: 10, y: 4)
                        )
                        .padding(.bottom, 12)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: loupeCanvasSize.width, height: loupeCanvasSize.height)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        let loupePng = try renderOffscreen2x(loupeStage, size: loupeCanvasSize, dark: true)
        try loupePng.write(to: URL(fileURLWithPath: "\(outDir)/optical-color-loupe.png"))

        // 2. Motion & Reduce-All-Motion Controls showcase
        let motionSettings = PolaSettings()
        let motionSize = CGSize(width: 740, height: 575)
        let motionStage = VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Paper.accent)
                Text("动效与声音 · 极简无动画模式与独立开关")
                    .font(.system(size: 14, weight: .bold))
                Spacer()
                Text("v1.0.0 · b51")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            MotionVisualChannelsSection(settings: motionSettings)
        }
        .padding(22)
        .frame(width: motionSize.width, height: motionSize.height, alignment: .topLeading)
        .background(Color(red: 0.965, green: 0.96, blue: 0.95))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        let motionPng = try renderOffscreen2x(motionStage, size: motionSize, dark: false)
        try motionPng.write(to: URL(fileURLWithPath: "\(outDir)/motion-controls-settings.png"))

        // 3. Editorial Empty State showcase (Light Gallery + Darkroom Secret Vault)
        let emptySize = CGSize(width: 880, height: 320)
        let emptyStage = HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 10) {
                Text("画廊常驻分组 · 编辑风空态")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                TopTrayEditorialEmptyState(mode: .pinnedGroup(name: "常用", sideWord: "左侧"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding(18)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(red: 0.965, green: 0.96, blue: 0.95))
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .environment(\.colorScheme, .light)

            VStack(alignment: .leading, spacing: 10) {
                Text("密钥暗房保险库 · 空态")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.6))
                TopTrayEditorialEmptyState(mode: .secretVault)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding(18)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(red: 0.11, green: 0.115, blue: 0.13))
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .environment(\.colorScheme, .dark)
        }
        .padding(18)
        .frame(width: emptySize.width, height: emptySize.height)
        .background(Color(red: 0.90, green: 0.89, blue: 0.87))
        let emptyPng = try renderOffscreen2x(emptyStage, size: emptySize, dark: false)
        try emptyPng.write(to: URL(fileURLWithPath: "\(outDir)/editorial-empty-state.png"))
    }
}
