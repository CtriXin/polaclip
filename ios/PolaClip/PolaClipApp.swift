import SwiftUI

@main
struct PolaClipApp: App {
    @StateObject private var sync = PolaClipSyncClient()
    @StateObject private var tempSession = TempSessionManager()
    /// 常驻库: main-app-only encrypted vault (never the App Group, never an extension).
    @StateObject private var pinboard = PinboardStore.makeForApp()
    @StateObject private var pinAccess = PinboardAccess()
    @StateObject private var pinSync = PinboardSync()
    @State private var pending: PendingPairing?
    @State private var pendingTempLink: String?
    @State private var notice: String?

    init() {
        NotSecretOverrides.removeLegacyPreferences()
        let cacheManager = CacheHealthManager()
        _ = cacheManager.runAutomaticCleanup(
            directories: CacheHealthManager.defaultDirectories(),
            primaryCacheDir: CacheHealthManager.primaryCacheDirectory(),
            activeReferencedPaths: sync.temporaryCacheReferencedPaths(),
            retentionDays: CacheHealthManager.retentionDays()
        )
        _ = PolaClipSharedStore.pruneExpiredRecent(retentionDays: CacheHealthManager.retentionDays())
    }

    var body: some Scene {
        WindowGroup {
            PolaroidFeedView()
                .environmentObject(sync)
                .environmentObject(tempSession)
                .environmentObject(pinboard)
                .environmentObject(pinAccess)
                .environmentObject(pinSync)
                .safeAreaInset(edge: .top) { PinSyncBanner(sync: pinSync) }
                .task {
                    // Local edits are stamped with the sync device id once this phone is in a group.
                    let client = sync
                    tempSession.configure(
                        relayProvider: { client.effectiveRelay },
                        deviceNameProvider: { client.displayDeviceName }
                    )
                    tempSession.onIncomingText = { text, senderName, platform in
                        client.ingestExternalTemp(text: text, senderName: senderName, platform: platform)
                    }
                    tempSession.onIncomingImage = { data, senderName, platform, mime in
                        client.ingestExternalTemp(image: data, mime: mime, senderName: senderName, platform: platform)
                    }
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
                // Temporary-session links also require an explicit confirmation.
                .onOpenURL { url in
                    if TempCrypto.parseInviteLink(url.absoluteString) != nil {
                        pendingTempLink = url.absoluteString
                        return
                    }
                    switch PairingIntake.evaluate(url.absoluteString) {
                    case .pending(let p): pending = p
                    case .notice(let n): notice = n
                    case .ignore: break
                    }
                }
                .pairingConfirmation($pending, sync: sync)
                .joinProgress(sync: sync)
                .alert("加入临时房间？", isPresented: Binding(
                    get: { pendingTempLink != nil },
                    set: { if !$0 { pendingTempLink = nil } }
                )) {
                    Button("取消", role: .cancel) { pendingTempLink = nil }
                    Button("加入") {
                        if let link = pendingTempLink {
                            tempSession.joinByLink(link)
                        }
                        pendingTempLink = nil
                    }
                } message: {
                    Text("此链接会加入一个临时会话房间。房间密钥只保存在内存中，到期或退出后自动清除。")
                }
                .onChange(of: sync.joinResult) { _, msg in
                    if let msg { notice = msg; sync.joinResult = nil }
                }
                .alert("PolaClip", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
                    Button("好", role: .cancel) { notice = nil }
                } message: { Text(notice ?? "") }
        }
    }
}
