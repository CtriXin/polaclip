import XCTest
@testable import PolaClip

final class Wave5GuideTests: XCTestCase {

    // MARK: - Launch Decision State Machine

    func testFreshInstallShowsOnboardingOnly() {
        let decision = GuideState.decideLaunch(
            onboardingDone: false,
            lastSeenGuideBuild: 0,
            currentBuild: 35,
            isDemo: false
        )
        XCTAssertEqual(decision, .onboarding)
    }

    func testFreshInstallCompletionPreventsWhatsNewStacking() {
        let suiteName = "io.github.ctrixin.polaclip.tests.guide.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        MainActor.assumeIsolated {
            let settings = PolaSettings(defaults: defaults)
            XCTAssertFalse(settings.onboardingDone)
            XCTAssertEqual(settings.lastSeenGuideBuild, 0)

            // Fresh install launches onboarding
            XCTAssertEqual(
                GuideState.decideLaunch(
                    onboardingDone: settings.onboardingDone,
                    lastSeenGuideBuild: settings.lastSeenGuideBuild,
                    currentBuild: 35
                ),
                .onboarding
            )

            // Completing or skipping onboarding marks BOTH onboardingDone and lastSeenGuideBuild
            GuideState.completeOnboarding(settings: settings, currentBuild: 35)
            XCTAssertTrue(settings.onboardingDone)
            XCTAssertEqual(settings.lastSeenGuideBuild, 35)

            // Next launch on same build must NOT stack What's New
            XCTAssertEqual(
                GuideState.decideLaunch(
                    onboardingDone: settings.onboardingDone,
                    lastSeenGuideBuild: settings.lastSeenGuideBuild,
                    currentBuild: 35
                ),
                .none
            )
        }
    }

    func testExistingUserUpgradingShowsWhatsNewOnce() {
        let suiteName = "io.github.ctrixin.polaclip.tests.guide.upgrade.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        MainActor.assumeIsolated {
            let settings = PolaSettings(defaults: defaults)
            // Legacy Build 34 user: onboardingDone == true, lastSeenGuideBuild == 0
            settings.onboardingDone = true
            XCTAssertEqual(settings.lastSeenGuideBuild, 0)

            XCTAssertEqual(
                GuideState.decideLaunch(
                    onboardingDone: settings.onboardingDone,
                    lastSeenGuideBuild: settings.lastSeenGuideBuild,
                    currentBuild: 35
                ),
                .whatsNew(build: 35)
            )

            // Dismissing What's New records build 35
            GuideState.markWhatsNewSeen(settings: settings, currentBuild: 35)
            XCTAssertEqual(settings.lastSeenGuideBuild, 35)

            // Subsequent launch on build 35 is silent
            XCTAssertEqual(
                GuideState.decideLaunch(
                    onboardingDone: settings.onboardingDone,
                    lastSeenGuideBuild: settings.lastSeenGuideBuild,
                    currentBuild: 35
                ),
                .none
            )

            // Future upgrade to build 36 triggers What's New again once
            XCTAssertEqual(
                GuideState.decideLaunch(
                    onboardingDone: settings.onboardingDone,
                    lastSeenGuideBuild: settings.lastSeenGuideBuild,
                    currentBuild: 36
                ),
                .whatsNew(build: 36)
            )
        }
    }

    func testManualReplayDoesNotRegressLastSeenBuild() {
        let suiteName = "io.github.ctrixin.polaclip.tests.guide.replay.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        MainActor.assumeIsolated {
            let settings = PolaSettings(defaults: defaults)
            settings.onboardingDone = true
            settings.lastSeenGuideBuild = 40

            GuideState.completeOnboarding(settings: settings, currentBuild: 35)
            XCTAssertEqual(settings.lastSeenGuideBuild, 40)
        }
    }

    func testDemoModeNeverShowsGuide() {
        XCTAssertEqual(
            GuideState.decideLaunch(onboardingDone: false, lastSeenGuideBuild: 0, currentBuild: 35, isDemo: true),
            .none
        )
        XCTAssertEqual(
            GuideState.decideLaunch(onboardingDone: true, lastSeenGuideBuild: 34, currentBuild: 35, isDemo: true),
            .none
        )
    }

    // MARK: - Interactive Sample OCR + Big-Bang Flow

    func testSampleOCRDefaultDemoSelectionAndTokenization() {
        let text = GuideSampleOCRCard.extractText(in: GuideSampleOCRCard.defaultDemoRect)
        XCTAssertTrue(text.contains("849201"))
        XCTAssertTrue(text.contains("Oat Latte"))
        XCTAssertTrue(text.contains("B302"))

        let tokens = TextTokenizer.explode(text, granularity: .word)
        XCTAssertFalse(tokens.isEmpty)
        let picked = Set(tokens.filter { $0.text == "849201" || $0.text == "Oat" || $0.text == "Latte" }.map(\.id))
        let joined = TextTokenizer.joinSelected(tokens, selectedIDs: picked)
        XCTAssertEqual(joined, "849201 Oat Latte")
    }

    func testSampleOCREmptyOrTinySelectionBehavior() {
        XCTAssertEqual(GuideSampleOCRCard.extractText(in: .zero), "")
        // A small drag near the bottom falls back to the nearest line so users never hit a dead end.
        let nearBottom = GuideSampleOCRCard.extractText(in: CGRect(x: 0.4, y: 0.96, width: 0.1, height: 0.03))
        XCTAssertTrue(nearBottom.contains("polaclip.dev"))
    }

    // MARK: - Interactive Sample Sticky Note Playground

    func testSampleStickyBurnAfterCopyAndReset() {
        var state = GuideSampleStickyState()
        XCTAssertEqual(state.remainingCount, 3)
        XCTAssertFalse(state.isAllBurned)

        let first = state.copyAndBurn(lineID: 0)
        XCTAssertEqual(first, "849201")
        XCTAssertEqual(state.remainingCount, 2)
        XCTAssertEqual(state.lastCopied, "849201")

        _ = state.copyAndBurn(lineID: 1)
        _ = state.copyAndBurn(lineID: 2)
        XCTAssertTrue(state.isAllBurned)
        XCTAssertEqual(state.remainingCount, 0)

        state.reset()
        XCTAssertEqual(state.remainingCount, 3)
        XCTAssertFalse(state.isAllBurned)
        XCTAssertNil(state.lastCopied)
    }

    // MARK: - Guide Catalog & Wording Rules

    func testGuideCatalogHighlightsAndWording() {
        XCTAssertEqual(GuideCatalog.currentGuideBuild, 35)
        XCTAssertEqual(GuideCatalog.highlights.count, 3)
        XCTAssertEqual(OnboardingStep.allCases.count, 5)
        for h in GuideCatalog.highlights {
            XCTAssertFalse(h.title.contains("幽灵"), "Must never use forbidden wording")
            XCTAssertFalse(h.detail.contains("幽灵"), "Must never use forbidden wording")
            XCTAssertNotNil(h.targetStep)
        }
    }

    func testReleaseNoteEntryDecodesLegacyNotesAndStructuredFields() throws {
        let json = """
        [
          {"version":"1.0.0","build":34,"date":"2026-11-29","notes":["新增原位 OCR"]},
          {"version":"1.0.0","build":35,"date":"2026-11-30","features":["新增交互引导"],"improvements":["优化动效"],"fixes":[]}
        ]
        """.data(using: .utf8)!
        let entries = try JSONDecoder().decode([ReleaseNoteEntry].self, from: json)
        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(entries[0].features, ["新增原位 OCR"])
        XCTAssertEqual(entries[1].features, ["新增交互引导"])
        XCTAssertEqual(entries[1].improvements, ["优化动效"])
    }
}
