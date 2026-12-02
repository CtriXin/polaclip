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
        .help(L10n.tr("Tab / ⇧Tab 或 ⌘[ / ⌘] 切换分组 · 把卡片拖到分组上即可收入常驻 · 右键卡片可收入或管理"))
    }

    private var row: some View {
        HStack(spacing: 4) {
            tab(.recent, label: L10n.tr("最近"), symbol: "clock", color: Paper.accent, count: nil)
            ForEach(pinboard.groups) { g in
                tab(.group(g.name), label: L10n.pinGroup(g.name), symbol: g.isSecretGroup ? "key.fill" : (g.isBuiltIn ? "star.fill" : "tag.fill"),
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
            .help(L10n.tr("新建常驻分组（名称 + 颜色）"))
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
            onToast?("doc", L10n.tr("常驻分组只收文字、链接与密钥"), nil)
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
                        TextField(L10n.fmt("分组名（≤%@ 字）", String(describing: Pinboard.maxNameLength)), text: bind(\.newGroupName, ""))
                            .textFieldStyle(.roundedBorder).focused($focus, equals: .name).frame(width: 170)
                        ColorChips(selection: bind(\.color, .amber))
                    }
                    if p.clip != nil {
                        TextField(L10n.tr("卡片标签"), text: bind(\.title, "")).textFieldStyle(.roundedBorder).focused($focus, equals: .title)
                    }
                case .manual:
                    HStack(spacing: 8) {
                        TextField(L10n.tr("标签（可留空自动生成）"), text: bind(\.title, "")).textFieldStyle(.roundedBorder)
                            .focused($focus, equals: .title).frame(width: 190)
                        GroupChips(pinboard: pinboard, selection: bind(\.groupName, Pinboard.commonGroupName))
                    }
                    if p.groupName == Pinboard.secretGroupName {
                        SecureField(L10n.tr("密码 / Token（加密保存，复制带 Concealed 标记）"), text: bind(\.text, ""))
                            .textFieldStyle(.roundedBorder).focused($focus, equals: .text)
                    } else {
                        TextField(L10n.tr("内容"), text: bind(\.text, "")).textFieldStyle(.roundedBorder).focused($focus, equals: .text)
                    }
                case .pin, .rename:
                    TextField(L10n.tr("一眼能认出的标签"), text: bind(\.title, ""))
                        .textFieldStyle(.roundedBorder).focused($focus, equals: .title)
                    if let clip = p.clip {
                        Text(preview(clip, group: p.groupName))
                            .font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                if isSecretPrompt(p) {
                    Label(L10n.tr("备注名会明文显示，请勿使用密钥本体"), systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 10.5, weight: .medium)).foregroundStyle(.orange)
                }
                HStack {
                    Text(p.alreadyPinned ? L10n.tr("已安全收入 · Return 保存备注 · Esc 保持默认") : L10n.tr("Return 确认 · Esc 取消"))
                        .font(.system(size: 10)).foregroundStyle(.secondary)
                    Spacer()
                    Button(p.alreadyPinned ? L10n.tr("保持默认") : L10n.tr("取消")) { model.pinPrompt = nil }
                    Button(confirm(p)) { model.commitPrompt() }
                        .buttonStyle(.borderedProminent).tint(Paper.vermilion)
                }
            }
            .padding(14)
            .frame(maxWidth: 440)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color(nsColor: .windowBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Paper.vermilion.opacity(0.32), lineWidth: 1.1)
            )
            .shadow(color: .black.opacity(0.32), radius: 18, y: 8)
            .controlSize(.regular)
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
        case .pin: return L10n.fmt("收入常驻分组 › %@", String(describing: p.groupName))
        case .newGroup: return p.clip == nil ? L10n.tr("新建常驻分组") : L10n.tr("新建分组并收入")
        case .rename: return p.alreadyPinned ? L10n.fmt("已收入「%@」· 可修改备注名", String(describing: p.groupName)) : L10n.tr("重命名标签")
        case .manual: return L10n.tr("添加常驻条目")
        }
    }

    private func confirm(_ p: PinPrompt) -> String {
        switch p.mode {
        case .pin: return L10n.tr("收入")
        case .newGroup: return L10n.tr("新建")
        case .rename: return p.alreadyPinned ? L10n.tr("保存备注") : L10n.tr("保存")
        case .manual: return L10n.tr("添加")
        }
    }

    private func preview(_ clip: ClipItem, group: String) -> String {
        let t = clip.text ?? ""
        return pinboard.isSecret(text: t, group: group) || clip.kind == .secret ? Secrets.conceal(t) : Secrets.mask(t).0
    }

    /// A prompt whose body will live (or already lives) as a secret: the
    /// 密钥 group or anything the detector flags.
    private func isSecretPrompt(_ p: PinPrompt) -> Bool {
        switch p.mode {
        case .pin, .rename:
            guard let clip = p.clip else { return p.groupName == Pinboard.secretGroupName }
            return clip.kind == .secret || pinboard.isSecret(text: clip.text ?? "", group: p.groupName)
        case .manual:
            return pinboard.isSecret(text: p.text, group: p.groupName)
        case .newGroup:
            return false
        }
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

// MARK: - Temporary Line-by-Line Secret Inspector (zero 「最近」 pollution)

struct SecretLine: Identifiable, Equatable {
    let id: Int
    let label: String?
    let rawLine: String
    /// Extracted value for `Key: Value` / `Key=Value` lines; equals `rawLine` otherwise.
    let copyValue: String
}

enum SecretLineParser {
    /// Splits a multi-line secret or credential block into copyable lines, intelligently:
    /// 1) splitting tab-separated spreadsheet rows (`\t`) and wide multi-space columns,
    /// 2) peeling embedded URLs (`http://` / `https://` / `ssh://`) onto their own line,
    /// 3) splitting compact single-line ASCII credential tuples (`user P@ssw0rd!`) into separate lines,
    /// 4) extracting `Value` from short `Key: Value` / `Key：Value` / `Key=Value` pairs while
    ///    leaving normal prose paragraphs and URLs intact.
    static func parse(_ text: String) -> [SecretLine] {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let baseLines = normalized
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        var expanded: [String] = []
        for raw in baseLines {
            expanded.append(contentsOf: expandLine(raw))
        }
        return expanded.enumerated().map { idx, line in
            if let (k, v) = splitKeyValue(line) {
                return SecretLine(id: idx, label: k, rawLine: line, copyValue: v)
            }
            return SecretLine(id: idx, label: nil, rawLine: line, copyValue: line)
        }
    }

    private static func expandLine(_ line: String) -> [String] {
        // 1) Spreadsheet / table cells separated by TAB (`\t`) always split cleanly.
        if line.contains("\t") {
            let cells = line
                .components(separatedBy: "\t")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            if cells.count > 1 {
                return cells.flatMap { expandChunk($0) }
            }
        }
        return expandChunk(line)
    }

    private static func expandChunk(_ chunk: String) -> [String] {
        let trimmed = chunk.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return [] }

        // Keep explicit `Key: Value` pairs intact unless the chunk also has multi-space columns.
        if splitKeyValue(trimmed) != nil && !trimmed.contains("  ") {
            return [trimmed]
        }

        // Do not shatter Chinese/Markdown prose sentences.
        let hasProsePunctuation = trimmed.contains { "，。！？；（）【】《》".contains($0) }
        if hasProsePunctuation {
            return [trimmed]
        }

        // 2) Split wide multi-space tabular columns (`  +`) on compact non-prose lines.
        if trimmed.count <= 260, trimmed.contains("  ") {
            let cols = trimmed
                .replacingOccurrences(of: "\\s{2,}", with: "\t", options: .regularExpression)
                .components(separatedBy: "\t")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            if cols.count > 1 {
                return cols.flatMap { expandChunk($0) }
            }
        }

        // 3) Peel embedded URLs (`http://`, `https://`, `ssh://`) preceded by whitespace onto their own row.
        if !trimmed.contains("](http"),
           let urlRange = trimmed.range(of: "\\s+(https?|ssh)://\\S+", options: [.regularExpression, .caseInsensitive]) {
            let before = String(trimmed[..<urlRange.lowerBound]).trimmingCharacters(in: .whitespaces)
            let urlAndAfter = String(trimmed[urlRange.lowerBound...]).trimmingCharacters(in: .whitespaces)
            if !before.isEmpty {
                let parts = urlAndAfter.split(maxSplits: 1, whereSeparator: { $0.isWhitespace })
                let urlToken = String(parts[0])
                let after = parts.count > 1 ? String(parts[1]).trimmingCharacters(in: .whitespaces) : ""
                var out = expandChunk(before)
                out.append(urlToken)
                if !after.isEmpty {
                    out.append(contentsOf: expandChunk(after))
                }
                return out
            }
        }

        // 4) Split compact 2–3 token ASCII credential tuples (e.g. `username P@ssw0rd!9` or `LDAP user P@ss9!`)
        //    only when at least one token clearly looks like a high-entropy password/token.
        if splitKeyValue(trimmed) == nil {
            let tokens = trimmed.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            if (2...3).contains(tokens.count),
               tokens.allSatisfy({ isCompactCredentialToken($0) }),
               tokens.contains(where: { isLikelySecretToken($0) }) {
                return tokens
            }
        }

        return [trimmed]
    }

    private static func isCompactCredentialToken(_ s: String) -> Bool {
        guard (2...72).contains(s.count) else { return false }
        if s.hasSuffix(".") || s.hasSuffix(",") || s.hasSuffix(";") || s.hasSuffix("?") { return false }
        return s.unicodeScalars.allSatisfy { $0.isASCII && $0.value >= 33 && $0.value <= 126 }
    }

    private static func isLikelySecretToken(_ s: String) -> Bool {
        guard s.count >= 7 else { return false }
        let lower = s.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("ssh://") {
            return false
        }
        var hasLower = false, hasUpper = false, hasDigit = false, hasSymbol = false
        for ch in s.unicodeScalars {
            if CharacterSet.lowercaseLetters.contains(ch) { hasLower = true }
            else if CharacterSet.uppercaseLetters.contains(ch) { hasUpper = true }
            else if CharacterSet.decimalDigits.contains(ch) { hasDigit = true }
            else { hasSymbol = true }
        }
        let classes = [hasLower, hasUpper, hasDigit, hasSymbol].filter { $0 }.count
        return classes >= 3 || (s.count >= 12 && hasDigit && (hasLower || hasUpper) && hasSymbol)
    }

    private static func splitKeyValue(_ line: String) -> (String, String)? {
        let lower = line.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("ssh://") {
            return nil
        }
        let separators: [Character] = [":", "：", "="]
        for sep in separators {
            guard let range = line.firstIndex(of: sep) else { continue }
            let key = String(line[..<range]).trimmingCharacters(in: .whitespaces)
            let val = String(line[line.index(after: range)...]).trimmingCharacters(in: .whitespaces)
            if !key.isEmpty && key.count <= 24 && !val.isEmpty && !val.hasPrefix("//") {
                return (key, val)
            }
        }
        return nil
    }
}

