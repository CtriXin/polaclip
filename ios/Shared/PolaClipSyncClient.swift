import Combine
import Foundation
import Network
import UIKit
import UniformTypeIdentifiers

/// PolaClip iOS sync client — PROTOCOL_V3 member (v3.0-rc3) only.
///
/// UIKit adapter over `V3SyncEngine`: the feed, OTP banner, pasteboard and App
/// Group "recent" list live here; every protocol rule (E2EE envelope, HMAC
/// request signing, epoch / mailbox, replay window, quotas, LAN fast path,
/// pairing) lives in the Foundation-only engine that `ios/tests` runs against
/// the real Go relay.
///
/// Security invariants:
/// - v3 credentials are stored only in the main-app Keychain group
///   (`AfterFirstUnlockThisDeviceOnly`), never in the App Group, never in the keyboard.
/// - There is no bearer token, no `?token=`, no plaintext clip path, no relay domain outside `RelayConfig.defaultRelayURL`.
/// - Every pasteboard write is `localOnly`; OTP / ephemeral text expire after the sender's `ttl_seconds`.
/// - Detected secrets are never sent unless `syncSecrets` is on and never reach the App Group.
@MainActor
final class PolaClipSyncClient: ObservableObject {
    struct Device: Identifiable, Hashable {
        let id: String?
        let name: String
        let platform: String
        let connected_at: String?
        var lanDirect = false

        var identity: String { (id?.isEmpty == false ? id! : name) }
        var icon: String { ["macos": "💻", "windows": "🖥", "android": "🤖", "ios": "📱"][platform.lowercased()] ?? "⚡" }
    }

    struct Clip: Identifiable, Hashable {
        let id: Int64
        let kind: String
        let text: String?
        let mime: String?
        /// Decrypted image bytes (memory or app-private Caches LRU, never written to the App Group).
        let imageData: Data?
        /// `b64u(SHA-256(normalized text or raw image bytes))` from the encrypted inner header (§4.3).
        let hash: String?
        let device: String
        let device_id: String?
        let platform: String?
        let receivedAt: Date
        let isSelfSent: Bool
        let remoteURL: URL?

        init(id: Int64, kind: String, text: String?, mime: String?, imageData: Data?, hash: String?,
             device: String, device_id: String?, platform: String?, receivedAt: Date = Date(), remoteURL: URL? = nil,
             isSelfSent: Bool = false) {
            self.id = id
            self.kind = kind
            self.text = text
            self.mime = mime
            self.imageData = imageData
            self.hash = hash
            self.device = device
            self.device_id = device_id
            self.platform = platform
            self.receivedAt = receivedAt
            self.remoteURL = remoteURL
            self.isSelfSent = isSelfSent
        }

        var isOneTime: Bool { kind.lowercased() == "otp" }
        var isImage: Bool { kind == "image" }
    }

    enum ImageLoadResult: Equatable {
        case ready(Data)
        case expired
    }

    enum SyncError: LocalizedError, Equatable {
        case secretBlocked, outboundPaused, notPaired, rejected(String)
        var errorDescription: String? {
            switch self {
            case .secretBlocked: return "密钥类内容默认不同步（可在「外观与隐私」开启）"
            case .outboundPaused: return "已暂停将本机复制同步到其他设备（可在「外观与隐私」开启）"
            case .notPaired: return "尚未加入同步组，请在电脑上打开「添加设备」后扫码配对"
            case .rejected(let m): return m
            }
        }
    }

    static let deviceName = "iPhone"
    static let otpDefaultTTL: TimeInterval = 60
    /// Temporary relay image retention window (10 minutes).
    static let temporaryImageTTL: TimeInterval = 10 * 60
    static let expiredImageNotice = "这张临时图片已过期，已自动移出列表"
    static let syncSecretsKey = "syncSecrets"
    static let maskSecretsKey = "privacy.maskSecrets"
    static let photoPaperStyleKey = "tray.photoPaperStyle"
    static let outboundSyncEnabledKey = V3SyncEngine.outboundSyncEnabledKey
    static let stripMarkdownKey = "stripMarkdown"
    static let deviceNameKey = "customDeviceName"
    static let userRelayKey = "v3.defaultRelayURL"

