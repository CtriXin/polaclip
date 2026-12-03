import Combine
import Foundation

/// The iOS Protocol v3 member engine (PROTOCOL_V3 §4–§11): one group, joined
/// via §7 pairing, synced over the relay (`/r/{room}`) or the owner's LAN hub,
/// with the §9 LAN fast path to desktop inboxes. Foundation + Combine only —
/// `PolaClipSyncClient` adds UIKit (pasteboard, feed); `ios/tests` drives this
/// exact class against the real Go relay (Gate 2).
@MainActor
final class V3SyncEngine: ObservableObject {
    enum ConnState: Equatable { case idle, connecting, connected, error(String) }
    enum SyncRoute: String, Equatable, Sendable { case relay, lanHub, lanDirect }
    enum SendResult: Equatable { case sent(SyncRoute), quota(String), tooLarge(String), stale, notPaired, failed }
    enum JoinTarget: Equatable { case uri(V3.PairURI), lanHost(base: String, name: String) }

    struct RelayLimits: Equatable, Sendable {
        var profile = "private"
        var maxText = V3.maxRawBytes
        var maxImage = V3.maxRawBytes
        var maxDevices = 0
        var fetchedAt = Date.distantPast
    }

    /// An online peer, named only from the owner-issued roster (S4).
    struct Peer: Equatable, Identifiable, Sendable {
        let deviceID: String
        let name: String
        let platform: String
        let role: String
        var lanURL: String?
        var id: String { deviceID }
    }

    struct Sender: Equatable, Sendable {
        let deviceID: String; let name: String; let platform: String
        var instanceID = ""
        var targetDeviceID = ""
    }

    // MARK: Published state

    @Published private(set) var group: V3GroupState?
    @Published private(set) var state: ConnState = .idle
    @Published private(set) var peers: [Peer] = []
    @Published private(set) var relayReportedLeft: Set<String> = []
    @Published private(set) var isLeaving = false
    @Published private(set) var relayLimits: RelayLimits?
    /// §11.1 「跨网络暂不可用」: relay unreachable, LAN only.
    @Published private(set) var crossNetworkUnavailable = false
    @Published private(set) var joinerSAS: String?
    @Published private(set) var joinStatus: String?
    @Published private(set) var joinActive = false
    @Published private(set) var lastRoute: SyncRoute = .relay
    @Published var lastActionMessage: String?
    @Published private(set) var clockSkewNotice: String?
    /// Sync stopped for good (kicked / left / credentials invalid / upgraded).
    @Published private(set) var stopReason: String?

    // MARK: Callbacks (receive §4.6)

    var onText: ((String, Sender) -> Void)?
    var onImage: ((Data, String, Sender) -> Void)?
    /// OTP code / ephemeral text, with the outer `ttl_seconds`.
    var onEphemeral: ((String, TimeInterval, Bool, Sender) -> Void)?
    var onControl: ((String, Data, Sender) -> Void)?

    var onOutboundSyncResumed: (() -> Void)?

    nonisolated static let outboundSyncEnabledKey = "outboundSyncEnabled"

    var outboundSyncEnabled: Bool {
        get { defaults.object(forKey: Self.outboundSyncEnabledKey) == nil || defaults.bool(forKey: Self.outboundSyncEnabledKey) }
        set {
            let wasEnabled = outboundSyncEnabled
            guard wasEnabled != newValue else { return }
            defaults.set(newValue, forKey: Self.outboundSyncEnabledKey)
            objectWillChange.send()
            if newValue { onOutboundSyncResumed?() }
        }
    }

    func sendControl(kind: String, raw: Data, target: String? = nil,
                     allowed: @MainActor () -> Bool = { true }) async -> SendResult {
        await send(kind: kind, mime: nil, raw: raw, target: target, ttl: 60, control: true) {
            (kind != "pin" || self.outboundSyncEnabled) && allowed()
        }
    }

    private var controlBackoffUntil = Date.distantPast

    // MARK: Internals

    let clock = V3ClockBox()
    let instanceID = V3.b64u(V3.random(8))
    private var seq: UInt64 = 0
    private var replay = V3ReplayGuard()
    private var dedup = V3ContentDedup()
    private let store: V3CredentialStore
    private let defaults: UserDefaults
    private let platform: String
    var deviceName: String
    private var streamTask: Task<Void, Never>?
    private var joinTask: Task<Void, Never>?
    private var networkRestartTask: Task<Void, Never>?
    private var generation = 0
    private var lastStreamID: String?
    private var catchUpCursor: (boot: String, seq: Int64)?
    private var lastStreamActivityAt: Date = .distantPast
    private var reconnectImmediately = false
    private var authFailures = 0
    private var rawDevices: [(id: String, online: Bool, hint: String)] = []
    private var probeCache: [String: (url: String, ok: Bool, until: Date)] = [:]
    private var freshnessFailures: [String: [Date]] = [:]
    private var clockSkewSenderID: String?
    private var lastQuotaNotice: [String: Date] = [:]
    private var lastSentSHA: String?
    private var lastSentAt: Date = .distantPast
    private static let lastSentDebounceSeconds: TimeInterval = 10
    /// LAN fast path switch (tests turn it off to isolate the relay path).
    var lanDirectEnabled = true

