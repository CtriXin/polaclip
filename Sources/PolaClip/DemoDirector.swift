import AppKit
import QuartzCore

/// Plays one 8-second take on the demo stage with the real pointer:
///
///     0.00  the notch shutter absorbs a capture
///     0.30  the pointer glides up beside the notch and rests: the contour fills
///     ~1.4  the frosted tray drops (the app's own dwell trigger)
///     1.74  down to the photo: the print lifts
///     2.26  press, drag it onto the iPhone port, drop: sent
///     3.96  over to the checklist: its preview unfolds
///     4.86  click: ✓ COPIED, the tray folds itself away
///     5.74  a clip arrives from the iPhone: the notch breathes, the capsule shows
///     8.00  everything is back where it started, so the take loops
///
/// Nothing is faked on screen: the pointer is moved with real mouse events
/// and the tray, drag, drop, copy and arrival run through the app's normal
/// code paths (against the mock sync and the private pasteboard).
@MainActor
final class DemoDirector {
    enum Timeline {
        static let duration: TimeInterval = 8.0
        static let shutterAt: TimeInterval = 0.0
        static let approach: ClosedRange<TimeInterval> = 0.30...1.00
        /// By now the tray must be open; the rest of the path is planned here.
        static let planAt: TimeInterval = 1.70
        static let toPhoto: ClosedRange<TimeInterval> = 1.74...2.12
        static let grabAt: TimeInterval = 2.26
        /// A short tug past the system's drag threshold; the drag session
        /// then takes a tenth of a second or two to pick the print up.
        static let tug: ClosedRange<TimeInterval> = 2.29...2.43
        static let tugTravel = CGSize(width: 9, height: -11)
        /// The print must be in hand by now; the glide starts once the
        /// system has finished lifting it to the pointer.
        static let dragDeadline: TimeInterval = 2.90
        static let dragLead: TimeInterval = 0.22
        static let dragArrive: TimeInterval = 3.42
        static let dropAt: TimeInterval = 3.54
        /// The pointer stays on the port while the dropped print is taken in.
        static let toChecklist: ClosedRange<TimeInterval> = 3.96...4.36
        static let clickAt: TimeInterval = 4.86
        static let clickHold: TimeInterval = 0.07
        static let leave: ClosedRange<TimeInterval> = 4.96...5.86
        /// As soon as the tray has folded away, within this window (the
        /// capsule must be gone again before the loop closes).
        static let remoteAt: ClosedRange<TimeInterval> = 5.74...5.84
        /// Recorded before and after the loop, trimmed off by the encoder.
        static let preRoll: TimeInterval = 0.7
        static let postRoll: TimeInterval = 0.7
        /// After the tray opens, until its cards have landed: where the
        /// encoded video starts.
        static let settleAfterOpen: TimeInterval = 0.42
        static let rotateRange: ClosedRange<TimeInterval> = 1.5...2.3
        /// "已定向发送" is gone before the arrival capsule shows.
        static let toastDuration: TimeInterval = 1.4

        /// Minimum-jerk progress: 0 → 1 with zero velocity and acceleration at both ends.
        static func minimumJerk(_ u: Double) -> Double {
            let x = min(1, max(0, u))
            return x * x * x * (10 + x * (-15 + 6 * x))
        }

        /// Every pointer segment, in order, for checks.
        static let moves: [ClosedRange<TimeInterval>] = [approach, toPhoto, tug, toChecklist, leave]
    }

    struct DemoError: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    private let store: ClipStore
    private let sync: CrossSync
    private let drawer: DrawerController
    private let playShutter: () -> Void
    private let pointer = DemoPointer()
    private var stage: DemoStage?
    private var problems: [String] = []
    private var marks: [(name: String, t: TimeInterval)] = []

    init(store: ClipStore, sync: CrossSync, drawer: DrawerController, playShutter: @escaping () -> Void) {
        self.store = store
        self.sync = sync
        self.drawer = drawer
        self.playShutter = playShutter
    }

    func start() {
        Task { @MainActor in
            var report: [String: Any] = [:]
            do {
                report = try await run()
            } catch {
                problems.append(String(describing: error))
            }
            pointer.stop()
            report["ok"] = problems.isEmpty
            report["problems"] = problems
            report["marks"] = marks.map { ["name": $0.name, "t": $0.t] }
            writeReport(report)
            DemoMode.finish(code: problems.isEmpty ? 0 : 3)
        }
    }

