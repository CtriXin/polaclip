import Combine
import Foundation

// PolaClip iOS 常驻库 — the persistent, encrypted pinboard (常用 / 密钥 / 自定义分组). MAIN APP TARGET ONLY.
//
// Lock-on-error contract (see PinboardVault.swift): when a vault exists and cannot be opened the store sets
// `isLocked` + `lockReason`, shows nothing, refuses every mutation and never writes the file. The only ways out
// are `retry()`, `restoreBackup(_:)`, `applyImport(_:)` (a `.pcvault`) and `startFresh()`, each an explicit
// user action, and the last three rename the unreadable file aside instead of deleting it.
//
// Every mutation is "copy state → change → save → commit": if the save fails the in-memory state is left as it
// was, so the UI never shows an entry that is not on disk.
//
// Preferences (retention policy, last build) live in the app's own `UserDefaults.standard`. Nothing here reads
// or writes pinboard data to the App Group container. Local erasure also clears shared clipboard history.

@MainActor
final class PinboardStore: ObservableObject {
    nonisolated static let maxItems = 400
    nonisolated static let maxGroups = 12
    nonisolated static let maxTombstones = 500
    nonisolated static let tombstoneMaxAge: TimeInterval = 90 * 86_400
    nonisolated static let maxGroupNameLength = 12
    nonisolated static let commonName = "常用"
    nonisolated static let secretName = "密钥"
    nonisolated static let reservedGroupNames: Set<String> = ["最近", "全部", commonName, secretName]
    nonisolated static let localDeviceKey = "polaclip.pinboard.localDeviceID"
    /// v1 "收藏" only stored clip hashes (never content); it is dropped, not migrated.
    nonisolated static let legacyPinnedKeysKey = "polaclip.pinned.keys"

    enum Outcome: Equatable {
        case saved(PinItem)
        case locked
        case rejected(String)

        var item: PinItem? { if case .saved(let i) = self { return i } else { return nil } }
        var errorMessage: String? {
            switch self {
            case .saved: return nil
            case .locked: return "常驻库已锁定，暂时不能修改"
            case .rejected(let why): return why
            }
        }
    }

    struct ImportSummary: Equatable {
        var added = 0
        var updated = 0
        var unchanged = 0
        var groupsAdded = 0
        var removed = 0
        var skipped = 0

        var message: String { "已导入：新增 \(added) 条 · 更新 \(updated) 条 · 删除 \(removed) 条 · 跳过 \(skipped) 条" }
    }

    struct Diagnostics: Equatable {
        var items: Int
        var secrets: Int
        var groups: Int
        var tombstones: Int
        var status: String
        var keyLocation: String
        var lastSaved: Date?
        var backups: Int

        /// Content-free one-liner for the settings page.
        func line(now: Date = Date()) -> String {
            let saved: String = {
                guard let lastSaved else { return "尚未保存" }
                let f = DateFormatter()
                f.locale = Locale(identifier: "zh_CN")
                f.dateFormat = Calendar.current.isDate(lastSaved, inSameDayAs: now) ? "今天 HH:mm" : "M 月 d 日 HH:mm"
                return f.string(from: lastSaved)
            }()
            return "条目 \(items)（密钥 \(secrets)）· 分组 \(groups) · 状态：\(status) · 上次保存：\(saved) · 本机备份 \(backups) 份"
        }
    }

    private struct State: Equatable {
        var groups: [PinGroup] = []
        var items: [PinItem] = []
        var tombGroups: [PinGroup] = []
        var tombItems: [PinItem] = []
        var quarantine: [PinDeleteBatch] = []
        var fc: Int64 = 0
        var fk: Int64 = 0
    }

    // MARK: Published

    /// Live groups: 常用, 密钥, then custom groups in creation order.
    @Published private(set) var groups: [PinGroup] = []
    /// Live items, newest first.
    @Published private(set) var items: [PinItem] = []
    @Published private(set) var isLocked = false
    @Published private(set) var lockReason: PinboardLockReason?
    @Published private(set) var lastSaved: Date?
    /// A save that failed without locking the vault (transient I/O).
    @Published private(set) var lastError: String?
    /// Set when the retention policy erased the vault during this launch.
    @Published private(set) var launchNotice: String?

