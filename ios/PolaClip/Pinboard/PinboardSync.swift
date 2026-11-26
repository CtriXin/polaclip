import Combine
import Foundation

@MainActor
final class PinboardSync: ObservableObject {
    typealias Pending = PinDeleteBatch

    @Published private(set) var syncSecrets = false
    @Published private(set) var pending: [Pending] = []
    @Published private(set) var oversized: Set<String> = []
    @Published private(set) var error: String?
    @Published private(set) var incompatiblePinSyncPeers: Set<String> = []

    private weak var store: PinboardStore?
    private weak var engine: V3SyncEngine?
    private var subscriptions = Set<AnyCancellable>()
    private var peerK = Set<String>()
    private var roster = Set<String>()
    private var online = Set<String>()
    private var deletionWindow: [PinSyncCore.DeletionEvent] = []
    private var roomID: String?
    private var inflight: [RecordKey: Request] = [:]
    private var mismatches: [Mismatch: Int64] = [:]
    private struct LimitReject: Hashable { let peer: String; let key: RecordKey; let version: PinSyncCore.Version }
    private var limitRejectTable: [LimitReject: String] = [:]
    private var peerDigests: [String: String] = [:]
    private static let wantTTL: Int64 = 30_000
    private static let mismatchTTL: Int64 = 600_000
    private var indexSent: [String: Date] = [:]
    private var sent: [TimeInterval] = []
    private var session = 0
    private var localGroups: [String: PinGroup] = [:]
    private var localItems: [String: PinItem] = [:]
    private var firstEdit: Date?
    private var localTask: Task<Void, Never>?
    private var digestTask: Task<Void, Never>?
    private var periodic: Task<Void, Never>?
    private var retryDigest: Task<Void, Never>?
    private var drain: Task<Void, Never>?
    private var queue: [Packet] = []
    private var batches: [String: Batch] = [:]
    private var identity: String?
    private let prefs: UserDefaults

    init(prefs: UserDefaults = .standard) { self.prefs = prefs }

    private struct RecordKey: Hashable {
        let type: String
        let id: String
    }

    private struct Request {
        let peer: String
        let version: PinSyncCore.Version
        let expires: Int64
    }

    private struct Mismatch: Hashable {
        let peer: String
        let record: RecordKey
        let ch: String
    }

    private struct Packet {
        var data: Data
        var target: String?
        var secret: Bool
        var advertisesSecret: Bool = false
        var requested: [RecordKey: PinSyncCore.Version] = [:]
    }

    private struct Batch {
        var groups: [PinGroup] = []
        var items: [PinItem] = []
        var count = 0
        var fc: Int64 = 0
        var fk: Int64 = 0
        var timeout: Task<Void, Never>?
    }

