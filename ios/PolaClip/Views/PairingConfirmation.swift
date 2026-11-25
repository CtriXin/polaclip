import SwiftUI
import UIKit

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
/// Rendered as a tactile Polaroid confirmation card: giant vermilion digits, film
/// perforations, a chin dash, a live waiting spinner and success / error haptics.
struct JoinProgressSheet: View {
    @ObservedObject var sync: PolaClipSyncClient

    var body: some View {
        VStack(spacing: 20) {
            Capsule().fill(PolaTheme.hairline).frame(width: 40, height: 5).padding(.top, 10)

            ZStack {
                Circle()
                    .fill(PolaTheme.coral.opacity(0.12))
                    .frame(width: 64, height: 64)
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(PolaTheme.coral)
            }

            if let sas = sync.joinerSAS {
                Text("请在电脑上输入校验码")
                    .font(.title3.weight(.bold))
                    .foregroundStyle(PolaTheme.ink)

                sasCard(sas)
                    .padding(.horizontal, 22)

                stepGuide
                    .padding(.horizontal, 26)

                Text("这 6 位数字只用于本次配对，由本机与电脑的会话密钥算出，不要发给别人。电脑上连续输错 3 次会自动关闭配对窗口。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 30)

                waitingPill
            } else {
                ProgressView()
                    .controlSize(.large)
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
                    .background(PolaTheme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(PolaTheme.hairline, lineWidth: 1))
                    .foregroundStyle(PolaTheme.ink)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 22)
            .padding(.bottom, 18)
        }
        .frame(maxWidth: .infinity)
        .background(PolaTheme.paper.ignoresSafeArea())
        .interactiveDismissDisabled(sync.joinerSAS != nil)
        .onChange(of: sync.joinerSAS != nil) { _, shown in
            // The digits "developed" on the Polaroid — a tactile bump.
            if shown { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
        }
        .onChange(of: sync.joinActive) { _, active in
            // Sheet dismisses when join finishes: success / error haptic, silent on cancel.
            guard !active else { return }
            if sync.isPaired {
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            } else if sync.joinStatus != nil {
                UINotificationFeedbackGenerator().notificationOccurred(.error)
            }
        }
    }

    /// Giant monospaced `123 456` in Polaroid vermilion on a photo-print card with
    /// film perforations and the single #FF5A36 chin dash.
    private func sasCard(_ sas: String) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                FilmPerforations(color: PolaTheme.coral, count: 4)
                    .padding(.leading, 2)
                Spacer(minLength: 0)
                Text(V3.formatSAS(sas))
                    .font(.system(size: 52, weight: .black, design: .monospaced))
                    .kerning(5)
                    .foregroundStyle(PolaTheme.coral)
                    .textSelection(.disabled)
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)
                    .accessibilityLabel(Text(sas.map(String.init).joined(separator: " ")))
                Spacer(minLength: 0)
                Color.clear.frame(width: 18, height: 1) // balances the perforation column
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 18)
            .background(PolaTheme.paper.opacity(0.6), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .padding(10)

            HStack {
                Text("POLACLIP · SAS")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .tracking(2.5)
                    .foregroundStyle(.secondary)
                Spacer()
                PolaColorStripe(segmentWidth: 12, height: 3.5)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 13)
        }
        .background(PolaTheme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(PolaTheme.coral.opacity(0.30), lineWidth: 1))
        .shadow(color: .black.opacity(0.10), radius: 16, y: 8)
    }

    /// Clear 3-step guidance for the remaining pairing ritual.
    private var stepGuide: some View {
        HStack(spacing: 6) {
            stepChip("1", title: "打开电脑「添加设备」")
            Image(systemName: "arrow.right")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.tertiary)
            stepChip("2", title: "输入上方校验码")
            Image(systemName: "arrow.right")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.tertiary)
            stepChip("3", title: "自动加密入组")
        }
    }

    private func stepChip(_ n: String, title: String) -> some View {
        HStack(spacing: 6) {
            Text(n)
                .font(.system(size: 10, weight: .black, design: .rounded))
                .foregroundStyle(.white)
                .frame(width: 16, height: 16)
                .background(PolaTheme.coral, in: Circle())
            Text(title)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(PolaTheme.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity)
    }

    /// Live spinner: stays on screen until the desktop confirms or the window closes.
    private var waitingPill: some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
                .tint(PolaTheme.coral)
            Text("等待电脑端输入校验码确认…")
                .font(.caption.weight(.semibold))
                .foregroundStyle(PolaTheme.ink.opacity(0.8))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(PolaTheme.card, in: Capsule())
        .overlay(Capsule().strokeBorder(PolaTheme.hairline, lineWidth: 1))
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
