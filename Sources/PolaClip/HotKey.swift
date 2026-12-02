import AppKit
import Carbon

/// Global shortcuts through the Carbon hot key API: no Accessibility
/// permission needed.
final class HotKey {
    private var ref: EventHotKeyRef?
    private(set) var isRegistered = false
    private let id: UInt32

    private static var actions: [UInt32: () -> Void] = [:]
    private static var installed = false
    private static var nextID: UInt32 = 1

    init(keyCode: Int, modifiers: Int, action: @escaping () -> Void) {
        id = Self.nextID
        Self.nextID += 1
        Self.actions[id] = action
        Self.installHandler()
        let hotKeyID = EventHotKeyID(signature: OSType(0x504F_4C41), id: id) // "POLA"
        let status = RegisterEventHotKey(UInt32(keyCode), UInt32(modifiers), hotKeyID, GetApplicationEventTarget(), 0, &ref)
        isRegistered = status == noErr
    }

    deinit {
        if let ref { UnregisterEventHotKey(ref) }
        Self.actions[id] = nil
    }

    private static func installHandler() {
        guard !installed else { return }
        installed = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var pressed = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &pressed)
            DispatchQueue.main.async { HotKey.actions[pressed.id]?() }
            return noErr
        }, 1, &spec, nil, nil)
    }
}

/// The shortcut that opens the drawer: ⌃⌥P unless changed, so it never
/// collides with Clipline's ⌃⌥T.
struct Shortcut: Equatable {
    var keyCode: Int
    var modifiers: Int
    var key: String

    static let standard = Shortcut(keyCode: kVK_ANSI_P, modifiers: controlKey | optionKey, key: "P")

    var display: String {
        var s = ""
        if modifiers & controlKey != 0 { s += "⌃" }
        if modifiers & optionKey != 0 { s += "⌥" }
        if modifiers & shiftKey != 0 { s += "⇧" }
        if modifiers & cmdKey != 0 { s += "⌘" }
        return s + key
    }

    var menuModifiers: NSEvent.ModifierFlags {
        var m: NSEvent.ModifierFlags = []
        if modifiers & controlKey != 0 { m.insert(.control) }
        if modifiers & optionKey != 0 { m.insert(.option) }
        if modifiers & shiftKey != 0 { m.insert(.shift) }
        if modifiers & cmdKey != 0 { m.insert(.command) }
        return m
    }

    init?(event: NSEvent) {
        let flags = event.modifierFlags.intersection([.control, .option, .shift, .command])
        guard !flags.intersection([.control, .option, .command]).isEmpty else { return nil }
        var m = 0
        if flags.contains(.control) { m |= controlKey }
        if flags.contains(.option) { m |= optionKey }
        if flags.contains(.shift) { m |= shiftKey }
        if flags.contains(.command) { m |= cmdKey }
        let special: [Int: String] = [kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥",
                                      kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓"]
        let code = Int(event.keyCode)
        let name = special[code] ?? (event.charactersIgnoringModifiers ?? "").uppercased()
        guard !name.isEmpty, code != kVK_Escape else { return nil }
        self.init(keyCode: code, modifiers: m, key: name)
    }

    init(keyCode: Int, modifiers: Int, key: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.key = key
    }
}

/// Asks for a new shortcut by having you press it.
@MainActor
func recordShortcut(current: Shortcut) -> Shortcut? {
    let alert = NSAlert()
    alert.messageText = L10n.tr("按下新的快捷键")
    alert.informativeText = L10n.tr("按住 ⌃、⌥ 或 ⌘ 再按一个键。它会打开 PolaClip 抽屉并可用键盘操作。")
    let label = NSTextField(labelWithString: current.display)
    label.font = .monospacedSystemFont(ofSize: 22, weight: .semibold)
    label.alignment = .center
    label.frame = NSRect(x: 0, y: 0, width: 260, height: 34)
    alert.accessoryView = label
    alert.addButton(withTitle: L10n.tr("保存"))
    alert.addButton(withTitle: L10n.tr("取消"))
    alert.addButton(withTitle: L10n.tr("恢复 ⌃⌥P"))
    var picked: Shortcut?
    let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
        guard let s = Shortcut(event: event) else { return event }
        picked = s
        label.stringValue = s.display
        return nil
    }
    NSApp.activate(ignoringOtherApps: true)
    let answer = alert.runModal()
    if let monitor { NSEvent.removeMonitor(monitor) }
    switch answer {
    case .alertFirstButtonReturn: return picked
    case .alertThirdButtonReturn: return .standard
    default: return nil
    }
}
