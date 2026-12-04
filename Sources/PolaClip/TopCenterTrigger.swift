import CoreGraphics
import Foundation

// MARK: - Placement

/// Where the drawer lives. `top` (DESIGN_SPEC §2.1) is the default: a
/// top-centre dwell zone on whichever screen the pointer is on, which never
/// collides with a left Chrome vertical tab strip or the seam between two
/// displays. `side` keeps the 5-state edge zipper (§2.4).
enum TriggerPlacement: String, CaseIterable, Codable {
    case top, side

    static let `default`: TriggerPlacement = .top
}

/// The single four-way choice the Settings picker and the mini monitor show.
enum PlacementChoice: String, CaseIterable, Identifiable {
    case top, left, right, both

    var id: String { rawValue }

    var title: String {
        switch self {
        case .top: return L10n.tr("顶部正中（推荐）")
        case .left: return L10n.tr("左侧")
        case .right: return L10n.tr("右侧")
        case .both: return L10n.tr("双侧")
        }
    }

    init(placement: TriggerPlacement, side: EdgeSideSetting) {
        switch placement {
        case .top: self = .top
        case .side:
            switch side {
            case .left: self = .left
            case .right: self = .right
            case .both: self = .both
            }
        }
    }

    var placement: TriggerPlacement { self == .top ? .top : .side }

    /// The side setting this choice implies; nil keeps the current one.
    var side: EdgeSideSetting? {
        switch self {
        case .top: return nil
        case .left: return .left
        case .right: return .right
        case .both: return .both
        }
    }
}

// MARK: - Hover dwell (shared by top-centre and side-edge hover)

/// The one persisted 「停留时长」 that both the top-centre zone and the
/// side-edge hover mode wait for, plus the instant light trail drawn while
/// the pointer rests: it lights at 8% the very first tick the pointer is in
/// the zone (no hidden debounce) and fills to 100% over the dwell.
enum HoverDwell {
    static let range: ClosedRange<Double> = 0.05...0.60
    static let defaultDelay: TimeInterval = 0.16
    static let step: Double = 0.01
    static var presets: [(title: String, delay: TimeInterval)] { [(L10n.tr("极速"), 0.08), (L10n.tr("跟手"), 0.16), (L10n.tr("稳妥"), 0.35)] }
    /// The light trail's level on the first tick inside the zone.
    static let trailStart: Double = 0.08
    /// The tracker runs at 60 fps while the pointer may be dwelling.
    static let trackerInterval: TimeInterval = 1.0 / 60.0

    static func clamp(_ d: Double) -> Double {
        guard d.isFinite else { return defaultDelay }
        return min(max(d, range.lowerBound), range.upperBound)
    }

    /// 0.08 → 1.0 over `dwell`.
    static func trail(elapsed: TimeInterval, dwell: TimeInterval) -> Double {
        let k = min(1, max(0, elapsed / max(dwell, 0.001)))
        return trailStart + (1 - trailStart) * k
    }

    /// `0.16s`
    static func label(_ d: Double) -> String { String(format: "%.2fs", d) }
}

// MARK: - Configuration

struct TopTriggerConfig: Equatable {
    /// Centre of the zone, as a fraction of the screen width from the left.
    var center: Double = 0.50
    /// Zone width, as a fraction of the screen width.
    var width: Double = 0.32
    /// How long the pointer must rest, slowly, inside the zone.
    var dwell: TimeInterval = HoverDwell.defaultDelay
    /// 「顶边轻划」: a gentle horizontal glide along the top edge also opens.
    var glide = false
    /// Hit depth below the very top of the screen, in points.
    var hitHeight: CGFloat = 6

    static let `default` = TopTriggerConfig()

    static let centerRange: ClosedRange<Double> = 0.25...0.75
    static let widthRange: ClosedRange<Double> = 0.15...0.60
    static var dwellRange: ClosedRange<Double> { HoverDwell.range }
    static var dwellPresets: [TimeInterval] { HoverDwell.presets.map(\.delay) }

    /// Left and right of the zone as fractions of the screen width, kept on screen.
    var span: (left: Double, right: Double) {
        let half = width / 2
        let c = min(max(center, half), 1 - half)
        return (c - half, c + half)
    }
}

