import AppIntents
import UniformTypeIdentifiers
import UIKit

/// Sends the current clipboard over Protocol v3 (E2EE) from supported system actions.
struct SendClipboardToPolaClipIntent: AppIntent {
    static var title: LocalizedStringResource = "发送剪贴板到 PolaClip"
    static var description = IntentDescription("将当前设备的剪贴板加密同步到已配对的设备。")
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    static var openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let sync = PolaClipSyncClient()
        guard sync.isPaired else { return .result(dialog: "请先打开 PolaClip 完成扫码配对。") }
        guard sync.outboundSyncEnabled else { return .result(dialog: "已暂停将本机复制同步到其他设备，请先在设置开启。") }
        let pb = UIPasteboard.general
        guard !PolaClipSyncClient.isConcealed(pb) else {
            return .result(dialog: "剪贴板包含受保护的内容，未发送。")
        }
        if let text = pb.string, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            do {
                try await sync.send(text: text, kind: "text")
                return .result(dialog: "已发送文本到同步设备。")
            } catch {
                return .result(dialog: "发送失败：\(error.localizedDescription)")
            }
        }
        if let img = pb.image, let data = img.pngData() {
            do {
                try await sync.send(text: "", kind: "image", data: data)
                return .result(dialog: "已发送图片到同步设备。")
            } catch {
                return .result(dialog: "发送失败：\(error.localizedDescription)")
            }
        }
        return .result(dialog: "剪贴板为空。")
    }
}

/// Sends a passed-in screenshot (from Shortcuts "Take Screenshot") or the latest recent screenshot from Photos.
/// Designed for Back Tap and Action Button workflows.
struct SendLatestScreenshotIntent: AppIntent {
    static var title: LocalizedStringResource = "截屏并发送"
    static var description = IntentDescription("发送传入的截图或最近 5 分钟内的最新截屏到已配对设备，适合轻点背面或操作按钮。")
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    static var openAppWhenRun = false

    @Parameter(title: "截图", supportedTypeIdentifiers: ["public.image"])
    var image: IntentFile?

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let sync = PolaClipSyncClient()
        guard sync.isPaired else { return .result(dialog: "请先打开 PolaClip 完成扫码配对。") }
        guard sync.outboundSyncEnabled else { return .result(dialog: "已暂停将本机复制同步到其他设备，请先在设置开启。") }
        guard ScreenshotCollector.isEnabled else { return .result(dialog: "截图同步已关闭，请先在设置中开启。") }
        let maxBytes = sync.relayLimits?.maxImage ?? V3.maxRawBytes

        let payload: Data
        if let file = image, !file.data.isEmpty {
            guard let prepared = ScreenshotCollector.preparePayload(file.data, maxBytes: maxBytes) else {
                return .result(dialog: "截图体积过大，无法发送。")
            }
            payload = prepared
        } else {
            let granted = await ScreenshotCollector.requestAuthorizationIfNeeded()
            guard granted else { return .result(dialog: "请先允许 PolaClip 访问相册以读取最新截图，或在快捷指令中串联「截屏」操作。") }
            guard let latest = await ScreenshotCollector.fetchLatestScreenshotData(maxAgeSeconds: 300, skipSeen: false, maxBytes: maxBytes) else {
                return .result(dialog: "最近 5 分钟内没有新截图。")
            }
            ScreenshotCollector.markSeen(latest.id)
            payload = latest.data
        }

        do {
            try await sync.send(text: "", kind: "image", data: payload)
            return .result(dialog: "已发送最新截图到同步设备。")
        } catch {
            return .result(dialog: "发送失败：\(error.localizedDescription)")
        }
    }
}

struct PolaClipShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: SendClipboardToPolaClipIntent(),
            phrases: ["用 \(.applicationName) 发送剪贴板", "发送剪贴板到 \(.applicationName)"],
            shortTitle: "发送剪贴板",
            systemImageName: "paperplane.fill"
        )
        AppShortcut(
            intent: SendLatestScreenshotIntent(),
            phrases: ["用 \(.applicationName) 截屏并发送", "用 \(.applicationName) 发送最新截图", "发送最新截图到 \(.applicationName)"],
            shortTitle: "截屏并发送",
            systemImageName: "camera.viewfinder"
        )
    }
}
