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
        /// Decrypted image bytes (memory only, never written to the App Group).
        let imageData: Data?
        /// `b64u(SHA-256(raw))` from the encrypted inner header (§4.3).
        let hash: String?
        let device: String
        let device_id: String?
        let platform: String?

        var isOneTime: Bool { kind.lowercased() == "otp" }
        var isImage: Bool { kind == "image" }
    }

    enum SyncError: LocalizedError, Equatable {
        case secretBlocked, notPaired, rejected(String)
        var errorDescription: String? {
            switch self {
            case .secretBlocked: return "密钥类内容默认不同步（可在设置「剪贴与隐私」开启）"
            case .notPaired: return "尚未加入同步组，请在电脑上打开「添加设备」后扫码配对"
            case .rejected(let m): return m
            }
        }
    }

    static let deviceName = "iPhone"
    static let otpDefaultTTL: TimeInterval = 60
    static let syncSecretsKey = "syncSecrets"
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
    private var otpBurnTask: Task<Void, Never>?
    private var nextClipID: Int64 = 1
    private var bag: Set<AnyCancellable> = []
    private var pathMonitor: NWPathMonitor?

    init(store: V3CredentialStore = V3KeychainStore(), defaults: UserDefaults = PolaClipSharedStore.defaults) {
        self.defaults = defaults
        let name = (defaults.string(forKey: Self.deviceNameKey) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        engine = V3SyncEngine(store: store, defaults: defaults, deviceName: name.isEmpty ? Self.deviceName : name,
                              legacyKeychainWipe: { PolaClipKeychain.wipeLegacyV2() })
        authProblem = engine.stopReason
        wire()
    }

    private func wire() {
        engine.$peers.sink { [weak self] peers in
            self?.devices = peers.map { Device(id: $0.deviceID, name: $0.name, platform: $0.platform, connected_at: nil, lanDirect: $0.lanURL != nil) }
        }.store(in: &bag)
        engine.$state.sink { [weak self] s in self?.connected = s == .connected }.store(in: &bag)
        engine.$stopReason.sink { [weak self] r in self?.authProblem = r }.store(in: &bag)
        engine.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &bag)
        engine.onText = { [weak self] text, s in self?.ingest(kind: "text", text: text, image: nil, mime: nil, sender: s) }
        engine.onImage = { [weak self] data, mime, s in self?.ingest(kind: "image", text: nil, image: data, mime: mime, sender: s) }
        engine.onEphemeral = { [weak self] text, ttl, isOTP, _ in self?.receiveEphemeral(text, ttl: ttl, isOTP: isOTP) }
    }

    // MARK: - Group & settings state

    var isPaired: Bool { engine.isPaired }
    /// v3 groups are always end-to-end encrypted.
    var isE2EE: Bool { engine.isPaired }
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
        engine.start()
        guard pathMonitor == nil else { return }
        let m = NWPathMonitor()
        m.pathUpdateHandler = { [weak self] _ in
            Task { @MainActor in self?.engine.networkChanged() }   // §9.3-3: re-probe LAN peers
        }
        m.start(queue: DispatchQueue(label: "polaclip.path"))
        pathMonitor = m
    }

    func stop() { engine.stop() }

    // MARK: - Pairing (§7, §8) — always behind the confirmation alert

    func join(_ target: V3SyncEngine.JoinTarget) {
        engine.deviceName = displayDeviceName
        engine.join(target) { [weak self] ok, msg in
            if ok { self?.clips.removeAll(); self?.start() }
            self?.joinResult = msg
        }
    }

    func cancelJoin() { engine.cancelJoin() }

    /// Leaves the group (`POST devices/leave`) and deletes every local key (§6.6, §12).
    func unpair() {
        Task { await engine.leave() }
        clips.removeAll()
        burnOTP()
    }

    // MARK: - Inbound

    private func ingest(kind: String, text: String?, image: Data?, mime: String?, sender: V3SyncEngine.Sender) {
        let hash = V3.b64u(V3.sha256(image ?? Data((text ?? "").utf8)))
        let linkish = text.map { t in
            let s = t.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return !s.contains(" ") && (s.hasPrefix("http://") || s.hasPrefix("https://"))
        } ?? false
        let clip = Clip(id: nextClipID, kind: image != nil ? "image" : (linkish ? "link" : kind), text: text, mime: mime,
                        imageData: image, hash: hash, device: sender.name, device_id: sender.deviceID, platform: sender.platform)
        nextClipID += 1
        clips.insert(clip, at: 0)
        clips = Array(clips.prefix(80))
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
    func send(text: String, kind: String = "text", targetDevice: Device? = nil, data: Data? = nil, lanOnly: Bool = false) async throws {
        if kind != "image", PolaClipSecurity.looksSecret(text), !syncSecrets { throw SyncError.secretBlocked }
        guard engine.isPaired else { throw SyncError.notPaired }
        engine.lastActionMessage = nil
        await engine.ensureRelayLimits()
        let r: V3SyncEngine.SendResult
        if kind == "image" {
            guard let data, !data.isEmpty else { throw URLError(.zeroByteResource) }
            r = await engine.send(kind: "image", mime: "image/png", raw: data, target: targetDevice?.id, lanOnly: lanOnly)
        } else {
            r = await engine.send(kind: "text", mime: nil, raw: Data(text.utf8), target: targetDevice?.id, lanOnly: lanOnly)
        }
        switch r {
        case .sent: return
        case .notPaired: throw SyncError.notPaired
        case .quota(let limit):
            throw SyncError.rejected(engine.lastActionMessage ?? V3SyncEngine.quotaMessage(limit, limits: engine.relayLimits))
        case .tooLarge:
            throw SyncError.rejected(engine.lastActionMessage ?? "内容超过中继上限，\(V3SyncEngine.lanAdvice)")
        case .stale, .failed:
            throw SyncError.rejected(engine.crossNetworkUnavailable ? RelayConfig.crossNetworkUnavailableNotice : (engine.lastActionMessage ?? "发送失败"))
        }
    }

    // MARK: - Images & pasteboard

    func imageData(for clip: Clip) async -> Data? { clip.imageData }

    /// Every write is `localOnly` (never handed to Universal Clipboard); secrets additionally expire after 60 s
    /// and are never altered by Markdown stripping.
    func copyToPasteboard(_ clip: Clip, raw: Bool = false) async {
        if let text = clip.text {
            let isSecret = PolaClipSecurity.looksSecret(text)
            let outText = (!raw && stripMarkdown && !isSecret) ? PolaClipMarkdownStripper.strip(text) : text
            Self.writePasteboard(text: outText, expiresAfter: isSecret ? PolaClipSecurity.sensitivePasteboardTTL : nil)
        } else if clip.isImage, let data = clip.imageData {
            UIPasteboard.general.setItems([[clip.mime ?? UTType.png.identifier: data]], options: [.localOnly: true])
        }
    }

    nonisolated static func writePasteboard(text: String, expiresAfter ttl: TimeInterval?) {
        var options: [UIPasteboard.OptionsKey: Any] = [.localOnly: true]
        if let ttl { options[.expirationDate] = Date().addingTimeInterval(ttl) }
        UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: text]], options: options)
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
