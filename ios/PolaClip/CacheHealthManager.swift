import Foundation

enum CacheRetentionOption: Int, CaseIterable, Identifiable {
    case one = 1
    case three = 3
    case seven = 7
    case fourteen = 14
    case thirty = 30

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .one: return "1 天"
        case .three: return "3 天"
        case .seven: return "7 天（默认）"
        case .fourteen: return "14 天"
        case .thirty: return "30 天"
        }
    }
}

/// Foundation-only temporary-cache policy. It only operates on directories supplied by its caller.
final class CacheHealthManager {
    static let retentionKey = "polaclip.cache.retentionDays"
    static let defaultRetentionDays = CacheRetentionOption.seven.rawValue
    static let mobileCacheCeiling = 30 * 1024 * 1024
    static let orphanAge: TimeInterval = 60

    private static let protectedPathWords = [
        "pinboard", "pinboardvault", "pcvault", "vault", "polaclipkeychain", "keychain", "userdefaults"
    ]
    private static let metadataNames = ["index.json"]
    private static var lastAutomaticCleanupAt: Date?

    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var retentionOption: CacheRetentionOption {
        get { CacheRetentionOption(rawValue: Self.retentionDays(from: defaults)) ?? .seven }
        set { defaults.set(newValue.rawValue, forKey: Self.retentionKey) }
    }

    static func normalizedRetentionDays(_ raw: Int) -> Int {
        CacheRetentionOption(rawValue: raw)?.rawValue ?? defaultRetentionDays
    }

    static func retentionDays(from defaults: UserDefaults = .standard) -> Int {
        let raw = defaults.object(forKey: retentionKey) as? Int ?? defaultRetentionDays
        let normalized = normalizedRetentionDays(raw)
        if raw != normalized { defaults.set(normalized, forKey: retentionKey) }
        return normalized
    }

    static func defaultDirectories(fileManager: FileManager = .default) -> [URL] {
        let cacheRoot = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        var result = [cacheRoot.appendingPathComponent("PolaClipRecentImages", isDirectory: true)]
        if let group = fileManager.containerURL(forSecurityApplicationGroupIdentifier: PolaClipSharedStore.groupID) {
            result.append(group.appendingPathComponent("ShareOutbox", isDirectory: true))
        }
        result.append(fileManager.temporaryDirectory.appendingPathComponent("ShareOutbox", isDirectory: true))
        result.append(fileManager.temporaryDirectory.appendingPathComponent("PolaClipTemporary", isDirectory: true))
        return result
    }

    static func primaryCacheDirectory(fileManager: FileManager = .default) -> URL {
        defaultDirectories(fileManager: fileManager)[0]
    }

    /// Runs expiry, orphan collection and oldest-first eviction for temporary files only.
    @discardableResult
    func runAutomaticCleanup(
        directories: [URL],
        primaryCacheDir: URL,
        activeReferencedPaths: Set<String> = [],
        retentionDays: Int? = nil,
        maxBytes: Int = CacheHealthManager.mobileCacheCeiling,
        now: Date = Date()
    ) -> Int {
        let retention = Self.normalizedRetentionDays(retentionDays ?? Self.retentionDays(from: defaults))
        let roots = directories.map(Self.standardizedPath)
        let primary = Self.standardizedPath(primaryCacheDir)
        let referenced = Set(activeReferencedPaths.map(Self.standardizedPath))
        var deleted = 0

        for file in Self.regularFiles(in: roots) {
            guard !Self.isProtected(file) else { continue }
            guard !referenced.contains(Self.standardizedPath(file)) else { continue }
            guard !Self.metadataNames.contains(file.lastPathComponent.lowercased()) else { continue }
            if Self.age(of: file, now: now) > Double(retention) * 86_400 {
                if Self.remove(file) { deleted += 1 }
            }
        }

        for file in Self.regularFiles(in: roots) {
            guard Self.standardizedPath(file).hasPrefix(primary + "/"),
                  Self.isImageLike(file),
                  !referenced.contains(Self.standardizedPath(file)),
                  Self.age(of: file, now: now) > Self.orphanAge,
                  !Self.isProtected(file) else { continue }
            if Self.remove(file) { deleted += 1 }
        }

        var files = Self.regularFiles(in: roots).filter {
            !Self.metadataNames.contains($0.lastPathComponent.lowercased()) && !Self.isProtected($0)
        }
        var total = Self.byteCount(files)
        while total > max(0, maxBytes) {
            guard let victim = files
                .filter({ !referenced.contains(Self.standardizedPath($0)) })
                .min(by: { Self.date(of: $0) < Self.date(of: $1) }) else { break }
            let size = Self.fileSize(victim)
            guard Self.remove(victim) else { break }
            deleted += 1
            total -= size
            files.removeAll { Self.standardizedPath($0) == Self.standardizedPath(victim) }
        }
        return deleted
    }

