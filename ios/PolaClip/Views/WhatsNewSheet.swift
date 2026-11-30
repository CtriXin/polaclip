import SwiftUI

struct WhatsNewSheet: View {
    @Environment(\.dismiss) private var dismiss
    let onTry: (Int) -> Void
    let onDismiss: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 5) {
                            Text("本版更新亮点")
                                .font(.system(size: 28, weight: .black, design: .rounded))
                                .foregroundStyle(PolaTheme.ink)
                            Text("把新能力用一遍，马上知道它能帮你做什么。")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text("PolaClip 1.0.0\nBuild 12")
                            .font(.system(.caption2, design: .monospaced).weight(.bold))
                            .multilineTextAlignment(.trailing)
                            .foregroundStyle(PolaTheme.coral)
                    }

                    updateRow(
                        icon: "text.viewfinder",
                        title: "图片原位 OCR + 分词大爆炸",
                        detail: "框选图片中的文字，离线识别后按词片选择和复制。",
                        step: 1
                    )
                    updateRow(
                        icon: "pin.circle.fill",
                        title: "常驻库与验证码快捷动作",
                        detail: "验证码一键复制，常用内容可收藏，文字可交给拍立播朗读。",
                        step: 2
                    )
                    updateRow(
                        icon: "qrcode.viewfinder",
                        title: "跨设备配对与权限提示",
                        detail: "从引导直接进入 E2EE 配对、相册权限和系统键盘设置。",
                        step: 3
                    )
                    updateRow(
                        icon: "internaldrive.fill",
                        title: "Wave 5.1 缓存健康与自动清理",
                        detail: "临时图片缓存按保留时间自动清理，并在超过 30 MB 时优先淘汰最旧内容。",
                        step: nil
                    )

                    Button("知道了") {
                        onDismiss()
                        dismiss()
                    }
                    .buttonStyle(GuidePrimaryButtonStyle())
                    .frame(maxWidth: .infinity)
                    .padding(.top, 4)
                }
                .padding(20)
            }
            .background(PolaTheme.paper.ignoresSafeArea())
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        onDismiss()
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(PolaTheme.ink)
                            .frame(width: 30, height: 30)
                            .background(PolaTheme.card, in: Circle())
                    }
                    .accessibilityLabel("关闭")
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func updateRow(icon: String, title: String, detail: String, step: Int?) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.title3.weight(.bold))
                .foregroundStyle(PolaTheme.coral)
                .frame(width: 40, height: 40)
                .background(PolaTheme.coral.opacity(0.12), in: RoundedRectangle(cornerRadius: 11))

            VStack(alignment: .leading, spacing: 5) {
                Text(title)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(PolaTheme.ink)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let step {
                    Button("试一下") { onTry(step) }
                        .font(.caption.weight(.bold))
                        .foregroundStyle(PolaTheme.cobalt)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(PolaTheme.cobalt.opacity(0.10), in: Capsule())
                }
            }
            Spacer(minLength: 0)
        }
        .padding(13)
        .background(PolaTheme.card, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).strokeBorder(PolaTheme.hairline, lineWidth: 1))
    }
}