    // MARK: The take

    private func run() async throws -> [String: Any] {
        let options = DemoMode.options
        if let bad = options.unknownProfile { throw DemoError("unknown profile “\(bad)”") }
        let profile = options.profile
        guard let screen = DemoStage.builtInScreen(), let displayID = DemoStage.displayID(of: screen) else {
            throw DemoError("no built-in display to stage on")
        }
        guard profile.fits(screen.frame) else {
            throw DemoError("the \(profile.name) framing does not fit a \(Int(screen.frame.width))×\(Int(screen.frame.height)) pt display")
        }
        guard CGPreflightPostEventAccess() else {
            throw DemoError("not allowed to move the pointer (grant Accessibility to the launching terminal)")
        }
        let recording = options.outputDirectory != nil
        if recording, !CGPreflightScreenCaptureAccess() {
            throw DemoError("not allowed to record the screen (grant Screen Recording to the launching terminal)")
        }

        // CoreGraphics event space: origin top-left of the primary display, y down.
        let primaryMaxY = NSScreen.screens.first { $0.frame.origin == .zero }?.frame.maxY ?? screen.frame.maxY
        let crop = profile.cropRect(in: screen.frame)
        let set = Set(screen: screen, profile: profile, primaryMaxY: primaryMaxY, crop: crop)

        let stage = DemoStage(screen: screen)
        self.stage = stage
        stage.show()
        let me = ClipSender(name: sync.deviceName, id: sync.deviceID, platform: "macos")
        let cards = try DemoSeed.makeItems(profile: profile, clipsFolder: ClipStore.clipsFolder, me: me)
        store.seed(cards)

        // The pointer goes back where the user left it, whatever happens.
        let home = CGEvent(source: nil)?.location
        DemoMode.onFinish.append { [pointer] in
            pointer.stop()
            if let home { CGWarpMouseCursorPosition(home) }
        }
        pointer.park(at: set.rest)
        try await sleep(0.4)

        // An unrecorded rehearsal first: the first open, the first drag and
        // the first drop of a process are slow, and a take must not be.
        _ = try await playLoop(set, cards: cards, label: "rehearsal")
        guard problems.isEmpty else { return ["profile": profile.name, "recorded": false] }
        try await sleep(1.2)
        store.seed(cards)
        AppIdentity.pasteboard.clearContents()
        pointer.park(at: set.rest)

        var recorder: DemoRecorder?
        let pixelSize = CGSize(width: crop.width * screen.backingScaleFactor, height: crop.height * screen.backingScaleFactor)
        if let dir = options.outputDirectory {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let local = CGRect(x: crop.minX - screen.frame.minX, y: screen.frame.maxY - crop.maxY,
                               width: crop.width, height: crop.height)
            let r = DemoRecorder(displayID: displayID, sourceRect: local, pixelSize: pixelSize,
                                 url: dir.appendingPathComponent("hero-\(profile.name)-master.mov"),
                                 filter: DemoRecorder.FilterMode(rawValue: options.filter) ?? .app)
            try await r.start()
            recorder = r
        }
        try await sleep(Timeline.preRoll)

        let take = try await playLoop(set, cards: cards, label: "take")
        try await sleep(Timeline.postRoll)
        pointer.stop()

        if pointer.maxDeviation > 12 {
            problems.append(String(format: "the pointer was moved by hand during the take (%.0f pt off the path)", pointer.maxDeviation))
        }
        var report: [String: Any] = [
            "profile": profile.name,
            "duration": Timeline.duration,
            "rotateAt": take.rotateAt,
            "crop": ["x": crop.minX - screen.frame.minX, "y": screen.frame.maxY - crop.maxY, "w": crop.width, "h": crop.height],
            "pixels": ["w": pixelSize.width, "h": pixelSize.height],
            "output": ["w": profile.outputSize.width, "h": profile.outputSize.height],
            "pointerDeviation": pointer.maxDeviation,
            "recorded": recording,
        ]
        if let recorder {
            let summary = try await recorder.stop()
            report["master"] = summary.url.lastPathComponent
            report["filter"] = summary.filter.rawValue
            report["frames"] = summary.frames
            // Seconds into the master where the loop starts.
            report["t0"] = take.t0 - summary.firstFrameTime
            report["masterDuration"] = summary.lastFrameTime - summary.firstFrameTime
            if take.t0 - summary.firstFrameTime < 0.1 { problems.append("the recording started too late") }
            if summary.lastFrameTime - take.t0 < Timeline.duration { problems.append("the recording ended too early") }
        }
        stage.hide()
        return report
    }

