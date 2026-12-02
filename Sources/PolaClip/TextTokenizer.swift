import Foundation
import NaturalLanguage

/// Granularity for Big-Bang style text explosion ("分词炸开").
enum TokenGranularity: String, CaseIterable, Identifiable {
    /// Smart bilingual word segmentation via macOS NaturalLanguage (`continent`, `大洲`, `背诵`, `单词`).
    case word
    /// Keeps ASCII words intact (`L3B`, `continent`, `Europe`) while splitting CJK characters individually (`大`, `洲`, `欧`, `洲`).
    case character

    var id: Self { self }
    var title: String {
        switch self {
        case .word: return L10n.tr("词")
        case .character: return L10n.tr("字")
        }
    }
}

/// One selectable chip in the Big-Bang exploded text canvas.
struct ExplodedToken: Identifiable, Equatable {
    let id: Int
    let text: String
    let lineIndex: Int
    let isASCIIWord: Bool
    /// True when the original source had whitespace directly before this token on the same line.
    let precededBySpace: Bool
    /// Paragraph group index (increments across blank lines or OCR vertical paragraph gaps).
    let paragraphIndex: Int
    /// Visual indentation level (0...2) preserved from source leading whitespace or OCR left-margin geometry.
    let indentLevel: Int

    init(
        id: Int,
        text: String,
        lineIndex: Int,
        isASCIIWord: Bool,
        precededBySpace: Bool,
        paragraphIndex: Int = 0,
        indentLevel: Int = 0
    ) {
        self.id = id
        self.text = text
        self.lineIndex = lineIndex
        self.isASCIIWord = isASCIIWord
        self.precededBySpace = precededBySpace
        self.paragraphIndex = paragraphIndex
        self.indentLevel = indentLevel
    }
}

