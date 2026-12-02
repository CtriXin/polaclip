import SwiftUI
import AVFoundation
import UIKit

/// 3-tab grouped Settings & Pairing Studio (Protocol v3):
/// 1. 同步与连接 (current E2EE group, nearby LAN hosts, single-shot QR viewfinder, paste link)
/// 2. 剪贴与隐私 (grouped clipboard & screenshot toggles, 常驻库 copy verification + retention, Keyboard guide)
/// 3. 高级与关于 (device name, default relay, 常驻库 Vault diagnostics / .pcvault / erase, about, leave group)
///
/// iOS is always a joiner: every entry point ends at the confirmation alert (§8.2) and then the
/// large 6-digit SAS sheet that the user types on the desktop host (§7.3).
struct QRPairingView: View {
    enum Tab: String, CaseIterable, Identifiable {
        case pairing = "同步与连接"
        case privacy = "外观与隐私"
        case advanced = "通用"
        var id: String { rawValue }
        func title(isPaired: Bool) -> String { rawValue }
    }

    @EnvironmentObject private var sync: PolaClipSyncClient
    @EnvironmentObject private var pinboard: PinboardStore
    @EnvironmentObject private var pinAccess: PinboardAccess
    @EnvironmentObject private var pinSync: PinboardSync
    @StateObject private var lan = LanHostBrowser()
    @State private var tab: Tab
    @State private var code = ""
    @State private var showLeaveFailure = false
    @State private var status = "打开电脑「添加设备」后扫码或选择附近主机"
    @State private var pending: PendingPairing?
    /// Queued from the on-demand camera sheet so the confirmation alert presents cleanly after sheet dismissal.
    @State private var pendingAfterScan: PendingPairing?
    @State private var showScanner = false
    @State private var showRepairTools = false
    /// Bumped to re-arm the single-shot scanner after a cancelled confirmation.
    @State private var scanGeneration = 0
    @State private var deviceNameDraft = ""
    @State private var relayDraft = ""
    @State private var showUnpairConfirm = false
    @State private var copiedVersion = false
    @State private var photoPermissionHint: String?
    @State private var showOnboardingGuide = false
    @State private var showWhatsNewGuide = false
    @State private var guideDemoStep = 0
    @AppStorage(CacheHealthManager.retentionKey, store: PolaClipSharedStore.defaults) private var cacheRetentionDays = CacheHealthManager.defaultRetentionDays
    @State private var cacheBytes = 0
    private let guideState = GuideState()

    @AppStorage(PolaClipSyncClient.syncSecretsKey, store: PolaClipSharedStore.defaults) private var syncSecrets = false
    @AppStorage(PolaClipSyncClient.maskSecretsKey, store: PolaClipSharedStore.defaults) private var maskSecrets = true
    @AppStorage(PhotoPaperStyle.storageKey, store: PolaClipSharedStore.defaults) private var photoPaperStyleRaw = PhotoPaperStyle.default.rawValue
    @AppStorage(PolaClipSyncClient.stripMarkdownKey, store: PolaClipSharedStore.defaults) private var stripMarkdown = true
    @AppStorage(SecretRevealDuration.preferenceKey, store: PolaClipSharedStore.defaults) private var revealSeconds = 3
    @AppStorage(ScreenshotCollector.enabledKey, store: PolaClipSharedStore.defaults) private var autoCollectScreenshots = false
    @State private var secretPreviewRevealed = false

    /// `initialTab` lets the feed's locked-pinboard banner land straight on the Vault tools.
    init(initialTab: Tab = .pairing) {
        _tab = State(initialValue: initialTab)
    }

