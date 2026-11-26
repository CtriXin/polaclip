import CryptoKit
import Foundation

// PolaClip iOS 常驻库 — pure rules (Foundation + CryptoKit only, no UI, no storage, no network).
// MAIN APP TARGET ONLY (see PinboardModel.swift). Exercised by `ios/tests/PinboardTests.swift`.

// MARK: - 备注名 (secret remark title)

/// The remark of a secret is shown in clear on the card, so it must never carry the secret itself.
enum PinboardRemark {
    static let maxLength = 40
    static let warning = "备注名会明文显示，请不要把密钥本身写进来"

    enum Verdict: Equatable {
        case ok(String)
        case empty
        /// The remark equals, contains, or is a recognisable fragment of the secret value.
        case leaksSecret

        var message: String? {
            switch self {
            case .ok: return nil
            case .empty: return "请填写备注名"
            case .leaksSecret: return "备注名不能包含密钥本身或其片段（它会明文显示）"
            }
        }
    }

    /// One line, trimmed, at most `maxLength` characters.
    static func clean(_ raw: String) -> String {
        let line = raw.components(separatedBy: .newlines).first { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? ""
        return String(line.trimmingCharacters(in: .whitespaces).prefix(maxLength))
    }

    static func validate(_ raw: String, secret: String) -> Verdict {
        let title = clean(raw)
        guard !title.isEmpty else { return .empty }
        return leaks(title: title, secret: secret) ? .leaksSecret : .ok(title)
    }

    /// True when `title` would expose `secret`:
    ///  1. it equals or contains the whole value (case-insensitive, ignoring surrounding whitespace);
    ///  2. it contains one of the value's key-like tokens (≥ 8 characters with both a letter and a digit);
    ///  3. one of its own words is a key-like fragment (≥ 6 characters, letter + digit) cut out of the value.
    static func leaks(title rawTitle: String, secret rawSecret: String) -> Bool {
        let title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let secret = rawSecret.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !title.isEmpty, !secret.isEmpty else { return false }
        if title == secret || title.contains(secret) { return true }
        let tokens = secret.components(separatedBy: .whitespacesAndNewlines).filter { $0.count >= 8 && keyLike($0) }
        if tokens.contains(where: { title.contains($0) }) { return true }
        let fragments = title.components(separatedBy: .whitespacesAndNewlines).filter { $0.count >= 6 && keyLike($0) }
        return fragments.contains { secret.contains($0) }
    }

    private static func keyLike(_ s: String) -> Bool {
        s.rangeOfCharacter(from: .decimalDigits) != nil && s.rangeOfCharacter(from: .letters) != nil
    }

    /// Default remark for a secret: carries nothing of the value (not even its length), auto-numbered so two
    /// entries never share a name.
    static func suggestedSecretTitle(source: String?, existingTitles: [String]) -> String {
        let base: String = {
            let s = clean(source ?? "")
            return s.isEmpty ? "密钥" : "\(String(s.prefix(maxLength - 8))) 密钥"
        }()
        let taken = Set(existingTitles)
        var n = 1
        while taken.contains("\(base) \(n)") { n += 1 }
        return "\(base) \(n)"
    }

    /// Default title for ordinary text: the link's host, else the first line.
    static func suggestedTitle(text: String, source: String?) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://"),
           !trimmed.contains(" "), let host = URL(string: trimmed)?.host, !host.isEmpty {
            return clean(host.hasPrefix("www.") ? String(host.dropFirst(4)) : host)
        }
        let line = clean(String(trimmed.prefix(200)))
        if !line.isEmpty { return String(line.prefix(24)) }
        let s = clean(source ?? "")
        return s.isEmpty ? "常驻条目" : s
    }
}

// MARK: - 复制密钥前的验证 (biometric grace window)

enum PinboardAuthMode: String, CaseIterable, Identifiable {
    case always
    case grace
    case never

    static let `default`: PinboardAuthMode = .grace
    static let prefKey = "polaclip.pinboard.authMode"
    var id: String { rawValue }

    var title: String {
        switch self {
        case .always: return "每次验证"
        case .grace: return "5 分钟内免验证（默认）"
        case .never: return "免验证"
        }
    }

    var detail: String {
        switch self {
        case .always: return "每次复制密钥都要通过 Face ID / Touch ID 或锁屏密码。"
        case .grace: return "验证一次后 5 分钟内复制密钥不再询问；App 重启后需要重新验证。"
        case .never: return "复制密钥不做任何验证，拿到已解锁手机的人都能复制。"
        }
    }
}

