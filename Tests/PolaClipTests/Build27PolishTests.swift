import XCTest
@testable import PolaClip

@MainActor
final class Build27PolishTests: XCTestCase {
    func testAccentThemesHaveDistinctHexesAndThreeStopGradients() {
        let themes = AccentTheme.allCases
        XCTAssertEqual(Set(themes.map(\.rawValue)).count, 6)
        XCTAssertEqual(Set(themes.map(\.baseHex)).count, 6)
        for theme in themes {
            XCTAssertEqual(theme.shutterGradientColors.count, 3, theme.rawValue)
            XCTAssertFalse(theme.shutterGradientColors.contains { $0.alphaComponent == 0 }, theme.rawValue)
            XCTAssertFalse(theme.displayName.isEmpty, theme.rawValue)
        }
    }

    func testMarkdownOverrideDefaultsAndFlipsPerCard() {
        let settings = PolaSettings.shared
        let original = settings.stripMarkdownOnDefaultCopy
        defer { settings.stripMarkdownOnDefaultCopy = original }
        settings.stripMarkdownOnDefaultCopy = false

        let store = ClipStore(limit: 10)
        let sender = ClipSender(name: "Build 27", id: "build27", platform: "macos")
        let first = try! XCTUnwrap(store.addText("# First", sender: sender, isRemote: false))
        let second = try! XCTUnwrap(store.addText("**Second**", sender: sender, isRemote: false))
        let model = DrawerModel()

        XCTAssertFalse(model.isMarkdownStripped(for: first))
        XCTAssertFalse(model.isMarkdownStripped(for: second))
        model.toggleMarkdownStrip(for: first)
        XCTAssertTrue(model.isMarkdownStripped(for: first))
        XCTAssertFalse(model.isMarkdownStripped(for: second))
        model.toggleMarkdownStrip(for: first)
        XCTAssertFalse(model.isMarkdownStripped(for: first))

        settings.stripMarkdownOnDefaultCopy = true
        XCTAssertTrue(model.isMarkdownStripped(for: second))
        model.toggleMarkdownStrip(for: second)
        XCTAssertFalse(model.isMarkdownStripped(for: second))
        XCTAssertFalse(model.isMarkdownStripped(for: first))
    }
}
