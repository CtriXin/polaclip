import CryptoKit
import Foundation
import Security

// PolaClip iOS 常驻库 — encrypted Vault v2. MAIN APP TARGET ONLY (see PinboardModel.swift).
//
//     <App sandbox>/Library/Application Support/PolaClip/        isExcludedFromBackup
//         pinboard2.enc                "PCV2" ‖ AES-256-GCM(nonce ‖ ciphertext ‖ tag), AAD = "PCV2"
//         pinboard2.enc.bak1 … .bak3   rolling copies, rotated at most once a day
//         pinboard2.enc.unreadable-<ts> / .replaced-<ts>   set aside by an explicit user action, never deleted
//
// The 256-bit key is a Keychain generic password, service `io.github.ctrixin.polaclip.vault`,
// `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`, not synchronizable. It is written to the
// `…polaclip.vault` access group that only the main app's entitlements carry — never to the shared App Group,
// never to an extension.
//
// THE CONTRACT (the reason this file exists): a vault that cannot be opened is never overwritten.
//   • `load()` throws a `PinboardLockReason`; the store then goes read-only and shows a banner.
//   • `save()` re-opens the file on disk first and refuses when that fails, so not even a buggy caller can
//     replace a vault this build could not read.
//   • A key is created only when there is no vault at all. A missing key next to an existing vault is a lock,
//     not a reason to mint a new key.
//   • Nothing is renamed or removed except by `setAside` / `eraseAll`, both behind an explicit user action.

/// Why the vault is read-only.
enum PinboardLockReason: Error, Equatable {
    /// There is a vault but its key is missing or the Keychain cannot be read right now.
    case keyUnavailable(String)
    /// A key exists but does not open the vault (or the ciphertext was altered).
    case keyMismatch
    /// The file is truncated, has no vault header, or its contents do not decode.
    case corrupt(String)
    /// Written by a newer PolaClip.
    case unsupportedVersion(Int)
    /// Transient read / write failure — retrying is the right move.
    case io(String)
    /// `pinboard2.enc` is gone while backups remain.
    case mainMissing

    var code: String {
        switch self {
        case .keyUnavailable: return "keyUnavailable"
        case .keyMismatch: return "keyMismatch"
        case .corrupt: return "corrupt"
        case .unsupportedVersion: return "unsupportedVersion"
        case .io: return "io"
        case .mainMissing: return "mainMissing"
        }
    }

    var title: String {
        switch self {
        case .keyUnavailable: return "常驻库已锁定：找不到解密密钥"
        case .keyMismatch: return "常驻库已锁定：密钥与库文件不匹配"
        case .corrupt: return "常驻库已锁定：库文件已损坏"
        case .unsupportedVersion: return "常驻库已锁定：由更新版本的 PolaClip 写入"
        case .io: return "常驻库暂时读不出"
        case .mainMissing: return "常驻库已锁定：主库文件缺失"
        }
    }

    var detail: String {
        switch self {
        case .keyUnavailable(let why):
            return "本机 Keychain 里没有可用的常驻库密钥（\(why)），常驻库无法解密或保存，所以暂时只读。已有的库文件保持原样、不会被覆盖。可以重试，或导入 .pcvault 加密备份。"
        case .keyMismatch:
            return "Keychain 里的密钥打不开这个库文件，或文件被改动过。原文件保持原样、不会被覆盖。可以从本机备份恢复，或导入 .pcvault 加密备份。"
        case .corrupt(let why):
            return "库文件无法解析（\(why)）。原文件保持原样、不会被覆盖。可以从本机备份恢复，或导入 .pcvault 加密备份。"
        case .unsupportedVersion(let v):
            return "库文件版本为 v\(v)，高于本版本支持的 v\(PinboardSnapshot.currentVersion)。请升级 PolaClip；在此之前常驻库只读，不会被改写。"
        case .io(let why):
            return "读取库文件时出错（\(why)）。这通常是暂时的，点「重试」即可。"
        case .mainMissing:
            return "主库文件不见了，但本机还留有滚动备份。可以从备份恢复。"
        }
    }
}

enum PinboardKeyRead: Equatable {
    case found(Data)
    case missing
    /// The Keychain answered with an error other than "not found" (e.g. before first unlock).
    case unavailable(Int32)
}

/// Where the vault key lives. The app uses `PinboardKeychainKeyStore`; tests inject an in-memory one.
protocol PinboardKeyStore {
    func read() -> PinboardKeyRead
    /// Stores a NEW key. Must fail (and change nothing) when a key already exists.
    func create(_ key: Data) -> Bool
    /// Destroys the key. Only `PinboardVault.eraseAll()` calls this.
    func destroy()
    /// Content-free description for the diagnostics line.
    var location: String { get }
}

