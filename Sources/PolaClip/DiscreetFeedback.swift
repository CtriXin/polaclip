import AppKit
import SwiftUI

/// DESIGN_SPEC §5: arrivals never open the drawer. They are announced at
/// most by the edge bar (an absorb pulse, the breathing viewfinder dot) and
/// a tiny desensitized capsule. Nothing here ever carries a thumbnail, a
/// text excerpt or (unless the user opts in) the digits of a one-time code.

/// Settings → 隐私: how arrivals are announced.
enum SyncFeedbackMode: String, CaseIterable, Identifiable {
    /// 顶边微光呼吸 (default): one whisper-soft vermilion breath along the
    /// top edge / notch contour. 提醒，但不要太明确 — no lip, no card, no text.
    case breathOnly
    /// 微光 + 脱敏文字胶囊
    case capsule
    /// 完全静音
    case silent

    static let `default`: SyncFeedbackMode = .breathOnly

    var id: String { rawValue }

    var label: String {
        switch self {
        case .breathOnly: return L10n.tr("顶边微光呼吸（克制）")
        case .capsule: return L10n.tr("微光 + 脱敏文字胶囊")
        case .silent: return L10n.tr("完全静音")
        }
    }

    /// A stored raw value, or the default for anything missing or unknown.
    static func resolve(_ raw: String?) -> SyncFeedbackMode {
        SyncFeedbackMode(rawValue: raw ?? "") ?? .default
    }
}

/// Something worth a discreet note.
enum DiscreetEvent: Equatable {
    /// A screenshot or copied image on this Mac went into the drawer.
    case localCapture
    /// Copied text on this Mac went into the drawer (off by default).
    case localTextCapture
    /// A clip from another device went into the (closed) drawer.
    case remoteArrival(device: String, isImage: Bool)
    /// A one-time code went to the clipboard (never into the drawer).
    case otp(code: String, ttl: TimeInterval, device: String)
}

/// What the capsule shows. Built only from fixed copy and a device name.
struct CapsuleContent: Equatable {
    let symbol: String
    let title: String
    let detail: String?
    /// How long it stays before it fades out.
    let duration: TimeInterval
}

/// The visual response to one event.
struct FeedbackPlan: Equatable {
    /// The 0.8 s warm absorb pulse flowing into the active edge bar.
    var absorbPulse = false
    var capsule: CapsuleContent?

    static let none = FeedbackPlan()
}

enum DiscreetFeedback {
    static let showPlaintextOTPDefault = false

    static let absorbPulseDuration: TimeInterval = 0.8
    static let localCapsuleDuration: TimeInterval = 1.2
    static let remoteCapsuleDuration: TimeInterval = 1.8
    static let otpCapsuleDuration: TimeInterval = 3.0
    /// Nominal capsule width; long device names are shortened to fit.
    static let capsuleWidth: CGFloat = 180

    static var localCaptureTitle: String { L10n.tr("已收入拍立贴") }

    /// Settings → 到达提示: which triggers may announce at all. One-time
    /// codes always get their (contentless) cue: the code is on the clipboard.
    static func isTriggerEnabled(_ event: DiscreetEvent, flashOnLocalText: Bool, flashOnLocalImage: Bool,
                                 flashOnRemoteArrival: Bool) -> Bool {
        switch event {
        case .localTextCapture: return flashOnLocalText
        case .localCapture: return flashOnLocalImage
        case .remoteArrival: return flashOnRemoteArrival
        case .otp: return true
        }
    }

    /// Device names are shortened so the capsule stays ~180 px wide.
    static func shortDeviceName(_ name: String, limit: Int = 12) -> String {
        let t = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = t.isEmpty ? L10n.tr("其它设备") : t
        return base.count > limit ? String(base.prefix(limit - 1)) + "…" : base
    }

    static func remoteTitle(device: String, isImage: Bool) -> String {
        L10n.fmt("来自 %@ · ", String(describing: shortDeviceName(device))) + (isImage ? L10n.tr("收到新照片") : L10n.tr("收到 1 项新内容"))
    }

    static func otpTitle(code: String, ttl: TimeInterval, showPlaintext: Bool) -> String {
        let secs = Int(ttl.rounded())
        if showPlaintext { return L10n.fmt("验证码 %@ · %@秒后自动清除", String(describing: code), String(describing: secs)) }
        return L10n.fmt("验证码已就绪 · %@秒后自动清除", String(describing: secs))
    }

    static func otpDetail(device: String) -> String {
        L10n.fmt("来自 %@ · 按 ⌘V 直接粘贴", String(describing: shortDeviceName(device)))
    }

