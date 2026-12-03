import AppKit
import CoreGraphics
import SwiftUI

/// Single sampled pixel in sRGB 8-bit space for the 7x7 optical color loupe.
struct OpticalPixelColor: Equatable, Sendable {
    let r: UInt8
    let g: UInt8
    let b: UInt8
    let a: UInt8
    let inBounds: Bool

    static let outOfBounds = OpticalPixelColor(r: 0, g: 0, b: 0, a: 0, inBounds: false)

    var hexString: String {
        String(format: "#%02X%02X%02X", r, g, b)
    }

    var rgbString: String {
        "rgb(\(r), \(g), \(b))"
    }

    /// Relative perceptual luminance in [0, 1] used to pick adaptive crosshair contrast.
    var relativeLuminance: Double {
        (0.2126 * Double(r) + 0.7152 * Double(g) + 0.0722 * Double(b)) / 255.0
    }

    var isLight: Bool {
        relativeLuminance > 0.56
    }

    var swiftUIColor: Color {
        Color(
            .sRGB,
            red: Double(r) / 255.0,
            green: Double(g) / 255.0,
            blue: Double(b) / 255.0,
            opacity: Double(a) / 255.0
        )
    }
}

/// Snapshot of a centered NxN (default 7x7) pixel neighborhood around a hovered point.
struct OpticalLoupeReading: Equatable, Sendable {
    let gridSize: Int
    /// Row-major `gridSize * gridSize` pixels from top-left to bottom-right.
    let pixels: [OpticalPixelColor]
    let center: OpticalPixelColor
    let pixelX: Int
    let pixelY: Int
    let imageWidth: Int
    let imageHeight: Int
}

/// High-speed cached sRGB bitmap sampler supporting 120fps 7x7 pixel-exact magnification.
final class OpticalPixelSampler: @unchecked Sendable {
    let width: Int
    let height: Int
    private let rgbaBytes: [UInt8]

    init?(cgImage: CGImage) {
        let w = cgImage.width
        let h = cgImage.height
        guard w > 0, h > 0 else { return nil }
        let bytesPerRow = w * 4
        var buffer = [UInt8](repeating: 0, count: bytesPerRow * h)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        // Use unpremultiplied or premultipliedLast RGBA8 in sRGB so RGB channels are accurate.
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        let drawn: Bool = buffer.withUnsafeMutableBytes { ptr in
            guard let base = ptr.baseAddress,
                  let ctx = CGContext(
                    data: base,
                    width: w,
                    height: h,
                    bitsPerComponent: 8,
                    bytesPerRow: bytesPerRow,
                    space: colorSpace,
                    bitmapInfo: bitmapInfo
                  ) else { return false }
            ctx.clear(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }
        self.width = w
        self.height = h
        self.rgbaBytes = buffer
    }

    convenience init?(image: NSImage) {
        var rect = CGRect(origin: .zero, size: image.size)
        guard let cg = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) else {
            return nil
        }
        self.init(cgImage: cg)
    }

    /// Reads a single top-left-origin pixel at `(x, y)` and un-premultiplies alpha cleanly.
    func pixel(atX x: Int, y: Int) -> OpticalPixelColor {
        guard x >= 0, x < width, y >= 0, y < height else {
            return .outOfBounds
        }
        let idx = (y * width + x) * 4
        let pr = rgbaBytes[idx]
        let pg = rgbaBytes[idx + 1]
        let pb = rgbaBytes[idx + 2]
        let a = rgbaBytes[idx + 3]
        if a == 255 || a == 0 {
            return OpticalPixelColor(r: pr, g: pg, b: pb, a: a, inBounds: true)
        }
        let af = Double(a) / 255.0
        let r = UInt8(min(255, max(0, (Double(pr) / af).rounded())))
        let g = UInt8(min(255, max(0, (Double(pg) / af).rounded())))
        let b = UInt8(min(255, max(0, (Double(pb) / af).rounded())))
        return OpticalPixelColor(r: r, g: g, b: b, a: a, inBounds: true)
    }

    /// Extracts an odd-sized `gridSize x gridSize` (default 7x7) reading centered at integer pixel `(cx, cy)`.
    func samplePixel(x cx: Int, y cy: Int, gridSize: Int = 7) -> OpticalLoupeReading {
        let size = max(3, gridSize | 1)
        let half = size / 2
        let clampedX = min(width - 1, max(0, cx))
        let clampedY = min(height - 1, max(0, cy))
        var grid: [OpticalPixelColor] = []
        grid.reserveCapacity(size * size)
        for dy in -half...half {
            for dx in -half...half {
                grid.append(pixel(atX: clampedX + dx, y: clampedY + dy))
            }
        }
        let center = pixel(atX: clampedX, y: clampedY)
        return OpticalLoupeReading(
            gridSize: size,
            pixels: grid,
            center: center,
            pixelX: clampedX,
            pixelY: clampedY,
            imageWidth: width,
            imageHeight: height
        )
    }

    /// Maps a SwiftUI view-space hover point inside `imageRect` (top-left origin) to an exact 7x7 pixel reading.
    /// Returns `nil` when `viewPoint` lies outside `imageRect`.
    func sample(at viewPoint: CGPoint, in imageRect: CGRect, gridSize: Int = 7) -> OpticalLoupeReading? {
        guard imageRect.width > 0, imageRect.height > 0, imageRect.contains(viewPoint) else {
            return nil
        }
        let normX = (viewPoint.x - imageRect.minX) / imageRect.width
        let normY = (viewPoint.y - imageRect.minY) / imageRect.height
        let px = min(width - 1, max(0, Int(floor(normX * CGFloat(width)))))
        let py = min(height - 1, max(0, Int(floor(normY * CGFloat(height)))))
        return samplePixel(x: px, y: py, gridSize: gridSize)
    }
}

