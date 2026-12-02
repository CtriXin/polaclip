import AppKit
import CryptoKit
import ImageIO

/// The system clipboard, wrapped for one-time codes: writes are marked
/// concealed and transient (nspasteboard.org), so clipboard managers,
/// Clipline included, leave them out of their history.
final class SystemEphemeralPasteboard: EphemeralPasteboard {
    var changeCount: Int { AppIdentity.pasteboard.changeCount }

    func writeConcealed(_ string: String) -> Int {
        let pb = AppIdentity.pasteboard
        pb.clearContents()
        pb.declareTypes([.string, ClipboardWatcher.concealedType, ClipboardWatcher.transientType], owner: nil)
        pb.setString(string, forType: .string)
        pb.setString("", forType: ClipboardWatcher.concealedType)
        pb.setString("", forType: ClipboardWatcher.transientType)
        let count = pb.changeCount
        MainActor.assumeIsolated { ClipboardWatcher.ownChangeCount = count }
        return count
    }

    func clearContents() {
        AppIdentity.pasteboard.clearContents()
        MainActor.assumeIsolated { ClipboardWatcher.ownChangeCount = AppIdentity.pasteboard.changeCount }
    }
}

/// How a text card goes back onto the clipboard.
enum CopyMode: Equatable {
    /// Only the raw `.string`.
    case plain
    /// The original RTF / HTML alongside the `.string`.
    case rich
    /// `MarkdownStripper.strip(text)` as the `.string`.
    case stripMarkdown
    /// High-fidelity Markdown converted from captured HTML/RTF rich text or TSV table.
    case toMarkdown
}

/// Tracks hashes of recently received remote-sync items so macOS Universal Clipboard,
/// iCloud Desktop sync, or clipboard-manager rewrites cannot echo a remote clip back
/// as a local capture (which would erroneously play the shutter sound and re-upload).
struct RemoteArrivalSuppression {
    private var entries: [String: TimeInterval] = [:]
    let ttl: TimeInterval

    init(ttl: TimeInterval = 30) {
        self.ttl = ttl
    }

    mutating func record(_ hash: String, now: TimeInterval) {
        guard !hash.isEmpty else { return }
        prune(now: now)
        entries[hash] = now + ttl
    }

    mutating func contains(_ hash: String, now: TimeInterval) -> Bool {
        guard !hash.isEmpty else { return false }
        prune(now: now)
        guard let expiry = entries[hash] else { return false }
        return now <= expiry
    }

    mutating func clear() {
        entries.removeAll()
    }

    private mutating func prune(now: TimeInterval) {
        entries = entries.filter { $0.value >= now }
    }
}

/// Polls the general pasteboard (macOS has no change notification) and puts
/// what is copied into the drawer.
@MainActor
final class ClipboardWatcher {
    nonisolated static let concealedType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
    nonisolated static let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
    /// Marker placed on pasteboard writes performed by remote sync (`remoteAutoWriteClipboard`)
    /// so PolaClip never mistakes its own synced write for a local manual copy.
    nonisolated static let remoteSyncMarkerType = NSPasteboard.PasteboardType("com.polaclip.RemoteSyncWrite")

    /// Set when PolaClip writes the pasteboard itself, so copying a card
    /// back does not add it a second time.
    static var ownChangeCount = -1
    /// True while the temporary Secret Inspector sheet is open: even manual mouse-selection
    /// `⌘C` inside the inspector will never be recorded into 「最近」 or synced to other devices.
    static var suppressSecretInspectorCapture = false
    /// Recent remote-sync content hashes suppressed from local capture & shutter sound.
    static var remoteSuppression = RemoteArrivalSuppression(ttl: 30)

    /// A text or PNG this Mac copied, for outbound sync.
    var onCaptured: ((String?, Data?, ClipItem?) -> Void)?
    var isEnabled: () -> Bool = { true }
    var excludedApps: () -> [String] = { [] }

    private let store: ClipStore
    private var timer: Timer?
    private var lastCount = AppIdentity.pasteboard.changeCount
    private var lastImageHash: String?
    private var promisedRetryWorkItem: DispatchWorkItem?

