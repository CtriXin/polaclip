import AppKit
import AVFoundation
import SwiftUI

/// Built-in speech engine: prefers free Microsoft Edge Neural TTS (`zh-CN-XiaoxiaoNeural` /
/// `en-US-EmmaMultilingualNeural`) with automatic offline fallback to macOS `AVSpeechSynthesizer`.
@MainActor
final class SystemSpeechSpeaker: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    static let shared = SystemSpeechSpeaker()

    @Published private(set) var isSpeaking = false
    private let synthesizer = AVSpeechSynthesizer()
    private let edgePlayer = EdgeNeuralAudioPlayer()
    private var speakTask: Task<Void, Never>?

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    @discardableResult
    func toggleSpeak(_ text: String, onFallbackToOffline: (() -> Void)? = nil) -> Bool {
        if isSpeaking || synthesizer.isSpeaking {
            stop()
            return false
        }
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return false }

        let voice = EdgeNeuralVoice.preferred(for: cleaned)
        let chunks = EdgeNeuralTTSSynthesizer.splitIntoChunks(cleaned)
        guard !chunks.isEmpty else { return false }

        isSpeaking = true
        speakTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var playedAny = false
            do {
                // Pre-fetch next chunk concurrently while the current chunk is playing.
                var nextFetch: Task<Data, Error>? = Task.detached(priority: .userInitiated) {
                    try await EdgeNeuralTTSSynthesizer.synthesizeMP3(text: chunks[0], voice: voice)
                }
                for idx in chunks.indices {
                    if Task.isCancelled { break }
                    guard let currentTask = nextFetch else { break }
                    let audio = try await currentTask.value
                    if Task.isCancelled { break }
                    if idx + 1 < chunks.count {
                        let nextText = chunks[idx + 1]
                        nextFetch = Task.detached(priority: .userInitiated) {
                            try await EdgeNeuralTTSSynthesizer.synthesizeMP3(text: nextText, voice: voice)
                        }
                    } else {
                        nextFetch = nil
                    }
                    playedAny = true
                    try await self.edgePlayer.play(mp3Data: audio)
                }
                if !Task.isCancelled {
                    self.isSpeaking = false
                    self.speakTask = nil
                }
            } catch {
                guard !Task.isCancelled else { return }
                if !playedAny {
                    // Graceful offline fallback to built-in macOS voice
                    onFallbackToOffline?()
                    self.speakOfflineFallback(cleaned)
                } else {
                    self.isSpeaking = false
                    self.speakTask = nil
                }
            }
        }
        return true
    }

    private func speakOfflineFallback(_ cleaned: String) {
        let utterance = AVSpeechUtterance(string: cleaned)
        let hasCJK = cleaned.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) }
        utterance.voice = AVSpeechSynthesisVoice(language: hasCJK ? "zh-CN" : "en-US")
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        isSpeaking = true
        synthesizer.speak(utterance)
    }

    func stop() {
        speakTask?.cancel()
        speakTask = nil
        edgePlayer.stop()
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        isSpeaking = false
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            self?.isSpeaking = false
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            self?.isSpeaking = false
        }
    }
}

enum PolaCastQuickAction {
    /// Kept for compatibility; playback now always runs quietly in-place without forcing an external app jump.
    static var isPolaCastInstalled: Bool {
        guard let url = URL(string: "polacast://speak") else { return false }
        return NSWorkspace.shared.urlForApplication(toOpen: url) != nil
    }

    static func buttonTitle(installed: Bool = false, isSpeaking: Bool = false) -> String {
        isSpeaking ? L10n.tr("⏹ 停止朗读") : L10n.tr("🔊 朗读")
    }

    static func compactButtonLabel(installed: Bool = false, isSpeaking: Bool = false) -> (title: String, symbol: String) {
        isSpeaking ? (L10n.tr("停止朗读"), "stop.circle") : (L10n.tr("朗读"), "speaker.wave.2")
    }

