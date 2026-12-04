import AppKit
import Vision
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
        XCTAssertEqual(GuideCatalog.currentGuideBuild, 37)
        XCTAssertEqual(GuideCatalog.highlights.count, 3)
        XCTAssertEqual(OnboardingStep.allCases.count, 5)
        for h in GuideCatalog.highlights {
            XCTAssertFalse(h.title.contains("幽灵"), "Must never use forbidden wording")
            XCTAssertFalse(h.detail.contains("幽灵"), "Must never use forbidden wording")
            XCTAssertNotNil(h.targetStep)
        }
    }

    func testInstalledReleaseNotesFollowTheBuildsJustLanded() {
        let notes = [
            ReleaseNoteEntry(version: "1.0.0", build: 50, date: "", features: ["a"], improvements: [], fixes: []),
            ReleaseNoteEntry(version: "1.0.0", build: 51, date: "", features: ["b"], improvements: [], fixes: []),
            ReleaseNoteEntry(version: "1.0.0", build: 52, date: "", features: ["c"], improvements: [], fixes: []),
        ]
        XCTAssertEqual(
            AppUpdater.notesForUpgrade(afterBuild: 50, throughBuild: 52, in: notes).map(\.build),
            [52, 51]
        )
        XCTAssertEqual(
            AppUpdater.notesForUpgrade(afterBuild: 0, throughBuild: 52, in: notes).map(\.build),
            [52],
            "Unknown previous build must not dump the whole history"
        )
        XCTAssertEqual(AppUpdater.notesForUpgrade(afterBuild: 52, throughBuild: 52, in: notes).map(\.build), [])

        XCTAssertFalse(AppUpdater.isInstallReached(
            currentVersion: "1.0.0", currentBuild: 51, targetVersion: "1.0.0", targetBuild: 52
        ))
        XCTAssertTrue(AppUpdater.isInstallReached(
            currentVersion: "1.0.0", currentBuild: 52, targetVersion: "1.0.0", targetBuild: 52
        ))
        XCTAssertTrue(AppUpdater.isInstallReached(
            currentVersion: "1.0.0", currentBuild: 53, targetVersion: "1.0.0", targetBuild: 52
        ))

        L10n.overrideForTesting = .simplifiedChinese
        defer { L10n.overrideForTesting = nil }
        let upgraded = PendingWhatsNew(
            fromVersion: "1.0.0", fromBuild: 50, toVersion: "1.0.0", toBuild: 52, releases: notes
        )
        XCTAssertEqual(upgraded.headline, "已更新至 PolaClip v1.0.0 (Build 52)")
        XCTAssertEqual(upgraded.subtitle, "自 v1.0.0 (Build 50) 升级 · 本次更新记录")

        let skippedVersion = PendingWhatsNew(
            fromVersion: "", fromBuild: 50, toVersion: "1.0.0", toBuild: 52, releases: Array(notes.suffix(2))
        )
        XCTAssertEqual(skippedVersion.subtitle, "自 Build 50 以来的更新记录")

        let currentOnly = PendingWhatsNew(
            fromVersion: "1.0.0", fromBuild: 52, toVersion: "1.0.0", toBuild: 52, releases: [notes[2]]
        )
        XCTAssertEqual(currentOnly.headline, "PolaClip v1.0.0 (Build 52)")
        XCTAssertEqual(currentOnly.subtitle, "本版更新记录")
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

    // MARK: - P0 Fixes Regression Tests (Wave 5)

    func testUpdaterInstallHelperUsesHiddenSameVolumeAtomicSwap() {
        let script = AppUpdater.buildInstallHelperScript()
        XCTAssertTrue(script.contains("PARENT_DIR=\"$(/usr/bin/dirname \"$TARGET\")\""))
        XCTAssertTrue(script.contains("STAGING=\"${PARENT_DIR}/.polaclip-stage-$$\""))
        XCTAssertTrue(script.contains("BACKUP=\"${PARENT_DIR}/.polaclip-backup-$$\""))
        XCTAssertFalse(script.contains("${TARGET}.new.$$"), "Must never create Launchpad-visible .new.<pid> app bundle")
        XCTAssertFalse(script.contains("/tmp/PolaClip-backup"), "Must never move backup across volumes into /tmp")
        XCTAssertFalse(script.contains("mv \"$TARGET\" \"$BACKUP\" 2>/dev/null || true"), "Must never swallow backup mv failure")
        XCTAssertTrue(script.contains("if ! /bin/mv \"$TARGET\" \"$BACKUP\""))
    }

    func testVisionOCRConfigurationForMixedChineseEnglish() {
        let req = VNRecognizeTextRequest()
        ImageOCR.configureTextRequest(req)
        XCTAssertEqual(req.recognitionLevel, .accurate)
        XCTAssertTrue(req.usesLanguageCorrection)
        XCTAssertEqual(req.recognitionLanguages, ["zh-Hans", "en-US", "zh-Hant"])
        XCTAssertEqual(req.minimumTextHeight, 0.0)
        if #available(macOS 13.0, *) {
            XCTAssertEqual(req.revision, VNRecognizeTextRequestRevision3)
            XCTAssertFalse(req.automaticallyDetectsLanguage)
        }
    }

    func testVisionOCRMixedChineseEnglishMultiLineNoDroppedRows() throws {
        let width = 920
        let height = 340
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()

        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 28, weight: .medium),
            .foregroundColor: NSColor.black,
        ]
        let sampleLines = [
            "第一行 PolaClip Build 35 离线识别",
            "Second Line 取餐码 849201 Oat Latte",
            "第三行 Apple Vision Revision 3 测试",
            "Fourth Line 会议室 B302 Review 方案",
        ]
        for (idx, line) in sampleLines.enumerated() {
            let y = CGFloat(height - 70 - idx * 68)
            (line as NSString).draw(at: NSPoint(x: 36, y: y), withAttributes: attrs)
        }
        NSGraphicsContext.restoreGraphicsState()

        let pngData = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ocr-mixed-\(UUID().uuidString).png")
        try pngData.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let blocks = try ImageOCR.recognizeBlocksSync(url: url).get()
        let joined = blocks.map(\.text).joined(separator: "\n")
        XCTAssertGreaterThanOrEqual(blocks.count, 4, "Should recognize all 4 mixed zh/en lines, got: \(joined)")
        XCTAssertTrue(joined.contains("849201"), "Missing OTP line in OCR result: \(joined)")
        XCTAssertTrue(joined.contains("B302"), "Missing 4th line in OCR result: \(joined)")
    }

    func testSpeakButtonLabelAdaptsToPolaCastAvailability() {
        XCTAssertEqual(PolaCastQuickAction.buttonTitle(installed: true, isSpeaking: false), "🔊 朗读")
        XCTAssertEqual(PolaCastQuickAction.buttonTitle(installed: false, isSpeaking: false), "🔊 朗读")
        XCTAssertEqual(PolaCastQuickAction.buttonTitle(installed: false, isSpeaking: true), "⏹ 停止朗读")
        XCTAssertEqual(PolaCastQuickAction.compactButtonLabel(installed: true, isSpeaking: false).title, "朗读")
        XCTAssertEqual(PolaCastQuickAction.compactButtonLabel(installed: false, isSpeaking: false).title, "朗读")
        XCTAssertEqual(PolaCastQuickAction.compactButtonLabel(installed: false, isSpeaking: true).title, "停止朗读")
    }

    func testPrepareImageForOCRUpscalesSmallAndPreservesLarge() throws {
        func makeImage(w: Int, h: Int) throws -> CGImage {
            let ctx = try XCTUnwrap(CGContext(
                data: nil, width: w, height: h,
                bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            return try XCTUnwrap(ctx.makeImage())
        }

        let small = try makeImage(w: 640, h: 320)
        let upscaled = ImageOCR.prepareImageForOCR(small)
        XCTAssertEqual(upscaled.width, 1280)
        XCTAssertEqual(upscaled.height, 640)

        let large = try makeImage(w: 1800, h: 900)
        let kept = ImageOCR.prepareImageForOCR(large)
        XCTAssertEqual(kept.width, 1800)
        XCTAssertEqual(kept.height, 900)
    }

    // MARK: - Wave 5.1 Cache Health & Spacer Image Filter

    func testDegenerateSpacerImageFilteredOut() {
        XCTAssertFalse(ClipboardWatcher.isUsableClipboardImage(CGSize(width: 2, height: 1)))
        XCTAssertFalse(ClipboardWatcher.isUsableClipboardImage(CGSize(width: 7, height: 7)))
        XCTAssertTrue(ClipboardWatcher.isUsableClipboardImage(CGSize(width: 8, height: 8)))
        XCTAssertTrue(ClipboardWatcher.isUsableClipboardImage(CGSize(width: 1200, height: 800)))
    }

    func testCacheHealthRetentionExpiryOrphanGCAndLRUCap() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("polaclip-cache-test-\(UUID().uuidString)", isDirectory: true)
        let cacheDir = root.appendingPathComponent("cache", isDirectory: true)
        let updDir = root.appendingPathComponent("updates", isDirectory: true)
        let vaultDir = root.appendingPathComponent("vault", isDirectory: true)
        try fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: updDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: vaultDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let now = Date()
        func writeFile(_ url: URL, bytes: Int, ageSeconds: TimeInterval) throws {
            try Data(repeating: 0x41, count: bytes).write(to: url)
            try fm.setAttributes([.modificationDate: now.addingTimeInterval(-ageSeconds)], ofItemAtPath: url.path)
        }

        // 1. Expired update DMG (10 days old)
        let oldDmg = updDir.appendingPathComponent("old.dmg")
        try writeFile(oldDmg, bytes: 400, ageSeconds: 10 * 86_400)

        // 2. Orphan image in cacheDir (2 hours old, not in activeReferencedPaths)
        let orphanImg = cacheDir.appendingPathComponent("orphan.png")
        try writeFile(orphanImg, bytes: 300, ageSeconds: 7200)

        // 3. Two active images within retention window, combined 1000 bytes (> maxBytes 600)
        let olderActive = cacheDir.appendingPathComponent("older.png")
        let newerActive = cacheDir.appendingPathComponent("newer.png")
        try writeFile(olderActive, bytes: 500, ageSeconds: 3600)
        try writeFile(newerActive, bytes: 500, ageSeconds: 120)

        // 4. Whitelisted Pinboard vault file (MUST NEVER BE TOUCHED)
        let vaultFile = vaultDir.appendingPathComponent("pinboard.vault")
        try writeFile(vaultFile, bytes: 900, ageSeconds: 90 * 86_400)

        let report = CacheHealthManager.runAutomaticCleanup(
            directories: [cacheDir, updDir],
            primaryCacheDir: cacheDir,
            activeReferencedPaths: [olderActive.path, newerActive.path],
            retentionDays: 7,
            maxBytes: 600,
            now: now
        )

        XCTAssertFalse(fm.fileExists(atPath: oldDmg.path), "Expired DMG should be deleted")
        XCTAssertFalse(fm.fileExists(atPath: orphanImg.path), "Orphan cache file should be GC'd")
        XCTAssertFalse(fm.fileExists(atPath: olderActive.path), "Oldest file should be LRU-evicted to stay <= maxBytes")
        XCTAssertTrue(fm.fileExists(atPath: newerActive.path), "Newest active file should remain")
        XCTAssertTrue(fm.fileExists(atPath: vaultFile.path), "Vault outside managed dirs must remain untouched")
        XCTAssertEqual(report.removedFiles, 3)
        XCTAssertEqual(report.remainingBytes, 500)

        // Manual clear wipes remaining temp cache, still preserving vault
        let cleared = CacheHealthManager.clearAllTemporaryCaches(directories: [cacheDir, updDir])
        XCTAssertEqual(cleared.remainingBytes, 0)
        XCTAssertTrue(fm.fileExists(atPath: vaultFile.path))
    }

    func testCacheRetentionOptionNormalizationAndPersistence() {
        XCTAssertEqual(CacheRetentionOption.normalize(1), 1)
        XCTAssertEqual(CacheRetentionOption.normalize(3), 3)
        XCTAssertEqual(CacheRetentionOption.normalize(7), 7)
        XCTAssertEqual(CacheRetentionOption.normalize(14), 14)
        XCTAssertEqual(CacheRetentionOption.normalize(30), 30)
        XCTAssertEqual(CacheRetentionOption.normalize(99), 7)

        let suite = "io.github.ctrixin.polaclip.tests.cache.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        MainActor.assumeIsolated {
            let s = PolaSettings(defaults: defaults)
            XCTAssertEqual(s.cacheRetentionDays, 7)
            s.cacheRetentionDays = 14
            XCTAssertEqual(PolaSettings(defaults: defaults).cacheRetentionDays, 14)
        }
    }
}