    var body: some View {
        ZStack {
            PolaTheme.paper.ignoresSafeArea()

            VStack(spacing: 0) {
                tabSwitcher
                    .padding(.horizontal, 18)
                    .padding(.top, 10)
                    .padding(.bottom, 8)

                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if let problem = sync.authProblem {
                            banner(problem, icon: "exclamationmark.triangle.fill", color: .red)
                        }
                        if let skew = sync.clockSkewNotice {
                            banner(skew, icon: "clock.badge.exclamationmark", color: PolaTheme.ochre)
                        }

                        switch tab {
                        case .pairing:
                            if sync.isPaired {
                                currentGroupCard
                                repairDisclosureCard
                            } else {
                                unpairedIntroCard
                                scanEntryCard
                                nearbyHostsCard
                                manualPairingCard
                            }
                        case .privacy:
                            photoPaperStyleCard
                            clipboardPrivacyCard
                            cacheHealthCard
                            PinboardPrivacyCard(store: pinboard, access: pinAccess)
                            if sync.isPaired { PinSyncSettings(sync: pinSync, access: pinAccess) }
                            keyboardGuideCard
                        case .advanced:
                            // A locked 常驻库 is the most urgent thing on this tab.
                            if pinboard.isLocked { PinboardVaultCard(store: pinboard) }
                            deviceIdentityCard
                            relayCard
                            if !pinboard.isLocked { PinboardVaultCard(store: pinboard) }
                            guideCard
                            aboutCard
                            if sync.isPaired { disconnectCard }
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 6)
                    .padding(.bottom, 28)
                }
                .scrollDismissesKeyboard(.interactively)
            }
        }
        .navigationTitle(sync.isPaired ? "通用" : "配对与通用")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            deviceNameDraft = sync.displayDeviceName
            relayDraft = sync.userRelay
            refreshCacheBytes()
            updateLanBrowsing()
        }
        .onDisappear { lan.stop() }
        .onChange(of: showRepairTools) { _, _ in updateLanBrowsing() }
        .onChange(of: sync.isPaired) { _, paired in
            if paired { showRepairTools = false }
            updateLanBrowsing()
        }
        .sheet(isPresented: $showScanner, onDismiss: {
            if let next = pendingAfterScan {
                pendingAfterScan = nil
                pending = next
            }
        }) {
            scannerSheet
        }
        .sheet(isPresented: $showOnboardingGuide) {
            OnboardingGuideView(
                initialStep: guideDemoStep,
                onComplete: {
                    guideState.finishOnboarding()
                    showOnboardingGuide = false
                },
                onOpenPairing: {
                    guideState.finishOnboarding()
                    showOnboardingGuide = false
                    tab = .pairing
                }
            )
            .environmentObject(sync)
            .environmentObject(pinboard)
            .environmentObject(pinAccess)
            .environmentObject(pinSync)
        }
        .sheet(isPresented: $showWhatsNewGuide) {
            WhatsNewSheet(
                onTry: { selectedStep in
                    guideState.dismissWhatsNew()
                    guideDemoStep = selectedStep
                    showWhatsNewGuide = false
                    DispatchQueue.main.async {
                        showOnboardingGuide = true
                    }
                },
                onDismiss: {
                    guideState.dismissWhatsNew()
                    showWhatsNewGuide = false
                }
            )
        }
        .pairingConfirmation($pending, sync: sync) { ok, target in
            if ok { status = "正在与 \(target) 配对，请在电脑上输入本机显示的校验码" } else { status = "已取消，未更改配对"; scanGeneration += 1 }
        }
        .onChange(of: sync.joinActive) { _, active in
            if !active { scanGeneration += 1 }   // re-arm the scanner after a finished / failed join
        }
        .alert("退出当前同步组？", isPresented: $showUnpairConfirm) {
            Button("退出并删除本机密钥", role: .destructive) {
                Task {
                    switch await sync.unpair() {
                    case .left: status = V3SyncEngine.leftMessage
                    case .failed: showLeaveFailure = true
                    case .warning(let message): status = message; showLeaveFailure = true
                    case .inProgress: break
                    }
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("退出后将停止同步，并从本机 Keychain 删除该组的全部密钥。之后需要在电脑上重新「添加设备」才能再次加入。")
        }
    }

    private func updateLanBrowsing() {
        if !sync.isPaired || showRepairTools {
            lan.start()
        } else {
            lan.stop()
        }
    }

    private func banner(_ text: String, icon: String, color: Color) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).foregroundStyle(color)
            Text(text).font(.caption.weight(.semibold)).foregroundStyle(color)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(color.opacity(0.09), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - Top 3-Tab Switcher

    private var tabSwitcher: some View {
        HStack(spacing: 6) {
            ForEach(Tab.allCases) { item in
                let active = tab == item
                Button {
                    withAnimation(.snappy(duration: 0.2)) { tab = item }
                } label: {
                    Text(item.title(isPaired: sync.isPaired))
                        .font(.caption.weight(.bold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(active ? PolaTheme.coral : Color.clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .foregroundStyle(active ? .white : PolaTheme.ink.opacity(0.75))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .background(PolaTheme.card, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(PolaTheme.hairline, lineWidth: 1))
    }

    // MARK: - Tab 1: Pairing

    private var unpairedIntroCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Label("端到端加密同步（v3）", systemImage: "lock.shield.fill")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(PolaTheme.ink)
                Spacer()
                Text("E2EE")
                    .font(.caption2.weight(.bold))
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(PolaTheme.coral.opacity(0.14), in: Capsule())
                    .foregroundStyle(PolaTheme.coral)
            }

            Text("在电脑点「添加设备」→ 扫码或选附近主机 → 输入 6 位校验码即可入组。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(PolaTheme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(PolaTheme.coral.opacity(0.28), lineWidth: 1))
    }

    private var currentGroupCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("当前端到端加密同步组", systemImage: "lock.shield.fill")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(PolaTheme.ink)
                Spacer()
                HStack(spacing: 5) {
                    Circle()
                        .fill(sync.connected ? PolaTheme.emerald : PolaTheme.ochre)
                        .frame(width: 7, height: 7)
                    Text(sync.connected ? "已在线" : "重连中")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(sync.connected ? PolaTheme.emerald : PolaTheme.ochre)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background((sync.connected ? PolaTheme.emerald : PolaTheme.ochre).opacity(0.12), in: Capsule())

                if !sync.connected || sync.crossNetworkUnavailable {
                    Button("立即重连") {
                        sync.engine.reconnectNow()
                    }
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(PolaTheme.coral)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(PolaTheme.coral.opacity(0.10), in: Capsule())
                    .overlay(Capsule().strokeBorder(PolaTheme.coral.opacity(0.28), lineWidth: 0.8))
                    .buttonStyle(.plain)
                }
            }

            if let g = sync.group {
                // Crisp capability capsules matching macOS SyncBadge / Windows pills:
                // 🔒 E2EE + ⚡ 局域网优先 + active relay host domain.
                HStack(spacing: 6) {
                    groupBadge(icon: "lock.shield.fill", text: "E2EE", tint: PolaTheme.coral)
                    if g.relay.isEmpty || !g.hub.isEmpty {
                        groupBadge(
                            icon: "bolt.fill",
                            text: lanDirectActive ? "局域网直连中" : "局域网优先",
                            tint: PolaTheme.emerald
                        )
                    }
                    if !g.relay.isEmpty {
                        groupBadge(
                            icon: sync.crossNetworkUnavailable ? "exclamationmark.icloud" : "icloud.fill",
                            text: Self.relayHostLabel(g.relay),
                            tint: sync.crossNetworkUnavailable ? PolaTheme.ochre : .secondary
                        )
                    }
                    Spacer(minLength: 0)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(g.relay.isEmpty ? g.hub : g.relay).font(.system(.caption, design: .monospaced)).foregroundStyle(PolaTheme.ink)
                    Text("组：\(g.roomID.prefix(8))… · 密钥轮次 \(g.epoch) · 主机 \(g.ownerName)")
                        .font(.caption2).foregroundStyle(.secondary)
                    Text(sync.crossNetworkStatus)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(sync.crossNetworkUnavailable ? PolaTheme.ochre : .secondary)
                    Text("端到端密钥仅存本机 Keychain，键盘扩展无法读取。")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(PolaTheme.paper, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                routeBlock(g)

                VStack(alignment: .leading, spacing: 6) {
                    Text("组内设备（\(g.roster.count)）")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    ForEach(g.roster, id: \.deviceID) { d in
                        let liveDev = sync.devices.first { $0.id == d.deviceID }
                        let online = d.deviceID == g.deviceID || liveDev != nil
                        let reportedLeft = sync.relayReportedLeft.contains(d.deviceID)
                        let incompat = pinSync.incompatiblePinSyncPeers.contains(d.deviceID)
                        let hasWarning = reportedLeft || incompat
                        let isLan = liveDev?.lanDirect == true
                        HStack(spacing: 8) {
                            Group {
                                if hasWarning {
                                    Circle().fill(PolaTheme.ochre).frame(width: 7.5, height: 7.5)
                                } else if !online {
                                    Circle().fill(Color.secondary.opacity(0.35)).frame(width: 7, height: 7)
                                } else if isLan {
                                    Image(systemName: "bolt.fill")
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundStyle(PolaTheme.emerald)
                                } else {
                                    Circle().fill(PolaTheme.emerald).frame(width: 7, height: 7)
                                }
                            }
                            .frame(width: 12)
                            Image(systemName: PolaTheme.platformSymbol(d.platform))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(PolaTheme.platformColor(d.platform))
                                .frame(width: 22)
                            Text(d.deviceID == g.deviceID ? "\(d.name)（本机）" : d.name)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(PolaTheme.ink)
                            if d.role == "owner" {
                                Text("主机").font(.caption2.weight(.bold)).foregroundStyle(PolaTheme.coral)
                            }
                            if incompat {
                                Text("对方版本过旧，常驻条目未同步")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(PolaTheme.ochre)
                            }
                            Spacer()
                            Text(reportedLeft ? "中继报告已退出" : !online ? "离线" : isLan ? "局域网" : "在线")
                                .font(.caption2)
                                .foregroundStyle(hasWarning ? PolaTheme.ochre : online ? PolaTheme.emerald : .secondary)
                        }
                        .padding(.vertical, 3)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(PolaTheme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(PolaTheme.hairline, lineWidth: 1))
    }

    private var lanDirectActive: Bool { sync.devices.contains { $0.lanDirect } }

    /// 传输路径, split by direction (mirrors Android). One "current route" for both directions contradicted the
    /// ⚡ device rows: a phone sends straight to LAN peers but, having no listening port, always receives over
    /// the channel it dialled itself.
    private func routeBlock(_ g: V3GroupState) -> some View {
        let hasRelay = !g.relay.isEmpty
        let relayUp = hasRelay && !g.relayClosed && !sync.crossNetworkUnavailable
        let reachable = sync.devices.filter { $0.lanDirect }.count
        return VStack(alignment: .leading, spacing: 5) {
            Text(PolaClipRouteLabel.title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(PolaClipRouteLabel.send(lanReachable: reachable, hasRelay: hasRelay, relayAvailable: relayUp))
                .font(.caption2.weight(.semibold))
                .foregroundStyle(PolaTheme.ink)
                .fixedSize(horizontal: false, vertical: true)
            Text(PolaClipRouteLabel.receive(hasRelay: hasRelay, relayAvailable: relayUp))
                .font(.caption2.weight(.semibold))
                .foregroundStyle(hasRelay && !relayUp ? PolaTheme.ochre : PolaTheme.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(PolaTheme.paper, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    /// Small capsule capability badge — same visual grammar as macOS `SyncBadge` / Windows pills.
    private func groupBadge(icon: String, text: String, tint: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 9, weight: .bold))
            Text(text)
                .font(.system(size: 10, weight: .bold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(tint.opacity(0.10), in: Capsule())
        .overlay(Capsule().strokeBorder(tint.opacity(0.22), lineWidth: 0.6))
    }

    /// Bare host domain for the relay capsule (`https://host/path` → `host`), matching macOS.
    private static func relayHostLabel(_ raw: String) -> String {
        guard !raw.isEmpty else { return "未配置" }
        if let host = URL(string: raw)?.host, !host.isEmpty { return host }
        return raw
    }

    private var nearbyHostsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("附近正在添加设备的主机", systemImage: "wifi")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(PolaTheme.ink)
                Spacer()
                if lan.browsing { ProgressView().controlSize(.small) }
            }
            if lan.hosts.isEmpty {
                Text("同一 Wi-Fi 下电脑打开「添加设备」后将显示在此（名称未验证，以 6 位校验码为准）。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(lan.hosts) { h in
                    Button {
                        pending = PendingPairing(payload: .lanHost(name: h.name, base: h.base))
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "desktopcomputer").foregroundStyle(PolaTheme.coral)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(h.name).font(.footnote.weight(.semibold)).foregroundStyle(PolaTheme.ink)
                                Text(h.base).font(.caption2.monospaced()).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                        }
                        .padding(10)
                        .background(PolaTheme.paper, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(PolaTheme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(PolaTheme.hairline, lineWidth: 1))
    }

    /// Collapsed re-pairing drawer shown when the phone is already paired:
    /// keeps the paired screen clean and avoids activating the camera or LAN browser unless needed.
    private var repairDisclosureCard: some View {
        DisclosureGroup(isExpanded: $showRepairTools) {
            VStack(alignment: .leading, spacing: 12) {
                scanEntryCard
                nearbyHostsCard
                manualPairingCard
            }
            .padding(.top, 12)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "qrcode.viewfinder")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(PolaTheme.coral)
                VStack(alignment: .leading, spacing: 2) {
                    Text("更换或重新配对同步组")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(PolaTheme.ink)
                    Text("扫码加入新电脑、选择附近主机或粘贴配对链接")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .tint(PolaTheme.coral)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(PolaTheme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(PolaTheme.hairline, lineWidth: 1))
    }

    /// On-demand QR entry card — the camera is NEVER opened until the user explicitly taps the button.
    private var scanEntryCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("扫码加入同步组", systemImage: "qrcode.viewfinder")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(PolaTheme.ink)

            Text("在电脑上打开「添加设备」后，点下方按钮开启相机扫描二维码即可安全入组。")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineSpacing(2)

            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                scanGeneration += 1
                showScanner = true
            } label: {
                Label(sync.isPaired ? "打开相机扫码重新配对" : "打开相机扫码加入", systemImage: "camera.viewfinder")
                    .font(.subheadline.weight(.bold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(PolaTheme.coral, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .foregroundStyle(.white)
            }
            .buttonStyle(.plain)

            HStack(spacing: 6) {
                Image(systemName: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(PolaTheme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(PolaTheme.hairline, lineWidth: 1))
    }

    private var scannerSheet: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                QRScannerView(generation: scanGeneration) { raw in
                    intake(raw, fromScanner: true)
                }
                .ignoresSafeArea()

                ViewfinderOverlay()
                    .frame(width: 240, height: 240)
                    .allowsHitTesting(false)

                VStack {
                    Spacer()
                    Text("对准电脑「添加设备」窗口里的二维码")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.black.opacity(0.62), in: Capsule())
                        .padding(.bottom, 34)
                }
                .allowsHitTesting(false)
            }
            .navigationTitle("扫描配对二维码")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { showScanner = false }
                }
            }
            .toolbarBackground(.visible, for: .navigationBar)
        }
    }

    private var manualPairingCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("粘贴配对链接", systemImage: "link")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(PolaTheme.ink)

            TextEditor(text: $code)
                .font(.system(.footnote, design: .monospaced))
                .frame(minHeight: 70, maxHeight: 96)
                .padding(8)
                .scrollContentBackground(.hidden)
                .background(PolaTheme.paper, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(PolaTheme.hairline, lineWidth: 1))

            HStack(spacing: 10) {
                Button {
                    if let paste = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines), !paste.isEmpty {
                        code = paste
                        _ = intake(paste)
                    } else {
                        status = "剪贴板里暂时没有配对链接"
                    }
                } label: {
                    Label("从剪贴板粘贴", systemImage: "doc.on.clipboard")
                        .font(.caption.weight(.bold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(PolaTheme.paper, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .foregroundStyle(PolaTheme.ink)
                }
                .buttonStyle(.plain)

                Button {
                    _ = intake(code)
                } label: {
                    Text("解析并加入")
                        .font(.caption.weight(.bold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? PolaTheme.coral.opacity(0.35) : PolaTheme.coral,
                                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .disabled(code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(PolaTheme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(PolaTheme.hairline, lineWidth: 1))
    }

    // MARK: - Tab 2: Appearance, Clipboard & Privacy

    private var photoPaperStyleCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Label("相纸画框风格", systemImage: "photo.artframe")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(PolaTheme.ink)
                Spacer()
                Text("图片与文字卡联动")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            PhotoPaperStylePicker(selectionRaw: $photoPaperStyleRaw)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(PolaTheme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(PolaTheme.hairline, lineWidth: 1))
    }

    private func togglePreviewStrip(active: Bool, badge: String, detail: String, activeTint: Color = PolaTheme.emerald) -> some View {
        HStack(spacing: 7) {
            Text(badge)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(active ? activeTint : .secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background((active ? activeTint : Color.secondary).opacity(0.12), in: Capsule())
            Text(detail)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(PolaTheme.paper, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(PolaTheme.hairline, lineWidth: 0.6))
    }

    private var secretShieldLivePreview: some View {
        let showingPlain = !maskSecrets || secretPreviewRevealed
        return Button {
            guard maskSecrets else { return }
            withAnimation(.easeInOut(duration: 0.14)) { secretPreviewRevealed.toggle() }
        } label: {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(maskSecrets ? PolaTheme.ochre.opacity(0.18) : Color.primary.opacity(0.06))
                        .frame(width: 34, height: 34)
                    Image(systemName: maskSecrets ? "lock.shield.fill" : "lock.open.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(maskSecrets ? PolaTheme.ochre : .secondary)
                }
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Text(showingPlain ? "sk-proj-9a8f2c4e1b7d" : "sk-proj-••••••••••••")
                            .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(PolaTheme.ink)
                            .lineLimit(1)
                        Text(maskSecrets ? (secretPreviewRevealed ? "临时显影" : "已打码") : "明文直显")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(maskSecrets ? PolaTheme.ochre : .secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background((maskSecrets ? PolaTheme.ochre : Color.secondary).opacity(0.15), in: Capsule())
                    }
                    Text(maskSecrets
                         ? (secretPreviewRevealed ? "再次轻点即可恢复遮挡" : "自动识别密码与密钥并打码；轻点此卡片可试看显影")
                         : "遮挡已关闭：列表中将直接显示明文密码与密钥")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .background(PolaTheme.paper, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(PolaTheme.hairline, lineWidth: 0.7))
        }
        .buttonStyle(.plain)
    }

    private var clipboardPrivacyCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("剪贴板同步与防窥", systemImage: "hand.raised.fill")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(PolaTheme.ink)

            VStack(alignment: .leading, spacing: 8) {
                Toggle(isOn: $maskSecrets) {
                    Text("密码与密钥自动防窥遮挡")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(PolaTheme.ink)
                }
                .tint(PolaTheme.coral)
                .onChange(of: maskSecrets) { _, isOn in
                    if !isOn { secretPreviewRevealed = false }
                }
                secretShieldLivePreview
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                Toggle(isOn: $sync.outboundSyncEnabled) {
                    Text("将本机复制同步到其他设备")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(PolaTheme.ink)
                }
                .tint(PolaTheme.coral)
                togglePreviewStrip(
                    active: sync.outboundSyncEnabled,
                    badge: sync.outboundSyncEnabled ? "双向同步" : "仅接收",
                    detail: sync.outboundSyncEnabled
                        ? "开启：本机新发送的文字与图片会自动同步给同组设备"
                        : "关闭：暂停本机向外发送，仍正常接收电脑发来的卡片"
                )
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                Text("机密内容显影时长").font(.footnote.weight(.semibold))
                Picker("机密内容显影时长", selection: $revealSeconds) {
                    ForEach(SecretRevealDuration.allCases) { Text($0.title).tag($0.rawValue) }
                }.pickerStyle(.segmented)
                Text("到时自动恢复遮挡；离开应用后也会立即隐藏。")
                    .font(.caption2).foregroundStyle(.secondary)
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                Toggle(isOn: $stripMarkdown) {
                    Text("Markdown 自动去格式")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(PolaTheme.ink)
                }
                .tint(PolaTheme.coral)
                togglePreviewStrip(
                    active: stripMarkdown,
                    badge: stripMarkdown ? "纯文本" : "保留符号",
                    detail: stripMarkdown
                        ? "示例：### **重点** → 重点（自动去掉星号、井号与反引号）"
                        : "示例：### **重点** → ### **重点**（原样保留 Markdown 标记）",
                    activeTint: PolaTheme.cobalt
                )
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                Toggle(isOn: Binding(
                    get: { autoCollectScreenshots },
                    set: { enabled in
                        photoPermissionHint = nil
                        if !enabled {
                            autoCollectScreenshots = false
                            return
                        }
                        Task {
                            let granted = await ScreenshotCollector.requestAuthorizationIfNeeded()
                            await MainActor.run {
                                if granted {
                                    autoCollectScreenshots = true
                                } else {
                                    autoCollectScreenshots = false
                                    photoPermissionHint = "未获得相册权限，请在系统设置中允许 PolaClip 读取照片。"
                                }
                            }
                        }
                    }
                )) {
                    Text("打开应用时自动收取最新截图")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(PolaTheme.ink)
                }
                .tint(PolaTheme.coral)

                togglePreviewStrip(
                    active: autoCollectScreenshots,
                    badge: autoCollectScreenshots ? "自动收片" : "手动发送",
                    detail: autoCollectScreenshots
                        ? "开启：每次回到应用自动把刚截的图装裱成相纸卡片"
                        : "关闭：不读取相册截图，需要时点底部按钮手动选图"
                )

                if let hint = photoPermissionHint {
                    Text(hint)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(PolaTheme.ochre)
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                Toggle(isOn: $syncSecrets) {
                    Text("同步密钥类内容")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(PolaTheme.ink)
                }
                .tint(PolaTheme.coral)

                togglePreviewStrip(
                    active: syncSecrets,
                    badge: syncSecrets ? "加密同步" : "仅留本机",
                    detail: syncSecrets
                        ? "开启：密码与密钥会端到端加密发往同组设备，不进快捷键盘"
                        : "关闭：识别到的密码与密钥默认不发出，仅留在本机",
                    activeTint: PolaTheme.ochre
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(PolaTheme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(PolaTheme.hairline, lineWidth: 1))
    }

    private var keyboardGuideCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("快捷键盘与系统分享", systemImage: "keyboard")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(PolaTheme.ink)

            Text("系统设置 → 通用 → 键盘添加「PolaClip」即可一键粘贴；扩展隔离密钥与常驻库，零联网。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(PolaTheme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(PolaTheme.hairline, lineWidth: 1))
    }

    private var cacheHealthCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("缓存健康与自动清理", systemImage: "internaldrive.fill")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(PolaTheme.ink)

            Picker("临时缓存自动清理", selection: $cacheRetentionDays) {
                ForEach(CacheRetentionOption.allCases) { option in
                    Text(option.title).tag(option.rawValue)
                }
            }
            .pickerStyle(.menu)
            .onChange(of: cacheRetentionDays) { _, raw in
                cacheRetentionDays = CacheHealthManager.normalizedRetentionDays(raw)
                refreshCacheBytes()
            }

            Text("当前临时缓存占用：\(CacheHealthManager.formattedSize(cacheBytes))（上限 30 MB）")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(PolaTheme.ink)

            Button {
                let manager = CacheHealthManager()
                _ = manager.clearAllTemporaryCaches(directories: CacheHealthManager.defaultDirectories())
                sync.clearTemporaryImageCache()
                _ = PolaClipSharedStore.pruneExpiredRecent(retentionDays: CacheHealthManager.retentionDays())
                refreshCacheBytes()
            } label: {
                Label("立即清理临时缓存", systemImage: "trash")
                    .font(.footnote.weight(.bold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .background(PolaTheme.coral, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .foregroundStyle(.white)
            }
            .buttonStyle(.plain)

            Text("不影响常驻库与配对配置")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(PolaTheme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(PolaTheme.hairline, lineWidth: 1))
    }

    private func refreshCacheBytes() {
        let manager = CacheHealthManager()
        cacheBytes = manager.totalCacheBytes(directories: CacheHealthManager.defaultDirectories())
    }

    private var guideCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            Label("引导教程与本版更新", systemImage: "sparkles.rectangle.stack")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(PolaTheme.ink)

            Button {
                guideDemoStep = 0
                showOnboardingGuide = true
            } label: {
                Label("重新观看引导教程", systemImage: "play.circle")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(SettingsGuideRowButtonStyle())

            Button {
                showWhatsNewGuide = true
            } label: {
                Label("查看本版更新亮点", systemImage: "sparkles")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(SettingsGuideRowButtonStyle())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(PolaTheme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(PolaTheme.hairline, lineWidth: 1))
    }

    private struct SettingsGuideRowButtonStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .font(.footnote.weight(.semibold))
                .foregroundStyle(PolaTheme.ink.opacity(configuration.isPressed ? 0.55 : 0.9))
                .padding(.horizontal, 11)
                .padding(.vertical, 10)
                .background(PolaTheme.paper.opacity(configuration.isPressed ? 0.65 : 1),
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(PolaTheme.hairline, lineWidth: 0.8))
        }
    }

    // MARK: - Tab 3: Advanced & Device

    private var deviceIdentityCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("本机设备名称", systemImage: "iphone")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(PolaTheme.ink)

            HStack(spacing: 8) {
                TextField("例如：我的 iPhone", text: $deviceNameDraft)
                    .font(.subheadline)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(PolaTheme.paper, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(PolaTheme.hairline, lineWidth: 1))

                Button("保存") {
                    sync.displayDeviceName = deviceNameDraft
                    status = "设备名称已更新为 \(sync.displayDeviceName)（下次配对时生效）"
                }
                .font(.subheadline.weight(.bold))
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(PolaTheme.coral, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .foregroundStyle(.white)
                .buttonStyle(.plain)
            }

            if !sync.deviceID.isEmpty {
                Text("设备 ID：\(sync.deviceID.prefix(8))…（由主机在入组时分配）")
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(PolaTheme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(PolaTheme.hairline, lineWidth: 1))
    }

    private var relayCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("中继服务器（跨网络同步）", systemImage: "point.3.connected.trianglepath.dotted")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(PolaTheme.ink)
                Spacer()
                if !sync.userRelay.isEmpty || !relayDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button("恢复默认") {
                        relayDraft = ""
                        sync.userRelay = ""
                        status = "已恢复默认内置公共中继：\(RelayConfig.defaultRelayURL)"
                    }
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(PolaTheme.coral)
                    .buttonStyle(.plain)
                }
            }

            HStack(spacing: 8) {
                TextField("留空默认：\(RelayConfig.defaultRelayURL)", text: $relayDraft)
                    .font(.footnote.monospaced())
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(PolaTheme.paper, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(PolaTheme.hairline, lineWidth: 1))

                Button("保存") {
                    let v = relayDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !v.isEmpty && V3.normalizeBase(v) == nil {
                        status = "中继地址无效（需要 https://…）"
                        return
                    }
                    sync.userRelay = v
                    relayDraft = sync.userRelay
                    status = v.isEmpty ? "已恢复默认内置公共中继：\(RelayConfig.defaultRelayURL)" : "自定义中继已保存"
                }
                .font(.subheadline.weight(.bold))
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(PolaTheme.coral, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .foregroundStyle(.white)
                .buttonStyle(.plain)
            }

            Text(sync.effectiveRelay.isEmpty ? RelayConfig.missingRelayNotice : "当前生效：\(sync.effectiveRelay)")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(sync.effectiveRelay.isEmpty ? PolaTheme.coral : PolaTheme.emerald)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(PolaTheme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(PolaTheme.hairline, lineWidth: 1))
    }

    private var appVersionDisplay: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "dev"
        return "v\(short) (Build \(build))"
    }

    private var aboutCard: some View {
        let bundleID = Bundle.main.bundleIdentifier ?? "io.github.ctrixin.polaclip"
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Label("关于 PolaClip", systemImage: "info.circle.fill")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(PolaTheme.ink)
                Spacer()
                Text(appVersionDisplay)
                    .font(.system(.caption2, design: .monospaced).weight(.bold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(PolaTheme.coral.opacity(0.12), in: Capsule())
                    .overlay(Capsule().strokeBorder(PolaTheme.coral.opacity(0.28), lineWidth: 0.6))
                    .foregroundStyle(PolaTheme.coral)
            }

            Text("Protocol v3 · 端到端加密 · \(bundleID)")
                .font(.system(.caption2, design: .monospaced))
                .foregroundStyle(.secondary)

            Button {
                UIPasteboard.general.string = "PolaClip \(appVersionDisplay) · Protocol v3 E2EE · iOS · \(bundleID)"
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                copiedVersion = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { copiedVersion = false }
            } label: {
                Label(copiedVersion ? "已复制版本信息 ✓" : "复制版本信息", systemImage: copiedVersion ? "checkmark" : "doc.on.doc")
                    .font(.caption.weight(.bold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(PolaTheme.paper, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(PolaTheme.hairline, lineWidth: 1))
                    .foregroundStyle(PolaTheme.ink)
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(PolaTheme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(PolaTheme.hairline, lineWidth: 1))
    }

    private var disconnectCard: some View {
        Button {
            showUnpairConfirm = true
        } label: {
            Label(sync.isLeaving ? "正在退出同步组…" : "退出当前同步组", systemImage: "rectangle.portrait.and.arrow.right")
                .font(.subheadline.weight(.bold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
                .background(Color.red.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .foregroundStyle(.red)
        }
        .buttonStyle(.plain)
        .disabled(sync.isLeaving)
        .alert("退出同步组失败", isPresented: $showLeaveFailure) {
            Button("确定", role: .cancel) {}
        } message: {
            Text(V3SyncEngine.leaveFailed)
        }
    }

    // MARK: - Pairing intake (single-shot scanner: true stops the camera)

    @discardableResult
    private func intake(_ raw: String, fromScanner: Bool = false) -> Bool {
        switch PairingIntake.evaluate(raw) {
        case .pending(let p):
            if fromScanner {
                pendingAfterScan = p
                showScanner = false
            } else {
                pending = p
            }
            return true
        case .notice(let n):
            status = n
            if fromScanner { showScanner = false }
            return false
        case .ignore:
            status = "无法识别的配对内容"
            return false
        }
    }
}

private struct ViewfinderOverlay: View {
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let len: CGFloat = 20
            Path { p in
                p.move(to: CGPoint(x: 0, y: len)); p.addLine(to: .zero); p.addLine(to: CGPoint(x: len, y: 0))
                p.move(to: CGPoint(x: w - len, y: 0)); p.addLine(to: CGPoint(x: w, y: 0)); p.addLine(to: CGPoint(x: w, y: len))
                p.move(to: CGPoint(x: 0, y: h - len)); p.addLine(to: CGPoint(x: 0, y: h)); p.addLine(to: CGPoint(x: len, y: h))
                p.move(to: CGPoint(x: w - len, y: h)); p.addLine(to: CGPoint(x: w, y: h)); p.addLine(to: CGPoint(x: w, y: h - len))
            }
            .stroke(PolaTheme.coral, style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
        }
    }
}

struct QRScannerView: UIViewControllerRepresentable {
    let generation: Int
    let onCode: (String) -> Bool
    func makeUIViewController(context: Context) -> ScannerController {
        let c = ScannerController()
        c.onCode = onCode
        c.generation = generation
        return c
    }
    func updateUIViewController(_ c: ScannerController, context: Context) {
        c.onCode = onCode
        if c.generation != generation {
            c.generation = generation
            c.rearm()
        }
    }
}

final class ScannerController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var onCode: ((String) -> Bool)?
    var generation = 0
    private let session = AVCaptureSession()
    private var preview: AVCaptureVideoPreviewLayer?
    private var delivered = false
    private var lastRejected: String?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 0.11, green: 0.11, blue: 0.12, alpha: 1)
        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) else {
            addCameraPlaceholder()
            return
        }
        session.addInput(input)
        let output = AVCaptureMetadataOutput()
        guard session.canAddOutput(output) else { return }
        session.addOutput(output)
        output.setMetadataObjectsDelegate(self, queue: .main)
        output.metadataObjectTypes = [.qr]
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        view.layer.addSublayer(layer)
        preview = layer
    }

    private func addCameraPlaceholder() {
        let icon = UIImageView(image: UIImage(systemName: "camera.viewfinder"))
        icon.tintColor = UIColor.white.withAlphaComponent(0.45)
        icon.contentMode = .scaleAspectFit
        icon.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(icon)
        NSLayoutConstraint.activate([
            icon.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: view.centerYAnchor, constant: -10),
            icon.widthAnchor.constraint(equalToConstant: 44),
            icon.heightAnchor.constraint(equalToConstant: 44),
        ])
    }

    override func viewDidLayoutSubviews() { super.viewDidLayoutSubviews(); preview?.frame = view.bounds }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if !delivered { startSession() }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopSession()
    }

    func rearm() {
        delivered = false
        lastRejected = nil
        if view.window != nil { startSession() }
    }

    private func startSession() {
        let s = session
        if !s.isRunning { DispatchQueue.global(qos: .userInitiated).async { s.startRunning() } }
    }

    private func stopSession() {
        let s = session
        if s.isRunning { DispatchQueue.global(qos: .userInitiated).async { s.stopRunning() } }
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject], from connection: AVCaptureConnection) {
        guard !delivered, let value = (metadataObjects.first as? AVMetadataMachineReadableCodeObject)?.stringValue,
              value != lastRejected else { return }
        if onCode?(value) == true {
            delivered = true
            stopSession()
        } else {
            lastRejected = value
        }
    }
}
