import CoreGraphics
import CryptoKit
import Foundation
import ImageIO

struct ImageIdentity: Sendable {
    let hash: String
    let size: CGSize

    /// Bound decoded memory while preserving exact equality for supported sizes.
    /// GIF, multi-frame images and oversized images retain byte identity.
    static func prepare(_ data: Data) -> Self {
        precondition(!Thread.isMainThread)
        let size = ClipboardWatcher.imageDimensions(data: data)
        let hash = pixelHash(data, size: size) ?? ClipboardWatcher.sha256ImageHash(data)
        return Self(hash: hash, size: size)
    }

    private static func pixelHash(_ data: Data, size: CGSize) -> String? {
        guard size.width > 0, size.height > 0,
              size.width <= 8192, size.height <= 8192,
              size.width * size.height <= 25_000_000,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) == 1,
              CGImageSourceGetType(source) as String? != "com.compuserve.gif",
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: Int(max(size.width, size.height))
              ] as CFDictionary),
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: image.width, height: image.height,
                                      bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                      space: colorSpace,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
              let pixels = context.data else { return nil }
        context.setBlendMode(.copy)
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        var hash = SHA256()
        hash.update(data: Data("image-pixels-v1:\(image.width)x\(image.height)\u{0}".utf8))
        hash.update(bufferPointer: UnsafeRawBufferPointer(start: pixels, count: context.bytesPerRow * image.height))
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
