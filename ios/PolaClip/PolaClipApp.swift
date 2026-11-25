import SwiftUI

@main
struct PolaClipApp: App {
    @StateObject private var sync = PolaClipSyncClient()
    @State private var pending: PendingPairing?
    @State private var notice: String?

    var body: some Scene {
        WindowGroup {
            PolaroidFeedView()
                .environmentObject(sync)
                .task {
                    #if DEBUG
                    if ProcessInfo.processInfo.arguments.contains("-polaclip-demo") {
                        sync.loadDebugDemoPreview()
                        return
                    }
                    #endif
                    sync.start()
                }
                // polaclip:// and clipsync:// deep links never pair silently: the user confirms the exact hub first.
                .onOpenURL { url in
                    switch PairingIntake.evaluate(url.absoluteString) {
                    case .pending(let p): pending = p
                    case .notice(let n): notice = n
                    }
                }
                .pairingConfirmation($pending, sync: sync) { ok, target in
                    if ok { notice = "已配对 \(target)" }
                }
                .alert("PolaClip", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
                    Button("好", role: .cancel) { notice = nil }
                } message: { Text(notice ?? "") }
        }
    }
}
