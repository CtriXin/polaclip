import AppKit
import CryptoKit
import SwiftUI

// MARK: - Manifest Models

struct UpdateManifest: Codable, Equatable {
    let schema: Int
    let macos: PlatformUpdateArtifact?
    let releases: [ReleaseNoteEntry]
}

struct PlatformUpdateArtifact: Codable, Equatable {
    let latestVersion: String
    let latestBuild: Int
    let commit: String?
    let url: String
    let sha256: String
    let sizeBytes: Int64
    let minOS: String?
}

struct ReleaseHighlight: Codable, Equatable, Identifiable {
    let title: String
    let caption: String
    let imageUrl: String
    let badge: String?

    var id: String { "\(title)|\(imageUrl)" }

    init(title: String, caption: String, imageUrl: String, badge: String? = nil) {
        self.title = title
        self.caption = caption
        self.imageUrl = imageUrl
        self.badge = badge
    }
}

struct ReleaseNoteEntry: Codable, Equatable, Identifiable {
    let version: String
    let build: Int
    let date: String
    let features: [String]
    let improvements: [String]
    let fixes: [String]
    let highlights: [ReleaseHighlight]

    var id: String { "\(version)-\(build)" }

    init(
        version: String,
        build: Int,
        date: String,
        features: [String],
        improvements: [String],
        fixes: [String],
        highlights: [ReleaseHighlight] = []
    ) {
        self.version = version
        self.build = build
        self.date = date
        self.features = features
        self.improvements = improvements
        self.fixes = fixes
        self.highlights = highlights
    }

    private enum CodingKeys: String, CodingKey {
        case version, build, date, features, improvements, fixes, notes, highlights
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decode(String.self, forKey: .version)
        build = try c.decode(Int.self, forKey: .build)
        date = try c.decodeIfPresent(String.self, forKey: .date) ?? ""
        let decodedFeatures = try c.decodeIfPresent([String].self, forKey: .features) ?? []
        let decodedNotes = try c.decodeIfPresent([String].self, forKey: .notes) ?? []
        features = decodedFeatures.isEmpty ? decodedNotes : decodedFeatures
        improvements = try c.decodeIfPresent([String].self, forKey: .improvements) ?? []
        fixes = try c.decodeIfPresent([String].self, forKey: .fixes) ?? []
        highlights = try c.decodeIfPresent([ReleaseHighlight].self, forKey: .highlights) ?? []
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(version, forKey: .version)
        try c.encode(build, forKey: .build)
        try c.encode(date, forKey: .date)
        try c.encode(features, forKey: .features)
        try c.encode(improvements, forKey: .improvements)
        try c.encode(fixes, forKey: .fixes)
        if !highlights.isEmpty {
            try c.encode(highlights, forKey: .highlights)
        }
    }
}

struct UpdateInfo: Equatable {
    let artifact: PlatformUpdateArtifact
    let releases: [ReleaseNoteEntry]
    let currentVersion: String
    let currentBuild: Int
}

struct PendingWhatsNew: Codable, Equatable {
    let fromVersion: String
    let fromBuild: Int
    let toVersion: String
    let toBuild: Int
    let releases: [ReleaseNoteEntry]

    /// True when the payload spans at least one build the user did not already have.
    var isUpgradeDelta: Bool { fromBuild > 0 && fromBuild < toBuild }

    var headline: String {
        if isUpgradeDelta {
            return L10n.fmt("已更新至 PolaClip v%@ (Build %@)", toVersion, String(toBuild))
        }
        return "PolaClip v\(toVersion) (Build \(toBuild))"
    }

    var subtitle: String {
        guard isUpgradeDelta else { return L10n.tr("本版更新记录") }
        if fromVersion.isEmpty {
            return L10n.fmt("自 Build %@ 以来的更新记录", String(fromBuild))
        }
        return L10n.fmt("自 v%@ (Build %@) 升级 · 本次更新记录", fromVersion, String(fromBuild))
    }
}

// MARK: - Core Updater

@MainActor
final class AppUpdater: ObservableObject {
    static let shared = AppUpdater()

    static let manifestURL = URL(string: "https://polaclip.evilsngx.ccwu.cc/downloads/updates.json")!
    private static let pendingWhatsNewKey = "updater.pendingWhatsNew"
    private static let cachedReleasesKey = "updater.cachedReleaseNotes"
    private static let checkInterval: TimeInterval = 4 * 3600

    enum State: Equatable {
        case idle
        case checking
        case upToDate
        case available(UpdateInfo)
        case downloading(UpdateInfo, progress: Double, receivedBytes: Int64, totalBytes: Int64)
        case verifying(UpdateInfo)
        case readyToInstall(UpdateInfo, dmgURL: URL)
        case installing(UpdateInfo)
        case error(String, info: UpdateInfo?)
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var lastCheckedAt: Date?
    @Published private(set) var currentReleaseNotes: [ReleaseNoteEntry] = []
    @Published private(set) var isSilentBackgroundDownload: Bool = false
    @Published private(set) var downloadStatusNote: String? = nil

    private var timer: Timer?
    private var activeDownloadTask: Task<Void, Never>?
    private var notesPresentTask: Task<Void, Never>?
    private var suppressedSilentSha256: String? = nil

    var hasUpdate: Bool {
        switch state {
        case .available, .downloading, .verifying, .readyToInstall, .installing:
            return true
        case .error(_, let info):
            return info != nil
        default:
            return false
        }
    }

    var isAvailableOrReady: Bool {
        switch state {
        case .available, .readyToInstall: return true
        default: return false
        }
    }

    var currentInfo: UpdateInfo? {
        switch state {
        case .available(let i), .downloading(let i, _, _, _), .verifying(let i),
             .readyToInstall(let i, _), .installing(let i):
            return i
        case .error(_, let i):
            return i
        default:
            return nil
        }
    }

    /// Compact pill label shown in TopTray / Drawer header when an update is available.
    var topBarPillLabel: String? {
        switch state {
        case .available:
            return L10n.tr("有更新")
        case .downloading(_, let p, _, _):
            // Keep top bar calm during automatic background prefetch; show live % when user triggered it.
            if isSilentBackgroundDownload { return L10n.tr("有更新") }
            return "\(Int((min(max(p, 0), 1) * 100).rounded()))%"
        case .verifying:
            return isSilentBackgroundDownload ? L10n.tr("有更新") : L10n.tr("校验中")
        case .readyToInstall:
            return L10n.tr("重启更新")
        case .installing:
            return L10n.tr("更新中")
        case .error(_, let info) where info != nil:
            return L10n.tr("有更新")
        default:
            return nil
        }
    }

    var topBarPillIcon: String {
        switch state {
        case .readyToInstall, .installing:
            return "arrow.clockwise"
        default:
            return "arrow.up.circle.fill"
        }
    }

    // MARK: Version Logic (pure & testable)

