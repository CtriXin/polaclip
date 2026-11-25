import AppKit

/// What an incoming pairing link (`polaclip://pair?…`, `polaclip://e2ee?…`,
/// `polaclip://<base64>`, `clipsync://…`) would do, spelled out for the
/// confirmation dialog (A1). A link is never applied silently: whoever made
/// it would otherwise receive everything this Mac copies from then on.
/// Pure and testable; the secrets (token, room auth, end-to-end key) are
/// never part of the text shown.
struct PairingConfirmationSummary: Equatable {
    /// The hub, or the relay plus room, the clips would go to.
    let target: String
    let isE2EE: Bool
    /// The transport is plain `http://` (unencrypted on the wire).
    let isPlaintextHTTP: Bool
    /// This Mac already has a pairing that would be replaced.
    let replacesExisting: Bool

    static let replaceNotice = "确认后将替换本机现有的同步配对并开启同步"

    init?(raw: String, alreadyConfigured: Bool) {
        if let room = RelayCrypto.parsePairingURI(raw) {
            target = "\(room.relay)（房间 \(room.roomID)）"
            isE2EE = true
            isPlaintextHTTP = room.relay.lowercased().hasPrefix("http://")
        } else if let parsed = CrossSync.parsePairing(raw) {
            target = parsed.hub
            isE2EE = false
            isPlaintextHTTP = !parsed.hub.lowercased().hasPrefix("https://")
        } else {
            return nil
        }
        replacesExisting = alreadyConfigured
    }

    var title: String { isE2EE ? "加入 E2EE 同步房间？" : "连接到这个同步 Hub？" }

    var badge: String { isE2EE ? "🔒 端到端加密（E2EE）" : "⚠️ 明文同步（无端到端加密）" }

    /// The dialog body, one point per line.
    var lines: [String] {
        var out = ["目标地址：\(target)", badge]
        if isPlaintextHTTP {
            out.append(isE2EE
                ? "⚠️ 连接使用 http://（传输未加密）：内容仍是密文，但连接元数据可被同网络的人看到。"
                : "⚠️ 使用 http:// 未加密传输：同一网络中的他人可能看到同步内容与 Token。")
        }
        out.append(replacesExisting ? Self.replaceNotice
                   : "确认后将开启同步，之后本机复制的内容会发送到上述地址。")
        out.append("只有在你自己生成了这个链接、或确认来源可信时才继续。")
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
        let ok = alert.addButton(withTitle: summary.replacesExisting ? "确认替换并开启" : "确认并开启同步")
        let cancel = alert.addButton(withTitle: "取消")
        ok.keyEquivalent = ""
        cancel.keyEquivalent = "\r"
        alert.window.sharingType = PolaSettings.shared.windowSharingType
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn
    }
}
