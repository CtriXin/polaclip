import CoreGraphics
import Foundation

// MARK: - Configuration

enum EdgeSide: String, CaseIterable, Codable {
    case left, right
}

/// Which screen edges carry a handle.
enum EdgeSideSetting: String, CaseIterable, Codable {
    case left, right, both

    var sides: [EdgeSide] {
        switch self {
        case .left: return [.left]
        case .right: return [.right]
        case .both: return [.left, .right]
        }
    }

    var title: String {
        switch self {
        case .left: return L10n.tr("左侧")
        case .right: return L10n.tr("右侧")
        case .both: return L10n.tr("双侧")
        }
    }
}

/// The four WYSIWYG slider values plus the side choice.
struct EdgeHandleConfig: Equatable {
    var side: EdgeSideSetting = .left
    /// Centre of the handle, as a fraction of the screen height measured from the top.
    var verticalCenter: Double = 0.5
    /// Handle length, as a fraction of the screen height.
    var handleLength: Double = 0.5
    /// Effective hit width in points (the visible bar is thinner).
    var hitWidth: Double = 16
    /// Downward pull needed to open the drawer, in points.
    var pullDistance: Double = 56
    /// Edges shared with another display are skipped so the pointer can
    /// travel across displays without triggering anything.
    var excludeInnerEdges = true

    static let `default` = EdgeHandleConfig()

    static let verticalCenterRange: ClosedRange<Double> = 0.15...0.85
    static let handleLengthRange: ClosedRange<Double> = 0.15...0.9
    static let hitWidthRange: ClosedRange<Double> = 8...40
    static let pullDistanceRange: ClosedRange<Double> = 32...160

    /// Visible bar: 6 pt at the default 16 pt hit width, scaled with it.
    var visualWidth: Double { max(3, min(hitWidth, (hitWidth * 6 / 16).rounded())) }

    /// Top and bottom of the handle as fractions from the top of the screen.
    var span: (top: Double, bottom: Double) {
        let half = handleLength / 2
        return (max(0, verticalCenter - half), min(1, verticalCenter + half))
    }
}

/// One live handle: a stretch of one screen edge. Coordinates are AppKit
/// global coordinates (origin bottom-left, y grows upwards).
struct EdgeZone: Equatable {
    let screenIndex: Int
    let screenFrame: CGRect
    let side: EdgeSide
    let minY: CGFloat
    let maxY: CGFloat
    let hitWidth: CGFloat
    let visualWidth: CGFloat

    /// x of the screen edge itself.
    var edgeX: CGFloat { side == .left ? screenFrame.minX : screenFrame.maxX }

    /// The pointer can sit on the outermost pixel column, so the hit area
    /// reaches one point past the edge.
    var hitRect: CGRect {
        switch side {
        case .left: return CGRect(x: screenFrame.minX - 1, y: minY, width: hitWidth + 1, height: maxY - minY)
        case .right: return CGRect(x: screenFrame.maxX - hitWidth, y: minY, width: hitWidth + 1, height: maxY - minY)
        }
    }

    var visualRect: CGRect {
        switch side {
        case .left: return CGRect(x: screenFrame.minX, y: minY, width: visualWidth, height: maxY - minY)
        case .right: return CGRect(x: screenFrame.maxX - visualWidth, y: minY, width: visualWidth, height: maxY - minY)
        }
    }

    func contains(_ p: CGPoint) -> Bool {
        let r = hitRect
        return p.x >= r.minX && p.x <= r.maxX && p.y >= r.minY && p.y <= r.maxY
    }

    /// How far the point is from the edge, into the screen.
    func inward(_ p: CGPoint) -> CGFloat {
        side == .left ? p.x - screenFrame.minX : screenFrame.maxX - p.x
    }
}

