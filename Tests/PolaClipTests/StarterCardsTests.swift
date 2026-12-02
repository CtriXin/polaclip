import Foundation
import XCTest
@testable import PolaClip

@MainActor
final class StarterCardsTests: XCTestCase {

    func testShouldSeedFreshInstallStrictlyGuardsUpgradingAndExistingUsers() {
        // Genuine brand-new install -> true
        XCTAssertTrue(StarterCardSeeder.shouldSeedFreshInstall(
            isDemo: false,
            onboardingDone: false,
            lastSeenGuideBuild: 0,
            starterCardsSeeded: false,
            hasPinnedItems: false,
            isPaired: false
        ))

        // Any existing/upgrading user signal -> MUST be false
        XCTAssertFalse(StarterCardSeeder.shouldSeedFreshInstall(
            isDemo: true, onboardingDone: false, lastSeenGuideBuild: 0,
            starterCardsSeeded: false, hasPinnedItems: false, isPaired: false
        ))
        XCTAssertFalse(StarterCardSeeder.shouldSeedFreshInstall(
            isDemo: false, onboardingDone: true, lastSeenGuideBuild: 0,
            starterCardsSeeded: false, hasPinnedItems: false, isPaired: false
        ))
        XCTAssertFalse(StarterCardSeeder.shouldSeedFreshInstall(
            isDemo: false, onboardingDone: false, lastSeenGuideBuild: 48,
            starterCardsSeeded: false, hasPinnedItems: false, isPaired: false
        ))
        XCTAssertFalse(StarterCardSeeder.shouldSeedFreshInstall(
            isDemo: false, onboardingDone: false, lastSeenGuideBuild: 0,
            starterCardsSeeded: true, hasPinnedItems: false, isPaired: false
        ))
        XCTAssertFalse(StarterCardSeeder.shouldSeedFreshInstall(
            isDemo: false, onboardingDone: false, lastSeenGuideBuild: 0,
            starterCardsSeeded: false, hasPinnedItems: true, isPaired: false
        ))
        XCTAssertFalse(StarterCardSeeder.shouldSeedFreshInstall(
            isDemo: false, onboardingDone: false, lastSeenGuideBuild: 0,
            starterCardsSeeded: false, hasPinnedItems: false, isPaired: true
        ))
    }

    func testStarterCardsRenderOCRReadableGuideImageAndClassifySecretDemoKey() throws {
        // 1. Secret demo card must trigger Secret Shield automatically
        XCTAssertEqual(ClipStore.classify(StarterCardSeeder.sampleSecretCardText), .secret)

        // 2. Guide card image must render crisp 1080x720 PNG and be readable by offline Apple Vision OCR
        let png = try XCTUnwrap(StarterCardSeeder.renderInteractiveGuideCardPNG())
        XCTAssertGreaterThan(png.count, 10_000)

        let tmpURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("polaclip-starter-test-\(UUID().uuidString).png")
        try png.write(to: tmpURL)
        defer { try? FileManager.default.removeItem(at: tmpURL) }

        let blocks = try ImageOCR.recognizeBlocksSync(url: tmpURL).get()
        let fullText = blocks.map(\.text).joined(separator: " ")
        XCTAssertFalse(blocks.isEmpty, "Starter guide image must yield OCR blocks for instant Big-Bang testing")
        XCTAssertTrue(fullText.contains("PolaClip") || fullText.contains("暗盒"), "OCR should recognize guide card text, got: \(fullText)")
    }
}
