import AppKit
import Combine
import CryptoKit
import Foundation
import LocalAuthentication
import Security
import SwiftUI

// MARK: - Model

/// The 常驻分组 palette.
enum PinColor: String, CaseIterable, Codable, Identifiable {
    case coral, vermilion, amber, cobalt, emerald, violet, slate

    var id: String { rawValue }

    var hex: String {
        switch self {
        case .coral: return "#FF7A66"
        case .vermilion: return "#FF5A36"
        case .amber: return "#F5A623"
        case .cobalt: return "#3D8FFF"
        case .emerald: return "#2BB673"
        case .violet: return "#9B6CFF"
        case .slate: return "#7A8494"
        }
    }

    var title: String {
        switch self {
        case .coral: return L10n.tr("珊瑚")
        case .vermilion: return L10n.tr("朱红")
        case .amber: return L10n.tr("琥珀")
        case .cobalt: return L10n.tr("钴蓝")
        case .emerald: return L10n.tr("翡翠")
        case .violet: return L10n.tr("紫罗兰")
        case .slate: return L10n.tr("石板")
        }
    }

    init?(hex: String) {
        guard let c = Self.allCases.first(where: { $0.hex.caseInsensitiveCompare(hex) == .orderedSame }) else { return nil }
        self = c
    }

    var color: Color { Color(hex: hex) }
}

extension Color {
    /// `#RRGGBB`; anything else is grey.
    init(hex: String) {
        let s = hex.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        guard s.count == 6, let v = UInt32(s, radix: 16) else { self = .gray; return }
        self = Color(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }
}

/// A Paste-style persistent tag group (常用 / 密钥 / custom).
struct PinGroup: Codable, Equatable, Identifiable, Hashable {
    var id: UUID
    var name: String
    var colorHex: String
    var isBuiltIn: Bool
    /// PinSync record metadata (§18.3); nil on pre-PinSync records.
    var rev: Int64?
    var by: String?
    var ord: Int64?

    init(id: UUID = UUID(), name: String, color: PinColor, isBuiltIn: Bool = false) {
        self.id = id
        self.name = name
        self.colorHex = color.hex
        self.isBuiltIn = isBuiltIn
    }

    var color: Color { Color(hex: colorHex) }
    /// Everything in 密钥 is always a secret.
    var isSecretGroup: Bool { name == Pinboard.secretGroupName }
}

/// One persistent entry on the pinboard.
struct PinnedItem: Codable, Equatable, Identifiable {
    var id: UUID
    var title: String
    var text: String
    var groupName: String
    var source: String?
    var createdAt: Date
    /// PinSync record metadata (§18.3); nil on pre-PinSync records.
    var rev: Int64?
    var by: String?
    var cat: Int64?
    var ord: Int64?
    /// The record's stored gid when the group it names is gone — preserved
    /// (§18.6 N3), while `groupName` already falls back to 常用.
    var storedGid: String?
    /// The record's immutable PinSync `secret` flag (scope "k").
    var syncSecret: Bool?
    /// The PinSync record id; nil derives it from `id`. A scope move mints a
    /// NEW record id while the local card keeps its identity (§18.4).
    var syncID: String?

    init(id: UUID = UUID(), title: String, text: String, groupName: String, source: String? = nil, createdAt: Date = Date()) {
        self.id = id
        self.title = title
        self.text = text
        self.groupName = groupName
        self.source = source
        self.createdAt = createdAt
    }
}

/// What gets encrypted to disk.
struct PinboardSnapshot: Codable, Equatable {
    var version = 1
    var groups: [PinGroup]
    var items: [PinnedItem]
    /// PinSync tombstones kept so deletions still propagate (§18.4).
    var groupTombs: [PinSyncCore.Group]?
    var itemTombs: [PinSyncCore.Item]?
    var floorC: Int64?
    var floorK: Int64?
}

// MARK: - Encrypted vault

/// Where the 256-bit Pinboard key lives when it is not in the 0600 file.
protocol PinboardKeyBackend {
    /// The stored key, or nil when absent or unavailable (never prompts).
    func read() -> Data?
    /// True when the key is now stored and readable.
    func store(_ key: Data) -> Bool
}

/// The Keychain (C1), used only by a Developer ID signed PolaClip.app: its
/// designated requirement stays the same across updates, so the item's ACL
/// keeps trusting it and no SecurityAgent dialog ever appears. Tries the
/// data protection keychain first, then the login keychain; every query
/// forbids user interaction, so the worst case is a silent fallback.
struct KeychainPinboardKeyBackend: PinboardKeyBackend {
    var service = AppIdentity.keychainService
    var account = "pinboard-key"

    private func query(dataProtection: Bool) -> [String: Any] {
        var q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service,
                                kSecAttrAccount as String: account]
        if dataProtection { q[kSecUseDataProtectionKeychain as String] = true }
        let ctx = LAContext()
        ctx.interactionNotAllowed = true
        q[kSecUseAuthenticationContext as String] = ctx
        return q
    }

