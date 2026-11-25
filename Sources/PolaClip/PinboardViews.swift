import AppKit
import SwiftUI

// MARK: - Shelf strip (最近 | 常用 | 密钥 | custom | +)

/// The Paste-style shelf tabs in the tray header. Click a tab, press Tab /
/// ⇧Tab (or ⌘[ / ⌘]) to switch; drop a card on a tab to pin it there.
struct ShelfTabs: View {
    @ObservedObject var model: DrawerModel
    @ObservedObject var store: ClipStore
    @ObservedObject var pinboard: Pinboard

    var body: some View {
        ViewThatFits(in: .horizontal) {
            row
            ScrollView(.horizontal, showsIndicators: false) { row }
        }
        .help("Tab / ⇧Tab 或 ⌘[ / ⌘] 切换分组 · 把卡片拖到分组上即可收入常驻 · 右键卡片可收入或管理")
    }

    private var row: some View {
        HStack(spacing: 4) {
            tab(.recent, label: "最近", symbol: "clock", color: Paper.accent, count: nil)
            ForEach(pinboard.groups) { g in
                tab(.group(g.name), label: g.name, symbol: g.isSecretGroup ? "key.fill" : (g.isBuiltIn ? "star.fill" : "tag.fill"),
                    color: g.color, count: pinboard.count(in: g.name))
            }
            Button { model.beginNewGroup() } label: {
                Image(systemName: "plus")
                    .font(.system(size: 9.5, weight: .bold))
                    .frame(width: 20, height: 20)
                    .background(Circle().strokeBorder(Color.primary.opacity(0.2), style: StrokeStyle(lineWidth: 1, dash: [2.5, 2])))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("新建常驻分组（名称 + 颜色）")
        }
        .padding(.vertical, 2)
        .fixedSize()
    }

    @ViewBuilder
    private func tab(_ shelf: Shelf, label: String, symbol: String, color: Color, count: Int?) -> some View {
        let selected = model.shelf == shelf
        let targeted = shelf.groupName != nil && model.shelfDropTarget == shelf.groupName
        HStack(spacing: 3) {
            Image(systemName: symbol).font(.system(size: 8.5, weight: .bold))
                .foregroundStyle(selected ? Color.white : color)
            Text(label).font(.system(size: 11, weight: .semibold)).lineLimit(1)
            if let count, count > 0 {
                Text("\(count)").font(.system(size: 8.5, weight: .bold, design: .monospaced))
                    .opacity(selected ? 0.85 : 0.5)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .foregroundStyle(selected ? Color.white : Color.primary)
        .background(Capsule().fill(selected ? color : Color.primary.opacity(0.06)))
        .overlay(Capsule().strokeBorder(targeted ? color : .clear, lineWidth: 2))
        .scaleEffect(targeted ? 1.12 : 1)
        .animation(.spring(response: 0.25, dampingFraction: 0.6), value: targeted)
        .animation(.easeOut(duration: 0.15), value: selected)
        .contentShape(Capsule())
        .onTapGesture { model.selectShelf(shelf, store: store) }
        .onDrop(of: DrawerView.dropTypes, isTargeted: Binding(
            get: { targeted },
            set: { on in
                guard let name = shelf.groupName else { return }
                if on { model.shelfDropTarget = name } else if model.shelfDropTarget == name { model.shelfDropTarget = nil }
            })) { providers in
            guard let group = shelf.groupName else { return false }
            model.shelfDropTarget = nil
            if let id = model.draggingItemID, let item = model.item(id: id, store: store) {
                model.pinDirect(item, group: group)
                return true
            }
            return model.pinProviders(providers, group: group)
        }
    }
}

extension DrawerModel {
    /// Text dragged in from another app onto a group tab, or into a group shelf.
    @discardableResult
    func pinProviders(_ providers: [NSItemProvider], group: String) -> Bool {
        let texts = providers.filter { $0.canLoadObject(ofClass: NSString.self) && !$0.hasItemConformingToTypeIdentifier("public.file-url") }
        guard !texts.isEmpty else {
            onToast?("doc", "常驻分组只收文字、链接与密钥", nil)
            return false
        }
        for p in texts {
            _ = p.loadObject(ofClass: NSString.self) { [weak self] obj, _ in
                guard let s = obj as? String, !s.isEmpty else { return }
                DispatchQueue.main.async { self?.pinText(s, group: group) }
            }
        }
        return true
    }
}

// MARK: - The in-tray prompt

/// A compact prompt floating over the strip: readable title for a pin,
/// name + colour for a new group, a new label, or a manual entry.
struct PinPromptView: View {
    @ObservedObject var model: DrawerModel
    @ObservedObject var pinboard: Pinboard
    @FocusState private var focus: Field?

    enum Field { case title, text, name }

    private func bind<T>(_ kp: WritableKeyPath<PinPrompt, T>, _ fallback: T) -> Binding<T> {
        Binding(get: { model.pinPrompt?[keyPath: kp] ?? fallback },
                set: { v in model.pinPrompt?[keyPath: kp] = v; model.pinPrompt?.error = nil })
    }

    var body: some View {
        if let p = model.pinPrompt {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: icon(p.mode)).foregroundStyle(Paper.vermilion)
                    Text(heading(p)).font(.system(size: 12.5, weight: .semibold))
                    Spacer()
                    if let e = p.error { Text(e).font(.system(size: 10.5, weight: .medium)).foregroundStyle(.red) }
                }
                switch p.mode {
                case .newGroup:
                    HStack(spacing: 8) {
                        TextField("分组名（≤\(Pinboard.maxNameLength) 字）", text: bind(\.newGroupName, ""))
                            .textFieldStyle(.roundedBorder).focused($focus, equals: .name).frame(width: 170)
                        ColorChips(selection: bind(\.color, .amber))
                    }
                    if p.clip != nil {
                        TextField("卡片标签", text: bind(\.title, "")).textFieldStyle(.roundedBorder).focused($focus, equals: .title)
                    }
                case .manual:
                    HStack(spacing: 8) {
                        TextField("标签（可留空自动生成）", text: bind(\.title, "")).textFieldStyle(.roundedBorder)
                            .focused($focus, equals: .title).frame(width: 190)
                        GroupChips(pinboard: pinboard, selection: bind(\.groupName, Pinboard.commonGroupName))
                    }
                    if p.groupName == Pinboard.secretGroupName {
                        SecureField("密码 / Token（加密保存，复制带 Concealed 标记）", text: bind(\.text, ""))
                            .textFieldStyle(.roundedBorder).focused($focus, equals: .text)
                    } else {
                        TextField("内容", text: bind(\.text, "")).textFieldStyle(.roundedBorder).focused($focus, equals: .text)
                    }
                case .pin, .rename:
                    TextField("一眼能认出的标签", text: bind(\.title, ""))
                        .textFieldStyle(.roundedBorder).focused($focus, equals: .title)
                    if let clip = p.clip {
                        Text(preview(clip, group: p.groupName))
                            .font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                HStack {
                    Text("Return 确认 · Esc 取消").font(.system(size: 9.5)).foregroundStyle(.tertiary)
                    Spacer()
                    Button("取消") { model.pinPrompt = nil }.controlSize(.small)
                    Button(confirm(p.mode)) { model.commitPrompt() }
                        .controlSize(.small).buttonStyle(.borderedProminent).tint(Paper.vermilion)
                }
            }
            .padding(12)
            .frame(maxWidth: 440)
            .background(RoundedRectangle(cornerRadius: 14).fill(.regularMaterial))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.primary.opacity(0.12)))
            .shadow(color: .black.opacity(0.25), radius: 14, y: 6)
            .onAppear {
                switch p.mode {
                case .newGroup: focus = .name
                default: focus = .title
                }
            }
            .transition(.scale(scale: 0.96).combined(with: .opacity))
        }
    }

