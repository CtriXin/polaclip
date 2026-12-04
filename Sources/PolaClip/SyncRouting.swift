import Foundation

/// The parts of an incoming clip that decide what happens to it.
struct IncomingClipFields: Equatable {
    var kind: String
    var text: String?
    var hasImage: Bool = false
    var device: String
    var deviceID: String?
    var platform: String?
    var targetDevice: String?
    var targetDeviceID: String?
    var ttlSeconds: Double?
    /// Protocol v2 `ephemeral: true`: relayed live, never kept anywhere.
    var ephemeral: Bool = false
}

enum IncomingDecision: Equatable {
    case ignoreSelf
    case ignoreNotForMe
    case ignoreBlocked
    case ignoreEmpty
    /// A one-time code: straight to the clipboard, never into history.
    case otp(code: String, ttl: TimeInterval)
    case text(String)
    case image
}

/// What to do with a clip that arrived over CrossSync.
enum IncomingRouter {
    static let defaultOTPTTL: TimeInterval = 60
    static let otpTTLRange: ClosedRange<TimeInterval> = 5...600

    static func isOTP(kind: String, ttlSeconds: Double?, ephemeral: Bool = false) -> Bool {
        kind.lowercased() == "otp" || ttlSeconds != nil || ephemeral
    }

    static func route(_ f: IncomingClipFields, localDeviceID: String, localDeviceName: String,
                      blockedDeviceIDs: Set<String> = []) -> IncomingDecision {
        // Our own echo.
        if let id = f.deviceID, !id.isEmpty {
            if id == localDeviceID { return .ignoreSelf }
        } else if f.device == localDeviceName {
            return .ignoreSelf
        }
        // Sent to one device only, and not this one. The id wins over the name.
        if let tid = f.targetDeviceID?.trimmingCharacters(in: .whitespaces), !tid.isEmpty {
            if tid != localDeviceID { return .ignoreNotForMe }
        } else if let tname = f.targetDevice?.trimmingCharacters(in: .whitespaces), !tname.isEmpty,
                  tname != localDeviceName {
            return .ignoreNotForMe
        }
        let sender = (f.deviceID?.isEmpty == false ? f.deviceID! : f.device)
        if blockedDeviceIDs.contains(sender) { return .ignoreBlocked }

        if isOTP(kind: f.kind, ttlSeconds: f.ttlSeconds, ephemeral: f.ephemeral) {
            // Ephemeral clips never reach the drawer, whatever they carry.
            let raw = (f.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let code = OTPParser.extractCode(from: raw) ?? (raw.count <= 12 && !raw.isEmpty ? raw : nil)
            guard let code else { return .ignoreEmpty }
            let ttl = min(max(f.ttlSeconds ?? defaultOTPTTL, otpTTLRange.lowerBound), otpTTLRange.upperBound)
            return .otp(code: code, ttl: ttl)
        }
        if f.kind == "image" { return .image }
        guard let text = f.text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .ignoreEmpty }
        return .text(text)
    }
}

// MARK: - Ephemeral clipboard for one-time codes

protocol EphemeralPasteboard: AnyObject {
    var changeCount: Int { get }
    /// Writes the string marked concealed/transient so clipboard managers
    /// (Clipline included) skip it. Returns the new change count.
    func writeConcealed(_ string: String) -> Int
    func clearContents()
}

/// Puts a code on the clipboard and takes it off again after its TTL,
/// unless something else has been copied since.
final class EphemeralOTPClipboard {
    typealias Scheduler = (_ delay: TimeInterval, _ work: @escaping () -> Void) -> Void

    private let pasteboard: EphemeralPasteboard
    private let schedule: Scheduler
    private(set) var pendingChangeCount: Int?
    private(set) var clearedCount = 0
    private var generation = 0

    init(pasteboard: EphemeralPasteboard, schedule: @escaping Scheduler = { delay, work in
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }) {
        self.pasteboard = pasteboard
        self.schedule = schedule
    }

    @discardableResult
    func deliver(code: String, ttl: TimeInterval) -> Int {
        let count = pasteboard.writeConcealed(code)
        pendingChangeCount = count
        generation += 1
        let gen = generation
        schedule(ttl) { [weak self] in self?.expire(generation: gen) }
        return count
    }

    private func expire(generation gen: Int) {
        guard gen == generation, let expected = pendingChangeCount else { return }
        pendingChangeCount = nil
        // Only wipe it if the code is still what is on the clipboard.
        if pasteboard.changeCount == expected {
            pasteboard.clearContents()
            clearedCount += 1
        }
    }
}

// MARK: - When the drawer closes

/// The drawer's dismissal rules, free of timers so they can be tested:
/// - clicking a card copies it and closes 800 ms later; another click restarts that;
/// - leaving the drawer by more than a 48 pt buffer closes it after 700 ms; coming back cancels;
/// - while a card is being dragged out, or the drawer is pinned, nothing closes it;
/// - Esc, or a click anywhere outside, closes at once.
/// The top tray uses the crisper `.topTray` timings (0.35 s / 28 pt / 0.22 s).
struct DrawerDismissPolicy {
    var copyDelay: TimeInterval = 0.8
    var exitBuffer: CGFloat = 48
    var exitDelay: TimeInterval = 0.7

    var pinned = false {
        didSet { if pinned { copyDeadline = nil; exitDeadline = nil } }
    }
    var draggingOut = false {
        didSet { if draggingOut { exitDeadline = nil } }
    }
    /// A prompt, HD lightbox, or right-click menu is up: leaving and copy timers rest, an
    /// outside click still closes at once.
    var holding = false {
        didSet { if holding { copyDeadline = nil; exitDeadline = nil } }
    }
    /// Active multi-selection: keep the tray open even when the pointer drifts
    /// outside (e.g. while lining up a drag or reaching the bottom action bar).
    /// Explicit outside clicks, Esc, or completed batch delivery still dismiss.
    var multiSelectActive = false {
        didSet { if multiSelectActive { copyDeadline = nil; exitDeadline = nil } }
    }

