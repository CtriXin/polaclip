import AppKit
import Foundation

/// High-fidelity converter from clipboard rich text (`HTML` / `RTF`) or clear TSV tables
/// into clean GitHub-Flavored Markdown (H1–H6, bold/italic/strike, links, lists, blockquotes,
/// fenced code blocks, and GFM tables). Never guesses fake headings on plain unstructured prose.
enum RichToMarkdown {
    /// Returns converted Markdown when the item carries structured rich text (HTML/RTF) or a clear
    /// multi-row TSV table and conversion yields genuine Markdown markup distinct from plain text.
    @MainActor static func convert(_ item: ClipItem) -> String? {
        guard item.kind == .text, !item.isEffectiveSecret, !item.looksLikeMarkdown else { return nil }
        return convert(text: item.text, htmlData: item.htmlData, rtfData: item.rtfData)
    }

    static func convert(text: String?, htmlData: Data?, rtfData: Data?) -> String? {
        let plain = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        // 1. Prefer HTML captured directly from web pages / Notion / Feishu / Word / AI chats.
        if let htmlData, !htmlData.isEmpty,
           let md = convertHTML(htmlData), isMeaningfulMarkdown(md, comparedTo: plain) {
            return md
        }

        // 2. Fallback to RTF -> HTML via NSAttributedString (preserves headings, bold, italic, links, tables).
        if let rtfData, !rtfData.isEmpty,
           let htmlFromRTF = rtfToHTML(rtfData),
           let md = convertHTML(htmlFromRTF), isMeaningfulMarkdown(md, comparedTo: plain) {
            return md
        }

        // 3. Plain text with clear TSV table structure (≥2 rows, ≥2 tab-separated columns).
        if !plain.isEmpty, let md = convertTSVTable(plain), isMeaningfulMarkdown(md, comparedTo: plain) {
            return md
        }

        return nil
    }

    @MainActor static func canConvert(_ item: ClipItem) -> Bool {
        convert(item) != nil
    }

    private static func isMeaningfulMarkdown(_ md: String, comparedTo plain: String) -> Bool {
        let trimmed = md.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != plain else { return false }
        return MarkdownStripper.looksLikeMarkdown(trimmed)
    }

    private static func rtfToHTML(_ rtfData: Data) -> Data? {
        guard let attr = NSAttributedString(rtf: rtfData, documentAttributes: nil) else { return nil }
        let range = NSRange(location: 0, length: attr.length)
        return try? attr.data(
            from: range,
            documentAttributes: [.documentType: NSAttributedString.DocumentType.html]
        )
    }

