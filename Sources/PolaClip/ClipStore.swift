import AppKit
import CryptoKit
import SwiftUI

/// Where a card came from, which colours its film sprockets.
enum SourcePlatform: String, CaseIterable {
    case mac, windows, iphone, android, web, other

    init(platform: String?, deviceName: String = "") {
        switch platform?.lowercased() {
        case "macos", "mac": self = .mac
        case "windows", "win": self = .windows
        case "ios", "iphone", "ipad": self = .iphone
        case "android": self = .android
        case "web": self = .web
        default: self = .other
        }
    }

    /// Short label for the device ports bar.
    func label(deviceName: String) -> String {
        switch self {
        case .mac: return "Mac"
        case .windows: return "Win"
        case .iphone: return "iPhone"
        case .android: return deviceName.lowercased().contains("fold") ? "Fold" : "Android"
        case .web: return "Web"
        case .other: return deviceName.isEmpty ? L10n.tr("设备") : deviceName
        }
    }

    var symbol: String {
        switch self {
        case .mac: return "laptopcomputer"
        case .windows: return "pc"
        case .iphone: return "iphone"
        case .android: return "rectangle.portrait.on.rectangle.portrait"
        case .web: return "globe"
        case .other: return "bolt.horizontal"
        }
    }

    /// Mac silver, Win cyan, iPhone pearl, Fold/Android purple.
    var sprocketColor: Color {
        switch self {
        case .mac: return Color(red: 0.78, green: 0.80, blue: 0.84)
        case .windows: return Color(red: 0.13, green: 0.83, blue: 0.93)
        case .iphone: return Color(red: 0.95, green: 0.93, blue: 0.89)
        case .android: return Color(red: 0.65, green: 0.55, blue: 0.98)
        case .web: return Color(red: 0.98, green: 0.75, blue: 0.30)
        case .other: return Color.gray
        }
    }
}

struct ClipSender: Equatable {
    var name: String
    var id: String?
    var platform: String?

    var key: String { (id?.isEmpty == false ? id! : name) }
    var sourcePlatform: SourcePlatform { SourcePlatform(platform: platform, deviceName: name) }
}

enum ClipKind: String {
    case text, image, link, secret
}

/// One card in the drawer.
@MainActor
final class ClipItem: ObservableObject, Identifiable {
    let id: UUID
    let kind: ClipKind
    let text: String?
    /// The rich forms copied alongside the text (memory only, capped by
    /// `RichText.maxBytes`), so 复制原文（含原格式） can put them back.
    let rtfData: Data?
    let htmlData: Data?
    let imageURL: URL?
    let imageSize: CGSize
    var date: Date
    var sender: ClipSender
    var isRemote: Bool
    let sourceApp: String?
    let contentHash: String
    /// When the card arrived; drives the 0.38 s developing animation.
    let arrivedAt: Date
    /// 常驻分组 cards: the readable title, the group and its colour.
    let title: String?
    let pinGroup: String?
    let pinColorHex: String?
    var isPinned: Bool { pinGroup != nil }

    @Published var syncing = false
    @Published var copiedAt: Date?

    init(kind: ClipKind, text: String?, imageURL: URL?, imageSize: CGSize = .zero, sender: ClipSender,
         isRemote: Bool, sourceApp: String? = nil, contentHash: String, date: Date = Date(),
         id: UUID = UUID(), title: String? = nil, pinGroup: String? = nil, pinColorHex: String? = nil,
         rtfData: Data? = nil, htmlData: Data? = nil) {
        self.rtfData = rtfData?.isEmpty == false ? rtfData : nil
        self.htmlData = htmlData?.isEmpty == false ? htmlData : nil
        self.id = id
        self.title = title
        self.pinGroup = pinGroup
        self.pinColorHex = pinColorHex
        self.kind = kind
        self.text = text
        self.imageURL = imageURL
        self.imageSize = imageSize
        self.sender = sender
        self.isRemote = isRemote
        self.sourceApp = sourceApp
        self.contentHash = contentHash
        self.date = date
        self.arrivedAt = date
    }

    var link: URL? { kind == .link ? ClipStore.link(in: text ?? "") : nil }

    /// A text card that also carries its original RTF / HTML formatting.
    var hasRichText: Bool { kind == .text && (rtfData != nil || htmlData != nil) }

