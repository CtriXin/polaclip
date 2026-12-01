import AppKit
import XCTest
@testable import PolaClip

@MainActor
final class RemoteSilentSyncTests: XCTestCase {

    override func tearDown() {
        ClipboardWatcher.remoteSuppression.clear()
        super.tearDown()
    }

    func testRemoteArrivalSuppressionRecordsAndExpires() {
        var sup = RemoteArrivalSuppression(ttl: 30)
        XCTAssertFalse(sup.contains("h1", now: 100))

        sup.record("h1", now: 100)
        XCTAssertTrue(sup.contains("h1", now: 100))
        XCTAssertTrue(sup.contains("h1", now: 129.5))
        XCTAssertFalse(sup.contains("h1", now: 130.1))
        XCTAssertFalse(sup.contains("other", now: 105))
    }

    func testDetectsAppleUniversalClipboardAndRemoteSyncMarkers() {
        XCTAssertTrue(ClipboardWatcher.isRemoteClipboardPasteboard(types: [
            "public.png",
            "com.apple.is-remote-clipboard",
        ]))
        XCTAssertTrue(ClipboardWatcher.isRemoteClipboardPasteboard(types: [
            "public.utf8-plain-text",
            "com.apple.universal-clipboard",
        ]))
        XCTAssertTrue(ClipboardWatcher.isRemoteClipboardPasteboard(types: [
            "public.png",
            ClipboardWatcher.remoteSyncMarkerType.rawValue,
        ]))
        XCTAssertFalse(ClipboardWatcher.isRemoteClipboardPasteboard(types: [
            "public.png",
            "public.utf8-plain-text",
            "public.tiff",
        ]))
    }

    func testWriteRemoteTextTagsPasteboardAsRemoteSyncWrite() {
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }

        _ = AppDelegate.writeRemoteText("hello remote", concealed: false, pasteboard: pb)
        let plainTypes = Set((pb.types ?? []).map(\.rawValue))
        XCTAssertTrue(plainTypes.contains(ClipboardWatcher.remoteSyncMarkerType.rawValue))
        XCTAssertTrue(ClipboardWatcher.isRemoteClipboardPasteboard(types: plainTypes))
        XCTAssertEqual(pb.string(forType: .string), "hello remote")

        _ = AppDelegate.writeRemoteText("sk-secret-value-1234", concealed: true, pasteboard: pb)
        let secretTypes = Set((pb.types ?? []).map(\.rawValue))
        XCTAssertTrue(secretTypes.contains(ClipboardWatcher.remoteSyncMarkerType.rawValue))
        XCTAssertTrue(secretTypes.contains(ClipboardWatcher.concealedType.rawValue))
        XCTAssertTrue(secretTypes.contains(ClipboardWatcher.transientType.rawValue))
        XCTAssertTrue(ClipboardWatcher.isRemoteClipboardPasteboard(types: secretTypes))
    }

    func testDedupingRemoteImagePreservesIsRemoteFlag() {
        let store = ClipStore(limit: 20)
        let png = makeTinyValidPNG()
        let remoteSender = ClipSender(name: "Macmini-M4", id: "remote-1", platform: "macos")
        let localSender = ClipSender(name: "MBP", id: "local-1", platform: "macos")

        let remoteItem = store.addImage(data: png, sender: remoteSender, isRemote: true)
        XCTAssertNotNil(remoteItem)
        XCTAssertTrue(remoteItem?.isRemote == true)

        // When Universal Clipboard or iCloud re-delivers the same image locally,
        // ClipStore returns the existing remote item — callers MUST check `isRemote`
        // so they never play the local shutter sound.
        let echoedItem = store.addImage(data: png, sender: localSender, isRemote: false)
        XCTAssertEqual(echoedItem?.id, remoteItem?.id)
        XCTAssertTrue(echoedItem?.isRemote == true)
    }

    func testImageHashMatchesClipStoreContentHash() {
        let store = ClipStore(limit: 20)
        let png = makeTinyValidPNG()
        let sender = ClipSender(name: "Macmini-M4", id: "remote-1", platform: "macos")
        let item = store.addImage(data: png, sender: sender, isRemote: true)
        XCTAssertEqual(item?.contentHash, ClipboardWatcher.sha256ImageHash(png))
    }

    private func makeTinyValidPNG() -> Data {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 16,
            pixelsHigh: 16,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )!
        return rep.representation(using: .png, properties: [:])!
    }
}
