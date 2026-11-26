import CryptoKit
import Foundation

/// In-memory stand-in for the Keychain. Counts every create / destroy so the tests can prove that a locked vault
/// never mints or replaces a key.
final class MemoryKeyStore: PinboardKeyStore {
    var key: Data?
    /// When set, `read()` reports this Keychain error instead of the key.
    var unavailableStatus: Int32?
    private(set) var creates = 0
    private(set) var destroys = 0

    func read() -> PinboardKeyRead {
        if let unavailableStatus { return .unavailable(unavailableStatus) }
        return key.map(PinboardKeyRead.found) ?? .missing
    }

    func create(_ key: Data) -> Bool {
        guard unavailableStatus == nil, self.key == nil else { return false }
        self.key = key
        creates += 1
        return true
    }

    func destroy() { key = nil; destroys += 1 }
    var location: String { key == nil ? "尚未生成" : "memory" }
}

/// 常驻库 Vault v2 (iOS main app only): lock-on-error, rolling backups, `.pcvault`, the secret remark guard,
/// retention, the 5-minute biometric grace window, the 传输路径 copy, and the keyboard isolation guard.
@MainActor
final class PinboardTests {
    let s = Suite("PinboardTests")
    let iosRoot: URL
    private var scratch: [URL] = []
    private var suites: [String] = []
    private var now = Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: 20, hour: 12))!

    init(iosRoot: String) { self.iosRoot = URL(fileURLWithPath: iosRoot, isDirectory: true) }

    func run() -> Suite {
        model()
        vaultLockOnError()
        rollingBackups()
        pcvault()
        remarkGuard()
        retention()
        biometricGrace()
        copyGuardAndRoute()
        storeRules()
        keyboardIsolation()
        cleanup()
        return s
    }

    // MARK: Fixtures

    private func tempDir() -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("polaclip-pinboard-tests-\(UUID().uuidString)", isDirectory: true)
        scratch.append(d)
        return d.appendingPathComponent("PolaClip", isDirectory: true)
    }

    private func prefs() -> UserDefaults {
        let name = "polaclip.pinboard.tests.\(UUID().uuidString)"
        suites.append(name)
        return UserDefaults(suiteName: name)!
    }

    private func cleanup() {
        for d in scratch { try? FileManager.default.removeItem(at: d) }
        for name in suites { UserDefaults().removePersistentDomain(forName: name) }
    }

    private func store(_ vault: PinboardVault?, _ p: UserDefaults, build: String = "5") -> PinboardStore {
        PinboardStore(vault: vault, prefs: p, currentBuild: build, clock: { [unowned self] in self.now })
    }

    private func bytes(_ url: URL) -> Data? { try? Data(contentsOf: url) }

    /// Writes an arbitrary JSON payload as a correctly sealed vault file (to forge "future" / malformed content).
    private func forgeVault(_ vault: PinboardVault, json: String, key: Data) {
        let box = try! AES.GCM.seal(Data(json.utf8), using: SymmetricKey(data: key), authenticating: PinboardVault.magic)
        try? FileManager.default.createDirectory(at: vault.directory, withIntermediateDirectories: true)
        try! (PinboardVault.magic + box.combined!).write(to: vault.dataURL)
    }

    private func lockCode(_ st: PinboardStore) -> String { st.lockReason?.code ?? "unlocked" }

    private static let secretValue = "sk-abcdEFGH1234567890abcd"

    // MARK: Model v2

    private func model() {
        let dec = JSONDecoder()
        // Records written by an older / leaner build: every field but `id` is optional.
        let lean = #"{"groups":[{"id":"common"}],"items":[{"id":"a1","text":"hello"},{"id":"k1","gid":"secret","text":"x"}]}"#
        let snap = try? dec.decode(PinboardSnapshot.self, from: Data(lean.utf8))
        s.check(snap != nil, "snapshot with missing fields decodes (decodeIfPresent)")
        s.eq(snap?.v ?? -1, 2, "missing v defaults to 2")
        s.eq(snap?.items.first?.gid ?? "", PinboardIDs.common, "missing gid defaults to common")
        s.check(snap?.items.first?.secret == false && snap?.items.last?.secret == true, "missing secret flag: false, but true under 密钥 (fail closed)")
        s.check(snap?.items.first?.rev == 0 && snap?.items.first?.del == false && snap?.items.first?.src == nil, "missing rev / del / src default safely")
        // Unknown fields from a newer build are tolerated.
        let extra = #"{"v":2,"groups":[],"items":[{"id":"a1","text":"t","future":{"x":1},"gid":"common"}],"sync":{"k":true}}"#
        s.check((try? dec.decode(PinboardSnapshot.self, from: Data(extra.utf8)))?.items.count == 1, "unknown fields are ignored")
        // A record without an id must fail the whole decode (never silently dropped).
        s.check((try? dec.decode(PinboardSnapshot.self, from: Data(#"{"items":[{"text":"orphan"}]}"#.utf8))) == nil, "record without id fails the decode")

        // A tombstone decodes to the same canonical record whatever else it carried.
        let fat = #"{"id":"i1","rev":6,"by":"dev","del":true,"gid":"secret","title":"leftover","text":"leftover","secret":true}"#
        s.check((try? dec.decode(PinItem.self, from: Data(fat.utf8))) == PinItem(id: "i1", rev: 6, by: "dev", del: true, gid: "", title: "", text: "", secret: false, cat: 0, ord: 0),
                "a tombstone drops any leftover title / text on decode")
        // A tombstone keeps nothing but id / rev / by / del.
        let item = PinItem(id: "i1", rev: 5, by: "dev", gid: "secret", title: "GitHub PAT", text: Self.secretValue, secret: true, src: "Mac", cat: 1, ord: 2)
        let tomb = try! JSONEncoder().encode(item.tombstone(rev: 6, by: "dev"))
        let keys = (try! JSONSerialization.jsonObject(with: tomb) as! [String: Any]).keys.sorted()
        s.eq(keys, ["by", "del", "id", "rev"], "item tombstone encodes only id/rev/by/del")
        let gt = try! JSONEncoder().encode(PinGroup(id: "g", rev: 1, by: "d", name: "工作", color: "#3D8FFF", ord: 3).tombstone(rev: 2, by: "d"))
        s.eq((try! JSONSerialization.jsonObject(with: gt) as! [String: Any]).keys.sorted(), ["by", "del", "id", "rev"], "group tombstone encodes only id/rev/by/del")
        let live = try! JSONSerialization.jsonObject(with: JSONEncoder().encode(item)) as! [String: Any]
        s.eq(live.keys.sorted(), ["by", "cat", "del", "gid", "id", "ord", "rev", "secret", "src", "text", "title"], "item record fields")
        s.check((try? dec.decode(PinItem.self, from: JSONEncoder().encode(item))) == item, "item round-trips")

        // (rev, by) last-writer-wins.
        s.check(PinLWW.wins(rev: 2, by: "a", overRev: 1, by: "z") && !PinLWW.wins(rev: 1, by: "z", overRev: 2, by: "a"), "LWW: higher rev wins")
        s.check(PinLWW.wins(rev: 1, by: "b", overRev: 1, by: "a") && !PinLWW.wins(rev: 1, by: "a", overRev: 1, by: "a"), "LWW: equal rev → by breaks the tie")
        s.eq(PinLWW.nextRev(now: Date(timeIntervalSince1970: 10), after: 99_999_999), 100_000_000, "nextRev beats the old rev with a slow clock")
        s.eq(PinCodec.fromB64u(PinCodec.b64u(Data([0xfb, 0xff, 0x01]))), Data([0xfb, 0xff, 0x01]), "b64u round-trips")
    }

    // MARK: Vault v2 — lock on error, never overwrite

    private func vaultLockOnError() {
        let ks = MemoryKeyStore()
        let vault = PinboardVault(directory: tempDir(), keyStore: ks)
        let p = prefs()
        let first = store(vault, p)
        s.check(!first.isLocked && first.isEmpty && !vault.exists, "fresh vault: unlocked, empty, nothing on disk")
        s.eq(first.groups.map(\.id), ["common", "secret"], "built-in groups 常用 / 密钥")
        s.eq(first.groups.map(\.name), ["常用", "密钥"], "built-in group names")
        s.check(first.pin(text: "hello pinboard", title: "", gid: PinboardIDs.common).item != nil, "pin into 常用")
        s.check(first.pin(text: Self.secretValue, title: "GitHub PAT", gid: PinboardIDs.secret, source: "MacBook Pro").item != nil, "pin into 密钥")
        s.check(vault.exists && ks.key?.count == 32 && ks.creates == 1, "first save creates the file and one 256-bit key")

        let original = bytes(vault.dataURL)!
        s.check(original.prefix(4) == Data("PCV2".utf8), "vault file starts with PCV2")
        s.check(original.range(of: Data("hello pinboard".utf8)) == nil && original.range(of: Data(Self.secretValue.utf8)) == nil
                && original.range(of: Data("GitHub PAT".utf8)) == nil, "no plaintext (text, secret or 备注名) on disk")
        s.check((try? vault.dataURL.resourceValues(forKeys: [.isExcludedFromBackupKey]))?.isExcludedFromBackup == true, "vault file isExcludedFromBackup")
        s.check((try? vault.directory.resourceValues(forKeys: [.isExcludedFromBackupKey]))?.isExcludedFromBackup == true, "vault folder isExcludedFromBackup")
        s.eq(vault.dataURL.lastPathComponent, "pinboard2.enc", "vault file name")
        s.check(PinboardVault.defaultDirectory.path.hasSuffix("Application Support/PolaClip"), "default folder is Application Support/PolaClip")
        s.check(!PinboardVault.defaultDirectory.path.contains("Group") && !PinboardVault.defaultDirectory.path.contains("group."), "default folder is not an App Group container")

        let goodKey = ks.key!
        let probe = PinboardSnapshot(items: [PinItem(id: "x", rev: 1, by: "t", gid: "common", title: "x", text: "overwrite", secret: false, cat: 1, ord: 1)])

        /// A store opened on an unreadable vault must lock, refuse every mutation and leave the file byte-identical.
        func expectLocked(_ code: String, _ label: String, file: Data) {
            let creates = ks.creates
            let st = store(vault, p)
            s.check(st.isLocked && lockCode(st) == code, "\(label): isLocked + lockReason \(code) (got \(lockCode(st)))")
            s.check(st.items.isEmpty && st.exportSnapshot() == nil, "\(label): nothing shown, nothing exportable")
            s.eq(st.pin(text: "new", title: "t", gid: PinboardIDs.common), .locked, "\(label): pin refused")
            s.check(st.addGroup(name: "工作", color: PinPalette.cobalt) == nil && !st.remove("x") && !st.deleteGroup("x"), "\(label): group / remove refused")
            s.eq(st.rename("x", title: "t"), .locked, "\(label): rename refused")
            s.eq(st.move("x", to: PinboardIDs.secret), .locked, "\(label): move refused")
            var refused = false
            do { try vault.save(probe, now: now) } catch { refused = true }
            s.check(refused, "\(label): PinboardVault.save itself refuses")
            s.check(bytes(vault.dataURL) == file, "\(label): vault file is byte-identical (never overwritten)")
            s.eq(ks.creates, creates, "\(label): no key minted")
        }

        // (a) the key is gone
        ks.key = nil
        expectLocked("keyUnavailable", "key missing", file: original)
        s.check(ks.key == nil, "key missing: no replacement key written")

        // (b) the Keychain errors out (e.g. before first unlock)
        ks.key = goodKey
        ks.unavailableStatus = -25308
        expectLocked("keyUnavailable", "Keychain unavailable", file: original)
        ks.unavailableStatus = nil

        // (c) a different key
        let wrongKey = Data((0..<32).map { UInt8($0) })
        ks.key = wrongKey
        expectLocked("keyMismatch", "wrong key", file: original)
        s.check(ks.key == wrongKey, "wrong key: the Keychain entry is not replaced")
        ks.key = Data([1, 2, 3])
        expectLocked("keyMismatch", "malformed key", file: original)

        // (d) the ciphertext was altered
        ks.key = goodKey
        var flipped = original
        flipped[flipped.count - 1] ^= 0x01
        try! flipped.write(to: vault.dataURL)
        expectLocked("keyMismatch", "tampered ciphertext", file: flipped)

        // (e) corrupt: truncated / no header
        let truncated = Data(original.prefix(10))
        try! truncated.write(to: vault.dataURL)
        expectLocked("corrupt", "truncated file", file: truncated)
        let garbage = Data("not a vault at all, just some bytes".utf8)
        try! garbage.write(to: vault.dataURL)
        expectLocked("corrupt", "bad header", file: garbage)

        // (f) decrypts, but the contents do not decode (a record without an id) → corrupt, not "drop it and save"
        forgeVault(vault, json: #"{"v":2,"groups":[],"items":[{"text":"no id"}]}"#, key: goodKey)
        expectLocked("corrupt", "undecodable record", file: bytes(vault.dataURL)!)

        // (g) written by a newer PolaClip
        forgeVault(vault, json: #"{"v":3,"groups":[],"items":[],"extra":true}"#, key: goodKey)
        let future = bytes(vault.dataURL)!
        expectLocked("unsupportedVersion", "newer vault version", file: future)
        s.eq(store(vault, p).lockReason, .unsupportedVersion(3), "newer vault reports its version")

        // (h) retry once the real vault + key are back: everything is still there
        try! original.write(to: vault.dataURL)
        ks.key = nil
        let recovering = store(vault, p)
        s.check(recovering.isLocked, "locked before the key returns")
        ks.key = goodKey
        recovering.retry()
        s.check(!recovering.isLocked && recovering.lockReason == nil && recovering.items.count == 2, "retry unlocks with all entries intact")
        s.check(recovering.items.first { $0.gid == "secret" }?.text == Self.secretValue, "secret value survived the locked period")

        // (i) 「新建空库（旧库改名保留）」: the unreadable file is renamed, never deleted, and the key is kept
        ks.key = wrongKey
        let stuck = store(vault, p)
        s.check(stuck.isLocked, "locked again with the wrong key")
        s.check(stuck.startFresh() == nil && !stuck.isLocked && stuck.isEmpty, "startFresh unlocks an empty vault")
        let aside = vault.vaultFiles().filter { $0.contains(".unreadable-") }
        s.eq(aside.count, 1, "the unreadable vault was set aside")
        s.check(aside.first.flatMap { bytes(vault.directory.appendingPathComponent($0)) } == original, "set-aside copy is byte-identical to the old vault")
        s.check(ks.key == wrongKey, "startFresh keeps the existing key (it may still open backups)")
        s.check(stuck.pin(text: "after fresh", title: "", gid: PinboardIDs.common).item != nil, "the new vault accepts entries")

        // (i2) no vault yet and the Keychain cannot be used at all: locked up front, nothing accepted, nothing written
        let ks0 = MemoryKeyStore()
        ks0.unavailableStatus = -34018
        let v0 = PinboardVault(directory: tempDir(), keyStore: ks0)
        let st0 = store(v0, prefs())
        s.check(st0.isLocked && lockCode(st0) == "keyUnavailable", "no vault + unusable Keychain → locked at launch")
        s.check(st0.pin(text: "would be lost", title: "", gid: PinboardIDs.common) == .locked && v0.vaultFiles().isEmpty && ks0.creates == 0,
                "…no entry is held in memory only, no file and no key are created")
        ks0.unavailableStatus = nil
        st0.retry()
        s.check(!st0.isLocked && st0.pin(text: "now it saves", title: "", gid: PinboardIDs.common).item != nil && v0.exists, "retry once the Keychain works")

        // (j) transient save failure: state is not committed and the vault is not locked
        let ks2 = MemoryKeyStore()
        let v2 = PinboardVault(directory: tempDir(), keyStore: ks2)
        let st2 = store(v2, prefs())
        _ = st2.pin(text: "one", title: "", gid: PinboardIDs.common)
        try? FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: v2.directory.path)
        let failed = st2.pin(text: "two", title: "", gid: PinboardIDs.common)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: v2.directory.path)
        s.check(failed.item == nil && !st2.isLocked && st2.items.map(\.text) == ["one"] && st2.lastError != nil,
                "failed save: entry not shown, vault not locked, error surfaced")
        s.check(st2.pin(text: "two", title: "", gid: PinboardIDs.common).item != nil && store(v2, prefs()).items.count == 2, "next save succeeds and persists")
    }

    // MARK: Rolling backups .bak1..3

    private func rollingBackups() {
        let ks = MemoryKeyStore()
        let vault = PinboardVault(directory: tempDir(), keyStore: ks)
        let p = prefs()
        let st = store(vault, p)
        func pin(_ t: String) { _ = st.pin(text: t, title: "", gid: PinboardIDs.common) }
        func counts() -> [Int?] { vault.backups().map(\.itemCount) }
        func nextDay() { now = now.addingTimeInterval(86_400) }

        pin("A")
        s.eq(vault.backupCount, 0, "first save: nothing to back up yet")
        pin("B")
        s.eq(counts(), [1], "first change of the day copies the previous state to .bak1")
        pin("C")
        s.eq(counts(), [1], "at most one rotation per day")
        nextDay(); pin("D")
        s.eq(counts(), [3, 1], "day 2: .bak1 → .bak2, pre-save state → .bak1")
        nextDay(); pin("E")
        s.eq(counts(), [4, 3, 1], "day 3: three rolling copies")
        nextDay(); pin("F")
        s.eq(counts(), [5, 4, 3], "day 4: the oldest copy rolls off, never more than 3")
        s.eq(vault.vaultFiles(), ["pinboard2.enc", "pinboard2.enc.bak1", "pinboard2.enc.bak2", "pinboard2.enc.bak3"], "only the vault + .bak1..3 on disk")
        s.check((1...3).allSatisfy { (try? vault.backupURL($0).resourceValues(forKeys: [.isExcludedFromBackupKey]))?.isExcludedFromBackup == true },
                "backups are isExcludedFromBackup too")
        s.check((1...3).allSatisfy { bytes(vault.backupURL($0))?.prefix(4) == Data("PCV2".utf8) }, "backups are sealed vault files")

        // Restore: the current vault is renamed aside, the backup becomes the vault.
        let before = bytes(vault.dataURL)!
        s.check(st.restoreBackup(2) == nil && st.items.count == 4 && !st.isLocked, "restore .bak2 brings back its 4 entries")
        let replaced = vault.vaultFiles().filter { $0.contains(".replaced-") }
        s.check(replaced.count == 1 && replaced.first.flatMap { bytes(vault.directory.appendingPathComponent($0)) } == before,
                "the replaced vault is kept byte-identical next to it")
        s.check(st.restoreBackup(9) != nil, "restoring a missing slot fails cleanly")

        // Main file gone but backups remain → lock (mainMissing), then restore from backup.
        try! FileManager.default.removeItem(at: vault.dataURL)
        let lost = store(vault, p)
        s.check(lost.isLocked && lockCode(lost) == "mainMissing", "missing vault + backups → locked, not an empty pinboard")
        s.eq(lost.pin(text: "x", title: "", gid: PinboardIDs.common), .locked, "mainMissing: pin refused")
        s.check(lost.restoreBackup(1) == nil && !lost.isLocked && lost.items.count == 5, "restore .bak1 recovers 5 entries")

        // A backup the current key cannot open is reported as such and cannot be restored.
        let good = ks.key
        let live = bytes(vault.dataURL)!
        ks.key = Data(repeating: 7, count: 32)
        s.check(vault.backups().allSatisfy { $0.itemCount == nil }, "backups unreadable with another key report no count")
        let wrong = store(vault, p)
        s.check(wrong.isLocked && wrong.restoreBackup(1) != nil && wrong.isLocked, "restore with the wrong key fails and stays locked")
        s.check(bytes(vault.dataURL) == live, "failed restore leaves the vault untouched")
        ks.key = good

        // Force rotation (used before an import).
        let slots = vault.backups().map(\.itemCount)
        s.check(vault.rotateBackups(now: now) && vault.backups().first?.itemCount == 5 && vault.backups().count == 3, "forced rotation (was \(slots))")
    }

    // MARK: .pcvault export / import

    private func pcvault() {
        // PBKDF2-HMAC-SHA256 known answers.
        func kdf(_ c: Int) -> String { PinboardBackup.pbkdf2(passphrase: "password", salt: Data("salt".utf8), iterations: c).map(V3.hex) ?? "nil" }
        s.eq(kdf(1), "120fb6cffcf8b32c43e7225256c4f837a86548c92ccc35480805987cb70be17b", "PBKDF2-HMAC-SHA256 c=1")
        s.eq(kdf(2), "ae4d0c95af6b46d32d0adff928f06dd02a303f8ef3c251dfd6e2d85a95474c43", "PBKDF2-HMAC-SHA256 c=2")
        s.eq(kdf(4096), "c5e478d59288c841aa530db6845c4c8d962893a001ce4e11a4963873aa98134a", "PBKDF2-HMAC-SHA256 c=4096")
        s.eq(PinboardBackup.iterations, 600_000, "export uses 600,000 iterations")

        let ksA = MemoryKeyStore()
        let a = store(PinboardVault(directory: tempDir(), keyStore: ksA), prefs())
        let work = a.addGroup(name: "工作", color: "#2BB673")
        _ = a.pin(text: "plain note", title: "Note", gid: PinboardIDs.common, source: "Mac")
        _ = a.pin(text: "ssh deploy@host", title: "Deploy", gid: work?.id ?? "", source: nil)
        _ = a.pin(text: Self.secretValue, title: "GitHub PAT", gid: PinboardIDs.secret, source: "MacBook Pro")
        let doomed = a.pin(text: "to be deleted", title: "", gid: PinboardIDs.common).item
        s.check(a.remove(doomed?.id ?? ""), "remove leaves a tombstone")
        let snap = a.exportSnapshot()!
        s.check(snap.liveItems.count == 3 && snap.tombstoneCount == 1 && snap.liveGroups.count == 3, "export snapshot: 3 items, 3 groups, 1 tombstone")

        let passphrase = "correct horse 电池"
        let sealed = try! PinboardBackup.seal(snap, passphrase: passphrase, now: now)
        let c = try! JSONDecoder().decode(PinboardBackup.Container.self, from: sealed)
        s.check(c.fmt == "polaclip-pcvault" && c.v == 1 && c.kdf == "PBKDF2-HMAC-SHA256" && c.cipher == "AES-256-GCM" && c.iter == 600_000,
                ".pcvault header: fmt / v / kdf / cipher / iter=600000")
        s.check(PinCodec.fromB64u(c.salt)?.count == 16 && PinCodec.fromB64u(c.nonce)?.count == 12, ".pcvault: 16-byte salt, 12-byte nonce")
        let text = String(decoding: sealed, as: UTF8.self)
        s.check(!text.contains(Self.secretValue) && !text.contains("GitHub PAT") && !text.contains("plain note"), ".pcvault holds no plaintext")
        s.check((try? PinboardBackup.seal(snap, passphrase: passphrase, now: now)) != sealed, "each export uses a fresh salt + nonce")

        s.check((try? PinboardBackup.open(sealed, passphrase: passphrase)) == snap, ".pcvault round-trip returns the identical snapshot")
        func failure(_ data: Data, _ pw: String) -> PinboardBackupError? {
            do { _ = try PinboardBackup.open(data, passphrase: pw); return nil } catch { return error as? PinboardBackupError }
        }
        s.eq(failure(sealed, "wrong passphrase"), .wrongPassphraseOrDamaged, "wrong passphrase rejected")
        s.eq(failure(sealed, ""), .wrongPassphraseOrDamaged, "empty passphrase rejected")
        var tampered = c
        var ct = PinCodec.fromB64u(c.ct)!
        ct[0] ^= 0x80
        tampered.ct = PinCodec.b64u(ct)
        s.eq(failure(try! JSONEncoder().encode(tampered), passphrase), .wrongPassphraseOrDamaged, "tampered ciphertext rejected")
        var weak = c
        weak.iter = 1000
        s.eq(failure(try! JSONEncoder().encode(weak), passphrase), .unsupported("iter 1000"), "downgraded iteration count rejected")
        var other = c
        other.kdf = "scrypt"
        s.eq(failure(try! JSONEncoder().encode(other), passphrase), .unsupported("scrypt"), "unknown kdf rejected")
        s.eq(failure(Data("{}".utf8), passphrase), .notABackup, "not a backup: empty object")
        s.eq(failure(Data("hello".utf8), passphrase), .notABackup, "not a backup: plain text")
        var weakRefused = false
        do { _ = try PinboardBackup.seal(snap, passphrase: "short") } catch { weakRefused = (error as? PinboardBackupError) == .weakPassphrase }
        s.check(weakRefused, "passphrase shorter than 8 characters is refused on export")
        s.check(PinboardBackup.suggestedFileName(now: now).hasSuffix(".pcvault"), "export file name ends in .pcvault")

        // Known-answer vector: fixed passphrase / salt / nonce → fixed bytes (the cross-platform contract).
        let katSnap = PinboardSnapshot(groups: [], items: [PinItem(id: "11111111-2222-3333-4444-555555555555", rev: 1_764_150_000_123, by: "dev-a", gid: "secret",
                                                                    title: "GitHub PAT", text: "ghp_exampleExampleExample0000000000", secret: true, src: "Safari",
                                                                    cat: 1_764_150_000, ord: 1_764_150_000_123)])
        let kat = try! PinboardBackup.seal(katSnap, passphrase: "polaclip-vector-1", now: Date(timeIntervalSince1970: 1_764_150_000),
                                           salt: Data((0..<16).map { UInt8($0) }), nonce: Data((0..<12).map { UInt8(0xA0 + $0) }))
        s.eq(String(decoding: kat, as: UTF8.self), Self.pcvaultVector, ".pcvault known-answer vector (seal)")
        s.check((try? PinboardBackup.open(Data(Self.pcvaultVector.utf8), passphrase: "polaclip-vector-1")) == katSnap, ".pcvault known-answer vector (open)")

        // Import into another phone (different vault key).
        let ksB = MemoryKeyStore()
        let vaultB = PinboardVault(directory: tempDir(), keyStore: ksB)
        let pB = prefs()
        let b = store(vaultB, pB)
        let localOnly = b.pin(text: "local only", title: "", gid: PinboardIDs.common).item
        let imported = try! b.applyImport(PinboardBackup.open(sealed, passphrase: passphrase)).get()
        s.check(imported.added == 3 && imported.updated == 0 && imported.groupsAdded == 1, "import adds 3 entries and the custom group (\(imported))")
        s.check(b.items.count == 4 && b.item(localOnly?.id ?? "") != nil, "import never deletes local entries")
        let sec = b.items.first { $0.text == Self.secretValue }
        s.check(sec?.gid == "secret" && sec?.secret == true && sec?.title == "GitHub PAT" && sec?.src == "MacBook Pro", "imported secret keeps group, flag, 备注名 and source")
        s.check(b.groups.contains { $0.name == "工作" && $0.color == "#2BB673" } && b.items.contains { $0.text == "ssh deploy@host" && $0.gid == work?.id },
                "imported custom group + its entry")
        s.check(!b.items.contains { $0.text == "to be deleted" }, "a tombstoned entry is not resurrected")
        let again = try! b.applyImport(snap).get()
        s.check(again.added == 0 && again.updated == 0 && again.unchanged == 3 && b.items.count == 4, "re-import is idempotent")
        s.check(store(vaultB, pB).items.count == 4, "imported entries are persisted")
        s.check(vaultB.backupCount >= 1, "import snapshots the pre-import state into .bak1 first")

        // The backup's tombstones never delete, and a local delete is overridden by an explicit import.
        let ksC = MemoryKeyStore()
        let cStore = store(PinboardVault(directory: tempDir(), keyStore: ksC), prefs())
        _ = try! cStore.applyImport(snap).get()
        let note = cStore.items.first { $0.text == "plain note" }!
        s.check(cStore.remove(note.id) && cStore.items.count == 2, "delete an imported entry locally")
        let back = try! cStore.applyImport(snap).get()
        s.check(back.added == 1 && cStore.items.contains { $0.text == "plain note" }, "importing again brings the deleted entry back")
        s.check((cStore.item(note.id)?.rev ?? 0) > note.rev, "the restored entry gets a newer rev than its tombstone")
        var withTomb = PinboardSnapshot()
        withTomb.items = [cStore.items[0].tombstone(rev: Int64.max - 1, by: "zzz")]
        let n = cStore.items.count
        _ = try! cStore.applyImport(withTomb).get()
        s.eq(cStore.items.count, n, "a tombstone inside a backup deletes nothing")

        // Newer wins on the same id; the remark guard also holds for imported secrets.
        var edited = snap
        let idx = edited.items.firstIndex { $0.text == "plain note" }!
        edited.items[idx].title = "Renamed elsewhere"
        edited.items[idx].rev += 10
        let leakID = "99999999-0000-0000-0000-000000000000"
        edited.items.append(PinItem(id: leakID, rev: 5, by: "x", gid: "secret", title: "ghp_leak12345678", text: "ghp_leak12345678", secret: true, cat: 1, ord: 1))
        let merged = try! b.applyImport(edited).get()
        s.check(merged.updated == 1 && b.items.contains { $0.title == "Renamed elsewhere" }, "newer (rev, by) replaces the local record")
        s.check(b.item(leakID).map { !$0.title.contains("ghp_") && $0.secret } == true, "imported secret whose title is the secret gets a safe 备注名")

        // Recovery: importing into a LOCKED vault sets the unreadable file aside and unlocks.
        let before = bytes(vaultB.dataURL)!
        ksB.key = nil
        let lockedB = store(vaultB, pB)
        s.check(lockedB.isLocked && lockCode(lockedB) == "keyUnavailable", "phone B lost its key → locked")
        let recovered = try? lockedB.applyImport(snap).get()
        s.check(recovered?.added == 3 && !lockedB.isLocked && lockedB.items.count == 3, "import recovers a locked vault")
        let aside = vaultB.vaultFiles().filter { $0.contains(".unreadable-") }
        s.check(aside.count == 1 && aside.first.flatMap { bytes(vaultB.directory.appendingPathComponent($0)) } == before, "the unreadable vault is kept byte-identical")
        s.check(ksB.key?.count == 32 && store(vaultB, pB).items.count == 3, "a new key was created only for the new vault, and it persists")

        // A store whose memory-only twin has no vault still exports / imports.
        let mem = store(nil, prefs())
        s.check((try? mem.applyImport(snap).get())?.added == 3 && mem.exportSnapshot()?.liveItems.count == 3, "memory-only store imports / exports")
    }

    /// `.pcvault` v1 known-answer vector — passphrase "polaclip-vector-1", salt 00..0f, nonce a0..ab, AAD
    /// "polaclip-pcvault-v1". Cross-checked with an independent implementation (Node `crypto`: pbkdf2Sync +
    /// aes-256-gcm), which decrypts it to the snapshot JSON asserted above. Other platforms can reuse it as is.
    static let pcvaultVector = #"{"app":"ios","cipher":"AES-256-GCM","created":1764150000,"ct":"TYyrXPRAiJ1-tdZDdm8aLhrBW0hEXOj674BMo4-2yGVVqms4WFsMaFiARpej7RFcb9TumpdVksZeH49og2GF7JbgxKu7ZkhyH0wnCCFSgBU4A3wJgJ5_Bbl3bBKna7BmpytQwp0XcbU-IN3cTM9FYclZkbaD6Xdb-Q8h65pz9_k244DEtc1Ix38yQgRyxsk-OLJG1EEnrVvbh69HkUttEBMSxKZCDq66ZD4gaRQEiQUa1rs7xEcAz0CUYgm_qZmPOyEWwJcBfECpuTcfDaGJNP1rtRlrO3ZFEMXBCXWSsOHLemY9Jse1KqfSXnkE7qJXajrd0AnMDuH5ogixwVBWTif9jy3OCvzKp3DtjvioiADJ6pKrb80C8Os0zA","fmt":"polaclip-pcvault","iter":600000,"kdf":"PBKDF2-HMAC-SHA256","nonce":"oKGio6Slpqeoqaqr","salt":"AAECAwQFBgcICQoLDA0ODw","v":1}"#

    // MARK: Secret remark (备注名) guard

    private func remarkGuard() {
        let secret = Self.secretValue
        s.eq(PinboardRemark.validate("GitHub PAT", secret: secret), .ok("GitHub PAT"), "ordinary remark accepted")
        s.eq(PinboardRemark.validate("  生产环境 API Key  \n第二行", secret: secret), .ok("生产环境 API Key"), "remark is trimmed to its first line")
        s.eq(PinboardRemark.validate("   ", secret: secret), .empty, "empty remark rejected")
        s.eq(PinboardRemark.validate(secret, secret: secret), .leaksSecret, "remark equal to the secret rejected")
        s.eq(PinboardRemark.validate(secret.uppercased(), secret: secret), .leaksSecret, "…case-insensitively")
        s.eq(PinboardRemark.validate("my key \(secret) prod", secret: secret), .leaksSecret, "remark containing the secret rejected")
        s.eq(PinboardRemark.validate("sk-abcdEFGH12", secret: secret), .leaksSecret, "remark that is a fragment of the key rejected")
        s.eq(PinboardRemark.validate("root hunter2!x", secret: "password: hunter2!x"), .leaksSecret, "remark containing the password token rejected")
        s.eq(PinboardRemark.validate("password", secret: "password: hunter2!x"), .ok("password"), "a generic label that is not key-like is fine")
        s.eq(PinboardRemark.validate("token", secret: "token=abcd1234efgh"), .ok("token"), "「token」 as a label is fine")
        s.check(PinboardRemark.validate(String(repeating: "备", count: 80), secret: secret) == .ok(String(repeating: "备", count: 40)), "remark capped at 40 characters")
        s.check(PinboardRemark.Verdict.leaksSecret.message?.contains("明文显示") == true && PinboardRemark.warning.contains("备注名会明文显示"), "warning copy: 备注名会明文显示")

        // Suggestions carry nothing of the secret and are auto-numbered.
        let sug = PinboardRemark.suggestedSecretTitle(source: "MacBook Pro", existingTitles: [])
        s.eq(sug, "MacBook Pro 密钥 1", "suggested 备注名 from the source device")
        s.eq(PinboardRemark.suggestedSecretTitle(source: "MacBook Pro", existingTitles: [sug, "MacBook Pro 密钥 2"]), "MacBook Pro 密钥 3", "suggested 备注名 is auto-numbered")
        s.eq(PinboardRemark.suggestedSecretTitle(source: nil, existingTitles: []), "密钥 1", "suggested 备注名 without a source")
        s.check(!PinboardRemark.leaks(title: sug, secret: secret), "the suggestion never leaks the secret")
        s.eq(PinboardRemark.suggestedTitle(text: "https://www.example.com/a/b?c=1", source: nil), "example.com", "link → host as title")
        s.eq(PinboardRemark.suggestedTitle(text: "first line\nsecond", source: nil), "first line", "text → first line as title")

        // The store enforces the guard too (not just the UI).
        let st = store(nil, prefs())
        s.eq(st.pin(text: secret, title: secret, gid: PinboardIDs.secret).item, nil, "store refuses a 备注名 equal to the secret")
        s.check(st.pin(text: secret, title: "x \(secret)", gid: PinboardIDs.secret).errorMessage?.contains("备注名") == true, "store refuses a 备注名 containing the secret")
        s.check(st.items.isEmpty, "nothing was saved by the refused pins")
        // A detected secret outside 密钥 is still a secret and still guarded.
        s.check(st.pin(text: secret, title: secret, gid: PinboardIDs.common).item == nil, "detected secret in 常用: leaking 备注名 refused")
        let auto = st.pin(text: secret, title: "", gid: PinboardIDs.secret, source: "Mac").item
        s.check(auto?.title == "Mac 密钥 1" && auto?.secret == true, "empty 备注名 → safe numbered default")
        s.eq(st.rename(auto?.id ?? "", title: secret).item, nil, "rename to the secret refused")
        s.check(st.rename(auto?.id ?? "", title: "Prod token").item?.title == "Prod token", "rename to a clean 备注名 accepted")
        s.check(st.rename(auto?.id ?? "", title: "Key 9f8e7d6c5b4a").item != nil, "a 备注名 unrelated to the current value is accepted")
        s.check(st.replaceText(auto?.id ?? "", text: "9f8e7d6c5b4a0011223344").errorMessage != nil, "replacing the value with one the 备注名 exposes is refused")
        s.check(st.replaceText(auto?.id ?? "", text: "new-value-0123456789abcdef").item?.text == "new-value-0123456789abcdef", "替换密钥值 accepted")
    }

    // MARK: Retention policy

    private func retention() {
        typealias P = PinboardRetentionPolicy
        s.eq(P.default, .keep, "default retention is 保留")
        s.eq(P.allCases.map(\.title), ["保留（默认）", "每次启动清空", "版本升级后清空（高敏模式）"], "retention option titles")
        s.check(!PinboardRetention.shouldEraseAtLaunch(policy: .keep, lastBuild: "5", currentBuild: "6"), "keep: never erases, even across builds")
        s.check(PinboardRetention.shouldEraseAtLaunch(policy: .clearOnLaunch, lastBuild: "5", currentBuild: "5"), "clearOnLaunch: erases on every launch")
        s.check(PinboardRetention.shouldEraseAtLaunch(policy: .clearOnLaunch, lastBuild: nil, currentBuild: "5"), "clearOnLaunch: erases on first launch too")
        s.check(!PinboardRetention.shouldEraseAtLaunch(policy: .clearOnUpgrade, lastBuild: "5", currentBuild: "5"), "clearOnUpgrade: same build keeps")
        s.check(PinboardRetention.shouldEraseAtLaunch(policy: .clearOnUpgrade, lastBuild: "5", currentBuild: "6"), "clearOnUpgrade: build change erases")
        s.check(!PinboardRetention.shouldEraseAtLaunch(policy: .clearOnUpgrade, lastBuild: nil, currentBuild: "6"), "clearOnUpgrade: unknown last build keeps")

        // keep: relaunch + upgrade keep everything.
        let ks = MemoryKeyStore()
        let vault = PinboardVault(directory: tempDir(), keyStore: ks)
        let p = prefs()
        func seed(_ st: PinboardStore) {
            _ = st.pin(text: "note", title: "", gid: PinboardIDs.common)
            _ = st.pin(text: Self.secretValue, title: "PAT", gid: PinboardIDs.secret)
        }
        seed(store(vault, p, build: "5"))
        s.check(store(vault, p, build: "5").items.count == 2 && store(vault, p, build: "6").items.count == 2, "keep: survives relaunch and upgrade")
        s.eq(store(vault, p, build: "6").launchNotice, nil, "keep: no erase notice")

        // clearOnUpgrade
        let up = store(vault, p, build: "6")
        up.retentionPolicy = .clearOnUpgrade
        s.eq(store(vault, p, build: "6").retentionPolicy, .clearOnUpgrade, "policy is persisted")
        s.eq(store(vault, p, build: "6").items.count, 2, "clearOnUpgrade: same build keeps")
        now = now.addingTimeInterval(86_400)
        _ = store(vault, p, build: "6").pin(text: "third", title: "", gid: PinboardIDs.common)   // makes a .bak1
        s.check(vault.backupCount >= 1, "rolling backups exist before the upgrade")
        let upgraded = store(vault, p, build: "7")
        s.check(upgraded.items.isEmpty && !upgraded.isLocked && upgraded.launchNotice != nil, "clearOnUpgrade: build change erases before load")
        s.check(vault.vaultFiles().isEmpty && ks.key == nil && ks.destroys == 1, "clearOnUpgrade: vault, backups and key are gone")
        seed(upgraded)
        s.eq(store(vault, p, build: "7").items.count, 2, "clearOnUpgrade: next launch of the same build keeps")

        // clearOnLaunch
        store(vault, p, build: "7").retentionPolicy = .clearOnLaunch
        let cleared = store(vault, p, build: "7")
        s.check(cleared.items.isEmpty && vault.vaultFiles().isEmpty && ks.key == nil && cleared.launchNotice?.contains("每次启动清空") == true,
                "clearOnLaunch: every launch starts empty")
        seed(cleared)
        s.eq(cleared.items.count, 2, "clearOnLaunch: usable within the session")
        s.check(store(vault, p, build: "7").items.isEmpty, "clearOnLaunch: gone again on the next launch")

        // clearOnLaunch also clears a vault it could not have opened (it runs before load).
        seed(store(vault, p, build: "7"))
        ks.key = Data(repeating: 9, count: 32)
        let wiped = store(vault, p, build: "7")
        s.check(!wiped.isLocked && wiped.items.isEmpty && vault.vaultFiles().isEmpty, "clearOnLaunch: an unreadable vault is erased, not left locked")
        wiped.retentionPolicy = .keep

        // 安全擦除本机常驻库
        let ks2 = MemoryKeyStore()
        let v2 = PinboardVault(directory: tempDir(), keyStore: ks2)
        let p2 = prefs()
        let st = store(v2, p2)
        seed(st)
        now = now.addingTimeInterval(86_400)
        _ = st.pin(text: "more", title: "", gid: PinboardIDs.common)
        _ = try? v2.setAside(now: now)
        _ = st.pin(text: "again", title: "", gid: PinboardIDs.common)
        s.check(v2.vaultFiles().count >= 3, "vault + backup + set-aside copy exist before the erase (\(v2.vaultFiles()))")
        s.check(st.secureErase() && st.items.isEmpty && !st.isLocked, "secureErase empties the pinboard")
        s.check(v2.vaultFiles().isEmpty && ks2.key == nil, "secureErase removes vault, backups, set-aside copies and the key")
        s.eq(st.exportSnapshot()?.tombstoneCount, 0, "secureErase leaves no tombstones (it must not delete on other devices)")
        s.check(store(v2, p2).items.isEmpty && st.pin(text: "fresh", title: "", gid: PinboardIDs.common).item != nil && ks2.key?.count == 32,
                "after an erase the pinboard starts over with a new key")

        // The legacy v1 "收藏" hash list is dropped.
        let p3 = prefs()
        p3.set(["h:abc"], forKey: PinboardStore.legacyPinnedKeysKey)
        _ = store(nil, p3)
        s.check(p3.object(forKey: PinboardStore.legacyPinnedKeysKey) == nil, "legacy pinned-hash list is removed")
    }

    // MARK: 5-minute biometric grace

    private func biometricGrace() {
        typealias G = PinboardAuthGate
        let t0 = Date(timeIntervalSince1970: 1_764_150_000)
        s.eq(PinboardAuthMode.default, .grace, "default: 5 分钟内免验证")
        s.eq(PinboardAuthMode.allCases.map(\.title), ["每次验证", "5 分钟内免验证（默认）", "免验证"], "three auth options")
        s.eq(G.graceWindow, 300, "grace window is 5 minutes")

        var g = G(mode: .grace)
        s.eq(g.decision(now: t0, capability: .biometrics), .authenticate, "grace: first copy authenticates")
        g.recordSuccess(now: t0)
        s.eq(g.decision(now: t0.addingTimeInterval(1), capability: .biometrics), .allow, "grace: 1 s later no prompt")
        s.eq(g.decision(now: t0.addingTimeInterval(299), capability: .biometrics), .allow, "grace: 4:59 later no prompt")
        s.eq(g.decision(now: t0.addingTimeInterval(300), capability: .biometrics), .authenticate, "grace: 5:00 later prompts again")
        s.eq(g.decision(now: t0.addingTimeInterval(-10), capability: .biometrics), .authenticate, "grace: a clock set back never extends the window")
        s.eq(g.decision(now: t0.addingTimeInterval(10), capability: .biometrics, fresh: true), .authenticate, "显影 always re-authenticates")
        g.invalidate()
        s.eq(g.decision(now: t0.addingTimeInterval(10), capability: .biometrics), .authenticate, "invalidate drops the window")

        var always = G(mode: .always)
        always.recordSuccess(now: t0)
        s.eq(always.decision(now: t0.addingTimeInterval(1), capability: .biometrics), .authenticate, "每次验证: prompts every time")
        let never = G(mode: .never)
        s.eq(never.decision(now: t0, capability: .biometrics), .allow, "免验证: never prompts")
        s.eq(never.decision(now: t0, capability: .biometrics, fresh: true), .authenticate, "免验证 still authenticates 显影")

        // Fallbacks on devices without biometrics.
        s.eq(G(mode: .grace).decision(now: t0, capability: .passcodeOnly), .authenticate, "no biometrics → passcode prompt")
        s.eq(G(mode: .always).decision(now: t0, capability: .none), .allowUnprotected, "no passcode at all → copy with a notice instead of a dead end")
        s.eq(G(mode: .grace).decision(now: t0, capability: .none, fresh: true), .allowUnprotected, "no passcode: 显影 falls back the same way")
        var p = G(mode: .grace)
        p.recordSuccess(now: t0)
        s.eq(p.decision(now: t0.addingTimeInterval(60), capability: .passcodeOnly), .allow, "grace applies to passcode auth too")
        p.mode = .always
        s.eq(p.decision(now: t0.addingTimeInterval(60), capability: .passcodeOnly), .authenticate, "switching to 每次验证 takes effect immediately")
    }

    // MARK: Copy guard + 传输路径

    private func copyGuardAndRoute() {
        let t0 = Date(timeIntervalSince1970: 1_764_150_000)
        var guardState = PinboardCopyGuard()
        s.check(!guardState.isConcealedEcho(Self.secretValue, now: t0), "nothing copied yet")
        guardState.remember(Self.secretValue, now: t0, ttl: PinboardCopy.concealedTTL)
        s.check(guardState.isConcealedEcho(Self.secretValue, now: t0.addingTimeInterval(59)), "a concealed copy is recognised while it is on the pasteboard")
        s.check(!guardState.isConcealedEcho("something else", now: t0.addingTimeInterval(1)) && !guardState.isConcealedEcho(nil, now: t0), "other pasteboard content is not blocked")
        s.check(!guardState.isConcealedEcho(Self.secretValue, now: t0.addingTimeInterval(60)), "the guard expires with the pasteboard (60 s)")
        guardState.clear()
        s.check(!guardState.isConcealedEcho(Self.secretValue, now: t0), "clear resets the guard")
        s.eq(PinboardCopy.concealedTTL, 60, "copied secrets live 60 s")
        s.eq(PinboardCopy.concealedToast(title: "GitHub PAT"), "已复制「GitHub PAT」· 60 秒后清除", "copy toast")

        typealias R = PolaClipRouteLabel
        s.eq(R.title, "传输路径", "route card title")
        s.eq(R.send(lanReachable: 2, hasRelay: true, relayAvailable: true), "发送：⚡ 局域网直连（2 台可达）· 其余经 ☁️ 加密中继", "send: LAN + relay")
        s.eq(R.receive(hasRelay: true, relayAvailable: true), "接收：☁️ 加密中继（手机不开放监听端口，全程端到端加密）", "receive: relay")
        s.eq(R.send(lanReachable: 0, hasRelay: true, relayAvailable: true), "发送：☁️ 加密中继（暂无局域网可直连设备）", "send: relay only")
        s.check(R.send(lanReachable: 1, hasRelay: true, relayAvailable: false).contains("中继不可用") && R.receive(hasRelay: true, relayAvailable: false).contains("暂不可用"),
                "relay down is stated in both directions")
        s.check(R.send(lanReachable: 0, hasRelay: true, relayAvailable: false).hasPrefix("发送：暂不可达"), "send: nothing reachable")
        s.check(!R.send(lanReachable: 3, hasRelay: false, relayAvailable: false).contains("中继") && !R.receive(hasRelay: false, relayAvailable: false).contains("中继"),
                "LAN-only group never mentions a relay")
        s.check(R.receive(hasRelay: false, relayAvailable: false).contains("手机不开放监听端口"), "receive always states the phone opens no port")
    }

    // MARK: Store rules

    private func storeRules() {
        let st = store(nil, prefs())
        let a = st.pin(text: "alpha", title: "A", gid: PinboardIDs.common).item!
        now = now.addingTimeInterval(1)
        let b = st.pin(text: "beta", title: "B", gid: PinboardIDs.common).item!
        s.eq(st.items.map(\.title), ["B", "A"], "newest first")
        s.check(a.rev > 0 && b.rev > a.rev && !a.by.isEmpty && a.cat > 0 && a.id == a.id.lowercased(), "rev / by / cat / lowercase uuid are stamped")
        now = now.addingTimeInterval(1)
        let again = st.pin(text: "alpha", title: "", gid: PinboardIDs.common).item!
        s.check(again.id == a.id && again.rev > a.rev && st.items.map(\.title) == ["A", "B"] && st.items.count == 2, "re-pinning the same text moves it up instead of duplicating")
        s.check(st.contains(text: "alpha") && !st.contains(text: "gamma") && !st.contains(text: nil), "contains(text:)")
        st.syncDeviceID = { "dev-sync-1" }
        s.eq(st.rename(b.id, title: "B2").item?.by, "dev-sync-1", "edits are stamped with the sync device id when paired")

        // Groups
        let g = st.addGroup(name: "  工作  ", color: "#2BB673")
        s.check(g?.name == "工作" && st.groups.map(\.name) == ["常用", "密钥", "工作"], "custom group added after the built-ins")
        s.check(st.addGroup(name: "工作", color: "#2BB673") == nil && st.addGroup(name: "常用", color: "#2BB673") == nil
                && st.addGroup(name: "最近", color: "#2BB673") == nil && st.addGroup(name: " ", color: "#2BB673") == nil, "duplicate / reserved / empty group names refused")
        s.check(!st.deleteGroup(PinboardIDs.common) && !st.deleteGroup(PinboardIDs.secret) && !st.renameGroup(PinboardIDs.secret, to: "x"), "built-in groups cannot be deleted or renamed")
        s.check(st.renameGroup(g?.id ?? "", to: "项目") && st.group(g?.id ?? "")?.name == "项目", "rename custom group")
        s.check(st.move(a.id, to: g?.id ?? "").item?.gid == g?.id, "move into the custom group")
        s.check(st.deleteGroup(g?.id ?? "") && st.item(a.id)?.gid == PinboardIDs.common && st.items.count == 2, "deleting a group moves its entries back to 常用")
        s.check(st.exportSnapshot()?.groups.contains { $0.id == g?.id && $0.del } == true, "deleted group leaves a tombstone")
        for i in 0..<20 { _ = st.addGroup(name: "g\(i)", color: "#2BB673") }
        s.eq(st.groups.count, PinboardStore.maxGroups, "at most 12 groups")

        // Secrets: sticky flag, new id when an entry becomes a secret, search never looks inside a secret.
        let plain = st.pin(text: "just a note 42", title: "just a note 42", gid: PinboardIDs.common).item!
        let moved = st.move(plain.id, to: PinboardIDs.secret).item!
        s.check(moved.secret && moved.id != plain.id && st.item(plain.id) == nil, "becoming a secret → new id")
        s.check(st.exportSnapshot()?.items.contains { $0.id == plain.id && $0.del } == true, "…and the old id is tombstoned")
        s.check(!moved.title.contains("42") && moved.title.contains("密钥"), "a title that would expose the value is replaced when it becomes a secret")
        let out = st.move(moved.id, to: PinboardIDs.common).item!
        s.check(out.secret && out.id == moved.id, "leaving 密钥 never un-masks an entry")
        let sec = st.pin(text: Self.secretValue, title: "GitHub PAT", gid: PinboardIDs.secret).item!
        s.check(st.items(in: PinboardIDs.secret, matching: "github").map(\.id) == [sec.id], "a secret is found by its 备注名")
        s.check(st.items(in: PinboardIDs.secret, matching: "abcdEFGH").isEmpty && st.items(in: PinboardIDs.secret, matching: "sk-").isEmpty, "a secret is never found by its value")
        s.check(st.items(in: PinboardIDs.common, matching: "ALPHA").count == 1, "plain entries match on text, case-insensitively")
        s.check(st.isSecret(text: "hello", gid: PinboardIDs.secret) && st.isSecret(text: Self.secretValue, gid: PinboardIDs.common) && !st.isSecret(text: "hello", gid: PinboardIDs.common),
                "isSecret: everything in 密钥, detected secrets anywhere")
        s.check(st.pin(text: "   ", title: "", gid: PinboardIDs.common).item == nil && st.pin(text: "x", title: "", gid: "nope").item == nil, "empty text / unknown group refused")
        let d = st.diagnostics
        s.check(d.items == st.items.count && d.secrets == 2 && d.line(now: now).contains("条目 \(d.items)") && d.line(now: now).contains("状态：")
                && !d.line(now: now).contains("GitHub") && !d.line(now: now).contains("alpha"), "diagnostics line has counts + status and no content")
    }

    // MARK: Keyboard isolation guard

    private func read(_ rel: String) -> String? {
        try? String(contentsOf: iosRoot.appendingPathComponent(rel), encoding: .utf8)
    }

    private func swiftFiles(_ rel: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: iosRoot.appendingPathComponent(rel).path)) ?? [])
            .filter { $0.hasSuffix(".swift") }.sorted()
    }

    /// Source with `//` and `/* */` comments removed, so prose may mention what code may not use.
    private static func code(_ source: String) -> String {
        var out = source.replacingOccurrences(of: #"/\*[\s\S]*?\*/"#, with: "", options: .regularExpression)
        out = out.replacingOccurrences(of: #"//[^\n]*"#, with: "", options: .regularExpression)
        return out
    }

    private static func hits(_ source: String, _ patterns: [String]) -> [String] {
        let c = code(source)
        return patterns.filter { c.range(of: $0, options: .regularExpression) != nil }
    }

    private func keyboardIsolation() {
        // What the keyboard extension must never contain: Pinboard / vault, Keychain, Protocol v3, crypto, network.
        let forbidden = [
            "Pinboard", "PinItem", "PinGroup", "PinSync", "pinboard", "pcvault", #"\bVault"#, #"polaclip\.vault"#,
            "Keychain", "SecItem", #"\bkSec"#, #"import\s+Security"#, #"import\s+CryptoKit"#, #"import\s+CommonCrypto"#,
            #"import\s+LocalAuthentication"#, #"\bLAContext\b"#, #"\bV3[A-Za-z.]"#, "SyncEngine", "SyncClient", "RelayConfig", "PairingIntake",
            "URLSession", "URLRequest", #"import\s+Network"#, #"\bNW[A-Z]"#, "CFNetwork", "WebSocket",
        ]

        // 1. The keyboard's own sources.
        let kbFiles = swiftFiles("PolaClipKeyboard")
        s.check(!kbFiles.isEmpty, "found the keyboard sources (\(kbFiles.count))")
        for f in kbFiles {
            let found = Self.hits(read("PolaClipKeyboard/\(f)") ?? "", forbidden)
            s.check(found.isEmpty, "PolaClipKeyboard/\(f) has zero Pinboard / Vault / Keychain / V3 / network symbols (found \(found))")
        }

        // 2. project.yml: the keyboard target compiles only PolaClipKeyboard + the allow-listed Shared files.
        let yml = read("project.yml") ?? ""
        let kbBlock: String = {
            guard let start = yml.range(of: "\n  PolaClipKeyboard:\n") else { return "" }
            let rest = yml[start.upperBound...]
            let end = rest.range(of: #"\n  [A-Za-z][A-Za-z0-9]*:\n"#, options: .regularExpression)?.lowerBound ?? rest.endIndex
            return String(rest[..<end])
        }()
        s.check(kbBlock.contains("type: app-extension"), "found the PolaClipKeyboard target in project.yml")
        let kbPaths = kbBlock.components(separatedBy: "\n").compactMap { line -> String? in
            let t = line.trimmingCharacters(in: .whitespaces)
            return t.hasPrefix("- path:") ? t.dropFirst("- path:".count).trimmingCharacters(in: .whitespaces) : nil
        }
        s.eq(kbPaths.sorted(), ["PolaClipKeyboard", "Shared"], "keyboard target sources are exactly PolaClipKeyboard + Shared")
        s.check(!kbBlock.contains("PolaClip/") && !kbBlock.contains("Pinboard") && !kbBlock.contains("sources: [PolaClip"), "keyboard target does not reference the main app folder or Pinboard")
        let excluded = Set(kbBlock.components(separatedBy: "\n").compactMap { line -> String? in
            let t = line.trimmingCharacters(in: .whitespaces)
            return t.hasPrefix("- ") && t.hasSuffix(".swift") ? String(t.dropFirst(2)) : nil
        })
        for must in ["PolaClipKeychain.swift", "PolaClipSyncClient.swift", "V3Crypto.swift", "V3Net.swift", "V3SyncEngine.swift", "RelayConfig.swift", "V3PairingIntake.swift"] {
            s.check(excluded.contains(must), "keyboard target still excludes Shared/\(must)")
        }
        // Every Shared file the keyboard DOES compile is clean, so a new Shared file cannot smuggle anything in.
        let compiled = swiftFiles("Shared").filter { !excluded.contains($0) }
        s.eq(compiled, ["PolaClipMarkdownStripper.swift", "PolaClipSecurity.swift", "PolaClipSharedStore.swift"], "Shared files compiled into the keyboard (allow-list)")
        for f in compiled {
            let found = Self.hits(read("Shared/\(f)") ?? "", forbidden)
            s.check(found.isEmpty, "Shared/\(f) (compiled into the keyboard) is clean (found \(found))")
        }
        s.check(kbBlock.contains("APPLICATION_EXTENSION_API_ONLY: true"), "keyboard stays APPLICATION_EXTENSION_API_ONLY")

        // 3. Pinboard lives ONLY in ios/PolaClip/Pinboard (+ its views in the main app); never in Shared or an extension.
        let pinFiles = swiftFiles("PolaClip/Pinboard")
        s.check(["PinboardVault.swift", "PinboardStore.swift", "PinboardBackup.swift"].allSatisfy(pinFiles.contains), "Pinboard files are in ios/PolaClip/Pinboard (\(pinFiles))")
        let pinSymbols = ["Pinboard", "PinItem", "PinGroup", "pcvault", "pinboard2"]
        for dir in ["Shared", "PolaClipShare", "PolaClipKeyboard"] {
            for f in swiftFiles(dir) {
                let found = Self.hits(read("\(dir)/\(f)") ?? "", pinSymbols)
                s.check(found.isEmpty, "\(dir)/\(f) has no Pinboard symbols (found \(found))")
            }
            s.check(!swiftFiles(dir).contains { $0.lowercased().contains("pinboard") || $0.lowercased().contains("vault") }, "no Pinboard / Vault file in ios/\(dir)")
        }
        let shareBlock = yml.components(separatedBy: "\n  PolaClipShare:\n").last ?? ""
        s.check(shareBlock.contains("sources: [PolaClipShare, Shared]"), "share extension compiles only PolaClipShare + Shared")

        // 4. Pinboard never touches the App Group container (PolaClipSharedStore), in the core or in its views.
        let appGroup = ["PolaClipSharedStore", "suiteName", #"group\.io\.github"#, "forSecurityApplicationGroupIdentifier", "AppGroup"]
        for f in pinFiles {
            let found = Self.hits(read("PolaClip/Pinboard/\(f)") ?? "", appGroup)
            s.check(found.isEmpty, "PolaClip/Pinboard/\(f) never touches the App Group (found \(found))")
        }
        let views = read("PolaClip/Views/PinboardViews.swift")
        s.check(views != nil && Self.hits(views ?? "", appGroup).isEmpty, "PinboardViews.swift never touches the App Group")
        // …and the pure core has no network either.
        for f in pinFiles {
            let found = Self.hits(read("PolaClip/Pinboard/\(f)") ?? "", ["URLSession", "URLRequest", #"import\s+Network"#, #"\bNW[A-Z]"#])
            s.check(found.isEmpty, "PolaClip/Pinboard/\(f) has no network code (found \(found))")
        }
        // PolaClipSharedStore itself still only ever stores non-secret recent text.
        let shared = Self.code(read("Shared/PolaClipSharedStore.swift") ?? "")
        s.check(shared.contains("!PolaClipSecurity.looksSecret(clip.text)") && !shared.contains("Pin"), "PolaClipSharedStore still filters secrets and knows nothing about pins")

        // 5. Entitlements: the vault Keychain group belongs to the main app only; the keyboard has no Keychain group at all.
        let vaultGroup = "$(AppIdentifierPrefix)io.github.ctrixin.polaclip.vault"
        let syncGroup = "$(AppIdentifierPrefix)io.github.ctrixin.polaclip.sync"
        let main = read("PolaClip/PolaClip.entitlements") ?? ""
        let kb = read("PolaClipKeyboard/PolaClipKeyboard.entitlements") ?? ""
        let share = read("PolaClipShare/PolaClipShare.entitlements") ?? ""
        s.check(main.contains(vaultGroup), "main app entitlements carry the vault Keychain group")
        if let a = main.range(of: syncGroup), let b = main.range(of: vaultGroup) {
            s.check(a.lowerBound < b.lowerBound, "the sync group stays FIRST (it is the default group for the v3 credentials)")
        } else {
            s.check(false, "main app entitlements list both Keychain groups")
        }
        s.check(!kb.contains("keychain-access-groups") && !kb.contains("polaclip.vault") && !kb.contains("polaclip.sync"), "keyboard entitlements: no Keychain access group")
        s.check(!share.contains("polaclip.vault"), "share extension entitlements: no vault Keychain group")
        s.eq(PinboardKeychainKeyStore.service, "io.github.ctrixin.polaclip.vault", "vault Keychain service")
        s.check(PinboardKeychainKeyStore.resolvedAccessGroup() == nil, "no access-group prefix outside a signed app bundle (no Team ID in source)")
        let vaultSrc = Self.code(read("PolaClip/Pinboard/PinboardVault.swift") ?? "")
        s.check(vaultSrc.contains("kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly") && vaultSrc.contains("kSecAttrSynchronizable as String: false"),
                "vault key: AfterFirstUnlockThisDeviceOnly, not synchronizable")
        s.check(yml.contains("PolaClipAppIdentifierPrefix: $(AppIdentifierPrefix)"), "the Keychain prefix comes from a build setting, not a hard-coded Team ID")
        for f in ["project.yml", "PolaClip/PolaClip.entitlements", "PolaClip/Info.plist", "Base.xcconfig"] {
            let t = read(f) ?? ""
            s.check(t.range(of: #"DEVELOPMENT_TEAM\s*[:=]\s*[A-Z0-9]{10}"#, options: .regularExpression) == nil
                    && t.range(of: #"\b[A-Z0-9]{10}\.io\.github"#, options: .regularExpression) == nil, "no Team ID in tracked \(f)")
        }
    }
}