    func read() -> Data? {
        for dp in [true, false] {
            var q = query(dataProtection: dp)
            q[kSecReturnData as String] = true
            q[kSecMatchLimit as String] = kSecMatchLimitOne
            var out: CFTypeRef?
            if SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data, data.count == 32 {
                return data
            }
        }
        return nil
    }

    func store(_ key: Data) -> Bool {
        for dp in [true, false] {
            SecItemDelete(query(dataProtection: dp) as CFDictionary)
            var q = query(dataProtection: dp)
            q[kSecValueData as String] = key
            q[kSecAttrLabel as String] = "PolaClip Pinboard key"
            if dp { q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly }
            if SecItemAdd(q as CFDictionary, nil) == errSecSuccess, read() == key { return true }
        }
        return false
    }

    /// True only inside PolaClip.app signed with a Team ID (Developer ID).
    /// `swift test`, `swift run` and ad-hoc builds use the 0600 file, so
    /// they never touch the keychain nor pop a password dialog.
    static var isAvailableForThisProcess: Bool {
        guard Bundle.main.bundleIdentifier == AppIdentity.bundleID else { return false }
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return false }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return false }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as? [String: Any] else { return false }
        return (dict[kSecCodeInfoTeamIdentifier as String] as? String)?.isEmpty == false
    }
}

/// AES-GCM sealed JSON on disk. The 256-bit key lives in the Keychain for
/// a Developer ID signed app (C1; an existing key file is migrated there and
/// removed), otherwise in a 0600 file next to the data (tests, dev builds).
///
///     ~/Library/Application Support/PolaClip/        0700
///         pinboard.key   32 random bytes             0600 (only without Keychain)
///         pinboard.enc   AES.GCM combined box        0600 (atomic rename)
struct PinboardVault {
    let directory: URL
    /// nil = the 0600 key file only.
    let keyBackend: PinboardKeyBackend?
    var keyURL: URL { directory.appendingPathComponent("pinboard.key") }
    var dataURL: URL { directory.appendingPathComponent("pinboard2.enc") }
    var legacyDataURL: URL { directory.appendingPathComponent("pinboard.enc") }
    var backupURLs: [URL] { (1...3).map { directory.appendingPathComponent("pinboard2.enc.bak\($0)") } }

    static var defaultKeyBackend: PinboardKeyBackend? {
        KeychainPinboardKeyBackend.isAvailableForThisProcess ? KeychainPinboardKeyBackend() : nil
    }

