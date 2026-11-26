import CryptoKit
import Foundation

/// PinSync v2 — cross-device permanent-pin synchronisation records, merge
/// engine, bulk-delete gate, wire messages and the `.pcvault` encrypted
/// export format (PROTOCOL_V3 §18). Platform-neutral, pure logic: the Go
/// reference (relay/internal/pinsync/pinsync.go) is canonical; every
/// observable result is locked by spec/pin-sync-vectors.json.
enum PinSyncCore {
    static let version = 2
    static let maxItems = 400
    static let maxGroups = 12
    static let maxTombstones = 500
    static let maxItemTextBytes = 65_536
    static let maxTitleBytes = 256
    static let maxGroupNameBytes = 64
    static let maxSrcBytes = 128
    static let maxMessageBytes = 180_000
    static let futureSkewMS: Int64 = 600_000
    static let maxRev: Int64 = (1 << 53) - 1
    static let groupCommon = "common"
    static let groupSecret = "secret"
    /// `by` of tombstones synthesized by duplicate removal: minimal, owned
    /// by no device, loses every (rev, by) tie against a real writer.
    static let systemBy = String(repeating: "0", count: 32)
    static let scopeCommon = "c"
    static let scopeSecret = "k"
    static let bulkGateWindowMS: Int64 = 600_000
    static let gateMinDeletes = 5
    static let gatePercent = 25
    static let maxBatchMessages = 64
    static let vaultMinPassphraseLength = 8
    static let vaultMaxFileBytes = 64 * 1024 * 1024
    /// Inner-frame sizes a PinSync message is padded to (§18.2).
    static let textBuckets = [256, 1024, 4096, 16_384, 65_536, 262_144]

    /// Remembers records rejected only because the local live-cap was full.
    /// Entries are bound to the peer's scope digest and exact advertised version.
    struct LimitRejectTable {
        private struct Entry { let digest: String; let typ: String; let id: String; let rev: Int64; let by: String; let ch: String }
        private var entries: [String: Entry] = [:]
        mutating func record(peer: String, scopeDigest: String, typ: String, id: String, rev: Int64, by: String, ch: String) {
            entries["\(peer)\u{0}\(typ)\u{0}\(id)"] = Entry(digest: scopeDigest, typ: typ, id: id, rev: rev, by: by, ch: ch)
        }
        mutating func isSuppressed(peer: String, scopeDigest: String, typ: String, id: String, rev: Int64, by: String, ch: String, localLive: Int, maxCap: Int) -> Bool {
            if localLive < maxCap { clear(peer: peer); return false }
            guard let e = entries["\(peer)\u{0}\(typ)\u{0}\(id)"] else { return false }
            return e.digest == scopeDigest && e.rev == rev && e.by == by && e.ch == ch
        }
        mutating func onPeerDigest(_ peer: String, scopeDigest: String) {
            entries = entries.filter { !$0.key.hasPrefix(peer + "\u{0}") || $0.value.digest == scopeDigest }
        }
        mutating func clear(peer: String) { entries = entries.filter { !$0.key.hasPrefix(peer + "\u{0}") } }
        mutating func clearAll() { entries.removeAll() }
    }

    // `.pcvault` (§18.13)
    static let vaultFormat = "pcvault"
    static let vaultKDF = "PBKDF2-SHA256"
    static let vaultAAD = "PCVAULT1"
    static let vaultIterations = 600_000
    static let vaultMaxIterations = 2_000_000

    // MARK: - Records (§18.3)

    /// A custom group. Member order mirrors the wire order.
    struct Group: Codable, Equatable, Sendable {
        var id = ""
        var rev: Int64 = 0
        var by = ""
        var del = false
        var name = ""
        var color = ""
        var ord: Int64 = 0
    }

    /// A pinned item. `secret` is immutable for an id; `cat` (creation ms)
    /// is written once and carried by every later version.
    struct Item: Codable, Equatable, Sendable {
        var id = ""
        var rev: Int64 = 0
        var by = ""
        var del = false
        var gid = ""
        var title = ""
        var text = ""
        var secret = false
        var src = ""
        var cat: Int64 = 0
        var ord: Int64 = 0
    }

    /// The replica: every known group and item, tombstones included.
    /// Arrays are kept sorted by id ascending (§18.4).
    struct State: Equatable, Codable {
        var g: [Group] = []
        var i: [Item] = []
        var floorC: Int64 = 0
        var floorK: Int64 = 0

