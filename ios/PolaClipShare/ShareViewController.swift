import UIKit
import ImageIO
import UniformTypeIdentifiers

/// System share sheet → E2EE send to the sync group.
/// Shows a small Polaroid-branded card with live status so the send never feels silent.
final class ShareViewController: UIViewController {
    private static let paper = UIColor { t in
        t.userInterfaceStyle == .dark
            ? UIColor(red: 0.094, green: 0.094, blue: 0.090, alpha: 1)
            : UIColor(red: 0.969, green: 0.957, blue: 0.933, alpha: 1)
    }
    private static let card = UIColor { t in
        t.userInterfaceStyle == .dark
            ? UIColor(red: 0.141, green: 0.141, blue: 0.129, alpha: 1)
            : UIColor(white: 1, alpha: 1)
    }
    private static let ink = UIColor { t in
        t.userInterfaceStyle == .dark
            ? UIColor(red: 0.969, green: 0.957, blue: 0.933, alpha: 1)
            : UIColor(red: 0.098, green: 0.094, blue: 0.086, alpha: 1)
    }
    private static let coral = UIColor(red: 1.000, green: 0.353, blue: 0.212, alpha: 1)
    private static let emerald = UIColor(red: 0.16, green: 0.68, blue: 0.44, alpha: 1)

    private enum Outcome {
        case sent, unpaired, empty, failed(String)
        var ok: Bool { if case .sent = self { return true }; return false }
    }

    private let iconBadge = UIImageView()
    private let statusLabel = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Self.paper

        let cardView = UIView()
        cardView.backgroundColor = Self.card
        cardView.layer.cornerRadius = 16
        cardView.layer.cornerCurve = .continuous
        cardView.layer.borderWidth = 0.5
        cardView.layer.borderColor = Self.ink.withAlphaComponent(0.10).cgColor
        cardView.translatesAutoresizingMaskIntoConstraints = false

        // Brand row: vermilion dash + wordmark.
        let stripe = UIView()
        stripe.backgroundColor = Self.coral
        stripe.layer.cornerRadius = 1.75
        stripe.translatesAutoresizingMaskIntoConstraints = false
        let brand = UILabel()
        brand.text = "POLACLIP"
        brand.font = .monospacedSystemFont(ofSize: 10, weight: .bold)
        brand.textColor = Self.ink.withAlphaComponent(0.55)
        let brandRow = UIStackView(arrangedSubviews: [stripe, brand, UIView()])
        brandRow.alignment = .center
        brandRow.spacing = 8
        brandRow.translatesAutoresizingMaskIntoConstraints = false

        let iconWrap = UIView()
        iconWrap.backgroundColor = Self.coral.withAlphaComponent(0.14)
        iconWrap.layer.cornerRadius = 22
        iconWrap.translatesAutoresizingMaskIntoConstraints = false
        iconBadge.image = UIImage(systemName: "paperplane.fill")
        iconBadge.tintColor = Self.coral
        iconBadge.contentMode = .scaleAspectFit
        iconBadge.translatesAutoresizingMaskIntoConstraints = false
        iconWrap.addSubview(iconBadge)

        let title = UILabel()
        title.text = "发送到同步组"
        title.font = .systemFont(ofSize: 15, weight: .bold)
        title.textColor = Self.ink

        statusLabel.text = "正在加密发送…"
        statusLabel.font = .systemFont(ofSize: 13, weight: .medium)
        statusLabel.textColor = Self.ink.withAlphaComponent(0.65)
        statusLabel.numberOfLines = 2
        statusLabel.textAlignment = .center

        spinner.color = Self.coral
        spinner.startAnimating()

        let textCol = UIStackView(arrangedSubviews: [title, statusLabel, spinner])
        textCol.axis = .vertical
        textCol.alignment = .center
        textCol.spacing = 8
        textCol.translatesAutoresizingMaskIntoConstraints = false

        cardView.addSubview(brandRow)
        cardView.addSubview(iconWrap)
        cardView.addSubview(textCol)
        view.addSubview(cardView)

        NSLayoutConstraint.activate([
            stripe.widthAnchor.constraint(equalToConstant: 14),
            stripe.heightAnchor.constraint(equalToConstant: 3.5),
            iconWrap.widthAnchor.constraint(equalToConstant: 44),
            iconWrap.heightAnchor.constraint(equalToConstant: 44),
            iconBadge.centerXAnchor.constraint(equalTo: iconWrap.centerXAnchor),
            iconBadge.centerYAnchor.constraint(equalTo: iconWrap.centerYAnchor),
            iconBadge.widthAnchor.constraint(equalToConstant: 20),
            iconBadge.heightAnchor.constraint(equalToConstant: 20),

            cardView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            cardView.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            cardView.widthAnchor.constraint(lessThanOrEqualToConstant: 320),
            cardView.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 28),
            cardView.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -28),

