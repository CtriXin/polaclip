import AppKit
import SwiftUI

/// Legacy guided-highlight card. Post-update and "本版更新说明" use the real
/// release notes in `AppUpdater` / `UpdateWindowController`. This window is no
/// longer presented automatically; the interactive tour stays on the onboarding flow.
@MainActor
final class WhatsNewGuideController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    var onTryStep: ((OnboardingStep) -> Void)?

    var isShowing: Bool { window != nil }

    func applyScreenCaptureProtection(_ hide: Bool) {
        window?.sharingType = ScreenCaptureProtection.sharingType(hide: hide)
    }

    func show(screen: NSScreen? = nil) {
        let isNew = window == nil
        let build = GuideCatalog.effectiveBuildNumber()
        let root = WhatsNewGuideView(
            version: AppIdentity.version == "dev" ? "1.0.0" : AppIdentity.version,
            build: build,
            highlights: GuideCatalog.highlights,
            onTry: { [weak self] step in
                GuideState.markWhatsNewSeen(settings: .shared, currentBuild: build)
                self?.close()
                self?.onTryStep?(step)
            },
            onDismiss: { [weak self] in
                GuideState.markWhatsNewSeen(settings: .shared, currentBuild: build)
                self?.close()
            }
        )
        .polaTint()
        .polaLocalizedRoot()

        let size = NSSize(width: 520, height: 456)
        if let w = window {
            w.contentViewController = NSHostingController(rootView: root)
            w.setContentSize(size)
            WindowPlacement.present(w, on: screen, isNew: false)
        } else {
            let w = NSWindow(
                contentRect: NSRect(origin: .zero, size: size),
                styleMask: [.titled, .closable],
                backing: .buffered,
                defer: false
            )
            w.title = L10n.tr("PolaClip 本次更新亮点")
            w.isMovableByWindowBackground = true
            w.isReleasedWhenClosed = false
            w.sharingType = ScreenCaptureProtection.currentSharingType
            w.delegate = self
            let hc = NSHostingController(rootView: root)
            hc.sizingOptions = []
            w.contentViewController = hc
            w.minSize = size
            w.maxSize = size
            w.setContentSize(size)
            window = w
            WindowPlacement.present(w, on: screen, isNew: isNew)
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func close() {
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        GuideState.markWhatsNewSeen(settings: .shared)
        window = nil
    }
}

private struct WhatsNewGuideView: View {
    let version: String
    let build: Int
    let highlights: [GuideHighlight]
    let onTry: (OnboardingStep) -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                BrandMark().frame(width: 30, height: 30)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(L10n.tr("本次更新亮点"))
                            .font(.system(size: 17, weight: .bold, design: .rounded))
                        Text("v\(version) · Build \(build)")
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Paper.accent)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Paper.accent.opacity(0.12)))
                    }
                    Text(L10n.tr("已为你准备好 3 项核心体验，点击「试一下」可直接上手体验。"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 24)
            .padding(.top, 20)
            .padding(.bottom, 16)

            Divider()

            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 11) {
                    ForEach(highlights) { item in
                        HStack(alignment: .center, spacing: 12) {
                            Image(systemName: item.symbol)
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(Paper.accent)
                                .frame(width: 34, height: 34)
                                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Paper.accent.opacity(0.12)))

                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.title)
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(.primary)
                                Text(item.detail)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 10)
                            if let actionTitle = item.tryActionTitle, let step = item.targetStep {
                                Button(actionTitle) {
                                    onTry(step)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .tint(Paper.accent)
                                .fixedSize()
                            }
                        }
                        .padding(12)
                        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Color.primary.opacity(0.04)))
                    }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 16)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()

            HStack(spacing: 12) {
                Text(L10n.tr("可随时在 设置 → 通用 中重看完整引导"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Spacer()
                Button(L10n.tr("跳过"), action: onDismiss)
                    .buttonStyle(.borderless)
                    .keyboardShortcut(.cancelAction)
                Button(L10n.tr("知道了"), action: onDismiss)
                    .buttonStyle(.borderedProminent)
                    .tint(Paper.accent)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 24)
            .padding(.top, 14)
            .padding(.bottom, 18)
        }
        .frame(width: 520, height: 456)
    }
}
