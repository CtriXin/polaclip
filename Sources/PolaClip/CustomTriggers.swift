import AppKit
import Carbon
import CoreGraphics
import Foundation

// MARK: - Modifier Key (Left / Right / Fn Aware)

/// Specific modifier key supporting left/right distinction and `fn` (Globe),
/// matching modern macOS shortcut recorders like Chatterfly.
enum ModifierKeyChoice: String, Codable, CaseIterable, Identifiable, Hashable {
    case fn
    case leftOption
    case rightOption
    case leftCommand
    case rightCommand
    case leftControl
    case rightControl
    case leftShift
    case rightShift

    var id: String { rawValue }

    var keyCode: UInt16 {
        switch self {
        case .fn: return 63
        case .leftOption: return 58
        case .rightOption: return 61
        case .leftCommand: return 55
        case .rightCommand: return 54
        case .leftControl: return 59
        case .rightControl: return 62
        case .leftShift: return 56
        case .rightShift: return 60
        }
    }

    var flagMask: NSEvent.ModifierFlags {
        switch self {
        case .fn: return .function
        case .leftOption, .rightOption: return .option
        case .leftCommand, .rightCommand: return .command
        case .leftControl, .rightControl: return .control
        case .leftShift, .rightShift: return .shift
        }
    }

    var keycapLabel: String {
        switch self {
        case .fn: return "fn"
        case .leftOption: return L10n.tr("左 ⌥")
        case .rightOption: return L10n.tr("右 ⌥")
        case .leftCommand: return L10n.tr("左 ⌘")
        case .rightCommand: return L10n.tr("右 ⌘")
        case .leftControl: return L10n.tr("左 ⌃")
        case .rightControl: return L10n.tr("右 ⌃")
        case .leftShift: return L10n.tr("左 ⇧")
        case .rightShift: return L10n.tr("右 ⇧")
        }
    }

    var sortRank: Int {
        switch self {
        case .fn: return 0
        case .leftControl: return 1
        case .rightControl: return 2
        case .leftOption: return 3
        case .rightOption: return 4
        case .leftShift: return 5
        case .rightShift: return 6
        case .leftCommand: return 7
        case .rightCommand: return 8
        }
    }

    static func from(keyCode: UInt16) -> ModifierKeyChoice? {
        allCases.first { $0.keyCode == keyCode }
    }
}

// MARK: - Mouse Trigger Buttons

enum MouseTriggerButton: String, Codable, CaseIterable, Identifiable, Hashable {
    case sideBack
    case sideForward
    case middleLongPress

    var id: String { rawValue }

    var buttonNumber: Int {
        switch self {
        case .middleLongPress: return 2
        case .sideBack: return 3
        case .sideForward: return 4
        }
    }

    var keycapLabel: String {
        switch self {
        case .sideBack: return L10n.tr("鼠标侧键 4")
        case .sideForward: return L10n.tr("鼠标侧键 5")
        case .middleLongPress: return L10n.tr("中键长按")
        }
    }

    static func from(buttonNumber: Int) -> MouseTriggerButton? {
        allCases.first { $0.buttonNumber == buttonNumber }
    }
}

// MARK: - Unified Trigger Binding (Chatterfly-style Keycaps)

/// Unified activation binding supporting:
/// - Standard keyboard combos (Carbon HotKey, zero permissions)
/// - Double-tap single modifier or `fn` (e.g. `双击 fn`, `双击 左 ⌥`)
/// - 2+ modifier chord without letter key (e.g. `左 ⌥ + 左 ⌃`, `fn + 左 ⇧`)
/// - Mouse side buttons 4 / 5 or middle long-press
enum TriggerBinding: Codable, Equatable {
    case none
    case combo(keyCode: Int, modifiers: Int, key: String)
    case doubleTap(ModifierKeyChoice)
    case modifierChord([ModifierKeyChoice])
    case mouseButton(MouseTriggerButton)

    var isEmpty: Bool {
        if case .none = self { return true }
        return false
    }

    var keycaps: [String] {
        switch self {
        case .none:
            return []
        case .combo(_, let modifiers, let key):
            var caps: [String] = []
            if modifiers & controlKey != 0 { caps.append("⌃") }
            if modifiers & optionKey != 0 { caps.append("⌥") }
            if modifiers & shiftKey != 0 { caps.append("⇧") }
            if modifiers & cmdKey != 0 { caps.append("⌘") }
            caps.append(key)
            return caps
        case .doubleTap(let mod):
            return [L10n.tr("双击"), mod.keycapLabel]
        case .modifierChord(let mods):
            return mods.sorted(by: { $0.sortRank < $1.sortRank }).map(\.keycapLabel)
        case .mouseButton(let btn):
            return [btn.keycapLabel]
        }
    }