        init(g: [Group] = [], i: [Item] = [], floorC: Int64 = 0, floorK: Int64 = 0) {
            self.g = g; self.i = i; self.floorC = floorC; self.floorK = floorK
        }
        private enum CodingKeys: String, CodingKey { case g, i, floorC = "fc", floorK = "fk" }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            g = try c.decodeIfPresent([Group].self, forKey: .g) ?? []
            i = try c.decodeIfPresent([Item].self, forKey: .i) ?? []
            floorC = try c.decodeIfPresent(Int64.self, forKey: .floorC) ?? 0
            floorK = try c.decodeIfPresent(Int64.self, forKey: .floorK) ?? 0
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(g, forKey: .g)
            try c.encode(i, forKey: .i)
            if floorC != 0 { try c.encode(floorC, forKey: .floorC) }
            if floorK != 0 { try c.encode(floorK, forKey: .floorK) }
        }

        func floor(_ scope: String) -> Int64 { scope == scopeSecret ? floorK : floorC }
        mutating func setFloor(_ scope: String, _ value: Int64) {
            if scope == scopeSecret { floorK = value } else { floorC = value }
        }
    }

    static func sorted(_ s: State) -> State {
        State(g: s.g.sorted { $0.id < $1.id }, i: s.i.sorted { $0.id < $1.id }, floorC: s.floorC, floorK: s.floorK)
    }

    /// `^[0-9a-f]{8}-…-[0-9a-f]{12}$` — lowercase hex UUID shape.
    static func isUUID(_ s: String) -> Bool {
        let u = Array(s.utf8)
        guard u.count == 36 else { return false }
        for (i, c) in u.enumerated() {
            if i == 8 || i == 13 || i == 18 || i == 23 {
                if c != 45 { return false }
            } else if !(c >= 48 && c <= 57) && !(c >= 97 && c <= 102) {
                return false
            }
        }
        return true
    }

    static func isBy(_ s: String) -> Bool { V3.isHex32(s) }

    private static func textOK(_ s: String, _ lo: Int, _ hi: Int) -> Bool {
        let n = s.utf8.count
        return n >= lo && n <= hi
    }

    private static func headOK(id: String, rev: Int64, by: String) -> Bool {
        isUUID(id) && rev >= 1 && rev <= maxRev && isBy(by)
    }

    private static let colorOK = try! NSRegularExpression(pattern: "^#[0-9A-F]{6}$")

    static func valid(_ g: Group) -> Bool {
        guard headOK(id: g.id, rev: g.rev, by: g.by) else { return false }
        if g.del { return g.name.isEmpty && g.color.isEmpty && g.ord == 0 }
        return textOK(g.name, 1, maxGroupNameBytes)
            && colorOK.firstMatch(in: g.color, range: NSRange(g.color.startIndex..., in: g.color)) != nil
            && g.ord >= 0 && g.ord <= maxRev
    }

    static func valid(_ it: Item) -> Bool {
        guard headOK(id: it.id, rev: it.rev, by: it.by) else { return false }
        if it.del {
            return it.gid.isEmpty && it.title.isEmpty && it.text.isEmpty
                && it.src.isEmpty && it.cat == 0 && it.ord == 0
        }
        if it.gid != groupCommon && it.gid != groupSecret && !isUUID(it.gid) { return false }
        if it.gid == groupSecret && !it.secret { return false }
        return textOK(it.title, 0, maxTitleBytes) && textOK(it.text, 1, maxItemTextBytes)
            && textOK(it.src, 0, maxSrcBytes) && it.cat >= 0 && it.cat <= maxRev
            && it.ord >= 0 && it.ord <= maxRev
    }

    /// Whether (revA, byA) beats (revB, byB): higher rev, then larger by (§18.5).
    static func newer(revA: Int64, byA: String, revB: Int64, byB: String) -> Bool {
        revA != revB ? revA > revB : byA > byB
    }

    static func newer(revA: Int64, byA: String, chA: String, revB: Int64, byB: String, chB: String) -> Bool {
        if revA != revB { return revA > revB }
        if !byA.utf8.elementsEqual(byB.utf8) { return byB.utf8.lexicographicallyPrecedes(byA.utf8) }
        return chB.utf8.lexicographicallyPrecedes(chA.utf8)
    }

    private static func ns(_ s: String) -> String { "\(s.utf8.count):\(s)" }
    static func contentHash(_ g: Group) -> String {
        let p = "g\n\(g.del ? 1 : 0)\n\(ns(g.name))\n\(ns(g.color))\n\(g.ord)\n"
        return V3.b64u(V3.sha256(Data(p.utf8)))
    }
    static func contentHash(_ it: Item) -> String {
        let p = "i\n\(it.del ? 1 : 0)\n\(it.secret ? 1 : 0)\n\(ns(it.gid))\n\(ns(it.title))\n\(ns(it.text))\n\(ns(it.src))\n\(it.cat)\n\(it.ord)\n"
        return V3.b64u(V3.sha256(Data(p.utf8)))
    }

    /// The rev a device assigns to its own write (§18.3).
    static func localRev(nowMS: Int64, oldRev: Int64) -> Int64 {
        oldRev + 1 > nowMS ? oldRev + 1 : nowMS
    }

    // MARK: - Digest (§18.7)

    /// Sorted canonical lines of one scope, each WITHOUT a trailing "\n".
    /// Scope "c" = every group + items with secret=false; "k" = secret items.
    static func digestLines(_ s: State, scope: String) -> [String] {
        var out: [String] = []
        func line(_ t: String, _ id: String, _ rev: Int64, _ by: String, _ del: Bool, _ ch: String) {
            out.append("\(t)\t\(id)\t\(rev)\t\(by)\t\(del ? 1 : 0)\t\(ch)")
        }
        if s.floor(scope) > 0 { out.append("f\t\(s.floor(scope))") }
        if scope == scopeCommon {
            for g in s.g { line("g", g.id, g.rev, g.by, g.del, contentHash(g)) }
        }
        for it in s.i where it.secret == (scope == scopeSecret) {
            line("i", it.id, it.rev, it.by, it.del, contentHash(it))
        }
        return out.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
    }

    /// The exact hashed byte string: every line + "\n".
    static func canonical(_ lines: [String]) -> String {
        lines.map { $0 + "\n" }.joined()
    }

    /// (n, h) of one scope.
    static func digest(_ s: State, scope: String) -> (n: Int, h: String) {
        let lines = digestLines(s, scope: scope)
        return (lines.count, V3.b64u(V3.sha256(Data(canonical(lines).utf8))))
    }

    // MARK: - Merge (§18.5)

    /// Why an incoming record was not merged.
    struct Drop: Equatable {
        var type: String // "g" | "i"
        var id: String
        var reason: String // "invalid" | "scope_disabled" | "future_rev" | "secret_changed"
    }

    private static func wins(_ a: Group, over b: Group) -> Bool {
        if a.rev != b.rev || a.by != b.by { return newer(revA: a.rev, byA: a.by, revB: b.rev, byB: b.by) }
        return contentHash(a) > contentHash(b)
    }

    private static func wins(_ a: Item, over b: Item) -> Bool {
        if a.rev != b.rev || a.by != b.by { return newer(revA: a.rev, byA: a.by, revB: b.rev, byB: b.by) }
        return contentHash(a) > contentHash(b)
    }

    private static func enforceCap<Record>(
        _ records: inout [String: Record], limit: Int, deleted: KeyPath<Record, Bool>,
        rev: KeyPath<Record, Int64>, by: KeyPath<Record, String>, hash: (Record) -> String,
        protected: Set<String> = []
    ) -> [String] {
        let live = records.filter { !$0.value[keyPath: deleted] }
        guard live.count > limit else { return [] }
        let ranked = live.map { (id: $0.key, rev: $0.value[keyPath: rev],
                                 by: $0.value[keyPath: by], ch: hash($0.value)) }.sorted { a, b in
            if protected.contains(a.id) != protected.contains(b.id) { return protected.contains(a.id) }
            return (a.rev, a.by, a.ch, a.id) > (b.rev, b.by, b.ch, b.id)
        }
        let evicted = ranked.dropFirst(limit).map(\.id).sorted()
        for id in evicted { records[id] = nil }
        return evicted
    }

    static func validFloor(_ floor: Int64, nowMS: Int64) -> Bool {
        floor >= 0 && floor <= maxRev && floor <= nowMS + futureSkewMS
    }

    /// Reconciles scope floors, validates versions and enforces the live caps.
    /// No normalization and no bulk-delete gating.
    @discardableResult
    static func merge(_ local: State, _ incoming: State, nowMS: Int64, kEnabled: Bool,
                      protected: Set<String> = []) -> (State, [Drop]) {
        var drops: [Drop] = []
        let latest = nowMS + futureSkewMS
        var result = State(floorC: local.floorC, floorK: local.floorK)
        if incoming.floorC > latest {
            drops.append(Drop(type: "f", id: scopeCommon, reason: "future_rev"))
        } else if !validFloor(incoming.floorC, nowMS: nowMS) {
            drops.append(Drop(type: "f", id: scopeCommon, reason: "invalid"))
        } else {
            result.floorC = max(result.floorC, incoming.floorC)
        }
        if incoming.floorK != 0 {
            if !kEnabled {
                drops.append(Drop(type: "f", id: scopeSecret, reason: "scope_disabled"))
            } else if incoming.floorK > latest {
                drops.append(Drop(type: "f", id: scopeSecret, reason: "future_rev"))
            } else if !validFloor(incoming.floorK, nowMS: nowMS) {
                drops.append(Drop(type: "f", id: scopeSecret, reason: "invalid"))
            } else {
                result.floorK = max(result.floorK, incoming.floorK)
            }
        }

        var gm = Dictionary(local.g.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        var incomingGroups = Set<String>()
        for g in incoming.g {
            switch true {
            case !valid(g): drops.append(Drop(type: "g", id: g.id, reason: "invalid")); continue
            case g.rev > latest: drops.append(Drop(type: "g", id: g.id, reason: "future_rev")); continue
            case g.rev <= result.floorC: drops.append(Drop(type: "g", id: g.id, reason: "stale_floor")); continue
            default: break
            }
            incomingGroups.insert(g.id)
            if gm[g.id].map({ wins(g, over: $0) }) ?? true { gm[g.id] = g }
        }

        var im = Dictionary(local.i.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        var incomingItems = Set<String>()
        for it in incoming.i {
            let floor = it.secret ? result.floorK : result.floorC
            let knownSecret = im[it.id]?.secret
            switch true {
            case !valid(it): drops.append(Drop(type: "i", id: it.id, reason: "invalid")); continue
            case it.secret && !kEnabled: drops.append(Drop(type: "i", id: it.id, reason: "scope_disabled")); continue
            case it.rev > latest: drops.append(Drop(type: "i", id: it.id, reason: "future_rev")); continue
            case knownSecret.map({ $0 != it.secret }) ?? false:
                drops.append(Drop(type: "i", id: it.id, reason: "secret_changed")); continue
            case it.rev <= floor: drops.append(Drop(type: "i", id: it.id, reason: "stale_floor")); continue
            default: break
            }
            incomingItems.insert(it.id)
            if im[it.id].map({ wins(it, over: $0) }) ?? true { im[it.id] = it }
        }

        gm = gm.filter { $0.value.rev > result.floorC }
        im = im.filter { $0.value.rev > result.floor($0.value.secret ? scopeSecret : scopeCommon) }

        // Caps are admission limits for incoming new live records. Existing
        // local live records are always preserved, even when they outrank the
        // cap. Updates and winning tombstones for known IDs were applied above.
        let localGroupIDs = Set(local.g.filter { !$0.del }.map(\.id))
        let localItemIDs = Set(local.i.filter { !$0.del }.map(\.id))
        let liveGroupCount = gm.values.filter { !$0.del }.count
        let liveItemCount = im.values.filter { !$0.del }.count
        let newGroups = gm.values.filter { !$0.del && !localGroupIDs.contains($0.id) }
            .sorted { ($0.rev, $0.by, contentHash($0), $0.id) > ($1.rev, $1.by, contentHash($1), $1.id) }
        let newItems = im.values.filter { !$0.del && !localItemIDs.contains($0.id) }
            .sorted { ($0.rev, $0.by, contentHash($0), $0.id) > ($1.rev, $1.by, contentHash($1), $1.id) }
        let acceptedGroupIDs = Set(newGroups.prefix(max(0, maxGroups - (liveGroupCount - newGroups.count))).map(\.id))
        let acceptedItemIDs = Set(newItems.prefix(max(0, maxItems - (liveItemCount - newItems.count))).map(\.id))
        var limitDrops: [Drop] = []
        for id in newGroups.map(\.id) where !acceptedGroupIDs.contains(id) {
            gm[id] = nil
            if incomingGroups.contains(id) { limitDrops.append(Drop(type: "g", id: id, reason: "limit_exceeded")) }
        }
        for id in newItems.map(\.id) where !acceptedItemIDs.contains(id) {
            im[id] = nil
            if incomingItems.contains(id) { limitDrops.append(Drop(type: "i", id: id, reason: "limit_exceeded")) }
        }
        drops += limitDrops.sorted { ($0.type, $0.id) < ($1.type, $1.id) }
        result.g = Array(gm.values)
        result.i = Array(im.values)
        return (sorted(result), drops)
    }

    // MARK: - Normalization (§18.6)

    /// Clears an item to tombstone form, keeping id and secret.
    static func tombstone(_ it: Item, rev: Int64, by: String) -> Item {
        var t = Item()
        t.id = it.id; t.rev = rev; t.by = by; t.del = true; t.secret = it.secret
        return t
    }

    /// §18.6 N1: among live items with identical (secret, gid, text) the
    /// smallest id survives; every other becomes a tombstone
    /// {rev = max(winner.rev, loser.rev)+1, by = SystemBy}. Returns the
    /// synthesized tombstones sorted by id.
    @discardableResult
    static func dedup(_ s: inout State) -> [Item] {
        s = sorted(s)
        struct K: Hashable { var secret: Bool; var gid: String; var text: Data }
        var winner: [K: Int] = [:]
        var synth: [Item] = []
        for idx in s.i.indices {
            let it = s.i[idx]
            if it.del { continue }
            let k = K(secret: it.secret, gid: it.gid, text: Data(it.text.utf8))
            if let w = winner[k] {
                let t = tombstone(it, rev: max(s.i[w].rev, it.rev) + 1, by: systemBy)
                s.i[idx] = t
                synth.append(t)
            } else {
                winner[k] = idx
            }
        }
        return synth
    }

    /// §18.6 N2: advance each scope's floor to the largest evicted
    /// tombstone revision, then remove covered tombstones and promote live records.
    /// Returns the removed "type\tid" keys, sorted.
    @discardableResult
    static func trimTombstones(_ s: inout State, max: Int = maxTombstones) -> [String] {
        s = sorted(s)
        var removed = Set<String>()
        for scope in [scopeCommon, scopeSecret] {
            struct T { var typ, id: String; var rev: Int64 }
            var ts: [T] = []
            if scope == scopeCommon {
                for g in s.g where g.del { ts.append(T(typ: "g", id: g.id, rev: g.rev)) }
            }
            for it in s.i where it.del && it.secret == (scope == scopeSecret) {
                ts.append(T(typ: "i", id: it.id, rev: it.rev))
            }
            var floor = s.floor(scope)
            if ts.count > max {
                // Only the cutoff revision matters. Every tombstone tied at
                // that revision is covered, regardless of writer or ID.
                let revisions = ts.map(\.rev).sorted(by: >)
                floor = Swift.max(floor, revisions[max])
            }
            guard floor > 0 else { continue }
            s.setFloor(scope, floor)
            for t in ts where t.rev <= floor { removed.insert("\(t.typ)\t\(t.id)") }
            guard floor < maxRev else { continue }
            if scope == scopeCommon {
                for idx in s.g.indices where !s.g[idx].del && s.g[idx].rev <= floor {
                    s.g[idx].rev = floor + 1
                    s.g[idx].by = systemBy
                }
            }
            for idx in s.i.indices where !s.i[idx].del && s.i[idx].rev <= floor
                && s.i[idx].secret == (scope == scopeSecret) {
                s.i[idx].rev = floor + 1
                s.i[idx].by = systemBy
            }
        }
        s.g.removeAll { removed.contains("g\t\($0.id)") }
        s.i.removeAll { removed.contains("i\t\($0.id)") }
        return removed.sorted()
    }

    /// Runs N1 then N2.
    static func normalize(_ s: State) -> State {
        var out = s
        dedup(&out)
        trimTombstones(&out)
        return out
    }

    /// §18.6 N3 (a read-time view, never written back): a live item whose
    /// gid is not a built-in and names no live group shows in "common".
    static func effectiveGid(_ s: State, _ it: Item) -> String {
        if it.gid == groupCommon || it.gid == groupSecret { return it.gid }
        for g in s.g where g.id == it.gid && !g.del { return it.gid }
        return groupCommon
    }

    // MARK: - Scope move (§18.4)

    /// Changing `secret` re-IDs the item: the old id is tombstoned in the old
    /// scope and a new record appears in the new scope, both at
    /// rev = LocalRev(now, old.rev) written by self.
    static func moveScope(old: Item, newID: String, toGid: String, toSecret: Bool,
                          nowMS: Int64, selfBy: String) -> (Item, Item) {
        let rev = localRev(nowMS: nowMS, oldRev: old.rev)
        var created = old
        created.id = newID; created.rev = rev; created.by = selfBy
        created.gid = toGid; created.secret = toSecret
        return (tombstone(old, rev: rev, by: selfBy), created)
    }

    // MARK: - Bulk-delete gate (§18.9)

    /// D > max(5, 25% of L), in integers.
    static func gateTriggered(live: Int, deletions: Int) -> Bool {
        deletions > gateMinDeletes && deletions * 100 > live * gatePercent
    }

    struct BatchResult {
        var state = State()
        var drops: [Drop] = []
        var live = 0          // L: local live items before the batch
        var deletions = 0     // D: local live items removed before normalization
        var triggered = false // gate fired: those tombstones are quarantined
        var quarantined: [Item] = []
        var heldLiveItems: [Item] = []
        var heldFloorC: Int64 = 0
        var heldFloorK: Int64 = 0
    }

    /// Applies one incoming delta batch end to end: merge with the
    /// bulk-delete gate, then normalize.
    static func applyBatch(local: State, _ incoming: State, nowMS: Int64, kEnabled: Bool) -> BatchResult {
        var window: [DeletionEvent] = []
        return applyBatchWindowed(local: local, incoming, nowMS: nowMS, kEnabled: kEnabled, window: &window)
    }

    struct DeletionEvent {
        var atMS: Int64
        var id: String
    }

    static func applyBatchWindowed(local: State, _ incoming: State, nowMS: Int64, kEnabled: Bool,
                                   window: inout [DeletionEvent]) -> BatchResult {
        window.removeAll { $0.atMS < nowMS - bulkGateWindowMS || $0.atMS > nowMS + futureSkewMS }
        var (merged, drops) = merge(local, incoming, nowMS: nowMS, kEnabled: kEnabled)
        var res = BatchResult(drops: drops)
        let after = Dictionary(uniqueKeysWithValues: merged.i.map { ($0.id, $0) })
        let live = Set(local.i.lazy.filter { !$0.del }.map(\.id))
        var deleted = Set<String>()
        var killed: [Item] = []
        for it in local.i where !it.del && after[it.id]?.del != false {
            deleted.insert(it.id)
            let scope = it.secret ? scopeSecret : scopeCommon
            let floor = merged.floor(scope)
            let covered = floor > local.floor(scope) && it.rev <= floor
            if covered {
                if it.secret { res.heldFloorK = floor } else { res.heldFloorC = floor }
            }
            if let tomb = after[it.id] { killed.append(tomb) }
            else if covered { killed.append(tombstone(it, rev: floor, by: systemBy)) }
        }
        let recent = Set(window.map(\.id)).subtracting(live).count
        res.live = live.count
        res.deletions = deleted.count
        res.triggered = !deleted.isEmpty && gateTriggered(live: live.count + recent, deletions: deleted.count + recent)
        if res.triggered {
            var kept = incoming
            kept.i.removeAll { $0.del && deleted.contains($0.id) }
            if res.heldFloorC > 0 { kept.floorC = local.floorC }
            if res.heldFloorK > 0 { kept.floorK = local.floorK }
            (merged, _) = merge(local, kept, nowMS: nowMS, kEnabled: kEnabled, protected: live)
            let protectedIDs = Set(merged.i.map(\.id))
            res.heldLiveItems = after.values.filter { !$0.del && !protectedIDs.contains($0.id) }.sorted { $0.id < $1.id }
            res.quarantined = killed.sorted { $0.id < $1.id }
        } else {
            window += deleted.sorted().map { DeletionEvent(atMS: nowMS, id: $0) }
            res.heldFloorC = 0
            res.heldFloorK = 0
        }
        res.state = normalize(merged)
        return res
    }

    // MARK: - Wire messages (§18.8)

    /// `{"v":2,"t":"digest","sc":{"c":{n,h}[,"k":{…}]}}` — k omitted when the
    /// secret scope is not enabled.
    static func digestMessage(_ s: State, kEnabled: Bool) -> String {
        let c = digest(s, scope: scopeCommon)
        var out = "{\"v\":\(version),\"t\":\"digest\",\"sc\":{\"c\":{\"n\":\(c.n),\"h\":\"\(c.h)\"}"
        if kEnabled {
            let k = digest(s, scope: scopeSecret)
            out += ",\"k\":{\"n\":\(k.n),\"h\":\"\(k.h)\"}"
        }
        return out + "}}"
    }

    /// `{"v":2,"t":"index","s":"<scope>","g":[[id,rev,by,del],…],"i":[…]}` —
    /// tuples sorted by id.
    static func indexMessage(_ s: State, scope: String) -> String {
        let ss = sorted(s)
        var out = "{\"v\":\(version),\"t\":\"index\",\"s\":\(V3.jsonString(scope)),\"g\":["
        if scope == scopeCommon {
            out += ss.g.map { "[\(V3.jsonString($0.id)),\($0.rev),\(V3.jsonString($0.by)),\($0.del ? 1 : 0),\"\(contentHash($0))\"]" }.joined(separator: ",")
        }
        out += "],\"i\":["
        out += ss.i.filter { $0.secret == (scope == scopeSecret) }
            .map { "[\(V3.jsonString($0.id)),\($0.rev),\(V3.jsonString($0.by)),\($0.del ? 1 : 0),\"\(contentHash($0))\"]" }
            .joined(separator: ",")
        return out + "],\"f\":\(s.floor(scope))}"
    }

    private static func jsonGroup(_ g: Group) -> String {
        "{\"id\":\(V3.jsonString(g.id)),\"rev\":\(g.rev),\"by\":\(V3.jsonString(g.by)),\"del\":\(g.del),"
            + "\"name\":\(V3.jsonString(g.name)),\"color\":\(V3.jsonString(g.color)),\"ord\":\(g.ord)}"
    }

    private static func jsonItem(_ i: Item) -> String {
        "{\"id\":\(V3.jsonString(i.id)),\"rev\":\(i.rev),\"by\":\(V3.jsonString(i.by)),\"del\":\(i.del),"
            + "\"gid\":\(V3.jsonString(i.gid)),\"title\":\(V3.jsonString(i.title)),\"text\":\(V3.jsonString(i.text)),"
            + "\"secret\":\(i.secret),\"src\":\(V3.jsonString(i.src)),\"cat\":\(i.cat),\"ord\":\(i.ord)}"
    }

    /// `{"v":2,"t":"delta","g":[…],"i":[…],"want":{"g":[…],"i":[…]},"more":b}`.
    static func deltaMessage(g: [Group] = [], i: [Item] = [],
                             wantG: [String] = [], wantI: [String] = [], more: Bool = false,
                             floorC: Int64 = 0, floorK: Int64 = 0, peerK: Bool = false) -> String {
        let items = peerK ? i : i.filter { !$0.secret }
        var body = "{\"v\":\(version),\"t\":\"delta\",\"g\":[\(g.map(jsonGroup).joined(separator: ","))],"
            + "\"i\":[\(items.map(jsonItem).joined(separator: ","))],"
            + "\"want\":{\"g\":[\(wantG.map(V3.jsonString).joined(separator: ","))],"
            + "\"i\":[\(wantI.map(V3.jsonString).joined(separator: ","))]},\"more\":\(more)"
        if floorC > 0 { body += ",\"fc\":\(floorC)" }
        if peerK, floorK > 0 { body += ",\"fk\":\(floorK)" }
        return body + "}"
    }

    /// The padded inner-frame size for an unpadded inner of n bytes, or 0
    /// when it exceeds the largest bucket (§18.2).
    static func bucket(_ n: Int) -> Int {
        textBuckets.first { n <= $0 } ?? 0
    }

    /// Chunk record lists so every delta body stays under maxMessageBytes.
    static func chunkDelta(g: [Group], i: [Item], wantG: [String] = [], wantI: [String] = [],
                           floorC: Int64 = 0, floorK: Int64 = 0, peerK: Bool = false) -> [Data] {
        var chunks: [State] = []
        var chunk = State()
        func body(_ chunk: State, at index: Int, more: Bool) -> String {
            deltaMessage(g: chunk.g, i: chunk.i, wantG: index == 0 ? wantG : [],
                         wantI: index == 0 ? wantI : [], more: more,
                         floorC: floorC, floorK: floorK, peerK: peerK)
        }
        func append<Record>(_ record: Record, to key: WritableKeyPath<State, [Record]>) {
            var trial = chunk
            trial[keyPath: key].append(record)
            if body(trial, at: chunks.count, more: false).utf8.count <= maxMessageBytes {
                chunk = trial
                return
            }
            var standalone = State()
            standalone[keyPath: key].append(record)
            guard body(standalone, at: chunks.count + 1, more: false).utf8.count <= maxMessageBytes else { return }
            chunks.append(chunk)
            chunk = standalone
        }
        for group in g { append(group, to: \.g) }
        for item in i where peerK || !item.secret { append(item, to: \.i) }
        chunks.append(chunk)
        return chunks.enumerated().map { index, chunk in
            let more = index + 1 < chunks.count && (index + 1) % maxBatchMessages != 0
            return Data(body(chunk, at: index, more: more).utf8)
        }
    }

    // MARK: - Incoming message dispatch

    /// Parses a raw PinSync message body. Returns nil on any format error.
    static func parseBody(_ data: Data) -> (type: String, object: [String: Any])? {
        guard data.count <= maxMessageBytes, let o = V3.parseObject(data),
              V3.int(o["v"]) == Int64(version), let t = o["t"] as? String else { return nil }
        return (t, o)
    }

    /// Decodes the `g`/`i` arrays of a delta (or quarantined) body.
    static func decodeState(_ o: [String: Any]) -> State {
        var s = State()
        let decoder = JSONDecoder()
        func records<Record: Decodable>(_ type: Record.Type, key: String) -> [Record] {
            guard let array = o[key] as? [Any],
                  let data = try? JSONSerialization.data(withJSONObject: array) else { return [] }
            if let decoded = try? decoder.decode([Record].self, from: data) { return decoded }
            return array.compactMap {
                guard let dictionary = $0 as? [String: Any],
                      let data = try? JSONSerialization.data(withJSONObject: dictionary) else { return nil }
                return try? decoder.decode(type, from: data)
            }
        }
        s.g = records(Group.self, key: "g")
        s.i = records(Item.self, key: "i")
        s.floorC = V3.int(o["fc"]) ?? 0
        s.floorK = V3.int(o["fk"]) ?? 0
        return s
    }

    /// Index tuples → the "type id" lines a peer lists for a scope.
    static func indexEntries(_ o: [String: Any]) -> (scope: String, g: [[Any]], i: [[Any]], floor: Int64)? {
        guard let s = o["s"] as? String, s == scopeCommon || s == scopeSecret,
              let g = o["g"] as? [[Any]], let i = o["i"] as? [[Any]],
              s == scopeCommon || g.isEmpty else { return nil }
        return (s, g, i, V3.int(o["f"]) ?? 0)
    }

    // MARK: - PBKDF2-SHA256 (RFC 8018)

    /// PBKDF2-HMAC-SHA256, pure CryptoKit. `rounds` is clamped to ≥1.
    static func pbkdf2(password: Data, salt: Data, rounds: Int, dkLen: Int) -> Data {
        let rounds = max(1, rounds)
        var out = Data()
        var block: UInt32 = 1
        let key = SymmetricKey(data: password)
        while out.count < dkLen {
            var msg = salt
            var be = block.bigEndian
            msg.append(Data(bytes: &be, count: 4))
            var u = Data(HMAC<SHA256>.authenticationCode(for: msg, using: key))
            var t = u
            for _ in 1..<rounds {
                u = Data(HMAC<SHA256>.authenticationCode(for: u, using: key))
                for j in t.indices { t[j] ^= u[j] }
            }
            out.append(t)
            block &+= 1
        }
        return out.prefix(dkLen)
    }

    // MARK: - `.pcvault` v1 (§18.13)

    /// The decrypted payload: live records only plus scope coverage.
    struct VaultPlain: Codable, Equatable, Sendable {
        var v: Int
        var exported_at: Int64
        var sc: [String]
        var g: [Group]
        var i: [Item]
    }

    enum VaultError: Error, Equatable {
        case format, auth, passphraseTooShort, fileTooLarge, capacity, locked, bulkDelete
    }

    /// NFC-normalized passphrase → UTF-8 bytes.
    static func vaultPassword(_ s: String) -> Data {
        Data(s.precomposedStringWithCanonicalMapping.utf8)
    }

    /// Encrypts plaintext (already-serialized VaultPlain JSON).
    static func sealVault(password: Data, salt: Data, nonce: Data, plaintext: Data,
                          iterations: Int = vaultIterations) throws -> Data {
        guard salt.count == 16, nonce.count == 12 else { throw VaultError.format }
        let key = pbkdf2(password: password, salt: salt, rounds: iterations, dkLen: 32)
        let ct = try V3.gcmSeal(key: key, nonce: nonce, plaintext: plaintext, aad: Data(vaultAAD.utf8))
        let s = "{\"format\":\(V3.jsonString(vaultFormat)),\"v\":1,\"kdf\":\(V3.jsonString(vaultKDF)),"
            + "\"iterations\":\(iterations),\"salt\":\(V3.jsonString(V3.b64u(salt))),"
            + "\"nonce\":\(V3.jsonString(V3.b64u(nonce))),\"payload\":\(V3.jsonString(V3.b64u(ct)))}"
        return Data(s.utf8)
    }

    /// Serializes + encrypts a VaultPlain with fresh random salt & nonce.
    static func exportVault(_ plain: VaultPlain, passphrase: String) throws -> Data {
        guard passphrase.count >= vaultMinPassphraseLength else { throw VaultError.passphraseTooShort }
        let payload = try JSONEncoder().encode(plain)
        return try sealVault(password: vaultPassword(passphrase), salt: V3.random(16),
                             nonce: V3.random(12), plaintext: payload)
    }

    /// Parses and decrypts a `.pcvault` with the §18.13 reader rules: exactly
    /// the seven members, v = 1, 600000 ≤ iterations ≤ 2000000, strict
    /// base64url, salt 16 / nonce 12 / payload ≥ 16 bytes.
    static func openVault(_ file: Data, password: Data) throws -> Data {
        guard file.count <= vaultMaxFileBytes else { throw VaultError.fileTooLarge }
        guard let top = V3.parseObject(file), top.count == 7,
              (top["format"] as? String) == vaultFormat,
              V3.int(top["v"]) == 1,
              (top["kdf"] as? String) == vaultKDF,
              let iter = V3.int(top["iterations"]),
              iter >= Int64(vaultIterations), iter <= Int64(vaultMaxIterations),
              let s = top["salt"] as? String, let salt = V3.b64uDecode(s, length: 16),
              let n = top["nonce"] as? String, let nonce = V3.b64uDecode(n, length: 12),
              let p = top["payload"] as? String, let ct = V3.b64uDecode(p), ct.count >= 16
        else { throw VaultError.format }
        let key = pbkdf2(password: password, salt: salt, rounds: Int(iter), dkLen: 32)
        do {
            return try V3.gcmOpen(key: key, nonce: nonce, sealed: ct, aad: Data(vaultAAD.utf8))
        } catch { throw VaultError.auth }
    }

    /// Decrypt + decode the VaultPlain payload.
    static func importVault(_ file: Data, passphrase: String) throws -> VaultPlain {
        let plain = try openVault(file, password: vaultPassword(passphrase))
        do { return try JSONDecoder().decode(VaultPlain.self, from: plain) }
        catch { throw VaultError.format }
    }

    static func readVaultFile(_ url: URL) throws -> Data {
        let info = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard info.isRegularFile == true, let size = info.fileSize else { throw VaultError.format }
        guard size <= vaultMaxFileBytes else { throw VaultError.fileTooLarge }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let bytes = try file.read(upToCount: vaultMaxFileBytes + 1) ?? Data()
        guard bytes.count <= vaultMaxFileBytes else { throw VaultError.fileTooLarge }
        return bytes
    }

    static func runVaultWork<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await Task.detached(priority: .userInitiated, operation: work).value
    }
}
