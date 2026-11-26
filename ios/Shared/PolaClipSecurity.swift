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
        guard (20...256).contains(t.count), t.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              !t.lowercased().hasPrefix("http://"), !t.lowercased().hasPrefix("https://"), !t.contains("/") else { return false }
        return t.rangeOfCharacter(from: .decimalDigits) != nil && t.rangeOfCharacter(from: .letters) != nil
    }

    /// Display-safe text: the fixed mask for a secret, the text otherwise.
    static func displayText(_ text: String?) -> String { looksSecret(text) ? fullMask : (text ?? "") }

    static func isPlainHTTP(_ url: String) -> Bool { url.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("http://") }
}