    var displaySummary: String {
        let caps = keycaps
        return caps.isEmpty ? L10n.tr("未设置") : caps.joined(separator: " ")
    }

    var asShortcut: Shortcut? {
        if case .combo(let code, let mods, let key) = self {
            return Shortcut(keyCode: code, modifiers: mods, key: key)
        }
        return nil
    }

    static func from(shortcut: Shortcut) -> TriggerBinding {
        .combo(keyCode: shortcut.keyCode, modifiers: shortcut.modifiers, key: shortcut.key)
    }

    static func normalizedChord(_ mods: [ModifierKeyChoice]) -> TriggerBinding {
        let unique = Array(Set(mods)).sorted(by: { $0.sortRank < $1.sortRank })
        guard unique.count >= 2 else { return .none }
        return .modifierChord(unique)
    }

    static func decode(from raw: String?) -> TriggerBinding {
        guard let raw, !raw.isEmpty, let data = raw.data(using: .utf8),
              let value = try? JSONDecoder().decode(TriggerBinding.self, from: data) else {
            return .none
        }
        return value
    }

    func encodeToString() -> String {
        guard let data = try? JSONEncoder().encode(self),
              let s = String(data: data, encoding: .utf8) else {
            return ""
        }
        return s
    }
}

// MARK: - Pure Testable Gesture State Machines

/// Pure state machine detecting clean double-taps of a single modifier / `fn` key.
/// Any intervening key press or mismatched modifier immediately resets state.
struct DoubleTapModifierDetector {
    var maxTapInterval: TimeInterval = 0.34
    var maxHoldDuration: TimeInterval = 0.28

    private var activeKey: ModifierKeyChoice?
    private var downTime: TimeInterval = 0
    private var tainted = false
    private var lastCompletedKey: ModifierKeyChoice?
    private var lastCompletedTime: TimeInterval = 0

    mutating func reset() {
        activeKey = nil
        tainted = false
        lastCompletedKey = nil
        lastCompletedTime = 0
    }

    mutating func handleOtherKeyDown() {
        tainted = true
        lastCompletedKey = nil
    }

    /// Processes a modifier press/release event. Returns the double-tapped modifier if completed.
    mutating func handleModifier(
        _ key: ModifierKeyChoice,
        isDown: Bool,
        currentlyHeldCount: Int,
        time: TimeInterval
    ) -> ModifierKeyChoice? {
        if isDown {
            if currentlyHeldCount > 1 || (activeKey != nil && activeKey != key) {
                tainted = true
                lastCompletedKey = nil
                return nil
            }
            activeKey = key
            downTime = time
            tainted = false
            return nil
        } else {
            defer {
                if activeKey == key { activeKey = nil }
            }
            guard activeKey == key, !tainted, currentlyHeldCount == 0 else {
                tainted = false
                lastCompletedKey = nil
                return nil
            }
            let held = time - downTime
            guard held >= 0 && held <= maxHoldDuration else {
                lastCompletedKey = nil
                return nil
            }
            if lastCompletedKey == key && (time - lastCompletedTime) <= maxTapInterval {
                lastCompletedKey = nil
                lastCompletedTime = 0
                return key
            } else {
                lastCompletedKey = key
                lastCompletedTime = time
                return nil
            }
        }
    }
}

/// Pure state machine detecting clean 2+ modifier chords (e.g. `左 ⌥ + 左 ⌃` or `fn + 左 ⇧`)
/// without any regular key pressed in between.
struct ModifierChordDetector {
    private var held: Set<ModifierKeyChoice> = []
    private var peakChord: Set<ModifierKeyChoice> = []
    private var tainted = false

    mutating func reset() {
        held.removeAll()
        peakChord.removeAll()
        tainted = false
    }

    mutating func handleOtherKeyDown() {
        tainted = true
        peakChord.removeAll()
    }