struct PinboardKeychainKeyStore: PinboardKeyStore {
    static let service = "io.github.ctrixin.polaclip.vault"
    static let account = "pinboard2-key"
    /// Info.plist key holding `$(AppIdentifierPrefix)`, expanded by Xcode from the signing team at build time —
    /// so the Team ID never appears in a tracked file.
    static let prefixInfoKey = "PolaClipAppIdentifierPrefix"

    /// `<AppIdentifierPrefix>io.github.ctrixin.polaclip.vault`. The prefix is empty in a locally signed Simulator
    /// build (whose entitlements then list the bare group); nil only outside an app bundle.
    let accessGroup: String?

    init(accessGroup: String? = PinboardKeychainKeyStore.resolvedAccessGroup()) {
        self.accessGroup = accessGroup
    }

    static func resolvedAccessGroup(bundle: Bundle = .main) -> String? {
        guard let prefix = bundle.object(forInfoDictionaryKey: prefixInfoKey) as? String, !prefix.hasPrefix("$(") else { return nil }
        return prefix + service
    }

    private func base() -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: Self.service,
         kSecAttrAccount as String: Self.account,
         kSecAttrSynchronizable as String: false,
         kSecUseDataProtectionKeychain as String: true]
    }

    func read() -> PinboardKeyRead {
        var q = base()
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        if status == errSecSuccess, let data = out as? Data { return .found(data) }
        if status == errSecItemNotFound { return .missing }
        return .unavailable(status)
    }

    func create(_ key: Data) -> Bool {
        guard case .missing = read() else { return false }   // never replace a key, readable or not
        var q = base()
        q[kSecValueData as String] = key
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        q[kSecAttrLabel as String] = "PolaClip Pinboard vault key"
        if let accessGroup {
            q[kSecAttrAccessGroup as String] = accessGroup
            let status = SecItemAdd(q as CFDictionary, nil)
            if status == errSecSuccess { return read() == .found(key) }
            // Only an unsigned / mis-provisioned build lacks the vault group; fall back to the app's default group.
            guard status == errSecMissingEntitlement else { return false }
            q[kSecAttrAccessGroup as String] = nil
        }
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess && read() == .found(key)
    }

    func destroy() {
        SecItemDelete(base() as CFDictionary)
    }

    var location: String {
        var q = base()
        q[kSecReturnAttributes as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        if status == errSecItemNotFound { return "尚未生成" }
        guard status == errSecSuccess, let attrs = out as? [String: Any] else { return "Keychain 暂不可读（\(status)）" }
        let group = attrs[kSecAttrAccessGroup as String] as? String ?? ""
        return group.hasSuffix(Self.service) ? "主 App Keychain · 独立 vault 组" : "主 App Keychain · 默认组（开发构建）"
    }
}

struct PinboardBackupInfo: Identifiable, Equatable {
    /// 1 = newest.
    let slot: Int
    let date: Date
    let bytes: Int
    /// Live entries inside, or nil when the current key cannot open this copy.
    let itemCount: Int?
    var id: Int { slot }
}

struct PinboardVault {
    static let fileName = "pinboard2.enc"
    static let magic = Data("PCV2".utf8)
    static let backupSlots = 3
    /// magic + nonce + tag.
    private static let minimumLength = 4 + 12 + 16

    let directory: URL
    let keyStore: PinboardKeyStore

    init(directory: URL = PinboardVault.defaultDirectory, keyStore: PinboardKeyStore = PinboardKeychainKeyStore()) {
        self.directory = directory
        self.keyStore = keyStore
    }

