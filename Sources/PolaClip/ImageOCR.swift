import Foundation
import ImageIO
import Vision

/// On-device offline OCR powered by Apple's built-in Vision framework.
/// Supports Simplified/Traditional Chinese and English with zero external
/// model files or network requests.
enum ImageOCR {
    enum OCRError: LocalizedError {
        case unreadableImage

        var errorDescription: String? {
            switch self {
            case .unreadableImage: return L10n.tr("无法读取图片文件")
            }
        }
    }

    struct LineBlock: Equatable {
        let text: String
        /// Vision normalized bounding box (origin at bottom-left, 0...1).
        let box: CGRect
    }

    /// Geometrically grouped OCR line preserving visual row order, paragraph gaps, and indentation
    /// for side-by-side Big-Bang text explosion and structured copying.
    struct StructuredLine: Equatable, Identifiable {
        let id: Int
        let text: String
        /// Original indices into the `blocks` array that compose this visual row.
        let blockIndices: [Int]
        /// Union Vision bounding box (bottom-left normalized 0...1).
        let box: CGRect
        /// True when a noticeable vertical gap separates this line from the previous line.
        let paragraphBreakBefore: Bool
        /// Visual indentation level (0...2) relative to the column's left baseline.
        let indentLevel: Int
    }

    /// Clusters Vision `LineBlock`s into reading-order visual rows (merging same-row fragments),
    /// inferring paragraph breaks from vertical gaps and indentation from left-margin offsets.
    static func layoutLines(from blocks: [LineBlock], selectedIndices: Set<Int>? = nil) -> [StructuredLine] {
        let indexed: [(index: Int, block: LineBlock)] = blocks.enumerated().compactMap { idx, blk in
            if let sel = selectedIndices, !sel.isEmpty, !sel.contains(idx) { return nil }
            let trimmed = blk.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            return (idx, LineBlock(text: trimmed, box: blk.box))
        }
        guard !indexed.isEmpty else { return [] }

        // Sort top-to-bottom (higher Vision maxY first), then left-to-right.
        let sorted = indexed.sorted { a, b in
            if abs(a.block.box.midY - b.block.box.midY) > min(a.block.box.height, b.block.box.height) * 0.45 {
                return a.block.box.midY > b.block.box.midY
            }
            return a.block.box.minX < b.block.box.minX
        }

        // Cluster fragments whose vertical spans overlap on the same visual row.
        var rowClusters: [[(index: Int, block: LineBlock)]] = []
        for entry in sorted {
            if var lastCluster = rowClusters.last {
                let rowBox = lastCluster.reduce(lastCluster[0].block.box) { $0.union($1.block.box) }
                let overlap = min(rowBox.maxY, entry.block.box.maxY) - max(rowBox.minY, entry.block.box.minY)
                let minH = max(0.001, min(rowBox.height, entry.block.box.height))
                if overlap >= minH * 0.45 {
                    lastCluster.append(entry)
                    rowClusters[rowClusters.count - 1] = lastCluster
                    continue
                }
            }
            rowClusters.append([entry])
        }

        // Normalize each row left-to-right and compute its union box.
        struct RawRow {
            let text: String
            let blockIndices: [Int]
            let box: CGRect
        }
        let rows: [RawRow] = rowClusters.map { cluster in
            let ordered = cluster.sorted { $0.block.box.minX < $1.block.box.minX }
            let text = ordered.map(\.block.text).joined(separator: " ")
            let indices = ordered.map(\.index)
            let box = ordered.reduce(ordered[0].block.box) { $0.union($1.block.box) }
            return RawRow(text: text, blockIndices: indices, box: box)
        }

        let heights = rows.map { max($0.box.height, 0.004) }.sorted()
        let medianH = heights[heights.count / 2]
        let baseLeftX = rows.map(\.box.minX).min() ?? 0

        var result: [StructuredLine] = []
        result.reserveCapacity(rows.count)
        for (i, row) in rows.enumerated() {
            let gap: CGFloat = i > 0 ? max(0, rows[i - 1].box.minY - row.box.maxY) : 0
            let paragraphBreak = i > 0 && gap >= medianH * 0.80
            let indentDelta = max(0, row.box.minX - baseLeftX)
            let indentLevel: Int
            if indentDelta >= medianH * 2.4 {
                indentLevel = 2
            } else if indentDelta >= medianH * 0.85 {
                indentLevel = 1
            } else {
                indentLevel = 0
            }
            result.append(StructuredLine(
                id: i,
                text: row.text,
                blockIndices: row.blockIndices,
                box: row.box,
                paragraphBreakBefore: paragraphBreak,
                indentLevel: indentLevel
            ))
        }
        return result
    }