    let engine: V3SyncEngine

    @Published private(set) var devices: [Device] = []
    @Published private(set) var clips: [Clip] = []
    @Published private(set) var connected = false
    /// Active one-time code / ephemeral text, auto-burned after its `ttl_seconds`. Never persisted.
    @Published private(set) var lastOTP: String?
    @Published private(set) var otpExpiry: Date?
    /// Why sync stopped for good (kicked / left / invalid credentials / v2 → v3 upgrade).
    @Published private(set) var authProblem: String?
    /// Outcome of the last join (shown once by the app root).
    @Published var joinResult: String?

    private let defaults: UserDefaults
    private let imageCache = PrivateImageLRUCache()
    private var otpBurnTask: Task<Void, Never>?
    private var nextClipID: Int64 = 1
    private var bag: Set<AnyCancellable> = []
    private var pathMonitor: NWPathMonitor?
    private var lastPathSignature: String?

    init(store: V3CredentialStore = V3KeychainStore(), defaults: UserDefaults = PolaClipSharedStore.defaults) {
        self.defaults = defaults
        let name = (defaults.string(forKey: Self.deviceNameKey) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        engine = V3SyncEngine(store: store, defaults: defaults, deviceName: name.isEmpty ? Self.deviceName : name,
                              legacyKeychainWipe: { PolaClipKeychain.wipeLegacyV2() })
        authProblem = engine.stopReason
        wire()
        restoreCachedImagesOnLaunch()
        importShareOutbox()
    }

    private func wire() {
        engine.$peers.sink { [weak self] peers in
            self?.devices = peers.map { Device(id: $0.deviceID, name: $0.name, platform: $0.platform, connected_at: nil, lanDirect: $0.lanURL != nil) }
        }.store(in: &bag)
        engine.$state.sink { [weak self] s in self?.connected = s == .connected }.store(in: &bag)
        engine.$stopReason.sink { [weak self] reason in
            guard let self else { return }
            self.authProblem = reason
            if V3SyncEngine.clearsHistory(for: reason) { self.clearLocalHistory() }
        }.store(in: &bag)
        engine.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &bag)
        engine.onText = { [weak self] text, s in self?.ingest(kind: "text", text: text, image: nil, mime: nil, sender: s) }
        engine.onImage = { [weak self] data, mime, s in self?.ingest(kind: "image", text: nil, image: data, mime: mime, sender: s) }
        engine.onEphemeral = { [weak self] text, ttl, isOTP, _ in self?.receiveEphemeral(text, ttl: ttl, isOTP: isOTP) }
    }

    // MARK: - Group & settings state

    var isPaired: Bool { engine.isPaired }
    /// v3 groups are always end-to-end encrypted.
    var isE2EE: Bool { engine.isPaired }
    var relayReportedLeft: Set<String> { engine.relayReportedLeft }
    var group: V3GroupState? { engine.group }
    var deviceID: String { engine.group?.deviceID ?? "" }
    var joinerSAS: String? { engine.joinerSAS }
    var joinStatus: String? { engine.joinStatus }
    var joinActive: Bool { engine.joinActive }
    var notice: String? { engine.lastActionMessage }
    var clockSkewNotice: String? { engine.clockSkewNotice }
    var crossNetworkUnavailable: Bool { engine.crossNetworkUnavailable }
    var relayLimits: V3SyncEngine.RelayLimits? { engine.relayLimits }

    /// The relay the group actually uses (grant wins, §11.1), or "" for LAN-only.
    var effectiveRelay: String {
        if let g = engine.group { return g.relay }
        return RelayConfig.effectiveRelay(grant: nil, user: userRelay)
    }

    /// Settings default relay (used only where no grant / QR relay applies).
    var userRelay: String {
        get { defaults.string(forKey: Self.userRelayKey) ?? "" }
        set {
            let v = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if v.isEmpty { defaults.removeObject(forKey: Self.userRelayKey) } else { defaults.set(V3.normalizeBase(v) ?? v, forKey: Self.userRelayKey) }
            objectWillChange.send()
        }
    }

