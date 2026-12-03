import SwiftUI
import XCTest
@testable import PolaClip

final class SoundEngineTests: XCTestCase {
    func testSynthesizedWAVsAreDeterministicAndWithinHeadroom() throws {
        let sounds: [(name: String, duration: Double, render: () -> Data)] = [
            ("Leica shutter", 0.130, SoundEngine.leicaShutterWAV),
            ("Hasselblad shutter", 0.220, SoundEngine.hasselbladShutterWAV),
            ("Polaroid shutter", 0.240, SoundEngine.polaroidShutterWAV),
            ("Soft chime", 0.215, SoundEngine.softChimeWAV),
            ("Soft chime image", 0.155, SoundEngine.softChimeImageWAV),
            ("Paper pen", 0.145, SoundEngine.paperPenWriteWAV),
            ("Image copy", 0.075, SoundEngine.softImageCopyWAV),
            ("Stamp", 0.085, SoundEngine.stampWAV)
        ]
        for sound in sounds {
            let wav = sound.render()
            XCTAssertEqual(wav, sound.render(), sound.name)
            guard wav.count >= 44 else {
                XCTFail("Incomplete WAV header: \(sound.name)")
                continue
            }
            func integer<T: FixedWidthInteger>(at offset: Int, as type: T.Type) -> T {
                wav.withUnsafeBytes { T(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: type)) }
            }
            XCTAssertEqual(String(decoding: wav[0..<4], as: UTF8.self), "RIFF")
            XCTAssertEqual(integer(at: 4, as: UInt32.self), UInt32(wav.count - 8))
            XCTAssertEqual(String(decoding: wav[8..<16], as: UTF8.self), "WAVEfmt ")
            XCTAssertEqual(integer(at: 16, as: UInt32.self), 16)
            XCTAssertEqual(integer(at: 20, as: UInt16.self), 1)
            XCTAssertEqual(integer(at: 22, as: UInt16.self), 1)
            XCTAssertEqual(integer(at: 24, as: UInt32.self), 44_100)
            XCTAssertEqual(integer(at: 28, as: UInt32.self), 88_200)
            XCTAssertEqual(integer(at: 32, as: UInt16.self), 2)
            XCTAssertEqual(integer(at: 34, as: UInt16.self), 16)
            XCTAssertEqual(String(decoding: wav[36..<40], as: UTF8.self), "data")
            XCTAssertEqual(integer(at: 40, as: UInt32.self), UInt32(wav.count - 44))
            XCTAssertEqual((wav.count - 44) % 2, 0)
            let amplitude = stride(from: 44, to: wav.count - 1, by: 2).map {
                Double(integer(at: $0, as: Int16.self)) / Double(Int16.max)
            }
            XCTAssertEqual(Double(amplitude.count) / 44_100, sound.duration, accuracy: 0.001)
            XCTAssertTrue(amplitude.allSatisfy(\.isFinite), sound.name)
            let peak = try XCTUnwrap(amplitude.map(abs).max(), sound.name)
            XCTAssertGreaterThan(peak, 0.60, sound.name)
            XCTAssertLessThan(peak, 0.98, sound.name)
            XCTAssertEqual(amplitude.first, 0, sound.name)
            XCTAssertEqual(amplitude.last, 0, sound.name)
        }
    }
}

@MainActor
final class CaptureFeedbackSettingsTests: XCTestCase {
    func testDefaultsAndIndependentSelectionsSurviveRelaunch() {
        let suite = "polaclip.test.capture-feedback.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = PolaSettings(defaults: defaults)
        XCTAssertEqual(settings.shutterSoundStyle, .leica)
        XCTAssertEqual(settings.copySoundStyle, .systemChime)
        XCTAssertEqual(settings.screenshotAnimationStyle, .dynamicIsland)
        settings.shutterSoundStyle = .hasselblad
        settings.copySoundStyle = .stamp
        settings.screenshotAnimationStyle = .ghostLens
        let reloaded = PolaSettings(defaults: defaults)
        XCTAssertTrue(reloaded.sound)
        XCTAssertEqual(reloaded.shutterSoundStyle, .hasselblad)
        XCTAssertEqual(reloaded.copySoundStyle, .stamp)
        XCTAssertEqual(reloaded.screenshotAnimationStyle, .ghostLens)
    }

    func testFirstScreenshotShowcaseRunsOnceThenReturnsToDynamicIsland() {
        let suite = "polaclip.test.shutter-showcase.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = PolaSettings(defaults: defaults)
        XCTAssertEqual(settings.screenshotAnimationStyle, .dynamicIsland)
        XCTAssertFalse(settings.shutterShowcaseSeen)

        let first = settings.resolveScreenshotAnimationForCapture()
        XCTAssertEqual(first.style, .ghostLens)
        XCTAssertTrue(first.isFirstShowcase)
        XCTAssertTrue(settings.shutterShowcaseSeen)

        let second = settings.resolveScreenshotAnimationForCapture()
        XCTAssertEqual(second.style, .dynamicIsland)
        XCTAssertFalse(second.isFirstShowcase)

        let reloaded = PolaSettings(defaults: defaults)
        XCTAssertTrue(reloaded.shutterShowcaseSeen)
        let third = reloaded.resolveScreenshotAnimationForCapture()
        XCTAssertEqual(third.style, .dynamicIsland)
        XCTAssertFalse(third.isFirstShowcase)
    }

