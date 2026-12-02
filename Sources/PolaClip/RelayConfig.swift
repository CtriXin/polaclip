import Foundation

/// PROTOCOL_V3 §16.1: the one and only default relay URL on macOS.
/// It points at the built-in best-effort public relay (ciphertext-only); every
/// other piece of code (Settings, pairing, tests) refers to this constant.
enum RelayConfig {
    static let defaultRelayURL = "https://polaclip.evilsngx.ccwu.cc"

    /// Placeholder shown in the relay field and used in examples (§9.1).
    static let exampleRelayURL = "https://relay.example.com"

    /// Copy shown wherever a relay is needed but none is configured (§11.1).
    static var missingRelayNotice: String { L10n.tr("需要填写中继地址") }

    /// §11.1 precedence: grant / QR `relay` > user setting > default constant.
    /// Returns a normalized base (no trailing slash) or "" when none is usable.
    static func effectiveRelay(grant: String?, user: String?, fallback: String = defaultRelayURL) -> String {
        for candidate in [grant, user, fallback] {
            if let c = candidate, let n = V3.normalizeBase(c) { return n }
        }
        return ""
    }
}