    /// One-line cross-network status (§11.1).
    var crossNetworkStatus: String {
        guard let g = engine.group else { return effectiveRelay.isEmpty ? RelayConfig.missingRelayNotice : "未加入同步组" }
        if g.relay.isEmpty { return "局域网同步组（经 \(g.ownerName) 的主机）" }
        if g.relayClosed { return "中继已关闭此组，跨网络同步不可用" }
        if engine.crossNetworkUnavailable { return RelayConfig.crossNetworkUnavailableNotice }
        return engine.isConnected ? "跨网络同步已连接" : "正在连接中继…"
    }

    var currentConnectionSummary: String {
        guard let g = engine.group else { return "" }
        let route = g.relay.isEmpty ? g.hub : g.relay
        return "E2EE 组 \(g.roomID.prefix(8))…（\(route)）"
    }

    var displayDeviceName: String {
        get {
            let v = defaults.string(forKey: Self.deviceNameKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return v.isEmpty ? Self.deviceName : v
        }
        set {
            let clean = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            defaults.set(clean, forKey: Self.deviceNameKey)
            engine.deviceName = clean.isEmpty ? Self.deviceName : clean
            objectWillChange.send()
        }
    }

    /// Detected secrets are sent to other devices only when this is on (default off, like macOS `syncSecrets`).
    var syncSecrets: Bool {
        get { defaults.bool(forKey: Self.syncSecretsKey) }
        set { defaults.set(newValue, forKey: Self.syncSecretsKey); objectWillChange.send() }
    }

    /// Pause outbound pushes from this iPhone without leaving the sync group or deleting keys (default on).
    var outboundSyncEnabled: Bool {
        get { engine.outboundSyncEnabled }
        set { engine.outboundSyncEnabled = newValue }
    }

    /// Automatically mask detected passwords/keys in the feed (default on, aligned with macOS `privacy.maskSecrets`).
    var maskSecrets: Bool {
        get {
            if defaults.object(forKey: Self.maskSecretsKey) == nil { return true }
            return defaults.bool(forKey: Self.maskSecretsKey)
        }
        set { defaults.set(newValue, forKey: Self.maskSecretsKey); objectWillChange.send() }
    }

    /// Selected gallery photo paper frame style raw value (default `"leicaWhite"`).
    var photoPaperStyleRaw: String {
        get { defaults.string(forKey: Self.photoPaperStyleKey) ?? "leicaWhite" }
        set { defaults.set(newValue, forKey: Self.photoPaperStyleKey); objectWillChange.send() }
    }

    /// Strip Markdown formatting by default on copy (1:1 parity with Android `22a366b`).
    var stripMarkdown: Bool {
        get {
            if defaults.object(forKey: Self.stripMarkdownKey) == nil { return true }
            return defaults.bool(forKey: Self.stripMarkdownKey)
        }
        set { defaults.set(newValue, forKey: Self.stripMarkdownKey); objectWillChange.send() }
    }

    // MARK: - Lifecycle

    func start() {
        _ = pruneExpiredImages()
        engine.start()
        guard pathMonitor == nil else { return }
        let m = NWPathMonitor()
        m.pathUpdateHandler = { [weak self] path in
            let interfaces = [
                path.usesInterfaceType(.wifi) ? "wifi" : nil,
                path.usesInterfaceType(.cellular) ? "cellular" : nil,
                path.usesInterfaceType(.wiredEthernet) ? "wiredEthernet" : nil,
                path.usesInterfaceType(.other) ? "other" : nil,
            ].compactMap { $0 }.joined(separator: ",")
            let signature = "\(String(describing: path.status))|\(interfaces)|\(path.isExpensive)|\(path.isConstrained)"
            Task { @MainActor in
                guard let self else { return }
                if let previous = self.lastPathSignature, previous != signature {
                    self.engine.networkChanged(pathSatisfied: path.status == .satisfied)
                }
                self.lastPathSignature = signature
            }
        }
        m.start(queue: DispatchQueue(label: "polaclip.path"))
        pathMonitor = m
    }

    func stop() { engine.stop() }

    func handleForegroundResume() {
        importShareOutbox()
        _ = pruneExpiredImages()
        engine.foregrounded()
    }

    // MARK: - Pairing (§7, §8) — always behind the confirmation alert

    func join(_ target: V3SyncEngine.JoinTarget) {
        engine.deviceName = displayDeviceName
        engine.join(target) { [weak self] ok, msg in
            if ok {
                self?.clips.removeAll()
                self?.imageCache.clearAll()
                self?.start()
            }
            self?.joinResult = msg
        }
    }

    func cancelJoin() { engine.cancelJoin() }

    /// Leaves the group (`POST devices/leave`) and deletes every local key (§6.6, §12).
    func unpair() async -> V3SyncEngine.LeaveResult { await engine.leave() }
    var isLeaving: Bool { engine.isLeaving }

    private func clearLocalHistory() {
        PolaClipSharedStore.wipe(defaults: defaults)
        clips.removeAll()
        imageCache.clearAll()
        burnOTP()
    }

    // MARK: - Inbound

    private func restoreCachedImagesOnLaunch() {
        let now = Date()
        let entries = imageCache.loadValidEntries(now: now, temporaryTTL: Self.temporaryImageTTL)
        guard !entries.isEmpty else { return }
        var restored: [Clip] = []
        for entry in entries {
            let clip = Clip(
                id: nextClipID,
                kind: "image",
                text: nil,
                mime: entry.mime,
                imageData: nil,
                hash: entry.hash,
                device: entry.device,
                device_id: entry.deviceID,
                platform: entry.platform,
                receivedAt: entry.receivedAt,
                isSelfSent: entry.isSelfSent ?? false
            )
            nextClipID += 1
            restored.append(clip)
        }
        clips = restored
    }

    private func ingest(kind: String, text: String?, image: Data?, mime: String?, sender: V3SyncEngine.Sender,
                        isSelfSent: Bool = false) {
        let now = Date()
        let hashInput: Data
        if let image {
            hashInput = image
        } else {
            hashInput = Data(PolaClipDedup.normalizedText(text ?? "").utf8)
        }
        let hash = V3.b64u(V3.sha256(hashInput))
        let linkish = text.map { t in
            let s = t.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return !s.contains(" ") && (s.hasPrefix("http://") || s.hasPrefix("https://"))
        } ?? false
        if let image, !image.isEmpty {
            imageCache.store(
                hash: hash,
                data: image,
                mime: mime,
                device: sender.name,
                deviceID: sender.deviceID,
                platform: sender.platform,
                receivedAt: now,
                isSelfSent: isSelfSent
            )
        }
        let clip = Clip(id: nextClipID, kind: image != nil ? "image" : (linkish ? "link" : kind), text: text, mime: mime,
                        imageData: image, hash: hash, device: sender.name, device_id: sender.deviceID, platform: sender.platform,
                        receivedAt: now, isSelfSent: isSelfSent)
        nextClipID += 1
        PolaClipDedup.promote(clip, in: &clips, hash: hash, hashOf: { $0.hash }, limit: 80)
        // Secrets never reach the App Group container (keyboard / intents / backups).
        if let t = text, !PolaClipSecurity.looksSecret(t) {
            PolaClipSharedStore.remember(.init(id: clip.id, kind: clip.kind, text: t, device: clip.device))
        }
    }

    /// §4.6-8: OTP / ephemeral text → local-only pasteboard that expires after the sender's ttl, never history.
    private func receiveEphemeral(_ raw: String, ttl: TimeInterval, isOTP: Bool) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let life = min(max(ttl, 5), TimeInterval(V3.maxTTLSeconds))
        let code = isOTP ? (Self.extractCode(from: text) ?? text) : (Self.extractCode(from: text) ?? (text.count <= 12 ? text : nil))
        Self.writePasteboard(text: code ?? text, expiresAfter: life)
        guard let code else { return }
        lastOTP = code
        otpExpiry = Date().addingTimeInterval(life)
        otpBurnTask?.cancel()
        otpBurnTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(life))
            guard !Task.isCancelled, let self, self.lastOTP == code else { return }
            self.burnOTP()
        }
    }

    func burnOTP() {
        otpBurnTask?.cancel()
        lastOTP = nil
        otpExpiry = nil
    }

    static func extractCode(from text: String) -> String? {
        text.range(of: #"(?<!\d)\d{4,8}(?!\d)"#, options: .regularExpression).map { String(text[$0]) }
    }

    // MARK: - Outbound

    /// `kind`: "text" | "link" | "image" (links travel as inner `text`, §4.3).
    func send(text: String, kind: String = "text", targetDevice: Device? = nil, data: Data? = nil, lanOnly: Bool = false, mime: String? = nil) async throws {
        guard outboundSyncEnabled else { throw SyncError.outboundPaused }
        if kind != "image", PolaClipSecurity.looksSecret(text), !syncSecrets { throw SyncError.secretBlocked }
        guard engine.isPaired else { throw SyncError.notPaired }
        engine.lastActionMessage = nil
        await engine.ensureRelayLimits()
        let r: V3SyncEngine.SendResult
        if kind == "image" {
            guard let data, !data.isEmpty else { throw URLError(.zeroByteResource) }
            r = await engine.send(kind: "image", mime: mime ?? "image/png", raw: data, target: targetDevice?.id, lanOnly: lanOnly)
        } else {
            r = await engine.send(kind: "text", mime: nil, raw: Data(text.utf8), target: targetDevice?.id, lanOnly: lanOnly)
        }
        switch r {
        case .sent:
            recordSelfSent(kind: kind, text: kind == "image" ? nil : text,
                           image: kind == "image" ? data : nil,
                           mime: kind == "image" ? (mime ?? "image/png") : nil)
            return
        case .notPaired: throw SyncError.notPaired
        case .quota(let limit):
            throw SyncError.rejected(engine.lastActionMessage ?? V3SyncEngine.quotaMessage(limit, limits: engine.relayLimits))
        case .tooLarge:
            throw SyncError.rejected(engine.lastActionMessage ?? "内容超过中继上限，\(V3SyncEngine.lanAdvice)")
        case .stale, .failed:
            throw SyncError.rejected(engine.crossNetworkUnavailable ? RelayConfig.crossNetworkUnavailableNotice : (engine.lastActionMessage ?? "发送失败"))
        }
    }

    private func recordSelfSent(kind: String, text: String?, image: Data?, mime: String?) {
        let raw = image ?? Data((text ?? "").utf8)
        let hash = V3.b64u(V3.sha256(raw))
        guard clips.first?.hash != hash else { return }
        ingest(kind: kind, text: text, image: image, mime: mime,
               sender: .init(deviceID: deviceID, name: displayDeviceName, platform: "ios"), isSelfSent: true)
    }

    func importShareOutbox() {
        let items = PolaClipSharedStore.drainShareOutbox(defaults: defaults)
        for entry in items {
            guard !clips.contains(where: { $0.hash == entry.item.hash }) else { continue }
            if entry.item.kind == "image" {
                guard let data = entry.imageData, !data.isEmpty else { continue }
                ingest(kind: "image", text: nil, image: data, mime: entry.item.mime ?? "image/png",
                       sender: .init(deviceID: deviceID, name: entry.item.device, platform: "ios"), isSelfSent: true)
            } else if let text = entry.item.text, !PolaClipSecurity.looksSecret(text) {
                ingest(kind: entry.item.kind, text: text, image: nil, mime: entry.item.mime,
                       sender: .init(deviceID: deviceID, name: entry.item.device, platform: "ios"), isSelfSent: true)
            }
        }
    }

    /// Inserts a clip received through the memory-only temporary session.
    /// The normal `ingest` path keeps the visible card in RAM and excludes detected
    /// secret text from the App Group recent list.
    func ingestExternalTemp(text: String, senderName: String, platform: String) {
        ingest(
            kind: "text",
            text: text,
            image: nil,
            mime: nil,
            sender: .init(
                deviceID: "temp-\(senderName)",
                name: "🤝 临时 · \(senderName)",
                platform: platform.isEmpty ? "ios" : platform
            )
        )
    }

    /// Inserts a temporary image into the app-private image cache and visible feed.
    func ingestExternalTemp(image: Data, mime: String, senderName: String, platform: String) {
        ingest(
            kind: "image",
            text: nil,
            image: image,
            mime: mime,
            sender: .init(
                deviceID: "temp-\(senderName)",
                name: "🤝 临时 · \(senderName)",
                platform: platform.isEmpty ? "ios" : platform
            )
        )
    }

    // MARK: - Images & pasteboard

    func imageData(for clip: Clip) async -> Data? {
        switch await resolveImage(for: clip) {
        case .ready(let data): return data
        case .expired: return nil
        }
    }

    /// Resolves image bytes from memory, app-private LRU cache, or remote URL; reports `.expired` on 404 or missing expired temporary image.
    func resolveImage(for clip: Clip) async -> ImageLoadResult {
        if let mem = clip.imageData, !mem.isEmpty {
            if let hash = clip.hash { imageCache.touch(hash: hash) }
            return .ready(mem)
        }
        if let hash = clip.hash, let cached = imageCache.read(hash: hash) {
            return .ready(cached)
        }
        if let url = clip.remoteURL {
            do {
                let (data, resp) = try await URLSession.shared.data(from: url)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                if code == 200, !data.isEmpty {
                    let hash = clip.hash ?? V3.b64u(V3.sha256(data))
                    imageCache.store(hash: hash, data: data, mime: clip.mime, device: clip.device,
                                     deviceID: clip.device_id, platform: clip.platform, receivedAt: clip.receivedAt)
                    return .ready(data)
                }
                if code == 404 || code == 410 {
                    return .expired
                }
            } catch {
                if Date().timeIntervalSince(clip.receivedAt) >= Self.temporaryImageTTL {
                    return .expired
                }
            }
        }
        return .expired
    }

    /// Removes a clip (e.g. an expired temporary image) from the live list and cache index.
    func removeClip(id: Int64) {
        if let idx = clips.firstIndex(where: { $0.id == id }) {
            let removed = clips.remove(at: idx)
            if let hash = removed.hash {
                imageCache.remove(hash: hash)
            }
        }
    }

    /// Prunes expired image shells that have neither in-memory bytes nor a local cached file.
    @discardableResult
    func pruneExpiredImages(now: Date = Date()) -> Int {
        var removedCount = 0
        clips.removeAll { clip in
            guard clip.isImage else { return false }
            if let d = clip.imageData, !d.isEmpty { return false }
            if let h = clip.hash, imageCache.hasFile(hash: h) { return false }
            if now.timeIntervalSince(clip.receivedAt) >= Self.temporaryImageTTL || clip.remoteURL == nil {
                removedCount += 1
                if let h = clip.hash { imageCache.remove(hash: h) }
                return true
            }
            return false
        }
        return removedCount
    }

    /// Paths currently owned by the image-cache index, used to keep active files out of orphan GC.
    func temporaryCacheReferencedPaths() -> Set<String> {
        imageCache.referencedPaths()
    }

    /// Clears the in-memory index and app-private image files together.
    func clearTemporaryImageCache() {
        imageCache.clearAll()
    }

    /// Every write is `localOnly` (never handed to Universal Clipboard); secrets additionally expire after 60 s
    /// and are never altered by Markdown stripping unless the user explicitly unmasked this clip as non-secret.
    func copyToPasteboard(_ clip: Clip, raw: Bool = false, unmasked: Bool = false) async {
        if let text = clip.text {
            let isSecret = !unmasked && PolaClipSecurity.looksSecret(text)
            let outText = (!raw && stripMarkdown && !isSecret) ? PolaClipMarkdownStripper.strip(text) : text
            Self.writePasteboard(text: outText, expiresAfter: isSecret ? PolaClipSecurity.sensitivePasteboardTTL : nil)
        } else if clip.isImage, let data = await imageData(for: clip) {
            var uti = UTType(mimeType: clip.mime ?? "image/png")?.identifier ?? UTType.png.identifier
            var pasteData = data
            if let image = UIImage(data: data), uti != UTType.png.identifier && uti != UTType.jpeg.identifier {
                uti = UTType.png.identifier
                pasteData = image.pngData() ?? data
            }
            UIPasteboard.general.setItems([[uti: pasteData]], options: [.localOnly: true])
        }
    }

    nonisolated static let concealedPasteboardType = "org.nspasteboard.ConcealedType"

    @MainActor
    static func isConcealed(_ pasteboard: UIPasteboard) -> Bool {
        pasteboard.contains(pasteboardTypes: [concealedPasteboardType])
    }

    nonisolated static func writePasteboard(text: String, expiresAfter ttl: TimeInterval?) {
        var options: [UIPasteboard.OptionsKey: Any] = [.localOnly: true]
        var item: [String: Any] = [UTType.utf8PlainText.identifier: text]
        if let ttl {
            options[.expirationDate] = Date().addingTimeInterval(ttl)
            item[concealedPasteboardType] = Data()
        }
        UIPasteboard.general.setItems([item], options: options)
    }

    #if DEBUG
    /// Populates in-memory visual preview cards in Simulator when launched with `-polaclip-demo`.
    /// Compiled out completely in Release / TestFlight builds.
    func loadDebugDemoPreview() {
        stop()
        connected = true
        authProblem = nil
        devices = [
            Device(id: "demo-mac", name: "MacBook Pro", platform: "macos", connected_at: nil),
            Device(id: "demo-win", name: "Workstation Win11", platform: "windows", connected_at: nil),
            Device(id: "demo-fold", name: "Galaxy Z Fold 8", platform: "android", connected_at: nil),
        ]
        lastOTP = "482916"
        otpExpiry = Date().addingTimeInterval(52)
        func demo(_ id: Int64, _ kind: String, _ text: String, _ dev: String, _ devID: String, _ plat: String) -> Clip {
            Clip(id: id, kind: kind, text: text, mime: nil, imageData: nil, hash: "demo-\(id)", device: dev, device_id: devID, platform: plat)
        }
        clips = [
            demo(101, "text", "**构建命令**：`xcodebuild -project PolaClip.xcodeproj -scheme PolaClip -configuration Release archive`", "MacBook Pro", "demo-mac", "macos"),
            demo(102, "link", "https://appstoreconnect.apple.com/apps/6839066042/testflight/ios", "Workstation Win11", "demo-win", "windows"),
            demo(103, "text", "sk-proj-9f8e7d6c5b4a3210fedcba9876543210", "MacBook Pro", "demo-mac", "macos"),
            demo(104, "text", "今晚 8 点测试拍立贴四端局域网直连 + 自建 E2EE 中继同步体验，确认剪贴板和验证码 60 秒自动焚毁。", "Galaxy Z Fold 8", "demo-fold", "android"),
        ]
    }
    #endif
}