/// Temporary floating plaintext inspector for secret/multi-line cards inside the tray.
/// Every copy (1-click per-line button OR manual mouse-highlight `⌘C`) is marked Concealed +
/// Transient and suppressed from 「最近」 capture, with 60 s auto-wipe and 30 s auto-dismiss.
struct SecretInspectorOverlay: View {
    let item: ClipItem
    @ObservedObject var model: DrawerModel
    @State private var copiedLineID: Int?
    @State private var copiedAll = false
    @State private var autoCloseWork: DispatchWorkItem?

    private var lines: [SecretLine] {
        SecretLineParser.parse(item.text ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: item.isEffectiveSecret ? "key.fill" : "doc.text.magnifyingglass")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Paper.vermilion)
                Text(item.title ?? (item.isEffectiveSecret ? L10n.tr("临时明文检视") : L10n.tr("逐行查看")))
                    .font(.system(size: 12.5, weight: .bold))
                    .lineLimit(1)
                Text(L10n.tr("复制不入「最近」"))
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(Paper.vermilion)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Capsule().fill(Paper.vermilion.opacity(0.12)))
                Spacer(minLength: 4)
                if let otp = Secrets.extractOTP(item.text ?? "") {
                    Button(L10n.tr("复制验证码")) { copyField(otp, lineID: -2) }
                        .controlSize(.small)
                        .buttonStyle(.borderedProminent)
                        .tint(Paper.vermilion)
                } else if let value = Secrets.extractSecretValue(item.text ?? "") {
                    Button(L10n.tr("仅复制密文")) { copyField(value, lineID: -2) }
                        .controlSize(.small)
                        .buttonStyle(.borderedProminent)
                        .tint(Paper.vermilion)
                }
                if item.isEffectiveSecret {
                    Button {
                        model.markNotSecret(item)
                        model.closeSecretInspector()
                    } label: {
                        Label(L10n.tr("这不是密钥"), systemImage: "eye")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .controlSize(.small)
                    .help(L10n.tr("解除密文保护，转为普通文本卡片显示原文"))
                }
                Button(copiedAll ? L10n.tr("已复制全部 ✓") : L10n.tr("复制全部")) {
                    copyField(item.text ?? "", lineID: -1)
                }
                .controlSize(.small)
                Button { model.closeSecretInspector() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: 20)
                        .background(Circle().fill(Color.primary.opacity(0.08)))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(L10n.tr("关闭并恢复密文封存 (Esc)"))
            }

            Divider().opacity(0.6)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(lines) { line in
                        HStack(alignment: .center, spacing: 8) {
                            if let label = line.label {
                                Text(label)
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Color.primary.opacity(0.07)))
                                    .fixedSize()
                            } else if lines.count > 1 {
                                Text("\(line.id + 1)")
                                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                    .foregroundStyle(.tertiary)
                                    .frame(width: 14, alignment: .trailing)
                            }

                            Text(line.label != nil ? line.copyValue : line.rawLine)
                                .font(.system(size: 12, weight: .medium, design: .monospaced))
                                .foregroundStyle(.primary)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)

                            Button {
                                copyField(line.copyValue, lineID: line.id)
                            } label: {
                                Text(copiedLineID == line.id ? L10n.tr("已复制 ✓") : (line.label != nil ? L10n.tr("复制值") : L10n.tr("复制")))
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(copiedLineID == line.id ? Color.white : Paper.vermilion)
                                    .padding(.horizontal, 8).padding(.vertical, 3)
                                    .background(
                                        Capsule().fill(copiedLineID == line.id ? Color.green : Paper.vermilion.opacity(0.12))
                                    )
                                    .fixedSize()
                            }
                            .buttonStyle(.plain)
                            .help(L10n.tr("单行隐身复制（不入「最近」，60 秒后自动清除剪贴板）"))
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(Color.primary.opacity(0.045))
                        )
                    }
                }
            }
            .frame(maxHeight: 132)

            HStack {
                Text(L10n.tr("可鼠标划选任意局部字符 ⌘C · 关闭或 30 秒后自动恢复封存"))
                    .font(.system(size: 9.5))
                    .foregroundStyle(.tertiary)
                Spacer()
                Text(L10n.tr("Esc 关闭"))
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(12)
        .frame(maxWidth: 468)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(nsColor: .windowBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Paper.vermilion.opacity(0.35), lineWidth: 1.1)
        )
        .shadow(color: .black.opacity(0.34), radius: 18, y: 8)
        .onAppear { resetAutoClose() }
        .onDisappear { autoCloseWork?.cancel(); autoCloseWork = nil }
        .transition(.scale(scale: 0.96).combined(with: .opacity))
    }

    private func copyField(_ value: String, lineID: Int) {
        ClipboardWatcher.copyConcealedSecret(value)
        resetAutoClose()
        if lineID == -1 {
            copiedAll = true
            copiedLineID = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.3) { copiedAll = false }
        } else {
            copiedLineID = lineID
            copiedAll = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.3) {
                if copiedLineID == lineID { copiedLineID = nil }
            }
        }
    }

    private func resetAutoClose() {
        autoCloseWork?.cancel()
        let work = DispatchWorkItem { [weak model] in
            model?.closeSecretInspector()
        }
        autoCloseWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 30, execute: work)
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
            Text(L10n.tr("添加常驻条目")).font(.system(size: 11, weight: .semibold))
            if height > 110 {
                Text(L10n.tr("标题 + 文字 / 密码")).font(.system(size: 9.5)).foregroundStyle(.tertiary)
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
        .help(L10n.tr("手动添加一条常驻内容（标题 + 文本或密码）"))
        .animation(.easeOut(duration: 0.15), value: hovering)
    }
}