    @MainActor
    static func speak(_ text: String, toast: ((String, String, String?) -> Void)? = nil) {
        if SystemSpeechSpeaker.shared.isSpeaking {
            SystemSpeechSpeaker.shared.stop()
            toast?("speaker.slash", L10n.tr("已停止朗读"), nil)
            return
        }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        if SystemSpeechSpeaker.shared.toggleSpeak(value, onFallbackToOffline: {
            toast?("speaker.wave.2", L10n.tr("离线朗读中"), L10n.tr("再次点击可停止"))
        }) {
            toast?("speaker.wave.2", L10n.tr("正在朗读"), L10n.tr("再次点击可停止"))
        }
    }
}

@MainActor
final class ImageOCROverlayWindow: NSObject, NSWindowDelegate {
    static let shared = ImageOCROverlayWindow()

    private var panel: NSPanel?

    func present(url: URL, initialLoupeEnabled: Bool = false, toast: ((String, String, String?) -> Void)? = nil) {
        let model = ImageOCROverlayModel()
        let host = NSHostingController(rootView: ImageOCROverlayView(model: model, url: url, initialLoupeEnabled: initialLoupeEnabled, toast: toast) { [weak self] in
            self?.close()
        }.polaTint().polaLocalizedRoot())
        let panel = self.panel ?? makePanel()
        panel.title = initialLoupeEnabled ? L10n.tr("7×7 光学像素取色镜 · 框选识字") : L10n.tr("框选文字 · 实时炸词")
        panel.contentViewController = host
        panel.setContentSize(NSSize(width: 1040, height: 660))
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.panel = panel

        ImageOCR.recognizeBlocks(url: url) { result in
            Task { @MainActor in
                model.isLoading = false
                switch result {
                case .success(let blocks):
                    model.blocks = blocks
                    model.errorMessage = blocks.isEmpty ? L10n.tr("未在图片中识别到文字") : nil
                case .failure:
                    model.blocks = []
                    model.errorMessage = L10n.tr("无法识别这张图片中的文字")
                }
            }
        }
    }

    func close() {
        SystemSpeechSpeaker.shared.stop()
        panel?.orderOut(nil)
        panel = nil
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 1040, height: 660),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        panel.title = L10n.tr("框选文字 · 实时炸词")
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.sharingType = ScreenCaptureProtection.currentSharingType
        panel.delegate = self
        return panel
    }

    func windowWillClose(_ notification: Notification) {
        SystemSpeechSpeaker.shared.stop()
        panel = nil
    }
}

@MainActor
private final class ImageOCROverlayModel: ObservableObject {
    @Published var blocks: [ImageOCR.LineBlock] = []
    @Published var isLoading = true
    @Published var errorMessage: String?
}

extension ImageOCR {
    /// Pixel-accurate hit-test for clicking a recognized text block in top-left view coordinates.
    /// Prefers the smallest-area containing block when Vision boxes overlap, with gentle tap slop.
    static func hitBlockIndex(at point: CGPoint, blocks: [LineBlock], imageRect: CGRect, slop: CGFloat = 4) -> Int? {
        var bestIndex: Int?
        var bestArea = CGFloat.greatestFiniteMagnitude
        for (idx, block) in blocks.enumerated() {
            let rect = topLeftRect(for: block.box, imageRect: imageRect)
            if rect.insetBy(dx: -slop, dy: -slop).contains(point) {
                let area = max(1, rect.width * rect.height)
                if area < bestArea {
                    bestArea = area
                    bestIndex = idx
                }
            }
        }
        return bestIndex
    }
}