/// What the device can authenticate with.
enum PinboardAuthCapability: Equatable {
    case biometrics
    /// No Face ID / Touch ID enrolled, but a device passcode exists.
    case passcodeOnly
    /// No passcode at all: there is nothing to verify against.
    case none
}

/// The decision logic behind "copy a secret", free of LocalAuthentication so it can be unit-tested.
struct PinboardAuthGate: Equatable {
    static let graceWindow: TimeInterval = 5 * 60

    enum Decision: Equatable {
        /// Copy straight away.
        case allow
        /// Ask Face ID / Touch ID / passcode first.
        case authenticate
        /// The device has no passcode, so verification is impossible; copy, and tell the user why.
        case allowUnprotected
    }

    var mode: PinboardAuthMode
    private(set) var lastSuccess: Date?

    init(mode: PinboardAuthMode = .default, lastSuccess: Date? = nil) {
        self.mode = mode
        self.lastSuccess = lastSuccess
    }

    /// `fresh` ignores the grace window (used by 显影, which puts plaintext on screen).
    func decision(now: Date, capability: PinboardAuthCapability, fresh: Bool = false) -> Decision {
        if mode == .never && !fresh { return .allow }
        if capability == .none { return .allowUnprotected }
        if mode == .grace, !fresh, withinGrace(now: now) { return .allow }
        return .authenticate
    }

    func withinGrace(now: Date) -> Bool {
        guard let last = lastSuccess else { return false }
        let age = now.timeIntervalSince(last)
        // A clock that moved backwards never extends the window.
        return age >= 0 && age < Self.graceWindow
    }

    mutating func recordSuccess(now: Date) { lastSuccess = now }
    /// Drops the window (mode change, vault erase, app relaunch).
    mutating func invalidate() { lastSuccess = nil }
}

// MARK: - 保留策略 (retention)

enum PinboardRetentionPolicy: String, CaseIterable, Identifiable {
    case keep
    case clearOnLaunch
    case clearOnUpgrade

    static let `default`: PinboardRetentionPolicy = .keep
    static let prefKey = "polaclip.pinboard.retention"
    static let lastBuildKey = "polaclip.pinboard.lastBuild"
    var id: String { rawValue }

    var title: String {
        switch self {
        case .keep: return "保留（默认）"
        case .clearOnLaunch: return "每次启动清空"
        case .clearOnUpgrade: return "版本升级后清空（高敏模式）"
        }
    }

    var detail: String {
        switch self {
        case .keep: return "重启、升级都保留常驻库。"
        case .clearOnLaunch: return "每次冷启动 PolaClip 时，在读取之前先擦除本机常驻库（含备份与密钥）。"
        case .clearOnUpgrade: return "检测到 Build 号变化时，在读取之前先擦除本机常驻库（含备份与密钥）。"
        }
    }
}

enum PinboardRetention {
    /// Whether the local vault must be erased at launch, BEFORE it is loaded.
    /// `lastBuild == nil` (first launch, or the first launch after the policy was introduced) never erases.
    static func shouldEraseAtLaunch(policy: PinboardRetentionPolicy, lastBuild: String?, currentBuild: String) -> Bool {
        switch policy {
        case .keep: return false
        case .clearOnLaunch: return true
        case .clearOnUpgrade:
            guard let lastBuild, !lastBuild.isEmpty else { return false }
            return lastBuild != currentBuild
        }
    }
}

// MARK: - 一键复制不回环 (never echo a concealed copy back into sync)

/// Remembers (by SHA-256 only) what 一键复制 just put on the pasteboard, so 「发送剪贴板」 can refuse to send
/// it to other devices while it is still there. Holds no plaintext.
struct PinboardCopyGuard {
    private var digest: Data?
    private var expires: Date?

    private static func hash(_ text: String) -> Data { Data(SHA256.hash(data: Data(text.utf8))) }

    mutating func remember(_ text: String, now: Date, ttl: TimeInterval) {
        digest = Self.hash(text)
        expires = now.addingTimeInterval(ttl)
    }

    func isConcealedEcho(_ text: String?, now: Date) -> Bool {
        guard let text, let digest, let expires, now < expires else { return false }
        return Self.hash(text) == digest
    }

    mutating func clear() { digest = nil; expires = nil }
}

// MARK: - Copy feedback

enum PinboardCopy {
    /// How long a copied secret stays on the pasteboard.
    static let concealedTTL: TimeInterval = 60

    static func concealedToast(title: String) -> String { "已复制「\(title)」· 60 秒后清除" }
    static func plainToast(title: String) -> String { "已复制「\(title)」" }
}