/// Lightweight app-private LRU image cache (~20 images / 30 MB).
/// Lives exclusively inside the host app's own `Library/Caches/PolaClipRecentImages`
/// (excluded from backups, NEVER in the App Group container, invisible to `PolaClipKeyboard`).
private final class PrivateImageLRUCache {
    struct Entry: Codable {
        let hash: String
        let fileName: String
        let mime: String?
        let device: String
        let deviceID: String?
        let platform: String?
        let receivedAt: Date
        let isSelfSent: Bool?
        var lastAccessAt: Date
        let byteSize: Int
    }

    private let maxCount = 20
    private let maxTotalBytes = 30 * 1024 * 1024
    private let fm = FileManager.default
    private let dirURL: URL
    private let indexURL: URL
    private var entries: [Entry] = []

    init() {
        let base = fm.urls(for: .cachesDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory
        dirURL = base.appendingPathComponent("PolaClipRecentImages", isDirectory: true)
        indexURL = dirURL.appendingPathComponent("index.json")
        ensureDirectory()
        entries = loadIndex()
    }

    func loadValidEntries(now: Date, temporaryTTL: TimeInterval) -> [Entry] {
        var changed = false
        var valid: [Entry] = []
        for entry in entries {
            let fileURL = dirURL.appendingPathComponent(entry.fileName)
            if fm.fileExists(atPath: fileURL.path) {
                valid.append(entry)
            } else {
                // Missing local cache file (e.g. OS purged Caches): prune expired zombie shells immediately.
                if now.timeIntervalSince(entry.receivedAt) >= temporaryTTL {
                    changed = true
                } else {
                    changed = true
                }
            }
        }
        entries = valid.sorted { $0.receivedAt > $1.receivedAt }
        if changed { saveIndex() }
        return entries
    }

    func store(hash: String, data: Data, mime: String?, device: String, deviceID: String?, platform: String?, receivedAt: Date,
               isSelfSent: Bool = false) {
        guard !data.isEmpty, data.count <= maxTotalBytes else { return }
        ensureDirectory()
        let fileName = safeFileName(for: hash)
        let fileURL = dirURL.appendingPathComponent(fileName)
        do {
            try data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: fileURL.path)
            excludeFromBackup(fileURL)
        } catch {
            return
        }
        entries.removeAll { $0.hash == hash }
        entries.insert(Entry(
            hash: hash,
            fileName: fileName,
            mime: mime,
            device: device,
            deviceID: deviceID,
            platform: platform,
            receivedAt: receivedAt,
            isSelfSent: isSelfSent,
            lastAccessAt: Date(),
            byteSize: data.count
        ), at: 0)
        evictIfNeeded()
        saveIndex()
    }

