import Foundation

// PolaClip iOS 常驻库 (Pinboard) — data model v2.
//
// MAIN APP TARGET ONLY. Nothing in `ios/PolaClip/Pinboard/` is compiled into `PolaClipKeyboard` or
// `PolaClipShare`, nothing here touches the App Group container, and nothing here talks to the network.
// `ios/tests/PinboardTests.swift` asserts all three.
//
// Records are whole-record last-writer-wins, ordered by `(rev, by)`:
//
//     group      {"id":"common|secret|<uuid>","rev":…,"by":"<device>","del":false,"name":"工作","color":"#3D8FFF","ord":3}
//     item       {"id":"<uuid>","rev":…,"by":"…","del":false,"gid":"secret","title":"GitHub PAT","text":"…",
//                 "secret":true,"src":"Safari","cat":1764150000,"ord":1764150000123}
//     tombstone  {"id":"…","rev":…,"by":"…","del":true}          (nothing else survives a delete)
//
// Every field except `id` is read with `decodeIfPresent`, so a vault written by an older or a newer build that
// adds fields still opens. A record without an `id` is a decode failure for the whole snapshot (the vault then
// locks instead of silently dropping it and overwriting the file on the next save).

enum PinboardIDs {
    /// 常用
    static let common = "common"
    /// 密钥 — everything in it is a secret.
    static let secret = "secret"
    static let builtIn = [common, secret]

    static func newID() -> String { UUID().uuidString.lowercased() }
}

/// The 常驻分组 palette (same hex values as macOS / Windows / Android).
enum PinPalette {
    static let cobalt = "#3D8FFF"
    static let vermilion = "#FF5A36"
    static let all: [(name: String, hex: String)] = [
        ("珊瑚", "#FF7A66"), ("朱红", vermilion), ("琥珀", "#F5A623"), ("钴蓝", cobalt),
        ("翡翠", "#2BB673"), ("紫罗兰", "#9B6CFF"), ("石板", "#7A8494"),
    ]
}

struct PinGroup: Codable, Equatable, Identifiable, Hashable {
    var id: String
    var rev: Int64
    var by: String
    var del: Bool
    var name: String
    var color: String
    var ord: Int64

    var isBuiltIn: Bool { PinboardIDs.builtIn.contains(id) }
    var isSecretGroup: Bool { id == PinboardIDs.secret }

    init(id: String, rev: Int64, by: String, del: Bool = false, name: String, color: String, ord: Int64) {
        self.id = id; self.rev = rev; self.by = by; self.del = del; self.name = name; self.color = color; self.ord = ord
    }

    private enum Keys: String, CodingKey { case id, rev, by, del, name, color, ord }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        id = try c.decode(String.self, forKey: .id)
        rev = try c.decodeIfPresent(Int64.self, forKey: .rev) ?? 0
        by = try c.decodeIfPresent(String.self, forKey: .by) ?? ""
        del = try c.decodeIfPresent(Bool.self, forKey: .del) ?? false
        guard !del else {
            // A tombstone is only id / rev / by / del, whatever else the record carried.
            name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
            color = try c.decodeIfPresent(String.self, forKey: .color) ?? ""
            ord = try c.decodeIfPresent(Int64.self, forKey: .ord) ?? 0
            return
        }
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        color = try c.decodeIfPresent(String.self, forKey: .color) ?? PinPalette.cobalt
        ord = try c.decodeIfPresent(Int64.self, forKey: .ord) ?? 0
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(id, forKey: .id)
        try c.encode(rev, forKey: .rev)
        try c.encode(by, forKey: .by)
        try c.encode(del, forKey: .del)
        try c.encode(name, forKey: .name)
        try c.encode(color, forKey: .color)
        try c.encode(ord, forKey: .ord)
    }

    func tombstone(rev: Int64, by: String) -> PinGroup {
        PinGroup(id: id, rev: rev, by: by, del: true, name: "", color: "", ord: 0)
    }
}

struct PinItem: Codable, Equatable, Identifiable, Hashable {
    var id: String
    var rev: Int64
    var by: String
    var del: Bool
    /// Group id (`common` / `secret` / custom uuid).
    var gid: String
    /// 备注名 — shown in clear, never derived from a secret's value.
    var title: String
    var text: String
    var secret: Bool
    /// Where it came from (device / app name), display only.
    var src: String?
    /// Created at, Unix milliseconds.
    var cat: Int64
    /// Sort key, larger = nearer the top.
    var ord: Int64

    init(id: String, rev: Int64, by: String, del: Bool = false, gid: String, title: String, text: String,
         secret: Bool, src: String? = nil, cat: Int64, ord: Int64) {
        self.id = id; self.rev = rev; self.by = by; self.del = del; self.gid = gid; self.title = title
        self.text = text; self.secret = secret; self.src = src; self.cat = cat; self.ord = ord
    }

