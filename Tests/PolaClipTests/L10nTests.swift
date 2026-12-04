import XCTest
@testable import PolaClip

@MainActor
final class L10nTests: XCTestCase {
    override func tearDown() {
        L10n.overrideForTesting = nil
        super.tearDown()
    }

    func testSystemLanguageResolution() {
        XCTAssertEqual(AppLanguage.systemResolved(preferredLanguages: ["zh-Hans-CN"]), .simplifiedChinese)
        XCTAssertEqual(AppLanguage.systemResolved(preferredLanguages: ["zh-Hant-TW"]), .simplifiedChinese)
        XCTAssertEqual(AppLanguage.systemResolved(preferredLanguages: ["en-US"]), .english)
        XCTAssertEqual(AppLanguage.systemResolved(preferredLanguages: ["ja-JP"]), .english)
        XCTAssertEqual(AppLanguage.systemResolved(preferredLanguages: []), .english)
    }

    func testExactTranslationAndFormatting() {
        L10n.overrideForTesting = .english
        XCTAssertEqual(L10n.tr("暗盒"), "Tray")
        XCTAssertEqual(L10n.tr("画廊相纸"), "Gallery Paper")
        XCTAssertEqual(L10n.pinGroup("常用"), "Pinned")
        XCTAssertEqual(L10n.pinGroup("密钥"), "Secrets")
        XCTAssertEqual(L10n.fmt("清空抽屉（%@）", 12), "Clear Tray (12)")
        XCTAssertEqual(L10n.fmt("已连 %@ 台设备", 3), "3 devices connected")

        L10n.overrideForTesting = .simplifiedChinese
        XCTAssertEqual(L10n.tr("暗盒"), "暗盒")
        XCTAssertEqual(L10n.pinGroup("常用"), "常用")
        XCTAssertEqual(L10n.fmt("清空抽屉（%@）", 12), "清空抽屉（12）")
    }

