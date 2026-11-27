import Foundation

/// Turns Markdown (from ChatGPT, Notion, GitHub…) into clean plain text
/// that reads well when pasted into WeChat, Feishu or an email: no `**`,
/// no backslash escapes, no `#` / `>` prefixes, no code fences, links reduced
/// to their label. Lists stay lists.
enum MarkdownStripper {
    // MARK: Detection

    private static let detectors: [NSRegularExpression] = [
        #"(?m)^[ \t]{0,3}#{1,6}[ \t]+\S"#,          // # heading
        #"\*\*[^*\n]+?\*\*"#,                       // **bold**
        #"(?<!\w)__[^_\n]+?__(?!\w)"#,              // __bold__
        #"(?<![\w*\\])\*(?![\s*])[^*\n]+?(?<![\s\\])\*(?![\w*])"#, // *italic*
        #"~~[^~\n]+?~~"#,                           // ~~strike~~
        #"(?m)^[ \t]*(```|~~~)"#,                   // ``` fence
        #"`[^`\n]+`"#,                              // `code`
        #"!?\[[^\]\n]+\]\([^)\s]+(?:\s+"[^"]*")?\)"#, // [label](url)
        #"\\[*_`#\[\]()>~|!+\-.{}]"#,               // \* \_ \` escapes
        #"(?m)^[ \t]{0,3}>[ \t]"#,                  // > quote
        #"\|[ \t]*:?-{2,}:?[ \t]*\|"#,              // |---|---| table separator (standalone or inline)
        #"\*\*(?=\S)[^*\n]+?(?:\.\.\.|…)[ \t]*$"#,  // truncated unclosed **bold...
    ].map { try! NSRegularExpression(pattern: $0) }

    /// True when `text` carries Markdown formatting worth stripping. Plain
    /// prose, bare lists and snake_case identifiers do not count.
    static func looksLikeMarkdown(_ text: String) -> Bool {
        guard !text.isEmpty, text.utf16.count <= 2_000_000 else { return false }
        let range = NSRange(text.startIndex..., in: text)
        return detectors.contains { $0.firstMatch(in: text, range: range) != nil }
    }

    // MARK: Stripping

    /// The characters a backslash may escape in CommonMark.
    private static let escapable = Array("\\`*_{}[]()#+-.!>~|<\"'")
    private static let placeholderBase: UInt32 = 0xE000

