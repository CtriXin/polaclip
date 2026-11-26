import AppKit
import XCTest
@testable import PolaClip

final class Wave3Tests: XCTestCase {
    func testStrongPasswordsAndExclusions() {
        for value in ["Ab1!Cd2@", "AA~rXL.6T50^UGO"] {
            XCTAssertTrue(Secrets.isSecret(value))
        }
        for value in ["/Users/example/Document123.txt", "https://example.com/Abc123!", "Report2026!.pdf", "Aa1!Aa1!"] {
            XCTAssertFalse(Secrets.isSecret(value), value)
        }
    }

    @MainActor func testSettingsPersistenceAndCap() {
        let name = "PolaClipTests.Wave3.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = PolaSettings(defaults: defaults)
        XCTAssertTrue(settings.outboundSyncEnabled)
        settings.outboundSyncEnabled = false
        settings.markNotSecret("")
        for index in 0...200 { settings.markNotSecret("hash\(index)") }
        settings.markNotSecret("hash200")
        let restored = PolaSettings(defaults: defaults)
        XCTAssertFalse(restored.outboundSyncEnabled)
        XCTAssertEqual(restored.notSecretHashes.count, 200)
        XCTAssertFalse(restored.isNotSecret("hash0"))
        XCTAssertTrue(restored.isNotSecret("hash200"))
        XCTAssertFalse(restored.isNotSecret(""))
    }

    @MainActor func testEffectiveSecretAndCopy() {
        let settings = PolaSettings.shared
        let original = settings.notSecretHashes
        defer { settings.notSecretHashes = original }
        let hash = UUID().uuidString
        let item = ClipItem(kind: .secret, text: "example", imageURL: nil,
                            sender: ClipSender(name: "test"), isRemote: false, contentHash: hash)
        let pinned = ClipItem(kind: .secret, text: "example", imageURL: nil,
                              sender: ClipSender(name: "test"), isRemote: false, contentHash: hash,
                              pinGroup: Pinboard.secretGroupName)
        let pasteboard = NSPasteboard(name: NSPasteboard.Name(UUID().uuidString))
        XCTAssertTrue(item.isEffectiveSecret)
        settings.markNotSecret(hash)
        XCTAssertFalse(item.isEffectiveSecret)
        XCTAssertTrue(pinned.isEffectiveSecret)
        ClipboardWatcher.copy(item, pasteboard: pasteboard)
        XCTAssertEqual(pasteboard.string(forType: .string), "example")
        XCTAssertFalse((pasteboard.types ?? []).contains(NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")))
        XCTAssertFalse((pasteboard.types ?? []).contains(NSPasteboard.PasteboardType("org.nspasteboard.TransientType")))
    }

    func testOfflineOCR() throws {
        let image = NSImage(size: NSSize(width: 800, height: 160))
        image.lockFocus()
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: 800, height: 160).fill()
        ("PolaClip OCR 2026" as NSString).draw(at: NSPoint(x: 25, y: 45), withAttributes: [
            .font: NSFont.boldSystemFont(ofSize: 52), .foregroundColor: NSColor.black
        ])
        image.unlockFocus()
        let bitmap = NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation))!
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).png")
        try png.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let text = try ImageOCR.recognizeSync(url: url).get()
        XCTAssertTrue(text.contains("PolaClip"), text)
        XCTAssertTrue(text.contains("2026"), text)
    }
}