    /// Processes modifier press/release. When all modifiers are released after a clean 2+ modifier chord,
    /// returns the sorted chord array.
    mutating func handleModifier(_ key: ModifierKeyChoice, isDown: Bool) -> [ModifierKeyChoice]? {
        if isDown {
            held.insert(key)
            if !tainted && held.count >= 2 && held.count >= peakChord.count {
                peakChord = held
            }
            return nil
        } else {
            held.remove(key)
            if held.isEmpty {
                defer {
                    peakChord.removeAll()
                    tainted = false
                }
                if !tainted && peakChord.count >= 2 {
                    return peakChord.sorted(by: { $0.sortRank < $1.sortRank })
                }
            }
            return nil
        }
    }
}

// MARK: - System Dock & Hot Corner Conflict Inspector

enum ScreenCorner: String, CaseIterable, Identifiable, Codable, Hashable {
    case topLeft
    case topRight
    case bottomLeft
    case bottomRight

    var id: String { rawValue }

    var title: String {
        switch self {
        case .topLeft: return L10n.tr("左上角")
        case .topRight: return L10n.tr("右上角")
        case .bottomLeft: return L10n.tr("左下角")
        case .bottomRight: return L10n.tr("右下角")
        }
    }

    var dockCornerKey: String {
        switch self {
        case .topLeft: return "wvous-tl-corner"
        case .topRight: return "wvous-tr-corner"
        case .bottomLeft: return "wvous-bl-corner"
        case .bottomRight: return "wvous-br-corner"
        }
    }

    var dockModifierKey: String {
        switch self {
        case .topLeft: return "wvous-tl-modifier"
        case .topRight: return "wvous-tr-modifier"
        case .bottomLeft: return "wvous-bl-modifier"
        case .bottomRight: return "wvous-br-modifier"
        }
    }
}

enum DockOrientation: String, Equatable {
    case bottom, left, right

    var label: String {
        switch self {
        case .bottom: return L10n.tr("底部")
        case .left: return L10n.tr("左侧")
        case .right: return L10n.tr("右侧")
        }
    }
}

struct SystemHotCornerInfo: Equatable {
    let cornerCode: Int
    let modifierMask: Int
    let actionName: String?

    /// True when macOS has an unmodified Hot Corner active (direct conflict with hover corner trigger).
    var isUnmodifiedConflict: Bool { cornerCode > 1 && modifierMask == 0 }
    /// True when macOS Hot Corner requires holding a modifier (⌘/⌥/⌃/⇧), so plain hover does NOT collide.
    var isModifierGuarded: Bool { cornerCode > 1 && modifierMask != 0 }
}

/// Reads macOS Dock orientation and Hot Corner settings (`com.apple.dock`) with zero permissions
/// so PolaClip automatically avoids colliding with the user's system corners or Dock.
enum SystemDockInspector {
    static func actionName(for code: Int) -> String? {
        switch code {
        case 2: return L10n.tr("调度中心")
        case 3: return L10n.tr("应用程序窗口")
        case 4: return L10n.tr("桌面")
        case 5: return L10n.tr("启动屏幕保护程序")
        case 6: return L10n.tr("停用屏幕保护程序")
        case 10: return L10n.tr("显示器睡眠")
        case 11: return L10n.tr("启动台")
        case 12: return L10n.tr("通知中心")
        case 13: return L10n.tr("锁定屏幕")
        case 14: return L10n.tr("快速备忘录")
        default: return code > 1 ? L10n.tr("系统触发角") : nil
        }
    }

    static func inspectHotCorners(defaults: UserDefaults? = UserDefaults(suiteName: "com.apple.dock")) -> [ScreenCorner: SystemHotCornerInfo] {
        var result: [ScreenCorner: SystemHotCornerInfo] = [:]
        for corner in ScreenCorner.allCases {
            let code = defaults?.integer(forKey: corner.dockCornerKey) ?? 0
            let mod = defaults?.integer(forKey: corner.dockModifierKey) ?? 0
            result[corner] = SystemHotCornerInfo(
                cornerCode: code,
                modifierMask: mod,
                actionName: actionName(for: code)
            )
        }
        return result
    }

    static func inspectDock(defaults: UserDefaults? = UserDefaults(suiteName: "com.apple.dock")) -> (orientation: DockOrientation, autohide: Bool) {
        let raw = (defaults?.string(forKey: "orientation") ?? "bottom").lowercased()
        let orient = DockOrientation(rawValue: raw) ?? .bottom
        let autohide = defaults?.bool(forKey: "autohide") ?? false
        return (orient, autohide)
    }
}