enum EdgeGeometry {
    /// The handles for a set of screens. Inner edges, the ones touching
    /// another display, are left out when `config.excludeInnerEdges` is on.
    static func zones(screens: [CGRect], config: EdgeHandleConfig) -> [EdgeZone] {
        var out: [EdgeZone] = []
        for (i, frame) in screens.enumerated() {
            let others = screens.enumerated().filter { $0.offset != i }.map(\.element)
            for side in config.side.sides {
                if config.excludeInnerEdges && isInnerEdge(screen: frame, side: side, others: others) { continue }
                let span = config.span
                let top = frame.maxY - frame.height * CGFloat(span.top)
                let bottom = frame.maxY - frame.height * CGFloat(span.bottom)
                guard top - bottom >= 8 else { continue }
                out.append(EdgeZone(screenIndex: i, screenFrame: frame, side: side,
                                    minY: bottom, maxY: top,
                                    hitWidth: CGFloat(config.hitWidth),
                                    visualWidth: CGFloat(config.visualWidth)))
            }
        }
        return out
    }

    /// True when another display sits right against this edge with any
    /// vertical overlap, so the pointer would cross it on its way over.
    static func isInnerEdge(screen: CGRect, side: EdgeSide, others: [CGRect]) -> Bool {
        for o in others {
            let overlap = min(o.maxY, screen.maxY) - max(o.minY, screen.minY)
            guard overlap > 0 else { continue }
            switch side {
            case .left: if abs(o.maxX - screen.minX) <= 1 { return true }
            case .right: if abs(o.minX - screen.maxX) <= 1 { return true }
            }
        }
        return false
    }
}

// MARK: - The 5-state zipper machine

/// Recognises the "pull the zipper down along the edge" gesture. Strictly
/// one way, top to bottom:
///
///     idle ──dwell ≥120ms, slow──▶ armed ──down >12──▶ pulling ──≥pullDistance & ≥180ms──▶ triggered
///                                    │                    │
///                                    └──────▶ cancelled ◀─┘  (up >20, sideways >24, fling >900px/s, mouse button)
///
/// It is fed pointer samples and is free of AppKit so it can be tested.
final class EdgeZipperTrigger {
    enum State: Equatable {
        case idle, armed, pulling, triggered, cancelled
    }

    enum CancelReason: String, Equatable {
        case reversed, horizontalExit, fling, mouseDown
    }

    enum Event: Equatable {
        case armed(zone: Int)
        case pullingBegan(zone: Int)
        case progress(Double)
        case triggered(zone: Int, anchorY: CGFloat)
        case cancelled(CancelReason)
        case reset
    }

    struct Thresholds: Equatable {
        var dwell: TimeInterval = 0.12
        var armMaxHorizontalSpeed: CGFloat = 80
        var pullStart: CGFloat = 12
        var minDuration: TimeInterval = 0.18
        var reverseCancel: CGFloat = 20
        var horizontalExit: CGFloat = 24
        var flingSpeed: CGFloat = 900
        /// Velocities are measured over this much recent movement, which
        /// smooths out the jitter of single pointer events.
        var velocityWindow: TimeInterval = 0.05
        /// An external drag peeks the drawer within this distance of a handle.
        var dragPeekReach: CGFloat = 24
    }

    var zones: [EdgeZone] {
        didSet { if zones != oldValue { hardReset() } }
    }
    var pullDistance: CGFloat
    var thresholds: Thresholds

    private(set) var state: State = .idle
    private(set) var activeZone: Int?
    /// 0…1 of the pull distance, as the pointer travelled.
    private(set) var rawProgress: Double = 0
    /// 0…1 as the rail shows it: damped in the last 30%.
    private(set) var progress: Double = 0
    /// Where the gesture was armed (AppKit coordinates).
    private(set) var armPoint: CGPoint?
    private(set) var lastCancelReason: CancelReason?

    private var candidateZone: Int?
    private var enterTime: TimeInterval?
    private var armTime: TimeInterval = 0
    private var maxDown: CGFloat = 0
    private var lastPoint: CGPoint?
    private var lastTime: TimeInterval = 0
    private var samples: [(p: CGPoint, t: TimeInterval)] = []

    init(zones: [EdgeZone] = [], pullDistance: CGFloat = 56, thresholds: Thresholds = Thresholds()) {
        self.zones = zones
        self.pullDistance = pullDistance
        self.thresholds = thresholds
    }

