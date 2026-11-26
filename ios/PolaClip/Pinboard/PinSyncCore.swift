import Foundation
import CryptoKit

enum PinSyncCore {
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

    struct Version: Comparable {
        let rev: Int64
        let by: String
        static func < (lhs: Self, rhs: Self) -> Bool { (lhs.rev, lhs.by) < (rhs.rev, rhs.by) }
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

    static func digest(groups: [PinGroup], items: [PinItem], scope: String = "c") -> Digest {
        var lines = groups.filter { scope == "c" && !$0.isBuiltIn }.map { "g\t\($0.id)\t\($0.rev)\t\($0.by)\t\($0.del ? 1 : 0)" }
        lines += items.filter { $0.secret == (scope == "k") }.map { "i\t\($0.id)\t\($0.rev)\t\($0.by)\t\($0.del ? 1 : 0)" }
        lines.sort()
        let canonical = lines.map { $0 + "\n" }.joined()
        return Digest(lines: lines, canonical: canonical,
                      stamp: Stamp(n: lines.count, h: PinCodec.b64u(Data(SHA256.hash(data: Data(canonical.utf8))))) )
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
        var groups: [PinGroup]
        var items: [PinItem]
        var drops: [Drop]
        var quarantined: [PinItem]
    }

    /// §18.9 bulk-delete gate: `deletes > max(5, 25 % of live)` — i.e. `D > 5 AND 100·D > 25·L`.
    static func gate(live: Int, deletes: Int) -> Bool { deletes > 5 && deletes * 100 > live * 25 }

    static func merge(_ local: PinboardSnapshot, _ incoming: PinboardSnapshot, now: Int64, k: Bool,
                      quarantine: [PinItem] = [], gateEnabled: Bool = false) -> MergeResult {
        var groups = Dictionary(local.groups.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let previous = Dictionary(local.items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var items = previous
        var drops: [Drop] = []
        let limit = min(now, maxInteger) + futureSkewMs
        for g in incoming.groups {
            if !valid(g) { drops.append(Drop(type: "g", id: g.id, reason: "invalid")); continue }
            if g.rev > limit { drops.append(Drop(type: "g", id: g.id, reason: "future_rev")); continue }
            if groups[g.id].map({ $0.version < g.version }) ?? true { groups[g.id] = g }
        }
        for i in incoming.items {
            let reason: String?
            if !valid(i) { reason = "invalid" }
            else if i.secret && !k { reason = "scope_disabled" }
            else if i.rev > limit { reason = "future_rev" }
            else if let old = items[i.id], old.secret != i.secret { reason = "secret_changed" }
            else { reason = nil }
            if let reason { drops.append(Drop(type: "i", id: i.id, reason: reason)); continue }
            if i.del && quarantine.contains(where: { $0.id == i.id && $0.version == i.version }) { continue }
            if items[i.id].map({ $0.version < i.version }) ?? true { items[i.id] = i }
        }
        let deletes = items.values.filter { $0.del && previous[$0.id]?.del == false }.sorted { $0.id < $1.id }
        let pending = gateEnabled && gate(live: local.liveItems.count, deletes: deletes.count) ? deletes : []
        for i in pending { items[i.id] = previous[i.id] }
        var gs = groups.values.sorted { $0.id < $1.id }, its = items.values.sorted { $0.id < $1.id }
        normalize(groups: &gs, items: &its)
        return MergeResult(groups: gs, items: its, drops: drops, quarantined: pending)
    }

    private struct DuplicateKey: Hashable { let secret: Bool; let gid: String; let text: Data }

    static func normalize(groups: inout [PinGroup], items: inout [PinItem]) {
        var seen: [DuplicateKey: PinItem] = [:]
        for index in items.indices.sorted(by: { items[$0].id < items[$1].id }) where !items[index].del {
            let item = items[index]
            let key = DuplicateKey(secret: item.secret, gid: item.gid, text: Data(item.text.utf8))
            if let winner = seen[key] {
                let rev = min(maxInteger, max(winner.rev, item.rev) + 1)
                items[index] = item.tombstone(rev: rev, by: systemBy)
            } else { seen[key] = item }
        }
        for secret in [false, true] {
            typealias Tomb = (rev: Int64, by: String, id: String, group: Bool)
            var tombs: [Tomb] = items.filter { $0.del && $0.secret == secret }.map { ($0.rev, $0.by, $0.id, false) }
            if !secret { tombs += groups.filter(\.del).map { ($0.rev, $0.by, $0.id, true) } }
            let trimmed = tombs.sorted { ($0.rev, $0.by, $0.id, $0.group ? 1 : 0) > ($1.rev, $1.by, $1.id, $1.group ? 1 : 0) }.dropFirst(500)
            let removeGroups = Set(trimmed.filter(\.group).map(\.id))
            let removeItems = Set(trimmed.filter { !$0.group }.map(\.id))
            groups.removeAll { $0.del && removeGroups.contains($0.id) }
            items.removeAll { $0.del && removeItems.contains($0.id) }
        }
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

    struct Want: Codable {
        var g: [String] = []
        var i: [String] = []
        var isEmpty: Bool { g.isEmpty && i.isEmpty }
    }

    struct Delta: Encodable {
        let v = 1
        let t = "delta"
        var g: [PinGroup] = []
        var i: [PinItem] = []
        var want = Want()
        var more = true
    }

    static func deltaChunks(groups: [PinGroup], items: [PinItem], want: Want = Want(), cap: Int = maxMessageBytes) -> (messages: [Data], oversized: Set<String>) {
        let cap = min(cap, maxMessageBytes)
        let encoder = JSONEncoder()
        var next = Delta(want: want)
        var messages: [Data] = [], oversized: Set<String> = []
        // false is one byte longer than true; budget every chunk for the final form.
        func encode(_ d: Delta) -> Data? { try? encoder.encode(d) }
        func finish(more: Bool) {
            next.more = more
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
        for i in items { append({ $0.i.append(i) }, id: i.id) }
        if !next.g.isEmpty || !next.i.isEmpty || !next.want.isEmpty { finish(more: false) }
        return (messages, oversized)
    }
}

extension PinGroup { var version: PinSyncCore.Version { .init(rev: rev, by: by) } }
extension PinItem { var version: PinSyncCore.Version { .init(rev: rev, by: by) } }