    /// Clears only the explicit temporary-cache directories. Protected paths are rejected even if passed accidentally.
    @discardableResult
    func clearAllTemporaryCaches(directories: [URL]) -> Int {
        var deleted = 0
        for file in Self.regularFiles(in: directories.map(Self.standardizedPath)) where !Self.isProtected(file) {
            if Self.remove(file) { deleted += 1 }
        }
        return deleted
    }

    func totalCacheBytes(directories: [URL]) -> Int {
        Self.byteCount(Self.regularFiles(in: directories.map(Self.standardizedPath)).filter { !Self.isProtected($0) })
    }

    static func formattedSize(_ bytes: Int) -> String {
        String(format: "%.1f MB", Double(max(0, bytes)) / 1_048_576)
    }

    func runAutomaticCleanupIfNeeded(
        directories: [URL] = CacheHealthManager.defaultDirectories(),
        primaryCacheDir: URL = CacheHealthManager.primaryCacheDirectory(),
        activeReferencedPaths: Set<String> = [],
        retentionDays: Int? = nil,
        maxBytes: Int = CacheHealthManager.mobileCacheCeiling,
        now: Date = Date(),
        minimumInterval: TimeInterval = 60
    ) -> Int {
        if let last = Self.lastAutomaticCleanupAt, now.timeIntervalSince(last) < minimumInterval { return 0 }
        Self.lastAutomaticCleanupAt = now
        return runAutomaticCleanup(directories: directories, primaryCacheDir: primaryCacheDir,
                                   activeReferencedPaths: activeReferencedPaths,
                                   retentionDays: retentionDays, maxBytes: maxBytes, now: now)
    }

    private static func regularFiles(in roots: [String]) -> [URL] {
        let fm = FileManager.default
        var result: [URL] = []
        for root in roots {
            guard !isProtected(URL(fileURLWithPath: root)) else { continue }
            if let values = try? URL(fileURLWithPath: root).resourceValues(forKeys: [.isRegularFileKey]),
               values.isRegularFile == true {
                result.append(URL(fileURLWithPath: root))
                continue
            }
            guard let enumerator = fm.enumerator(at: URL(fileURLWithPath: root), includingPropertiesForKeys: [.isRegularFileKey],
                                                  options: [.skipsHiddenFiles]) else { continue }
            for case let file as URL in enumerator {
                guard !isProtected(file), (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
                result.append(file)
            }
        }
        return result
    }

    private static func standardizedPath(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.path
    }

    private static func standardizedPath(_ url: URL) -> String {
        url.standardizedFileURL.path
    }

    private static func isProtected(_ url: URL) -> Bool {
        let components = url.standardizedFileURL.pathComponents.map { $0.lowercased() }
        return components.contains { component in
            protectedPathWords.contains { word in component == word || component.contains(word) }
        }
    }

    private static func isImageLike(_ url: URL) -> Bool {
        ["img", "image", "png", "jpg", "jpeg", "heic", "tmp", "cache", "data"].contains(url.pathExtension.lowercased())
    }

    private static func fileSize(_ url: URL) -> Int {
        (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
    }

    private static func byteCount(_ files: [URL]) -> Int {
        files.reduce(0) { $0 + fileSize($1) }
    }

    private static func date(of url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
    }

    private static func age(of url: URL, now: Date) -> TimeInterval {
        max(0, now.timeIntervalSince(date(of: url)))
    }

    @discardableResult
    private static func remove(_ url: URL) -> Bool {
        do {
            try FileManager.default.removeItem(at: url)
            return true
        } catch {
            return false
        }
    }
}