    /// Settings → 触发区域 实时联调预览 holds the tray open: no outside
    /// click, pointer leave or copy timer folds it away. Turning it off
    /// restores the normal rules from a clean slate.
    var settingsPreview = false {
        didSet {
            guard settingsPreview != oldValue else { return }
            copyDeadline = nil
            exitDeadline = nil
            dismissNow = false
        }
    }

    private(set) var copyDeadline: TimeInterval?
    private(set) var exitDeadline: TimeInterval?
    /// Set by a click outside the drawer: it closes on the very next check.
    private(set) var dismissNow = false

    /// The top floating film tray (DESIGN_SPEC §2.3): copy closes after
    /// 0.35 s, leaving by more than 28 pt closes after 0.22 s.
    static let topTray = DrawerDismissPolicy(copyDelay: 0.35, exitBuffer: 28, exitDelay: 0.22)
    /// The side edge drawer keeps its roomier timings.
    static let sideDrawer = DrawerDismissPolicy()

    /// 顶部暗盒 and 贴边悬停 share the crisp timings (0 ms outside click,
    /// leave >28 pt → 0.22 s, copy → 0.35 s); the zipper drawer stays roomy.
    static func forDrawer(top: Bool, sideHover: Bool) -> DrawerDismissPolicy {
        top || sideHover ? .topTray : .sideDrawer
    }

    /// `keepOpen` (⇧ held) lets several cards be copied in a row.
    mutating func cardCopied(at t: TimeInterval, keepOpen: Bool = false) {
        guard !pinned, !keepOpen, !holding, !multiSelectActive, !settingsPreview else { return }
        copyDeadline = t + copyDelay
    }

    /// Cancels a pending post-copy auto-dismiss (e.g. when the user presses ⇧ / ⌘
    /// or enters multi-select immediately after clicking a card).
    mutating func cancelCopyDismiss() {
        copyDeadline = nil
    }

    /// A mouse button went down outside the drawer and everything that
    /// belongs to it: 0 ms, unless pinned or a card is being dragged out.
    /// `draggingCard` is a card actually on its way out (a held button
    /// alone does not count, since this click is that button).
    mutating func outsideClick(draggingCard: Bool = false) {
        guard !pinned, !draggingCard, !settingsPreview else { return }
        dismissNow = true
    }

    /// Feed the pointer position. `safeAreas` are the drawer and anything
    /// that belongs to it (the hover preview).
    mutating func pointer(_ p: CGPoint, safeAreas: [CGRect], at t: TimeInterval) {
        let inside = safeAreas.contains { $0.insetBy(dx: -exitBuffer, dy: -exitBuffer).contains(p) }
        if inside || multiSelectActive {
            exitDeadline = nil
        } else if exitDeadline == nil, !pinned, !draggingOut, !holding, !settingsPreview {
            exitDeadline = t + exitDelay
        }
    }

    func shouldDismiss(at t: TimeInterval) -> Bool {
        guard !pinned, !settingsPreview else { return false }
        if dismissNow { return true }
        guard !draggingOut, !holding, !multiSelectActive else { return false }
        if let c = copyDeadline, t >= c { return true }
        if let e = exitDeadline, t >= e { return true }
        return false
    }

    mutating func reset() {
        copyDeadline = nil
        exitDeadline = nil
        dismissNow = false
        draggingOut = false
        multiSelectActive = false
    }
}

/// Pure timing calculator for the 3-tier preview architecture:
/// Tier 1 = lightweight card thumbnail, Tier 2 = calm T3-style hover preview card,
/// Tier 3 = on-demand full HD lightbox (Space / expand button).
struct HoverPreviewTiming {
    /// Quiet period after the last scroll event before hover previews wake up again.
    static let scrollCooldown: TimeInterval = 0.16
    /// Calm initial delay so quick pointer sweeps never pop previews.
    static let normalInitialDelay: TimeInterval = 0.28
    /// Smooth glide delay when moving between adjacent cards while already visible.
    static let normalSwitchDelay: TimeInterval = 0.06
    /// Extra delay during multi-select so preview popovers stay out of the way while picking cards.
    static let multiSelectInitialDelay: TimeInterval = 0.68
    static let multiSelectSwitchDelay: TimeInterval = 0.22

    /// Returns `nil` when hover preview should be suppressed right now (e.g. mid-scroll).
    static func revealDelay(
        isPreviewVisible: Bool,
        isMultiSelecting: Bool,
        isScrollingOrCoolingDown: Bool
    ) -> TimeInterval? {
        guard !isScrollingOrCoolingDown else { return nil }
        if isMultiSelecting {
            return isPreviewVisible ? multiSelectSwitchDelay : multiSelectInitialDelay
        }
        return isPreviewVisible ? normalSwitchDelay : normalInitialDelay
    }
}

/// Short-term retention rule so accidentally closing and immediately reopening
/// the tray does not wipe an active multi-selection.
struct MultiSelectRetentionPolicy {
    static let graceWindow: TimeInterval = 15.0

    static func shouldPreserveSelection(
        closedAt: TimeInterval?,
        reopenedAt: TimeInterval,
        sameShelf: Bool
    ) -> Bool {
        guard sameShelf, let closedAt else { return false }
        let elapsed = reopenedAt - closedAt
        return elapsed >= 0 && elapsed <= graceWindow
    }
}
