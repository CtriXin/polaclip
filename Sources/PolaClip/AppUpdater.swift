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
}

// MARK: - Core Updater

@MainActor
final class AppUpdater: ObservableObject {
    static let shared = AppUpdater()

    static let manifestURL = URL(string: "https://polaclip.evilsngx.ccwu.cc/downloads/updates.json")!
    private static let pendingWhatsNewKey = "updater.pendingWhatsNew"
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

    private var timer: Timer?
    private var activeDownloadTask: URLSessionDownloadTask?
    private var activeSession: URLSession?
    private var downloadDelegate: DownloadProgressDelegate?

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
            return "有更新"
        case .downloading(_, let p, _, _):
            return "\(Int((min(max(p, 0), 1) * 100).rounded()))%"
        case .verifying:
            return "校验中"
        case .readyToInstall:
            return "重启更新"
        case .installing:
            return "更新中"
        case .error(_, let info) where info != nil:
            return "有更新"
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

    func checkPendingWhatsNewOnLaunch() {
        guard !DemoMode.isActive else { return }
        guard let data = AppIdentity.defaults.data(forKey: Self.pendingWhatsNewKey),
              let pending = try? JSONDecoder().decode(PendingWhatsNew.self, from: data) else {
            return
        }
        let curBuild = AppIdentity.buildNumber
        let curVer = AppIdentity.version
        let upgraded = curBuild >= pending.toBuild || Self.compareSemver(curVer, pending.toVersion) >= 0
        AppIdentity.defaults.removeObject(forKey: Self.pendingWhatsNewKey)
        guard upgraded else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            UpdateWindowController.shared.showWhatsNew(pending)
        }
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
                    state = .error("检查更新失败（服务器响应异常），请稍后重试", info: previousInfo)
                }
                return
            }
            let manifest = try JSONDecoder().decode(UpdateManifest.self, from: data)
            lastCheckedAt = Date()
            currentReleaseNotes = manifest.releases.sorted { $0.build > $1.build }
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
                   ready.info.artifact.sha256 == mac.sha256,
                   FileManager.default.fileExists(atPath: ready.dmg.path) {
                    state = .readyToInstall(info, dmgURL: ready.dmg)
                } else {
                    if let stale = previousReady?.dmg {
                        try? FileManager.default.removeItem(at: stale)
                    }
                    state = .available(info)
                }
            } else {
                state = .upToDate
            }
        } catch {
            if userInitiated {
                state = .error("无法连接更新服务：\(error.localizedDescription)", info: previousInfo)
            }
        }
    }

    // MARK: Download & Verify

    func startDownload() {
        guard let info = currentInfo,
              let url = URL(string: info.artifact.url, relativeTo: Self.manifestURL)?.absoluteURL,
              url.scheme == "https" else {
            state = .error("无效的更新下载地址", info: currentInfo)
            return
        }
        cancelDownloadInternal()
        state = .downloading(info, progress: 0, receivedBytes: 0, totalBytes: info.artifact.sizeBytes)

        let delegate = DownloadProgressDelegate(
            onProgress: { [weak self] written, expected in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let total = expected > 0 ? expected : info.artifact.sizeBytes
                    let pct = total > 0 ? Double(written) / Double(total) : 0
                    self.state = .downloading(info, progress: min(max(pct, 0), 1), receivedBytes: written, totalBytes: total)
                }
            },
            onFinish: { [weak self] tempURL in
                let destDir = FileManager.default.temporaryDirectory.appendingPathComponent("polaclip-updates", isDirectory: true)
                try? FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
                let dest = destDir.appendingPathComponent("PolaClip-\(info.artifact.latestVersion)-b\(info.artifact.latestBuild).dmg")
                try? FileManager.default.removeItem(at: dest)
                do {
                    try FileManager.default.moveItem(at: tempURL, to: dest)
                    Task { @MainActor [weak self] in
                        self?.activeDownloadTask = nil
                        await self?.verifyDownloadedDMG(dest, info: info)
                    }
                } catch {
                    Task { @MainActor [weak self] in
                        self?.activeDownloadTask = nil
                        self?.state = .error("保存安装包失败：\(error.localizedDescription)", info: info)
                    }
                }
            },
            onError: { [weak self] err in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.activeDownloadTask = nil
                    if (err as NSError).code == NSURLErrorCancelled {
                        self.state = .available(info)
                    } else {
                        self.state = .error("下载失败：\(err.localizedDescription)", info: info)
                    }
                }
            }
        )
        self.downloadDelegate = delegate
        let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
        self.activeSession = session
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 120)
        req.setValue("PolaClip/\(AppIdentity.version)", forHTTPHeaderField: "User-Agent")
        let task = session.downloadTask(with: req)
        self.activeDownloadTask = task
        task.resume()
    }

    func cancelDownload() {
        let info = currentInfo
        cancelDownloadInternal()
        if let info { state = .available(info) }
    }

    private func cancelDownloadInternal() {
        activeDownloadTask?.cancel()
        activeDownloadTask = nil
        activeSession?.invalidateAndCancel()
        activeSession = nil
        downloadDelegate = nil
    }

    private func verifyDownloadedDMG(_ dmgURL: URL, info: UpdateInfo) async {
        state = .verifying(info)
        let expectedHash = info.artifact.sha256.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let currentAppURL = Bundle.main.bundleURL

        let result: Result<Void, Error> = await Task.detached(priority: .userInitiated) {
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
            state = .readyToInstall(info, dmgURL: dmgURL)
        case .failure(let err):
            try? FileManager.default.removeItem(at: dmgURL)
            state = .error(err.localizedDescription, info: info)
        }
    }

    // MARK: Install & Relaunch

    func installAndRelaunch() {
        guard case .readyToInstall(let info, let dmgURL) = state else { return }
        guard FileManager.default.fileExists(atPath: dmgURL.path) else {
            state = .error("安装包已失效，请重新下载", info: info)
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
            state = .error("当前账户对 \(parentDir.path) 无写入权限，已在访达中打开安装包，请手动拖入「应用程序」", info: info)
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
            state = .error("无法启动更新程序：\(error.localizedDescription)", info: info)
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
            case .checksumMismatch: return "安装包 SHA-256 校验未通过，已自动中止安装"
            case .missingAppInDMG: return "安装包内未找到 PolaClip.app"
            case .invalidSignature(let msg): return "签名校验未通过：\(msg)"
            case .mountFailed: return "无法挂载下载的 DMG 映像"
            }
        }
    }

    nonisolated private static func sha256Hex(of url: URL) throws -> String {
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
            throw UpdaterError.invalidSignature("应用签名损坏或未签名")
        }
        let cand = codesignInfo(for: candidateApp)
        guard cand.identifier == AppIdentity.bundleID else {
            throw UpdaterError.invalidSignature("Bundle ID 不匹配")
        }
        let running = codesignInfo(for: runningApp)
        if let runningTeam = running.team, cand.team != runningTeam {
            throw UpdaterError.invalidSignature("开发者团队签名不一致")
        }
    }
}