// MARK: - Right-click menus

struct CardPinMenu: View {
    @ObservedObject var item: ClipItem
    @ObservedObject var model: DrawerModel

    var body: some View {
        let pinboard = model.pinboard
        if model.multiSelectedIDs.count > 1 && model.multiSelectedIDs.contains(item.id) {
            let isPinnedShelf = model.shelf != .recent
            Button(L10n.fmt("批量复制已选 %@ 项", String(describing: model.multiSelectedIDs.count))) { model.batchCopy(store: ClipStore.shared) }
            Button(isPinnedShelf ? L10n.fmt("批量移出常驻 %@ 项", String(describing: model.multiSelectedIDs.count)) : L10n.fmt("批量删除已选 %@ 项", String(describing: model.multiSelectedIDs.count)), role: .destructive) {
                model.batchDelete(store: ClipStore.shared)
            }
            Button(L10n.tr("取消多选")) { model.clearMultiSelect() }
            Divider()
        }
        if item.kind == .image {
            Button(L10n.tr("高清大图预览（空格）")) { model.openHDPreview(item) }
            Button(L10n.tr("快速标注（红框 / 箭头 / 马赛克）")) { model.annotateImage(item) }
            Button(L10n.tr("识别文字并复制（OCR）")) { model.recognizeText(item) }
            Button(L10n.tr("框选文字")) { model.recognizeBlocks(item) }
            Button(L10n.tr("7×7 光学像素取色镜")) { model.openColorLoupe(item) }
            Button(L10n.tr("识别为 Markdown（离线排版）")) { model.recognizeMarkdown(item) }
            Divider()
        }
        if TempSessionManager.shared.isActive && !item.isPinned && !item.isEffectiveSecret {
            if item.kind == .image, let url = item.imageURL {
                Button {
                    if let data = try? Data(contentsOf: url) {
                        TempSessionManager.shared.sendImage(data, mime: "image/png", manual: true)
                    }
                } label: {
                    Label(L10n.tr("发送到临时房间"), systemImage: "person.2.wave.2")
                }
            } else if let text = item.text, !text.isEmpty {
                Button {
                    TempSessionManager.shared.sendText(text, manual: true)
                } label: {
                    Label(L10n.tr("发送到临时房间"), systemImage: "person.2.wave.2")
                }
            }
            Divider()
        }
        Button(L10n.tr("贴到桌面置顶（便利贴）")) { model.pinToDesktop(item) }
        if item.kind != .image, let txt = item.text, !txt.isEmpty,
           (item.isEffectiveSecret || txt.contains("\n")) {
            Button(L10n.tr("逐行查看与复制…")) { model.inspectSecret(item) }
        }
        Divider()
        if item.canMarkNotSecret {
            Button(L10n.tr("这不是密码（显示原文）")) { model.markNotSecret(item) }
            Divider()
        } else if item.canMarkAsSecret {
            Button(L10n.tr("标记为密文（隐藏原文）")) { model.markAsSecret(item) }
            Divider()
        }
        if item.isPinned {
            Button(L10n.tr("重命名标签…")) { model.beginRename(item) }
            Menu(L10n.tr("移动到其他分组")) {
                ForEach(pinboard.groups.filter { $0.name != item.pinGroup }) { g in
                    Button(g.name) { model.move(item, to: g.name) }
                }
            }
            if item.kind == .text {
                TextCopyMenuItems(item: item, model: model)
            } else {
                Button(L10n.tr("复制原文")) { model.copy(item) }
            }
            Divider()
            Button(L10n.tr("移出常驻"), role: .destructive) { model.unpin(item) }
        } else if DrawerModel.canPin(item) {
            Menu(L10n.tr("收入常驻分组")) {
                ForEach(pinboard.groups) { g in
                    Button(g.name) { model.beginPin(item, group: g.name) }
                }
                Divider()
                Button(L10n.tr("新建分组…")) { model.beginNewGroup(pending: item) }
            }
            if item.kind == .text {
                TextCopyMenuItems(item: item, model: model)
            } else {
                Button(L10n.tr("复制")) { model.copy(item) }
            }
        } else if item.kind == .text {
            TextCopyMenuItems(item: item, model: model)
        } else {
            Button(L10n.tr("复制")) { model.copy(item) }
        }
        if !item.isPinned {
            Divider()
            Button(L10n.tr("删除"), role: .destructive) { model.deleteItems([item], store: ClipStore.shared) }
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
            Button(L10n.tr("复制原文（含原格式）")) { model.copy(item, mode: .rich) }
        }
        Button(L10n.tr("仅复制纯文字")) { model.copy(item, mode: .plain) }
        if item.looksLikeMarkdown {
            Button(L10n.tr("去 Markdown 标记复制（纯文本）")) { model.copy(item, mode: .stripMarkdown) }
        }
    }
}