    /// A text card whose text reads as Markdown.
    var looksLikeMarkdown: Bool { kind == .text && MarkdownStripper.looksLikeMarkdown(text ?? "") }

    /// True when the card should still be concealed as a secret (auto-detected unless
    /// overridden via 「这不是密码」, or manually marked as secret via 「标记为密文」).
    var isEffectiveSecret: Bool {
        if pinGroup == Pinboard.secretGroupName { return true }
        guard kind != .image, let text, !text.isEmpty else { return false }
        if PolaSettings.shared.isForcedSecret(text) { return true }
        guard kind == .secret else { return false }
        return !PolaSettings.shared.isNotSecret(text)
    }

    /// True when a secret card can be switched back to normal plaintext display.
    var canMarkNotSecret: Bool {
        kind != .image && pinGroup != Pinboard.secretGroupName && text?.isEmpty == false && isEffectiveSecret
    }

    /// True when a normal text / link card can be manually concealed as a secret.
    var canMarkAsSecret: Bool {
        kind != .image && pinGroup != Pinboard.secretGroupName && text?.isEmpty == false && !isEffectiveSecret
    }

    /// Text shown on the card and in previews: secrets masked unless revealed or marked not-secret.
    var displayText: String {
        guard let text else { return "" }
        if isEffectiveSecret { return Secrets.conceal(text) }
        if kind == .secret { return text }
        return Secrets.mask(text).0
    }
}

/// The formatted forms of a copied text, kept lean: together at most
/// `maxBytes`, RTF first (what Mac apps paste best), then HTML if it fits.
struct RichText: Equatable {
    var rtf: Data?
    var html: Data?

    static let none = RichText()
    static let maxBytes = 2 * 1024 * 1024

    static func capped(rtf: Data?, html: Data?, limit: Int = maxBytes) -> RichText {
        var budget = limit
        var out = RichText()
        if let rtf, !rtf.isEmpty, rtf.count <= budget { out.rtf = rtf; budget -= rtf.count }
        if let html, !html.isEmpty, html.count <= budget { out.html = html }
        return out
    }
}

/// The drawer's cards. Nothing outlives the app: texts live in memory and
/// images are scratch files in the PolaClip temp folder, wiped on launch and
/// on quit. One-time codes never get here at all.
@MainActor
final class ClipStore: ObservableObject {
    static let shared = ClipStore(limit: 60)

    @Published private(set) var items: [ClipItem] = []
    /// Remote cards that arrived while the drawer was closed.
    @Published var unreadRemote = 0

    var limit: Int
    var drawerIsOpen = false

    init(limit: Int) {
        self.limit = limit
    }

    static var clipsFolder: URL { AppIdentity.cacheDir.appendingPathComponent("Clips", isDirectory: true) }

    static func wipeCache() {
        try? FileManager.default.removeItem(at: AppIdentity.cacheDir)
    }

    static func hash(_ data: Data, kind: String) -> String {
        var h = SHA256()
        h.update(data: Data(kind.utf8))
        h.update(data: Data([0]))
        h.update(data: data)
        return h.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func link(in text: String) -> URL? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.contains(where: \.isWhitespace),
              let url = URL(string: t), ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              url.host != nil else { return nil }
        return url
    }

    static func classify(_ text: String) -> ClipKind {
        if link(in: text) != nil { return .link }
        if Secrets.isSecret(text) { return .secret }
        return .text
    }

    // MARK: Adding

