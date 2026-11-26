import SwiftUI
import UIKit
import UniformTypeIdentifiers

// 常驻库 (Pinboard) UI — main app only. Cards, the 备注名 prompt, entry / group editors, and the two settings
// cards (「常驻库与密钥」 in 剪贴与隐私, 「常驻库 Vault」 in 高级与设备).
//
// Rule kept by every view here: a secret's value is never rendered. The dark CONFIDENTIAL card shows the 备注名,
// a fixed mask and 一键复制; the only way plaintext reaches the screen is the explicit, always-authenticated
// 显影 in the manage sheet.

extension Color {
    /// `#RRGGBB`; anything else is grey.
    init(pinHex hex: String) {
        let s = hex.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        guard s.count == 6, let v = UInt32(s, radix: 16) else { self = .gray; return }
        self = Color(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }
}

private extension View {
    /// The settings-card chassis used across QRPairingView.
    func pinSettingsCard(stroke: Color = PolaTheme.hairline) -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(PolaTheme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(stroke, lineWidth: 1))
    }

    func pinField() -> some View {
        padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(PolaTheme.paper, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(PolaTheme.hairline, lineWidth: 1))
    }
}

/// A clip (or a manual entry) waiting for its 备注名 before it goes into the pinboard.
struct PendingPin: Identifiable {
    let id = UUID()
    let text: String
    let source: String?
    var gid: String
    let suggestedTitle: String
}

// MARK: - Cards

/// Dark CONFIDENTIAL card: bold 备注名 on top, a fixed mask (no length, no prefix / suffix), and a visible
/// 一键复制 button. The secret itself is never drawn.
struct PinSecretCard: View {
    let item: PinItem
    let group: PinGroup?
    let copied: Bool
    let onCopy: () -> Void
    let onManage: () -> Void

    /// Fixed, so nothing about the value leaks — not even its length.
    static let mask = "••••••••"

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(alignment: .top, spacing: 10) {
                Text(item.title)
                    .font(.system(size: 19, weight: .heavy, design: .rounded))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityLabel("备注名 \(item.title)")

                Text("CONFIDENTIAL")
                    .font(.system(size: 9, weight: .black, design: .monospaced))
                    .tracking(1.4)
                    .foregroundStyle(PolaTheme.coral)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(PolaTheme.coral, lineWidth: 1.2))
                    .rotationEffect(.degrees(-3))
                    .accessibilityHidden(true)
            }

            HStack(spacing: 10) {
                Image(systemName: "lock.fill")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(PolaTheme.coral)
                Text(Self.mask)
                    .font(.system(size: 17, weight: .black, design: .monospaced))
                    .tracking(3)
                    .foregroundStyle(.white.opacity(0.82))
                    .accessibilityLabel("内容已隐藏")
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 11)
            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            HStack(spacing: 8) {
                Circle()
                    .fill(Color(pinHex: group?.color ?? PinPalette.vermilion))
                    .frame(width: 7, height: 7)
                Text(metaLine)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.55))
                    .lineLimit(1)

                Spacer(minLength: 4)

                Button(action: onManage) {
                    Image(systemName: "ellipsis")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white.opacity(0.75))
                        .frame(width: 32, height: 32)
                        .background(Color.white.opacity(0.09), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("管理「\(item.title)」")

                Button(action: onCopy) {
                    HStack(spacing: 6) {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc.fill")
                            .font(.caption.weight(.bold))
                        Text(copied ? "已复制" : "一键复制")
                            .font(.subheadline.weight(.heavy))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(PolaTheme.coral, in: Capsule())
                    .shadow(color: PolaTheme.coral.opacity(0.35), radius: 8, y: 3)
                }
                .buttonStyle(PolaroidPressStyle())
                .accessibilityLabel("一键复制「\(item.title)」")
            }
        }
        .padding(16)
        .background(
            LinearGradient(colors: [Color(red: 0.075, green: 0.075, blue: 0.08), Color(red: 0.13, green: 0.12, blue: 0.115)],
                           startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 15, style: .continuous)
        )
        .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).strokeBorder(PolaTheme.coral.opacity(0.32), lineWidth: 1))
        .shadow(color: .black.opacity(0.18), radius: 12, y: 5)
    }

    private var metaLine: String {
        let name = group?.name ?? PinboardStore.secretName
        if let src = item.src, !src.isEmpty { return "\(name) · 来自 \(src)" }
        return name
    }
}

/// Ordinary (non-secret) pinned entry on the Polaroid chassis: text in the well, title on the chin.
struct PinPlainCard: View {
    let item: PinItem
    let group: PinGroup?
    let copied: Bool
    let onCopy: () -> Void
    let onManage: () -> Void

