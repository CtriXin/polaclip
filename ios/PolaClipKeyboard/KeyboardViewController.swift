import UIKit

/// Offers the latest text / link cards (read from the App Group) for one-tap insertion.
/// One-time codes and secrets are never stored there, and the keyboard filters secrets again before showing
/// anything, so it can never display or type a password / key.
///
/// Visual tokens mirror the app's Polaroid theme in dynamic Dark/Light variants:
/// Warm Archival Paper (#F7F4EE / #181817), Pure Polaroid Card (#FDFCF8 / #242421),
/// Warm Ink (#191816 / #F7F4EE), single #FF5A36 vermilion accents.
final class KeyboardViewController: UIInputViewController {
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

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Self.paper

        let scroll = UIScrollView()
        let row = UIStackView()
        row.axis = .horizontal
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(row)
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.showsHorizontalScrollIndicator = false

        let recent = PolaClipSharedStore.recent().filter { !PolaClipSecurity.looksSecret($0.text) }.prefix(12)
        if recent.isEmpty { row.addArrangedSubview(chip(title: "PolaClip · 暂无可粘贴卡片", action: nil)) }
        for clip in recent {
            row.addArrangedSubview(chip(title: String(clip.text.prefix(28)), action: UIAction { [weak self] action in
                self?.textDocumentProxy.insertText(clip.text)
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                if let sender = action.sender as? UIButton { self?.pulse(sender) }
            }))
        }

        let globe = UIButton(type: .system)
        globe.setImage(UIImage(systemName: "globe"), for: .normal)
        globe.tintColor = Self.ink.withAlphaComponent(0.75)
        globe.addTarget(self, action: #selector(handleInputModeList(from:with:)), for: .allTouchEvents)
        // Single vermilion brand dash centered in the bottom bar.
        let stripe = UIView()
        stripe.backgroundColor = Self.coral
        stripe.layer.cornerRadius = 1.75
        stripe.translatesAutoresizingMaskIntoConstraints = false
        stripe.widthAnchor.constraint(equalToConstant: 16).isActive = true
        stripe.heightAnchor.constraint(equalToConstant: 3.5).isActive = true
        stripe.isUserInteractionEnabled = false
        let delete = UIButton(type: .system, primaryAction: UIAction(image: UIImage(systemName: "delete.left")) { [weak self] _ in
            self?.textDocumentProxy.deleteBackward()
        })
        delete.tintColor = Self.coral
        let bar = UIStackView(arrangedSubviews: [globe, UIView(), stripe, UIView(), delete])
        bar.alignment = .center
        bar.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(scroll)
        view.addSubview(bar)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            scroll.topAnchor.constraint(equalTo: view.topAnchor, constant: 10),
            scroll.heightAnchor.constraint(equalToConstant: 44),
            row.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            row.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            row.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            row.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
            bar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            bar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            bar.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 10),
            bar.heightAnchor.constraint(equalToConstant: 40),
            view.heightAnchor.constraint(equalToConstant: 130),
        ])
    }

    /// Quick tactile pulse so the user feels the card was pasted.
    private func pulse(_ button: UIButton) {
        UIView.animate(withDuration: 0.12, animations: {
            button.transform = CGAffineTransform(scaleX: 0.92, y: 0.92)
        }) { _ in
            UIView.animate(withDuration: 0.18, delay: 0, usingSpringWithDamping: 0.5, initialSpringVelocity: 4) {
                button.transform = .identity
            }
        }
    }

    private func chip(title: String, action: UIAction?) -> UIButton {
        var config = UIButton.Configuration.filled()
        config.title = title.replacingOccurrences(of: "\n", with: " ")
        config.baseBackgroundColor = Self.card
        config.baseForegroundColor = Self.ink
        config.cornerStyle = .medium
        config.background.strokeColor = Self.ink.withAlphaComponent(0.12)
        config.background.strokeWidth = 0.5
        config.titleTextAttributesTransformer = .init { incoming in
            var out = incoming
            out.font = UIFont.monospacedSystemFont(ofSize: 13, weight: .medium)
            return out
        }
        let b = UIButton(configuration: config)
        if let action { b.addAction(action, for: .touchUpInside) }
        return b
    }
}