// MARK: - Settings → 收藏分组

struct PinboardSettingsSection: View {
    @ObservedObject var pinboard: Pinboard
    @ObservedObject var settings: PolaSettings
    @ObservedObject var sync: CrossSync
    @State private var showNewGroup = false
    @State private var newName = ""
    @State private var newColor: PinColor = .emerald
    @State private var groupError: String?
    @State private var showAddItem = false
    @State private var addTitle = ""
    @State private var addText = ""
    @State private var addGroup = Pinboard.commonGroupName
    @State private var expanded: Set<String> = []
    @State private var deleteTarget: PinnedItem?
    @State private var confirmWipe = false
    @State private var vaultNotice: String?
    @State private var vaultBusy = false

    var body: some View {
        if pinboard.isLocked { lockBanner }
        if let gate = sync.pinGate { bulkDeleteBanner(gate) }
        if let notice = sync.pinLimitNotice {
            PolaSettingsIsland(padding: 14, cornerRadius: 16) {
                Label(notice, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        PolaSettingsSectionLabel(title: L10n.tr("分组与条目"))
        PolaSettingsIsland(padding: 16, cornerRadius: 18) {
            ForEach(Array(pinboard.groups.enumerated()), id: \.element.id) { idx, g in
                if idx > 0 {
                    PolaSettingsDivider()
                }
                groupRow(g)
                if expanded.contains(g.name) {
                    let list = pinboard.items(in: g.name)
                    if list.isEmpty {
                        Text(L10n.tr("暂无条目"))
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .padding(.leading, 26)
                    } else {
                        ForEach(list) { item in
                            PinnedItemRow(pinboard: pinboard, item: item,
                                          requestDelete: { deleteTarget = $0 })
                                .padding(.leading, 22)
                        }
                    }
                }
            }

            if showNewGroup {
                PolaSettingsDivider()
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        TextField("", text: $newName, prompt: Text(L10n.tr("输入新分组名称")))
                            .textFieldStyle(.roundedBorder)
                            .labelsHidden()
                            .frame(width: 170)
                        ColorChips(selection: $newColor)
                        Spacer()
                        Button(L10n.tr("取消")) {
                            showNewGroup = false
                            newName = ""
                            groupError = nil
                        }
                        .controlSize(.small)
                        Button(L10n.tr("创建")) {
                            if pinboard.addGroup(name: newName, color: newColor) != nil {
                                newName = ""
                                groupError = nil
                                showNewGroup = false
                            } else {
                                groupError = pinboard.groups.filter { !$0.isBuiltIn }.count >= PinSyncCore.maxGroups ? L10n.tr("自定义分组已达上限 12") : (Pinboard.cleanName(newName).isEmpty ? L10n.tr("请输入名称") : L10n.tr("名称已存在"))
                            }
                        }
                        .controlSize(.small)
                        .buttonStyle(.borderedProminent)
                    }
                    if let groupError {
                        Text(groupError).font(.caption).foregroundStyle(.red)
                    }
                }
                .padding(.vertical, 2)
            }

            if showAddItem {
                PolaSettingsDivider()
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        let groupOptions = pinboard.groups.map { PinGroupChoice(id: $0.name) }
                        PolaSelectMenu(
                            selection: Binding(
                                get: { PinGroupChoice(id: addGroup) },
                                set: { addGroup = $0.id }
                            ),
                            options: groupOptions,
                            label: L10n.tr("放入分组"),
                            title: \.id,
                            minWidth: 148
                        )
                        TextField("", text: $addTitle, prompt: Text(L10n.tr("备注名（可选）")))
                            .textFieldStyle(.roundedBorder)
                            .labelsHidden()
                    }
                    HStack(spacing: 8) {
                        if addGroup == Pinboard.secretGroupName {
                            SecureField("", text: $addText, prompt: Text(L10n.tr("密码或密钥内容")))
                                .textFieldStyle(.roundedBorder)
                                .labelsHidden()
                        } else {
                            TextField("", text: $addText, prompt: Text(L10n.tr("输入要收藏的文字或链接")))
                                .textFieldStyle(.roundedBorder)
                                .labelsHidden()
                        }
                        Button(L10n.tr("取消")) {
                            showAddItem = false
                            addTitle = ""
                            addText = ""
                        }
                        .controlSize(.small)
                        Button(L10n.tr("添加")) {
                            if pinboard.pin(text: addText, title: addTitle, group: addGroup) != nil {
                                addText = ""
                                addTitle = ""
                                expanded.insert(addGroup)
                                showAddItem = false
                            } else {
                                groupError = L10n.tr("常驻条目已达上限 400")
                            }
                        }
                        .controlSize(.small)
                        .buttonStyle(.borderedProminent)
                        .disabled(addText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    if let groupError {
                        Text(groupError).font(.caption).foregroundStyle(.red)
                    }
                }
                .padding(.vertical, 2)
            }

            PolaSettingsDivider()
            HStack(spacing: 10) {
                Button {
                    showAddItem = false
                    showNewGroup.toggle()
                    groupError = nil
                } label: {
                    Label(L10n.tr("新建分组"), systemImage: "folder.badge.plus")
                }
                Button {
                    showNewGroup = false
                    showAddItem.toggle()
                } label: {
                    Label(L10n.tr("添加条目"), systemImage: "plus")
                }
                Spacer()
            }
            .controlSize(.small)
        }
        .alert(L10n.tr("删除收藏条目？"), isPresented: Binding(get: { deleteTarget != nil }, set: { if !$0 { deleteTarget = nil } })) {
            Button(L10n.tr("删除"), role: .destructive) { if let t = deleteTarget { pinboard.remove(t.id) }; deleteTarget = nil }
            Button(L10n.tr("取消"), role: .cancel) { deleteTarget = nil }
        } message: {
            Text(L10n.fmt("「%@」将从本机移除，并同步删除到其他设备。", String(describing: deleteTarget?.title ?? "")))
        }
        syncSection
        backupAndRetentionSection
    }

    /// 锁定横幅：库打不开时绝不覆盖，只给出恢复路径。
    private var lockBanner: some View {
        PolaSettingsIsland(padding: 16, cornerRadius: 18) {
            VStack(alignment: .leading, spacing: 8) {
                Label(L10n.fmt("本机收藏库已锁定%@", String(describing: pinboard.lockReason.map { "：\($0)" } ?? "")), systemImage: "lock.trianglebadge.exclamationmark.fill")
                    .font(.callout.weight(.semibold)).foregroundStyle(.orange)
                Text(L10n.tr("现有文件保持原样、不会被覆盖。你可以重试、从自动备份恢复、导入备份文件或新建空库。"))
                    .font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 10) {
                    Button(L10n.tr("重试")) { pinboard.retryUnlock() }
                    Button(L10n.tr("从备份恢复")) { _ = pinboard.restoreLatestBackup() }
                    Button(L10n.tr("导入备份…")) { importVault() }.disabled(vaultBusy)
                    Button(L10n.tr("新建空库")) { pinboard.resetVault() }
                }
                .controlSize(.small)
            }
            .padding(.vertical, 2)
        }
    }