// MARK: - Dock-Aware Bottom Edge & Corner Dwell Geometry

enum BottomEdgeGeometry {
    static let hitHeight: CGFloat = 6
    /// Margin reserved at outer corners so bottom-edge trigger never fights Hot Corners.
    static let cornerClearance: CGFloat = 36

    /// Computes safe bottom-edge trigger rectangles per screen (AppKit bottom-left coordinates).
    /// - When Dock is at the bottom, automatically avoids the middle Dock area and activates only along
    ///   the left & right bottom blank margins.
    /// - When Dock is on the left or right, activates cleanly along the bottom center.
    static func zones(
        screens: [CGRect],
        dockOrientation: DockOrientation
    ) -> [CGRect] {
        var rects: [CGRect] = []
        for sf in screens {
            guard sf.width >= 320, sf.height >= 200 else { continue }
            switch dockOrientation {
            case .bottom:
                let bandW = min(max(sf.width * 0.18, 96), 240)
                let leftX = sf.minX + cornerClearance
                let rightX = sf.maxX - cornerClearance - bandW
                if leftX + bandW < rightX - 60 {
                    rects.append(CGRect(x: leftX, y: sf.minY - 1, width: bandW, height: hitHeight + 1))
                    rects.append(CGRect(x: rightX, y: sf.minY - 1, width: bandW, height: hitHeight + 1))
                }
            case .left, .right:
                let centerW = min(max(sf.width * 0.30, 180), 420)
                let x = sf.midX - centerW / 2
                rects.append(CGRect(x: x, y: sf.minY - 1, width: centerW, height: hitHeight + 1))
            }
        }
        return rects
    }

    static func cornerRect(for corner: ScreenCorner, in sf: CGRect, size: CGFloat = 14) -> CGRect {
        switch corner {
        case .topLeft:
            return CGRect(x: sf.minX - 1, y: sf.maxY - size, width: size + 1, height: size + 1)
        case .topRight:
            return CGRect(x: sf.maxX - size, y: sf.maxY - size, width: size + 1, height: size + 1)
        case .bottomLeft:
            return CGRect(x: sf.minX - 1, y: sf.minY - 1, width: size + 1, height: size + 1)
        case .bottomRight:
            return CGRect(x: sf.maxX - size, y: sf.minY - 1, width: size + 1, height: size + 1)
        }
    }
}

/// Pure testable dwell state machine for enabled screen corners + Dock-aware bottom edge.
struct AuxiliaryHoverTrigger {
    enum HitKind: Equatable {
        case corner(ScreenCorner, Int)
        case bottomEdge(Int)
    }

    var dwell: TimeInterval = HoverDwell.defaultDelay
    var cooldown: TimeInterval = 0.8

    private var activeHit: HitKind?
    private var enterTime: TimeInterval = 0
    private var triggeredCurrentHold = false
    private var lastTriggerTime: TimeInterval = -10

    mutating func reset() {
        activeHit = nil
        triggeredCurrentHold = false
    }

    mutating func evaluate(
        point: CGPoint,
        time: TimeInterval,
        buttonsDown: Bool,
        screens: [CGRect],
        enabledCorners: Set<ScreenCorner>,
        blockedCorners: Set<ScreenCorner>,
        bottomEdgeEnabled: Bool,
        dockOrientation: DockOrientation
    ) -> HitKind? {
        if buttonsDown {
            activeHit = nil
            triggeredCurrentHold = false
            return nil
        }

        var hit: HitKind?
        let usableCorners = enabledCorners.subtracting(blockedCorners)
        if !usableCorners.isEmpty {
            outer: for (idx, sf) in screens.enumerated() {
                for corner in ScreenCorner.allCases where usableCorners.contains(corner) {
                    if BottomEdgeGeometry.cornerRect(for: corner, in: sf).contains(point) {
                        hit = .corner(corner, idx)
                        break outer
                    }
                }
            }
        }

        if hit == nil && bottomEdgeEnabled {
            let bottomZones = BottomEdgeGeometry.zones(screens: screens, dockOrientation: dockOrientation)
            for (idx, rect) in bottomZones.enumerated() where rect.contains(point) {
                hit = .bottomEdge(idx)
                break
            }
        }

        guard let hit else {
            activeHit = nil
            triggeredCurrentHold = false
            return nil
        }

        if hit != activeHit {
            activeHit = hit
            enterTime = time
            triggeredCurrentHold = false
            return nil
        }

        guard !triggeredCurrentHold, (time - lastTriggerTime) >= cooldown else { return nil }
        if (time - enterTime) >= max(0.05, dwell) {
            triggeredCurrentHold = true
            lastTriggerTime = time
            return hit
        }
        return nil
    }
}

