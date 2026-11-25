import SwiftUI
import AVFoundation
import UIKit

/// 3-tab grouped Settings & Pairing Studio — 1:1 aligned with Android `SettingsActivity` (`8c995be`):
/// 1. 连接与配对 (QR viewfinder, E2EE room creation/join, classic LAN hub, online devices, 10 s masked reveal)
/// 2. 剪贴与隐私 (Auto-strip Markdown, Sync secrets toggle, PolaClip Keyboard guide)
/// 3. 高级与设备 (Custom device name, disconnect/unpair, supported URI reference)
struct QRPairingView: View {
    enum Tab: String, CaseIterable, Identifiable {
        case pairing = "连接与配对"
        case privacy = "剪贴与隐私"
        case advanced = "高级与设备"
        var id: String { rawValue }
    }

    @EnvironmentObject private var sync: PolaClipSyncClient
    @State private var tab: Tab = .pairing
    @State private var code = ""
    @State private var status = "对准桌面端或 Android 的 E2EE / 局域网配对二维码，或粘贴配对链接"
    @State private var pending: PendingPairing?
    /// Bumped to re-arm the scanner after a cancelled / failed confirmation.
    @State private var scanGeneration = 0
    @State private var revealed = false
    @State private var revealTask: Task<Void, Never>?
    @State private var deviceNameDraft = ""
    @State private var showUnpairConfirm = false

    @AppStorage(PolaClipSyncClient.syncSecretsKey, store: PolaClipSharedStore.defaults) private var syncSecrets = false
    @AppStorage(PolaClipSyncClient.stripMarkdownKey, store: PolaClipSharedStore.defaults) private var stripMarkdown = true

    var body: some View {
        ZStack {
            PolaTheme.paper.ignoresSafeArea()

            VStack(spacing: 0) {
                // 3-tab segmented switcher (aligned with Android SettingsActivity)
                tabSwitcher
                    .padding(.horizontal, 18)
                    .padding(.top, 10)
                    .padding(.bottom, 8)

                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if let problem = sync.authProblem {
                            HStack(spacing: 10) {
                                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
                                Text(problem).font(.caption.weight(.semibold)).foregroundStyle(.red)
                            }
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.red.opacity(0.09), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }

                        switch tab {
                        case .pairing:
                            if sync.isPaired {
                                currentPairingCard
                            }
                            e2eeQuickCreateCard
                            viewfinderCard
                            manualPairingCard
                        case .privacy:
                            clipboardPrivacyCard
                            keyboardGuideCard
                        case .advanced:
                            deviceIdentityCard
                            supportedFormatsCard
                            if sync.isPaired {
                                disconnectCard
                            }
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 6)
                    .padding(.bottom, 28)
                }
                .scrollDismissesKeyboard(.interactively)
            }
        }
        .navigationTitle("配对与设置")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { deviceNameDraft = sync.displayDeviceName }
        .pairingConfirmation($pending, sync: sync) { ok, target in
            if ok { status = "已配对 \(target)" } else { status = "已取消，未更改配对"; scanGeneration += 1 }
        }
        .alert("断开当前同步配对？", isPresented: $showUnpairConfirm) {
            Button("断开并清除本地密钥", role: .destructive) {
                sync.unpair()
                mask()
                status = "已断开连接并清除本地凭据"
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("断开后将停止同步，并从本机 Keychain 删除当前房间/主机密钥。您可以随时重新扫码加入。")
        }
        .onDisappear { mask() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in mask() }
    }

    // MARK: - Top 3-Tab Switcher