    /// §18.9 批量删除确认：应用 / 忽略并恢复。
    private func bulkDeleteBanner(_ gate: CrossSync.PinGate) -> some View {
        PolaSettingsIsland(padding: 16, cornerRadius: 18) {
            VStack(alignment: .leading, spacing: 8) {
                Label(L10n.fmt("「%@」请求批量删除 %@ 条收藏", String(describing: gate.senderName), String(describing: gate.deletions)),
                      systemImage: "exclamationmark.shield.fill")
                    .font(.callout.weight(.semibold)).foregroundStyle(.orange)
                Text(L10n.tr("已暂时保留这些条目，确认是本人操作后再点「应用」。"))
                    .font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 10) {
                    Button(L10n.tr("应用")) { sync.resolvePinGate(true) }.buttonStyle(.borderedProminent)
                    Button(L10n.tr("忽略并保留")) { sync.resolvePinGate(false) }
                }
                .controlSize(.small)
            }
            .padding(.vertical, 2)
        }
    }

    private var syncSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            PolaSettingsSectionLabel(title: L10n.tr("跨端同步"))
            PolaSettingsIsland(padding: 16, cornerRadius: 18) {
                PolaSettingsRow(title: L10n.tr("同步「常用」与自定义分组"), subtitle: L10n.tr("在已配对设备间保持常用文本与分组同步")) {
                    PolaMinimalSwitch(isOn: $settings.pinSyncCommon)
                }
                PolaSettingsDivider()
                PolaSettingsRow(title: L10n.tr("同步「密钥」分组"), subtitle: L10n.tr("端到端加密同步收藏的账号密码与 API Key")) {
                    PolaMinimalSwitch(isOn: $settings.pinSyncSecrets)
                }
            }
        }
    }

    private var backupAndRetentionSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            PolaSettingsSectionLabel(title: L10n.tr("备份与清理"))
            PolaSettingsIsland(padding: 16, cornerRadius: 18) {
                PolaSettingsRow(title: L10n.tr("保留策略")) {
                    PolaSelectMenu(
                        selection: Binding(
                            get: { PinRetentionChoice(rawValue: settings.pinRetention) ?? .keepAlways },
                            set: { settings.pinRetention = $0.rawValue }
                        ),
                        options: PinRetentionChoice.allCases,
                        label: L10n.tr("保留策略"),
                        title: \.title,
                        minWidth: 172
                    )
                }
                PolaSettingsDivider()
                PolaSettingsRow(title: L10n.tr("加密备份")) {
                    HStack(spacing: 8) {
                        PolaCapsuleButton(title: L10n.tr("导出备份…"), style: .subtle, disabled: vaultBusy) {
                            exportVault()
                        }
                        PolaCapsuleButton(title: L10n.tr("导入备份…"), style: .subtle, disabled: vaultBusy) {
                            importVault()
                        }
                    }
                }
                if let vaultNotice {
                    Text(vaultNotice).font(.caption).foregroundStyle(.secondary)
                }
                PolaSettingsDivider()
                PolaSettingsRow(title: L10n.tr("清空本机数据")) {
                    PolaCapsuleButton(title: L10n.tr("清空收藏库…"), style: .destructive) {
                        confirmWipe = true
                    }
                }
            }
        }
        .alert(L10n.tr("清空本机收藏库？"), isPresented: $confirmWipe) {
            Button(L10n.tr("清空"), role: .destructive) {
                pinboard.secureWipe()
                settings.pinSyncCommon = false
                settings.pinSyncSecrets = false
            }
            Button(L10n.tr("取消"), role: .cancel) {}
        } message: {
            Text(L10n.tr("将永久删除本机所有收藏与备份文件，并关闭跨端收藏同步，且无法恢复。"))
        }
    }

    // MARK: `.pcvault` panels

    private func askPassphrase(confirm: Bool) -> String? {
        let a = NSAlert()
        a.messageText = confirm ? L10n.tr("设置备份口令") : L10n.tr("输入备份口令")
        if confirm { a.informativeText = L10n.fmt("口令至少需要 %@ 个字符。", String(describing: PinSyncCore.vaultMinPassphraseLength)) }
        a.addButton(withTitle: L10n.tr("确定"))
        a.addButton(withTitle: L10n.tr("取消"))
        let f = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        f.placeholderString = L10n.tr("口令")
        let repeated = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        if confirm {
            repeated.placeholderString = L10n.tr("确认口令")
            let fields = NSStackView(views: [f, repeated])
            fields.orientation = .vertical
            fields.alignment = .leading
            fields.spacing = 8
            fields.frame.size = NSSize(width: 240, height: 56)
            f.widthAnchor.constraint(equalToConstant: 240).isActive = true
            repeated.widthAnchor.constraint(equalTo: f.widthAnchor).isActive = true
            f.nextKeyView = repeated
            a.accessoryView = fields
        } else {
            a.accessoryView = f
        }
        a.window.initialFirstResponder = f
        while a.runModal() == .alertFirstButtonReturn {
            let pass = f.stringValue
            if confirm, pass.count < PinSyncCore.vaultMinPassphraseLength {
                a.informativeText = L10n.fmt("口令至少需要 %@ 个字符，请重新输入。", String(describing: PinSyncCore.vaultMinPassphraseLength))
            } else if confirm, !pass.utf8.elementsEqual(repeated.stringValue.utf8) {
                a.informativeText = L10n.tr("两次输入的口令不一致，请重新确认。")
            } else if !pass.isEmpty {
                return pass
            } else {
                a.informativeText = L10n.tr("请输入备份口令。")
            }
        }
        return nil
    }

    private func exportVault() {
        let p = NSSavePanel()
        p.nameFieldStringValue = "polaclip-pinboard.pcvault"
        p.allowedContentTypes = [.init(filenameExtension: "pcvault") ?? .data]
        guard p.runModal() == .OK, let url = p.url,
              let pass = askPassphrase(confirm: true) else { return }
        vaultBusy = true
        vaultNotice = L10n.tr("正在导出备份…")
        Task { @MainActor in
            defer { vaultBusy = false }
            do {
                let file = try await pinboard.exportVault(passphrase: pass)
                try await PinSyncCore.runVaultWork { try file.write(to: url, options: .atomic) }
                vaultNotice = L10n.tr("已导出加密备份")
            } catch {
                vaultNotice = L10n.tr("无法导出备份")
            }
        }
    }

    private func importVault() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.init(filenameExtension: "pcvault") ?? .data]
        guard p.runModal() == .OK, let url = p.url,
              let pass = askPassphrase(confirm: false) else { return }
        vaultBusy = true
        vaultNotice = L10n.tr("正在导入备份…")
        Task { @MainActor in
            defer { vaultBusy = false }
            do {
                try await pinboard.importVault(from: url, passphrase: pass)
                vaultNotice = L10n.tr("已导入并合并")
            } catch PinSyncCore.VaultError.fileTooLarge {
                vaultNotice = L10n.tr("备份文件超过 64 MB，无法导入")
            } catch PinSyncCore.VaultError.capacity {
                vaultNotice = L10n.tr("导入后将超过收藏容量，备份未导入")
            } catch PinSyncCore.VaultError.locked {
                vaultNotice = L10n.tr("常驻库已锁定，备份未导入")
            } catch PinSyncCore.VaultError.bulkDelete {
                vaultNotice = L10n.tr("导入触发批量删除保护，备份未导入")
            } catch PinSyncCore.VaultError.auth {
                vaultNotice = L10n.tr("备份口令错误")
            } catch {
                vaultNotice = L10n.tr("无法读取有效的备份文件")
            }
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
                Text(L10n.tr("内置")).font(.caption2).padding(.horizontal, 5).padding(.vertical, 1)
                    .background(Capsule().fill(Color.primary.opacity(0.08)))
            } else {
                GroupNameField(pinboard: pinboard, group: g)
            }
            Spacer()
            Text(L10n.fmt("%@ 条", String(describing: pinboard.count(in: g.name)))).font(.caption.monospaced()).foregroundStyle(.secondary)
            if !g.isBuiltIn {
                Button(role: .destructive) { pinboard.deleteGroup(g.id) } label: { Image(systemName: "trash") }
                    .buttonStyle(.borderless)
                    .help(L10n.tr("删除分组（其中条目移回「常用」）"))
            }
        }
    }
}