    private func icon(_ m: PinPrompt.Mode) -> String {
        switch m {
        case .pin: return "pin.fill"
        case .newGroup: return "folder.badge.plus"
        case .rename: return "character.cursor.ibeam"
        case .manual: return "plus.rectangle.on.rectangle"
        }
    }

    private func heading(_ p: PinPrompt) -> String {
        switch p.mode {
        case .pin: return "收入常驻分组 › \(p.groupName)"
        case .newGroup: return p.clip == nil ? "新建常驻分组" : "新建分组并收入"
        case .rename: return "重命名标签"
        case .manual: return "添加常驻条目"
        }
    }

    private func confirm(_ m: PinPrompt.Mode) -> String {
        switch m {
        case .pin: return "收入"
        case .newGroup: return "新建"
        case .rename: return "保存"
        case .manual: return "添加"
        }
    }

    private func preview(_ clip: ClipItem, group: String) -> String {
        let t = clip.text ?? ""
        return pinboard.isSecret(text: t, group: group) || clip.kind == .secret ? Secrets.conceal(t) : Secrets.mask(t).0
    }
}

struct ColorChips: View {
    @Binding var selection: PinColor
    var body: some View {
        HStack(spacing: 5) {
            ForEach(PinColor.allCases) { c in
                Circle().fill(c.color)
                    .frame(width: 15, height: 15)
                    .overlay(Circle().strokeBorder(Color.primary.opacity(selection == c ? 0.85 : 0), lineWidth: 2).padding(-3))
                    .contentShape(Circle())
                    .onTapGesture { selection = c }
                    .help(c.title)
            }
        }
        .padding(.horizontal, 3)
    }
}

