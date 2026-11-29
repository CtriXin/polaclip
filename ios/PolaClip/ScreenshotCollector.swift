import Foundation
import Photos
import ImageIO
import UIKit

/// Main-app-only opt-in collector for recent screenshots.
/// Never compiled into `PolaClipKeyboard` or `PolaClipShare`.
@MainActor
enum ScreenshotCollector {
    static let enabledKey = "autoCollectScreenshots"
    private static let seenIDsKey = "collectedScreenshotAssetIDs"
    private static let maxSeenCount = 60
    private static let foregroundWindowSeconds: TimeInterval = 120

    static var isEnabled: Bool {
        get { PolaClipSharedStore.defaults.bool(forKey: enabledKey) }
        set { PolaClipSharedStore.defaults.set(newValue, forKey: enabledKey) }
    }

    /// Requests read-only Photos access when the user explicitly opts in or triggers the shortcut.
    static func requestAuthorizationIfNeeded() async -> Bool {
        let current = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if current == .authorized || current == .limited { return true }
        guard current == .notDetermined else { return false }
        let granted = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        return granted == .authorized || granted == .limited
    }

    static var hasPhotoPermission: Bool {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        return status == .authorized || status == .limited
    }

    /// Called when the app enters foreground. Only runs when opt-in toggle is ON, paired, and outbound sync is enabled.
    static func collectRecentScreenshotIfNeeded(sync: PolaClipSyncClient) async -> String? {
        guard isEnabled, sync.isPaired, sync.outboundSyncEnabled, hasPhotoPermission else { return nil }
        let maxBytes = sync.relayLimits?.maxImage ?? V3.maxRawBytes
        guard let fetched = await fetchLatestScreenshotData(maxAgeSeconds: foregroundWindowSeconds, skipSeen: true, maxBytes: maxBytes) else {
            return nil
        }
        do {
            try await sync.send(text: "", kind: "image", data: fetched.data)
            markSeen(fetched.id)
            return "已自动发送最新截图"
        } catch {
            return nil
        }
    }

    /// Fetches the newest screenshot created within `maxAgeSeconds`.
    static func fetchLatestScreenshotData(maxAgeSeconds: TimeInterval = 300,
                                          skipSeen: Bool = false,
                                          maxBytes: Int = V3.maxRawBytes) async -> (id: String, data: Data)? {
        guard hasPhotoPermission else { return nil }
        guard let asset = latestScreenshotAsset(maxAgeSeconds: maxAgeSeconds) else { return nil }
        if skipSeen, seenIDs().contains(asset.localIdentifier) { return nil }
        guard let raw = await loadImageData(for: asset) else { return nil }
        guard let prepared = preparePayload(raw, maxBytes: maxBytes) else { return nil }
        return (asset.localIdentifier, prepared)
    }

    private static func latestScreenshotAsset(maxAgeSeconds: TimeInterval) -> PHAsset? {
        let collections = PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: .smartAlbumScreenshots, options: nil)
        guard let album = collections.firstObject else { return nil }
        let opts = PHFetchOptions()
        opts.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        opts.fetchLimit = 1
        opts.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)
        let assets = PHAsset.fetchAssets(in: album, options: opts)
        guard let asset = assets.firstObject, let created = asset.creationDate else { return nil }
        let age = Date().timeIntervalSince(created)
        guard age >= -5, age <= maxAgeSeconds else { return nil }
        return asset
    }

    private static func loadImageData(for asset: PHAsset) async -> Data? {
        await withCheckedContinuation { cont in
            let opts = PHImageRequestOptions()
            opts.version = .current
            opts.deliveryMode = .highQualityFormat
            opts.isNetworkAccessAllowed = true
            PHImageManager.default().requestImageDataAndOrientation(for: asset, options: opts) { data, _, _, _ in
                cont.resume(returning: data)
            }
        }
    }

    /// Normalizes HEIC/huge screenshots into PNG or JPEG within the relay size limit.
    static func preparePayload(_ raw: Data, maxBytes: Int) -> Data? {
        guard maxBytes > 0, let source = CGImageSourceCreateWithData(raw as CFData, nil),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 2560,
                kCGImageSourceShouldCacheImmediately: true,
              ] as CFDictionary) else { return nil }
        var image = UIImage(cgImage: thumbnail)
        if let png = image.pngData(), png.count <= maxBytes { return png }
        for _ in 0..<8 {
            for quality in [0.88, 0.72, 0.55, 0.38] as [CGFloat] {
                if let jpg = image.jpegData(compressionQuality: quality), jpg.count <= maxBytes { return jpg }
            }
            guard max(image.size.width, image.size.height) > 64 else { break }
            let size = CGSize(width: max(1, floor(image.size.width * 0.72)), height: max(1, floor(image.size.height * 0.72)))
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
                image.draw(in: CGRect(origin: .zero, size: size))
            }
        }
        return nil
    }

    private static func seenIDs() -> [String] {
        PolaClipSharedStore.defaults.stringArray(forKey: seenIDsKey) ?? []
    }

    static func markSeen(_ id: String) {
        var list = seenIDs().filter { $0 != id }
        list.insert(id, at: 0)
        if list.count > maxSeenCount { list = Array(list.prefix(maxSeenCount)) }
        PolaClipSharedStore.defaults.set(list, forKey: seenIDsKey)
    }
}