    /// The single decision point, free of AppKit so it can be tested.
    /// - `drawerOpen`: the user is already looking at the cards, so no capsule.
    static func plan(for event: DiscreetEvent, mode: SyncFeedbackMode, showPlaintextOTP: Bool,
                     drawerOpen: Bool) -> FeedbackPlan {
        switch event {
        case .localTextCapture:
            // Text is copied all day long: only the restrained breath, never a capsule.
            return mode == .silent ? .none : FeedbackPlan(absorbPulse: true)
        case .localCapture:
            switch mode {
            case .silent: return .none
            case .breathOnly: return FeedbackPlan(absorbPulse: true)
            case .capsule:
                return FeedbackPlan(absorbPulse: true, capsule: drawerOpen ? nil : CapsuleContent(
                    symbol: "camera.viewfinder", title: localCaptureTitle, detail: nil, duration: localCapsuleDuration))
            }
        case .remoteArrival(let device, let isImage):
            // The breathing dot and the menu bar dot follow the unread count
            // on their own; this only adds the optional capsule.
            guard mode == .capsule, !drawerOpen else { return .none }
            return FeedbackPlan(capsule: CapsuleContent(
                symbol: isImage ? "photo" : "tray.and.arrow.down", title: remoteTitle(device: device, isImage: isImage),
                detail: nil, duration: remoteCapsuleDuration))
        case .otp(let code, let ttl, let device):
            switch mode {
            case .silent: return .none
            case .breathOnly: return FeedbackPlan(absorbPulse: true)
            case .capsule:
                return FeedbackPlan(absorbPulse: true, capsule: CapsuleContent(
                    symbol: "key.viewfinder", title: otpTitle(code: code, ttl: ttl, showPlaintext: showPlaintextOTP),
                    detail: otpDetail(device: device), duration: otpCapsuleDuration))
            }
        }
    }
}

// MARK: - The capsule

struct DiscreetCapsuleView: View {
    let content: CapsuleContent

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: content.symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Paper.accent)
            VStack(alignment: .leading, spacing: 1) {
                Text(content.title).font(.system(size: 11, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                if let detail = content.detail {
                    Text(detail).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 6)
        .frame(minWidth: DiscreetFeedback.capsuleWidth, maxWidth: DiscreetFeedback.capsuleWidth + 60)
        .fixedSize()
        .background(Capsule().fill(.thinMaterial))
        .glassRim(Capsule())
        .shadow(color: .black.opacity(0.14), radius: 6, y: 2)
        .padding(8)
    }
}

/// Shows the capsule docked beside the active edge handle. The panel is
/// non-activating, click-through and excluded from screen sharing, so it
/// never steals focus and stays off a projected or recorded screen.
@MainActor
final class DiscreetCapsuleController {
    private let panel: FloatingPanel = {
        FloatingPanel()
    }()

    func applyScreenCaptureProtection(_ hide: Bool) {
        panel.sharingType = ScreenCaptureProtection.sharingType(hide: hide)
    }
    private var hideWork: DispatchWorkItem?
    private var generation = 0

    /// Where the active edge handle is: its side and its visible rect, in
    /// global coordinates. Nil when the edge trigger is off.
    var anchor: () -> (side: EdgeSide, rect: CGRect, screen: CGRect)? = { nil }
    var fallbackSide: () -> EdgeSide = { .left }
    /// Top-centre mode: the notch / island; the capsule docks just below it.
    var topAnchor: () -> CGRect? = { nil }

    func show(_ content: CapsuleContent) {
        generation += 1
        let gen = generation
        let host = NSHostingView(rootView: DiscreetCapsuleView(content: content))
        let size = host.fittingSize
        host.frame = NSRect(origin: .zero, size: size)
        panel.contentView = host

        let frame: NSRect
        if let t = topAnchor() {
            // Below the notch lip (which grows 16 pt), centred.
            frame = NSRect(x: (t.midX - size.width / 2).rounded(), y: t.minY - NotchGeometry.lipDrop - 4 - size.height,
                           width: size.width, height: size.height)
        } else if let a = anchor() {
            let x = a.side == .left ? a.rect.maxX + 4 : a.rect.minX - 4 - size.width
            var y = a.rect.midY - size.height / 2
            y = min(max(y, a.screen.minY + 4), a.screen.maxY - 4 - size.height)
            frame = NSRect(x: x, y: y, width: size.width, height: size.height)
        } else {
            let p = NSEvent.mouseLocation
            let vis = (NSScreen.screens.first { NSMouseInRect(p, $0.frame, false) } ?? NSScreen.main)?.visibleFrame ?? .zero
            let x = fallbackSide() == .left ? vis.minX + 6 : vis.maxX - 6 - size.width
            frame = NSRect(x: x, y: vis.midY - size.height / 2, width: size.width, height: size.height)
        }
        panel.setFrame(frame, display: true)
        if !panel.isVisible { panel.alphaValue = 0 }
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.14
            panel.animator().alphaValue = 1
        }
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, gen == self.generation else { return }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.3
                self.panel.animator().alphaValue = 0
            }, completionHandler: { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, gen == self.generation else { return }
                    self.panel.orderOut(nil)
                }
            })
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + content.duration, execute: work)
    }
}