/// The top-centre zone of one screen. AppKit global coordinates (origin
/// bottom-left, y grows upwards).
struct TopZone: Equatable {
    let screenIndex: Int
    let screenFrame: CGRect
    let minX: CGFloat
    let maxX: CGFloat
    let hitHeight: CGFloat
    /// Height of the menu bar strip at the top of this screen.
    let menuBarHeight: CGFloat

    var midX: CGFloat { (minX + maxX) / 2 }

    /// The pointer clamps to the top pixel row, so the area reaches one
    /// point past the top edge.
    var hitRect: CGRect {
        CGRect(x: minX, y: screenFrame.maxY - hitHeight, width: maxX - minX, height: hitHeight + 1)
    }

    /// The thin visible bar the Settings preview lights up.
    var visualRect: CGRect {
        CGRect(x: minX, y: screenFrame.maxY - 4, width: maxX - minX, height: 4)
    }

    /// y below which the pointer has left the menu bar.
    var menuBarBottom: CGFloat { screenFrame.maxY - menuBarHeight }

    func contains(_ p: CGPoint) -> Bool {
        let r = hitRect
        return p.x >= r.minX && p.x <= r.maxX && p.y >= r.minY && p.y <= r.maxY
    }

    func inMenuBar(_ p: CGPoint) -> Bool {
        p.x >= screenFrame.minX && p.x <= screenFrame.maxX && p.y >= menuBarBottom && p.y <= screenFrame.maxY + 1
    }
}

enum TopGeometry {
    static let fallbackMenuBarHeight: CGFloat = 24

    /// One zone per screen: the trigger follows the pointer's screen.
    /// `menuBarHeights` may be shorter than `screens`; missing ones use 24 pt.
    static func zones(screens: [CGRect], menuBarHeights: [CGFloat] = [], config: TopTriggerConfig) -> [TopZone] {
        screens.enumerated().map { i, frame in
            let span = config.span
            let mb = i < menuBarHeights.count && menuBarHeights[i] > 0 ? menuBarHeights[i] : fallbackMenuBarHeight
            return TopZone(screenIndex: i, screenFrame: frame,
                           minX: frame.minX + frame.width * CGFloat(span.left),
                           maxX: frame.minX + frame.width * CGFloat(span.right),
                           hitHeight: config.hitHeight, menuBarHeight: mb)
        }
    }

    /// The floating film tray under the menu bar / notch (形态 1): centred
    /// on the zone, `widthRatio` of the visible width (at least 520 pt, 16 pt
    /// clear of each side), tall enough for one row of `cardSize` prints.
    static func trayFrame(visibleFrame vis: CGRect, screenFrame sf: CGRect, anchorX: CGFloat,
                          widthRatio: Double = TrayLayout.defaultWidthRatio,
                          cardSize: CardSizePreset = .default) -> CGRect {
        let width = TrayLayout.width(visibleWidth: vis.width, ratio: widthRatio)
        let height = TrayLayout.height(card: cardSize)
        var x = anchorX - width / 2
        x = min(max(x, vis.minX + TrayLayout.sideMargin), vis.maxX - TrayLayout.sideMargin - width)
        let top = vis.maxY - 6
        return CGRect(x: x.rounded(), y: (top - height).rounded(), width: width, height: height)
    }
}

// MARK: - Tray size (暗盒尺寸)

/// The print size in the top tray: 小 / 中 / 大, all close to the 1:1.2
/// instant-film chassis.
enum CardSizePreset: String, CaseIterable, Identifiable, Equatable {
    case compact, standard, large

    static let `default` = CardSizePreset.standard
    var id: String { rawValue }

    var title: String {
        switch self {
        case .compact: return L10n.tr("小")
        case .standard: return L10n.tr("中")
        case .large: return L10n.tr("大")
        }
    }

    var size: CGSize {
        switch self {
        case .compact: return CGSize(width: 138, height: 166)
        case .standard: return CGSize(width: 164, height: 198)
        case .large: return CGSize(width: 192, height: 232)
        }
    }
}

/// Pure layout numbers for the top tray, shared by the panel, its SwiftUI
/// content and the settings preview.
enum TrayLayout {
    static let defaultWidthRatio: Double = 0.72
    static let widthRatioRange: ClosedRange<Double> = 0.45...0.94
    /// 紧凑 / 标准 / 宽屏 quick presets.
    static var widthPresets: [(title: String, ratio: Double)] { [(L10n.tr("紧凑"), 0.55), (L10n.tr("标准"), 0.72), (L10n.tr("宽屏"), 0.88)] }
    static let minWidth: CGFloat = 520
    static let sideMargin: CGFloat = 16
    static let topBarHeight: CGFloat = 44
    /// Air above and below the card row (16 + 18).
    static let stripTopPadding: CGFloat = 16
    static let stripBottomPadding: CGFloat = 18
    static var verticalPadding: CGFloat { stripTopPadding + stripBottomPadding }
    /// The tray's continuous outer corner radius at rest.
    static let cornerRadius: CGFloat = 22

