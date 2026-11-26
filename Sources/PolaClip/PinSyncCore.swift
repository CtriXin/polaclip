import CryptoKit
import Foundation

/// PinSync v1 — cross-device permanent-pin synchronisation records, merge
/// engine, bulk-delete gate, wire messages and the `.pcvault` encrypted
/// export format (PROTOCOL_V3 §18). Platform-neutral, pure logic: the Go
/// reference (relay/internal/pinsync/pinsync.go) is canonical; every
/// observable result is locked by spec/pin-sync-vectors.json.
enum PinSyncCore {
    static let version = 1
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
    static let gateMinDeletes = 5
    static let gatePercent = 25
    /// Inner-frame sizes a PinSync message is padded to (§18.2).
    static let textBuckets = [256, 1024, 4096, 16_384, 65_536, 262_144]

    // `.pcvault` (§18.13)
    static let vaultFormat = "pcvault"
    static let vaultKDF = "PBKDF2-SHA256"
    static let vaultAAD = "PCVAULT1"
    static let vaultIterations = 600_000
    static let vaultMaxIterations = 10_000_000

    // MARK: - Records (§18.3)

    /// A custom group. Member order mirrors the wire order.
    struct Group: Codable, Equatable {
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
    struct Item: Codable, Equatable {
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
    }

