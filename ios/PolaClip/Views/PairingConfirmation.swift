import SwiftUI

/// A parsed pairing (either E2EE blind relay room or classic LAN hub) waiting for the user's explicit OK.
/// Nothing is applied before 「确认配对」.
struct PendingPairing: Identifiable, Equatable {
    enum Payload: Equatable {
        case hub(PolaClipPairing)
        case e2ee(PolaClipRelayCrypto.RoomConfig)
    }

    let id = UUID()
    let raw: String
    let payload: Payload

    var summaryTarget: String {
        switch payload {
        case .hub(let p): return p.hub
        case .e2ee(let cfg): return "E2EE 房间 \(cfg.roomPrefix)…（\(cfg.relay)）"
        }
    }
}

/// What an incoming pairing payload (deep link, QR, paste) turned out to be.
enum PairingIntake {
    case pending(PendingPairing)
    case notice(String)

    static func evaluate(_ raw: String) -> PairingIntake {
        if let cfg = PolaClipRelayCrypto.parsePairingURI(raw) {
            return .pending(PendingPairing(raw: raw, payload: .e2ee(cfg)))
        }
        if PolaClipPairing.isE2EEInvite(raw) {
            return .notice("E2EE 房间配对码格式不完整，请重新复制完整的 polaclip://e2ee?... 链接。")
        }
        if raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("polaclip://v3/") {
            return .notice("检测到 Protocol v3 链接，当前移动端请使用 E2EE 房间链接（polaclip://e2ee）或局域网配对码。")
        }
        guard let p = PolaClipPairing.parse(raw) else { return .notice("无法识别的配对内容") }
        return .pending(PendingPairing(raw: raw, payload: .hub(p)))
    }
}

private struct PairingConfirmationModifier: ViewModifier {
    @Binding var pending: PendingPairing?
    @ObservedObject var sync: PolaClipSyncClient
    var onResult: (Bool, String) -> Void

    func body(content: Content) -> some View {
        content.alert(
            alertTitle,
            isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
            presenting: pending
        ) { p in
            Button("确认配对") {
                let ok: Bool
                switch p.payload {
                case .hub: ok = sync.pair(from: p.raw)
                case .e2ee(let cfg): ok = sync.pairE2EE(cfg)
                }
                let label = p.summaryTarget
                pending = nil
                onResult(ok, label)
            }
            Button("取消", role: .cancel) {
                let label = p.summaryTarget
                pending = nil
                onResult(false, label)
            }
        } message: { p in
            switch p.payload {
            case .hub(let hub):
                Text(PolaClipSecurity.confirmMessage(
                    hubs: hub.hub,
                    currentHubs: sync.currentConnectionSummary,
                    currentlyPaired: sync.isPaired
                ))
            case .e2ee(let cfg):
                Text(PolaClipRelayCrypto.confirmMessage(
                    for: cfg,
                    currentSummary: sync.currentConnectionSummary,
                    currentlyPaired: sync.isPaired
                ))
            }
        }
    }

    private var alertTitle: String {
        if case .e2ee = pending?.payload { return "加入端到端加密房间？" }
        return "确认配对到同步主机？"
    }
}

extension View {
    /// Shows the full hub / relay URL, plaintext-HTTP warning and 「将替换现有配对」 before any pairing is applied.
    func pairingConfirmation(
        _ pending: Binding<PendingPairing?>,
        sync: PolaClipSyncClient,
        onResult: @escaping (Bool, String) -> Void = { _, _ in }
    ) -> some View {
        modifier(PairingConfirmationModifier(pending: pending, sync: sync, onResult: onResult))
    }
}