    static func clampRatio(_ r: Double) -> Double {
        min(max(r, widthRatioRange.lowerBound), widthRatioRange.upperBound)
    }

    /// `ratio` of the visible width, at least 520 pt, never wider than the
    /// visible width minus the 16 pt side margins.
    static func width(visibleWidth: CGFloat, ratio: Double) -> CGFloat {
        let wanted = max(minWidth, visibleWidth * CGFloat(clampRatio(ratio)))
        return min(wanted, max(200, visibleWidth - 2 * sideMargin)).rounded()
    }

    /// 44 (top bar) + card + 34 (padding): 244 / 276 / 310 pt.
    static func height(card: CardSizePreset) -> CGFloat {
        topBarHeight + card.size.height + verticalPadding
    }
}

// MARK: - The dwell machine

/// Recognises "rest the pointer in the top-centre zone":
///
///     idle ──enter zone, speed <180pt/s──▶ dwelling ──≥dwell (0.16s)──▶ triggered
///       ▲                                     │
///       └──── fast pass-through / leave / button / menu bar click ◀┘
///
/// After any click in a menu bar the zone is suppressed until the pointer
/// has left the menu bar, so opening a menu never opens the tray. Free of
/// AppKit so it can be tested.
final class TopCenterTrigger {
    enum State: Equatable {
        case idle, dwelling, triggered, suppressed
    }

    enum Event: Equatable {
        case dwellBegan(zone: Int)
        case progress(Double)
        case triggered(zone: Int, anchorX: CGFloat)
        case suppressed
        case reset
    }

    struct Thresholds: Equatable {
        var maxSpeed: CGFloat = 180
        var velocityWindow: TimeInterval = 0.05
        /// 顶边轻划: horizontal travel along the top that opens in glide mode.
        var glideDistance: CGFloat = 56
        var glideMaxSpeed: CGFloat = 600
        /// An external drag opens the tray within this distance below the zone.
        var dragReach: CGFloat = 28
    }

    var zones: [TopZone] {
        didSet { if zones != oldValue { hardReset() } }
    }
    var dwell: TimeInterval
    var glide: Bool
    var thresholds: Thresholds

    private(set) var state: State = .idle
    private(set) var activeZone: Int?
    /// 0…1 of the dwell, for the zone's fill.
    private(set) var progress: Double = 0

    private var enterTime: TimeInterval?
    /// Set by a menu bar click; cleared once the pointer leaves every menu bar.
    private var menuBarSuppressed = false
    /// After the tray closes with the pointer still in the zone, it must
    /// leave once before the zone can fire again.
    private var needsExit = false
    private var glideTravel: CGFloat = 0
    private var lastPoint: CGPoint?
    private var lastTime: TimeInterval = 0
    private var samples: [(p: CGPoint, t: TimeInterval)] = []

    init(zones: [TopZone] = [], dwell: TimeInterval = HoverDwell.defaultDelay, glide: Bool = false, thresholds: Thresholds = Thresholds()) {
        self.zones = zones
        self.dwell = dwell
        self.glide = glide
        self.thresholds = thresholds
    }

    var isSuppressed: Bool { menuBarSuppressed }

    /// Forgets the gesture, e.g. after the tray closed. A pending menu bar
    /// suppression survives it.
    func reset() {
        hardReset()
        if let p = lastPoint, zones.contains(where: { $0.contains(p) }) { needsExit = true }
        if menuBarSuppressed { state = .suppressed }
    }

    private func hardReset() {
        state = .idle
        activeZone = nil
        enterTime = nil
        glideTravel = 0
        progress = 0
    }

    /// A mouse button went down at `point`. Any click cancels a dwell; a
    /// click in a menu bar silences the zone until the pointer leaves it.
    @discardableResult
    func mouseDown(at point: CGPoint, time: TimeInterval) -> [Event] {
        let inMenuBar = zones.contains { $0.inMenuBar(point) }
        if inMenuBar { menuBarSuppressed = true }
        guard state != .triggered else { return [] }
        let wasActive = state == .dwelling
        hardReset()
        if inMenuBar {
            state = .suppressed
            return [.suppressed]
        }
        return wasActive ? [.reset] : []
    }