    init(store: V3CredentialStore, defaults: UserDefaults, deviceName: String, platform: String = "ios",
         legacyKeychainWipe: () -> Bool = { false }) {
        self.store = store
        self.defaults = defaults
        self.deviceName = deviceName
        self.platform = platform
        if V3Migration.wipeLegacy(defaults: defaults, legacyKeychainWipe: legacyKeychainWipe) {
            store.wipe()
            PolaClipSharedStore.wipe(defaults: defaults)
            stopReason = V3Migration.notice
        }
        group = store.load()
    }

    var isPaired: Bool { group != nil }
    var isConnected: Bool { state == .connected }

    // MARK: Lifecycle

    func start() {
        guard let g = group else { return }
        networkRestartTask?.cancel()
        networkRestartTask = nil
        generation += 1
        let gen = generation
        streamTask?.cancel()
        if g.relay.isEmpty && g.hub.isEmpty { state = .error(RelayConfig.missingRelayNotice); return }
        state = .connecting
        streamTask = Task { [weak self] in await self?.runStream(gen) }
    }

    func stop() {
        networkRestartTask?.cancel()
        networkRestartTask = nil
        generation += 1
        streamTask?.cancel()
        streamTask = nil
        catchUpCursor = nil
        freshnessFailures.removeAll()
        clockSkewSenderID = nil
        clockSkewNotice = nil
        if state != .idle { state = .idle }
    }

    /// Cancels a potentially hanging event stream and opens a fresh one with
    /// the low initial backoff used for mobile network transitions.
    func reconnectNow(clearCrossNetworkFlag: Bool = true) {
        guard group != nil, stopReason == nil else { return }
        probeCache.removeAll()
        networkRestartTask?.cancel()
        networkRestartTask = nil
        if clearCrossNetworkFlag { crossNetworkUnavailable = false }
        streamTask?.cancel()
        catchUpCursor = nil
        generation += 1
        let gen = generation
        state = .connecting
        streamTask = Task { [weak self] in await self?.runStream(gen) }
    }

    /// §6.4 / §12: delete every key, roster and relay/hub config.
    func wipe(reason: String) {
        stop()
        store.wipe()
        PolaClipSharedStore.wipe(defaults: defaults)
        group = nil
        peers = []
        rawDevices = []
        relayReportedLeft = []
        replay = V3ReplayGuard()
        dedup = V3ContentDedup()
        lastSentSHA = nil
        lastStreamID = nil
        catchUpCursor = nil
        freshnessFailures.removeAll()
        clockSkewSenderID = nil
        clockSkewNotice = nil
        relayLimits = nil
        controlBackoffUntil = .distantPast
        stopReason = reason
        lastActionMessage = reason
    }

    // MARK: Endpoints

    private func relayEndpoint(_ g: V3GroupState) -> V3Endpoint? {
        guard !g.relay.isEmpty, let dk = try? g.deviceKeys() else { return nil }
        return V3Endpoint(base: g.relay, prefix: "/r/\(g.roomID)", deviceID: g.deviceID, devKey: dk.relayAuth, clock: clock)
    }

    private func hubEndpoint(_ g: V3GroupState) -> V3Endpoint? {
        guard !g.hub.isEmpty, let dk = try? g.deviceKeys() else { return nil }
        return V3Endpoint(base: g.hub, prefix: "", deviceID: g.deviceID, devKey: dk.lanAuth, clock: clock)
    }

    /// Relay when configured and open, else the owner LAN hub.
    private func controlEndpoint(_ g: V3GroupState) -> V3Endpoint? {
        (!g.relay.isEmpty && !g.relayClosed) ? relayEndpoint(g) : hubEndpoint(g)
    }

    // MARK: Health / limits (§4.7, §10.5, §15.3)

    nonisolated static let protocolMismatch = "中继版本过旧（需要 Protocol v3），请升级 polaclip-relay"

