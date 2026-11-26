import Foundation

/// Pure (Foundation-only) privacy rules shared by the app, keyboard, share extension and the host-side tests
/// (`ios/tests/run-tests.sh`). Nothing here touches the network, the pasteboard or storage, and nothing here
/// holds key material (the keyboard extension compiles this file).
enum PolaClipSecurity {
    /// The ONLY thing ever shown in place of a secret: fixed, so no character, prefix / suffix or length leaks.
    static let fullMask = "CONFIDENTIAL · ••••••••"
    /// How long a copied sensitive value / one-time code may stay on the pasteboard.
    static let sensitivePasteboardTTL: TimeInterval = 60

    /// Password / API key / token heuristic (kept in line with Android `SecretDetector`).
    static func looksSecret(_ text: String?) -> Bool {
        guard let t = text?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return false }
        if t.contains("-----BEGIN") && t.contains("PRIVATE KEY") { return true }
        let known = [
            #"\bAKIA[0-9A-Z]{16}\b"#, #"\bgh[pousr]_[A-Za-z0-9]{30,}\b"#, #"\bsk-[A-Za-z0-9_-]{16,}"#,
            #"\bxox[abprs]-[A-Za-z0-9-]{10,}"#, #"\beyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}"#,
            #"(?i)bearer\s+[A-Za-z0-9._~+/=-]{16,}"#,
            #"(?i)(password|passwd|pwd|secret|token|api[_-]?key|密码|口令|密钥)\s*[:=：]\s*\S{4,}"#,
        ]
        // Scan the complete string. Regex matching is linear for these bounded patterns and avoids
        // skipping a credential that appears after a long note prefix.
        if known.contains(where: { t.range(of: $0, options: .regularExpression) != nil }) { return true }
        guard t.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { return false }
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
