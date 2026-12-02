import AppKit
import SwiftUI

// MARK: - Chatterfly-Style Inline Keycap Shortcut Recorder

/// Clean, zero-modal inline shortcut recorder inspired by Chatterfly:
/// click the pill box to immediately listen for a key combo, double-tap modifier / `fn`,
/// 2-modifier chord (e.g. `左 ⌥ + 左 ⌃`), or mouse side button (4 / 5 / middle long-press).
struct ChatterflyShortcutRow: View {
    let title: String
    let subtitle: String
    @Binding var binding: TriggerBinding
    var allowNonCombo: Bool = true
    var allowClear: Bool = true
    var defaultResetBinding: TriggerBinding? = nil
    var quickPresets: [(label: String, binding: TriggerBinding)] = []
    var onChanged: () -> Void

    @State private var recording = false
    @State private var hovering = false
    @State private var livePreviewCaps: [String] = []
    @State private var localMonitor: Any?
    @State private var heldMods: Set<ModifierKeyChoice> = []
    @State private var doubleTap = DoubleTapModifierDetector()
    @State private var chord = ModifierChordDetector()

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                Text(subtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 10)

            HStack(spacing: 6) {
                // Clickable Chatterfly-style keycap tray
                Button {
                    if recording { stopRecording() } else { startRecording() }
                } label: {
                    HStack(spacing: 5) {
                        if recording {
                            Circle()
                                .fill(Paper.accent)
                                .frame(width: 6, height: 6)
                            if livePreviewCaps.isEmpty {
                                Text(allowNonCombo ? L10n.tr("按键 / 双击 fn·⌥ / 鼠标侧键…") : L10n.tr("请按新组合键…"))
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(Paper.accent)
                                    .lineLimit(1)
                            } else {
                                ForEach(Array(livePreviewCaps.enumerated()), id: \.offset) { _, cap in
                                    KeycapChip(text: cap, highlighted: true)
                                }
                            }
                        } else if binding.isEmpty {
                            Text(L10n.tr("点击录制快捷键"))
                                .font(.system(size: 11.5))
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                        } else {
                            ForEach(Array(binding.keycaps.enumerated()), id: \.offset) { _, cap in
                                KeycapChip(text: cap, highlighted: false)
                            }
                        }
                    }
                    .padding(.horizontal, 10)
                    .frame(minWidth: 164, minHeight: 32, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(recording ? Paper.accent.opacity(0.08) : Color.primary.opacity(hovering ? 0.075 : 0.05))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(
                                recording ? Paper.accent : Color.primary.opacity(hovering ? 0.18 : 0.10),
                                lineWidth: recording ? 1.4 : 0.9
                            )
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
                .onHover { hovering = $0 }
                .help(recording ? L10n.tr("按 Esc 取消录制") : L10n.tr("点击原地录制快捷键"))

                if allowClear && !binding.isEmpty && !recording {
                    Button {
                        binding = .none
                        onChanged()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help(L10n.tr("清除快捷键"))
                }

                if !quickPresets.isEmpty || defaultResetBinding != nil {
                    Menu {
                        if !quickPresets.isEmpty {
                            Section(L10n.tr("推荐快捷方式")) {
                                ForEach(Array(quickPresets.enumerated()), id: \.offset) { _, preset in
                                    Button(preset.label) {
                                        stopRecording()
                                        binding = preset.binding
                                        onChanged()
                                    }
                                }
                            }
                        }
                        if let reset = defaultResetBinding {
                            Divider()
                            Button(L10n.fmt("恢复默认（%@）", String(describing: reset.displaySummary))) {
                                stopRecording()
                                binding = reset
                                onChanged()
                            }
                        }
                        if allowClear && !binding.isEmpty {
                            Divider()
                            Button(L10n.tr("清除（关闭此快捷键）"), role: .destructive) {
                                stopRecording()
                                binding = .none
                                onChanged()
                            }
                        }
                    } label: {
                        ZStack {
                            Circle()
                                .fill(Color.primary.opacity(0.06))
                                .overlay(
                                    Circle()
                                        .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.75)
                                )
                            Image(systemName: "chevron.down")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(Color.primary.opacity(0.55))
                        }
                        .frame(width: 22, height: 22)
                    }
                    .tint(Color.primary.opacity(0.55))
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .frame(width: 22, height: 22)
                    .help(L10n.tr("快速选择预设"))
                }
            }
        }
        .onDisappear { stopRecording() }
    }