    private var tint: Color { Color(pinHex: group?.color ?? PinPalette.cobalt) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: onCopy) {
                HStack(alignment: .top, spacing: 10) {
                    FilmPerforations(color: tint, count: 4)
                        .padding(.top, 4)
                    Text(item.text)
                        .font(.system(.callout, design: .monospaced))
                        .foregroundStyle(PolaTheme.ink)
                        .lineLimit(5)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(13)
                .background(PolaTheme.paper.opacity(0.55), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(PolaroidPressStyle())
            .padding(.top, 10)
            .padding(.horizontal, 10)
            .accessibilityLabel("复制「\(item.title)」")

            HStack(spacing: 8) {
                Image(systemName: "pin.fill")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(tint)
                Text(item.title)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(PolaTheme.ink)
                    .lineLimit(1)

                Spacer(minLength: 4)

                if copied {
                    Text("✓ COPIED")
                        .font(.system(size: 10, weight: .black, design: .monospaced))
                        .tracking(1.5)
                        .foregroundStyle(PolaTheme.coral)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(PolaTheme.coral, lineWidth: 1.4))
                        .rotationEffect(.degrees(-4))
                        .transition(.scale(scale: 1.7).combined(with: .opacity))
                } else {
                    PolaColorStripe(segmentWidth: 8, height: 2.5, spacing: 2)
                }

                Button(action: onManage) {
                    Image(systemName: "ellipsis")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("管理「\(item.title)」")

                Button(action: onCopy) {
                    Image(systemName: "doc.on.doc")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .accessibilityHidden(true)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
        }
        .background(PolaTheme.card, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).strokeBorder(tint.opacity(0.30), lineWidth: 1))
        .shadow(color: .black.opacity(0.08), radius: 12, y: 5)
    }
}

/// Compact banner for the feed: says why the pinboard is locked and points at the full recovery tools.
struct PinboardLockNotice: View {
    let reason: PinboardLockReason
    let onRetry: () -> Void
    let onOpenSettings: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "lock.trianglebadge.exclamationmark.fill")
                    .foregroundStyle(.red)
                VStack(alignment: .leading, spacing: 4) {
                    Text(reason.title)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(PolaTheme.ink)
                    Text(reason.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(spacing: 10) {
                Button("重试", action: onRetry)
                    .font(.caption.weight(.bold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(PolaTheme.paper, in: Capsule())
                    .foregroundStyle(PolaTheme.ink)
                    .buttonStyle(.plain)
                Button("恢复 / 导入备份…", action: onOpenSettings)
                    .font(.caption.weight(.bold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Color.red.opacity(0.12), in: Capsule())
                    .foregroundStyle(.red)
                    .buttonStyle(.plain)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.red.opacity(0.07), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.red.opacity(0.22), lineWidth: 1))
    }
}

// MARK: - 备注名 prompt

/// Shown whenever something is saved into 密钥 or is detected as a secret: asks for the remark that will be
/// displayed in clear on the card, pre-filled with a safe suggestion, and refuses one that carries the secret.
struct PinRemarkSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: PinboardStore
    let pending: PendingPin
    let onSaved: (PinItem) -> Void

    @State private var title: String
    @State private var gid: String
    @State private var failure: String?
    @FocusState private var focused: Bool

    init(store: PinboardStore, pending: PendingPin, onSaved: @escaping (PinItem) -> Void) {
        self.store = store
        self.pending = pending
        self.onSaved = onSaved
        _title = State(initialValue: pending.suggestedTitle)
        _gid = State(initialValue: pending.gid)
    }

    private var verdict: PinboardRemark.Verdict { PinboardRemark.validate(title, secret: pending.text) }
    private var previewTitle: String { if case .ok(let t) = verdict { return t } else { return "备注名" } }

    var body: some View {
        NavigationStack {
            ZStack {
                PolaTheme.paper.ignoresSafeArea()
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        PinSecretCard(
                            item: PinItem(id: "preview", rev: 0, by: "", gid: gid, title: previewTitle, text: "", secret: true,
                                          src: pending.source, cat: 0, ord: 0),
                            group: store.group(gid), copied: false, onCopy: {}, onManage: {}
                        )
                        .allowsHitTesting(false)

                        VStack(alignment: .leading, spacing: 8) {
                            Text("备注名")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.secondary)
                            TextField("例如：GitHub PAT、生产环境 API Key", text: $title)
                                .font(.body.weight(.semibold))
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .submitLabel(.done)
                                .focused($focused)
                                .onSubmit(save)
                                .pinField()

                            Label(PinboardRemark.warning, systemImage: "eye.fill")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(PolaTheme.ochre)

                            if let message = failure ?? verdict.message {
                                Label(message, systemImage: "exclamationmark.triangle.fill")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.red)
                            }
                        }

                        VStack(alignment: .leading, spacing: 8) {
                            Text("收入分组")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.secondary)
                            PinGroupPicker(store: store, selection: $gid)
                            Text("密钥内容只保存在本机加密常驻库里，卡片上始终遮罩；键盘扩展读不到。")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }

                        Button(action: save) {
                            Text("保存到常驻库")
                                .font(.headline.weight(.bold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 14)
                                .background(canSave ? PolaTheme.coral : PolaTheme.coral.opacity(0.35), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                .foregroundStyle(.white)
                        }
                        .buttonStyle(.plain)
                        .disabled(!canSave)
                    }
                    .padding(18)
                }
            }
            .navigationTitle("为密钥起个备注名")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
            }
            .onAppear { focused = true }
            .onChange(of: title) { _, _ in failure = nil }
        }
        .presentationDetents([.large])
    }

    private var canSave: Bool { if case .ok = verdict { return true } else { return false } }

    private func save() {
        guard case .ok(let clean) = verdict else { return }
        let outcome = store.pin(text: pending.text, title: clean, gid: gid, source: pending.source)
        if let item = outcome.item {
            onSaved(item)
            dismiss()
        } else {
            failure = outcome.errorMessage
        }
    }
}