struct GroupChips: View {
    @ObservedObject var pinboard: Pinboard
    @Binding var selection: String
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(pinboard.groups) { g in
                    let on = selection == g.name
                    Text(g.name).font(.system(size: 10.5, weight: .semibold))
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .foregroundStyle(on ? Color.white : Color.primary)
                        .background(Capsule().fill(on ? g.color : Color.primary.opacity(0.07)))
                        .contentShape(Capsule())
                        .onTapGesture { selection = g.name }
                }
            }
        }
    }
}

// MARK: - + 添加常驻条目

/// The dashed blank print at the head of every group shelf.
struct AddPinnedCard: View {
    let width: CGFloat
    let height: CGFloat
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: "plus").font(.system(size: 18, weight: .semibold))
            Text("添加常驻条目").font(.system(size: 11, weight: .semibold))
            if height > 110 {
                Text("标题 + 文字 / 密码").font(.system(size: 9.5)).foregroundStyle(.tertiary)
            }
        }
        .foregroundStyle(hovering ? Paper.vermilion : .secondary)
        .frame(width: width, height: height)
        .background(RoundedRectangle(cornerRadius: 3).fill(Color.primary.opacity(hovering ? 0.06 : 0.03)))
        .overlay(RoundedRectangle(cornerRadius: 3)
            .strokeBorder(hovering ? Paper.vermilion : Color.primary.opacity(0.25), style: StrokeStyle(lineWidth: 1.3, dash: [5, 4])))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(perform: action)
        .help("手动添加一条常驻内容（标题 + 文本或密码）")
        .animation(.easeOut(duration: 0.15), value: hovering)
    }
}

// MARK: - Right-click menus

struct CardPinMenu: View {
    @ObservedObject var item: ClipItem
    @ObservedObject var model: DrawerModel

    var body: some View {
        let pinboard = model.pinboard
        if item.isPinned {
            Button("重命名标签…") { model.beginRename(item) }
            Menu("移动到其他分组") {
                ForEach(pinboard.groups.filter { $0.name != item.pinGroup }) { g in
                    Button(g.name) { model.move(item, to: g.name) }
                }
            }
            if item.kind == .text {
                TextCopyMenuItems(item: item, model: model)
            } else {
                Button("复制原文") { model.copy(item) }
            }
            Divider()
            Button("移出常驻", role: .destructive) { model.unpin(item) }
        } else if DrawerModel.canPin(item) {
            Menu("收入常驻分组") {
                ForEach(pinboard.groups) { g in
                    Button(g.name) { model.beginPin(item, group: g.name) }
                }
                Divider()
                Button("新建分组…") { model.beginNewGroup(pending: item) }
            }
            if item.kind == .text {
                TextCopyMenuItems(item: item, model: model)
            } else {
                Button("复制") { model.copy(item) }
            }
        } else if item.kind == .text {
            TextCopyMenuItems(item: item, model: model)
        } else {
            Button("复制") { model.copy(item) }
        }
    }
}

/// The copy choices on a text card: the original formatting (when it was
/// copied with any), the bare text, and Markdown stripped to plain text.
struct TextCopyMenuItems: View {
    let item: ClipItem
    let model: DrawerModel

    var body: some View {
        if item.hasRichText {
            Button("复制原文（含原格式）") { model.copy(item, mode: .rich) }
        }
        Button("仅复制纯文字") { model.copy(item, mode: .plain) }
        if item.looksLikeMarkdown {
            Button("去 Markdown 标记复制（纯文本）") { model.copy(item, mode: .stripMarkdown) }
        }
    }
}

// MARK: - Settings → 隐私与分组

struct PinboardSettingsSection: View {
    @ObservedObject var pinboard: Pinboard
    @State private var newName = ""
    @State private var newColor: PinColor = .emerald
    @State private var groupError: String?
    @State private var addTitle = ""
    @State private var addText = ""
    @State private var addGroup = Pinboard.commonGroupName
    @State private var expanded: Set<String> = []