    func testSecretsIgnoreChineseProseWithNumeralsAndNamespacedUUIDs() {
        XCTAssertFalse(Secrets.isSecret("之前打包功能是你做的吗？如果是的话，你帮我把你打包的能力和用哪个key，包括这个权限在哪里，去给这个会话发一下，他说他找不到"))
        XCTAssertFalse(Secrets.isSecret("mcp:8078e4e5-e714-4e75-9541-1f0e4b873500"))
        XCTAssertFalse(Secrets.isSecret("thread:92bfb83c-266c-4974-a69b-08ec9e7134c5"))
        XCTAssertFalse(Secrets.isSecret("sha256:2183413f9abdf3ee62d78a9f7e2fd8811c556c2067de5ab713719ac7d9b7da36"))
        XCTAssertTrue(Secrets.isSecret("sk-proj-abcDEF1234567890xyzABC"))
        XCTAssertTrue(Secrets.isSecret("AA~rXL.6T50^UGO"))
    }

    func testRichToMarkdownConvertsHeadingsTablesLinksListsAndTSV() {
        let html = """
        <h1>项目周报</h1>
        <p>请查看 <strong>核心指标</strong> 与 <a href="https://example.com/report">在线报表</a>。</p>
        <ul><li>完成同步</li><li>修复音效</li></ul>
        <table><tr><th>平台</th><th>状态</th></tr><tr><td>macOS</td><td>已上线</td></tr></table>
        <pre><code class="language-swift">print("ok")</code></pre>
        """.data(using: .utf8)!
        let md = RichToMarkdown.convert(text: "项目周报 请查看 核心指标 与 在线报表。", htmlData: html, rtfData: nil)
        XCTAssertNotNil(md)
        XCTAssertTrue(md?.contains("# 项目周报") == true)
        XCTAssertTrue(md?.contains("**核心指标**") == true)
        XCTAssertTrue(md?.contains("[在线报表](https://example.com/report)") == true)
        XCTAssertTrue(md?.contains("- 完成同步") == true)
        XCTAssertTrue(md?.contains("| 平台 | 状态 |") == true)
        XCTAssertTrue(md?.contains("```swift") == true)

        let tsv = "设备\t版本\nMac\t31\nAndroid\t11"
        let tsvMD = RichToMarkdown.convert(text: tsv, htmlData: nil, rtfData: nil)
        XCTAssertEqual(tsvMD, "| 设备 | 版本 |\n| --- | --- |\n| Mac | 31 |\n| Android | 11 |")

        // Unstructured plain prose must NOT fabricate fake Markdown.
        XCTAssertNil(RichToMarkdown.convert(text: "今天天气真不错，下午去喝咖啡吧。", htmlData: nil, rtfData: nil))
    }

    @MainActor
    func testMotionOffSwitchesPersistAndOverrideIndependentlyAndGlobally() throws {
        let suite = "polaclip.test.motion-switches.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = PolaSettings(defaults: defaults)
        // Defaults: master off-switch is false; individual effects are enabled
        XCTAssertFalse(settings.reduceAllMotion)
        XCTAssertTrue(settings.stickyBurnAnimationEnabled)
        XCTAssertTrue(settings.trayMicroAnimationsEnabled)
        XCTAssertTrue(settings.effectiveStickyBurnAnimation)
        XCTAssertTrue(settings.effectiveTrayMicroAnimations)
        XCTAssertEqual(settings.effectiveScreenshotAnimationStyle, .dynamicIsland)

        // Independent per-effect off-switches
        settings.stickyBurnAnimationEnabled = false
        XCTAssertFalse(settings.effectiveStickyBurnAnimation)
        XCTAssertTrue(settings.effectiveTrayMicroAnimations)

        settings.trayMicroAnimationsEnabled = false
        XCTAssertFalse(settings.effectiveTrayMicroAnimations)

        // Re-enable individual switches, then flip global `reduceAllMotion` master switch
        settings.stickyBurnAnimationEnabled = true
        settings.trayMicroAnimationsEnabled = true
        settings.reduceAllMotion = true
        XCTAssertFalse(settings.effectiveStickyBurnAnimation)
        XCTAssertFalse(settings.effectiveTrayMicroAnimations)
        XCTAssertEqual(settings.effectiveScreenshotAnimationStyle, .off)

        // While `reduceAllMotion` is ON, capture resolution must return `.off` without consuming showcase
        let suppressed = settings.resolveScreenshotAnimationForCapture()
        XCTAssertEqual(suppressed.style, .off)
        XCTAssertFalse(suppressed.isFirstShowcase)
        XCTAssertFalse(settings.shutterShowcaseSeen)

        // Reload from UserDefaults verifies persistence
        settings.stickyBurnAnimationEnabled = false
        let reloaded = PolaSettings(defaults: defaults)
        XCTAssertTrue(reloaded.reduceAllMotion)
        XCTAssertFalse(reloaded.stickyBurnAnimationEnabled)
        XCTAssertTrue(reloaded.trayMicroAnimationsEnabled)

        // Verify SettingsCatalog exposes searchable entries for motion off-switches
        XCTAssertTrue(SettingsCatalog.entries.contains(where: { $0.toggleKey == .reduceAllMotion }))
        XCTAssertTrue(SettingsCatalog.entries.contains(where: { $0.toggleKey == .stickyBurnAnimationEnabled }))
        XCTAssertTrue(SettingsCatalog.entries.contains(where: { $0.toggleKey == .trayMicroAnimationsEnabled }))

        // Verify left-aligned TopTrayEditorialEmptyState renders cleanly for Recent, Secret Vault & Pinned Group
        for mode in [
            TopTrayEditorialEmptyState.Mode.recent(filter: nil),
            .recent(filter: .image),
            .secretVault,
            .pinnedGroup(name: "常用", sideWord: "左侧")
        ] {
            let r = ImageRenderer(content: TopTrayEditorialEmptyState(mode: mode).padding(16).environment(\.colorScheme, .light))
            r.scale = 2.0
            XCTAssertNotNil(r.cgImage)
        }
    }
}
