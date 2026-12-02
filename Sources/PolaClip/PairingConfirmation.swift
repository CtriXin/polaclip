import AppKit

/// What an incoming `polaclip://v3/pair?…` link would do, spelled out for
/// the mandatory confirmation dialog (§8.2). A link is never applied
/// silently. The invite token is never part of the text shown. v1 / v2 /
/// v2.1 links (`polaclip://pair`, `polaclip://e2ee`, base64, `clipsync://`)
/// are not accepted at all (§8.1).
struct PairingConfirmationSummary: Equatable {
    static var legacyNotice: String { L10n.tr("该配对码来自旧版本，请在主机上用新版 PolaClip 重新打开「添加设备」") }
    static var replaceNotice: String { L10n.tr("将替换当前配对（原组的密钥会被删除）") }

    let uri: V3.PairURI
    /// The hub or relay address the pairing would talk to.
    let target: String
    let isPlaintextHTTP: Bool
    let replacesExisting: Bool
    let secondsLeft: Int64

    init?(raw: String, alreadyConfigured: Bool, now: Date = Date()) {
        guard case .v3(let u) = CrossSync.checkPairingLink(raw) else { return nil }
        uri = u
        target = u.via == .relay ? L10n.fmt("%@（房间 %@…）", String(describing: u.relay), String(describing: u.room.prefix(8))) : u.hub
        isPlaintextHTTP = (u.via == .relay ? u.relay : u.hub).lowercased().hasPrefix("http://")
        replacesExisting = alreadyConfigured
        secondsLeft = max(0, u.exp - Int64(now.timeIntervalSince1970))
    }

    var title: String { L10n.fmt("加入「%@」的同步组？", String(describing: uri.name.isEmpty ? L10n.tr("未命名主机") : uri.name)) }

    var lines: [String] {
        var out = [
            L10n.fmt("方式：%@", String(describing: uri.via == .relay ? L10n.tr("☁️ E2EE 加密中继") : L10n.tr("⚡ 局域网直连"))),
            L10n.fmt("主机名：%@（由链接提供，未验证）", String(describing: uri.name)),
            L10n.fmt("地址：%@", String(describing: target)),
            L10n.tr("🔒 端到端加密：内容只有组内设备能解密"),
        ]
        if isPlaintextHTTP {
            out.append(L10n.tr("⚠️ 使用 http://：内容仍是密文，但请确认这是你自己的网络。"))
        }
        out.append(secondsLeft > 0 ? L10n.fmt("剩余有效时间：约 %@ 秒", String(describing: secondsLeft)) : L10n.tr("⚠️ 该配对链接已过期"))
        if replacesExisting { out.append(Self.replaceNotice) }
        out.append(L10n.tr("确认后本机会显示 6 位校验码，请在主机上输入它完成配对。"))
        return out
    }

    var informativeText: String { lines.joined(separator: "\n") }
}

@MainActor
enum PairingConfirmation {
    /// Shows the dialog; true only when the user clicks 「确认」.
    /// Cancel is the default button, so a stray Return never pairs.
    static func confirm(_ summary: PairingConfirmationSummary) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = summary.isPlaintextHTTP || summary.replacesExisting ? .critical : .warning
        alert.messageText = summary.title
        alert.informativeText = summary.informativeText
        let ok = alert.addButton(withTitle: summary.replacesExisting ? L10n.tr("确认替换并配对") : L10n.tr("确认并配对"))
        let cancel = alert.addButton(withTitle: L10n.tr("取消"))
        ok.keyEquivalent = ""
        cancel.keyEquivalent = "\r"
        alert.window.sharingType = PolaSettings.shared.windowSharingType
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn
    }
}