    func attach(_ engine: V3SyncEngine, store: PinboardStore) {
        guard self.engine == nil else { return }
        self.engine = engine; self.store = store
        syncSecrets = prefs.bool(forKey: "polaclip.pin.syncSecrets")
        pending = store.syncQuarantine
        store.syncTime = { [weak engine] in
            let local = Date()
            return Int64((local.timeIntervalSince1970 * 1000).rounded()) + (engine?.clock.offset ?? 0) * 1000
        }
        store.onImport = { [weak self] in
            guard let self, let store = self.store else { return }
            self.pending = store.syncQuarantine
            self.broadcastDigest()
        }
        engine.onOutboundSyncResumed = { [weak self] in self?.broadcastDigest() }
        store.onLocalChanges = { [weak self] groups, items in self?.localChange(groups, items) }
        engine.onControl = { [weak self] in self?.receive(kind: $0, raw: $1, sender: $2) }
        engine.$group.sink { [weak self] group in
            guard let self else { return }
            if self.roomID != group?.roomID {
                self.roomID = group?.roomID
                self.deletionWindow.removeAll()
                self.mismatches.removeAll()
            }
            let next = group.map { "\($0.roomID)/\($0.epoch)" }
            if next != self.identity {
                self.identity = next
                self.resetTransport()
                self.scheduleDigest(after: Double.random(in: 0...5))
            }
            let roster = Set(group?.roster.map(\.deviceID) ?? [])
            self.roster = roster
            self.peerK.formIntersection(roster)
            self.inflight = self.inflight.filter { roster.contains($0.value.peer) }
            self.mismatches = self.mismatches.filter { roster.contains($0.key.peer) }
            self.incompatiblePinSyncPeers.formIntersection(roster)
            self.limitRejectTable = self.limitRejectTable.filter { roster.contains($0.key.peer) }
        }.store(in: &subscriptions)
        engine.$peers.sink { [weak self] peers in
            guard let self else { return }
            self.online = Set(peers.map(\.deviceID))
            self.inflight = self.inflight.filter { self.online.contains($0.value.peer) }
        }.store(in: &subscriptions)
        engine.$state.removeDuplicates().sink { [weak self] state in
            guard let self else { return }
            self.periodic?.cancel()
            if state == .connected {
                self.scheduleDigest(after: Double.random(in: 0...5))
                self.periodic = Task { [weak self] in
                    while await Self.wait(Double.random(in: 1500...2100)) { self?.broadcastDigest() }
                }
            } else { self.resetTransport() }
        }.store(in: &subscriptions)
        engine.$stopReason.compactMap { $0 }.sink { [weak self] reason in
            guard let self else { return }
            if reason == V3SyncEngine.kickedMessage {
                if self.syncSecrets && !store.purgeSyncedSecrets() {
                    self.prefs.set(true, forKey: "polaclip.pin.purgePending")
                    self.error = "未能清除加密库中的密钥，请解锁后重试。"
                }
                self.pending = []
                _ = store.setSyncQuarantine([])
            }
            if reason == V3SyncEngine.kickedMessage || reason == V3SyncEngine.leftMessage { self.setSecrets(false) }
        }.store(in: &subscriptions)
        if prefs.bool(forKey: "polaclip.pin.purgePending") {
            _ = retryPurge()
        }
    }

    @discardableResult
    func retryPurge() -> Bool {
        guard let store, store.purgeSyncedSecrets() else { return false }
        prefs.removeObject(forKey: "polaclip.pin.purgePending")
        error = nil
        return true
    }

    func setSecrets(_ value: Bool) {
        guard !value || !prefs.bool(forKey: "polaclip.pin.purgePending") else { return }
        syncSecrets = value
        prefs.set(value, forKey: "polaclip.pin.syncSecrets")
        if !value {
            queue.removeAll { $0.secret || $0.advertisesSecret }
            localItems = localItems.filter { !$0.value.secret }
            // Discard in-flight receive batches, not persisted deletion decisions.
            for batch in batches.values { batch.timeout?.cancel() }
            batches.removeAll()
        }
        scheduleDigest(after: 0)
    }

    func resolve(keep: Bool) {
        guard let store, let first = pending.first,
              store.resolveDeletes(first.records, keep: keep, syncSecrets: syncSecrets,
                                   deferred: first.deferred, quarantine: Array(pending.dropFirst())) else { return }
        pending.removeFirst()
        scheduleDigest(after: 0)
    }

    private func resetTransport() {
        session += 1
        drain?.cancel(); drain = nil
        queue.removeAll(); peerK.removeAll(); indexSent.removeAll()
        inflight.removeAll()
        limitRejectTable.removeAll(); peerDigests.removeAll()
        localTask?.cancel(); firstEdit = nil; localGroups.removeAll(); localItems.removeAll()
        digestTask?.cancel()
        for batch in batches.values { batch.timeout?.cancel() }
        batches.removeAll()
    }

    private func localChange(_ groups: [PinGroup], _ items: [PinItem]) {
        guard engine?.isConnected == true, engine?.outboundSyncEnabled == true else { return }
        for g in groups { localGroups[g.id] = g }
        for i in items where syncSecrets || !i.secret { localItems[i.id] = i }
        let now = Date()
        let first = firstEdit ?? now
        firstEdit = first
        localTask?.cancel()
        localTask = Task { [weak self] in
            guard await Self.wait(max(0, min(1, 5 - now.timeIntervalSince(first)))), let self else { return }
            let groups = self.localGroups.values.sorted { $0.id < $1.id }
            let items = self.localItems.values.sorted { $0.id < $1.id }
            self.firstEdit = nil; self.localGroups.removeAll(); self.localItems.removeAll()
            guard let snapshot = self.store?.exportSnapshot() else { return }
            self.sendDelta(groups, items.filter { !$0.secret }, fc: snapshot.fc, to: nil)
            if self.syncSecrets {
                for peer in self.engine?.peers ?? [] where self.peerAllowsSecrets(peer.deviceID) {
                    self.sendDelta([], items.filter(\.secret), fk: snapshot.fk, to: peer.deviceID)
                }
            }
        }
    }