// MARK: - Global Runtime Trigger Monitor

/// Coordinates all custom user-chosen triggers:
/// - Primary Carbon HotKey (combo)
/// - Quick Alternate Trigger (double-tap modifier/fn, 2-modifier chord, mouse side/middle button, or combo)
/// - Screenshot Capture Trigger (any binding)
/// - Screen Corners (conflict-protected) + Dock-aware Bottom Edge
@MainActor
final class GlobalTriggerMonitor {
    /// True while the user is recording a new shortcut inside Settings so triggers never fire mid-record.
    static var isRecordingShortcut = false

    var onOpenDrawer: (() -> Void)?
    var onCaptureScreenshot: (() -> Void)?
    var isDrawerOpen: () -> Bool = { false }

    private let settings: PolaSettings
    private var primaryComboHotKey: HotKey?
    private var quickComboHotKey: HotKey?
    private var captureComboHotKey: HotKey?

    private var eventMonitors: [Any] = []
    private var auxPollTimer: Timer?

    private var heldModifiers: Set<ModifierKeyChoice> = []
    private var doubleTapDetector = DoubleTapModifierDetector()
    private var chordDetector = ModifierChordDetector()
    private var auxHover = AuxiliaryHoverTrigger()

    private var middleDownTime: TimeInterval?
    private var middleLongPressWork: DispatchWorkItem?

    private var cachedHotCorners: [ScreenCorner: SystemHotCornerInfo] = [:]
    private var cachedDockOrientation: DockOrientation = .bottom
    private var lastDockInspect: TimeInterval = -100

    init(settings: PolaSettings) {
        self.settings = settings
    }

