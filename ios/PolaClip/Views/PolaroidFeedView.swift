import SwiftUI
import UIKit

/// What the feed list shows: the live (in-memory) feed, one 常驻库 group, or the feed narrowed to a platform.
private enum FeedFilter: Hashable {
    case all
    case pin(String)
    case platform(String)
}

private enum PinSheet: Identifiable {
    case remark(PendingPin)
    case new(String)
    case manage(String)
    case group(PinGroup?)

    var id: String {
        switch self {
        case .remark(let p): return "remark-\(p.id)"
        case .new(let gid): return "new-\(gid)"
        case .manage(let id): return "manage-\(id)"
        case .group(let g): return "group-\(g?.id ?? "new")"
        }
    }
}

private extension View {
    func feedRow(top: CGFloat, bottom: CGFloat) -> some View {
        listRowInsets(EdgeInsets(top: top, leading: 18, bottom: bottom, trailing: 18))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }
}

struct PolaroidFeedView: View {
    @EnvironmentObject private var sync: PolaClipSyncClient
    /// 常驻库: the persistent, encrypted pinboard (main app only).
    @EnvironmentObject private var pinboard: PinboardStore
    @EnvironmentObject private var pinAccess: PinboardAccess
    @StateObject private var pip = PolaClipPiPController()

    @State private var filter: FeedFilter = PolaroidFeedView.launchFilter
    @State private var pinSheet: PinSheet?
    @State private var copiedPin: String?
    @State private var pinAfterDetail: PolaClipSyncClient.Clip?
    @State private var settingsTab: QRPairingView.Tab = .pairing
    @State private var searchText = ""
    @State private var target: PolaClipSyncClient.Device?
    @State private var copied: Int64?
    @State private var revealed: Set<Int64> = []
    @State private var sendStatus: String?
    @State private var sendIsError = false
    @State private var statusClearTask: Task<Void, Never>?
    @State private var selectedClip: PolaClipSyncClient.Clip?
    @State private var pendingQuickPair: PendingPairing?
    @State private var showPairingSheet = false
    @State private var dismissedKeys: Set<String> = []
    @State private var lastDismissedKey: String?
    @State private var undoClearTask: Task<Void, Never>?
    @State private var pipCopiedNotice = false
    @State private var showPiPSheet = false
    #if targetEnvironment(simulator)
    @State private var simFloatingPiP = ProcessInfo.processInfo.arguments.contains("-polaclip-pip")
    @State private var simPiPDockedRight = ProcessInfo.processInfo.arguments.contains("-polaclip-pip-docked")
    @State private var simPiPOffsetY: CGFloat = -220
    #endif

    /// DEBUG Simulator screenshots can open straight on a 常驻库 group (`-polaclip-pinboard-common` / `-secret`)
    /// or a settings tab (`-polaclip-settings-privacy` / `-advanced`). Compiled out of Release builds.
    private static var launchFilter: FeedFilter {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-polaclip-pinboard-secret") { return .pin(PinboardIDs.secret) }
        if args.contains("-polaclip-pinboard-common") { return .pin(PinboardIDs.common) }
        #endif
        return .all
    }

    private let platformFilters: [(label: String, icon: String, platforms: Set<String>)] = [
        ("Mac", "laptopcomputer", ["macos"]),
        ("Win", "desktopcomputer", ["windows"]),
        ("Android", "smartphone", ["android"]),
        ("iPhone", "iphone", ["ios"]),
    ]

    /// Identity of a feed card for the local "dismiss" list (content hash, else its id).
    private static func clipKey(_ clip: PolaClipSyncClient.Clip) -> String {
        if let h = clip.hash, !h.isEmpty { return "h:\(h)" }
        return "id:\(clip.id)"
    }

    private var activeClips: [PolaClipSyncClient.Clip] {
        sync.clips.filter { !dismissedKeys.contains(Self.clipKey($0)) }
    }

    private var visibleClips: [PolaClipSyncClient.Clip] {
        var list = activeClips
        if case .platform(let label) = filter, let platforms = platformFilters.first(where: { $0.label == label })?.platforms {
            list = list.filter { platforms.contains(($0.platform ?? "").lowercased()) }
        }
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !q.isEmpty {
            list = list.filter { clip in
                if Self.looksSecret(clip.text) {
                    // Never allow searching inside secret payloads.
                    return clip.device.lowercased().contains(q)
                }
                return (clip.text ?? "").lowercased().contains(q)
                    || clip.device.lowercased().contains(q)
                    || (clip.platform ?? "").lowercased().contains(q)
            }
        }
        return list
    }

    private func count(platform label: String) -> Int {
        guard let platforms = platformFilters.first(where: { $0.label == label })?.platforms else { return 0 }
        return activeClips.filter { platforms.contains(($0.platform ?? "").lowercased()) }.count
    }

    /// The 常驻库 group on screen, or nil while the live feed is shown.
    private var activePinGroup: String? {
        guard case .pin(let gid) = filter else { return nil }
        return pinboard.group(gid) != nil ? gid : PinboardIDs.common
    }

