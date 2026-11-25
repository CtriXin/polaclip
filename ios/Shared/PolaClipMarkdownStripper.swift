import Foundation

/// Converts Markdown into clean plain text (1:1 port of Android `MarkdownStripper.java`).
/// Code spans and fenced code blocks keep their body verbatim; backslash escapes become literals;
/// links/images keep their visible label; URLs, `snake_case_names`, and `2 * 3 * 4` are left intact.
enum PolaClipMarkdownStripper {
    private static let openMark = "\u{0000}"
    private static let closeMark = "\u{0001}"

    private static let rePlaceholder = try! NSRegularExpression(pattern: "\u{0000}(\\d+)\u{0001}")
    private static let reFence = try! NSRegularExpression(pattern: "^\\s{0,3}(```+|~~~+)[^\\n]*$")
    private static let reInlineCode = try! NSRegularExpression(pattern: "(`+)(.+?)\\1")
    private static let reEscape = try! NSRegularExpression(pattern: "\\\\([\\\\`*_{}\\[\\]()#+\\-.!>~|<])")
    private static let reHeading = try! NSRegularExpression(pattern: "^\\s{0,3}#{1,6}\\s+(.*?)(?:\\s+#+)?\\s*$")
    private static let reHR = try! NSRegularExpression(pattern: "^\\s{0,3}([-*_])(?:\\s*\\1){2,}\\s*$")
    private static let reQuote = try! NSRegularExpression(pattern: "^(\\s{0,3}>\\s?)+")
    private static let reTask = try! NSRegularExpression(pattern: "^(\\s*)[-*+]\\s+\\[([ xX])\\]\\s+")
    private static let reTableSep = try! NSRegularExpression(pattern: "^\\s*\\|?\\s*:?-+:?\\s*(\\|\\s*:?-+:?\\s*)*\\|?\\s*$")
    private static let reImage = try! NSRegularExpression(pattern: "!\\[([^\\]]*)\\]\\(\\s*<?[^)\\s>]*>?(?:\\s+\"[^\"]*\")?\\s*\\)")
    private static let reLink = try! NSRegularExpression(pattern: "\\[([^\\]]*)\\]\\(\\s*<?([^)\\s>]*)>?(?:\\s+\"[^\"]*\")?\\s*\\)")
    private static let reAutolink = try! NSRegularExpression(pattern: "<(https?://[^>\\s]+)>")
    private static let reBoldItalic = try! NSRegularExpression(pattern: "\\*\\*\\*(?=\\S)(.+?)(?<=\\S)\\*\\*\\*")
    private static let reBoldStar = try! NSRegularExpression(pattern: "\\*\\*(?=\\S)(.+?)(?<=\\S)\\*\\*")
    private static let reBoldUnder = try! NSRegularExpression(pattern: "(?<![\\p{L}\\p{N}_])__(?=\\S)(.+?)(?<=\\S)__(?![\\p{L}\\p{N}_])")
    private static let reStrike = try! NSRegularExpression(pattern: "~~(?=\\S)(.+?)(?<=\\S)~~")
    private static let reItalicStar = try! NSRegularExpression(pattern: "(?<![\\*\\p{L}\\p{N}])\\*(?=[^\\s*])([^*\\n]+?)(?<=[^\\s*])\\*(?![\\*\\p{L}\\p{N}])")
    private static let reItalicUnder = try! NSRegularExpression(pattern: "(?<![\\p{L}\\p{N}_])_(?=[^\\s_])([^_\\n]+?)(?<=[^\\s_])_(?![\\p{L}\\p{N}_])")
    private static let reMultiNewlines = try! NSRegularExpression(pattern: "\n{3,}")

    static func containsMarkdown(_ text: String?) -> Bool {
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        return strip(normalized) != normalized
    }

    static func strip(_ input: String) -> String {
        guard !input.isEmpty else { return "" }
        let normalized = input.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var vault: [String] = []
        let lines = normalized.components(separatedBy: "\n")
        var out: [String] = []

        var inFence = false
        var fenceChar: Character = "`"

        for raw in lines {
            if let m = firstMatch(reFence, in: raw), let r = Range(m.range(at: 1), in: raw) {
                let mark = raw[r]
                if !inFence {
                    inFence = true
                    fenceChar = mark.first ?? "`"
                    continue
                } else if mark.first == fenceChar {
                    inFence = false
                    continue
                }
            }
            if inFence {
                out.append(hold(&vault, raw))
                continue
            }
            if let stripped = stripLine(raw, vault: &vault) {
                out.append(stripped)
            }
        }

        let joined = out.joined(separator: "\n")
        let restored = restore(joined, vault: vault)
        return replaceAll(reMultiNewlines, in: restored, with: "\n\n")
    }