    /// The rail fill for a raw pull fraction: the first 70% of the rail
    /// follows the first 60% of the travel; the last 30% needs the
    /// remaining 40%, so it resists more just before it opens.
    static func dampedProgress(_ raw: Double) -> Double {
        let r = min(1, max(0, raw))
        if r <= 0.6 { return r / 0.6 * 0.7 }
        return 0.7 + (r - 0.6) / 0.4 * 0.3
    }

    /// Forgets everything, e.g. after the drawer closed.
    func reset() {
        hardReset()
    }

    private func hardReset() {
        state = .idle
        activeZone = nil
        candidateZone = nil
        enterTime = nil
        armPoint = nil
        rawProgress = 0
        progress = 0
        maxDown = 0
    }

    /// Feeds one pointer sample. `buttonsDown` is true while any mouse
    /// button is held (drags, window resizes): the gesture never starts or
    /// continues then.
    @discardableResult
    func handle(point: CGPoint, time: TimeInterval, buttonsDown: Bool) -> [Event] {
        lastPoint = point
        lastTime = time
        samples.append((point, time))
        let cutoff = time - max(thresholds.velocityWindow * 2, 0.1)
        if let firstKeep = samples.firstIndex(where: { $0.t >= cutoff }), firstKeep > 0 {
            samples.removeFirst(firstKeep)
        }

        switch state {
        case .idle:
            return handleIdle(point: point, time: time, buttonsDown: buttonsDown)
        case .armed, .pulling:
            return handleActive(point: point, time: time, buttonsDown: buttonsDown)
        case .triggered:
            return []
        case .cancelled:
            // Reset straight away; the next arm needs a fresh dwell.
            hardReset()
            var events: [Event] = [.reset]
            events += handleIdle(point: point, time: time, buttonsDown: buttonsDown)
            return events
        }
    }

    /// Re-checks the time conditions without movement: a pull that reached
    /// the distance before 180 ms opens once the time is up, even if the
    /// pointer then holds still. Also lets a still pointer finish its dwell.
    @discardableResult
    func tick(time: TimeInterval) -> [Event] {
        guard let p = lastPoint, time > lastTime else { return [] }
        switch state {
        case .idle:
            guard let enter = enterTime, candidateZone != nil,
                  time - enter >= thresholds.dwell,
                  horizontalSpeed(now: time) < thresholds.armMaxHorizontalSpeed else { return [] }
            return arm(at: p, time: time)
        case .pulling:
            return checkTrigger(down: (armPoint?.y ?? p.y) - p.y, time: time)
        default:
            return []
        }
    }

    private func handleIdle(point: CGPoint, time: TimeInterval, buttonsDown: Bool) -> [Event] {
        guard !buttonsDown, let zone = zones.firstIndex(where: { $0.contains(point) }) else {
            enterTime = nil
            candidateZone = nil
            return []
        }
        if candidateZone != zone || enterTime == nil {
            candidateZone = zone
            enterTime = time
        }
        // Rushing across the edge restarts the dwell.
        if horizontalSpeed(now: time) >= thresholds.armMaxHorizontalSpeed {
            enterTime = time
            return []
        }
        if let enter = enterTime, time - enter >= thresholds.dwell {
            return arm(at: point, time: time)
        }
        return []
    }

    private func arm(at point: CGPoint, time: TimeInterval) -> [Event] {
        guard let zone = candidateZone else { return [] }
        state = .armed
        activeZone = zone
        armPoint = point
        armTime = time
        maxDown = 0
        rawProgress = 0
        progress = 0
        return [.armed(zone: zone)]
    }

    private func handleActive(point: CGPoint, time: TimeInterval, buttonsDown: Bool) -> [Event] {
        guard let arm = armPoint, let zone = activeZone else { return [] }
        if buttonsDown { return cancel(.mouseDown) }
        if abs(point.x - arm.x) > thresholds.horizontalExit { return cancel(.horizontalExit) }
        let down = arm.y - point.y   // AppKit y grows upwards
        maxDown = max(maxDown, down)
        if maxDown - down > thresholds.reverseCancel { return cancel(.reversed) }
        if speed(now: time) > thresholds.flingSpeed { return cancel(.fling) }

        var events: [Event] = []
        if state == .armed {
            guard down > thresholds.pullStart else { return [] }
            state = .pulling
            events.append(.pullingBegan(zone: zone))
        }
        rawProgress = min(1, max(0, Double(down / max(pullDistance, 1))))
        progress = Self.dampedProgress(rawProgress)
        events.append(.progress(progress))
        events += checkTrigger(down: down, time: time)
        return events
    }

