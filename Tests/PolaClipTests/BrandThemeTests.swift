import AppKit
import SwiftUI
import XCTest
@testable import PolaClip

@MainActor
final class BrandThemeTests: XCTestCase {
    private func rgb(_ c: NSColor) -> (Int, Int, Int) {
        let s = c.usingColorSpace(.sRGB)!
        return (Int((s.redComponent * 255).rounded()), Int((s.greenComponent * 255).rounded()), Int((s.blueComponent * 255).rounded()))
    }

    func testAccentIsVermilionEverywhere() {
        XCTAssertEqual(Paper.accentHex, 0xFF5A36)
        XCTAssertTrue(rgb(Paper.accentNS) == (0xFF, 0x5A, 0x36))
        XCTAssertTrue(rgb(NSColor(Paper.accent)) == (0xFF, 0x5A, 0x36), "Paper.accent must no longer be system / adjust blue")
        XCTAssertTrue(rgb(NSColor(Paper.vermilion)) == (0xFF, 0x5A, 0x36))
        XCTAssertTrue(rgb(.shutterVermilion) == (0xFF, 0x5A, 0x36))
    }

    func testChinDashIsASingleShortVermilionDash() {
        XCTAssertEqual(ChinDashMark.size, CGSize(width: 12, height: 2))
        let host = NSHostingView(rootView: ChinDashMark())
        host.frame = NSRect(origin: .zero, size: ChinDashMark.size)
        let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        host.cacheDisplay(in: host.bounds, to: rep)
        let mid = rep.colorAt(x: rep.pixelsWide / 2, y: rep.pixelsHigh / 2)!
        XCTAssertTrue(rgb(mid) == (0xFF, 0x5A, 0x36), "the chin dash is one vermilion colour, not red / amber / blue")
    }

    func testGlassSpecularStops() {
        XCTAssertEqual(GlassSpec.specular(.light).top, 0.30)
        XCTAssertEqual(GlassSpec.specular(.light).fade, 0.04)
        XCTAssertEqual(GlassSpec.specular(.dark).top, 0.16)
        XCTAssertEqual(GlassSpec.specular(.dark).fade, 0.02)
        XCTAssertEqual(GlassSpec.rimWidth, 0.75)
    }

    func testMenuBarIconMatchesBrandGlyph() {
        for unread in [false, true] {
            let img = MenuBarIcon.make(unread: unread)
            XCTAssertTrue(img.isTemplate)
            XCTAssertEqual(img.size, NSSize(width: 18, height: 18))
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 36, pixelsHigh: 36, bitsPerSample: 8,
                                       samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                       colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            rep.size = img.size
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            img.draw(in: NSRect(origin: .zero, size: img.size))
            NSGraphicsContext.restoreGraphicsState()
            // Bitmap rows run top-down: pt (x, y-from-top) → px (2x, 2y).
            func alpha(_ x: CGFloat, _ y: CGFloat) -> CGFloat { rep.colorAt(x: Int(x * 2), y: Int(y * 2))!.alphaComponent }
            XCTAssertGreaterThan(alpha(6.0, 4.2), 0.8, "clip jaw sits at the top")
            XCTAssertLessThan(alpha(9.0, 2.3), 0.2, "eyelet hole is cut out")
            XCTAssertGreaterThan(alpha(2.35, 10), 0.8, "card frame left edge")
            XCTAssertGreaterThan(alpha(6.0, 10.05), 0.8, "second text line")
            XCTAssertLessThan(alpha(11.5, 12.3), 0.2, "third line is the shortest")
            XCTAssertGreaterThan(alpha(9.0, 14.8), 0.8, "chin dash")
            XCTAssertLessThan(alpha(9.0, 6.3), 0.2, "gap between clip and lines")
            if unread { XCTAssertGreaterThan(alpha(15.1, 4.3), 0.8, "unread badge") }
        }
    }
}