    nonisolated static func parseSemver(_ raw: String) -> [Int] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "^v", with: "", options: .regularExpression)
        let core = trimmed.split(separator: "-", maxSplits: 1).first.map(String.init) ?? trimmed
        let parts = core.split(separator: ".").compactMap { Int($0) }
        return parts.isEmpty ? [0] : parts
    }

    nonisolated static func compareSemver(_ a: String, _ b: String) -> Int {
        let pa = parseSemver(a)
        let pb = parseSemver(b)
        let n = max(pa.count, pb.count)
        for i in 0..<n {
            let va = i < pa.count ? pa[i] : 0
            let vb = i < pb.count ? pb[i] : 0
            if va != vb { return va < vb ? -1 : 1 }
        }
        return 0
    }

    nonisolated static func isNewer(
        remoteVersion: String,
        remoteBuild: Int,
        currentVersion: String,
        currentBuild: Int
    ) -> Bool {
        let cmp = compareSemver(remoteVersion, currentVersion)
        if cmp != 0 { return cmp > 0 }
        return remoteBuild > currentBuild
    }

    nonisolated static func releasesSince(currentBuild: Int, in releases: [ReleaseNoteEntry]) -> [ReleaseNoteEntry] {
        let newer = releases.filter { $0.build > currentBuild }.sorted { $0.build > $1.build }
        if !newer.isEmpty { return newer }
        return releases.sorted { $0.build > $1.build }.prefix(1).map { $0 }
    }

    /// Release notes for the builds the user just landed on.
    /// A zero `afterBuild` means we never recorded a previous build, so only the installed build is shown.
    nonisolated static func notesForUpgrade(afterBuild: Int, throughBuild: Int, in releases: [ReleaseNoteEntry]) -> [ReleaseNoteEntry] {
        guard throughBuild > afterBuild else { return [] }
        if afterBuild <= 0 {
            return releases.filter { $0.build == throughBuild }.sorted { $0.build > $1.build }
        }
        return releases
            .filter { $0.build > afterBuild && $0.build <= throughBuild }
            .sorted { $0.build > $1.build }
    }

    /// The running app has reached the version the updater installed.
    /// Same marketing version with a lower build does not count.
    nonisolated static func isInstallReached(
        currentVersion: String,
        currentBuild: Int,
        targetVersion: String,
        targetBuild: Int
    ) -> Bool {
        !isNewer(
            remoteVersion: targetVersion,
            remoteBuild: targetBuild,
            currentVersion: currentVersion,
            currentBuild: currentBuild
        )
    }

    // MARK: Background Schedule & Post-Update Popup

    func startBackgroundChecks() {
        guard !DemoMode.isActive else { return }
        timer?.invalidate()
        // Initial silent check 15s after launch so startup stays instant.
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in
            Task { @MainActor [weak self] in
                await self?.checkForUpdates(userInitiated: false)
            }
        }
        let t = Timer(timeInterval: Self.checkInterval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.checkForUpdates(userInitiated: false)
            }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func discardPendingWhatsNew() {
        AppIdentity.defaults.removeObject(forKey: Self.pendingWhatsNewKey)
    }

    /// Leftover in-app update payload when this build was already acknowledged.
    func presentPendingWhatsNewIfReady() {
        guard !DemoMode.isActive else { return }
        guard let pending = pendingWhatsNewIfInstalled() else { return }
        scheduleReleaseNotes(pending, acknowledgeOnClose: true)
    }

    /// First launch after a build the user has not acknowledged yet.
    /// Prefers the release notes saved at install time, then the cached manifest, then a live fetch.
    func presentUnacknowledgedReleaseNotes(lastSeenBuild: Int) {
        guard !DemoMode.isActive else { return }
        if let pending = pendingWhatsNewIfInstalled() {
            scheduleReleaseNotes(pending, acknowledgeOnClose: true)
            return
        }
        let currentBuild = AppIdentity.buildNumber
        let currentVersion = AppIdentity.version
        notesPresentTask?.cancel()
        notesPresentTask = Task { @MainActor in
            let cachedNotes = Self.notesForUpgrade(
                afterBuild: lastSeenBuild,
                throughBuild: currentBuild,
                in: Self.readCachedReleases()
            )
            if !cachedNotes.isEmpty {
                self.showReleaseNotes(
                    PendingWhatsNew(
                        fromVersion: "",
                        fromBuild: max(lastSeenBuild, 0),
                        toVersion: currentVersion,
                        toBuild: currentBuild,
                        releases: cachedNotes
                    ),
                    acknowledgeOnClose: true
                )
                return
            }
            await self.checkForUpdates(userInitiated: false)
            if Task.isCancelled { return }
            let notes = Self.notesForUpgrade(
                afterBuild: lastSeenBuild,
                throughBuild: currentBuild,
                in: self.currentReleaseNotes
            )
            if notes.isEmpty {
                // The manifest loaded and simply has no entry for this jump. Don't ask again next launch.
                if !self.currentReleaseNotes.isEmpty {
                    GuideState.markWhatsNewSeen(settings: .shared)
                }
                return
            }
            self.showReleaseNotes(
                PendingWhatsNew(
                    fromVersion: "",
                    fromBuild: max(lastSeenBuild, 0),
                    toVersion: currentVersion,
                    toBuild: currentBuild,
                    releases: notes
                ),
                acknowledgeOnClose: true
            )
        }
    }

    /// Settings and the menu bar: the installed build's own notes, on demand.
    func presentCurrentReleaseNotes() {
        guard !DemoMode.isActive else { return }
        if let pending = pendingWhatsNewIfInstalled() {
            notesPresentTask?.cancel()
            showReleaseNotes(pending, acknowledgeOnClose: true)
            return
        }
        let currentBuild = AppIdentity.buildNumber
        let currentVersion = AppIdentity.version
        notesPresentTask?.cancel()
        notesPresentTask = Task { @MainActor in
            var catalog = self.currentReleaseNotes
            if !catalog.contains(where: { $0.build == currentBuild }) {
                let cached = Self.readCachedReleases()
                if cached.contains(where: { $0.build == currentBuild }) {
                    catalog = cached
                }
            }
            if !catalog.contains(where: { $0.build == currentBuild }) {
                await self.checkForUpdates(userInitiated: false)
                if Task.isCancelled { return }
                catalog = self.currentReleaseNotes
            }
            let notes = catalog.filter { $0.build == currentBuild }.sorted { $0.build > $1.build }
            self.showReleaseNotes(
                PendingWhatsNew(
                    fromVersion: currentVersion,
                    fromBuild: currentBuild,
                    toVersion: currentVersion,
                    toBuild: currentBuild,
                    releases: notes
                ),
                acknowledgeOnClose: true
            )
        }
    }

    private func pendingWhatsNewIfInstalled() -> PendingWhatsNew? {
        guard let data = AppIdentity.defaults.data(forKey: Self.pendingWhatsNewKey),
              let pending = try? JSONDecoder().decode(PendingWhatsNew.self, from: data) else {
            return nil
        }
        guard Self.isInstallReached(
            currentVersion: AppIdentity.version,
            currentBuild: AppIdentity.buildNumber,
            targetVersion: pending.toVersion,
            targetBuild: pending.toBuild
        ) else { return nil }
        return pending
    }

    private func scheduleReleaseNotes(_ pending: PendingWhatsNew, acknowledgeOnClose: Bool) {
        notesPresentTask?.cancel()
        notesPresentTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 650_000_000)
            if Task.isCancelled { return }
            self.showReleaseNotes(pending, acknowledgeOnClose: acknowledgeOnClose)
        }
    }

    private func showReleaseNotes(_ pending: PendingWhatsNew, acknowledgeOnClose: Bool) {
        UpdateWindowController.shared.showWhatsNew(pending, acknowledgeOnClose: acknowledgeOnClose)
    }

    nonisolated static func readCachedReleases() -> [ReleaseNoteEntry] {
        guard let data = AppIdentity.defaults.data(forKey: cachedReleasesKey),
              let notes = try? JSONDecoder().decode([ReleaseNoteEntry].self, from: data) else {
            return []
        }
        return notes.sorted { $0.build > $1.build }
    }

    nonisolated static func writeCachedReleases(_ releases: [ReleaseNoteEntry]) {
        guard let data = try? JSONEncoder().encode(releases) else { return }
        AppIdentity.defaults.set(data, forKey: cachedReleasesKey)
    }

    // MARK: Check

    func checkForUpdates(userInitiated: Bool) async {
        // Don't interrupt an active download / verification / install on background checks.
        // Note: `.available` and `.readyToInstall` ARE allowed to refresh so a newer build
        // (e.g. Build 44 superseding Build 43) can immediately replace a stale pending update.
        if !userInitiated {
            switch state {
            case .checking, .downloading, .verifying, .installing:
                return
            default:
                break
            }
        }
        let previousInfo = currentInfo
        let previousReady: (info: UpdateInfo, dmg: URL)? = {
            if case .readyToInstall(let oldInfo, let dmg) = state { return (oldInfo, dmg) }
            return nil
        }()
        if userInitiated { state = .checking }

        var comps = URLComponents(url: Self.manifestURL, resolvingAgainstBaseURL: false)
        var q = comps?.queryItems ?? []
        q.append(URLQueryItem(name: "_t", value: String(Int(Date().timeIntervalSince1970))))
        comps?.queryItems = q
        let requestURL = comps?.url ?? Self.manifestURL

        var req = URLRequest(url: requestURL, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 15)
        req.setValue("PolaClip/\(AppIdentity.version) (macOS; Build \(AppIdentity.build))", forHTTPHeaderField: "User-Agent")

        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                if userInitiated {
                    state = .error(L10n.tr("检查更新失败（服务器响应异常），请稍后重试"), info: previousInfo)
                }
                return
            }
            let manifest = try JSONDecoder().decode(UpdateManifest.self, from: data)
            lastCheckedAt = Date()
            currentReleaseNotes = manifest.releases.sorted { $0.build > $1.build }
            Self.writeCachedReleases(manifest.releases)
            guard let mac = manifest.macos else {
                if userInitiated { state = .upToDate }
                return
            }
            let curVer = AppIdentity.version
            let curBuild = AppIdentity.buildNumber
            if Self.isNewer(remoteVersion: mac.latestVersion, remoteBuild: mac.latestBuild,
                            currentVersion: curVer, currentBuild: curBuild) {
                let notes = Self.releasesSince(currentBuild: curBuild, in: manifest.releases)
                let info = UpdateInfo(artifact: mac, releases: notes, currentVersion: curVer, currentBuild: curBuild)
                // Preserve ready DMG ONLY if it matches the exact latest artifact SHA-256;
                // otherwise supersede the stale DMG so the user jumps straight to the newest build.
                if let ready = previousReady,
                   ready.info.artifact.sha256.lowercased() == mac.sha256.lowercased(),
                   FileManager.default.fileExists(atPath: ready.dmg.path) {
                    state = .readyToInstall(info, dmgURL: ready.dmg)
                } else {
                    if let stale = previousReady?.dmg {
                        try? FileManager.default.removeItem(at: stale)
                    }
                    // If the same build was already downloaded & SHA-256 verified in persistent cache,
                    // jump straight to verification / ready-to-install with 0 bytes downloaded.
                    if let cached = Self.existingCachedDMG(for: mac) {
                        isSilentBackgroundDownload = !userInitiated
                        downloadStatusNote = L10n.tr("已命中本地更新缓存，免重复下载")
                        await verifyDownloadedDMG(cached, info: info, silent: !userInitiated)
                        return
                    }
                    state = .available(info)
                    let autoEnabled = PolaSettings.shared.autoDownloadUpdates
                    if autoEnabled && suppressedSilentSha256?.lowercased() != mac.sha256.lowercased() {
                        startDownload(silent: true)
                    }
                }
            } else {
                state = .upToDate
            }
        } catch {
            if userInitiated {
                state = .error(L10n.fmt("无法连接更新服务：%@", String(describing: error.localizedDescription)), info: previousInfo)
            }
        }
    }

    // MARK: Download & Verify (HTTP Range Resume + Verified Cache + Silent Prefetch)

    nonisolated static func defaultUpdateCacheRoot() -> URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("PolaClip/updates", isDirectory: true)
    }

    nonisolated static func cacheDirectory(for artifact: PlatformUpdateArtifact, root: URL = defaultUpdateCacheRoot()) -> URL {
        let shaPrefix = String(artifact.sha256.lowercased().prefix(12))
        let folder = "b\(artifact.latestBuild)-\(shaPrefix.isEmpty ? "pkg" : shaPrefix)"
        return root.appendingPathComponent(folder, isDirectory: true)
    }

    nonisolated static func cachedDMGFilename(for artifact: PlatformUpdateArtifact) -> String {
        "PolaClip-\(artifact.latestVersion)-b\(artifact.latestBuild).dmg"
    }

    nonisolated static func existingCachedDMG(for artifact: PlatformUpdateArtifact, root: URL = defaultUpdateCacheRoot()) -> URL? {
        let dir = cacheDirectory(for: artifact, root: root)
        let finalURL = dir.appendingPathComponent(cachedDMGFilename(for: artifact))
        guard FileManager.default.fileExists(atPath: finalURL.path) else { return nil }
        let expected = artifact.sha256.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !expected.isEmpty, let actual = try? sha256Hex(of: finalURL), actual == expected else {
            return nil
        }
        return finalURL
    }

    func handleAutoDownloadPreferenceChanged(enabled: Bool) {
        if enabled {
            suppressedSilentSha256 = nil
            if case .available = state {
                startDownload(silent: true)
            }
        } else if isSilentBackgroundDownload {
            cancelDownload(suppressAutoRetry: false)
        }
    }

    func startDownload(silent: Bool = false) {
        guard let info = currentInfo,
              let url = URL(string: info.artifact.url, relativeTo: Self.manifestURL)?.absoluteURL,
              url.scheme == "https" else {
            if !silent { state = .error(L10n.tr("无效的更新下载地址"), info: currentInfo) }
            return
        }

        // If a silent download for this exact build is already in flight and the user clicked Download,
        // promote it to foreground instead of restarting!
        if !silent, isSilentBackgroundDownload, case .downloading(let cur, _, _, _) = state,
           cur.artifact.sha256.lowercased() == info.artifact.sha256.lowercased() {
            isSilentBackgroundDownload = false
            suppressedSilentSha256 = nil
            return
        }

        if !silent { suppressedSilentSha256 = nil }
        cancelDownloadInternal()
        isSilentBackgroundDownload = silent
        downloadStatusNote = silent ? L10n.tr("正在后台自动下载（支持断点续传）…") : nil

        let cacheRoot = Self.defaultUpdateCacheRoot()
        let cacheDir = Self.cacheDirectory(for: info.artifact, root: cacheRoot)
        let fileName = Self.cachedDMGFilename(for: info.artifact)
        let expectedSha = info.artifact.sha256.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let expectedSize = info.artifact.sizeBytes

        // Resume offset display immediately if `.part` already exists on disk
        let existingPartBytes: Int64 = {
            let partURL = cacheDir.appendingPathComponent(fileName + ".part")
            let attrs = try? FileManager.default.attributesOfItem(atPath: partURL.path)
            return (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        }()
        let initProgress = expectedSize > 0 ? min(max(Double(existingPartBytes) / Double(expectedSize), 0), 1) : 0
        state = .downloading(info, progress: initProgress, receivedBytes: existingPartBytes, totalBytes: expectedSize)

        let userAgent = "PolaClip/\(AppIdentity.version) (macOS; Build \(AppIdentity.build))"
        activeDownloadTask = Task.detached(priority: silent ? .utility : .userInitiated) { [weak self] in
            ResumableFileDownloader.pruneStaleCacheDirs(in: cacheRoot, keepingDirName: cacheDir.lastPathComponent)
            do {
                let result = try await ResumableFileDownloader.downloadWithResume(
                    url: url,
                    cacheDir: cacheDir,
                    fileName: fileName,
                    expectedSha256: expectedSha.isEmpty ? nil : expectedSha,
                    expectedTotalBytes: expectedSize > 0 ? expectedSize : nil,
                    userAgent: userAgent,
                    maxAttempts: 6,
                    stallTimeoutSeconds: 30,
                    onProgress: { p in
                        Task { @MainActor [weak self] in
                            guard let self else { return }
                            let total = p.totalBytes > 0 ? p.totalBytes : expectedSize
                            let pct = total > 0 ? min(max(Double(p.downloadedBytes) / Double(total), 0), 1) : 0
                            if p.retrying {
                                let mbDone = String(format: "%.1f MB", Double(p.downloadedBytes) / (1024 * 1024))
                                self.downloadStatusNote = L10n.fmt("网络波动，正在自动断点续传（第 %@/%@ 次，已保留 %@）…", String(describing: p.attempt), String(describing: p.maxAttempts), String(describing: mbDone))
                            } else if p.resumedBytes > 0 {
                                self.downloadStatusNote = self.isSilentBackgroundDownload
                                    ? L10n.tr("正在后台断点续传安装包…")
                                    : L10n.tr("已从断点继续下载…")
                            } else {
                                self.downloadStatusNote = self.isSilentBackgroundDownload
                                    ? L10n.tr("正在后台自动下载（支持断点续传）…")
                                    : nil
                            }
                            self.state = .downloading(info, progress: pct, receivedBytes: p.downloadedBytes, totalBytes: total)
                        }
                    }
                )
                guard !Task.isCancelled else { return }
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.activeDownloadTask = nil
                    self.downloadStatusNote = result.resumedFromCache ? L10n.tr("已命中本地已校验缓存，免重复下载") : nil
                }
                await self?.verifyDownloadedDMG(result.fileURL, info: info, silent: silent)
            } catch is CancellationError {
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.activeDownloadTask = nil
                    self.isSilentBackgroundDownload = false
                    self.downloadStatusNote = nil
                    if case .downloading = self.state {
                        self.state = .available(info)
                    }
                }
            } catch {
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.activeDownloadTask = nil
                    let wasSilent = self.isSilentBackgroundDownload
                    self.isSilentBackgroundDownload = false
                    self.downloadStatusNote = nil
                    if wasSilent {
                        // Never pop alarming error alerts for background prefetch; `.part` stays on disk for next resume.
                        self.state = .available(info)
                    } else {
                        self.state = .error(L10n.fmt("下载失败（断点进度已保留，重试将自动续传）：%@", String(describing: error.localizedDescription)), info: info)
                    }
                }
            }
        }
    }

    func cancelDownload(suppressAutoRetry: Bool = true) {
        let info = currentInfo
        if suppressAutoRetry, let sha = info?.artifact.sha256 {
            suppressedSilentSha256 = sha
        }
        cancelDownloadInternal()
        isSilentBackgroundDownload = false
        downloadStatusNote = nil
        if let info { state = .available(info) }
    }

    private func cancelDownloadInternal() {
        activeDownloadTask?.cancel()
        activeDownloadTask = nil
    }

    private func verifyDownloadedDMG(_ dmgURL: URL, info: UpdateInfo, silent: Bool = false) async {
        state = .verifying(info)
        let expectedHash = info.artifact.sha256.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let currentAppURL = Bundle.main.bundleURL

        let result: Result<Void, Error> = await Task.detached(priority: silent ? .utility : .userInitiated) {
            // 1. Streaming SHA-256 verification
            let actualHash = try Self.sha256Hex(of: dmgURL)
            guard actualHash == expectedHash else {
                throw UpdaterError.checksumMismatch
            }
            // 2. Mount DMG silently and verify Developer ID signature + Bundle ID + Team ID
            let mountPoint = try Self.attachDMG(dmgURL)
            defer { Self.detachDMG(mountPoint) }
            let appURL = mountPoint.appendingPathComponent("PolaClip.app")
            guard FileManager.default.fileExists(atPath: appURL.path) else {
                throw UpdaterError.missingAppInDMG
            }
            try Self.verifyCodeSignature(candidateApp: appURL, runningApp: currentAppURL)
            return ()
        }.result

        switch result {
        case .success:
            isSilentBackgroundDownload = false
            downloadStatusNote = nil
            state = .readyToInstall(info, dmgURL: dmgURL)
        case .failure(let err):
            try? FileManager.default.removeItem(at: dmgURL)
            let wasSilent = silent || isSilentBackgroundDownload
            isSilentBackgroundDownload = false
            downloadStatusNote = nil
            if wasSilent {
                state = .available(info)
            } else {
                state = .error(err.localizedDescription, info: info)
            }
        }
    }

    // MARK: Install & Relaunch

    func installAndRelaunch() {
        guard case .readyToInstall(let info, let dmgURL) = state else { return }
        guard FileManager.default.fileExists(atPath: dmgURL.path) else {
            state = .error(L10n.tr("安装包已失效，请重新下载"), info: info)
            return
        }

        // Persist release notes so the newly launched version displays the "What's New" popup once.
        let pending = PendingWhatsNew(
            fromVersion: info.currentVersion,
            fromBuild: info.currentBuild,
            toVersion: info.artifact.latestVersion,
            toBuild: info.artifact.latestBuild,
            releases: info.releases
        )
        if let encoded = try? JSONEncoder().encode(pending) {
            AppIdentity.defaults.set(encoded, forKey: Self.pendingWhatsNewKey)
        }

        let targetApp = Self.resolveInstallTarget()
        let parentDir = targetApp.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath: parentDir.path) else {
            // Fallback when /Applications isn't writable by this user: open the verified DMG.
            NSWorkspace.shared.open(dmgURL)
            state = .error(L10n.fmt("当前账户对 %@ 无写入权限，已在访达中打开安装包，请手动拖入「应用程序」", String(describing: parentDir.path)), info: info)
            return
        }

        state = .installing(info)

        let pid = ProcessInfo.processInfo.processIdentifier
        let helperScript = Self.buildInstallHelperScript()

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = ["-c", helperScript, "_", "\(pid)", dmgURL.path, targetApp.path]
        do {
            try proc.run()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                NSApp.terminate(nil)
            }
        } catch {
            AppIdentity.defaults.removeObject(forKey: Self.pendingWhatsNewKey)
            state = .error(L10n.fmt("无法启动更新程序：%@", String(describing: error.localizedDescription)), info: info)
        }
    }

    /// Generates the atomic same-volume replacement script.
    /// Uses hidden dot-prefixed stage/backup paths inside the target parent directory so:
    /// 1. Launchpad / Dock / Finder never index a visible `.new.<pid>` app bundle;
    /// 2. `mv` stays on the same volume (instant atomic rename, never cross-device into `/tmp`);
    /// 3. Backup failure aborts cleanly without swallowing errors (`|| true` is forbidden).
    nonisolated static func buildInstallHelperScript() -> String {
        """
        PID="$1"
        DMG="$2"
        TARGET="$3"
        PARENT_DIR="$(/usr/bin/dirname "$TARGET")"
        STAGING="${PARENT_DIR}/.polaclip-stage-$$"
        BACKUP="${PARENT_DIR}/.polaclip-backup-$$"
        while kill -0 "$PID" 2>/dev/null; do sleep 0.12; done
        MOUNT_DIR=$(mktemp -d /tmp/polaclip-upd-mount.XXXXXX)
        cleanup() {
            /usr/bin/hdiutil detach "$MOUNT_DIR" -force >/dev/null 2>&1 || true
            rmdir "$MOUNT_DIR" 2>/dev/null || true
        }
        trap cleanup EXIT
        if /usr/bin/hdiutil attach -nobrowse -readonly -noverify -mountpoint "$MOUNT_DIR" "$DMG" >/dev/null 2>&1; then
            if /usr/bin/ditto "$MOUNT_DIR/PolaClip.app" "$STAGING" >/dev/null 2>&1; then
                HAD_TARGET=0
                if [ -e "$TARGET" ]; then
                    HAD_TARGET=1
                    if ! /bin/mv "$TARGET" "$BACKUP" 2>/dev/null; then
                        /bin/rm -rf "$STAGING" 2>/dev/null || true
                        exit 1
                    fi
                fi
                if /bin/mv "$STAGING" "$TARGET" 2>/dev/null; then
                    if [ "$HAD_TARGET" = "1" ] && [ -e "$BACKUP" ]; then
                        /bin/rm -rf "$BACKUP" 2>/dev/null || true
                    fi
                    /usr/bin/touch "$TARGET" 2>/dev/null || true
                    /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$TARGET" >/dev/null 2>&1 || true
                    /usr/bin/open -n "$TARGET" >/dev/null 2>&1
                else
                    /bin/rm -rf "$STAGING" 2>/dev/null || true
                    if [ "$HAD_TARGET" = "1" ] && [ -e "$BACKUP" ]; then
                        /bin/mv "$BACKUP" "$TARGET" 2>/dev/null || true
                        /usr/bin/open -n "$TARGET" >/dev/null 2>&1
                    fi
                    exit 1
                fi
            else
                /bin/rm -rf "$STAGING" 2>/dev/null || true
                exit 1
            fi
        fi
        """
    }

    /// Always refreshes `updates.json` before retrying download so stale cached SHA-256/URL
    /// metadata from an earlier manifest can never trigger false checksum mismatches.
    func retryDownloadWithFreshManifest() async {
        await checkForUpdates(userInitiated: true)
        if case .available = state {
            startDownload()
        }
    }

    private static func resolveInstallTarget() -> URL {
        let current = Bundle.main.bundleURL
        if current.pathExtension == "app", !current.path.hasPrefix("/Volumes/") {
            return current
        }
        return URL(fileURLWithPath: "/Applications/PolaClip.app")
    }

    // MARK: Verification Helpers

    enum UpdaterError: LocalizedError {
        case checksumMismatch
        case missingAppInDMG
        case invalidSignature(String)
        case mountFailed

        var errorDescription: String? {
            switch self {
            case .checksumMismatch: return L10n.tr("安装包 SHA-256 校验未通过，已自动中止安装")
            case .missingAppInDMG: return L10n.tr("安装包内未找到 PolaClip.app")
            case .invalidSignature(let msg): return L10n.fmt("签名校验未通过：%@", String(describing: msg))
            case .mountFailed: return L10n.tr("无法挂载下载的 DMG 映像")
            }
        }
    }

    nonisolated static func sha256Hex(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while autoreleasepool(invoking: {
            let chunk = handle.readData(ofLength: 64 * 1024)
            guard !chunk.isEmpty else { return false }
            hasher.update(data: chunk)
            return true
        }) {}
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    nonisolated private static func attachDMG(_ dmgURL: URL) throws -> URL {
        let mountDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("polaclip-verify-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: mountDir, withIntermediateDirectories: true)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        p.arguments = ["attach", "-nobrowse", "-readonly", "-noverify", "-mountpoint", mountDir.path, dmgURL.path]
        p.standardOutput = Pipe()
        p.standardError = Pipe()
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            try? FileManager.default.removeItem(at: mountDir)
            throw UpdaterError.mountFailed
        }
        return mountDir
    }

    nonisolated private static func detachDMG(_ mountDir: URL) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        p.arguments = ["detach", mountDir.path, "-force"]
        p.standardOutput = Pipe()
        p.standardError = Pipe()
        try? p.run()
        p.waitUntilExit()
        try? FileManager.default.removeItem(at: mountDir)
    }

    nonisolated private static func codesignInfo(for appURL: URL) -> (identifier: String?, team: String?) {
        let p = Process()
        let errPipe = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        p.arguments = ["-dv", appURL.path]
        p.standardOutput = Pipe()
        p.standardError = errPipe
        do {
            try p.run()
            p.waitUntilExit()
        } catch {
            return (nil, nil)
        }
        let text = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        var ident: String?
        var team: String?
        for line in text.split(separator: "\n") {
            if line.hasPrefix("Identifier=") { ident = String(line.dropFirst("Identifier=".count)) }
            if line.hasPrefix("TeamIdentifier=") {
                let t = String(line.dropFirst("TeamIdentifier=".count))
                if t != "not set" && !t.isEmpty { team = t }
            }
        }
        return (ident, team)
    }

    nonisolated private static func verifyCodeSignature(candidateApp: URL, runningApp: URL) throws {
        let verify = Process()
        verify.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        verify.arguments = ["--verify", "--deep", "--strict", candidateApp.path]
        verify.standardOutput = Pipe()
        verify.standardError = Pipe()
        try verify.run()
        verify.waitUntilExit()
        guard verify.terminationStatus == 0 else {
            throw UpdaterError.invalidSignature(L10n.tr("应用签名损坏或未签名"))
        }
        let cand = codesignInfo(for: candidateApp)
        guard cand.identifier == AppIdentity.bundleID else {
            throw UpdaterError.invalidSignature(L10n.tr("Bundle ID 不匹配"))
        }
        let running = codesignInfo(for: runningApp)
        if let runningTeam = running.team, cand.team != runningTeam {
            throw UpdaterError.invalidSignature(L10n.tr("开发者团队签名不一致"))
        }
    }
}

