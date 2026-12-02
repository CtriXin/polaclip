import AppKit
import CoreImage
import Darwin
import Foundation
import Network
import Security

/// Which path the last clip took.
enum SyncRoute: String, Equatable {
    case lanDirect, e2eeRelay, lanHub, lanPreferred

    var label: String {
        switch self {
        case .lanDirect: return L10n.tr("⚡ 局域网直连")
        case .e2eeRelay: return L10n.tr("☁️ E2EE 加密中继")
        case .lanHub: return L10n.tr("⚡ 局域网主机")
        case .lanPreferred: return L10n.tr("⚡ 局域网优先 · ☁️ 中继兜底")
        }
    }
}

/// Keys the hub's queue needs to validate a direct-inbox clip synchronously.
final class V3KeySnapshot: @unchecked Sendable {
    struct Keys: Sendable { let roomID: String; let selfID: String; let epoch: UInt32; let content: Data; let rosterIDs: Set<String> }
    private let lock = NSLock()
    private var keys: Keys?
    func set(_ k: Keys?) { lock.lock(); keys = k; lock.unlock() }
    func get() -> Keys? { lock.lock(); defer { lock.unlock() }; return keys }

    /// §4.6-1/2/3/7 crypto checks (no state): true when it decrypts and parses.
    func validates(_ body: Data) -> Bool {
        guard let k = get(), let e = V3.parseEnvelope(body), e.roomID == k.roomID, e.keyEpoch == k.epoch,
              k.rosterIDs.contains(e.senderDeviceID), e.senderDeviceID != k.selfID,
              e.targetDeviceID.isEmpty || e.targetDeviceID == k.selfID,
              let inner = try? e.open(contentKey: k.content),
              (try? V3.parseInner(inner, metaKind: e.metaKind, ephemeral: e.ephemeral)) != nil else { return false }
        return true
    }
}

/// Cross-device clipboard sync, PolaClip Sync Protocol v3 (PROTOCOL_V3.md
/// v3.0-rc3). Single-owner E2EE groups: every clip is an AES-256-GCM
/// envelope, every request is HMAC-signed, the relay (optional) is blind,
/// the owner Mac runs the LAN hub, members run a direct LAN inbox, and
/// pairing is a 120 s window confirmed by a 6-digit SAS typed on the owner.
@MainActor
final class CrossSync: ObservableObject {
    /// The demo stage gets a mock with scripted peers and no network at all.
    static let shared = DemoMode.isActive ? DemoMode.makeSync(DemoMode.live) : CrossSync()

    enum ConnectionState: Equatable {
        case disabled, connecting, connected
        case error(String)

        var label: String {
            switch self {
            case .disabled: return L10n.tr("未开启")
            case .connecting: return L10n.tr("连接中…")
            case .connected: return L10n.tr("已连接")
            case .error(let msg): return msg
            }
        }
    }

    struct RemoteDevice: Equatable, Identifiable, Hashable {
        let deviceID: String?
        let name: String
        let platform: String
        var connected_at: String? = nil
        /// Decrypted, sanitized `lan_hint` (§9.2).
        var lanURL: String? = nil
        /// True when reachable via LAN direct inbox (`lanURL`) OR currently connected via the local LAN Hub.
        var isLanDirect: Bool = false
        var role: String = "member"
        var online = true
        var id: String { deviceID ?? name }
        var sourcePlatform: SourcePlatform { SourcePlatform(platform: platform, deviceName: name) }
    }

    struct RelayLimits: Equatable {
        var profile = "private"
        var maxText = V3.maxRawBytes
        var maxImage = V3.maxRawBytes
        var maxDevices = 0
        var fetchedAt = Date.distantPast
    }

    /// Pairing window UI state (§7.1, owner or inviting member).
    struct PairingWindowUI: Equatable {
        var open = false
        var expiresAt: Date?
        var inviteURI = ""
        /// Ephemeral 8-char short code (`XXXX-XXXX`) returned by the relay (120 s TTL, memory only).
        var shortCode = ""
        /// Human-ready code to type on another computer: `7K3M-9X2Q` for default relay,
        /// `relay.example.com#7K3M-9X2Q` for custom self-hosted relay, or LAN/Tailscale host when LAN-only.
        var shareCodeDisplay = ""
        var pending: [String] = []
        var remainingAttempts = V3.sasAttempts
        var message: String?
        /// §7.3: a matched SAS awaits explicit allow / deny.
        struct SASConfirm: Equatable { var sessionID: String; var deviceName: String }
        var sasConfirm: SASConfirm?
    }

    // MARK: Persisted settings

    private enum Keys {
        static let enabled = "sync.enabled"
        static let deviceName = "sync.deviceName"
        static let deviceId = "sync.deviceId"
        static let syncImages = "sync.syncImages"
        static let relayURL = "sync.v3.relayURL"
        static let migrated = "sync.v3.migrated"
    }

    private let ud: UserDefaults
    let tokenDirectory: URL
    private let useKeychain: Bool

    @Published var isEnabled: Bool {
        didSet {
            ud.set(isEnabled, forKey: Keys.enabled)
            guard !suppressAutoRestart else { return }
            if isEnabled { restart() } else { stop() }
        }
    }

    @Published var deviceName: String {
        didSet { ud.set(deviceName, forKey: Keys.deviceName) }
    }

    @Published var syncImages: Bool {
        didSet { ud.set(syncImages, forKey: Keys.syncImages) }
    }

    /// The user's relay base (Settings). Empty by default (§16.1).
    @Published var relayURL: String {
        didSet { ud.set(relayURL, forKey: Keys.relayURL) }
    }

    @Published private(set) var relayReportedLeft = Set<String>()
    @Published private(set) var incompatiblePinSyncPeers = Set<String>()
    private var rotating = false
    private var pendingMemberLeaves = Set<String>()
    private var leavingRoom: String?
    @Published private(set) var group: V3GroupState?
    @Published private(set) var state: ConnectionState = .disabled
    @Published private(set) var onlineDevices: [RemoteDevice] = []
    @Published private(set) var lastRoute: SyncRoute = .lanPreferred
    @Published private(set) var lanListenURL: String = ""
    @Published private(set) var crossNetworkUnavailable = false
    @Published private(set) var relayLimits: RelayLimits?
    @Published private(set) var pairingWindow = PairingWindowUI()
    /// Joining device: the SAS to type on the owner, or a status line.
    @Published private(set) var joinerSAS: String?
    @Published private(set) var joinStatus: String?
    @Published var lastActionMessage: String?
    /// Shown once after wiping a v2 pairing (§15.3).
    @Published var upgradeNotice: String?
    @Published private(set) var clockSkewNotice: String?

    let lanDiscovery = LanDiscovery()
    private var lanAdvertiser: LanAdvertiser?

    var onRemoteText: ((String, ClipSender) -> Void)?
    var onRemoteImage: ((Data, ClipSender) -> Void)?
    var onOTP: ((String, TimeInterval, ClipSender) -> Void)?
    var blockedDeviceIDs: () -> Set<String> = { [] }

    private var suppressAutoRestart = false
    private var runGeneration = 0
    private var streamTask: Task<Void, Never>?
    private var healthTask: Task<Void, Never>?
    private var hub: LocalSyncHub?
    private let pairBox = V3PairBox()
    private var joinTask: Task<Void, Never>?
    private var pairTimer: Timer?
    private var wakeObserver: Any?
    private var pathMonitor: NWPathMonitor?

    let clock = V3ClockBox()
    private let keySnapshot = V3KeySnapshot()
    private var replay = V3ReplayGuard()
    private var dedup = V3ContentDedup()
    private let instanceID = V3.b64u(V3.random(8))
    private var seq: UInt64 = 0
    private var lastSentSHA: String?
    private var lastSentAt: Date = .distantPast
    private static let lastSentDebounceSeconds: TimeInterval = 10
    private var lastStreamID: String?
    private var catchUpCursor: (boot: String, seq: Int64)?
    private var reconnectImmediately = false
    private var relayDevices: [LocalSyncHub.DeviceView] = []
    private var hubDevices: [LocalSyncHub.DeviceView] = []
    private var probeCache: [String: (url: String, ok: Bool, until: Date)] = [:]
    private var freshnessFailures: [String: [Date]] = [:]
    private var clockSkewSenderID: String?
    private var authFailures = 0
    /// Relay pair requests waiting for the owner's decision: session → req_id.
    private var relayWaits: [String: String] = [:]
    private var deliveredGrantSessions: Set<String> = []
    private var pendingSlotDeleteTask: Task<Void, Never>?
    private var diagLogs: [String] = []
    private var lastQuotaNotice: [String: Date] = [:]
    /// Order of owner-hub operations, for the audit-#9 regression test.
    private(set) var testHubOps: [String] = []

    // MARK: - PinSync v2 state (§18)

    /// A bulk-delete batch held back by the §18.9 gate, waiting for the
    /// user's 应用 / 忽略并恢复 decision.
    struct PinGate: Equatable {
        var senderName: String
        var live: Int
        var deletions: Int
        var quarantined: [PinSyncCore.Item]
        var heldLiveItems: [PinSyncCore.Item]
        var heldFloorC: Int64
        var heldFloorK: Int64
    }
    @Published private(set) var pinGate: PinGate?

    private struct PinBatchKey: Hashable {
        let sender: String
        let instance: String
    }
    private struct PinBatch {
        var count = 0
        var overflow = false
        var state = PinSyncCore.State()
        var wantG = Set<String>()
        var wantI = Set<String>()
        var timeout: Task<Void, Never>?
    }
    private var pinBatches: [PinBatchKey: PinBatch] = [:]
    private var pinSendTask: Task<Void, Never>?
    /// Captures outbound bodies at the transport boundary in tests.
    var pinSendOverride: ((Data, String?) -> Void)?

    private var pinSentState = PinSyncCore.State()   // what peers last heard
    private(set) var pinPeerK: [String: UInt32] = [:]
    @Published private(set) var pinLimitNotice: String?
    private var pinLimitUnsyncedCount = 0
    private var pinPeerScopeDigest: [String: [String: String]] = [:]
    private var pinLimitRejects = PinSyncCore.LimitRejectTable()
    private var pinDeletionWindow: [PinSyncCore.DeletionEvent] = []
    private struct PinRecordKey: Hashable {
        var type: String
        var id: String
    }
    private struct PinRequestKey: Hashable {
        var peer: String
        var record: PinRecordKey
    }
    private var pinInflight: [PinRecordKey: (peer: String, expires: Int64)] = [:]
    private var pinExpected: [PinRequestKey: (version: PinVersion, expires: Int64)] = [:]
    private var pinMismatches: [PinRequestKey: (hash: String, expires: Int64)] = [:]

    private func peerAcceptsSecrets(_ peer: String) -> Bool {
        guard let g = group else { return false }
        return pinPeerK[peer] == g.epoch && g.roster.contains { $0.deviceID == peer }
    }
    private var pinDebounce: Task<Void, Never>?
    private var pinDigestTask: Task<Void, Never>?
    private var pinRate: [Date] = []                 // §18.12 ≤ 12 msgs / min
    private var pinBackoffUntil = Date.distantPast   // 429 → 120 s backoff
    private var pinIndexCooldown: [String: Date] = [:]
    private var pinSeenOnline: Set<String> = []
    /// Test seam: an in-memory pinboard instead of the shared vault-backed one.
    var pinboardOverride: Pinboard?

    /// A local id used before any group exists (display / self-filtering only).
    private let localID: String
    /// This device's group id when paired, else a local id.
    var deviceID: String { group?.deviceID ?? localID }
    var isOwner: Bool { group?.isOwner == true }
    var isPaired: Bool { group != nil }

    private convenience init() {
        self.init(defaults: AppIdentity.defaults, tokenDirectory: SecretFile.defaultDirectory, observeSystem: true,
                  useKeychain: V3SecureStore.keychainAvailable)
    }