    /// Application Support inside the MAIN APP's own sandbox — not the App Group container.
    static var defaultDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent("PolaClip", isDirectory: true)
    }

    var dataURL: URL { directory.appendingPathComponent(Self.fileName) }
    func backupURL(_ slot: Int) -> URL { directory.appendingPathComponent("\(Self.fileName).bak\(slot)") }
    var exists: Bool { FileManager.default.fileExists(atPath: dataURL.path) }
    private var anyBackupExists: Bool {
        (1...Self.backupSlots).contains { FileManager.default.fileExists(atPath: backupURL($0).path) }
    }

    // MARK: Load

    /// nil when nothing has ever been saved. Throws `PinboardLockReason` when there is a vault that this build
    /// cannot open — the file is left exactly as it is.
    func load() throws -> PinboardSnapshot? {
        guard exists else {
            if anyBackupExists { throw PinboardLockReason.mainMissing }
            // Nothing saved yet. If the Keychain cannot even be asked, nothing COULD be saved either: say so now
            // instead of accepting entries that would be lost.
            if case .unavailable(let status) = keyStore.read() {
                throw PinboardLockReason.keyUnavailable("Keychain 状态 \(status)")
            }
            return nil
        }
        return try open(dataURL).snapshot
    }

    private func open(_ url: URL) throws -> (snapshot: PinboardSnapshot, key: SymmetricKey) {
        let sealed: Data
        do { sealed = try Data(contentsOf: url) } catch { throw PinboardLockReason.io(error.localizedDescription) }
        guard sealed.count >= Self.minimumLength, sealed.prefix(Self.magic.count) == Self.magic else {
            throw PinboardLockReason.corrupt("文件头无效")
        }
        let key = try existingKey()
        let json: Data
        do {
            let box = try AES.GCM.SealedBox(combined: sealed.dropFirst(Self.magic.count))
            json = try AES.GCM.open(box, using: key, authenticating: Self.magic)
        } catch {
            throw PinboardLockReason.keyMismatch
        }
        if let v = PinboardSnapshot.peekVersion(json), v > PinboardSnapshot.currentVersion {
            throw PinboardLockReason.unsupportedVersion(v)
        }
        do { return (try JSONDecoder().decode(PinboardSnapshot.self, from: json), key) } catch {
            throw PinboardLockReason.corrupt("内容无法解码")
        }
    }

    /// The key of a vault that already exists: never created here.
    private func existingKey() throws -> SymmetricKey {
        switch keyStore.read() {
        case .found(let data):
            guard data.count == 32 else { throw PinboardLockReason.keyMismatch }
            return SymmetricKey(data: data)
        case .missing:
            throw PinboardLockReason.keyUnavailable("未找到密钥")
        case .unavailable(let status):
            throw PinboardLockReason.keyUnavailable("Keychain 状态 \(status)")
        }
    }

    /// The key for a vault that does not exist yet: reuse what is there, mint one only when nothing is.
    private func keyForNewVault() throws -> SymmetricKey {
        switch keyStore.read() {
        case .found(let data):
            guard data.count == 32 else { throw PinboardLockReason.keyMismatch }
            return SymmetricKey(data: data)
        case .unavailable(let status):
            throw PinboardLockReason.keyUnavailable("Keychain 状态 \(status)")
        case .missing:
            let fresh = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
            guard keyStore.create(fresh) else { throw PinboardLockReason.keyUnavailable("无法写入 Keychain") }
            return SymmetricKey(data: fresh)
        }
    }

    // MARK: Save

    /// Seals `snapshot` over the vault. When a vault is already on disk it is opened first and the save is
    /// refused (throwing the lock reason) if that fails — the file on disk is then untouched.
    func save(_ snapshot: PinboardSnapshot, now: Date = Date()) throws {
        try ensureDirectory()
        let key: SymmetricKey
        if exists {
            key = try open(dataURL).key
            if backupDue(now: now) { rotateBackups(now: now) }
        } else {
            key = try keyForNewVault()
        }
        try write(snapshot, key: key)
    }

    private func write(_ snapshot: PinboardSnapshot, key: SymmetricKey) throws {
        let sealed: Data
        do {
            let json = try snapshot.encoded()
            guard let combined = try AES.GCM.seal(json, using: key, authenticating: Self.magic).combined else {
                throw PinboardLockReason.io("seal")
            }
            sealed = Self.magic + combined
        } catch let reason as PinboardLockReason {
            throw reason
        } catch {
            throw PinboardLockReason.io("seal")
        }
        try Self.writeAtomic(sealed, to: dataURL)
    }

    // MARK: Rolling backups

    /// True when today's copy has not been taken yet.
    func backupDue(now: Date = Date()) -> Bool {
        guard exists else { return false }
        guard let taken = Self.modified(backupURL(1)) else { return true }
        return Calendar.current.startOfDay(for: taken) < Calendar.current.startOfDay(for: now)
    }

    /// `.bak2 → .bak3`, `.bak1 → .bak2`, current vault → `.bak1`. The vault itself is only read.
    @discardableResult
    func rotateBackups(now: Date = Date()) -> Bool {
        let fm = FileManager.default
        guard exists, let current = try? Data(contentsOf: dataURL) else { return false }
        for slot in stride(from: Self.backupSlots, to: 1, by: -1) {
            let from = backupURL(slot - 1), to = backupURL(slot)
            guard fm.fileExists(atPath: from.path) else { continue }
            if fm.fileExists(atPath: to.path) { try? fm.removeItem(at: to) }
            try? fm.moveItem(at: from, to: to)
        }
        guard (try? Self.writeAtomic(current, to: backupURL(1))) != nil else { return false }
        try? fm.setAttributes([.modificationDate: now], ofItemAtPath: backupURL(1).path)
        return true
    }

    /// How many rolling copies exist (cheap: no decryption).
    var backupCount: Int {
        (1...Self.backupSlots).filter { FileManager.default.fileExists(atPath: backupURL($0).path) }.count
    }

    func backups() -> [PinboardBackupInfo] {
        (1...Self.backupSlots).compactMap { slot in
            let url = backupURL(slot)
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
            let count = (try? open(url))?.snapshot.liveItems.count
            return PinboardBackupInfo(slot: slot, date: attrs[.modificationDate] as? Date ?? .distantPast,
                                      bytes: (attrs[.size] as? NSNumber)?.intValue ?? 0, itemCount: count)
        }
    }

    /// Puts backup `slot` back as the vault. The backup must open with the current key; whatever was the vault
    /// before is renamed aside (never deleted).
    func restoreBackup(_ slot: Int, now: Date = Date()) throws -> PinboardSnapshot {
        let url = backupURL(slot)
        guard FileManager.default.fileExists(atPath: url.path) else { throw PinboardLockReason.io("没有这份备份") }
        let snapshot = try open(url).snapshot
        let bytes: Data
        do { bytes = try Data(contentsOf: url) } catch { throw PinboardLockReason.io(error.localizedDescription) }
        try setAside(now: now)
        try Self.writeAtomic(bytes, to: dataURL)
        return snapshot
    }

    // MARK: Explicit, user-initiated escape hatches

    /// Renames the current vault to `pinboard2.enc.unreadable-<ts>` (or `.replaced-<ts>` when it still opens).
    /// Nothing is deleted. No-op when there is no vault.
    @discardableResult
    func setAside(now: Date = Date()) throws -> URL? {
        guard exists else { return nil }
        let readable = (try? open(dataURL)) != nil
        let stamp = Int(now.timeIntervalSince1970)
        var target = directory.appendingPathComponent("\(Self.fileName).\(readable ? "replaced" : "unreadable")-\(stamp)")
        var n = 1
        while FileManager.default.fileExists(atPath: target.path) {
            target = directory.appendingPathComponent("\(Self.fileName).\(readable ? "replaced" : "unreadable")-\(stamp)-\(n)")
            n += 1
        }
        do { try FileManager.default.moveItem(at: dataURL, to: target) } catch { throw PinboardLockReason.io(error.localizedDescription) }
        return target
    }

    /// Sets the current vault aside and writes `snapshot` as a brand-new one (「新建空库（旧库改名保留）」, and
    /// recovery by `.pcvault` import). An existing key is kept — it may still open the backups.
    func replace(with snapshot: PinboardSnapshot, now: Date = Date()) throws {
        try ensureDirectory()
        let key = try keyForNewVault()
        try setAside(now: now)
        try write(snapshot, key: key)
    }

    /// 安全擦除: removes the vault, every backup, every set-aside copy and temp file, then destroys the key.
    /// On flash storage this is "destroy the key so the ciphertext is undecipherable", not a physical overwrite.
    @discardableResult
    func eraseAll() -> Int {
        let fm = FileManager.default
        var removed = 0
        for name in (try? fm.contentsOfDirectory(atPath: directory.path)) ?? []
        where name.hasPrefix(Self.fileName) || name.hasPrefix(".\(Self.fileName).") {
            if (try? fm.removeItem(at: directory.appendingPathComponent(name))) != nil { removed += 1 }
        }
        keyStore.destroy()
        return removed
    }

    /// File names in the vault folder that belong to the vault (diagnostics / tests).
    func vaultFiles() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [])
            .filter { $0.hasPrefix(Self.fileName) || $0.hasPrefix(".\(Self.fileName).") }.sorted()
    }

    func purgeSavedCopies() {
        for name in vaultFiles() where name != Self.fileName {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
    }

    // MARK: Files

    func ensureDirectory() throws {
        let fm = FileManager.default
        do {
            if !fm.fileExists(atPath: directory.path) {
                try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            }
        } catch { throw PinboardLockReason.io(error.localizedDescription) }
        Self.protect(directory)
    }

    static func modified(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    /// Kept out of iCloud / iTunes backups: the key is `ThisDeviceOnly`, so a restored copy could never be
    /// opened anyway and would only show up as a locked vault.
    static func protect(_ url: URL) {
        var u = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? u.setResourceValues(values)
        #if os(iOS)
        try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                               ofItemAtPath: url.path)
        #endif
    }

    /// 0600 temp file in the same folder → fsync → rename: never half-written, never world-readable.
    static func writeAtomic(_ data: Data, to url: URL) throws {
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        let fd = Darwin.open(tmp.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { throw PinboardLockReason.io("open \(errno)") }
        var ok = true
        data.withUnsafeBytes { buf in
            guard let start = buf.baseAddress else { return }
            var off = 0
            while off < buf.count {
                let n = Darwin.write(fd, start + off, buf.count - off)
                if n <= 0 { ok = false; break }
                off += n
            }
        }
        if ok { ok = fsync(fd) == 0 }
        Darwin.close(fd)
        guard ok, rename(tmp.path, url.path) == 0 else {
            unlink(tmp.path)
            throw PinboardLockReason.io("write \(errno)")
        }
        protect(url)
    }
}
