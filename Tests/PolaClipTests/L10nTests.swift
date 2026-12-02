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