    let vault: PinboardVault?
    let currentBuild: String
    /// The sync device id when paired ("" otherwise); used as the `by` of every local edit.
    var syncDeviceID: @MainActor () -> String = { "" }
    var syncTime: (() -> Int64)?
    var onImport: (() -> Void)?
    var onLocalChanges: (([PinGroup], [PinItem]) -> Void)?

    private let sharedDefaults: UserDefaults
    private var state = State()
    private var pinnedTexts: Set<String> = []
    private let prefs: UserDefaults
    private let clock: () -> Date

    /// `vault: nil` keeps everything in memory (previews, the DEBUG demo, tests).
    init(vault: PinboardVault?, prefs: UserDefaults = .standard, sharedDefaults: UserDefaults = PolaClipSharedStore.defaults,
         currentBuild: String = PinboardStore.bundleBuild, clock: @escaping () -> Date = Date.init) {
        self.vault = vault
        self.prefs = prefs
        self.sharedDefaults = sharedDefaults
        self.currentBuild = currentBuild
        self.clock = clock
        bootstrap()
    }

    nonisolated static var bundleBuild: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "dev"
    }

    // MARK: Launch: retention first, then load

    private func bootstrap() {
        prefs.removeObject(forKey: Self.legacyPinnedKeysKey)
        let policy = retentionPolicy
        let lastBuild = prefs.string(forKey: PinboardRetentionPolicy.lastBuildKey)
        if PinboardRetention.shouldEraseAtLaunch(policy: policy, lastBuild: lastBuild, currentBuild: currentBuild) {
            // Before load, so a crash / force-quit launch is covered too.
            vault?.eraseAll()
            PolaClipSharedStore.wipe(defaults: sharedDefaults)
            launchNotice = "已按保留策略「\(policy.title)」在本次启动时清空本机常驻库"
        }
        prefs.set(currentBuild, forKey: PinboardRetentionPolicy.lastBuildKey)
        reload()
    }

    var retentionPolicy: PinboardRetentionPolicy {
        get { PinboardRetentionPolicy(rawValue: prefs.string(forKey: PinboardRetentionPolicy.prefKey) ?? "") ?? .default }
        set {
            objectWillChange.send()
            prefs.set(newValue.rawValue, forKey: PinboardRetentionPolicy.prefKey)
        }
    }

    private func reload() {
        var next = State()
        if let vault {
            do {
                if let snap = try vault.load() {
                    next.groups = snap.liveGroups
                    next.items = snap.liveItems
                    next.tombGroups = snap.groups.filter(\.del)
                    next.tombItems = snap.items.filter(\.del)
                    next.quarantine = snap.quarantine
                    next.fc = snap.fc; next.fk = snap.fk
                    if !snap.canonicalRecords {
                        for n in next.groups.indices where !next.groups[n].isBuiltIn && !PinSyncCore.validAuthor(next.groups[n].by) { next.groups[n].by = localDeviceID }
                        for n in next.items.indices {
                            if !PinSyncCore.validAuthor(next.items[n].by) { next.items[n].by = localDeviceID }
                            if (1..<10_000_000_000).contains(next.items[n].cat) { next.items[n].cat *= 1000 }
                        }
                        for n in next.tombGroups.indices where !PinSyncCore.validAuthor(next.tombGroups[n].by) { next.tombGroups[n].by = localDeviceID }
                        for n in next.tombItems.indices where !PinSyncCore.validAuthor(next.tombItems[n].by) { next.tombItems[n].by = localDeviceID }
                    }
                    lastSaved = PinboardVault.modified(vault.dataURL)
                } else {
                    lastSaved = nil
                }
            } catch let reason as PinboardLockReason {
                lock(reason)
                return
            } catch {
                lock(.io(error.localizedDescription))
                return
            }
        }
        normalize(&next)
        state = next
        isLocked = false
        lockReason = nil
        lastError = nil
        publish()
    }

    private func lock(_ reason: PinboardLockReason) {
        // Nothing of an unreadable vault is shown, and nothing can be added on top of it.
        state = State()
        isLocked = true
        lockReason = reason
        publish()
    }

    private func publish() {
        groups = state.groups
        items = state.items.map { record in
            var view = record
            view.gid = PinSyncCore.effectiveGID(record, groups: state.groups)
            return view
        }
        pinnedTexts = Set(state.items.map(\.text))
    }

    // MARK: Normalisation

    private var by: String {
        let sync = syncDeviceID()
        return sync.isEmpty ? localDeviceID : sync
    }

    /// A random per-install id used as `by` while this phone is not in a sync group. Not a secret.
    private var localDeviceID: String {
        if let id = prefs.string(forKey: Self.localDeviceKey), PinSyncCore.validAuthor(id) { return id }
        let id = PinboardIDs.newID().replacingOccurrences(of: "-", with: "")
        prefs.set(id, forKey: Self.localDeviceKey)
        return id
    }

    private func normalize(_ s: inout State) {
        // The built-in groups always exist. `rev` 0 lets any real edit from any device win.
        if !s.groups.contains(where: { $0.id == PinboardIDs.common }) {
            s.groups.append(PinGroup(id: PinboardIDs.common, rev: 0, by: "", name: Self.commonName, color: PinPalette.cobalt, ord: 0))
        }
        if !s.groups.contains(where: { $0.id == PinboardIDs.secret }) {
            s.groups.append(PinGroup(id: PinboardIDs.secret, rev: 0, by: "", name: Self.secretName, color: PinPalette.vermilion, ord: 1))
        }
        s.groups.sort { a, b in
            let ai = PinboardIDs.builtIn.firstIndex(of: a.id), bi = PinboardIDs.builtIn.firstIndex(of: b.id)
            if let ai, let bi { return ai < bi }
            if ai != nil { return true }
            if bi != nil { return false }
            return a.ord != b.ord ? a.ord < b.ord : a.id < b.id
        }
        var snap = snapshot(of: s)
        PinSyncCore.normalize(&snap)
        s.groups = snap.liveGroups
        s.tombGroups = snap.groups.filter(\.del)
        s.items = snap.liveItems
        s.tombItems = snap.items.filter(\.del)
        s.fc = snap.fc; s.fk = snap.fk
        s.items.sort { $0.ord != $1.ord ? $0.ord > $1.ord : $0.id < $1.id }
    }

    private func snapshot(of s: State) -> PinboardSnapshot {
        var snap = PinboardSnapshot(groups: s.groups + s.tombGroups, items: s.items + s.tombItems, fc: s.fc, fk: s.fk)
        snap.quarantine = s.quarantine
        return snap
    }

    // MARK: Commit

    @discardableResult
    private func commit<T>(local: Bool = true, _ body: (inout State) -> T?) -> T? {
        guard !isLocked else { return nil }
        var next = state
        guard let result = body(&next) else { return nil }
        normalize(&next)
        guard persist(next) else { return nil }
        let before = snapshot(of: state)
        state = next
        publish()
        if local {
            let after = snapshot(of: next)
            let oldGroups = Set(before.groups), oldItems = Set(before.items)
            onLocalChanges?(after.groups.filter { !$0.isBuiltIn && !oldGroups.contains($0) },
                            after.items.filter { !($0.del && $0.by == PinSyncCore.systemBy) && !oldItems.contains($0) })
        }
        return result
    }

    var syncQuarantine: [PinDeleteBatch] { state.quarantine }

    func setSyncQuarantine(_ next: [PinDeleteBatch]) -> Bool {
        if state.quarantine == next { return !isLocked }
        return commit(local: false) { $0.quarantine = next; return true } ?? false
    }

    func applyRemote(_ result: PinSyncCore.MergeResult, quarantine: [PinDeleteBatch]? = nil) -> Bool {
        commit(local: false) { s in
            s.groups = result.groups.filter { !$0.del }; s.tombGroups = result.groups.filter(\.del)
            s.items = result.items.filter { !$0.del }; s.tombItems = result.items.filter(\.del)
            s.fc = result.state.fc; s.fk = result.state.fk
            if let quarantine { s.quarantine = quarantine }
            return true
        } ?? false
    }

    func purgeSyncedSecrets() -> Bool {
        guard commit(local: false, { s in
            s.items.removeAll(where: \.secret); s.tombItems.removeAll(where: \.secret)
            s.fk = 0
            s.quarantine.removeAll()
            return true
        }) == true else { return false }
        vault?.purgeSavedCopies()
        return true
    }

    func resolveDeletes(_ tombs: [PinItem], keep: Bool, syncSecrets: Bool,
                        deferred: PinboardSnapshot? = nil, quarantine: [PinDeleteBatch]? = nil) -> Bool {
        guard let local = exportSnapshot() else { return false }
        if !keep {
            let live = Dictionary(uniqueKeysWithValues: local.liveItems.map { ($0.id, $0) })
            let accepted = tombs.compactMap { tomb -> PinItem? in
                if tomb.by == PinSyncCore.systemBy,
                   let deferred, tomb.rev <= deferred.floor(tomb.secret ? "k" : "c") { return nil }
                // For older quarantine entries, a derived tombstone stands in for the floor.
                if tomb.by == PinSyncCore.systemBy, live[tomb.id]?.rev == tomb.rev {
                    return tomb.tombstone(rev: nextRev(after: tomb.rev, secret: tomb.secret), by: by)
                }
                return tomb
            }
            var incoming = deferred ?? PinboardSnapshot()
            incoming.items += accepted
            var merged = PinSyncCore.merge(local, incoming, now: nowMillis, k: syncSecrets)
            PinSyncCore.normalize(&merged.state)
            return applyRemote(merged, quarantine: quarantine)
        }
        return commit { s in
            if let quarantine { s.quarantine = quarantine }
            for tomb in tombs {
                guard syncSecrets || !tomb.secret,
                      let n = s.items.firstIndex(where: { $0.id == tomb.id && $0.secret == tomb.secret && ($0.version < tomb.version || tomb.by == PinSyncCore.systemBy && $0.rev == tomb.rev) }) else { continue }
                s.items[n].rev = nextRev(after: tomb.rev, secret: tomb.secret); s.items[n].by = by
            }
            return true
        } ?? false
    }

    private func persist(_ s: State) -> Bool {
        guard let vault else { lastSaved = clock(); return true }
        do {
            try vault.save(snapshot(of: s), now: clock())
            lastSaved = clock()
            lastError = nil
            return true
        } catch let reason as PinboardLockReason {
            if case .io = reason { lastError = reason.detail } else { lock(reason) }
            return false
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }

    private func nextRev(after old: Int64 = 0, secret: Bool = false) -> Int64 {
        min(PinSyncCore.maxInteger, max(nowMillis, min(PinSyncCore.maxInteger, max(old, secret ? state.fk : state.fc)) + 1))
    }
    private var nowMillis: Int64 { syncTime?() ?? Int64((clock().timeIntervalSince1970 * 1000).rounded()) }

    // MARK: Read

    var isEmpty: Bool { items.isEmpty }
    var customGroups: [PinGroup] { groups.filter { !$0.isBuiltIn } }
    func group(_ id: String) -> PinGroup? { groups.first { $0.id == id } }
    func item(_ id: String) -> PinItem? { items.first { $0.id == id } }
    func items(in gid: String) -> [PinItem] { items.filter { $0.gid == gid } }
    func count(in gid: String) -> Int { items.reduce(0) { $0 + ($1.gid == gid ? 1 : 0) } }
    /// True when this exact text already sits somewhere on the pinboard.
    func contains(text: String?) -> Bool { text.map(pinnedTexts.contains) ?? false }

    /// Search inside a group. A secret only ever matches on its 备注名 — never on its value.
    func items(in gid: String, matching query: String) -> [PinItem] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let list = items(in: gid)
        guard !q.isEmpty else { return list }
        return list.filter { $0.title.lowercased().contains(q) || (!$0.secret && $0.text.lowercased().contains(q)) }
    }

    /// Items filed under 密钥 are always secrets; elsewhere the shared detector decides.
    func isSecret(text: String, gid: String) -> Bool {
        gid == PinboardIDs.secret || PolaClipSecurity.looksSecret(text)
    }

    func suggestedTitle(text: String, source: String?, secret: Bool) -> String {
        secret ? PinboardRemark.suggestedSecretTitle(source: source, existingTitles: items.map(\.title))
               : PinboardRemark.suggestedTitle(text: text, source: source)
    }

    var diagnostics: Diagnostics {
        let status: String = {
            if let lockReason { return "已锁定（\(lockReason.code)）" }
            if vault == nil { return "仅内存（演示）" }
            return lastError == nil ? "正常" : "保存失败"
        }()
        return Diagnostics(items: items.count, secrets: items.filter(\.secret).count, groups: groups.count,
                           tombstones: state.tombItems.count + state.tombGroups.count, status: status,
                           keyLocation: vault?.keyStore.location ?? "无（仅内存）", lastSaved: lastSaved,
                           backups: vault?.backupCount ?? 0)
    }

    // MARK: Groups

    static func cleanGroupName(_ raw: String) -> String {
        String(raw.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxGroupNameLength))
    }

    @discardableResult
    func addGroup(name: String, color: String) -> PinGroup? {
        let n = Self.cleanGroupName(name)
        guard !n.isEmpty, !Self.reservedGroupNames.contains(n), !groups.contains(where: { $0.name == n }),
              customGroups.count < Self.maxGroups else { return nil }
        return commit { s in
            let g = PinGroup(id: PinboardIDs.newID(), rev: nextRev(), by: by, name: n, color: color, ord: nowMillis)
            s.groups.append(g)
            return g
        }
    }

    @discardableResult
    func renameGroup(_ id: String, to name: String) -> Bool {
        let n = Self.cleanGroupName(name)
        guard let g = group(id), !g.isBuiltIn, !n.isEmpty, !Self.reservedGroupNames.contains(n),
              !groups.contains(where: { $0.name == n && $0.id != id }) else { return false }
        return commit { s in
            guard let i = s.groups.firstIndex(where: { $0.id == id }) else { return nil }
            s.groups[i].name = n
            s.groups[i].rev = nextRev(after: s.groups[i].rev)
            s.groups[i].by = by
            return true
        } ?? false
    }

    @discardableResult
    func recolorGroup(_ id: String, to color: String) -> Bool {
        commit { s in
            guard let i = s.groups.firstIndex(where: { $0.id == id }) else { return nil }
            s.groups[i].color = color
            s.groups[i].rev = nextRev(after: s.groups[i].rev)
            s.groups[i].by = by
            return true
        } ?? false
    }

    /// Custom groups only. Their entries fall back into 常用 (same as macOS / Windows) — nothing is deleted.
    @discardableResult
    func deleteGroup(_ id: String) -> Bool {
        guard let g = group(id), !g.isBuiltIn else { return false }
        return commit { s in
            guard let gi = s.groups.firstIndex(where: { $0.id == id }) else { return nil }
            let gone = s.groups.remove(at: gi)
            s.tombGroups.append(gone.tombstone(rev: nextRev(after: gone.rev), by: by))
            return true
        } ?? false
    }

    // MARK: Items

    /// Saves `text` into group `gid`. For a secret, `title` is the 备注名: it is validated here as well as in the
    /// UI, so a remark that carries the secret can never reach the vault. An empty title gets a safe default.
    @discardableResult
    func pin(text: String, title: String, gid: String, source: String? = nil) -> Outcome {
        guard !isLocked else { return .locked }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, text.utf8.count <= 65_536 else { return .rejected("内容为空或超过 64 KiB") }
        guard group(gid) != nil else { return .rejected("分组不存在") }
        let secret = isSecret(text: text, gid: gid)
        var clean = PinboardRemark.clean(title)
        if secret, !clean.isEmpty, PinboardRemark.leaks(title: clean, secret: text) {
            return .rejected(PinboardRemark.Verdict.leaksSecret.message ?? "")
        }
        let cleanSource = source.map(PinboardRemark.clean).flatMap { $0.isEmpty ? nil : $0 }

        // The same text pinned again into the same group just moves to the top.
        if let existing = state.items.first(where: { $0.text.utf8.elementsEqual(text.utf8) && $0.gid == gid && $0.secret == secret }) {
            let done: PinItem? = commit { s in
                guard let i = s.items.firstIndex(where: { $0.id == existing.id }) else { return nil }
                if !clean.isEmpty { s.items[i].title = clean }
                s.items[i].ord = max(nowMillis, s.items[i].ord + 1)
                s.items[i].rev = nextRev(after: s.items[i].rev, secret: s.items[i].secret)
                s.items[i].by = by
                return s.items[i]
            }
            return done.map(Outcome.saved) ?? failure()
        }

        guard items.count < Self.maxItems else { return .rejected("常驻库已满（最多 \(Self.maxItems) 条）") }
        if clean.isEmpty { clean = suggestedTitle(text: text, source: cleanSource, secret: secret) }
        let done: PinItem? = commit { s in
            let now = nowMillis
            let item = PinItem(id: PinboardIDs.newID(), rev: nextRev(secret: secret), by: by, gid: gid, title: clean, text: text,
                               secret: secret, src: cleanSource, cat: now, ord: now)
            s.items.append(item)
            return item
        }
        return done.map(Outcome.saved) ?? failure()
    }

    private func failure() -> Outcome {
        isLocked ? .locked : .rejected(lastError ?? "保存失败")
    }

    /// Renames an entry. For a secret the new 备注名 goes through the same guard as `pin`.
    @discardableResult
    func rename(_ id: String, title: String) -> Outcome {
        guard !isLocked else { return .locked }
        guard let current = item(id) else { return .rejected("条目不存在") }
        let clean = PinboardRemark.clean(title)
        guard !clean.isEmpty else { return .rejected(PinboardRemark.Verdict.empty.message ?? "") }
        if current.secret, PinboardRemark.leaks(title: clean, secret: current.text) {
            return .rejected(PinboardRemark.Verdict.leaksSecret.message ?? "")
        }
        let done: PinItem? = commit { s in
            guard let i = s.items.firstIndex(where: { $0.id == id }) else { return nil }
            s.items[i].title = clean
            s.items[i].gid = current.gid
            s.items[i].rev = nextRev(after: s.items[i].rev, secret: s.items[i].secret)
            s.items[i].by = by
            return s.items[i]
        }
        return done.map(Outcome.saved) ?? failure()
    }

    /// 替换密钥值 / edit the text. Refused when the existing 备注名 would expose the new value.
    @discardableResult
    func replaceText(_ id: String, text: String) -> Outcome {
        guard !isLocked else { return .locked }
        guard let current = item(id) else { return .rejected("条目不存在") }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, text.utf8.count <= 65_536 else { return .rejected("内容为空或超过 64 KiB") }
        let secret = current.secret || isSecret(text: text, gid: current.gid)
        if secret, PinboardRemark.leaks(title: current.title, secret: text) {
            return .rejected("当前备注名包含新的密钥值，请先修改备注名")
        }
        let done: PinItem? = commit { s in
            guard let i = s.items.firstIndex(where: { $0.id == id }) else { return nil }
            if secret != current.secret {
                let (tomb, created) = PinSyncCore.move(s.items[i], to: current.gid, secret: secret, newID: PinboardIDs.newID(), now: nextRev(secret: true), by: by)
                s.tombItems.append(tomb); s.items[i] = created
            }
            s.items[i].text = text
            s.items[i].gid = current.gid
            if secret != current.secret { return s.items[i] }
            s.items[i].rev = nextRev(after: s.items[i].rev, secret: s.items[i].secret)
            s.items[i].by = by
            return s.items[i]
        }
        return done.map(Outcome.saved) ?? failure()
    }

    /// Moves an entry to another group. `secret` is sticky: leaving 密钥 never un-masks an entry. An entry that
    /// BECOMES a secret gets a new id (the old one is tombstoned) and, if its title would expose the value, a
    /// safe default 备注名.
    @discardableResult
    func move(_ id: String, to gid: String) -> Outcome {
        guard !isLocked else { return .locked }
        guard let current = item(id), group(gid) != nil else { return .rejected("条目或分组不存在") }
        guard current.gid != gid else { return .saved(current) }
        let becomesSecret = !current.secret && gid == PinboardIDs.secret
        let safeTitle: String = {
            guard becomesSecret, PinboardRemark.leaks(title: current.title, secret: current.text) else { return current.title }
            return suggestedTitle(text: current.text, source: current.src, secret: true)
        }()
        let done: PinItem? = commit { s in
            guard let i = s.items.firstIndex(where: { $0.id == id }) else { return nil }
            var it = s.items[i]
            it.gid = gid
            it.title = safeTitle
            it.by = by
            if becomesSecret {
                let (tomb, created) = PinSyncCore.move(s.items[i], to: gid, secret: true, newID: PinboardIDs.newID(), now: nextRev(secret: true), by: by)
                s.tombItems.append(tomb)
                it = created
                it.title = safeTitle
            } else {
                it.rev = nextRev(after: it.rev, secret: it.secret)
            }
            s.items[i] = it
            return it
        }
        return done.map(Outcome.saved) ?? failure()
    }

    @discardableResult
    func remove(_ id: String) -> Bool {
        commit { s in
            guard let i = s.items.firstIndex(where: { $0.id == id }) else { return nil }
            let gone = s.items.remove(at: i)
            s.tombItems.append(gone.tombstone(rev: nextRev(after: gone.rev, secret: gone.secret), by: by))
            return true
        } ?? false
    }

    // MARK: Lock recovery (explicit user actions only)

    func retry() { reload() }

    func availableBackups() -> [PinboardBackupInfo] { vault?.backups() ?? [] }

    /// nil on success, otherwise why it failed (the vault and the backup are untouched on failure).
    func restoreBackup(_ slot: Int) -> String? {
        guard let vault else { return "没有可用的库" }
        do {
            _ = try vault.restoreBackup(slot, now: clock())
            reload()
            return isLocked ? lockReason?.title : nil
        } catch let reason as PinboardLockReason {
            return "这份备份无法恢复：\(reason.title)"
        } catch {
            return error.localizedDescription
        }
    }

    /// 「新建空库（旧库改名保留）」: the unreadable vault is renamed aside, never deleted.
    func startFresh() -> String? {
        guard let vault else { return nil }
        do {
            try vault.replace(with: PinboardSnapshot(), now: clock())
            PolaClipSharedStore.wipe(defaults: sharedDefaults)
            reload()
            return isLocked ? lockReason?.title : nil
        } catch let reason as PinboardLockReason {
            return "无法新建：\(reason.detail)"
        } catch {
            return error.localizedDescription
        }
    }

    // MARK: .pcvault export / import (the KDF runs off the main actor in the UI; these take the plain snapshot)

    /// Everything on the pinboard including tombstones, or nil while locked.
    func exportSnapshot() -> PinboardSnapshot? {
        isLocked ? nil : snapshot(of: state)
    }

    func importPreview(_ incoming: PinboardSnapshot) -> (restore: Int, delete: Int) {
        let scopes = incoming.backupScopes ?? ["c", "k"]
        let groupIDs = Set(incoming.liveGroups.filter { !$0.isBuiltIn }.map(\.id))
        let itemIDs = Set(incoming.liveItems.map(\.id))
        return (groupIDs.count + itemIDs.count, state.groups.filter { !$0.isBuiltIn && !groupIDs.contains($0.id) }.count
                + state.items.filter { scopes.contains($0.secret ? "k" : "c") && !itemIDs.contains($0.id) }.count)
    }

    /// Replace the scopes covered by the decrypted backup using ordinary, synchronizable local writes.
    func applyImport(_ incoming: PinboardSnapshot) -> Result<ImportSummary, PinboardLockReason> {
        var summary = ImportSummary(skipped: incoming.skippedBackupRecords)
        if isLocked {
            guard let vault else { return .failure(.io("没有可用的库")) }
            var fresh = State()
            merge(incoming, into: &fresh, summary: &summary)
            normalize(&fresh)
            do { try vault.replace(with: snapshot(of: fresh), now: clock()) } catch let reason as PinboardLockReason {
                return .failure(reason)
            } catch { return .failure(.io(error.localizedDescription)) }
            reload()
            guard !isLocked else { return .failure(lockReason ?? .io("reload")) }
            onImport?()
            return .success(summary)
        }
        vault?.rotateBackups(now: clock())   // the pre-import state is always one tap away
        let done: Bool? = commit { s in
            merge(incoming, into: &s, summary: &summary)
            return true
        }
        if done == true {
            onImport?()
            return .success(summary)
        }
        return .failure(lockReason ?? .io(lastError ?? "保存失败"))
    }

    private func merge(_ incoming: PinboardSnapshot, into s: inout State, summary: inout ImportSummary) {
        let scopes = incoming.backupScopes ?? ["c", "k"]
        let importedGroups = incoming.liveGroups.filter { !$0.isBuiltIn }
        let importedItems = incoming.liveItems.filter { scopes.contains($0.secret ? "k" : "c") }
        let groupIDs = Set(importedGroups.map(\.id)), itemIDs = Set(importedItems.map(\.id))
        var groups = Dictionary((s.groups + s.tombGroups).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var items = Dictionary((s.items + s.tombItems).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        // Apply the explicitly confirmed scope replacement first, so its deletions free slots.
        for g in s.groups where scopes.contains("c") && !g.isBuiltIn && !groupIDs.contains(g.id) {
            groups[g.id] = g.tombstone(rev: nextRev(after: g.rev), by: by)
        }
        for i in s.items where scopes.contains(i.secret ? "k" : "c") && !itemIDs.contains(i.id) {
            items[i.id] = i.tombstone(rev: nextRev(after: i.rev, secret: i.secret), by: by)
            summary.removed += 1
        }
        var liveGroups = groups.values.filter { !$0.isBuiltIn && !$0.del }.count
        var liveItems = items.values.filter { !$0.del }.count
        for var g in importedGroups.sorted(by: { $0.id < $1.id }) {
            let old = groups[g.id]
            guard old?.version != g.version else { continue }
            if old?.del != false {
                guard liveGroups < Self.maxGroups else { summary.skipped += 1; continue }
                liveGroups += 1
                summary.groupsAdded += 1
            }
            g.rev = nextRev(after: max(g.rev, old?.rev ?? 0)); g.by = by
            groups[g.id] = g
        }
        for var i in importedItems.sorted(by: { $0.id < $1.id }) {
            let old = items[i.id]
            if let old, old.secret != i.secret { summary.skipped += 1; continue }
            if old?.version == i.version { summary.unchanged += 1; continue }
            if old?.del == false { summary.updated += 1 } else {
                guard liveItems < Self.maxItems else { summary.skipped += 1; continue }
                liveItems += 1
                summary.added += 1
            }
            i.rev = nextRev(after: max(i.rev, old?.rev ?? 0), secret: i.secret); i.by = by
            items[i.id] = i
        }
        s.groups = groups.values.filter { !$0.del }; s.tombGroups = groups.values.filter(\.del)
        s.items = items.values.filter { !$0.del }; s.tombItems = items.values.filter(\.del)
    }

    // MARK: 安全擦除

    /// Removes the vault, its backups, set-aside copies and the key from THIS device. No tombstones are produced
    /// (wiping a phone must not empty the other devices once sync exists).
    @discardableResult
    func secureErase() -> Bool {
        vault?.eraseAll()
        PolaClipSharedStore.wipe(defaults: sharedDefaults)
        prefs.removeObject(forKey: Self.legacyPinnedKeysKey)
        var empty = State()
        normalize(&empty)
        state = empty
        isLocked = false
        lockReason = nil
        lastSaved = nil
        lastError = nil
        launchNotice = nil
        publish()
        return vault?.exists != true
    }

    #if DEBUG
    /// Demo cards for DEBUG Simulator runs: in memory for `-polaclip-demo`, or written through the real vault
    /// path for `-polaclip-pinboard-seed` (used to verify persistence / lock behaviour end to end).
    func loadDebugDemo() {
        _ = pin(text: "ssh deploy@staging.example.com -p 2222", title: "Staging SSH", gid: PinboardIDs.common, source: "MacBook Pro")
        _ = pin(text: "https://appstoreconnect.apple.com/apps", title: "", gid: PinboardIDs.common, source: "Workstation Win11")
        _ = pin(text: "sk-demo-0000000000000000000000000000", title: "Staging API key", gid: PinboardIDs.secret, source: "MacBook Pro")
        _ = pin(text: "ghp_demo000000000000000000000000000000", title: "GitHub PAT（演示）", gid: PinboardIDs.secret, source: nil)
    }
    #endif
}