    static func sorted(_ s: State) -> State {
        State(g: s.g.sorted { $0.id < $1.id }, i: s.i.sorted { $0.id < $1.id })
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

    /// The rev a device assigns to its own write (§18.3).
    static func localRev(nowMS: Int64, oldRev: Int64) -> Int64 {
        oldRev + 1 > nowMS ? oldRev + 1 : nowMS
    }

    // MARK: - Digest (§18.7)

    /// Sorted canonical lines of one scope, each WITHOUT a trailing "\n".
    /// Scope "c" = every group + items with secret=false; "k" = secret items.
    static func digestLines(_ s: State, scope: String) -> [String] {
        var out: [String] = []
        func line(_ t: String, _ id: String, _ rev: Int64, _ by: String, _ del: Bool) {
            out.append("\(t)\t\(id)\t\(rev)\t\(by)\t\(del ? 1 : 0)")
        }
        if scope == scopeCommon {
            for g in s.g { line("g", g.id, g.rev, g.by, g.del) }
        }
        for it in s.i where it.secret == (scope == scopeSecret) {
            line("i", it.id, it.rev, it.by, it.del)
        }
        return out.sorted()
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

    /// Applies incoming records with the §18.5 rules, in order:
    /// validate → scope → future-clock guard → secret immutability → LWW.
    /// No normalization and no bulk-delete gating.
    @discardableResult
    static func merge(_ local: State, _ incoming: State, nowMS: Int64, kEnabled: Bool) -> (State, [Drop]) {
        var gm = Dictionary(uniqueKeysWithValues: local.g.map { ($0.id, $0) })
        var im = Dictionary(uniqueKeysWithValues: local.i.map { ($0.id, $0) })
        var drops: [Drop] = []
        for g in incoming.g {
            switch true {
            case !valid(g): drops.append(Drop(type: "g", id: g.id, reason: "invalid")); continue
            case g.rev > nowMS + futureSkewMS: drops.append(Drop(type: "g", id: g.id, reason: "future_rev")); continue
            default: break
            }
            if let l = gm[g.id] {
                if newer(revA: g.rev, byA: g.by, revB: l.rev, byB: l.by) { gm[g.id] = g }
            } else { gm[g.id] = g }
        }
        for it in incoming.i {
            switch true {
            case !valid(it): drops.append(Drop(type: "i", id: it.id, reason: "invalid")); continue
            case it.secret && !kEnabled: drops.append(Drop(type: "i", id: it.id, reason: "scope_disabled")); continue
            case it.rev > nowMS + futureSkewMS: drops.append(Drop(type: "i", id: it.id, reason: "future_rev")); continue
            default: break
            }
            if let l = im[it.id] {
                if l.secret != it.secret {
                    drops.append(Drop(type: "i", id: it.id, reason: "secret_changed")); continue
                }
                if newer(revA: it.rev, byA: it.by, revB: l.rev, byB: l.by) { im[it.id] = it }
            } else { im[it.id] = it }
        }
        let out = State(g: gm.values.sorted { $0.id < $1.id }, i: im.values.sorted { $0.id < $1.id })
        return (out, drops)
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
        struct K: Hashable { var secret: Bool; var gid: String; var text: String }
        var winner: [K: Int] = [:]
        var synth: [Item] = []
        for idx in s.i.indices {
            let it = s.i[idx]
            if it.del { continue }
            let k = K(secret: it.secret, gid: it.gid, text: it.text)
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

    /// §18.6 N2: per scope keep only the max tombstones with the largest
    /// (rev, by, id); the rest are removed outright. Returns the removed
    /// "type\tid" keys, sorted.
    @discardableResult
    static func trimTombstones(_ s: inout State, max: Int = maxTombstones) -> [String] {
        s = sorted(s)
        var removed = Set<String>()
        for scope in [scopeCommon, scopeSecret] {
            struct T { var typ, id, by: String; var rev: Int64 }
            var ts: [T] = []
            if scope == scopeCommon {
                for g in s.g where g.del { ts.append(T(typ: "g", id: g.id, by: g.by, rev: g.rev)) }
            }
            for it in s.i where it.del && it.secret == (scope == scopeSecret) {
                ts.append(T(typ: "i", id: it.id, by: it.by, rev: it.rev))
            }
            guard ts.count > max else { continue }
            ts.sort { x, y in
                if x.rev != y.rev { return x.rev > y.rev }
                if x.by != y.by { return x.by > y.by }
                if x.id != y.id { return x.id > y.id }
                return x.typ > y.typ
            }
            for t in ts[max...] { removed.insert("\(t.typ)\t\(t.id)") }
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
        var deletions = 0     // D: local live items the batch would tombstone
        var triggered = false // gate fired: those tombstones are quarantined
        var quarantined: [Item] = []
    }

    /// Applies one incoming delta batch end to end: merge with the
    /// bulk-delete gate, then normalize.
    static func applyBatch(local: State, _ incoming: State, nowMS: Int64, kEnabled: Bool) -> BatchResult {
        var (merged, drops) = merge(local, incoming, nowMS: nowMS, kEnabled: kEnabled)
        var res = BatchResult(drops: drops)
        let after = Dictionary(uniqueKeysWithValues: merged.i.map { ($0.id, $0) })
        var killed: [Item] = []
        for it in local.i where !it.del {
            res.live += 1
            if let a = after[it.id], a.del { killed.append(a) }
        }
        res.deletions = killed.count
        res.triggered = gateTriggered(live: res.live, deletions: res.deletions)
        if res.triggered {
            // Re-merge without the quarantined tombstones.
            let hold = Set(killed.map(\.id))
            var kept = State(g: incoming.g)
            for it in incoming.i where !(it.del && hold.contains(it.id)) {
                kept.i.append(it)
            }
            (merged, _) = merge(local, kept, nowMS: nowMS, kEnabled: kEnabled)
            res.quarantined = killed.sorted { $0.id < $1.id }
        }
        res.state = normalize(merged)
        return res
    }

    // MARK: - Wire messages (§18.8)

    /// `{"v":1,"t":"digest","sc":{"c":{n,h}[,"k":{…}]}}` — k omitted when the
    /// secret scope is not enabled.
    static func digestMessage(_ s: State, kEnabled: Bool) -> String {
        let c = digest(s, scope: scopeCommon)
        var out = "{\"v\":1,\"t\":\"digest\",\"sc\":{\"c\":{\"n\":\(c.n),\"h\":\"\(c.h)\"}"
        if kEnabled {
            let k = digest(s, scope: scopeSecret)
            out += ",\"k\":{\"n\":\(k.n),\"h\":\"\(k.h)\"}"
        }
        return out + "}}"
    }

    /// `{"v":1,"t":"index","s":"<scope>","g":[[id,rev,by,del],…],"i":[…]}` —
    /// tuples sorted by id.
    static func indexMessage(_ s: State, scope: String) -> String {
        let ss = sorted(s)
        var out = "{\"v\":1,\"t\":\"index\",\"s\":\(V3.jsonString(scope)),\"g\":["
        if scope == scopeCommon {
            out += ss.g.map { "[\(V3.jsonString($0.id)),\($0.rev),\(V3.jsonString($0.by)),\($0.del ? 1 : 0)]" }.joined(separator: ",")
        }
        out += "],\"i\":["
        out += ss.i.filter { $0.secret == (scope == scopeSecret) }
            .map { "[\(V3.jsonString($0.id)),\($0.rev),\(V3.jsonString($0.by)),\($0.del ? 1 : 0)]" }
            .joined(separator: ",")
        return out + "]}"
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

    /// `{"v":1,"t":"delta","g":[…],"i":[…],"want":{"g":[…],"i":[…]},"more":b}`.
    static func deltaMessage(g: [Group] = [], i: [Item] = [],
                             wantG: [String] = [], wantI: [String] = [], more: Bool = false) -> String {
        "{\"v\":1,\"t\":\"delta\",\"g\":[\(g.map(jsonGroup).joined(separator: ","))],"
            + "\"i\":[\(i.map(jsonItem).joined(separator: ","))],"
            + "\"want\":{\"g\":[\(wantG.map(V3.jsonString).joined(separator: ","))],"
            + "\"i\":[\(wantI.map(V3.jsonString).joined(separator: ","))]},\"more\":\(more)}"
    }

    /// The padded inner-frame size for an unpadded inner of n bytes, or 0
    /// when it exceeds the largest bucket (§18.2).
    static func bucket(_ n: Int) -> Int {
        textBuckets.first { n <= $0 } ?? 0
    }

    /// Chunk record lists so every delta body stays under maxMessageBytes.
    /// Returns [(groups, items)] where each element fills one message.
    static func chunkDelta(g: [Group], i: [Item], wantG: [String] = [], wantI: [String] = []) -> [Data] {
        var bodies: [Data] = []
        var gg = g, ii = i
        var first = true
        while !gg.isEmpty || !ii.isEmpty || first {
            var takeG: [Group] = []
            var takeI: [Item] = []
            // Greedily move records until the body would exceed the cap.
            while let next = gg.first {
                let trial = deltaMessage(g: takeG + [next], i: takeI,
                                         wantG: wantG, wantI: wantI, more: true)
                if !takeG.isEmpty || !takeI.isEmpty, trial.utf8.count > maxMessageBytes { break }
                if trial.utf8.count > maxMessageBytes { takeG.append(next); gg.removeFirst(); break }
                takeG.append(next); gg.removeFirst()
            }
            while let next = ii.first {
                let trial = deltaMessage(g: takeG, i: takeI + [next],
                                         wantG: wantG, wantI: wantI, more: true)
                if !takeI.isEmpty, trial.utf8.count > maxMessageBytes { break }
                if trial.utf8.count > maxMessageBytes { takeI.append(next); ii.removeFirst(); break }
                takeI.append(next); ii.removeFirst()
            }
            let more = !gg.isEmpty || !ii.isEmpty
            bodies.append(Data(deltaMessage(g: takeG, i: takeI, wantG: wantG, wantI: wantI, more: more).utf8))
            first = false
        }
        return bodies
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
        let dec = JSONDecoder()
        if let arr = o["g"], let d = try? JSONSerialization.data(withJSONObject: arr),
           let g = try? dec.decode([Group].self, from: d) { s.g = g }
        if let arr = o["i"], let d = try? JSONSerialization.data(withJSONObject: arr),
           let i = try? dec.decode([Item].self, from: d) { s.i = i }
        return s
    }

    /// Index tuples → the "type id" lines a peer lists for a scope.
    static func indexEntries(_ o: [String: Any]) -> (scope: String, g: [[Any]], i: [[Any]])? {
        guard let s = o["s"] as? String, let g = o["g"] as? [[Any]], let i = o["i"] as? [[Any]] else { return nil }
        return (s, g, i)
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
    struct VaultPlain: Codable, Equatable {
        var v: Int
        var exported_at: Int64
        var sc: [String]
        var g: [Group]
        var i: [Item]
    }

    enum VaultError: Error, Equatable {
        case format, auth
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
        let payload = try JSONEncoder().encode(plain)
        return try sealVault(password: vaultPassword(passphrase), salt: V3.random(16),
                             nonce: V3.random(12), plaintext: payload)
    }

    /// Parses and decrypts a `.pcvault` with the §18.13 reader rules: exactly
    /// the seven members, v = 1, 600000 ≤ iterations ≤ 10000000, strict
    /// base64url, salt 16 / nonce 12 / payload ≥ 16 bytes.
    static func openVault(_ file: Data, password: Data) throws -> Data {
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
}