    /// The pinboard works offline and unpaired, so the shelf also shows whenever it has anything to offer.
    private var showsShelf: Bool {
        sync.isPaired || !activeClips.isEmpty || activePinGroup != nil
            || !pinboard.isEmpty || pinboard.isLocked || !pinboard.customGroups.isEmpty
    }

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottom) {
                PolaTheme.paper.ignoresSafeArea()

                // Compliant AVSampleBufferDisplayLayer host for live Polaroid PiP preview
                PolaPiPHostView(controller: pip)
                    .frame(width: 160, height: 44)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)

                List {
                    header
                        .listRowInsets(EdgeInsets(top: 10, leading: 18, bottom: 10, trailing: 18))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)

                    if let problem = sync.authProblem {
                        authAlertBanner(problem)
                            .listRowInsets(EdgeInsets(top: 6, leading: 18, bottom: 8, trailing: 18))
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                    }

                    if sync.lastOTP != nil {
                        OTPBanner()
                            .listRowInsets(EdgeInsets(top: 6, leading: 18, bottom: 10, trailing: 18))
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                    }

                    if showsShelf {
                        searchBar
                            .listRowInsets(EdgeInsets(top: 4, leading: 18, bottom: 6, trailing: 18))
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)

                        filterShelf
                            .listRowInsets(EdgeInsets(top: 4, leading: 18, bottom: 10, trailing: 18))
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                    }

                    if let gid = activePinGroup {
                        pinboardRows(gid)
                    } else if visibleClips.isEmpty {
                        emptyStateCard
                            .listRowInsets(EdgeInsets(top: 6, leading: 18, bottom: 18, trailing: 18))
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                    } else {
                        ForEach(visibleClips) { clip in
                            let pinned = pinboard.contains(text: clip.text)
                            let secretLocked = Self.looksSecret(clip.text) && !revealed.contains(clip.id)
                            polaroidCard(clip)
                                .listRowInsets(EdgeInsets(top: 8, leading: 18, bottom: 8, trailing: 18))
                                .listRowSeparator(.hidden)
                                .listRowBackground(Color.clear)
                                .swipeActions(edge: .leading, allowsFullSwipe: true) {
                                    // Swipe right (leading) = positive "use it" actions: Copy + Detail
                                    Button {
                                        if secretLocked {
                                            copySecretClip(clip)
                                        } else {
                                            copy(clip)
                                        }
                                    } label: {
                                        Label(secretLocked ? "一键复制" : "复制", systemImage: "doc.on.doc.fill")
                                    }
                                    .tint(PolaTheme.coral)

                                    Button {
                                        selectedClip = clip
                                    } label: {
                                        Label("详情", systemImage: "arrow.up.left.and.arrow.down.right")
                                    }
                                    .tint(PolaTheme.cobalt)
                                }
                                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                    // Swipe left (trailing) = standard iOS management: Delete (far right) + Pin
                                    Button(role: .destructive) {
                                        dismissClip(clip)
                                    } label: {
                                        Label("删除", systemImage: "trash.fill")
                                    }

                                    if !clip.isImage {
                                        Button {
                                            savePin(clip, gid: defaultPinGroup(for: clip))
                                        } label: {
                                            Label(pinned ? "已在常驻库" : "收入常驻库", systemImage: pinned ? "pin.fill" : "pin")
                                        }
                                        .tint(PolaTheme.ochre)
                                    }
                                }
                        }
                    }

                    Color.clear
                        .frame(height: (sync.isPaired || sync.connected) ? 104 : 24)
                        .listRowInsets(EdgeInsets())
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .scrollDismissesKeyboard(.interactively)

                if sync.isPaired || sync.connected {
                    bottomActionDock
                } else if activePinGroup != nil, let sendStatus {
                    // No dock while unpaired: pinboard feedback still needs somewhere to land.
                    toastPill(sendStatus, isError: sendIsError)
                        .padding(.bottom, 22)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }

                #if targetEnvironment(simulator)
                if simFloatingPiP {
                    simulatorFloatingPiPOverlay
                }
                #endif
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(isPresented: $showPairingSheet) {
                QRPairingView(initialTab: settingsTab)
            }
            .sheet(item: $pinSheet) { sheet in
                pinSheetView(sheet)
            }
            .sheet(isPresented: $showPiPSheet) {
                PiPControlSheet(
                    pip: pip,
                    snapshot: currentPiPSnapshot(),
                    onStartOrStop: {
                        #if targetEnvironment(simulator)
                        if !pip.isSupported {
                            withAnimation(.snappy(duration: 0.25)) {
                                simFloatingPiP.toggle()
                                simPiPDockedRight = false
                            }
                            showPiPSheet = false
                            return
                        }
                        #endif
                        pip.toggle(snapshot: currentPiPSnapshot())
                        showPiPSheet = false
                    },
                    isSimPreviewActive: {
                        #if targetEnvironment(simulator)
                        return simFloatingPiP
                        #else
                        return false
                        #endif
                    }()
                )
            }
            .sheet(item: $selectedClip, onDismiss: {
                // The 备注名 prompt can only be presented once the detail sheet is gone.
                if let clip = pinAfterDetail {
                    pinAfterDetail = nil
                    savePin(clip, gid: defaultPinGroup(for: clip))
                }
            }) { clip in
                ClipDetailSheet(
                    clip: clip,
                    isPinned: pinboard.contains(text: clip.text),
                    isSecret: Self.looksSecret(clip.text),
                    isRevealed: revealed.contains(clip.id),
                    stripMarkdownEnabled: sync.stripMarkdown,
                    onPin: {
                        pinAfterDetail = clip
                        selectedClip = nil
                    },
                    onCopy: { copy(clip, raw: false) },
                    onCopyRaw: { copy(clip, raw: true) },
                    onReveal: { reveal(clip.id) }
                )
            }
            .pairingConfirmation($pendingQuickPair, sync: sync) { ok, target in
                if ok {
                    showToast("正在与 \(target) 配对…", isError: false)
                }
            }
            .onAppear {
                pip.update(snapshot: currentPiPSnapshot())
                #if DEBUG
                let args = ProcessInfo.processInfo.arguments
                if args.contains("-polaclip-settings-privacy") { openSettings(.privacy) }
                if args.contains("-polaclip-settings-advanced") { openSettings(.advanced) }
                #endif
            }
            .onChange(of: sync.clips.first?.id) { _, _ in
                if pip.isActive, let latest = sync.clips.first, !Self.looksSecret(latest.text), !latest.isImage {
                    Task {
                        await sync.copyToPasteboard(latest)
                        pipCopiedNotice = true
                        pip.update(snapshot: currentPiPSnapshot())
                        try? await Task.sleep(for: .seconds(3))
                        pipCopiedNotice = false
                        pip.update(snapshot: currentPiPSnapshot())
                    }
                } else {
                    pip.update(snapshot: currentPiPSnapshot())
                }
            }
            .onChange(of: sync.lastOTP) { _, _ in pip.update(snapshot: currentPiPSnapshot()) }
            .onChange(of: sync.connected) { _, _ in pip.update(snapshot: currentPiPSnapshot()) }
            .onChange(of: sync.devices.count) { _, _ in pip.update(snapshot: currentPiPSnapshot()) }
            .onChange(of: pip.statusMessage) { _, msg in
                if let msg, !msg.isEmpty { showToast(msg, isError: true) }
            }
        }
    }

    private func currentPiPSnapshot() -> PolaClipPiPController.Snapshot {
        if let otp = sync.lastOTP, !otp.isEmpty {
            return .init(
                isOnline: sync.connected,
                deviceCount: sync.devices.count,
                sourceDevice: "验证码",
                headline: otp,
                badge: "已自动复制",
                isOTP: true,
                isSecret: false,
                copiedNotice: true
            )
        }
        if let latest = activeClips.first {
            let isSecret = Self.looksSecret(latest.text)
            let badge: String = {
                if isSecret { return "机密" }
                if latest.isImage { return "图片" }
                if latest.kind.lowercased() == "link" || looksLikeURL(latest.text) { return "链接" }
                return "文本"
            }()
            let headline = latest.isImage ? "收到一张图片卡片" : (latest.text ?? "空卡片")
            return .init(
                isOnline: sync.connected,
                deviceCount: sync.devices.count,
                sourceDevice: latest.device,
                headline: headline,
                badge: badge,
                isOTP: false,
                isSecret: isSecret,
                copiedNotice: pipCopiedNotice
            )
        }
        return .init(
            isOnline: sync.connected,
            deviceCount: sync.devices.count,
            sourceDevice: "PolaClip",
            headline: sync.connected ? "等待其他设备复制内容…" : "未连接同步主机",
            badge: "待机",
            isOTP: false,
            isSecret: false,
            copiedNotice: false
        )
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text("拍立贴")
                        .font(.system(size: 32, weight: .black, design: .rounded))
                        .foregroundStyle(PolaTheme.ink)
                    PolaColorStripe(segmentWidth: 10, height: 3.5, spacing: 2.5)
                        .padding(.top, 4)
                }

                statusPill
            }

            Spacer()

            if sync.isPaired || sync.connected {
                let activeNow: Bool = {
                    #if targetEnvironment(simulator)
                    return pip.isActive || simFloatingPiP
                    #else
                    return pip.isActive
                    #endif
                }()
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    showPiPSheet = true
                } label: {
                    Image(systemName: activeNow ? "pip.exit" : "pip.enter")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(activeNow ? .white : PolaTheme.ink)
                        .frame(width: 42, height: 42)
                        .background(activeNow ? PolaTheme.coral : PolaTheme.card, in: Circle())
                        .overlay(Circle().strokeBorder(activeNow ? Color.clear : PolaTheme.hairline, lineWidth: 1))
                        .shadow(color: activeNow ? PolaTheme.coral.opacity(0.28) : .black.opacity(0.06), radius: 8, y: 3)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(activeNow ? "管理悬浮预览窗" : "开启实时悬浮预览窗（画中画）")
            }

            if !(sync.isPaired || sync.connected) {
                // Unpaired: the 常驻库 still works offline, so it gets its own entry point.
                let open = activePinGroup != nil
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    withAnimation(.snappy(duration: 0.22)) { filter = open ? .all : .pin(PinboardIDs.common) }
                } label: {
                    Image(systemName: open ? "pin.fill" : "pin")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(open ? .white : PolaTheme.ink)
                        .frame(width: 42, height: 42)
                        .background(open ? PolaTheme.coral : PolaTheme.card, in: Circle())
                        .overlay(Circle().strokeBorder(open ? Color.clear : PolaTheme.hairline, lineWidth: 1))
                        .shadow(color: .black.opacity(0.06), radius: 8, y: 3)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(open ? "返回最近卡片" : "打开常驻库")
            }

            Button {
                openSettings(.pairing)
            } label: {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(sync.isPaired ? PolaTheme.ink : PolaTheme.coral)
                        .frame(width: 44, height: 44)
                        .background(PolaTheme.card, in: Circle())
                        .overlay(Circle().strokeBorder(PolaTheme.hairline, lineWidth: 1))
                        .shadow(color: .black.opacity(0.07), radius: 8, y: 3)

                    if sync.authProblem != nil {
                        Circle()
                            .fill(Color.red)
                            .frame(width: 10, height: 10)
                            .overlay(Circle().stroke(PolaTheme.paper, lineWidth: 2))
                            .offset(x: 1, y: -1)
                    }
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("配对与设置")
        }
    }

    private var statusDotColor: Color {
        if sync.authProblem != nil { return .red }
        if sync.connected { return PolaTheme.emerald }
        if sync.isPaired { return PolaTheme.ochre }
        return Color.secondary.opacity(0.45)
    }

    private var statusText: String {
        if sync.authProblem != nil { return "连接已停止 · 请重新配对" }
        if sync.crossNetworkUnavailable { return "\(RelayConfig.crossNetworkUnavailableNotice) · 仅局域网同步" }
        if sync.connected {
            let online = max(sync.devices.count, 1)
            // Prefer the actual transport: ⚡ LAN when the group is LAN-only or any peer is direct,
            // otherwise the active relay host domain.
            if sync.group?.relay.isEmpty == true || sync.devices.contains(where: { $0.lanDirect }) {
                return "E2EE 在线 · ⚡ 局域网 · \(online) 台设备"
            }
            let host = Self.relayHostLabel(sync.effectiveRelay)
            return host.isEmpty ? "E2EE 在线 · \(online) 台设备已连通" : "E2EE 在线 · \(host) · \(online) 台设备"
        }
        if sync.isPaired { return "E2EE 连接中 · 等待中继或主机响应" }
        return "未配对 · 拍立得式跨端剪贴板"
    }

    /// Bare host domain (`https://host/path` → `host`) for the header status pill.
    private static func relayHostLabel(_ raw: String) -> String {
        guard !raw.isEmpty, let host = URL(string: raw)?.host, !host.isEmpty else { return "" }
        return host
    }

    private var statusPill: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(statusDotColor)
                .frame(width: 7, height: 7)
            Text(statusText)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(PolaTheme.card.opacity(0.85), in: Capsule())
        .overlay(Capsule().strokeBorder(PolaTheme.hairline, lineWidth: 0.8))
    }

    private func authAlertBanner(_ problem: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
            Text(problem)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.red)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("去配对") { openSettings(.pairing) }
                .font(.caption.weight(.bold))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.red.opacity(0.12), in: Capsule())
                .foregroundStyle(.red)
        }
        .padding(12)
        .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.red.opacity(0.2), lineWidth: 1))
    }

    // MARK: - Search & Filters

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
            TextField("搜索卡片文本、链接或设备…", text: $searchText)
                .font(.subheadline)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            if !searchText.isEmpty {
                Button { searchText = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(PolaTheme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(PolaTheme.hairline, lineWidth: 1))
        .shadow(color: .black.opacity(0.03), radius: 4, y: 2)
    }

    private var filterShelf: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                shelfChip("全部", icon: nil, total: activeClips.count, active: filter == .all, tint: PolaTheme.coral) {
                    filter = .all
                }

                // 常驻库: 常用 / 密钥 / 自定义分组 — persistent and encrypted, unlike the in-memory feed.
                if pinboard.isLocked {
                    // Locked: the groups cannot be read, so one chip leads to the banner with the way out.
                    shelfChip("常驻库已锁定", icon: "lock.trianglebadge.exclamationmark.fill", total: 0,
                              active: activePinGroup != nil, tint: .red) {
                        filter = .pin(PinboardIDs.common)
                    }
                } else {
                    ForEach(pinboard.groups) { g in
                        shelfChip(g.name, icon: g.isSecretGroup ? "lock.fill" : "pin.fill", total: pinboard.count(in: g.id),
                                  active: activePinGroup == g.id, tint: Color(pinHex: g.color)) {
                            filter = .pin(g.id)
                        }
                        .contextMenu {
                            if !g.isBuiltIn {
                                Button { pinSheet = .group(g) } label: { Label("编辑分组", systemImage: "pencil") }
                            }
                        }
                    }
                    Button {
                        pinSheet = .group(nil)
                    } label: {
                        Image(systemName: "plus")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(PolaTheme.ink.opacity(0.7))
                            .frame(width: 32, height: 32)
                            .background(PolaTheme.card, in: Circle())
                            .overlay(Circle().strokeBorder(PolaTheme.hairline, style: StrokeStyle(lineWidth: 1, dash: [3, 3])))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("新建常驻分组")
                }

                Capsule()
                    .fill(PolaTheme.hairline)
                    .frame(width: 1.5, height: 18)

                ForEach(platformFilters, id: \.label) { f in
                    shelfChip(f.label, icon: f.icon, total: count(platform: f.label), active: filter == .platform(f.label), tint: PolaTheme.coral) {
                        filter = .platform(f.label)
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func shelfChip(_ label: String, icon: String?, total: Int, active: Bool, tint: Color, action: @escaping () -> Void) -> some View {
        Button {
            withAnimation(.snappy(duration: 0.22)) { action() }
        } label: {
            HStack(spacing: 5) {
                if let icon {
                    Image(systemName: icon)
                        .font(.caption2.weight(.semibold))
                }
                Text(label)
                    .font(.caption.weight(.semibold))
                if total > 0 {
                    Text("\(total)")
                        .font(.caption2.weight(.bold).monospacedDigit())
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(active ? Color.white.opacity(0.24) : Color.primary.opacity(0.07), in: Capsule())
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(active ? tint : PolaTheme.card, in: Capsule())
            .overlay(Capsule().strokeBorder(active ? Color.clear : PolaTheme.hairline, lineWidth: 1))
            .foregroundStyle(active ? Color.white : PolaTheme.ink)
        }
        .buttonStyle(.plain)
    }

    // MARK: - 常驻库 (persistent pinboard)

    @ViewBuilder
    private func pinboardRows(_ gid: String) -> some View {
        let group = pinboard.group(gid)
        if let reason = pinboard.lockReason {
            // Locked: nothing is shown and nothing can be added; the original file is never overwritten.
            PinboardLockNotice(reason: reason, onRetry: {
                pinboard.retry()
                showToast(pinboard.isLocked ? "仍然读不出，原文件未改动" : "常驻库已解锁", isError: pinboard.isLocked)
            }, onOpenSettings: { openSettings(.advanced) })
            .feedRow(top: 6, bottom: 14)
        } else {
            addEntryRow(group)
                .feedRow(top: 4, bottom: 6)

            let list = pinboard.items(in: gid, matching: searchText)
            if list.isEmpty {
                pinEmptyCard(group)
                    .feedRow(top: 6, bottom: 18)
            } else {
                ForEach(list) { item in
                    pinCard(item, group: group)
                        .feedRow(top: 8, bottom: 8)
                        .swipeActions(edge: .leading, allowsFullSwipe: true) {
                            Button {
                                copyPin(item)
                            } label: {
                                Label(item.secret ? "一键复制" : "复制", systemImage: "doc.on.doc.fill")
                            }
                            .tint(PolaTheme.coral)
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button {
                                pinSheet = .manage(item.id)
                            } label: {
                                Label("管理", systemImage: "slider.horizontal.3")
                            }
                            .tint(PolaTheme.cobalt)
                        }
                }
            }
        }
    }

    @ViewBuilder
    private func pinCard(_ item: PinItem, group: PinGroup?) -> some View {
        if item.secret {
            PinSecretCard(item: item, group: pinboard.group(item.gid) ?? group, copied: copiedPin == item.id,
                          onCopy: { copyPin(item) }, onManage: { pinSheet = .manage(item.id) })
        } else {
            PinPlainCard(item: item, group: group, copied: copiedPin == item.id,
                         onCopy: { copyPin(item) }, onManage: { pinSheet = .manage(item.id) })
        }
    }

    private func addEntryRow(_ group: PinGroup?) -> some View {
        Button {
            pinSheet = .new(group?.id ?? PinboardIDs.common)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "plus.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(PolaTheme.coral)
                Text("手动添加到「\(group?.name ?? PinboardStore.commonName)」")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(PolaTheme.ink)
                Spacer()
                Text(group?.isSecretGroup == true ? "加密保存 · 始终遮罩" : "加密保存 · 重启不丢")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(PolaTheme.card.opacity(0.7), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(PolaTheme.coral.opacity(0.35), style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
        }
        .buttonStyle(.plain)
    }

    private func pinEmptyCard(_ group: PinGroup?) -> some View {
        let searching = !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let secret = group?.isSecretGroup == true
        return VStack(spacing: 10) {
            Image(systemName: searching ? "magnifyingglass" : (secret ? "lock.rectangle.stack" : "pin"))
                .font(.title2)
                .foregroundStyle(.secondary)
            Text(searching ? "这个分组里没有匹配的条目" : "「\(group?.name ?? PinboardStore.commonName)」还是空的")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(PolaTheme.ink)
            Text(searching
                 ? (secret ? "密钥只能按备注名搜索，不会搜索密钥内容。" : "换个关键词试试。")
                 : (secret ? "在收到的卡片上点 📌 选「密钥」，或点上方手动添加。保存时会请你起一个明文显示的备注名。"
                           : "在收到的卡片上点 📌 收入，或点上方手动添加。常驻条目加密保存在本机，重启和升级都不会丢。"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(24)
        .frame(maxWidth: .infinity)
        .background(PolaTheme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(PolaTheme.hairline, lineWidth: 1))
    }

    @ViewBuilder
    private func pinSheetView(_ sheet: PinSheet) -> some View {
        switch sheet {
        case .remark(let pending):
            PinRemarkSheet(store: pinboard, pending: pending) { item in
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                showToast("已收入「\(pinboard.group(item.gid)?.name ?? PinboardStore.secretName)」· 备注名「\(item.title)」", isError: false)
            }
        case .new(let gid):
            PinEditorSheet(store: pinboard, gid: gid) { item in
                filter = .pin(item.gid)
                showToast("已添加「\(item.title)」", isError: false)
            }
        case .manage(let id):
            PinManageSheet(store: pinboard, access: pinAccess, itemID: id,
                           onCopy: { copyPin($0) }, onNotice: { showToast($0, isError: $1) })
        case .group(let editing):
            PinGroupSheet(store: pinboard, editing: editing) { result in
                filter = .pin(result?.id ?? PinboardIDs.common)
            }
        }
    }

    // MARK: - Hero Empty State

    private var emptyStateCard: some View {
        VStack(spacing: 20) {
            if !sync.isPaired {
                unpairedHero
            } else if !searchText.isEmpty || filter != .all {
                filteredEmptyCard
            } else {
                pairedReadyCard
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 8)
    }

    private var unpairedHero: some View {
        VStack(spacing: 20) {
            // Tactile Polaroid instant-film hero illustration
            VStack(spacing: 0) {
                ZStack {
                    LinearGradient(
                        colors: [Color(red: 0.12, green: 0.12, blue: 0.13), Color(red: 0.19, green: 0.18, blue: 0.17)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )

                    // Subtle darkroom aperture rings
                    Circle()
                        .strokeBorder(Color.white.opacity(0.07), lineWidth: 1)
                        .frame(width: 148, height: 148)
                    Circle()
                        .strokeBorder(Color.white.opacity(0.11), lineWidth: 1)
                        .frame(width: 104, height: 104)

                    VStack(spacing: 12) {
                        ZStack {
                            Circle()
                                .fill(PolaTheme.coral.opacity(0.18))
                                .frame(width: 64, height: 64)
                            Image(systemName: "camera.aperture")
                                .font(.system(size: 30, weight: .semibold))
                                .foregroundStyle(PolaTheme.coral)
                        }
                        Text("跨端剪贴板 · 像拍立得一样显影")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.92))
                    }
                }
                .frame(height: 186)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .padding(.top, 14)
                .padding(.horizontal, 14)

                // Polaroid wide white bottom chin
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("PolaClip · 你的边缘暗袋")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(PolaTheme.ink)
                        Text("Mac · Windows · Android · iPhone 无缝同步")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    PolaColorStripe(segmentWidth: 12, height: 4, spacing: 2.5)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 16)
            }
            .background(PolaTheme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(PolaTheme.hairline, lineWidth: 1))
            .shadow(color: .black.opacity(0.10), radius: 18, y: 10)

            // Three trust badges
            HStack(spacing: 8) {
                featureBadge(icon: "lock.shield.fill", title: "仅本机 Keychain", color: PolaTheme.emerald)
                featureBadge(icon: "faceid", title: "Face ID 机密锁", color: PolaTheme.cobalt)
                featureBadge(icon: "wifi", title: "局域网直连", color: PolaTheme.coral)
            }

            // Two thumb-friendly CTAs
            VStack(spacing: 10) {
                Button {
                    openSettings(.pairing)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "qrcode.viewfinder")
                            .font(.headline)
                        Text("扫描桌面端配对二维码")
                            .font(.headline.weight(.bold))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 15)
                    .background(PolaTheme.coral, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .foregroundStyle(.white)
                    .shadow(color: PolaTheme.coral.opacity(0.30), radius: 10, y: 5)
                }
                .buttonStyle(.plain)

                Button {
                    importPairingFromPasteboard()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "doc.on.clipboard")
                            .font(.subheadline.weight(.semibold))
                        Text("一键粘贴剪贴板配对码")
                            .font(.subheadline.weight(.semibold))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .background(PolaTheme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(PolaTheme.hairline, lineWidth: 1))
                    .foregroundStyle(PolaTheme.ink)
                }
                .buttonStyle(.plain)
            }

            if let sendStatus {
                toastPill(sendStatus, isError: sendIsError)
            }

            // Quick step caption
            Text("在电脑的 PolaClip 设置里点「添加设备」，扫二维码或粘贴配对链接，即可加入端到端加密同步组（v3）。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 12)
        }
    }

    private var pairedReadyCard: some View {
        VStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(PolaTheme.coral.opacity(0.12))
                    .frame(width: 56, height: 56)
                Image(systemName: "photo.on.rectangle.angled")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(PolaTheme.coral)
            }
            Text("暗袋已就绪，等待第一张显影卡片")
                .font(.headline.weight(.bold))
                .foregroundStyle(PolaTheme.ink)
            Text("在其他设备复制文本、链接或截图，就会立刻浮现在这里；也可以点下方按钮把 iPhone 剪贴板发过去。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            if !sync.devices.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(sync.devices) { d in
                            HStack(spacing: 5) {
                                Image(systemName: PolaTheme.platformSymbol(d.platform))
                                    .font(.caption2)
                                    .foregroundStyle(PolaTheme.platformColor(d.platform))
                                Text(d.name)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(PolaTheme.ink)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(PolaTheme.paper, in: Capsule())
                        }
                    }
                }
            }
        }
        .padding(22)
        .frame(maxWidth: .infinity)
        .background(PolaTheme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(PolaTheme.hairline, lineWidth: 1))
        .shadow(color: .black.opacity(0.05), radius: 10, y: 4)
    }

    private var filteredEmptyCard: some View {
        VStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.title2)
                .foregroundStyle(.secondary)
            Text("没有找到匹配的卡片")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(PolaTheme.ink)
            Button("查看全部") {
                withAnimation {
                    filter = .all
                    searchText = ""
                }
            }
            .font(.caption.weight(.bold))
            .foregroundStyle(PolaTheme.coral)
            .padding(.top, 2)
        }
        .padding(28)
        .frame(maxWidth: .infinity)
        .background(PolaTheme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(PolaTheme.hairline, lineWidth: 1))
    }

    private func featureBadge(icon: String, title: String, color: Color) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.caption2.weight(.bold))
                .foregroundStyle(color)
            Text(title)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(PolaTheme.ink.opacity(0.85))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 9)
        .padding(.horizontal, 6)
        .background(PolaTheme.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(PolaTheme.hairline, lineWidth: 0.8))
    }

    // MARK: - Polaroid Card

    private func polaroidCard(_ clip: PolaClipSyncClient.Clip) -> some View {
        let secret = Self.looksSecret(clip.text)
        let hidden = secret && !revealed.contains(clip.id)
        let pinned = pinboard.contains(text: clip.text)
        let pColor = PolaTheme.platformColor(clip.platform)

        return VStack(alignment: .leading, spacing: 0) {
            // Top photo print well — tap to zoom into full detail sheet (or Face ID unlock if locked secret)
            Button {
                if hidden {
                    reveal(clip.id)
                } else {
                    selectedClip = clip
                }
            } label: {
                HStack(alignment: .top, spacing: 10) {
                    FilmPerforations(color: pColor, count: clip.isImage ? 6 : 4)
                        .padding(.top, 4)

                    VStack(alignment: .leading, spacing: 10) {
                        if hidden {
                            confidentialWell
                        } else if clip.isImage {
                            LazyImageView(clip: clip)
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        } else if clip.kind.lowercased() == "link" || looksLikeURL(clip.text) {
                            linkWell(clip.text ?? "")
                        } else {
                            Text(clip.text ?? "")
                                .font(.system(.callout, design: .monospaced))
                                .foregroundStyle(PolaTheme.ink)
                                .lineLimit(5)
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(13)
                .background(PolaTheme.paper.opacity(0.55), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(PolaroidPressStyle())
            .padding(.top, 10)
            .padding(.horizontal, 10)

            // Polaroid bottom chin: device metadata + stripe + actions
            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    Image(systemName: PolaTheme.platformSymbol(clip.platform))
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(pColor)
                    Text(clip.device)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(PolaTheme.ink)
                        .lineLimit(1)
                }

                typeBadge(clip: clip, isSecret: secret)

                Spacer(minLength: 4)

                if copied == clip.id {
                    // Vermilion rubber-stamp "slam" feedback on the Polaroid chin.
                    Text("✓ COPIED")
                        .font(.system(size: 10, weight: .black, design: .monospaced))
                        .tracking(1.5)
                        .foregroundStyle(PolaTheme.coral)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .overlay(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .strokeBorder(PolaTheme.coral, lineWidth: 1.4)
                        )
                        .rotationEffect(.degrees(-4))
                        .transition(.scale(scale: 1.7).combined(with: .opacity))
                } else {
                    PolaColorStripe(segmentWidth: 8, height: 2.5, spacing: 2)
                }

                if !clip.isImage {
                    // 收入常驻库: 常用 / 密钥 / custom groups (a secret asks for its 备注名 first).
                    Menu {
                        ForEach(pinboard.groups) { g in
                            Button {
                                savePin(clip, gid: g.id)
                            } label: {
                                Label("收入「\(g.name)」", systemImage: g.isSecretGroup ? "lock.fill" : "pin")
                            }
                        }
                    } label: {
                        Image(systemName: pinned ? "pin.fill" : "pin")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(pinned ? PolaTheme.coral : .secondary)
                            .frame(width: 28, height: 28)
                            .background(pinned ? PolaTheme.coral.opacity(0.12) : Color.clear, in: Circle())
                    }
                    .accessibilityLabel(pinned ? "已在常驻库，可再收入其他分组" : "收入常驻库")
                }

                Button {
                    // A masked secret copies in one tap (verified per the user's setting) without being shown.
                    if hidden { copySecretClip(clip) } else { copy(clip) }
                } label: {
                    Image(systemName: hidden ? "doc.on.doc.fill" : "doc.on.doc")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(hidden ? PolaTheme.coral : .secondary)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(hidden ? "一键复制机密卡片" : "复制")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
        }
        .background(PolaTheme.card, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .strokeBorder(pinned ? PolaTheme.coral.opacity(0.35) : PolaTheme.hairline, lineWidth: pinned ? 1.2 : 1)
        )
        .shadow(color: .black.opacity(0.08), radius: 12, y: 5)
        .contextMenu {
            if !hidden {
                Button { copy(clip) } label: { Label("复制到本机剪贴板", systemImage: "doc.on.doc") }
            } else {
                Button { copySecretClip(clip) } label: { Label("一键复制（60 秒后清除）", systemImage: "doc.on.doc.fill") }
                Button { reveal(clip.id) } label: { Label("验证后显影 3 秒", systemImage: "faceid") }
            }
            if !clip.isImage {
                Button { savePin(clip, gid: PinboardIDs.common) } label: { Label("收入常驻库「常用」", systemImage: "pin") }
                Button { savePin(clip, gid: PinboardIDs.secret) } label: { Label("收入常驻库「密钥」", systemImage: "lock") }
            }
            Button { selectedClip = clip } label: { Label("查看完整卡片", systemImage: "doc.text.magnifyingglass") }
        }
        .transition(.opacity.combined(with: .move(edge: .top)))
    }

    private var confidentialWell: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(PolaTheme.coral.opacity(0.14))
                    .frame(width: 38, height: 38)
                Image(systemName: "faceid")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(PolaTheme.coral)
            }
            VStack(alignment: .leading, spacing: 3) {
                // Fixed mask: no characters, prefix / suffix or length of the secret.
                Text(PolaClipSecurity.fullMask)
                    .font(.caption.weight(.black).monospaced())
                    .tracking(1.5)
                    .foregroundStyle(PolaTheme.coral)
                Text("机密内容已隐藏 · 右下角一键复制，点按此处验证后显影 3 秒")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 6)
    }

    private func linkWell(_ text: String) -> some View {
        let host = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines))?.host ?? "网页链接"
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: "link")
                    .font(.caption2.weight(.bold))
                Text(host)
                    .font(.caption2.weight(.bold))
                    .lineLimit(1)
            }
            .foregroundStyle(PolaTheme.cobalt)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(PolaTheme.cobalt.opacity(0.10), in: Capsule())

            Text(text)
                .font(.system(.footnote, design: .monospaced))
                .foregroundStyle(PolaTheme.ink)
                .lineLimit(3)
                .multilineTextAlignment(.leading)
        }
    }

    @ViewBuilder
    private func typeBadge(clip: PolaClipSyncClient.Clip, isSecret: Bool) -> some View {
        let info: (String, Color) = {
            if isSecret { return ("机密", PolaTheme.coral) }
            if clip.isImage { return ("图片", PolaTheme.emerald) }
            if clip.kind.lowercased() == "link" || looksLikeURL(clip.text) { return ("链接", PolaTheme.cobalt) }
            return ("文本", Color.secondary)
        }()
        Text(info.0)
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(info.1)
            .padding(.horizontal, 6)
            .padding(.vertical, 2.5)
            .background(info.1.opacity(0.10), in: Capsule())
    }

    private func looksLikeURL(_ text: String?) -> Bool {
        guard let t = text?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else { return false }
        return t.hasPrefix("https://") || t.hasPrefix("http://")
    }

    // MARK: - Floating Bottom Quick-Send Dock

    private var bottomActionDock: some View {
        VStack(spacing: 8) {
            if let undoKey = lastDismissedKey {
                HStack(spacing: 10) {
                    Image(systemName: "trash")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text("已从本机列表移除")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(PolaTheme.ink)
                    Button("撤销") {
                        undoClearTask?.cancel()
                        withAnimation(.snappy(duration: 0.22)) {
                            dismissedKeys.remove(undoKey)
                            lastDismissedKey = nil
                        }
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    }
                    .font(.caption.weight(.black))
                    .foregroundStyle(PolaTheme.coral)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(PolaTheme.card, in: Capsule())
                .overlay(Capsule().strokeBorder(PolaTheme.hairline, lineWidth: 1))
                .shadow(color: .black.opacity(0.10), radius: 8, y: 4)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            } else if let sendStatus {
                toastPill(sendStatus, isError: sendIsError)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            HStack(spacing: 10) {
                Menu {
                    Button {
                        target = nil
                    } label: {
                        Label("所有在线设备", systemImage: target == nil ? "checkmark" : "antenna.radiowaves.left.and.right")
                    }
                    let peers = sync.devices.filter { $0.id != sync.deviceID }
                    if !peers.isEmpty {
                        Divider()
                        ForEach(peers) { d in
                            Button {
                                target = d
                            } label: {
                                Label("\(d.icon) \(d.name)", systemImage: target?.identity == d.identity ? "checkmark" : PolaTheme.platformSymbol(d.platform))
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: target != nil ? PolaTheme.platformSymbol(target?.platform) : "paperplane")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(PolaTheme.coral)
                        Text(target?.name ?? "所有设备")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(PolaTheme.ink)
                            .lineLimit(1)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .background(PolaTheme.card, in: Capsule())
                    .overlay(Capsule().strokeBorder(PolaTheme.hairline, lineWidth: 1))
                }

                Button {
                    sendClipboard()
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "arrow.up.doc.fill")
                            .font(.subheadline.weight(.semibold))
                        Text("发送剪贴板")
                            .font(.subheadline.weight(.bold))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(PolaTheme.coral, in: Capsule())
                    .foregroundStyle(.white)
                    .shadow(color: PolaTheme.coral.opacity(0.28), radius: 8, y: 4)
                }
                .buttonStyle(.plain)
            }
            .padding(8)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(PolaTheme.hairline, lineWidth: 1))
            .shadow(color: .black.opacity(0.12), radius: 16, y: 6)
        }
        .padding(.horizontal, 18)
        .padding(.bottom, 10)
    }

    private func toastPill(_ message: String, isError: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: isError ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                .font(.caption)
            Text(message)
                .font(.caption.weight(.semibold))
                .lineLimit(2)
        }
        .foregroundStyle(isError ? .white : PolaTheme.ink)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(isError ? Color.red.opacity(0.92) : PolaTheme.card, in: Capsule())
        .overlay(Capsule().strokeBorder(PolaTheme.hairline, lineWidth: isError ? 0 : 1))
        .shadow(color: .black.opacity(0.10), radius: 8, y: 4)
    }

    // MARK: - Actions (Original business & security logic preserved)

    private func dismissClip(_ clip: PolaClipSyncClient.Clip) {
        let key = Self.clipKey(clip)
        undoClearTask?.cancel()
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        withAnimation(.snappy(duration: 0.22)) {
            dismissedKeys.insert(key)
            lastDismissedKey = key
        }
        undoClearTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(3.5))
            if !Task.isCancelled {
                withAnimation(.easeOut(duration: 0.2)) {
                    if lastDismissedKey == key { lastDismissedKey = nil }
                }
            }
        }
    }

    private func showToast(_ message: String, isError: Bool) {
        statusClearTask?.cancel()
        withAnimation(.snappy(duration: 0.2)) {
            sendStatus = message
            sendIsError = isError
        }
        statusClearTask = Task { @MainActor in
            // §4.7 oversize / quota errors carry a full sentence — give them longer dwell.
            try? await Task.sleep(for: .seconds(isError ? 4.4 : 2.8))
            if !Task.isCancelled {
                withAnimation(.easeOut(duration: 0.2)) { sendStatus = nil }
            }
        }
    }

    private func importPairingFromPasteboard() {
        guard let raw = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            showToast("剪贴板里暂时没有文本配对码", isError: true)
            return
        }
        switch PairingIntake.evaluate(raw) {
        case .pending(let p):
            pendingQuickPair = p
        case .notice(let msg):
            showToast(msg, isError: true)
        case .ignore:
            showToast("剪贴板里不是配对链接", isError: true)
        }
    }

    private func sendClipboard() {
        // 一键复制 never echoes back into sync: while the copied secret is still on the pasteboard it is not sent.
        if pinAccess.isConcealedEcho(UIPasteboard.general.string) {
            showToast("这是刚从密钥卡一键复制的内容，不会发往其他设备", isError: true)
            return
        }
        if let image = UIPasteboard.general.image, let png = image.pngData(), UIPasteboard.general.string == nil {
            Task {
                do {
                    try await sync.send(text: "", kind: "image", targetDevice: target, data: png)
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    showToast("已发送图片到 \(target?.name ?? "所有设备")", isError: false)
                } catch {
                    showToast("发送失败：\(error.localizedDescription)", isError: true)
                }
            }
            return
        }
        guard let text = UIPasteboard.general.string, !text.isEmpty else {
            showToast("剪贴板里没有可发送的内容", isError: true)
            return
        }
        let kind = looksLikeURL(text) ? "link" : "text"
        Task {
            do {
                try await sync.send(text: text, kind: kind, targetDevice: target)
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                showToast("已发送到 \(target?.name ?? "所有设备")", isError: false)
            } catch {
                showToast("发送失败：\(error.localizedDescription)", isError: true)
            }
        }
    }

    private func copy(_ clip: PolaClipSyncClient.Clip, raw: Bool = false) {
        Task {
            await sync.copyToPasteboard(clip, raw: raw)
            if let text = clip.text, Self.looksSecret(text) { pinAccess.noteConcealedCopy(text) }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            stampCopied(clip.id)
        }
    }

    private func stampCopied(_ id: Int64) {
        Task {
            withAnimation(.snappy(duration: 0.18)) { copied = id }
            try? await Task.sleep(for: .seconds(1.4))
            if copied == id {
                withAnimation(.easeOut(duration: 0.2)) { copied = nil }
            }
        }
    }

    /// One-tap copy of a masked feed secret: verified per 「一键复制密钥前的验证」, local-only, gone after 60 s,
    /// never shown on screen and never echoed to other devices.
    private func copySecretClip(_ clip: PolaClipSyncClient.Clip) {
        guard let text = clip.text else { return }
        Task {
            let result = await pinAccess.authorize(reason: "复制机密卡片")
            guard result != .denied else {
                showToast("未通过验证，未复制", isError: true)
                return
            }
            await sync.copyToPasteboard(clip)
            pinAccess.noteConcealedCopy(text)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            stampCopied(clip.id)
            showToast("已复制机密卡片 · 60 秒后清除" + (result == .unprotected ? "（本机未设锁屏密码）" : ""), isError: false)
        }
    }

    /// 显影 puts plaintext on screen, so it always re-verifies (the 5-minute window does not apply).
    private func reveal(_ id: Int64) {
        Task {
            let result = await pinAccess.authorize(reason: "显影机密卡片", fresh: true)
            guard result != .denied else { return }
            revealed.insert(id)
            try? await Task.sleep(for: .seconds(3))
            revealed.remove(id)
        }
    }

    // MARK: - 常驻库 actions

    private func openSettings(_ tab: QRPairingView.Tab) {
        settingsTab = tab
        showPairingSheet = true
    }

    /// Detected secrets default to 密钥, everything else to 常用.
    private func defaultPinGroup(for clip: PolaClipSyncClient.Clip) -> String {
        Self.looksSecret(clip.text) ? PinboardIDs.secret : PinboardIDs.common
    }

    private func savePin(_ clip: PolaClipSyncClient.Clip, gid: String) {
        guard !clip.isImage, let text = clip.text, !text.isEmpty else {
            showToast("常驻库目前只支持文本与链接", isError: true)
            return
        }
        guard !pinboard.isLocked else {
            showToast("常驻库已锁定，请先到「高级与设备」处理", isError: true)
            return
        }
        if pinboard.isSecret(text: text, gid: gid) {
            // Into 密钥, or detected as a secret anywhere: the 备注名 prompt is mandatory.
            pinSheet = .remark(PendingPin(text: text, source: clip.device, gid: gid,
                                          suggestedTitle: pinboard.suggestedTitle(text: text, source: clip.device, secret: true)))
            return
        }
        let outcome = pinboard.pin(text: text, title: "", gid: gid, source: clip.device)
        if let item = outcome.item {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            showToast("已收入「\(pinboard.group(item.gid)?.name ?? PinboardStore.commonName)」", isError: false)
        } else {
            showToast(outcome.errorMessage ?? "保存失败", isError: true)
        }
    }

    /// 一键复制 for a pinned entry. A secret is verified per the user's setting, written local-only with a 60 s
    /// expiry and never rendered; an ordinary entry is a plain local-only copy.
    private func copyPin(_ item: PinItem) {
        guard item.secret else {
            pinAccess.copyPlain(item.text)
            stampPin(item.id)
            showToast(PinboardCopy.plainToast(title: item.title), isError: false)
            return
        }
        Task {
            let result = await pinAccess.copySecret(item.text, title: item.title)
            guard result != .denied else {
                showToast("未通过验证，未复制", isError: true)
                return
            }
            stampPin(item.id)
            showToast(PinboardCopy.concealedToast(title: item.title) + (result == .unprotected ? "（本机未设锁屏密码）" : ""), isError: false)
        }
    }

    private func stampPin(_ id: String) {
        Task {
            withAnimation(.snappy(duration: 0.18)) { copiedPin = id }
            try? await Task.sleep(for: .seconds(1.6))
            if copiedPin == id {
                withAnimation(.easeOut(duration: 0.2)) { copiedPin = nil }
            }
        }
    }

    /// Shared with the keyboard / App Group filter, so the same clip is a secret everywhere.
    static func looksSecret(_ text: String?) -> Bool { PolaClipSecurity.looksSecret(text) }

    #if targetEnvironment(simulator)
    /// Interactive Simulator-only preview of the exact `640×176` PiP narrow strip.
    /// Real iPhones invoke system `AVPictureInPictureController` natively across all apps.
    private var simulatorFloatingPiPOverlay: some View {
        let previewImg = pip.renderPreviewImage(for: currentPiPSnapshot())
        return HStack {
            Spacer()
            if simPiPDockedRight {
                // Ultra-minimal edge-docked vertical strip (tap to expand)
                Button {
                    withAnimation(.snappy(duration: 0.25)) { simPiPDockedRight = false }
                } label: {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(Color(red: 0.14, green: 0.14, blue: 0.13).opacity(0.65))
                        .frame(width: 5, height: 38)
                        .overlay(
                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.25), lineWidth: 0.5)
                        )
                        .padding(.vertical, 10)
                        .padding(.leading, 12) // generous invisible hit target without visual bulk
                        .padding(.trailing, 2)
                }
                .buttonStyle(.plain)
            } else {
                ZStack(alignment: .topTrailing) {
                    Image(uiImage: previewImg)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 248)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
                        .shadow(color: .black.opacity(0.32), radius: 16, y: 8)
                        .gesture(
                            DragGesture(minimumDistance: 12)
                                .onEnded { value in
                                    if value.translation.width > 45 {
                                        withAnimation(.snappy(duration: 0.25)) { simPiPDockedRight = true }
                                    } else {
                                        withAnimation(.snappy(duration: 0.25)) {
                                            simPiPOffsetY = min(max(simPiPOffsetY + value.translation.height, -340), -110)
                                        }
                                    }
                                }
                        )

                    HStack(spacing: 4) {
                        Button {
                            withAnimation(.snappy(duration: 0.25)) { simPiPDockedRight = true }
                        } label: {
                            Image(systemName: "chevron.right.to.line")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 22, height: 22)
                                .background(.black.opacity(0.55), in: Circle())
                        }
                        Button {
                            withAnimation(.snappy(duration: 0.2)) { simFloatingPiP = false }
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 22, height: 22)
                                .background(.black.opacity(0.55), in: Circle())
                        }
                    }
                    .padding(6)
                }
                .padding(.trailing, 12)
            }
        }
        .offset(y: simPiPOffsetY)
        .transition(.move(edge: .trailing).combined(with: .opacity))
    }
    #endif
}