    /// Joins OCR blocks into clean reading-order text while preserving blank lines for paragraph breaks.
    static func formatStructuredText(from blocks: [LineBlock], selectedIndices: Set<Int>? = nil) -> String {
        let lines = layoutLines(from: blocks, selectedIndices: selectedIndices)
        guard !lines.isEmpty else { return "" }
        var out = ""
        for (i, line) in lines.enumerated() {
            if i > 0 {
                out.append(line.paragraphBreakBefore ? "\n\n" : "\n")
            }
            out.append(line.text)
        }
        return out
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

    /// Recognizes text from an image file and reconstructs lightweight Markdown
    /// (headings, paragraphs, bullet/numbered lists) offline from Vision line geometry.
    static func recognizeMarkdown(url: URL, completion: @escaping @Sendable (Result<String, Error>) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let result = recognizeMarkdownSync(url: url)
            DispatchQueue.main.async {
                completion(result)
            }
        }
    }

    static func recognizeSync(url: URL) -> Result<String, Error> {
        switch recognizeBlocksSync(url: url) {
        case .success(let blocks):
            let joined = blocks.map(\.text).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            return .success(joined)
        case .failure(let err):
            return .failure(err)
        }
    }

    static func recognizeMarkdownSync(url: URL) -> Result<String, Error> {
        switch recognizeBlocksSync(url: url) {
        case .success(let blocks):
            return .success(formatAsMarkdown(blocks))
        case .failure(let err):
            return .failure(err)
        }
    }