private final class DownloadProgressDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    let onProgress: (Int64, Int64) -> Void
    let onFinish: (URL) -> Void
    let onError: (Error) -> Void

    init(onProgress: @escaping (Int64, Int64) -> Void,
         onFinish: @escaping (URL) -> Void,
         onError: @escaping (Error) -> Void) {
        self.onProgress = onProgress
        self.onFinish = onFinish
        self.onError = onError
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        onProgress(totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        onFinish(location)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { onError(error) }
    }
}

// MARK: - Update & What's New Window Controller

@MainActor
final class UpdateWindowController: NSObject, NSWindowDelegate {
    static let shared = UpdateWindowController()

    private var window: NSWindow?

    func showUpdate(checkNow: Bool = false) {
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
        present(title: "PolaClip 软件更新", size: NSSize(width: 580, height: 560)) {
            AppUpdateSheetView(updater: AppUpdater.shared) { [weak self] in
                self?.close()
            }
        }
    }

    func showWhatsNew(_ pending: PendingWhatsNew) {
        let hasHighlights = pending.releases.contains { !$0.highlights.isEmpty }
        let totalBullets = pending.releases.reduce(0) { $0 + $1.features.count + $1.improvements.count + $1.fixes.count }
        let size: NSSize = hasHighlights
            ? NSSize(width: 580, height: 580)
            : NSSize(width: 500, height: totalBullets <= 4 ? 330 : 440)
        present(title: "PolaClip 更新记录", size: size) {
            WhatsNewSheetView(pending: pending) { [weak self] in
                self?.close()
            }
        }
    }

    func close() {
        window?.orderOut(nil)
        window = nil
    }

    func windowWillClose(_ notification: Notification) {
        window = nil
    }

