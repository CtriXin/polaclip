import Foundation
import CryptoKit

enum PinSyncCore {
    static let version = 2
    static let bulkGateWindowMS: Int64 = 600_000
    static let maxBatchMessages = 64
    static let maxMessageBytes = 180_000
    static let maxInteger: Int64 = 9_007_199_254_740_991
    static let futureSkewMs: Int64 = 600_000
    static let systemBy = String(repeating: "0", count: 32)
    private static let uuidPattern = #"\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z"#
    static func validID(_ value: String) -> Bool { matches(value, uuidPattern) }
    static func validAuthor(_ value: String) -> Bool { matches(value, #"\A[0-9a-f]{32}\z"#) }
    private static func matches(_ value: String, _ pattern: String) -> Bool {
        value.range(of: pattern, options: .regularExpression) != nil
    }

    struct Version: Comparable, Hashable {
        let rev: Int64
        let by: String
        var ch = ""
        static func < (lhs: Self, rhs: Self) -> Bool {
            if lhs.rev != rhs.rev { return lhs.rev < rhs.rev }
            if lhs.by != rhs.by { return lhs.by.utf8.lexicographicallyPrecedes(rhs.by.utf8) }
            return lhs.ch.utf8.lexicographicallyPrecedes(rhs.ch.utf8)
        }
    }

    struct Stamp: Codable, Equatable {
        var n: Int
        var h: String
    }

    struct Digest: Equatable {
        let lines: [String]
        let canonical: String
        let stamp: Stamp
        var n: Int { stamp.n }
        var h: String { stamp.h }
    }

    static func hash(_ preimage: String) -> String {
        PinCodec.b64u(Data(SHA256.hash(data: Data(preimage.utf8))))
    }

    static func ns(_ value: String) -> String { "\(value.utf8.count):\(value)" }
    static func bit(_ value: Bool) -> Int { value ? 1 : 0 }

    static func digest(_ state: PinboardSnapshot, scope: String = "c") -> Digest {
        var lines = state.groups.filter { scope == "c" && !$0.isBuiltIn }
            .map { "g\t\($0.id)\t\($0.rev)\t\($0.by)\t\(bit($0.del))\t\($0.contentHash)" }
        lines += state.items.filter { $0.secret == (scope == "k") }
            .map { "i\t\($0.id)\t\($0.rev)\t\($0.by)\t\(bit($0.del))\t\($0.contentHash)" }
        let floor = state.floor(scope)
        if floor > 0 { lines.append("f\t\(floor)") }
        lines.sort { $0.utf8.lexicographicallyPrecedes($1.utf8) }
        let canonical = lines.map { $0 + "\n" }.joined()
        return Digest(lines: lines, canonical: canonical, stamp: Stamp(n: lines.count, h: hash(canonical)))
    }

    static func valid(_ g: PinGroup) -> Bool {
        guard validID(g.id), (1...maxInteger).contains(g.rev), validAuthor(g.by) else { return false }
        if g.del { return g.name.isEmpty && g.color.isEmpty && g.ord == 0 }
        return (1...64).contains(g.name.utf8.count) && matches(g.color, #"\A#[0-9A-F]{6}\z"#) && (0...maxInteger).contains(g.ord)
    }

    static func valid(_ i: PinItem) -> Bool {
        guard validID(i.id), (1...maxInteger).contains(i.rev), validAuthor(i.by) else { return false }
        if i.del { return i.gid.isEmpty && i.title.isEmpty && i.text.isEmpty && (i.src ?? "").isEmpty && i.cat == 0 && i.ord == 0 }
        return (PinboardIDs.builtIn.contains(i.gid) || validID(i.gid)) && (i.gid != "secret" || i.secret)
            && (1...65_536).contains(i.text.utf8.count) && i.title.utf8.count <= 256 && (i.src ?? "").utf8.count <= 128
            && (0...maxInteger).contains(i.cat) && (0...maxInteger).contains(i.ord)
    }

    static func effectiveGID(_ item: PinItem, groups: [PinGroup]) -> String {
        PinboardIDs.builtIn.contains(item.gid) || groups.contains { $0.id == item.gid && !$0.del } ? item.gid : "common"
    }

    static func move(_ old: PinItem, to gid: String, secret: Bool, newID: String, now: Int64, by: String) -> (PinItem, PinItem) {
        let rev = max(now, old.rev + 1)
        var created = old
        created.id = newID; created.rev = rev; created.by = by; created.gid = gid; created.secret = secret
        return (old.tombstone(rev: rev, by: by), created)
    }

    struct Drop: Equatable {
        let type: String
        let id: String
        let reason: String
    }

    struct MergeResult {
        var state: PinboardSnapshot
        var drops: [Drop]
        var quarantined: [PinItem] = []
        var deferred: PinboardSnapshot?
        var triggered = false
        var live = 0
        var deletions = 0
        var groups: [PinGroup] { state.groups }
        var items: [PinItem] { state.items }
    }

    /// §18.9 bulk-delete gate: D > 5 and D > 25% of L.
    static func gate(live: Int, deletes: Int) -> Bool { deletes > 5 && deletes > live / 4 }

    static func futureLimit(_ now: Int64) -> Int64 { min(now, Int64.max - futureSkewMs) + futureSkewMs }

    static func merge(_ local: PinboardSnapshot, _ incoming: PinboardSnapshot, now: Int64, k: Bool) -> MergeResult {
        merge(local, incoming, now: now, k: k, protectLive: [])
    }

    private static func merge(_ local: PinboardSnapshot, _ incoming: PinboardSnapshot, now: Int64, k: Bool,
                              protectLive: Set<String>) -> MergeResult {
        let limit = futureLimit(now)
        var drops: [Drop] = []
        func floor(_ scope: String) -> Int64 {
            let value = incoming.floor(scope)
            if scope == "k", value > 0, !k {
                drops.append(.init(type: "f", id: scope, reason: "scope_disabled"))
            } else if value > limit || value > maxInteger {
                drops.append(.init(type: "f", id: scope, reason: "future_rev"))
            } else {
                return max(value, local.floor(scope))
            }
            return local.floor(scope)
        }
        let fc = floor("c"), fk = floor("k")
        let groups = mergeRecords(local.groups.filter { !$0.isBuiltIn }, incoming.groups, cap: PinboardStore.maxGroups,
                                  floor: { _ in fc }, type: "g", drops: &drops) { g, _ in
            if !valid(g) { return "invalid" }
            if g.rev > limit { return "future_rev" }
            return g.rev <= fc ? "stale_floor" : nil
        }
        let items = mergeRecords(local.items, incoming.items, cap: PinboardStore.maxItems,
                                 floor: { $0.secret ? fk : fc }, type: "i", protectLive: protectLive, drops: &drops) { i, old in
            if !valid(i) { return "invalid" }
            if i.secret && !k { return "scope_disabled" }
            if i.rev > limit { return "future_rev" }
            if let old, old.secret != i.secret { return "secret_changed" }
            return i.rev <= (i.secret ? fk : fc) ? "stale_floor" : nil
        }
        return MergeResult(state: .init(groups: groups, items: items, fc: fc, fk: fk), drops: drops)
    }

    private static func mergeRecords<R: PinSyncRecord>(
        _ local: [R], _ incoming: [R], cap: Int, floor: (R) -> Int64, type: String, protectLive: Set<String> = [],
        drops: inout [Drop], reject: (R, R?) -> String?
    ) -> [R] {
        var current = Dictionary(local.map { ($0.id, $0) }, uniquingKeysWith: { a, b in a.version < b.version ? b : a })
        var candidates: [String: R] = [:]
        // Pass one updates records already present locally, including winning tombstones.
        for record in incoming {
            if let reason = reject(record, current[record.id]) {
                drops.append(.init(type: type, id: record.id, reason: reason)); continue
            }
            if let old = current[record.id] {
                if old.version < record.version {
                    if record.del || !old.del { current[record.id] = record }
                    else { candidates[record.id] = record }
                }
            } else if let old = candidates[record.id] {
                if old.version < record.version { candidates[record.id] = record }
            } else {
                candidates[record.id] = record
            }
        }
        current = current.filter { $0.value.rev > floor($0.value) }
        let used = current.values.filter { !$0.del }.count
        var remaining = max(0, cap - used)
        // Pass two ranks only incoming new live records. Existing local live records are never evicted.
        let ranked = candidates.values.filter { !$0.del }.sorted {
            if $0.version != $1.version { return $0.version > $1.version }
            return $0.id > $1.id
        }
        for record in ranked {
            if remaining > 0 {
                current[record.id] = record
                remaining -= 1
            } else {
                drops.append(.init(type: type, id: record.id, reason: "limit_exceeded"))
            }
        }
        // Unknown tombstones do not consume the cap and must be retained for convergence.
        for record in candidates.values where record.del { current[record.id] = record }
        return current.values.sorted { $0.id < $1.id }
    }

    struct DeletionEvent: Equatable {
        let atMS: Int64
        let id: String
    }

    static func applyBatch(_ local: PinboardSnapshot, _ incoming: PinboardSnapshot, now: Int64, k: Bool,
                           quarantine: [PinItem] = []) -> MergeResult {
        applyBatchWindowed(local, incoming, now: now, k: k, window: [], quarantine: quarantine).0
    }

    static func applyBatchWindowed(_ local: PinboardSnapshot, _ incoming: PinboardSnapshot, now: Int64, k: Bool,
                                   window: [DeletionEvent], quarantine: [PinItem] = [],
                                   deferred: [PinboardSnapshot] = []) -> (MergeResult, [DeletionEvent]) {
        let oldest = max(now, Int64.min + bulkGateWindowMS) - bulkGateWindowMS
        var window = window.filter { (oldest...futureLimit(now)).contains($0.atMS) }
        var input = incoming
        let blocked = Dictionary(grouping: quarantine + deferred.flatMap(\.items), by: \.id)
        input.items.removeAll { record in
            blocked[record.id]?.contains { $0.version == record.version } == true
        }

        // Do not present the same deferred floor again while it awaits a decision.
        if input.fc <= (deferred.map(\.fc).max() ?? 0) { input.fc = local.fc }
        if input.fk <= (deferred.map(\.fk).max() ?? 0) { input.fk = local.fk }
        // Older vaults persisted only floor-derived tombstones.
        for item in local.liveItems {
            let floor = input.floor(item.secret ? "k" : "c")
            if item.rev <= floor, blocked[item.id]?.contains(where: {
                $0.del && $0.by == systemBy && $0.secret == item.secret && $0.rev >= floor
            }) == true {
                if item.secret { input.fk = local.fk } else { input.fc = local.fc }
            }
        }

        var result = merge(local, input, now: now, k: k)
        let after = Dictionary(uniqueKeysWithValues: result.items.map { ($0.id, $0) })
        let live = local.liveItems
        var deleted = Set<String>()
        var tombs: [PinItem] = []
        var heldScopes = Set<String>()
        for item in live where after[item.id]?.del != false {
            deleted.insert(item.id)
            let scope = item.secret ? "k" : "c"
            let floor = result.state.floor(scope)
            let covered = floor > local.floor(scope) && item.rev <= floor
            if covered { heldScopes.insert(scope) }
            if let tomb = after[item.id] { tombs.append(tomb) }
            else if covered { tombs.append(item.tombstone(rev: floor, by: systemBy)) }
        }

        let liveIDs = Set(live.map(\.id))
        let recent = Set(window.map(\.id)).subtracting(liveIDs).count
        result.live = live.count
        result.deletions = deleted.count
        result.triggered = !deleted.isEmpty && gate(live: live.count + recent, deletes: deleted.count + recent)
        if result.triggered {
            let heldFC = heldScopes.contains("c") ? result.state.fc : 0
            let heldFK = heldScopes.contains("k") ? result.state.fk : 0
            if heldFC > 0 { input.fc = local.fc }
            if heldFK > 0 { input.fk = local.fk }
            input.items.removeAll { $0.del && deleted.contains($0.id) }
            let safe = merge(local, input, now: now, k: k, protectLive: liveIDs).state
            let safeIDs = Set(safe.items.map(\.id))
            let heldLive = result.state.liveItems.filter { !safeIDs.contains($0.id) }
            result.deferred = .init(items: heldLive, fc: heldFC, fk: heldFK)
            result.quarantined = tombs.sorted { $0.id < $1.id }
            result.state = safe
        } else {
            window += deleted.sorted().map { DeletionEvent(atMS: now, id: $0) }
        }
        normalize(&result.state)
        return (result, window)
    }

    private struct DuplicateKey: Hashable { let secret: Bool; let gid: String; let text: Data }

    static func dedup(_ state: inout PinboardSnapshot) {
        var seen: [DuplicateKey: PinItem] = [:]
        for index in state.items.indices.sorted(by: { state.items[$0].id < state.items[$1].id }) where !state.items[index].del {
            let item = state.items[index]
            let key = DuplicateKey(secret: item.secret, gid: item.gid, text: Data(item.text.utf8))
            if let winner = seen[key] {
                let rev = min(maxInteger, max(winner.rev, item.rev) + 1)
                state.items[index] = item.tombstone(rev: rev, by: systemBy)
            } else { seen[key] = item }
        }
    }

    static func trimTombstones(_ state: inout PinboardSnapshot, max cap: Int = PinboardStore.maxTombstones) {
        for secret in [false, true] {
            var revisions = state.items.filter { $0.del && $0.secret == secret }.map(\.rev)
            if !secret { revisions += state.groups.filter(\.del).map(\.rev) }
            let scope = secret ? "k" : "c"
            var floor = state.floor(scope)
            if revisions.count > cap { floor = max(floor, revisions.sorted(by: >)[cap]) }
            guard floor > 0 else { continue }
            state.items.removeAll { $0.secret == secret && $0.del && $0.rev <= floor }
            if !secret { state.groups.removeAll { $0.del && $0.rev <= floor } }
            if secret { state.fk = floor } else { state.fc = floor }
            guard floor < maxInteger else { continue }
            for index in state.items.indices where state.items[index].secret == secret && state.items[index].rev <= floor {
                state.items[index].rev = floor + 1
                state.items[index].by = systemBy
            }
            if !secret {
                for index in state.groups.indices where !state.groups[index].isBuiltIn && state.groups[index].rev <= floor {
                    state.groups[index].rev = floor + 1
                    state.groups[index].by = systemBy
                }
            }
        }
    }

    static func normalize(_ state: inout PinboardSnapshot) {
        dedup(&state)
        trimTombstones(&state)
    }

    static func record<T: Decodable>(_ type: T.Type, from raw: Any, required: Set<String>) -> T? {
        guard let o = raw as? [String: Any], required.isSubset(of: Set(o.keys)),
              !required.contains(where: { o[$0] is NSNull }),
              let data = try? JSONSerialization.data(withJSONObject: o) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    static func group(_ raw: Any) -> PinGroup? {
        record(PinGroup.self, from: raw, required: ["id", "rev", "by", "del", "name", "color", "ord"])
    }

    static func item(_ raw: Any) -> PinItem? {
        record(PinItem.self, from: raw, required: ["id", "rev", "by", "del", "gid", "title", "text", "secret", "src", "cat", "ord"])
    }

    static func index(_ state: PinboardSnapshot, scope: String) -> [String: Any] {
        let groups: [[Any]] = state.groups.filter { scope == "c" && !$0.isBuiltIn }.sorted { $0.id < $1.id }
            .map { [$0.id, $0.rev, $0.by, bit($0.del), $0.contentHash] }
        let items: [[Any]] = state.items.filter { $0.secret == (scope == "k") }.sorted { $0.id < $1.id }
            .map { [$0.id, $0.rev, $0.by, bit($0.del), $0.contentHash] }
        return ["v": version, "t": "index", "s": scope, "g": groups, "i": items, "f": state.floor(scope)]
    }

    static func versions(_ raw: Any?) -> [String: Version]? {
        guard let tuples = raw as? [[Any]] else { return nil }
        var output: [String: Version] = [:]
        for a in tuples {
            guard a.count == 5, let id = a[0] as? String, validID(id),
                  let rev = V3.int(a[1]), (1...maxInteger).contains(rev),
                  let by = a[2] as? String, validAuthor(by), let del = V3.int(a[3]), (0...1).contains(del),
                  output[id] == nil else { return nil }
            guard let hash = a[4] as? String, let bytes = PinCodec.fromB64u(hash),
                  bytes.count == 32, PinCodec.b64u(bytes) == hash else { return nil }
            output[id] = .init(rev: rev, by: by, ch: hash)
        }
        return output
    }

    struct IndexDiff {
        var groups: [PinGroup]
        var items: [PinItem]
        var want: Want
        var floor: Int64
        var shouldSend: Bool
    }

    static func indexDiff(_ state: PinboardSnapshot, scope: String, remoteG: [String: Version], remoteI: [String: Version],
                          remoteFloor: Int64, now: Int64, blocked: [PinItem]) -> IndexDiff {
        let cutoff = futureLimit(now)
        let remoteFloor = remoteFloor <= cutoff ? remoteFloor : 0
        let floor = state.floor(scope)
        let minimum = max(floor, remoteFloor)
        let groups = state.groups.filter { scope == "c" && !$0.isBuiltIn }
        let items = state.items.filter { $0.secret == (scope == "k") }
        func want<R: PinSyncRecord>(_ remote: [String: Version], _ local: [R], blocked: [String: [Version]]) -> [String] {
            let versions = Dictionary(uniqueKeysWithValues: local.map { ($0.id, $0.version) })
            return remote.keys.sorted().filter { id in
                guard let v = remote[id], v.rev > minimum, v.rev <= cutoff, blocked[id]?.contains(v) != true else { return false }
                return versions[id].map { $0 < v } ?? true
            }
        }
        let pushG = groups.filter { g in g.rev > minimum && (remoteG[g.id].map { $0 < g.version } ?? true) }
        let pushI = items.filter { i in i.rev > minimum && (remoteI[i.id].map { $0 < i.version } ?? true) }
        let blockedVersions = Dictionary(grouping: blocked, by: \.id).mapValues { $0.map(\.version) }
        let want = Want(g: want(remoteG, groups, blocked: [:]), i: want(remoteI, items, blocked: blockedVersions))
        return IndexDiff(groups: pushG.sorted { $0.id < $1.id }, items: pushI.sorted { $0.id < $1.id },
                         want: want, floor: floor, shouldSend: !pushG.isEmpty || !pushI.isEmpty || !want.isEmpty || floor > remoteFloor)
    }

    struct Want: Codable {
        var g: [String] = []
        var i: [String] = []
        var isEmpty: Bool { g.isEmpty && i.isEmpty }
    }

    struct Delta: Encodable {
        let v = PinSyncCore.version
        let t = "delta"
        var g: [PinGroup] = []
        var i: [PinItem] = []
        var want = Want()
        var more = false
        var fc: Int64?
        var fk: Int64?
    }

    static func deltaChunks(groups: [PinGroup], items: [PinItem], want: Want = Want(), fc: Int64 = 0, fk: Int64 = 0,
                            secretTarget: Bool = false, cap: Int = maxMessageBytes) -> (messages: [Data], oversized: Set<String>) {
        let cap = min(cap, maxMessageBytes)
        let encoder = JSONEncoder()
        var next = Delta(want: want, fc: fc > 0 ? fc : nil, fk: secretTarget && fk > 0 ? fk : nil)
        var messages: [Data] = [], oversized: Set<String> = []
        // false is one byte longer than true; budget every chunk for the final form.
        func encode(_ d: Delta) -> Data? { try? encoder.encode(d) }
        func finish(more: Bool) {
            guard !next.g.isEmpty || !next.i.isEmpty || !next.want.isEmpty || next.fc != nil || next.fk != nil else { return }
            next.more = more && (messages.count + 1) % maxBatchMessages != 0
            if let bytes = encode(next), bytes.count <= cap { messages.append(bytes) }
            next = Delta()
        }
        func append(_ update: (inout Delta) -> Void, id: String) {
            var trial = next
            update(&trial)
            if let bytes = encode(trial), bytes.count <= cap { next = trial; return }
            var single = Delta()
            update(&single)
            guard let bytes = encode(single), bytes.count <= cap else { oversized.insert(id); return }
            finish(more: true)
            next = single
        }
        for g in groups { append({ $0.g.append(g) }, id: g.id) }
        for i in items where !i.secret || secretTarget { append({ $0.i.append(i) }, id: i.id) }
        if !next.g.isEmpty || !next.i.isEmpty || !next.want.isEmpty || next.fc != nil || next.fk != nil { finish(more: false) }
        return (messages, oversized)
    }
}

private protocol PinSyncRecord {
    var id: String { get }
    var rev: Int64 { get }
    var del: Bool { get }
    var version: PinSyncCore.Version { get }
}

extension PinGroup: PinSyncRecord {
    var contentHash: String {
        let ns = PinSyncCore.ns
        return PinSyncCore.hash("g\n\(PinSyncCore.bit(del))\n\(ns(name))\n\(ns(color))\n\(ord)\n")
    }
    var version: PinSyncCore.Version { .init(rev: rev, by: by, ch: contentHash) }
}

extension PinItem: PinSyncRecord {
    var contentHash: String {
        let ns = PinSyncCore.ns, bit = PinSyncCore.bit
        return PinSyncCore.hash("i\n\(bit(del))\n\(bit(secret))\n\(ns(gid))\n\(ns(title))\n\(ns(text))\n\(ns(src ?? ""))\n\(cat)\n\(ord)\n")
    }
    var version: PinSyncCore.Version { .init(rev: rev, by: by, ch: contentHash) }
}
