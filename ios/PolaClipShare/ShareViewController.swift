import UIKit
import UniformTypeIdentifiers

final class ShareViewController: UIViewController {
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        Task { @MainActor in
            await share()
            extensionContext?.completeRequest(returningItems: nil)
        }
    }

    @MainActor
    private func share() async {
        let client = PolaClipSyncClient()
        guard client.isPaired else { return }
        let items = (extensionContext?.inputItems as? [NSExtensionItem]) ?? []
        for provider in items.flatMap({ $0.attachments ?? [] }) {
            if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier),
               let url = try? await provider.loadItem(forTypeIdentifier: UTType.url.identifier) as? URL {
                try? await client.send(text: url.absoluteString, kind: "link")
            } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier),
                      let png = await loadPNG(from: provider) {
                try? await client.send(text: "", kind: "image", data: png)
            } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier),
                      let text = try? await provider.loadItem(forTypeIdentifier: UTType.plainText.identifier) as? String {
                try? await client.send(text: text)
            }
        }
    }

    private func loadPNG(from provider: NSItemProvider) async -> Data? {
        let item = try? await provider.loadItem(forTypeIdentifier: UTType.image.identifier)
        if let image = item as? UIImage { return image.pngData() }
        if let url = item as? URL, let data = try? Data(contentsOf: url) { return UIImage(data: data)?.pngData() }
        if let data = item as? Data { return UIImage(data: data)?.pngData() }
        return nil
    }
}