// MARK: - Compliant PiP Live Preview Control Sheet

private struct PiPControlSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var pip: PolaClipPiPController
    let snapshot: PolaClipPiPController.Snapshot
    let onStartOrStop: () -> Void
    let isSimPreviewActive: Bool

    private var active: Bool { pip.isActive || isSimPreviewActive }

    var body: some View {
        NavigationStack {
            ZStack {
                PolaTheme.paper.ignoresSafeArea()
                VStack(alignment: .leading, spacing: 18) {
                    // Live 1:1 preview of the actual 640x176 AVSampleBufferDisplayLayer render
                    VStack(alignment: .leading, spacing: 8) {
                        Text("实时悬浮条预览（640 × 176 窄条）")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.secondary)
                        Image(uiImage: pip.renderPreviewImage(for: snapshot))
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(PolaTheme.hairline, lineWidth: 1))
                            .shadow(color: .black.opacity(0.18), radius: 14, y: 6)
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        guideRow(icon: "doc.on.clipboard.fill", color: PolaTheme.coral, title: "电脑复制 → 微信直接粘贴", detail: "悬浮窗开启期间，电脑新同步的非敏感文本/链接会自动写入本机剪贴板（localOnly）。")
                        guideRow(icon: "arrow.right.to.line.compact", color: PolaTheme.cobalt, title: "向屏幕侧边一推即可隐藏", detail: "使用 iOS 原生画中画手势向屏幕左/右边缘轻推，即可收成极细侧边小拉手，不挡任何内容。")
                        guideRow(icon: "lock.shield.fill", color: PolaTheme.emerald, title: "合规与隐私零妥协", detail: "仅用户手动开启，机密卡片绝不展示明文，音频通道使用 .mixWithOthers 不打断音乐或语音。")
                    }
                    .padding(14)
                    .background(PolaTheme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(PolaTheme.hairline, lineWidth: 1))

                    Button {
                        onStartOrStop()
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: active ? "pip.exit" : "pip.enter")
                                .font(.headline)
                            Text(buttonTitle)
                                .font(.headline.weight(.bold))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(active ? Color.secondary.opacity(0.22) : PolaTheme.coral, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .foregroundStyle(active ? PolaTheme.ink : .white)
                    }
                    .buttonStyle(.plain)

                    if !pip.isSupported {
                        Text("注：当前运行在 iOS 模拟器中，系统画中画 API 仅在真机 iPhone 生效；上方按钮可在模拟器内预览同等比例的悬浮条与吸边隐藏交互。")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()
                }
                .padding(18)
            }
            .navigationTitle("实时悬浮预览窗")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }.fontWeight(.semibold)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var buttonTitle: String {
        if pip.isSupported {
            return pip.isActive ? "关闭系统画中画" : "开启系统画中画悬浮窗"
        }
        return isSimPreviewActive ? "关闭模拟器悬浮预览" : "在屏幕内体验悬浮条（支持吸边）"
    }

    private func guideRow(icon: String, color: Color, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(color)
                .frame(width: 22)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.footnote.weight(.bold)).foregroundStyle(PolaTheme.ink)
                Text(detail).font(.caption2).foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Card Detail Sheet