    func read(hash: String) -> Data? {
        guard let idx = entries.firstIndex(where: { $0.hash == hash }) else { return nil }
        let fileURL = dirURL.appendingPathComponent(entries[idx].fileName)
        guard let data = try? Data(contentsOf: fileURL), !data.isEmpty else {
            entries.remove(at: idx)
            saveIndex()
            return nil
        }
        entries[idx].lastAccessAt = Date()
        try? fm.setAttributes([.modificationDate: entries[idx].lastAccessAt], ofItemAtPath: fileURL.path)
        saveIndex()
        return data
    }

    func hasFile(hash: String) -> Bool {
        guard let entry = entries.first(where: { $0.hash == hash }) else { return false }
        return fm.fileExists(atPath: dirURL.appendingPathComponent(entry.fileName).path)
    }

    func touch(hash: String) {
        guard let idx = entries.firstIndex(where: { $0.hash == hash }) else { return }
        entries[idx].lastAccessAt = Date()
        let fileURL = dirURL.appendingPathComponent(entries[idx].fileName)
        try? fm.setAttributes([.modificationDate: entries[idx].lastAccessAt], ofItemAtPath: fileURL.path)
        saveIndex()
    }

    func remove(hash: String) {
        let matching = entries.filter { $0.hash == hash }
        for e in matching {
            try? fm.removeItem(at: dirURL.appendingPathComponent(e.fileName))
        }
        entries.removeAll { $0.hash == hash }
        saveIndex()
    }