    private func present<V: View>(title: String, size: NSSize, @ViewBuilder content: () -> V) {
        let root = content()
            .frame(width: size.width, height: size.height)
            .controlSize(.regular)
            .polaTint()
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
                        .fixedSize()
                }
                .foregroundStyle(Paper.vermilion)
                .padding(.horizontal, 8)
                .padding(.vertical, 3.5)
                .background(Capsule().fill(Paper.vermilion.opacity(0.12)))
                .overlay(Capsule().strokeBorder(Paper.vermilion.opacity(0.32), lineWidth: 0.9))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help(helpText)
            .transition(.opacity.combined(with: .scale(scale: 0.88)))
        }
    }

    private var helpText: String {
        if let info = updater.currentInfo {
            return "发现新版本 v\(info.artifact.latestVersion) (Build \(info.artifact.latestBuild))，点击查看更新内容与下载"
        }
        return "查看 PolaClip 更新"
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
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(hovering ? Color.primary : Color.secondary)
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .accessibilityHint("已是最新版（当前 \(AppIdentity.versionDisplay)）· 点击检查更新")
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
                        Text("更新到 v\(info.artifact.latestVersion)")
                            .font(.system(size: 16, weight: .bold))
                        Text("Build \(info.artifact.latestBuild)")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Paper.vermilion)
                            .padding(.horizontal, 6).padding(.vertical, 1.5)
                            .background(Capsule().fill(Paper.vermilion.opacity(0.12)))
                    }
                    Text("自 v\(info.currentVersion) (Build \(info.currentBuild)) 以来的更新内容")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                } else {
                    Text("PolaClip 软件更新")
                        .font(.system(size: 16, weight: .bold))
                    Text("当前版本 \(AppIdentity.versionDisplay)")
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
                    Text("正在检查最新版本…")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                case .upToDate:
                    VStack(spacing: 0) {
                        HStack(spacing: 12) {
                            Image(systemName: "checkmark.seal.fill")
                                .font(.system(size: 28))
                                .foregroundStyle(.green)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("已是最新版本")
                                    .font(.system(size: 14.5, weight: .semibold))
                                Text("当前运行 PolaClip \(AppIdentity.versionDisplay)")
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
                    Text("准备检查更新…")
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
                        Text("正在下载安装包… \(Self.formatMB(received)) / \(Self.formatMB(total))")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(Int((progress * 100).rounded()))%")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Paper.vermilion)
                    }
                }
            } else if case .verifying = updater.state {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在校验 SHA-256 与 Apple Developer ID 签名…")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
            } else if case .installing = updater.state {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在替换应用并自动重启…")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
            } else if case .error(let msg, let info) = updater.state, info != nil {
                Label(msg, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.orange)
            }

            HStack(spacing: 8) {
                switch updater.state {
                case .available(let info):
                    Button {
                        Task { await updater.checkForUpdates(userInitiated: true) }
                    } label: {
                        Label("重新检查", systemImage: "arrow.clockwise")
                    }
                    .help("重新拉取最新版本清单，若有更新可直接跳过旧版安装")
                    Spacer()
                    Button("稍后", action: onClose)
                    Button("下载更新（\(Self.formatMB(info.artifact.sizeBytes))）") {
                        updater.startDownload()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Paper.vermilion)
                case .downloading:
                    Spacer()
                    Button("取消下载") { updater.cancelDownload() }
                case .verifying, .installing:
                    Spacer()
                    Button("请稍候…") {}.disabled(true)
                case .readyToInstall:
                    Label("校验通过", systemImage: "checkmark.shield.fill")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.green)
                    Button {
                        Task { await updater.checkForUpdates(userInitiated: true) }
                    } label: {
                        Label("重新检查", systemImage: "arrow.clockwise")
                    }
                    .help("检查是否有比当前已下载版本更新的发布")
                    Spacer()
                    Button("稍后", action: onClose)
                    Button("立即更新并重启") {
                        updater.installAndRelaunch()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Paper.vermilion)
                case .error(_, let info) where info != nil:
                    Spacer()
                    Button("关闭", action: onClose)
                    Button("重试下载") {
                        Task {
                            await updater.retryDownloadWithFreshManifest()
                        }
                    }
                        .buttonStyle(.borderedProminent)
                        .tint(Paper.vermilion)
                default:
                    Spacer()
                    Button("重新检查") {
                        Task { await updater.checkForUpdates(userInitiated: true) }
                    }
                    Button("关闭", action: onClose)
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
                    Text("已更新至 PolaClip v\(pending.toVersion) (Build \(pending.toBuild))")
                        .font(.system(size: 15.5, weight: .bold))
                    Text("自 v\(pending.fromVersion) (Build \(pending.fromBuild)) 升级 · 本次更新记录")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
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
                Button("知道了", action: onClose)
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
                    Text("正在加载更新预览图…")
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
            ScrollView {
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
                section("新功能", count: features.count, items: features)
            }
            if !improvements.isEmpty {
                section("改进", count: improvements.count, items: improvements)
            }
            if !fixes.isEmpty {
                section("修复", count: fixes.count, items: fixes)
            }
            if visualHighlights.isEmpty && features.isEmpty && improvements.isEmpty && fixes.isEmpty {
                Text("包含体验优化与稳定性改进。")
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
                Text("本次更新亮点")
                    .font(.system(size: 13, weight: .bold))
                Text("\(visualHighlights.count)")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("点击图片可放大")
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
                    .help("点击查看大图")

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