// MARK: - HTTP Range Resumable Downloader + Persistent Verified Cache

struct ResumableDownloadProgress: Sendable {
    let downloadedBytes: Int64
    let totalBytes: Int64
    let attempt: Int
    let maxAttempts: Int
    let retrying: Bool
    let resumedBytes: Int64
}

struct ResumableDownloadResult: Sendable {
    let fileURL: URL
    let actualSha256: String
    let totalBytes: Int64
    let attempts: Int
    let resumedFromCache: Bool
    let resumedFromPartBytes: Int64
}

enum ResumableFileDownloader {
    enum DownloadError: LocalizedError {
        case badStatus(Int)
        case truncated(received: Int64, expected: Int64)
        case checksumMismatch(actual: String, expected: String)
        case exhausted(String)

        var errorDescription: String? {
            switch self {
            case .badStatus(let code): return L10n.fmt("服务器返回异常状态码 HTTP %@", String(describing: code))
            case .truncated(let got, let exp): return L10n.fmt("连接提前结束（已收 %@/%@ 字节）", String(describing: got), String(describing: exp))
            case .checksumMismatch: return L10n.tr("安装包 SHA-256 校验未通过")
            case .exhausted(let detail): return detail
            }
        }
    }

    static func pruneStaleCacheDirs(in root: URL, keepingDirName: String) {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        for item in entries where item.lastPathComponent != keepingDirName {
            try? FileManager.default.removeItem(at: item)
        }
    }