    static func recognizeBlocks(url: URL, completion: @escaping @Sendable (Result<[LineBlock], Error>) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let result = recognizeBlocksSync(url: url)
            DispatchQueue.main.async {
                completion(result)
            }
        }
    }

    /// Configures Apple Vision text recognition for high-recall CJK + English mixed screenshots.
    /// Disables `automaticallyDetectsLanguage` (which can misclassify mixed zh/en lines and drop rows)
    /// and sets `minimumTextHeight = 0.0` so small UI captions are never skipped.
    static func configureTextRequest(_ request: VNRecognizeTextRequest) {
        if #available(macOS 13.0, *) {
            request.revision = VNRecognizeTextRequestRevision3
            request.automaticallyDetectsLanguage = false
        }
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = ["zh-Hans", "en-US", "zh-Hant"]
        request.minimumTextHeight = 0.0
    }

    static func recognizeBlocksSync(url: URL) -> Result<[LineBlock], Error> {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return .failure(OCRError.unreadableImage)
        }
        let request = VNRecognizeTextRequest()
        configureTextRequest(request)
        let handler = makeImageHandler(url: url)
        do {
            try handler.perform([request])
            let blocks: [LineBlock] = (request.results ?? []).compactMap { obs in
                guard let text = obs.topCandidates(1).first?.string.trimmingCharacters(in: .whitespacesAndNewlines),
                      !text.isEmpty else { return nil }
                return LineBlock(text: text, box: obs.boundingBox)
            }
            return .success(blocks)
        } catch {
            return .failure(error)
        }
    }

    /// Minimum longest edge (px) before running a 2x high-quality in-memory upscale for Vision OCR.
    /// Small 1x screenshots benefit substantially in CJK/Latin recall while normalized 0...1 boxes stay identical.
    static let upscaleThresholdPixels = 1600

    /// Upsacles small images (< 1600px on the longest edge) by 2x using CoreGraphics `.high` interpolation.
    /// Returns the original `CGImage` unchanged when already large enough.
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

    /// Loads the image at full native pixel resolution (no downsampling) while respecting EXIF orientation,
    /// applying an in-memory 2x `.high` upscale for small (<1600px) screenshots.
    private static func makeImageHandler(url: URL) -> VNImageRequestHandler {
        let opts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        if let src = CGImageSourceCreateWithURL(url as CFURL, opts as CFDictionary),
           let cgImage = CGImageSourceCreateImageAtIndex(src, 0, opts as CFDictionary) {
            let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
            let rawOrient = (props?[kCGImagePropertyOrientation] as? UInt32) ?? 1
            let orientation = CGImagePropertyOrientation(rawValue: rawOrient) ?? .up
            let prepared = prepareImageForOCR(cgImage)
            return VNImageRequestHandler(cgImage: prepared, orientation: orientation, options: [:])
        }
        return VNImageRequestHandler(url: url, options: [:])
    }

    /// Returns the actual image rectangle produced by SwiftUI's `.scaledToFit`
    /// inside a top-left-origin container.
    static func aspectFitImageRect(imageSize: CGSize, in container: CGRect) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0,
              container.width > 0, container.height > 0 else { return .zero }
        let scale = min(container.width / imageSize.width, container.height / imageSize.height)
        let size = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
        return CGRect(x: container.midX - size.width / 2,
                      y: container.midY - size.height / 2,
                      width: size.width, height: size.height)
    }

    /// Converts Vision's normalized bottom-left rectangle into a top-left
    /// rectangle in the actual `.scaledToFit` image rectangle.
    static func topLeftRect(for visionBox: CGRect, imageRect: CGRect) -> CGRect {
        guard imageRect != .zero else { return .zero }
        return CGRect(x: imageRect.minX + visionBox.minX * imageRect.width,
                      y: imageRect.minY + (1 - visionBox.maxY) * imageRect.height,
                      width: visionBox.width * imageRect.width,
                      height: visionBox.height * imageRect.height)
    }

    /// Pure offline geometric layout-to-Markdown formatter (no LLM required):
    /// - Reconstructs headings from taller standalone lines
    /// - Normalizes bullet markers (`•`, `●`, `·`, `▪`, `◦`) into Markdown `- ` items
    /// - Joins soft-wrapped lines inside the same paragraph and separates paragraphs with blank lines
    static func formatAsMarkdown(_ rawBlocks: [LineBlock]) -> String {
        let blocks = rawBlocks
            .filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .sorted { a, b in
                if abs(a.box.maxY - b.box.maxY) > 0.008 { return a.box.maxY > b.box.maxY }
                return a.box.minX < b.box.minX
            }
        guard !blocks.isEmpty else { return "" }

        let heights = blocks.map { max($0.box.height, 0.001) }.sorted()
        let medianH = heights[heights.count / 2]
        let maxRight = blocks.map(\.box.maxX).max() ?? 1.0
        let minLeft = blocks.map(\.box.minX).min() ?? 0.0
        let colWidth = max(maxRight - minLeft, 0.1)

        var output: [String] = []
        var currentPara = ""
        var prev: LineBlock?

        func flushPara() {
            let trimmed = currentPara.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { output.append(trimmed) }
            currentPara = ""
        }

        for blk in blocks {
            let text = blk.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let isBullet = normalizeBullet(text)
            let isNumbered = isNumberedList(text)
            let isHeading = isBullet == nil && !isNumbered
                && blk.box.height >= medianH * 1.32
                && text.count <= 42

            let gap: CGFloat = prev.map { max(0, $0.box.minY - blk.box.maxY) } ?? 0
            let paragraphBreak = prev != nil && gap >= medianH * 0.95

            if isHeading {
                flushPara()
                output.append("## " + text)
                prev = blk
                continue
            }

            if let bulletBody = isBullet {
                flushPara()
                currentPara = "- " + bulletBody
                prev = blk
                continue
            }

            if isNumbered {
                flushPara()
                currentPara = text
                prev = blk
                continue
            }

            if currentPara.isEmpty {
                currentPara = text
            } else if paragraphBreak {
                flushPara()
                currentPara = text
            } else if let p = prev {
                // Join soft-wrapped lines when previous line filled most of the column width
                let prevFilled = (p.box.maxX - minLeft) >= colWidth * 0.72
                let sameIndent = abs(blk.box.minX - p.box.minX) <= colWidth * 0.12
                if prevFilled && sameIndent {
                    currentPara = joinWrapped(currentPara, text)
                } else {
                    flushPara()
                    currentPara = text
                }
            }
            prev = blk
        }
        flushPara()
        return output.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func normalizeBullet(_ s: String) -> String? {
        let prefixes = ["• ", "● ", "▪ ", "◦ ", "· ", "- ", "* ", "•", "●", "▪", "◦", "·"]
        for p in prefixes {
            if s.hasPrefix(p) {
                let rest = String(s.dropFirst(p.count)).trimmingCharacters(in: .whitespaces)
                if !rest.isEmpty { return rest }
            }
        }
        return nil
    }

    private static func isNumberedList(_ s: String) -> Bool {
        var idx = s.startIndex
        var digits = 0
        while idx < s.endIndex, s[idx].isNumber {
            digits += 1
            idx = s.index(after: idx)
        }
        guard digits > 0, digits <= 3, idx < s.endIndex else { return false }
        let sep = s[idx]
        return sep == "." || sep == "、" || sep == ")"
    }

    private static func joinWrapped(_ a: String, _ b: String) -> String {
        guard let last = a.unicodeScalars.last, let first = b.unicodeScalars.first else { return a + b }
        if last == "-" && first.properties.isAlphabetic {
            return String(a.dropLast()) + b
        }
        let needsSpace = isAsciiWord(last) && isAsciiWord(first)
        return needsSpace ? (a + " " + b) : (a + b)
    }

    private static func isAsciiWord(_ sc: UnicodeScalar) -> Bool {
        (sc.value >= 0x30 && sc.value <= 0x39)
            || (sc.value >= 0x41 && sc.value <= 0x5A)
            || (sc.value >= 0x61 && sc.value <= 0x7A)
    }
}