    /// Where things are on the stage, in CoreGraphics event coordinates.
    @MainActor
    private struct Set {
        let screen: NSScreen
        let profile: DemoMode.Profile
        let primaryMaxY: CGFloat
        let crop: CGRect

        func cg(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x, y: primaryMaxY - p.y) }
        /// Where the pointer rests at the loop seam.
        var rest: CGPoint { cg(CGPoint(x: crop.minX + profile.restPoint.x, y: crop.maxY - profile.restPoint.y)) }
        /// On the top edge, just right of the notch: inside the dwell zone.
        var hover: CGPoint {
            let x = (DemoStage.notchRect(for: screen)?.maxX ?? screen.frame.midX) + 44
            return cg(CGPoint(x: x, y: screen.frame.maxY - 2))
        }
        /// The open tray, exactly where the controller puts it.
        var tray: CGRect {
            TopGeometry.trayFrame(visibleFrame: screen.visibleFrame, screenFrame: screen.frame, anchorX: screen.frame.midX,
                                  widthRatio: profile.trayWidthRatio, cardSize: profile.cardSize)
        }
    }

    private struct Take {
        let t0: CFTimeInterval
        let rotateAt: TimeInterval
    }

    /// One pass of the 8-second loop, from the resting pointer back to it.
    private func playLoop(_ set: Set, cards: [ClipItem], label: String) async throws -> Take {
        let t0 = CACurrentMediaTime() + 0.08
        func at(_ t: TimeInterval) async throws {
            let wait = t0 + t - CACurrentMediaTime()
            if wait > 0 { try await sleep(wait) }
        }
        func now() -> TimeInterval { CACurrentMediaTime() - t0 }
        func mark(_ name: String, _ t: TimeInterval? = nil) { marks.append(("\(label).\(name)", t ?? now())) }
        func fail(_ what: String) { problems.append("\(label): \(what)") }

        pointer.begin(t0: t0)
        pointer.move(from: set.rest, to: set.hover, during: Timeline.approach, bend: 0.10)

        // What the app itself did, and when.
        let sendsBefore = sync.demoSends.count
        let note = cards.count > 1 ? cards[1] : nil
        let copiedBefore = note?.copiedAt
        var seen: [String: TimeInterval] = [:]
        let watcher = Task { @MainActor [drawer, sync] in
            while !Task.isCancelled {
                let t = CACurrentMediaTime() - t0
                if seen["trayOpen"] == nil, drawer.isOpen { seen["trayOpen"] = t }
                if seen["dragBegan"] == nil, drawer.model.draggingItemID != nil { seen["dragBegan"] = t }
                if seen["dropped"] == nil, sync.demoSends.count > sendsBefore { seen["dropped"] = t }
                if seen["copied"] == nil, note?.copiedAt != copiedBefore { seen["copied"] = t }
                if seen["trayClosed"] == nil, seen["trayOpen"] != nil, !drawer.isOpen { seen["trayClosed"] = t }
                try? await Task.sleep(nanoseconds: 5_000_000)
            }
        }
        defer { watcher.cancel() }

        try await at(Timeline.shutterAt)
        mark("shutter")
        playShutter()

        try await at(Timeline.planAt)
        var rotateAt = Timeline.planAt
        if let opened = seen["trayOpen"] {
            rotateAt = min(max(opened + Timeline.settleAfterOpen, Timeline.rotateRange.lowerBound), Timeline.rotateRange.upperBound)
            let tray = set.tray
            func target(_ key: String, dx: CGFloat = 0, dy: CGFloat = 0) -> CGPoint? {
                guard let r = DemoMode.anchors[key], !r.isEmpty else { return nil }
                return set.cg(CGPoint(x: tray.minX + r.midX + dx, y: tray.maxY - r.midY - dy))
            }
            // The print is pinched by its top border, so it hangs below the
            // pointer and the port it is dropped on stays in view above it.
            if let card = DemoMode.anchors[DemoMode.cardAnchor(0)],
               let photo = target(DemoMode.cardAnchor(0), dy: 5 - card.height / 2),
               let checklist = target(DemoMode.cardAnchor(1), dx: 10, dy: 24),
               let pill = DemoMode.anchors[DemoMode.portAnchor(DemoMode.phone.name)],
               let port = target(DemoMode.portAnchor(DemoMode.phone.name), dy: pill.height / 2 - 4) {
                let tugged = CGPoint(x: photo.x + Timeline.tugTravel.width, y: photo.y + Timeline.tugTravel.height)
                pointer.move(from: set.hover, to: photo, during: Timeline.toPhoto, bend: -0.10)
                pointer.press(at: Timeline.grabAt, point: photo)
                pointer.move(from: photo, to: tugged, during: Timeline.tug)
                while now() < Timeline.dragDeadline, seen["dragBegan"] == nil { try await sleep(0.004) }
                if seen["dragBegan"] != nil {
                    let lift = now() + Timeline.dragLead
                    pointer.move(from: pointer.planned(at: lift) ?? tugged, to: port,
                                 during: lift...Timeline.dragArrive, bend: 0.16)
                    pointer.release(at: Timeline.dropAt, point: port)
                    pointer.move(from: port, to: checklist, during: Timeline.toChecklist, bend: -0.12)
                    pointer.press(at: Timeline.clickAt, point: checklist)
                    pointer.release(at: Timeline.clickAt + Timeline.clickHold, point: checklist)
                    pointer.move(from: checklist, to: set.rest, during: Timeline.leave, bend: 0.10)
                } else {
                    pointer.release(at: now(), point: tugged)
                    fail("the drag did not start in time")
                }
            } else {
                fail("the tray's cards or the iPhone port could not be located")
            }
        } else {
            fail("the tray did not open on the dwell")
        }

        try await at(Timeline.remoteAt.lowerBound)
        while now() < Timeline.remoteAt.upperBound, drawer.isOpen { try await sleep(0.004) }
        if drawer.isOpen { fail("the tray was still open when the remote clip arrived") }
        mark("remoteArrival")
        sync.onRemoteText?(DemoSeed.arrivingText, DemoSeed.phoneSender)

        try await at(Timeline.duration)
        mark("loop")
        for name in ["trayOpen", "dragBegan", "dropped", "copied", "trayClosed"] {
            if let t = seen[name] { mark(name, t) } else { fail("“\(name)” never happened") }
        }
        if let last = sync.demoSends.last, sync.demoSends.count > sendsBefore,
           last.kind != "image" || last.target != DemoMode.phone.name {
            fail("the drop did not send the photo to the iPhone")
        }
        if seen["copied"] != nil, AppIdentity.pasteboard.string(forType: .string) != DemoSeed.checklist {
            fail("the checklist is not on the stage's clipboard")
        }
        return Take(t0: t0, rotateAt: rotateAt)
    }

    private func sleep(_ seconds: TimeInterval) async throws {
        try await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
    }

    /// `hero-<profile>.json` beside the master (and on stdout): what the
    /// encoder needs to trim, rotate and scale.
    private func writeReport(_ report: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) else { return }
        FileHandle.standardOutput.write(data)
        FileHandle.standardOutput.write(Data("\n".utf8))
        guard let dir = DemoMode.options.outputDirectory else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? data.write(to: dir.appendingPathComponent("hero-\(DemoMode.options.profile.name).json"), options: .atomic)
    }
}