    static func strip(_ text: String) -> String {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var out: [String] = []
        var fence: String?
        for raw in normalized.components(separatedBy: "\n") {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if let open = fence {
                if trimmed.count >= open.count, trimmed.allSatisfy({ $0 == open.first! }) {
                    fence = nil
                } else {
                    out.append(raw)
                }
                continue
            }
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                fence = String(trimmed.prefix(while: { $0 == trimmed.first! }))
                continue
            }
            if let line = stripBlock(raw) { out.append(line) }
        }
        // Tidy: no trailing spaces, at most one blank line in a row.
        var tidy: [String] = []
        for line in out.map({ $0.replacingOccurrences(of: #"[ \t]+$"#, with: "", options: .regularExpression) }) {
            if line.isEmpty, tidy.last?.isEmpty ?? true { continue }
            tidy.append(line)
        }
        while tidy.last?.isEmpty == true { tidy.removeLast() }
        return tidy.joined(separator: "\n")
    }

    /// One line outside a code fence; nil drops it (rules, table separators).
    private static func stripBlock(_ raw: String) -> String? {
        var line = raw
        // Horizontal rule.
        if line.range(of: #"^[ \t]{0,3}([-*_])([ \t]*\1){2,}[ \t]*$"#, options: .regularExpression) != nil { return "" }
        // Table separator row.
        if line.range(of: #"^[ \t]*\|?[ \t]*:?-{3,}:?[ \t]*(\|[ \t]*:?-{3,}:?[ \t]*)+\|?[ \t]*$"#, options: .regularExpression) != nil {
            return nil
        }
        // Blockquotes, nested too.
        while let r = line.range(of: #"^[ \t]{0,3}>[ \t]?"#, options: .regularExpression) {
            line.removeSubrange(r)
        }
        // ATX heading, with optional closing hashes.
        if let r = line.range(of: #"^[ \t]{0,3}#{1,6}([ \t]+|$)"#, options: .regularExpression) {
            line.removeSubrange(r)
            line = line.replacingOccurrences(of: #"[ \t]+#+[ \t]*$"#, with: "", options: .regularExpression)
        }
        // Bullets → a readable dot; task boxes → ☐ / ☑. Numbered lists stay.
        if let m = firstMatch(#"^([ \t]*)[-*+][ \t]+(\[([ xX])\][ \t]+)?"#, in: line) {
            let indent = m.group(1, in: line) ?? ""
            let box = m.group(3, in: line)
            let mark = box == nil ? "• " : (box == " " ? "☐ " : "☑ ")
            line = indent + mark + line[m.range(in: line).upperBound...]
        }
        // Inline flattened Markdown tables (e.g. "自查：| 要素 | 状态 | |---|---| | CPA | ✅ || 预算 | ✅ |")
        if line.range(of: #"\|[ \t]*:?-{2,}:?[ \t]*\|"#, options: .regularExpression) != nil {
            line = stripInlineTable(line)
        }
        // Table row: | a | b | → a  b
        let t = line.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("|") && t.hasSuffix("|") && t.count > 1 {
            let cells = t.dropFirst().dropLast().split(separator: "|", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            line = cells.joined(separator: "  ")
        }
        return stripInline(line)
    }

    private static func stripInlineTable(_ line: String) -> String {
        var s = line.replacingOccurrences(
            of: #"[ \t]*\|[ \t]*:?-{2,}:?[ \t]*(?:\|[ \t]*:?-{2,}:?[ \t]*)+\|?[ \t]*"#,
            with: "\n",
            options: .regularExpression
        )
        s = s.replacingOccurrences(of: #"[ \t]*\|\|[ \t]*"#, with: "\n", options: .regularExpression)
        return s.components(separatedBy: "\n").enumerated().map { index, seg -> String in
            let t = seg.trimmingCharacters(in: .whitespaces)
            guard t.contains("|") else { return t }
            if index == 0, let firstPipe = t.firstIndex(of: "|"), firstPipe > t.startIndex, t.hasSuffix("|") {
                let prefix = String(t[..<firstPipe]).trimmingCharacters(in: .whitespaces)
                let body = String(t[t.index(after: firstPipe)..<t.index(before: t.endIndex)])
                let cells = body.split(separator: "|", omittingEmptySubsequences: false)
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                return prefix.isEmpty ? cells.joined(separator: "  ") : prefix + "\n" + cells.joined(separator: "  ")
            }
            let inner = t.trimmingCharacters(in: CharacterSet(charactersIn: "| "))
            let cells = inner.split(separator: "|", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            return cells.joined(separator: "  ")
        }.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// Inline markup: code spans are kept verbatim, everything else unwrapped.
    static func stripInline(_ line: String) -> String {
        // Hide escapes first so `\*` never reads as emphasis or `\`` as code.
        var hidden = ""
        var chars = Array(line)
        var i = 0
        while i < chars.count {
            if chars[i] == "\\", i + 1 < chars.count, let idx = escapable.firstIndex(of: chars[i + 1]) {
                hidden.unicodeScalars.append(UnicodeScalar(placeholderBase + UInt32(idx))!)
                i += 2
            } else {
                hidden.append(chars[i])
                i += 1
            }
        }
        chars = []

        var result = ""
        var rest = Substring(hidden)
        let codeSpan = try! NSRegularExpression(pattern: #"(`+)(.+?)\1"#)
        while true {
            let s = String(rest)
            guard let m = codeSpan.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
                  let whole = Range(m.range, in: s), let inner = Range(m.range(at: 2), in: s) else {
                result += restore(unwrap(s), keepBackslash: false)
                break
            }
            result += restore(unwrap(String(s[..<whole.lowerBound])), keepBackslash: false)
            var code = String(s[inner])
            if code.hasPrefix(" ") && code.hasSuffix(" ") && code.count > 2 { code = String(code.dropFirst().dropLast()) }
            result += restore(code, keepBackslash: true)
            rest = Substring(s[whole.upperBound...])
        }
        return result
    }

    private static let inlineRules: [(NSRegularExpression, String)] = [
        (#"!\[([^\]]*)\]\([^)]*\)"#, "$1"),                         // image → alt
        (#"\[([^\]]+)\]\([^)\s]+(?:\s+"[^"]*")?\)"#, "$1"),          // [label](url) → label
        (#"\[\]\(([^)\s]+)\)"#, "$1"),                              // [](url) → url
        (#"<((?:https?|mailto):[^>\s]+)>"#, "$1"),                  // <https://…>
        (#"\*\*(?=\S)(.+?)(?<=\S)\*\*"#, "$1"),                      // **bold**
        (#"\*\*(?=\S)([^*\n]+?(?:\.\.\.|…))"#, "$1"),               // truncated unclosed **bold...
        (#"(?<!\w)__(?=\S)(.+?)(?<=\S)__(?!\w)"#, "$1"),             // __bold__
        (#"~~(?=\S)(.+?)(?<=\S)~~"#, "$1"),                          // ~~strike~~
        (#"(?<![\w*])\*(?=[^\s*])(.+?)(?<=[^\s*])\*(?![\w*])"#, "$1"), // *italic*
        (#"(?<![\w_])_(?=[^\s_])(.+?)(?<=[^\s_])_(?![\w_])"#, "$1"),   // _italic_
    ].map { (try! NSRegularExpression(pattern: $0.0), $0.1) }

    private static func unwrap(_ s: String) -> String {
        var s = s
        for (re, template) in inlineRules {
            s = re.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: template)
        }
        return s
    }

    private static func restore(_ s: String, keepBackslash: Bool) -> String {
        var out = ""
        for scalar in s.unicodeScalars {
            let v = scalar.value
            if v >= placeholderBase, v < placeholderBase + UInt32(escapable.count) {
                if keepBackslash { out.append("\\") }
                out.append(escapable[Int(v - placeholderBase)])
            } else {
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    private static func firstMatch(_ pattern: String, in s: String) -> NSTextCheckingResult? {
        (try? NSRegularExpression(pattern: pattern))?.firstMatch(in: s, range: NSRange(s.startIndex..., in: s))
    }
}

private extension NSTextCheckingResult {
    func group(_ i: Int, in s: String) -> String? {
        guard i < numberOfRanges, let r = Range(range(at: i), in: s) else { return nil }
        return String(s[r])
    }

    func range(in s: String) -> Range<String.Index> { Range(range, in: s)! }
}
