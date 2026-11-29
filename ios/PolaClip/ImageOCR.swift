import Foundation
import Vision

enum ImageOCR {
    struct LineBlock: Equatable, Identifiable {
        let id: Int
        let text: String
        /// Normalized Vision coordinates with origin at the bottom left.
        let box: CGRect
    }

    static func recognize(data: Data) async throws -> [LineBlock] {
        try await Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
            request.automaticallyDetectsLanguage = true
            try VNImageRequestHandler(data: data, options: [:]).perform([request])
            return (request.results ?? []).enumerated().compactMap { index, observation in
                guard let text = observation.topCandidates(1).first?.string, !text.isEmpty else { return nil }
                return LineBlock(id: index, text: text, box: observation.boundingBox)
            }
        }.value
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