private struct GroupNameField: View {
    @ObservedObject var pinboard: Pinboard
    let group: PinGroup
    @State private var text = ""

    var body: some View {
        TextField("", text: $text, prompt: Text(L10n.tr("分组名")))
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
    var requestDelete: (PinnedItem) -> Void
    @State private var title = ""

    var body: some View {
        HStack(spacing: 8) {
            TextField("", text: $title, prompt: Text(L10n.tr("标签")))
                .textFieldStyle(.roundedBorder)
                .labelsHidden()
                .frame(width: 150)
                .onAppear { title = item.title }
                .onSubmit { if !pinboard.rename(item.id, title: title) { title = item.title } }
            Text(pinboard.isSecret(item) ? Secrets.conceal(item.text) : Secrets.mask(item.text).0)
                .font(.system(size: 10.5, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1)
            Spacer()
            PolaCapsuleButton(title: L10n.tr("复制"), style: .subtle) {
                ClipboardWatcher.copy(pinboard.clipItem(for: item))
            }
            PolaSelectMenu(
                selection: Binding(
                    get: { PinGroupChoice(id: item.groupName) },
                    set: { pinboard.move(item.id, to: $0.id) }
                ),
                options: pinboard.groups.map { PinGroupChoice(id: $0.name) },
                label: L10n.tr("移动分组"),
                title: \.id,
                minWidth: 96
            )
            Button(role: .destructive) { requestDelete(item) } label: { Image(systemName: "minus.circle") }
                .buttonStyle(.borderless)
        }
        .font(.system(size: 12))
    }
}

private enum PinRetentionChoice: Int, CaseIterable, Identifiable, Hashable {
    case keepAlways = 0
    case clearOnLaunch = 1
    case clearOnUpgrade = 2

    var id: Int { rawValue }
    var title: String {
        switch self {
        case .keepAlways: return L10n.tr("始终保留（默认）")
        case .clearOnLaunch: return L10n.tr("每次启动清空")
        case .clearOnUpgrade: return L10n.tr("版本升级后清空")
        }
    }
}

private struct PinGroupChoice: Identifiable, Hashable {
    let id: String
}
