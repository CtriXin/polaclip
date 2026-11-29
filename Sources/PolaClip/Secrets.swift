import Foundation

/// Spots keys, tokens and passwords. Masks them for display, and decides
/// when a copied text is a secret as a whole and gets the face-down
/// CONFIDENTIAL card. Copying a card always gives the real text.
enum Secrets {
    private static func rx(_ p: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: p, options: [.caseInsensitive])
    }

    /// Whole private key blocks.
    private static let pem = rx(#"-----BEGIN [A-Z ]*PRIVATE KEY-----[\s\S]*?(-----END [A-Z ]*PRIVATE KEY-----|$)"#)
    /// password=…, "token": "…", Authorization: Bearer …; the value is group 1.
    private static let keyed = rx(
        #"(?:pass(?:word|wd)?|pwd|secret|token|api[_-]?key|access[_-]?key|private[_-]?key|auth(?:orization)?|credential|bearer|cookie|session|密码|口令|密钥)[\w-]*["']?\s*[:=：]\s*["']?(?:bearer\s+)?([^\s"',;]{4,})"#)
    private static let bearer = rx(#"\bbearer\s+([^\s"',;]{8,})"#)
    /// Well-known token shapes.
    private static let known = rx(
        #"\b(sk-[\w-]{16,}|sk_(?:live|test)_\w{16,}|gh[pousr]_\w{20,}|github_pat_\w{20,}|glpat-[\w-]{20,}|xox[abpr]-[\w-]{10,}|AKIA[0-9A-Z]{16}|AIza[\w-]{30,}|ya29\.[\w-]{20,}|eyJ[\w-]{8,}\.[\w-]{8,}\.[\w-]{8,})"#)
    /// Long random-looking strings, judged by entropy below.
    private static let generic = rx(#"(?<![\w/.-])[A-Za-z0-9+_=-]{24,}(?![\w/.-])"#)

    /// True when the whole clip is a secret: a private key, a well-known
    /// token, a `password=…` line, or a single random-looking string.
    /// Prose that merely mentions a key stays a text card (masked).
    static func isSecret(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, t.utf8.count <= 16 * 1024 else { return false }
        let all = NSRange(t.startIndex..., in: t)
        if pem.firstMatch(in: t, range: all) != nil { return true }
        guard t.utf8.count <= 512, !t.contains("\n") || t.components(separatedBy: "\n").count <= 3 else { return false }
        let ns = t as NSString
        if let m = known.firstMatch(in: t, range: all), Double(m.range.length) >= Double(ns.length) * 0.6 { return true }
        if let m = keyed.firstMatch(in: t, range: all), m.range(at: 1).location != NSNotFound,
           Double(m.range.length) >= Double(ns.length) * 0.6 { return true }
        if let m = bearer.firstMatch(in: t, range: all), Double(m.range.length) >= Double(ns.length) * 0.6 { return true }
        if !t.contains(where: \.isWhitespace) {
            if t.count >= 16, looksRandom(t) { return true }
            if (8...32).contains(t.count), looksStrongShortPassword(t) { return true }
        }
        return false
    }

    /// Standard 36-char UUID (bare or embedded in namespaced IDs like `mcp:<uuid>`, `thread:<uuid>`, `urn:uuid:<uuid>`).
    private static let embeddedUUID = rx(#"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}"#)

    /// Catches 8–32 char random passwords (e.g. `AA~rXL.6T50^UGO`, `Ab1!Cd2@`) that contain
    /// uppercase + lowercase + digits + symbols with high entropy, while ignoring
    /// filenames, URLs, paths, non-ASCII prose, and ordinary words.
    static func looksStrongShortPassword(_ s: String) -> Bool {
        guard s.allSatisfy({ $0.isASCII && !$0.isWhitespace }) else { return false }
        if s.contains("://") || s.contains("/") || s.contains("\\") { return false }
        let lower = s.lowercased()
        for ext in [".png", ".jpg", ".jpeg", ".gif", ".webp", ".heic", ".pdf", ".zip", ".dmg", ".apk", ".txt", ".md", ".json", ".swift", ".java", ".cs", ".com", ".org", ".net", ".io", ".cn", ".cc"] {
            if lower.hasSuffix(ext) { return false }
        }
        let hasUpper = s.contains(where: { $0.isASCII && $0.isUppercase })
        let hasLower = s.contains(where: { $0.isASCII && $0.isLowercase })
        let hasDigit = s.contains(where: { $0.isASCII && $0.isNumber })
        let hasSymbol = s.contains(where: { $0.isASCII && !$0.isLetter && !$0.isNumber && !$0.isWhitespace })
        guard hasUpper && hasLower && hasDigit && hasSymbol else { return false }
        var counts: [Character: Int] = [:]
        for ch in s { counts[ch, default: 0] += 1 }
        let n = Double(s.count)
        let entropy = counts.values.reduce(0.0) { e, k in
            let p = Double(k) / n
            return e - p * log2(p)
        }
        let minEntropy = s.count >= 12 ? 3.2 : 2.85
        return entropy >= minEntropy
    }

    /// Returns the text with secrets masked, and whether anything was masked.
    static func mask(_ text: String) -> (String, Bool) {
        var ranges: [NSRange] = []
        let all = NSRange(text.startIndex..., in: text)
        for m in pem.matches(in: text, range: all) { ranges.append(m.range) }
        for re in [keyed, bearer] {
            for m in re.matches(in: text, range: all) where m.range(at: 1).location != NSNotFound {
                ranges.append(m.range(at: 1))
            }
        }
        for m in known.matches(in: text, range: all) { ranges.append(m.range) }
        let ns = text as NSString
        for m in generic.matches(in: text, range: all) where looksRandom(ns.substring(with: m.range)) {
            ranges.append(m.range)
        }
        guard !ranges.isEmpty else { return (text, false) }

        // Replace from the end so earlier ranges stay valid; skip overlaps.
        let out = NSMutableString(string: text)
        var lastStart = Int.max
        for r in ranges.sorted(by: { $0.location > $1.location }) where NSMaxRange(r) <= lastStart {
            out.replaceCharacters(in: r, with: hideMiddle(ns.substring(with: r)))
            lastStart = r.location
        }
        return (out as String, true)
    }

    /// What a whole secret shows as, always (A6): a constant, so the face
    /// of a card says nothing about the first or last characters, nor the length.
    static let concealedLabel = "CONFIDENTIAL · ••••••••"
    /// What a secret found inside ordinary text is replaced with.
    static let inlineMask = "••••••••"

    /// The whole string as a secret: always `concealedLabel`.
    static func conceal(_ s: String) -> String { concealedLabel }

    /// Strict OTP extraction for "仅复制验证码". Context must identify the
    /// value as a verification code; phone numbers, dates, amounts, order
    /// numbers and card suffixes are deliberately rejected.
    static func extractOTP(_ text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, t.count <= 2000 else { return nil }
        let keyword = try! NSRegularExpression(
            pattern: #"(验证码|校验码|动态码|确认码|安全码|动态密码|驗證碼|認證碼|認証|\b(?:verification|verify|login|security|one[- ]time|passcode|otp|code)\b)"#,
            options: [.caseInsensitive])
        let candidate = try! NSRegularExpression(
            pattern: #"(?<!\d)(\d{3,4}[ -]\d{3,4}|\d{4,8})(?!\d)"#)
        let all = NSRange(t.startIndex..., in: t)
        let keywordLocations = keyword.matches(in: t, range: all).map { $0.range.location + $0.range.length / 2 }
        guard !keywordLocations.isEmpty else { return nil }
        let ns = t as NSString
        var best: (value: String, score: Int)?
        for match in candidate.matches(in: t, range: all) {
            let raw = ns.substring(with: match.range)
            let value = raw.filter(\.isNumber)
            guard (4...8).contains(value.count) else { continue }
            let before = ns.substring(with: NSRange(location: max(0, match.range.location - 18),
                                                     length: min(18, match.range.location)))
            let afterStart = NSMaxRange(match.range)
            let after = ns.substring(with: NSRange(location: afterStart,
                                                    length: min(18, ns.length - afterStart)))
            let context = (before + after).lowercased()
            if context.contains("尾号") || context.contains("尾碼") || context.contains("金额") ||
                context.contains("訂單") || context.contains("订单") || context.contains("流水") ||
                context.contains("余额") || context.contains("卡号") || context.contains("卡號") ||
                context.contains("order") || context.contains("amount") || context.contains("price") ||
                context.contains("¥") || context.contains("$") || context.contains("￥") {
                continue
            }
            if value.count == 4, let number = Int(value), (1990...2099).contains(number) { continue }
            let mid = match.range.location + match.range.length / 2
            let distance = keywordLocations.map { abs($0 - mid) }.min() ?? Int.max
            guard distance <= 120 else { continue }
            let score = distance + (value.count == 6 ? 0 : 2)
            if best == nil || score < best!.score { best = (value, score) }
        }
        return best?.value
    }

    /// Extracts only the discrete value after a credential label or a known
    /// token prefix. Punctuation and surrounding prose are excluded.
    static func extractSecretValue(_ text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        let all = NSRange(t.startIndex..., in: t)
        let keyed = rx(#"(?:password|passwd|pass|pwd|secret|token|api[_-]?key|access[_-]?key|private[_-]?key|密碼|密码|口令|密钥)\s*[:=：]\s*["']?([^\s"',;]+)"#)
        if let match = keyed.firstMatch(in: t, range: all), match.range(at: 1).location != NSNotFound {
            return (t as NSString).substring(with: match.range(at: 1))
                .trimmingCharacters(in: CharacterSet(charactersIn: "\"'.,;)]}"))
        }
        let bearer = rx(#"\bbearer\s+([A-Za-z0-9._~+/=-]{8,})"#)
        let known = rx(#"\b(?:sk-[\w-]{16,}|ghp_\w{20,}|github_pat_\w{20,}|AKIA[0-9A-Z]{16}|eyJ[\w-]{8,}\.[\w-]{8,}\.[\w-]{8,})\b"#)
        if let match = bearer.firstMatch(in: t, range: all) {
            return (t as NSString).substring(with: match.range(at: 1))
                .trimmingCharacters(in: CharacterSet(charactersIn: "\"'.,;)]}"))
        }
        return known.firstMatch(in: t, range: all).map { (t as NSString).substring(with: $0.range) }
    }

    /// A secret span inside a text: a fixed mask, no prefix, suffix or length.
    static func hideMiddle(_ s: String) -> String {
        if s.hasPrefix("-----BEGIN") { return "-----BEGIN PRIVATE KEY----- \(inlineMask) -----END PRIVATE KEY-----" }
        return inlineMask
    }

    /// Mixed ASCII letters and digits with high entropy. Non-ASCII prose (e.g. Chinese
    /// sentences containing numerals like "一下"), git hashes, UUIDs, and namespaced
    /// UUID/hex IDs (e.g. `mcp:<uuid>`, `sha256:<hex>`) are copied all the time and are
    /// never treated as secrets.
    static func looksRandom(_ s: String) -> Bool {
        guard s.allSatisfy({ $0.isASCII && !$0.isWhitespace }) else { return false }
        if s.allSatisfy(\.isHexDigit) || s.allSatisfy({ $0.isHexDigit || $0 == "-" }) { return false }
        if s.contains("://") || s.contains("/") || s.contains("\\") { return false }
        // Exempt namespaced UUIDs / hex hashes (e.g. `mcp:<uuid>`, `thread:<uuid>`, `sha256:<hex>`)
        if let colon = s.lastIndex(of: ":") {
            let tail = s[s.index(after: colon)...]
            if tail.count >= 8 && tail.allSatisfy({ $0.isHexDigit || $0 == "-" }) { return false }
        }
        let allRange = NSRange(s.startIndex..., in: s)
        if let m = embeddedUUID.firstMatch(in: s, range: allRange),
           Double(m.range.length) >= Double((s as NSString).length) * 0.5 {
            return false
        }
        guard s.contains(where: { $0.isASCII && $0.isNumber }),
              s.contains(where: { $0.isASCII && $0.isLetter }) else { return false }
        var counts: [Character: Int] = [:]
        for ch in s { counts[ch, default: 0] += 1 }
        let n = Double(s.count)
        let entropy = counts.values.reduce(0.0) { e, k in
            let p = Double(k) / n
            return e - p * log2(p)
        }
        return entropy >= (s.count >= 24 ? 3.6 : 3.3)
    }
}

// MARK: - One-time codes

/// Pulls a verification code out of an SMS or notification text.
enum OTPParser {
    /// CJK keywords match anywhere; Latin ones only as whole words, so
    /// "shopping" never counts as "pin".
    private static let keyword = try! NSRegularExpression(
        pattern: #"(验证码|校验码|动态码|确认码|安全码|动态密码|驗證碼|認證碼|認証|인증|\b(?:verification|code|otp|passcode|pin|one-time|security code)\b)"#,
        options: [.caseInsensitive])
    /// 4–8 digits, optionally split once by a space or hyphen ("123 456").
    private static let candidate = try! NSRegularExpression(
        pattern: #"(?<![\d])(\d{3,4}[ -]\d{3,4}|\d{4,8})(?![\d])"#)
    private static let bareCode = try! NSRegularExpression(pattern: #"^[A-Za-z0-9]{4,8}$"#)

    /// The code, or nil when the text does not look like it carries one.
    static func extractCode(from text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, t.count <= 1000 else { return nil }
        let all = NSRange(t.startIndex..., in: t)

        // The text is the code itself.
        if bareCode.firstMatch(in: t, range: all) != nil,
           t.filter(\.isNumber).count >= 4 || t.allSatisfy(\.isNumber) {
            return t
        }

        let keywordLocations = keyword.matches(in: t, range: all).map { $0.range.location + $0.range.length / 2 }
        guard !keywordLocations.isEmpty else { return nil }

        let ns = t as NSString
        var best: (code: String, distance: Int)?
        for m in candidate.matches(in: t, range: all) {
            let raw = ns.substring(with: m.range)
            let code = raw.filter(\.isNumber)
            guard (4...8).contains(code.count) else { continue }
            // Years and times are rarely the code when a better one exists.
            let mid = m.range.location + m.range.length / 2
            let distance = keywordLocations.map { abs($0 - mid) }.min() ?? Int.max
            let penalty = looksLikeYear(code) ? 400 : 0
            let score = distance + penalty
            if best == nil || score < best!.distance { best = (code, score) }
        }
        return best?.code
    }

    private static func looksLikeYear(_ code: String) -> Bool {
        guard code.count == 4, let n = Int(code) else { return false }
        return (1990...2099).contains(n)
    }
}
