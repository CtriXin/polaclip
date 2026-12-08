import AppKit
import Combine

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let settings = PolaSettings.shared
    private let store = ClipStore.shared
    private lazy var sync = CrossSync.shared

    private var statusItem: NSStatusItem!
    private var statusUpdateBadgeLayer: CALayer?
    private var edge: EdgeTriggerController!
    private var drawer: DrawerController!
    private var settingsWindow: SettingsWindowController!
    private var onboarding: OnboardingController!
    private let toast = ToastController()
    private let capsule = DiscreetCapsuleController()
    private let shutter = NotchShutterOverlay()
    private var lastLocalCaptureFeedback: TimeInterval = 0
    private var lastLocalTextFeedback: TimeInterval = 0
    private var clipboard: ClipboardWatcher!
    private var screenshots: ScreenshotWatcher?
    private var hotKey: HotKey?
    private var globalTriggers: GlobalTriggerMonitor?
    private var otp: EphemeralOTPClipboard!
    private var demo: DemoDirector?
    private var cacheCleanupTimer: Timer?
    private var bag = Set<AnyCancellable>()

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(handleURL(_:reply:)),
                                                     forEventClass: AEEventClass(kInternetEventClass),
                                                     andEventID: AEEventID(kAEGetURL))
    }

    static func applyAppIcon() {
        if let url = Bundle.main.url(forResource: "PolaClip", withExtension: "icns"),
           let img = NSImage(contentsOf: url) {
            NSApp.applicationIconImage = img
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Self.applyAppIcon()
        ClipStore.wipeCache()
        // CrossSync and the drawer can load the pinboard during setup.
        Self.applyLaunchRetention(isDemo: DemoMode.isActive) {
            Pinboard.applyRetentionPolicy(defaults: AppIdentity.defaults)
        }
        setUpMainMenu()
        settings.applyAppearance()
        otp = EphemeralOTPClipboard(pasteboard: SystemEphemeralPasteboard())

        edge = EdgeTriggerController(settings: settings)
        drawer = DrawerController(store: store, sync: sync, settings: settings)
        settingsWindow = SettingsWindowController(edge: edge)
        settingsWindow.drawer = drawer
        onboarding = OnboardingController()

        toast.side = { [weak self] in self?.drawer.model.side ?? .left }
        capsule.anchor = { [weak self] in self?.edge.activeAnchor }
        capsule.fallbackSide = { [weak self] in self?.drawer.model.side ?? .left }
        capsule.topAnchor = { [weak self] in self?.edge.topAnchor }
        toast.topAnchor = { [weak self] in self?.edge.topAnchor }
        drawer.toast = { [weak self] symbol, title, detail in self?.toast.show(symbol: symbol, title: title, detail: detail) }
        drawer.onOpenSettings = { [weak self] in
            // Settings opens centred on the screen currently under the mouse (fallback: drawer's screen).
            let screen = WindowPlacement.screenUnderMouse() ?? self?.drawer.screen
            self?.drawer.close()
            self?.settingsWindow.show(screen: screen)
        }
        drawer.onOpenSyncSettings = { [weak self] in
            let screen = WindowPlacement.screenUnderMouse() ?? self?.drawer.screen
            self?.drawer.close()
            self?.settingsWindow.show(tab: .sync, screen: screen)
        }
        drawer.onClosed = { [weak self] in self?.edge.resetGesture() }
        drawer.onOpened = { [weak self] in self?.edge.breathing = false; self?.updateStatusIcon() }

        edge.isSuspended = { [weak self] in self?.drawer.isOpen ?? false }
        edge.onTrigger = { [weak self] zone, y in self?.drawer.open(zone: zone, anchorY: y, reason: .gesture) }
        edge.onDragPeek = { [weak self] zone, y in self?.drawer.open(zone: zone, anchorY: y, reason: .dragPeek) }
        edge.onStateChange = { [weak self] state, progress in self?.onboarding.realEdgeEvent(state: state, progress: progress) }
        edge.onTopTrigger = { [weak self] zone, x, dragged in
            self?.drawer.openTop(zone: zone, anchorX: x, reason: dragged ? .dragPeek : .gesture)
        }
        edge.onTopStateChange = { [weak self] state, progress in self?.onboarding.realTopEvent(state: state, progress: progress) }
        edge.start()

        settingsWindow.onShortcutChanged = { [weak self] in self?.registerHotKey() }
        settingsWindow.onEdgeSettingsChanged = { [weak self] in
            self?.edge.rebuild()
            self?.registerHotKey()
        }
        settingsWindow.onRerunOnboarding = { [weak self] in self?.onboarding.show() }
        settingsWindow.onShowWhatsNew = { AppUpdater.shared.presentCurrentReleaseNotes() }
        settingsWindow.onTestShutter = { [weak self] in self?.playShutter(.shutter) }
        onboarding.onPreviewShutter = { [weak self] in
            SoundEngine.shared.playShutter()
            NotificationCenter.default.post(name: .polaPreviewScreenshotAnimation, object: nil)
            self?.playShutter(.shutter)
        }
        onboarding.onPinSampleSticky = {
            let sample = ClipItem(
                kind: .text,
                text: GuideSampleStickyState().fullParagraph,
                imageURL: nil,
                sender: ClipSender(name: L10n.tr("新手引导示例"), id: nil, platform: "macos"),
                isRemote: false,
                contentHash: "guide-sample-sticky"
            )
            FloatingStickyNoteManager.shared.pin(sample)
        }
        setUpTempSession()
        shutter.geometryFor = { [weak self] screen in
            let style = self?.settings.topGlowStyle ?? .auto
            let zoneMidX = self?.edge.topZones.first(where: { $0.screenFrame == screen.frame })?.midX
            return TopGlowGeometry.resolve(style: style, screen: screen, zoneMidX: zoneMidX,
                                           tuning: self?.settings.glowTuning ?? .default)
        }
        shutter.scope = { [weak self] in self?.settings.feedbackScreenScope ?? .default }

        // Only edge-geometry/appearance preferences should trigger edge.rebuild();
        // unrelated toggles (sound, privacy, cache, sync, update checks) must never
        // tear down handle panels or abort an in-flight edge gesture.
        var lastEdgeSig = EdgeRebuildSignature(settings: settings)
        settings.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                let next = EdgeRebuildSignature(settings: self.settings)
                guard next != lastEdgeSig else { return }
                lastEdgeSig = next
                self.edge.rebuild()
            }
            .store(in: &bag)
        // 防投屏隐身 (menu bar or Settings) re-applies to every open window at once.
        settings.$hideFromScreenCapture
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] hide in self?.applyScreenCaptureProtection(hide) }
            .store(in: &bag)
        settings.$appLanguage
            .removeDuplicates()
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.setUpMainMenu() }
            .store(in: &bag)
        Publishers.CombineLatest3(settings.$outboundSyncEnabled, settings.$pinSyncCommon, settings.$pinSyncSecrets)
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.sync.sendPinDigest() }
            .store(in: &bag)
        store.$unreadRemote
            .receive(on: RunLoop.main)
            .sink { [weak self] n in
                guard let self else { return }
                self.edge.breathing = n > 0 && !self.drawer.isOpen
                self.updateStatusIcon()
            }
            .store(in: &bag)
        settings.$hideMenuBarIcon
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] hidden in
                self?.statusItem?.isVisible = !hidden
            }
            .store(in: &bag)
        AppUpdater.shared.$state
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.updateStatusIcon()
            }
            .store(in: &bag)

        if DemoMode.isActive {
            // The stage: no menu bar item, no global hotkey, no clipboard or
            // screenshot watcher, no onboarding. Just the mock sync and the script.
            setUpSync()
            startDemo()
            return
        }

        setUpStatusItem()
        registerHotKey()
        setUpClipboard()
        setUpScreenshots()
        setUpSync()
        setUpCacheHealthAutoClean()
        AppUpdater.shared.startBackgroundChecks()

        let launchGuide = GuideState.decideLaunch(
            onboardingDone: settings.onboardingDone,
            lastSeenGuideBuild: settings.lastSeenGuideBuild,
            currentBuild: GuideCatalog.effectiveBuildNumber(),
            isDemo: DemoMode.isActive
        )
        switch launchGuide {
        case .onboarding:
            AppUpdater.shared.discardPendingWhatsNew()
            Task {
                await StarterCardSeeder.seedIfFreshInstall(store: .shared, settings: settings, pinboard: .shared, sync: sync)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.onboarding.show() }
        case .whatsNew:
            // Real changelog for this build. The static three-card guide is not this version's notes.
            AppUpdater.shared.presentUnacknowledgedReleaseNotes(lastSeenBuild: settings.lastSeenGuideBuild)
        case .none:
            AppUpdater.shared.presentPendingWhatsNewIfReady()
        }
    }

    static func applyLaunchRetention(isDemo: Bool, apply: () -> Void) {
        guard !isDemo else { return }
        apply()
    }

    func applicationWillTerminate(_ notification: Notification) {
        cacheCleanupTimer?.invalidate()
        cacheCleanupTimer = nil
        Task { await TempSessionManager.shared.leaveOrClose() }
        sync.stop()
        ClipStore.wipeCache()
        DemoMode.shutdown()
    }

    private func setUpCacheHealthAutoClean() {
        runCacheHealthCleanup()
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.runCacheHealthCleanup() }
            .store(in: &bag)
        cacheCleanupTimer?.invalidate()
        let timer = Timer(timeInterval: 6 * 3600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.runCacheHealthCleanup() }
        }
        RunLoop.main.add(timer, forMode: .common)
        cacheCleanupTimer = timer
    }

    private func runCacheHealthCleanup() {
        guard !DemoMode.isActive else { return }
        let days = settings.cacheRetentionDays
        let cutoff = Date().addingTimeInterval(-Double(CacheRetentionOption.normalize(days)) * 86_400.0)
        // Expire old ephemeral (non-pinned) recent items in memory.
        _ = store.pruneExpired(olderThan: cutoff)
        let activePaths = Set(store.items.compactMap { $0.imageURL?.path })
        DispatchQueue.global(qos: .utility).async {
            _ = CacheHealthManager.runAutomaticCleanup(
                activeReferencedPaths: activePaths,
                retentionDays: days
            )
        }
    }

    /// `--demo`: hands the real tray, store and mock sync to the director.
    private func startDemo() {
        drawer.toast = { [weak self] symbol, title, detail in
            self?.toast.show(symbol: symbol, title: title, detail: detail, duration: DemoDirector.Timeline.toastDuration)
        }
        let director = DemoDirector(store: store, sync: sync, drawer: drawer,
                                    playShutter: { [weak self] in self?.playShutter(.shutter) })
        demo = director
        director.start()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        settingsWindow.show()
        return true
    }

    // MARK: Main menu

    /// An accessory app has no visible menu bar, but key equivalents still
    /// go through `NSApp.mainMenu`: without an Edit menu, ⌘V/⌘C/⌘X/⌘A/⌘Z
    /// do nothing in Settings' text fields (pasting a pairing code).
    private func setUpMainMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu(title: "PolaClip")
        appMenu.addItem(NSMenuItem(title: L10n.tr("退出 PolaClip"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        appItem.submenu = appMenu
        main.addItem(appItem)

        let editItem = NSMenuItem()
        let edit = NSMenu(title: L10n.tr("编辑"))
        edit.addItem(NSMenuItem(title: L10n.tr("撤销"), action: Selector(("undo:")), keyEquivalent: "z"))
        let redo = NSMenuItem(title: L10n.tr("重做"), action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(redo)
        edit.addItem(.separator())
        edit.addItem(NSMenuItem(title: L10n.tr("剪切"), action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        edit.addItem(NSMenuItem(title: L10n.tr("拷贝"), action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        edit.addItem(NSMenuItem(title: L10n.tr("粘贴"), action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        edit.addItem(NSMenuItem(title: L10n.tr("全选"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        editItem.submenu = edit
        main.addItem(editItem)
        NSApp.mainMenu = main
    }

    // MARK: Discreet feedback (DESIGN_SPEC §5: never auto-open the drawer)

    private func announce(_ event: DiscreetEvent, screenshotIngested: Bool = false) {
        // Settings → 到达提示: 本机复制文字 / 本机截图·复制图片 / 远端同步到达.
        guard DiscreetFeedback.isTriggerEnabled(event, flashOnLocalText: settings.flashOnLocalText,
                                                flashOnLocalImage: settings.flashOnLocalImage,
                                                flashOnRemoteArrival: settings.flashOnRemoteArrival) else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if event == .localCapture {
            // A screenshot often arrives both as a file and on the clipboard.
            guard now - lastLocalCaptureFeedback > 1.0 else { return }
            lastLocalCaptureFeedback = now
        } else if event == .localTextCapture {
            guard now - lastLocalTextFeedback > 1.0 else { return }
            lastLocalTextFeedback = now
        }
        let plan = DiscreetFeedback.plan(for: event, mode: settings.syncFeedbackMode,
                                         showPlaintextOTP: settings.showPlaintextOTPInToast,
                                         drawerOpen: drawer.isOpen)
        if plan.absorbPulse && !settings.reduceAllMotion { edge.absorbPulse() }
        let rawKind = screenshotIngested ? nil : NotchFeedback.kind(for: event, mode: settings.syncFeedbackMode, drawerOpen: drawer.isOpen)
        let kind: NotchAnimationKind? = {
            guard !settings.reduceAllMotion, let k = rawKind else { return nil }
            if k == .shutter && settings.effectiveScreenshotAnimationStyle == .off { return nil }
            return k
        }()
        if let kind { playShutter(kind) }
        guard let c = plan.capsule else { return }
        if kind == .shutter && settings.placement == .top {
            // Under the notch the capsule waits until the blank card has been sucked in.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in self?.capsule.show(c) }
        } else {
            capsule.show(c)
        }
    }

    /// The notch / Dynamic Island animation with its Print LED. Sanitized: a
    /// blank mini polaroid, never the real capture. The menu bar status item
    /// never flashes (it must not look like a system privacy indicator).
    private func playShutter(_ kind: NotchAnimationKind) {
        shutter.play(kind)
    }

    private func displayName(_ sender: ClipSender) -> String {
        settings.deviceAliases[sender.key] ?? sender.name
    }

    // MARK: Status item

    private func setUpStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = MenuBarIcon.make()
        statusItem.button?.toolTip = L10n.fmt("PolaClip 拍立贴 %@", String(describing: AppIdentity.versionDisplay))
        statusItem.isVisible = !settings.hideMenuBarIcon
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        updateStatusIcon()
    }

    private func updateStatusIcon() {
        let hasUpdate = AppUpdater.shared.hasUpdate
        statusItem?.button?.image = MenuBarIcon.make(unread: !hasUpdate && store.unreadRemote > 0 && !drawer.isOpen)
        guard let button = statusItem?.button else { return }
        button.wantsLayer = true
        if hasUpdate {
            let dot: CALayer
            if let existing = statusUpdateBadgeLayer {
                dot = existing
            } else {
                let d = CALayer()
                d.cornerRadius = 3.25
                d.borderWidth = 0.85
                d.borderColor = NSColor.white.withAlphaComponent(0.92).cgColor
                d.shadowColor = NSColor.black.cgColor
                d.shadowOpacity = 0.35
                d.shadowRadius = 1.2
                d.shadowOffset = .zero
                button.layer?.addSublayer(d)
                statusUpdateBadgeLayer = d
                dot = d
            }
            dot.backgroundColor = Paper.accentNS.cgColor
            let b = button.bounds
            dot.frame = CGRect(x: max(0, b.width - 8.5), y: max(0, b.height - 8.5), width: 6.5, height: 6.5)
            dot.isHidden = false
            button.toolTip = L10n.fmt("PolaClip 拍立贴 %@ · 有新版本可更新", String(describing: AppIdentity.versionDisplay))
        } else {
            statusUpdateBadgeLayer?.isHidden = true
            button.toolTip = L10n.fmt("PolaClip 拍立贴 %@", String(describing: AppIdentity.versionDisplay))
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let open = NSMenuItem(title: L10n.tr("打开抽屉"), action: #selector(openDrawer), keyEquivalent: settings.shortcut.key.lowercased())
        open.keyEquivalentModifierMask = settings.shortcut.menuModifiers
        open.target = self
        menu.addItem(open)
        let pin = NSMenuItem(title: L10n.tr("锁钉抽屉"), action: #selector(togglePin), keyEquivalent: "")
        pin.state = drawer.model.pinned ? .on : .off
        pin.target = self
        menu.addItem(pin)
        menu.addItem(.separator())
        let status = NSMenuItem(title: L10n.fmt("同步：%@%@", String(describing: sync.state.label), String(describing: sync.otherDevices.isEmpty ? "" : L10n.fmt(" · %@ 台在线", sync.otherDevices.count))),
                                action: nil, keyEquivalent: "")
        status.isEnabled = false
        menu.addItem(status)
        let outbound = NSMenuItem(title: L10n.tr("将本机复制同步到其他设备"), action: #selector(toggleOutboundSync), keyEquivalent: "")
        outbound.state = settings.outboundSyncEnabled ? .on : .off
        outbound.target = self
        menu.addItem(outbound)
        let clear = NSMenuItem(title: L10n.fmt("清空抽屉（%@）", String(describing: store.items.count)), action: #selector(clearDrawer), keyEquivalent: "")
        clear.target = self
        clear.isEnabled = !store.items.isEmpty
        menu.addItem(clear)
        menu.addItem(.separator())
        let protect = NSMenuItem(title: L10n.tr("防投屏隐身（远程桌面时关闭）"), action: #selector(toggleScreenCaptureProtection), keyEquivalent: "")
        protect.state = settings.hideFromScreenCapture ? .on : .off
        protect.target = self
        menu.addItem(protect)
        for (title, sel) in [(L10n.tr("设置…"), #selector(openSettings)),
                             (L10n.tr("重新观看引导教程…"), #selector(openOnboarding)),
                             (L10n.tr("本版更新说明…"), #selector(openReleaseNotes))] {
            let item = NSMenuItem(title: title, action: sel, keyEquivalent: title == L10n.tr("设置…") ? "," : "")
            item.target = self
            menu.addItem(item)
        }
        let updateTitle: String
        if let info = AppUpdater.shared.currentInfo {
            updateTitle = L10n.fmt("↑ 发现新版本 v%@ (Build %@)…", String(describing: info.artifact.latestVersion), String(describing: info.artifact.latestBuild))
        } else {
            updateTitle = L10n.tr("检查更新…")
        }
        let checkUpdate = NSMenuItem(title: updateTitle, action: #selector(openUpdater), keyEquivalent: "")
        checkUpdate.target = self
        menu.addItem(checkUpdate)
        menu.addItem(.separator())
        let ver = NSMenuItem(title: "PolaClip \(AppIdentity.versionDisplay)", action: nil, keyEquivalent: "")
        ver.isEnabled = false
        menu.addItem(ver)
        let quit = NSMenuItem(title: L10n.tr("退出 PolaClip"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)
    }

    @objc private func openDrawer() { drawer.openAtPointer(reason: .menu) }
    @objc private func togglePin() {
        drawer.model.pinned.toggle()
        drawer.model.onPinChanged?(drawer.model.pinned)
        if drawer.model.pinned && !drawer.isOpen { drawer.openAtPointer(reason: .menu) }
    }
    @objc private func clearDrawer() {
        let count = store.items.count
        guard count > 0 else { return }
        let alert = NSAlert()
        alert.messageText = L10n.fmt("清空「最近」全部 %@ 项？", String(describing: count))
        alert.informativeText = L10n.tr("仅清空本机「最近」临时记录，常驻「常用」「密钥」与自定义分组不会受影响。")
        alert.alertStyle = .warning
        alert.addButton(withTitle: L10n.tr("确认清空"))
        alert.addButton(withTitle: L10n.tr("取消"))
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            store.clear()
            toast.show(symbol: "trash", title: L10n.fmt("已清空「最近」%@ 项", String(describing: count)), detail: L10n.tr("常驻「常用」与「密钥」不受影响"))
        }
    }
    @objc private func toggleOutboundSync() {
        settings.outboundSyncEnabled.toggle()
    }
    @objc private func toggleScreenCaptureProtection() {
        // The Combine sink on `$hideFromScreenCapture` applies it; applying
        // here too keeps the toggle instant and idempotent.
        settings.hideFromScreenCapture.toggle()
        applyScreenCaptureProtection(settings.hideFromScreenCapture)
    }

    /// Settings, tray, hover preview, toast, capsule and shutter panels all
    /// switch between `.none` and `.readOnly` live: a Settings window already
    /// open on a remote-controlled Mac appears immediately.
    private func applyScreenCaptureProtection(_ hide: Bool) {
        settingsWindow?.applyScreenCaptureProtection(hide)
        drawer?.applyScreenCaptureProtection(hide)
        toast.applyScreenCaptureProtection(hide)
        capsule.applyScreenCaptureProtection(hide)
        shutter.applyScreenCaptureProtection(hide)
        FloatingStickyNoteManager.shared.applyScreenCaptureProtection(hide)
        StickyDropDockController.shared.applyScreenCaptureProtection(hide)
        onboarding?.applyScreenCaptureProtection(hide)
        UpdateWindowController.shared.applyScreenCaptureProtection(hide)
        PermissionsCenterController.shared.applyScreenCaptureProtection(hide)
        NotificationSpotlightController.shared.applyScreenCaptureProtection(hide)
    }

    @objc private func openSettings() { settingsWindow.show() }
    @objc private func openOnboarding() { onboarding.show() }
    @objc private func openReleaseNotes() { AppUpdater.shared.presentCurrentReleaseNotes() }
    @objc private func openUpdater() { UpdateWindowController.shared.showUpdate(checkNow: !AppUpdater.shared.hasUpdate) }

    private func registerHotKey() {
        hotKey = nil
        let monitor = globalTriggers ?? {
            let m = GlobalTriggerMonitor(settings: settings)
            m.onOpenDrawer = { [weak self] in self?.drawer.toggle(reason: .hotkey) }
            m.onCaptureScreenshot = { [weak self] in self?.drawer.captureInteractiveScreenshot() }
            m.isDrawerOpen = { [weak self] in self?.drawer.isOpen ?? false }
            globalTriggers = m
            return m
        }()
        monitor.rebuild()
        if !monitor.primaryHotKeyRegistered {
            toast.show(symbol: "keyboard", title: L10n.fmt("快捷键 %@ 已被占用", String(describing: settings.shortcut.display)), detail: L10n.tr("可在设置 → 通用中更换"))
        }
    }

    // MARK: Clipboard & screenshots

    private func setUpClipboard() {
        clipboard = ClipboardWatcher(store: store)
        clipboard.isEnabled = { [weak self] in self?.settings.watchClipboard ?? false }
        clipboard.excludedApps = { [weak self] in self?.settings.excludedApps ?? [] }
        clipboard.onCaptured = { [weak self] text, png, item in
            guard let self else { return }
            // Never play local capture sound/flash or echo outbound for a remote-synced item.
            if let item, item.isRemote || ClipboardWatcher.isRecentlyRemoteHash(item.contentHash) {
                return
            }
            if let item, png != nil {
                self.drawer.screenshotEnteredStore(item, playSound: !self.settings.mutePolaShutterOnSystemScreenshot)
                self.announce(.localCapture, screenshotIngested: true)
            } else if text != nil {
                self.announce(.localTextCapture)
            }
            self.pushLocal(text: text, png: png, item: item)
        }
        clipboard.start()
    }

    private func pushLocal(text: String?, png: Data?, item: ClipItem?) {
        if let text, item?.isPinned != true {
            TempSessionManager.shared.sendText(text, manual: false)
        } else if let png, item?.isPinned != true {
            TempSessionManager.shared.sendImage(png, mime: "image/png", manual: false)
        }
        guard sync.isEnabled, settings.outboundSyncEnabled else { return }
        if let item, item.isEffectiveSecret, !settings.syncSecrets { return }
        item?.syncing = true
        let done: (Bool) -> Void = { [weak item] _ in item?.syncing = false }
        var started = false
        if let text { started = sync.pushText(text, completion: done) }
        else if let png { started = sync.pushImage(png, completion: done) }
        if !started { item?.syncing = false }
    }

    private func setUpTempSession() {
        let manager = TempSessionManager.shared
        manager.onIncomingText = { [weak self] text, name, platform in
            guard let self else { return }
            let sender = ClipSender(name: L10n.fmt("🤝 临时 · %@", String(describing: name)), id: nil, platform: platform)
            let item = self.store.addText(text, sender: sender, isRemote: true)
            let normalized = ClipStore.normalizedTextForHash(text)
            if !normalized.isEmpty {
                ClipboardWatcher.recordRemoteHash(ClipStore.hash(Data(normalized.utf8), kind: "text"))
            }
            if let item { ClipboardWatcher.recordRemoteHash(item.contentHash) }
        }
        manager.onIncomingImage = { [weak self] data, name, platform, mime in
            guard let self else { return }
            let sender = ClipSender(name: L10n.fmt("🤝 临时 · %@", String(describing: name)), id: nil, platform: platform)
            let ext = mime.split(separator: "/").last.map(String.init) ?? "png"
            Self.prepareRemoteImage(data) { [weak self] identity in
                self?.store.addImage(data: data, sender: sender, isRemote: true, ext: ext, identity: identity)
            }
        }
    }

    private func setUpScreenshots() {
        let me = ClipSender(name: sync.deviceName, id: sync.deviceID, platform: "macos")
        let watcher = ScreenshotWatcher(onNew: { [weak self] url, completion in
            guard let self else { completion(false); return }
            guard self.settings.watchScreenshots else { completion(true); return }
            let syncScreenshots = self.settings.syncScreenshots
            let cloudSynced = ScreenshotWatcher.isCloudSyncedFromAnotherDevice(url)
            Task { [weak self] in
                let prepared = await Task.detached(priority: .userInitiated) {
                    guard let data = try? Data(contentsOf: url) else { return nil as (ImageIdentity, Data?)? }
                    let identity = ImageIdentity.prepare(data)
                    guard identity.size != .zero else { return nil }
                    return (identity, syncScreenshots ? ClipboardWatcher.pngData(data) : nil)
                }.value
                guard let self, let (identity, png) = prepared else {
                    completion(false)
                    return
                }
                let alreadyStored = self.store.items.contains { $0.contentHash == identity.hash }
                guard let item = self.store.addImageFile(url, identity: identity, sender: me, isRemote: cloudSynced) else {
                    completion(false)
                    return
                }
                completion(true)
                if cloudSynced { ClipboardWatcher.recordRemoteHash(identity.hash) }
                guard !alreadyStored, !cloudSynced, !item.isRemote,
                      !ClipboardWatcher.isRecentlyRemoteHash(identity.hash), !ClipboardWatcher.isRecentlyOwnImage(identity.hash) else { return }
                self.drawer.screenshotEnteredStore(item, playSound: !self.settings.mutePolaShutterOnSystemScreenshot)
                self.announce(.localCapture, screenshotIngested: true)
                if let png { self.pushLocal(text: nil, png: png, item: item) }
            }
        }, onChange: {})
        watcher.start()
        screenshots = watcher
    }

    // MARK: Sync

    private func setUpSync() {
        sync.blockedDeviceIDs = { [weak self] in Set(self?.settings.blockedDevices ?? []) }
        sync.onRemoteText = { [weak self] text, sender in
            guard let self else { return }
            let normalized = ClipStore.normalizedTextForHash(text)
            if !normalized.isEmpty {
                ClipboardWatcher.recordRemoteHash(ClipStore.hash(Data(normalized.utf8), kind: "text"))
            }
            let item = self.store.addText(text, sender: sender, isRemote: true)
            if let item { ClipboardWatcher.recordRemoteHash(item.contentHash) }
            if self.settings.remoteAutoWriteClipboard {
                let secret = item?.kind == .secret || Secrets.isSecret(text)
                Self.writeRemoteText(text, concealed: secret)
            }
            if item != nil { self.announce(.remoteArrival(device: self.displayName(sender), isImage: false)) }
        }
        sync.onRemoteImage = { [weak self] data, sender in
            guard let self else { return }
            Self.prepareRemoteImage(data) { [weak self] identity in
                guard let self else { return }
                let item = self.store.addImage(data: data, sender: sender, isRemote: true, identity: identity)
                if self.settings.remoteAutoWriteClipboard {
                    ClipboardWatcher.writeRemoteImage(data)
                }
                if item != nil { self.announce(.remoteArrival(device: self.displayName(sender), isImage: true)) }
            }
        }
        sync.onOTP = { [weak self] code, ttl, sender in
            guard let self else { return }
            // Straight to the clipboard, marked concealed, burnt after the TTL
            // if unchanged; never into the drawer or history. The capsule
            // shows no digits unless the user opted in.
            self.otp.deliver(code: code, ttl: ttl)
            self.announce(.otp(code: code, ttl: ttl, device: self.displayName(sender)))
        }
        sync.startIfEnabled()
        if let notice = sync.upgradeNotice {
            toast.show(symbol: "lock.shield", title: notice, detail: L10n.tr("旧的明文 / v2 配对已清除"))
        }
    }

    private static func prepareRemoteImage(_ data: Data, completion: @escaping (ImageIdentity) -> Void) {
        ClipboardWatcher.imageQueue.async {
            let identity = ImageIdentity.prepare(data)
            DispatchQueue.main.async {
                ClipboardWatcher.recordRemoteHash(identity.hash)
                completion(identity)
            }
        }
    }

    /// Puts a remote text clip on the clipboard. Secrets are marked
    /// Concealed + Transient (nspasteboard.org) so other clipboard managers
    /// skip them; our own watcher is told to ignore the write either way.
    @discardableResult
    static func writeRemoteText(_ text: String, concealed: Bool, pasteboard pb: NSPasteboard = AppIdentity.pasteboard) -> Int {
        pb.clearContents()
        if concealed {
            pb.declareTypes([.string, ClipboardWatcher.concealedType, ClipboardWatcher.transientType, ClipboardWatcher.remoteSyncMarkerType], owner: nil)
            pb.setString(text, forType: .string)
            pb.setString("", forType: ClipboardWatcher.concealedType)
            pb.setString("", forType: ClipboardWatcher.transientType)
            pb.setString("", forType: ClipboardWatcher.remoteSyncMarkerType)
        } else {
            pb.declareTypes([.string, ClipboardWatcher.remoteSyncMarkerType], owner: nil)
            pb.setString(text, forType: .string)
            pb.setString("", forType: ClipboardWatcher.remoteSyncMarkerType)
        }
        let count = pb.changeCount
        MainActor.assumeIsolated { ClipboardWatcher.ownChangeCount = count }
        return count
    }

    // MARK: URL scheme

    @objc private func handleURL(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        guard let raw = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue,
              let url = URL(string: raw) else { return }
        MainActor.assumeIsolated {
            switch url.host?.lowercased() {
            case "open", "drawer":
                // Deliberately ignored: a web page or any app can fire
                // polaclip:// URLs, so an external link must never pop the
                // drawer (clip history) open on screen.
                break
            case "settings":
                // polaclip://settings/sync opens a given tab.
                let tab = SettingsTab(rawValue: url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased())
                settingsWindow.show(tab: tab ?? .general)
            default:
                // Never applied silently (A1): ask first, after the Apple
                // event has been answered.
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated { self?.confirmAndImportPairing(raw) }
                }
            }
        }
    }

    /// Whether this Mac already has a group a link would replace.
    private var hasExistingPairing: Bool { sync.isPaired }

    /// §8.2: every link (URL scheme, paste, scan) is confirmed first; v1/v2
    /// links are refused with a notice.
    func confirmAndImportPairing(_ raw: String) {
        switch CrossSync.checkPairingLink(raw) {
        case .legacy:
            toast.show(symbol: "exclamationmark.triangle", title: L10n.tr("旧版配对码"), detail: PairingConfirmationSummary.legacyNotice)
            return
        case .invalid:
            return
        case .v3(let uri):
            guard let summary = PairingConfirmationSummary(raw: raw, alreadyConfigured: hasExistingPairing) else { return }
            guard PairingConfirmation.confirm(summary) else {
                toast.show(symbol: "xmark.circle", title: L10n.tr("已取消配对"), detail: nil)
                return
            }
            sync.join(.uri(uri))
            settingsWindow.show(tab: .sync)
        }
    }
}

/// Complete, equatable projection of every `PolaSettings` field read by
/// `EdgeController.rebuild()` / `rebuildTop()`. Used to prevent unrelated
/// preference mutations from rebuilding overlay windows or aborting gestures.
struct EdgeRebuildSignature: Equatable {
    var edgeEnabled: Bool
    var placement: TriggerPlacement
    var sideTriggerBehavior: SideTriggerBehavior
    var edgeConfig: EdgeHandleConfig
    var pullDistance: Double
    var hoverDwellDelay: Double
    var topConfig: TopTriggerConfig
    var topGlowStyle: TopGlowStyle
    var glowTuning: TopGlowTuning

    @MainActor
    init(settings s: PolaSettings) {
        self.edgeEnabled = s.edgeEnabled
        self.placement = s.placement
        self.sideTriggerBehavior = s.sideTriggerBehavior
        self.edgeConfig = s.edgeConfig
        self.pullDistance = s.pullDistance
        self.hoverDwellDelay = s.hoverDwellDelay
        self.topConfig = s.topConfig
        self.topGlowStyle = s.topGlowStyle
        self.glowTuning = s.glowTuning
    }
}
