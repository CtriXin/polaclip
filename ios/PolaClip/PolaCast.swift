import UIKit

@MainActor
enum PolaCast {
    static func speak(_ text: String, feedback: @escaping (String) -> Void) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        guard let base = URL(string: "polacast://speak"), UIApplication.shared.canOpenURL(base) else {
            feedback("尚未安装拍立播，可先复制文字后朗读")
            return
        }
        let long = text.count > 1500
        if long { PolaClipSyncClient.writePasteboard(text: text, expiresAfter: 60) }
        var parts = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        if !long { parts.queryItems = [URLQueryItem(name: "text", value: text)] }
        guard let url = parts.url else { feedback("无法打开拍立播，请复制文字后重试"); return }
        UIApplication.shared.open(url, options: [:]) { success in
            Task { @MainActor in
                feedback(success ? (long ? "文字已复制，请在拍立播中粘贴朗读" : "已交给拍立播朗读") : "暂时无法打开拍立播，请稍后重试")
            }
        }
    }
}