    var body: some View {
        Section {
            ForEach(pinboard.groups) { g in
                groupRow(g)
                if expanded.contains(g.name) {
                    ForEach(pinboard.items(in: g.name)) { item in
                        PinnedItemRow(pinboard: pinboard, item: item).padding(.leading, 22)
                    }
                }
            }
            HStack(spacing: 8) {
                TextField("", text: $newName, prompt: Text("新分组名"))
                    .textFieldStyle(.roundedBorder)
                    .labelsHidden()
                    .frame(width: 150)
                ColorChips(selection: $newColor)
                Spacer()
                if let groupError { Text(groupError).font(.caption).foregroundStyle(.red) }
                Button("新建分组") {
                    if pinboard.addGroup(name: newName, color: newColor) != nil {
                        newName = ""; groupError = nil
                    } else {
                        groupError = Pinboard.cleanName(newName).isEmpty ? "请输入名称" : "名称已存在"
                    }
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("添加常驻条目").font(.system(size: 12, weight: .semibold))
                HStack(spacing: 8) {
                    TextField("", text: $addTitle, prompt: Text("标签（可留空）"))
                        .textFieldStyle(.roundedBorder)
                        .labelsHidden()
                        .frame(width: 180)
                    Picker("", selection: $addGroup) {
                        ForEach(pinboard.groups) { Text($0.name).tag($0.name) }
                    }
                    .labelsHidden()
                    .frame(width: 120)
                    Spacer(minLength: 0)
                }
                HStack(spacing: 8) {
                    if addGroup == Pinboard.secretGroupName {
                        SecureField("", text: $addText, prompt: Text("密码 / Token"))
                            .textFieldStyle(.roundedBorder)
                            .labelsHidden()
                    } else {
                        TextField("", text: $addText, prompt: Text("文字或链接"))
                            .textFieldStyle(.roundedBorder)
                            .labelsHidden()
                    }
                    Button("添加") {
                        if pinboard.pin(text: addText, title: addTitle, group: addGroup) != nil {
                            addText = ""; addTitle = ""
                            expanded.insert(addGroup)
                        }
                    }
                    .disabled(addText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        } header: {
            Text("常驻分组（Pinboard）")
        } footer: {
            Text("常驻内容用 AES-GCM 加密保存在 ~/Library/Application Support/PolaClip（签名版密钥由系统钥匙串安全保护且不弹授权框，开发版回退 0600 文件），退出与重启后依然保留。「密钥」分组中的条目始终显示为未显影 CONFIDENTIAL，复制时带 Concealed 标记。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func groupRow(_ g: PinGroup) -> some View {
        HStack(spacing: 8) {
            Button {
                if expanded.contains(g.name) { expanded.remove(g.name) } else { expanded.insert(g.name) }
            } label: {
                Image(systemName: expanded.contains(g.name) ? "chevron.down" : "chevron.right")
                    .font(.system(size: 10, weight: .semibold)).frame(width: 14)
            }
            .buttonStyle(.plain)
            Menu {
                ForEach(PinColor.allCases) { c in
                    Button(c.title) { pinboard.recolorGroup(g.id, to: c) }
                }
            } label: {
                Circle().fill(g.color).frame(width: 12, height: 12)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            if g.isBuiltIn {
                Text(g.name)
                Text("内置").font(.caption2).padding(.horizontal, 5).padding(.vertical, 1)
                    .background(Capsule().fill(Color.primary.opacity(0.08)))
            } else {
                GroupNameField(pinboard: pinboard, group: g)
            }
            Spacer()
            Text("\(pinboard.count(in: g.name)) 条").font(.caption.monospaced()).foregroundStyle(.secondary)
            if !g.isBuiltIn {
                Button(role: .destructive) { pinboard.deleteGroup(g.id) } label: { Image(systemName: "trash") }
                    .buttonStyle(.borderless)
                    .help("删除分组（其中条目移回「常用」）")
            }
        }
    }
}

private struct GroupNameField: View {
    @ObservedObject var pinboard: Pinboard
    let group: PinGroup
    @State private var text = ""

    var body: some View {
        TextField("", text: $text, prompt: Text("分组名"))
            .textFieldStyle(.roundedBorder)
            .labelsHidden()
            .frame(width: 130)
            .onAppear { text = group.name }
            .onSubmit { if !pinboard.renameGroup(group.id, to: text) { text = group.name } }
    }
}

private struct PinnedItemRow: View {
    @ObservedObject var pinboard: Pinboard
    let item: PinnedItem
    @State private var title = ""

    var body: some View {
        HStack(spacing: 8) {
            TextField("", text: $title, prompt: Text("标签"))
                .textFieldStyle(.roundedBorder)
                .labelsHidden()
                .frame(width: 150)
                .onAppear { title = item.title }
                .onSubmit { if !pinboard.rename(item.id, title: title) { title = item.title } }
            Text(pinboard.isSecret(item) ? Secrets.conceal(item.text) : Secrets.mask(item.text).0)
                .font(.system(size: 10.5, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1)
            Spacer()
            Picker("", selection: Binding(get: { item.groupName }, set: { pinboard.move(item.id, to: $0) })) {
                ForEach(pinboard.groups) { Text($0.name).tag($0.name) }
            }
            .labelsHidden().frame(width: 96)
            Button(role: .destructive) { pinboard.remove(item.id) } label: { Image(systemName: "minus.circle") }
                .buttonStyle(.borderless)
        }
        .font(.system(size: 12))
    }
}
