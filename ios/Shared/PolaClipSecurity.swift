import Foundation

/// Pure (Foundation-only) privacy rules shared by the app, keyboard, share extension and the host-side tests
/// (`ios/tests/run-tests.sh`). Nothing here touches the network, the pasteboard or storage.
enum PolaClipSecurity {
    /// The ONLY thing ever shown in place of a secret: fixed, so no character, prefix / suffix or length leaks.
    static let fullMask = "CONFIDENTIAL · ••••••••"
    /// How long a copied pairing code / one-time code may stay on the pasteboard.
    static let sensitivePasteboardTTL: TimeInterval = 60
    /// How long 「显示」 reveals the pairing code before it is masked again.
    static let pairingRevealSeconds: TimeInterval = 10

    /// Password / API key / token heuristic (kept in line with Android `SecretDetector`).
    static func looksSecret(_ text: String?) -> Bool {
        guard let t = text?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty, t.count <= 4096 else { return false }
        if t.contains("-----BEGIN") && t.contains("PRIVATE KEY") { return true }
        let known = [
            #"\bAKIA[0-9A-Z]{16}\b"#, #"\bgh[pousr]_[A-Za-z0-9]{30,}\b"#, #"\bsk-[A-Za-z0-9_-]{16,}"#,
            #"\bxox[abprs]-[A-Za-z0-9-]{10,}"#, #"\beyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}"#,
            #"(?i)bearer\s+[A-Za-z0-9._~+/=-]{16,}"#,
            #"(?i)(password|passwd|pwd|secret|token|api[_-]?key|密码|口令|密钥)\s*[:=：]\s*\S{4,}"#,
        ]
        if known.contains(where: { t.range(of: $0, options: .regularExpression) != nil }) { return true }
        guard (20...256).contains(t.count), t.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              !t.lowercased().hasPrefix("http://"), !t.lowercased().hasPrefix("https://"), !t.contains("/") else { return false }
        return t.rangeOfCharacter(from: .decimalDigits) != nil && t.rangeOfCharacter(from: .letters) != nil
    }

    /// Display-safe text: the fixed mask for a secret, the text otherwise.
    static func displayText(_ text: String?) -> String { looksSecret(text) ? fullMask : (text ?? "") }

    static func isPlainHTTP(_ hubs: String) -> Bool {
        hubs.split(separator: ",").contains { $0.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("http://") }
    }

    /// The confirmation every pairing entry point shows (same wording as Android `PairingParser.confirmMessage`).
    static func confirmMessage(hubs: String, currentHubs: String, currentlyPaired: Bool) -> String {
        var s = "目标 Hub 地址（完整）：\n" + hubs.replacingOccurrences(of: ",", with: "\n") + "\n\n"
        if isPlainHTTP(hubs) {
            s += "⚠ 此地址是明文 HTTP（未加密）：同一网络上的其他人可能看到剪贴板内容和 Token。仅在可信的局域网 / Tailscale 内确认。\n\n"
        }
        if currentlyPaired {
            s += "⚠ 将替换现有配对"
            if !currentHubs.isEmpty && currentHubs != hubs { s += "（当前：" + currentHubs.replacingOccurrences(of: ",", with: "、") + "）" }
            s += "。\n\n"
        }
        s += "确认后，本机的剪贴板内容将同步到此服务器。若非您本人发起，请点取消。"
        return s
    }

    /// Echo-only de-duplication of hub frames: a frame is dropped only when it repeats the immediately previous
    /// one within `window` (a reconnect replay), or is content this phone itself just sent / copied. A → B → A is
    /// shown again (the old 15 s "any hash" window swallowed the second A).
    struct EchoGuard {
        static let window: TimeInterval = 15
        private(set) var lastInbound = ""
        private var lastInboundAt = Date.distantPast
        private(set) var ownHash = ""
        private var ownAt = Date.distantPast

        mutating func noteOwn(_ hash: String, at now: Date = Date()) {
            guard !hash.isEmpty else { return }
            ownHash = hash
            ownAt = now
        }

        mutating func acceptInbound(_ hash: String?, at now: Date = Date()) -> Bool {
            guard let hash, !hash.isEmpty else { return true }
            if hash == ownHash && now.timeIntervalSince(ownAt) <= Self.window { return false }
            if hash == lastInbound && now.timeIntervalSince(lastInboundAt) <= Self.window { return false }
            lastInbound = hash
            lastInboundAt = now
            return true
        }

        mutating func reset() { self = EchoGuard() }
    }

    /// `ready.instance_id` bookkeeping: true when the hub restarted (ids renumbered) and cursors must be dropped.
    static func instanceChanged(known: String?, received: String?) -> Bool {
        guard let received, !received.isEmpty, let known, !known.isEmpty else { return false }
        return known != received
    }

    /// Hub answers that mean "this pairing is dead, stop reconnecting".
    static func isAuthFailure(status: Int) -> Bool { status == 401 }
}