// MARK: - The pointer

/// Moves the real pointer along minimum-jerk arcs from its own thread, so a
/// busy main thread (a morph, a drag session) never makes it stutter.
final class DemoPointer: @unchecked Sendable {
    struct Segment {
        let start: TimeInterval
        let end: TimeInterval
        let from: CGPoint
        let to: CGPoint
        /// Sideways bulge of the arc, as a fraction of the distance.
        let bend: CGFloat

        func point(at t: TimeInterval) -> CGPoint {
            let u = CGFloat(DemoDirector.Timeline.minimumJerk((t - start) / max(end - start, 0.001)))
            let dx = to.x - from.x, dy = to.y - from.y
            let control = CGPoint(x: (from.x + to.x) / 2 - dy * bend, y: (from.y + to.y) / 2 + dx * bend)
            let a = (1 - u) * (1 - u), b = 2 * u * (1 - u), c = u * u
            return CGPoint(x: a * from.x + b * control.x + c * to.x, y: a * from.y + b * control.y + c * to.y)
        }
    }

    private struct Button {
        let time: TimeInterval
        let down: Bool
        let point: CGPoint
    }

    static let rate: Double = 120

    private let lock = NSLock()
    private var segments: [Segment] = []
    private var buttons: [Button] = []
    private var fired = 0
    private var running = false
    private var t0: CFTimeInterval = 0
    private var deviation: CGFloat = 0
    private let source = CGEventSource(stateID: .hidSystemState)

