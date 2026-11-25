import AppKit
import CoreImage
import CryptoKit
import Darwin
import Foundation
import Network
import Security

/// Cross-device clipboard sync (SSE + REST, no dependencies), ported from
/// Clipline and evolved for PolaClip:
/// - its own preferences, device id and keychain token (`io.github.ctrixin.polaclip`);
/// - host mode on port 8766 by default, so it never collides with Clipline's 8765;
/// - optional `target_device` / `target_device_id` for sending to one device;
/// - one-time codes (`kind == "otp"` or a `ttl_seconds` field) that go straight
///   to the clipboard and never into history.
/// It still talks the same protocol, so it can share a `clip-hub` with Clipline.
@MainActor
final class CrossSync: ObservableObject {
    static let shared = CrossSync()

    enum ConnectionState: Equatable {
        case disabled, connecting, connected
        case error(String)

        var label: String {
            switch self {
            case .disabled: return "未开启"
            case .connecting: return "连接中…"
            case .connected: return "已连接"
            case .error(let msg): return msg
            }
        }
    }

    struct RemoteDevice: Codable, Equatable, Identifiable, Hashable {
        let deviceID: String?
        let name: String
        let platform: String
        let connected_at: String?
        /// Relay v2.1: where this device's quiet LAN inbox listens (E2EE mode).
        var lanURL: String? = nil
        var id: String { (deviceID?.isEmpty == false ? deviceID! : name) }

        enum CodingKeys: String, CodingKey {
            case deviceID = "id"
            case name, platform, connected_at
            case lanURL = "lan_url"
        }

        var sourcePlatform: SourcePlatform { SourcePlatform(platform: platform, deviceName: name) }
    }

    struct ClipEvent: Codable {
        /// Hub / relay sequence number (absent on a direct LAN envelope).
        let id: Int64?
        let kind: String
        let text: String?
        let mime: String?
        let data_base64: String?
        let hash: String?
        let device: String
        let device_id: String?
        let platform: String?
        let target_device: String?
        let target_device_id: String?
        let ttl_seconds: Double?
        let ephemeral: Bool?
        // `kind == "e2ee"` envelopes (see RelayCrypto).
        var nonce: String? = nil
        var ciphertext: String? = nil
        var meta_kind: String? = nil
    }

    private struct ReadyPayload: Codable {
        let clients: Int?
        let devices: [RemoteDevice]?
        let latest_id: Int64?
        /// A random id per hub process (A10): a new one means the hub
        /// restarted and its clip ids started over from 1.
        let instance_id: String?
    }

    struct PushPayload: Codable {
        let kind: String
        let text: String?
        let mime: String?
        let data_base64: String?
        let device: String
        let device_id: String
        let platform: String
        let target_device: String?
        let target_device_id: String?
    }

    private struct PairPayload: Codable {
        let hub: String
        let token: String
    }

    struct Outbound {
        let kind: String
        let raw: Data
        let target: RemoteDevice?
    }

    // MARK: Persisted settings

    private enum Keys {
        static let enabled = "sync.enabled"
        static let hostMode = "sync.hostMode"
        static let hostPort = "sync.hostPort"
        static let hubURL = "sync.hubURL"
        static let deviceName = "sync.deviceName"
        static let deviceId = "sync.deviceId"
        static let lastWorkingHub = "sync.lastWorkingHub"
        static let syncImages = "sync.syncImages"
        static let e2eeRelay = "sync.e2eeRelay"
        static let e2eeRoomID = "sync.e2eeRoomID"
    }

    /// The 0600 file (next to the token) holding the end-to-end key.
    static let e2eeKeyFileName = "e2ee-key"

    private let ud: UserDefaults
    /// Where the 0600 token file lives (tests pass a temp folder).
    let tokenDirectory: URL

    @Published var isEnabled: Bool {
        didSet {
            ud.set(isEnabled, forKey: Keys.enabled)
            guard !suppressAutoRestart else { return }
            if isEnabled { restart() } else { stop() }
        }
    }