    private var tabSwitcher: some View {
        HStack(spacing: 6) {
            ForEach(Tab.allCases) { item in
                let active = tab == item
                Button {
                    withAnimation(.snappy(duration: 0.2)) { tab = item }
                } label: {
                    Text(item.rawValue)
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

    // MARK: - Tab 1: Pairing & E2EE

    private var e2eeQuickCreateCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("悉尼 E2EE 端到端加密中继", systemImage: "lock.icloud.fill")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(PolaTheme.ink)
                Spacer()
                Text("AES-256-GCM")
                    .font(.system(size: 10, weight: .bold).monospaced())
                    .foregroundStyle(PolaTheme.emerald)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(PolaTheme.emerald.opacity(0.12), in: Capsule())
            }

            Text(PolaClipRelayCrypto.disclaimer)
                .font(.caption2)
                .foregroundStyle(.secondary)

            HStack(spacing: 10) {
                Button {
                    if let cfg = sync.createE2EERoom() {
                        status = "已创建并连接 E2EE 房间 \(cfg.roomPrefix)…，可复制配对码给其他设备"
                    } else {
                        status = "创建房间失败（Keychain 写入异常）"
                    }
                } label: {
                    Label(sync.isE2EE ? "新建/重置加密房间" : "一键创建 E2EE 房间", systemImage: "plus.circle.fill")
                        .font(.caption.weight(.bold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(PolaTheme.coral.opacity(0.13), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .foregroundStyle(PolaTheme.coral)
                }
                .buttonStyle(.plain)

                Button {
                    if let paste = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines), !paste.isEmpty {
                        code = paste
                        _ = intake(paste)
                    } else {
                        status = "剪贴板里暂时没有配对链接"
                    }
                } label: {
                    Label("粘贴配对码", systemImage: "doc.on.clipboard")
                        .font(.caption.weight(.bold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(PolaTheme.paper, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .foregroundStyle(PolaTheme.ink)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .background(PolaTheme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(PolaTheme.hairline, lineWidth: 1))
    }

    private var viewfinderCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack {
                QRScannerView(generation: scanGeneration) { raw in intake(raw) }
                    .frame(height: 210)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                ViewfinderOverlay()
                    .padding(32)
                    .allowsHitTesting(false)

                VStack {
                    Spacer()
                    Text("将桌面端或 Android 配对二维码放入取景框")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(.black.opacity(0.55), in: Capsule())
                        .padding(.bottom, 12)
                }
                .allowsHitTesting(false)
            }

            HStack(spacing: 6) {
                Image(systemName: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .padding(12)
        .background(PolaTheme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(PolaTheme.hairline, lineWidth: 1))
        .shadow(color: .black.opacity(0.05), radius: 8, y: 3)
    }

    private var manualPairingCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("手动输入配对链接", systemImage: "key.horizontal.fill")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(PolaTheme.ink)

            TextEditor(text: $code)
                .font(.system(.footnote, design: .monospaced))
                .frame(minHeight: 70, maxHeight: 96)
                .padding(8)
                .scrollContentBackground(.hidden)
                .background(PolaTheme.paper, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(PolaTheme.hairline, lineWidth: 1))

            Button {
                _ = intake(code)
            } label: {
                Text("解析并加入同步")
                    .font(.subheadline.weight(.bold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? PolaTheme.coral.opacity(0.35) : PolaTheme.coral, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            .disabled(code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(14)
        .background(PolaTheme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(PolaTheme.hairline, lineWidth: 1))
    }

    private var currentPairingCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(sync.isE2EE ? "当前 E2EE 房间" : "当前同步主机", systemImage: sync.isE2EE ? "lock.shield.fill" : "server.rack")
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
            }

            VStack(alignment: .leading, spacing: 4) {
                if let room = sync.e2eeRoom {
                    Text(room.relay).font(.system(.caption, design: .monospaced)).foregroundStyle(PolaTheme.ink)
                    Text("房间号：\(room.roomPrefix)…（端到端密钥仅存本机 Keychain）")
                        .font(.caption2).foregroundStyle(.secondary)
                } else {
                    ForEach(sync.hubCandidates, id: \.self) { url in
                        Text(url).font(.system(.caption, design: .monospaced)).foregroundStyle(PolaTheme.ink)
                    }
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(PolaTheme.paper, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            if !sync.devices.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("在线设备（\(sync.devices.count)）")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    ForEach(sync.devices) { d in
                        HStack(spacing: 8) {
                            Image(systemName: PolaTheme.platformSymbol(d.platform))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(PolaTheme.platformColor(d.platform))
                                .frame(width: 22)
                            Text(d.name)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(PolaTheme.ink)
                            Spacer()
                            Text(PolaTheme.platformLabel(d.platform))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 3)
                    }
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                Text("本机配对码（含同步密钥，仅发给自己的设备）")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                Text(revealed ? sync.pairingCode : PolaClipSecurity.fullMask)
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(revealed ? PolaTheme.ink : PolaTheme.coral)
                    .textSelection(.disabled)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(PolaTheme.paper, in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                HStack(spacing: 10) {
                    Button {
                        revealed ? mask() : reveal()
                    } label: {
                        Label(revealed ? "立即隐藏" : "显示 \(Int(PolaClipSecurity.pairingRevealSeconds)) 秒", systemImage: revealed ? "eye.slash" : "eye")
                            .font(.caption.weight(.bold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .background(PolaTheme.paper, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .foregroundStyle(PolaTheme.ink)
                    }
                    .buttonStyle(.plain)

                    Button {
                        status = sync.copyPairingCode() ? "已复制配对码（仅本机，60 秒后自动清除）" : "尚未配对"
                    } label: {
                        Label("复制配对码", systemImage: "doc.on.doc")
                            .font(.caption.weight(.bold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .background(PolaTheme.coral.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .foregroundStyle(PolaTheme.coral)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(14)
        .background(PolaTheme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(PolaTheme.hairline, lineWidth: 1))
    }

    // MARK: - Tab 2: Clipboard & Privacy

    private var clipboardPrivacyCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("剪贴板策略", systemImage: "hand.raised.fill")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(PolaTheme.ink)

            Toggle(isOn: $stripMarkdown) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("自动清除 Markdown 格式（默认开）")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(PolaTheme.ink)
                    Text("复制时自动去掉 **加粗**、### 标题、代码块围栏等符号，方便直接贴进微信；卡片详情页仍支持「复制原文」。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .tint(PolaTheme.coral)

            Divider()

            Toggle(isOn: $syncSecrets) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("同步密钥类内容（密码 / API Key / Token）")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(PolaTheme.ink)
                    Text("默认关闭：识别为密钥的内容不会发往其他设备，且永远不会进入自定义键盘扩展。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .tint(PolaTheme.coral)
        }
        .padding(14)
        .background(PolaTheme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(PolaTheme.hairline, lineWidth: 1))
    }

    private var keyboardGuideCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("快捷键盘与系统分享", systemImage: "keyboard")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(PolaTheme.ink)

            Text("1. 前往 iOS 设置 → 通用 → 键盘 → 添加「PolaClip」并开启允许完全访问，即可在微信等任意 App 一键贴入非敏感历史卡片。\n2. 键盘扩展在系统权限与编译层均彻底隔离同步密钥，零联网请求。\n3. 在任意 App 点系统「分享 → PolaClip」即可直接发往电脑。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineSpacing(3)
        }
        .padding(14)
        .background(PolaTheme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(PolaTheme.hairline, lineWidth: 1))
    }

    // MARK: - Tab 3: Advanced & Device

    private var deviceIdentityCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("本机设备名称", systemImage: "iphone")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(PolaTheme.ink)

            HStack(spacing: 8) {
                TextField("例如：Xin 的 iPhone", text: $deviceNameDraft)
                    .font(.subheadline)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(PolaTheme.paper, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(PolaTheme.hairline, lineWidth: 1))

                Button("保存") {
                    sync.displayDeviceName = deviceNameDraft
                    if sync.isPaired { sync.start() }
                    status = "设备名称已更新为 \(sync.displayDeviceName)"
                }
                .font(.subheadline.weight(.bold))
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(PolaTheme.coral, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .foregroundStyle(.white)
                .buttonStyle(.plain)
            }

            Text("设备 ID：\(sync.deviceID.prefix(8))…")
                .font(.caption2.monospaced())
                .foregroundStyle(.secondary)
        }
        .padding(14)
        .background(PolaTheme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(PolaTheme.hairline, lineWidth: 1))
    }

    private var supportedFormatsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("支持的配对格式", systemImage: "doc.plaintext")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(PolaTheme.ink)
            Text("• polaclip://e2ee?relay=…&room=…&auth=…&key=…\n• polaclip://pair?hub=…&token=…\n• http(s)://host:port/#pair=<token>")
                .font(.system(.caption2, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineSpacing(3)
        }
        .padding(14)
        .background(PolaTheme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(PolaTheme.hairline, lineWidth: 1))
    }

    private var disconnectCard: some View {
        Button {
            showUnpairConfirm = true
        } label: {
            Label("断开当前房间 / 同步主机", systemImage: "rectangle.portrait.and.arrow.right")
                .font(.subheadline.weight(.bold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
                .background(Color.red.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .foregroundStyle(.red)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Pairing intake & Secure Reveal

    @discardableResult
    private func intake(_ raw: String) -> Bool {
        switch PairingIntake.evaluate(raw) {
        case .pending(let p):
            pending = p
            return true
        case .notice(let n):
            status = n
            return PolaClipPairing.isE2EEInvite(raw)
        }
    }

    private func reveal() {
        if Self.screenIsCaptured {
            status = "正在录屏或投屏，已拒绝显示配对码"
            return
        }
        revealed = true
        revealTask?.cancel()
        revealTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(PolaClipSecurity.pairingRevealSeconds))
            if !Task.isCancelled { revealed = false }
        }
    }

    private func mask() {
        revealTask?.cancel()
        revealed = false
    }

    private static var screenIsCaptured: Bool {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .contains { $0.traitCollection.sceneCaptureState == .active }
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
