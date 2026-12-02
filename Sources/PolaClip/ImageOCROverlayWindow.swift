import AppKit
import AVFoundation
import SwiftUI

/// Built-in macOS speech fallback (`AVSpeechSynthesizer`) when PolaCast is not installed.
@MainActor
final class SystemSpeechSpeaker: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    static let shared = SystemSpeechSpeaker()

    @Published private(set) var isSpeaking = false
    private let synthesizer = AVSpeechSynthesizer()

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    @discardableResult
    func toggleSpeak(_ text: String) -> Bool {
        if isSpeaking || synthesizer.isSpeaking {
            stop()
            return false
        }
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return false }
        let utterance = AVSpeechUtterance(string: cleaned)
        let hasCJK = cleaned.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) }
        utterance.voice = AVSpeechSynthesisVoice(language: hasCJK ? "zh-CN" : "en-US")
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        isSpeaking = true
        synthesizer.speak(utterance)
        return true
    }

    func stop() {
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
    /// Checks whether PolaCast (`polacast://speak`) is registered on this Mac.
    static var isPolaCastInstalled: Bool {
        guard let url = URL(string: "polacast://speak") else { return false }
        return NSWorkspace.shared.urlForApplication(toOpen: url) != nil
    }

    static func buttonTitle(installed: Bool = isPolaCastInstalled, isSpeaking: Bool = false) -> String {
        if installed { return "🔊 拍立播朗读" }
        return isSpeaking ? "⏹ 停止朗读" : "🔊 系统朗读"
    }

    static func compactButtonLabel(installed: Bool = isPolaCastInstalled, isSpeaking: Bool = false) -> (title: String, symbol: String) {
        if installed { return ("拍立播", "speaker.wave.2") }
        return isSpeaking ? ("停止朗读", "stop.circle") : ("系统朗读", "speaker.wave.2")
    }

    @MainActor
    static func speak(_ text: String, toast: ((String, String, String?) -> Void)? = nil) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !isPolaCastInstalled {
            if SystemSpeechSpeaker.shared.isSpeaking {
                SystemSpeechSpeaker.shared.stop()
                toast?("speaker.slash", "已停止系统朗读", nil)
                return
            }
            guard !value.isEmpty else { return }
            if SystemSpeechSpeaker.shared.toggleSpeak(value) {
                toast?("speaker.wave.2", "正在系统朗读", "再次点击可停止")
            }
            return
        }
        guard !value.isEmpty else { return }
        if value.count > 1800 {
            let pb = AppIdentity.pasteboard
            pb.clearContents()
            pb.setString(value, forType: .string)
            ClipboardWatcher.ownChangeCount = pb.changeCount
        }
        var components = URLComponents()
        components.scheme = "polacast"
        components.host = "speak"
        components.queryItems = [URLQueryItem(name: "text", value: value)]
        guard let url = components.url, NSWorkspace.shared.open(url) else {
            if SystemSpeechSpeaker.shared.toggleSpeak(value) {
                toast?("speaker.wave.2", "正在系统朗读", "再次点击可停止")
            }
            return
        }
        toast?("speaker.wave.2", "已发送到 PolaCast", nil)
    }
}

@MainActor
final class ImageOCROverlayWindow: NSObject, NSWindowDelegate {
    static let shared = ImageOCROverlayWindow()

    private var panel: NSPanel?

