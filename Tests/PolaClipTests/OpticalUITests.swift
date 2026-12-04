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

    @MainActor
    func testExportBuild52VisualHighlights() throws {
        guard let outDir = ProcessInfo.processInfo.environment["POLACLIP_EXPORT_B52_DIR"], !outDir.isEmpty else {
            return
        }
        try FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)

        let cg = makeShowcasePaletteImage(width: 520, height: 340)
        let nsImg = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))

        // 1. Symmetric A1 Image Card Hover Controls showcase
        let cardStageSize = CGSize(width: 760, height: 400)
        let cardStage = HStack(spacing: 26) {
            // Live Polaroid card showing the exact A1 hover control geometry
            VStack(spacing: 0) {
                ZStack {
                    Image(nsImage: nsImg)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 196, height: 214)
                        .clipped()

                    // Top-left select circle + Top-right [eyedropper][annotate] circles
                    VStack {
                        HStack {
                            Image(systemName: "checkmark")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 24, height: 24)
                                .background(Circle().fill(Color.black.opacity(0.45)))
                                .overlay(Circle().strokeBorder(Color.white.opacity(0.85), lineWidth: 1.5))
                            Spacer()
                            HStack(spacing: 6) {
                                Image(systemName: "eyedropper")
                                    .font(.system(size: 10.5, weight: .bold))
                                    .foregroundStyle(.white)
                                    .frame(width: 24, height: 24)
                                    .background(Circle().fill(Color.black.opacity(0.56)))
                                    .overlay(Circle().strokeBorder(Color.white.opacity(0.84), lineWidth: 1.5))
                                Image(systemName: "pencil.tip")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(.white)
                                    .frame(width: 24, height: 24)
                                    .background(Circle().fill(Color.black.opacity(0.56)))
                                    .overlay(Circle().strokeBorder(Color.white.opacity(0.84), lineWidth: 1.5))
                            }
                        }
                        .padding(10)
                        Spacer()

                        // Bottom centered neutral velvet-dark [识字 | 展开] pill
                        HStack(spacing: 0) {
                            HStack(spacing: 4) {
                                Image(systemName: "text.viewfinder")
                                    .font(.system(size: 10.5, weight: .semibold))
                                Text("识字")
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            .foregroundStyle(.white.opacity(0.95))
                            .padding(.horizontal, 11)
                            .padding(.vertical, 5.5)

                            Rectangle()
                                .fill(Color.white.opacity(0.24))
                                .frame(width: 0.8, height: 12)

                            HStack(spacing: 4) {
                                Image(systemName: "arrow.up.left.and.arrow.down.right")
                                    .font(.system(size: 10, weight: .semibold))
                                Text("展开")
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            .foregroundStyle(.white.opacity(0.95))
                            .padding(.horizontal, 11)
                            .padding(.vertical, 5.5)
                        }
                        .background(Color(red: 0.10, green: 0.11, blue: 0.13).opacity(0.78))
                        .clipShape(Capsule())
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.28), lineWidth: 0.85))
                        .shadow(color: .black.opacity(0.32), radius: 6, y: 2)
                        .padding(.bottom, 9)
                    }
                }
                .frame(width: 196, height: 214)
                .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                .padding(.top, 9)
                .padding(.horizontal, 9)

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("PolaClip")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(Color(red: 0.12, green: 0.12, blue: 0.13))
                        Text("● 本机 · 09:50")
                            .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("1,052×386")
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Color(red: 0.16, green: 0.16, blue: 0.18))
                        Text("PNG · ⌘1")
                            .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
            }
            .frame(width: 214)
            .background(Color(red: 0.985, green: 0.976, blue: 0.958))
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .shadow(color: .black.opacity(0.14), radius: 14, y: 6)

            // Concise design callouts beside the Polaroid
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 6) {
                    Text("A1 平衡布局")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Paper.vermilion)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Paper.vermilion.opacity(0.12)))
                    Text("v1.0.0 · b52")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.secondary)
                }

                Text("图片相纸悬浮控件重构")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(Color(red: 0.12, green: 0.12, blue: 0.13))

                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "eyedropper")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Paper.vermilion)
                            .frame(width: 18)
                        Text("右上角双轻圆钮 [ 吸管 ][ 标注 ]：对图工具归位，一眼即达 7×7 拾色与快速标注")
                            .font(.system(size: 12.5))
                            .foregroundStyle(Color(red: 0.25, green: 0.25, blue: 0.28))
                    }
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "text.viewfinder")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Paper.vermilion)
                            .frame(width: 18)
                        Text("底部居中对称 [ 识字 ｜ 展开 ]：去除刺眼红底，左键直出文本、右键展开大窗细处理")
                            .font(.system(size: 12.5))
                            .foregroundStyle(Color(red: 0.25, green: 0.25, blue: 0.28))
                    }
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "speaker.wave.2")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Paper.vermilion)
                            .frame(width: 18)
                        Text("安静内置自然语音朗读：自动切换中英文自然音色，断网自动回退本机语音")
                            .font(.system(size: 12.5))
                            .foregroundStyle(Color(red: 0.25, green: 0.25, blue: 0.28))
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(32)
        .frame(width: cardStageSize.width, height: cardStageSize.height)
        .background(Color(red: 0.955, green: 0.95, blue: 0.938))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        let cardPng = try renderOffscreen2x(cardStage, size: cardStageSize, dark: false)
        try cardPng.write(to: URL(fileURLWithPath: "\(outDir)/image-card-a1-controls.png"))

        // 2. Unified Warm Gallery Image Workbench Header + Big-Bang Toolbar showcase
        let wbSize = CGSize(width: 780, height: 340)
        let warmSurface = Color(red: 0.985, green: 0.982, blue: 0.976)
        let wbStage = VStack(spacing: 0) {
            // Top unified warm header bar
            HStack(spacing: 8) {
                Image(systemName: "text.viewfinder")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Paper.vermilion)
                Text("左侧点选或拖框筛选区域 · 右侧已按原图换行实时炸开")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 8)

                HStack(spacing: 1) {
                    HStack(spacing: 3.5) {
                        Image(systemName: "rectangle.dashed").font(.system(size: 10, weight: .semibold))
                        Text("框选").font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundStyle(Color.primary)
                    .padding(.horizontal, 9).padding(.vertical, 3.5)
                    .background(Capsule().fill(Color.white).shadow(color: .black.opacity(0.08), radius: 2, y: 0.5))

                    HStack(spacing: 3.5) {
                        Image(systemName: "eyedropper").font(.system(size: 10, weight: .medium))
                        Text("取色").font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(Color.secondary)
                    .padding(.horizontal, 9).padding(.vertical, 3.5)
                }
                .padding(2)
                .background(Capsule().fill(Color.primary.opacity(0.07)))

                Text("全选图区")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Color.primary.opacity(0.06)))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(warmSurface)

            Divider().opacity(0.6)

            HStack(spacing: 0) {
                // Left dark image canvas preview
                ZStack {
                    Color(red: 0.08, green: 0.085, blue: 0.095)
                    Image(nsImage: nsImg)
                        .resizable()
                        .scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .padding(18)
                }
                .frame(width: 340, height: 294)

                Divider()

                // Right Big-Bang pane matching warm surface & capsule toolbar
                VStack(spacing: 0) {
                    HStack(spacing: 6) {
                        HStack(spacing: 1) {
                            Text("词")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.primary)
                                .padding(.horizontal, 9).padding(.vertical, 3)
                                .background(Capsule().fill(Color.white))
                            Text("字")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 9).padding(.vertical, 3)
                        }
                        .padding(2)
                        .background(Capsule().fill(Color.primary.opacity(0.07)))

                        Text("全选")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 8).padding(.vertical, 3.5)
                            .background(Capsule().fill(Color.primary.opacity(0.06)))

                        Spacer()

                        HStack(spacing: 4) {
                            Image(systemName: "doc.on.doc").font(.system(size: 10.5, weight: .semibold))
                            Text("复制全文").font(.system(size: 11, weight: .semibold))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(Capsule().fill(Paper.vermilion))

                        Image(systemName: "speaker.wave.2")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 26, height: 26)
                            .background(Circle().fill(Color.primary.opacity(0.06)))

                        Image(systemName: "pin")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 26, height: 26)
                            .background(Circle().fill(Color.primary.opacity(0.06)))
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)

                    Divider().opacity(0.6)

                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 6) {
                            ForEach(["暖白", "画廊", "顶栏", "滑动胶囊", "视觉统一"], id: \.self) { tok in
                                Text(tok)
                                    .font(.system(size: 12, weight: .medium))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(0.06)))
                            }
                        }
                        HStack(spacing: 6) {
                            ForEach(["框选识字", "7×7 拾色", "原地自然朗读", "贴到桌面"], id: \.self) { tok in
                                Text(tok)
                                    .font(.system(size: 12, weight: .medium))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(tok == "原地自然朗读" ? Paper.vermilion.opacity(0.14) : Color.primary.opacity(0.06)))
                                    .foregroundStyle(tok == "原地自然朗读" ? Paper.vermilion : Color.primary)
                            }
                        }
                        Spacer()
                        HStack {
                            Text("共 2 行 · 涂抹或点击选词")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.tertiary)
                            Spacer()
                            Text("v1.0.0 · b52")
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .padding(14)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(warmSurface)
            }
        }
        .frame(width: wbSize.width, height: wbSize.height)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.black.opacity(0.08), lineWidth: 1))
        let wbPng = try renderOffscreen2x(wbStage, size: wbSize, dark: false)
        try wbPng.write(to: URL(fileURLWithPath: "\(outDir)/workbench-capsule-header.png"))
    }

    @MainActor
    func testExportBuild53VisualHighlights() throws {
        guard let outDir = ProcessInfo.processInfo.environment["POLACLIP_EXPORT_B53_DIR"], !outDir.isEmpty else {
            return
        }
        try FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)

        let cg = makeShowcasePaletteImage(width: 640, height: 420)
        let nsImg = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        let warmCanvas = Color(red: 0.962, green: 0.955, blue: 0.942)
        let cardPaper = Color(red: 0.988, green: 0.982, blue: 0.968)

        // 1. Three-tier image architecture: Thumbnail -> Calm Hover Preview -> Space HD Lightbox
        let tierSize = CGSize(width: 920, height: 400)
        let tierStage = HStack(spacing: 18) {
            // Tier 1: Lightweight card thumbnail (480px)
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Text("TIER 1")
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.black.opacity(0.68)))
                    Text("轻量缩略图 · 480px")
                        .font(.system(size: 11.5, weight: .bold))
                }
                VStack(spacing: 0) {
                    ZStack(alignment: .topTrailing) {
                        Image(nsImage: nsImg)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 158, height: 158)
                            .clipped()
                            .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                        HStack(spacing: 4) {
                            ForEach(["arrow.up.left.and.arrow.down.right", "eyedropper", "pencil.tip"], id: \.self) { sym in
                                Image(systemName: sym)
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundStyle(.white)
                                    .frame(width: 20, height: 20)
                                    .background(Circle().fill(Color.black.opacity(0.58)))
                                    .overlay(Circle().strokeBorder(Color.white.opacity(0.84), lineWidth: 1.2))
                            }
                        }
                        .padding(7)
                    }
                    .padding(.top, 8)
                    .padding(.horizontal, 8)
                    HStack {
                        Text("PolaClip · 本机")
                            .font(.system(size: 9, weight: .semibold))
                        Spacer()
                        Text("PNG · ⌘1")
                            .font(.system(size: 8.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                }
                .frame(width: 174)
                .background(cardPaper)
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                .shadow(color: .black.opacity(0.14), radius: 8, y: 3)

                Text("列表 120Hz 阻尼滑行，滚动中自动静默不闪图")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(width: 190, alignment: .topLeading)

            Image(systemName: "chevron.right")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.tertiary)

            // Tier 2: Calm Hover Preview Card (320x250, 720px cache)
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Text("TIER 2")
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color(red: 0.24, green: 0.48, blue: 0.86)))
                    Text("克制轻预览 · 720px")
                        .font(.system(size: 11.5, weight: .bold))
                }
                VStack(alignment: .leading, spacing: 7) {
                    Image(nsImage: nsImg)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 224, height: 152)
                        .clipped()
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    HStack(spacing: 5) {
                        Image(systemName: "laptopcomputer")
                        Text("本机 · 15:30 · 2560×1600")
                            .lineLimit(1)
                        Spacer(minLength: 2)
                        HStack(spacing: 3) {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.system(size: 8, weight: .bold))
                            Text("空格高清")
                        }
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.primary.opacity(0.07)))
                    }
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(.secondary)
                }
                .padding(10)
                .frame(width: 244)
                .background(Color.white.opacity(0.92))
                .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(Color.black.opacity(0.09), lineWidth: 0.9))
                .shadow(color: .black.opacity(0.14), radius: 10, y: 4)

                Text("指针停稳 0.28s 轻盈浮出，多选时自动延长至 0.68s 防干扰")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(width: 254, alignment: .topLeading)

            Image(systemName: "chevron.right")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.tertiary)

            // Tier 3: Space HD Lightbox
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Text("TIER 3")
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Paper.vermilion))
                    Text("空格高清浮窗 · 原图按需加载")
                        .font(.system(size: 11.5, weight: .bold))
                }
                VStack(spacing: 0) {
                    HStack(spacing: 6) {
                        Circle().fill(Color(red: 1, green: 0.37, blue: 0.34)).frame(width: 9, height: 9)
                        Text("高清原图预览")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text("HD")
                            .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(Paper.vermilion)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(Paper.vermilion.opacity(0.14)))
                        Spacer()
                        Text("100%")
                            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.primary.opacity(0.06)))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    Divider().opacity(0.5)
                    Image(nsImage: nsImg)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 326, height: 156)
                        .clipped()
                        .padding(10)
                        .background(Color.black.opacity(0.04))
                    Divider().opacity(0.5)
                    HStack(spacing: 6) {
                        Text("复制图片")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(Capsule().fill(Paper.vermilion))
                        ForEach(["OCR 识字", "取色镜", "标注", "便利贴"], id: \.self) { label in
                            Text(label)
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(.primary.opacity(0.8))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3.5)
                                .background(Capsule().fill(Color.primary.opacity(0.07)))
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                }
                .frame(width: 356)
                .background(Color.white.opacity(0.95))
                .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(Color.black.opacity(0.10), lineWidth: 1))
                .shadow(color: .black.opacity(0.16), radius: 12, y: 5)

                Text("支持缩放与快捷操作，查看期间暗箱与多选态完整保留")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(width: 364, alignment: .topLeading)
        }
        .padding(22)
        .frame(width: tierSize.width, height: tierSize.height, alignment: .center)
        .background(warmCanvas)
        let tierPng = try renderOffscreen2x(tierStage, size: tierSize, dark: false)
        try tierPng.write(to: URL(fileURLWithPath: "\(outDir)/three-tier-preview-hd.png"))

        // 2. Stable Multi-select & Native Drag Guard showcase
        let multiSize = CGSize(width: 860, height: 370)
        let multiStage = VStack(spacing: 16) {
            HStack(spacing: 16) {
                ForEach(0..<4, id: \.self) { idx in
                    let selected = idx < 3
                    VStack(spacing: 0) {
                        ZStack(alignment: .topLeading) {
                            Image(nsImage: nsImg)
                                .resizable()
                                .scaledToFill()
                                .hueRotation(.degrees(Double(idx) * 32))
                                .frame(width: 170, height: 150)
                                .clipped()
                                .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                            ZStack {
                                Circle()
                                    .fill(selected ? Color.white : Color.black.opacity(0.32))
                                    .frame(width: 22, height: 22)
                                if selected {
                                    Circle()
                                        .fill(Paper.vermilion)
                                        .frame(width: 18, height: 18)
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 9.5, weight: .heavy))
                                        .foregroundStyle(.white)
                                } else {
                                    Circle()
                                        .strokeBorder(Color.white.opacity(0.85), lineWidth: 1.8)
                                        .frame(width: 20, height: 20)
                                }
                            }
                            .padding(8)
                        }
                        .padding(.top, 8)
                        .padding(.horizontal, 8)
                        HStack {
                            Text("截图 #0\(idx + 1)")
                                .font(.system(size: 10, weight: .bold))
                            Spacer()
                            Text("⌘\(idx + 1)")
                                .font(.system(size: 9, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                    }
                    .frame(width: 186)
                    .background(cardPaper)
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(selected ? Paper.vermilion : Color.black.opacity(0.08), lineWidth: selected ? 2.4 : 0.8)
                    )
                    .shadow(color: .black.opacity(selected ? 0.16 : 0.09), radius: selected ? 9 : 4, y: 3)
                }
            }

            // Floating batch action pill
            HStack(spacing: 8) {
                Text("已选 3 项")
                    .font(.system(size: 11.5, weight: .semibold))
                Text("拖出 3 项")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 4.5)
                    .background(Capsule().fill(Paper.vermilion))
                HStack(spacing: 3.5) {
                    Image(systemName: "doc.on.doc")
                    Text("复制")
                }
                .font(.system(size: 11, weight: .semibold))
                .padding(.horizontal, 9)
                .padding(.vertical, 4.5)
                .background(Capsule().fill(Color.primary.opacity(0.08)))
                HStack(spacing: 3.5) {
                    Image(systemName: "trash")
                    Text("删除")
                }
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color.red)
                .padding(.horizontal, 9)
                .padding(.vertical, 4.5)
                .background(Capsule().fill(Color.red.opacity(0.11)))
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Capsule().fill(Color.white.opacity(0.95)))
            .overlay(Capsule().strokeBorder(Paper.vermilion.opacity(0.35), lineWidth: 1))
            .shadow(color: .black.opacity(0.14), radius: 10, y: 4)

            HStack(spacing: 18) {
                ForEach([
                    ("cursorarrow.click.2", "点击 / ⇧ 连选轨道零偏移"),
                    ("hand.draw", "单卡与多卡统一原生起拖"),
                    ("lock.shield", "多选移出防误关 · 拖空保留选区")
                ], id: \.1) { sym, text in
                    HStack(spacing: 5) {
                        Image(systemName: sym)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Paper.vermilion)
                        Text(text)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(24)
        .frame(width: multiSize.width, height: multiSize.height)
        .background(warmCanvas)
        let multiPng = try renderOffscreen2x(multiStage, size: multiSize, dark: false)
        try multiPng.write(to: URL(fileURLWithPath: "\(outDir)/multiselect-drag-guard.png"))

        // 3. Real-version WhatsNew Update Notice card
        let notesSize = CGSize(width: 740, height: 340)
        let notesStage = VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Paper.vermilion)
                        .frame(width: 34, height: 34)
                    Image(systemName: "sparkles")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(.white)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("PolaClip v1.0.0 · Build 53 更新说明")
                        .font(.system(size: 15, weight: .bold))
                    Text("自动匹配当前真实版本发布日志 · 拒绝重复旧文案")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text("b53 · 最新")
                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(Paper.vermilion)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Paper.vermilion.opacity(0.12)))
            }

            Divider().opacity(0.6)

            VStack(alignment: .leading, spacing: 10) {
                ForEach([
                    ("新特性", "三层图片预览：缩略图（480px）→ 停稳轻预览（720px）→ 空格全分辨率高清浮窗"),
                    ("体验优化", "120Hz 阻尼滑行 + 单/多卡统一原生拖拽，鼠标点选与 ⇧ 连选轨道零偏移"),
                    ("体验优化", "多选期间移出暗箱不误关，拖空取消保留选区，意外关闭 15 秒内重开自动恢复"),
                    ("问题修复", "修复升级后「更新说明」窗口重复显示旧版文案的问题，实时对齐当前版本记录")
                ], id: \.1) { badge, line in
                    HStack(alignment: .top, spacing: 8) {
                        Text(badge)
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(badge == "新特性" ? .white : Paper.vermilion)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(Capsule().fill(badge == "新特性" ? Paper.vermilion : Paper.vermilion.opacity(0.12)))
                        Text(line)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.primary.opacity(0.88))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            Spacer(minLength: 0)
            HStack {
                Text("后台静默下载 · 断点续传 · 本地验签就绪后一键安装")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("知道了")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(Paper.vermilion))
            }
        }
        .padding(22)
        .frame(width: notesSize.width - 36, height: notesSize.height - 36)
        .background(Color.white.opacity(0.96))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.black.opacity(0.08), lineWidth: 1))
        .shadow(color: .black.opacity(0.12), radius: 14, y: 6)
        .frame(width: notesSize.width, height: notesSize.height)
        .background(warmCanvas)
        let notesPng = try renderOffscreen2x(notesStage, size: notesSize, dark: false)
        try notesPng.write(to: URL(fileURLWithPath: "\(outDir)/real-version-update-guide.png"))
    }
}
