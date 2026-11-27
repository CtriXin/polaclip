import CoreImage.CIFilterBuiltins
import SwiftUI
import UIKit

struct TempSessionSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var manager: TempSessionManager

    @State private var ttl = 1800
    @State private var codeInput = ""
    @State private var linkInput = ""
    @State private var feedback: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    titleBlock
                    if manager.isActive {
                        activeContent
                    } else {
                        idleContent
                    }
                }
                .padding(20)
            }
            .background(PolaTheme.paper.ignoresSafeArea())
            .navigationTitle("🤝 临时互联")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Image(systemName: "person.2.wave.2.fill")
                    .foregroundStyle(PolaTheme.emerald)
                Text("临时会话房间")
                    .font(.title3.weight(.black))
                    .foregroundStyle(PolaTheme.ink)
            }
            Text("不影响当前永久同步组 · 纯内存端到端加密 · 到期自动焚毁")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var idleContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                Text("房间时长")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Picker("房间时长", selection: $ttl) {
                    Text("30 分钟").tag(1800)
                    Text("2 小时").tag(7200)
                }
                .pickerStyle(.segmented)
            }

            Button {
                manager.createSession(ttlSeconds: ttl)
            } label: {
                Label("发起临时房间", systemImage: "plus.bubble.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(TempPrimaryButtonStyle())
            .disabled(manager.isConnecting)

            Divider().overlay(PolaTheme.hairline)

            VStack(alignment: .leading, spacing: 8) {
                Text("输入 6 位代码加入")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    TextField("XXX-XXX", text: $codeInput)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .font(.system(.body, design: .monospaced).weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 11)
                        .background(PolaTheme.card, in: RoundedRectangle(cornerRadius: 12))
                    Button("加入") {
                        manager.joinByCode(codeInput)
                    }
                    .buttonStyle(TempSmallButtonStyle(tint: PolaTheme.cobalt))
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("粘贴临时链接加入")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    TextField("polaclip://temp?...", text: $linkInput)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .lineLimit(1)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 11)
                        .background(PolaTheme.card, in: RoundedRectangle(cornerRadius: 12))
                    Button {
                        linkInput = UIPasteboard.general.string ?? ""
                    } label: {
                        Image(systemName: "doc.on.clipboard")
                    }
                    .buttonStyle(TempSmallButtonStyle(tint: PolaTheme.ink))
                    .accessibilityLabel("从剪贴板粘贴临时链接")
                    Button("加入") {
                        manager.joinByLink(linkInput)
                    }
                    .buttonStyle(TempSmallButtonStyle(tint: PolaTheme.cobalt))
                }
            }

            statusBlock
        }
    }

    private var activeContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(spacing: 8) {
                Text(TempCrypto.formatCode(manager.code))
                    .font(.system(size: 38, weight: .bold, design: .monospaced))
                    .foregroundStyle(PolaTheme.ink)
                    .minimumScaleFactor(0.7)
                Button {
                    copy(TempCrypto.formatCode(manager.code), message: "代码已复制")
                } label: {
                    Label("一键复制代码", systemImage: "doc.on.doc")
                }
                .buttonStyle(TempSmallButtonStyle(tint: PolaTheme.emerald))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(PolaTheme.card, in: RoundedRectangle(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).stroke(PolaTheme.emerald.opacity(0.28), lineWidth: 1))

            HStack(alignment: .top, spacing: 14) {
                if let image = qrImage(manager.inviteLink) {
                    Image(uiImage: image)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 142, height: 142)
                        .padding(8)
                        .background(Color.white, in: RoundedRectangle(cornerRadius: 10))
                }
                VStack(alignment: .leading, spacing: 9) {
                    if let expiresAt = manager.expiresAt {
                        TimelineView(.periodic(from: .now, by: 30)) { context in
                            let minutes = max(0, Int(ceil(expiresAt.timeIntervalSince(context.date) / 60)))
                            Label("剩余 \(minutes) 分钟", systemImage: "clock")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(minutes <= 5 ? .red : PolaTheme.ink)
                        }
                    }
                    Button {
                        copy(manager.inviteLink, message: "临时链接已复制")
                    } label: {
                        Label("复制临时链接", systemImage: "link")
                    }
                    .buttonStyle(TempSmallButtonStyle(tint: PolaTheme.cobalt))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("在线成员")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                ForEach(manager.members) { member in
                    HStack(spacing: 9) {
                        Circle()
                            .fill(member.online ? PolaTheme.emerald : Color.secondary.opacity(0.35))
                            .frame(width: 8, height: 8)
                        Image(systemName: member.isHost ? "crown.fill" : "iphone")
                            .font(.caption)
                            .foregroundStyle(member.isHost ? PolaTheme.ochre : .secondary)
                        Text(member.name)
                            .font(.subheadline.weight(.medium))
                        Spacer()
                        Text(member.platform)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(14)
            .background(PolaTheme.card, in: RoundedRectangle(cornerRadius: 14))

            Toggle("双向自动互传（自动拦截密钥）", isOn: $manager.autoBidirectional)
                .tint(PolaTheme.emerald)
                .font(.subheadline.weight(.medium))

            VStack(spacing: 10) {
                Button {
                    sendClipboard()
                } label: {
                    Label("发送剪贴板", systemImage: "paperplane.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(TempPrimaryButtonStyle(tint: PolaTheme.coral))

                Button {
                    sendLatestScreenshot()
                } label: {
                    Label("发送最新截图", systemImage: "camera.viewfinder")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(TempSecondaryButtonStyle())
            }

            statusBlock

            Button(role: .destructive) {
                Task {
                    await manager.leaveOrClose()
                    dismiss()
                }
            } label: {
                Label("结束 / 退出临时互联", systemImage: "xmark.circle.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(TempSecondaryButtonStyle(tint: .red))
        }
    }

    private var statusBlock: some View {
        Group {
            if let feedback {
                Text(feedback)
                    .font(.caption)
                    .foregroundStyle(PolaTheme.emerald)
            }
            if !manager.statusMessage.isEmpty {
                Text(manager.statusMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let error = manager.lastError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
    }

    private func copy(_ value: String, message: String) {
        guard !value.isEmpty else { return }
        UIPasteboard.general.setValue(value, forPasteboardType: "public.utf8-plain-text")
        feedback = message
    }

    private func sendClipboard() {
        if let image = UIPasteboard.general.image, let data = image.pngData(),
           UIPasteboard.general.string?.isEmpty != false {
            manager.sendImage(data, mime: "image/png", manual: true)
            feedback = "剪贴板图片已发送"
            return
        }
        guard let text = UIPasteboard.general.string, !text.isEmpty else {
            feedback = "剪贴板里没有可发送的内容"
            return
        }
        manager.sendText(text, manual: true)
        feedback = "剪贴板文本已发送"
    }

    private func sendLatestScreenshot() {
        Task {
            let granted = await ScreenshotCollector.requestAuthorizationIfNeeded()
            guard granted else {
                feedback = "请先允许访问相册"
                return
            }
            guard let latest = await ScreenshotCollector.fetchLatestScreenshotData(maxAgeSeconds: 86_400) else {
                feedback = "相册最近 24 小时内没有新截图"
                return
            }
            manager.sendImage(latest.data, mime: "image/png", manual: true)
            ScreenshotCollector.markSeen(latest.id)
            feedback = "最新截图已发送"
        }
    }

    private func qrImage(_ value: String) -> UIImage? {
        guard let data = value.data(using: .utf8) else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = data
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scale = min(640 / max(output.extent.width, 1), 640 / max(output.extent.height, 1))
        let scaled = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let context = CIContext()
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }
}

private struct TempPrimaryButtonStyle: ButtonStyle {
    var tint: Color = PolaTheme.emerald

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.bold))
            .foregroundStyle(.white)
            .padding(.vertical, 12)
            .background(tint.opacity(configuration.isPressed ? 0.7 : 1), in: RoundedRectangle(cornerRadius: 13))
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
    }
}

private struct TempSecondaryButtonStyle: ButtonStyle {
    var tint: Color = PolaTheme.ink

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(tint)
            .padding(.vertical, 11)
            .background(PolaTheme.card.opacity(configuration.isPressed ? 0.7 : 1), in: RoundedRectangle(cornerRadius: 13))
            .overlay(RoundedRectangle(cornerRadius: 13).stroke(tint.opacity(0.18), lineWidth: 1))
    }
}

private struct TempSmallButtonStyle: ButtonStyle {
    let tint: Color

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.caption.weight(.bold))
            .foregroundStyle(tint)
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .background(tint.opacity(configuration.isPressed ? 0.15 : 0.08), in: Capsule())
    }
}