    init(defaults: UserDefaults, tokenDirectory: URL, observeSystem: Bool, useKeychain: Bool = false) {
        ud = defaults
        self.tokenDirectory = tokenDirectory
        self.useKeychain = useKeychain
        let savedID = ud.string(forKey: Keys.deviceId) ?? ""
        if V3.isHex32(savedID) { localID = savedID } else {
            localID = V3.randomHex32()
            ud.set(localID, forKey: Keys.deviceId)
        }
        let defaultName = Host.current().localizedName ?? ProcessInfo.processInfo.hostName
        let savedName = ud.string(forKey: Keys.deviceName) ?? ""
        isEnabled = ud.bool(forKey: Keys.enabled)
        deviceName = savedName.isEmpty ? defaultName : savedName
        syncImages = ud.object(forKey: Keys.syncImages) == nil ? true : ud.bool(forKey: Keys.syncImages)
        relayURL = ud.string(forKey: Keys.relayURL) ?? ""
        // §15.3 clean upgrade: any v2 token / pairing → wipe + notice.
        if V3Migration.wipeLegacy(directory: tokenDirectory, defaults: ud, keychain: observeSystem && useKeychain) {
            upgradeNotice = V3Migration.notice
            isEnabled = false
            ud.set(false, forKey: Keys.enabled)
        }
        group = V3SecureStore.load(directory: tokenDirectory, keychain: useKeychain)
        refreshKeySnapshot()
        if observeSystem {
            // §18.11: local pinboard edits flow out as debounced deltas.
            Pinboard.shared.onLocalChange = { [weak self] in
                MainActor.assumeIsolated { self?.pinLocalEdit() }
            }
            Pinboard.setSyncBy(deviceID)
        }
        pairBox.onChange = { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.refreshPairingUI() } }
        }
        guard observeSystem else { return }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if self?.isEnabled == true { self?.restart() } }
        }
        let monitor = NWPathMonitor()
        var last: String?
        monitor.pathUpdateHandler = { [weak self] path in
            let sig = "\(path.status)-\(path.availableInterfaces.map(\.name).joined(separator: ","))"
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    defer { last = sig }
                    guard last != nil, last != sig, self.isEnabled, path.status == .satisfied else { return }
                    self.probeCache.removeAll()   // §9.3: network change → re-probe
                    self.restart()
                }
            }
        }
        monitor.start(queue: DispatchQueue(label: "io.github.ctrixin.polaclip.netmon"))
        pathMonitor = monitor
    }

    // MARK: Diagnostics

    func logDiag(_ message: String) {
        diagLogs.append("[\(ISO8601DateFormatter().string(from: Date()))] \(message)")
        if diagLogs.count > 60 { diagLogs.removeFirst(diagLogs.count - 60) }
    }

    func diagnosticReport() -> String {
        let g = group
        let header = [
            "PolaClip macOS \(AppIdentity.version) · Protocol v3",
            "device=\(deviceName) id=\(deviceID.prefix(8)) owner=\(isOwner)",
            "enabled=\(isEnabled) state=\(state.label) route=\(lastRoute.rawValue)",
            "room=\(g.map { String($0.roomID.prefix(6)) } ?? "-")… epoch=\(g?.epoch ?? 0) roster_rev=\(g?.rosterRev ?? 0) members=\(g?.roster.count ?? 0)",
            "relay=\(effectiveRelay.isEmpty ? "-" : effectiveRelay) profile=\(relayLimits?.profile ?? "-") crossNetworkUnavailable=\(crossNetworkUnavailable)",
            "lan=\(lanListenURL.isEmpty ? "-" : lanListenURL) clockOffset=\(clock.offset)s",
            "--- recent logs ---",
        ]
        return (header + diagLogs).joined(separator: "\n")
    }

    /// Devices other than this Mac, for the drawer's ports bar.
    var otherDevices: [RemoteDevice] { onlineDevices.filter { $0.deviceID != deviceID && $0.online } }

    /// The relay this group uses (grant / room), else the user's / default (§11.1).
    var effectiveRelay: String {
        if let g = group { return g.relay }
        return RelayConfig.effectiveRelay(grant: nil, user: relayURL)
    }

    var relayStatusLine: String {
        if effectiveRelay.isEmpty { return RelayConfig.missingRelayNotice }
        if group?.relayClosed == true { return L10n.tr("中继已关闭此组，跨网络同步不可用") }
        return crossNetworkUnavailable ? L10n.tr("跨网络暂不可用") : L10n.tr("☁️ E2EE 加密中继")
    }

    // MARK: Persistence

    @discardableResult
    private func persist() -> Bool {
        let ok = group.map { V3SecureStore.save($0, directory: tokenDirectory, keychain: useKeychain) } ?? true
        refreshKeySnapshot()
        return ok
    }

    private func refreshKeySnapshot() {
        Pinboard.setSyncBy(deviceID)   // PinSync records are authored by the group device id
        guard let g = group, let k = try? g.groupKeys() else { keySnapshot.set(nil); return }
        keySnapshot.set(.init(roomID: g.roomID, selfID: g.deviceID, epoch: g.epoch, content: k.content,
                              rosterIDs: Set(g.roster.map(\.deviceID))))
    }

    /// §6.4: wipe every group secret (kicked / left / dissolved).
    func wipeGroup(message: String?, wipeSecretPins: Bool = true) {
        stop()
        group = nil
        relayReportedLeft.removeAll()
        pendingMemberLeaves.removeAll()
        pinDeletionWindow.removeAll()
        V3SecureStore.wipe(directory: tokenDirectory, keychain: useKeychain)
        refreshKeySnapshot()
        replay = V3ReplayGuard()
        suppressAutoRestart = true
        isEnabled = false
        suppressAutoRestart = false
        state = .disabled
        onlineDevices = []
        if let message { lastActionMessage = message }
        // §18: a kicked device loses the secret scope it was opted into.
        if ud.bool(forKey: PolaSettings.K.pinSyncSecrets) {
            ud.set(false, forKey: PolaSettings.K.pinSyncSecrets)
            if wipeSecretPins { Task { @MainActor in (pinboardOverride ?? Pinboard.shared).wipeSecretScope() } }
        }
        pinPeerK.removeAll()
        pinPeerScopeDigest.removeAll()
        pinLimitRejects.clearAll()
        pinLimitUnsyncedCount = 0
        pinLimitNotice = nil
        incompatiblePinSyncPeers.removeAll()
        pinSentState = PinSyncCore.State()
        pinGate = nil
    }

    // MARK: Lifecycle

    func startIfEnabled() {
        guard !isDemoMock else { return }
        guard isEnabled else { state = .disabled; return }
        restart()
    }

    func restart() {
        guard !isDemoMock else { return }
        stop()
        guard isEnabled else { state = .disabled; return }
        guard let g = group else { state = .error(L10n.tr("尚未加入同步组")); return }
        runGeneration += 1
        let gen = runGeneration
        state = .connecting
        startHub(g, generation: gen)
        startPinDigestLoop()
        if !g.relay.isEmpty && !g.relayClosed {
            startStream(gen)
        } else if !g.isOwner && !g.hub.isEmpty {
            startStream(gen)
        } else if g.isOwner {
            state = .connected   // LAN-only owner: the hub is the group
        }
    }

    func stop() {
        guard !isDemoMock else { return }
        runGeneration += 1
        streamTask?.cancel(); streamTask = nil
        healthTask?.cancel(); healthTask = nil
        pinDebounce?.cancel(); pinDebounce = nil
        pinDigestTask?.cancel(); pinDigestTask = nil
        resetPinTransport()
        hub?.stop(); hub = nil
        lanAdvertiser?.stop(); lanAdvertiser = nil
        lanListenURL = ""
        relayDevices = []
        hubDevices = []
        onlineDevices = []
        if !isEnabled { state = .disabled }
    }

    private func hubContext(_ g: V3GroupState) -> LocalSyncHub.Context? {
        guard let k = try? g.groupKeys() else { return nil }
        var c = LocalSyncHub.Context(roomID: g.roomID, selfDeviceID: g.deviceID, ownerDeviceID: g.ownerDeviceID, epoch: g.epoch,
                                     rosterRev: g.rosterRev, groupMac: k.groupMac, rosterIDs: Set(g.roster.map(\.deviceID)))
        if g.isOwner {
            for m in g.activeMembers {
                if let dk = try? V3.deviceKeys(roomID: g.roomID, deviceID: m.deviceID, deviceSecret: m.deviceSecret) { c.lanKeys[m.deviceID] = dk.lanAuth }
            }
            c.ownerAuthLan = (try? g.ownerKeys())??.authLan
            c.revoked = Set(g.revoked)
            c.rekey = g.hubRekey
            c.roster = g.hubRoster
        }
        return c
    }

    private func startHub(_ g: V3GroupState, generation gen: Int) {
        guard let ctx = hubContext(g) else { return }
        let h = LocalSyncHub(mode: g.isOwner ? .ownerHub : .inbox, port: UInt16(AppIdentity.defaultHostPort), context: ctx,
                             pairBox: g.isOwner ? pairBox : nil)
        let snap = keySnapshot
        h.onClip = { [weak self] body, _ in
            let ok = snap.validates(body)
            if ok { DispatchQueue.main.async { MainActor.assumeIsolated { self?.receive(body, via: .lanDirect) } } }
            return ok
        }
        h.onAuthenticated = { [weak self] dev in
            DispatchQueue.main.async { MainActor.assumeIsolated {
                guard let self, self.runGeneration == gen else { return }
                self.relayReportedLeft.remove(dev)
            } }
        }
        h.onLeave = { [weak self] dev in
            DispatchQueue.main.async { MainActor.assumeIsolated {
                guard let self, self.runGeneration == gen else { return }
                self.memberLeft(dev)
            } }
        }
        h.onDevicesChanged = { [weak self] list in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.hubDevices = list; self?.rebuildOnline() } }
        }
        h.onListenerReady = { [weak self] port in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.runGeneration == gen else { return }
                    if let ip = Self.detectLANIP() ?? Self.detectTailscaleIP() { self.lanListenURL = "http://\(ip):\(port)" }
                    self.logDiag("LAN \(g.isOwner ? "hub" : "inbox") ready on \(port)")
                    if g.isOwner { self.advertise(port: Int(port)) }
                    if g.isOwner && g.relay.isEmpty { self.state = .connected }
                }
            }
        }
        h.onListenerFailed = { [weak self] msg in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.logDiag("LAN listener failed: \(msg)") } }
        }
        if h.start() { hub = h }
    }

    private func advertise(port: Int) {
        guard let g = group, let k = try? g.groupKeys() else { return }
        let rt = V3.mdnsTag(groupMac: k.groupMac, roomID: g.roomID, unix: Int64(Date().timeIntervalSince1970))
        lanDiscovery.ownTag = rt
        lanAdvertiser?.stop()
        let adv = LanAdvertiser(name: deviceName.isEmpty ? "Mac" : deviceName, rt: rt, pairOpen: pairingWindow.open, port: port)
        adv.start()
        lanAdvertiser = adv
    }

    // MARK: Endpoints

    private func relayEndpoint(_ g: V3GroupState) -> V3Endpoint? {
        guard !g.relay.isEmpty, let dk = try? g.deviceKeys() else { return nil }
        return V3Endpoint(base: g.relay, prefix: "/r/\(g.roomID)", deviceID: g.deviceID, devKey: dk.relayAuth,
                          ownerKey: (try? g.ownerKeys())??.authRelay, clock: clock)
    }

    private func hubEndpoint(_ g: V3GroupState) -> V3Endpoint? {
        guard !g.hub.isEmpty, let dk = try? g.deviceKeys() else { return nil }
        return V3Endpoint(base: g.hub, prefix: "", deviceID: g.deviceID, devKey: dk.lanAuth, clock: clock)
    }

    /// The control endpoint: relay when configured, else the owner hub.
    private func controlEndpoint(_ g: V3GroupState) -> V3Endpoint? {
        (!g.relay.isEmpty && !g.relayClosed) ? relayEndpoint(g) : hubEndpoint(g)
    }

    // MARK: Relay health / limits (§4.7, §10.5)

    /// Fetches `/api/health`; rejects anything but protocol 3 (§15.3).
    @discardableResult
    func refreshRelayHealth(base: String) async -> Bool {
        do {
            let o = try await V3Endpoint.health(base: base, clock: clock)
            guard V3.int(o["protocol"]) == 3 else {
                state = .error(L10n.tr("中继版本过旧（需要 Protocol v3），请升级 polaclip-relay"))
                return false
            }
            var l = RelayLimits()
            l.profile = o["profile"] as? String ?? "private"
            if let lim = o["limits"] as? V3.JSONObject {
                let t = Int(V3.int(lim["max_text_bytes"]) ?? 0), i = Int(V3.int(lim["max_image_bytes"]) ?? 0)
                l.maxText = t > 0 ? min(t, V3.maxRawBytes) : V3.maxRawBytes
                l.maxImage = i > 0 ? min(i, V3.maxRawBytes) : V3.maxRawBytes
                l.maxDevices = Int(V3.int(lim["max_devices_per_room"]) ?? 0)
            }
            l.fetchedAt = Date()
            relayLimits = l
            crossNetworkUnavailable = false
            return true
        } catch {
            crossNetworkUnavailable = true
            return false
        }
    }

    // MARK: Event stream (relay or owner hub)

    private func startStream(_ gen: Int) {
        streamTask?.cancel()
        streamTask = Task { [weak self] in await self?.runStream(gen) }
    }

    private func runStream(_ gen: Int) async {
        var backoff: Double = 1
        while !Task.isCancelled, runGeneration == gen, let g = group {
            let useRelay = !g.relay.isEmpty && !g.relayClosed
            guard let ep = useRelay ? relayEndpoint(g) : hubEndpoint(g), let keys = try? g.groupKeys() else { return }
            if useRelay, relayLimits == nil || Date().timeIntervalSince(relayLimits!.fetchedAt) > 3600 {
                let ok = await refreshRelayHealth(base: g.relay)
                if !ok, case .error = state, !crossNetworkUnavailable { return }   // protocol mismatch: stop
            }
            var hint = ""
            if !lanListenURL.isEmpty {
                hint = (try? V3.sealLanHint(contentKey: keys.content, roomID: g.roomID, epoch: g.epoch, deviceID: g.deviceID, lanURL: lanListenURL)) ?? ""
            }
            var query = ""
            if let since = lastStreamID ?? "0:0" as String? { query = "since=" + (since.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-_"))) ?? since) }
            guard var req = ep.makeRequest("GET", "events", query: query, timeout: 25,
                                           extraHeaders: hint.isEmpty ? [:] : ["X-Pola-Lan-Hint": hint]) else { return }
            req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
            do {
                let (bytes, resp) = try await V3HTTP.session(for: ep.base, sse: true).bytes(for: req)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                if code != 200 {
                    var body = Data()
                    for try await b in bytes { body.append(b); if body.count > 4096 { break } }
                    let err = V3.parseObject(body)?["error"] as? String
                    guard runGeneration == gen else { return }
                    if handleRevokedHTTP(status: code, error: err, deviceID: ep.deviceID) { return }
                    if code == 401 && err == "stale_ts", let st = (resp as? HTTPURLResponse)?.value(forHTTPHeaderField: "X-Pola-Server-Ts").flatMap({ Int64($0) }) {
                        clock.update(serverTs: st, sent: Date(), received: Date())
                        authFailures += 1
                        if authFailures <= 1 { continue }
                        clockSkewSenderID = nil
                        clockSkewNotice = L10n.fmt("本机时间与同步服务器相差约 %@ 分钟，同步已暂停；请开启自动对时", String(describing: max(1, abs(clock.offset) / 60)))
                    }
                    if code == 401 {
                        authFailures += 1
                        if authFailures >= 5 { state = .error(L10n.tr("凭据无效")); lastActionMessage = L10n.tr("凭据无效，请重新配对"); return }
                        state = .error(L10n.tr("凭据无效"))
                        try? await Task.sleep(nanoseconds: UInt64(min(30 * pow(2, Double(authFailures - 1)), 1800) * 1e9))
                        continue
                    }
                    logDiag("stream HTTP \(code) \(err ?? "")")
                    if useRelay { crossNetworkUnavailable = true }
                    state = useRelay && !lanListenURL.isEmpty ? .connected : .error("HTTP \(code)")
                    try? await Task.sleep(nanoseconds: UInt64(backoff * 1e9))
                    backoff = min(backoff * 2, 300)
                    continue
                }
                authFailures = 0
                backoff = 5
                if useRelay { crossNetworkUnavailable = false }
                state = .connected
                logDiag("stream connected \(useRelay ? "relay" : "hub")")
                try await V3HTTP.readEvents(bytes) { [weak self] ev in
                    guard let self, self.runGeneration == gen else { return false }
                    return await self.handleStreamEvent(ev, endpoint: ep, viaRelay: useRelay)
                }
                if reconnectImmediately { reconnectImmediately = false; continue }
            } catch {
                if Task.isCancelled || runGeneration != gen { return }
                logDiag("stream error: \(error.localizedDescription)")
                if useRelay {
                    crossNetworkUnavailable = true   // §11.1: keep LAN-direct going
                    state = .connected
                } else { state = .connecting }
            }
            if Task.isCancelled || runGeneration != gen { return }
            try? await Task.sleep(nanoseconds: UInt64(backoff * 1e9))
            backoff = min(backoff * 2, 300)
        }
    }

    /// Returns false to end this stream (reconnect / stop decided by caller).
    func handleStreamEvent(_ ev: V3SSEEvent, endpoint ep: V3Endpoint, viaRelay: Bool) async -> Bool {
        guard let g = group else { return false }
        let o = V3.parseObject(ev.data)
        switch ev.type {
        case "ready":
            if let ts = V3.int(o?["server_ts"]) {
                clock.update(serverTs: ts, sent: Date(), received: Date())
                if abs(clock.offset) <= 300 && clockSkewSenderID == nil && clockSkewNotice != nil {
                    clockSkewNotice = nil
                }
            }
            catchUpCursor = Self.parseStreamID(o?["latest_id"] as? String)
            updateDevices(o?["devices"], viaRelay: viaRelay)
            let ep2 = V3.int(o?["epoch"]) ?? Int64(g.epoch), rev = V3.int(o?["roster_rev"]) ?? Int64(g.rosterRev)
            // §4.6-2: mailbox before any clip / history. The owner also
            // recovers a newer epoch from its own mailbox message (audit #8).
            if ep2 > Int64(g.epoch) || rev > Int64(g.rosterRev) {
                let before = g.epoch
                await fetchMailbox(ep)
                if group?.epoch != before { reconnectImmediately = true; return false }   // reconnect with the new epoch's lan_hint
            }
            sendPinDigest()
        case "clip":
            let clipID = o?["id"] as? String
            if let id = clipID { lastStreamID = id }
            let isCatchUp = consumeCatchUpCheck(streamID: clipID)
            await receiveAsync(ev.data, via: viaRelay ? .e2eeRelay : .lanHub, isCatchUp: isCatchUp)
            if g.isOwner, viaRelay, let e = V3.parseEnvelope(ev.data) { hub?.publish(envelope: e, from: e.senderDeviceID) }
        case "devices":
            updateDevices(o?["devices"], viaRelay: viaRelay)
            if viaRelay, g.isOwner, let id = o?["left"] as? String,
               id != g.ownerDeviceID, g.activeMembers.contains(where: { $0.deviceID == id }) {
                relayReportedLeft.insert(id)
            }
        case "mailbox":
            let before = g.epoch
            await fetchMailbox(ep)
            if group?.epoch != before { reconnectImmediately = true; return false }
        case "revoked":
            // Relay role is advisory: the owner remains the authority and
            // must ignore a stale/forged revoked event; members only accept
            // a revocation addressed to this device (audit #1).
            switch Self.revokedVerdict(isOwner: g.isOwner, reason: o?["reason"] as? String,
                                       deviceID: o?["device_id"] as? String, selfID: g.deviceID) {
            case .ignore: return true
            case .roomClosed:
                group?.relayClosed = true
                persist()
                lastActionMessage = L10n.tr("中继已关闭此组，跨网络同步不可用")
                crossNetworkUnavailable = true
                return false
            case .wipeSelf(let reason):
                if leavingRoom == g.roomID { return false }
                let message: String
                switch reason {
                case "closed": message = L10n.tr("中继已关闭此组，需要重新配对")
                case "left": message = L10n.tr("已退出同步组")
                default: message = L10n.tr("已被移出该组，需要重新配对")
                }
                wipeGroup(message: message, wipeSecretPins: reason != "left" && reason != "closed")
                return false
            }
        case "pair":
            if let o { await handleRelayPair(o, endpoint: ep) }
        default: break
        }
        return true
    }

    /// Audit #1: what a relay `revoked` frame may do. `closed` closes the
    /// room for everyone; anything else is ignored by the owner and only
    /// honored by a member when `device_id` names that member itself.
    enum RevokedVerdict: Equatable { case ignore, roomClosed, wipeSelf(reason: String) }

    static func revokedVerdict(isOwner: Bool, reason: String?, deviceID: String?, selfID: String) -> RevokedVerdict {
        if reason == "closed" { return isOwner ? .roomClosed : .wipeSelf(reason: "closed") }
        if isOwner { return .ignore }
        guard deviceID == selfID else { return .ignore }
        return .wipeSelf(reason: reason ?? "kicked")
    }

    @discardableResult
    func handleRevokedHTTP(status: Int, error: String?, deviceID: String) -> Bool {
        guard status == 403, error == "revoked", let g = group,
              g.deviceID == deviceID, !g.isOwner else { return false }
        if leavingRoom != g.roomID { wipeGroup(message: L10n.tr("已被移出该组，需要重新配对")) }
        return true
    }

    private func updateDevices(_ raw: Any?, viaRelay: Bool) {
        guard let arr = raw as? [Any] else { return }
        let list: [LocalSyncHub.DeviceView] = arr.compactMap {
            guard let d = $0 as? V3.JSONObject, let id = d["device_id"] as? String else { return nil }
            return LocalSyncHub.DeviceView(deviceID: id, role: d["role"] as? String ?? "member", online: V3.bool(d["online"]) ?? false,
                                           connectedAt: d["connected_at"] as? String ?? "", lanHint: d["lan_hint"] as? String ?? "")
        }
        if viaRelay { relayDevices = list } else { hubDevices = list }
        if viaRelay, let g = group, g.isOwner {
            let present = Set(list.map(\.deviceID))
            let active = Set(g.activeMembers.map(\.deviceID)).subtracting([g.ownerDeviceID])
            relayReportedLeft.formUnion(active.subtracting(present))
            relayReportedLeft.subtract(present)
        }
        rebuildOnline()
    }

    /// Names come only from the owner-signed roster (S4); `role` from the relay is untrusted.
    private func rebuildOnline() {
        guard let g = group, let k = try? g.groupKeys() else { onlineDevices = []; return }
        var online: [String: LocalSyncHub.DeviceView] = [:]
        let hubOnlineIDs = Set(hubDevices.filter(\.online).map(\.deviceID))
        for d in hubDevices + relayDevices where d.online { if online[d.deviceID]?.lanHint.isEmpty != false { online[d.deviceID] = d } }
        if g.isOwner, hub != nil { online[g.deviceID] = .init(deviceID: g.deviceID, role: "owner", online: true, connectedAt: "", lanHint: "") }
        if !g.isOwner, !g.hub.isEmpty, hub != nil, hubDevices.isEmpty == false { online[g.ownerDeviceID] = online[g.ownerDeviceID] ?? .init(deviceID: g.ownerDeviceID, role: "owner", online: true, connectedAt: "", lanHint: "") }
        onlineDevices = g.roster.compactMap { r in
            guard let d = online[r.deviceID] else { return nil }
            var url: String?
            if !d.lanHint.isEmpty, let u = try? V3.openLanHint(contentKey: k.content, roomID: g.roomID, epoch: g.epoch, deviceID: r.deviceID, hint: d.lanHint) {
                url = V3.sanitizeLanURL(u)
            }
            if r.deviceID == g.ownerDeviceID && url == nil && !g.hub.isEmpty { url = g.hub }
            let lanDirect = (url != nil) || hubOnlineIDs.contains(r.deviceID) || (!g.isOwner && r.deviceID == g.ownerDeviceID && !g.hub.isEmpty && !hubDevices.isEmpty)
            return RemoteDevice(deviceID: r.deviceID, name: r.name, platform: r.platform, connected_at: d.connectedAt,
                                lanURL: url, isLanDirect: lanDirect, role: r.role, online: true)
        }
        // §18.11: a device coming online gets our digest.
        let nowOnline = Set(onlineDevices.compactMap(\.deviceID)).subtracting([deviceID])
        let roster = Set(g.roster.map(\.deviceID))
        relayReportedLeft.formIntersection(roster)
        // Clear a report when its device newly appears online.
        relayReportedLeft.subtract(nowOnline.subtracting(pinSeenOnline))
        pinPeerK = pinPeerK.filter { roster.contains($0.key) && $0.value == g.epoch }
        let disconnected = pinSeenOnline.subtracting(nowOnline)
        pinInflight = pinInflight.filter { roster.contains($0.value.peer) && !disconnected.contains($0.value.peer) }
        pinExpected = pinExpected.filter { roster.contains($0.key.peer) }
        pinMismatches = pinMismatches.filter { roster.contains($0.key.peer) }
        if !nowOnline.subtracting(pinSeenOnline).isEmpty { sendPinDigest() }
        pinSeenOnline = nowOnline
    }

    // MARK: Mailbox (§6.5)

    func fetchMailbox(_ ep: V3Endpoint? = nil) async {
        guard let g = group, let ep = ep ?? controlEndpoint(g), let wrap = try? g.deviceKeys().wrap else { return }
        do {
            let r = try await ep.call("GET", "mailbox")
            if r.status == 410 { lastActionMessage = L10n.tr("离线过久，需要重新配对"); state = .error(L10n.tr("离线过久，需要重新配对")); return }
            if handleRevokedHTTP(status: r.status, error: r.error, deviceID: ep.deviceID) { return }
            guard group?.roomID == g.roomID, group?.deviceID == g.deviceID else { return }
            guard r.status == 200, let arr = r.json?["messages"] as? [Any] else { return }
            applyMailbox(arr.compactMap(V3.MailboxMsg.from), wrapKey: wrap)
        } catch { logDiag("mailbox fetch failed: \(error.localizedDescription)") }
    }

    /// Applies the newest rekey, then a newer roster for the resulting epoch.
    func applyMailbox(_ msgs: [V3.MailboxMsg], wrapKey: Data) {
        guard var g = group else { return }
        let previousEpoch = g.epoch
        let opened: [V3.MailboxPlain] = msgs.compactMap { m in
            guard m.roomID == g.roomID, m.deviceID == g.deviceID, let pt = try? m.open(wrapKey: wrapKey) else { return nil }
            return V3.checkMailboxPlain(m, plaintext: pt, ownerID: g.ownerDeviceID, selfID: g.deviceID)
        }
        if let rk = opened.filter({ $0.kind == "rekey" && $0.keyEpoch > g.epoch }).max(by: { $0.keyEpoch < $1.keyEpoch }),
           let gs = rk.groupSecret {
            g.groupSecret = gs          // the previous epoch's secret is dropped here (§3.3)
            g.epoch = rk.keyEpoch
            g.rosterRev = rk.rosterRev
            g.roster = rk.roster
            logDiag("rekey applied → epoch \(g.epoch)")
        }
        if let rs = opened.filter({ $0.kind == "roster" && $0.keyEpoch == g.epoch && $0.rosterRev > g.rosterRev }).max(by: { $0.rosterRev < $1.rosterRev }) {
            g.rosterRev = rs.rosterRev
            g.roster = rs.roster
        }
        if g != group {
            if g.isOwner {
                // A relay kick can commit before the owner persists locally.
                // The authenticated owner mailbox recovers the roster and also
                // revokes the removed members' local hub credentials.
                let active = Set(g.roster.map(\.deviceID))
                let now = ISO8601DateFormatter().string(from: Date())
                for ix in g.members.indices {
                    let id = g.members[ix].deviceID
                    guard !active.contains(id) || g.revoked.contains(id) || g.members[ix].revokedAt != nil else { continue }
                    if g.members[ix].revokedAt == nil { g.members[ix].revokedAt = now }
                    if !g.revoked.contains(id) { g.revoked.append(id) }
                    g.hubRekey[id] = nil
                    g.hubRoster[id] = nil
                }
                g.roster.removeAll { g.revoked.contains($0.deviceID) }
                if g.epoch != previousEpoch {
                    let msgs = mailboxBatch(g, kind: "rekey", groupSecret: g.groupSecret, includeOwner: false)
                    g.hubRekey = Dictionary(uniqueKeysWithValues: msgs.map { ($0.deviceID, $0.json) })
                    g.hubRoster = [:]
                }
            }
            group = g
            persist()
            if g.epoch != previousEpoch {
                resetPinTransport()
                sendPinDigest()
            }
            if let context = hubContext(g) { hub?.update(context: context) }
            probeCache.removeAll()
            rebuildOnline()
        }
    }

    // MARK: Receive (§4.6)

    static func parseStreamID(_ id: String?) -> (boot: String, seq: Int64)? {
        guard let id, let colon = id.firstIndex(of: ":") else { return nil }
        let boot = String(id[..<colon])
        let seqStr = String(id[id.index(after: colon)...])
        guard !boot.isEmpty, let seq = Int64(seqStr), seq >= 0 else { return nil }
        return (boot, seq)
    }

    private func consumeCatchUpCheck(streamID: String?) -> Bool {
        guard let cursor = catchUpCursor, let parsed = Self.parseStreamID(streamID) else { return false }
        guard parsed.boot == cursor.boot else {
            catchUpCursor = nil
            return false
        }
        if parsed.seq <= cursor.seq {
            if parsed.seq == cursor.seq { catchUpCursor = nil }
            return true
        }
        catchUpCursor = nil
        return false
    }

    private func receiveAsync(_ body: Data, via: SyncRoute, isCatchUp: Bool = false) async {
        guard let g = group, let e = V3.parseEnvelope(body), e.roomID == g.roomID else { return }
        if e.keyEpoch > g.epoch && !g.isOwner {
            await fetchMailbox()
        }
        receive(body, via: via, isCatchUp: isCatchUp)
    }

    func receive(_ body: Data, via: SyncRoute, isCatchUp: Bool = false) {
        guard let g = group, let keys = try? g.groupKeys(), let e = V3.parseEnvelope(body), e.roomID == g.roomID else { return }
        guard e.keyEpoch == g.epoch else { return }                                     // only the current epoch (S3)
        guard e.senderDeviceID != g.deviceID else { return }                            // §4.6-6
        guard g.roster.contains(where: { $0.deviceID == e.senderDeviceID }) else { return }
        guard e.targetDeviceID.isEmpty || e.targetDeviceID == g.deviceID else { return }
        guard let inner = try? e.open(contentKey: keys.content),
              let (h, raw) = try? V3.parseInner(inner, metaKind: e.metaKind, ephemeral: e.ephemeral) else { return }
        if h.kind == "leave", !g.isOwner { return }
        // §4.6-5 freshness runs only after AES-GCM verification (audit #7):
        // an unauthenticated envelope must never trip the clock-skew notice.
        let now = clock.now()
        let (diff, overflow) = e.ts.subtractingReportingOverflow(now)
        let skew: Int64 = overflow ? (e.ts > now ? Int64.max : Int64.min) : diff
        let isPastHistoryCatchUp = isCatchUp && !e.ephemeral && (h.kind == "text" || h.kind == "image")
        if skew > 300 {
            noteFreshnessFailure(sender: e.senderDeviceID, skew: skew)
            return
        }
        if skew < -300 {
            if isPastHistoryCatchUp {
                // Offline SSE catch-up replays past history (>5 min old when asleep/offline).
                // Accept up to 24h old (still guarded by AES-GCM + replay seq + dedup) and
                // silently skip older history without falsely blaming sender clock skew.
                if skew < -86_400 { return }
            } else {
                noteFreshnessFailure(sender: e.senderDeviceID, skew: skew)
                return
            }
        } else {
            clearFreshnessFailure(for: e.senderDeviceID)
        }
        guard replay.accept(sender: e.senderDeviceID, instance: e.instanceID, seq: e.seq) else { return }  // §4.6-4
        if h.kind == "leave" {
            guard e.targetDeviceID == g.ownerDeviceID, e.ttlSeconds == 60,
                  now - e.ts <= Int64(e.ttlSeconds),
                  let member = g.activeMembers.first(where: { $0.deviceID == e.senderDeviceID }),
                  let wrap = try? V3.deviceKeys(roomID: g.roomID, deviceID: member.deviceID, deviceSecret: member.deviceSecret).wrap,
                  let obj = V3.parseObject(raw), V3.int(obj["v"]) == 3,
                  obj["device_id"] as? String == e.senderDeviceID, V3.int(obj["epoch"]) == Int64(e.keyEpoch),
                  let proof = (obj["proof"] as? String).flatMap({ V3.b64uDecode($0, length: 32) }),
                  V3.equal(proof, V3.leaveProof(wrapKey: wrap, roomID: g.roomID, deviceID: member.deviceID, epoch: e.keyEpoch))
            else { return }
            memberLeft(member.deviceID)
            return
        }
        if h.kind == "member_added" {
            handleMemberAdded(raw)
            return
        }
        relayReportedLeft.remove(e.senderDeviceID)
        if h.kind == "pin" { handlePin(raw, from: e.senderDeviceID, instance: e.instanceID); return }          // §18: never reaches the feed
        if blockedDeviceIDs().contains(e.senderDeviceID) { return }
        guard !dedup.seen(kind: h.kind, sha256: h.sha256) else { return }               // §4.4
        let r = g.roster.first { $0.deviceID == e.senderDeviceID }
        let sender = ClipSender(name: r?.name ?? L10n.tr("设备"), id: e.senderDeviceID, platform: r?.platform)
        if via == .lanDirect { lastRoute = .lanDirect } else if lastRoute != .lanDirect { lastRoute = via }
        switch h.kind {
        case "otp":
            if let code = String(data: raw, encoding: .utf8) { onOTP?(code, TimeInterval(max(1, e.ttlSeconds)), sender) }
        case "text":
            guard let text = String(data: raw, encoding: .utf8), !text.isEmpty else { return }
            if e.ephemeral { onOTP?(text, TimeInterval(e.ttlSeconds), sender) } else { onRemoteText?(text, sender) }
        case "image":
            if syncImages, !raw.isEmpty { onRemoteImage?(raw, sender) }
        default: break
        }
    }

    private func noteFreshnessFailure(sender: String, skew: Int64) {
        let now = Date()
        var list = (freshnessFailures[sender] ?? []).filter { now.timeIntervalSince($0) < 600 }
        list.append(now)
        freshnessFailures[sender] = list
        logDiag("freshness failure from \(sender.prefix(6)) skew=\(skew)s")
        if list.count >= 2 {
            let name = group?.name(of: sender) ?? L10n.tr("设备")
            clockSkewSenderID = sender
            clockSkewNotice = L10n.fmt("“%@”的时间与本机相差约 %@ 分钟，部分内容未同步；请开启两台设备的自动对时", String(describing: name), String(describing: max(1, skew.magnitude / 60)))
        }
    }

    private func clearFreshnessFailure(for sender: String) {
        freshnessFailures.removeValue(forKey: sender)
        if clockSkewNotice != nil && clockSkewSenderID == sender {
            clockSkewNotice = nil
            clockSkewSenderID = nil
        }
    }

    // MARK: Send (§4, §9.4)

    enum SendResult: Equatable { case sent(SyncRoute), quota(String), tooLarge(String), stale, failed }

    @discardableResult
    func pushText(_ text: String, target: RemoteDevice? = nil, completion: ((Bool) -> Void)? = nil) -> Bool {
        if isDemoMock { return demoSend(kind: "text", bytes: text.utf8.count, target: target, completion: completion) }
        guard isEnabled, group != nil, !text.isEmpty else { return false }
        let raw = Data(text.utf8)
        Task { let r = await send(kind: "text", mime: nil, raw: raw, target: target?.deviceID); completion?(Self.ok(r)) }
        return true
    }

    @discardableResult
    func pushImage(_ pngData: Data, target: RemoteDevice? = nil, completion: ((Bool) -> Void)? = nil) -> Bool {
        if isDemoMock { return demoSend(kind: "image", bytes: pngData.count, target: target, completion: completion) }
        guard isEnabled, group != nil, syncImages, !pngData.isEmpty else { return false }
        Task { let r = await send(kind: "image", mime: "image/png", raw: pngData, target: target?.deviceID); completion?(Self.ok(r)) }
        return true
    }

    private static func ok(_ r: SendResult) -> Bool { if case .sent = r { return true }; return false }

    // MARK: Demo mock (`PolaClip --demo`)

    /// One send the mock acknowledged instead of putting it on a network.
    struct DemoSend: Equatable {
        let kind: String
        let bytes: Int
        let target: String?
    }

    /// True on the demo stage: no hub, no relay stream, no LAN advertiser,
    /// no pairing. Sends are acknowledged locally after a short beat.
    private(set) var isDemoMock = false
    private(set) var demoSends: [DemoSend] = []
    static let demoSendDelay: TimeInterval = 0.32

    /// Turns this instance into the demo mock: "connected" to `peers`
    /// without a group, a socket or a listener. Irreversible.
    func installDemoMock(deviceName name: String, peers: [RemoteDevice]) {
        stop()
        isDemoMock = true
        suppressAutoRestart = true
        isEnabled = true
        deviceName = name
        state = .connected
        onlineDevices = peers
    }

    private func demoSend(kind: String, bytes: Int, target: RemoteDevice?, completion: ((Bool) -> Void)?) -> Bool {
        guard bytes > 0 else { return false }
        demoSends.append(DemoSend(kind: kind, bytes: bytes, target: target?.name))
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.demoSendDelay) { completion?(true) }
        return true
    }

    /// §11.1 human sizes.
    nonisolated static func formatSize(_ n: Int) -> String {
        n >= 1 << 20 ? String(format: "%.1f MB", Double(n) / 1_048_576) : String(format: "%.0f KB", Double(n) / 1024)
    }

    func makeEnvelope(kind: String, mime: String?, raw: Data, target: String?, ttl: Int = 0) throws -> V3.Envelope {
        guard let g = group else { throw V3.Failure.format }
        let k = try g.groupKeys()
        seq += 1
        let ephemeral = kind == "otp" || ttl > 0
        var e = V3.Envelope(roomID: g.roomID, keyEpoch: g.epoch, senderDeviceID: g.deviceID, instanceID: instanceID, seq: seq,
                            ts: clock.now(), metaKind: kind == "image" ? "image" : "text", ephemeral: ephemeral,
                            ttlSeconds: ephemeral ? (ttl > 0 ? ttl : 60) : 0, targetDeviceID: target ?? "")
        var inner = try V3.buildInner(kind: kind, mime: mime, raw: raw)
        if kind != "image" {
            let cap = g.relay.isEmpty ? nil : relayLimits?.maxText
            inner = try V3.buildInner(kind: kind, mime: mime, raw: raw, padTo: V3.paddedLength(for: inner.count, relayTextCap: cap))
        }
        try e.seal(contentKey: k.content, nonce: V3.random(12), inner: inner)
        return e
    }

    /// One clip to every device (or one target): LAN-direct in parallel,
    /// then relay / owner hub. Never retried on `429 quota` (§11).
    /// `lanOnly`: the user chose 「仅发送给同一 Wi-Fi 的设备」 (§4.7) — LAN
    /// direct / owner hub only, bounded by MAX_RAW_BYTES, never the relay.
    func send(kind: String, mime: String?, raw: Data, target: String?, ttl: Int = 0, lanOnly: Bool = false) async -> SendResult {
        guard let g = group else { return .failed }
        guard raw.count <= V3.maxRawBytes else {
            lastActionMessage = (kind == "image" ? L10n.tr("图片") : L10n.tr("文本")) + L10n.fmt(" %@，超过同步上限 12 MB，未发送到其他设备", String(describing: Self.formatSize(raw.count)))
            return .tooLarge("max_raw")
        }
        let sha = V3.b64u(V3.sha256(raw))
        let nowDate = Date()
        if target == nil, sha == lastSentSHA, nowDate.timeIntervalSince(lastSentAt) <= Self.lastSentDebounceSeconds {
            return .sent(lastRoute)
        }   // §4.4 SHOULD (short debounce; allow intentional re-copy after 10 s)
        let relayAllowed = !lanOnly && !g.relay.isEmpty && !g.relayClosed
        if relayAllowed, let l = relayLimits {
            let cap = kind == "image" ? l.maxImage : l.maxText
            if raw.count > cap {   // §4.7 pre-check: before encryption, no network, no truncation, no retry
                let lanHint = lanPeers(target: target).isEmpty ? "" : L10n.tr("（同一 Wi-Fi 下可发送更大的图片：可选「仅发送给同一 Wi-Fi 的设备」）")
                notifyQuota("precheck_" + kind, L10n.fmt("%@ %@，超过中继上限 %@，未发送到其他设备。请在同一 Wi-Fi 下发送或自建中继", String(describing: kind == "image" ? L10n.tr("图片") : L10n.tr("文本")), String(describing: Self.formatSize(raw.count)), String(describing: Self.formatSize(cap))) + lanHint)
                return .tooLarge(kind)
            }
        }
        guard let env = try? makeEnvelope(kind: kind, mime: mime, raw: raw, target: target, ttl: ttl) else { return .failed }
        if target == nil {
            lastSentSHA = sha
            lastSentAt = nowDate
        }
        let body = env.marshal()
        // 1) LAN direct (grp)
        let peers = await probedPeers(target: target)
        var lanOK = 0
        if !peers.isEmpty {
            lanOK = await withTaskGroup(of: Bool.self) { grp in
                for p in peers { grp.addTask { await Self.postDirect(body: body, to: p.url, endpoint: p.ep) } }
                var n = 0
                for await ok in grp where ok { n += 1 }
                return n
            }
        }
        // 2) owner hub fan-out to LAN subscribers
        if g.isOwner { hub?.publish(envelope: env, from: g.deviceID) }
        if target != nil && lanOK > 0 { lastRoute = .lanDirect; return .sent(.lanDirect) }
        // 3) relay (always for broadcasts: off-LAN devices + history)
        if relayAllowed, let ep = relayEndpoint(g) {
            var r = await postClip(env, ep)
            if r == .stale {   // §11 409: fetch the mailbox, re-encrypt with the new epoch, resend once
                await fetchMailbox(ep)
                if let g2 = group, g2.roomID == g.roomID, g2.epoch != env.keyEpoch, let ep2 = relayEndpoint(g2),
                   let retryRaw = kind == "leave" ? try? leavePayload(g2) : raw,
                   let env2 = try? makeEnvelope(kind: kind, mime: mime, raw: retryRaw, target: target, ttl: ttl) {
                    r = await postClip(env2, ep2)
                }
            }
            switch r {
            case .sent(let route):
                lastRoute = lanOK > 0 ? .lanDirect : route
                return .sent(lastRoute)
            case .quota(let limit):
                return lanOK > 0 ? .sent(.lanDirect) : .quota(limit)
            default:
                crossNetworkUnavailable = true
            }
        } else if !g.isOwner, let ep = hubEndpoint(g), !(target != nil && lanOK > 0) {
            if case .sent = await postClip(env, ep) { lastRoute = .lanHub; return .sent(.lanHub) }
        }
        if lanOK > 0 || g.isOwner { lastRoute = .lanDirect; return .sent(.lanDirect) }
        return .failed
    }

    private func postClip(_ env: V3.Envelope, _ ep: V3Endpoint) async -> SendResult {
        do {
            let r = try await ep.call("POST", "clip", body: env.marshal(), timeout: 60)
            switch r.status {
            case 200: return .sent(ep.prefix.isEmpty ? .lanHub : .e2eeRelay)
            case 429 where r.isQuota:
                let limit = r.quotaLimit ?? "unknown"
                notifyQuota(limit, Self.quotaMessage(limit, limits: relayLimits))
                if let g = group, !g.relay.isEmpty { Task { await refreshRelayHealth(base: g.relay) } }
                return .quota(limit)
            case 409 where r.error == "stale_epoch":
                return .stale
            case 403 where r.error == "revoked":
                handleRevokedHTTP(status: r.status, error: r.error, deviceID: ep.deviceID)
                return .failed
            default:
                logDiag("POST clip → \(r.status) \(r.error ?? "")")
                return .failed
            }
        } catch {
            logDiag("POST clip failed: \(error.localizedDescription)")
            return .failed
        }
    }

    /// §11.1 user copy per `limit`.
    nonisolated static func quotaMessage(_ limit: String, limits: RelayLimits?) -> String {
        switch limit {
        case "max_image_bytes": return L10n.tr("图片超过中继大小上限，请在同一 Wi-Fi 下发送或自建中继")
        case "max_text_bytes": return L10n.tr("文本超过中继大小上限，请在同一 Wi-Fi 下发送或自建中继")
        case "max_devices_per_room": return L10n.fmt("该中继每个组最多 %@ 台设备，无法再添加", String(describing: limits?.maxDevices ?? 0))
        case "max_clips_per_min": return L10n.tr("发送过于频繁，已暂停同步，请稍后再试")
        case "max_bytes_per_day": return L10n.tr("今天的中继流量已用完，请在同一 Wi-Fi 下发送或自建中继；明天自动恢复")
        case "rooms_per_ip_hour": return L10n.tr("此网络创建组过于频繁，请稍后再试")
        default: return L10n.tr("中继拒绝了本次发送（超出使用限制）")
        }
    }

    private func notifyQuota(_ key: String, _ message: String) {
        let now = Date()
        if let last = lastQuotaNotice[key], now.timeIntervalSince(last) < 60 { return }
        lastQuotaNotice[key] = now
        lastActionMessage = message
    }

    // MARK: - PinSync v2 transport (§18)

    /// The pinboard feeding PinSync — shared vault in the app, injectable in tests.
    private var pinboard: Pinboard { pinboardOverride ?? Pinboard.shared }

    /// 常用分组同步 (default on) / 密钥分组同步 (default off, per-device).
    var pinCommonOn: Bool {
        ud.object(forKey: PolaSettings.K.pinSyncCommon) == nil ? true : ud.bool(forKey: PolaSettings.K.pinSyncCommon)
    }
    var pinSecretOn: Bool { ud.bool(forKey: PolaSettings.K.pinSyncSecrets) }
    var pinSyncActive: Bool { isEnabled && group != nil && (pinCommonOn || pinSecretOn) }

    private var pinOutboundOn: Bool {
        pinSyncActive && (ud.object(forKey: PolaSettings.K.outboundSync) == nil || ud.bool(forKey: PolaSettings.K.outboundSync))
    }

    private func resetPinTransport() {
        pinSendTask?.cancel()
        pinSendTask = nil
        for batch in pinBatches.values { batch.timeout?.cancel() }
        pinBatches.removeAll()
        pinPeerK.removeAll()
        pinInflight.removeAll()
        pinExpected.removeAll()
        pinMismatches.removeAll()
        pinIndexCooldown.removeAll()
        pinSeenOnline.removeAll()
    }

    /// Serialize complete outbound batches so their `more` frames cannot interleave.
    private func queuePin(_ bodies: [Data], target: String? = nil) {
        guard pinOutboundOn else { return }
        let previous = pinSendTask
        let generation = runGeneration
        pinSendTask = Task { [weak self] in
            await previous?.value
            guard let self, !Task.isCancelled, self.runGeneration == generation else { return }
            for body in bodies {
                guard !Task.isCancelled, self.runGeneration == generation else { return }
                await self.sendPin(body: body, target: target)
            }
        }
    }

    private func canSendPin(_ msg: (type: String, object: [String: Any]), target: String?) -> Bool {
        guard pinOutboundOn, !Task.isCancelled else { return false }
        let canSendSecret = pinSecretOn && (target.map(peerAcceptsSecrets) ?? false)
        switch msg.type {
        case "digest":
            let scopes = msg.object["sc"] as? [String: Any]
            return (pinSecretOn || scopes?["k"] == nil) && (pinCommonOn || scopes?["c"] == nil)
        case "index":
            return msg.object["s"] as? String == PinSyncCore.scopeSecret ? canSendSecret : pinCommonOn
        case "delta":
            let state = PinSyncCore.decodeState(msg.object)
            if !canSendSecret, msg.object["fk"] != nil || state.i.contains(where: \.secret) { return false }
            if !pinCommonOn, state.floorC > 0 || !state.g.isEmpty || state.i.contains(where: { !$0.secret }) { return false }
            return true
        default:
            return false
        }
    }

    /// Routes an ephemeral PinSync envelope without touching clipboard state.
    private func sendPin(body: Data, target: String?) async {
        guard let msg = PinSyncCore.parseBody(body), canSendPin(msg, target: target), let g = group else { return }
        guard Date() >= pinBackoffUntil else { return }
        pinRate = pinRate.filter { Date().timeIntervalSince($0) < 60 }
        guard pinRate.count < 12 else { return }
        if let pinSendOverride { pinSendOverride(body, target); return }
        guard let env = try? makeEnvelope(kind: "pin", mime: nil, raw: body, target: target, ttl: 60) else { return }
        pinRate.append(Date())
        let peers = await probedPeers(target: target)
        let wire = env.marshal()
        func canContinue() -> Bool {
            group?.roomID == g.roomID && group?.epoch == g.epoch && canSendPin(msg, target: target)
        }
        for p in peers {
            guard canContinue() else { return }
            _ = await Self.postDirect(body: wire, to: p.url, endpoint: p.ep)
        }
        guard canContinue() else { return }
        if g.isOwner { hub?.publish(envelope: env, from: g.deviceID) }
        let endpoint = !g.relay.isEmpty && !g.relayClosed ? relayEndpoint(g) : (g.isOwner ? nil : hubEndpoint(g))
        if let ep = endpoint, let r = try? await ep.call("POST", "clip", body: wire, timeout: 30) {
            if r.status == 429 { pinBackoffUntil = Date().addingTimeInterval(120) }
            handleRevokedHTTP(status: r.status, error: r.error, deviceID: ep.deviceID)
        }
    }

    /// Digest for the scopes this device actually synchronizes (§18.7).
    private func pinDigestBody() -> String {
        let s = pinboard.syncState()
        var sc: [String] = []
        for scope in [PinSyncCore.scopeCommon, PinSyncCore.scopeSecret]
        where scope == PinSyncCore.scopeCommon ? pinCommonOn : pinSecretOn {
            let d = PinSyncCore.digest(s, scope: scope)
            sc.append("\(V3.jsonString(scope)):{\"n\":\(d.n),\"h\":\"\(d.h)\"}")
        }
        return "{\"v\":\(PinSyncCore.version),\"t\":\"digest\",\"sc\":{\(sc.joined(separator: ","))}}"
    }

    /// §18.11: digest on SSE ready / device online / every 30 min.
    func sendPinDigest() {
        guard pinOutboundOn else { return }
        let body = pinDigestBody()
        queuePin([Data(body.utf8)])
    }

    private func startPinDigestLoop() {
        pinDigestTask?.cancel()
        pinDigestTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 30 * 60 * 1_000_000_000)
                guard !Task.isCancelled, let self else { return }
                self.sendPinDigest()
            }
        }
    }

    /// Pinboard local-mutation hook: the delta is debounced 800 ms (§18.11).
    func pinLocalEdit() {
        guard pinOutboundOn else { return }
        pinDebounce?.cancel()
        pinDebounce = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 800_000_000)
            guard !Task.isCancelled, let self else { return }
            self.sendPinDelta()
        }
    }

    /// Records whose full version differs from the last advertised version.
    static func pinDiff(cur: PinSyncCore.State, old: PinSyncCore.State) -> PinSyncCore.State {
        let og = Dictionary(old.g.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let oi = Dictionary(old.i.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return PinSyncCore.State(
            g: cur.g.filter { r in og[r.id].map { $0.rev != r.rev || $0.by != r.by || PinSyncCore.contentHash($0) != PinSyncCore.contentHash(r) } ?? true },
            i: cur.i.filter { r in oi[r.id].map { $0.rev != r.rev || $0.by != r.by || PinSyncCore.contentHash($0) != PinSyncCore.contentHash(r) } ?? true },
            floorC: cur.floorC > old.floorC ? cur.floorC : 0, floorK: cur.floorK > old.floorK ? cur.floorK : 0)
    }

    private func sendPinDelta() {
        guard pinOutboundOn else { return }
        let cur = pinboard.syncState()
        let diff = Self.pinDiff(cur: cur, old: pinSentState)
        let cItems = diff.i.filter { !$0.secret }
        let kItems = diff.i.filter(\.secret)
        if pinCommonOn, !diff.g.isEmpty || !cItems.isEmpty || diff.floorC > 0 {
            queuePin(PinSyncCore.chunkDelta(g: diff.g, i: cItems, floorC: cur.floorC))
        }
        if pinSecretOn, !kItems.isEmpty || diff.floorK > 0 {
            for peer in otherDevices.compactMap(\.deviceID).filter(peerAcceptsSecrets) {
                queuePin(PinSyncCore.chunkDelta(g: [], i: kItems, floorK: cur.floorK, peerK: true), target: peer)
            }
        }
        pinSentState = cur
    }

    // MARK: Incoming PinSync

    func handlePin(_ raw: Data, from sender: String, instance: String) {
        guard pinSyncActive, let g = group, sender != g.deviceID,
              g.roster.contains(where: { $0.deviceID == sender }) else { return }
        if let obj = V3.parseObject(raw), let version = V3.int(obj["v"]) {
            if version != Int64(PinSyncCore.version) { incompatiblePinSyncPeers.insert(sender); return }
            incompatiblePinSyncPeers.remove(sender)
        }
        guard let msg = PinSyncCore.parseBody(raw) else { return }
        switch msg.type {
        case "digest": handlePinDigest(msg.object, from: sender)
        case "index": handlePinIndex(msg.object, from: sender)
        case "delta": handlePinDelta(msg.object, key: PinBatchKey(sender: sender, instance: instance))
        default: break
        }
    }

    private func handlePinDigest(_ o: [String: Any], from sender: String) {
        guard let sc = o["sc"] as? [String: Any] else { return }
        if let secret = sc[PinSyncCore.scopeSecret] as? [String: Any],
           let count = V3.int(secret["n"]), count >= 0,
           let hash = secret["h"] as? String, V3.b64uDecode(hash, length: 32) != nil {
            pinPeerK[sender] = group?.epoch
        } else {
            pinPeerK[sender] = nil
        }
        for scope in [PinSyncCore.scopeCommon, PinSyncCore.scopeSecret] {
            if let h = (sc[scope] as? [String: Any])?["h"] as? String {
                pinPeerScopeDigest[sender, default: [:]][scope] = h
                pinLimitRejects.onPeerDigest(sender, scopeDigest: h)
            }
        }
        guard pinOutboundOn else { return }
        let s = pinboard.syncState()
        for scope in [PinSyncCore.scopeCommon, PinSyncCore.scopeSecret]
        where scope == PinSyncCore.scopeCommon ? pinCommonOn : pinSecretOn {
            guard let ent = sc[scope] as? [String: Any], let h = ent["h"] as? String else { continue }
            let digest = PinSyncCore.digest(s, scope: scope)
            guard digest.h != h || V3.int(ent["n"]) != Int64(digest.n) else { continue }
            let key = "\(sender)\t\(scope)"
            if let t = pinIndexCooldown[key], Date().timeIntervalSince(t) < 30 { continue }
            pinIndexCooldown[key] = Date()
            queuePin([Data(PinSyncCore.indexMessage(s, scope: scope).utf8)], target: sender)
        }
    }

    private struct PinVersion {
        var rev: Int64
        var by: String
        var ch: String
        func newer(than other: PinVersion) -> Bool {
            PinSyncCore.newer(revA: rev, byA: by, chA: ch, revB: other.rev, byB: other.by, chB: other.ch)
        }
    }

    private func handlePinIndex(_ o: [String: Any], from sender: String) {
        guard let (scope, groupTuples, itemTuples, advertisedFloor) = PinSyncCore.indexEntries(o) else { return }
        let secret = scope == PinSyncCore.scopeSecret
        guard secret ? pinSecretOn : pinCommonOn else { return }
        if secret { pinPeerK[sender] = group?.epoch }
        guard pinOutboundOn else { return }
        let s = pinboard.syncState()
        let now = Pinboard.nowMS()
        let latest = now + PinSyncCore.futureSkewMS
        pinInflight = pinInflight.filter { $0.value.expires > now }
        pinExpected = pinExpected.filter { $0.value.expires > now }
        pinMismatches = pinMismatches.filter { $0.value.expires > now }
        let remoteFloor = PinSyncCore.validFloor(advertisedFloor, nowMS: now) ? advertisedFloor : 0
        let localFloor = s.floor(scope)
        let floor = max(localFloor, remoteFloor)

        func diff<Record>(_ records: [Record], type: String, tuples: [[Any]], id: KeyPath<Record, String>,
                          version: (Record) -> PinVersion) -> ([Record], [String]) {
            var peer: [String: PinVersion] = [:]
            for t in tuples {
                guard t.count == 5, let key = t[0] as? String, PinSyncCore.isUUID(key),
                      let rev = V3.int(t[1]), rev > floor, rev <= latest, rev <= PinSyncCore.maxRev,
                      let by = t[2] as? String, V3.isHex32(by),
                      let deleted = V3.int(t[3]), deleted == 0 || deleted == 1 else { continue }
                guard let ch = t[4] as? String, V3.b64uDecode(ch, length: 32) != nil else { continue }
                let candidate = PinVersion(rev: rev, by: by, ch: ch)
                if peer[key].map({ candidate.newer(than: $0) }) ?? true { peer[key] = candidate }
            }
            for (id, advertised) in peer {
                let request = PinRequestKey(peer: sender, record: PinRecordKey(type: type, id: id))
                if let rejected = pinMismatches[request], rejected.hash != advertised.ch {
                    pinMismatches[request] = nil
                }
            }
            var push: [Record] = [], want = Set(peer.keys)
            for record in records {
                let local = version(record)
                guard local.rev > floor else { continue }
                let key = record[keyPath: id]
                if let remote = peer[key] {
                    if !remote.newer(than: local) { want.remove(key) }
                    if local.newer(than: remote) { push.append(record) }
                } else {
                    push.append(record)
                }
            }
            let requests = want.sorted().filter { id in
                guard let version = peer[id] else { return false }
                let key = PinRecordKey(type: type, id: id)
                let request = PinRequestKey(peer: sender, record: key)
                if pinMismatches[request]?.hash == version.ch { return false }
                if type == "i", pinGate?.quarantined.contains(where: {
                    $0.id == id && $0.rev == version.rev && $0.by == version.by && PinSyncCore.contentHash($0) == version.ch
                }) == true { return false }
                if let pending = pinInflight[key] {
                    guard pending.peer == sender, pinExpected[request]?.version.ch != version.ch else { return false }
                }
                let digest = pinPeerScopeDigest[sender]?[scope] ?? ""
                let live = s.i.filter { !$0.del && $0.secret == secret }.count
                if pinLimitRejects.isSuppressed(peer: sender, scopeDigest: digest, typ: type, id: id,
                                                rev: version.rev, by: version.by, ch: version.ch,
                                                localLive: live, maxCap: PinSyncCore.maxItems) { return false }
                pinExpected[request] = (version, now + PinSyncCore.bulkGateWindowMS)
                pinInflight[key] = (sender, now + 30_000)
                return true
            }
            return (push, requests)
        }

        let (groups, wantG) = diff(secret ? [] : s.g, type: "g", tuples: groupTuples, id: \.id) {
            PinVersion(rev: $0.rev, by: $0.by, ch: PinSyncCore.contentHash($0))
        }
        let (items, wantI) = diff(s.i.filter { $0.secret == secret }, type: "i", tuples: itemTuples, id: \.id) {
            PinVersion(rev: $0.rev, by: $0.by, ch: PinSyncCore.contentHash($0))
        }
        guard !groups.isEmpty || !items.isEmpty || !wantG.isEmpty || !wantI.isEmpty || localFloor > remoteFloor else { return }
        queuePin(PinSyncCore.chunkDelta(g: groups, i: items, wantG: wantG, wantI: wantI,
                                       floorC: secret ? 0 : localFloor, floorK: secret ? localFloor : 0,
                                       peerK: secret), target: sender)
    }

    private func handlePinDelta(_ o: [String: Any], key: PinBatchKey) {
        guard let more = V3.bool(o["more"]) else { return }
        // Only one unfinished batch per sender process, with a bound on
        // simultaneous processes as well as a bound on each batch.
        guard pinBatches[key] != nil || pinBatches.count < PinSyncCore.maxBatchMessages else { return }
        var batch = pinBatches.removeValue(forKey: key) ?? PinBatch()
        batch.timeout?.cancel()
        if batch.count >= PinSyncCore.maxBatchMessages {
            batch = PinBatch(count: PinSyncCore.maxBatchMessages, overflow: true)
        } else {
            let incoming = PinSyncCore.decodeState(o)
            let now = Pinboard.nowMS()
            observePinArrival(o, incoming: incoming, sender: key.sender, now: now)
            batch.count += 1
            batch.state.g.append(contentsOf: incoming.g)
            batch.state.i.append(contentsOf: incoming.i)
            if PinSyncCore.validFloor(incoming.floorC, nowMS: now) { batch.state.floorC = max(batch.state.floorC, incoming.floorC) }
            if PinSyncCore.validFloor(incoming.floorK, nowMS: now) { batch.state.floorK = max(batch.state.floorK, incoming.floorK) }
            if let want = o["want"] as? [String: Any] {
                batch.wantG.formUnion(want["g"] as? [String] ?? [])
                batch.wantI.formUnion(want["i"] as? [String] ?? [])
            }
        }
        if !more {
            if !batch.overflow { applyPinBatch(batch, sender: key.sender) }
            return
        }
        batch.timeout = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 30_000_000_000) }
            catch { return }
            guard let self, let expired = self.pinBatches.removeValue(forKey: key), !expired.overflow else { return }
            self.applyPinBatch(expired, sender: key.sender)
        }
        pinBatches[key] = batch
    }

    private func observePinArrival(_ object: [String: Any], incoming: PinSyncCore.State, sender: String, now: Int64) {
        let groups = Dictionary(incoming.g.filter(PinSyncCore.valid).map { ($0.id, PinSyncCore.contentHash($0)) },
                                uniquingKeysWith: { _, last in last })
        let items = Dictionary(incoming.i.filter(PinSyncCore.valid).map { ($0.id, PinSyncCore.contentHash($0)) },
                               uniquingKeysWith: { _, last in last })
        for (type, hashes) in [("g", groups), ("i", items)] {
            for record in object[type] as? [Any] ?? [] {
                guard let id = (record as? [String: Any])?["id"] as? String else { continue }
                let key = PinRecordKey(type: type, id: id)
                let request = PinRequestKey(peer: sender, record: key)
                if let expected = pinExpected.removeValue(forKey: request),
                   expected.expires > now, hashes[id] != expected.version.ch {
                    pinMismatches[request] = (expected.version.ch, now + PinSyncCore.bulkGateWindowMS)
                }
                if pinInflight[key]?.peer == sender || hashes[id] != nil { pinInflight[key] = nil }
            }
        }
    }

    private func applyPinBatch(_ batch: PinBatch, sender: String) {
        guard pinSyncActive, group?.roster.contains(where: { $0.deviceID == sender }) == true else { return }
        var inc = batch.state
        if !pinCommonOn { inc.g = []; inc.i = inc.i.filter(\.secret); inc.floorC = 0 }
        let before = pinboard.syncState()
        guard let res = try? pinboard.mergeSync(inc, kEnabled: pinSecretOn, deletionWindow: &pinDeletionWindow) else {
            return
        }
        let scopeDigest = pinPeerScopeDigest[sender]?[PinSyncCore.scopeCommon] ?? ""
        let limitDrops = res.drops.filter { $0.reason == "limit_exceeded" }
        for drop in limitDrops {
            if drop.type == "i", let item = inc.i.first(where: { $0.id == drop.id }) {
                pinLimitRejects.record(peer: sender, scopeDigest: scopeDigest, typ: "i", id: item.id, rev: item.rev, by: item.by, ch: PinSyncCore.contentHash(item))
            } else if drop.type == "g", let group = inc.g.first(where: { $0.id == drop.id }) {
                pinLimitRejects.record(peer: sender, scopeDigest: scopeDigest, typ: "g", id: group.id, rev: group.rev, by: group.by, ch: PinSyncCore.contentHash(group))
            }
        }
        if !limitDrops.isEmpty {
            pinLimitUnsyncedCount += limitDrops.count
            pinLimitNotice = L10n.fmt("已达上限，%@ 条未同步", String(describing: pinLimitUnsyncedCount))
        }
        // Keep unsent local edits visible to the next proactive diff.
        if pinSentState == before { pinSentState = res.state }
        if res.triggered {
            pinGate = PinGate(senderName: group?.name(of: sender) ?? L10n.tr("设备"),
                              live: res.live, deletions: res.deletions, quarantined: res.quarantined,
                              heldLiveItems: res.heldLiveItems,
                              heldFloorC: res.heldFloorC, heldFloorK: res.heldFloorK)
        }
        guard pinOutboundOn else { return }
        let s = res.state
        let peerK = pinSecretOn && peerAcceptsSecrets(sender)
        let wg = pinCommonOn ? s.g.filter { batch.wantG.contains($0.id) } : []
        let wi = s.i.filter { batch.wantI.contains($0.id) && ($0.secret ? peerK : pinCommonOn) }
        guard !wg.isEmpty || !wi.isEmpty else { return }
        queuePin(PinSyncCore.chunkDelta(g: wg, i: wi, peerK: peerK), target: sender)
    }

    /// Apply the confirmed floor and explicit deletions together.
    func resolvePinGate(_ apply: Bool) {
        guard let gate = pinGate else { return }
        pinGate = nil
        guard apply else { return }
        let records = gate.quarantined + gate.heldLiveItems
        let inc = PinSyncCore.State(i: pinCommonOn ? records : records.filter(\.secret),
                                    floorC: pinCommonOn ? gate.heldFloorC : 0, floorK: gate.heldFloorK)
        let (merged, _) = PinSyncCore.merge(pinboard.syncState(), inc, nowMS: Pinboard.nowMS(), kEnabled: pinSecretOn)
        pinboard.applySync(PinSyncCore.normalize(merged))
        pinSentState = pinboard.syncState()
    }

    // MARK: LAN probing (§9.3)

    struct LanPeer: Sendable { let deviceID: String; let url: String; let ep: V3Endpoint }

    private func lanPeers(target: String?) -> [RemoteDevice] {
        otherDevices.filter { $0.lanURL != nil && (target == nil || $0.deviceID == target) }
    }

    /// LAN fast path switch (tests turn it off to isolate the relay path).
    var lanDirectEnabled = true

    private func probedPeers(target: String?) async -> [LanPeer] {
        guard lanDirectEnabled, let g = group, let k = try? g.groupKeys() else { return [] }
        let candidates = lanPeers(target: target)
        var out: [LanPeer] = []
        for d in candidates {
            guard let id = d.deviceID, let url = d.lanURL else { continue }
            let ep = V3Endpoint(base: url, prefix: "", deviceID: g.deviceID, devKey: k.groupMac, grp: true, clock: clock)
            if let c = probeCache[id], c.url == url, c.until > Date() {
                if c.ok { out.append(LanPeer(deviceID: id, url: url, ep: ep)) }
                continue
            }
            let ok = await Self.hello(url: url, groupMac: k.groupMac, roomID: g.roomID, peerID: id)
            probeCache[id] = (url, ok, Date().addingTimeInterval(ok ? 30 : 60))
            if ok { out.append(LanPeer(deviceID: id, url: url, ep: ep)) }
        }
        return out
    }

    /// `GET {lan_url}/api/lan/hello?n=` with a 250 ms timeout; verifies the proof.
    nonisolated static func hello(url: String, groupMac: Data, roomID: String, peerID: String) async -> Bool {
        let n = V3.b64u(V3.random(16))
        guard let u = URL(string: url + "/api/lan/hello?n=" + n) else { return false }
        var r = URLRequest(url: u)
        r.timeoutInterval = 0.25
        guard let (d, resp) = try? await V3HTTP.probe.data(for: r), (resp as? HTTPURLResponse)?.statusCode == 200,
              let proof = V3.parseObject(d)?["proof"] as? String else { return false }
        return V3.equal(Data(proof.utf8), Data(V3.lanHelloProof(groupMac: groupMac, roomID: roomID, deviceID: peerID, n: n).utf8))
    }

    nonisolated static func postDirect(body: Data, to url: String, endpoint: V3Endpoint) async -> Bool {
        guard let r = try? await endpoint.call("POST", "clip", body: body, timeout: 5) else { return false }
        return r.status == 200
    }

    // MARK: Owner: create group (§6.2, §10.1)

    enum CreateResult: Equatable { case ok, needsRelay, adminRequired, quota(String), protocolMismatch, failed(String) }

    /// Creates a single-owner group. `relay` "" = LAN-only.
    func createGroup(relay: String, adminToken: String? = nil) async -> CreateResult {
        let base: String
        if relay.isEmpty { base = "" } else {
            guard let n = V3.normalizeBase(relay) else { return .needsRelay }
            base = n
        }
        let roomID = V3.randomHex32(), devID = V3.randomHex32()
        var g = V3GroupState(roomID: roomID, deviceID: devID, deviceSecret: V3.random(32), groupSecret: V3.random(32), epoch: 1,
                             rosterRev: 1, roster: [V3.RosterEntry(deviceID: devID, name: Self.clean(deviceName), platform: "macos", role: "owner")],
                             ownerDeviceID: devID, relay: base, hub: "", ownerSecret: V3.random(32))
        if !base.isEmpty {
            guard await refreshRelayHealth(base: base) else { return crossNetworkUnavailable ? .failed(L10n.tr("无法连接中继")) : .protocolMismatch }
            guard let dk = try? g.deviceKeys(), let ok = try? g.ownerKeys() else { return .failed("keys") }
            var admin: Data?
            if let t = adminToken?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty {
                guard let a = V3.b64uDecode(t, length: 32) else { return .adminRequired }
                admin = a
            }
            let ep = V3Endpoint(base: base, prefix: "/r/\(roomID)", deviceID: devID, devKey: dk.relayAuth, adminKey: admin, clock: clock)
            let body = Data("{\"owner_auth\":\"\(V3.b64u(ok.authRelay))\",\"device\":{\"device_id\":\"\(devID)\",\"relay_auth_key\":\"\(V3.b64u(dk.relayAuth))\"},\"epoch\":1}".utf8)
            do {
                let r = try await ep.call("POST", "room/init", body: body, admin: admin != nil)
                switch r.status {
                case 201: break
                case 403 where r.error == "admin_required": return .adminRequired
                case 429:
                    lastActionMessage = Self.quotaMessage(r.quotaLimit ?? "", limits: relayLimits)
                    return .quota(r.quotaLimit ?? "")
                default: return .failed("HTTP \(r.status) \(r.error ?? "")")
                }
            } catch { return .failed(error.localizedDescription) }
        }
        g.relayClosed = false
        replaceGroup(g)
        lastActionMessage = base.isEmpty ? L10n.tr("已创建局域网同步组") : L10n.tr("已创建同步组（E2EE 中继 + 局域网）")
        return .ok
    }

    private func replaceGroup(_ g: V3GroupState) {
        stop()
        V3SecureStore.wipe(directory: tokenDirectory, keychain: useKeychain)
        group = g
        persist()
        replay = V3ReplayGuard()
        lastStreamID = nil
        suppressAutoRestart = true
        isEnabled = true
        suppressAutoRestart = false
        restart()
    }

    nonisolated static func clean(_ name: String) -> String {
        let t = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var out = ""
        for ch in t where out.utf8.count + String(ch).utf8.count <= 64 { out.append(ch) }
        return out.isEmpty ? "Mac" : out
    }

    // MARK: Owner: pairing window (§7.1, §8)

    func openPairingWindow() async {
        guard let g = group else { return }
        if !g.isOwner && (g.relay.isEmpty || g.relayClosed) {
            let ownerName = g.name(of: g.ownerDeviceID) ?? L10n.tr("组主机")
            pairingWindow.message = L10n.fmt("当前是纯局域网组，请在组主机（%@）上点击「添加新设备」", String(describing: ownerName))
            return
        }
        if let l = relayLimits, l.maxDevices > 0, !g.relay.isEmpty, g.roster.count >= l.maxDevices {
            pairingWindow.message = Self.quotaMessage("max_devices_per_room", limits: l)
            return
        }
        let invite = V3.random(32), sid = V3.random(16)
        let w = V3PairWindow(inviteToken: invite)
        let exp = Int64(w.expiresAt.timeIntervalSince1970)
        var uri = ""
        var shortCode = ""
        if !g.relay.isEmpty && !g.relayClosed, let ep = relayEndpoint(g) {
            let candidateURI = V3.PairURI(via: .relay, relay: g.relay, room: g.roomID, sid: sid, inviteToken: invite, exp: exp, name: Self.clean(deviceName)).string
            let body = Data("{\"sid\":\"\(V3.b64u(sid))\",\"slot_token_hash\":\"\(V3.slotTokenHash(V3.slotToken(inviteToken: invite)))\",\"expires_in\":\(V3.pairWindowSeconds),\"pair_uri\":\(V3.jsonString(candidateURI))}".utf8)
            let slotPath = g.isOwner ? "pair/slots" : "pair/member/slots"
            let r = try? await ep.call("POST", slotPath, body: body, owner: g.isOwner)
            if r?.status == 201 {
                uri = candidateURI
                if let respBody = r?.body, let obj = V3.parseObject(respBody), let sc = obj["short_code"] as? String {
                    shortCode = sc
                }
            } else if r?.isQuota == true {
                pairingWindow.message = Self.quotaMessage(r?.quotaLimit ?? "", limits: relayLimits)
                return
            } else if !g.isOwner && (r?.status == 404 || r?.status == 403) {
                pairingWindow.message = L10n.tr("当前中继版本尚不支持成员直接邀请，请升级中继或在组主机上添加设备")
                return
            } else {
                logDiag("\(slotPath) → \(r?.status ?? 0)")
            }
        }
        if uri.isEmpty, g.isOwner, !lanListenURL.isEmpty {
            uri = V3.PairURI(via: .lan, hub: lanListenURL, sid: sid, inviteToken: invite, exp: exp, name: Self.clean(deviceName)).string
        }
        guard !uri.isEmpty || (g.isOwner && !lanListenURL.isEmpty) else {
            pairingWindow.message = L10n.tr("无法打开配对窗口，请检查网络连接")
            return
        }
        var shareDisplay = ""
        if !shortCode.isEmpty {
            let normRelay = V3.normalizeBase(g.relay) ?? g.relay
            let normDefault = V3.normalizeBase(RelayConfig.defaultRelayURL) ?? RelayConfig.defaultRelayURL
            if normRelay == normDefault {
                shareDisplay = shortCode
            } else {
                let host = URL(string: g.relay)?.host ?? g.relay
                shareDisplay = "\(host)#\(shortCode)"
            }
        } else if !lanListenURL.isEmpty {
            shareDisplay = URL(string: lanListenURL)?.host ?? lanListenURL
        }
        relayWaits.removeAll()
        deliveredGrantSessions.removeAll()
        pendingSlotDeleteTask?.cancel()
        pendingSlotDeleteTask = nil
        pairBox.open(w, sid: V3.b64u(sid))
        pairingWindow = PairingWindowUI(open: true, expiresAt: w.expiresAt, inviteURI: uri,
                                        shortCode: shortCode, shareCodeDisplay: shareDisplay,
                                        pending: [], remainingAttempts: V3.sasAttempts, message: nil)
        if g.isOwner { lanAdvertiser?.update(rt: lanDiscovery.ownTag, pairOpen: true) }
        pairTimer?.invalidate()
        pairTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                // Pause expiry while the owner is looking at the matched-SAS allow/deny confirmation card.
                if self.pairingWindow.sasConfirm != nil { return }
                self.pairBox.with { $0?.tick(now: Date()) }
                if self.pairBox.read({ $0?.isOpen != true }) { self.finishPairingWindow() }
            }
        }
    }

    func closePairingWindow() {
        pairBox.close()
        finishPairingWindow()
    }

    private func finishPairingWindow(approvedSession: String? = nil) {
        pairTimer?.invalidate()
        pairTimer = nil
        pairingWindow.open = false
        pairingWindow.inviteURI = ""
        pairingWindow.shortCode = ""
        pairingWindow.shareCodeDisplay = ""
        pairingWindow.sasConfirm = nil
        if approvedSession == nil, pairingWindow.message?.hasPrefix(L10n.tr("校验码一致")) == true {
            pairingWindow.message = L10n.tr("配对窗口已关闭，请重新点击「添加新设备」")
        }
        if group?.isOwner == true { lanAdvertiser?.update(rt: lanDiscovery.ownTag, pairOpen: false) }
        pendingSlotDeleteTask?.cancel()
        pendingSlotDeleteTask = nil
        if let g = group, !g.relay.isEmpty, let ep = relayEndpoint(g) {
            let sid = pairBox.inviteSID
            let closePath = g.isOwner ? "pair/slots/\(sid)" : "pair/member/slots/\(sid)"
            let asOwner = g.isOwner
            // Answer parked relay waits; when a device was just approved, keep the
            // closed-for-commit slot alive briefly so an in-flight/reconnecting /wait
            // still receives the 200 grant before DELETE pair/slots/<sid>.
            pendingSlotDeleteTask = Task { [weak self] in
                guard let self else { return }
                await self.flushRelayWaits(ep)
                if let approved = approvedSession {
                    let deadline = Date().addingTimeInterval(12)
                    while !self.deliveredGrantSessions.contains(approved), Date() < deadline, !Task.isCancelled {
                        try? await Task.sleep(nanoseconds: 250_000_000)
                        await self.flushRelayWaits(ep)
                    }
                    // Give the relay a short margin to flush HTTP 200 before closing the slot.
                    if !Task.isCancelled { try? await Task.sleep(nanoseconds: 2_000_000_000) }
                }
                if !Task.isCancelled, !sid.isEmpty, self.pairBox.inviteSID == sid {
                    _ = try? await ep.call("DELETE", closePath, owner: asOwner)
                }
            }
        }
    }

    private func refreshPairingUI() {
        let (pending, remaining, open) = pairBox.read { w in (w?.pendingNames ?? [], w?.remainingSASAttempts ?? 0, w?.isOpen ?? false) }
        pairingWindow.pending = pending
        pairingWindow.remainingAttempts = remaining
        if !open && pairingWindow.open { pairingWindow.open = false }
    }

    /// The host types the joiner's 6 digits (§7.3).
    @discardableResult
    func enterSAS(_ input: String) async -> Bool {
        guard V3.normalizeSAS(input) != nil else { pairingWindow.message = L10n.tr("请输入 6 位数字校验码"); return false }
        let r = pairBox.with { w -> V3PairWindow.SASResult in
            guard w != nil else { return .init(matched: nil, closed: true, remaining: 0) }
            return w!.enterSAS(input, now: Date())
        }
        pairingWindow.remainingAttempts = r.remaining
        guard let sid = r.matched else {
            if r.closed {
                pairingWindow.message = r.remaining == 0 ? L10n.tr("校验码连续 3 次不一致，已关闭配对；如非本人操作请检查网络") : L10n.tr("配对窗口已关闭")
                finishPairingWindow()
            } else {
                pairingWindow.message = L10n.fmt("校验码不一致，还可再试 %@ 次", String(describing: r.remaining))
            }
            return false
        }
        // §7.3: a matching SAS never enrolls by itself — the owner must
        // explicitly allow or deny the named device (audit #11).
        // Pause the 1s expiry timer immediately so the confirmation buttons never disappear while deciding.
        pairTimer?.invalidate()
        pairTimer = nil
        let name = pairBox.read { $0?.sessions[sid]?.name } ?? L10n.tr("设备")
        pairingWindow.sasConfirm = .init(sessionID: sid, deviceName: name)
        pairingWindow.message = L10n.fmt("校验码一致：是否允许「%@」加入？", String(describing: name))
        return true
    }

    /// The owner's §7.3 decision on a matched SAS: allow enrolls the device,
    /// deny marks the session denied so its `wait` answer refuses it.
    @discardableResult
    func confirmSASMatch(_ allow: Bool) async -> Bool {
        guard let c = pairingWindow.sasConfirm else { return false }
        pairingWindow.sasConfirm = nil
        guard allow else {
            pairBox.with { $0?.deny(sessionID: c.sessionID) }
            pairingWindow.message = L10n.fmt("已拒绝「%@」", String(describing: c.deviceName))
            refreshPairingUI()
            return false
        }
        // Stop the 1s expiry timer BEFORE awaiting network enroll so it never
        // deletes the relay slot while devices/enroll & mailbox are in flight!
        pairTimer?.invalidate()
        pairTimer = nil
        let ok = await enroll(sessionID: c.sessionID)
        finishPairingWindow(approvedSession: ok ? c.sessionID : nil)
        return ok
    }

    private func enroll(sessionID: String) async -> Bool {
        guard var g = group else { return false }
        guard let s = pairBox.read({ $0?.sessions[sessionID] }) else { return false }
        let id = V3.randomHex32(), secret = V3.random(32)
        let created = ISO8601DateFormatter().string(from: Date())
        if !g.relay.isEmpty && !g.relayClosed, let ep = relayEndpoint(g),
           let dk = try? V3.deviceKeys(roomID: g.roomID, deviceID: id, deviceSecret: secret) {
            let body = Data("{\"device_id\":\"\(id)\",\"relay_auth_key\":\"\(V3.b64u(dk.relayAuth))\",\"created_at\":\"\(created)\"}".utf8)
            let enrollPath = g.isOwner ? "devices/enroll" : "devices/member-enroll"
            let r = try? await ep.call("POST", enrollPath, body: body, owner: g.isOwner)
            guard r?.status == 201 else {
                pairBox.with { $0?.deny(sessionID: sessionID) }
                pairingWindow.message = r?.isQuota == true ? Self.quotaMessage("max_devices_per_room", limits: relayLimits)
                    : L10n.fmt("添加设备失败（中继 HTTP %@）", String(describing: r?.status ?? 0))
                return false
            }
        }
        if g.isOwner {
            g.members.append(V3MemberRecord(deviceID: id, name: s.name, platform: s.platform, deviceSecret: secret, createdAt: created))
        }
        g.roster.append(V3.RosterEntry(deviceID: id, name: s.name, platform: s.platform, role: "member"))
        g.rosterRev += 1
        // §6.3-4 roster to every other member (owner only — members don't hold per-member wrap keys).
        let msgs = g.isOwner ? mailboxBatch(g, kind: "roster", groupSecret: nil, includeOwner: false) : []
        group = g
        // Audit #8: the new member is enrolled only once the state is durable.
        guard persist() else {
            pairingWindow.message = L10n.tr("组状态保存失败")
            logDiag("enroll persist failed")
            return false
        }
        if g.isOwner {
            storeHubMailbox(msgs)
            if !g.relay.isEmpty && !g.relayClosed, let ep = relayEndpoint(g), !msgs.isEmpty {
                let body = Data("{\"messages\":[\(msgs.map(\.json).joined(separator: ","))]}".utf8)
                let r = try? await ep.call("POST", "mailbox", body: body, owner: true)
                if r?.status != 200 { logDiag("roster mailbox → \(r?.status ?? 0) \(r?.error ?? "")") }
            }
            hub?.update(context: hubContext(group!)!)
            hub?.notifyMailbox(deviceIDs: msgs.map(\.deviceID), epoch: g.epoch, rosterRev: g.rosterRev)
        }
        let grant = V3.Grant(roomID: g.roomID, relay: g.relay, hub: g.isOwner ? lanListenURL : g.hub, deviceID: id, deviceSecret: secret, keyEpoch: g.epoch,
                             rosterRev: g.rosterRev, groupSecret: g.groupSecret, roster: g.roster, ownerDeviceID: g.ownerDeviceID,
                             issuedAt: clock.now())
        let attached = pairBox.with { w -> Bool in
            guard w != nil else { return false }
            return (try? w!.attachGrant(sessionID: sessionID, grant: grant)) != nil
        }
        guard attached else { return false }
        if let ep = relayEndpoint(g) { await flushRelayWaits(ep) }
        if !g.isOwner && !g.relay.isEmpty && !g.relayClosed {
            let announce = Data("{\"v\":3,\"device_id\":\(V3.jsonString(id)),\"name\":\(V3.jsonString(s.name)),\"platform\":\(V3.jsonString(s.platform)),\"device_secret\":\(V3.jsonString(V3.b64u(secret))),\"created_at\":\(V3.jsonString(created))}".utf8)
            _ = await send(kind: "member_added", mime: nil, raw: announce, target: nil, ttl: 300)
        }
        lastActionMessage = L10n.fmt("已添加 %@", String(describing: s.name))
        rebuildOnline()
        return true
    }

    private func handleMemberAdded(_ raw: Data) {
        guard var g = group,
              let obj = V3.parseObject(raw), V3.int(obj["v"]) == 3,
              let id = obj["device_id"] as? String, V3.isHex32(id),
              !g.revoked.contains(id), id != g.deviceID,
              let nameRaw = obj["name"] as? String, !nameRaw.isEmpty,
              let platform = obj["platform"] as? String, !platform.isEmpty,
              let secretStr = obj["device_secret"] as? String,
              let secret = V3.b64uDecode(secretStr, length: 32)
        else { return }
        let name = Self.clean(nameRaw)
        let created = (obj["created_at"] as? String) ?? ISO8601DateFormatter().string(from: Date())
        let alreadyInRoster = g.roster.contains { $0.deviceID == id }
        let alreadyInMembers = g.members.contains { $0.deviceID == id }
        if alreadyInRoster && (!g.isOwner || alreadyInMembers) { return }
        if !alreadyInRoster {
            g.roster.append(V3.RosterEntry(deviceID: id, name: name, platform: platform, role: "member"))
            g.rosterRev += 1
        }
        if g.isOwner && !alreadyInMembers {
            g.members.append(V3MemberRecord(deviceID: id, name: name, platform: platform, deviceSecret: secret, createdAt: created))
        }
        group = g
        guard persist() else { logDiag("member_added persist failed"); return }
        if g.isOwner {
            let msgs = mailboxBatch(g, kind: "roster", groupSecret: nil, includeOwner: false)
            storeHubMailbox(msgs)
            if let ctx = hubContext(g) { hub?.update(context: ctx) }
            hub?.notifyMailbox(deviceIDs: msgs.map(\.deviceID), epoch: g.epoch, rosterRev: g.rosterRev)
            if !g.relay.isEmpty && !g.relayClosed, let ep = relayEndpoint(g), !msgs.isEmpty {
                let body = Data("{\"messages\":[\(msgs.map(\.json).joined(separator: ","))]}".utf8)
                Task { [weak self] in
                    let r = try? await ep.call("POST", "mailbox", body: body, owner: true)
                    if r?.status != 200 { self?.logDiag("member_added roster mailbox → \(r?.status ?? 0) \(r?.error ?? "")") }
                }
            }
        }
        rebuildOnline()
    }

    /// Mailbox messages for every non-revoked member (+ optionally the owner itself).
    private func mailboxBatch(_ g: V3GroupState, kind: String, groupSecret: Data?, includeOwner: Bool, excluding: String? = nil) -> [V3.MailboxMsg] {
        var targets: [(String, Data)] = g.activeMembers.filter { $0.deviceID != excluding }.map { ($0.deviceID, $0.deviceSecret) }
        if includeOwner { targets.append((g.deviceID, g.deviceSecret)) }
        let pt = V3.mailboxPlaintext(kind: kind, epoch: g.epoch, rev: g.rosterRev, groupSecret: groupSecret, roster: g.roster,
                                     issuedBy: g.deviceID, ts: clock.now())
        return targets.compactMap { id, secret in
            guard let wrap = try? V3.deviceKeys(roomID: g.roomID, deviceID: id, deviceSecret: secret).wrap else { return nil }
            var m = V3.MailboxMsg(kind: kind, roomID: g.roomID, deviceID: id, keyEpoch: g.epoch, rosterRev: g.rosterRev)
            try? m.seal(wrapKey: wrap, plaintext: pt)
            return m
        }
    }

    private func storeHubMailbox(_ msgs: [V3.MailboxMsg]) {
        guard var g = group else { return }
        for m in msgs where m.deviceID != g.deviceID {
            if m.kind == "rekey" { g.hubRekey[m.deviceID] = m.json; g.hubRoster[m.deviceID] = nil } else { g.hubRoster[m.deviceID] = m.json }
        }
        group = g
        persist()
    }

    /// Relay pairing: `event: pair {sid, step, req_id, body}` → `/respond`.
    private func handleRelayPair(_ o: V3.JSONObject, endpoint ep: V3Endpoint) async {
        logDiag("relay pair event step=\(o["step"] as? String ?? "?") sid match=\((o["sid"] as? String) == pairBox.inviteSID)")
        guard let sid = o["sid"] as? String, sid == pairBox.inviteSID, let step = o["step"] as? String,
              let reqID = o["req_id"] as? String, let bodyObj = o["body"] else { return }
        let body = (try? JSONSerialization.data(withJSONObject: bodyObj)) ?? Data()
        let now = Date()
        var answer: (Int, Data)?
        switch step {
        case "commit":
            answer = pairBox.with { w -> (Int, Data) in
                guard w != nil else { return (404, V3PairWindow.err("not_found")) }
                // the relay already verified the slot token (it only stores its hash)
                return w!.commit(body: body, routeMode: "invite", slotToken: w!.slotToken, now: now)
            }
        case "reveal":
            answer = pairBox.with { w -> (Int, Data) in
                guard w != nil else { return (404, V3PairWindow.err("not_found")) }
                return w!.reveal(body: body, routeMode: "invite", now: now)
            }
        case "wait":
            guard let session = (bodyObj as? V3.JSONObject)?["session_id"] as? String else { return }
            answer = pairBox.read { w -> (Int, Data)? in
                guard let w else { return (404, V3PairWindow.err("not_found")) }
                return w.waitAnswer(sessionID: session, now: now)
            }
            if answer == nil { relayWaits[session] = reqID; return }   // park until the SAS decision
            if let (st, b) = answer {
                await respond(ep, sid: sid, reqID: reqID, status: st, body: b)
                if st == 200 { deliveredGrantSessions.insert(session) }
                return
            }
        default: return
        }
        if let (st, b) = answer { await respond(ep, sid: sid, reqID: reqID, status: st, body: b) }
    }

    private func flushRelayWaits(_ ep: V3Endpoint) async {
        let sid = pairBox.inviteSID
        for (session, reqID) in relayWaits {
            if let (st, b) = pairBox.read({ $0?.waitAnswer(sessionID: session, now: Date()) }) {
                relayWaits[session] = nil
                await respond(ep, sid: sid, reqID: reqID, status: st, body: b)
                if st == 200 { deliveredGrantSessions.insert(session) }
            }
        }
    }

    private func respond(_ ep: V3Endpoint, sid: String, reqID: String, status: Int, body: Data) async {
        let b = Data("{\"req_id\":\(V3.jsonString(reqID)),\"status\":\(status),\"body\":".utf8) + body + Data("}".utf8)
        let r = try? await ep.call("POST", "pair/\(sid)/respond", body: b, owner: group?.isOwner == true)
        logDiag("pair respond \(status) → \(r?.status ?? 0) \(r?.error ?? "")")
    }

    // MARK: Smart join parser & 8-char short code resolver (all topologies)

    enum SmartJoinTarget: Equatable {
        case v3URI(String)
        case shortCode(relayBase: String, code: String)
        case lanHost(baseURL: String, displayName: String)
        case legacy
        case invalid
    }

    nonisolated static func normalizeShortPairCode(_ raw: String) -> String? {
        let cleaned = raw.uppercased().filter { $0 != "-" && $0 != " " && $0 != "_" }
        guard cleaned.count == 8, cleaned.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
        return cleaned
    }

    /// Parses any join input across all 4 topologies:
    /// 1) Full `polaclip://v3/pair?...` link
    /// 2) Bare 8-char short code `7K3M-9X2Q` (resolved against `defaultRelay`)
    /// 3) Self-hosted `relay.example.com#7K3M-9X2Q` or `https://relay.example.com#7K3M-9X2Q`
    /// 4) Direct LAN / Tailscale host (`macmini-m4`, `100.64.x.y`, `192.168.1.20`, `http://192.168.1.20:8766`)
    nonisolated static func parseSmartJoin(_ rawInput: String, defaultRelay: String) -> SmartJoinTarget {
        let raw = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return .invalid }
        let lower = raw.lowercased()
        if lower.hasPrefix("polaclip://") || lower.hasPrefix("clipline://") {
            switch checkPairingLink(raw) {
            case .v3: return .v3URI(raw)
            case .legacy: return .legacy
            case .invalid: return .invalid
            }
        }
        // host#CODE (self-hosted relay or custom endpoint + 8-char short code)
        if let hashIdx = raw.firstIndex(of: "#") {
            let hostPart = String(raw[..<hashIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
            let codePart = String(raw[raw.index(after: hashIdx)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard let code = normalizeShortPairCode(codePart), !hostPart.isEmpty else { return .invalid }
            let base: String
            if hostPart.lowercased().hasPrefix("http://") || hostPart.lowercased().hasPrefix("https://") {
                base = V3.normalizeBase(hostPart) ?? hostPart
            } else {
                base = V3.normalizeBase("https://\(hostPart)") ?? "https://\(hostPart)"
            }
            return .shortCode(relayBase: base, code: code)
        }
        // Bare 8-char short code (e.g. 7K3M-9X2Q or 7K3M9X2Q)
        if !raw.contains("."), !raw.contains(":"), !raw.contains("/"),
           let code = normalizeShortPairCode(raw), !defaultRelay.isEmpty {
            let base = V3.normalizeBase(defaultRelay) ?? defaultRelay
            return .shortCode(relayBase: base, code: code)
        }
        // Direct LAN / Tailscale host or explicit http://...:8766 URL
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            guard let norm = V3.normalizeBase(raw), let host = URL(string: norm)?.host, !host.isEmpty else { return .invalid }
            return .lanHost(baseURL: norm, displayName: host)
        }
        if !raw.contains(" "), !raw.contains("/") {
            let withPort = raw.contains(":") ? "http://\(raw)" : "http://\(raw):8766"
            if let norm = V3.normalizeBase(withPort), let host = URL(string: norm)?.host, !host.isEmpty {
                return .lanHost(baseURL: norm, displayName: host)
            }
        }
        return .invalid
    }

    func resolvePairCode(base: String, code: String) async -> Result<String, Error> {
        guard let normBase = V3.normalizeBase(base),
              let url = URL(string: "\(normBase)/api/pair/code/\(code)") else {
            return .failure(NSError(domain: "PolaClip.PairCode", code: 400, userInfo: [NSLocalizedDescriptionKey: L10n.tr("中继地址格式不正确")]))
        }
        var req = URLRequest(url: url, timeoutInterval: 10)
        req.httpMethod = "GET"
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if status == 429 {
                return .failure(NSError(domain: "PolaClip.PairCode", code: 429, userInfo: [NSLocalizedDescriptionKey: L10n.tr("尝试过于频繁，请 1 分钟后再试")]))
            }
            guard status == 200, let obj = V3.parseObject(data), let uri = obj["pair_uri"] as? String else {
                return .failure(NSError(domain: "PolaClip.PairCode", code: status, userInfo: [NSLocalizedDescriptionKey: L10n.tr("短码无效或已过期，请在邀请设备上确认 8 位短码")]))
            }
            return .success(uri)
        } catch {
            return .failure(NSError(domain: "PolaClip.PairCode", code: -1, userInfo: [NSLocalizedDescriptionKey: L10n.fmt("无法连接到 %@：%@", String(describing: URL(string: normBase)?.host ?? normBase), String(describing: error.localizedDescription))]))
        }
    }

    // MARK: Owner: kick / epoch rotation (§6.4, §6.6)

    /// Atomic single-owner kick: revoke + `next_epoch = epoch + 1` + rekey mailbox.
    @discardableResult
    func kickDevice(_ device: RemoteDevice) async -> Bool {
        guard let id = device.deviceID else { return false }
        return await kick(deviceID: id)
    }

    func kickDevice(_ device: RemoteDevice, completion: ((Bool) -> Void)?) {
        Task { completion?(await kickDevice(device)) }
    }

    @discardableResult
    func kick(deviceID id: String) async -> Bool {
        guard let g0 = group, g0.isOwner else { lastActionMessage = L10n.tr("只有组主机可以断开设备"); return false }
        guard id != g0.ownerDeviceID else { lastActionMessage = L10n.tr("不能断开组主机"); return false }
        guard g0.activeMembers.contains(where: { $0.deviceID == id }) else { return false }
        return await rotate(kicking: id)
    }

    private func memberLeft(_ id: String) {
        guard let g = group, g.isOwner, g.activeMembers.contains(where: { $0.deviceID == id }) else { return }
        pendingMemberLeaves.insert(id)
        processMemberLeaves()
    }

    private func processMemberLeaves() {
        guard !rotating, !pendingMemberLeaves.isEmpty else { return }
        Task { [weak self] in
            guard let self, !self.rotating, let id = self.pendingMemberLeaves.first else { return }
            if self.group?.activeMembers.contains(where: { $0.deviceID == id }) == true {
                if await self.rotate(kicking: id, left: true) { self.pendingMemberLeaves.remove(id) }
                else { self.processMemberLeaves() }
            } else {
                self.pendingMemberLeaves.remove(id)
                self.processMemberLeaves()
            }
        }
    }

    @discardableResult
    private func rotate(kicking id: String?, left: Bool = false) async -> Bool {
        guard !rotating, var g = group, g.isOwner, g.epoch < UInt32.max,
              id.map({ id in g.activeMembers.contains { $0.deviceID == id } }) ?? true else { return false }
        let room = g.roomID
        let startingEpoch = g.epoch
        rotating = true
        defer {
            rotating = false
            processMemberLeaves()
        }
        let name = id.flatMap { g.name(of: $0) } ?? L10n.tr("设备")
        let now = ISO8601DateFormatter().string(from: Date())
        if let id {
            if let i = g.members.firstIndex(where: { $0.deviceID == id }) { g.members[i].revokedAt = now }
            if !g.revoked.contains(id) { g.revoked.append(id) }
            g.roster.removeAll { $0.deviceID == id }
            g.hubRekey[id] = nil
            g.hubRoster[id] = nil
        }
        let newSecret = V3.random(32)
        g.epoch += 1
        g.rosterRev += 1
        g.groupSecret = newSecret
        // owner included so the batch is never empty (relay requires ≥ 1)
        let msgs = mailboxBatch(g, kind: "rekey", groupSecret: newSecret, includeOwner: true)
        if !g.relay.isEmpty && !g.relayClosed, let ep = relayEndpoint(group!) {
            let batch = msgs.map(\.json).joined(separator: ",")
            var r: V3Response?
            if let id {
                r = try? await ep.call("POST", "devices/kick", body: Data("{\"device_id\":\"\(id)\",\"next_epoch\":\(g.epoch),\"mailbox\":[\(batch)]}".utf8), owner: true)
            }
            if id == nil || (r?.status == 409 && (left || id.map(relayReportedLeft.contains) == true)) {
                r = try? await ep.call("POST", "epoch", body: Data("{\"next_epoch\":\(g.epoch),\"mailbox\":[\(batch)]}".utf8), owner: true)
            }
            guard r?.status == 200 else {
                lastActionMessage = L10n.fmt("断开 %@ 失败（中继 HTTP %@ %@）", String(describing: name), String(describing: r?.status ?? 0), String(describing: r?.error ?? ""))
                logDiag("rotate → \(r?.status ?? 0) \(r?.error ?? "")")
                return false
            }
        }
        guard group?.roomID == room, group?.epoch == startingEpoch else { return false }
        group = g
        storeHubMailbox(msgs)
        // Audit #8: rotation is a success only when the new epoch survived.
        guard persist() else {
            lastActionMessage = L10n.tr("组状态保存失败")
            logDiag("rotate persist failed")
            return false
        }
        // Audit #9: revoke BEFORE update — the kicked device must still be
        // reachable long enough to receive its `revoked` frame.
        if let id { testHubOps.append("revoke"); hub?.revoke(deviceID: id, reason: left ? "left" : "kicked") }
        if let ctx = hubContext(group!) { testHubOps.append("update"); hub?.update(context: ctx) }
        hub?.notifyMailbox(deviceIDs: msgs.map(\.deviceID), epoch: g.epoch, rosterRev: g.rosterRev)
        probeCache.removeAll()
        lastActionMessage = left ? L10n.fmt("%@ 已退出，组密钥已轮换", String(describing: name)) : L10n.fmt("已断开 %@，组密钥已轮换（epoch %@）", String(describing: name), String(describing: g.epoch))
        resetPinTransport()
        if !g.relay.isEmpty { startStream(runGeneration) }   // reconnect with the new epoch's lan_hint
        rebuildOnline()
        sendPinDigest()
        return true
    }

    // MARK: Member: join (§7.3, §8.2)

    enum JoinTarget: Equatable { case uri(V3.PairURI), lanHost(base: String, name: String) }

    /// Starts pairing; the SAS appears in `joinerSAS`. The caller MUST have
    /// shown `PairingConfirmation` first (§8.2).
    func join(_ target: JoinTarget, completion: ((Bool, String) -> Void)? = nil) {
        joinTask?.cancel()
        joinerSAS = nil
        joinStatus = L10n.tr("正在连接…")
        let name = Self.clean(deviceName)
        joinTask = Task { [weak self] in
            guard let self else { return }
            let joiner: V3Joiner
            let transport: V3Joiner.Transport
            switch target {
            case .uri(let u):
                joiner = V3Joiner(name: name, mode: "invite", inviteToken: u.inviteToken)
                let slot = V3.slotToken(inviteToken: u.inviteToken)
                if u.via == .relay {
                    let health = await self.refreshRelayHealth(base: u.relay)
                    guard health else { self.finishJoin(false, L10n.tr("无法连接中继或中继版本不是 v3"), completion); return }
                    transport = .init(pairBase: "\(u.relay)/r/\(u.room)/api/pair/\(V3.b64u(u.sid))", slotToken: slot,
                                      session: V3HTTP.session(for: u.relay, sse: false))
                } else {
                    transport = .init(pairBase: "\(u.hub)/api/pair/\(V3.b64u(u.sid))", slotToken: slot, session: V3HTTP.session(for: u.hub, sse: false))
                }
            case .lanHost(let base, _):
                joiner = V3Joiner(name: name, mode: "lan", inviteToken: nil)
                transport = .init(pairBase: "\(base)/api/pair", slotToken: nil, session: V3HTTP.session(for: base, sse: false))
            }
            switch await joiner.start(transport) {
            case .failure(let o): self.finishJoin(false, Self.joinMessage(o), completion)
            case .success(let (sas, wait)):
                self.joinerSAS = sas
                self.joinStatus = L10n.fmt("请在主机上输入校验码 %@", String(describing: V3.formatSAS(sas)))
                let outcome = await wait()
                guard !Task.isCancelled else { return }
                if case .granted(let g) = outcome {
                    self.adopt(grant: g)
                    self.finishJoin(true, L10n.tr("已加入同步组"), completion)
                } else {
                    self.finishJoin(false, Self.joinMessage(outcome), completion)
                }
            }
        }
    }

    private func finishJoin(_ ok: Bool, _ msg: String, _ completion: ((Bool, String) -> Void)?) {
        joinerSAS = nil
        joinStatus = ok ? nil : msg
        lastActionMessage = msg
        completion?(ok, msg)
    }

    func cancelJoin() { joinTask?.cancel(); joinTask = nil; joinerSAS = nil; joinStatus = nil }

    nonisolated static func joinMessage(_ o: V3Joiner.Outcome) -> String {
        switch o {
        case .granted: return L10n.tr("已加入同步组")
        case .denied: return L10n.tr("配对被拒绝，或校验码连续 3 次不一致")
        case .expired: return L10n.tr("配对已超时，请在主机上重新打开「添加设备」")
        case .quota: return L10n.tr("尝试次数已用完，请在电脑上重新打开添加窗口（局域网配对也可改用扫码）")
        case .notFound: return L10n.tr("配对窗口未打开或已关闭")
        case .failed(let s): return L10n.fmt("配对失败：%@", String(describing: s))
        }
    }

    /// Writes the grant to secure storage and connects (§7.4: grant relay wins).
    func adopt(grant: V3.Grant) {
        let g = V3GroupState(roomID: grant.roomID, deviceID: grant.deviceID, deviceSecret: grant.deviceSecret, groupSecret: grant.groupSecret,
                             epoch: grant.keyEpoch, rosterRev: grant.rosterRev, roster: grant.roster, ownerDeviceID: grant.ownerDeviceID,
                             relay: grant.relay, hub: grant.hub)
        replaceGroup(g)
    }

    /// Parses an incoming link: v3 invite, or a legacy one (rejected with copy).
    enum ImportCheck: Equatable { case v3(V3.PairURI), legacy, invalid }

    nonisolated static func checkPairingLink(_ raw: String) -> ImportCheck {
        if let u = V3.PairURI.parse(raw) { return .v3(u) }
        return V3.PairURI.isLegacy(raw) ? .legacy : .invalid
    }

    // MARK: Member leave / owner dissolve (§6.2, §6.6)

    func leaveSyncGroup() {
        Task { await leaveGroup() }
    }

    private func leavePayload(_ g: V3GroupState) throws -> Data {
        let wrap = try g.deviceKeys().wrap
        let proof = V3.b64u(V3.leaveProof(wrapKey: wrap, roomID: g.roomID, deviceID: g.deviceID, epoch: g.epoch))
        return Data("{\"v\":3,\"device_id\":\"\(g.deviceID)\",\"epoch\":\(g.epoch),\"proof\":\"\(proof)\"}".utf8)
    }

    func leaveGroup() async {
        guard leavingRoom == nil, let g = group else { return }
        if g.isOwner {
            wipeGroup(message: L10n.tr("已解散此组，本机组数据已删除"))
            return
        }
        leavingRoom = g.roomID
        defer { leavingRoom = nil }
        var notified = false
        if let raw = try? leavePayload(g) {
            if case .sent = await send(kind: "leave", mime: nil, raw: raw, target: g.ownerDeviceID, ttl: 60) { notified = true }
        }
        if let current = group, current.roomID == g.roomID, let ep = controlEndpoint(current) {
            if let response = try? await ep.call("POST", "devices/leave", body: Data("{}".utf8)), response.status == 200 { notified = true }
        }
        guard group?.roomID == g.roomID else { return }
        wipeGroup(message: notified ? L10n.tr("已退出同步并清除配对") : L10n.tr("未能通知 owner，请在 owner 设备上移除本设备"), wipeSecretPins: false)
    }

    // MARK: Copy helpers (§8.3)

    nonisolated static let sensitiveClipboardLifetime: TimeInterval = 60

    @discardableResult
    static func copySensitivePairing(_ text: String, pasteboard pb: NSPasteboard = AppIdentity.pasteboard,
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

    static func makeQRCode(for string: String, size: CGFloat = 180) -> NSImage? {
        guard let data = string.data(using: .utf8), let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(data, forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let ci = filter.outputImage else { return nil }
        let scale = size / max(ci.extent.width, 1)
        let rep = NSCIImageRep(ciImage: ci.transformed(by: CGAffineTransform(scaleX: scale, y: scale)))
        let img = NSImage(size: rep.size)
        img.addRepresentation(rep)
        return img
    }

    // MARK: Network helpers

    static func detectTailscaleIP() -> String? {
        localIPv4Addresses().first { ip in
            let p = ip.split(separator: ".").compactMap { Int($0) }
            return p.count == 4 && p[0] == 100 && p[1] >= 64 && p[1] <= 127
        }
    }

    static func detectLANIP() -> String? {
        localIPv4Addresses().first { V3.lanHostOK($0) && !$0.hasPrefix("100.") && !$0.hasPrefix("169.254.") }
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

    // MARK: Test hooks

    /// Tests: override the LAN URL advertised in grants / lan_hint (loopback).
    func testSetLanListenURL(_ url: String) { lanListenURL = url }
    var testHubPort: UInt16 { hub?.port ?? 0 }
    /// Tests: forget the cached `/api/health` limits (simulates an expired cache, §4.7).
    func testClearRelayLimits() { relayLimits = nil }
}
