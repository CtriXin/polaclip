import Combine
import Foundation

@MainActor
final class PinboardSync: ObservableObject {
    typealias Pending = PinDeleteBatch

    @Published private(set) var syncSecrets = false
    @Published private(set) var pending: [Pending] = []
    @Published private(set) var oversized: Set<String> = []
    @Published private(set) var error: String?

    private weak var store: PinboardStore?
    private weak var engine: V3SyncEngine?
    private var subscriptions = Set<AnyCancellable>()
    private var peerK = Set<String>()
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
    private let prefs = UserDefaults.standard

    private struct Packet {
        var data: Data
        var target: String?
        var secret: Bool
    }

    private struct Batch {
        var groups: [PinGroup] = []
        var items: [PinItem] = []
        var bytes = 0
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
        store.onLocalChanges = { [weak self] groups, items in self?.localChange(groups, items) }
        engine.onControl = { [weak self] in self?.receive(kind: $0, raw: $1, sender: $2) }
        engine.$group.sink { [weak self] group in
            guard let self else { return }
            let next = group.map { "\($0.roomID)/\($0.epoch)" }
            if next != self.identity {
                self.identity = next
                self.resetTransport()
                self.scheduleDigest(after: Double.random(in: 0...5))
            }
            let roster = Set(group?.roster.map(\.deviceID) ?? [])
            self.peerK.formIntersection(roster)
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
            if reason == V3SyncEngine.kickedMessage || reason == "已退出同步组" { self.setSecrets(false) }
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
            queue.removeAll(where: \.secret)
            localItems = localItems.filter { !$0.value.secret }
            // Discard in-flight receive batches, not persisted deletion decisions.
            for batch in batches.values { batch.timeout?.cancel() }
            batches.removeAll()
        }
        scheduleDigest(after: 0)
    }

    func resolve(keep: Bool) {
        guard let store, let first = pending.first,
              store.resolveDeletes(first.records, keep: keep, syncSecrets: syncSecrets),
              store.setSyncQuarantine(Array(pending.dropFirst())) else { return }
        pending.removeFirst()
        scheduleDigest(after: 0)
    }

    private func resetTransport() {
        session += 1
        drain?.cancel(); drain = nil
        queue.removeAll(); peerK.removeAll(); indexSent.removeAll()
        localTask?.cancel(); firstEdit = nil; localGroups.removeAll(); localItems.removeAll()
        digestTask?.cancel()
        for batch in batches.values { batch.timeout?.cancel() }
        batches.removeAll()
    }

    private func localChange(_ groups: [PinGroup], _ items: [PinItem]) {
        guard engine?.isConnected == true else { return }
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
            self.sendDelta(groups, items.filter { !$0.secret }, to: nil)
            if self.syncSecrets {
                for peer in self.engine?.peers ?? [] where self.peerK.contains(peer.deviceID) {
                    self.sendDelta([], items.filter(\.secret), to: peer.deviceID)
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
        guard let snapshot = store?.exportSnapshot() else { return }
        let scopes = syncSecrets ? ["c", "k"] : ["c"]
        let values = Dictionary(uniqueKeysWithValues: scopes.map { scope in
            let digest = PinSyncCore.digest(groups: snapshot.groups, items: snapshot.items, scope: scope)
            return (scope, ["n": digest.n, "h": digest.h] as [String: Any])
        })
        sendObject(["v": 1, "t": "digest", "sc": values], to: nil)
    }

    private func sendObject(_ object: [String: Any], to target: String?, secret: Bool = false) {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return }
        enqueue(Packet(data: data, target: target, secret: secret), mayQueue: false)
    }

    private var cap: Int { min(PinSyncCore.maxMessageBytes, engine?.relayLimits?.maxText ?? PinSyncCore.maxMessageBytes) }

    private func sendDelta(_ groups: [PinGroup], _ items: [PinItem], need: PinSyncCore.Want = .init(), to target: String?) {
        let canSendK = syncSecrets && (target.map(peerK.contains) ?? false)
        let items = items.filter { !$0.secret || canSendK }
        let (messages, tooBig) = PinSyncCore.deltaChunks(groups: groups, items: items, want: need, cap: cap)
        oversized.subtract(groups.map(\.id) + items.map(\.id))
        oversized.formUnion(tooBig)
        for data in messages { enqueue(Packet(data: data, target: target, secret: items.contains(where: \.secret)), mayQueue: true) }
    }

    private func enqueue(_ packet: Packet, mayQueue: Bool) {
        guard engine?.isConnected == true, packet.data.count <= cap, queue.count < 256 else { return }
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
            let tick = ProcessInfo.processInfo.systemUptime
            sent.removeAll { tick - $0 >= 60 }
            if sent.count >= 12, let first = sent.first {
                guard await Self.wait(max(0.05, 60 - (tick - first))) else { return }
                continue
            }
            let packet = queue.removeFirst()
            if packet.secret && (!syncSecrets || !(packet.target.map(peerK.contains) ?? false)) { continue }
            if let target = packet.target, engine.group?.roster.contains(where: { $0.deviceID == target }) != true { continue }
            sent.append(tick)
            let result = await engine.sendControl(kind: "pin", raw: packet.data, target: packet.target)
            if case .quota(let seconds) = result, generation == session {
                retryDigest?.cancel()
                retryDigest = Task { [weak self] in
                    if await Self.wait(Double(seconds) ?? 120) { self?.broadcastDigest() }
                }
            }
        }
    }