    /// How far off its own recent path the pointer was ever found: a hand
    /// on the mouse or trackpad during the take. (Lagging behind on the
    /// path, while the window server is busy, does not count.)
    var maxDeviation: CGFloat { lock.lock(); defer { lock.unlock() }; return deviation }

    func move(from: CGPoint, to: CGPoint, during range: ClosedRange<TimeInterval>, bend: CGFloat = 0) {
        lock.lock()
        segments.append(Segment(start: range.lowerBound, end: range.upperBound, from: from, to: to, bend: bend))
        lock.unlock()
    }

    func press(at time: TimeInterval, point: CGPoint) {
        lock.lock(); buttons.append(Button(time: time, down: true, point: point)); lock.unlock()
    }

    func release(at time: TimeInterval, point: CGPoint) {
        lock.lock(); buttons.append(Button(time: time, down: false, point: point)); lock.unlock()
    }

    /// Where the script has the pointer at `time`, if it is moving then.
    func planned(at time: TimeInterval) -> CGPoint? {
        lock.lock(); defer { lock.unlock() }
        return segments.last { time >= $0.start && time <= $0.end }?.point(at: time)
    }

    /// Puts the pointer somewhere at once (between passes).
    func park(at point: CGPoint) {
        lock.lock(); segments = []; buttons = []; fired = 0; lock.unlock()
        CGWarpMouseCursorPosition(point)
        post(.mouseMoved, at: point)
    }

    /// Starts a pass: an empty script whose times count from `t0`.
    func begin(t0: CFTimeInterval) {
        lock.lock()
        segments = []
        buttons = []
        fired = 0
        deviation = 0
        self.t0 = t0
        let wasRunning = running
        running = true
        lock.unlock()
        guard !wasRunning else { return }
        let thread = Thread { [self] in loop() }
        thread.name = "PolaClip demo pointer"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    func stop() {
        lock.lock(); running = false; lock.unlock()
    }

    private func loop() {
        var pressed = false
        var trail: [CGPoint] = []
        let tick = 1.0 / Self.rate
        while true {
            lock.lock()
            let alive = running
            let start = t0
            let t = CACurrentMediaTime() - start
            let segment = segments.last { t >= $0.start && t <= $0.end }
            let due = Array(buttons.sorted { $0.time < $1.time }.dropFirst(fired).prefix { $0.time <= t })
            fired += due.count
            lock.unlock()
            guard alive else { break }

            if !trail.isEmpty, let now = CGEvent(source: nil)?.location {
                let off = trail.map { hypot(now.x - $0.x, now.y - $0.y) }.min() ?? 0
                if off > 0.5 { lock.lock(); deviation = max(deviation, off); lock.unlock() }
            }
            func put(_ type: CGEventType, _ p: CGPoint) {
                post(type, at: p)
                trail.append(p)
                if trail.count > 60 { trail.removeFirst(trail.count - 60) }
            }
            for b in due {
                put(b.down ? .leftMouseDown : .leftMouseUp, b.point)
                pressed = b.down
            }
            if let segment { put(pressed ? .leftMouseDragged : .mouseMoved, segment.point(at: t)) }
            let next = (floor((CACurrentMediaTime() - start) / tick) + 1) * tick + start
            let wait = next - CACurrentMediaTime()
            if wait > 0 { usleep(useconds_t(wait * 1_000_000)) }
        }
        // Never leave the button held if a take is cut short.
        if pressed, let p = trail.last ?? CGEvent(source: nil)?.location { post(.leftMouseUp, at: p) }
    }

    private func post(_ type: CGEventType, at point: CGPoint) {
        guard let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left) else { return }
        if type == .leftMouseDown || type == .leftMouseUp { e.setIntegerValueField(.mouseEventClickState, value: 1) }
        e.post(tap: .cghidEventTap)
    }
}