    /// `GET /api/health`; rejects anything but `protocol: 3`.
    @discardableResult
    func refreshRelayHealth(base: String) async -> Bool {
        do {
            let o = try await V3Endpoint.health(base: base, clock: clock)
            guard V3.int(o["protocol"]) == 3 else {
                state = .error(Self.protocolMismatch)
                lastActionMessage = Self.protocolMismatch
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

    /// §4.7: make sure `limits` are cached (≤ 1 h) before a send from a context
    /// that never opened the stream (share extension, App Intents).
    func ensureRelayLimits() async {
        guard let g = group, !g.relay.isEmpty, !g.relayClosed else { return }
        if let l = relayLimits, Date().timeIntervalSince(l.fetchedAt) <= 3600 { return }
        await refreshRelayHealth(base: g.relay)
    }

    // MARK: Event stream (§5.4, §10.4)

    private func runStream(_ gen: Int) async {
        var backoff: Double = 1.5
        while !Task.isCancelled, generation == gen, let g = group {
            let useRelay = !g.relay.isEmpty && !g.relayClosed
            guard let ep = useRelay ? relayEndpoint(g) : hubEndpoint(g) else {
                state = .error(RelayConfig.missingRelayNotice)
                return
            }
            if useRelay, relayLimits == nil || Date().timeIntervalSince(relayLimits!.fetchedAt) > 3600 {
                let ok = await refreshRelayHealth(base: g.relay)
                if !ok, !crossNetworkUnavailable { return }   // protocol mismatch: stop
            } else if !useRelay {
                // Owner hub: same protocol gate (§15.3).
                if let o = try? await V3Endpoint.health(base: g.hub, clock: clock), V3.int(o["protocol"]) != 3 {
                    state = .error(Self.protocolMismatch)
                    return
                }
            }
            if Task.isCancelled || generation != gen { return }
            let since = lastStreamID ?? "0:0"
            let query = "since=" + (since.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-_"))) ?? since)
            // Phones never run an inbox (§1.3), so no X-Pola-Lan-Hint is reported.
            guard var req = ep.makeRequest("GET", "events", query: query, timeout: 45) else { return }
            req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
            do {
                let (bytes, resp) = try await V3HTTP.session(for: ep.base, sse: true).bytes(for: req)
                let http = resp as? HTTPURLResponse
                let code = http?.statusCode ?? 0
                if code != 200 {
                    var body = Data()
                    for try await b in bytes { if body.count == 4096 { break }; body.append(b) }
                    let err = V3.parseObject(body)?["error"] as? String
                    if code == 403 && err == "revoked" { wipe(reason: Self.kickedMessage); return }
                    if code == 401 {
                        if err == "stale_ts", let st = http?.value(forHTTPHeaderField: "X-Pola-Server-Ts").flatMap({ Int64($0) }) {
                            clock.update(serverTs: st, sent: Date(), received: Date())
                            authFailures += 1
                            if authFailures <= 1 { continue }   // §5.3: retry once after correcting
                            clockSkewSenderID = nil
                            clockSkewNotice = "本机时间与同步服务器相差约 \(max(1, abs(clock.offset) / 60)) 分钟，同步已暂停；请开启自动对时"
                        } else {
                            authFailures += 1
                        }
                        state = .error(Self.badCredentials)
                        if authFailures >= 5 { stopReason = Self.badCredentials; lastActionMessage = Self.badCredentials; return }
                        try? await Task.sleep(nanoseconds: UInt64(min(30 * pow(2, Double(authFailures - 1)), 1800) * 1e9))
                        continue
                    }
                    if useRelay { crossNetworkUnavailable = true }
                    state = .error("HTTP \(code)")
                    try? await Task.sleep(nanoseconds: UInt64(backoff * 1e9))
                    backoff = min(backoff * 2, 30)
                    continue
                }
                authFailures = 0
                lastStreamActivityAt = Date()
                backoff = 1.5
                if useRelay { crossNetworkUnavailable = false }
                try await V3HTTP.readEvents(bytes) { [weak self] ev in
                    guard let self, self.generation == gen else { return false }
                    return await self.handleStreamEvent(ev, endpoint: ep, viaRelay: useRelay)
                }
                if generation == gen { state = .connecting }
                if reconnectImmediately { reconnectImmediately = false; continue }
            } catch {
                if Task.isCancelled || generation != gen { return }
                // §11.1: relay unreachable → LAN only + 「跨网络暂不可用」, credentials kept.
                if useRelay { crossNetworkUnavailable = true }
                state = .connecting
            }
            if Task.isCancelled || generation != gen { return }
            try? await Task.sleep(nanoseconds: UInt64(backoff * 1e9))
            backoff = min(backoff * 2, 30)
        }
    }

    nonisolated static let kickedMessage = "已被移出该组，需要重新配对"
    nonisolated static let badCredentials = "凭据无效"

    /// Returns false to end this stream.
    private func handleStreamEvent(_ ev: V3SSEEvent, endpoint ep: V3Endpoint, viaRelay: Bool) async -> Bool {
        lastStreamActivityAt = Date()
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
            updateDevices(o?["devices"], left: viaRelay ? o?["left"] : nil)
            let e2 = V3.int(o?["epoch"]) ?? Int64(g.epoch), rev = V3.int(o?["roster_rev"]) ?? Int64(g.rosterRev)
            // §4.6-2: offline catch-up — mailbox before any clip / history.
            if e2 > Int64(g.epoch) || rev > Int64(g.rosterRev) {
                let before = g.epoch
                await fetchMailbox(ep)
                if group?.epoch != before { reconnectImmediately = true; return false }
                guard let updated = group, Int64(updated.epoch) >= e2, Int64(updated.rosterRev) >= rev else { return false }
            }
            state = .connected
        case "clip":
            let clipID = o?["id"] as? String
            if let id = clipID { lastStreamID = id }
            let isCatchUp = consumeCatchUpCheck(streamID: clipID)
            await receiveAsync(ev.data, via: viaRelay ? .relay : .lanHub, isCatchUp: isCatchUp)
        case "devices":
            updateDevices(o?["devices"], left: viaRelay ? o?["left"] : nil)
        case "mailbox":
            let before = g.epoch
            await fetchMailbox(ep)
            if group?.epoch != before { reconnectImmediately = true; return false }
        case "revoked":
            let reason = o?["reason"] as? String
            if reason == "closed" {
                var closed = g
                closed.relayClosed = true
                guard store.save(closed) else { return false }
                group = closed
                lastActionMessage = "中继已关闭此组，跨网络同步不可用"
                crossNetworkUnavailable = true
                if !g.hub.isEmpty { reconnectImmediately = true }
                return false
            }
            if reason == "left" || reason == "kicked" {
                wipe(reason: reason == "left" ? Self.leftMessage : Self.kickedMessage)
            } else {
                stopReason = Self.badCredentials
                lastActionMessage = Self.badCredentials
            }
            return false
        default: break
        }
        return true
    }

    func updateDevices(_ raw: Any?, left: Any?) {
        if let id = left as? String, id != group?.ownerDeviceID,
           group?.roster.contains(where: { $0.deviceID == id }) == true {
            relayReportedLeft.insert(id)
        }
        guard let arr = raw as? [Any] else { return }
        rawDevices = arr.compactMap {
            guard let d = $0 as? V3.JSONObject, let id = d["device_id"] as? String, V3.isHex32(id) else { return nil }
            return (id, V3.bool(d["online"]) ?? false, d["lan_hint"] as? String ?? "")
        }
        rebuildPeers()
    }

    /// Names come only from the owner-issued roster; relay `role` is untrusted (§6.5).
    private func rebuildPeers() {
        guard let g = group, let k = try? g.groupKeys() else { peers = []; return }
        relayReportedLeft.formIntersection(g.roster.map(\.deviceID))
        var online: [String: String] = [:]
        for d in rawDevices where d.online { online[d.id] = d.hint }
        if rawDevices.isEmpty, !g.hub.isEmpty, state == .connected { online[g.ownerDeviceID] = "" }
        peers = g.roster.compactMap { r in
            guard r.deviceID != g.deviceID, let hint = online[r.deviceID] else { return nil }
            var url: String?
            if !hint.isEmpty, let u = try? V3.openLanHint(contentKey: k.content, roomID: g.roomID, epoch: g.epoch, deviceID: r.deviceID, hint: hint) {
                url = V3.sanitizeLanURL(u)   // §9.2 address rules, client-side
            }
            if r.deviceID == g.ownerDeviceID, url == nil, !g.hub.isEmpty { url = g.hub }
            return Peer(deviceID: r.deviceID, name: r.name, platform: r.platform, role: r.role, lanURL: url)
        }
    }

    // MARK: Mailbox (§6.5)

    func fetchMailbox(_ ep: V3Endpoint? = nil) async {
        guard let g = group, let ep = ep ?? controlEndpoint(g), let wrap = try? g.deviceKeys().wrap else { return }
        do {
            let r = try await ep.call("GET", "mailbox")
            if r.status == 410 {
                lastActionMessage = "离线过久，需要重新配对"
                state = .error("离线过久，需要重新配对")
                return
            }
            if r.status == 403 && r.error == "revoked" { wipe(reason: Self.kickedMessage); return }
            guard r.status == 200, let arr = r.json?["messages"] as? [Any] else { return }
            applyMailbox(arr.compactMap(V3.MailboxMsg.from), wrapKey: wrap)
        } catch {
            crossNetworkUnavailable = !(group?.relay.isEmpty ?? true)
        }
    }

    /// Applies the newest rekey, then a newer roster for the resulting epoch.
    func applyMailbox(_ msgs: [V3.MailboxMsg], wrapKey: Data) {
        guard var g = group else { return }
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
        }
        if let rs = opened.filter({ $0.kind == "roster" && $0.keyEpoch == g.epoch && $0.rosterRev > g.rosterRev })
            .max(by: { $0.rosterRev < $1.rosterRev }) {
            g.rosterRev = rs.rosterRev
            g.roster = rs.roster
        }
        if g != group {
            // Commit durable credentials first. A failed Keychain write must not
            // expose a new epoch/roster in memory and then reconnect with state
            // that cannot be recovered after restart.
            guard store.save(g) else { return }
            group = g
            probeCache.removeAll()
            rebuildPeers()
        }
    }

    // MARK: Receive (§4.6)

    nonisolated static func parseStreamID(_ id: String?) -> (boot: String, seq: Int64)? {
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
        if e.keyEpoch > g.epoch { await fetchMailbox() }   // §4.6-2: newer epoch → mailbox first
        receive(body, via: via, isCatchUp: isCatchUp)
    }

    func receive(_ body: Data, via: SyncRoute, isCatchUp: Bool = false) {
        guard let g = group, let keys = try? g.groupKeys(), let e = V3.parseEnvelope(body), e.roomID == g.roomID else { return }
        guard e.keyEpoch == g.epoch else { return }                                    // only the current epoch (S3)
        guard e.senderDeviceID != g.deviceID else { return }                           // §4.6-6
        guard let r = g.roster.first(where: { $0.deviceID == e.senderDeviceID }) else { return }   // §4.6-3
        guard e.targetDeviceID.isEmpty || e.targetDeviceID == g.deviceID else { return }
        guard let inner = try? e.open(contentKey: keys.content),
              let (h, raw) = try? V3.parseInner(inner, metaKind: e.metaKind, ephemeral: e.ephemeral) else { return }
        let skew = V3.timestampSkew(e.ts, now: clock.now())
        let isPastHistoryCatchUp = isCatchUp && !e.ephemeral && (h.kind == "text" || h.kind == "image")
        if skew > 300 {                                                                // §4.6-5, after authentication
            noteFreshnessFailure(sender: r.name, id: e.senderDeviceID, skew: skew)
            return
        }
        if skew < -300 {
            if isPastHistoryCatchUp {
                // Offline SSE catch-up replays past history (>5 min old while app was backgrounded).
                // Accept up to 24h old (guarded by AES-GCM + replay seq + dedup) and skip older
                // history silently without falsely blaming sender clock skew.
                if skew < -86_400 { return }
            } else {
                noteFreshnessFailure(sender: r.name, id: e.senderDeviceID, skew: skew)
                return
            }
        } else {
            clearFreshnessFailure(for: e.senderDeviceID)
        }
        guard replay.accept(sender: e.senderDeviceID, instance: e.instanceID, seq: e.seq) else { return }   // §4.6-4
        // The iOS engine is a member and does not hold owner credentials (§6.6).
        guard h.kind != "leave" else { return }
        let sender = Sender(deviceID: e.senderDeviceID, name: r.name, platform: r.platform)
        if !["otp", "text", "image"].contains(h.kind) {
            guard e.ephemeral else { return }
            onControl?(h.kind, raw, Sender(deviceID: r.deviceID, name: r.name, platform: r.platform,
                                          instanceID: e.instanceID, targetDeviceID: e.targetDeviceID))
            return
        }
        guard !dedup.seen(kind: h.kind, sha256: h.sha256) else { return }              // §4.4
        lastRoute = via
        switch h.kind {
        case "otp":
            if let code = String(data: raw, encoding: .utf8) { onEphemeral?(code, TimeInterval(max(1, e.ttlSeconds)), true, sender) }
        case "text":
            guard let text = String(data: raw, encoding: .utf8), !text.isEmpty else { return }
            if e.ephemeral { onEphemeral?(text, TimeInterval(max(1, e.ttlSeconds)), false, sender) } else { onText?(text, sender) }
        case "image":
            if !raw.isEmpty { onImage?(raw, h.mime ?? "image/png", sender) }
        default: break
        }
    }

    private func noteFreshnessFailure(sender name: String, id: String, skew: Int64) {
        let now = Date()
        var list = (freshnessFailures[id] ?? []).filter { now.timeIntervalSince($0) < 600 }
        list.append(now)
        freshnessFailures[id] = list
        if list.count >= 2 {
            clockSkewSenderID = id
            clockSkewNotice = "“\(name)”的时间与本机相差约 \(max(1, skew.magnitude / 60)) 分钟，部分内容未同步；请开启两台设备的自动对时"
        }
    }

    private func clearFreshnessFailure(for id: String) {
        freshnessFailures.removeValue(forKey: id)
        if clockSkewNotice != nil && clockSkewSenderID == id {
            clockSkewNotice = nil
            clockSkewSenderID = nil
        }
    }

    // MARK: Send (§4, §4.7, §9.4)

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
                            ttlSeconds: ephemeral ? min(V3.maxTTLSeconds, ttl > 0 ? ttl : 60) : 0, targetDeviceID: target ?? "")
        var inner = try V3.buildInner(kind: kind, mime: mime, raw: raw)
        if kind != "image" {   // §4.3 bucket padding, capped under the relay text limit (§4.7)
            let cap = g.relay.isEmpty ? nil : relayLimits?.maxText
            inner = try V3.buildInner(kind: kind, mime: mime, raw: raw, padTo: V3.paddedLength(for: inner.count, relayTextCap: cap))
        }
        try e.seal(contentKey: k.content, nonce: V3.random(12), inner: inner)
        return e
    }