    @Published var hostMode: Bool {
        didSet {
            ud.set(hostMode, forKey: Keys.hostMode)
            if hostMode && token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                token = Self.randomToken()
            }
            if isEnabled && !suppressAutoRestart { restart() }
        }
    }

    @Published var hostPort: Int {
        didSet { ud.set(hostPort, forKey: Keys.hostPort) }
    }

    /// Comma-separated fallbacks, e.g. "http://100.x.y.z:8765,https://example.com/clipsync".
    @Published var hubURL: String {
        didSet { ud.set(hubURL, forKey: Keys.hubURL) }
    }

    @Published var token: String {
        didSet { TokenStore.save(token, directory: tokenDirectory) }
    }

    @Published var deviceName: String {
        didSet {
            ud.set(deviceName, forKey: Keys.deviceName)
            guard deviceName != oldValue, isEnabled, !suppressAutoRestart else { return }
            scheduleDeviceNameReconnect()
        }
    }

    @Published var syncImages: Bool {
        didSet { ud.set(syncImages, forKey: Keys.syncImages) }
    }

    /// E2EE relay mode: the end-to-end key (base64url, 32 bytes). Lives only
    /// in a 0600 file on this Mac and never travels to the relay.
    @Published var e2eeKey: String {
        didSet { TokenStore.save(e2eeKey, directory: tokenDirectory, name: Self.e2eeKeyFileName) }
    }
    /// The relay base (e.g. `https://polaclip.evilsngx.ccwu.cc`) and room id.
    @Published var e2eeRelay: String {
        didSet { ud.set(e2eeRelay, forKey: Keys.e2eeRelay) }
    }
    @Published var e2eeRoomID: String {
        didSet { ud.set(e2eeRoomID, forKey: Keys.e2eeRoomID) }
    }
    /// The path the last clip took (E2EE mode).
    @Published private(set) var lastRoute: SyncRoute = .lanPreferred
    /// This Mac's quiet LAN inbox, advertised to the relay as `lan_url`.
    @Published private(set) var lanListenURL: String = ""

    @Published private(set) var state: ConnectionState = .disabled
    @Published private(set) var onlineDevices: [RemoteDevice] = []
    @Published private(set) var activeHubURL: String = ""
    /// Actual bound port when running in host mode (auto-falls back if `hostPort` is occupied).
    @Published private(set) var activeHostPort: Int = 0
    var effectiveHostPort: Int { activeHostPort > 0 ? activeHostPort : hostPort }
    /// Whether the connected hub forwards `target_device_id` itself. Older
    /// hubs broadcast every clip; receivers still drop what is not for them.
    @Published private(set) var hubSupportsTargets = false
    /// The host's 6-digit pairing PIN (host mode only), and when it rotates.
    @Published private(set) var pairPin: String = ""
    @Published private(set) var pairPinExpiresAt: Date?
    /// Short feedback for kick / reset / pairing actions, shown in Settings.
    @Published var lastActionMessage: String?
    /// Nearby PolaClip hosts on the LAN (Bonjour `_polaclip._tcp.`).
    let lanDiscovery = LanDiscovery()
    private var lanAdvertiser: LanAdvertiser?

    /// A remote text or image that passed routing; the app puts it in the drawer.
    var onRemoteText: ((String, ClipSender) -> Void)?
    var onRemoteImage: ((Data, ClipSender) -> Void)?
    /// A one-time code: clipboard + toast, never history.
    var onOTP: ((String, TimeInterval, ClipSender) -> Void)?
    var blockedDeviceIDs: () -> Set<String> = { [] }

    private var sseTask: Task<Void, Never>?
    private var localHub: LocalSyncHub?
    private var wakeObserver: Any?
    private var pathMonitor: NWPathMonitor?
    private var lastPathSignature: String?
    private var networkDebounceWork: DispatchWorkItem?
    private var nameChangeDebounceWork: DispatchWorkItem?
    /// Delay before reconnecting SSE after editing `deviceName` so typing doesn't churn connections.
    static let deviceNameDebounceSeconds: TimeInterval = 0.8
    private var suppressAutoRestart = false
    private let maxBytes = 10 * 1024 * 1024
    /// Hashes this device just *sent*: a clip bouncing straight back with the
    /// same content is an echo and is dropped. Inbound clips are NOT recorded
    /// here, so a legitimate repeat send from another device (A → B → A) lands.
    private var recentHashes: [String: Date] = [:]
    /// Identity of inbound events already handled (envelope nonce, or hub
    /// instance + clip id), so one clip arriving over LAN and relay, or replayed
    /// over SSE, is applied once without swallowing a genuine repeat.
    private var seenEventKeys: [String: Date] = [:]
    /// Outbound echo suppression (A11): only hashes that just *arrived* from
    /// another device. A local re-copy (A → B → A) is never blocked.
    private var remoteEchoHashes: [String: Date] = [:]
    /// The hub's `instance_id` from the last `ready` (A10).
    private(set) var lastHubInstanceID: String?
    let deviceID: String
    private var lastWorkingHub: String = ""
    private(set) var lastClipID: Int64 = 0
    private var pendingOutbound: [Outbound] = []
    private var diagLogs: [String] = []

    private convenience init() {
        self.init(defaults: AppIdentity.defaults, tokenDirectory: TokenStore.defaultDirectory, observeSystem: true)
    }

    /// Tests build an isolated instance: their own defaults suite, a temp
    /// token folder, no wake / network observers.
    init(defaults: UserDefaults, tokenDirectory: URL, observeSystem: Bool) {
        ud = defaults
        self.tokenDirectory = tokenDirectory
        let defaultName = Host.current().localizedName ?? ProcessInfo.processInfo.hostName
        let savedID = ud.string(forKey: Keys.deviceId) ?? ""
        if savedID.isEmpty {
            let newID = UUID().uuidString.lowercased()
            ud.set(newID, forKey: Keys.deviceId)
            deviceID = newID
        } else {
            deviceID = savedID
        }
        lastWorkingHub = ud.string(forKey: Keys.lastWorkingHub) ?? ""
        let savedPort = ud.integer(forKey: Keys.hostPort)
        let savedDevice = ud.string(forKey: Keys.deviceName) ?? ""

        isEnabled = ud.bool(forKey: Keys.enabled)
        hostMode = ud.bool(forKey: Keys.hostMode)
        hostPort = savedPort > 0 ? savedPort : AppIdentity.defaultHostPort
        hubURL = ud.string(forKey: Keys.hubURL) ?? ""
        token = TokenStore.load(directory: tokenDirectory, migrateKeychain: observeSystem)
        deviceName = savedDevice.isEmpty ? defaultName : savedDevice
        syncImages = ud.object(forKey: Keys.syncImages) == nil ? true : ud.bool(forKey: Keys.syncImages)
        e2eeKey = TokenStore.load(directory: tokenDirectory, name: Self.e2eeKeyFileName)
        e2eeRelay = ud.string(forKey: Keys.e2eeRelay) ?? ""
        e2eeRoomID = ud.string(forKey: Keys.e2eeRoomID) ?? ""
        lanDiscovery.ownDeviceID = deviceID

        guard observeSystem else { return }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isEnabled else { return }
                self.logDiag("system wake -> reconnect")
                self.restart()
            }
        }

        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let sig = "\(path.status)-\(path.availableInterfaces.map { $0.name }.joined(separator: ","))"
            DispatchQueue.main.async {
                guard let self else { return }
                let prev = self.lastPathSignature
                self.lastPathSignature = sig
                guard prev != nil, prev != sig, self.isEnabled, path.status == .satisfied else { return }
                self.networkDebounceWork?.cancel()
                let work = DispatchWorkItem { [weak self] in
                    guard let self, self.isEnabled else { return }
                    self.logDiag("network path changed (\(sig)) -> reconnect")
                    self.restart()
                }
                self.networkDebounceWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: work)
            }
        }
        monitor.start(queue: DispatchQueue(label: "io.github.ctrixin.polaclip.netmon"))
        pathMonitor = monitor
    }

    func logDiag(_ message: String) {
        let ts = ISO8601DateFormatter().string(from: Date())
        diagLogs.append("[\(ts)] \(message)")
        if diagLogs.count > 40 { diagLogs.removeFirst(diagLogs.count - 40) }
    }

    func diagnosticReport() -> String {
        let header = [
            "PolaClip macOS \(AppIdentity.version)",
            "device=\(deviceName) id=\(deviceID.prefix(8))",
            "enabled=\(isEnabled) hostMode=\(hostMode) port=\(hostPort) bound=\(effectiveHostPort) state=\(state.label)",
            "activeHub=\(activeHubURL.isEmpty ? "-" : activeHubURL) targets=\(hubSupportsTargets)",
            "candidates=\(candidateURLs().joined(separator: ","))",
            "online=\(onlineDevices.map { "\($0.name)(\($0.platform))" }.joined(separator: ", "))",
            "lastClipID=\(lastClipID) pendingOutbound=\(pendingOutbound.count)",
            "e2ee=\(e2eeActive) room=\(e2eeRoomID.prefix(6))… route=\(lastRoute.rawValue) lan=\(lanListenURL.isEmpty ? "-" : lanListenURL)",
            "--- recent logs ---"
        ]
        return (header + diagLogs).joined(separator: "\n")
    }

    /// Devices other than this Mac, for the drawer's ports bar.
    var otherDevices: [RemoteDevice] {
        onlineDevices.filter { dev in
            if let id = dev.deviceID, !id.isEmpty { return id != deviceID }
            return dev.name != deviceName
        }
    }

    // MARK: Lifecycle

    func startIfEnabled() {
        guard isEnabled else { state = .disabled; return }
        restart()
    }

    func restart() {
        stop()
        guard isEnabled else { state = .disabled; return }

        var tok = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if hostMode {
            if tok.isEmpty {
                tok = Self.randomToken()
                token = tok
            }
            let dev = deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
            let finalDev = dev.isEmpty ? "mac" : dev
            let devID = deviceID
            let finalTok = tok
            let hub = LocalSyncHub(port: UInt16(clamping: hostPort), token: finalTok)
            hub.onListenerReady = { [weak self, weak hub] actualPort in
                DispatchQueue.main.async {
                    guard let self, let hub, self.localHub === hub else { return }
                    let bound = Int(actualPort)
                    self.activeHostPort = bound
                    if bound != self.hostPort {
                        self.lastActionMessage = "端口 \(self.hostPort) 已被占用，已自动切换至端口 \(bound)"
                    }
                    self.lanAdvertiser?.stop()
                    let adv = LanAdvertiser(name: dev.isEmpty ? "Mac" : dev, hostID: devID, port: bound)
                    adv.start()
                    self.lanAdvertiser = adv
                    let localCandidates = ["http://127.0.0.1:\(bound)"]
                    self.logDiag("host ready port=\(bound) candidates=\(localCandidates.joined(separator: ","))")
                    self.sseTask?.cancel()
                    self.sseTask = Task { [weak self] in
                        await self?.runSSELoop(candidates: localCandidates, token: finalTok, device: finalDev, deviceID: devID)
                    }
                }
            }
            hub.onListenerFailed = { [weak self, weak hub] msg in
                DispatchQueue.main.async {
                    guard let self, let hub, self.localHub === hub else { return }
                    self.logDiag("local hub listener failed: \(msg)")
                    self.lanAdvertiser?.stop()
                    self.lanAdvertiser = nil
                    self.sseTask?.cancel()
                    self.sseTask = nil
                    self.pairPin = ""
                    self.pairPinExpiresAt = nil
                    self.activeHostPort = 0
                    self.state = .error("端口 \(self.hostPort) 被占用或启动失败")
                }
            }
            hub.ownerDeviceID = deviceID
            hub.advertisedHost = Self.detectLANIP() ?? Self.detectTailscaleIP()
            hub.onPairPinChanged = { [weak self, weak hub] pin, expires in
                DispatchQueue.main.async {
                    guard let self, let hub, self.localHub === hub else { return }
                    self.pairPin = pin
                    self.pairPinExpiresAt = expires
                }
            }
            if hub.start() {
                localHub = hub
                let current = hub.currentPairPin()
                pairPin = current.pin
                pairPinExpiresAt = current.expiresAt
                state = .connecting
                return
            } else {
                state = .error("端口 \(hostPort) 启动失败")
                return
            }
        }

        if e2eeActive {
            startE2EE()
            return
        }

        let candidates = hostMode ? ["http://127.0.0.1:\(effectiveHostPort)"] : orderedCandidates()
        guard !candidates.isEmpty, !tok.isEmpty else {
            state = .error("请粘贴配对码或开启主机")
            return
        }
        state = .connecting
        let dev = deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalDev = dev.isEmpty ? "mac" : dev
        let devID = deviceID
        logDiag("restart candidates=\(candidates.joined(separator: ","))")

        sseTask = Task { [weak self] in
            if self?.hostMode == true { try? await Task.sleep(nanoseconds: 250_000_000) }
            await self?.runSSELoop(candidates: candidates, token: tok, device: finalDev, deviceID: devID)
        }
    }

    // MARK: E2EE relay + LAN fast path

    /// E2EE relay mode: an end-to-end key is set and this Mac is not the LAN host.
    var e2eeActive: Bool {
        !hostMode && !e2eeKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The full room, when every piece is present and well-formed.
    var e2eeConfig: RelayCrypto.RoomConfig? {
        guard e2eeActive, let relay = RelayCrypto.normalizeRelay(e2eeRelay) else { return nil }
        let cfg = RelayCrypto.RoomConfig(relay: relay, roomID: e2eeRoomID,
                                         roomAuth: token.trimmingCharacters(in: .whitespacesAndNewlines),
                                         e2eeKey: e2eeKey.trimmingCharacters(in: .whitespacesAndNewlines))
        return cfg.isValid ? cfg : nil
    }

    /// Bumped by every restart, so late listener callbacks from an old run are dropped.
    private var runGeneration = 0

    /// Starts the quiet LAN inbox (8766…8774, room-auth protected), then the
    /// relay SSE stream advertising it as `lan_url`.
    private func startE2EE() {
        guard let cfg = e2eeConfig else {
            state = .error("E2EE 配对信息不完整，请重新导入配对码")
            return
        }
        state = .connecting
        lastRoute = .lanPreferred
        runGeneration += 1
        let gen = runGeneration
        let hub = LocalSyncHub(port: UInt16(clamping: AppIdentity.defaultHostPort), token: cfg.roomAuth)
        hub.directClipHandler = directLanHandler(key: cfg.e2eeKey)
        hub.onListenerReady = { [weak self, weak hub] port in
            DispatchQueue.main.async {
                guard let self, let hub, self.localHub === hub, self.runGeneration == gen else { return }
                if let ip = Self.detectLANIP() { self.lanListenURL = "http://\(ip):\(port)" }
                self.logDiag("e2ee LAN inbox ready port=\(port) lan=\(self.lanListenURL.isEmpty ? "-" : self.lanListenURL)")
                self.beginE2EEStream(cfg, generation: gen)
            }
        }
        hub.onListenerFailed = { [weak self, weak hub] msg in
            DispatchQueue.main.async {
                guard let self, let hub, self.localHub === hub, self.runGeneration == gen else { return }
                self.logDiag("e2ee LAN inbox failed: \(msg) (relay only)")
                self.lanListenURL = ""
                self.beginE2EEStream(cfg, generation: gen)
            }
        }
        if hub.start() {
            localHub = hub
            // Never wait on the LAN inbox for long: the relay is the safety net.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                guard let self, self.runGeneration == gen, self.isEnabled, self.e2eeActive else { return }
                self.beginE2EEStream(cfg, generation: gen)
            }
        } else {
            beginE2EEStream(cfg, generation: gen)
        }
    }

    private func beginE2EEStream(_ cfg: RelayCrypto.RoomConfig, generation: Int) {
        guard sseTask == nil, runGeneration == generation, isEnabled else { return }
        let dev = deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalDev = dev.isEmpty ? "mac" : dev
        let devID = deviceID
        let lan = lanListenURL
        hubSupportsTargets = true   // relay v2.1 always routes target_device_id
        logDiag("e2ee relay \(cfg.relay) room=\(cfg.roomID.prefix(6))…")
        sseTask = Task { [weak self] in
            await self?.runSSELoop(candidates: [cfg.roomBaseURL], token: cfg.roomAuth, device: finalDev,
                                   deviceID: devID, e2ee: true, lanURL: lan.isEmpty ? nil : lan)
        }
    }

    /// The LAN inbox handler: authenticated-decrypts on the hub's queue (so
    /// the sender gets an honest 200 / 400), then routes on the main actor.
    func directLanHandler(key: String) -> @Sendable (Data) -> Bool {
        return { [weak self] body in
            guard let (ev, inner) = CrossSync.decryptEnvelope(body, key: key) else { return false }
            Task { @MainActor in self?.handleDecryptedClip(ev, inner) }
            return true
        }
    }

    /// Decodes an `e2ee` envelope and opens it with `key`; nil on any failure.
    nonisolated static func decryptEnvelope(_ body: Data, key: String) -> (ClipEvent, RelayCrypto.InnerPayload)? {
        guard let ev = try? JSONDecoder().decode(ClipEvent.self, from: body), ev.kind == "e2ee",
              let nonce = ev.nonce, let ct = ev.ciphertext,
              let inner = try? RelayCrypto.decryptInner(nonce: nonce, ciphertext: ct, keyB64url: key) else { return nil }
        return (ev, inner)
    }

    /// A LAN-delivered envelope (tests call it directly). True when it decrypted.
    @discardableResult
    func onDirectLanClip(_ body: Data) -> Bool {
        let key = e2eeKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, let (ev, inner) = Self.decryptEnvelope(body, key: key) else {
            logDiag("LAN direct clip rejected (not decryptable)")
            return false
        }
        handleDecryptedClip(ev, inner)
        return true
    }

    /// One decrypted clip, whichever path it came by. Dedup is by envelope
    /// nonce (the same envelope may arrive over LAN and the relay) and by
    /// content hash (the regular 15 s window).
    func handleDecryptedClip(_ ev: ClipEvent, _ inner: RelayCrypto.InnerPayload) {
        if let nonce = ev.nonce {
            let key = "nonce:" + nonce
            guard !seenEvent(key) else { return }
            markEvent(key)
        }
        let isImage = inner.kind == "image"
        let image = isImage ? inner.contentBytes : nil
        if isImage && (image?.isEmpty ?? true) { return }
        let fields = IncomingClipFields(kind: inner.kind, text: inner.text, hasImage: isImage,
                                        device: ev.device, deviceID: ev.device_id, platform: ev.platform,
                                        targetDevice: ev.target_device, targetDeviceID: ev.target_device_id,
                                        ttlSeconds: inner.ttl_seconds ?? ev.ttl_seconds,
                                        ephemeral: ev.ephemeral == true || inner.kind == "otp")
        let decision = IncomingRouter.route(fields, localDeviceID: deviceID, localDeviceName: deviceName,
                                            blockedDeviceIDs: blockedDeviceIDs())
        let sender = ClipSender(name: ev.device, id: ev.device_id, platform: ev.platform)
        switch decision {
        case .otp(let code, let ttl):
            onOTP?(code, ttl, sender)
        case .text(let text):
            let hash = Self.computeHash(kind: "text", raw: Data(text.utf8))
            guard !seenRecently(hash) else { return }   // echo of our own send
            markRemoteEcho(hash)
            onRemoteText?(text, sender)
        case .image:
            guard syncImages, let image else { return }
            let hash = Self.computeHash(kind: "image", raw: image)
            guard !seenRecently(hash) else { return }   // echo of our own send
            markRemoteEcho(hash)
            onRemoteImage?(image, sender)
        case .ignoreSelf, .ignoreNotForMe, .ignoreBlocked, .ignoreEmpty:
            break
        }
    }

    /// 「一键创建 E2EE 同步房间」 on the public relay.
    func createE2EERoom(relay: String = RelayCrypto.defaultPublicRelay, connect: Bool = true) {
        applyE2EE(RelayCrypto.generateRoom(relay: relay), connect: connect)
    }

    /// Adopts a room (created here or imported from `polaclip://e2ee?…`).
    func applyE2EE(_ cfg: RelayCrypto.RoomConfig, connect: Bool = true) {
        suppressAutoRestart = true
        hostMode = false
        e2eeRelay = cfg.relay
        e2eeRoomID = cfg.roomID
        e2eeKey = cfg.e2eeKey
        hubURL = cfg.roomBaseURL
        token = cfg.roomAuth
        lastWorkingHub = ""
        ud.removeObject(forKey: Keys.lastWorkingHub)
        lastClipID = 0
        lastHubInstanceID = nil
        lastRoute = .lanPreferred
        if connect { isEnabled = true }
        suppressAutoRestart = false
        if connect { restart() }
    }

    /// Forgets the end-to-end key (0600 file included), relay and room.
    func clearE2EE() {
        e2eeKey = ""
        TokenStore.save("", directory: tokenDirectory, name: Self.e2eeKeyFileName)
        e2eeRelay = ""
        e2eeRoomID = ""
        lanListenURL = ""
        lastRoute = .lanPreferred
    }

    private func scheduleDeviceNameReconnect() {
        nameChangeDebounceWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isEnabled, !self.suppressAutoRestart else { return }
            self.restart()
        }
        nameChangeDebounceWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.deviceNameDebounceSeconds, execute: work)
    }

    func stop() {
        nameChangeDebounceWork?.cancel()
        nameChangeDebounceWork = nil
        sseTask?.cancel()
        sseTask = nil
        localHub?.stop()
        localHub = nil
        lanAdvertiser?.stop()
        lanAdvertiser = nil
        pairPin = ""
        pairPinExpiresAt = nil
        onlineDevices = []
        activeHubURL = ""
        activeHostPort = 0
        hubSupportsTargets = false
        lanListenURL = ""
        if !isEnabled { state = .disabled }
    }

    private func candidateURLs() -> [String] {
        hubURL.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/")) }
            .filter { !$0.isEmpty }
    }

    private func orderedCandidates() -> [String] {
        var list = candidateURLs()
        if !lastWorkingHub.isEmpty, let idx = list.firstIndex(of: lastWorkingHub), idx > 0 {
            list.remove(at: idx)
            list.insert(lastWorkingHub, at: 0)
        }
        return list
    }

    // MARK: Pairing

    var shareableHubURL: String {
        if hostMode {
            let ip = Self.detectTailscaleIP() ?? Self.detectLANIP() ?? "127.0.0.1"
            return "http://\(ip):\(effectiveHostPort)"
        }
        if let https = candidateURLs().first(where: { $0.lowercased().hasPrefix("https://") }) { return https }
        let base = (activeHubURL.isEmpty ? candidateURLs().first : activeHubURL) ?? "http://127.0.0.1:\(effectiveHostPort)"
        guard var comps = URLComponents(string: base), let host = comps.host?.lowercased(),
              host == "127.0.0.1" || host == "localhost" else { return base }
        if let ip = Self.detectTailscaleIP() ?? Self.detectLANIP() {
            comps.host = ip
            return comps.string ?? base
        }
        return base
    }

    /// `polaclip://pair?hub=…&token=…`, what the PolaClip apps scan.
    var pairingCode: String {
        if let cfg = e2eeConfig { return cfg.pairingURI }
        let tok = token.trimmingCharacters(in: .whitespacesAndNewlines)
        var comps = URLComponents()
        comps.scheme = AppIdentity.urlScheme
        comps.host = "pair"
        comps.queryItems = [URLQueryItem(name: "hub", value: shareableHubURL), URLQueryItem(name: "token", value: tok)]
        return comps.string ?? ""
    }

    /// The legacy `clipsync://` code, for Clipline-era clients.
    var legacyPairingCode: String {
        let payload = PairPayload(hub: shareableHubURL, token: token.trimmingCharacters(in: .whitespacesAndNewlines))
        guard let data = try? JSONEncoder().encode(payload) else { return "" }
        return "clipsync://" + data.base64EncodedString()
    }

    /// Opens the hub's mini web page with the token in the fragment.
    var pairingWebURL: String {
        let tok = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !tok.isEmpty else { return shareableHubURL }
        let encoded = tok.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? tok
        return "\(shareableHubURL)/#pair=\(encoded)"
    }

    private nonisolated static let pairingStripSet = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'<>`"))

    /// `polaclip://e2ee?…` relay invites: recognised, but never a hub pairing.
    nonisolated static func isE2EEInvite(_ raw: String) -> Bool {
        let s = raw.trimmingCharacters(in: pairingStripSet).lowercased()
        return s.hasPrefix("polaclip://e2ee?") || s.hasPrefix("polaclip://e2ee/?") || s == "polaclip://e2ee"
    }

    /// Parses a hub pairing in any accepted shape (same contract as the shared
    /// vectors in `android/tests/pairing_vectors.tsv`). Every hub must be a
    /// plain `http`/`https` URL with a host and without userinfo
    /// (`user@host`, `user:pass@host`); `file:`, `javascript:`, `ftp:` and the
    /// like are rejected, whichever encoding the pairing arrived in. A pairing
    /// may carry several comma-separated hubs.
    nonisolated static func parsePairing(_ raw: String) -> (hub: String, token: String)? {
        let s = raw.trimmingCharacters(in: pairingStripSet)
        guard !s.isEmpty, s.count <= 4096, !isE2EEInvite(s) else { return nil }
        let lower = s.lowercased()

        func decodeBase64(_ b64Raw: String) -> Data? {
            var b64 = b64Raw
                .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "/")))
                .replacingOccurrences(of: "-", with: "+")
                .replacingOccurrences(of: "_", with: "/")
            let rem = b64.count % 4
            if rem != 0 { b64 += String(repeating: "=", count: 4 - rem) }
            return Data(base64Encoded: b64, options: .ignoreUnknownCharacters)
        }
        func decodeJSON(_ data: Data) -> (hub: String, token: String)? {
            guard let pair = try? JSONDecoder().decode(PairPayload.self, from: data) else { return nil }
            return make(hub: pair.hub, token: pair.token)
        }

        if s.hasPrefix("{") { return decodeJSON(Data(s.utf8)) }

        // "http://host:8765 TOKEN" / two lines: a bare hub URL plus its token.
        let parts = s.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" || $0 == "\r" }).map(String.init)
        if parts.count == 2, parts[0].lowercased().hasPrefix("http://") || parts[0].lowercased().hasPrefix("https://") {
            return make(hub: parts[0], token: parts[1])
        }
        guard parts.count == 1 else { return nil }

        for scheme in ["\(AppIdentity.urlScheme)://", "clipsync://"] where lower.hasPrefix(scheme) {
            let rest = String(s.dropFirst(scheme.count))
            let restLower = rest.lowercased()
            if restLower.hasPrefix("pair?") || restLower.hasPrefix("pair/?") {
                let query = String(rest.drop(while: { $0 != "?" }).dropFirst())
                let items = URLComponents(string: "x://x?\(query)")?.queryItems ?? []
                if let hub = items.first(where: { $0.name == "hub" })?.value,
                   let tok = items.first(where: { $0.name == "token" })?.value {
                    return make(hub: hub, token: tok)
                }
                if let b64 = items.first(where: { $0.name == "data" })?.value, let data = decodeBase64(b64) {
                    return decodeJSON(data)
                }
                return nil
            }
            guard let data = decodeBase64(rest) else { return nil }
            return decodeJSON(data)
        }

        if let comps = URLComponents(string: s), let scheme = comps.scheme?.lowercased(),
           scheme == "http" || scheme == "https", let host = comps.host, !host.isEmpty {
            var pairToken: String?
            if let frag = comps.fragment, !frag.isEmpty {
                pairToken = URLComponents(string: "x://x?\(frag)")?.queryItems?.first(where: { $0.name == "pair" })?.value
            }
            if (pairToken ?? "").isEmpty {
                pairToken = comps.queryItems?.first(where: { $0.name == "pair" })?.value
            }
            guard let tok = pairToken else { return nil }
            let portPart = comps.port.map { ":\($0)" } ?? ""
            let pathPart = comps.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let hub = "\(scheme)://\(host)\(portPart)" + (pathPart.isEmpty ? "" : "/\(pathPart)")
            return make(hub: hub, token: tok)
        }
        return nil
    }

    /// nil unless every hub is acceptable and the token is non-empty without whitespace.
    nonisolated private static func make(hub: String, token: String) -> (hub: String, token: String)? {
        let tok = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !tok.isEmpty, tok.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { return nil }
        let pieces = hub.split(separator: ",")
        let hubs = pieces.compactMap { normalizeHub(String($0)) }
        guard !hubs.isEmpty, hubs.count == pieces.count else { return nil }
        return (hubs.joined(separator: ","), tok)
    }

    nonisolated static func normalizeHub(_ raw: String) -> String? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let c = URLComponents(string: s), let scheme = c.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = c.host, !host.isEmpty, c.user == nil, c.password == nil else { return nil }
        // Belt and braces: no '@' anywhere in the authority.
        let authority = s.dropFirst(scheme.count + 3).prefix(while: { $0 != "/" && $0 != "?" && $0 != "#" })
        return authority.contains("@") ? nil : s
    }

    @discardableResult
    func importPairing(_ raw: String) -> Bool {
        if let room = RelayCrypto.parsePairingURI(raw) {
            applyE2EE(room)
            return true
        }
        guard let parsed = Self.parsePairing(raw) else { return false }
        suppressAutoRestart = true
        clearE2EE()
        hostMode = false
        hubURL = parsed.hub
        token = parsed.token
        lastClipID = 0
        lastHubInstanceID = nil
        isEnabled = true
        suppressAutoRestart = false
        restart()
        return true
    }

    // MARK: Copying pairing secrets (A3)

    /// How long a copied pairing code / PIN may sit on the clipboard.
    nonisolated static let sensitiveClipboardLifetime: TimeInterval = 60

    /// The one way Settings copies a pairing code, invite link or PIN:
    /// - marked Concealed + Transient, so other clipboard managers skip it;
    /// - `ownChangeCount` set, so PolaClip itself never files it into the
    ///   drawer nor broadcasts it (with the token inside) to every peer;
    /// - wiped after `wipeAfter` seconds, but only if nothing else was copied since.
    /// Returns the pasteboard change count it wrote.
    @discardableResult
    static func copySensitivePairing(_ text: String, pasteboard pb: NSPasteboard = .general,
                                     wipeAfter: TimeInterval = sensitiveClipboardLifetime) -> Int {
        pb.clearContents()
        pb.declareTypes([.string, ClipboardWatcher.concealedType, ClipboardWatcher.transientType], owner: nil)
        pb.setString(text, forType: .string)
        pb.setString("", forType: ClipboardWatcher.concealedType)
        pb.setString("", forType: ClipboardWatcher.transientType)
        let count = pb.changeCount
        ClipboardWatcher.ownChangeCount = count
        DispatchQueue.main.asyncAfter(deadline: .now() + wipeAfter) {
            MainActor.assumeIsolated {
                guard pb.changeCount == count else { return }
                pb.clearContents()
                ClipboardWatcher.ownChangeCount = pb.changeCount
            }
        }
        return count
    }

    /// "482916" → "482 916", easier to read aloud and type.
    nonisolated static func formatPin(_ pin: String) -> String {
        guard pin.count == 6 else { return pin }
        return "\(pin.prefix(3)) \(pin.suffix(3))"
    }

    /// Shows a fresh PIN on the host (the old one stops working).
    func rotatePairPin() {
        guard let hub = localHub else { return }
        hub.rotatePairPin()
        let current = hub.currentPairPin()
        pairPin = current.pin
        pairPinExpiresAt = current.expiresAt
    }

    /// Card 1: this Mac becomes the host and starts syncing.
    func becomeHost() {
        suppressAutoRestart = true
        hostMode = true
        isEnabled = true
        suppressAutoRestart = false
        restart()
    }

    // MARK: Host controls: kick, token reset, leave

    /// Disconnects one device. In host mode it goes straight to the local
    /// hub; otherwise through `POST /api/devices/kick` on the active hub.
    func kickDevice(_ device: RemoteDevice, completion: ((Bool) -> Void)? = nil) {
        let label = device.name
        if hostMode, let hub = localHub {
            let n = hub.kick(deviceID: device.deviceID, name: device.deviceID == nil ? device.name : nil)
            lastActionMessage = n > 0 ? "已断开 \(label)" : "\(label) 已不在线或不能断开"
            logDiag("kick \(label) (host) -> \(n)")
            completion?(n > 0)
            return
        }
        let base = activeHubURL.isEmpty ? (orderedCandidates().first ?? "") : activeHubURL
        let tok = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !base.isEmpty, !tok.isEmpty, let url = URL(string: "\(base)/api/devices/kick") else {
            lastActionMessage = "未连接到 Hub，无法断开"
            completion?(false)
            return
        }
        var body: [String: String] = [:]
        if let id = device.deviceID, !id.isEmpty { body["device_id"] = id } else { body["device"] = device.name }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.assumesHTTP3Capable = false
        req.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        lastActionMessage = "正在断开 \(label)…"
        Task { [weak self] in
            var ok = false
            var msg = "断开 \(label) 失败"
            do {
                let (data, resp) = try await Self.makeSession(for: base, sse: false).data(for: req)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                if code == 200 {
                    let n = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["kicked"] as? Int ?? 0
                    ok = n > 0
                    msg = ok ? "已断开 \(label)" : "\(label) 已不在线或不能断开"
                } else if code == 404 {
                    msg = "该 Hub 版本不支持断开设备"
                } else if code == 401 {
                    msg = "Token 无效，无法断开"
                } else {
                    msg = "断开失败（HTTP \(code)）"
                }
            } catch {
                self?.logDiag("kick \(label) failed: \(error.localizedDescription)")
            }
            self?.lastActionMessage = msg
            completion?(ok)
        }
    }

    /// Host mode: a new random token; every remote client is revoked and must
    /// pair again. The local hub restarts with the new token.
    func resetHostToken() {
        guard hostMode else { return }
        let newToken = Self.randomToken()
        localHub?.revokeAllAndRotateToken(newToken)
        token = newToken
        lastActionMessage = "Token 已重置，所有其它设备已下线，需重新配对"
        logDiag("host token reset")
        guard isEnabled else { return }
        stop()
        state = .connecting
        // Let the revoked frames flush and the old port close before rebinding.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self, self.isEnabled, self.hostMode else { return }
            self.restart()
        }
    }

    /// Client mode: stop syncing and forget the hub, token (0600 file
    /// included), last working hub and online devices.
    func leaveSyncGroup() {
        suppressAutoRestart = true
        isEnabled = false
        suppressAutoRestart = false
        stop()
        hubURL = ""
        token = ""
        TokenStore.save("", directory: tokenDirectory)
        lastWorkingHub = ""
        ud.removeObject(forKey: Keys.lastWorkingHub)
        lastClipID = 0
        lastHubInstanceID = nil
        pendingOutbound.removeAll()
        clearE2EE()
        onlineDevices = []
        state = .disabled
        lastActionMessage = "已退出同步并清除配对"
        logDiag("left sync group")
    }

    /// Every hub answered 401 (A12): the token is wrong or was reset while
    /// offline. Stop like `revoked` instead of retrying every few seconds.
    func handleUnauthorized() {
        logDiag("SSE 401 from every hub -> stop (token invalid)")
        sseTask?.cancel()
        suppressAutoRestart = true
        isEnabled = false
        suppressAutoRestart = false
        stop()
        state = .error("Token 无效，请重新配对")
        lastActionMessage = "Token 无效，已停止同步：请重新导入配对码或输入 6 位配对码"
    }

    /// The hub said this device was kicked or the token was reset: stop for
    /// good (no auto-reconnect) and say why.
    func handleRevoked(reason: String) {
        logDiag("revoked by hub: \(reason)")
        sseTask?.cancel()
        suppressAutoRestart = true
        isEnabled = false
        suppressAutoRestart = false
        stop()
        state = .error(reason == "token_reset" ? "已被主机断开连接（Token 已重置，请重新配对）" : "已被主机断开连接")
    }

    // MARK: LAN pairing (Bonjour + 6-digit PIN)

    enum PinExchangeResult: Equatable {
        case success(hub: String, token: String, via: String)
        case invalidPin, rateLimited, unreachable
    }

    /// Tries `POST /api/pair/exchange` on each base until one answers.
    nonisolated static func exchangePin(_ pin: String, bases: [String]) async -> PinExchangeResult {
        let digits = LocalSyncHub.normalizePin(pin)
        guard digits.count == 6 else { return .invalidPin }
        var sawInvalid = false
        var sawLimited = false
        for base in bases {
            guard let url = URL(string: "\(base)\(LocalSyncHub.pairExchangePath)") else { continue }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.assumesHTTP3Capable = false
            req.timeoutInterval = 6
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: ["pin": digits])
            do {
                let (data, resp) = try await makeSession(for: base, sse: false).data(for: req)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                if code == 200, let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                   let hub = obj["hub"] as? String, let tok = obj["token"] as? String, !hub.isEmpty, !tok.isEmpty {
                    return .success(hub: hub.trimmingCharacters(in: CharacterSet(charactersIn: "/")), token: tok, via: base)
                }
                if code == 401 || code == 403 { sawInvalid = true; break }
                if code == 429 { sawLimited = true; break }
            } catch {
                continue
            }
        }
        if sawLimited { return .rateLimited }
        if sawInvalid { return .invalidPin }
        return .unreachable
    }

    /// 1-click 「连接」 on a nearby host: PIN → token, then connect, with
    /// the host's `.local` name kept as a fallback for when its IP changes.
    func pairWithLanHost(_ host: LanHost, pin: String, completion: @escaping (Bool, String) -> Void) {
        let bases = host.baseURLs
        guard !bases.isEmpty else { completion(false, "该主机地址尚未解析，请稍后再试"); return }
        Task { [weak self] in
            let result = await Self.exchangePin(pin, bases: bases)
            guard let self else { return }
            switch result {
            case .success(let hub, let tok, let via):
                var list = [hub]
                for b in [via] + bases where !list.contains(b) { list.append(b) }
                self.suppressAutoRestart = true
                self.clearE2EE()
                self.hostMode = false
                self.hubURL = list.joined(separator: ",")
                self.token = tok
                self.lastClipID = 0
                self.lastHubInstanceID = nil
                self.isEnabled = true
                self.suppressAutoRestart = false
                self.restart()
                self.lastActionMessage = "已连接 \(host.name)"
                completion(true, "已连接 \(host.name)")
            case .invalidPin:
                completion(false, "配对码不正确，请核对主机上显示的 6 位数字")
            case .rateLimited:
                completion(false, "尝试过于频繁，请 1 分钟后再试")
            case .unreachable:
                completion(false, "无法连接到 \(host.name)，请确认两台设备在同一局域网")
            }
        }
    }

    /// True when the configured hub list points at something other than a
    /// LAN / Tailscale address, i.e. a self-hosted server.
    var hasCustomServerURL: Bool {
        !hostMode && !e2eeActive && candidateURLs().contains { !Self.isDirectLANOrTailscale($0) }
    }

    static func makeQRCode(for string: String, size: CGFloat = 180) -> NSImage? {
        guard let data = string.data(using: .utf8), let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(data, forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let ci = filter.outputImage else { return nil }
        let scale = size / max(ci.extent.width, 1)
        let scaled = ci.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let rep = NSCIImageRep(ciImage: scaled)
        let img = NSImage(size: rep.size)
        img.addRepresentation(rep)
        return img
    }

    static func randomToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Outbound

    /// Sends a text to every device, or only to `target`.
    @discardableResult
    func pushText(_ text: String, target: RemoteDevice? = nil, completion: ((Bool) -> Void)? = nil) -> Bool {
        guard isEnabled, !text.isEmpty else { return false }
        let data = Data(text.utf8)
        guard data.count <= maxBytes else { return false }
        let hash = Self.computeHash(kind: "text", raw: data)
        if target == nil {
            guard !isRemoteEcho(hash) else { return false }
            markHash(hash)
        }
        sendAsync(Outbound(kind: "text", raw: data, target: target), completion: completion)
        return true
    }

    @discardableResult
    func pushImage(_ pngData: Data, target: RemoteDevice? = nil, completion: ((Bool) -> Void)? = nil) -> Bool {
        guard isEnabled, syncImages, !pngData.isEmpty, pngData.count <= maxBytes else { return false }
        let hash = Self.computeHash(kind: "image", raw: pngData)
        if target == nil {
            guard !isRemoteEcho(hash) else { return false }
            markHash(hash)
        }
        sendAsync(Outbound(kind: "image", raw: pngData, target: target), completion: completion)
        return true
    }

    nonisolated static func makePayload(_ item: Outbound, device: String, deviceID: String) -> PushPayload {
        PushPayload(
            kind: item.kind,
            text: item.kind == "text" ? String(data: item.raw, encoding: .utf8) : nil,
            mime: item.kind == "image" ? "image/png" : nil,
            data_base64: item.kind == "image" ? item.raw.base64EncodedString() : nil,
            device: device, device_id: deviceID, platform: "macos",
            target_device: item.target?.name,
            target_device_id: item.target?.deviceID)
    }

    private func sendAsync(_ item: Outbound, enqueueOnFail: Bool = true, completion: ((Bool) -> Void)? = nil) {
        if e2eeActive {
            sendE2EE(item, enqueueOnFail: enqueueOnFail, completion: completion)
            return
        }
        let targets = outboundBases
        let tok = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let dev = deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !targets.isEmpty, !tok.isEmpty else { completion?(false); return }
        let payload = Self.makePayload(item, device: dev.isEmpty ? "mac" : dev, deviceID: deviceID)
        guard let body = try? JSONEncoder().encode(payload) else { completion?(false); return }
        let devID = deviceID

        Task { [weak self] in
            var ok = false
            for base in targets {
                guard let url = URL(string: "\(base)/api/clip") else { continue }
                var req = URLRequest(url: url)
                req.httpMethod = "POST"
                req.assumesHTTP3Capable = false
                req.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                req.setValue(payload.device, forHTTPHeaderField: "X-Device")
                req.setValue(devID, forHTTPHeaderField: "X-Device-Id")
                req.setValue("macos", forHTTPHeaderField: "X-Platform")
                if let tid = item.target?.deviceID { req.setValue(tid, forHTTPHeaderField: "X-Target-Device-Id") }
                req.httpBody = body
                do {
                    let (_, resp) = try await Self.makeSession(for: base, sse: false).data(for: req)
                    if let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) {
                        ok = true
                        self?.rememberWorkingHub(base)
                        break
                    }
                } catch {
                    self?.logDiag("push \(item.kind) to \(base) failed: \(error.localizedDescription)")
                }
            }
            if !ok && enqueueOnFail, let self {
                self.pendingOutbound.append(item)
                if self.pendingOutbound.count > 3 { self.pendingOutbound.removeFirst(self.pendingOutbound.count - 3) }
                self.logDiag("queued outbound \(item.kind) (\(item.raw.count)B) for retry")
            }
            completion?(ok)
        }
    }

    /// Where `POST /api/clip` goes. In host mode that is the port the local
    /// hub actually bound (`effectiveHostPort`): when 8766 is taken by another
    /// service the hub falls back to 8767…, and posting to `hostPort` would
    /// hand the clip (and the Bearer token) to whatever owns 8766.
    var outboundBases: [String] {
        Self.outboundBases(hostMode: hostMode, effectivePort: effectiveHostPort,
                           activeHub: activeHubURL, candidates: orderedCandidates())
    }

    nonisolated static func outboundBases(hostMode: Bool, effectivePort: Int, activeHub: String,
                                          candidates: [String]) -> [String] {
        if hostMode { return ["http://127.0.0.1:\(effectivePort)"] }
        var list: [String] = []
        if !activeHub.isEmpty { list.append(activeHub) }
        for c in candidates where !list.contains(c) { list.append(c) }
        return list
    }

    /// Encrypts once, then LAN first (250 ms per peer), relay as the fallback.
    private func sendE2EE(_ item: Outbound, enqueueOnFail: Bool, completion: ((Bool) -> Void)?) {
        guard let cfg = e2eeConfig else { completion?(false); return }
        let inner: RelayCrypto.InnerPayload
        switch item.kind {
        case "image": inner = .image(item.raw)
        default:
            guard let text = String(data: item.raw, encoding: .utf8) else { completion?(false); return }
            inner = .text(text)
        }
        let dev = deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalDev = dev.isEmpty ? "mac" : dev
        let target = item.target.map { (name: Optional($0.name), id: $0.deviceID) }
        guard let env = try? RelayCrypto.makeEnvelope(inner, roomID: cfg.roomID, keyB64url: cfg.e2eeKey,
                                                      device: finalDev, deviceID: deviceID, target: target),
              let body = try? RelayCrypto.encodeEnvelope(env) else { completion?(false); return }
        let plan = LanFastPath.plan(target: item.target, peers: otherDevices, ownLanURL: lanListenURL)
        let base = cfg.roomBaseURL
        let auth = cfg.roomAuth
        let devID = deviceID
        let targetID = item.target?.deviceID
        Task { [weak self] in
            let result = await LanFastPath.deliver(body: body, plan: plan, auth: auth, deviceName: finalDev,
                                                   deviceID: devID) {
                await Self.postRelay(base: base, body: body, auth: auth, device: finalDev, deviceID: devID,
                                     targetID: targetID)
            }
            guard let self else { completion?(result.ok); return }
            if result.ok {
                self.lastRoute = result.route
                if result.route == .e2eeRelay { self.rememberWorkingHub(base) }
            } else {
                self.logDiag("e2ee push \(item.kind) failed (LAN + relay)")
                if enqueueOnFail {
                    self.pendingOutbound.append(item)
                    if self.pendingOutbound.count > 3 { self.pendingOutbound.removeFirst(self.pendingOutbound.count - 3) }
                }
            }
            completion?(result.ok)
        }
    }

    nonisolated static func postRelay(base: String, body: Data, auth: String, device: String, deviceID: String,
                                      targetID: String?) async -> Bool {
        guard let url = URL(string: "\(base)/api/clip") else { return false }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.assumesHTTP3Capable = false
        req.setValue("Bearer \(auth)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(device, forHTTPHeaderField: "X-Device")
        req.setValue(deviceID, forHTTPHeaderField: "X-Device-Id")
        req.setValue("macos", forHTTPHeaderField: "X-Platform")
        if let targetID { req.setValue(targetID, forHTTPHeaderField: "X-Target-Device-Id") }
        req.httpBody = body
        do {
            let (_, resp) = try await makeSession(for: base, sse: false).data(for: req)
            return (resp as? HTTPURLResponse).map { (200..<300).contains($0.statusCode) } ?? false
        } catch {
            return false
        }
    }

    private func flushPendingOutbound() {
        guard !pendingOutbound.isEmpty else { return }
        let items = pendingOutbound
        pendingOutbound.removeAll()
        for item in items { sendAsync(item, enqueueOnFail: false) }
    }

    private func rememberWorkingHub(_ base: String) {
        guard !hostMode, !base.isEmpty, lastWorkingHub != base else { return }
        lastWorkingHub = base
        ud.set(base, forKey: Keys.lastWorkingHub)
    }

    private func probeFeatures(base: String, token: String) {
        guard let url = URL(string: "\(base)/api/health") else { return }
        Task { [weak self] in
            do {
                let (data, _) = try await Self.makeSession(for: base, sse: false).data(from: url)
                let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
                let features = obj?["features"] as? [String] ?? []
                self?.hubSupportsTargets = features.contains("target_device")
            } catch {
                self?.hubSupportsTargets = false
            }
        }
    }

    // MARK: Inbound SSE

    private func runSSELoop(candidates: [String], token: String, device: String, deviceID: String,
                            e2ee: Bool = false, lanURL: String? = nil) async {
        var idx = 0
        var backoffSec: Double = 1.0
        /// Candidates that answered 401 in the current round; when every one
        /// does, the token is simply wrong and retrying forever helps nobody.
        var unauthorized = Set<String>()
        while !Task.isCancelled {
            let base = candidates[idx % candidates.count]
            idx += 1
            var comps = URLComponents(string: "\(base)/api/events")
            var items = [
                URLQueryItem(name: "device", value: device),
                URLQueryItem(name: "device_id", value: deviceID),
                URLQueryItem(name: "platform", value: "macos"),
            ]
            // E2EE needs the ciphertext inline (the relay's meta form drops it);
            // otherwise images come as metadata and are fetched on demand.
            if !e2ee { items.append(URLQueryItem(name: "meta", value: "1")) }
            if let lanURL { items.append(URLQueryItem(name: "lan_url", value: lanURL)) }
            if lastClipID > 0 { items.append(URLQueryItem(name: "since", value: String(lastClipID))) }
            comps?.queryItems = items
            guard let url = comps?.url else {
                state = .error("地址格式有误")
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                continue
            }
            do {
                var req = URLRequest(url: url)
                req.assumesHTTP3Capable = false
                req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                let (bytes, resp) = try await Self.makeSession(for: base, sse: true).bytes(for: req)
                if let http = resp as? HTTPURLResponse, http.statusCode != 200 {
                    logDiag("SSE \(base) HTTP \(http.statusCode)")
                    if http.statusCode == 401 {
                        unauthorized.insert(base)
                        if Set(candidates).isSubset(of: unauthorized) {
                            handleUnauthorized()
                            return
                        }
                        state = .error("Token 无效")
                        continue
                    }
                    state = .error("HTTP \(http.statusCode)")
                    try? await Task.sleep(nanoseconds: 4_000_000_000)
                    continue
                }
                unauthorized.removeAll()
                backoffSec = 1.0
                activeHubURL = base
                rememberWorkingHub(base)
                state = .connected
                logDiag("SSE connected to \(base)")
                if !e2ee { probeFeatures(base: base, token: token) }
                flushPendingOutbound()
                var eventType = ""
                for try await line in bytes.lines {
                    if Task.isCancelled { break }
                    if line.hasPrefix("event:") {
                        eventType = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
                    } else if line.hasPrefix("data:") {
                        let json = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                        handleSSEEvent(type: eventType, jsonString: json, localDevice: device, localDeviceID: deviceID,
                                       activeBase: base, authToken: token)
                    } else if line.isEmpty {
                        eventType = ""
                    }
                }
                logDiag("SSE stream ended from \(base)")
            } catch {
                if !Task.isCancelled {
                    logDiag("SSE error (\(base)): \(error.localizedDescription)")
                    state = .connecting
                }
            }
            if !Task.isCancelled {
                let wait = candidates.count > 1 && idx % candidates.count != 0 ? 0.5 : backoffSec
                try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                if idx % candidates.count == 0 { backoffSec = min(backoffSec * 2.0, 15.0) }
            }
        }
    }

    func handleSSEEvent(type: String, jsonString: String, localDevice: String, localDeviceID: String,
                                activeBase: String, authToken: String) {
        guard let data = jsonString.data(using: .utf8) else { return }
        switch type {
        case "ready":
            if let ready = try? JSONDecoder().decode(ReadyPayload.self, from: data) {
                if let devs = ready.devices { onlineDevices = devs }
                if let inst = ready.instance_id, !inst.isEmpty {
                    if let prev = lastHubInstanceID, prev != inst {
                        // The hub restarted: its ids began again at 1, so an old
                        // high-water mark would hide every new clip.
                        logDiag("hub instance changed -> reset lastClipID (was \(lastClipID))")
                        lastClipID = 0
                    }
                    lastHubInstanceID = inst
                }
                if let lid = ready.latest_id, lid > lastClipID { lastClipID = lid }
            }
        case "devices":
            if let devs = try? JSONDecoder().decode([RemoteDevice].self, from: data) { onlineDevices = devs }
        case "revoked":
            let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            if let target = obj?["device_id"] as? String, !target.isEmpty, target != localDeviceID { return }
            handleRevoked(reason: obj?["reason"] as? String ?? "kicked_by_host")
        case "clip":
            guard let ev = try? JSONDecoder().decode(ClipEvent.self, from: data) else { return }
            if let id = ev.id {
                // Plaintext hub replays (SSE reconnect) repeat a clip id; a
                // genuine repeat send gets a new id.
                if ev.kind != "e2ee" {
                    let key = "id:\(lastHubInstanceID ?? ""):\(id)"
                    guard !seenEvent(key) else { return }
                    markEvent(key)
                }
                if id > lastClipID { lastClipID = id }
            }
            if ev.kind == "e2ee" {
                let key = e2eeKey.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !key.isEmpty, let nonce = ev.nonce, let ct = ev.ciphertext,
                      let inner = try? RelayCrypto.decryptInner(nonce: nonce, ciphertext: ct, keyB64url: key) else {
                    logDiag("e2ee clip #\(ev.id ?? 0) ignored (no key / cannot decrypt)")
                    return
                }
                handleDecryptedClip(ev, inner)
                return
            }
            // A blind relay could forge clear-text clips: E2EE mode takes envelopes only.
            if e2eeActive {
                logDiag("plaintext clip #\(ev.id ?? 0) ignored in E2EE mode")
                return
            }
            let evHash = ev.hash ?? Self.computeHash(kind: ev.kind, raw: Data((ev.text ?? ev.data_base64 ?? "").utf8))
            let fields = IncomingClipFields(kind: ev.kind, text: ev.text, hasImage: ev.kind == "image",
                                            device: ev.device, deviceID: ev.device_id, platform: ev.platform,
                                            targetDevice: ev.target_device, targetDeviceID: ev.target_device_id,
                                            ttlSeconds: ev.ttl_seconds, ephemeral: ev.ephemeral == true)
            let decision = IncomingRouter.route(fields, localDeviceID: localDeviceID, localDeviceName: localDevice,
                                                blockedDeviceIDs: blockedDeviceIDs())
            let sender = ClipSender(name: ev.device, id: ev.device_id, platform: ev.platform)
            switch decision {
            case .otp(let code, let ttl):
                // Codes repeat legitimately, so they skip the hash dedup.
                onOTP?(code, ttl, sender)
            case .text(let text):
                guard !seenRecently(evHash) else { return }   // echo of our own send
                // The hub's hash and ours agree (same kind\0raw SHA-256); mark
                // ours too in case an older hub hashed differently.
                markRemoteEcho(evHash)
                markRemoteEcho(Self.computeHash(kind: "text", raw: Data(text.utf8)))
                onRemoteText?(text, sender)
            case .image:
                guard syncImages, !seenRecently(evHash) else { return }   // echo of our own send
                markRemoteEcho(evHash)
                if let b64 = ev.data_base64, let img = Data(base64Encoded: b64), !img.isEmpty {
                    onRemoteImage?(img, sender)
                } else if let id = ev.id {
                    fetchRemoteImage(clipID: id, base: activeBase, token: authToken, sender: sender)
                }
            case .ignoreSelf, .ignoreNotForMe, .ignoreBlocked, .ignoreEmpty:
                break
            }
        default:
            break
        }
    }

    private func fetchRemoteImage(clipID: Int64, base: String, token: String, sender: ClipSender) {
        guard let url = URL(string: "\(base)/api/history/\(clipID)/raw") else { return }
        Task { [weak self] in
            var req = URLRequest(url: url)
            req.assumesHTTP3Capable = false
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            do {
                let (data, resp) = try await Self.makeSession(for: base, sse: false).data(for: req)
                if let http = resp as? HTTPURLResponse, http.statusCode == 200, !data.isEmpty {
                    self?.onRemoteImage?(data, sender)
                }
            } catch {
                self?.logDiag("fetch image #\(clipID) failed: \(error.localizedDescription)")
            }
        }
    }

    // MARK: Dedup & network helpers

    private func markHash(_ hash: String) {
        let now = Date()
        recentHashes[hash] = now
        recentHashes = recentHashes.filter { now.timeIntervalSince($0.value) <= 20.0 }
    }

    private func markEvent(_ key: String) {
        let now = Date()
        seenEventKeys[key] = now
        seenEventKeys = seenEventKeys.filter { now.timeIntervalSince($0.value) <= 20.0 }
    }

    private func seenEvent(_ key: String) -> Bool {
        guard let ts = seenEventKeys[key] else { return false }
        return Date().timeIntervalSince(ts) <= 15.0
    }

    private func seenRecently(_ hash: String) -> Bool {
        guard let ts = recentHashes[hash] else { return false }
        return Date().timeIntervalSince(ts) <= 15.0
    }

    private func markRemoteEcho(_ hash: String) {
        let now = Date()
        remoteEchoHashes[hash] = now
        remoteEchoHashes = remoteEchoHashes.filter { now.timeIntervalSince($0.value) <= 20.0 }
    }

    /// True only when `hash` just arrived from another device, i.e. pushing
    /// it now would bounce it straight back (echo), not a fresh local copy.
    func isRemoteEcho(_ hash: String) -> Bool {
        guard let ts = remoteEchoHashes[hash] else { return false }
        return Date().timeIntervalSince(ts) <= 15.0
    }

    nonisolated static func computeHash(kind: String, raw: Data) -> String {
        var hasher = SHA256()
        hasher.update(data: Data(kind.utf8))
        hasher.update(data: Data([0]))
        hasher.update(data: raw)
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    nonisolated static func isDirectLANOrTailscale(_ urlStr: String) -> Bool {
        guard let host = URL(string: urlStr)?.host?.lowercased() else { return false }
        if host == "localhost" || host == "127.0.0.1" || host == "::1" || host.hasSuffix(".local") || host.hasSuffix(".ts.net") {
            return true
        }
        let parts = host.split(separator: ".").compactMap { Int($0) }
        if parts.count == 4 {
            if parts[0] == 10 || parts[0] == 127 { return true }
            if parts[0] == 192 && parts[1] == 168 { return true }
            if parts[0] == 172 && parts[1] >= 16 && parts[1] <= 31 { return true }
            if parts[0] == 100 && parts[1] >= 64 && parts[1] <= 127 { return true }
        }
        return false
    }

    private nonisolated static func session(proxy: Bool, sse: Bool) -> URLSession {
        let cfg = URLSessionConfiguration.default
        if !proxy { cfg.connectionProxyDictionary = [:] }
        cfg.timeoutIntervalForRequest = sse ? 45 : 15
        if sse { cfg.timeoutIntervalForResource = 0 }
        return URLSession(configuration: cfg)
    }

    private nonisolated static let directSSESession = session(proxy: false, sse: true)
    private nonisolated static let proxySSESession = session(proxy: true, sse: true)
    private nonisolated static let directRestSession = session(proxy: false, sse: false)
    private nonisolated static let proxyRestSession = session(proxy: true, sse: false)

    nonisolated private static func makeSession(for hubURL: String, sse: Bool) -> URLSession {
        let direct = isDirectLANOrTailscale(hubURL)
        if sse { return direct ? directSSESession : proxySSESession }
        return direct ? directRestSession : proxyRestSession
    }

    static func detectTailscaleIP() -> String? {
        localIPv4Addresses().first { ip in
            let p = ip.split(separator: ".").compactMap { Int($0) }
            return p.count == 4 && p[0] == 100 && p[1] >= 64 && p[1] <= 127
        }
    }

    static func detectLANIP() -> String? {
        localIPv4Addresses().first { $0.hasPrefix("192.168.") || $0.hasPrefix("10.") || $0.hasPrefix("172.") }
    }

    private static func localIPv4Addresses() -> [String] {
        var result: [String] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return result }
        defer { freeifaddrs(ifaddr) }
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let cur = ptr {
            if let addr = cur.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) {
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                    let ip = String(cString: host)
                    if ip != "127.0.0.1" { result.append(ip) }
                }
            }
            ptr = cur.pointee.ifa_next
        }
        return result
    }
}

