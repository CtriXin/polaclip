import SwiftUI

/// Whether the pairing PIN, QR code and pairing link are shown in Settings
/// (C2). Hidden by default; 「显示配对信息」 reveals them for 60 seconds,
/// then they hide again by themselves. Shared by the PIN and the QR card.
@MainActor
final class PairingRevealState: ObservableObject {
    static let shared = PairingRevealState()
    nonisolated static let lifetime: TimeInterval = 60
    static let maskedPin = "••• •••"
    static var maskedPayload: String { L10n.tr("polaclip://••••••••（已隐藏，点「显示配对信息」查看）") }

    @Published private(set) var revealedUntil: Date?
    private var hideWork: DispatchWorkItem?

    func isRevealed(at now: Date) -> Bool {
        guard let until = revealedUntil else { return false }
        return now < until
    }

    var isRevealed: Bool { isRevealed(at: Date()) }

    func reveal(now: Date = Date(), lifetime: TimeInterval = PairingRevealState.lifetime) {
        revealedUntil = now.addingTimeInterval(lifetime)
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.hide() }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + lifetime, execute: work)
    }

    func hide() {
        hideWork?.cancel()
        hideWork = nil
        revealedUntil = nil
    }
}

/// 「显示配对信息（60 秒后自动隐藏）」 / 「立即隐藏」.
struct PairingRevealButton: View {
    @ObservedObject var reveal: PairingRevealState

    var body: some View {
        if reveal.isRevealed {
            Button(L10n.tr("立即隐藏配对信息")) { reveal.hide() }
                .controlSize(.small)
        } else {
            Button {
                reveal.reveal()
            } label: {
                Label(L10n.tr("显示配对信息（60 秒后自动隐藏）"), systemImage: "eye")
            }
            .controlSize(.small)
        }
    }
}