    /// Normalizes line endings and outer whitespace/newlines so cutting & pasting the
    /// same text across editors (e.g. a trailing newline added by a webview) deduplicates cleanly.
    static func normalizedTextForHash(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @discardableResult
    func addText(_ text: String, sender: ClipSender, isRemote: Bool, sourceApp: String? = nil,
                 rich: RichText = .none) -> ClipItem? {
        let normalized = Self.normalizedTextForHash(text)
        guard !normalized.isEmpty else { return nil }
        let hash = Self.hash(Data(normalized.utf8), kind: "text")
        if let existing = bringToTopIfPresent(hash, sender: sender, isRemote: isRemote, promoteOlderRemoteText: true) { return existing }
        let kind = Self.classify(text)
        // Secrets and links never keep a formatted copy.
        let keep = kind == .text ? rich : .none
        let item = ClipItem(kind: kind, text: text, imageURL: nil, sender: sender,
                            isRemote: isRemote, sourceApp: sourceApp, contentHash: hash,
                            rtfData: keep.rtf, htmlData: keep.html)
        insert(item)
        return item
    }

    static let portableDragExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp"]

    /// Header sniff. WeChat's Mac clipboard is often big-endian TIFF; that must
    /// not fall through to the `.png` fallback or drag targets decode an empty file.
    static func magicExtension(_ data: Data) -> String? {
        guard data.count >= 4 else { return nil }
        let b = [UInt8](data.prefix(12))
        if b.count >= 8, b[0] == 0x89, b[1] == 0x50, b[2] == 0x4E, b[3] == 0x47 { return "png" }
        if b.count >= 3, b[0] == 0xFF, b[1] == 0xD8, b[2] == 0xFF { return "jpg" }
        if b.count >= 6, b[0] == 0x47, b[1] == 0x49, b[2] == 0x46, b[3] == 0x38 { return "gif" }
        if b.count >= 12, b[0] == 0x52, b[1] == 0x49, b[2] == 0x46, b[3] == 0x46,
           b[8] == 0x57, b[9] == 0x45, b[10] == 0x42, b[11] == 0x50 { return "webp" }
        if b[0] == 0x49, b[1] == 0x49, b[2] == 0x2A, b[3] == 0x00 { return "tiff" }
        if b[0] == 0x4D, b[1] == 0x4D, b[2] == 0x00, b[3] == 0x2A { return "tiff" }
        return nil
    }

    static func detectedImageExtension(for data: Data, fallback: String = "png") -> String {
        magicExtension(data) ?? fallback
    }

    /// Bytes written into the clip folder. Chat apps trust the extension, so TIFF
    /// copied from WeChat is stored as a real PNG instead of a `.png` label.
    static func storagePayload(data: Data, ext: String) -> (data: Data, ext: String) {
        if let magic = magicExtension(data), portableDragExtensions.contains(magic) {
            return (data, magic == "jpeg" ? "jpg" : magic)
        }
        if let png = ClipboardWatcher.pngData(data) {
            return (png, "png")
        }
        return (data, magicExtension(data) ?? ext)
    }

    /// Drag and copy must hand out a file whose bytes match its extension.
    /// A mismatched file is rewritten once beside the original; the fast path
    /// only reads a 16-byte header.
    static func portableDragFile(for url: URL) -> URL {
        let header = fileHeader(url) ?? Data()
        let magic = magicExtension(header)
        let ext = url.pathExtension.lowercased()
        if let magic, portableDragExtensions.contains(magic),
           magic == ext || (magic == "jpg" && ext == "jpeg") {
            return url
        }
        let dest = url.deletingPathExtension().appendingPathExtension("drag.png")
        if magicExtension(fileHeader(dest) ?? Data()) == "png" {
            return dest
        }
        guard let raw = try? Data(contentsOf: url), let png = ClipboardWatcher.pngData(raw) else { return url }
        do { try png.write(to: dest, options: .atomic) } catch { return url }
        return dest
    }

    private static func fileHeader(_ url: URL) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        return try? handle.read(upToCount: 16)
    }

    @discardableResult
    func addImage(data: Data, sender: ClipSender, isRemote: Bool, ext: String = "png", identity: ImageIdentity) -> ClipItem? {
        guard !data.isEmpty else { return nil }
        let hash = identity.hash
        if let existing = bringToTopIfPresent(hash, sender: sender, isRemote: isRemote, promoteOlderRemoteText: false) { return existing }
        let dir = Self.clipsFolder
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let payload = Self.storagePayload(data: data, ext: ext)
        let url = dir.appendingPathComponent("PolaClip \(Self.stamp()) \(UUID().uuidString.prefix(4))").appendingPathExtension(payload.ext)
        do { try payload.data.write(to: url, options: .atomic) } catch {
            log.error("could not save image: \(error.localizedDescription, privacy: .public)")
            return nil
        }
        let size = identity.size
        let resolvedSize = (size.width > 0 && size.height > 0) ? size : (NSImage(data: data)?.size ?? .zero)
        let item = ClipItem(kind: .image, text: nil, imageURL: url, imageSize: resolvedSize, sender: sender,
                            isRemote: isRemote, contentHash: hash)
        if Thumbnails.cachedImage(for: url, maxPixel: 720) == nil {
            Thumbnails.prewarm(urls: [url], maxPixel: 720)
        }
        insert(item)
        return item
    }