private struct ImageOCROverlayView: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var model: ImageOCROverlayModel
    @ObservedObject private var speaker = SystemSpeechSpeaker.shared
    let url: URL
    let initialLoupeEnabled: Bool
    let toast: ((String, String, String?) -> Void)?
    let onClose: () -> Void
    @State private var selected: Set<Int> = []
    @State private var marquee: CGRect?
    @State private var image: NSImage?

    // Live side-by-side Big-Bang state (appears simultaneously as OCR completes)
    @State private var granularity: TokenGranularity = .word
    @State private var selectedTokenIDs: Set<Int> = []
    @State private var tokenFrames: [Int: CGRect] = [:]
    @State private var dragSelecting: Bool? = nil
    @State private var copiedBadge = false
    @State private var hoveredLineID: Int? = nil
    @State private var hoveredBlockIndices: Set<Int> = []

    // 7x7 Optical Pixel Color Loupe state
    @State private var loupeEnabled: Bool
    @State private var pixelSampler: OpticalPixelSampler? = nil
    @State private var loupeCursor: CGPoint? = nil
    @State private var loupeReading: OpticalLoupeReading? = nil
    @State private var recentPickedHexes: [String] = []

    init(
        model: ImageOCROverlayModel,
        url: URL,
        initialLoupeEnabled: Bool = false,
        toast: ((String, String, String?) -> Void)?,
        onClose: @escaping () -> Void
    ) {
        self.model = model
        self.url = url
        self.initialLoupeEnabled = initialLoupeEnabled
        self.toast = toast
        self.onClose = onClose
        _loupeEnabled = State(initialValue: initialLoupeEnabled)
    }

    private var activeStructuredLines: [ImageOCR.StructuredLine] {
        ImageOCR.layoutLines(from: model.blocks, selectedIndices: selected.isEmpty ? nil : selected)
    }

    private var activeExplodedTokens: [ExplodedToken] {
        TextTokenizer.explode(structuredLines: activeStructuredLines, granularity: granularity)
    }

    private var headerHint: String {
        if loupeEnabled {
            return L10n.tr("光学 7×7 取色镜已开启 · 移动准星取样，点击复制 Hex（按住 ⇧ 复制 RGB）")
        }
        if model.isLoading {
            return L10n.tr("正在离线识别图上文字，右侧将同步展开分词…")
        }
        if model.blocks.isEmpty {
            return model.errorMessage ?? L10n.tr("未在图片中识别到文字")
        }
        if selected.isEmpty {
            return L10n.tr("左侧点选或拖框筛选区域 · 右侧已按原图换行实时炸开")
        }
        return L10n.fmt("左侧已框选 %@ 处 · 右侧同步聚焦对应段落", String(describing: selected.count))
    }

    private func pickLoupeColor(_ reading: OpticalLoupeReading) {
        let copyRGB = NSEvent.modifierFlags.contains(.shift)
        let payload = copyRGB ? reading.center.rgbString : reading.center.hexString
        let hex = reading.center.hexString
        copyText(
            payload,
            title: L10n.fmt("已复制色值 %@", payload),
            subtitle: L10n.fmt("像素 (%@, %@)", String(reading.pixelX), String(reading.pixelY))
        )
        recentPickedHexes.removeAll { $0 == hex }
        recentPickedHexes.insert(hex, at: 0)
        if recentPickedHexes.count > 6 {
            recentPickedHexes = Array(recentPickedHexes.prefix(6))
        }
    }

    private static func swatchColor(from hex: String) -> Color {
        let clean = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard clean.count == 6, let val = UInt32(clean, radix: 16) else { return .gray }
        let r = Double((val >> 16) & 0xFF) / 255.0
        let g = Double((val >> 8) & 0xFF) / 255.0
        let b = Double(val & 0xFF) / 255.0
        return Color(.sRGB, red: r, green: g, blue: b, opacity: 1.0)
    }

    private func copyText(_ text: String, title: String, subtitle: String? = nil) {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        let pb = AppIdentity.pasteboard
        pb.clearContents()
        pb.setString(cleaned, forType: .string)
        ClipboardWatcher.ownChangeCount = pb.changeCount
        SoundEngine.shared.playCopyText()
        toast?("doc.on.doc", title, subtitle)
    }

    private func copySelection() {
        let text = selectedText
        guard !text.isEmpty else { return }
        copyText(text, title: L10n.tr("已复制选区"), subtitle: L10n.fmt("%@ 处", String(describing: selected.count)))
    }

    private func pinToStickyNote() {
        let tokens = activeExplodedTokens
        let picked = TextTokenizer.joinSelected(tokens, selectedIDs: selectedTokenIDs)
        let source = picked.isEmpty ? activeStructuredText : picked
        guard !source.isEmpty else { return }
        let item = ClipItem(
            kind: .text,
            text: source,
            imageURL: nil,
            sender: ClipSender(name: L10n.tr("OCR 框选"), id: nil, platform: "macos"),
            isRemote: false,
            sourceApp: L10n.tr("OCR 框选"),
            contentHash: ClipStore.hash(Data(source.utf8), kind: "text")
        )
        _ = FloatingStickyNoteManager.shared.pin(item, initialMode: .explode)
        onClose()
    }

    private func hitToken(at point: CGPoint) -> Int? {
        for (id, rect) in tokenFrames {
            if rect.insetBy(dx: -2, dy: -2).contains(point) {
                return id
            }
        }
        return nil
    }

    var body: some View {
        VStack(spacing: 0) {
            // Clean single top header bar matching the warm gallery & capsule design system
            HStack(spacing: 8) {
                Image(systemName: loupeEnabled ? "eyedropper" : "text.viewfinder")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Paper.accent(for: scheme))
                Text(headerHint)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 8)

                // Segmented Capsule mode switch matching the right Big-Bang [词 | 字] pill
                HStack(spacing: 1) {
                    headerModePill(L10n.tr("框选"), symbol: "rectangle.dashed", active: !loupeEnabled) {
                        withAnimation(.easeInOut(duration: 0.14)) {
                            loupeEnabled = false
                            loupeCursor = nil
                            loupeReading = nil
                        }
                    }
                    headerModePill(L10n.tr("取色"), symbol: "eyedropper", active: loupeEnabled) {
                        withAnimation(.easeInOut(duration: 0.14)) {
                            loupeEnabled = true
                            marquee = nil
                        }
                    }
                    .keyboardShortcut("i", modifiers: .command)
                }
                .padding(2)
                .background(Capsule().fill(Color.primary.opacity(0.07)))
                .help(L10n.tr("在「框选识字」与「7×7 光学像素取色镜（⌘I）」之间切换"))

                if !model.blocks.isEmpty && !loupeEnabled {
                    Button {
                        selected = Set(model.blocks.indices)
                    } label: {
                        Text(L10n.tr("全选图区"))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(Color.primary.opacity(0.06)))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)

                    if !selected.isEmpty {
                        Button {
                            selected.removeAll()
                        } label: {
                            Text(L10n.tr("重置选区"))
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(Capsule().fill(Color.primary.opacity(0.06)))
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(scheme == .dark ? Color(red: 0.11, green: 0.11, blue: 0.125) : Color(red: 0.985, green: 0.982, blue: 0.976))

            Divider().opacity(0.6)

            // Side-by-side live workspace: Left = Interactive OCR Image, Right = Simultaneous Layout-Aligned Big-Bang
            HStack(spacing: 0) {
                leftImagePane
                    .frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity)

                Divider()

                rightBigBangPane
                    .frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 780, minHeight: 520)
        .background(.regularMaterial)
        .onChange(of: selected) { _, _ in
            selectedTokenIDs.removeAll()
            tokenFrames.removeAll()
        }
    }

    private var leftImagePane: some View {
        GeometryReader { proxy in
            let container = CGRect(origin: .zero, size: proxy.size)
            let imageSize = image?.size ?? CGSize(width: 1, height: 1)
            let imageRect = ImageOCR.aspectFitImageRect(imageSize: imageSize, in: container)
            ZStack {
                Color(red: 0.08, green: 0.08, blue: 0.09)
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if model.errorMessage == nil {
                    ProgressView(L10n.tr("正在加载图片…"))
                        .tint(.white)
                        .foregroundStyle(.white.opacity(0.8))
                }

                // Translucent selectable OCR boxes with bidirectional hover sync from the right Big-Bang pane
                ForEach(Array(model.blocks.enumerated()), id: \.offset) { index, block in
                    let rect = ImageOCR.topLeftRect(for: block.box, imageRect: imageRect)
                    let isSelected = selected.contains(index)
                    let isHoveredFromRight = hoveredBlockIndices.contains(index)
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(
                            isHoveredFromRight
                                ? Color(red: 0.25, green: 0.62, blue: 0.98).opacity(0.28)
                                : (isSelected ? Paper.vermilion.opacity(0.26) : Color.white.opacity(0.11))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .stroke(
                                    isHoveredFromRight
                                        ? Color(red: 0.35, green: 0.72, blue: 1.0)
                                        : (isSelected ? Paper.vermilion : Color.white.opacity(0.48)),
                                    lineWidth: (isSelected || isHoveredFromRight) ? 1.8 : 0.85
                                )
                        )
                        .frame(width: max(8, rect.width), height: max(8, rect.height))
                        .position(x: rect.midX, y: rect.midY)
                        .opacity(loupeEnabled ? 0.14 : 1.0)
                        .allowsHitTesting(false)
                }

                if let marquee, !loupeEnabled {
                    Rectangle()
                        .fill(Paper.vermilion.opacity(0.14))
                        .overlay(Rectangle().stroke(Paper.vermilion, style: StrokeStyle(lineWidth: 1.5, dash: [5, 3])))
                        .frame(width: marquee.width, height: marquee.height)
                        .position(x: marquee.midX, y: marquee.midY)
                        .allowsHitTesting(false)
                }

                // Minimal floating copy pill ONLY when specific boxes are selected on the image
                if !selected.isEmpty && !loupeEnabled {
                    VStack {
                        HStack(spacing: 6) {
                            Button { copySelection() } label: {
                                Label(L10n.fmt("复制框选 (%@)", String(describing: selected.count)), systemImage: "doc.on.doc")
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(Color.white)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(Capsule().fill(Paper.vermilion))
                            }
                            .buttonStyle(.plain)

                            Button { selected.removeAll() } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(Color(red: 0.38, green: 0.38, blue: 0.42))
                                    .frame(width: 22, height: 22)
                                    .background(Circle().fill(Color.black.opacity(0.07)))
                            }
                            .buttonStyle(.plain)
                            .help(L10n.tr("取消框选，右侧恢复显示全部识别结果"))
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 5)
                        .background(
                            Capsule()
                                .fill(Color.white.opacity(0.95))
                                .shadow(color: .black.opacity(0.28), radius: 10, y: 4)
                        )
                        .padding(.top, 12)
                        Spacer()
                    }
                }

                // Live 7x7 optical pixel magnifier when loupe mode is active
                if loupeEnabled, let cursor = loupeCursor, let reading = loupeReading {
                    OpticalColorLoupeView(
                        reading: reading,
                        cursor: cursor,
                        containerSize: proxy.size
                    )
                }

                // Compact recent-picked color swatches along the bottom edge
                if !recentPickedHexes.isEmpty {
                    VStack {
                        Spacer()
                        HStack(spacing: 6) {
                            Image(systemName: "eyedropper")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.65))
                            ForEach(recentPickedHexes, id: \.self) { hex in
                                Button {
                                    copyText(hex, title: L10n.fmt("已复制色值 %@", hex), subtitle: nil)
                                } label: {
                                    HStack(spacing: 4) {
                                        Circle()
                                            .fill(Self.swatchColor(from: hex))
                                            .frame(width: 10, height: 10)
                                            .overlay(Circle().strokeBorder(Color.white.opacity(0.45), lineWidth: 0.7))
                                        Text(hex)
                                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                            .foregroundStyle(.white.opacity(0.92))
                                    }
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3.5)
                                    .background(Capsule().fill(Color.white.opacity(0.10)))
                                }
                                .buttonStyle(.plain)
                                .help(L10n.fmt("点击重新复制 %@", hex))
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            Capsule()
                                .fill(Color(red: 0.08, green: 0.09, blue: 0.11).opacity(0.92))
                                .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.8))
                                .shadow(color: .black.opacity(0.35), radius: 8, y: 3)
                        )
                        .padding(.bottom, 12)
                    }
                }

                if let errorMessage = model.errorMessage {
                    Text(errorMessage)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.white.opacity(0.85))
                }
            }
            .contentShape(Rectangle())
            .coordinateSpace(name: "ocr-image")
            .onContinuousHover(coordinateSpace: .named("ocr-image")) { phase in
                guard loupeEnabled else { return }
                switch phase {
                case .active(let pt):
                    loupeCursor = pt
                    loupeReading = pixelSampler?.sample(at: pt, in: imageRect)
                case .ended:
                    loupeCursor = nil
                    loupeReading = nil
                }
            }
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .named("ocr-image"))
                    .onChanged { value in
                        if loupeEnabled {
                            loupeCursor = value.location
                            loupeReading = pixelSampler?.sample(at: value.location, in: imageRect)
                            return
                        }
                        let travel = hypot(value.translation.width, value.translation.height)
                        if travel >= 5 {
                            marquee = CGRect(
                                x: min(value.startLocation.x, value.location.x),
                                y: min(value.startLocation.y, value.location.y),
                                width: abs(value.location.x - value.startLocation.x),
                                height: abs(value.location.y - value.startLocation.y)
                            )
                        }
                    }
                    .onEnded { value in
                        if loupeEnabled {
                            if let reading = pixelSampler?.sample(at: value.location, in: imageRect) {
                                loupeCursor = value.location
                                loupeReading = reading
                                pickLoupeColor(reading)
                            }
                            return
                        }
                        let travel = hypot(value.translation.width, value.translation.height)
                        if travel < 5 {
                            marquee = nil
                            if let hitIdx = ImageOCR.hitBlockIndex(at: value.location, blocks: model.blocks, imageRect: imageRect) {
                                if selected.contains(hitIdx) {
                                    selected.remove(hitIdx)
                                } else {
                                    selected.insert(hitIdx)
                                }
                            }
                        } else if let marquee {
                            let hit = model.blocks.indices.filter {
                                ImageOCR.topLeftRect(for: model.blocks[$0].box, imageRect: imageRect).intersects(marquee)
                            }
                            selected.formUnion(hit)
                            self.marquee = nil
                        }
                    }
            )
            .onAppear {
                let loaded = NSImage(contentsOf: url)
                image = loaded
                if let loaded {
                    pixelSampler = OpticalPixelSampler(image: loaded)
                }
            }
        }
    }

    private var rightBigBangPane: some View {
        let lines = activeStructuredLines
        let tokens = activeExplodedTokens
        let tokensByLine: [Int: [ExplodedToken]] = Dictionary(grouping: tokens, by: \.lineIndex)
        let selectedCount = tokens.reduce(0) { $0 + (selectedTokenIDs.contains($1.id) ? 1 : 0) }
        let accent = Paper.accent(for: scheme)
        let copyPayload = selectedCount > 0
            ? TextTokenizer.joinSelected(tokens, selectedIDs: selectedTokenIDs)
            : activeStructuredText
        let speakMeta = PolaCastQuickAction.compactButtonLabel(isSpeaking: speaker.isSpeaking)

        return VStack(spacing: 0) {
            // Compact Big-Bang toolbar
            HStack(spacing: 6) {
                HStack(spacing: 1) {
                    granularityPill(L10n.tr("词"), active: granularity == .word) {
                        granularity = .word
                        selectedTokenIDs.removeAll()
                        tokenFrames.removeAll()
                    }
                    granularityPill(L10n.tr("字"), active: granularity == .character) {
                        granularity = .character
                        selectedTokenIDs.removeAll()
                        tokenFrames.removeAll()
                    }
                }
                .padding(2)
                .background(Capsule().fill(Color.primary.opacity(0.07)))
                .help(L10n.tr("「词」：智能中英文分词；「字」：中文逐字、英文整词"))

                if !tokens.isEmpty {
                    Button {
                        selectedTokenIDs = Set(tokens.map(\.id))
                    } label: {
                        Text(L10n.tr("全选"))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3.5)
                            .background(Capsule().fill(Color.primary.opacity(0.06)))
                    }
                    .buttonStyle(.plain)

                    if selectedCount > 0 {
                        Button {
                            selectedTokenIDs.removeAll()
                        } label: {
                            Text(L10n.tr("清空"))
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3.5)
                                .background(Capsule().fill(Color.primary.opacity(0.06)))
                        }
                        .buttonStyle(.plain)
                    }
                }

                Spacer(minLength: 4)

                Button {
                    guard !copyPayload.isEmpty else { return }
                    copyText(
                        copyPayload,
                        title: selectedCount > 0 ? L10n.tr("已复制已选词块") : (selected.isEmpty ? L10n.tr("已复制全部识别文字") : L10n.tr("已复制框选文字")),
                        subtitle: selectedCount > 0 ? L10n.fmt("%@ 词", String(describing: selectedCount)) : L10n.fmt("%@ 行", String(describing: lines.count))
                    )
                    copiedBadge = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copiedBadge = false }
                } label: {
                    Label(
                        copiedBadge ? L10n.tr("已复制") : (selectedCount > 0 ? L10n.fmt("复制已选 (%@)", String(describing: selectedCount)) : (selected.isEmpty ? L10n.tr("复制全文") : L10n.tr("复制选区"))),
                        systemImage: copiedBadge ? "checkmark" : "doc.on.doc"
                    )
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(copiedBadge ? Color.green : accent))
                }
                .buttonStyle(.plain)
                .disabled(copyPayload.isEmpty && !copiedBadge)

                Button {
                    if speaker.isSpeaking {
                        PolaCastQuickAction.speak("", toast: toast)
                    } else {
                        PolaCastQuickAction.speak(copyPayload, toast: toast)
                    }
                } label: {
                    Image(systemName: speakMeta.symbol)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(speaker.isSpeaking ? accent : .secondary)
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(Color.primary.opacity(0.06)))
                }
                .buttonStyle(.plain)
                .disabled(copyPayload.isEmpty && !speaker.isSpeaking)
                .help(speakMeta.title)

                Button {
                    pinToStickyNote()
                } label: {
                    Image(systemName: "pin")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(Color.primary.opacity(0.06)))
                }
                .buttonStyle(.plain)
                .disabled(copyPayload.isEmpty)
                .help(L10n.tr("贴到桌面作为悬浮便利贴"))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)

            Divider().opacity(0.6)

            // Live layout-aligned Big-Bang canvas
            if model.isLoading {
                VStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.regular)
                    Text(L10n.tr("正在离线识别并同步分词…"))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if lines.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 22))
                        .foregroundStyle(.tertiary)
                    Text(model.errorMessage ?? L10n.tr("未在图片中识别到文字"))
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(Array(lines.enumerated()), id: \.element.id) { pos, line in
                            let lineTokens = tokensByLine[line.id] ?? []
                            let hasSelectedInLine = lineTokens.contains { selectedTokenIDs.contains($0.id) }
                            let isHovered = hoveredLineID == line.id
                            let isLastLine = pos == lines.count - 1

                            VStack(alignment: .leading, spacing: 0) {
                                if line.paragraphBreakBefore {
                                    Rectangle()
                                        .fill(Color.primary.opacity(scheme == .dark ? 0.12 : 0.08))
                                        .frame(height: 0.75)
                                        .padding(.top, 5)
                                        .padding(.bottom, 11)
                                }

                                HStack(alignment: .top, spacing: 7) {
                                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                                        .fill(
                                            isHovered
                                                ? Color(red: 0.25, green: 0.62, blue: 0.98)
                                                : (hasSelectedInLine ? accent.opacity(0.85) : Color.primary.opacity(scheme == .dark ? 0.18 : 0.12))
                                        )
                                        .frame(width: 2.5)
                                        .padding(.vertical, 3)

                                    StickyTokenFlowLayout(spacing: 5, lineSpacing: 4) {
                                        ForEach(lineTokens) { tok in
                                            let isSelected = selectedTokenIDs.contains(tok.id)
                                            Text(tok.text)
                                                .font(.system(size: 13, weight: isSelected ? .semibold : .medium, design: tok.isASCIIWord ? .rounded : .default))
                                                .foregroundStyle(isSelected ? Paper.accentForeground(for: scheme) : Color.primary)
                                                .padding(.horizontal, tok.text.count == 1 && !tok.isASCIIWord ? 6.5 : 8.5)
                                                .padding(.vertical, 4.5)
                                                .background(
                                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                        .fill(
                                                            isSelected
                                                                ? accent
                                                                : Color.primary.opacity(scheme == .dark ? 0.11 : 0.06)
                                                        )
                                                )
                                                .overlay(
                                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                        .strokeBorder(
                                                            isSelected ? Color.white.opacity(0.25) : Color.primary.opacity(0.07),
                                                            lineWidth: 0.7
                                                        )
                                                )
                                                .background(
                                                    GeometryReader { geo in
                                                        Color.clear.preference(
                                                            key: ExplodedTokenFrameKey.self,
                                                            value: [tok.id: geo.frame(in: .named("ocrExplodeCanvas"))]
                                                        )
                                                    }
                                                )
                                        }
                                        if lines.count > 1 && !isLastLine {
                                            Text("↵")
                                                .font(.system(size: 10, weight: .medium, design: .monospaced))
                                                .foregroundStyle(.tertiary)
                                                .padding(.horizontal, 2)
                                                .padding(.vertical, 5.5)
                                                .allowsHitTesting(false)
                                        }
                                    }
                                }
                                .padding(.leading, CGFloat(line.indentLevel) * 16)
                                .padding(.vertical, 1.5)
                                .onHover { inside in
                                    if inside {
                                        hoveredLineID = line.id
                                        hoveredBlockIndices = Set(line.blockIndices)
                                    } else if hoveredLineID == line.id {
                                        hoveredLineID = nil
                                        hoveredBlockIndices = []
                                    }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .coordinateSpace(name: "ocrExplodeCanvas")
                    .onPreferenceChange(ExplodedTokenFrameKey.self) { frames in
                        tokenFrames = frames
                    }
                    .gesture(
                        DragGesture(minimumDistance: 0, coordinateSpace: .named("ocrExplodeCanvas"))
                            .onChanged { value in
                                guard let hitID = hitToken(at: value.location) else { return }
                                if dragSelecting == nil {
                                    dragSelecting = !selectedTokenIDs.contains(hitID)
                                }
                                if let mode = dragSelecting {
                                    if mode {
                                        selectedTokenIDs.insert(hitID)
                                    } else {
                                        selectedTokenIDs.remove(hitID)
                                    }
                                }
                            }
                            .onEnded { _ in
                                dragSelecting = nil
                            }
                    )
                }

                // Whisper-quiet footer hint
                HStack(spacing: 8) {
                    Text(selected.isEmpty ? L10n.fmt("共 %@ 行 · 涂抹或点击选词", String(describing: lines.count)) : L10n.fmt("已框选 %@ 行 · 涂抹或点击选词", String(describing: lines.count)))
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.tertiary)
                    Spacer()
                    Text(L10n.tr("↵ 对应原图换行 · 悬停行高亮原图位置"))
                        .font(.system(size: 10.5, weight: .regular))
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(Color.primary.opacity(scheme == .dark ? 0.04 : 0.025))
            }
        }
        .background(scheme == .dark ? Color(red: 0.11, green: 0.11, blue: 0.125) : Color(red: 0.985, green: 0.982, blue: 0.976))
    }

    private func headerModePill(_ title: String, symbol: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 3.5) {
                Image(systemName: symbol)
                    .font(.system(size: 10, weight: active ? .semibold : .medium))
                Text(title)
                    .font(.system(size: 11, weight: active ? .semibold : .medium))
            }
            .foregroundStyle(active ? Color.primary : Color.secondary)
            .padding(.horizontal, 9)
            .padding(.vertical, 3.5)
            .background(
                Capsule()
                    .fill(active ? (scheme == .dark ? Color.white.opacity(0.16) : Color.white) : Color.clear)
                    .shadow(color: active ? Color.black.opacity(scheme == .dark ? 0.25 : 0.08) : .clear, radius: 2, y: 0.5)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func granularityPill(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: active ? .semibold : .medium))
                .foregroundStyle(active ? Color.primary : Color.secondary)
                .padding(.horizontal, 9)
                .padding(.vertical, 3)
                .background(
                    Capsule().fill(active ? (scheme == .dark ? Color.white.opacity(0.16) : Color.white) : Color.clear)
                )
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private var activeStructuredText: String {
        ImageOCR.formatStructuredText(from: model.blocks, selectedIndices: selected.isEmpty ? nil : selected)
    }

    private var selectedText: String {
        guard !selected.isEmpty else { return "" }
        return ImageOCR.formatStructuredText(from: model.blocks, selectedIndices: selected)
    }
}
