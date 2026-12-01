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
}
