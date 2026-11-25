import SwiftUI

/// A parsed pairing waiting for the user's explicit OK. Nothing is applied before 「确认配对」.
struct PendingPairing: Identifiable, Equatable {
    let id = UUID()
    let raw: String
    let pairing: PolaClipPairing
}

/// What an incoming pairing payload (deep link, QR, paste) turned out to be.
enum PairingIntake {
    case pending(PendingPairing)
    case notice(String)

    static func evaluate(_ raw: String) -> PairingIntake {
        if PolaClipPairing.isE2EEInvite(raw) {
            return .notice("这是端到端加密中继邀请（polaclip://e2ee），当前 iOS 版本暂不支持，请使用主机配对码或二维码。")
        }
        guard let p = PolaClipPairing.parse(raw) else { return .notice("无法识别的配对内容") }
        return .pending(PendingPairing(raw: raw, pairing: p))
    }
}

private struct PairingConfirmationModifier: ViewModifier {
    @Binding var pending: PendingPairing?
    @ObservedObject var sync: PolaClipSyncClient
    var onResult: (Bool, PolaClipPairing) -> Void

    func body(content: Content) -> some View {
        content.alert("确认配对到同步主机？", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
                      presenting: pending) { p in
            Button("确认配对") {
                let ok = sync.pair(from: p.raw)
                pending = nil
                onResult(ok, p.pairing)
            }
            Button("取消", role: .cancel) {
                pending = nil
                onResult(false, p.pairing)
            }
        } message: { p in
            Text(PolaClipSecurity.confirmMessage(hubs: p.pairing.hub, currentHubs: sync.hubCandidates.joined(separator: ","),
                                                 currentlyPaired: sync.isPaired))
        }
    }
}

extension View {
    /// Shows the full hub URL, a plaintext-HTTP warning and 「将替换现有配对」 before any pairing is applied.
    func pairingConfirmation(_ pending: Binding<PendingPairing?>, sync: PolaClipSyncClient,
                             onResult: @escaping (Bool, PolaClipPairing) -> Void = { _, _ in }) -> some View {
        modifier(PairingConfirmationModifier(pending: pending, sync: sync, onResult: onResult))
    }
}
