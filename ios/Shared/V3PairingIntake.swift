import Foundation

/// A v3 join target waiting for the user's explicit OK (PROTOCOL_V3 §8.2).
/// Nothing is contacted before 「确认」.
struct PendingPairing: Identifiable, Equatable {
    enum Payload: Equatable {
        case invite(V3.PairURI)
        case lanHost(name: String, base: String)
    }

    let id = UUID()
    let payload: Payload

    var summaryTarget: String {
        switch payload {
        case .invite(let u): return u.name.isEmpty ? (u.via == .relay ? u.relay : u.hub) : u.name
        case .lanHost(let name, _): return name
        }
    }

    var target: V3SyncEngine.JoinTarget {
        switch payload {
        case .invite(let u): return .uri(u)
        case .lanHost(let name, let base): return .lanHost(base: base, name: name)
        }
    }
}

/// What an incoming payload (deep link, QR, paste) turned out to be.
enum PairingIntake: Equatable {
    case pending(PendingPairing)
    case notice(String)
    /// Other external deep links (`polaclip://open`, …) MUST NOT trigger anything (§8.2-4).
    case ignore

    static let legacyNotice = "该配对码来自旧版本，请把电脑上的 PolaClip 更新到最新版后重新打开「添加设备」"

    private static let stripSet = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'<>`"))

    static func evaluate(_ raw: String, now: Int64 = Int64(Date().timeIntervalSince1970)) -> PairingIntake {
        let s = raw.trimmingCharacters(in: stripSet)
        if let u = V3.PairURI.parse(s) {
            if u.exp < now { return .notice(V3SyncEngine.expiredInvite) }
            return .pending(PendingPairing(payload: .invite(u)))
        }
        let lower = s.lowercased()
        if lower.hasPrefix("polaclip://v3/") { return .notice("配对链接不完整或已被修改，请重新扫码") }
        if isLegacyPairing(lower) { return .notice(legacyNotice) }
        if lower.hasPrefix("polaclip://") { return .ignore }
        return .notice("无法识别的配对内容")
    }

    /// v2 `polaclip://pair`, v2.1 `polaclip://e2ee`, base64-JSON `polaclip://…`, Clipline `clipsync://`,
    /// hub `#pair=` links and raw `{"hub","token"}` JSON — all withdrawn (§8.1).
    static func isLegacyPairing(_ lower: String) -> Bool {
        if lower.hasPrefix("clipsync://") || lower.hasPrefix("polaclip://pair") || lower.hasPrefix("polaclip://e2ee") { return true }
        if lower.hasPrefix("polaclip://") {
            let rest = lower.dropFirst("polaclip://".count)
            return rest.count >= 16 && !rest.contains("/") && !rest.contains("?")   // base64 JSON form
        }
        if lower.hasPrefix("{") && lower.contains("\"token\"") { return true }
        // v2 "http://host:8765 <token>" (space / newline separated)
        let parts = lower.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" || $0 == "\r" })
        if parts.count == 2, parts[0].hasPrefix("http://") || parts[0].hasPrefix("https://") { return true }
        return (lower.hasPrefix("http://") || lower.hasPrefix("https://")) && (lower.contains("#pair=") || lower.contains("?pair="))
    }
}

/// PROTOCOL_V3 §8.2-2 confirmation copy (kept out of `PolaClipSecurity.swift`,
/// which the keyboard extension compiles, because it needs the v3 types).
extension PolaClipSecurity {
    static let plainHTTPWarning = "⚠ 此地址是明文 HTTP：剪贴板内容仍是端到端加密的，但请确认这是你自己的网络。"
    static let replaceWarning = "⚠ 将替换当前配对（原组的密钥会被删除）。"
    static let sasHint = "确认后本机会显示 6 位校验码，请在电脑上输入它完成配对。若非你本人发起，请点取消。"

    /// PROTOCOL_V3 §8.2-2: what every invite entry point (deep link, QR, paste) shows before anything happens.
    static func confirmMessage(invite u: V3.PairURI, now: Int64, currentlyPaired: Bool) -> String {
        var s = "传输方式：" + (u.via == .relay ? "中继（跨网络）" : "局域网直连") + "\n"
        s += "主机名称：\(u.name.isEmpty ? "（未提供）" : u.name)（由链接提供，未验证）\n"
        let address = u.via == .relay ? u.relay : u.hub
        if u.via == .relay {
            s += "中继地址（完整）：\n\(u.relay)\n房间：\(u.room.prefix(8))…\n"
        } else {
            s += "主机地址（完整）：\n\(u.hub)\n"
        }
        s += "剩余有效时间：\(max(0, u.exp - now)) 秒\n\n"
        if isPlainHTTP(address) { s += plainHTTPWarning + "\n\n" }
        if currentlyPaired { s += replaceWarning + "\n\n" }
        return s + sasHint
    }

    /// Same requirements for a LAN host picked from the Bonjour list (`mode = "lan"`).
    static func confirmMessage(lanHost name: String, base: String, currentlyPaired: Bool) -> String {
        var s = "传输方式：局域网直连\n主机名称：\(name)（由局域网广播提供，未验证）\n主机地址（完整）：\n\(base)\n\n"
        if isPlainHTTP(base) { s += plainHTTPWarning + "\n\n" }
        if currentlyPaired { s += replaceWarning + "\n\n" }
        return s + sasHint
    }
}
