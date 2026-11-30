import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct OnboardingGuideView: View {
    @Environment(\.dismiss) private var dismiss

    let initialStep: Int
    let onComplete: () -> Void
    let onOpenPairing: () -> Void

    @State private var step: Int
    @State private var syncedSample = false
    @State private var selectedOCRRect: CGRect?
    @State private var ocrText: String?
    @State private var selectedTokenIDs: Set<Int> = []
    @State private var copiedOCR = false
    @State private var copiedOTP = false
    @State private var savedSample = false
    @State private var castNotice: String?
    @State private var demoTask: Task<Void, Never>?

    init(initialStep: Int = 0, onComplete: @escaping () -> Void = {}, onOpenPairing: @escaping () -> Void = {}) {
        self.initialStep = min(max(initialStep, 0), 3)
        self.onComplete = onComplete
        self.onOpenPairing = onOpenPairing
        _step = State(initialValue: min(max(initialStep, 0), 3))
    }

    private var progress: Double { Double(step + 1) / 4.0 }
    private var tokens: [ExplodedToken] {
        TextTokenizer.explode(ocrText ?? GuideDemoContent.ocrText, granularity: .word)
    }
    private var selectedWords: String {
        TextTokenizer.joinSelected(tokens, selectedIDs: selectedTokenIDs)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                PolaTheme.paper.ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        header
                        stepContent
                        footer
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 18)
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("跳过") { finish() }
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(PolaTheme.coral)
                }
            }
        }
        .onDisappear { demoTask?.cancel() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("拍立贴上手")
                        .font(.system(size: 30, weight: .black, design: .rounded))
                        .foregroundStyle(PolaTheme.ink)
                    Text("把跨设备剪贴、OCR 和常驻库变成顺手的动作。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text("1.0.0")
                    .font(.system(.caption2, design: .monospaced).weight(.bold))
                    .foregroundStyle(PolaTheme.coral)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(PolaTheme.coral.opacity(0.11), in: Capsule())
            }

            ProgressView(value: progress)
                .tint(PolaTheme.coral)

            HStack(spacing: 8) {
                ForEach(0..<4, id: \.self) { index in
                    Button {
                        withAnimation(.snappy(duration: 0.25)) { step = index }
                    } label: {
                        Circle()
                            .fill(index == step ? PolaTheme.coral : PolaTheme.ink.opacity(0.14))
                            .frame(width: index == step ? 10 : 8, height: index == step ? 10 : 8)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("第 \(index + 1) 步")
                }
                Spacer()
                Text("第 \(step + 1) / 4 步")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var stepContent: some View {
        switch step {
        case 0:
            syncStep
        case 1:
            ocrStep
        case 2:
            pinboardStep
        default:
            pairingStep
        }
    }

    private var syncStep: some View {
        guideSection(
            eyebrow: "01 · 剪贴板同步",
            title: "剪贴板同步 & 相册多选发图",
            icon: "arrow.triangle.2.circlepath"
        ) {
            sandboxPolaroid {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Image(systemName: "doc.on.clipboard.fill")
                            .foregroundStyle(PolaTheme.coral)
                        Text("来自 MacBook Pro")
                            .font(.caption.weight(.bold))
                        Spacer()
                        Text(syncedSample ? "已同步" : "示例卡片")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(syncedSample ? PolaTheme.emerald : .secondary)
                    }
                    Text("把一段文字复制到电脑，iPhone 会收到同样的拍立得卡片。")
                        .font(.body.weight(.medium))
                        .foregroundStyle(PolaTheme.ink)
                    if syncedSample {
                        Text("✓ 已在本地示例中完成同步")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(PolaTheme.emerald)
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }
                }
            }

            Button {
                withAnimation(.spring(response: 0.45, dampingFraction: 0.78)) {
                    syncedSample.toggle()
                }
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            } label: {
                Label(syncedSample ? "再同步一张" : "试同步一张", systemImage: "arrow.down.circle.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(GuidePrimaryButtonStyle())

            Button("看演示") {
                demoTask?.cancel()
                demoTask = Task { @MainActor in
                    withAnimation(.spring(response: 0.45, dampingFraction: 0.78)) {
                        syncedSample = false
                    }
                    try? await Task.sleep(for: .milliseconds(350))
                    guard !Task.isCancelled else { return }
                    withAnimation(.spring(response: 0.45, dampingFraction: 0.78)) {
                        syncedSample = true
                    }
                }
            }
            .buttonStyle(GuideSecondaryButtonStyle())

            tipRow(icon: "photo.on.rectangle.angled", text: "相册按钮支持一次选择最多 9 张图片。")
            tipRow(icon: "square.and.arrow.up", text: "在其他 App 点分享，选择拍立贴即可发回同步组。")
        }
    }

    private var ocrStep: some View {
        guideSection(
            eyebrow: "02 · 图片原位 OCR",
            title: "框选文字，再让分词大爆炸",
            icon: "text.viewfinder"
        ) {
            GuideOCRCard(selection: $selectedOCRRect, onSelection: selectOCRRegion)
                .frame(height: 238)

            HStack(spacing: 8) {
                Button("看演示") { playOCRDemo() }
                    .buttonStyle(GuideSecondaryButtonStyle())
                Text("拖出框选区域，示例文字只在本机处理")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if ocrText != nil {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Label("离线 OCR 结果", systemImage: "checkmark.seal.fill")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(PolaTheme.emerald)
                        Spacer()
                        Text("TextTokenizer")
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                    }

                    GuideTokenCloud(
                        tokens: tokens,
                        selectedIDs: $selectedTokenIDs
                    )

                    HStack {
                        Text(selectedWords.isEmpty ? "轻点或拖过词片选择文字" : selectedWords)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(PolaTheme.ink)
                            .lineLimit(2)
                        Spacer()
                        Button(copiedOCR ? "已复制 ✓" : "复制选中词") {
                            guard !selectedWords.isEmpty else { return }
                            UIPasteboard.general.setItems(
                                [[UTType.utf8PlainText.identifier: selectedWords]],
                                options: [.localOnly: true]
                            )
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                            copiedOCR = true
                        }
                        .font(.caption.weight(.bold))
                        .foregroundStyle(selectedWords.isEmpty ? .secondary : PolaTheme.coral)
                        .disabled(selectedWords.isEmpty)
                    }
                    if copiedOCR {
                        Text("✓ 已复制到本机剪贴板")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(PolaTheme.emerald)
                    }
                }
                .padding(12)
                .background(PolaTheme.paper, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
    }

    private var pinboardStep: some View {
        guideSection(
            eyebrow: "03 · 常驻库与拍立播",
            title: "验证码一键复制，内容随手留存",
            icon: "pin.circle.fill"
        ) {
            sandboxPolaroid {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("来自 MacBook Pro")
                            .font(.caption.weight(.bold))
                        Spacer()
                        Text("示例卡片")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Text("登录验证码")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(GuideDemoContent.otp)
                        .font(.system(size: 34, weight: .black, design: .monospaced))
                        .foregroundStyle(PolaTheme.coral)
                        .tracking(3)
                    Text(GuideDemoContent.quote)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(PolaTheme.ink)
                }
            }

            HStack(spacing: 8) {
                Button {
                    UIPasteboard.general.setItems(
                        [[UTType.utf8PlainText.identifier: GuideDemoContent.otp]],
                        options: [.localOnly: true]
                    )
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    copiedOTP = true
                } label: {
                    Label(copiedOTP ? "已复制 ✓" : "一键复制验证码", systemImage: copiedOTP ? "checkmark" : "doc.on.doc.fill")
                }
                .buttonStyle(GuidePrimaryButtonStyle())

                Button {
                    withAnimation(.snappy(duration: 0.25)) { savedSample.toggle() }
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                } label: {
                    Label(savedSample ? "已收藏" : "收藏到常驻库", systemImage: savedSample ? "pin.fill" : "pin")
                }
                .buttonStyle(GuideSecondaryButtonStyle())
            }

            Button {
                PolaCast.speak(GuideDemoContent.quote) { message in
                    castNotice = message
                }
            } label: {
                Label("拍立播朗读", systemImage: "speaker.wave.2.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(GuideSecondaryButtonStyle())

            Button("看演示") {
                withAnimation(.snappy(duration: 0.25)) {
                    copiedOTP = true
                    savedSample = true
                }
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
            .buttonStyle(GuideSecondaryButtonStyle())

            if let castNotice {
                Text(castNotice)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(PolaTheme.ochre)
            }

            Text("以上操作只改变本页示例状态，不会写入真实常驻库。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private var pairingStep: some View {
        guideSection(
            eyebrow: "04 · 设备与权限",
            title: "跨设备配对，顺手开启系统能力",
            icon: "qrcode.viewfinder"
        ) {
            sandboxPolaroid {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        Image(systemName: "lock.shield.fill")
                            .font(.title2)
                            .foregroundStyle(PolaTheme.coral)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("端到端加密配对")
                                .font(.headline.weight(.bold))
                            Text("在电脑点「添加设备」，扫码并输入 6 位校验码。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Divider()
                    tipRow(icon: "photo", text: "相册权限只在你主动选择图片或开启截图收集时使用。")
                    tipRow(icon: "keyboard", text: "系统设置 → 通用 → 键盘，添加拍立贴键盘。")
                }
            }

            Button {
                onOpenPairing()
            } label: {
                Label("打开配对与权限设置", systemImage: "slider.horizontal.3")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(GuidePrimaryButtonStyle())
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if step > 0 {
                Button("上一步") {
                    withAnimation(.snappy(duration: 0.25)) { step -= 1 }
                }
                .buttonStyle(GuideSecondaryButtonStyle())
            }
            Button(step == 3 ? "完成" : "下一步") {
                if step == 3 {
                    finish()
                } else {
                    withAnimation(.snappy(duration: 0.25)) { step += 1 }
                }
            }
            .buttonStyle(GuidePrimaryButtonStyle())
        }
    }

    private func guideSection<Content: View>(eyebrow: String, title: String, icon: String,
                                             @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.title3.weight(.bold))
                    .foregroundStyle(PolaTheme.coral)
                    .frame(width: 38, height: 38)
                    .background(PolaTheme.coral.opacity(0.12), in: RoundedRectangle(cornerRadius: 11))
                VStack(alignment: .leading, spacing: 3) {
                    Text(eyebrow)
                        .font(.caption.weight(.black))
                        .foregroundStyle(PolaTheme.coral)
                    Text(title)
                        .font(.title3.weight(.bold))
                        .foregroundStyle(PolaTheme.ink)
                }
            }
            content()
        }
        .padding(16)
        .background(PolaTheme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(PolaTheme.hairline, lineWidth: 1))
        .shadow(color: .black.opacity(0.06), radius: 12, y: 5)
    }

    private func sandboxPolaroid<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            content()
            HStack {
                PolaColorStripe(segmentWidth: 22, height: 3)
                Text("LOCAL SAMPLE")
                    .font(.system(size: 9, weight: .black, design: .monospaced))
                    .tracking(1.2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .background(PolaTheme.paper, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(PolaTheme.hairline, lineWidth: 1))
        .rotationEffect(.degrees(-0.8))
    }

    private func tipRow(icon: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon)
                .font(.caption.weight(.bold))
                .foregroundStyle(PolaTheme.cobalt)
                .frame(width: 18)
            Text(text)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func selectOCRRegion(_ rect: CGRect) {
        guard let value = GuideOCRSelection.selectedText(in: rect) else {
            ocrText = nil
            selectedTokenIDs = []
            return
        }
        withAnimation(.snappy(duration: 0.25)) {
            ocrText = value
            selectedTokenIDs = []
            copiedOCR = false
        }
    }

    private func playOCRDemo() {
        demoTask?.cancel()
        demoTask = Task { @MainActor in
            withAnimation(.easeInOut(duration: 0.45)) {
                selectedOCRRect = CGRect(x: 42, y: 98, width: 276, height: 82)
            }
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            selectOCRRegion(selectedOCRRect ?? CGRect(x: 42, y: 98, width: 276, height: 82))
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            withAnimation(.snappy(duration: 0.3)) {
                selectedTokenIDs = Set(tokens.filter { $0.text.contains("849201") || $0.text.contains("验证码") }.map(\.id))
            }
        }
    }

    private func finish() {
        demoTask?.cancel()
        onComplete()
        dismiss()
    }
}

private struct GuideOCRCard: View {
    @Binding var selection: CGRect?
    let onSelection: (CGRect) -> Void
    @State private var dragStart: CGPoint?

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(PolaTheme.paper)
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("订单已确认")
                            .font(.caption.weight(.bold))
                        Spacer()
                        Text("POLACLIP")
                            .font(.system(size: 9, weight: .black, design: .monospaced))
                            .tracking(1.2)
                            .foregroundStyle(PolaTheme.coral)
                    }
                    Text("验证码 849201")
                        .font(.system(size: 23, weight: .black, design: .monospaced))
                        .foregroundStyle(PolaTheme.ink)
                    Text("2026-11-30  ·  polaclip.app")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("拖动框选文字")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(PolaTheme.cobalt)
                }
                .padding(18)

                if let selection {
                    Rectangle()
                        .fill(PolaTheme.cobalt.opacity(0.13))
                        .overlay(Rectangle().stroke(PolaTheme.cobalt, lineWidth: 2))
                        .frame(width: selection.width, height: selection.height)
                        .offset(x: selection.minX, y: selection.minY)
                        .transition(.opacity)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(PolaTheme.hairline, lineWidth: 1))
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 4)
                    .onChanged { value in
                        dragStart = dragStart ?? value.startLocation
                        let start = dragStart ?? value.startLocation
                        selection = normalizedRect(start, value.location, size: size)
                    }
                    .onEnded { value in
                        let start = dragStart ?? value.startLocation
                        let rect = normalizedRect(start, value.location, size: size)
                        dragStart = nil
                        selection = rect
                        onSelection(rect)
                    }
            )
        }
    }

    private func normalizedRect(_ a: CGPoint, _ b: CGPoint, size: CGSize) -> CGRect {
        let x = max(0, min(a.x, b.x))
        let y = max(0, min(a.y, b.y))
        let maxX = min(size.width, max(a.x, b.x))
        let maxY = min(size.height, max(a.y, b.y))
        return CGRect(x: x, y: y, width: max(0, maxX - x), height: max(0, maxY - y))
    }
}

private struct GuideTokenCloud: View {
    let tokens: [ExplodedToken]
    @Binding var selectedIDs: Set<Int>
    @State private var frames: [Int: CGRect] = [:]
    @State private var dragStart: CGPoint?

    var body: some View {
        GuideFlowLayout(spacing: 6) {
            ForEach(tokens) { token in
                Text(token.text)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(selectedIDs.contains(token.id) ? .white : PolaTheme.ink)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 7)
                    .background(selectedIDs.contains(token.id) ? PolaTheme.cobalt : PolaTheme.card,
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(PolaTheme.hairline, lineWidth: 0.8))
                    .background(GeometryReader { proxy in
                        Color.clear.preference(
                            key: GuideTokenFramesKey.self,
                            value: [token.id: proxy.frame(in: .named("guideTokens"))]
                        )
                    })
                    .onTapGesture { toggle(token.id) }
            }
        }
        .coordinateSpace(name: "guideTokens")
        .onPreferenceChange(GuideTokenFramesKey.self) { frames = $0 }
        .highPriorityGesture(
            DragGesture(minimumDistance: 6, coordinateSpace: .named("guideTokens"))
                .onChanged { value in
                    dragStart = dragStart ?? value.startLocation
                    let start = dragStart ?? value.startLocation
                    let area = CGRect(x: min(start.x, value.location.x), y: min(start.y, value.location.y),
                                      width: abs(value.location.x - start.x), height: abs(value.location.y - start.y))
                    for (id, frame) in frames where area.intersects(frame) {
                        selectedIDs.insert(id)
                    }
                }
                .onEnded { _ in dragStart = nil }
        )
    }

    private func toggle(_ id: Int) {
        if selectedIDs.contains(id) {
            selectedIDs.remove(id)
        } else {
            selectedIDs.insert(id)
        }
    }
}

private struct GuideTokenFramesKey: PreferenceKey {
    static var defaultValue: [Int: CGRect] = [:]
    static func reduce(value: inout [Int: CGRect], nextValue: () -> [Int: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

private struct GuideFlowLayout: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        layout(width: proposal.width ?? 320, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let result = layout(width: bounds.width, subviews: subviews)
        for (index, point) in result.points.enumerated() {
            subviews[index].place(at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y),
                                  anchor: .topLeading, proposal: .unspecified)
        }
    }

    private func layout(width: CGFloat, subviews: Subviews) -> (points: [CGPoint], size: CGSize) {
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var points: [CGPoint] = []
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            points.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return (points, CGSize(width: width, height: y + rowHeight))
    }
}

struct GuidePrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.bold))
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .foregroundStyle(.white)
            .background(PolaTheme.coral.opacity(configuration.isPressed ? 0.78 : 1), in: RoundedRectangle(cornerRadius: 11))
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
    }
}

struct GuideSecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.bold))
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .foregroundStyle(PolaTheme.ink)
            .background(PolaTheme.paper.opacity(configuration.isPressed ? 0.7 : 1), in: RoundedRectangle(cornerRadius: 11))
            .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(PolaTheme.hairline, lineWidth: 1))
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
    }
}