    /// Parses `Content-Range: bytes <start>-<end>/<total>` and returns `(start, total)` when valid.
    static func parseContentRange(_ header: String) -> (start: Int64, total: Int64?)? {
        let trimmed = header.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasPrefix("bytes ") else { return nil }
        let spec = trimmed.dropFirst(6).trimmingCharacters(in: .whitespaces)
        let parts = spec.split(separator: "/", maxSplits: 1)
        guard parts.count == 2 else { return nil }
        let rangePart = parts[0].split(separator: "-", maxSplits: 1)
        guard rangePart.count == 2, let start = Int64(rangePart[0]) else { return nil }
        let total = parts[1] == "*" ? nil : Int64(parts[1])
        return (start, total)
    }

    /// Resilient downloader with:
    /// 1. Persistent verified cache reuse (0 bytes re-downloaded if `finalPath` SHA-256 already matches);
    /// 2. HTTP `Range: bytes=<offset>-` resume into `.part` across TCP drops or stall timeouts;
    /// 3. Streaming 64KB chunk writes + SHA-256 integrity check before atomic promote `.part` → `finalPath`.
    static func downloadWithResume(
        url: URL,
        cacheDir: URL,
        fileName: String,
        expectedSha256: String?,
        expectedTotalBytes: Int64? = nil,
        userAgent: String = "PolaClip",
        maxAttempts: Int = 6,
        stallTimeoutSeconds: TimeInterval = 30,
        retryDelayBaseSeconds: TimeInterval = 1.0,
        onProgress: (@Sendable (ResumableDownloadProgress) -> Void)? = nil
    ) async throws -> ResumableDownloadResult {
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        let finalURL = cacheDir.appendingPathComponent(fileName)
        let partURL = cacheDir.appendingPathComponent(fileName + ".part")
        let normalizedExpectedSha = expectedSha256?.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let attemptsLimit = max(1, maxAttempts)

        // 1. Verified cache hit — zero network traffic
        if let exp = normalizedExpectedSha, !exp.isEmpty, FileManager.default.fileExists(atPath: finalURL.path) {
            if let cachedHash = try? AppUpdater.sha256Hex(of: finalURL), cachedHash == exp {
                let sz = fileSize(of: finalURL)
                onProgress?(ResumableDownloadProgress(
                    downloadedBytes: sz, totalBytes: sz, attempt: 1, maxAttempts: attemptsLimit,
                    retrying: false, resumedBytes: sz
                ))
                return ResumableDownloadResult(
                    fileURL: finalURL,
                    actualSha256: cachedHash,
                    totalBytes: sz,
                    attempts: 0,
                    resumedFromCache: true,
                    resumedFromPartBytes: sz
                )
            }
            try? FileManager.default.removeItem(at: finalURL)
        }

        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = max(2, stallTimeoutSeconds)
        cfg.timeoutIntervalForResource = max(60, stallTimeoutSeconds * 20)
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: cfg)
        defer { session.invalidateAndCancel() }