    private static func wait(_ seconds: Double) async -> Bool {
        do { try await Task.sleep(for: .seconds(seconds)); return !Task.isCancelled } catch { return false }
    }

    private func scheduleDigest(after: Double) {
        digestTask?.cancel()
        digestTask = Task { [weak self] in
            if await Self.wait(after) { self?.broadcastDigest() }
        }
    }

    private func broadcastDigest() {
        guard engine?.isConnected == true, engine?.outboundSyncEnabled == true, let snapshot = store?.exportSnapshot() else { return }
        let scopes = syncSecrets ? ["c", "k"] : ["c"]
        let values = Dictionary(uniqueKeysWithValues: scopes.map { scope in
            let digest = PinSyncCore.digest(snapshot, scope: scope)
            return (scope, ["n": digest.n, "h": digest.h] as [String: Any])
        })
        sendObject(["v": PinSyncCore.version, "t": "digest", "sc": values], to: nil, advertisesSecret: syncSecrets)
    }

    private func sendObject(_ object: [String: Any], to target: String?, secret: Bool = false, advertisesSecret: Bool = false) {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return }
        enqueue(Packet(data: data, target: target, secret: secret, advertisesSecret: advertisesSecret), mayQueue: false)
    }

    private func peerAllowsSecrets(_ id: String) -> Bool {
        guard let group = engine?.group, identity == "\(group.roomID)/\(group.epoch)" else { return false }
        return roster.contains(id) && peerK.contains(id)
    }

    private var cap: Int { min(PinSyncCore.maxMessageBytes, engine?.relayLimits?.maxText ?? PinSyncCore.maxMessageBytes) }

    private func sendDelta(_ groups: [PinGroup], _ items: [PinItem], need: PinSyncCore.Want = .init(),
                           fc: Int64 = 0, fk: Int64 = 0, secretWant: Bool = false, to target: String?,
                           requested: [RecordKey: PinSyncCore.Version] = [:]) {
        guard engine?.outboundSyncEnabled == true else { return }
        let canSendK = syncSecrets && (target.map(peerAllowsSecrets) ?? false)
        guard !secretWant || canSendK else { return }
        let items = items.filter { !$0.secret || canSendK }
        let secret = canSendK && (fk > 0 || items.contains(where: \.secret) || secretWant)
        let (messages, tooBig) = PinSyncCore.deltaChunks(groups: groups, items: items, want: need,
                                                        fc: fc, fk: fk, secretTarget: canSendK, cap: cap)
        oversized.subtract(groups.map(\.id) + items.map(\.id))
        oversized.formUnion(tooBig)
        for (index, data) in messages.enumerated() {
            enqueue(Packet(data: data, target: target, secret: secret, requested: index == 0 ? requested : [:]), mayQueue: true)
        }
    }

    private func enqueue(_ packet: Packet, mayQueue: Bool) {
        guard engine?.isConnected == true, engine?.outboundSyncEnabled == true, packet.data.count <= cap, queue.count < 256 else { return }
        sent.removeAll { ProcessInfo.processInfo.systemUptime - $0 >= 60 }
        guard mayQueue || sent.count + queue.count < 12 else { return }
        queue.append(packet)
        guard drain == nil else { return }
        let session = self.session
        drain = Task { [weak self] in await self?.sendQueued(session) }
    }

    private func sendQueued(_ generation: Int) async {
        defer { if generation == session { drain = nil } }
        while generation == session, !Task.isCancelled, let engine, engine.isConnected, !queue.isEmpty {
            guard engine.outboundSyncEnabled else { queue.removeAll(); return }
            let tick = ProcessInfo.processInfo.systemUptime
            sent.removeAll { tick - $0 >= 60 }
            if sent.count >= 12, let first = sent.first {
                guard await Self.wait(max(0.05, 60 - (tick - first))) else { return }
                continue
            }
            var packet = queue.removeFirst()
            if packet.secret && (!syncSecrets || !(packet.target.map(peerAllowsSecrets) ?? false)) { continue }
            if let target = packet.target, engine.group?.roster.contains(where: { $0.deviceID == target }) != true { continue }
            var registered: [RecordKey: Request] = [:]
            if let peer = packet.target, !packet.requested.isEmpty {
                let now = monotonicMS
                let requested = eligibleRequests(packet.requested, peer: peer, now: now)
                if requested.count != packet.requested.count {
                    guard var message = V3.parseObject(packet.data) else { continue }
                    if requested.isEmpty, (message["g"] as? [Any])?.isEmpty == true,
                       (message["i"] as? [Any])?.isEmpty == true, message["fc"] == nil, message["fk"] == nil { continue }
                    message["want"] = ["g": requested.keys.filter { $0.type == "g" }.map(\.id).sorted(),
                                       "i": requested.keys.filter { $0.type == "i" }.map(\.id).sorted()]
                    guard let data = try? JSONSerialization.data(withJSONObject: message, options: [.withoutEscapingSlashes]),
                          data.count <= cap else { continue }
                    packet.data = data
                }
                registered = requested.mapValues { Request(peer: peer, version: $0, expires: now + Self.wantTTL) }
                inflight.merge(registered) { _, new in new }
            }
            sent.append(tick)
            let result = await engine.sendControl(kind: "pin", raw: packet.data, target: packet.target) { [weak self] in
                guard let self, self.session == generation else { return false }
                if packet.advertisesSecret && !self.syncSecrets { return false }
                return !packet.secret || self.syncSecrets && (packet.target.map(self.peerAllowsSecrets) ?? false)
            }
            if case .sent = result {} else {
                for (key, request) in registered where inflight[key]?.expires == request.expires && inflight[key]?.peer == request.peer {
                    inflight.removeValue(forKey: key)
                }
            }
            if case .quota(let seconds) = result, generation == session {
                retryDigest?.cancel()
                retryDigest = Task { [weak self] in
                    if await Self.wait(Double(seconds) ?? 120) { self?.broadcastDigest() }
                }
            }
        }
    }

    private var monotonicMS: Int64 { Int64(ProcessInfo.processInfo.systemUptime * 1000) }

    private func eligibleRequests(_ proposed: [RecordKey: PinSyncCore.Version], peer: String, now: Int64)
        -> [RecordKey: PinSyncCore.Version] {
        inflight = inflight.filter { $0.value.expires > now }
        mismatches = mismatches.filter { $0.value > now }
        let liveCount: (RecordKey) -> Int = { [weak self] _ in
            guard let snapshot = self?.store?.exportSnapshot() else { return 0 }
            return snapshot.liveItems.count
        }
        return proposed.filter { key, version in
            let rejected = LimitReject(peer: peer, key: key, version: version)
            let unchanged = limitRejectTable[rejected] == peerDigests[peer]
            return online.contains(peer) && inflight[key] == nil
                && mismatches[.init(peer: peer, record: key, ch: version.ch)] == nil
                && !(unchanged && liveCount(key) >= PinboardStore.maxItems)
        }
    }

    private func receivedRecord(type: String, raw: Any, hash: String?, peer: String) {
        guard let id = (raw as? [String: Any])?["id"] as? String else { return }
        let key = RecordKey(type: type, id: id)
        guard let request = inflight.removeValue(forKey: key), request.peer == peer,
              request.expires > monotonicMS, hash != request.version.ch else { return }
        mismatches[.init(peer: peer, record: key, ch: request.version.ch)] = monotonicMS + Self.mismatchTTL
    }

    private func receive(kind: String, raw: Data, sender: V3SyncEngine.Sender) {
        let id = sender.deviceID
        guard kind == "pin", raw.count <= PinSyncCore.maxMessageBytes,
              let message = V3.parseObject(raw), roster.contains(id) else { return }
        let version = V3.int(message["v"])
        if version != Int64(PinSyncCore.version) {
            incompatiblePinSyncPeers.insert(id)
            return
        }
        incompatiblePinSyncPeers.remove(id)
        guard version == Int64(PinSyncCore.version), let store, !prefs.bool(forKey: "polaclip.pin.purgePending"),
              let snapshot = store.exportSnapshot() else { return }
        switch message["t"] as? String {
        case "digest":
            guard sender.targetDeviceID.isEmpty, let scopes = message["sc"] as? [String: Any],
                  let common = stamp(scopes["c"]) else { return }
            let secret = stamp(scopes["k"])
            if scopes["k"] != nil && secret == nil { return }
            if secret != nil { peerK.insert(id) } else { peerK.remove(id) }
            for (scope, remote) in [("c", common), ("k", secret)] {
                guard engine?.outboundSyncEnabled == true, let remote, scope == "c" || syncSecrets,
                      PinSyncCore.digest(snapshot, scope: scope).stamp != remote else { continue }
                let digestKey = "\(remote.h)"
                if peerDigests[id] != digestKey {
                    peerDigests[id] = digestKey
                    limitRejectTable = limitRejectTable.filter { $0.key.peer != id }
                }
                let key = "\(id)/\(scope)", now = Date()
                guard now.timeIntervalSince(indexSent[key] ?? .distantPast) >= 30 else { continue }
                indexSent[key] = now
                let generation = session
                Task { [weak self] in
                    guard await Self.wait(Double.random(in: 0.5...3)), let self, self.session == generation else { return }
                    self.sendIndex(scope, to: id)
                }
            }
        case "index":
            guard !sender.targetDeviceID.isEmpty, let scope = message["s"] as? String,
                  scope == "c" || scope == "k" && syncSecrets,
                  let gs = PinSyncCore.versions(message["g"]), let its = PinSyncCore.versions(message["i"]),
                  scope == "c" || gs.isEmpty, let floor = parseFloor(message["f"]) else { return }
            if scope == "k" { peerK.insert(id) }
            let now = store.syncTime?() ?? 0
            let effectiveFloor = floor <= PinSyncCore.futureLimit(now) ? floor : 0
            let blocked = pending.flatMap { $0.records + ($0.deferred?.items ?? []) }
            let diff = PinSyncCore.indexDiff(snapshot, scope: scope, remoteG: gs, remoteI: its, remoteFloor: effectiveFloor,
                                             now: now, blocked: blocked)
            var proposed: [RecordKey: PinSyncCore.Version] = [:]
            for key in diff.want.g { proposed[.init(type: "g", id: key)] = gs[key] }
            for key in diff.want.i { proposed[.init(type: "i", id: key)] = its[key] }
            let requested = eligibleRequests(proposed, peer: id, now: monotonicMS)
            let need = PinSyncCore.Want(g: diff.want.g.filter { requested[.init(type: "g", id: $0)] != nil },
                                        i: diff.want.i.filter { requested[.init(type: "i", id: $0)] != nil })
            if !diff.groups.isEmpty || !diff.items.isEmpty || !need.isEmpty || diff.floor > effectiveFloor {
                sendDelta(diff.groups, diff.items, need: need, fc: scope == "c" ? diff.floor : 0,
                          fk: scope == "k" ? diff.floor : 0, secretWant: scope == "k", to: id, requested: requested)
            }
        case "delta":
            guard let g = message["g"] as? [Any], let i = message["i"] as? [Any],
                  let want = message["want"] as? [String: Any], let wg = want["g"] as? [String], let wi = want["i"] as? [String],
                  let more = V3.bool(message["more"]),
                  let fc = parseFloor(message["fc"]), let fk = parseFloor(message["fk"]) else { return }
            let key = "\(id)/\(sender.instanceID)"
            var batch = batches.removeValue(forKey: key) ?? Batch()
            batch.timeout?.cancel()
            batch.count += 1
            guard batch.count <= PinSyncCore.maxBatchMessages else { return }
            let limit = PinSyncCore.futureLimit(store.syncTime?() ?? 0)
            if fc <= limit { batch.fc = max(batch.fc, fc) }
            if syncSecrets, !sender.targetDeviceID.isEmpty, fk <= limit { batch.fk = max(batch.fk, fk) }
            for raw in g {
                let record = PinSyncCore.group(raw).flatMap { PinSyncCore.valid($0) ? $0 : nil }
                receivedRecord(type: "g", raw: raw, hash: record?.contentHash, peer: id)
                if let record { batch.groups.append(record) }
            }
            for raw in i {
                let record = PinSyncCore.item(raw).flatMap { PinSyncCore.valid($0) ? $0 : nil }
                receivedRecord(type: "i", raw: raw, hash: record?.contentHash, peer: id)
                if let record, !record.secret || syncSecrets && !sender.targetDeviceID.isEmpty { batch.items.append(record) }
            }
            if more && batch.count < PinSyncCore.maxBatchMessages {
                batch.timeout = Task { [weak self] in
                    if await Self.wait(30), let self, let open = self.batches.removeValue(forKey: key) { self.apply(open, sender: sender) }
                }
                batches[key] = batch
            } else { apply(batch, sender: sender) }
            let requestedG = Set(wg), requestedI = Set(wi)
            if !requestedG.isEmpty || !requestedI.isEmpty {
                let current = store.exportSnapshot() ?? snapshot
                sendDelta(current.groups.filter { !$0.isBuiltIn && requestedG.contains($0.id) },
                          current.items.filter { requestedI.contains($0.id) && (!$0.secret || !sender.targetDeviceID.isEmpty) }, to: id)
            }
        default: break
        }
    }

    private func apply(_ batch: Batch, sender: V3SyncEngine.Sender) {
        guard roster.contains(sender.deviceID), let store, let current = store.exportSnapshot() else { return }
        let incoming = PinboardSnapshot(groups: batch.groups, items: batch.items, fc: batch.fc, fk: batch.fk)
        let (result, window) = PinSyncCore.applyBatchWindowed(current, incoming, now: store.syncTime?() ?? 0,
                                                             k: syncSecrets, window: deletionWindow,
                                                             quarantine: pending.flatMap(\.records), deferred: pending.compactMap(\.deferred))
        var next = pending
        if result.triggered {
            next.append(Pending(name: sender.name, records: result.quarantined, deferred: result.deferred,
                                deletionCount: result.deletions))
        }
        let changed = current.fc != result.state.fc || current.fk != result.state.fk
            || Dictionary(uniqueKeysWithValues: current.groups.filter { !$0.isBuiltIn }.map { ($0.id, $0.version) })
                != Dictionary(uniqueKeysWithValues: result.groups.map { ($0.id, $0.version) })
            || Dictionary(uniqueKeysWithValues: current.items.map { ($0.id, $0.version) })
                != Dictionary(uniqueKeysWithValues: result.items.map { ($0.id, $0.version) })
        guard changed || result.triggered else { deletionWindow = window; return }
        if store.applyRemote(result, quarantine: next) {
            deletionWindow = window
            pending = next
            let exceeded = result.drops.filter { $0.reason == "limit_exceeded" }
            if !exceeded.isEmpty { error = "已达上限，\(exceeded.count) 条未同步" }
            for drop in exceeded {
                let record: PinSyncCore.Version?
                if drop.type == "i" { record = batch.items.first(where: { $0.id == drop.id }).map { $0.version } }
                else { record = batch.groups.first(where: { $0.id == drop.id }).map { $0.version } }
                if let record { limitRejectTable[.init(peer: sender.deviceID, key: .init(type: drop.type, id: drop.id), version: record)] = peerDigests[sender.deviceID] }
            }
            if changed && !sender.targetDeviceID.isEmpty { scheduleDigest(after: 5) }
        }
    }

    private func stamp(_ raw: Any?) -> PinSyncCore.Stamp? {
        guard let value = raw as? [String: Any], let n = V3.int(value["n"]), n >= 0, let h = value["h"] as? String,
              let hash = PinCodec.fromB64u(h), hash.count == 32, PinCodec.b64u(hash) == h else { return nil }
        return .init(n: Int(n), h: h)
    }

    private func parseFloor(_ raw: Any?) -> Int64? {
        guard let raw else { return 0 }
        guard let floor = V3.int(raw), (0...PinSyncCore.maxInteger).contains(floor) else { return nil }
        return floor
    }

    private func sendIndex(_ scope: String, to peer: String) {
        guard let snapshot = store?.exportSnapshot(), scope == "c" || syncSecrets && peerAllowsSecrets(peer) else { return }
        sendObject(PinSyncCore.index(snapshot, scope: scope), to: peer, secret: scope == "k")
    }
}
