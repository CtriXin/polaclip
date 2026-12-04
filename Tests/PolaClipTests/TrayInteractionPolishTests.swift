import AppKit
import XCTest
@testable import PolaClip

final class TrayInteractionPolishTests: XCTestCase {

    // MARK: 1. Multi-select drawer dismissal guard

    func testMultiSelectBlocksPointerLeaveAutoDismissButAllowsOutsideClick() {
        var policy = DrawerDismissPolicy.topTray
        let tray = CGRect(x: 200, y: 700, width: 900, height: 220)
        let outsidePoint = CGPoint(x: 500, y: 200)

        policy.multiSelectActive = true
        policy.pointer(outsidePoint, safeAreas: [tray], at: 10.0)
        XCTAssertFalse(policy.shouldDismiss(at: 10.5))
        XCTAssertFalse(policy.shouldDismiss(at: 25.0))

        // Post-copy timer is also suppressed while multi-selecting.
        policy.cardCopied(at: 10.0, keepOpen: false)
        XCTAssertFalse(policy.shouldDismiss(at: 12.0))

        // Explicit outside click still dismisses immediately.
        policy.outsideClick(draggingCard: false)
        XCTAssertTrue(policy.shouldDismiss(at: 12.0))
    }

    func testClearingMultiSelectRestoresNormalPointerLeaveDismiss() {
        var policy = DrawerDismissPolicy.topTray
        let tray = CGRect(x: 200, y: 700, width: 900, height: 220)
        let outsidePoint = CGPoint(x: 500, y: 200)

        policy.multiSelectActive = true
        policy.pointer(outsidePoint, safeAreas: [tray], at: 10.0)
        XCTAssertFalse(policy.shouldDismiss(at: 15.0))

        policy.multiSelectActive = false
        policy.pointer(outsidePoint, safeAreas: [tray], at: 16.0)
        XCTAssertFalse(policy.shouldDismiss(at: 16.10))
        XCTAssertTrue(policy.shouldDismiss(at: 16.30))
    }

    // MARK: 2. Short-term multi-select retention across accidental close

    func testMultiSelectRetentionWithinGraceWindow() {
        XCTAssertTrue(MultiSelectRetentionPolicy.shouldPreserveSelection(
            closedAt: 100.0, reopenedAt: 103.0, sameShelf: true
        ))
        XCTAssertTrue(MultiSelectRetentionPolicy.shouldPreserveSelection(
            closedAt: 100.0, reopenedAt: 115.0, sameShelf: true
        ))
        XCTAssertFalse(MultiSelectRetentionPolicy.shouldPreserveSelection(
            closedAt: 100.0, reopenedAt: 115.1, sameShelf: true
        ))
        XCTAssertFalse(MultiSelectRetentionPolicy.shouldPreserveSelection(
            closedAt: 100.0, reopenedAt: 101.0, sameShelf: false
        ))
        XCTAssertFalse(MultiSelectRetentionPolicy.shouldPreserveSelection(
            closedAt: nil, reopenedAt: 101.0, sameShelf: true
        ))
    }

    // MARK: 3. Selection never shifts horizontal viewport on mouse click / Shift click

    @MainActor
    func testMouseAndShiftMultiSelectDoNotEmitScrollReveal() throws {
        let store = ClipStore(limit: 20)
        let sender = ClipSender(name: "Mac", id: nil, platform: "macos")
        let c = try XCTUnwrap(store.addText("Gamma", sender: sender, isRemote: false))
        let b = try XCTUnwrap(store.addText("Beta", sender: sender, isRemote: false))
        let a = try XCTUnwrap(store.addText("Alpha", sender: sender, isRemote: false))

        let model = DrawerModel()
        XCTAssertNil(model.scrollRevealRequest)

        model.toggleMultiSelect(a, shift: false, store: store)
        XCTAssertEqual(model.multiSelectedIDs, [a.id])
        XCTAssertNil(model.scrollRevealRequest, "Mouse click multi-select must not yank the scroll strip")

        model.toggleMultiSelect(c, shift: true, store: store)
        XCTAssertEqual(model.multiSelectedIDs, [a.id, b.id, c.id])
        XCTAssertNil(model.scrollRevealRequest, "Shift-click range select must not yank the scroll strip")

        // Keyboard navigation SHOULD emit a scroll reveal request.
        model.selectByKeyboard(b.id)
        XCTAssertEqual(model.scrollRevealRequest?.id, b.id)

        let prevToken = model.scrollRevealRequest?.token
        model.toggleMultiSelect(c, shift: true, store: store, fromKeyboard: true)
        XCTAssertEqual(model.scrollRevealRequest?.id, c.id)
        XCTAssertNotEqual(model.scrollRevealRequest?.token, prevToken)
    }