/// Precision Figma / Leica-inspired 7x7 optical pixel loupe floating above the cursor.
struct OpticalColorLoupeView: View {
    let reading: OpticalLoupeReading
    let cursor: CGPoint
    let containerSize: CGSize

    private let lensDiameter: CGFloat = 116
    private let pillHeight: CGFloat = 28

    private var anchorCenter: CGPoint {
        let halfW = max(lensDiameter * 0.5 + 14, 76)
        let x = min(max(halfW, cursor.x), max(halfW, containerSize.width - halfW))
        let preferredAbove = cursor.y - (lensDiameter * 0.5 + 34)
        let y: CGFloat
        if preferredAbove >= lensDiameter * 0.5 + 10 {
            y = preferredAbove
        } else {
            // Flip below cursor when close to top edge so the lens never clips
            y = min(containerSize.height - (lensDiameter * 0.5 + pillHeight + 18), cursor.y + lensDiameter * 0.5 + 30)
        }
        return CGPoint(x: x, y: y)
    }

    var body: some View {
        let pos = anchorCenter
        let reticleDark = reading.center.isLight

        VStack(spacing: 7) {
            // Circular optical 7x7 pixel magnifier
            ZStack {
                Canvas { context, size in
                    let n = reading.gridSize
                    let cellW = size.width / CGFloat(n)
                    let cellH = size.height / CGFloat(n)
                    let centerIdx = n / 2

                    for row in 0..<n {
                        for col in 0..<n {
                            let sample = reading.pixels[row * n + col]
                            let rect = CGRect(
                                x: CGFloat(col) * cellW,
                                y: CGFloat(row) * cellH,
                                width: cellW + 0.4,
                                height: cellH + 0.4
                            )
                            if !sample.inBounds || sample.a < 255 {
                                let checkerDark = ((row + col) % 2 == 0)
                                context.fill(
                                    Path(rect),
                                    with: .color(checkerDark ? Color(white: 0.17) : Color(white: 0.25))
                                )
                            }
                            if sample.inBounds {
                                context.fill(Path(rect), with: .color(sample.swiftUIColor))
                            }
                        }
                    }

                    // Crisp 0.5pt pixel grid hairlines
                    var gridPath = Path()
                    for i in 1..<n {
                        let gx = CGFloat(i) * cellW
                        gridPath.move(to: CGPoint(x: gx, y: 0))
                        gridPath.addLine(to: CGPoint(x: gx, y: size.height))
                        let gy = CGFloat(i) * cellH
                        gridPath.move(to: CGPoint(x: 0, y: gy))
                        gridPath.addLine(to: CGPoint(x: size.width, y: gy))
                    }
                    context.stroke(gridPath, with: .color(.white.opacity(0.16)), lineWidth: 0.5)

                    // Center target pixel reticle (adaptive contrast + Leica vermilion accent ticks)
                    let cRect = CGRect(
                        x: CGFloat(centerIdx) * cellW,
                        y: CGFloat(centerIdx) * cellH,
                        width: cellW,
                        height: cellH
                    )
                    context.stroke(
                        Path(cRect.insetBy(dx: -0.5, dy: -0.5)),
                        with: .color(reticleDark ? Color.black.opacity(0.88) : Color.white.opacity(0.95)),
                        lineWidth: 1.6
                    )
                    context.stroke(
                        Path(cRect.insetBy(dx: 1.0, dy: 1.0)),
                        with: .color(reticleDark ? Color.white.opacity(0.75) : Color.black.opacity(0.65)),
                        lineWidth: 0.8
                    )
                }
                .frame(width: lensDiameter, height: lensDiameter)
                .clipShape(Circle())

                // Subtle Leica-style optical double-ring bezel
                Circle()
                    .strokeBorder(Color.black.opacity(0.68), lineWidth: 3.0)
                    .frame(width: lensDiameter, height: lensDiameter)

                Circle()
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(0.82),
                                Color.white.opacity(0.28),
                                Color.white.opacity(0.55)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1.4
                    )
                    .frame(width: lensDiameter - 2, height: lensDiameter - 2)

                // Micro vermilion registration pip at 12 o'clock on the lens bezel
                Circle()
                    .fill(Paper.vermilion)
                    .frame(width: 4.5, height: 4.5)
                    .offset(y: -(lensDiameter * 0.5 - 2))
            }
            .shadow(color: .black.opacity(0.45), radius: 14, y: 6)

            // Velvet-dark optical Hex readout capsule
            HStack(spacing: 6) {
                Circle()
                    .fill(reading.center.swiftUIColor)
                    .frame(width: 12, height: 12)
                    .overlay(
                        Circle().strokeBorder(Color.white.opacity(0.45), lineWidth: 0.8)
                    )

                Text(reading.center.hexString)
                    .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(Color(red: 0.97, green: 0.95, blue: 0.92))

                Text("\(reading.pixelX),\(reading.pixelY)")
                    .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(Color.white.opacity(0.52))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                Capsule()
                    .fill(Color(red: 0.09, green: 0.10, blue: 0.12).opacity(0.94))
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.8))
                    .shadow(color: .black.opacity(0.38), radius: 10, y: 4)
            )
        }
        .position(x: pos.x, y: pos.y)
        .allowsHitTesting(false)
    }
}