    /// The §11.1 「请在同一 Wi-Fi 下发送或自建中继」 guidance.
    nonisolated static let lanAdvice = "请在同一 Wi-Fi 下发送或自建中继"

    /// One clip to every device (or one target): LAN-direct first, then the
    /// relay / owner hub. Never retried on `429 quota` (§11).
    func send(kind: String, mime: String?, raw: Data, target: String?, ttl: Int = 0, lanOnly: Bool = false, control: Bool = false,
              allowed: @MainActor () -> Bool = { true }) async -> SendResult {
        guard allowed() else { return .failed }
        guard let g = group else { return .notPaired }
        let label = kind == "image" ? "图片" : "文本"
        guard raw.count <= V3.maxRawBytes else {
            lastActionMessage = "\(label) \(Self.formatSize(raw.count))，超过同步上限 12 MB，未发送到其他设备"
            return .tooLarge("max_raw")
        }
        let sha = V3.b64u(V3.sha256(raw))
        let nowDate = Date()
        if !control, target == nil, sha == lastSentSHA, nowDate.timeIntervalSince(lastSentAt) <= Self.lastSentDebounceSeconds {
            return .sent(lastRoute)
        }   // §4.4 SHOULD (short debounce; allow intentional re-copy after 10 s)
        let relayAllowed = !lanOnly && !g.relay.isEmpty && !g.relayClosed && (!control || Date() >= controlBackoffUntil)
        if relayAllowed, let l = relayLimits {
            let cap = kind == "image" ? l.maxImage : l.maxText
            if raw.count > cap {   // §4.7 pre-check: before encryption, no request, no truncation, no retry
                let lan = lanCandidates(target: target).isEmpty ? "" : "（同一 Wi-Fi 下可发送更大的图片：可选「仅发送给同一 Wi-Fi 的设备」）"
                if !control { notifyQuota("precheck_" + kind,
                            "\(label) \(Self.formatSize(raw.count))，超过中继上限 \(Self.formatSize(cap))，未发送到其他设备。\(Self.lanAdvice)\(lan)") }
                return .tooLarge(kind)
            }
        }
        guard let env = try? makeEnvelope(kind: kind, mime: mime, raw: raw, target: target, ttl: ttl) else { return .failed }
        if !control, target == nil {
            lastSentSHA = sha
            lastSentAt = nowDate
        }
        let body = env.marshal()
        // 1) LAN direct to desktop inboxes (grp), §9.3–§9.4
        let direct = await probedPeers(target: target)
        guard allowed(), !control || (group?.roomID == g.roomID && group?.epoch == g.epoch) else { return .stale }
        var lanOK = 0
        if !direct.isEmpty {
            lanOK = await withTaskGroup(of: Bool.self) { grp in
                for p in direct { grp.addTask { await Self.postDirect(body: body, endpoint: p) } }
                var n = 0
                for await ok in grp where ok { n += 1 }
                return n
            }
        }
        guard !control || (group?.roomID == g.roomID && group?.epoch == g.epoch) else { return .stale }
        if target != nil && lanOK > 0 { if !control { lastRoute = .lanDirect }; return .sent(.lanDirect) }
        // 2) relay (broadcasts always: off-LAN devices + history), else owner hub
        guard allowed() else { return .failed }
        if relayAllowed, let ep = relayEndpoint(g) {
            var r = await postClip(env, ep, control: control)
            if r == .stale {   // §11 409: mailbox, re-encrypt with the new epoch, resend once
                await fetchMailbox(ep)
                if control { return .stale }
                if let g2 = group, g2.epoch != env.keyEpoch, let ep2 = relayEndpoint(g2),
                   let env2 = try? makeEnvelope(kind: kind, mime: mime, raw: raw, target: target, ttl: ttl) {
                    r = await postClip(env2, ep2)
                }
            }
            if case .sent(.relay) = r { crossNetworkUnavailable = false }
            if control { return r }
            switch r {
            case .sent(let route):
                lastRoute = lanOK > 0 ? .lanDirect : route
                return .sent(lastRoute)
            case .quota(let limit):
                return lanOK > 0 ? .sent(.lanDirect) : .quota(limit)
            case .notPaired:
                return .notPaired
            default:
                crossNetworkUnavailable = true
            }
        }
        if allowed(), !g.hub.isEmpty, group != nil, let ep = hubEndpoint(g), !(target != nil && lanOK > 0) {
            if case .sent = await postClip(env, ep, control: control) {
                if control { return .sent(lanOK > 0 ? .lanDirect : .lanHub) }
                lastRoute = lanOK > 0 ? .lanDirect : .lanHub; return .sent(lastRoute)
            }
        }
        if lanOK > 0 { lastRoute = .lanDirect; return .sent(.lanDirect) }
        if relayAllowed && crossNetworkUnavailable { lastActionMessage = RelayConfig.crossNetworkUnavailableNotice }
        return .failed
    }

