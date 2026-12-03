import CoreGraphics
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
}
