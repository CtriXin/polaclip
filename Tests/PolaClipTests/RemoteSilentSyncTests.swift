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

    func testDedupingRemoteImagePreservesIsRemoteFlag() async {
        let store = ClipStore(limit: 20)
        let png = makeTinyValidPNG()
        let remoteSender = ClipSender(name: "Macmini-M4", id: "remote-1", platform: "macos")
        let localSender = ClipSender(name: "MBP", id: "local-1", platform: "macos")

        let identity = await Task.detached { ImageIdentity.prepare(png) }.value
        let remoteItem = store.addImage(data: png, sender: remoteSender, isRemote: true, identity: identity)
        XCTAssertNotNil(remoteItem)
        XCTAssertTrue(remoteItem?.isRemote == true)

        // When Universal Clipboard or iCloud re-delivers the same image locally,
        // ClipStore returns the existing remote item — callers MUST check `isRemote`
        // so they never play the local shutter sound.
        let echoedItem = store.addImage(data: png, sender: localSender, isRemote: false, identity: identity)
        XCTAssertEqual(echoedItem?.id, remoteItem?.id)
        XCTAssertTrue(echoedItem?.isRemote == true)
    }

    func testPixelIdentityAcrossEncodings() async throws {
        let png = makeTinyValidPNG()
        let rep = try XCTUnwrap(NSBitmapImageRep(data: png))
        let tiff = try XCTUnwrap(rep.tiffRepresentation)
        let converted = try XCTUnwrap(ClipboardWatcher.pngData(tiff))
        let changed = makeTinyValidPNG(red: 255)
        let ids = await Task.detached { [png, tiff, converted, changed].map(ImageIdentity.prepare) }.value
        XCTAssertNotEqual(png, tiff)
        XCTAssertEqual(Set(ids.prefix(3).map(\.hash)).count, 1)
        XCTAssertNotEqual(ids[0].hash, ids[3].hash)
        let store = ClipStore(limit: 20)
        defer { store.clear() }
        let sender = ClipSender(name: "Mac", id: nil, platform: "macos")
        for (data, identity) in zip([png, tiff, converted, changed], ids) {
            store.addImage(data: data, sender: sender, isRemote: false, identity: identity)
        }
        XCTAssertEqual(store.items.count, 2)
    }

    func testImageClipboardGenerationsAndEcho() async throws {
        let store = ClipStore(limit: 20)
        let pb = NSPasteboard.withUniqueName()
        let watcher = ClipboardWatcher(store: store, pasteboard: pb)
        let ownCount = ClipboardWatcher.ownChangeCount
        ClipboardWatcher.ownChangeCount = -1
        defer {
            ClipboardWatcher.ownChangeCount = ownCount
            store.clear()
            pb.releaseGlobally()
        }
        let png = makeTinyValidPNG()
        let tiff = try XCTUnwrap(NSBitmapImageRep(data: png)?.tiffRepresentation)
        let initial = pb.changeCount
        var captured = 0
        watcher.onCaptured = { _, _, _ in captured += 1 }
        func write(_ data: Data, type: NSPasteboard.PasteboardType) {
            pb.clearContents()
            pb.setData(data, forType: type)
            watcher.check()
        }
        func drain() async {
            await withCheckedContinuation { continuation in
                ClipboardWatcher.imageQueue.async {
                    DispatchQueue.main.async { continuation.resume() }
                }
            }
        }
        write(png, type: .png)
        let first = pb.changeCount
        XCTAssertNotEqual(first, initial)
        write(tiff, type: .tiff)
        XCTAssertNotEqual(pb.changeCount, first)
        watcher.check()
        await drain()
        XCTAssertEqual(captured, 1)
        XCTAssertEqual(store.items.count, 1)
        let item = try XCTUnwrap(store.items.first)
        ClipboardWatcher.copy(item, pasteboard: pb)
        watcher.check()
        await drain()
        XCTAssertEqual(captured, 1)
        store.clear()
        ClipboardWatcher.writeRemoteImage(png, pasteboard: pb)
        XCTAssertTrue(ClipboardWatcher.isRemoteClipboardPasteboard(types: Set((pb.types ?? []).map(\.rawValue))))
        ClipboardWatcher.ownChangeCount = -1  // Exercise the marker independently.
        watcher.check()
        await drain()
        XCTAssertTrue(store.items.isEmpty)
        ClipboardWatcher.recordRemoteHash(item.contentHash)
        write(tiff, type: .tiff)
        await drain()
        XCTAssertTrue(store.items.isEmpty)
        XCTAssertEqual(captured, 1)
    }

    private func makeTinyValidPNG(red: UInt8 = 64) -> Data {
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
        for y in 0..<16 {
            for x in 0..<16 {
                let offset = y * rep.bytesPerRow + x * 4
                rep.bitmapData![offset] = x == 0 && y == 0 ? red : 64
                rep.bitmapData![offset + 1] = 128
                rep.bitmapData![offset + 2] = 192
                rep.bitmapData![offset + 3] = 255
            }
        }
        return rep.representation(using: .png, properties: [:])!
    }
}