// MARK: - Token storage

/// The sync token lives in `~/Library/Application Support/PolaClip/token`
/// with POSIX 0600 permissions (folder 0700), never in preferences, so
/// `defaults read` and plist exports cannot leak it. It deliberately avoids
/// the keychain: every rebuild / re-sign changes the code signature, and the
/// keychain then answers with a `SecurityAgent` password dialog.
/// A token saved by older builds (keychain item, or the `sync-token`
/// fallback file) is migrated once into the new file and removed.
enum TokenStore {
    private static let account = "sync-token"

    static var defaultDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("PolaClip", isDirectory: true)
    }

    static func tokenURL(in dir: URL) -> URL { dir.appendingPathComponent("token") }
    static func fileURL(in dir: URL, name: String) -> URL { dir.appendingPathComponent(name) }

    /// Another 0600 secret next to the token (e.g. the E2EE key). No migration.
    static func load(directory dir: URL = defaultDirectory, name: String) -> String {
        let file = fileURL(in: dir, name: name)
        guard let t = readTrimmed(file) else { return "" }
        ensurePermissions(file: file, dir: dir)
        return t
    }

    static func save(_ value: String, directory dir: URL = defaultDirectory, name: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let file = fileURL(in: dir, name: name)
        guard !trimmed.isEmpty else {
            try? FileManager.default.removeItem(at: file)
            return
        }
        if readTrimmed(file) == trimmed { return }
        _ = write(trimmed, directory: dir, file: file)
    }
    private static func legacyFileURL(in dir: URL) -> URL { dir.appendingPathComponent("sync-token") }

    private static var keychainQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: AppIdentity.keychainService,
         kSecAttrAccount as String: account]
    }

    private static func readTrimmed(_ url: URL) -> String? {
        guard let s = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }

    /// - `migrateKeychain`: tests pass false so they never touch the real keychain.
    static func load(directory dir: URL = defaultDirectory, migrateKeychain: Bool = true) -> String {
        let file = tokenURL(in: dir)
        if let t = readTrimmed(file) {
            ensurePermissions(file: file, dir: dir)
            return t
        }
        // One-time migration from older builds.
        if let t = readTrimmed(legacyFileURL(in: dir)) {
            if write(t, directory: dir) { try? FileManager.default.removeItem(at: legacyFileURL(in: dir)) }
            return t
        }
        guard migrateKeychain else { return "" }
        var q = keychainQuery
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        if SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data,
           let s = String(data: data, encoding: .utf8) {
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty, write(t, directory: dir) { SecItemDelete(keychainQuery as CFDictionary) }
            return t
        }
        return ""
    }

    static func save(_ value: String, directory dir: URL = defaultDirectory) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            try? FileManager.default.removeItem(at: tokenURL(in: dir))
            return
        }
        if readTrimmed(tokenURL(in: dir)) == trimmed { return }
        _ = write(trimmed, directory: dir)
    }

    /// Writes through a 0600 temp file and an atomic rename, so the token is
    /// never readable by others, not even for a moment.
    @discardableResult
    private static func write(_ token: String, directory dir: URL, file target: URL? = nil) -> Bool {
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        chmod(dir.path, 0o700)
        let file = target ?? tokenURL(in: dir)
        let tmp = dir.appendingPathComponent(".token.\(UUID().uuidString.prefix(8))")
        let fd = open(tmp.path, O_WRONLY | O_CREAT | O_EXCL | O_TRUNC, 0o600)
        guard fd >= 0 else { return false }
        let bytes = Array(token.utf8)
        let written = bytes.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
        fchmod(fd, 0o600)
        fsync(fd)
        close(fd)
        guard written == bytes.count, rename(tmp.path, file.path) == 0 else {
            unlink(tmp.path)
            return false
        }
        return true
    }

    private static func ensurePermissions(file: URL, dir: URL) {
        let attrs = try? FileManager.default.attributesOfItem(atPath: file.path)
        if let perms = attrs?[.posixPermissions] as? Int, perms & 0o077 != 0 { chmod(file.path, 0o600) }
        chmod(dir.path, 0o700)
    }
}
