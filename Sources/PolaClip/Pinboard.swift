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
        case .coral: return "珊瑚"
        case .vermilion: return "朱红"
        case .amber: return "琥珀"
        case .cobalt: return "钴蓝"
        case .emerald: return "翡翠"
        case .violet: return "紫罗兰"
        case .slate: return "石板"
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
    var dataURL: URL { directory.appendingPathComponent("pinboard.enc") }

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
    enum VaultError: Error { case badKey, keyUnavailable, io(String) }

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
        try Self.writeSecure(sealed, to: dataURL)
    }

    /// nil when nothing has been saved yet. Throws when the file exists but
    /// cannot be opened (wrong key, corrupt).
    func load() throws -> PinboardSnapshot? {
        guard FileManager.default.fileExists(atPath: dataURL.path) else { return nil }
        let sealed = try Data(contentsOf: dataURL)
        let key = try loadOrCreateKey()
        let json = try AES.GCM.open(try AES.GCM.SealedBox(combined: sealed), using: key)
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .secondsSince1970
        return try dec.decode(PinboardSnapshot.self, from: json)
    }

    /// Moves an unreadable vault aside instead of overwriting it.
    func quarantine() {
        let stamp = Int(Date().timeIntervalSince1970)
        let fm = FileManager.default
        for url in [dataURL, keyURL] where fm.fileExists(atPath: url.path) {
            try? fm.moveItem(at: url, to: url.appendingPathExtension("unreadable-\(stamp)"))
        }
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
    private(set) var isLocked = false
    private var cache: [UUID: (PinnedItem, ClipItem)] = [:]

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
            } catch {
                log.error("pinboard unreadable, starting fresh: \(String(describing: error), privacy: .public)")
                vault.quarantine()
            }
        }
        groups = snap?.groups ?? []
        items = snap?.items ?? []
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
        cache = cache.filter { id, _ in items.contains { $0.id == id } }
        guard let vault, !isLocked else { return }
        do { try vault.save(PinboardSnapshot(groups: groups, items: items)) } catch {
            log.error("pinboard save failed: \(String(describing: error), privacy: .public)")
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
        guard !n.isEmpty, group(named: n) == nil, n != "最近" else { return nil }
        let g = PinGroup(name: n, color: color)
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
        for i in items.indices where items[i].groupName == old { items[i].groupName = n }
        persist()
        return true
    }

    func recolorGroup(_ id: UUID, to color: PinColor) {
        guard let idx = groups.firstIndex(where: { $0.id == id }) else { return }
        groups[idx].colorHex = color.hex
        cache.removeAll()
        persist()
    }

    /// Custom groups only; their items fall back into 常用.
    @discardableResult
    func deleteGroup(_ id: UUID) -> Bool {
        guard let idx = groups.firstIndex(where: { $0.id == id }), !groups[idx].isBuiltIn else { return false }
        let name = groups.remove(at: idx).name
        for i in items.indices where items[i].groupName == name { items[i].groupName = Self.commonGroupName }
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
            items.insert(existing, at: 0)
            persist()
            return existing
        }
        var t = Self.cleanTitle(title)
        if t.isEmpty { t = Self.suggestedTitle(text: text, source: source, secret: isSecret(text: text, group: groupName)) }
        let item = PinnedItem(title: t, text: text, groupName: groupName, source: source)
        items.insert(item, at: 0)
        persist()
        return item
    }

    @discardableResult
    func rename(_ id: UUID, title: String) -> Bool {
        let t = Self.cleanTitle(title)
        guard !t.isEmpty, let idx = items.firstIndex(where: { $0.id == id }) else { return false }
        items[idx].title = t
        persist()
        return true
    }

    @discardableResult
    func move(_ id: UUID, to groupName: String) -> Bool {
        guard group(named: groupName) != nil, let idx = items.firstIndex(where: { $0.id == id }) else { return false }
        guard items[idx].groupName != groupName else { return true }
        var it = items.remove(at: idx)
        it.groupName = groupName
        items.insert(it, at: 0)
        persist()
        return true
    }

    func updateText(_ id: UUID, text: String) {
        guard !text.isEmpty, let idx = items.firstIndex(where: { $0.id == id }) else { return }
        items[idx].text = text
        persist()
    }

    func remove(_ id: UUID) {
        items.removeAll { $0.id == id }
        persist()
    }

    // MARK: Secrets & titles

    /// Items in 密钥 are always secrets; elsewhere the usual detector decides.
    func isSecret(text: String, group groupName: String) -> Bool {
        groupName == Self.secretGroupName || Secrets.isSecret(text)
    }

    func isSecret(_ item: PinnedItem) -> Bool { isSecret(text: item.text, group: item.groupName) }

    /// The default title of a secret entry: carries no part of the secret.
    static let secretTitle = "密钥条目"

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
        if line.isEmpty { return source ?? "常驻条目" }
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
                            sender: ClipSender(name: "常驻", id: nil, platform: "macos"),
                            isRemote: false, sourceApp: p.source,
                            contentHash: ClipStore.hash(Data(p.text.utf8), kind: "pin"), date: p.createdAt,
                            id: p.id, title: p.title, pinGroup: p.groupName,
                            pinColorHex: group(named: p.groupName)?.colorHex)
        cache[p.id] = (p, clip)
        return clip
    }

    func clipItems(in groupName: String) -> [ClipItem] { items(in: groupName).map(clipItem(for:)) }
}