/// Horizontal group chooser used by the prompts and editors.
struct PinGroupPicker: View {
    @ObservedObject var store: PinboardStore
    @Binding var selection: String

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(store.groups) { g in
                    let active = selection == g.id
                    Button {
                        selection = g.id
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: g.isSecretGroup ? "lock.fill" : "pin.fill")
                                .font(.caption2.weight(.semibold))
                            Text(g.name)
                                .font(.caption.weight(.semibold))
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(active ? Color(pinHex: g.color) : PolaTheme.card, in: Capsule())
                        .overlay(Capsule().strokeBorder(active ? Color.clear : PolaTheme.hairline, lineWidth: 1))
                        .foregroundStyle(active ? Color.white : PolaTheme.ink)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 2)
        }
    }
}

// MARK: - New entry

/// 手动添加: type or paste an entry straight into a group. Into 密钥 the value is typed in a SecureField and the
/// 备注名 is mandatory and guarded.
struct PinEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: PinboardStore
    let onSaved: (PinItem) -> Void

    @State private var gid: String
    @State private var title = ""
    @State private var text = ""
    @State private var failure: String?

    init(store: PinboardStore, gid: String, onSaved: @escaping (PinItem) -> Void) {
        self.store = store
        self.onSaved = onSaved
        _gid = State(initialValue: gid)
    }

    private var isSecret: Bool { store.isSecret(text: text, gid: gid) }
    private var hasText: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var remarkProblem: String? {
        guard isSecret, hasText else { return nil }
        return PinboardRemark.validate(title, secret: text).message
    }

    var body: some View {
        NavigationStack {
            ZStack {
                PolaTheme.paper.ignoresSafeArea()
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("分组").font(.caption.weight(.bold)).foregroundStyle(.secondary)
                            PinGroupPicker(store: store, selection: $gid)
                        }

                        VStack(alignment: .leading, spacing: 8) {
                            Text(isSecret ? "备注名（必填）" : "标题（可留空）")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.secondary)
                            TextField(isSecret ? "例如：GitHub PAT" : "留空则自动取首行 / 域名", text: $title)
                                .font(.body.weight(.semibold))
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .pinField()
                            if isSecret {
                                Label(PinboardRemark.warning, systemImage: "eye.fill")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(PolaTheme.ochre)
                            }
                        }

                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text(gid == PinboardIDs.secret ? "密钥值" : "内容")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Button {
                                    if let paste = UIPasteboard.general.string, !paste.isEmpty { text = paste }
                                } label: {
                                    Label("粘贴剪贴板", systemImage: "doc.on.clipboard")
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(PolaTheme.coral)
                                }
                                .buttonStyle(.plain)
                            }
                            if gid == PinboardIDs.secret {
                                SecureField("输入或粘贴密钥值（不会显示）", text: $text)
                                    .font(.system(.body, design: .monospaced))
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    .pinField()
                            } else {
                                TextEditor(text: $text)
                                    .font(.system(.callout, design: .monospaced))
                                    .frame(minHeight: 120, maxHeight: 220)
                                    .padding(8)
                                    .scrollContentBackground(.hidden)
                                    .background(PolaTheme.paper, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(PolaTheme.hairline, lineWidth: 1))
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                            }
                            if isSecret, gid != PinboardIDs.secret, hasText {
                                Label("内容被识别为密钥：保存后将以遮罩卡片显示", systemImage: "lock.shield.fill")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(PolaTheme.coral)
                            }
                        }

                        if let message = failure ?? remarkProblem {
                            Label(message, systemImage: "exclamationmark.triangle.fill")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.red)
                        }

                        Button(action: save) {
                            Text("保存到常驻库")
                                .font(.headline.weight(.bold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 14)
                                .background(canSave ? PolaTheme.coral : PolaTheme.coral.opacity(0.35), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                .foregroundStyle(.white)
                        }
                        .buttonStyle(.plain)
                        .disabled(!canSave)
                    }
                    .padding(18)
                }
                .scrollDismissesKeyboard(.interactively)
            }
            .navigationTitle("添加常驻条目")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
            }
            .onChange(of: title) { _, _ in failure = nil }
            .onChange(of: text) { _, _ in failure = nil }
        }
        .presentationDetents([.large])
    }

    private var canSave: Bool { hasText && remarkProblem == nil && !store.isLocked }

    private func save() {
        let outcome = store.pin(text: text, title: title, gid: gid, source: nil)
        if let item = outcome.item {
            onSaved(item)
            dismiss()
        } else {
            failure = outcome.errorMessage
        }
    }
}

// MARK: - Manage one entry

