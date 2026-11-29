import Foundation
import NaturalLanguage

/// Granularity for Big-Bang style text explosion ("分词炸开").
enum TokenGranularity: String, CaseIterable, Identifiable {
    /// Smart bilingual word segmentation via Apple NaturalLanguage (`continent`, `大洲`, `背诵`, `单词`).
    case word
    /// Keeps ASCII words intact (`L3B`, `continent`, `Europe`) while splitting CJK characters individually (`大`, `洲`, `欧`, `洲`).
    case character

    var id: Self { self }
    var title: String {
        switch self {
        case .word: return "词"
        case .character: return "字"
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
}

/// Fast offline bilingual tokenizer + smart selected-token joiner for Apple Big-Bang text explosion.
enum TextTokenizer {
    static func explode(_ raw: String, granularity: TokenGranularity = .word) -> [ExplodedToken] {
        let normalized = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")
        var tokens: [ExplodedToken] = []
        var nextID = 0

        for (lineIdx, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            switch granularity {
            case .word:
                appendWordTokens(from: line, lineIndex: lineIdx, into: &tokens, nextID: &nextID)
            case .character:
                appendCharacterTokens(from: line, lineIndex: lineIdx, into: &tokens, nextID: &nextID)
            }
        }
        return tokens
    }

    private static func appendWordTokens(from line: String, lineIndex: Int, into out: inout [ExplodedToken], nextID: inout Int) {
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
            // NLTokenizer can split mixed ASCII identifiers (L3B); preserve a contiguous ASCII run.
            if asciiWord, !precededBySpace, let last = out.last, last.lineIndex == lineIndex, last.isASCIIWord {
                out[out.count - 1] = ExplodedToken(id: last.id, text: last.text + s, lineIndex: lineIndex,
                                                  isASCIIWord: true, precededBySpace: last.precededBySpace)
                return
            }
            out.append(ExplodedToken(
                id: nextID,
                text: s,
                lineIndex: lineIndex,
                isASCIIWord: asciiWord,
                precededBySpace: precededBySpace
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

    private static func appendCharacterTokens(from line: String, lineIndex: Int, into out: inout [ExplodedToken], nextID: inout Int) {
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
                    precededBySpace: sawSpace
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
                    precededBySpace: sawSpace
                ))
                nextID += 1
                sawSpace = false
                idx = end
            }
        }
    }

    /// Reassembles selected tokens in original order, preserving line breaks and natural spacing
    /// (spaces between ASCII words or originally spaced cross-script runs, never unwanted spaces between CJK chars).
    static func joinSelected(_ tokens: [ExplodedToken], selectedIDs: Set<Int>) -> String {
        let picked = tokens.filter { selectedIDs.contains($0.id) }
        guard !picked.isEmpty else { return "" }

        var out = ""
        var prev: ExplodedToken?
        for tok in picked {
            if let prev {
                if tok.lineIndex != prev.lineIndex {
                    out.append("\n")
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
