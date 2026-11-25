import SwiftUI

@main
struct PolaClipApp: App {
    @StateObject private var sync = PolaClipSyncClient()

    var body: some Scene {
        WindowGroup {
            PolaroidFeedView()
                .environmentObject(sync)
                .task { sync.start() }
                // polaclip:// and clipsync:// deep links pair the device.
                .onOpenURL { url in _ = sync.pair(from: url.absoluteString) }
        }
    }
}