/// Rename, replace the value, move, 显影 (secrets, always re-authenticated) and delete (confirmed).
struct PinManageSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: PinboardStore
    @ObservedObject var access: PinboardAccess
    let onCopy: (PinItem) -> Void
    let onNotice: (String, Bool) -> Void

    @State private var itemID: String
    @State private var title = ""
    @State private var replacement = ""
    @State private var message: String?
    @State private var messageIsError = false
    @State private var revealed = false
    @State private var confirmDelete = false

    init(store: PinboardStore, access: PinboardAccess, itemID: String,
         onCopy: @escaping (PinItem) -> Void, onNotice: @escaping (String, Bool) -> Void) {
        self.store = store
        self.access = access
        self.onCopy = onCopy
        self.onNotice = onNotice
        _itemID = State(initialValue: itemID)
    }

    private var item: PinItem? { store.item(itemID) }

    var body: some View {
        NavigationStack {
            ZStack {
                PolaTheme.paper.ignoresSafeArea()
                if let item {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            preview(item)
                            renameSection(item)
                            valueSection(item)
                            moveSection(item)
                            if let message {
                                Label(message, systemImage: messageIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(messageIsError ? .red : PolaTheme.emerald)
                            }
                            Button(role: .destructive) {
                                confirmDelete = true
                            } label: {
                                Label("从常驻库删除", systemImage: "trash")
                                    .font(.subheadline.weight(.bold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 13)
                                    .background(Color.red.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                    .foregroundStyle(.red)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(18)
                    }
                    .scrollDismissesKeyboard(.interactively)
                } else {
                    Text("条目已不存在")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("管理常驻条目")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("完成") { dismiss() }.fontWeight(.semibold) }
            }
            .onAppear { title = item?.title ?? "" }
            .alert("删除「\(item?.title ?? "")」？", isPresented: $confirmDelete) {
                Button("删除", role: .destructive) {
                    let name = item?.title ?? ""
                    if store.remove(itemID) {
                        onNotice("已删除「\(name)」", false)
                        dismiss()
                    } else {
                        show("删除失败：常驻库已锁定或保存出错", error: true)
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text(item?.secret == true ? "这条密钥会从本机常驻库移除，无法撤销。" : "这条内容会从本机常驻库移除，无法撤销。")
            }
        }
        .presentationDetents([.large])
    }

    @ViewBuilder
    private func preview(_ item: PinItem) -> some View {
        if item.secret {
            if revealed {
                VStack(alignment: .leading, spacing: 8) {
                    Label("显影中 · 5 秒后自动隐藏", systemImage: "eye.fill")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(PolaTheme.coral)
                    Text(item.text)
                        .font(.system(.callout, design: .monospaced))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(16)
                .background(Color(red: 0.09, green: 0.09, blue: 0.095), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).strokeBorder(PolaTheme.coral.opacity(0.4), lineWidth: 1))
            } else {
                PinSecretCard(item: item, group: store.group(item.gid), copied: false,
                              onCopy: { onCopy(item) }, onManage: {})
            }
        } else {
            Text(item.text)
                .font(.system(.callout, design: .monospaced))
                .foregroundStyle(PolaTheme.ink)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(PolaTheme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(PolaTheme.hairline, lineWidth: 1))
        }
    }

    private func renameSection(_ item: PinItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(item.secret ? "备注名" : "标题").font(.caption.weight(.bold)).foregroundStyle(.secondary)
            HStack(spacing: 8) {
                TextField(item.secret ? "备注名" : "标题", text: $title)
                    .font(.body.weight(.semibold))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .pinField()
                Button("保存") {
                    let outcome = store.rename(itemID, title: title)
                    if let saved = outcome.item { title = saved.title; show("已更新", error: false) }
                    else { show(outcome.errorMessage ?? "保存失败", error: true) }
                }
                .font(.subheadline.weight(.bold))
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(PolaTheme.coral, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .foregroundStyle(.white)
                .buttonStyle(.plain)
            }
            if item.secret {
                Label(PinboardRemark.warning, systemImage: "eye.fill")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(PolaTheme.ochre)
            }
        }
    }

    private func valueSection(_ item: PinItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(item.secret ? "替换密钥值" : "修改内容").font(.caption.weight(.bold)).foregroundStyle(.secondary)
            HStack(spacing: 8) {
                Group {
                    if item.secret {
                        SecureField("输入新的密钥值（不会显示）", text: $replacement)
                    } else {
                        TextField("输入新的内容", text: $replacement, axis: .vertical)
                            .lineLimit(1...4)
                    }
                }
                .font(.system(.callout, design: .monospaced))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .pinField()

                Button("替换") {
                    let outcome = store.replaceText(itemID, text: replacement)
                    if outcome.item != nil { replacement = ""; revealed = false; show("内容已替换", error: false) }
                    else { show(outcome.errorMessage ?? "保存失败", error: true) }
                }
                .font(.subheadline.weight(.bold))
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(replacement.isEmpty ? PolaTheme.coral.opacity(0.35) : PolaTheme.coral, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .foregroundStyle(.white)
                .buttonStyle(.plain)
                .disabled(replacement.isEmpty)
            }
            if item.secret {
                Button {
                    reveal(item)
                } label: {
                    Label(revealed ? "正在显影…" : "显影 5 秒（每次都需验证）", systemImage: "eye")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(PolaTheme.ink.opacity(0.75))
                }
                .buttonStyle(.plain)
                .disabled(revealed)
            }
        }
    }

    private func moveSection(_ item: PinItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("所在分组").font(.caption.weight(.bold)).foregroundStyle(.secondary)
            PinGroupPicker(store: store, selection: Binding(
                get: { item.gid },
                set: { target in
                    let outcome = store.move(itemID, to: target)
                    if let moved = outcome.item {
                        itemID = moved.id          // an entry that becomes a secret gets a new id
                        title = moved.title
                        show("已移动到「\(store.group(moved.gid)?.name ?? "")」", error: false)
                    } else {
                        show(outcome.errorMessage ?? "移动失败", error: true)
                    }
                }
            ))
            if item.secret, item.gid != PinboardIDs.secret {
                Text("这条内容是密钥：移到其他分组后仍以遮罩卡片显示。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func show(_ text: String, error: Bool) {
        message = text
        messageIsError = error
    }

    private func reveal(_ item: PinItem) {
        Task {
            let result = await access.authorize(reason: "显影「\(item.title)」", fresh: true)
            guard result != .denied else { return }
            revealed = true
            try? await Task.sleep(for: .seconds(5))
            revealed = false
        }
    }
}

// MARK: - Group editor

struct PinGroupSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: PinboardStore
    /// nil = create a new group.
    let editing: PinGroup?
    let onDone: (PinGroup?) -> Void

    @State private var name: String
    @State private var color: String
    @State private var failure: String?
    @State private var confirmDelete = false

    init(store: PinboardStore, editing: PinGroup?, onDone: @escaping (PinGroup?) -> Void) {
        self.store = store
        self.editing = editing
        self.onDone = onDone
        _name = State(initialValue: editing?.name ?? "")
        _color = State(initialValue: editing?.color ?? PinPalette.all[4].hex)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                PolaTheme.paper.ignoresSafeArea()
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("分组名称（最多 \(PinboardStore.maxGroupNameLength) 字）").font(.caption.weight(.bold)).foregroundStyle(.secondary)
                        TextField("例如：工作、服务器", text: $name)
                            .font(.body.weight(.semibold))
                            .pinField()
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text("颜色").font(.caption.weight(.bold)).foregroundStyle(.secondary)
                        HStack(spacing: 12) {
                            ForEach(PinPalette.all, id: \.hex) { swatch in
                                Button {
                                    color = swatch.hex
                                } label: {
                                    Circle()
                                        .fill(Color(pinHex: swatch.hex))
                                        .frame(width: 30, height: 30)
                                        .overlay(Circle().strokeBorder(PolaTheme.ink, lineWidth: color == swatch.hex ? 2.5 : 0))
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(swatch.name)
                            }
                        }
                    }
                    if let failure {
                        Label(failure, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.red)
                    }
                    Button(action: save) {
                        Text(editing == nil ? "新建分组" : "保存")
                            .font(.headline.weight(.bold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(PolaTheme.coral, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)

                    if let editing, !editing.isBuiltIn {
                        Button(role: .destructive) {
                            confirmDelete = true
                        } label: {
                            Label("删除分组（条目移回「常用」）", systemImage: "trash")
                                .font(.subheadline.weight(.bold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 13)
                                .background(Color.red.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .foregroundStyle(.red)
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer()
                }
                .padding(18)
            }
            .navigationTitle(editing == nil ? "新建常驻分组" : "编辑分组")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
            }
            .alert("删除分组「\(editing?.name ?? "")」？", isPresented: $confirmDelete) {
                Button("删除分组", role: .destructive) {
                    if let editing, store.deleteGroup(editing.id) {
                        onDone(nil)
                        dismiss()
                    } else {
                        failure = "删除失败"
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("分组里的条目不会被删除，会移回「常用」。")
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func save() {
        if let editing {
            let renamed = PinboardStore.cleanGroupName(name) == editing.name || store.renameGroup(editing.id, to: name)
            guard renamed else { failure = "名称为空、已存在或是保留名称"; return }
            if color != editing.color { store.recolorGroup(editing.id, to: color) }
            onDone(store.group(editing.id))
            dismiss()
        } else if let created = store.addGroup(name: name, color: color) {
            onDone(created)
            dismiss()
        } else {
            failure = store.isLocked ? "常驻库已锁定" : "名称为空、已存在、是保留名称，或分组已达 \(PinboardStore.maxGroups) 个上限"
        }
    }
}

// MARK: - Settings: 常驻库与密钥 (剪贴与隐私)

private struct PinOptionRow: View {
    let title: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(selected ? PolaTheme.coral : Color.secondary.opacity(0.6))
                Text(title)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(PolaTheme.ink)
                Spacer(minLength: 0)
            }
            .padding(.vertical, 7)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// 复制密钥前的验证（每次 / 5 分钟内免验证 / 免验证）+ 保留策略（保留 / 每次启动清空 / 版本升级后清空）。
struct PinboardPrivacyCard: View {
    @ObservedObject var store: PinboardStore
    @ObservedObject var access: PinboardAccess
    @State private var pendingPolicy: PinboardRetentionPolicy?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("常驻库与密钥", systemImage: "lock.rectangle.stack.fill")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(PolaTheme.ink)

            VStack(alignment: .leading, spacing: 2) {
                Text("一键复制密钥前的验证")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
                ForEach(PinboardAuthMode.allCases) { mode in
                    PinOptionRow(title: mode.title, selected: access.mode == mode) { access.mode = mode }
                }
                Text(access.mode.detail)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text(authHint)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(access.capability == .none ? PolaTheme.ochre : .secondary)
            }

            Divider()

            VStack(alignment: .leading, spacing: 2) {
                Text("保留策略")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
                ForEach(PinboardRetentionPolicy.allCases) { policy in
                    PinOptionRow(title: policy.title, selected: store.retentionPolicy == policy) {
                        if policy == .keep { store.retentionPolicy = .keep } else if policy != store.retentionPolicy { pendingPolicy = policy }
                    }
                }
                Text(store.retentionPolicy.detail)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                if store.retentionPolicy != .keep {
                    Text("自动清空无法恢复；需要长期保留的条目请先在「高级与设备」导出 .pcvault 加密备份。")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(PolaTheme.ochre)
                }
            }
        }
        .pinSettingsCard()
        .alert("改为「\(pendingPolicy?.title ?? "")」？", isPresented: Binding(get: { pendingPolicy != nil }, set: { if !$0 { pendingPolicy = nil } })) {
            Button("确认更改", role: .destructive) {
                if let pendingPolicy { store.retentionPolicy = pendingPolicy }
                pendingPolicy = nil
            }
            Button("取消", role: .cancel) { pendingPolicy = nil }
        } message: {
            Text((pendingPolicy?.detail ?? "") + "\n被清空的内容无法恢复。当前这次运行不受影响，从下次启动起生效。")
        }
    }

    private var authHint: String {
        switch access.capability {
        case .biometrics: return "本机验证方式：\(access.methodName)（失败时可用锁屏密码）"
        case .passcodeOnly: return "本机未启用 Face ID / Touch ID，将使用锁屏密码验证"
        case .none: return "本机没有设置锁屏密码，无法验证：复制密钥将直接进行。建议先在系统设置里开启密码。"
        }
    }
}

// MARK: - Settings: 常驻库 Vault (高级与设备)

struct PcvaultDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.pcvault] }
    var data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

/// Passphrase entry for export (typed twice) and import. `action` returns an error message, or nil on success.
private struct PcvaultPassphraseSheet: View {
    enum Mode { case export, restore }

    @Environment(\.dismiss) private var dismiss
    let mode: Mode
    let action: (String) async -> String?

    @State private var passphrase = ""
    @State private var again = ""
    @State private var busy = false
    @State private var failure: String?

    private var problem: String? {
        if passphrase.isEmpty { return nil }
        guard mode == .export else { return nil }
        if passphrase.count < PinboardBackup.minPassphraseLength { return "口令至少 \(PinboardBackup.minPassphraseLength) 个字符" }
        if !again.isEmpty, again != passphrase { return "两次输入不一致" }
        return nil
    }

    private var ready: Bool {
        guard !busy, !passphrase.isEmpty else { return false }
        return mode == .restore || (passphrase.count >= PinboardBackup.minPassphraseLength && passphrase == again)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                PolaTheme.paper.ignoresSafeArea()
                VStack(alignment: .leading, spacing: 14) {
                    Text(mode == .export
                         ? "备份会用这个口令加密（PBKDF2-HMAC-SHA256 60 万轮 + AES-256-GCM）。口令不会被保存，忘记后无法找回。"
                         : "输入导出这份 .pcvault 时设置的口令。导入只会新增或更新条目，不会删除本机已有内容。")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    SecureField(mode == .export ? "设置备份口令（至少 \(PinboardBackup.minPassphraseLength) 位）" : "备份口令", text: $passphrase)
                        .textContentType(mode == .export ? .newPassword : .password)
                        .pinField()
                    if mode == .export {
                        SecureField("再输入一次", text: $again)
                            .textContentType(.newPassword)
                            .pinField()
                    }

                    if let message = failure ?? problem {
                        Label(message, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.red)
                    }

                    Button {
                        run()
                    } label: {
                        HStack(spacing: 8) {
                            if busy { ProgressView().tint(.white) }
                            Text(busy ? "正在处理…" : (mode == .export ? "加密并导出" : "解密并导入"))
                                .font(.headline.weight(.bold))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(ready ? PolaTheme.coral : PolaTheme.coral.opacity(0.35), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                    .disabled(!ready)

                    Spacer()
                }
                .padding(18)
            }
            .navigationTitle(mode == .export ? "导出 .pcvault 加密备份" : "导入 .pcvault 加密备份")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(busy) }
            }
            .onChange(of: passphrase) { _, _ in failure = nil }
            .interactiveDismissDisabled(busy)
        }
        .presentationDetents([.medium, .large])
    }

    private func run() {
        busy = true
        failure = nil
        let secret = passphrase
        Task {
            let error = await action(secret)
            busy = false
            if let error { failure = error } else { dismiss() }
        }
    }
}

/// Lock banner (when locked) + content-free diagnostics + `.pcvault` export / import + restore from the rolling
/// backups + 安全擦除本机常驻库.
struct PinboardVaultCard: View {
    @ObservedObject var store: PinboardStore
    @EnvironmentObject private var access: PinboardAccess

    @State private var backups: [PinboardBackupInfo] = []
    @State private var status: String?
    @State private var statusIsError = false
    @State private var showExportPassphrase = false
    @State private var showImportPassphrase = false
    @State private var showExporter = false
    @State private var showImporter = false
    @State private var exportDocument: PcvaultDocument?
    @State private var importData: Data?
    @State private var confirmErase = false
    @State private var confirmFresh = false
    @State private var restoreSlot: PinboardBackupInfo?
    @State private var pendingImport: PinboardSnapshot?
    @State private var includeSecrets = false

    private static let maxImportBytes = 96 * 1024 * 1024

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("常驻库 Vault（仅本机）", systemImage: "externaldrive.fill.badge.checkmark")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(PolaTheme.ink)
                Spacer()
                Text(store.isLocked ? "已锁定" : "AES-256-GCM")
                    .font(.caption2.weight(.bold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background((store.isLocked ? Color.red : PolaTheme.emerald).opacity(0.13), in: Capsule())
                    .foregroundStyle(store.isLocked ? .red : PolaTheme.emerald)
            }

            if let reason = store.lockReason { lockBanner(reason) }

            if let notice = store.launchNotice {
                Label(notice, systemImage: "flame.fill")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(PolaTheme.ochre)
            }

            diagnostics

            HStack(spacing: 10) {
                actionButton("导出 .pcvault", icon: "square.and.arrow.up", enabled: !store.isLocked && !store.isEmpty) {
                    showExportPassphrase = true
                }
                actionButton("导入 .pcvault", icon: "square.and.arrow.down", enabled: true) {
                    showImporter = true
                }
            }

            if !store.isLocked, !backups.isEmpty {
                Menu {
                    ForEach(backups) { b in
                        Button(backupLabel(b)) { restoreSlot = b }.disabled(b.itemCount == nil)
                    }
                } label: {
                    Label("从本机滚动备份恢复（\(backups.count) 份）", systemImage: "clock.arrow.circlepath")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(PolaTheme.ink.opacity(0.8))
                }
            }

            if let status {
                Label(status, systemImage: statusIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(statusIsError ? .red : PolaTheme.emerald)
            }

            Text("常驻库只存在主 App 沙盒里（不进 App Group、不进 iCloud / 电脑备份），密钥在本机 Keychain 且不随备份迁移。换机或重装前请先导出 .pcvault。")
                .font(.caption2)
                .foregroundStyle(.secondary)

            Divider()

            Button {
                confirmErase = true
            } label: {
                Label("安全擦除本机常驻库", systemImage: "flame")
                    .font(.subheadline.weight(.bold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(Color.red.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .foregroundStyle(.red)
            }
            .buttonStyle(.plain)
        }
        .pinSettingsCard(stroke: store.isLocked ? Color.red.opacity(0.35) : PolaTheme.hairline)
        .onAppear(perform: refresh)
        .onChange(of: store.lastSaved) { _, _ in refresh() }
        .onChange(of: store.isLocked) { _, _ in refresh() }
        .sheet(isPresented: $showExportPassphrase, onDismiss: { if exportDocument != nil { showExporter = true } }) {
            VStack {
                Toggle("备份中包含密钥", isOn: $includeSecrets).padding()
                PcvaultPassphraseSheet(mode: .export) { passphrase in await export(passphrase) }
            }
        }
        .sheet(isPresented: $showImportPassphrase, onDismiss: { importData = nil }) {
            PcvaultPassphraseSheet(mode: .restore) { passphrase in await restore(passphrase) }
        }
        .fileExporter(isPresented: $showExporter, document: exportDocument, contentType: .pcvault,
                      defaultFilename: PinboardBackup.suggestedFileName()) { result in
            exportDocument = nil
            switch result {
            case .success: show("已导出加密备份。请把文件和口令分开保管。", error: false)
            case .failure(let error): show("导出失败：\(error.localizedDescription)", error: true)
            }
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.pcvault, .json, .data]) { result in
            pick(result)
        }
        .alert("用备份替换常驻库？", isPresented: Binding(get: { pendingImport != nil }, set: { if !$0 { pendingImport = nil } }), presenting: pendingImport) { snapshot in
            Button("确认恢复", role: .destructive) { applyImport(snapshot) }
            Button("取消", role: .cancel) {}
        } message: { snapshot in
            let count = store.importPreview(snapshot)
            Text("将恢复 \(count.restore) 条记录、删除 \(count.delete) 条本机记录。" + (store.syncDeviceID().isEmpty ? "" : "删除会同步到其他设备。"))
        }
        .alert("安全擦除本机常驻库？", isPresented: $confirmErase) {
            Button("擦除", role: .destructive) {
                let done = store.secureErase()
                show(done ? "已擦除本机常驻库并销毁密钥" : "擦除未完成，请重试", error: !done)
                refresh()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将删除本机的常驻库文件、全部滚动备份和改名保留的旧库，并销毁 Keychain 里的库密钥。闪存无法保证物理覆写，但密钥销毁后残留密文不可解。此操作无法撤销；其他设备上的内容不受影响。")
        }
        .alert("新建空库？", isPresented: $confirmFresh) {
            Button("改名保留旧库并新建", role: .destructive) {
                if let error = store.startFresh() { show(error, error: true) } else { show("已新建空库，旧库文件已改名保留", error: false) }
                refresh()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("读不出的旧库文件不会被删除，只会改名保留在本机（以后拿回密钥仍可恢复）。新建后常驻库从空开始。")
        }
        .alert("恢复这份备份？", isPresented: Binding(get: { restoreSlot != nil }, set: { if !$0 { restoreSlot = nil } }), presenting: restoreSlot) { b in
            Button("恢复") {
                if let error = store.restoreBackup(b.slot) { show(error, error: true) } else { show("已从备份恢复 \(b.itemCount ?? 0) 条", error: false) }
                restoreSlot = nil
                refresh()
            }
            Button("取消", role: .cancel) { restoreSlot = nil }
        } message: { b in
            Text("将用「\(backupLabel(b))」替换当前常驻库。当前库文件会改名保留，不会被删除。")
        }
    }

    private func lockBanner(_ reason: PinboardLockReason) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "lock.trianglebadge.exclamationmark.fill")
                    .foregroundStyle(.red)
                VStack(alignment: .leading, spacing: 3) {
                    Text(reason.title)
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(PolaTheme.ink)
                    Text(reason.detail)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(spacing: 8) {
                bannerButton("重试") {
                    store.retry()
                    show(store.isLocked ? "仍然读不出，原文件未改动" : "已解锁", error: store.isLocked)
                }
                Menu {
                    if backups.isEmpty { Text("本机没有滚动备份") }
                    ForEach(backups) { b in
                        Button(backupLabel(b)) { restoreSlot = b }.disabled(b.itemCount == nil)
                    }
                } label: {
                    Text("从备份恢复")
                        .font(.caption.weight(.bold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(PolaTheme.card, in: Capsule())
                        .foregroundStyle(PolaTheme.ink)
                }
                bannerButton("导入加密备份") { showImporter = true }
            }
            Button("新建空库（旧库改名保留）") { confirmFresh = true }
                .font(.caption.weight(.bold))
                .foregroundStyle(.red)
                .buttonStyle(.plain)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.red.opacity(0.07), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.red.opacity(0.22), lineWidth: 1))
    }

    private var diagnostics: some View {
        let d = store.diagnostics
        return VStack(alignment: .leading, spacing: 4) {
            Text(d.line())
                .font(.system(.caption2, design: .monospaced))
                .foregroundStyle(PolaTheme.ink)
                .fixedSize(horizontal: false, vertical: true)
            Text("密钥位置：\(d.keyLocation)" + (store.lockReason.map { " · 锁定原因：\($0.code)" } ?? ""))
                .font(.system(.caption2, design: .monospaced))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(PolaTheme.paper, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private func actionButton(_ title: String, icon: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.caption.weight(.bold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 11)
                .background(PolaTheme.paper, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(PolaTheme.hairline, lineWidth: 1))
                .foregroundStyle(enabled ? PolaTheme.ink : Color.secondary.opacity(0.6))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }

    private func bannerButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(.caption.weight(.bold))
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(PolaTheme.card, in: Capsule())
            .foregroundStyle(PolaTheme.ink)
            .buttonStyle(.plain)
    }

    private func backupLabel(_ b: PinboardBackupInfo) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M 月 d 日 HH:mm"
        let count = b.itemCount.map { "\($0) 条" } ?? "当前密钥打不开"
        return "备份 \(b.slot) · \(f.string(from: b.date)) · \(count)"
    }

    private func refresh() { backups = store.availableBackups() }

    private func show(_ text: String, error: Bool) {
        status = text
        statusIsError = error
    }

    // The KDF (600,000 rounds) runs off the main actor; only the plain snapshot crosses.

    private func export(_ passphrase: String) async -> String? {
        if includeSecrets, await access.authorize(reason: "导出常驻库密钥", fresh: true) != .authorized { return "未通过身份验证" }
        guard var snapshot = store.exportSnapshot() else { return "常驻库已锁定，无法导出" }
        snapshot.backupScopes = includeSecrets ? ["c", "k"] : ["c"]
        let export = snapshot
        let sealed = await Task.detached(priority: .userInitiated) { () -> Result<Data, PinboardBackupError> in
            do { return .success(try PinboardBackup.seal(export, passphrase: passphrase)) }
            catch let error as PinboardBackupError { return .failure(error) }
            catch { return .failure(.unsupported("seal")) }
        }.value
        switch sealed {
        case .success(let data):
            exportDocument = PcvaultDocument(data: data)
            return nil
        case .failure(let error):
            return error.message
        }
    }

    private func pick(_ result: Result<URL, Error>) {
        switch result {
        case .failure(let error):
            show("无法打开文件：\(error.localizedDescription)", error: true)
        case .success(let url):
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard let bytes = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, (1...Self.maxImportBytes).contains(bytes),
                  let data = try? Data(contentsOf: url, options: .mappedIfSafe), !data.isEmpty, data.count <= Self.maxImportBytes else {
                show("无法读取这个文件，或文件过大", error: true)
                return
            }
            importData = data
            // Present after the document picker has finished dismissing.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { showImportPassphrase = true }
        }
    }

    private func restore(_ passphrase: String) async -> String? {
        guard let data = importData else { return "没有选中的备份文件" }
        let opened = await Task.detached(priority: .userInitiated) { () -> Result<PinboardSnapshot, PinboardBackupError> in
            do { return .success(try PinboardBackup.open(data, passphrase: passphrase)) }
            catch let error as PinboardBackupError { return .failure(error) }
            catch { return .failure(.unreadableContents) }
        }.value
        switch opened {
        case .failure(let error):
            return error.message
        case .success(let snapshot):
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { pendingImport = snapshot }
            return nil
        }
    }

    private func applyImport(_ snapshot: PinboardSnapshot) {
        switch store.applyImport(snapshot) {
        case .success(let summary): show(summary.message, error: false); refresh()
        case .failure(let reason): show("导入未完成：\(reason.title)", error: true)
        }
    }
}
