import Foundation
import ImageIO

enum SharePayloadValidation {
    enum Rejection: LocalizedError {
        case nonWebURL, invalidImage, imageTooLarge

        var errorDescription: String? {
            switch self {
            case .nonWebURL: return "仅支持分享 HTTP 或 HTTPS 网页链接。"
            case .invalidImage: return "无法读取这张图片。"
            case .imageTooLarge: return "图片超过体积或像素上限，未发送。"
            }
        }
    }

    static func webURL(_ url: URL) throws -> URL {
        guard let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host, !host.isEmpty else { throw Rejection.nonWebURL }
        return url
    }

    static func imageSource(file url: URL) throws -> CGImageSource {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attrs[.type] as? FileAttributeType == .typeRegular,
              let length = attrs[.size] as? Int, length > 0 else { throw Rejection.invalidImage }
        guard length <= V3.maxRawBytes else { throw Rejection.imageTooLarge }
        let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions)
        _ = try validated(source)
        // Use a bounded read, and validate the actual bytes before any bitmap decode.
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        return try imageSource(data: file.read(upToCount: V3.maxRawBytes + 1) ?? Data())
    }

    static func imageSource(data: Data) throws -> CGImageSource {
        guard !data.isEmpty else { throw Rejection.invalidImage }
        guard data.count <= V3.maxRawBytes else { throw Rejection.imageTooLarge }
        return try validated(CGImageSourceCreateWithData(data as CFData, sourceOptions))
    }

    private static var sourceOptions: CFDictionary { [kCGImageSourceShouldCache: false] as CFDictionary }

    private static func validated(_ source: CGImageSource?) throws -> CGImageSource {
        guard let source, let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, sourceOptions) as? [CFString: Any],
              let w = properties[kCGImagePropertyPixelWidth] as? Int,
              let h = properties[kCGImagePropertyPixelHeight] as? Int, w > 0, h > 0 else { throw Rejection.invalidImage }
        guard w <= 8_192, h <= 8_192, w * h <= 40_000_000 else { throw Rejection.imageTooLarge }
        return source
    }
}