        var initialResumedBytes: Int64 = 0
        var lastError: Error? = nil

        for attempt in 1...attemptsLimit {
            try Task.checkCancellation()
            var existingBytes = fileSize(of: partURL)
            if attempt == 1 { initialResumedBytes = existingBytes }

            // If `.part` is already complete and matches SHA-256, promote immediately without a network round-trip.
            if let exp = normalizedExpectedSha, !exp.isEmpty, existingBytes > 0,
               let partHash = try? AppUpdater.sha256Hex(of: partURL), partHash == exp {
                try? FileManager.default.removeItem(at: finalURL)
                try FileManager.default.moveItem(at: partURL, to: finalURL)
                onProgress?(ResumableDownloadProgress(
                    downloadedBytes: existingBytes, totalBytes: existingBytes, attempt: attempt,
                    maxAttempts: attemptsLimit, retrying: false, resumedBytes: existingBytes
                ))
                return ResumableDownloadResult(
                    fileURL: finalURL,
                    actualSha256: partHash,
                    totalBytes: existingBytes,
                    attempts: attempt,
                    resumedFromCache: false,
                    resumedFromPartBytes: existingBytes
                )
            }

            var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: max(2, stallTimeoutSeconds))
            req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            if existingBytes > 0 {
                req.setValue("bytes=\(existingBytes)-", forHTTPHeaderField: "Range")
            }