    private func receive(kind: String, raw: Data, sender: V3SyncEngine.Sender) {
        guard kind == "pin", raw.count <= PinSyncCore.maxMessageBytes, let store,
              !prefs.bool(forKey: "polaclip.pin.purgePending"),
              let snapshot = store.exportSnapshot(), let message = V3.parseObject(raw), V3.int(message["v"]) == 1 else { return }
        let id = sender.deviceID
        switch message["t"] as? String {
        case "digest":
            guard sender.targetDeviceID.isEmpty, let scopes = message["sc"] as? [String: Any],
                  let common = stamp(scopes["c"]) else { return }
            let secret = stamp(scopes["k"])
            if scopes["k"] != nil && secret == nil { return }
            if secret != nil { peerK.insert(id) } else { peerK.remove(id) }
            for (scope, remote) in [("c", common), ("k", secret)] {
                guard let remote, scope == "c" || syncSecrets,
                      PinSyncCore.digest(groups: snapshot.groups, items: snapshot.items, scope: scope).stamp != remote else { continue }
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
                  let gs = versions(message["g"]), let its = versions(message["i"]), scope == "c" || gs.isEmpty else { return }
            if scope == "k" { peerK.insert(id) }
            let groups = snapshot.groups.filter { scope == "c" && !$0.isBuiltIn }
            let items = snapshot.items.filter { $0.secret == (scope == "k") }
            let localG = groups.reduce(into: [String: PinSyncCore.Version]()) { $0[$1.id] = $1.version }
            let localI = items.reduce(into: [String: PinSyncCore.Version]()) { $0[$1.id] = $1.version }
            let cutoff = (store.syncTime?() ?? 0) + PinSyncCore.futureSkewMs
            let blocked = pending.flatMap(\.records)
            let want = PinSyncCore.Want(g: gs.keys.sorted().filter { key in
                guard let v = gs[key], v.rev <= cutoff else { return false }
                return localG[key].map { $0 < v } ?? true
            }, i: its.keys.sorted().filter { key in
                guard let v = its[key], v.rev <= cutoff, !blocked.contains(where: { $0.id == key && $0.version == v }) else { return false }
                return localI[key].map { $0 < v } ?? true
            })
            sendDelta(groups.filter { g in gs[g.id].map { $0 < g.version } ?? true },
                      items.filter { i in its[i.id].map { $0 < i.version } ?? true }, need: want, to: id)
        case "delta":
            guard let g = message["g"] as? [Any], let i = message["i"] as? [Any],
                  let want = message["want"] as? [String: Any], let wg = want["g"] as? [String], let wi = want["i"] as? [String],
                  let more = V3.bool(message["more"]) else { return }
            let key = "\(id)/\(sender.instanceID)"
            var batch = batches.removeValue(forKey: key) ?? Batch()
            batch.timeout?.cancel()
            batch.bytes += raw.count
            guard batch.bytes <= 96 * 1024 * 1024 else { return }
            batch.groups += g.compactMap(PinSyncCore.group)
            batch.items += i.compactMap(PinSyncCore.item).filter { !$0.secret || syncSecrets && !sender.targetDeviceID.isEmpty }
            if more {
                batch.timeout = Task { [weak self] in
                    if await Self.wait(30), let self, let open = self.batches.removeValue(forKey: key) { self.apply(open, sender: sender) }
                }
                batches[key] = batch
            } else { apply(batch, sender: sender) }
            let requestedG = Set(wg), requestedI = Set(wi)
            if !requestedG.isEmpty || !requestedI.isEmpty {
                let current = store.exportSnapshot() ?? snapshot
                sendDelta(current.groups.filter { !$0.isBuiltIn && requestedG.contains($0.id) },
                          current.items.filter { requestedI.contains($0.id) }, to: id)
            }
        default: break
        }
    }

    private func apply(_ batch: Batch, sender: V3SyncEngine.Sender) {
        guard let store, let current = store.exportSnapshot() else { return }
        let incoming = PinboardSnapshot(groups: batch.groups, items: batch.items)
        let result = PinSyncCore.merge(current, incoming, now: store.syncTime?() ?? 0, k: syncSecrets,
                                       quarantine: pending.flatMap(\.records), gateEnabled: true)
        var next = pending
        if !result.quarantined.isEmpty { next.append(Pending(name: sender.name, records: result.quarantined)) }
        let changed = Set(current.groups) != Set(result.groups) || Set(current.items) != Set(result.items)
        guard changed || !result.quarantined.isEmpty else { return }
        if store.applyRemote(result, quarantine: next) {
            pending = next
            if changed && !sender.targetDeviceID.isEmpty { scheduleDigest(after: 5) }
        }
    }

    private func stamp(_ raw: Any?) -> PinSyncCore.Stamp? {
        guard let value = raw as? [String: Any], let n = V3.int(value["n"]), n >= 0, let h = value["h"] as? String,
              let hash = PinCodec.fromB64u(h), hash.count == 32, PinCodec.b64u(hash) == h else { return nil }
        return .init(n: Int(n), h: h)
    }

    private func versions(_ raw: Any?) -> [String: PinSyncCore.Version]? {
        guard let tuples = raw as? [[Any]] else { return nil }
        var output: [String: PinSyncCore.Version] = [:]
        for a in tuples {
            guard a.count == 4, let id = a[0] as? String, PinSyncCore.validID(id), let rev = V3.int(a[1]),
                  (1...PinSyncCore.maxInteger).contains(rev), let by = a[2] as? String, PinSyncCore.validAuthor(by),
                  let del = V3.int(a[3]), (0...1).contains(del), output[id] == nil else { return nil }
            output[id] = .init(rev: rev, by: by)
        }
        return output
    }

    private func sendIndex(_ scope: String, to peer: String) {
        guard let snapshot = store?.exportSnapshot(), scope == "c" || syncSecrets && peerK.contains(peer) else { return }
        let groups: [[Any]] = scope == "c" ? snapshot.groups.filter { !$0.isBuiltIn }.sorted { $0.id < $1.id }
            .map { [$0.id, $0.rev, $0.by, $0.del ? 1 : 0] } : []
        let items: [[Any]] = snapshot.items.filter { $0.secret == (scope == "k") }.sorted { $0.id < $1.id }
            .map { [$0.id, $0.rev, $0.by, $0.del ? 1 : 0] }
        sendObject(["v": 1, "t": "index", "s": scope, "g": groups, "i": items], to: peer, secret: scope == "k")
    }
}
