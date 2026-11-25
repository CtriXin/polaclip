import UIKit

/// Offers the latest text / link cards (read from the App Group) for one-tap insertion.
/// One-time codes and secrets are never stored there, and the keyboard filters secrets again before showing
/// anything, so it can never display or type a password / key.
final class KeyboardViewController: UIInputViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 0.969, green: 0.957, blue: 0.933, alpha: 1)

        let scroll = UIScrollView()
        let row = UIStackView()
        row.axis = .horizontal
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(row)
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.showsHorizontalScrollIndicator = false

        let recent = PolaClipSharedStore.recent().filter { !PolaClipSecurity.looksSecret($0.text) }.prefix(12)
        if recent.isEmpty { row.addArrangedSubview(chip(title: "PolaClip · no cards yet", action: nil)) }
        for clip in recent {
            row.addArrangedSubview(chip(title: String(clip.text.prefix(28)), action: UIAction { [weak self] _ in
                self?.textDocumentProxy.insertText(clip.text)
            }))
        }

        let globe = UIButton(type: .system)
        globe.setImage(UIImage(systemName: "globe"), for: .normal)
        globe.addTarget(self, action: #selector(handleInputModeList(from:with:)), for: .allTouchEvents)
        let delete = UIButton(type: .system, primaryAction: UIAction(image: UIImage(systemName: "delete.left")) { [weak self] _ in
            self?.textDocumentProxy.deleteBackward()
        })
        let bar = UIStackView(arrangedSubviews: [globe, UIView(), delete])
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

    private func chip(title: String, action: UIAction?) -> UIButton {
        var config = UIButton.Configuration.filled()
        config.title = title.replacingOccurrences(of: "\n", with: " ")
        config.baseBackgroundColor = .white
        config.baseForegroundColor = UIColor(red: 0.098, green: 0.094, blue: 0.086, alpha: 1)
        config.cornerStyle = .small
        let b = UIButton(configuration: config)
        if let action { b.addAction(action, for: .touchUpInside) }
        return b
    }
}