    private func postClip(_ env: V3.Envelope, _ ep: V3Endpoint, control: Bool = false) async -> SendResult {
        do {
            let r = try await ep.call("POST", "clip", body: env.marshal(), timeout: 60)
            switch r.status {
            case 200: return .sent(ep.prefix.isEmpty ? .lanHub : .relay)
            case 429 where control:
                let delay = max(120, r.headers["retry-after"].flatMap(Int.init) ?? 0)
                if !ep.prefix.isEmpty { controlBackoffUntil = Date().addingTimeInterval(Double(delay)) }
                return .quota(String(delay))
            case 429 where r.isQuota:
                let limit = r.quotaLimit ?? "unknown"
                notifyQuota(limit, Self.quotaMessage(limit, limits: relayLimits))
                if let g = group, !g.relay.isEmpty { Task { await self.refreshRelayHealth(base: g.relay) } }
                return .quota(limit)
            case 409 where r.error == "stale_epoch":
                return .stale
            case 403 where r.error == "revoked":
                wipe(reason: Self.kickedMessage)
                return .notPaired
            default:
                return .failed
            }
        } catch {
            return .failed
        }
    }

    /// §11.1 user copy per `limit` (four platforms identical).
    nonisolated static func quotaMessage(_ limit: String, limits: RelayLimits?) -> String {
        switch limit {
        case "max_image_bytes": return "图片超过中继大小上限，请在同一 Wi-Fi 下发送或自建中继"
        case "max_text_bytes": return "文本超过中继大小上限，请在同一 Wi-Fi 下发送或自建中继"
        case "max_devices_per_room": return "该中继每个组最多 \(limits?.maxDevices ?? 0) 台设备，无法再添加"
        case "max_clips_per_min": return "发送过于频繁，已暂停同步，请稍后再试"
        case "max_bytes_per_day": return "今天的中继流量已用完，请在同一 Wi-Fi 下发送或自建中继；明天自动恢复"
        case "rooms_per_ip_hour": return "此网络创建组过于频繁，请稍后再试"
        default: return "中继拒绝了本次发送（超出使用限制）"
        }
    }

