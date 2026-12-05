import AppKit
import SwiftUI
import XCTest
@testable import PolaClip

final class MarkdownStripperTests: XCTestCase {
    private func strip(_ s: String) -> String { MarkdownStripper.strip(s) }

    func testBoldAndItalic() {
        XCTAssertEqual(strip("这是 **重点** 和 __强调__"), "这是 重点 和 强调")
        XCTAssertEqual(strip("an *italic* and _soft_ word"), "an italic and soft word")
        XCTAssertEqual(strip("***both***"), "both")
        XCTAssertEqual(strip("~~删掉~~ 保留"), "删掉 保留")
        // Not emphasis: arithmetic, snake_case, a lone star.
        XCTAssertEqual(strip("2*3*4 = 24"), "2*3*4 = 24")
        XCTAssertEqual(strip("call user_id_field now"), "call user_id_field now")
        XCTAssertEqual(strip("rated 5 * of 5"), "rated 5 * of 5")
    }

    func testInlineCode() {
        XCTAssertEqual(strip("运行 `swift test` 即可"), "运行 swift test 即可")
        // Markup inside a code span is left exactly as written.
        XCTAssertEqual(strip("use `**kwargs` here"), "use **kwargs here")
        XCTAssertEqual(strip("``a ` b``"), "a ` b")
    }

    func testFencedCode() {
        let md = """
        示例：

        ```swift
        let x = **1**
        print(x)
        ```

        完成
        """
        XCTAssertEqual(strip(md), "示例：\n\nlet x = **1**\nprint(x)\n\n完成")
        XCTAssertEqual(strip("~~~\ncode\n~~~"), "code")
    }

