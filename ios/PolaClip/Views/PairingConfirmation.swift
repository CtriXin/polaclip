import SwiftUI

private struct PairingConfirmationModifier: ViewModifier {
    @Binding var pending: PendingPairing?
    @ObservedObject var sync: PolaClipSyncClient
    var onResult: (Bool, String) -> Void

    func body(content: Content) -> some View {
        content.alert(
            "加入端到端加密同步组？",
            isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
            presenting: pending
        ) { p in
            Button("确认并显示校验码") {
                let label = p.summaryTarget
                pending = nil
                sync.join(p.target)
                onResult(true, label)
            }
            Button("取消", role: .cancel) {
                let label = p.summaryTarget
                pending = nil
                onResult(false, label)
            }
        } message: { p in
            switch p.payload {
            case .invite(let u):
                Text(PolaClipSecurity.confirmMessage(invite: u, now: Int64(Date().timeIntervalSince1970), currentlyPaired: sync.isPaired))
            case .lanHost(let name, let base):
                Text(PolaClipSecurity.confirmMessage(lanHost: name, base: base, currentlyPaired: sync.isPaired))
            }
        }
    }
}

/// The joiner screen: a large 6-digit SAS for the host to type (§7.3). No copy button (§8.3).
struct JoinProgressSheet: View {
    @ObservedObject var sync: PolaClipSyncClient

    var body: some View {
        VStack(spacing: 22) {
            Capsule().fill(PolaTheme.hairline).frame(width: 40, height: 5).padding(.top, 10)
            Image(systemName: "lock.shield.fill")
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(PolaTheme.emerald)
            if let sas = sync.joinerSAS {
                Text("请在电脑上输入校验码")
                    .font(.title3.weight(.bold))
                    .foregroundStyle(PolaTheme.ink)
                Text(V3.formatSAS(sas))
                    .font(.system(size: 56, weight: .heavy, design: .monospaced))
                    .kerning(4)
                    .foregroundStyle(PolaTheme.ink)
                    .textSelection(.disabled)
                    .accessibilityLabel(Text(sas.map(String.init).joined(separator: " ")))
                    .padding(.vertical, 14)
                    .padding(.horizontal, 22)
                    .background(PolaTheme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(PolaTheme.hairline, lineWidth: 1))
                Text("这 6 位数字只用于本次配对，由本机与电脑的会话密钥算出，不要发给别人。电脑上连续输错 3 次会自动关闭配对窗口。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 28)
                ProgressView().padding(.top, 4)
            } else {
                ProgressView()
                Text(sync.joinStatus ?? "正在连接…")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(PolaTheme.ink)
            }
            Spacer(minLength: 0)
            Button(role: .cancel) {
                sync.cancelJoin()
            } label: {
                Text("取消配对")
                    .font(.subheadline.weight(.bold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .background(PolaTheme.paper, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .foregroundStyle(PolaTheme.ink)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 22)
            .padding(.bottom, 18)
        }
        .frame(maxWidth: .infinity)
        .background(PolaTheme.paper.ignoresSafeArea())
        .interactiveDismissDisabled(sync.joinerSAS != nil)
    }
}

extension View {
    /// Shows via / host name (unverified) / full address / http warning / remaining time /
    /// 「将替换当前配对」 before any join starts (§8.2).
    func pairingConfirmation(
        _ pending: Binding<PendingPairing?>,
        sync: PolaClipSyncClient,
        onResult: @escaping (Bool, String) -> Void = { _, _ in }
    ) -> some View {
        modifier(PairingConfirmationModifier(pending: pending, sync: sync, onResult: onResult))
    }

    /// Presents the SAS screen while a join is in progress.
    func joinProgress(sync: PolaClipSyncClient) -> some View {
        sheet(isPresented: Binding(get: { sync.joinActive }, set: { if !$0 { sync.cancelJoin() } })) {
            JoinProgressSheet(sync: sync)
                .presentationDetents([.medium, .large])
        }
    }
}