    /// Feeds one pointer sample.
    @discardableResult
    func handle(point: CGPoint, time: TimeInterval, buttonsDown: Bool) -> [Event] {
        let previous = lastPoint
        lastPoint = point
        lastTime = time
        samples.append((point, time))
        let cutoff = time - max(thresholds.velocityWindow * 2, 0.1)
        if let firstKeep = samples.firstIndex(where: { $0.t >= cutoff }), firstKeep > 0 {
            samples.removeFirst(firstKeep)
        }

        if state == .triggered { return [] }
        if menuBarSuppressed {
            // Stays silent until the pointer has left every menu bar.
            if zones.contains(where: { $0.inMenuBar(point) }) { return [] }
            menuBarSuppressed = false
            needsExit = false
            if state == .suppressed {
                state = .idle
                return [.reset]
            }
        }
        if state == .suppressed { state = .idle }
        if needsExit {
            if zones.contains(where: { $0.contains(point) }) { return [] }
            needsExit = false
        }

        guard !buttonsDown, let zone = zones.firstIndex(where: { $0.contains(point) }) else {
            return leave()
        }
        let speed = self.speed(now: time)
        var events: [Event] = []
        if state == .idle || activeZone != zone {
            state = .dwelling
            activeZone = zone
            enterTime = time
            glideTravel = 0
            progress = 0
            events.append(.dwellBegan(zone: zone))
        }
        // Glide mode: a gentle sweep along the top edge also counts.
        if glide, let prev = previous, zones[zone].contains(prev), speed < thresholds.glideMaxSpeed {
            glideTravel += abs(point.x - prev.x)
            if glideTravel >= thresholds.glideDistance {
                return events + fire(zone: zone, x: point.x)
            }
        } else if speed >= thresholds.glideMaxSpeed {
            glideTravel = 0
        }
        // Rushing through restarts the dwell.
        if speed >= thresholds.maxSpeed {
            enterTime = time
            progress = 0
            return events + [.progress(0)]
        }
        return events + checkDwell(zone: zone, x: point.x, time: time)
    }

    /// Lets a still pointer finish its dwell (no events arrive then).
    @discardableResult
    func tick(time: TimeInterval) -> [Event] {
        guard state == .dwelling, let p = lastPoint, let zone = activeZone, time > lastTime else { return [] }
        guard speed(now: time) < thresholds.maxSpeed else { return [] }
        return checkDwell(zone: zone, x: p.x, time: time)
    }

    private func checkDwell(zone: Int, x: CGFloat, time: TimeInterval) -> [Event] {
        guard let enter = enterTime else { return [] }
        let elapsed = time - enter
        progress = HoverDwell.trail(elapsed: elapsed, dwell: dwell)
        if elapsed >= dwell - 0.0001 { return fire(zone: zone, x: x) }
        return [.progress(progress)]
    }

    private func fire(zone: Int, x: CGFloat) -> [Event] {
        state = .triggered
        progress = 1
        let z = zones[zone]
        return [.triggered(zone: zone, anchorX: min(max(x, z.minX), z.maxX))]
    }

    private func leave() -> [Event] {
        guard state == .dwelling else { return [] }
        hardReset()
        return [.reset]
    }

    /// While a file or image is dragged in from another app, reaching the
    /// zone (or just below it) opens the tray at once to catch the drop.
    func externalDragTarget(point: CGPoint) -> (zone: Int, x: CGFloat)? {
        for (i, z) in zones.enumerated() {
            let r = z.hitRect
            guard point.x >= r.minX, point.x <= r.maxX,
                  point.y >= r.minY - thresholds.dragReach, point.y <= r.maxY else { continue }
            return (i, point.x)
        }
        return nil
    }

    private func speed(now: TimeInterval) -> CGFloat {
        guard let last = samples.last, now - last.t <= thresholds.velocityWindow else { return 0 }
        let from = now - thresholds.velocityWindow
        guard let first = samples.first(where: { $0.t >= from - 0.0001 }) ?? samples.first,
              last.t - first.t > 0.004 else { return 0 }
        return hypot(last.p.x - first.p.x, last.p.y - first.p.y) / CGFloat(last.t - first.t)
    }
}
