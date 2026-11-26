import CryptoKit
import XCTest
@testable import PolaClip

@MainActor
final class PinboardTests: XCTestCase {
    private var dir: URL!

    override func setUp() {
        super.setUp()
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PolaClipPinboardTests-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("PolaClip", isDirectory: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir.deletingLastPathComponent())
        super.tearDown()
    }

    private func perms(_ url: URL) throws -> Int {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        return (attrs[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }

    func testDefaultGroupsAreCommonAndSecret() {
        let b = Pinboard(vault: nil)
        XCTAssertEqual(b.groups.map(\.name), ["常用", "密钥"])
        XCTAssertTrue(b.groups.allSatisfy(\.isBuiltIn))
        XCTAssertEqual(b.group(named: "密钥")?.colorHex, PinColor.vermilion.hex)
        XCTAssertEqual(b.group(named: "常用")?.colorHex, PinColor.cobalt.hex)
        XCTAssertEqual(PinColor.allCases.map(\.rawValue), ["coral", "vermilion", "amber", "cobalt", "emerald", "violet", "slate"])
    }

    func testEncryptedRoundTripSurvivesRelaunchWithPrivatePermissions() throws {
        let vault = PinboardVault(directory: dir)
        let a = Pinboard(vault: vault)
        let g = try XCTUnwrap(a.addGroup(name: "服务器", color: .emerald))
        a.pin(text: "ssh deploy@10.0.0.8", title: "生产跳板", group: g.name, source: "Terminal")
        a.pin(text: "hunter2-super-secret", title: "数据库", group: "密钥")

        // Files: dir 0700, key 0600 (32 bytes), ciphertext 0600.
        XCTAssertEqual(try perms(dir), 0o700)
        XCTAssertEqual(try perms(vault.keyURL), 0o600)
        XCTAssertEqual(try perms(vault.dataURL), 0o600)
        XCTAssertEqual(try Data(contentsOf: vault.keyURL).count, 32)

        // The ciphertext never contains the plaintext and is a valid AES-GCM box.
        let sealed = try Data(contentsOf: vault.dataURL)
        XCTAssertNil(sealed.range(of: Data("hunter2".utf8)))
        XCTAssertNil(sealed.range(of: Data("生产跳板".utf8)))
        let key = SymmetricKey(data: try Data(contentsOf: vault.keyURL))
        let json = try AES.GCM.open(try AES.GCM.SealedBox(combined: sealed), using: key)
        XCTAssertNotNil(json.range(of: Data("hunter2-super-secret".utf8)))

        // A fresh instance (an app relaunch) reads everything back.
        let b = Pinboard(vault: PinboardVault(directory: dir))
        XCTAssertEqual(b.groups.map(\.name), ["常用", "密钥", "服务器"])
        XCTAssertEqual(b.group(named: "服务器")?.colorHex, PinColor.emerald.hex)
        XCTAssertEqual(b.items(in: "服务器").first?.title, "生产跳板")
        XCTAssertEqual(b.items(in: "服务器").first?.source, "Terminal")
        XCTAssertEqual(b.items(in: "密钥").first?.text, "hunter2-super-secret")
    }

    func testWrongKeyLocksVaultFileUntouched() throws {
        let vault = PinboardVault(directory: dir)
        Pinboard(vault: vault).pin(text: "keep me", title: "t", group: "常用")
        let before = try Data(contentsOf: vault.dataURL)
        try PinboardVault.writeSecure(SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }, to: vault.keyURL)
        let b = Pinboard(vault: vault)
        // Vault v2: an unreadable vault LOCKS — the file is left exactly as it
        // was, nothing is quarantined, nothing is overwritten on save.
        XCTAssertTrue(b.isLocked)
        XCTAssertTrue(b.items.isEmpty)
        XCTAssertEqual(try Data(contentsOf: vault.dataURL), before, "cipher file untouched")
        var names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertFalse(names.contains { $0.contains("unreadable") }, "\(names)")
        b.pin(text: "must not overwrite", title: "x", group: "常用")
        XCTAssertEqual(try Data(contentsOf: vault.dataURL), before, "a locked vault never saves")
        // Only an explicit user reset quarantines the file.
        let c = Pinboard(vault: vault)
        XCTAssertTrue(c.isLocked)
        c.resetVault()
        names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertTrue(names.contains { $0.hasPrefix("pinboard2.enc.unreadable-") }, "\(names)")
        XCTAssertFalse(c.isLocked)
    }

    func testCustomGroupsRenameRecolorDelete() throws {
        let b = Pinboard(vault: PinboardVault(directory: dir))
        let g = try XCTUnwrap(b.addGroup(name: "  工作  ", color: .violet))
        XCTAssertEqual(g.name, "工作")
        XCTAssertNil(b.addGroup(name: "工作", color: .amber), "duplicate")
        XCTAssertNil(b.addGroup(name: "   ", color: .amber), "empty")
        XCTAssertNil(b.addGroup(name: "最近", color: .amber), "reserved")
        b.pin(text: "weekly report", title: "周报", group: "工作")

        XCTAssertTrue(b.renameGroup(g.id, to: "公司"))
        XCTAssertEqual(b.items(in: "公司").count, 1, "items follow the rename")
        XCTAssertFalse(b.renameGroup(try XCTUnwrap(b.group(named: "常用")).id, to: "x"), "built-ins are fixed")
        b.recolorGroup(g.id, to: .coral)
        XCTAssertEqual(b.group(named: "公司")?.colorHex, PinColor.coral.hex)

        XCTAssertFalse(b.deleteGroup(try XCTUnwrap(b.group(named: "密钥")).id))
        XCTAssertTrue(b.deleteGroup(g.id))
        XCTAssertNil(b.group(named: "公司"))
        XCTAssertEqual(b.items(in: "常用").first?.title, "周报", "items fall back into 常用")
        XCTAssertEqual(Pinboard(vault: PinboardVault(directory: dir)).groups.map(\.name), ["常用", "密钥"])
    }

    func testPinRenameMoveRemove() throws {
        let b = Pinboard(vault: PinboardVault(directory: dir))
        let p = try XCTUnwrap(b.pin(text: "https://www.example.com/docs", title: "", group: "常用"))
        XCTAssertEqual(p.title, "example.com", "empty title falls back to the domain")
        XCTAssertNil(b.pin(text: "   ", title: "x", group: "常用"))
        XCTAssertNil(b.pin(text: "x", title: "x", group: "不存在"))
        // Pinning the same text into the same group does not duplicate.
        b.pin(text: "https://www.example.com/docs", title: "文档", group: "常用")
        XCTAssertEqual(b.items(in: "常用").count, 1)
        XCTAssertEqual(b.items(in: "常用").first?.title, "文档")

        XCTAssertTrue(b.rename(p.id, title: "  接口文档\nsecond line "))
        XCTAssertEqual(b.item(id: p.id)?.title, "接口文档")
        XCTAssertFalse(b.rename(p.id, title: "  "))
        XCTAssertTrue(b.move(p.id, to: "密钥"))
        XCTAssertEqual(b.item(id: p.id)?.groupName, "密钥")
        XCTAssertFalse(b.move(p.id, to: "nope"))

        let reloaded = Pinboard(vault: PinboardVault(directory: dir))
        XCTAssertEqual(reloaded.item(id: p.id)?.title, "接口文档")
        XCTAssertEqual(reloaded.item(id: p.id)?.groupName, "密钥")
        reloaded.remove(p.id)
        XCTAssertNil(Pinboard(vault: PinboardVault(directory: dir)).item(id: p.id))
    }

    func testEverythingInTheSecretGroupIsASecretCard() throws {
        let b = Pinboard(vault: nil)
        // Plain words that the detector would never flag.
        let p = try XCTUnwrap(b.pin(text: "my cat name", title: "安全问题", group: "密钥"))
        XCTAssertFalse(Secrets.isSecret(p.text))
        XCTAssertTrue(b.isSecret(p))
        let card = b.clipItem(for: p)
        XCTAssertEqual(card.kind, .secret, "undeveloped CONFIDENTIAL face + Concealed copy")
        XCTAssertEqual(card.id, p.id)
        XCTAssertEqual(card.title, "安全问题")
        XCTAssertTrue(card.isPinned)
        XCTAssertFalse(card.displayText.contains("my cat name"))

        // Moved out of 密钥 it reads as plain text again.
        b.move(p.id, to: "常用")
        XCTAssertEqual(b.clipItem(for: try XCTUnwrap(b.item(id: p.id))).kind, .text)
        // A detected secret stays a secret in any group.
        let tok = try XCTUnwrap(b.pin(text: "ghp_" + String(repeating: "a1B2", count: 9), title: "GitHub", group: "常用"))
        XCTAssertEqual(b.clipItem(for: tok).kind, .secret)
    }

    func testSuggestedTitles() {
        XCTAssertEqual(Pinboard.suggestedTitle(text: "https://github.com/foo/bar", source: "Safari", secret: false), "github.com")
        let secret = Pinboard.suggestedTitle(text: "sk-abcdefghijklmnopqrstuvwxyz123456", source: "1Password", secret: true)
        XCTAssertTrue(secret.hasPrefix("1Password · "))
        XCTAssertFalse(secret.contains("abcdefghijklmnop"), "secret titles are masked: \(secret)")
        XCTAssertEqual(Pinboard.suggestedTitle(text: "\n  hello world\nmore", source: nil, secret: false), "hello world")
    }
}
