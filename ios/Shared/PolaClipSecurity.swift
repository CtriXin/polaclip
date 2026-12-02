import Foundation

/// Pure (Foundation-only) privacy rules shared by the app, keyboard, share extension and the host-side tests
/// (`ios/tests/run-tests.sh`). Nothing here touches the network, the pasteboard or storage, and nothing here
/// holds key material (the keyboard extension compiles this file).
enum PolaClipSecurity {
    /// The ONLY thing ever shown in place of a secret: fixed, so no character, prefix / suffix or length leaks.
    static let fullMask = "CONFIDENTIAL · ••••••••"
    /// How long a copied sensitive value / one-time code may stay on the pasteboard.
    static let sensitivePasteboardTTL: TimeInterval = 60

    private static func regex(_ pattern: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern, options: .caseInsensitive)
    }

    private static let strongOTP = #"(?:验证码|校验码|动态码|动态密码|确认码|安全码|授权码|登录码|短信码|认证码|驗證碼|\b(?:verification\s*code|security\s*code|confirmation\s*code|login\s*code|sign[-\s]?in\s*code|auth(?:entication|orization)?\s*code|access\s*code|one[-\s]?time\s*(?:password|passcode|code|pin)|passcode|otp|2fa\s*code)\b)"#
    private static let weakOTP = #"(?:\b(?:code|pin)\b|密码)"#
    private static let otpContext = regex(#"登录|登陆|验证|注册|身份|有效期|分钟内有效|请勿泄露|切勿|勿告诉|sign\s*in|log\s*in|login|verify|verification|expires?|valid\s+for|do\s+not\s+share|don't\s+share|never\s+share|account|two[-\s]?factor|2fa"#)
    private static let otpNegativeBefore = regex(#"(?:尾号|末四位|末4位|后四位|卡号|账号|帐号|单号|运单|快递|订单|物流|包裹|邮编|邮政编码|电话|手机|号码|热线|客服|工号|房间|座位|车次|航班|取件码|提货码|取餐号|排队号|金额|余额|消费|支付|ending(?:\s+in)?|card|acct|account\s*(?:no|number|#)|tracking|order|parcel|shipment|zip|postal|postcode|phone|tel|call|ext|room|flight|invoice|ref(?:erence)?|no\.|#)[^0-9\n]{0,6}$"#)
    private static let otpNegativeAfter = regex(#"^\s*(?:年|月|日|号|元|块|分钟|小时|天|次|件|个|人|%|usd|rmb|cny|kg|km|mb|gb)"#)
    private static let weakNegative = regex(#"(?:zip|postal|post|area|country|promo|promotion|coupon|discount|error|status|tracking|order|product|item|sku|bar|qr|source|dial|region|access\s+door|door|gift|referral|invite|voucher|取件|优惠|邀请|兑换|区号|邮政)\s*$"#)
    private static let otpForward = regex("(" + strongOTP + "|" + weakOTP + #")[^0-9\n]{0,16}?(?<![0-9])([0-9]{4,8})(?![0-9])"#)
    private static let otpBackward = regex(#"(?<![0-9])([0-9]{4,8})(?![0-9])[^0-9\n]{0,24}?("# + strongOTP + "|" + weakOTP + ")")

    /// Strict Android-compatible extraction: explicit adjacent OTP language and standalone ASCII digits.
    static func extractOTP(_ text: String?) -> String? {
        guard let text, !text.isEmpty, text.utf16.count <= 600 else { return nil }
        let ns = text as NSString
        let all = NSRange(location: 0, length: ns.length)
        let context = otpContext.firstMatch(in: text, range: all) != nil
        for (pattern, numberGroup, keywordGroup) in [(otpForward, 2, 1), (otpBackward, 1, 2)] {
            for match in pattern.matches(in: text, range: all) {
                let number = match.range(at: numberGroup)
                let keyword = match.range(at: keywordGroup)
                let kw = ns.substring(with: keyword)
                let strong = regex("^(?:" + strongOTP + ")$").firstMatch(in: kw, range: NSRange(location: 0, length: (kw as NSString).length)) != nil
                guard strong || context else { continue }
                let start = number.location, end = NSMaxRange(number)
                let before = ns.substring(with: NSRange(location: max(0, start - 16), length: min(start, 16)))
                let after = ns.substring(with: NSRange(location: end, length: min(12, ns.length - end)))
                guard otpNegativeBefore.firstMatch(in: before, range: NSRange(location: 0, length: (before as NSString).length)) == nil,
                      otpNegativeAfter.firstMatch(in: after, range: NSRange(location: 0, length: (after as NSString).length)) == nil else { continue }
                if !strong {
                    let prefix = ns.substring(with: NSRange(location: max(0, keyword.location - 24), length: min(24, keyword.location)))
                    if weakNegative.firstMatch(in: prefix, range: NSRange(location: 0, length: (prefix as NSString).length)) != nil { continue }
                }
                if start > 0 {
                    let prev = ns.character(at: start - 1)
                    if isASCIILetter(prev) || "./:+*#¥$".utf16.contains(prev) { continue }
                    if prev == 45 {
                        let google = start >= 2 && (65...90).contains(ns.character(at: start - 2))
                            && (start < 3 || !isASCIIAlnum(ns.character(at: start - 3)))
                        if !google { continue }
                    }
                }
                if end < ns.length {
                    let next = ns.character(at: end)
                    if isASCIILetter(next) || "-/*%".utf16.contains(next) { continue }
                    if ".:,".utf16.contains(next), end + 1 < ns.length, (48...57).contains(ns.character(at: end + 1)) { continue }
                }
                return ns.substring(with: number)
            }
        }
        return nil
    }

    private static func isASCIILetter(_ c: UInt16) -> Bool { (65...90).contains(c) || (97...122).contains(c) }
    private static func isASCIIAlnum(_ c: UInt16) -> Bool { isASCIILetter(c) || (48...57).contains(c) }

    /// Returns a single high-confidence value, never an entire bare secret or an ambiguous multi-secret note.
    static func extractSecretValue(_ text: String?) -> String? {
        guard let text else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let patterns = [
            #"(?:\b(?:password|passwd|pwd|secret|token|api[_-]?key)|密码|口令|密钥)["']?\s*[:=：]\s*["']?(?:Bearer\s+)?([^\s"'`,;，；。<>\[\]{}]{4,})"#,
            #"\bBearer\s+([A-Za-z0-9._~+/=-]{16,})"#,
            #"\b(sk-[A-Za-z0-9_-]{16,}|gh[pousr]_[A-Za-z0-9]{30,}|AKIA[0-9A-Z]{16}|eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,})(?![A-Za-z0-9_-])"#,
        ]
        let ns = trimmed as NSString
        var values = Set<String>()
        for pattern in patterns {
            for match in regex(pattern).matches(in: trimmed, range: NSRange(location: 0, length: ns.length)) {
                let value = ns.substring(with: match.range(at: 1))
                guard !["true", "false", "null", "none", "nil", "your_token", "your_password", "****"].contains(value.lowercased()),
                      !value.hasPrefix("<"), !value.contains("://") else { continue }
                values.insert(value)
            }
        }
        guard values.count == 1, let value = values.first, value != trimmed else { return nil }
        return value
    }

    /// Pure HTTP/HTTPS URL (no whitespace, valid host) — aligned with macOS `ClipStore.link(in:)`
    /// and Android `ClipFormat.isLink`, exempt from secret false positives.
    static func isLink(_ text: String?) -> Bool {
        guard let t = text?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return false }
        guard !t.contains(where: \.isWhitespace) else { return false }
        let lower = t.lowercased()
        guard (lower.hasPrefix("http://") || lower.hasPrefix("https://")), t.count > 8 else { return false }
        guard let url = URL(string: t), let host = url.host, !host.isEmpty else { return false }
        return true
    }

    /// Password / API key / token heuristic (kept in line with Android `SecretDetector`).
    static func looksSecret(_ text: String?) -> Bool {
        guard let t = text?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return false }
        if isLink(t) { return false }
        if t.contains("-----BEGIN") && t.contains("PRIVATE KEY") { return true }
        let known = [
            #"\bAKIA[0-9A-Z]{16}\b"#, #"\bgh[pousr]_[A-Za-z0-9]{30,}\b"#, #"\bsk-[A-Za-z0-9_-]{16,}"#,
            #"\bxox[abprs]-[A-Za-z0-9-]{10,}"#, #"\beyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}"#,
            #"(?i)bearer\s+[A-Za-z0-9._~+/=-]{16,}"#,
            #"(?i)(password|passwd|pwd|secret|token|api[_-]?key|密码|口令|密钥)\s*[:=：]\s*\S{4,}"#,
        ]
        // Scan the complete string. Regex matching is linear for these bounded patterns and avoids
        // skipping a credential that appears after a long note prefix.
        if extractSecretValue(t) != nil { return true }
        if known.contains(where: { t.range(of: $0, options: .regularExpression) != nil }) { return true }
        guard t.allSatisfy({ $0.isASCII && !$0.isWhitespace }) else { return false }
        if t.allSatisfy({ $0.isHexDigit || $0 == "-" }) { return false }
        if let colon = t.lastIndex(of: ":") {
            let tail = t[t.index(after: colon)...]
            if tail.count >= 8 && tail.allSatisfy({ $0.isHexDigit || $0 == "-" }) { return false }
        }
        if let range = t.range(of: #"(?i)[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}"#,
                               options: .regularExpression),
           t.distance(from: range.lowerBound, to: range.upperBound) * 2 >= t.count { return false }
        let lower = t.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("www.") || t.contains("://") { return false }
        if t.contains("/") || t.contains("\\") { return false }
        if isLikelyFilenameOrVersion(t) { return false }

        // 8-32 char high-entropy strong password containing all 4 character classes
        // (uppercase + lowercase + digit + symbol).
        if (8...32).contains(t.count), hasAllFourPasswordClasses(t) {
            return true
        }

        guard (20...256).contains(t.count) else { return false }
        return t.rangeOfCharacter(from: .decimalDigits) != nil && t.rangeOfCharacter(from: .letters) != nil
    }

    private static func hasAllFourPasswordClasses(_ s: String) -> Bool {
        guard s.allSatisfy({ $0.isASCII && !$0.isWhitespace }) else { return false }
        var hasUpper = false, hasLower = false, hasDigit = false, hasSymbol = false
        for u in s.unicodeScalars {
            let v = u.value
            if v >= 0x41 && v <= 0x5A { hasUpper = true }
            else if v >= 0x61 && v <= 0x7A { hasLower = true }
            else if v >= 0x30 && v <= 0x39 { hasDigit = true }
            else if v >= 0x21 && v <= 0x7E { hasSymbol = true }
            if hasUpper && hasLower && hasDigit && hasSymbol { return true }
        }
        return false
    }

    private static func isLikelyFilenameOrVersion(_ s: String) -> Bool {
        // Version strings like v1.2.3-RC1, V2.0.1+build.6, Release-1.2.3
        if s.range(of: #"(?i)^(v|ver|version|rel|release|build)?[._-]?\d+\.\d+(\.\d+)?([._+-][A-Za-z0-9._-]+)*$"#,
                   options: .regularExpression) != nil {
            return true
        }
        // Common filenames with extension (e.g. AppIcon_v2-1024.png, PolaClip_v1.swift)
        if s.range(of: #"(?i)^[A-Za-z0-9][A-Za-z0-9._-]*\.(swift|kt|java|py|js|ts|tsx|jsx|go|rs|c|cpp|h|hpp|cs|rb|php|sh|zsh|bash|json|ya?ml|toml|xml|plist|html?|css|scss|md|txt|csv|log|pdf|docx?|xlsx?|pptx?|png|jpe?g|gif|webp|svg|ico|heic|mp4|mov|mp3|wav|zip|tar|gz|7z|rar|dmg|pkg|ipa|apk|exe|msi|deb|rpm|app|xcarchive|xcodeproj|p8|cer|pem|crt|key|db|sqlite|lock|env)$"#,
                   options: .regularExpression) != nil {
            return true
        }
        return false
    }

    /// Display-safe text: the fixed mask for a secret, the text otherwise.
    static func displayText(_ text: String?) -> String { looksSecret(text) ? fullMask : (text ?? "") }

    static func isPlainHTTP(_ url: String) -> Bool { url.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("http://") }
}