    private enum Keys: String, CodingKey { case id, rev, by, del, gid, title, text, secret, src, cat, ord }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        id = try c.decode(String.self, forKey: .id)
        rev = try c.decodeIfPresent(Int64.self, forKey: .rev) ?? 0
        by = try c.decodeIfPresent(String.self, forKey: .by) ?? ""
        del = try c.decodeIfPresent(Bool.self, forKey: .del) ?? false
        gid = try c.decodeIfPresent(String.self, forKey: .gid) ?? (del ? "" : PinboardIDs.common)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        // Fail closed: anything filed under 密钥 is a secret even when the flag is missing.
        secret = try c.decodeIfPresent(Bool.self, forKey: .secret) ?? (gid == PinboardIDs.secret)
        let source = try c.decodeIfPresent(String.self, forKey: .src)
        src = source == "" ? nil : source
        cat = try c.decodeIfPresent(Int64.self, forKey: .cat) ?? 0
        ord = try c.decodeIfPresent(Int64.self, forKey: .ord) ?? 0
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(id, forKey: .id)
        try c.encode(rev, forKey: .rev)
        try c.encode(by, forKey: .by)
        try c.encode(del, forKey: .del)
        try c.encode(gid, forKey: .gid)
        try c.encode(title, forKey: .title)
        try c.encode(text, forKey: .text)
        try c.encode(secret, forKey: .secret)
        try c.encode(src ?? "", forKey: .src)
        try c.encode(cat, forKey: .cat)
        try c.encode(ord, forKey: .ord)
    }

    func tombstone(rev: Int64, by: String) -> PinItem {
        PinItem(id: id, rev: rev, by: by, del: true, gid: "", title: "", text: "", secret: secret, src: nil, cat: 0, ord: 0)
    }
}

/// What is sealed into `pinboard2.enc`, and the plaintext payload of a `.pcvault` export.
/// `groups` / `items` carry live records and tombstones (`del: true`) side by side.
struct PinboardSnapshot: Codable, Equatable {
    static let currentVersion = 2

    var v: Int
    var groups: [PinGroup]
    var items: [PinItem]
    var fc: Int64
    var fk: Int64
    var backupScopes: [String]? = nil
    var skippedBackupRecords = 0
    var quarantine: [PinDeleteBatch] = []
    var canonicalRecords = true

    init(v: Int = PinboardSnapshot.currentVersion, groups: [PinGroup] = [], items: [PinItem] = [],
         fc: Int64 = 0, fk: Int64 = 0) {
        self.v = v; self.groups = groups; self.items = items; self.fc = fc; self.fk = fk
    }

    private enum Keys: String, CodingKey { case v, groups, items, fc, fk, quarantine, canonicalRecords }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        v = try c.decodeIfPresent(Int.self, forKey: .v) ?? PinboardSnapshot.currentVersion
        groups = try c.decodeIfPresent([PinGroup].self, forKey: .groups) ?? []
        items = try c.decodeIfPresent([PinItem].self, forKey: .items) ?? []
        fc = try c.decodeIfPresent(Int64.self, forKey: .fc) ?? 0
        fk = try c.decodeIfPresent(Int64.self, forKey: .fk) ?? 0
        guard (0...PinSyncCore.maxInteger).contains(fc), (0...PinSyncCore.maxInteger).contains(fk) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Invalid PinSync floor"))
        }
        quarantine = try c.decodeIfPresent([PinDeleteBatch].self, forKey: .quarantine) ?? []
        canonicalRecords = try c.decodeIfPresent(Bool.self, forKey: .canonicalRecords) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(v, forKey: .v); try c.encode(groups, forKey: .groups); try c.encode(items, forKey: .items)
        try c.encode(canonicalRecords, forKey: .canonicalRecords)
        if fc > 0 { try c.encode(fc, forKey: .fc) }
        if fk > 0 { try c.encode(fk, forKey: .fk) }
        if !quarantine.isEmpty { try c.encode(quarantine, forKey: .quarantine) }
    }

    func floor(_ scope: String) -> Int64 { scope == "k" ? fk : fc }

    var liveGroups: [PinGroup] { groups.filter { !$0.del } }
    var liveItems: [PinItem] { items.filter { !$0.del } }
    var tombstoneCount: Int { groups.filter(\.del).count + items.filter(\.del).count }

    func encoded() throws -> Data {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        return try enc.encode(self)
    }

    /// The `v` of an encoded snapshot without decoding the records (used for the "written by a newer build" lock).
    static func peekVersion(_ json: Data) -> Int? {
        struct Peek: Decodable { let v: Int? }
        guard let p = try? JSONDecoder().decode(Peek.self, from: json) else { return nil }
        return p.v ?? currentVersion
    }
}

struct PinDeleteBatch: Codable, Equatable {
    var name: String
    var records: [PinItem]
    var deferred: PinboardSnapshot? = nil
    var deletionCount: Int? = nil
}

enum PinLWW {
    /// True when `(rev, by)` of `a` beats `b` — the record that wins a whole-record merge.
    static func wins(rev a: Int64, by aBy: String, overRev b: Int64, by bBy: String) -> Bool {
        a != b ? a > b : aBy > bBy
    }

    /// `max(now, old + 1)`, so a local edit always beats the record it replaces even with a slow clock.
    static func nextRev(now: Date, after old: Int64 = 0) -> Int64 {
        max(Int64((now.timeIntervalSince1970 * 1000).rounded()), old + 1)
    }
}

/// base64url without padding — the encoding used across PolaClip (kept local so this folder stays self-contained).
enum PinCodec {
    static func b64u(_ d: Data) -> String {
        d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func fromB64u(_ s: String) -> Data? {
        var t = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        t = t.replacingOccurrences(of: "=", with: "")
        while t.count % 4 != 0 { t.append("=") }
        return Data(base64Encoded: t)
    }
}
