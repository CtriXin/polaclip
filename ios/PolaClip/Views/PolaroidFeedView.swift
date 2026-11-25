import SwiftUI
import LocalAuthentication

struct PolaroidFeedView: View {
    @EnvironmentObject private var sync: PolaClipSyncClient
    @State private var filter = "全部"
    @State private var target: PolaClipSyncClient.Device?
    @State private var copied: Int64?
    @State private var revealed: Set<Int64> = []
    @State private var sendStatus: String?

    private let filters: [(label: String, platforms: Set<String>)] = [
        ("全部", []), ("Mac", ["macos"]), ("Win", ["windows"]), ("Fold", ["android"]), ("iPhone", ["ios"]),
    ]

    private var visibleClips: [PolaClipSyncClient.Clip] {
        guard let platforms = filters.first(where: { $0.label == filter })?.platforms, !platforms.isEmpty else { return sync.clips }
        return sync.clips.filter { platforms.contains(($0.platform ?? "").lowercased()) }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color("Paper").ignoresSafeArea()
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        header
                        if let problem = sync.authProblem {
                            Label(problem, systemImage: "exclamationmark.triangle.fill")
                                .font(.caption.weight(.semibold)).foregroundStyle(.red)
                                .padding(12)
                                .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                        }
                        if sync.lastOTP != nil { OTPBanner() }
                        devicePorts
                        if visibleClips.isEmpty { emptyState }
                        LazyVStack(spacing: 16) { ForEach(visibleClips) { card($0) } }
                    }
                    .padding(20)
                }
            }
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("拍立贴").font(.system(size: 34, weight: .black, design: .rounded))
                Text(sync.authProblem != nil ? "已停止 · 请重新配对" : (sync.connected ? "在线 · 你的边缘暗袋" : (sync.isPaired ? "连接中 · 等待设备口" : "未配对 · 点右侧扫码")))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            NavigationLink { QRPairingView() } label: { Image(systemName: "qrcode.viewfinder").font(.title2) }
        }
    }

    private var devicePorts: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("ONLINE DEVICE PORTS").font(.caption2.weight(.bold)).tracking(1)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    ForEach(filters, id: \.label) { f in
                        Button { filter = f.label } label: {
                            Text(f.label).font(.caption.weight(.semibold))
                                .padding(.horizontal, 12).padding(.vertical, 8)
                                .background(filter == f.label ? Color.accentColor : Color.primary.opacity(0.08), in: Capsule())
                                .foregroundStyle(filter == f.label ? Color.white : Color.primary)
                        }
                    }
                    Menu {
                        Button("所有设备") { target = nil }
                        ForEach(sync.devices.filter { $0.id != sync.deviceID }) { d in
                            Button("\(d.icon) \(d.name)") { target = d }
                        }
                    } label: { Label(target?.name ?? "发送到设备", systemImage: "paperplane") }
                    .font(.caption)
                    Button { sendClipboard() } label: { Label("发送剪贴板", systemImage: "doc.on.clipboard") }
                        .font(.caption)
                }
            }
            if let sendStatus { Text(sendStatus).font(.caption2).foregroundStyle(.secondary) }
        }
    }

    private var emptyState: some View {
        Text(sync.isPaired ? "还没有卡片。在其他设备复制内容，会像拍立得一样显影在这里。" : "先在 Mac / Windows 的 PolaClip 设置里显示配对二维码，再点右上角扫码。")
            .font(.footnote).foregroundStyle(.secondary).padding(.vertical, 24)
    }

    private func sendClipboard() {
        guard let text = UIPasteboard.general.string, !text.isEmpty else { sendStatus = "剪贴板里没有文本"; return }
        Task {
            do {
                try await sync.send(text: text, targetDevice: target)
                sendStatus = "已发送到 \(target?.name ?? "所有设备")"
            } catch { sendStatus = "发送失败：\(error.localizedDescription)" }
        }
    }

    // MARK: Cards

    private func card(_ clip: PolaClipSyncClient.Clip) -> some View {
        let secret = Self.looksSecret(clip.text)
        let hidden = secret && !revealed.contains(clip.id)
        return Button {
            if hidden { reveal(clip.id) } else { copy(clip) }
        } label: {
            HStack(alignment: .top, spacing: 12) {
                perforations(for: clip.platform)
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(clip.device).font(.caption.weight(.bold))
                        Spacer()
                        Text(clip.platform ?? "device").font(.caption2).foregroundStyle(.secondary)
                    }
                    if hidden {
                        // Fixed mask: no characters, prefix / suffix or length of the secret.
                        Text(PolaClipSecurity.fullMask).font(.caption.weight(.black)).tracking(2).foregroundStyle(Color.accentColor)
                        Text("点按 Face ID / Touch ID 解锁").font(.caption).foregroundStyle(.secondary)
                    } else if clip.isImage {
                        LazyImageView(clip: clip)
                    } else {
                        Text(clip.text ?? "").font(.system(.body, design: .monospaced)).lineLimit(4).foregroundStyle(Color("Ink"))
                    }
                    if copied == clip.id {
                        Text("✓ COPIED").font(.caption.weight(.black)).foregroundStyle(Color.accentColor).rotationEffect(.degrees(-7))
                    }
                    microStripe
                }
                .padding(14)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color("Card"), in: RoundedRectangle(cornerRadius: 5))
            .shadow(color: .black.opacity(0.12), radius: 10, y: 5)
            .rotationEffect(.degrees(Double(clip.id % 3) - 1))
        }
        .buttonStyle(.plain)
        .transition(.opacity.combined(with: .move(edge: .top)))
    }

    /// R2-01 three-colour micro stripe on the Polaroid's bottom border.
    private var microStripe: some View {
        HStack(spacing: 2) {
            Color(red: 1, green: 0.353, blue: 0.212).frame(width: 14, height: 3)
            Color(red: 0.96, green: 0.76, blue: 0.2).frame(width: 14, height: 3)
            Color(red: 0.2, green: 0.45, blue: 0.85).frame(width: 14, height: 3)
        }
    }

    private func perforations(for platform: String?) -> some View {
        VStack(spacing: 5) { ForEach(0..<6, id: \.self) { _ in Circle().fill(perforationColor(platform)).frame(width: 5, height: 5) } }
            .padding(.top, 4)
    }

    private func perforationColor(_ platform: String?) -> Color {
        switch platform?.lowercased() {
        case "macos": return .gray
        case "windows": return .cyan
        case "android": return Color(red: 0.55, green: 0.4, blue: 0.85)
        default: return Color.primary.opacity(0.25)
        }
    }

    private func copy(_ clip: PolaClipSyncClient.Clip) {
        Task {
            await sync.copyToPasteboard(clip)
            copied = clip.id
            try? await Task.sleep(for: .seconds(1.2))
            if copied == clip.id { copied = nil }
        }
    }

    private func reveal(_ id: Int64) {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else { return }
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Reveal confidential card") { ok, _ in
            guard ok else { return }
            Task { @MainActor in
                revealed.insert(id)
                try? await Task.sleep(for: .seconds(3))
                revealed.remove(id)
            }
        }
    }

    /// Shared with the keyboard / App Group filter, so the same clip is a secret everywhere.
    static func looksSecret(_ text: String?) -> Bool { PolaClipSecurity.looksSecret(text) }
}

/// Loads image cards on demand via `/api/history/{id}/raw` (hub sends no bytes with `meta=1`).
private struct LazyImageView: View {
    @EnvironmentObject private var sync: PolaClipSyncClient
    let clip: PolaClipSyncClient.Clip
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image { Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 180) }
            else { Rectangle().fill(Color.primary.opacity(0.06)).frame(height: 120).overlay(ProgressView()) }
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
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("验证码已就绪 · \(left)s 后自动清除").font(.caption.weight(.bold))
                    Text(sync.lastOTP ?? "").font(.system(.title2, design: .monospaced).weight(.bold))
                }
                Spacer()
                Button("焚毁") { sync.burnOTP() }.font(.caption.weight(.bold))
            }
            .padding(14)
            .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 6))
        }
    }
}