    func testLanguagePreferencePersistsInSettings() {
        let suite = "polaclip.tests.l10n.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else {
            XCTFail("Unable to create test defaults")
            return
        }
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = PolaSettings(defaults: defaults)
        XCTAssertEqual(settings.appLanguage, .system)
        settings.appLanguage = .english
        XCTAssertEqual(defaults.string(forKey: L10n.defaultsKey), AppLanguage.english.rawValue)
        let reloaded = PolaSettings(defaults: defaults)
        XCTAssertEqual(reloaded.appLanguage, .english)
    }

    func testEnglishTableHasNoChineseCharacters() {
        let offending = L10nEnglish.exact.filter { _, english in
            english.unicodeScalars.contains { scalar in
                (0x4E00...0x9FFF).contains(scalar.value)
            }
        }
        XCTAssertTrue(offending.isEmpty, "English translations contain Chinese: \(offending)")
    }

    func testEveryWrappedSourceStringHasEnglishTranslation() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let sources = root.appendingPathComponent("Sources/PolaClip", isDirectory: true)
        let files = try FileManager.default.contentsOfDirectory(at: sources, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" && !$0.lastPathComponent.hasPrefix("L10n") }
        let pattern = try NSRegularExpression(pattern: #"L10n\.(?:tr|fmt)\("((?:\\.|[^"\\])*)""#, options: [])
        var keys = Set<String>()
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            let range = NSRange(text.startIndex..., in: text)
            for match in pattern.matches(in: text, options: [], range: range) {
                guard let r = Range(match.range(at: 1), in: text) else { continue }
                keys.insert(Self.decodeSwiftLiteral(String(text[r])))
            }
        }
        XCTAssertGreaterThan(keys.count, 1000)
        let missing = keys.filter { L10nEnglish.exact[$0] == nil }.sorted()
        XCTAssertTrue(missing.isEmpty, "Missing English translations:\n\(missing.joined(separator: "\n"))")
    }

    func testBuild50To53BilingualCopyAndArgumentOrder() {
        L10n.overrideForTesting = .english
        XCTAssertEqual(PolaPermissionKind.screenCapture.title, "Screen Recording")
        XCTAssertEqual(PolaPermissionKind.accessibility.title, "Accessibility")
        XCTAssertEqual(PolaPermissionKind.notifications.title, "Notifications")
        XCTAssertEqual(PolaCastQuickAction.buttonTitle(isSpeaking: false), "🔊 Read Aloud")
        XCTAssertEqual(PolaCastQuickAction.compactButtonLabel(isSpeaking: false).title, "Read")
        XCTAssertEqual(PolaCastQuickAction.compactButtonLabel(isSpeaking: true).title, "Stop Reading")

        // Dynamic live-switching check: static catalogs must never freeze strings at first-access language.
        let shortcutEn = SettingsCatalog.entries.first { $0.id == "general.shortcut" }
        XCTAssertEqual(shortcutEn?.title, "Global shortcut to open Tray")
        XCTAssertEqual(shortcutEn?.badgeLabel, "Essential")

        let pinnedBody = L10n.fmt(
            "右键「最近」里的卡片选择收入分组，\n或直接把卡片拖到%@的「%@」标签上即可长期留存。",
            L10n.tr("左侧").lowercased(),
            L10n.pinGroup("常用")
        )
        XCTAssertEqual(
            pinnedBody,
            "Right-click any card in Recent to pin it here,\nor drag it onto the left rail’s “Pinned” tab."
        )

        let trayFooterLeft = L10n.fmt(
            "⌘ 点击多选 · ⇧ 连选 · 拖出可贴桌面便利贴 · 拖到%@分组可收藏",
            L10n.tr("左侧").lowercased()
        )
        XCTAssertEqual(
            trayFooterLeft,
            "⌘-click multi-select · ⇧ range · drag out for Sticky Note · drag left to save"
        )
        let trayFooterRight = L10n.fmt(
            "⌘ 点击多选 · ⇧ 连选 · 拖出可贴桌面便利贴 · 拖到%@分组可收藏",
            L10n.tr("右侧").lowercased()
        )
        XCTAssertEqual(
            trayFooterRight,
            "⌘-click multi-select · ⇧ range · drag out for Sticky Note · drag right to save"
        )

        let upgraded = PendingWhatsNew(
            fromVersion: "1.0.0", fromBuild: 53, toVersion: "1.0.1", toBuild: 54, releases: []
        )
        XCTAssertEqual(upgraded.headline, "Updated to PolaClip v1.0.1 (Build 54)")
        XCTAssertEqual(upgraded.subtitle, "Upgraded from v1.0.0 (Build 53) · Release notes")

        let currentOnly = PendingWhatsNew(
            fromVersion: "1.0.1", fromBuild: 54, toVersion: "1.0.1", toBuild: 54, releases: []
        )
        XCTAssertEqual(currentOnly.headline, "PolaClip v1.0.1 (Build 54)")
        XCTAssertEqual(currentOnly.subtitle, "Release notes for this version")

        L10n.overrideForTesting = .simplifiedChinese
        XCTAssertEqual(PolaPermissionKind.screenCapture.title, "录屏与系统录音")
        XCTAssertEqual(upgraded.headline, "已更新至 PolaClip v1.0.1 (Build 54)")
        XCTAssertEqual(currentOnly.subtitle, "本版更新记录")
        let shortcutZh = SettingsCatalog.entries.first { $0.id == "general.shortcut" }
        XCTAssertEqual(shortcutZh?.title, "打开抽屉全局快捷键")
        XCTAssertEqual(shortcutZh?.badgeLabel, "必看")
    }

    func testLegacy100UpdaterParses101VersionedDMGManifestAndCachesCleanly() throws {
        let sha = String(repeating: "a", count: 64)
        let manifestJSON = """
        {
          "schema": 1,
          "macos": {
            "latestVersion": "1.0.1",
            "latestBuild": 54,
            "commit": "abc1234",
            "url": "https://github.com/CtriXin/polaclip/releases/download/v1.0.1.54/PolaClip-1.0.1.dmg",
            "sha256": "\(sha)",
            "sizeBytes": 11700000,
            "minOS": "14.0"
          },
          "siteMirror": {
            "policy": "lag-2-stable-fallback",
            "macos": {
              "version": "1.0.0",
              "build": 52,
              "date": "2026-12-03",
              "sizeBytes": 11650000,
              "sha256": "\(String(repeating: "b", count: 64))",
              "url": "/downloads/PolaClip-1.0.0.dmg"
            }
          },
          "releases": [
            {
              "version": "1.0.1",
              "build": 54,
              "date": "2026-12-04",
              "features": ["Full Chinese & English UI support"],
              "improvements": [],
              "fixes": [],
              "highlights": []
            },
            {
              "version": "1.0.0",
              "build": 53,
              "date": "2026-12-04",
              "features": ["3-tier image preview"],
              "improvements": [],
              "fixes": [],
              "highlights": []
            }
          ]
        }
        """.data(using: .utf8)!

        let manifest = try JSONDecoder().decode(UpdateManifest.self, from: manifestJSON)
        let mac = try XCTUnwrap(manifest.macos)
        XCTAssertEqual(mac.latestVersion, "1.0.1")
        XCTAssertEqual(mac.latestBuild, 54)
        XCTAssertTrue(mac.url.hasSuffix("/v1.0.1.54/PolaClip-1.0.1.dmg"))

        // Legacy 1.0.0 clients (Build 48, 49, 53) must detect 1.0.1 Build 54 as newer.
        for legacyBuild in [48, 49, 53] {
            XCTAssertTrue(AppUpdater.isNewer(
                remoteVersion: mac.latestVersion,
                remoteBuild: mac.latestBuild,
                currentVersion: "1.0.0",
                currentBuild: legacyBuild
            ))
        }
        XCTAssertFalse(AppUpdater.isNewer(
            remoteVersion: mac.latestVersion,
            remoteBuild: mac.latestBuild,
            currentVersion: "1.0.1",
            currentBuild: 54
        ))

        let resolvedURL = try XCTUnwrap(URL(string: mac.url, relativeTo: AppUpdater.manifestURL)?.absoluteURL)
        XCTAssertEqual(resolvedURL.scheme, "https")
        XCTAssertEqual(resolvedURL.lastPathComponent, "PolaClip-1.0.1.dmg")
        XCTAssertEqual(AppUpdater.cachedDMGFilename(for: mac), "PolaClip-1.0.1-b54.dmg")

        let delta = AppUpdater.releasesSince(currentBuild: 53, in: manifest.releases)
        XCTAssertEqual(delta.map(\.build), [54])

        // Verify SHA-256 cache hit & mismatch rejection with versioned 1.0.1 DMG filename.
        let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("polaclip-101-cache-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let payload = Data("polaclip-1.0.1-b54-dmg-payload".utf8)
        let payloadFile = tempRoot.appendingPathComponent("payload.bin")
        try payload.write(to: payloadFile)
        let actualSha = try AppUpdater.sha256Hex(of: payloadFile)

        let verifiableMac = PlatformUpdateArtifact(
            latestVersion: "1.0.1",
            latestBuild: 54,
            commit: "abc1234",
            url: mac.url,
            sha256: actualSha,
            sizeBytes: Int64(payload.count),
            minOS: "14.0"
        )
        let cacheDir = AppUpdater.cacheDirectory(for: verifiableMac, root: tempRoot)
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        let cachedFile = cacheDir.appendingPathComponent(AppUpdater.cachedDMGFilename(for: verifiableMac))
        try payload.write(to: cachedFile)

        XCTAssertEqual(AppUpdater.existingCachedDMG(for: verifiableMac, root: tempRoot)?.path, cachedFile.path)
        let wrongShaMac = PlatformUpdateArtifact(
            latestVersion: "1.0.1",
            latestBuild: 54,
            commit: "abc1234",
            url: mac.url,
            sha256: String(repeating: "f", count: 64),
            sizeBytes: Int64(payload.count),
            minOS: "14.0"
        )
        XCTAssertNil(AppUpdater.existingCachedDMG(for: wrongShaMac, root: tempRoot))
    }

    private static func decodeSwiftLiteral(_ raw: String) -> String {
        var out = ""
        var i = raw.startIndex
        while i < raw.endIndex {
            if raw[i] == "\\", raw.index(after: i) < raw.endIndex {
                let n = raw.index(after: i)
                switch raw[n] {
                case "n": out.append("\n")
                case "t": out.append("\t")
                case "\"": out.append("\"")
                case "\\": out.append("\\")
                default:
                    out.append(raw[i])
                    out.append(raw[n])
                }
                i = raw.index(after: n)
            } else {
                out.append(raw[i])
                i = raw.index(after: i)
            }
        }
        return out
    }
}