private struct ClipDetailSheet: View {
    @Environment(\.dismiss) private var dismiss
    let clip: PolaClipSyncClient.Clip
    let isPinned: Bool
    let isSecret: Bool
    let isRevealed: Bool
    let stripMarkdownEnabled: Bool
    let onPin: () -> Void
    let onCopy: () -> Void
    let onCopyRaw: () -> Void
    let onReveal: () -> Void

    private var hidden: Bool { isSecret && !isRevealed }
    private var hasMarkdown: Bool { !isSecret && !clip.isImage && PolaClipMarkdownStripper.containsMarkdown(clip.text) }

    var body: some View {
        NavigationStack {
            ZStack {
                PolaTheme.paper.ignoresSafeArea()
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        // Source metadata header
                        HStack(spacing: 8) {
                            Image(systemName: PolaTheme.platformSymbol(clip.platform))
                                .foregroundStyle(PolaTheme.platformColor(clip.platform))
                            Text(clip.device)
                                .font(.subheadline.weight(.bold))
                            Text("· \(PolaTheme.platformLabel(clip.platform))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            PolaColorStripe(segmentWidth: 18, height: 3, spacing: 0)
                        }

                        // Full content frame
                        Group {
                            if hidden {
                                VStack(spacing: 12) {
                                    Image(systemName: "faceid")
                                        .font(.largeTitle)
                                        .foregroundStyle(PolaTheme.coral)
                                    Text(PolaClipSecurity.fullMask)
                                        .font(.headline.weight(.black).monospaced())
                                        .foregroundStyle(PolaTheme.coral)
                                    Button("验证后显影 3 秒") { onReveal() }
                                        .font(.subheadline.weight(.bold))
                                        .padding(.horizontal, 16)
                                        .padding(.vertical, 10)
                                        .background(PolaTheme.coral, in: Capsule())
                                        .foregroundStyle(.white)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 32)
                            } else if clip.isImage {
                                LazyImageView(clip: clip)
                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            } else {
                                Text(clip.text ?? "")
                                    .font(.system(.body, design: .monospaced))
                                    .foregroundStyle(PolaTheme.ink)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        .padding(16)
                        .background(PolaTheme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(PolaTheme.hairline, lineWidth: 1))

                        // Action buttons
                        HStack(spacing: 10) {
                            if !hidden {
                                Button {
                                    onCopy()
                                    dismiss()
                                } label: {
                                    Label(hasMarkdown && stripMarkdownEnabled ? "复制纯文本" : "复制（仅本机）", systemImage: "doc.on.doc")
                                        .font(.subheadline.weight(.bold))
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 13)
                                        .background(PolaTheme.coral, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                        .foregroundStyle(.white)
                                }
                                .buttonStyle(.plain)
                            }

                            if !clip.isImage {
                                Button {
                                    onPin()
                                } label: {
                                    Label(isPinned ? "已在常驻库" : "收入常驻库", systemImage: isPinned ? "pin.fill" : "pin")
                                        .font(.subheadline.weight(.semibold))
                                        .frame(maxWidth: hidden ? .infinity : nil)
                                        .padding(.horizontal, 18)
                                        .padding(.vertical, 13)
                                        .background(PolaTheme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(PolaTheme.hairline, lineWidth: 1))
                                        .foregroundStyle(isPinned ? PolaTheme.coral : PolaTheme.ink)
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        if !hidden && hasMarkdown && stripMarkdownEnabled {
                            Button {
                                onCopyRaw()
                                dismiss()
                            } label: {
                                Label("复制 Markdown 原文", systemImage: "chevron.left.forwardslash.chevron.right")
                                    .font(.subheadline.weight(.semibold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 12)
                                    .background(PolaTheme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(PolaTheme.hairline, lineWidth: 1))
                                    .foregroundStyle(PolaTheme.ink)
                            }
                            .buttonStyle(.plain)
                        }

                        if !hidden, let raw = clip.text?.trimmingCharacters(in: .whitespacesAndNewlines),
                           let url = URL(string: raw),
                           let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
                            Link(destination: url) {
                                Label("在 Safari 中打开链接", systemImage: "safari")
                                    .font(.subheadline.weight(.semibold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 12)
                                    .background(PolaTheme.cobalt.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                    .foregroundStyle(PolaTheme.cobalt)
                            }
                        }
                    }
                    .padding(18)
                }
            }
            .navigationTitle("卡片详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// Loads image cards on demand via `/api/history/{id}/raw` (hub sends no bytes with `meta=1`).
private struct LazyImageView: View {
    @EnvironmentObject private var sync: PolaClipSyncClient
    let clip: PolaClipSyncClient.Clip
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: 220)
            } else {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(0.06))
                    .frame(height: 140)
                    .overlay(ProgressView())
            }
        }
        .task(id: clip.id) {
            if let data = await sync.imageData(for: clip) { image = UIImage(data: data) }
        }
    }
}

/// One-time code: shown for up to 60 s, then auto-burned. Never written to history.
private struct OTPBanner: View {
    @EnvironmentObject private var sync: PolaClipSyncClient

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let left = max(0, Int((sync.otpExpiry ?? context.date).timeIntervalSince(context.date).rounded(.up)))
            let progress = min(max(Double(left) / PolaClipSyncClient.otpDefaultTTL, 0), 1)
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center) {
                    HStack(spacing: 6) {
                        Image(systemName: "flame.fill")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(PolaTheme.coral)
                        Text("一次性验证码 · \(left)s 后自动焚毁")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(PolaTheme.ink)
                    }
                    Spacer()
                    Button {
                        sync.burnOTP()
                    } label: {
                        Text("立即焚毁")
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(PolaTheme.coral.opacity(0.14), in: Capsule())
                            .foregroundStyle(PolaTheme.coral)
                    }
                    .buttonStyle(.plain)
                }

                HStack(alignment: .center) {
                    Text(sync.lastOTP ?? "")
                        .font(.system(size: 28, weight: .black, design: .monospaced))
                        .tracking(5)
                        .foregroundStyle(PolaTheme.ink)
                    Spacer()
                    Text("已复制到本机")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(PolaTheme.emerald)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(PolaTheme.emerald.opacity(0.12), in: Capsule())
                }

                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.primary.opacity(0.08))
                        Capsule().fill(PolaTheme.coral)
                            .frame(width: geo.size.width * progress)
                    }
                }
                .frame(height: 4)
            }
            .padding(14)
            .background(PolaTheme.card, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).strokeBorder(PolaTheme.coral.opacity(0.38), lineWidth: 1.2))
            .shadow(color: PolaTheme.coral.opacity(0.12), radius: 12, y: 4)
        }
    }
}