    func rebuild() {
        stopMonitors()
        refreshSystemDockCache(force: true)

        // 1. Primary drawer combo HotKey (preserves original behavior)
        let primary = settings.shortcut
        primaryComboHotKey = HotKey(keyCode: primary.keyCode, modifiers: primary.modifiers) { [weak self] in
            MainActor.assumeIsolated {
                guard !Self.isRecordingShortcut else { return }
                self?.onOpenDrawer?()
            }
        }

        // 2. Optional quick alternate combo HotKey
        if case .combo(let code, let mods, _) = settings.quickOpenBinding {
            quickComboHotKey = HotKey(keyCode: code, modifiers: mods) { [weak self] in
                MainActor.assumeIsolated {
                    guard !Self.isRecordingShortcut else { return }
                    self?.onOpenDrawer?()
                }
            }
        }

        // 3. Optional screenshot capture combo HotKey
        if case .combo(let code, let mods, _) = settings.screenshotBinding {
            captureComboHotKey = HotKey(keyCode: code, modifiers: mods) { [weak self] in
                MainActor.assumeIsolated {
                    guard !Self.isRecordingShortcut else { return }
                    self?.onCaptureScreenshot?()
                }
            }
        }

        // 4. Install lightweight global + local monitors ONLY when non-combo bindings are active
        let bindings = [settings.quickOpenBinding, settings.screenshotBinding]
        let needsKeyboardModMonitor = bindings.contains {
            switch $0 {
            case .doubleTap, .modifierChord: return true
            default: return false
            }
        }
        let needsMouseMonitor = bindings.contains {
            if case .mouseButton = $0 { return true }
            return false
        }

        var mask: NSEvent.EventTypeMask = []
        if needsKeyboardModMonitor { mask.formUnion([.flagsChanged, .keyDown]) }
        if needsMouseMonitor { mask.formUnion([.otherMouseDown, .otherMouseUp]) }

        if !mask.isEmpty {
            if let g = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] event in
                MainActor.assumeIsolated { self?.handleEvent(event) }
            }) { eventMonitors.append(g) }
            if let l = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
                MainActor.assumeIsolated { self?.handleEvent(event) }
                return event
            }) { eventMonitors.append(l) }
        }

        // 5. Auxiliary corner / bottom-edge dwell poll ONLY when enabled
        let needsAuxHover = !settings.enabledScreenCorners.isEmpty || settings.bottomEdgeEnabled
        if needsAuxHover {
            let t = Timer(timeInterval: HoverDwell.trackerInterval, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.pollAuxiliaryHover() }
            }
            RunLoop.main.add(t, forMode: .common)
            auxPollTimer = t
        }
    }

    var primaryHotKeyRegistered: Bool {
        primaryComboHotKey?.isRegistered ?? false
    }

    func stopMonitors() {
        primaryComboHotKey = nil
        quickComboHotKey = nil
        captureComboHotKey = nil
        for m in eventMonitors { NSEvent.removeMonitor(m) }
        eventMonitors.removeAll()
        auxPollTimer?.invalidate()
        auxPollTimer = nil
        middleLongPressWork?.cancel()
        middleLongPressWork = nil
        heldModifiers.removeAll()
        doubleTapDetector.reset()
        chordDetector.reset()
        auxHover.reset()
    }

    private func refreshSystemDockCache(force: Bool = false) {
        let now = ProcessInfo.processInfo.systemUptime
        guard force || (now - lastDockInspect) > 30 else { return }
        lastDockInspect = now
        cachedHotCorners = SystemDockInspector.inspectHotCorners()
        cachedDockOrientation = SystemDockInspector.inspectDock().orientation
    }

    private func pollAuxiliaryHover() {
        guard !Self.isRecordingShortcut, !isDrawerOpen() else {
            auxHover.reset()
            return
        }
        refreshSystemDockCache()
        auxHover.dwell = settings.hoverDwellDelay
        let enabled = Set(settings.enabledScreenCorners.compactMap(ScreenCorner.init(rawValue:)))
        let blocked = Set(cachedHotCorners.compactMap { $0.value.isUnmodifiedConflict ? $0.key : nil })
        let screens = NSScreen.screens.map(\.frame)
        let hit = auxHover.evaluate(
            point: NSEvent.mouseLocation,
            time: ProcessInfo.processInfo.systemUptime,
            buttonsDown: NSEvent.pressedMouseButtons != 0,
            screens: screens,
            enabledCorners: enabled,
            blockedCorners: blocked,
            bottomEdgeEnabled: settings.bottomEdgeEnabled,
            dockOrientation: cachedDockOrientation
        )
        if hit != nil {
            onOpenDrawer?()
        }
    }

    private func handleEvent(_ event: NSEvent) {
        guard !Self.isRecordingShortcut else { return }
        switch event.type {
        case .keyDown:
            doubleTapDetector.handleOtherKeyDown()
            chordDetector.handleOtherKeyDown()

        case .flagsChanged:
            guard let mod = ModifierKeyChoice.from(keyCode: event.keyCode) else { return }
            let isDown = event.modifierFlags.contains(mod.flagMask)
            if isDown { heldModifiers.insert(mod) } else { heldModifiers.remove(mod) }

            let now = ProcessInfo.processInfo.systemUptime
            if let tapped = doubleTapDetector.handleModifier(
                mod, isDown: isDown, currentlyHeldCount: heldModifiers.count, time: now
            ) {
                dispatchBinding(.doubleTap(tapped))
            }
            if let chord = chordDetector.handleModifier(mod, isDown: isDown) {
                dispatchBinding(.modifierChord(chord))
            }

        case .otherMouseDown:
            guard let btn = MouseTriggerButton.from(buttonNumber: event.buttonNumber) else { return }
            if btn == .middleLongPress {
                middleDownTime = ProcessInfo.processInfo.systemUptime
                middleLongPressWork?.cancel()
                let work = DispatchWorkItem { [weak self] in
                    guard let self, self.middleDownTime != nil else { return }
                    self.middleDownTime = nil
                    self.dispatchBinding(.mouseButton(.middleLongPress))
                }
                middleLongPressWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.22, execute: work)
            } else {
                dispatchBinding(.mouseButton(btn))
            }

        case .otherMouseUp:
            if event.buttonNumber == MouseTriggerButton.middleLongPress.buttonNumber {
                middleDownTime = nil
                middleLongPressWork?.cancel()
                middleLongPressWork = nil
            }

        default:
            break
        }
    }

    private func dispatchBinding(_ binding: TriggerBinding) {
        if binding == settings.quickOpenBinding {
            onOpenDrawer?()
        } else if binding == settings.screenshotBinding {
            onCaptureScreenshot?()
        }
    }
}
