import Foundation

/// Supported auto-clean retention periods for temporary clipboard/image/installer caches.
enum CacheRetentionOption: Int, CaseIterable, Identifiable {
    case oneDay = 1
    case threeDays = 3
    case sevenDays = 7
    case fourteenDays = 14
    case thirtyDays = 30

    static let defaultOption: CacheRetentionOption = .sevenDays

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .oneDay: return L10n.tr("1 天")
        case .threeDays: return L10n.tr("3 天")
        case .sevenDays: return L10n.tr("7 天（默认）")
        case .fourteenDays: return L10n.tr("14 天")
        case .thirtyDays: return L10n.tr("30 天")
        }
    }

    static func normalize(_ days: Int) -> Int {
        CacheRetentionOption(rawValue: days)?.rawValue ?? defaultOption.rawValue
    }
}

/// Manages temporary cache health on macOS:
/// - Time-based expiration (1 / 3 / 7 / 14 / 30 days, default 7 days)
/// - Hard desktop LRU cap (<= 80 MB) + orphan file garbage collection
/// - STRICT WHITELIST: NEVER touches Pinboard vaults (常用 / 密钥 / 自定义分组),
///   E2EE pairing credentials, Keychain items, or UserDefaults preferences.
enum CacheHealthManager {
    /// Desktop temporary cache hard ceiling (80 MB).
    static let maxDesktopBytes: Int64 = 80 * 1024 * 1024

    struct CleanupReport: Equatable {
        let removedFiles: Int
        let freedBytes: Int64
        let remainingBytes: Int64
    }

    struct FileEntry {
        let url: URL
        let size: Int64
        let modifiedAt: Date
    }

    /// Temporary directories owned strictly by PolaClip's ephemeral cache & updater staging.
    /// Pinboard vaults (`Application Support/PolaClip`) are NEVER listed here.
    static var defaultManagedDirectories: [URL] {
        let updatesDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("polaclip-updates", isDirectory: true)
        return [AppIdentity.cacheDir, updatesDir]
    }

    /// Computes total temporary cache footprint in bytes across managed cache directories.
    static func totalCacheBytes(directories: [URL] = defaultManagedDirectories) -> Int64 {
        collectFiles(in: directories).reduce(0) { $0 + $1.size }
    }

    static func formattedSize(_ bytes: Int64) -> String {
        let mb = Double(max(0, bytes)) / (1024.0 * 1024.0)
        return String(format: "%.1f MB", mb)
    }

    /// Runs time-based expiration, orphan GC (within `primaryCacheDir`), and oldest-first LRU eviction
    /// to enforce `maxBytes`.
    @discardableResult
    static func runAutomaticCleanup(
        directories: [URL] = defaultManagedDirectories,
        primaryCacheDir: URL? = AppIdentity.cacheDir,
        activeReferencedPaths: Set<String>? = nil,
        retentionDays: Int,
        maxBytes: Int64 = maxDesktopBytes,
        now: Date = Date()
    ) -> CleanupReport {
        let fm = FileManager.default
        let clampedDays = CacheRetentionOption.normalize(retentionDays)
        let cutoff = now.addingTimeInterval(-Double(clampedDays) * 86_400.0)
        let normalizedPrimary = primaryCacheDir?.standardizedFileURL.path
        let normalizedActive: Set<String>? = activeReferencedPaths.map { Set($0.map { URL(fileURLWithPath: $0).standardizedFileURL.path }) }

        var files = collectFiles(in: directories)
        var removedFiles = 0
        var freedBytes: Int64 = 0
        var kept: [FileEntry] = []

        // Pass 1: Delete expired files + orphaned temporary cache files.
        for entry in files {
            let stdPath = entry.url.standardizedFileURL.path
            let isExpired = entry.modifiedAt < cutoff
            let isOrphan: Bool
            if let primary = normalizedPrimary, let active = normalizedActive, stdPath.hasPrefix(primary + "/") {
                // Keep files modified within last 60s in case a capture is still being registered.
                let fresh = now.timeIntervalSince(entry.modifiedAt) < 60
                isOrphan = !fresh && !active.contains(stdPath)
            } else {
                isOrphan = false
            }

            if isExpired || isOrphan {
                if (try? fm.removeItem(at: entry.url)) != nil {
                    removedFiles += 1
                    freedBytes += entry.size
                    continue
                }
            }
            kept.append(entry)
        }

        // Pass 2: Hard LRU byte cap (oldest modified first).
        var total = kept.reduce(Int64(0)) { $0 + $1.size }
        if total > maxBytes {
            kept.sort { $0.modifiedAt < $1.modifiedAt }
            var survivors: [FileEntry] = []
            for entry in kept {
                if total > maxBytes {
                    if (try? fm.removeItem(at: entry.url)) != nil {
                        removedFiles += 1
                        freedBytes += entry.size
                        total -= entry.size
                        continue
                    }
                }
                survivors.append(entry)
            }
            kept = survivors
        }

        return CleanupReport(
            removedFiles: removedFiles,
            freedBytes: freedBytes,
            remainingBytes: max(0, total)
        )
    }

    /// Immediately clears all ephemeral temporary cache files (images + stale updater DMGs).
    /// NEVER touches Pinboard vaults, pairing keys, or settings.
    @discardableResult
    static func clearAllTemporaryCaches(directories: [URL] = defaultManagedDirectories) -> CleanupReport {
        let fm = FileManager.default
        let files = collectFiles(in: directories)
        var removed = 0
        var freed: Int64 = 0
        for entry in files {
            if (try? fm.removeItem(at: entry.url)) != nil {
                removed += 1
                freed += entry.size
            }
        }
        let remaining = totalCacheBytes(directories: directories)
        return CleanupReport(removedFiles: removed, freedBytes: freed, remainingBytes: remaining)
    }

    private static func collectFiles(in directories: [URL]) -> [FileEntry] {
        let fm = FileManager.default
        var results: [FileEntry] = []
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        for dir in directories {
            guard fm.fileExists(atPath: dir.path),
                  let enumerator = fm.enumerator(at: dir, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]) else {
                continue
            }
            for case let fileURL as URL in enumerator {
                guard let rv = try? fileURL.resourceValues(forKeys: keys),
                      rv.isRegularFile == true else { continue }
                let size = Int64(rv.fileSize ?? 0)
                let mtime = rv.contentModificationDate ?? .distantPast
                results.append(FileEntry(url: fileURL, size: size, modifiedAt: mtime))
            }
        }
        return results
    }
}