            do {
                let (asyncBytes, response) = try await session.bytes(for: req)
                guard let http = response as? HTTPURLResponse else {
                    throw DownloadError.badStatus(0)
                }

                if http.statusCode == 416 {
                    // Range offset invalid (e.g. file grew/changed on server) — reset `.part` and retry cleanly.
                    try? FileManager.default.removeItem(at: partURL)
                    existingBytes = 0
                    throw DownloadError.badStatus(416)
                }

                guard http.statusCode == 200 || http.statusCode == 206 else {
                    throw DownloadError.badStatus(http.statusCode)
                }

                let isPartial: Bool
                var totalBytes: Int64 = expectedTotalBytes ?? 0
                if http.statusCode == 206 && existingBytes > 0 {
                    if let crHeader = http.value(forHTTPHeaderField: "Content-Range"),
                       let parsed = parseContentRange(crHeader),
                       parsed.start == existingBytes {
                        isPartial = true
                        if let t = parsed.total, t > 0 { totalBytes = t }
                    } else {
                        isPartial = true
                        if response.expectedContentLength > 0 {
                            totalBytes = existingBytes + response.expectedContentLength
                        }
                    }
                } else {
                    isPartial = false
                    existingBytes = 0
                    if response.expectedContentLength > 0 {
                        totalBytes = response.expectedContentLength
                    }
                }

                if !isPartial || !FileManager.default.fileExists(atPath: partURL.path) {
                    FileManager.default.createFile(atPath: partURL.path, contents: nil)
                }
                let handle = try FileHandle(forWritingTo: partURL)
                if isPartial {
                    try handle.seekToEnd()
                } else {
                    try handle.truncate(atOffset: 0)
                }

                var writtenBytes = existingBytes
                var buffer = Data()
                buffer.reserveCapacity(16 * 1024)
                var lastReportTime = Date.distantPast

                do {
                    for try await byte in asyncBytes {
                        try Task.checkCancellation()
                        buffer.append(byte)
                        if buffer.count >= 16 * 1024 {
                            try handle.write(contentsOf: buffer)
                            writtenBytes += Int64(buffer.count)
                            buffer.removeAll(keepingCapacity: true)
                            let now = Date()
                            if now.timeIntervalSince(lastReportTime) >= 0.08 {
                                lastReportTime = now
                                onProgress?(ResumableDownloadProgress(
                                    downloadedBytes: writtenBytes,
                                    totalBytes: totalBytes,
                                    attempt: attempt,
                                    maxAttempts: attemptsLimit,
                                    retrying: false,
                                    resumedBytes: isPartial ? existingBytes : 0
                                ))
                            }
                        }
                    }
                    if !buffer.isEmpty {
                        try handle.write(contentsOf: buffer)
                        writtenBytes += Int64(buffer.count)
                        buffer.removeAll(keepingCapacity: false)
                    }
                    try handle.synchronize()
                    try handle.close()
                } catch {
                    // Flush any already-buffered bytes before closing so resume picks up right here.
                    if !buffer.isEmpty {
                        try? handle.write(contentsOf: buffer)
                        try? handle.synchronize()
                    }
                    try? handle.close()
                    throw error
                }

                let actualSize = fileSize(of: partURL)
                if totalBytes > 0 && actualSize < totalBytes {
                    throw DownloadError.truncated(received: actualSize, expected: totalBytes)
                }

                let actualSha = try AppUpdater.sha256Hex(of: partURL)
                if let exp = normalizedExpectedSha, !exp.isEmpty, actualSha != exp {
                    try? FileManager.default.removeItem(at: partURL)
                    throw DownloadError.checksumMismatch(actual: actualSha, expected: exp)
                }

                try? FileManager.default.removeItem(at: finalURL)
                try FileManager.default.moveItem(at: partURL, to: finalURL)

                let finalSize = fileSize(of: finalURL)
                onProgress?(ResumableDownloadProgress(
                    downloadedBytes: finalSize,
                    totalBytes: max(totalBytes, finalSize),
                    attempt: attempt,
                    maxAttempts: attemptsLimit,
                    retrying: false,
                    resumedBytes: isPartial ? existingBytes : 0
                ))

                return ResumableDownloadResult(
                    fileURL: finalURL,
                    actualSha256: actualSha,
                    totalBytes: finalSize,
                    attempts: attempt,
                    resumedFromCache: false,
                    resumedFromPartBytes: max(initialResumedBytes, isPartial ? existingBytes : 0)
                )
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
                // Do not retry deterministic checksum corruption if server returned corrupted full file
                if case DownloadError.checksumMismatch = error {
                    throw error
                }
                if attempt < attemptsLimit {
                    let saved = fileSize(of: partURL)
                    onProgress?(ResumableDownloadProgress(
                        downloadedBytes: saved,
                        totalBytes: expectedTotalBytes ?? 0,
                        attempt: attempt + 1,
                        maxAttempts: attemptsLimit,
                        retrying: true,
                        resumedBytes: saved
                    ))
                    let delay = min(retryDelayBaseSeconds * pow(1.8, Double(attempt - 1)), 8.0)
                    try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                }
            }
        }

        throw DownloadError.exhausted(lastError?.localizedDescription ?? L10n.tr("网络连接中断"))
    }

    private static func fileSize(of url: URL) -> Int64 {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let n = attrs[.size] as? NSNumber else { return 0 }
        return n.int64Value
    }
}

// MARK: - Update & What's New Window Controller

@MainActor
final class UpdateWindowController: NSObject, NSWindowDelegate {
    static let shared = UpdateWindowController()

    private var window: NSWindow?
    private var acknowledgeInstalledNotesOnClose = false

    func applyScreenCaptureProtection(_ hide: Bool) {
        window?.sharingType = ScreenCaptureProtection.sharingType(hide: hide)
    }

    func showUpdate(checkNow: Bool = false) {
        acknowledgeInstalledNotesOnClose = false
        if checkNow {
            Task { @MainActor in
                await AppUpdater.shared.checkForUpdates(userInitiated: true)
            }
        } else {
            // Silently refresh manifest on open so a newer build (e.g. 44 over 43) supersedes immediately.
            switch AppUpdater.shared.state {
            case .available, .readyToInstall, .idle, .upToDate:
                Task { @MainActor in
                    await AppUpdater.shared.checkForUpdates(userInitiated: false)
                }
            default:
                break
            }
        }
        present(title: L10n.tr("PolaClip 软件更新"), size: NSSize(width: 580, height: 560)) {
            AppUpdateSheetView(updater: AppUpdater.shared) { [weak self] in
                self?.close()
            }
        }
    }

    func showWhatsNew(_ pending: PendingWhatsNew, acknowledgeOnClose: Bool = false) {
        acknowledgeInstalledNotesOnClose = acknowledgeOnClose
        let hasHighlights = pending.releases.contains { !$0.highlights.isEmpty }
        let totalBullets = pending.releases.reduce(0) { $0 + $1.features.count + $1.improvements.count + $1.fixes.count }
        let size: NSSize = hasHighlights
            ? NSSize(width: 580, height: 580)
            : NSSize(width: 520, height: totalBullets <= 4 ? 360 : 480)
        present(title: L10n.tr("PolaClip 本次更新"), size: size) {
            WhatsNewSheetView(pending: pending) { [weak self] in
                self?.close()
            }
        }
    }

    func close() {
        acknowledgeInstalledNotesIfNeeded()
        window?.orderOut(nil)
        window = nil
    }

    func windowWillClose(_ notification: Notification) {
        acknowledgeInstalledNotesIfNeeded()
        window = nil
    }

    private func acknowledgeInstalledNotesIfNeeded() {
        guard acknowledgeInstalledNotesOnClose else { return }
        acknowledgeInstalledNotesOnClose = false
        GuideState.markWhatsNewSeen(settings: .shared)
        AppUpdater.shared.discardPendingWhatsNew()
    }