    private func checkTrigger(down: CGFloat, time: TimeInterval) -> [Event] {
        guard state == .pulling, let zone = activeZone, let arm = armPoint,
              down >= pullDistance, time - armTime >= thresholds.minDuration else { return [] }
        state = .triggered
        rawProgress = 1
        progress = 1
        return [.triggered(zone: zone, anchorY: arm.y)]
    }

    private func cancel(_ reason: CancelReason) -> [Event] {
        state = .cancelled
        lastCancelReason = reason
        rawProgress = 0
        progress = 0
        return [.cancelled(reason)]
    }

    /// While an image or file is being dragged from another app, coming
    /// near a handle skips the gesture: the drawer peeks open to catch it.
    /// Returns the zone index and the y to anchor at.
    func externalDragTarget(point: CGPoint) -> (zone: Int, y: CGFloat)? {
        for (i, z) in zones.enumerated() {
            let inward = z.inward(point)
            guard inward >= -1, inward <= z.hitWidth + thresholds.dragPeekReach else { continue }
            guard point.y >= z.minY - thresholds.dragPeekReach, point.y <= z.maxY + thresholds.dragPeekReach else { continue }
            return (i, min(max(point.y, z.minY), z.maxY))
        }
        return nil
    }

    // MARK: Velocity

    private func windowSamples(now: TimeInterval) -> (first: (p: CGPoint, t: TimeInterval), last: (p: CGPoint, t: TimeInterval))? {
        guard let last = samples.last else { return nil }
        let from = now - thresholds.velocityWindow
        guard let first = samples.first(where: { $0.t >= from - 0.0001 }) ?? samples.first,
              last.t - first.t > 0.004 else { return nil }
        return (first, last)
    }

    private func horizontalSpeed(now: TimeInterval) -> CGFloat {
        guard let w = windowSamples(now: now) else { return 0 }
        return abs(w.last.p.x - w.first.p.x) / CGFloat(w.last.t - w.first.t)
    }

    private func speed(now: TimeInterval) -> CGFloat {
        guard let w = windowSamples(now: now) else { return 0 }
        return hypot(w.last.p.x - w.first.p.x, w.last.p.y - w.first.p.y) / CGFloat(w.last.t - w.first.t)
    }
}

// MARK: - Side-edge trigger behaviour

/// How a side handle opens the drawer (side placements only; the top-centre
/// zone always dwells).
enum SideTriggerBehavior: String, CaseIterable, Identifiable, Codable {
    /// 贴边下拉（拉链）: the 5-state zipper pull.
    case zipper
    /// 贴边悬停: rest the pointer on the handle for `hoverDwellDelay`.
    case hover

    static let `default` = SideTriggerBehavior.zipper
    var id: String { rawValue }

    var title: String {
        switch self {
        case .zipper: return L10n.tr("贴边下拉（拉链）")
        case .hover: return L10n.tr("贴边悬停")
        }
    }

    /// Shown only for the left / right / both placements.
    static func isApplicable(to placement: PlacementChoice) -> Bool { placement != .top }
}

// MARK: - The side hover machine

/// 贴边悬停: rest the pointer on a side handle.
///
///     idle ──enter zone, speed <160pt/s, no button──▶ dwelling ──≥dwell──▶ triggered
///       ▲                                               │
///       └────── fast pass-through / leave / mouse button ◀┘   (silent)
///
/// The light trail lights at 8% on the very first tick inside the zone and
/// fills to 100% over the dwell. After a reset with the pointer still on
/// the handle, it must leave once before the zone can fire again. Free of
/// AppKit so it can be tested.
final class EdgeHoverTrigger {
    enum State: Equatable {
        case idle, dwelling, triggered
    }

    enum CancelReason: String, Equatable {
        case fast, mouseDown, left
    }

