import AppKit
import CryptoKit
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
        let key = SymmetricKey(size: .bits256)
        let settings = PolaSettings(defaults: defaults, loadNotSecretKey: { key })
        XCTAssertTrue(settings.outboundSyncEnabled)
        settings.outboundSyncEnabled = false
        settings.markNotSecret("")
        for index in 0...200 { settings.markNotSecret("sample\(index)") }
        settings.markNotSecret("sample200")
        let restored = PolaSettings(defaults: defaults, loadNotSecretKey: { key })
        XCTAssertFalse(restored.outboundSyncEnabled)
        XCTAssertEqual(restored.notSecretTags.count, 200)
        XCTAssertFalse(restored.isNotSecret("sample0"))
        XCTAssertTrue(restored.isNotSecret("sample200"))
        XCTAssertFalse(restored.isNotSecret(""))
    }

    @MainActor func testMarkNotSecretUnmasksCardAndCopiesPlaintext() {
        let settings = PolaSettings.shared
        let original = settings.notSecretTags
        defer { settings.notSecretTags = original }
        let hash = UUID().uuidString
        let value = "example " + UUID().uuidString
        let item = ClipItem(kind: .secret, text: value, imageURL: nil,
                            sender: ClipSender(name: "test"), isRemote: false, contentHash: hash)
        let pinned = ClipItem(kind: .secret, text: value, imageURL: nil,
                              sender: ClipSender(name: "test"), isRemote: false, contentHash: hash,
                              pinGroup: Pinboard.secretGroupName)
        let pasteboard = NSPasteboard(name: NSPasteboard.Name(UUID().uuidString))
        XCTAssertTrue(item.isEffectiveSecret)
        XCTAssertTrue(item.canMarkNotSecret)
        let model = DrawerModel()
        model.revealedID = item.id
        model.markNotSecret(item)
        XCTAssertNil(model.revealedID)
        XCTAssertFalse(item.isEffectiveSecret)
        XCTAssertFalse(item.canMarkNotSecret)
        XCTAssertEqual(item.displayText, value)
        XCTAssertTrue(pinned.isEffectiveSecret)
        ClipboardWatcher.copy(item, pasteboard: pasteboard)
        XCTAssertEqual(pasteboard.string(forType: .string), value)
        XCTAssertFalse((pasteboard.types ?? []).contains(NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")))
        XCTAssertFalse((pasteboard.types ?? []).contains(NSPasteboard.PasteboardType("org.nspasteboard.TransientType")))
    }

    @MainActor func testNotSecretStoresDeviceKeyedHMACAndClearsLegacyHashes() {
        let name = "PolaClipTests.NotSecret.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let value = "example-only"
        let plainHash = V3.b64u(Data(SHA256.hash(data: Data(value.utf8))))
        defaults.set([plainHash], forKey: PolaSettings.K.notSecretHashes)
        let key = SymmetricKey(data: Data(repeating: 1, count: 32))
        let settings = PolaSettings(defaults: defaults, loadNotSecretKey: { key })
        XCTAssertNil(defaults.object(forKey: PolaSettings.K.notSecretHashes))
        XCTAssertFalse(settings.isNotSecret(value))
        XCTAssertTrue(settings.markNotSecret(" \(value)\n"))
        let message = Data(("POLACLIP-NOT-SECRET\n" + value).utf8)
        let expected = V3.b64u(Data(HMAC<SHA256>.authenticationCode(for: message, using: key)))
        XCTAssertEqual(defaults.stringArray(forKey: PolaSettings.K.notSecretTags), [expected])
        XCTAssertNotEqual(expected, plainHash)
        let otherKey = SymmetricKey(data: Data(repeating: 2, count: 32))
        let other = PolaSettings(defaults: defaults, loadNotSecretKey: { otherKey })
        XCTAssertFalse(other.isNotSecret(value))
        XCTAssertTrue(other.markNotSecret(value))
        XCTAssertNotEqual(other.notSecretTags.last, expected)
    }

    @MainActor func testNotSecretFallbackKeyIsLocalAndOwnerReadableOnly() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let key = try PolaSettings.deviceNotSecretKey(directory: root, backend: nil)
        let stored = try Data(contentsOf: root.appendingPathComponent("not-secret.key"))
        XCTAssertEqual(stored.count, 32)
        XCTAssertEqual(key.withUnsafeBytes { Data($0) }, stored)
        let again = try PolaSettings.deviceNotSecretKey(directory: root, backend: nil)
        XCTAssertEqual(again.withUnsafeBytes { Data($0) }, stored)
        let attributes = try FileManager.default.attributesOfItem(atPath: root.appendingPathComponent("not-secret.key").path)
        XCTAssertEqual(attributes[.posixPermissions] as? Int, 0o600)
    }

    @MainActor func testTextDedupPromotesOriginalOCRCard() throws {
        let store = ClipStore(limit: 10)
        let sender = ClipSender(name: "test")
        let original = try XCTUnwrap(store.addText("hello\nworld", sender: sender,
                                                   isRemote: false, sourceApp: "OCR 识别"))
        let other = try XCTUnwrap(store.addText("another card", sender: sender, isRemote: false))
        XCTAssertEqual(store.items.first?.id, other.id)

        let duplicate = store.addText("hello\r\nworld\n ", sender: sender,
                                      isRemote: false, sourceApp: "Editor")
        XCTAssertEqual(duplicate?.id, original.id)
        XCTAssertEqual(store.items.map(\.id), [original.id, other.id])
        XCTAssertEqual(store.items.first?.sourceApp, "OCR 识别")
        XCTAssertEqual(store.items.first?.text, "hello\nworld")
    }

    @MainActor func testReCopyRemoteItemLocallyPromotesToLocalAndRefreshesDate() throws {
        let store = ClipStore(limit: 10)
        let remoteSender = ClipSender(name: "Fold8", id: "fold8", platform: "android")
        let localSender = ClipSender(name: "Mac", id: "mac", platform: "macos")
        let first = try XCTUnwrap(store.addText("100.120.8.98:6767", sender: remoteSender, isRemote: true))
        first.date = Date().addingTimeInterval(-540)
        let oldDate = first.date
        _ = store.addText("paseo plugin add demo", sender: localSender, isRemote: false)

        let promoted = try XCTUnwrap(store.addText("100.120.8.98:6767", sender: localSender, isRemote: false, sourceApp: "Paseo"))
        XCTAssertEqual(promoted.id, first.id)
        XCTAssertFalse(promoted.isRemote)
        XCTAssertEqual(promoted.sender.id, "mac")
        XCTAssertGreaterThan(promoted.date, oldDate)
    }

    func testV3ContentDedupAllowsABAAfterInterveningClipAndAfterWindow() {
        var dedup = V3ContentDedup()
        let t0 = Date(timeIntervalSince1970: 1_764_000_000)
        // Immediate back-to-back duplicate within 15 s is suppressed
        XCTAssertFalse(dedup.seen(kind: "text", sha256: "ip-hash", now: t0))
        XCTAssertTrue(dedup.seen(kind: "text", sha256: "ip-hash", now: t0.addingTimeInterval(5)))
        // Different clip B arrives in between -> re-copying A must pass immediately
        XCTAssertFalse(dedup.seen(kind: "text", sha256: "other-hash", now: t0.addingTimeInterval(360)))
        XCTAssertFalse(dedup.seen(kind: "text", sha256: "ip-hash", now: t0.addingTimeInterval(480)))
        // Re-copying same clip A after > 15 s must also pass
        XCTAssertFalse(dedup.seen(kind: "text", sha256: "ip-hash", now: t0.addingTimeInterval(500)))
    }

    func testOfflineMarkdownFormatting() {
        func line(_ text: String, y: CGFloat, width: CGFloat = 0.8,
                  height: CGFloat = 0.04) -> ImageOCR.LineBlock {
            ImageOCR.LineBlock(text: text, box: CGRect(x: 0.1, y: y, width: width, height: height))
        }

        let blocks = [
            line("Document title", y: 0.9, width: 0.4, height: 0.07),
            line("中文段落", y: 0.8),
            line("继续换行", y: 0.75, width: 0.3),
            line("An English paragraph", y: 0.63),
            line("continues here.", y: 0.58, width: 0.35),
            line("• First item", y: 0.48, width: 0.4),
            line("• Second item", y: 0.43, width: 0.4),
        ]
        XCTAssertEqual(ImageOCR.formatAsMarkdown(Array(blocks.reversed())), """
        ## Document title

        中文段落继续换行

        An English paragraph continues here.

        - First item

        - Second item
        """)
    }

    func testOCRVisionBoxMapsToTopLeftScaledToFitRect() {
        let imageRect = ImageOCR.aspectFitImageRect(
            imageSize: CGSize(width: 200, height: 100),
            in: CGRect(x: 0, y: 0, width: 400, height: 400)
        )
        XCTAssertEqual(imageRect, CGRect(x: 0, y: 100, width: 400, height: 200))
        let mapped = ImageOCR.topLeftRect(
            for: CGRect(x: 0.25, y: 0.5, width: 0.5, height: 0.25),
            imageRect: imageRect
        )
        XCTAssertEqual(mapped, CGRect(x: 100, y: 150, width: 200, height: 50))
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
