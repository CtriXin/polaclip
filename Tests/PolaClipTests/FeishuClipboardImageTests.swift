import AppKit
import XCTest
@testable import PolaClip

final class FeishuClipboardImageTests: XCTestCase {

    private func makeTestImageData(format: NSBitmapImageRep.FileType = .png, size: Int = 24) -> Data {
        let hasAlpha = (format == .png)
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: size,
            pixelsHigh: size,
            bitsPerSample: 8,
            samplesPerPixel: hasAlpha ? 4 : 3,
            hasAlpha: hasAlpha,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )!
        return rep.representation(using: format, properties: [:])!
    }

    func testDetectsExtensionlessFeishuCacheImageFile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("polaclip-feishu-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let cacheFile = dir.appendingPathComponent("img_v3_029a_feishu_no_ext")
        let jpgData = makeTestImageData(format: .jpeg, size: 32)
        try jpgData.write(to: cacheFile)

        XCTAssertTrue(ClipboardWatcher.isImageFileCandidate(cacheFile))
        XCTAssertEqual(ClipboardWatcher.resolvedImageExtension(for: cacheFile, data: jpgData), "jpg")
        let dims = ClipboardWatcher.imageDimensions(url: cacheFile)
        XCTAssertEqual(Int(dims.width), 32)
        XCTAssertEqual(Int(dims.height), 32)

        let textFile = dir.appendingPathComponent("not_an_image")
        try Data("hello feishu".utf8).write(to: textFile)
        XCTAssertFalse(ClipboardWatcher.isImageFileCandidate(textFile))
    }

    func testExtractsBase64DataURIImageFromHTML() {
        let png = makeTestImageData(format: .png, size: 20)
        let b64 = png.base64EncodedString()
        let html = "<html><body><img class=\"lark-img\" src=\"data:image/png;base64,\(b64)\" /></body></html>"

        let extracted = ClipboardWatcher.extractImageFromHTML(html)
        XCTAssertEqual(extracted, .inlineBytes(png))
    }

    func testExtractsLocalFileURLFromHTML() {
        let html = "<meta charset=\"utf-8\"><img src='file:///tmp/lark_cache/img_v3_abc123' alt='photo'>"
        let extracted = ClipboardWatcher.extractImageFromHTML(html)
        XCTAssertEqual(extracted, .localFileURL(URL(string: "file:///tmp/lark_cache/img_v3_abc123")!))
    }

    func testPngDataConvertsJPEGToValidPNG() {
        let jpg = makeTestImageData(format: .jpeg, size: 28)
        let png = ClipboardWatcher.pngData(jpg)
        XCTAssertNotNil(png)
        XCTAssertTrue(png?.starts(with: [0x89, 0x50, 0x4E, 0x47]) == true)
    }

    func testWeChatTIFFIsNotStoredOrDraggedAsPNG() throws {
        let tiff = makeTestImageData(format: .tiff, size: 24)
        XCTAssertEqual(ClipStore.magicExtension(tiff), "tiff")
        XCTAssertNotEqual(ClipStore.detectedImageExtension(for: tiff), "png")

        let stored = ClipStore.storagePayload(data: tiff, ext: "png")
        XCTAssertEqual(stored.ext, "png")
        XCTAssertEqual(ClipStore.magicExtension(stored.data), "png")

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("polaclip-tiff-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let lying = dir.appendingPathComponent("PolaClip 2026-12-20 at 21.24.31 D6E6.png")
        try tiff.write(to: lying)
        let dragged = ClipStore.portableDragFile(for: lying)
        XCTAssertNotEqual(dragged, lying)
        let draggedBytes = try Data(contentsOf: dragged)
        XCTAssertEqual(ClipStore.magicExtension(draggedBytes), "png")
        XCTAssertEqual(dragged.pathExtension, "png")
    }
}