    enum Event: Equatable {
        case dwellBegan(zone: Int)
        case progress(Double)
        case triggered(zone: Int, anchorY: CGFloat)
        case cancelled(CancelReason)
    }

    struct Thresholds: Equatable {
        var maxSpeed: CGFloat = 160
        var velocityWindow: TimeInterval = 0.05
    }

    var zones: [EdgeZone] {
        didSet { if zones != oldValue { hardReset() } }
    }
    var dwell: TimeInterval
    var thresholds: Thresholds

    private(set) var state: State = .idle
    private(set) var activeZone: Int?
    /// 0.08…1 while dwelling (the light trail), 0 otherwise.
    private(set) var progress: Double = 0
    private(set) var lastCancelReason: CancelReason?

    private var enterTime: TimeInterval?
    private var needsExit = false
    private var lastPoint: CGPoint?
    private var lastTime: TimeInterval = 0
    private var samples: [(p: CGPoint, t: TimeInterval)] = []

    init(zones: [EdgeZone] = [], dwell: TimeInterval = HoverDwell.defaultDelay, thresholds: Thresholds = Thresholds()) {
        self.zones = zones
        self.dwell = dwell
        self.thresholds = thresholds
    }

    /// Forgets the gesture, e.g. after the drawer closed.
    func reset() {
        hardReset()
        if let p = lastPoint, zones.contains(where: { $0.contains(p) }) { needsExit = true }
    }

    private func hardReset() {
        state = .idle
        activeZone = nil
        enterTime = nil
        progress = 0
    }

    @discardableResult
    func handle(point: CGPoint, time: TimeInterval, buttonsDown: Bool) -> [Event] {
        lastPoint = point
        lastTime = time
        samples.append((point, time))
        let cutoff = time - max(thresholds.velocityWindow * 2, 0.1)
        if let firstKeep = samples.firstIndex(where: { $0.t >= cutoff }), firstKeep > 0 {
            samples.removeFirst(firstKeep)
        }
        if state == .triggered { return [] }
        let zone = zones.firstIndex { $0.contains(point) }
        if needsExit {
            if zone != nil { return [] }
            needsExit = false
        }
        guard let zone else { return cancel(.left) }
        if buttonsDown { return cancel(.mouseDown) }
        if speed(now: time) >= thresholds.maxSpeed { return cancel(.fast) }

        var events: [Event] = []
        if state == .idle || activeZone != zone {
            state = .dwelling
            activeZone = zone
            enterTime = time
            events.append(.dwellBegan(zone: zone))
        }
        return events + checkDwell(zone: zone, y: point.y, time: time)
    }

    /// Lets a still pointer finish its dwell (no events arrive then).
    @discardableResult
    func tick(time: TimeInterval) -> [Event] {
        guard state == .dwelling, let p = lastPoint, let zone = activeZone, time > lastTime else { return [] }
        guard speed(now: time) < thresholds.maxSpeed else { return [] }
        return checkDwell(zone: zone, y: p.y, time: time)
    }

    private func checkDwell(zone: Int, y: CGFloat, time: TimeInterval) -> [Event] {
        guard let enter = enterTime else { return [] }
        let elapsed = time - enter
        progress = HoverDwell.trail(elapsed: elapsed, dwell: dwell)
        guard elapsed >= dwell - 0.0001 else { return [.progress(progress)] }
        state = .triggered
        progress = 1
        let z = zones[zone]
        return [.triggered(zone: zone, anchorY: min(max(y, z.minY), z.maxY))]
    }

    private func cancel(_ reason: CancelReason) -> [Event] {
        guard state == .dwelling else { return [] }
        hardReset()
        lastCancelReason = reason
        return [.cancelled(reason)]
    }

    private func speed(now: TimeInterval) -> CGFloat {
        guard let last = samples.last, now - last.t <= thresholds.velocityWindow else { return 0 }
        let from = now - thresholds.velocityWindow
        guard let first = samples.first(where: { $0.t >= from - 0.0001 }) ?? samples.first,
              last.t - first.t > 0.004 else { return 0 }
        return hypot(last.p.x - first.p.x, last.p.y - first.p.y) / CGFloat(last.t - first.t)
    }
}
