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
                // polaclip://v3/pair deep links never pair silently (§8.2): the user confirms first.
                // Other polaclip:// links (e.g. polaclip://open) trigger nothing.
                .onOpenURL { url in
                    switch PairingIntake.evaluate(url.absoluteString) {
                    case .pending(let p): pending = p
                    case .notice(let n): notice = n
                    case .ignore: break
                    }
                }
                .pairingConfirmation($pending, sync: sync)
                .joinProgress(sync: sync)
                .onChange(of: sync.joinResult) { _, msg in
                    if let msg { notice = msg; sync.joinResult = nil }
                }
                .alert("PolaClip", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
                    Button("好", role: .cancel) { notice = nil }
                } message: { Text(notice ?? "") }
        }
    }
}
