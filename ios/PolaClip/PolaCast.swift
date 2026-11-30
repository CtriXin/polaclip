import AVFoundation
import Combine
import UIKit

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

@MainActor
enum PolaCast {
    static var isInstalled: Bool {
        guard let base = URL(string: "polacast://speak") else { return false }
        return UIApplication.shared.canOpenURL(base)
    }

    static func buttonTitle(installed: Bool? = nil, isSpeaking: Bool = false) -> String {
        if installed ?? isInstalled { return "🔊 拍立播朗读" }
        return isSpeaking ? "⏹ 停止朗读" : "🔊 系统朗读"
    }

    static func speak(_ text: String, feedback: @escaping (String) -> Void) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !isInstalled {
            if SystemSpeechSpeaker.shared.isSpeaking {
                SystemSpeechSpeaker.shared.stop()
                feedback("已停止系统朗读")
                return
            }
            guard !trimmed.isEmpty else { return }
            if SystemSpeechSpeaker.shared.toggleSpeak(trimmed) {
                feedback("正在系统朗读（再次点击可停止）")
            }
            return
        }
        guard !trimmed.isEmpty else { return }
        let base = URL(string: "polacast://speak")!
        let long = trimmed.count > 1500
        if long { PolaClipSyncClient.writePasteboard(text: trimmed, expiresAfter: 60) }
        var parts = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        if !long { parts.queryItems = [URLQueryItem(name: "text", value: trimmed)] }
        guard let url = parts.url else { feedback("无法打开拍立播，请复制文字后重试"); return }
        UIApplication.shared.open(url, options: [:]) { success in
            Task { @MainActor in
                if success {
                    feedback(long ? "文字已复制，请在拍立播中粘贴朗读" : "已交给拍立播朗读")
                } else if SystemSpeechSpeaker.shared.toggleSpeak(trimmed) {
                    feedback("正在系统朗读（再次点击可停止）")
                } else {
                    feedback("暂时无法打开拍立播，请稍后重试")
                }
            }
        }
    }
}