    func present(url: URL, toast: ((String, String, String?) -> Void)? = nil) {
        let model = ImageOCROverlayModel()
        let host = NSHostingController(rootView: ImageOCROverlayView(model: model, url: url, toast: toast) { [weak self] in
            self?.close()
        })
        let panel = self.panel ?? makePanel()
        panel.contentViewController = host
        panel.setContentSize(NSSize(width: 780, height: 650))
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
                    model.errorMessage = blocks.isEmpty ? "未在图片中识别到文字" : nil
                case .failure:
                    model.blocks = []
                    model.errorMessage = "无法识别这张图片中的文字"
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
            contentRect: NSRect(x: 0, y: 0, width: 780, height: 650),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        panel.title = "框选文字"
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
    @ObservedObject var model: ImageOCROverlayModel
    @ObservedObject private var speaker = SystemSpeechSpeaker.shared
    let url: URL
    let toast: ((String, String, String?) -> Void)?
    let onClose: () -> Void
    @State private var selected: Set<Int> = []
    @State private var marquee: CGRect?
    @State private var image: NSImage?

    private var headerHint: String {
        if model.isLoading {
            return "正在离线识别图上文字…"
        }
        if selected.isEmpty {
            return "点击单段文字或拖拽框选多段 · 支持直接复制与分词炸词"
        }
        return "已选 \(selected.count) 段 · 可直接复制或分词炸开"
    }

    private func copySelection() {
        guard !selectedText.isEmpty else { return }
        let pb = AppIdentity.pasteboard
        pb.clearContents()
        pb.setString(selectedText, forType: .string)
        ClipboardWatcher.ownChangeCount = pb.changeCount
        SoundEngine.shared.playCopyText()
        toast?("doc.on.doc", "已复制选区", "\(selected.count) 段")
    }

    private func explodeSelection() {
        let source = selectedText.isEmpty ? model.blocks.map(\.text).joined(separator: "\n") : selectedText
        guard !source.isEmpty else { return }
        let item = ClipItem(
            kind: .text,
            text: source,
            imageURL: nil,
            sender: ClipSender(name: "OCR 框选", id: nil, platform: "macos"),
            isRemote: false,
            sourceApp: "OCR 框选",
            contentHash: ClipStore.hash(Data(source.utf8), kind: "text")
        )
        _ = FloatingStickyNoteManager.shared.pin(item, initialMode: .explode)
        onClose()
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "text.viewfinder").foregroundStyle(Paper.accent)
                Text(headerHint)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                Button("全选") { selected = Set(model.blocks.indices) }
                    .buttonStyle(.bordered)
                Button("清空") { selected.removeAll() }
                    .buttonStyle(.bordered)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Divider()

            GeometryReader { proxy in
                let container = CGRect(origin: .zero, size: proxy.size)
                let imageSize = image?.size ?? CGSize(width: 1, height: 1)
                let imageRect = ImageOCR.aspectFitImageRect(imageSize: imageSize, in: container)
                ZStack {
                    Color.black.opacity(0.88)
                    if let image {
                        Image(nsImage: image)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if model.errorMessage == nil {
                        ProgressView("正在识别…")
                    }

                    // Google-Lens style translucent selectable text overlays (hit-tested cleanly via unified canvas gesture)
                    ForEach(Array(model.blocks.enumerated()), id: \.offset) { index, block in
                        let rect = ImageOCR.topLeftRect(for: block.box, imageRect: imageRect)
                        let isSelected = selected.contains(index)
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(isSelected ? Paper.vermilion.opacity(0.28) : Color.white.opacity(0.14))
                            .overlay(
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .stroke(
                                        isSelected ? Paper.vermilion : Color.white.opacity(0.62),
                                        lineWidth: isSelected ? 2 : 0.9
                                    )
                            )
                            .frame(width: max(8, rect.width), height: max(8, rect.height))
                            .position(x: rect.midX, y: rect.midY)
                            .allowsHitTesting(false)
                    }

                    if let marquee {
                        Rectangle()
                            .fill(Paper.vermilion.opacity(0.14))
                            .overlay(Rectangle().stroke(Paper.vermilion, style: StrokeStyle(lineWidth: 1.5, dash: [5, 3])))
                            .frame(width: marquee.width, height: marquee.height)
                            .position(x: marquee.midX, y: marquee.midY)
                            .allowsHitTesting(false)
                    }

                    // Floating quick action pill (Google Lens style) whenever 1+ segments are selected
                    if !selected.isEmpty {
                        VStack {
                            HStack(spacing: 6) {
                                Button { copySelection() } label: {
                                    Label("复制 (\(selected.count))", systemImage: "doc.on.doc")
                                        .font(.system(size: 11.5, weight: .semibold))
                                        .foregroundStyle(Color.white)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .background(Capsule().fill(Paper.vermilion))
                                }
                                .buttonStyle(.plain)

                                Button { explodeSelection() } label: {
                                    Label("分词炸词", systemImage: "sparkles")
                                        .font(.system(size: 11.5, weight: .semibold))
                                        .foregroundStyle(Color(red: 0.12, green: 0.12, blue: 0.14))
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .background(Capsule().fill(Color.black.opacity(0.06)))
                                }
                                .buttonStyle(.plain)

                                Button { selected.removeAll() } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundStyle(Color(red: 0.40, green: 0.40, blue: 0.44))
                                        .frame(width: 22, height: 22)
                                        .background(Circle().fill(Color.black.opacity(0.06)))
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .background(
                                Capsule()
                                    .fill(Color.white.opacity(0.96))
                                    .shadow(color: .black.opacity(0.28), radius: 12, y: 4)
                            )
                            .padding(.top, 12)
                            Spacer()
                        }
                    }

                    if let errorMessage = model.errorMessage {
                        Text(errorMessage).foregroundStyle(.white.opacity(0.85))
                    }
                }
                .contentShape(Rectangle())
                .coordinateSpace(name: "ocr-image")
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .named("ocr-image"))
                        .onChanged { value in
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
                    image = NSImage(contentsOf: url)
                }
            }
            .padding(12)

            Divider()

            HStack(spacing: 8) {
                Button("💥 分词炸开") {
                    explodeSelection()
                }
                .buttonStyle(.borderedProminent)

                Button("📋 复制选区") {
                    copySelection()
                }
                .buttonStyle(.bordered)

                Button(PolaCastQuickAction.buttonTitle(isSpeaking: speaker.isSpeaking)) {
                    PolaCastQuickAction.speak(selectedText, toast: toast)
                }
                .buttonStyle(.bordered)
                .disabled(selectedText.isEmpty && !speaker.isSpeaking)
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 16)
        }
        .frame(minWidth: 620, minHeight: 520)
        .background(.regularMaterial)
    }

    private var selectedText: String {
        model.blocks.enumerated()
            .filter { selected.contains($0.offset) }
            .map(\.element.text)
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