    static var defaultDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent(AppIdentity.appName, isDirectory: true)
    }

    /// `keyUnavailable`: there is a vault but no key for it anywhere (e.g. a
    /// dev build after the key moved to the Keychain). Never quarantined.
    enum VaultError: Error { case badKey, keyUnavailable, corrupt, io(String) }

    init(directory: URL = PinboardVault.defaultDirectory,
         keyBackend: PinboardKeyBackend? = PinboardVault.defaultKeyBackend) {
        self.directory = directory
        self.keyBackend = keyBackend
    }

    func ensureDirectory() throws {
        let fm = FileManager.default
        if !fm.fileExists(atPath: directory.path) {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
    }

    /// The key, created on first use, and migrated file → Keychain when a
    /// backend is available. With a vault on disk, the key that opens it wins.
    func loadOrCreateKey() throws -> SymmetricKey {
        try ensureDirectory()
        let fm = FileManager.default
        var fileKey: Data?
        if let data = try? Data(contentsOf: keyURL) {
            guard data.count == 32 else { throw VaultError.badKey }
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: keyURL.path)
            fileKey = data
        }
        let backendKey = keyBackend?.read()
        let candidates = [backendKey, fileKey].compactMap { $0 }

        let chosen: Data
        if let sealed = try? Data(contentsOf: dataURL) {
            guard !candidates.isEmpty else { throw VaultError.keyUnavailable }
            guard let box = try? AES.GCM.SealedBox(combined: sealed),
                  let opener = candidates.first(where: { (try? AES.GCM.open(box, using: SymmetricKey(data: $0))) != nil })
            else { throw VaultError.badKey }
            chosen = opener
        } else {
            chosen = candidates.first ?? SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        }

        if let keyBackend {
            let inBackend = backendKey == chosen || keyBackend.store(chosen)
            if inBackend {
                // Migrated: the key no longer sits next to the ciphertext.
                if fileKey != nil { try? fm.removeItem(at: keyURL) }
                return SymmetricKey(data: chosen)
            }
        }
        if fileKey != chosen { try Self.writeSecure(chosen, to: keyURL) }
        return SymmetricKey(data: chosen)
    }

    func save(_ snapshot: PinboardSnapshot) throws {
        let key = try loadOrCreateKey()
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .secondsSince1970
        let json = try enc.encode(snapshot)
        guard let sealed = try AES.GCM.seal(json, using: key).combined else { throw VaultError.io("seal") }
        let fm = FileManager.default
        if fm.fileExists(atPath: dataURL.path), (try? decryptSnapshot(at: dataURL, using: key)) != nil {
            let stamp = UserDefaults.standard.string(forKey: "PinboardVault.lastBackupDay")
            let day = String(ISO8601DateFormatter().string(from: Date()).prefix(10))
            if stamp != day {
                for i in stride(from: 2, through: 1, by: -1) {
                    let src = backupURLs[i - 1], dst = backupURLs[i]
                    if fm.fileExists(atPath: src.path) { try? fm.removeItem(at: dst); try? fm.moveItem(at: src, to: dst) }
                }
                try? fm.copyItem(at: dataURL, to: backupURLs[0])
                UserDefaults.standard.set(day, forKey: "PinboardVault.lastBackupDay")
            }
        }
        try Self.writeSecure(sealed, to: dataURL)
    }

    /// nil when nothing has been saved yet. Throws when the file exists but
    /// cannot be opened (wrong key, corrupt).
    func load() throws -> PinboardSnapshot? {
        let fm = FileManager.default
        let source: URL
        if fm.fileExists(atPath: dataURL.path) { source = dataURL }
        else if fm.fileExists(atPath: legacyDataURL.path) { source = legacyDataURL }
        else { return nil }
        let key = try loadOrCreateKey()
        let json = try decryptSnapshot(at: source, using: key)
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .secondsSince1970
        let snapshot = try dec.decode(PinboardSnapshot.self, from: json)
        if source == legacyDataURL && !fm.fileExists(atPath: dataURL.path) {
            try? fm.copyItem(at: source, to: backupURLs[0])
            if let sealed = try? AES.GCM.seal(json, using: key).combined { try? Self.writeSecure(sealed, to: dataURL) }
        }
        return snapshot
    }

    private func decryptSnapshot(at url: URL, using key: SymmetricKey) throws -> Data {
        do {
            return try AES.GCM.open(try AES.GCM.SealedBox(combined: Data(contentsOf: url)), using: key)
        } catch { throw VaultError.corrupt }
    }

    /// Moves every vault file aside instead of overwriting it — only on an
    /// explicit user reset, never automatically on a read error (v2 contract).
    func quarantine() {
        let stamp = Int(Date().timeIntervalSince1970)
        let fm = FileManager.default
        for url in [dataURL, legacyDataURL, keyURL] + backupURLs where fm.fileExists(atPath: url.path) {
            try? fm.moveItem(at: url, to: url.appendingPathExtension("unreadable-\(stamp)"))
        }
    }

    /// 安全擦除: deletes the v2/v1 vaults, the rotating backups and the key
    /// file outright (unlike quarantine, nothing is renamed and kept).
    func wipeAll() {
        let fm = FileManager.default
        for url in [dataURL, legacyDataURL, keyURL] + backupURLs where fm.fileExists(atPath: url.path) {
            try? fm.removeItem(at: url)
        }
    }

    /// The most recent readable daily backup, if any (for 「从备份恢复」).
    func latestBackup() -> URL? {
        backupURLs.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Writes through a 0600 temp file in the same folder, fsyncs, then
    /// renames over the target: never world-readable, never half-written.
    static func writeSecure(_ data: Data, to url: URL) throws {
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        let fd = open(tmp.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { throw VaultError.io("open \(errno)") }
        var ok = true
        data.withUnsafeBytes { buf in
            var off = 0
            while off < buf.count {
                let n = write(fd, buf.baseAddress! + off, buf.count - off)
                if n <= 0 { ok = false; break }
                off += n
            }
        }
        if ok { ok = fsync(fd) == 0 }
        close(fd)
        guard ok, rename(tmp.path, url.path) == 0 else {
            unlink(tmp.path)
            throw VaultError.io("write \(errno)")
        }
        chmod(url.path, 0o600)
    }
}

// MARK: - The pinboard

/// Persistent, encrypted 常驻分组: survives quit and restart, unlike the
/// in-memory 最近 strip.
@MainActor
final class Pinboard: ObservableObject {
    nonisolated static let commonGroupName = "常用"
    nonisolated static let secretGroupName = "密钥"
    nonisolated static let maxNameLength = 12
    nonisolated static let maxTitleLength = 40

    /// The demo stage keeps its pinboard in memory: no vault, no Keychain.
    static let shared = DemoMode.isActive ? DemoMode.makePinboard() : Pinboard(vault: PinboardVault())

    @Published private(set) var groups: [PinGroup] = []
    @Published private(set) var items: [PinnedItem] = []

    let vault: PinboardVault?
    /// The vault exists but its key is not reachable from this build: never saved over.
    @Published private(set) var isLocked = false
    @Published private(set) var lockReason: String?
    enum LockKind: String { case keyUnavailable, keyMismatch, corrupt, io }
    private(set) var lockKind: LockKind?
    private var cache: [UUID: (PinnedItem, ClipItem)] = [:]
    /// Tombstones retained so deletions propagate via PinSync (§18.4).
    private var groupTombs: [PinSyncCore.Group] = []
    private var itemTombs: [PinSyncCore.Item] = []
    private var floorC: Int64 = 0
    private var floorK: Int64 = 0
    /// Fired on every LOCAL mutation (debounced into a PinSync delta);
    /// remote installs via `applySync` do not fire it.
    var onLocalChange: (@MainActor () -> Void)?
    private var applyingSync = false

    static var defaultGroups: [PinGroup] {
        [PinGroup(name: commonGroupName, color: .cobalt, isBuiltIn: true),
         PinGroup(name: secretGroupName, color: .vermilion, isBuiltIn: true)]
    }

    /// `vault: nil` keeps everything in memory (previews, tests).
    init(vault: PinboardVault?) {
        self.vault = vault
        load()
    }

    private func load() {
        var snap: PinboardSnapshot?
        if let vault {
            do { snap = try vault.load() } catch PinboardVault.VaultError.keyUnavailable {
                // Keep the vault untouched (no new key, no overwrite) until a
                // build that can reach the key runs again.
                log.error("pinboard key unavailable in this build; pinboard is read-only and empty")
                isLocked = true
                lockReason = L10n.tr("密钥不可用"); lockKind = .keyUnavailable
            } catch PinboardVault.VaultError.badKey {
                isLocked = true
                lockReason = L10n.tr("密钥不匹配"); lockKind = .keyMismatch
            } catch PinboardVault.VaultError.corrupt {
                isLocked = true
                lockReason = L10n.tr("常驻库损坏"); lockKind = .corrupt
            } catch {
                log.error("pinboard unreadable, starting fresh: \(String(describing: error), privacy: .public)")
                isLocked = true
                lockReason = L10n.tr("读取失败"); lockKind = .io
            }
        }
        groups = snap?.groups ?? []
        items = snap?.items ?? []
        groupTombs = snap?.groupTombs ?? []
        itemTombs = snap?.itemTombs ?? []
        floorC = snap?.floorC ?? 0
        floorK = snap?.floorK ?? 0
        // The built-in groups always exist, first and in order.
        for (i, def) in Self.defaultGroups.enumerated() {
            if let idx = groups.firstIndex(where: { $0.name == def.name }) {
                var g = groups.remove(at: idx)
                g.isBuiltIn = true
                groups.insert(g, at: min(i, groups.count))
            } else {
                groups.insert(def, at: min(i, groups.count))
            }
        }
        let names = Set(groups.map(\.name))
        for i in items.indices where !names.contains(items[i].groupName) { items[i].groupName = Self.commonGroupName }
    }

    private func persist() {
        compactTombstones()
        cache = cache.filter { id, _ in items.contains { $0.id == id } }
        if let vault, !isLocked {
            do {
                try vault.save(PinboardSnapshot(groups: groups, items: items, groupTombs: groupTombs,
                                                itemTombs: itemTombs, floorC: floorC, floorK: floorK))
            } catch {
                log.error("pinboard save failed: \(String(describing: error), privacy: .public)")
            }
        }
        if !applyingSync { onLocalChange?() }
    }

    private func compactTombstones() {
        guard groupTombs.count + itemTombs.count > PinSyncCore.maxTombstones else { return }
        var state = syncState()
        guard !PinSyncCore.trimTombstones(&state).isEmpty else { return }
        floorC = state.floorC; floorK = state.floorK
        groupTombs = state.g.filter(\.del); itemTombs = state.i.filter(\.del)
        let groupsByID = Dictionary(uniqueKeysWithValues: state.g.filter { !$0.del }.map { ($0.id, $0) })
        let itemsByID = Dictionary(uniqueKeysWithValues: state.i.filter { !$0.del }.map { ($0.id, $0) })
        for ix in groups.indices {
            guard let r = groupsByID[groups[ix].id.uuidString.lowercased()] else { continue }
            groups[ix].rev = r.rev; groups[ix].by = r.by
        }
        for ix in items.indices {
            guard let r = itemsByID[syncID(items[ix])] else { continue }
            items[ix].rev = r.rev; items[ix].by = r.by
        }
    }

    // MARK: Groups

    func group(named name: String) -> PinGroup? { groups.first { $0.name == name } }
    var customGroups: [PinGroup] { groups.filter { !$0.isBuiltIn } }

    static func cleanName(_ s: String) -> String {
        String(s.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxNameLength))
    }

    @discardableResult
    func addGroup(name: String, color: PinColor) -> PinGroup? {
        let n = Self.cleanName(name)
        guard customGroups.count < PinSyncCore.maxGroups, !n.isEmpty,
              group(named: n) == nil, n != "最近" else { return nil }
        var g = PinGroup(name: n, color: color)
        let (rev, by) = Self.writeStamp(oldRev: floorC)
        g.rev = rev; g.by = by; g.ord = rev
        groups.append(g)
        persist()
        return g
    }

    @discardableResult
    func renameGroup(_ id: UUID, to name: String) -> Bool {
        let n = Self.cleanName(name)
        guard let idx = groups.firstIndex(where: { $0.id == id }), !groups[idx].isBuiltIn,
              !n.isEmpty, n != "最近", group(named: n) == nil || groups[idx].name == n else { return false }
        let old = groups[idx].name
        groups[idx].name = n
        let (rev, by) = Self.writeStamp(oldRev: groups[idx].rev)
        groups[idx].rev = rev; groups[idx].by = by
        for i in items.indices where items[i].groupName == old { items[i].groupName = n }
        persist()
        return true
    }

    func recolorGroup(_ id: UUID, to color: PinColor) {
        guard let idx = groups.firstIndex(where: { $0.id == id }) else { return }
        groups[idx].colorHex = color.hex
        let (rev, by) = Self.writeStamp(oldRev: groups[idx].rev)
        groups[idx].rev = rev; groups[idx].by = by
        cache.removeAll()
        persist()
    }

    /// Custom groups only; their items fall back into 常用 while keeping
    /// the deleted gid (§18.6 N3).
    @discardableResult
    func deleteGroup(_ id: UUID) -> Bool {
        guard let idx = groups.firstIndex(where: { $0.id == id }), !groups[idx].isBuiltIn else { return false }
        let old = groups.remove(at: idx)
        let (rev, by) = Self.writeStamp(oldRev: old.rev)
        var t = PinSyncCore.Group()
        t.id = old.id.uuidString.lowercased(); t.rev = rev; t.by = by; t.del = true
        groupTombs.append(t)
        for i in items.indices where items[i].groupName == old.name {
            items[i].storedGid = old.id.uuidString.lowercased()
            items[i].groupName = Self.commonGroupName
        }
        persist()
        return true
    }

    // MARK: Items

    func items(in groupName: String) -> [PinnedItem] { items.filter { $0.groupName == groupName } }
    func item(id: UUID) -> PinnedItem? { items.first { $0.id == id } }
    func count(in groupName: String) -> Int { items.reduce(0) { $0 + ($1.groupName == groupName ? 1 : 0) } }

    @discardableResult
    func pin(text: String, title: String, group groupName: String, source: String? = nil) -> PinnedItem? {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, group(named: groupName) != nil else { return nil }
        // The same text pinned again into the same group just moves up.
        if let idx = items.firstIndex(where: { $0.text == text && $0.groupName == groupName }) {
            var existing = items.remove(at: idx)
            let t = Self.cleanTitle(title)
            if !t.isEmpty { existing.title = t }
            let (rev, by) = Self.writeStamp(oldRev: existing.rev)
            existing.rev = rev; existing.by = by
            items.insert(existing, at: 0)
            persist()
            return existing
        }
        guard items.count < PinSyncCore.maxItems else { return nil }
        var t = Self.cleanTitle(title)
        if t.isEmpty { t = Self.suggestedTitle(text: text, source: source, secret: isSecret(text: text, group: groupName)) }
        var item = PinnedItem(title: t, text: text, groupName: groupName, source: source)
        let ms = Self.nowMS()
        let secret = isSecret(text: text, group: groupName)
        item.rev = PinSyncCore.localRev(nowMS: ms, oldRev: secret ? floorK : floorC)
        item.by = Self.syncBy; item.cat = ms; item.ord = ms
        item.syncSecret = secret
        items.insert(item, at: 0)
        persist()
        return item
    }

    @discardableResult
    func rename(_ id: UUID, title: String) -> Bool {
        let t = Self.cleanTitle(title)
        guard !t.isEmpty, let idx = items.firstIndex(where: { $0.id == id }) else { return false }
        items[idx].title = t
        let (rev, by) = Self.writeStamp(oldRev: items[idx].rev)
        items[idx].rev = rev; items[idx].by = by
        persist()
        return true
    }

    @discardableResult
    func move(_ id: UUID, to groupName: String) -> Bool {
        guard group(named: groupName) != nil, let idx = items.firstIndex(where: { $0.id == id }) else { return false }
        guard items[idx].groupName != groupName else { return true }
        var it = items.remove(at: idx)
        let wasSecret = it.syncSecret ?? isSecret(it)
        let toSecret = isSecret(text: it.text, group: groupName)
        let (rev, by) = Self.writeStamp(oldRev: max(it.rev ?? 0, toSecret ? floorK : floorC))
        if wasSecret != toSecret {
            // A scope move re-IDs the record: the old id is tombstoned in
            // the old scope and a fresh record lands in the new one (§18.4).
            // The local card keeps its UUID; only the record id changes.
            var t = PinSyncCore.Item()
            t.id = syncID(it); t.rev = rev; t.by = by
            t.del = true; t.secret = wasSecret
            itemTombs.append(t)
            it.syncID = UUID().uuidString.lowercased(); it.cat = Self.nowMS()
            it.syncSecret = toSecret
        }
        it.groupName = groupName; it.storedGid = nil
        it.rev = rev; it.by = by
        items.insert(it, at: 0)
        persist()
        return true
    }

    func updateText(_ id: UUID, text: String) {
        guard !text.isEmpty, let idx = items.firstIndex(where: { $0.id == id }) else { return }
        items[idx].text = text
        let (rev, by) = Self.writeStamp(oldRev: items[idx].rev)
        items[idx].rev = rev; items[idx].by = by
        persist()
    }

    func remove(_ id: UUID) {
        guard let it = items.first(where: { $0.id == id }) else { return }
        let (rev, by) = Self.writeStamp(oldRev: it.rev)
        var t = PinSyncCore.Item()
        t.id = syncID(it); t.rev = rev; t.by = by
        t.del = true; t.secret = it.syncSecret ?? isSecret(it)
        itemTombs.append(t)
        items.removeAll { $0.id == id }
        persist()
    }

    // MARK: Secrets & titles

    /// Items in 密钥 are always secrets; elsewhere the usual detector decides.
    func isSecret(text: String, group groupName: String) -> Bool {
        groupName == Self.secretGroupName || Secrets.isSecret(text)
    }

    func isSecret(_ item: PinnedItem) -> Bool {
        (item.syncSecret ?? false) || isSecret(text: item.text, group: item.groupName)
    }

    /// The default title of a secret entry: carries no part of the secret.
    static var secretTitle: String { L10n.tr("密钥条目") }

    static func cleanTitle(_ s: String) -> String {
        let one = s.components(separatedBy: .newlines).first ?? ""
        return String(one.trimmingCharacters(in: .whitespaces).prefix(maxTitleLength))
    }

    /// A readable default title: the link's domain, the source app plus a
    /// masked preview for secrets, else the first line of the text.
    static func suggestedTitle(text: String, source: String?, secret: Bool) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !secret, let url = ClipStore.link(in: trimmed), let host = url.host {
            return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        }
        if secret {
            // Nothing of the secret itself, not even its length (A6).
            if let source, !source.isEmpty { return cleanTitle("\(source) · \(secretTitle)") }
            return secretTitle
        }
        let first = trimmed.components(separatedBy: .newlines).first { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? trimmed
        let line = String(Secrets.mask(first).0.prefix(24))
        if line.isEmpty { return source ?? L10n.tr("常驻条目") }
        return cleanTitle(line)
    }

    static func suggestedTitle(for clip: ClipItem) -> String {
        suggestedTitle(text: clip.text ?? "", source: clip.isRemote ? clip.sender.name : clip.sourceApp,
                       secret: clip.kind == .secret)
    }

    // MARK: Cards

    /// The card for a pinned item, rendered by the same `PolaroidCardView`
    /// chassis; it keeps the pinned item's id so selection and copy work.
    func clipItem(for p: PinnedItem) -> ClipItem {
        if let hit = cache[p.id], hit.0 == p { return hit.1 }
        let kind: ClipKind = isSecret(p) ? .secret : ClipStore.classify(p.text)
        let clip = ClipItem(kind: kind == .secret ? .secret : kind, text: p.text, imageURL: nil,
                            sender: ClipSender(name: L10n.tr("常驻"), id: nil, platform: "macos"),
                            isRemote: false, sourceApp: p.source,
                            contentHash: ClipStore.hash(Data(p.text.utf8), kind: "pin"), date: p.createdAt,
                            id: p.id, title: p.title, pinGroup: p.groupName,
                            pinColorHex: group(named: p.groupName)?.colorHex)
        cache[p.id] = (p, clip)
        return clip
    }

    func clipItems(in groupName: String) -> [ClipItem] { items(in: groupName).map(clipItem(for:)) }

    // MARK: - PinSync bridge (§18)

    /// `by` of records written by this device: the v3 device_id once a
    /// group exists, a stable random fallback before pairing.
    nonisolated(unsafe) static var syncBy: String = {
        let d = UserDefaults.standard
        if let s = d.string(forKey: "pin.syncBy"), V3.isHex32(s) { return s }
        let s = V3.random(16).map { String(format: "%02x", $0) }.joined()
        d.set(s, forKey: "pin.syncBy")
        return s
    }()

    static func setSyncBy(_ id: String) { if V3.isHex32(id) { syncBy = id } }

    static func nowMS() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

    static func writeStamp(oldRev: Int64?) -> (Int64, String) {
        (PinSyncCore.localRev(nowMS: nowMS(), oldRev: oldRev ?? 0), syncBy)
    }

    /// The PinSync record id for a local item (§18.4).
    private func syncID(_ p: PinnedItem) -> String {
        p.syncID ?? p.id.uuidString.lowercased()
    }

    private func gid(for groupName: String) -> String {
        if groupName == Self.commonGroupName { return PinSyncCore.groupCommon }
        if groupName == Self.secretGroupName { return PinSyncCore.groupSecret }
        return group(named: groupName)?.id.uuidString.lowercased() ?? PinSyncCore.groupCommon
    }

    /// The full replica state — live records plus tombstones (§18.4).
    func syncState() -> PinSyncCore.State {
        var s = PinSyncCore.State(g: groupTombs, i: itemTombs, floorC: floorC, floorK: floorK)
        for g in groups where !g.isBuiltIn {
            var r = PinSyncCore.Group()
            r.id = g.id.uuidString.lowercased()
            r.rev = g.rev ?? 1; r.by = g.by ?? Self.syncBy
            r.name = g.name; r.color = g.colorHex.uppercased(); r.ord = g.ord ?? 0
            if PinSyncCore.valid(r) { s.g.append(r) }
        }
        for p in items {
            var r = PinSyncCore.Item()
            r.id = syncID(p)
            r.rev = p.rev ?? 1; r.by = p.by ?? Self.syncBy
            r.gid = p.storedGid ?? gid(for: p.groupName)
            r.title = p.title; r.text = p.text
            r.secret = p.syncSecret ?? isSecret(p)
            r.src = p.source ?? ""
            r.cat = p.cat ?? Int64(p.createdAt.timeIntervalSince1970 * 1000)
            r.ord = p.ord ?? r.cat
            if r.gid == PinSyncCore.groupSecret { r.secret = true }
            if PinSyncCore.valid(r) { s.i.append(r) }
        }
        return PinSyncCore.sorted(s)
    }

    /// Installs a merged replica (PinSyncCore.applyBatch result) (§18.4-6).
    func applySync(_ s: PinSyncCore.State) {
        applyingSync = true
        defer { applyingSync = false }
        cache.removeAll()
        groupTombs = s.g.filter { $0.del }
        itemTombs = s.i.filter { $0.del }
        floorC = s.floorC; floorK = s.floorK
        var groups: [PinGroup] = Self.defaultGroups
        var nameByGid: [String: String] = [:]
        for r in s.g where !r.del {
            guard let u = UUID(uuidString: r.id) else { continue }
            var g = PinGroup(id: u, name: r.name, color: .slate, isBuiltIn: false)
            g.colorHex = r.color; g.rev = r.rev; g.by = r.by; g.ord = r.ord
            groups.append(g); nameByGid[r.id] = r.name
        }
        self.groups = groups.sorted { $0.isBuiltIn == $1.isBuiltIn ? ($0.ord ?? 0) < ($1.ord ?? 0) : $0.isBuiltIn }
        // Reuse local card identities for records we already hold, so
        // applySync never churns SwiftUI identities.
        let localByRecord = Dictionary(items.map { (syncID($0), $0.id) }, uniquingKeysWith: { a, _ in a })
        var its: [PinnedItem] = []
        for r in s.i where !r.del {
            let u = localByRecord[r.id] ?? UUID(uuidString: r.id) ?? UUID()
            var p = PinnedItem(id: u, title: r.title, text: r.text,
                               groupName: Self.commonGroupName, source: r.src.isEmpty ? nil : r.src,
                               createdAt: Date(timeIntervalSince1970: Double(r.cat) / 1000))
            p.rev = r.rev; p.by = r.by; p.cat = r.cat; p.ord = r.ord; p.syncSecret = r.secret
            p.syncID = r.id == u.uuidString.lowercased() ? nil : r.id
            let eff = PinSyncCore.effectiveGid(s, r)
            if eff == PinSyncCore.groupSecret { p.groupName = Self.secretGroupName }
            else if eff != PinSyncCore.groupCommon, let n = nameByGid[eff] { p.groupName = n }
            else if r.gid != eff { p.storedGid = r.gid }
            its.append(p)
        }
        items = its.sorted { ($0.ord ?? 0) > ($1.ord ?? 0) }
        persist()
    }

    /// Diff of `incoming` against the live model; used by the transport to
    /// merge then write back via `applySync` (§18.5, §18.9).
    @discardableResult
    func mergeSync(_ incoming: PinSyncCore.State, kEnabled: Bool,
                   deletionWindow: inout [PinSyncCore.DeletionEvent]) throws -> PinSyncCore.BatchResult {
        guard !isLocked else { throw PinSyncCore.VaultError.locked }
        let r = PinSyncCore.applyBatchWindowed(local: syncState(), incoming, nowMS: Self.nowMS(),
                                              kEnabled: kEnabled, window: &deletionWindow)
        applySync(r.state)
        return r
    }

    // MARK: - `.pcvault` export / import (§18.13)

    /// Encrypted `.pcvault` of every live record (scopes actually in use).
    func exportVault(passphrase: String) async throws -> Data {
        let s = syncState()
        var scopes = [PinSyncCore.scopeCommon]
        if s.i.contains(where: { $0.secret && !$0.del }) { scopes.append(PinSyncCore.scopeSecret) }
        let plain = PinSyncCore.VaultPlain(v: 1, exported_at: Int64(Date().timeIntervalSince1970),
                                           sc: scopes, g: s.g.filter { !$0.del }, i: s.i.filter { !$0.del })
        return try await PinSyncCore.runVaultWork {
            try PinSyncCore.exportVault(plain, passphrase: passphrase)
        }
    }

    /// Decrypts and merges a `.pcvault`; format vs passphrase errors are
    /// distinguishable via `PinSyncCore.VaultError`.
    func importVault(from url: URL, passphrase: String) async throws {
        guard !isLocked else { throw PinSyncCore.VaultError.locked }
        let plain = try await PinSyncCore.runVaultWork {
            try PinSyncCore.importVault(PinSyncCore.readVaultFile(url), passphrase: passphrase)
        }
        try mergeVault(plain)
    }

    func mergeVault(_ plain: PinSyncCore.VaultPlain) throws {
        guard !isLocked else { throw PinSyncCore.VaultError.locked }
        try validateVaultImport(plain, checkCombinedCapacity: false)
        let result = PinSyncCore.applyBatch(local: syncState(), PinSyncCore.State(g: plain.g, i: plain.i),
                                            nowMS: Self.nowMS(), kEnabled: true)
        guard !result.triggered else { throw PinSyncCore.VaultError.bulkDelete }
        try validateVaultImport(plain)
        applySync(result.state)
    }

    func validateVaultImport(_ plain: PinSyncCore.VaultPlain, checkCombinedCapacity: Bool = true) throws {
        let scopes = Set(plain.sc)
        guard plain.v == 1, !scopes.isEmpty,
              scopes.isSubset(of: [PinSyncCore.scopeCommon, PinSyncCore.scopeSecret]),
              plain.g.allSatisfy({ !$0.del && PinSyncCore.valid($0) && scopes.contains(PinSyncCore.scopeCommon) }),
              plain.i.allSatisfy({ !$0.del && PinSyncCore.valid($0) &&
                  scopes.contains($0.secret ? PinSyncCore.scopeSecret : PinSyncCore.scopeCommon) })
        else { throw PinSyncCore.VaultError.format }
        let localGroups = customGroups.map { $0.id.uuidString.lowercased() }
        let localItems = items.map(syncID)
        guard plain.g.count <= PinSyncCore.maxGroups, plain.i.count <= PinSyncCore.maxItems,
              !checkCombinedCapacity || (Set(localGroups + plain.g.map(\.id)).count <= PinSyncCore.maxGroups &&
                  Set(localItems + plain.i.map(\.id)).count <= PinSyncCore.maxItems)
        else { throw PinSyncCore.VaultError.capacity }
    }

    // MARK: - Vault v2 actions & retention

    /// 「新建空库（旧文件改名保留）」: quarantines every vault file and
    /// starts fresh — the ONLY path that quarantines (v2 contract).
    func resetVault() {
        vault?.quarantine()
        groups = Self.defaultGroups
        items = []
        groupTombs = []; itemTombs = []; floorC = 0; floorK = 0; cache.removeAll()
        isLocked = false; lockReason = nil; lockKind = nil
        persist()
    }

    /// 「从备份恢复」: copies the latest daily backup over the data file.
    @discardableResult
    func restoreLatestBackup() -> Bool {
        guard let vault, let bak = vault.latestBackup() else { return false }
        let fm = FileManager.default
        try? fm.removeItem(at: vault.dataURL)
        do { try fm.copyItem(at: bak, to: vault.dataURL) } catch { return false }
        isLocked = false; lockReason = nil; lockKind = nil
        load()
        return !isLocked
    }

    /// 「重试」: re-runs the guarded load without touching the file.
    func retryUnlock() {
        isLocked = false; lockReason = nil; lockKind = nil
        load()
    }

    /// 安全擦除本机常驻库: wipes v2/v1/backups/keys, clears the model and
    /// turns local PinSync off.
    func secureWipe() {
        vault?.wipeAll()
        groups = Self.defaultGroups
        items = []
        groupTombs = []; itemTombs = []; floorC = 0; floorK = 0; cache.removeAll()
        isLocked = false; lockReason = nil; lockKind = nil
        let d = UserDefaults.standard
        d.set(false, forKey: PolaSettings.K.pinSyncSecrets)
        d.set(false, forKey: PolaSettings.K.pinSyncCommon)
    }

    /// Drops every scope-"k" record locally — used when this device is
    /// kicked while secret sync is enabled. Not propagated.
    func wipeSecretScope() {
        items.removeAll { isSecret($0) && ($0.syncSecret ?? false || $0.groupName == Self.secretGroupName) }
        itemTombs.removeAll { $0.secret }
        floorK = 0
        cache.removeAll()
        persist()
    }

    /// 保留策略, applied on app startup BEFORE the vault is first loaded.
    enum RetentionPolicy: Int {
        case keep = 0            // 保留（默认）
        case clearOnLaunch = 1   // 每次启动清空
        case clearOnUpgrade = 2  // 版本升级后清空
        static let defaultsKey = "pin.retention"
        static let versionKey = "pin.retention.lastVersion"
    }

    static func applyRetentionPolicy(defaults: UserDefaults = .standard) {
        let mode = RetentionPolicy(rawValue: defaults.integer(forKey: RetentionPolicy.defaultsKey)) ?? .keep
        var wipe = mode == .clearOnLaunch
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
        if mode == .clearOnUpgrade, defaults.string(forKey: RetentionPolicy.versionKey) != nil,
           defaults.string(forKey: RetentionPolicy.versionKey) != v { wipe = true }
        defaults.set(v, forKey: RetentionPolicy.versionKey)
        if wipe { PinboardVault().wipeAll() }
    }
}