    /// Parses HTML into a DOM using Foundation's built-in `XMLDocument(.documentTidyHTML)`
    /// so nested tags, tables, lists, links, and entities convert cleanly with zero third-party deps.
    static func convertHTML(_ data: Data) -> String? {
        guard let raw = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1),
              !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }

        let wrapped = raw.localizedCaseInsensitiveContains("<html")
            ? raw
            : "<!DOCTYPE html><html><head><meta charset=\"utf-8\"></head><body>\(raw)</body></html>"

        guard let doc = try? XMLDocument(xmlString: wrapped, options: [.documentTidyHTML]) else {
            return nil
        }
        let body = (try? doc.nodes(forXPath: "//body").first) ?? doc.rootElement()
        guard let root = body else { return nil }

        let rendered = renderChildren(of: root, listDepth: 0, inPre: false)
        return normalizeWhitespace(rendered)
    }

    // MARK: - DOM Walker

    private static func renderChildren(of node: XMLNode, listDepth: Int, inPre: Bool) -> String {
        guard let children = node.children else { return "" }
        var out = ""
        for child in children {
            out += renderNode(child, listDepth: listDepth, inPre: inPre)
        }
        return out
    }

    private static func renderNode(_ node: XMLNode, listDepth: Int, inPre: Bool) -> String {
        if node.kind == .text {
            let text = node.stringValue ?? ""
            if inPre { return text }
            return collapseInlineSpaces(text)
        }
        guard let el = node as? XMLElement else { return "" }
        let tag = (el.name ?? "").lowercased()

        switch tag {
        case "script", "style", "head", "meta", "link", "noscript":
            return ""
        case "br":
            return "\n"
        case "hr":
            return "\n\n---\n\n"
        case "h1", "h2", "h3", "h4", "h5", "h6":
            let level = Int(String(tag.dropFirst())) ?? 1
            let content = renderChildren(of: el, listDepth: listDepth, inPre: false)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !content.isEmpty else { return "" }
            return "\n\n\(String(repeating: "#", count: level)) \(content)\n\n"
        case "p":
            let content = renderChildren(of: el, listDepth: listDepth, inPre: false)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !content.isEmpty else { return "" }
            return "\n\n\(content)\n\n"
        case "div", "section", "article", "header", "footer", "main":
            let content = renderChildren(of: el, listDepth: listDepth, inPre: false)
            if content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "" }
            return "\n\(content)\n"
        case "strong", "b":
            return wrapInline(renderChildren(of: el, listDepth: listDepth, inPre: inPre), marker: "**")
        case "em", "i":
            return wrapInline(renderChildren(of: el, listDepth: listDepth, inPre: inPre), marker: "*")
        case "del", "s", "strike":
            return wrapInline(renderChildren(of: el, listDepth: listDepth, inPre: inPre), marker: "~~")
        case "code":
            if inPre { return renderChildren(of: el, listDepth: listDepth, inPre: true) }
            let raw = (el.stringValue ?? "").trimmingCharacters(in: .newlines)
            guard !raw.isEmpty else { return "" }
            let fence = raw.contains("`") ? "``" : "`"
            return "\(fence)\(raw)\(fence)"
        case "pre":
            let raw = (el.stringValue ?? "").trimmingCharacters(in: .newlines)
            guard !raw.isEmpty else { return "" }
            let lang = detectCodeLanguage(from: el)
            return "\n\n```\(lang)\n\(raw)\n```\n\n"
        case "blockquote":
            let inner = normalizeWhitespace(renderChildren(of: el, listDepth: listDepth, inPre: false))
            guard !inner.isEmpty else { return "" }
            let quoted = inner.split(separator: "\n", omittingEmptySubsequences: false)
                .map { $0.isEmpty ? ">" : "> \($0)" }
                .joined(separator: "\n")
            return "\n\n\(quoted)\n\n"
        case "a":
            let label = renderChildren(of: el, listDepth: listDepth, inPre: false)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let href = el.attribute(forName: "href")?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !href.isEmpty, (href.hasPrefix("http://") || href.hasPrefix("https://") || href.hasPrefix("mailto:")) else {
                return label
            }
            if label.isEmpty || label == href { return "[\(href)](\(href))" }
            return "[\(label)](\(href))"
        case "ul":
            return renderList(el, ordered: false, depth: listDepth)
        case "ol":
            return renderList(el, ordered: true, depth: listDepth)
        case "table":
            return renderTable(el)
        case "span":
            let inner = renderChildren(of: el, listDepth: listDepth, inPre: inPre)
            let style = (el.attribute(forName: "style")?.stringValue ?? "").lowercased()
            if style.contains("font-weight: bold") || style.contains("font-weight:bold") || style.contains("font-weight: 700") || style.contains("font-weight:700") {
                return wrapInline(inner, marker: "**")
            }
            if style.contains("font-style: italic") || style.contains("font-style:italic") {
                return wrapInline(inner, marker: "*")
            }
            return inner
        default:
            return renderChildren(of: el, listDepth: listDepth, inPre: inPre)
        }
    }

    private static func wrapInline(_ text: String, marker: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let leadingSpace = text.first?.isWhitespace == true ? " " : ""
        let trailingSpace = text.last?.isWhitespace == true ? " " : ""
        return "\(leadingSpace)\(marker)\(trimmed)\(marker)\(trailingSpace)"
    }

    private static func detectCodeLanguage(from pre: XMLElement) -> String {
        let cls = (pre.elements(forName: "code").first?.attribute(forName: "class")?.stringValue
            ?? pre.attribute(forName: "class")?.stringValue ?? "")
        for part in cls.split(separator: " ") {
            if part.hasPrefix("language-") { return String(part.dropFirst("language-".count)) }
            if part.hasPrefix("lang-") { return String(part.dropFirst("lang-".count)) }
        }
        return ""
    }

    private static func renderList(_ list: XMLElement, ordered: Bool, depth: Int) -> String {
        var lines: [String] = []
        let indent = String(repeating: "  ", count: depth)
        var idx = 1
        for child in list.children ?? [] {
            guard let li = child as? XMLElement, (li.name ?? "").lowercased() == "li" else { continue }
            var mainParts: [String] = []
            var subLists: [String] = []
            for sub in li.children ?? [] {
                if let subEl = sub as? XMLElement, ["ul", "ol"].contains((subEl.name ?? "").lowercased()) {
                    subLists.append(renderList(subEl, ordered: (subEl.name ?? "").lowercased() == "ol", depth: depth + 1))
                } else {
                    mainParts.append(renderNode(sub, listDepth: depth + 1, inPre: false))
                }
            }
            let text = mainParts.joined()
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
                let bullet = ordered ? "\(idx)." : "-"
                lines.append("\(indent)\(bullet) \(text)")
                idx += 1
            }
            for sub in subLists where !sub.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                lines.append(sub.trimmingCharacters(in: .newlines))
            }
        }
        guard !lines.isEmpty else { return "" }
        return "\n\n" + lines.joined(separator: "\n") + "\n\n"
    }

    private static func renderTable(_ table: XMLElement) -> String {
        guard let trNodes = try? table.nodes(forXPath: ".//tr") else { return "" }
        var rows: [[String]] = []
        for tr in trNodes {
            guard let trEl = tr as? XMLElement else { continue }
            var cells: [String] = []
            for child in trEl.children ?? [] {
                guard let cell = child as? XMLElement,
                      ["th", "td"].contains((cell.name ?? "").lowercased()) else { continue }
                let val = renderChildren(of: cell, listDepth: 0, inPre: false)
                    .replacingOccurrences(of: "\n", with: " ")
                    .replacingOccurrences(of: "|", with: "\\|")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                cells.append(val)
            }
            if !cells.isEmpty { rows.append(cells) }
        }
        guard !rows.isEmpty else { return "" }
        let colCount = rows.map(\.count).max() ?? 0
        guard colCount >= 1 else { return "" }
        let normalized = rows.map { row -> [String] in
            row.count < colCount ? row + Array(repeating: "", count: colCount - row.count) : row
        }
        var mdRows: [String] = []
        mdRows.append("| " + normalized[0].joined(separator: " | ") + " |")
        mdRows.append("| " + Array(repeating: "---", count: colCount).joined(separator: " | ") + " |")
        for row in normalized.dropFirst() {
            mdRows.append("| " + row.joined(separator: " | ") + " |")
        }
        return "\n\n" + mdRows.joined(separator: "\n") + "\n\n"
    }

    /// Converts clean multi-row tab-separated values (e.g. copied from Numbers / Excel / Sheets)
    /// into a GFM Markdown table.
    private static func convertTSVTable(_ plain: String) -> String? {
        let rawLines = plain.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\r")) }
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard rawLines.count >= 2, rawLines.count <= 60 else { return nil }
        let rows = rawLines.map { line in
            line.split(separator: "\t", omittingEmptySubsequences: false)
                .map { String($0).trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "|", with: "\\|") }
        }
        let colCount = rows[0].count
        guard colCount >= 2, rows.allSatisfy({ $0.count == colCount }) else { return nil }
        var out: [String] = []
        out.append("| " + rows[0].joined(separator: " | ") + " |")
        out.append("| " + Array(repeating: "---", count: colCount).joined(separator: " | ") + " |")
        for row in rows.dropFirst() {
            out.append("| " + row.joined(separator: " | ") + " |")
        }
        return out.joined(separator: "\n")
    }

    private static func collapseInlineSpaces(_ text: String) -> String {
        var out = ""
        var prevSpace = false
        for ch in text {
            if ch.isWhitespace {
                if !prevSpace { out.append(" "); prevSpace = true }
            } else {
                out.append(ch); prevSpace = false
            }
        }
        return out
    }

    private static func normalizeWhitespace(_ text: String) -> String {
        let lines = text.components(separatedBy: .newlines)
            .map { $0.replacingOccurrences(of: #"[ \t]+$"#, with: "", options: .regularExpression) }
        var compact: [String] = []
        var blankRun = 0
        for line in lines {
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                blankRun += 1
                if blankRun <= 1 && !compact.isEmpty { compact.append("") }
            } else {
                blankRun = 0
                compact.append(line)
            }
        }
        while compact.last == "" { compact.removeLast() }
        return compact.joined(separator: "\n")
    }
}
