import Foundation
import Vision

/// On-device offline OCR powered by Apple's built-in Vision framework.
/// Supports Simplified/Traditional Chinese and English with zero external
/// model files or network requests.
enum ImageOCR {
    enum OCRError: LocalizedError {
        case unreadableImage

        var errorDescription: String? {
            switch self {
            case .unreadableImage: return "无法读取图片文件"
            }
        }
    }

    /// Recognizes text from an image file on a background queue and invokes
    /// `completion` on the main queue with the joined text (empty if none).
    static func recognize(url: URL, completion: @escaping @Sendable (Result<String, Error>) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let result = recognizeSync(url: url)
            DispatchQueue.main.async {
                completion(result)
            }
        }
    }

    static func recognizeSync(url: URL) -> Result<String, Error> {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return .failure(OCRError.unreadableImage)
        }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
        if #available(macOS 13.0, *) {
            request.automaticallyDetectsLanguage = true
        }
        let handler = VNImageRequestHandler(url: url, options: [:])
        do {
            try handler.perform([request])
            let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            let joined = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            return .success(joined)
        } catch {
            return .failure(error)
        }
    }
}
