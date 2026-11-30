import CoreGraphics
import Foundation
import ImageIO
import Vision

enum ImageOCR {
    struct LineBlock: Equatable, Identifiable {
        let id: Int
        let text: String
        /// Normalized Vision coordinates with origin at the bottom left.
        let box: CGRect
    }

    static let upscaleThresholdPixels = 1600

    static func configureTextRequest(_ request: VNRecognizeTextRequest) {
        request.revision = VNRecognizeTextRequestRevision3
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = false
        request.recognitionLanguages = ["zh-Hans", "en-US", "zh-Hant"]
        request.minimumTextHeight = 0.0
    }

    static func prepareImageForOCR(_ cgImage: CGImage) -> CGImage {
        let w = cgImage.width
        let h = cgImage.height
        guard w > 0, h > 0, max(w, h) < upscaleThresholdPixels else {
            return cgImage
        }
        let targetW = w * 2
        let targetH = h * 2
        let colorSpace = cgImage.colorSpace ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: targetW,
            height: targetH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return cgImage
        }
        ctx.interpolationQuality = .high
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))
        return ctx.makeImage() ?? cgImage
    }

    static func recognize(data: Data) async throws -> [LineBlock] {
        try await Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            configureTextRequest(request)
            let handler = makeImageHandler(data: data)
            try handler.perform([request])
            return (request.results ?? []).enumerated().compactMap { index, observation in
                guard let text = observation.topCandidates(1).first?.string, !text.isEmpty else { return nil }
                return LineBlock(id: index, text: text, box: observation.boundingBox)
            }
        }.value
    }

    private static func makeImageHandler(data: Data) -> VNImageRequestHandler {
        let opts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        if let src = CGImageSourceCreateWithData(data as CFData, opts as CFDictionary),
           let cgImage = CGImageSourceCreateImageAtIndex(src, 0, opts as CFDictionary) {
            let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
            let rawOrient = (props?[kCGImagePropertyOrientation] as? UInt32) ?? 1
            let orientation = CGImagePropertyOrientation(rawValue: rawOrient) ?? .up
            let prepared = prepareImageForOCR(cgImage)
            return VNImageRequestHandler(cgImage: prepared, orientation: orientation, options: [:])
        }
        return VNImageRequestHandler(data: data, options: [:])
    }

    static func fittedRect(image: CGSize, container: CGSize) -> CGRect {
        guard image.width > 0, image.height > 0 else { return .zero }
        let scale = min(container.width / image.width, container.height / image.height)
        let size = CGSize(width: image.width * scale, height: image.height * scale)
        return CGRect(x: (container.width - size.width) / 2, y: (container.height - size.height) / 2,
                      width: size.width, height: size.height)
    }

    static func displayRect(_ box: CGRect, in fitted: CGRect) -> CGRect {
        CGRect(x: fitted.minX + box.minX * fitted.width, y: fitted.minY + (1 - box.maxY) * fitted.height,
               width: box.width * fitted.width, height: box.height * fitted.height)
    }
}