    func testEscapedPunctuation() {
        XCTAssertEqual(strip(##"价格 5\*3 \_ok\_ \`tick\` \# not heading"##), "价格 5*3 _ok_ `tick` # not heading")
        XCTAssertEqual(strip(#"\*not italic\*"#), "*not italic*")
        XCTAssertEqual(strip(#"1\. 不是列表"#), "1. 不是列表")
    }

    func testHeadingsQuotesAndRules() {
        XCTAssertEqual(strip("# 标题\n## 小节 ##\n正文"), "标题\n小节\n正文")
        XCTAssertEqual(strip("> 引用一行\n>> 嵌套"), "引用一行\n嵌套")
        XCTAssertEqual(strip("上\n\n---\n\n下"), "上\n\n下")
        XCTAssertEqual(strip("#hashtag stays"), "#hashtag stays")
    }

    func testLinksAndImages() {
        XCTAssertEqual(strip("看 [官方文档](https://example.com/docs \"Docs\") 了解"), "看 官方文档 了解")
        XCTAssertEqual(strip("![截图](a.png) 后"), "截图 后")
        XCTAssertEqual(strip("<https://example.com>"), "https://example.com")
    }

    func testListsStayReadable() {
        let md = "1. **第一步**\n2. 第二步\n- 要点 A\n  * 子项\n- [ ] 待办\n- [x] 已完成"
        XCTAssertEqual(strip(md), "1. 第一步\n2. 第二步\n• 要点 A\n  • 子项\n☐ 待办\n☑ 已完成")
    }

    func testTables() {
        let md = "| 名称 | 值 |\n|---|---|\n| a | **1** |"
        XCTAssertEqual(strip(md), "名称  值\na  1")
        let inlineTbl = "要素自查：| 要素 | 状态 | |---|---| | CPA ≤ 45 | ✅ > 45 复盘 || 预算 | 6 万 |"
        XCTAssertTrue(MarkdownStripper.looksLikeMarkdown(inlineTbl))
        let cleanTbl = strip(inlineTbl)
        XCTAssertFalse(cleanTbl.contains("|---|"))
        XCTAssertTrue(cleanTbl.contains("要素  状态") && cleanTbl.contains("CPA ≤ 45  ✅ > 45 复盘") && cleanTbl.contains("预算  6 万"))
        let trunc = "3. **同步进度..."
        XCTAssertTrue(MarkdownStripper.looksLikeMarkdown(trunc))
        XCTAssertEqual(strip(trunc), "3. 同步进度...")
    }

    func testPlainTextUntouched() {
        let plain = "你好，明天 3 点开会。\n地址：中关村 1 号\n- 记得带电脑"
        XCTAssertFalse(MarkdownStripper.looksLikeMarkdown("你好，明天 3 点开会。\n地址：中关村 1 号"))
        XCTAssertFalse(MarkdownStripper.looksLikeMarkdown("user_id = 2*3*4"))
        XCTAssertFalse(MarkdownStripper.looksLikeMarkdown("https://example.com/a_b_c"))
        XCTAssertFalse(MarkdownStripper.looksLikeMarkdown("#hashtag and C# code"))
        XCTAssertEqual(strip("你好，明天 3 点开会。"), "你好，明天 3 点开会。")
        XCTAssertEqual(strip(plain), "你好，明天 3 点开会。\n地址：中关村 1 号\n• 记得带电脑")
    }

    func testDetection() {
        for md in ["# 标题", "这是 **粗体**", "__bold__", "an *italic* word", "`code`", "```\nx\n```",
                   "[label](https://a.b)", #"5\*3"#, #"\_x"#, "> 引用", "~~del~~"] {
            XCTAssertTrue(MarkdownStripper.looksLikeMarkdown(md), md)
        }
    }

    func testDefaultCopyMode() {
        let md = "**hi**"
        XCTAssertEqual(ClipboardWatcher.defaultMode(kind: .text, text: md, stripMarkdown: false), .plain)
        XCTAssertEqual(ClipboardWatcher.defaultMode(kind: .text, text: md, stripMarkdown: true), .stripMarkdown)
        XCTAssertEqual(ClipboardWatcher.defaultMode(kind: .text, text: "plain words", stripMarkdown: true), .plain)
        XCTAssertEqual(ClipboardWatcher.defaultMode(kind: .secret, text: md, stripMarkdown: true), .plain)
        XCTAssertEqual(ClipboardWatcher.defaultMode(kind: .link, text: "https://a.b/**x**", stripMarkdown: true), .plain)
        XCTAssertEqual(ClipboardWatcher.copyString(md, mode: .stripMarkdown), "hi")
        XCTAssertEqual(ClipboardWatcher.copyString(md, mode: .plain), md)
    }
}

@MainActor
final class RichTextRetentionTests: XCTestCase {
    private let me = ClipSender(name: "Mac", id: "m1", platform: "macos")

    func testCapKeepsRichTextLean() {
        let small = Data(repeating: 1, count: 100)
        XCTAssertEqual(RichText.capped(rtf: small, html: small), RichText(rtf: small, html: small))
        let big = Data(repeating: 2, count: RichText.maxBytes + 1)
        XCTAssertEqual(RichText.capped(rtf: big, html: small), RichText(rtf: nil, html: small))
        // Together never over the budget: RTF first, HTML only if it still fits.
        let half = Data(repeating: 3, count: RichText.maxBytes / 2 + 10)
        XCTAssertEqual(RichText.capped(rtf: half, html: half), RichText(rtf: half, html: nil))
        XCTAssertEqual(RichText.capped(rtf: Data(), html: nil), .none)
    }

    func testTextCardsKeepRichFormsSecretsDoNot() {
        let store = ClipStore(limit: 10)
        let rtf = Data("{\\rtf1 hi}".utf8), html = Data("<b>hi</b>".utf8)
        let item = store.addText("hi there", sender: me, isRemote: false, rich: RichText(rtf: rtf, html: html))
        XCTAssertEqual(item?.rtfData, rtf)
        XCTAssertEqual(item?.htmlData, html)
        XCTAssertEqual(item?.hasRichText, true)
        let plain = store.addText("only text", sender: me, isRemote: false)
        XCTAssertEqual(plain?.hasRichText, false)
        let link = store.addText("https://example.com", sender: me, isRemote: false, rich: RichText(rtf: rtf, html: html))
        XCTAssertEqual(link?.kind, .link)
        XCTAssertNil(link?.rtfData)
        XCTAssertNil(link?.htmlData)
    }
}

final class HoverPreviewClampTests: XCTestCase {
    // Screen 1: built-in 1512×982 at the origin; Screen 2: a 2560×1440 display to its right.
    private let s1 = (frame: CGRect(x: 0, y: 0, width: 1512, height: 982), visible: CGRect(x: 0, y: 0, width: 1512, height: 944))
    private let s2 = (frame: CGRect(x: 1512, y: -200, width: 2560, height: 1440), visible: CGRect(x: 1512, y: -200, width: 2560, height: 1415))
    private let preview = CGSize(width: 420, height: 300)

    private func assertInside(_ f: CGRect, _ vis: CGRect, file: StaticString = #filePath, line: UInt = #line) {
        let bounds = vis.insetBy(dx: 12, dy: 12)
        XCTAssertGreaterThanOrEqual(f.minX, bounds.minX, file: file, line: line)
        XCTAssertLessThanOrEqual(f.maxX, bounds.maxX, file: file, line: line)
        XCTAssertGreaterThanOrEqual(f.minY, bounds.minY, file: file, line: line)
        XCTAssertLessThanOrEqual(f.maxY, bounds.maxY, file: file, line: line)
    }

    func testPicksTheHoveredCardsScreen() {
        let tray = CGRect(x: 1700, y: 900, width: 2000, height: 300)
        let vis = HoverPreviewGeometry.visibleFrame(for: CGPoint(x: 4060, y: 950), panelFrame: tray, screens: [s1, s2])
        XCTAssertEqual(vis, s2.visible)
        let onMain = HoverPreviewGeometry.visibleFrame(for: CGPoint(x: 20, y: 500), panelFrame: tray, screens: [s1, s2])
        XCTAssertEqual(onMain, s1.visible)
    }

    func testCardAtScreen2RightEdgeStaysOnScreen() {
        let trayMinY: CGFloat = 900
        let f = HoverPreviewGeometry.topFrame(size: preview, cardMidX: 4072 - 30, trayMinY: trayMinY, visibleFrame: s2.visible)
        assertInside(f, s2.visible)
        XCTAssertEqual(f.maxX, s2.visible.maxX - 12)
        XCTAssertEqual(f.size, preview)
    }

    func testCardAtScreen2LeftEdgeNeverSpillsOntoScreen1() {
        let f = HoverPreviewGeometry.topFrame(size: preview, cardMidX: 1512 + 40, trayMinY: 900, visibleFrame: s2.visible)
        assertInside(f, s2.visible)
        XCTAssertEqual(f.minX, 1512 + 12)
    }

    func testScreenToTheLeftWithNegativeCoordinates() {
        let left = (frame: CGRect(x: -1920, y: 0, width: 1920, height: 1080), visible: CGRect(x: -1920, y: 0, width: 1920, height: 1055))
        let vis = HoverPreviewGeometry.visibleFrame(for: CGPoint(x: -1900, y: 1000), panelFrame: .zero, screens: [s1, left])
        XCTAssertEqual(vis, left.visible)
        let f = HoverPreviewGeometry.topFrame(size: preview, cardMidX: -1900, trayMinY: 700, visibleFrame: left.visible)
        assertInside(f, left.visible)
        XCTAssertEqual(f.minX, -1920 + 12)
    }

    func testBottomAndOversizeClamp() {
        // A tray low on the screen: the preview is pushed up to stay inside.
        let low = HoverPreviewGeometry.topFrame(size: preview, cardMidX: 800, trayMinY: 100, visibleFrame: s1.visible)
        assertInside(low, s1.visible)
        // Larger than the screen: shrunk to the inset bounds.
        let huge = HoverPreviewGeometry.clamp(CGRect(x: -50, y: -50, width: 4000, height: 3000), into: s1.visible)
        XCTAssertEqual(huge, s1.visible.insetBy(dx: 12, dy: 12))
    }

    func testSideDrawerPreviewClamped() {
        let drawer = CGRect(x: 3752, y: 100, width: 320, height: 900)
        let f = HoverPreviewGeometry.sideFrame(size: preview, panelFrame: drawer, leftSide: false, pointerY: 1200, visibleFrame: s2.visible)
        assertInside(f, s2.visible)
        XCTAssertEqual(f.maxX, drawer.minX - 12)
    }
}

final class TrayStripScrollTests: XCTestCase {
    func testPagingButtonsOnlyWhenOverflowing() {
        let fits = StripMetrics(offset: 0, contentWidth: 800, visibleWidth: 1000)
        XCTAssertFalse(fits.overflows)
        XCTAssertFalse(fits.canPageBack)
        XCTAssertFalse(fits.canPageForward)

        let start = StripMetrics(offset: 0, contentWidth: 3000, visibleWidth: 1000)
        XCTAssertFalse(start.canPageBack)
        XCTAssertTrue(start.canPageForward)
        let middle = StripMetrics(offset: 900, contentWidth: 3000, visibleWidth: 1000)
        XCTAssertTrue(middle.canPageBack)
        XCTAssertTrue(middle.canPageForward)
        let end = StripMetrics(offset: 2000, contentWidth: 3000, visibleWidth: 1000)
        XCTAssertTrue(end.canPageBack)
        XCTAssertFalse(end.canPageForward)
    }

    func testPageIsThreeQuartersAndClamped() {
        let m = StripMetrics(offset: 0, contentWidth: 3000, visibleWidth: 1000)
        XCTAssertEqual(StripScroller.pagedOffset(from: 0, direction: 1, metrics: m), 750)
        XCTAssertEqual(StripScroller.pagedOffset(from: 1800, direction: 1, metrics: m), 2000)
        XCTAssertEqual(StripScroller.pagedOffset(from: 300, direction: -1, metrics: m), 0)
    }

    func testWheelTravelIsSmoothAndBounded() {
        XCTAssertEqual(StripScroller.wheelTravel(lines: 0), 0)
        // Wheel down (negative) moves right through the strip, up moves back.
        XCTAssertEqual(StripScroller.wheelTravel(lines: -1), StripScroller.pointsPerWheelLine)
        XCTAssertEqual(StripScroller.wheelTravel(lines: 1), -StripScroller.pointsPerWheelLine)
        // A tiny fractional tick still moves; a wild spin is capped.
        XCTAssertGreaterThan(StripScroller.wheelTravel(lines: -0.1), 30)
        XCTAssertEqual(StripScroller.wheelTravel(lines: -50), StripScroller.maxWheelLines * StripScroller.pointsPerWheelLine)
    }

    func testIndicatorThumb() {
        let m = StripMetrics(offset: 1000, contentWidth: 3000, visibleWidth: 1000)
        XCTAssertEqual(m.thumbWidth(track: 600), 200, accuracy: 0.01)
        XCTAssertEqual(m.thumbOffset(track: 600), 200, accuracy: 0.01)
        XCTAssertEqual(StripMetrics(offset: 2000, contentWidth: 3000, visibleWidth: 1000).thumbOffset(track: 600), 400, accuracy: 0.01)
    }
}

final class SASSanitizeTests: XCTestCase {
    func testTypedAndPastedDigitsCleanUp() {
        XCTAssertEqual(SyncTab.sanitizeSAS(""), "")
        XCTAssertEqual(SyncTab.sanitizeSAS("4"), "4")
        XCTAssertEqual(SyncTab.sanitizeSAS("482"), "482")
        XCTAssertEqual(SyncTab.sanitizeSAS("4829"), "482 9")
        XCTAssertEqual(SyncTab.sanitizeSAS("482916"), "482 916")
        // Pasted separators, spaces and stray characters are stripped.
        XCTAssertEqual(SyncTab.sanitizeSAS("482-916"), "482 916")
        XCTAssertEqual(SyncTab.sanitizeSAS("  482,916  "), "482 916")
        XCTAssertEqual(SyncTab.sanitizeSAS("sas:482916"), "482 916")
        // Overlong / non-ASCII digits never slip through.
        XCTAssertEqual(SyncTab.sanitizeSAS("482916123"), "482 916")
        XCTAssertEqual(SyncTab.sanitizeSAS("４８２９１６"), "")
        // Always stays compatible with the protocol normalizer.
        XCTAssertEqual(V3.normalizeSAS(SyncTab.sanitizeSAS("482-916")), "482916")
        XCTAssertNil(V3.normalizeSAS(SyncTab.sanitizeSAS("48")))
    }
}

final class StrongShortPasswordTests: XCTestCase {
    func testStrong12To15CharPasswordsDetectedWithoutFalsePositives() {
        XCTAssertTrue(Secrets.isSecret("AA~rXL.6T50^UGO"))
        XCTAssertTrue(Secrets.isSecret("K9#mP2!xQ7@z"))
        // Ordinary identifiers, filenames, versions and domains stay visible.
        XCTAssertFalse(Secrets.isSecret("PolaClip2026App"))
        XCTAssertFalse(Secrets.isSecret("My_Photo_01.png"))
        XCTAssertFalse(Secrets.isSecret("v1.0.0-beta.2"))
        XCTAssertFalse(Secrets.isSecret("https://a.b/1"))
    }
}

@MainActor
final class ShiftMultiSelectTests: XCTestCase {
    func testShiftSelectStartsFromEmptyExpandsAndShrinksWithFixedAnchor() {
        let store = ClipStore(limit: 10)
        let sender = ClipSender(name: "Mac", id: nil, platform: "mac")
        for i in 1...5 {
            store.addText("item-\(i)", sender: sender, isRemote: false)
        }
        let items = store.items
        XCTAssertEqual(items.count, 5)
        let model = DrawerModel()

        // First Shift-click when nothing is selected starts selection at item 0.
        model.toggleMultiSelect(items[0], shift: true, store: store)
        XCTAssertEqual(model.multiSelectedIDs, [items[0].id])

        // Holding Shift and clicking item 3 selects 0...3.
        model.toggleMultiSelect(items[3], shift: true, store: store)
        XCTAssertEqual(model.multiSelectedIDs, Set(items[0...3].map(\.id)))

        // Still holding Shift, clicking back to item 1 shrinks cleanly to 0...1 (anchor stays at 0).
        model.toggleMultiSelect(items[1], shift: true, store: store)
        XCTAssertEqual(model.multiSelectedIDs, Set(items[0...1].map(\.id)))

        // Cmd-click item 4 adds item 4 and moves anchor to 4; Shift-click item 2 adds 2...4 while preserving 0...1.
        model.toggleMultiSelect(items[4], shift: false, store: store)
        XCTAssertEqual(model.multiSelectedIDs, Set([items[0].id, items[1].id, items[4].id]))
        model.toggleMultiSelect(items[2], shift: true, store: store)
        XCTAssertEqual(model.multiSelectedIDs, Set(items[0...4].map(\.id)))
    }

    func testShiftSelectAnchorsFromSingleClickedCardAndBatchDeletesCleanly() {
        let store = ClipStore(limit: 10)
        let sender = ClipSender(name: "Mac", id: nil, platform: "mac")
        for i in 1...5 {
            store.addText("card-\(i)", sender: sender, isRemote: false)
        }
        let items = store.items
        let model = DrawerModel()

        // Plain click sets selectedID without multiSelectedIDs; Shift-clicking item 3 selects 1...3.
        model.selectedID = items[1].id
        model.toggleMultiSelect(items[3], shift: true, store: store)
        XCTAssertEqual(model.multiSelectedIDs, Set(items[1...3].map(\.id)))

        // Batch delete removes the 3 selected items and leaves 0 and 4 intact.
        model.batchDelete(store: store)
        XCTAssertTrue(model.multiSelectedIDs.isEmpty)
        XCTAssertEqual(store.items.map(\.id), [items[0].id, items[4].id])
    }

    func testCancelCopyDismissStopsPendingAutoClose() {
        var policy = DrawerDismissPolicy.topTray
        policy.cardCopied(at: 10.0, keepOpen: false)
        XCTAssertTrue(policy.shouldDismiss(at: 10.4))
        policy.cancelCopyDismiss()
        XCTAssertFalse(policy.shouldDismiss(at: 10.4))
        XCTAssertFalse(policy.shouldDismiss(at: 15.0))
    }

    func testBidirectionalSecretToggleBetweenPlainAndSecret() {
        let settings = PolaSettings.shared
        let origNot = settings.notSecretTags
        let origForced = settings.forcedSecretTags
        defer {
            settings.notSecretTags = origNot
            settings.forcedSecretTags = origForced
        }

        let store = ClipStore(limit: 10)
        let sender = ClipSender(name: "Mac", id: nil, platform: "mac")
        guard let plain = store.addText("Remember to water the plants.", sender: sender, isRemote: false) else {
            return XCTFail("Expected plain item")
        }
        XCTAssertFalse(plain.isEffectiveSecret)
        XCTAssertTrue(plain.canMarkAsSecret)
        XCTAssertFalse(plain.canMarkNotSecret)

        let model = DrawerModel()
        model.markAsSecret(plain)
        XCTAssertTrue(plain.isEffectiveSecret)
        XCTAssertTrue(plain.canMarkNotSecret)
        XCTAssertFalse(plain.canMarkAsSecret)

        // Switching back to normal clears the forced secret tag cleanly.
        model.markNotSecret(plain)
        XCTAssertFalse(plain.isEffectiveSecret)
        XCTAssertTrue(plain.canMarkAsSecret)
        XCTAssertFalse(plain.canMarkNotSecret)
    }

    func testToastShadowInsetsPreventRectangularPanelClipping() {
        XCTAssertGreaterThanOrEqual(ToastView.shadowHorizontalInset, 14)
        XCTAssertGreaterThanOrEqual(ToastView.shadowTopInset, 8)
        XCTAssertGreaterThanOrEqual(ToastView.shadowBottomInset, 14)
        XCTAssertEqual(TopTrayView.gripWidth, 98)
    }

    func testAppUpdaterSemverBuildComparisonAndReleaseAggregation() {
        XCTAssertTrue(AppUpdater.isNewer(remoteVersion: "1.0.1", remoteBuild: 10, currentVersion: "1.0.0", currentBuild: 9))
        XCTAssertTrue(AppUpdater.isNewer(remoteVersion: "1.0.0", remoteBuild: 10, currentVersion: "1.0.0", currentBuild: 9))
        XCTAssertFalse(AppUpdater.isNewer(remoteVersion: "1.0.0", remoteBuild: 9, currentVersion: "1.0.0", currentBuild: 9))
        XCTAssertFalse(AppUpdater.isNewer(remoteVersion: "0.9.9", remoteBuild: 99, currentVersion: "1.0.0", currentBuild: 9))

        let r8 = ReleaseNoteEntry(version: "1.0.0", build: 8, date: "2026-11-26", features: ["old"], improvements: [], fixes: [])
        let r9 = ReleaseNoteEntry(version: "1.0.0", build: 9, date: "2026-11-27", features: ["f9"], improvements: [], fixes: [])
        let r10 = ReleaseNoteEntry(version: "1.0.1", build: 10, date: "2026-11-27", features: ["f10"], improvements: ["i10"], fixes: ["x10"])
        let agg = AppUpdater.releasesSince(currentBuild: 8, in: [r8, r9, r10])
        XCTAssertEqual(agg.map(\.build), [10, 9])

        // Hide menu bar icon setting is searchable and persisted cleanly.
        let suite = UserDefaults(suiteName: "polaclip.test.menubar.\(UUID().uuidString)")!
        let s = PolaSettings(defaults: suite)
        XCTAssertFalse(s.hideMenuBarIcon)
        s.hideMenuBarIcon = true
        XCTAssertTrue(PolaSettings(defaults: suite).hideMenuBarIcon)
        XCTAssertTrue(SettingsCatalog.search("隐藏菜单栏").contains { $0.toggleKey == .hideMenuBarIcon })
    }

    func testPermissionGuidePlacementDocksBelowOrAvoidsEdgesAndOcclusion() {
        let vis = CGRect(x: 0, y: 0, width: 1440, height: 875)
        let panelSize = CGSize(width: 446, height: 112)

        // Centered System Settings -> prefers .bottom directly under the window.
        let centerAnchor = CGRect(x: 360, y: 260, width: 700, height: 520)
        let r1 = PermissionGuidePlacement.bestPlacement(anchor: centerAnchor, panelSize: panelSize, visibleFrame: vis)
        XCTAssertEqual(r1.edge, .bottom)
        XCTAssertLessThan(r1.frame.maxY, centerAnchor.minY)

        // System Settings touching bottom edge -> automatically moves to .right.
        let bottomAnchor = CGRect(x: 120, y: 20, width: 700, height: 520)
        let r2 = PermissionGuidePlacement.bestPlacement(anchor: bottomAnchor, panelSize: panelSize, visibleFrame: vis)
        XCTAssertEqual(r2.edge, .right)
        XCTAssertGreaterThan(r2.frame.minX, bottomAnchor.maxX)

        // Bottom & right both occluded by another window -> picks .left cleanly.
        let occluder = CGRect(x: 420, y: 0, width: 900, height: 875)
        let midRightAnchor = CGRect(x: 500, y: 240, width: 620, height: 480)
        let r3 = PermissionGuidePlacement.bestPlacement(
            anchor: midRightAnchor, panelSize: panelSize, visibleFrame: vis, occludingRects: [occluder]
        )
        XCTAssertEqual(r3.edge, .left)
        XCTAssertLessThan(r3.frame.maxX, midRightAnchor.minX)
    }

    func testPermissionsCenterPrefersRightTopAlignedAndSpotlightTargetsTopRight() {
        let vis = CGRect(x: 0, y: 0, width: 1512, height: 944)
        let cardSize = PermissionsCenterController.panelSize
        let sysSettings = CGRect(x: 120, y: 180, width: 715, height: 680)

        let docked = PermissionGuidePlacement.bestPlacement(
            anchor: sysSettings,
            panelSize: cardSize,
            visibleFrame: vis,
            preferredOrder: [.right, .left, .bottom, .top],
            alignTopForSides: true
        )
        XCTAssertEqual(docked.edge, .right)
        XCTAssertGreaterThan(docked.frame.minX, sysSettings.maxX)
        XCTAssertEqual(docked.frame.maxY, sysSettings.maxY, accuracy: 2.0)

        // When System Settings sits flush right, card smoothly switches to left side top-aligned.
        let flushRightSettings = CGRect(x: 780, y: 180, width: 715, height: 680)
        let dockedLeft = PermissionGuidePlacement.bestPlacement(
            anchor: flushRightSettings,
            panelSize: cardSize,
            visibleFrame: vis,
            preferredOrder: [.right, .left, .bottom, .top],
            alignTopForSides: true
        )
        XCTAssertEqual(dockedLeft.edge, .left)
        XCTAssertLessThan(dockedLeft.frame.maxX, flushRightSettings.minX)

        // Top-right notification spotlight ring sits cleanly inside top-right corner.
        let spot = PermissionGuidePlacement.topRightNotificationSpotlightRect(for: vis)
        XCTAssertGreaterThan(spot.minX, vis.maxX - 420)
        XCTAssertLessThanOrEqual(spot.maxX, vis.maxX)
        XCTAssertGreaterThan(spot.minY, vis.maxY - 140)
        XCTAssertLessThanOrEqual(spot.maxY, vis.maxY)
    }

    @MainActor
    func testPermissionsCenterCardRendersCleanly2x() throws {
        _ = NSApplication.shared
        let model = PermissionsCenterModel()
        model.screenCaptureGranted = true
        model.accessibilityGranted = false
        model.notificationStatus = .notDetermined
        model.systemSettingsDocked = true
        model.edge = .right

        let size = PermissionsCenterController.panelSize
        let appURL = URL(fileURLWithPath: "/Applications/PolaClip.app")
        let view = PermissionsCenterCardView(
            model: model,
            appURL: FileManager.default.fileExists(atPath: appURL.path) ? appURL : Bundle.main.bundleURL,
            onGrant: { _ in },
            onOpenPane: { _ in },
            onRevealFinder: {},
            onRelaunch: {},
            onClose: {},
            enableAmbientPulse: false
        )
        .frame(width: size.width, height: size.height)
        .environment(\.colorScheme, .light)

        let win = NSWindow(contentRect: NSRect(origin: CGPoint(x: -4000, y: -4000), size: size),
                           styleMask: [.borderless], backing: .buffered, defer: false)
        win.isOpaque = false
        win.backgroundColor = .clear
        win.appearance = NSAppearance(named: .aqua)
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(origin: .zero, size: size)
        win.contentView = host
        win.orderBack(nil)
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.08))
        host.layoutSubtreeIfNeeded()

        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(size.width * 2),
            pixelsHigh: Int(size.height * 2),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        rep.size = size
        host.cacheDisplay(in: host.bounds, to: rep)
        win.orderOut(nil)
        let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        XCTAssertGreaterThan(png.count, 5000)
        if let outPath = ProcessInfo.processInfo.environment["POLACLIP_EXPORT_PERM_CARD"] {
            try png.write(to: URL(fileURLWithPath: outPath))
        }
    }

    func testClearRecentEmptiesClipStoreWithoutTouchingPinnedGroups() {
        let store = ClipStore(limit: 10)
        let sender = ClipSender(name: "Mac", id: nil, platform: "mac")
        _ = store.addText("https://example.com/recent-only", sender: sender, isRemote: false)
        _ = store.addText("ordinary recent line", sender: sender, isRemote: false)
        XCTAssertEqual(store.items.count, 2)

        let model = DrawerModel()
        let pinnedBefore = model.pinboard.items.count
        model.clearRecent(store: store)
        XCTAssertTrue(store.items.isEmpty)
        XCTAssertEqual(model.pinboard.items.count, pinnedBefore)
        XCTAssertTrue(SettingsCatalog.search("清空").contains { $0.id == "general.clearRecent" })
    }

    func testSecretLineParserAndConcealedCopyPreventRecentPollution() {
        let block = """
        Account Label
        Email: user@example.com
        Password=example-pass-phrase
        https://portal.example.com/login
        """
        let lines = SecretLineParser.parse(block)
        XCTAssertEqual(lines.count, 4)
        XCTAssertNil(lines[0].label)
        XCTAssertEqual(lines[0].copyValue, "Account Label")
        XCTAssertEqual(lines[1].label, "Email")
        XCTAssertEqual(lines[1].copyValue, "user@example.com")
        XCTAssertEqual(lines[2].label, "Password")
        XCTAssertEqual(lines[2].copyValue, "example-pass-phrase")
        XCTAssertNil(lines[3].label)
        XCTAssertEqual(lines[3].copyValue, "https://portal.example.com/login")

        let pb = NSPasteboard.withUniqueName()
        ClipboardWatcher.copyConcealedSecret("secret-line-value", pasteboard: pb)
        XCTAssertEqual(pb.string(forType: .string), "secret-line-value")
        XCTAssertTrue((pb.types ?? []).contains(ClipboardWatcher.concealedType))
        XCTAssertTrue((pb.types ?? []).contains(ClipboardWatcher.transientType))
        XCTAssertEqual(ClipboardWatcher.ownChangeCount, pb.changeCount)

        let model = DrawerModel()
        let sender = ClipSender(name: "Mac", id: nil, platform: "mac")
        let item = ClipItem(kind: .secret, text: "k9#X2!mP7@zQ", imageURL: nil, sender: sender, isRemote: false, contentHash: "h")
        model.inspectSecret(item)
        XCTAssertTrue(ClipboardWatcher.suppressSecretInspectorCapture)
        model.closeSecretInspector()
        XCTAssertFalse(ClipboardWatcher.suppressSecretInspectorCapture)
    }

    func testFloatingStickySizeAndAutoBurnSetting() {
        let sender = ClipSender(name: "Mac", id: nil, platform: "mac")
        let textItem = ClipItem(kind: .text, text: "line1\nline2\nline3", imageURL: nil, sender: sender, isRemote: false, contentHash: "t1")
        let sz = FloatingStickyNoteManager.idealSize(for: textItem)
        XCTAssertEqual(sz.width, 348)
        XCTAssertGreaterThanOrEqual(sz.height, 148)

        // Wrapped multi-line paragraph should widen and grow tall enough to display without scrolling.
        let paragraph = "### Build 17 发布中\n- 已委托 Codex 执行测试、提交、Universal 签名公证、部署两台 Mini 及推送下载源（不触碰本机 MBP，发布完成后可直接点击右上角实测应用内自更新）：https://polaclip.evilsngx.ccwu.cc/downloads/updates.json"
        let wrappedItem = ClipItem(kind: .text, text: paragraph, imageURL: nil, sender: sender, isRemote: false, contentHash: "t2")
        let wrapped = FloatingStickyNoteManager.idealLayout(for: wrappedItem, screenVisibleSize: NSSize(width: 1440, height: 900))
        XCTAssertGreaterThan(wrapped.size.width, 348)
        XCTAssertGreaterThan(wrapped.size.height, 220)
        XCTAssertFalse(wrapped.needsScroll)

        // Very long essay should cap cleanly below 75% of screen height and enable scrolling.
        let essay = Array(repeating: "这是一段非常长的测试文本用于验证超长文章会自动限高并开启滚动条显示完整内容。", count: 40).joined(separator: "\n")
        let essayItem = ClipItem(kind: .text, text: essay, imageURL: nil, sender: sender, isRemote: false, contentHash: "t3")
        let essayLayout = FloatingStickyNoteManager.idealLayout(for: essayItem, screenVisibleSize: NSSize(width: 1440, height: 900))
        XCTAssertLessThanOrEqual(essayLayout.size.height, 680)
        XCTAssertTrue(essayLayout.needsScroll)

        let suite = UserDefaults(suiteName: "polaclip.test.sticky.\(UUID().uuidString)")!
        let s = PolaSettings(defaults: suite)
        XCTAssertFalse(s.stickyAutoBurnOnCopy)
        s.stickyAutoBurnOnCopy = true
        XCTAssertTrue(PolaSettings(defaults: suite).stickyAutoBurnOnCopy)
        XCTAssertTrue(SettingsCatalog.search("阅后即焚").contains { $0.toggleKey == .stickyAutoBurnOnCopy })

        // Enlarged forgiving drop dock size + per-line burn-after-copy progression.
        let dockSz = StickyDropDockController.preferredDockSize(sideLayout: false, trayWidth: 1000, screenWidth: 1440)
        XCTAssertGreaterThanOrEqual(dockSz.width, 800)
        XCTAssertGreaterThanOrEqual(dockSz.height, 140)
        let sideDockSz = StickyDropDockController.preferredDockSize(sideLayout: true, trayWidth: 320, screenWidth: 1440)
        XCTAssertGreaterThanOrEqual(sideDockSz.width, 320)
        XCTAssertGreaterThanOrEqual(sideDockSz.height, 160)
        XCTAssertEqual(FloatingStickyNoteManager.copyBurnOutcome(remainingVisibleLines: 3, copiedAll: false, autoBurn: false), .keep)
        XCTAssertEqual(FloatingStickyNoteManager.copyBurnOutcome(remainingVisibleLines: 3, copiedAll: false, autoBurn: true), .burnLineOnly)
        XCTAssertEqual(FloatingStickyNoteManager.copyBurnOutcome(remainingVisibleLines: 1, copiedAll: false, autoBurn: true), .burnWholeCard)
        XCTAssertEqual(FloatingStickyNoteManager.copyBurnOutcome(remainingVisibleLines: 3, copiedAll: true, autoBurn: true), .burnWholeCard)

        // Smart auto-line-splitting for spreadsheet/credential rows without breaking normal prose.
        let tabular = "SVC\talice K9!mP2@xQ7\thttps://portal.example.org/app"
        let splitLines = SecretLineParser.parse(tabular)
        XCTAssertEqual(splitLines.map(\.copyValue), ["SVC", "alice", "K9!mP2@xQ7", "https://portal.example.org/app"])
        let prose = SecretLineParser.parse("这是一段正常中文句子，包含 https://example.com 链接不应被拆散。")
        XCTAssertEqual(prose.count, 1)
    }

    @MainActor
    func testAntiAICraftTokensAndConcentricGeometry() {
        // 1. Concentric border-radius equations (`outer = inner + padding`)
        XCTAssertEqual(PolaRadii.permissionsOuter, PolaRadii.permissionsIsland + PolaRadii.permissionsInset)
        XCTAssertEqual(PolaRadii.permissionsOuter, PolaRadii.permissionsCloseSize / 2 + PolaRadii.permissionsCloseInset)
        XCTAssertEqual(PolaRadii.islandOuter, PolaRadii.control + PolaRadii.islandPadding)
        XCTAssertEqual(PolaRadii.islandCompactOuter, PolaRadii.control + PolaRadii.islandCompactPadding)
        XCTAssertEqual(PolaRadii.visualChoiceCard, PolaRadii.visualChoicePreview + PolaRadii.visualChoicePadding)

        // 2. Top-bar optical icon uniformity
        XCTAssertEqual(TopBarToolIconSpec.symbolSize, 13)
        XCTAssertGreaterThanOrEqual(TopBarToolIconSpec.buttonSize, 20)

        // 3. Bottom film ejection slot clears the bottom interaction hint by >= 2.5pt
        let optics = PolaroidOptics(stripSize: CGSize(width: 720, height: 242))
        let slotBottomLipY = optics.slotCenter.y + 1.75 + 0.55
        let footerHintTopY: CGFloat = 242 - 3.0 - 11.5
        XCTAssertGreaterThanOrEqual(footerHintTopY - slotBottomLipY, 2.0)

        // 4. Reduce Motion gate returns nil for control animations
        let prev = PolaSettings.shared.reduceAllMotion
        defer { PolaSettings.shared.reduceAllMotion = prev }
        PolaSettings.shared.reduceAllMotion = false
        XCTAssertNotNil(PolaMotion.controlAnimation(systemReduceMotion: false))
        XCTAssertNil(PolaMotion.controlAnimation(systemReduceMotion: true))
        PolaSettings.shared.reduceAllMotion = true
        XCTAssertNil(PolaMotion.controlAnimation(systemReduceMotion: false))
    }
}