    private func present<V: View>(title: String, size: NSSize, @ViewBuilder content: () -> V) {
        let root = content()
            .frame(width: size.width, height: size.height)
            .controlSize(.regular)
            .polaTint()
            .polaLocalizedRoot()
        let hc = NSHostingController(rootView: root)
        hc.sizingOptions = []
        if let existing = window {
            existing.title = title
            existing.contentViewController = hc
            existing.minSize = size
            existing.maxSize = size
            existing.setContentSize(size)
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let w = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        w.title = title
        w.isMovableByWindowBackground = true
        w.isReleasedWhenClosed = false
        w.delegate = self
        w.sharingType = ScreenCaptureProtection.currentSharingType
        w.contentViewController = hc
        w.minSize = size
        w.maxSize = size
        w.setContentSize(size)
        w.center()
        self.window = w
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

// MARK: - Compact Top-Bar Pill

struct UpdateHeaderPill: View {
    @ObservedObject var updater: AppUpdater
    let action: () -> Void

    var body: some View {
        if let label = updater.topBarPillLabel {
            Button(action: action) {
                HStack(spacing: 3.5) {
                    Image(systemName: updater.topBarPillIcon)
                        .font(.system(size: 9.5, weight: .bold))
                    Text(label)
                        .font(.system(size: 10.5, weight: .semibold))
                        .monospacedDigit()
                        .fixedSize()
                }
                .foregroundStyle(Paper.vermilion)
                .padding(.horizontal, 8)
                .padding(.vertical, 3.5)
                .background(Capsule().fill(Paper.vermilion.opacity(0.12)))
                .overlay(Capsule().strokeBorder(Paper.vermilion.opacity(0.32), lineWidth: 0.9))
                .contentShape(Capsule())
            }
            .buttonStyle(PolaTactileButtonStyle())
            .help(helpText)
            .transition(.opacity.combined(with: .scale(scale: 0.88)))
        }
    }

    private var helpText: String {
        if let info = updater.currentInfo {
            return L10n.fmt("发现新版本 v%@ (Build %@)，点击查看更新内容与下载", String(describing: info.artifact.latestVersion), String(describing: info.artifact.latestBuild))
        }
        return L10n.tr("查看 PolaClip 更新")
    }
}

/// Permanent top-bar update icon button for TopTray / Side Drawer:
/// - At rest (up-to-date): compact monochrome `checkmark.circle` icon matching Pin & Settings (calm "up-to-date" signal); clicking checks for updates immediately.
/// - When an update is available: morphs into the vermilion `UpdateHeaderPill` (`↑ 有更新` / `45%` / `↻ 重启更新`).
struct UpdateHeaderButton: View {
    @ObservedObject var updater: AppUpdater
    let onOpen: (_ checkNow: Bool) -> Void
    @State private var hovering = false

    var body: some View {
        if updater.topBarPillLabel != nil {
            UpdateHeaderPill(updater: updater) { onOpen(false) }
        } else {
            Button { onOpen(true) } label: {
                Image(systemName: "checkmark.circle")
                    .font(.system(size: TopBarToolIconSpec.symbolSize, weight: TopBarToolIconSpec.symbolWeight))
                    .foregroundStyle(hovering ? Color.primary : Color.secondary)
                    .frame(width: TopBarToolIconSpec.buttonSize, height: TopBarToolIconSpec.buttonSize)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PolaTactileButtonStyle())
            .onHover { hovering = $0 }
            .accessibilityHint(L10n.fmt("已是最新版（当前 %@）· 点击检查更新", String(describing: AppIdentity.versionDisplay)))
        }
    }
}

// MARK: - Update Sheet View

private struct AppUpdateSheetView: View {
    @ObservedObject var updater: AppUpdater
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, 20)
                .padding(.top, 18)
                .padding(.bottom, 14)

            Divider()

            contentBody
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()

            footer
                .padding(.horizontal, 20)
                .padding(.top, 14)
                .padding(.bottom, 18)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var header: some View {
        HStack(spacing: 12) {
            BrandMark().frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 2) {
                if let info = updater.currentInfo {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(L10n.fmt("更新到 v%@", String(describing: info.artifact.latestVersion)))
                            .font(.system(size: 16, weight: .bold))
                        Text("Build \(info.artifact.latestBuild)")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Paper.vermilion)
                            .padding(.horizontal, 6).padding(.vertical, 1.5)
                            .background(Capsule().fill(Paper.vermilion.opacity(0.12)))
                    }
                    Text(L10n.fmt("自 v%@ (Build %@) 以来的更新内容", String(describing: info.currentVersion), String(describing: info.currentBuild)))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                } else {
                    Text(L10n.tr("PolaClip 软件更新"))
                        .font(.system(size: 16, weight: .bold))
                    Text(L10n.fmt("当前版本 %@", String(describing: AppIdentity.versionDisplay)))
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
        }
    }

    @ViewBuilder
    private var contentBody: some View {
        if let info = updater.currentInfo {
            ReleaseNotesListView(releases: info.releases)
        } else {
            VStack(spacing: 12) {
                switch updater.state {
                case .checking:
                    ProgressView()
                    Text(L10n.tr("正在检查最新版本…"))
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                case .upToDate:
                    VStack(spacing: 0) {
                        HStack(spacing: 12) {
                            Image(systemName: "checkmark.seal.fill")
                                .font(.system(size: 28))
                                .foregroundStyle(.green)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(L10n.tr("已是最新版本"))
                                    .font(.system(size: 14.5, weight: .semibold))
                                Text(L10n.fmt("当前运行 PolaClip %@", String(describing: AppIdentity.versionDisplay)))
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                        .padding(.horizontal, 22)
                        .padding(.vertical, 14)
                        .background(Color.green.opacity(0.06))
                        if !updater.currentReleaseNotes.isEmpty {
                            Divider()
                            ReleaseNotesListView(releases: updater.currentReleaseNotes)
                        } else {
                            Spacer()
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                case .error(let msg, _):
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 30))
                        .foregroundStyle(.orange)
                    Text(msg)
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 28)
                default:
                    ProgressView()
                    Text(L10n.tr("准备检查更新…"))
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private var footer: some View {
        VStack(alignment: .leading, spacing: 10) {
            if case .downloading(_, let progress, let received, let total) = updater.state {
                VStack(alignment: .leading, spacing: 4) {
                    ProgressView(value: progress)
                        .tint(Paper.vermilion)
                    HStack {
                        let prefix = updater.downloadStatusNote
                            ?? (updater.isSilentBackgroundDownload ? L10n.tr("正在后台静默下载（支持断点续传）…") : L10n.tr("正在下载安装包（支持断点续传）…"))
                        Text("\(prefix) \(Self.formatMB(received)) / \(Self.formatMB(total))")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Text("\(Int((progress * 100).rounded()))%")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Paper.vermilion)
                    }
                }
            } else if case .verifying = updater.state {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(L10n.tr("正在校验 SHA-256 与 Apple Developer ID 签名…"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
            } else if case .installing = updater.state {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(L10n.tr("正在替换应用并自动重启…"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
            } else if case .error(let msg, let info) = updater.state, info != nil {
                Label(msg, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.orange)
            }

            if updater.isAvailableOrReady {
                let recentCount = ClipStore.shared.items.count
                HStack(alignment: .top, spacing: 7) {
                    Image(systemName: recentCount > 0 ? "exclamationmark.circle.fill" : "info.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(recentCount > 0 ? Color.orange : Color.secondary)
                        .padding(.top, 1)
                    Text(
                        recentCount > 0
                            ? L10n.fmt("提示：更新重启会清空本机「最近」临时记录（当前 %@ 项）；重要内容请先拖入左侧「常用 / 钉板」常驻保留，设置与多设备配对不受影响。", String(describing: recentCount))
                            : L10n.tr("提示：更新重启仅清理临时缓存，「常用」「密钥」等常驻钉板、设置与多设备配对均不受影响。")
                    )
                    .font(.system(size: 11))
                    .foregroundStyle(recentCount > 0 ? Color.primary.opacity(0.86) : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(recentCount > 0 ? Color.orange.opacity(0.10) : Color.primary.opacity(0.045))
                )
            }

            HStack(spacing: 8) {
                switch updater.state {
                case .available(let info):
                    Button {
                        Task { await updater.checkForUpdates(userInitiated: true) }
                    } label: {
                        Label(L10n.tr("重新检查"), systemImage: "arrow.clockwise")
                    }
                    .help(L10n.tr("重新拉取最新版本清单，若有更新可直接跳过旧版安装"))
                    Spacer()
                    Button(L10n.tr("稍后"), action: onClose)
                    Button(L10n.fmt("下载更新（%@）", String(describing: Self.formatMB(info.artifact.sizeBytes)))) {
                        updater.startDownload()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Paper.vermilion)
                case .downloading:
                    Spacer()
                    Button(L10n.tr("取消下载")) { updater.cancelDownload() }
                case .verifying, .installing:
                    Spacer()
                    Button(L10n.tr("请稍候…")) {}.disabled(true)
                case .readyToInstall:
                    Label(L10n.tr("校验通过"), systemImage: "checkmark.shield.fill")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.green)
                    Button {
                        Task { await updater.checkForUpdates(userInitiated: true) }
                    } label: {
                        Label(L10n.tr("重新检查"), systemImage: "arrow.clockwise")
                    }
                    .help(L10n.tr("检查是否有比当前已下载版本更新的发布"))
                    Spacer()
                    Button(L10n.tr("稍后"), action: onClose)
                    Button(L10n.tr("立即更新并重启")) {
                        updater.installAndRelaunch()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Paper.vermilion)
                case .error(_, let info) where info != nil:
                    Spacer()
                    Button(L10n.tr("关闭"), action: onClose)
                    Button(L10n.tr("重试下载")) {
                        Task {
                            await updater.retryDownloadWithFreshManifest()
                        }
                    }
                        .buttonStyle(.borderedProminent)
                        .tint(Paper.vermilion)
                default:
                    Spacer()
                    Button(L10n.tr("重新检查")) {
                        Task { await updater.checkForUpdates(userInitiated: true) }
                    }
                    Button(L10n.tr("关闭"), action: onClose)
                        .buttonStyle(.borderedProminent)
                        .tint(Paper.vermilion)
                }
            }
        }
    }

    private static func formatMB(_ bytes: Int64) -> String {
        guard bytes > 0 else { return "—" }
        return String(format: "%.1f MB", Double(bytes) / (1024 * 1024))
    }
}

// MARK: - Post-Update What's New Sheet

private struct WhatsNewSheetView: View {
    let pending: PendingWhatsNew
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "sparkles")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(Paper.vermilion)
                    .frame(width: 34, height: 34)
                    .background(Paper.vermilion.opacity(0.12), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(pending.headline)
                        .font(.system(size: 15.5, weight: .bold))
                        .fixedSize(horizontal: false, vertical: true)
                    Text(pending.subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 14)

            Divider()

            ReleaseNotesListView(releases: pending.releases)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()

            HStack {
                Text(AppIdentity.versionDisplay)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                Button(L10n.tr("知道了"), action: onClose)
                    .buttonStyle(.borderedProminent)
                    .tint(Paper.vermilion)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .padding(.bottom, 18)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Grouped Release Notes List (Visual Highlights + Structured Bullets)

/// Lightweight in-memory image cache for illustrated release highlight screenshots.
@MainActor
final class ReleaseHighlightImageCache {
    static let shared = ReleaseHighlightImageCache()
    private let cache = NSCache<NSString, NSImage>()

    func cached(for urlString: String) -> NSImage? {
        cache.object(forKey: urlString as NSString)
    }

    func load(urlString: String) async -> NSImage? {
        if let hit = cached(for: urlString) { return hit }
        guard let url = URL(string: urlString) else { return nil }
        if url.isFileURL {
            if let img = NSImage(contentsOf: url) {
                cache.setObject(img, forKey: urlString as NSString)
                return img
            }
            return nil
        }
        guard url.scheme == "https" || url.scheme == "http" else { return nil }
        var req = URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad, timeoutInterval: 15)
        req.setValue("PolaClip/\(AppIdentity.version) (Build \(AppIdentity.build))", forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let img = NSImage(data: data) else {
            return nil
        }
        cache.setObject(img, forKey: urlString as NSString)
        return img
    }
}

private struct ReleaseHighlightImageView: View {
    let urlString: String
    @State private var image: NSImage?
    @State private var failed = false

    init(urlString: String) {
        self.urlString = urlString
        // Synchronously resolve local file:// URLs or already-cached images for crisp zero-flicker rendering & snapshot tests
        if let cached = ReleaseHighlightImageCache.shared.cached(for: urlString) {
            _image = State(initialValue: cached)
        } else if let url = URL(string: urlString), url.isFileURL, let img = NSImage(contentsOf: url) {
            _image = State(initialValue: img)
        } else {
            _image = State(initialValue: nil)
        }
    }

    var body: some View {
        Group {
            if let img = image {
                Image(nsImage: img)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: 240)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.8)
                    )
            } else if !failed {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(L10n.tr("正在加载更新预览图…"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 110)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.primary.opacity(0.04))
                )
            }
        }
        .task(id: urlString) {
            guard image == nil else { return }
            if let loaded = await ReleaseHighlightImageCache.shared.load(urlString: urlString) {
                image = loaded
            } else {
                failed = true
            }
        }
    }
}

struct ReleaseNotesListView: View {
    let releases: [ReleaseNoteEntry]
    @State private var zoomedHighlight: (highlight: ReleaseHighlight, versionTag: String)? = nil

    private var visualHighlights: [(highlight: ReleaseHighlight, versionTag: String)] {
        releases.flatMap { r in
            r.highlights.map { ($0, "v\(r.version) · b\(r.build)") }
        }
    }
    private var features: [(String, String)] {
        releases.flatMap { r in r.features.map { ($0, "v\(r.version) · b\(r.build)") } }
    }
    private var improvements: [(String, String)] {
        releases.flatMap { r in r.improvements.map { ($0, "v\(r.version) · b\(r.build)") } }
    }
    private var fixes: [(String, String)] {
        releases.flatMap { r in r.fixes.map { ($0, "v\(r.version) · b\(r.build)") } }
    }

    var body: some View {
        ZStack {
            ScrollView(showsIndicators: false) {
                releaseBodyContent
            }

            if let zoomed = zoomedHighlight {
                ZStack {
                    Color.black.opacity(0.76)
                        .ignoresSafeArea()
                        .onTapGesture { zoomedHighlight = nil }
                    VStack(spacing: 10) {
                        HStack {
                            Text(zoomed.highlight.title)
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(.white)
                            Spacer()
                            Button {
                                zoomedHighlight = nil
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 18))
                                    .foregroundStyle(.white.opacity(0.85))
                            }
                            .buttonStyle(.plain)
                        }
                        ReleaseHighlightImageView(urlString: zoomed.highlight.imageUrl)
                            .frame(maxHeight: 420)
                        if !zoomed.highlight.caption.isEmpty {
                            Text(zoomed.highlight.caption)
                                .font(.system(size: 11.5))
                                .foregroundStyle(.white.opacity(0.84))
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(16)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(Color(red: 0.11, green: 0.11, blue: 0.125))
                            .overlay(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
                            )
                    )
                    .padding(18)
                }
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.16), value: zoomedHighlight != nil)
    }

    /// Exposed for static offscreen snapshot rendering without ScrollView clipping.
    var releaseBodyContent: some View {
        VStack(alignment: .leading, spacing: 18) {
            if !visualHighlights.isEmpty {
                highlightsSection
            }
            if !features.isEmpty {
                section(L10n.tr("新功能"), count: features.count, items: features)
            }
            if !improvements.isEmpty {
                section(L10n.tr("改进"), count: improvements.count, items: improvements)
            }
            if !fixes.isEmpty {
                section(L10n.tr("修复"), count: fixes.count, items: fixes)
            }
            if releases.isEmpty {
                Text(L10n.tr("暂时没有取到本版更新说明。"))
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
            } else if visualHighlights.isEmpty && features.isEmpty && improvements.isEmpty && fixes.isEmpty {
                Text(L10n.tr("包含体验优化与稳定性改进。"))
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var highlightsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Image(systemName: "photo.on.rectangle.angled")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Paper.vermilion)
                Text(L10n.tr("本次更新亮点"))
                    .font(.system(size: 13, weight: .bold))
                Text("\(visualHighlights.count)")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(L10n.tr("点击图片可放大"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
            }

            ForEach(Array(visualHighlights.enumerated()), id: \.offset) { _, entry in
                let h = entry.highlight
                VStack(alignment: .leading, spacing: 10) {
                    Button {
                        zoomedHighlight = entry
                    } label: {
                        ReleaseHighlightImageView(urlString: h.imageUrl)
                    }
                    .buttonStyle(.plain)
                    .help(L10n.tr("点击查看大图"))

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .center, spacing: 6) {
                            if let badge = h.badge, !badge.isEmpty {
                                Text(badge)
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(Paper.vermilion)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(Paper.vermilion.opacity(0.12)))
                            }
                            Text(h.title)
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(.primary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 4)
                            Text(entry.versionTag)
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.tertiary)
                        }
                        if !h.caption.isEmpty {
                            Text(h.caption)
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.primary.opacity(0.035))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.8)
                        )
                )
            }
        }
    }

    private func section(_ title: String, count: Int, items: [(String, String)]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 12.5, weight: .bold))
                Text("\(count)")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            ForEach(Array(items.enumerated()), id: \.offset) { _, entry in
                HStack(alignment: .top, spacing: 8) {
                    Text("•")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Paper.vermilion)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.0)
                            .font(.system(size: 12))
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(entry.1)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.tertiary)
                    }
                }
            }
        }
    }
}
