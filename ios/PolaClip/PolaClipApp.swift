import SwiftUI

@main
struct PolaClipApp: App {
    @StateObject private var sync = PolaClipSyncClient()
    /// 常驻库: main-app-only encrypted vault (never the App Group, never an extension).
    @StateObject private var pinboard = PinboardStore.makeForApp()
    @StateObject private var pinAccess = PinboardAccess()
    @StateObject private var pinSync = PinboardSync()
    @State private var pending: PendingPairing?
    @State private var notice: String?

    init() {
        NotSecretOverrides.removeLegacyPreferences()
    }

    var body: some Scene {
        WindowGroup {
            PolaroidFeedView()
                .environmentObject(sync)
                .environmentObject(pinboard)
                .environmentObject(pinAccess)
                .environmentObject(pinSync)
                .safeAreaInset(edge: .top) { PinSyncBanner(sync: pinSync) }
                .task {
                    // Local edits are stamped with the sync device id once this phone is in a group.
                    let client = sync
                    pinboard.syncDeviceID = { [weak client] in client?.deviceID ?? "" }
                    #if DEBUG
                    if ProcessInfo.processInfo.arguments.contains("-polaclip-demo") {
                        sync.loadDebugDemoPreview()
                        return
                    }
                    #endif
                    pinSync.attach(sync.engine, store: pinboard)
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