    private static func stripLine(_ raw: String, vault: inout [String]) -> String? {
        var line = raw
        if matchesFull(reHR, line) { return nil }
        if line.contains("|") && line.contains("-") && matchesFull(reTableSep, line) { return nil }

        if let q = firstMatch(reQuote, in: line), let r = Range(q.range, in: line) {
            line.removeSubrange(r)
        }
        if let h = firstMatch(reHeading, in: line), h.range.length == (line as NSString).length,
           let r = Range(h.range(at: 1), in: line) {
            line = String(line[r])
        }
        if let t = firstMatch(reTask, in: line),
           let full = Range(t.range, in: line),
           let indent = Range(t.range(at: 1), in: line),
           let box = Range(t.range(at: 2), in: line) {
            let checked = line[box].lowercased() == "x"
            line.replaceSubrange(full, with: String(line[indent]) + (checked ? "☑ " : "☐ "))
        }

        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.count > 2 && trimmed.hasPrefix("|") && trimmed.hasSuffix("|") {
            let inner = String(trimmed.dropFirst().dropLast())
            line = inner.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "\t")
        }

        // 1) Vault inline code spans verbatim
        line = replaceEach(reInlineCode, in: line) { m, str in
            guard let r = Range(m.range(at: 2), in: str) else { return "" }
            var body = String(str[r])
            if body.count >= 2 && body.hasPrefix(" ") && body.hasSuffix(" ") && !body.trimmingCharacters(in: .whitespaces).isEmpty {
                body = String(body.dropFirst().dropLast())
            }
            return hold(&vault, body)
        }

        // 2) Vault escaped literals
        line = replaceEach(reEscape, in: line) { m, str in
            guard let r = Range(m.range(at: 1), in: str) else { return "" }
            return hold(&vault, String(str[r]))
        }

        line = replaceAll(reImage, in: line, with: "$1")
        line = replaceEach(reLink, in: line) { m, str in
            let label = Range(m.range(at: 1), in: str).map { String(str[$0]).trimmingCharacters(in: .whitespaces) } ?? ""
            let url = Range(m.range(at: 2), in: str).map { String(str[$0]) } ?? ""
            return label.isEmpty ? url : label
        }
        line = replaceAll(reAutolink, in: line, with: "$1")
        line = replaceAll(reBoldItalic, in: line, with: "$1")
        line = replaceAll(reBoldStar, in: line, with: "$1")
        line = replaceAll(reBoldUnder, in: line, with: "$1")
        line = replaceAll(reStrike, in: line, with: "$1")
        line = replaceAll(reItalicStar, in: line, with: "$1")
        line = replaceAll(reItalicUnder, in: line, with: "$1")
        return line
    }

    private static func hold(_ vault: inout [String], _ content: String) -> String {
        let idx = vault.count
        vault.append(content)
        return "\(openMark)\(idx)\(closeMark)"
    }

    private static func restore(_ s: String, vault: [String]) -> String {
        guard !vault.isEmpty else { return s }
        return replaceEach(rePlaceholder, in: s) { m, str in
            guard let r = Range(m.range(at: 1), in: str), let idx = Int(str[r]), idx >= 0, idx < vault.count else { return "" }
            return vault[idx]
        }
    }

    private static func firstMatch(_ re: NSRegularExpression, in s: String) -> NSTextCheckingResult? {
        re.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length))
    }

    private static func matchesFull(_ re: NSRegularExpression, _ s: String) -> Bool {
        let len = (s as NSString).length
        guard let m = re.firstMatch(in: s, range: NSRange(location: 0, length: len)) else { return false }
        return m.range.location == 0 && m.range.length == len
    }

    private static func replaceAll(_ re: NSRegularExpression, in s: String, with template: String) -> String {
        re.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length), withTemplate: template)
    }

    private static func replaceEach(_ re: NSRegularExpression, in s: String, transform: (NSTextCheckingResult, String) -> String) -> String {
        let ns = s as NSString
        let matches = re.matches(in: s, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return s }
        var out = ""
        var cursor = 0
        for m in matches {
            if m.range.location > cursor {
                out.append(ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor)))
            }
            out.append(transform(m, s))
            cursor = m.range.location + m.range.length
        }
        if cursor < ns.length {
            out.append(ns.substring(from: cursor))
        }
        return out
    }
}