/// Fast offline bilingual tokenizer + smart selected-token joiner for macOS Big-Bang text explosion.
enum TextTokenizer {
    static func explode(_ raw: String, granularity: TokenGranularity = .word) -> [ExplodedToken] {
        let normalized = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")
        var tokens: [ExplodedToken] = []
        var nextID = 0
        var paragraphIndex = 0
        var sawBlankAfterContent = false

        for (lineIdx, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                if !tokens.isEmpty { sawBlankAfterContent = true }
                continue
            }
            if sawBlankAfterContent {
                paragraphIndex += 1
                sawBlankAfterContent = false
            }
            let indent = leadingIndentLevel(for: line)
            switch granularity {
            case .word:
                appendWordTokens(from: line, lineIndex: lineIdx, paragraphIndex: paragraphIndex, indentLevel: indent, into: &tokens, nextID: &nextID)
            case .character:
                appendCharacterTokens(from: line, lineIndex: lineIdx, paragraphIndex: paragraphIndex, indentLevel: indent, into: &tokens, nextID: &nextID)
            }
        }
        return tokens
    }

    /// Explodes geometrically grouped OCR lines directly so paragraph gaps and indentation match the source image.
    static func explode(structuredLines: [ImageOCR.StructuredLine], granularity: TokenGranularity = .word) -> [ExplodedToken] {
        var tokens: [ExplodedToken] = []
        var nextID = 0
        var paragraphIndex = 0

        for line in structuredLines {
            let trimmed = line.text.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            if line.paragraphBreakBefore && !tokens.isEmpty {
                paragraphIndex += 1
            }
            switch granularity {
            case .word:
                appendWordTokens(from: trimmed, lineIndex: line.id, paragraphIndex: paragraphIndex, indentLevel: line.indentLevel, into: &tokens, nextID: &nextID)
            case .character:
                appendCharacterTokens(from: trimmed, lineIndex: line.id, paragraphIndex: paragraphIndex, indentLevel: line.indentLevel, into: &tokens, nextID: &nextID)
            }
        }
        return tokens
    }

    private static func leadingIndentLevel(for line: String) -> Int {
        var cols = 0
        for ch in line {
            if ch == " " { cols += 1 }
            else if ch == "\t" { cols += 4 }
            else { break }
        }
        if cols >= 4 { return 2 }
        if cols >= 2 { return 1 }
        return 0
    }

    private static func appendWordTokens(from line: String, lineIndex: Int, paragraphIndex: Int, indentLevel: Int, into out: inout [ExplodedToken], nextID: inout Int) {
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = line

        var wordRanges: [Range<String.Index>] = []
        tokenizer.enumerateTokens(in: line.startIndex..<line.endIndex) { range, _ in
            wordRanges.append(range)
            return true
        }

        // Walk the line capturing both NLTokenizer words and any standalone non-whitespace punctuation between them.
        var cursor = line.startIndex
        var sawSpaceSinceLastToken = false

        func emitPiece(_ slice: Substring, precededBySpace: Bool) {
            let s = String(slice)
            guard !s.isEmpty else { return }
            let asciiWord = isASCIIAlnumToken(s)
            out.append(ExplodedToken(
                id: nextID,
                text: s,
                lineIndex: lineIndex,
                isASCIIWord: asciiWord,
                precededBySpace: precededBySpace,
                paragraphIndex: paragraphIndex,
                indentLevel: indentLevel
            ))
            nextID += 1
        }

        func emitGap(_ gap: Substring) {
            var idx = gap.startIndex
            while idx < gap.endIndex {
                let ch = gap[idx]
                if ch.isWhitespace {
                    sawSpaceSinceLastToken = true
                    idx = gap.index(after: idx)
                } else {
                    let next = gap.index(after: idx)
                    emitPiece(gap[idx..<next], precededBySpace: sawSpaceSinceLastToken)
                    sawSpaceSinceLastToken = false
                    idx = next
                }
            }
        }

        for r in wordRanges {
            if cursor < r.lowerBound {
                emitGap(line[cursor..<r.lowerBound])
            }
            emitPiece(line[r], precededBySpace: sawSpaceSinceLastToken)
            sawSpaceSinceLastToken = false
            cursor = r.upperBound
        }
        if cursor < line.endIndex {
            emitGap(line[cursor..<line.endIndex])
        }
    }

    private static func appendCharacterTokens(from line: String, lineIndex: Int, paragraphIndex: Int, indentLevel: Int, into out: inout [ExplodedToken], nextID: inout Int) {
        var idx = line.startIndex
        var sawSpace = false

        while idx < line.endIndex {
            let ch = line[idx]
            if ch.isWhitespace {
                sawSpace = true
                idx = line.index(after: idx)
                continue
            }
            if isASCIIWordChar(ch) {
                var end = line.index(after: idx)
                while end < line.endIndex && isASCIIWordChar(line[end]) {
                    end = line.index(after: end)
                }
                let word = String(line[idx..<end])
                out.append(ExplodedToken(
                    id: nextID,
                    text: word,
                    lineIndex: lineIndex,
                    isASCIIWord: true,
                    precededBySpace: sawSpace,
                    paragraphIndex: paragraphIndex,
                    indentLevel: indentLevel
                ))
                nextID += 1
                sawSpace = false
                idx = end
            } else {
                let end = line.index(after: idx)
                let piece = String(line[idx..<end])
                out.append(ExplodedToken(
                    id: nextID,
                    text: piece,
                    lineIndex: lineIndex,
                    isASCIIWord: false,
                    precededBySpace: sawSpace,
                    paragraphIndex: paragraphIndex,
                    indentLevel: indentLevel
                ))
                nextID += 1
                sawSpace = false
                idx = end
            }
        }
    }

    /// Reassembles selected tokens in original order, preserving line breaks, paragraph gaps, and natural spacing
    /// (spaces between ASCII words or originally spaced cross-script runs, never unwanted spaces between CJK chars).
    static func joinSelected(_ tokens: [ExplodedToken], selectedIDs: Set<Int>) -> String {
        let picked = tokens.filter { selectedIDs.contains($0.id) }
        guard !picked.isEmpty else { return "" }

        var out = ""
        var prev: ExplodedToken?
        for tok in picked {
            if let prev {
                if tok.lineIndex != prev.lineIndex {
                    out.append(tok.paragraphIndex != prev.paragraphIndex ? "\n\n" : "\n")
                } else {
                    let adjacent = (tok.id == prev.id + 1)
                    if prev.isASCIIWord && tok.isASCIIWord {
                        out.append(" ")
                    } else if adjacent {
                        if tok.precededBySpace { out.append(" ") }
                    } else if prev.isASCIIWord || tok.isASCIIWord {
                        out.append(" ")
                    }
                }
            }
            out.append(tok.text)
            prev = tok
        }
        return out
    }

    private static func isASCIIWordChar(_ ch: Character) -> Bool {
        ch.isASCII && (ch.isLetter || ch.isNumber || ch == "_" || ch == "'" || ch == "-")
    }

    private static func isASCIIAlnumToken(_ s: String) -> Bool {
        s.contains(where: { $0.isASCII && ($0.isLetter || $0.isNumber) })
            && s.allSatisfy({ isASCIIWordChar($0) })
    }
}