    @discardableResult
    func addImageFile(_ url: URL, identity: ImageIdentity, sender: ClipSender, isRemote: Bool = false) -> ClipItem? {
        if let existing = bringToTopIfPresent(identity.hash, sender: sender, isRemote: isRemote, promoteOlderRemoteText: false) { return existing }
        let item = ClipItem(kind: .image, text: nil, imageURL: url, imageSize: identity.size, sender: sender,
                            isRemote: isRemote, contentHash: identity.hash)
        insert(item)
        return item
    }

    /// Adds what the sync router accepted. One-time codes and everything
    /// ignored are dropped here by design.
    @discardableResult
    func ingest(decision: IncomingDecision, sender: ClipSender, imageData: Data? = nil, imageIdentity: ImageIdentity? = nil) -> ClipItem? {
        switch decision {
        case .text(let t): return addText(t, sender: sender, isRemote: true)
        case .image:
            guard let imageData, let imageIdentity else { return nil }
            return addImage(data: imageData, sender: sender, isRemote: true, identity: imageIdentity)
        case .otp, .ignoreSelf, .ignoreNotForMe, .ignoreBlocked, .ignoreEmpty:
            return nil
        }
    }

    func remove(_ item: ClipItem) {
        items.removeAll { $0.id == item.id }
        deleteFileIfOwned(item)
    }

    func clear() {
        for item in items { deleteFileIfOwned(item) }
        items.removeAll()
        unreadRemote = 0
    }

    /// Removes ephemeral (non-pinned) recent items older than `cutoff` and cleans up owned temp files.
    @discardableResult
    func pruneExpired(olderThan cutoff: Date) -> Int {
        let expired = items.filter { !$0.isPinned && $0.date < cutoff }
        guard !expired.isEmpty else { return 0 }
        let expiredIDs = Set(expired.map(\.id))
        for item in expired { deleteFileIfOwned(item) }
        items.removeAll { expiredIDs.contains($0.id) }
        return expired.count
    }

    func item(id: UUID) -> ClipItem? { items.first { $0.id == id } }

    /// The demo stage: replaces the strip with ready-made cards (leftmost
    /// first), without dedup, the history limit or the unread count.
    func seed(_ cards: [ClipItem]) {
        for item in items where !cards.contains(where: { $0.id == item.id || $0.imageURL == item.imageURL }) {
            deleteFileIfOwned(item)
        }
        items = cards
        unreadRemote = 0
    }

    private static let stampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return f
    }()

    private func insert(_ item: ClipItem) {
        items.insert(item, at: 0)
        if item.isRemote && !drawerIsOpen { unreadRemote += 1 }
        while items.count > limit {
            // Invariant: evict the oldest unpinned card first so pinned cards and their
            // owned image files are never silently destroyed by recent copy bursts.
            if let victimIdx = items.lastIndex(where: { !$0.isPinned }) {
                let dropped = items.remove(at: victimIdx)
                deleteFileIfOwned(dropped)
            } else {
                let dropped = items.removeLast()
                deleteFileIfOwned(dropped)
            }
        }
    }

    private func bringToTopIfPresent(_ hash: String, sender: ClipSender, isRemote: Bool, promoteOlderRemoteText: Bool = false) -> ClipItem? {
        guard let idx = items.firstIndex(where: { $0.contentHash == hash }) else { return nil }
        let item = items.remove(at: idx)
        let now = Date()
        let age = now.timeIntervalSince(item.date)
        item.date = now
        if promoteOlderRemoteText && !isRemote && !item.isPinned && (!item.isRemote || age > 15) {
            item.isRemote = false
            item.sender = sender
        }
        items.insert(item, at: 0)
        return item
    }

    private func deleteFileIfOwned(_ item: ClipItem) {
        guard let url = item.imageURL,
              url.standardizedFileURL.path.hasPrefix(Self.clipsFolder.standardizedFileURL.path + "/") else { return }
        try? FileManager.default.removeItem(at: url)
    }

    private static func stamp() -> String {
        stampFormatter.string(from: Date())
    }
}