    private func startRecording() {
        stopRecording()
        recording = true
        livePreviewCaps = []
        heldMods.removeAll()
        doubleTap.reset()
        chord.reset()
        GlobalTriggerMonitor.isRecordingShortcut = true

        var mask: NSEvent.EventTypeMask = [.keyDown, .flagsChanged]
        if allowNonCombo {
            mask.formUnion([.otherMouseDown])
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { event in
            handleRecordEvent(event)
        }
    }

    private func stopRecording() {
        if let m = localMonitor {
            NSEvent.removeMonitor(m)
            localMonitor = nil
        }
        recording = false
        livePreviewCaps = []
        heldMods.removeAll()
        doubleTap.reset()
        chord.reset()
        GlobalTriggerMonitor.isRecordingShortcut = false
    }

    private func finish(with newBinding: TriggerBinding) {
        stopRecording()
        binding = newBinding
        onChanged()
    }

    private func handleRecordEvent(_ event: NSEvent) -> NSEvent? {
        switch event.type {
        case .keyDown:
            if Int(event.keyCode) == 53 { // Escape
                stopRecording()
                return nil
            }
            if allowClear && (Int(event.keyCode) == 51 || Int(event.keyCode) == 117) && event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
                finish(with: .none)
                return nil
            }
            doubleTap.handleOtherKeyDown()
            chord.handleOtherKeyDown()
            if let combo = Shortcut(event: event) {
                finish(with: .from(shortcut: combo))
                return nil
            }
            return nil

        case .flagsChanged:
            guard allowNonCombo, let mod = ModifierKeyChoice.from(keyCode: event.keyCode) else {
                return event
            }
            let isDown = event.modifierFlags.contains(mod.flagMask)
            if isDown { heldMods.insert(mod) } else { heldMods.remove(mod) }
            livePreviewCaps = heldMods.sorted(by: { $0.sortRank < $1.sortRank }).map(\.keycapLabel)

            let now = ProcessInfo.processInfo.systemUptime
            if let tapped = doubleTap.handleModifier(mod, isDown: isDown, currentlyHeldCount: heldMods.count, time: now) {
                finish(with: .doubleTap(tapped))
                return nil
            }
            if let finishedChord = chord.handleModifier(mod, isDown: isDown) {
                finish(with: .normalizedChord(finishedChord))
                return nil
            }
            return nil

        case .otherMouseDown:
            guard allowNonCombo, let btn = MouseTriggerButton.from(buttonNumber: event.buttonNumber) else {
                return event
            }
            finish(with: .mouseButton(btn))
            return nil

        default:
            return event
        }
    }
}

/// Crisp Chatterfly-style individual keycap chip (e.g. `[ 双击 ]`, `[ fn ]`, `[ 左 ⌥ ]`).
struct KeycapChip: View {
    let text: String
    var highlighted: Bool = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Text(text)
            .font(.system(size: 11.5, weight: .semibold, design: .rounded))
            .lineLimit(1)
            .fixedSize()
            .foregroundStyle(highlighted ? Color.white : Color.primary)
            .padding(.horizontal, 7.5)
            .padding(.vertical, 3.5)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(highlighted ? Paper.accent : (scheme == .dark ? Color.white.opacity(0.12) : Color.white))
                    .shadow(color: Color.black.opacity(scheme == .dark ? 0.25 : 0.08), radius: 1.5, y: 1)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(highlighted ? Paper.accent : Color.primary.opacity(0.10), lineWidth: 0.7)
            )
    }
}

// MARK: - Smart Conflict-Free 2x2 Screen Corners Card

struct SmartScreenCornersCard: View {
    @ObservedObject var settings: PolaSettings
    var onChanged: () -> Void
    @State private var systemCorners: [ScreenCorner: SystemHotCornerInfo] = SystemDockInspector.inspectHotCorners()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.tr("自动检测 macOS 系统触发角，已占用角落默认锁定避让，绝不冲突。"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(L10n.tr("刷新系统状态")) {
                    systemCorners = SystemDockInspector.inspectHotCorners()
                }
                .buttonStyle(.borderless)
                .font(.caption)
            }

            // 2x2 intuitive monitor corner grid
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    cornerTile(.topLeft)
                    cornerTile(.topRight)
                }
                HStack(spacing: 8) {
                    cornerTile(.bottomLeft)
                    cornerTile(.bottomRight)
                }
            }
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.primary.opacity(0.035))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
                    )
            )
        }
        .onAppear {
            systemCorners = SystemDockInspector.inspectHotCorners()
        }
    }

    @ViewBuilder
    private func cornerTile(_ corner: ScreenCorner) -> some View {
        let info = systemCorners[corner]
        let conflict = info?.isUnmodifiedConflict == true
        let enabled = !conflict && settings.enabledScreenCorners.contains(corner.rawValue)

        Button {
            guard !conflict else { return }
            if enabled {
                settings.enabledScreenCorners.remove(corner.rawValue)
            } else {
                settings.enabledScreenCorners.insert(corner.rawValue)
            }
            onChanged()
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Image(systemName: conflict ? "lock.shield.fill" : (enabled ? "checkmark.circle.fill" : "circle"))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(conflict ? Color.orange : (enabled ? Paper.accent : Color.secondary))
                    Text(corner.title)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(conflict ? .secondary : .primary)
                    Spacer()
                    Text(conflict ? L10n.tr("已避让") : (enabled ? L10n.tr("已开启") : L10n.tr("空闲")))
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(conflict ? Color.orange : (enabled ? Paper.accent : Color.secondary))
                }
                if conflict, let name = info?.actionName {
                    Text(L10n.fmt("系统已设为「%@」", String(describing: name)))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else if info?.isModifierGuarded == true, let name = info?.actionName {
                    Text(L10n.fmt("系统需按修饰键（%@），可安全共用", String(describing: name)))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else {
                    Text(L10n.fmt("停留 %@ 唤出暗盒", String(describing: HoverDwell.label(settings.hoverDwellDelay))))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(
                        conflict
                            ? Color.orange.opacity(0.06)
                            : (enabled ? Paper.accent.opacity(0.11) : Color.primary.opacity(0.04))
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(
                        conflict
                            ? Color.orange.opacity(0.28)
                            : (enabled ? Paper.accent.opacity(0.65) : Color.primary.opacity(0.08)),
                        lineWidth: enabled ? 1.2 : 0.8
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(conflict)
    }
}