    nonisolated private static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "heic", "tif", "tiff", "gif", "webp", "bmp", "avif"]
    /// Raw raster image pasteboard types beyond `.png` and `.tiff` commonly written by
    /// Feishu/Lark, Chromium, Electron, WeChat, and Safari.
    nonisolated static let extraImagePasteboardTypes: [NSPasteboard.PasteboardType] = [
        NSPasteboard.PasteboardType("public.jpeg"),
        NSPasteboard.PasteboardType("org.webmproject.webp"),
        NSPasteboard.PasteboardType("public.webp"),
        NSPasteboard.PasteboardType("public.avif"),
        NSPasteboard.PasteboardType("public.jpeg-2000"),
        NSPasteboard.PasteboardType("com.compuserve.gif"),
        NSPasteboard.PasteboardType("public.heic"),
        NSPasteboard.PasteboardType("com.microsoft.bmp"),
    ]
    /// Any UTI declaring that the pasteboard carries (or promises) an image payload.
    nonisolated static let promisedImageTypeRawValues: Set<String> = Set([
        NSPasteboard.PasteboardType.png.rawValue,
        NSPasteboard.PasteboardType.tiff.rawValue,
        "Apple PNG pasteboard type",
        "NeXT TIFF v4.0 pasteboard type",
    ] + extraImagePasteboardTypes.map(\.rawValue))

    nonisolated static func declaresImageType(types: Set<String>) -> Bool {
        !types.isDisjoint(with: promisedImageTypeRawValues)
    }
    /// Copying >4 image files at once in Finder is a bulk file operation (moving/copying
    /// folders/batches), not a single clipboard snippet — never choke the main thread or
    /// flood the drawer & E2EE sync with 20+ multi-megabyte PNG re-encodes.
    private static let maxBatchImageFiles = 4
    nonisolated private static let maxAutoSyncImageFileBytes = 20 * 1024 * 1024
    /// Password managers and the like mark what should not be kept.
    private static let skipTypes: Set<String> = [
        "org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType",
        "org.nspasteboard.AutoGeneratedType", "com.agilebits.onepassword",
    ]
    /// Pasteboard type markers written by Apple Universal Clipboard / Handoff or
    /// PolaClip's own remote-sync auto-write. These are remote arrivals, never local
    /// manual copies, so they must never trigger local shutter sound or outbound echo.
    nonisolated static let remoteClipboardTypes: Set<String> = [
        "com.apple.is-remote-clipboard",
        "com.apple.universal-clipboard",
        "com.apple.remote-clipboard",
        "com.apple.handoff",
        "com.polaclip.RemoteSyncWrite",
    ]

    nonisolated static func isRemoteClipboardPasteboard(types: Set<String>) -> Bool {
        !types.isDisjoint(with: remoteClipboardTypes)
    }

    static func recordRemoteHash(_ hash: String, now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        remoteSuppression.record(hash, now: now)
    }

    static func isRecentlyRemoteHash(_ hash: String, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        remoteSuppression.contains(hash, now: now)
    }

    init(store: ClipStore) {
        self.store = store
    }

    func start() {
        stop()
        lastCount = AppIdentity.pasteboard.changeCount
        let t = Timer(timeInterval: 0.06, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() {
        promisedRetryWorkItem?.cancel()
        promisedRetryWorkItem = nil
        timer?.invalidate()
        timer = nil
    }

    private func check() {
        let pb = AppIdentity.pasteboard
        guard pb.changeCount != lastCount else { return }
        lastCount = pb.changeCount
        promisedRetryWorkItem?.cancel()
        promisedRetryWorkItem = nil
        processPasteboard(pb, expectedChangeCount: pb.changeCount, retryAttempt: 0)
    }

    private func schedulePromisedImageRetry(for changeCount: Int, nextAttempt: Int) {
        guard nextAttempt <= 10 else { return }
        promisedRetryWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                let pb = AppIdentity.pasteboard
                guard pb.changeCount == changeCount else { return }
                self.processPasteboard(pb, expectedChangeCount: changeCount, retryAttempt: nextAttempt)
            }
        }
        promisedRetryWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }

    private static func readPasteboardData(_ pb: NSPasteboard, forType type: NSPasteboard.PasteboardType) -> Data? {
        if let d = pb.data(forType: type), !d.isEmpty { return d }
        for item in pb.pasteboardItems ?? [] {
            if let d = item.data(forType: type), !d.isEmpty { return d }
        }
        return nil
    }

    private func processPasteboard(_ pb: NSPasteboard, expectedChangeCount: Int, retryAttempt: Int) {
        guard pb.changeCount != Self.ownChangeCount, isEnabled() else { return }
        if Self.suppressSecretInspectorCapture {
            // User manually copied (⌘C) a substring from the temporary Secret Inspector:
            // never record it in 「最近」 or sync it, and auto-clear the clipboard in 60 s.
            Self.scheduleSecretClear(pasteboard: pb, expected: pb.changeCount)
            return
        }
        let types = Set((pb.types ?? []).map(\.rawValue))
        guard types.isDisjoint(with: Self.skipTypes) else { return }
        guard !Self.isRemoteClipboardPasteboard(types: types) else { return }
        let front = NSWorkspace.shared.frontmostApplication
        if let bid = front?.bundleIdentifier, excludedApps().contains(bid) { return }
        let me = ClipSender(name: CrossSync.shared.deviceName, id: CrossSync.shared.deviceID, platform: "macos")

        // Image file(s) copied in Finder or chat apps (including extension-less cache files
        // written by Feishu/Lark/WeChat): keep file references without blocking the main thread.
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            let localFiles = urls.filter(\.isFileURL)
            if !localFiles.isEmpty && localFiles.count <= Self.maxBatchImageFiles {
                let images = localFiles.filter { Self.isImageFileCandidate($0) }
                if !images.isEmpty {
                    let readable = images.filter(Self.canRead)
                    if !readable.isEmpty {
                        ingestImageFileURLs(readable, sender: me)
                        return
                    }
                    // Unreadable container URL (e.g. WeChat right-click copy without Full Disk Access):
                    // fall through to raw image / HTML data on the same pasteboard!
                }
            } else if localFiles.count > Self.maxBatchImageFiles,
                      localFiles.contains(where: { Self.imageExtensions.contains($0.pathExtension.lowercased()) }) {
                // Bulk multi-image selection in Finder (e.g. 20+ photos): ignore to avoid freezing Mac & flooding history.
                return
            }
        }
        // Image data: a screenshot to the clipboard, or browser "Copy Image" (PNG, TIFF, JPEG, WebP, AVIF, GIF, HEIC, or NSImage).
        // Ignore degenerate tiny spacer images (< 8x8, e.g. 2x1 web/chat tracking pixels) so they
        // never pollute the drawer or hijack accompanying plain text on the same pasteboard.
        let pngTypeFallback = NSPasteboard.PasteboardType("Apple PNG pasteboard type")
        if let rawPNG = Self.readPasteboardData(pb, forType: .png) ?? Self.readPasteboardData(pb, forType: pngTypeFallback) {
            let dims = Self.imageDimensions(data: rawPNG)
            if Self.isUsableClipboardImage(dims) {
                let contentHash = Self.sha256ImageHash(rawPNG)
                guard !Self.isRecentlyRemoteHash(contentHash) else { return }
                let hash = SHA256.hash(data: rawPNG).map { String(format: "%02x", $0) }.joined()
                guard hash != lastImageHash else { return }
                lastImageHash = hash
                let item = store.addImage(data: rawPNG, sender: me, isRemote: false)
                guard item?.isRemote != true else { return }
                onCaptured?(nil, rawPNG, item)
                return
            }
        }
        if let rawExtra = Self.firstUsableExtraImageData(from: pb) {
            ingestRawImageBytesAsync(rawExtra, sender: me)
            return
        }
        let tiffTypeFallback = NSPasteboard.PasteboardType("NeXT TIFF v4.0 pasteboard type")
        if let tiff = Self.readPasteboardData(pb, forType: .tiff) ?? Self.readPasteboardData(pb, forType: tiffTypeFallback),
           tiff.count <= Self.maxAutoSyncImageFileBytes * 3 {
            let dims = Self.imageDimensions(data: tiff)
            if Self.isUsableClipboardImage(dims) {
                ingestRawImageBytesAsync(tiff, sender: me)
                return
            }
        }
        // Browser async/promised image copy (e.g. Chrome/Arc/Safari right-click "Copy Image" on WebP/AVIF/large PNG):
        // The pasteboard declares `public.png` / `public.tiff` as soon as `changeCount` bumps, while the browser
        // finishes transcoding the pixels 80–400ms later. Retry this exact changeCount before falling through.
        if Self.declaresImageType(types: types) && retryAttempt < 10 {
            if let images = pb.readObjects(forClasses: [NSImage.self], options: nil) as? [NSImage],
               let img = images.first,
               Self.isUsableClipboardImage(img.size),
               let tiff = img.tiffRepresentation,
               tiff.count <= Self.maxAutoSyncImageFileBytes * 3 {
                ingestRawImageBytesAsync(tiff, sender: me)
                return
            }
            schedulePromisedImageRetry(for: expectedChangeCount, nextAttempt: retryAttempt + 1)
            return
        }
        // Plain text (skipping pure object-replacement characters `\u{FFFC}` emitted by rich-text image copies).
        // Fall back to `.URL` (`public.url`) when browsers/apps copy a link without populating `.string`.
        let rawString: String? = {
            if let s = pb.string(forType: .string) {
                let cleaned = s.replacingOccurrences(of: "\u{FFFC}", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleaned.isEmpty { return s }
            }
            if let u = pb.string(forType: .URL)?.trimmingCharacters(in: .whitespacesAndNewlines), !u.isEmpty {
                return u
            }
            return nil
        }()
        let cleanedPlain = rawString?
            .replacingOccurrences(of: "\u{FFFC}", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if let text = rawString, !cleanedPlain.isEmpty, text.utf8.count <= 10 * 1024 * 1024 {
            lastImageHash = nil
            let normalized = ClipStore.normalizedTextForHash(text)
            let textHash = ClipStore.hash(Data(normalized.utf8), kind: "text")
            guard !Self.isRecentlyRemoteHash(textHash) else { return }
            let rich = RichText.capped(rtf: Self.boundedData(pb, .rtf), html: Self.boundedData(pb, .html))
            let item = store.addText(text, sender: me, isRemote: false, sourceApp: source(of: pb, front: front), rich: rich)
            guard item?.isRemote != true else { return }
            onCaptured?(text, nil, item)
            return
        }
        // Rich HTML image copy (e.g. Feishu Docs / Feishu chat `⌘C` on an image bubble):
        // falls back to `<img src="data:image/...;base64,...">` or readable `<img src="file://...">`.
        if let html = Self.htmlString(from: pb), let extracted = Self.extractImageFromHTML(html) {
            switch extracted {
            case .inlineBytes(let bytes):
                if Self.isUsableClipboardImage(Self.imageDimensions(data: bytes)) {
                    ingestRawImageBytesAsync(bytes, sender: me)
                    return
                }
            case .localFileURL(let url):
                if Self.canRead(url), Self.isImageFileCandidate(url) {
                    ingestImageFileURLs([url], sender: me)
                    return
                }
            }
        }
        // Final fallback: any other AppKit-readable NSImage representation on the pasteboard.
        if let images = pb.readObjects(forClasses: [NSImage.self], options: nil) as? [NSImage],
           let img = images.first,
           Self.isUsableClipboardImage(img.size),
           let tiff = img.tiffRepresentation,
           tiff.count <= Self.maxAutoSyncImageFileBytes * 2 {
            ingestRawImageBytesAsync(tiff, sender: me)
        }
    }

    private func ingestImageFileURLs(_ readable: [URL], sender me: ClipSender) {
        let store = self.store
        let onCaptured = self.onCaptured
        let wantSyncImages = CrossSync.shared.syncImages
        Task.detached(priority: .utility) {
            for url in readable {
                let fileSize = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                guard fileSize > 0, fileSize <= Self.maxAutoSyncImageFileBytes,
                      let raw = try? Data(contentsOf: url) else { continue }
                let imgSize = Self.imageDimensions(data: raw)
                guard Self.isUsableClipboardImage(imgSize) else { continue }
                let hash = Self.sha256ImageHash(raw)
                let ext = Self.resolvedImageExtension(for: url, data: raw)
                let cachedURL = Self.saveToClipsCache(raw, ext: ext) ?? url
                let pngForSync: Data? = wantSyncImages ? Self.pngData(raw) : nil
                await MainActor.run {
                    guard !Self.isRecentlyRemoteHash(hash) else { return }
                    let item = store.addImageFilePrecomputed(cachedURL, size: imgSize, hash: hash, sender: me)
                    if let item, item.isRemote { return }
                    if let png = pngForSync { onCaptured?(nil, png, item) }
                }
            }
        }
    }

    private func ingestRawImageBytesAsync(_ raw: Data, sender me: ClipSender) {
        let store = self.store
        let onCaptured = self.onCaptured
        Task { [weak self] in
            guard let (png, hash, contentHash) = await Task.detached(priority: .utility, operation: { () -> (Data, String, String)? in
                guard let png = Self.pngData(raw) else { return nil }
                let hash = SHA256.hash(data: png).map { String(format: "%02x", $0) }.joined()
                let contentHash = Self.sha256ImageHash(png)
                return (png, hash, contentHash)
            }).value else { return }
            guard let self, !Self.isRecentlyRemoteHash(contentHash), hash != self.lastImageHash else { return }
            self.lastImageHash = hash
            let item = store.addImage(data: png, sender: me, isRemote: false)
            guard item?.isRemote != true else { return }
            onCaptured?(nil, png, item)
        }
    }

    /// Checks whether a local file URL is an image either by extension or by ImageIO header magic bytes
    /// (handles extension-less cache files written by Feishu / Lark / WeChat).
    nonisolated static func isImageFileCandidate(_ url: URL) -> Bool {
        guard url.isFileURL else { return false }
        let ext = url.pathExtension.lowercased()
        if imageExtensions.contains(ext) { return true }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue else {
            return false
        }
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetCount(src) > 0 else { return false }
        return isUsableClipboardImage(imageDimensions(url: url))
    }

    nonisolated static func imageDimensions(url: URL) -> CGSize {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? CGFloat,
              let h = props[kCGImagePropertyPixelHeight] as? CGFloat, w > 0, h > 0
        else { return .zero }
        return CGSize(width: w, height: h)
    }

    nonisolated static func resolvedImageExtension(for url: URL, data: Data) -> String {
        let ext = url.pathExtension.lowercased()
        if imageExtensions.contains(ext) { return ext }
        if data.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "png" }
        if data.starts(with: [0xFF, 0xD8, 0xFF]) { return "jpg" }
        if data.starts(with: [0x47, 0x49, 0x46, 0x38]) { return "gif" }
        if data.count >= 12,
           data[0] == 0x52, data[1] == 0x49, data[2] == 0x46, data[3] == 0x46,
           data[8] == 0x57, data[9] == 0x45, data[10] == 0x42, data[11] == 0x50 { return "webp" }
        return "png"
    }

    private static func firstUsableExtraImageData(from pb: NSPasteboard) -> Data? {
        for type in extraImagePasteboardTypes {
            guard let data = readPasteboardData(pb, forType: type),
                  data.count <= maxAutoSyncImageFileBytes * 3 else { continue }
            if isUsableClipboardImage(imageDimensions(data: data)) {
                return data
            }
        }
        return nil
    }

    private static func htmlString(from pb: NSPasteboard) -> String? {
        if let s = pb.string(forType: .html), !s.isEmpty { return s }
        if let data = pb.data(forType: .html), !data.isEmpty, data.count <= 25 * 1024 * 1024 {
            return String(data: data, encoding: .utf8)
        }
        return nil
    }

    enum HTMLImageExtract: Equatable {
        case inlineBytes(Data)
        case localFileURL(URL)
    }

    private nonisolated static let htmlImgSrcRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"<img\b[^>]*?\bsrc\s*=\s*["']([^"']+)["']"#,
        options: [.caseInsensitive]
    )

    /// Extracts an embedded image from rich-HTML clipboard payloads (e.g. Feishu Docs / chat image copy).
    /// Skips tiny tracking/spacer pixels (< 8×8) so a leading spacer never masks the real image.
    nonisolated static func extractImageFromHTML(_ html: String) -> HTMLImageExtract? {
        guard let regex = htmlImgSrcRegex else { return nil }
        let ns = html as NSString
        let matches = regex.matches(in: html, range: NSRange(location: 0, length: ns.length))
        for m in matches {
            guard m.numberOfRanges >= 2 else { continue }
            let rawSrc = ns.substring(with: m.range(at: 1))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if rawSrc.lowercased().hasPrefix("data:image/"),
               let comma = rawSrc.firstIndex(of: ",") {
                let header = rawSrc[..<comma].lowercased()
                guard header.contains(";base64") else { continue }
                let b64 = String(rawSrc[rawSrc.index(after: comma)...])
                    .replacingOccurrences(of: "\r", with: "")
                    .replacingOccurrences(of: "\n", with: "")
                    .replacingOccurrences(of: " ", with: "")
                if let decoded = Data(base64Encoded: b64),
                   !decoded.isEmpty,
                   isUsableClipboardImage(imageDimensions(data: decoded)) {
                    return .inlineBytes(decoded)
                }
            } else if rawSrc.lowercased().hasPrefix("file://"),
                      let url = URL(string: rawSrc) ?? URL(string: rawSrc.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "") {
                return .localFileURL(url)
            }
        }
        return nil
    }

    /// A pasteboard flavour, only when it fits the rich-text budget.
    private static func boundedData(_ pb: NSPasteboard, _ type: NSPasteboard.PasteboardType) -> Data? {
        guard pb.types?.contains(type) == true, let data = pb.data(forType: type),
              !data.isEmpty, data.count <= RichText.maxBytes else { return nil }
        return data
    }

    nonisolated static func canRead(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        try? handle.close()
        return true
    }

    nonisolated static func sha256ImageHash(_ data: Data) -> String {
        var h = SHA256()
        h.update(data: Data("image".utf8))
        h.update(data: Data([0]))
        h.update(data: data)
        return h.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Filters out degenerate spacer/tracking pixel images (e.g. 2x1 PNGs copied by web/chat apps).
    nonisolated static func isUsableClipboardImage(_ size: CGSize) -> Bool {
        size.width >= 8 && size.height >= 8
    }

    /// Reads pixel dimensions from image headers via ImageIO without decoding the full bitmap.
    nonisolated static func imageDimensions(data: Data) -> CGSize {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? CGFloat,
              let h = props[kCGImagePropertyPixelHeight] as? CGFloat, w > 0, h > 0
        else { return .zero }
        return CGSize(width: w, height: h)
    }

    nonisolated static func pngData(_ data: Data) -> Data? {
        if data.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return data }
        guard let rep = NSBitmapImageRep(data: data) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }

    private func source(of pb: NSPasteboard, front: NSRunningApplication?) -> String? {
        let pageType = NSPasteboard.PasteboardType("org.chromium.source-url")
        if let page = pb.string(forType: pageType),
           let url = URL(string: page),
           let scheme = url.scheme?.lowercased(), (scheme == "http" || scheme == "https"),
           let host = url.host, host.contains(".") {
            return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        }
        guard let app = front, app.bundleIdentifier != Bundle.main.bundleIdentifier else { return nil }
        return app.localizedName
    }

    // MARK: Writing a card back

    /// What a left click copies: the raw text, or (with 复制 Markdown 文本时
    /// 默认去除标记 on) the stripped text when it reads as Markdown.
    nonisolated static func defaultMode(kind: ClipKind, text: String?, stripMarkdown: Bool) -> CopyMode {
        guard stripMarkdown, kind == .text, let text, MarkdownStripper.looksLikeMarkdown(text) else { return .plain }
        return .stripMarkdown
    }

    /// The string a text card puts on the clipboard in `mode`.
    nonisolated static func copyString(_ text: String, mode: CopyMode) -> String {
        mode == .stripMarkdown ? MarkdownStripper.strip(text) : text
    }

    /// Writes a secret snippet (e.g. one line from the Secret Inspector) with Concealed + Transient
    /// markers, skips 「最近」 capture via `ownChangeCount`, and schedules 60 s auto-wipe.
    static func copyConcealedSecret(_ text: String, pasteboard pb: NSPasteboard = AppIdentity.pasteboard) {
        pb.clearContents()
        pb.declareTypes([.string, concealedType, transientType], owner: nil)
        pb.setString(text, forType: .string)
        pb.setString("", forType: concealedType)
        pb.setString("", forType: transientType)
        ownChangeCount = pb.changeCount
        scheduleSecretClear(pasteboard: pb, expected: pb.changeCount)
        if pb === AppIdentity.pasteboard { SoundEngine.shared.playCopyText() }
    }

    /// Copies a card to the clipboard. Secrets go out marked concealed.
    /// `mode` nil = the left-click default.
    static func copy(_ item: ClipItem, mode: CopyMode? = nil, pasteboard pb: NSPasteboard = AppIdentity.pasteboard) {
        if item.isEffectiveSecret, let secretText = item.text {
            copyConcealedSecret(secretText, pasteboard: pb)
            item.copiedAt = Date()
            return
        }
        let mode = mode ?? defaultMode(kind: item.kind, text: item.text,
                                       stripMarkdown: PolaSettings.shared.stripMarkdownOnDefaultCopy)
        pb.clearContents()
        switch item.kind {
        case .text where mode == .rich && item.hasRichText:
            // 复制原文（含原格式）: the original RTF / HTML plus the plain text.
            var types: [NSPasteboard.PasteboardType] = []
            if item.rtfData != nil { types.append(.rtf) }
            if item.htmlData != nil { types.append(.html) }
            types.append(.string)
            pb.declareTypes(types, owner: nil)
            if let rtf = item.rtfData { pb.setData(rtf, forType: .rtf) }
            if let html = item.htmlData { pb.setData(html, forType: .html) }
            pb.setString(item.text ?? "", forType: .string)
        case .text where mode == .toMarkdown:
            pb.setString(RichToMarkdown.convert(item) ?? (item.text ?? ""), forType: .string)
        case .text, .secret:
            pb.setString(copyString(item.text ?? "", mode: mode), forType: .string)
        case .link:
            pb.setString(item.text ?? "", forType: .string)
        case .image:
            guard let url = item.imageURL else { break }
            var objects: [NSPasteboardWriting] = []
            if let image = NSImage(contentsOf: url) { objects.append(image) }
            objects.append(url as NSURL)
            pb.writeObjects(objects)
        }
        ownChangeCount = pb.changeCount
        item.copiedAt = Date()
        if pb === AppIdentity.pasteboard {
            if item.kind == .image {
                if item.imageURL != nil { SoundEngine.shared.playCopyImage() }
            } else {
                SoundEngine.shared.playCopyText()
            }
        }
    }

    /// Saves copied image bytes into PolaClip's own readable Clips cache so
    /// dragging the card into sandboxed/Electron apps never hands them a
    /// WeChat container or transient temp path they cannot read.
    nonisolated private static func saveToClipsCache(_ data: Data, ext: String) -> URL? {
        let dir = AppIdentity.cacheDir.appendingPathComponent("Clips", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let cleanExt = ext.isEmpty ? "png" : ext
        let url = dir.appendingPathComponent("PolaClip \(f.string(from: Date())) \(UUID().uuidString.prefix(4))").appendingPathExtension(cleanExt)
        do {
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }

    /// 60 秒自动清除 —— but only while the pasteboard still holds exactly the
    /// secret we wrote (a newer copy must not be wiped).
    static func scheduleSecretClear(pasteboard pb: NSPasteboard, expected changeCount: Int, after secs: TimeInterval = 60) {
        DispatchQueue.main.asyncAfter(deadline: .now() + secs) {
            guard pb.changeCount == changeCount else { return }
            pb.clearContents()
            ownChangeCount = pb.changeCount
        }
    }
}