    /// Same `limit` at most once per 60 s (§11.1).
    private func notifyQuota(_ key: String, _ message: String) {
        let now = Date()
        if let last = lastQuotaNotice[key], now.timeIntervalSince(last) < 60 { return }
        lastQuotaNotice[key] = now
        lastActionMessage = message
    }

    // MARK: LAN probing (§9.3)

    private func lanCandidates(target: String?) -> [Peer] {
        peers.filter { $0.lanURL != nil && (target == nil || $0.deviceID == target) }
    }

    /// Clears the probe cache and quickly replaces the current stream after a
    /// satisfied network-path transition.
    func networkChanged(pathSatisfied: Bool = true) {
        probeCache.removeAll()
        guard pathSatisfied, group != nil, stopReason == nil, streamTask != nil else { return }
        networkRestartTask?.cancel()
        networkRestartTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            self?.reconnectNow(clearCrossNetworkFlag: true)
        }
    }

    /// Revalidates the stream when the app returns to the foreground.
    func foregrounded() {
        guard group != nil, stopReason == nil else { return }
        probeCache.removeAll()
        let stale = Date().timeIntervalSince(lastStreamActivityAt) > 15
        if streamTask == nil || state != .connected || crossNetworkUnavailable || stale {
            reconnectNow(clearCrossNetworkFlag: true)
        }
    }

    private func probedPeers(target: String?) async -> [V3Endpoint] {
        guard lanDirectEnabled, let g = group, let k = try? g.groupKeys() else { return [] }
        var out: [V3Endpoint] = []
        for d in lanCandidates(target: target) {
            guard let url = d.lanURL, url != g.hub else { continue }   // the owner hub is not an inbox
            let ep = V3Endpoint(base: url, prefix: "", deviceID: g.deviceID, devKey: k.groupMac, grp: true, clock: clock)
            if let c = probeCache[d.deviceID], c.url == url, c.until > Date() {
                if c.ok { out.append(ep) }
                continue
            }
            let ok = await Self.hello(url: url, groupMac: k.groupMac, roomID: g.roomID, peerID: d.deviceID)
            probeCache[d.deviceID] = (url, ok, Date().addingTimeInterval(ok ? 30 : 60))
            if ok { out.append(ep) }
        }
        return out
    }

    /// `GET {lan_url}/api/lan/hello?n=` within 250 ms; verifies the X10 proof,
    /// otherwise "this IP is not our device" (audit L1).
    nonisolated static func hello(url: String, groupMac: Data, roomID: String, peerID: String) async -> Bool {
        let n = V3.b64u(V3.random(16))
        guard let u = URL(string: url + "/api/lan/hello?n=" + n) else { return false }
        var r = URLRequest(url: u)
        r.timeoutInterval = 0.25
        guard let (d, resp) = try? await V3HTTP.probe.data(for: r), (resp as? HTTPURLResponse)?.statusCode == 200,
              let proof = V3.parseObject(d)?["proof"] as? String else { return false }
        return V3.equal(Data(proof.utf8), Data(V3.lanHelloProof(groupMac: groupMac, roomID: roomID, deviceID: peerID, n: n).utf8))
    }

    nonisolated static func postDirect(body: Data, endpoint: V3Endpoint) async -> Bool {
        guard let r = try? await endpoint.call("POST", "clip", body: body, timeout: 5) else { return false }
        return r.status == 200
    }

    // MARK: Join (§7.3, §8.2) — the caller MUST have shown the confirmation first.

    func join(_ target: JoinTarget, completion: ((Bool, String) -> Void)? = nil) {
        joinTask?.cancel()
        joinerSAS = nil
        joinStatus = "正在连接…"
        joinActive = true
        let name = deviceName
        let platform = self.platform
        joinTask = Task { [weak self] in
            guard let self else { return }
            let joiner: V3Joiner
            let transport: V3Joiner.Transport
            switch target {
            case .uri(let u):
                if u.exp < Int64(Date().timeIntervalSince1970) - 5 { self.finishJoin(false, Self.expiredInvite, completion); return }
                joiner = V3Joiner(name: name, platform: platform, mode: "invite", inviteToken: u.inviteToken)
                let slot = V3.slotToken(inviteToken: u.inviteToken)
                let base = u.via == .relay ? u.relay : u.hub
                guard await self.checkProtocol(base: base, relay: u.via == .relay) else { return self.finishJoin(false, self.lastActionMessage ?? Self.protocolMismatch, completion) }
                let pairBase = u.via == .relay ? "\(u.relay)/r/\(u.room)/api/pair/\(V3.b64u(u.sid))" : "\(u.hub)/api/pair/\(V3.b64u(u.sid))"
                transport = .init(pairBase: pairBase, slotToken: slot, session: V3HTTP.session(for: base, sse: false))
            case .lanHost(let base, _):
                guard await self.checkProtocol(base: base, relay: false) else { return self.finishJoin(false, self.lastActionMessage ?? Self.protocolMismatch, completion) }
                joiner = V3Joiner(name: name, platform: platform, mode: "lan", inviteToken: nil)
                transport = .init(pairBase: "\(base)/api/pair", slotToken: nil, session: V3HTTP.session(for: base, sse: false))
            }
            switch await joiner.start(transport) {
            case .failure(let o): self.finishJoin(false, Self.joinMessage(o, lan: { if case .lanHost = target { return true }; return false }()), completion)
            case .success(let (sas, wait)):
                self.joinerSAS = sas
                self.joinStatus = "请在电脑上输入校验码"
                let outcome = await wait()
                guard !Task.isCancelled else { return }
                if case .granted(let g) = outcome {
                    if self.adopt(grant: g) {
                        self.finishJoin(true, "已加入同步组（端到端加密）", completion)
                    } else {
                        self.finishJoin(false, "无法写入 Keychain，配对未完成", completion)
                    }
                } else {
                    self.finishJoin(false, Self.joinMessage(outcome, lan: false), completion)
                }
            }
        }
    }

    nonisolated static let expiredInvite = "配对码已过期，请在电脑上重新打开「添加设备」"

    private func checkProtocol(base: String, relay: Bool) async -> Bool {
        if relay {
            if await refreshRelayHealth(base: base) { return true }
            if crossNetworkUnavailable { lastActionMessage = "无法连接中继" }
            return false
        }
        guard let o = try? await V3Endpoint.health(base: base, clock: clock, timeout: 4) else { return fail("无法连接该主机") }
        return V3.int(o["protocol"]) == 3 ? true : fail(Self.protocolMismatch)
    }

    private func fail(_ msg: String) -> Bool { lastActionMessage = msg; return false }

    private func finishJoin(_ ok: Bool, _ msg: String, _ completion: ((Bool, String) -> Void)?) {
        joinerSAS = nil
        joinStatus = ok ? nil : msg
        joinActive = false
        lastActionMessage = msg
        completion?(ok, msg)
    }

    func cancelJoin() {
        joinTask?.cancel()
        joinTask = nil
        joinerSAS = nil
        joinStatus = nil
        joinActive = false
    }

    nonisolated static func joinMessage(_ o: V3Joiner.Outcome, lan: Bool) -> String {
        switch o {
        case .granted: return "已加入同步组"
        case .denied: return "配对被拒绝，或校验码连续 3 次不一致"
        case .expired: return "配对已超时，请在电脑上重新打开「添加设备」"
        case .quota:
            return lan ? "局域网配对尝试次数已用完，请改用扫码，或重新打开添加窗口" : "尝试次数已用完，请在电脑上重新打开添加窗口"
        case .notFound: return "配对窗口未打开或已关闭"
        case .failed(let s): return "配对失败：\(s)"
        }
    }

    /// Writes the grant to secure storage (replacing any previous group's keys) and connects.
    @discardableResult
    func adopt(grant: V3.Grant) -> Bool {
        let g = V3GroupState(grant: grant)
        guard store.save(g) else { return false }
        stop()
        PolaClipSharedStore.wipe(defaults: defaults)
        group = g
        relayReportedLeft = []
        replay = V3ReplayGuard()
        dedup = V3ContentDedup()
        lastSentSHA = nil
        lastStreamID = nil
        relayLimits = nil
        stopReason = nil
        authFailures = 0
        rebuildPeers()
        start()
        return true
    }

    // MARK: Leave (§6.6)

    nonisolated static let leftMessage = "已退出同步组并删除本机密钥"
    nonisolated static let leaveFailed = "未能通知 owner，请在 owner 设备上移除本设备"

    nonisolated static func clearsHistory(for reason: String?) -> Bool {
        reason == kickedMessage || reason == leftMessage
    }

    enum LeaveResult: Equatable { case left, failed, warning(String), inProgress }

    @discardableResult
    func leave() async -> LeaveResult {
        guard !isLeaving else { return .inProgress }
        guard let original = group else {
            catchUpCursor = nil
            freshnessFailures.removeAll()
            clockSkewSenderID = nil
            clockSkewNotice = nil
            return .left
        }
        isLeaving = true
        defer { isLeaving = false }
        func failed() -> LeaveResult {
            lastActionMessage = Self.leaveFailed
            wipe(reason: Self.leftMessage)
            lastActionMessage = Self.leaveFailed
            return .warning(Self.leaveFailed)
        }
        func sameMembership(_ current: V3GroupState?) -> Bool {
            current?.roomID == original.roomID && current?.deviceID == original.deviceID
                && current?.deviceSecret == original.deviceSecret
        }
        func finished() -> LeaveResult {
            if sameMembership(group) { wipe(reason: Self.leftMessage) }
            return .left
        }

        do {
            // Use the same endpoint for both operations. Queue the owner-directed
            // control before revoking the credentials required to send it.
            for _ in 0..<2 {
                guard let g = group, sameMembership(g), let ep = controlEndpoint(g) else { return failed() }
                let proof = V3.leaveProof(wrapKey: try g.deviceKeys().wrap, roomID: g.roomID, deviceID: g.deviceID, epoch: g.epoch)
                let raw = try JSONSerialization.data(withJSONObject: ["v": 3, "device_id": g.deviceID, "epoch": g.epoch, "proof": proof])
                let envelope = try makeEnvelope(kind: "leave", mime: nil, raw: raw, target: g.ownerDeviceID, ttl: 60)
                let sent = try await ep.call("POST", "clip", body: envelope.marshal(), timeout: 8)
                if sent.status == 409, sent.error == "stale_epoch" {
                    await fetchMailbox(ep)
                    if group == nil { return .left }
                    guard sameMembership(group), group?.epoch != g.epoch else { return failed() }
                    continue
                }
                let alreadyRevoked = sent.status == 403 && sent.error == "revoked"
                guard sent.status == 200 || alreadyRevoked else { return failed() }
                if alreadyRevoked {
                    _ = try? await ep.call("POST", "devices/leave", body: Data("{}".utf8), timeout: 8)
                    return finished()
                }
                let response = try await ep.call("POST", "devices/leave", body: Data("{}".utf8), timeout: 8)
                if response.status == 200 || response.status == 403 && response.error == "revoked" {
                    return finished()
                }
                return failed()
            }
        } catch {
            if group == nil && Self.clearsHistory(for: stopReason) { return .left }
        }
        return failed()
    }

    // MARK: Test hooks

    func testClearRelayLimits() { relayLimits = nil }
}
