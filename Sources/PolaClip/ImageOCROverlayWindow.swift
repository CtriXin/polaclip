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
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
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
            return "正在离线识别中…（复杂排版偶有误差，建议核对）"
        }
        if selected.isEmpty {
            return "点击或拖动选区 · 复杂排版建议核对"
        }
        return "已选 \(selected.count) 段"
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "text.viewfinder").foregroundStyle(Paper.accent)
                Text("框选文字").font(.headline)
                Text(headerHint)
                    .font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                Button("全选") { selected = Set(model.blocks.indices) }
                    .buttonStyle(.bordered)
                Button("清空") { selected.removeAll() }
                    .buttonStyle(.bordered)
                Button { onClose() } label: {
                    Image(systemName: "xmark").frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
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

                    ForEach(Array(model.blocks.enumerated()), id: \.offset) { index, block in
                        let rect = ImageOCR.topLeftRect(for: block.box, imageRect: imageRect)
                        RoundedRectangle(cornerRadius: 3)
                            .fill(selected.contains(index) ? Color.orange.opacity(0.32) : Color.yellow.opacity(0.14))
                            .overlay(
                                RoundedRectangle(cornerRadius: 3)
                                    .stroke(selected.contains(index) ? Color.orange : Color.yellow.opacity(0.85),
                                            lineWidth: selected.contains(index) ? 2 : 1)
                            )
                            .frame(width: rect.width, height: rect.height)
                            .position(x: rect.midX, y: rect.midY)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                if selected.contains(index) {
                                    selected.remove(index)
                                } else {
                                    selected.insert(index)
                                }
                            }
                    }

                    if let marquee {
                        Rectangle()
                            .fill(Color.orange.opacity(0.12))
                            .overlay(Rectangle().stroke(Color.orange, style: StrokeStyle(lineWidth: 1.5, dash: [5, 3])))
                            .frame(width: marquee.width, height: marquee.height)
                            .position(x: marquee.midX, y: marquee.midY)
                            .allowsHitTesting(false)
                    }

                    if let errorMessage = model.errorMessage {
                        Text(errorMessage).foregroundStyle(.white.opacity(0.85))
                    }
                }
                .coordinateSpace(name: "ocr-image")
                .gesture(
                    DragGesture(minimumDistance: 5, coordinateSpace: .named("ocr-image"))
                        .onChanged { value in
                            marquee = CGRect(
                                x: min(value.startLocation.x, value.location.x),
                                y: min(value.startLocation.y, value.location.y),
                                width: abs(value.location.x - value.startLocation.x),
                                height: abs(value.location.y - value.startLocation.y)
                            )
                        }
                        .onEnded { _ in
                            guard let marquee else { return }
                            let hit = model.blocks.indices.filter {
                                ImageOCR.topLeftRect(for: model.blocks[$0].box, imageRect: imageRect).intersects(marquee)
                            }
                            selected.formUnion(hit)
                            self.marquee = nil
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
                    guard !selectedText.isEmpty else { return }
                    let item = ClipItem(
                        kind: .text,
                        text: selectedText,
                        imageURL: nil,
                        sender: ClipSender(name: "OCR 框选", id: nil, platform: "macos"),
                        isRemote: false,
                        sourceApp: "OCR 框选",
                        contentHash: ClipStore.hash(Data(selectedText.utf8), kind: "text")
                    )
                    _ = FloatingStickyNoteManager.shared.pin(item, initialMode: .explode)
                    onClose()
                }
                .buttonStyle(.borderedProminent)

                Button("📋 复制选区") {
                    guard !selectedText.isEmpty else { return }
                    let pb = AppIdentity.pasteboard
                    pb.clearContents()
                    pb.setString(selectedText, forType: .string)
                    ClipboardWatcher.ownChangeCount = pb.changeCount
                    SoundEngine.shared.playCopyText()
                    toast?("doc.on.doc", "已复制选区", "\(selected.count) 段")
                }
                .buttonStyle(.bordered)

                Button(PolaCastQuickAction.buttonTitle(isSpeaking: speaker.isSpeaking)) {
                    PolaCastQuickAction.speak(selectedText, toast: toast)
                }
                .buttonStyle(.bordered)
                .disabled(selectedText.isEmpty && !speaker.isSpeaking)
                Spacer()
            }
            .padding(12)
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