            brandRow.topAnchor.constraint(equalTo: cardView.topAnchor, constant: 16),
            brandRow.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 16),
            brandRow.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -16),

            iconWrap.topAnchor.constraint(equalTo: brandRow.bottomAnchor, constant: 14),
            iconWrap.centerXAnchor.constraint(equalTo: cardView.centerXAnchor),

            textCol.topAnchor.constraint(equalTo: iconWrap.bottomAnchor, constant: 12),
            textCol.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 18),
            textCol.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -18),
            textCol.bottomAnchor.constraint(equalTo: cardView.bottomAnchor, constant: -18),
        ])
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        Task { @MainActor in
            let outcome = await share()
            show(outcome)
            try? await Task.sleep(for: .seconds(outcome.ok ? 0.85 : 1.6))
            extensionContext?.completeRequest(returningItems: nil)
        }
    }

    private func show(_ outcome: Outcome) {
        spinner.stopAnimating()
        spinner.isHidden = true
        switch outcome {
        case .sent:
            iconBadge.image = UIImage(systemName: "checkmark")
            iconBadge.tintColor = Self.emerald
            iconBadge.superview?.backgroundColor = Self.emerald.withAlphaComponent(0.15)
            statusLabel.text = "已端到端加密发送"
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        case .unpaired:
            iconBadge.image = UIImage(systemName: "qrcode.viewfinder")
            statusLabel.text = "尚未配对 · 请先在 PolaClip 内加入同步组"
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
        case .empty:
            iconBadge.image = UIImage(systemName: "doc.questionmark")
            statusLabel.text = "没有可发送的内容"
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
        case .failed(let msg):
            iconBadge.image = UIImage(systemName: "exclamationmark.triangle.fill")
            iconBadge.tintColor = .systemRed
            iconBadge.superview?.backgroundColor = UIColor.systemRed.withAlphaComponent(0.12)
            statusLabel.text = msg
            UINotificationFeedbackGenerator().notificationOccurred(.error)
        }
        // Springy pop on the result icon.
        iconBadge.superview?.transform = CGAffineTransform(scaleX: 0.6, y: 0.6)
        UIView.animate(withDuration: 0.3, delay: 0, usingSpringWithDamping: 0.55, initialSpringVelocity: 5) {
            self.iconBadge.superview?.transform = .identity
        }
    }

    @MainActor
    private func share() async -> Outcome {
        let client = PolaClipSyncClient()
        guard client.isPaired else { return .unpaired }
        let items = (extensionContext?.inputItems as? [NSExtensionItem]) ?? []
        var sent = 0
        var lastError: String?
        for provider in items.flatMap({ $0.attachments ?? [] }) {
            do {
                if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                    let encoded = try await loadImage(from: provider)
                    try await client.send(text: "", kind: "image", data: encoded.data, mime: encoded.mime)
                    PolaClipSharedStore.enqueueShareOutboxImage(encoded.data, mime: encoded.mime, device: client.displayDeviceName)
                    sent += 1
                } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                    let item = try await provider.loadItem(forTypeIdentifier: UTType.url.identifier)
                    let url = (item as? URL) ?? (item as? String).flatMap(URL.init(string:))
                    guard let url else { throw SharePayloadValidation.Rejection.nonWebURL }
                    let text = try SharePayloadValidation.webURL(url).absoluteString
                    try await client.send(text: text, kind: "link")
                    PolaClipSharedStore.enqueueShareOutboxText(text, kind: "link", device: client.displayDeviceName)
                    sent += 1
                } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier),
                          let text = try await provider.loadItem(forTypeIdentifier: UTType.plainText.identifier) as? String {
                    try await client.send(text: text)
                    PolaClipSharedStore.enqueueShareOutboxText(text, kind: "text", device: client.displayDeviceName)
                    sent += 1
                }
            } catch {
                lastError = error.localizedDescription
            }
        }
        if sent > 0 { return .sent }
        if let lastError { return .failed(lastError) }
        return .empty
    }

    private func loadImage(from provider: NSItemProvider) async throws -> (data: Data, mime: String) {
        guard let type = provider.registeredTypeIdentifiers.first(where: { UTType($0)?.conforms(to: .image) == true }) else {
            throw SharePayloadValidation.Rejection.invalidImage
        }
        let source: CGImageSource = try await withCheckedThrowingContinuation { continuation in
            provider.loadFileRepresentation(forTypeIdentifier: type) { url, error in
                // The provider's temporary file is usable only during this callback.
                do {
                    guard let url else { throw error ?? SharePayloadValidation.Rejection.invalidImage }
                    continuation.resume(returning: try SharePayloadValidation.imageSource(file: url))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 2_048,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { throw SharePayloadValidation.Rejection.invalidImage }
        let bitmap = UIImage(cgImage: image)
        if let png = bitmap.pngData(), png.count <= V3.maxRawBytes { return (png, "image/png") }
        for quality in [0.85, 0.7] {
            if let jpeg = bitmap.jpegData(compressionQuality: quality), jpeg.count <= V3.maxRawBytes { return (jpeg, "image/jpeg") }
        }
        for edge in [1440, 1024] {
            let scale = min(1, CGFloat(edge) / CGFloat(max(bitmap.size.width, bitmap.size.height)))
            let size = CGSize(width: max(1, bitmap.size.width * scale), height: max(1, bitmap.size.height * scale))
            UIGraphicsBeginImageContextWithOptions(size, true, 1)
            bitmap.draw(in: CGRect(origin: .zero, size: size))
            let resized = UIGraphicsGetImageFromCurrentImageContext()
            UIGraphicsEndImageContext()
            if let jpeg = resized?.jpegData(compressionQuality: edge == 1440 ? 0.7 : 0.65), jpeg.count <= V3.maxRawBytes { return (jpeg, "image/jpeg") }
        }
        throw SharePayloadValidation.Rejection.imageTooLarge
    }
}