    // MARK: 4. Minimal reveal offset avoids pointless viewport jumps

    func testMinimalRevealOffsetOnlyScrollsWhenCardClipped() {
        // Card already comfortably visible inside [0, 800] -> nil (zero movement).
        XCTAssertNil(StripScroller.minimalRevealOffset(
            currentOffset: 0,
            visibleWidth: 800,
            cardMinX: 220,
            cardMaxX: 390,
            contentWidth: 2400,
            edgePadding: 22
        ))

        // Card sticks out past the right edge -> scroll just enough to show it + padding.
        let rightReveal = StripScroller.minimalRevealOffset(
            currentOffset: 0,
            visibleWidth: 800,
            cardMinX: 720,
            cardMaxX: 890,
            contentWidth: 2400,
            edgePadding: 22
        )
        XCTAssertEqual(rightReveal, 112)

        // Card is past the left edge -> scroll left just enough to reveal its leading edge.
        let leftReveal = StripScroller.minimalRevealOffset(
            currentOffset: 500,
            visibleWidth: 800,
            cardMinX: 410,
            cardMaxX: 580,
            contentWidth: 2400,
            edgePadding: 22
        )
        XCTAssertEqual(leftReveal, 388)
    }

    // MARK: 5. 3-tier preview timing & resolution hierarchy

    func testHoverPreviewTimingAndThreeTierHierarchy() {
        // Suppressed completely while scrolling or cooling down.
        XCTAssertNil(HoverPreviewTiming.revealDelay(
            isPreviewVisible: false, isMultiSelecting: false, isScrollingOrCoolingDown: true
        ))
        XCTAssertNil(HoverPreviewTiming.revealDelay(
            isPreviewVisible: true, isMultiSelecting: true, isScrollingOrCoolingDown: true
        ))

        // Calm T3-style normal delays.
        let normalInitial = HoverPreviewTiming.revealDelay(
            isPreviewVisible: false, isMultiSelecting: false, isScrollingOrCoolingDown: false
        )
        let normalSwitch = HoverPreviewTiming.revealDelay(
            isPreviewVisible: true, isMultiSelecting: false, isScrollingOrCoolingDown: false
        )
        XCTAssertEqual(normalInitial, HoverPreviewTiming.normalInitialDelay)
        XCTAssertEqual(normalSwitch, HoverPreviewTiming.normalSwitchDelay)
        XCTAssertGreaterThan(normalInitial ?? 0, normalSwitch ?? 1)

        // Multi-select adds extra delay so popovers don't fight selection/drag.
        let multiInitial = HoverPreviewTiming.revealDelay(
            isPreviewVisible: false, isMultiSelecting: true, isScrollingOrCoolingDown: false
        )
        let multiSwitch = HoverPreviewTiming.revealDelay(
            isPreviewVisible: true, isMultiSelecting: true, isScrollingOrCoolingDown: false
        )
        XCTAssertEqual(multiInitial, HoverPreviewTiming.multiSelectInitialDelay)
        XCTAssertEqual(multiSwitch, HoverPreviewTiming.multiSelectSwitchDelay)
        XCTAssertGreaterThan(multiInitial ?? 0, normalInitial ?? 1)

        // Strict 3-tier image resolution progression: thumbnail < hover preview < HD lightbox.
        XCTAssertLessThan(Thumbnails.cardPixelSize, Thumbnails.previewPixelSize)
        XCTAssertLessThan(Thumbnails.previewPixelSize, Thumbnails.hdPixelSize)
        XCTAssertLessThanOrEqual(PreviewView.maxImageWidth, 340)
        XCTAssertLessThanOrEqual(PreviewView.maxImageHeight, 260)
    }
}
