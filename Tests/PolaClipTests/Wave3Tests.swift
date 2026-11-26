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
