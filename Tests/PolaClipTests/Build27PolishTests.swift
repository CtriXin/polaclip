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

    func testEdgeHandleAdjustAccentTracksActiveAccentTheme() {
        let settings = PolaSettings.shared
        let original = settings.accentTheme
        defer { settings.accentTheme = original }

        settings.accentTheme = .leicaOrange
        let orange = EdgeHandleView.adjustAccent.usingColorSpace(.sRGB)
        settings.accentTheme = .cobaltBlue
        let blue = EdgeHandleView.adjustAccent.usingColorSpace(.sRGB)

        XCTAssertNotNil(orange)
        XCTAssertNotNil(blue)
        XCTAssertNotEqual(orange?.redComponent, blue?.redComponent)
        XCTAssertNotEqual(orange?.blueComponent, blue?.blueComponent)
    }

    func testIslandEjectLayoutAdaptsPerScreenHardware() {
        let screenFrame = CGRect(x: 0, y: 0, width: 1728, height: 1117)

        // 1. Plain external monitor in .auto mode -> compact centered black bar (no huge dead gap)
        let plainAnchor = (rect: CGRect(x: 786, y: 1085, width: 156, height: 26), hasNotch: false)
        let plainGlow = TopGlowGeometry.resolve(style: .auto, screenFrame: screenFrame, notch: nil)
        let plainLayout = IslandEjectLayout.resolve(topGlowStyle: .auto, screenFrame: screenFrame,
                                                    hardwareAnchor: plainAnchor, glow: plainGlow)
        XCTAssertEqual(plainLayout.mode, .compactBar)
        XCTAssertEqual(plainLayout.frame.width, IslandEjectLayout.compactBarWidth)
        XCTAssertEqual(plainLayout.frame.height, IslandEjectLayout.compactBarHeight)
        XCTAssertEqual(plainLayout.frame.maxY, screenFrame.maxY)

        // 2. MacBook Pro physical notch in .auto mode -> split symmetrically around the notch
        let notchRect = CGRect(x: 771, y: 1085, width: 186, height: 32)
        let notchAnchor = (rect: notchRect, hasNotch: true)
        let notchGlow = TopGlowGeometry.resolve(style: .auto, screenFrame: screenFrame, notch: notchRect)
        let notchLayout = IslandEjectLayout.resolve(topGlowStyle: .auto, screenFrame: screenFrame,
                                                    hardwareAnchor: notchAnchor, glow: notchGlow)
        XCTAssertEqual(notchLayout.mode, .splitAroundCutout(cutoutWidth: 186, floating: false))
        XCTAssertEqual(notchLayout.frame.width, 186 + IslandEjectLayout.splitWingAllowance)

        // 3. Physical floating Dynamic Island in .auto mode -> split around floating capsule
        let islandRect = CGRect(x: 786, y: 1085, width: 156, height: 26)
        let islandGlow = TopGlowGeometry.resolve(style: .auto, screenFrame: screenFrame,
                                                 notch: nil, islandCutout: islandRect)
        let islandLayout = IslandEjectLayout.resolve(topGlowStyle: .auto, screenFrame: screenFrame,
                                                     hardwareAnchor: plainAnchor, glow: islandGlow)
        XCTAssertEqual(islandLayout.mode, .splitAroundCutout(cutoutWidth: 156, floating: true))
        XCTAssertEqual(islandLayout.frame.width, 156 + IslandEjectLayout.splitWingAllowance)
    }
}