    func clearAll() {
        entries.removeAll()
        try? fm.removeItem(at: dirURL)
        ensureDirectory()
    }

    func referencedPaths() -> Set<String> {
        Set(entries.map { dirURL.appendingPathComponent($0.fileName).standardizedFileURL.path })
    }

    private func evictIfNeeded() {
        var total = entries.reduce(0) { $0 + $1.byteSize }
        while entries.count > maxCount || total > maxTotalBytes {
            guard let victimIdx = entries.indices.min(by: { entries[$0].lastAccessAt < entries[$1].lastAccessAt }) else { break }
            let victim = entries.remove(at: victimIdx)
            total -= victim.byteSize
            try? fm.removeItem(at: dirURL.appendingPathComponent(victim.fileName))
        }
    }

    private func safeFileName(for hash: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let cleaned = String(hash.unicodeScalars.filter { allowed.contains($0) }.prefix(48))
        return (cleaned.isEmpty ? UUID().uuidString : cleaned) + ".img"
    }

    private func ensureDirectory() {
        if !fm.fileExists(atPath: dirURL.path) {
            try? fm.createDirectory(at: dirURL, withIntermediateDirectories: true)
        }
        excludeFromBackup(dirURL)
    }

    private func excludeFromBackup(_ url: URL) {
        var mutable = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? mutable.setResourceValues(values)
    }

    private func loadIndex() -> [Entry] {
        guard let data = try? Data(contentsOf: indexURL),
              let decoded = try? JSONDecoder().decode([Entry].self, from: data) else { return [] }
        return decoded
    }

    private func saveIndex() {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? data.write(to: indexURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        excludeFromBackup(indexURL)
    }
}
