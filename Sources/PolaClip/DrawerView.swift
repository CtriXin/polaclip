import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

/// State the drawer's SwiftUI content shares with its controller.
@MainActor
final class DrawerModel: ObservableObject {
    struct ScrollRevealRequest: Equatable {
        let id: UUID
        let token: UInt64
    }

    /// nil = 全部; otherwise a sender key (device id or name).
    @Published var filterKey: String?
    @Published var selectedID: UUID?
    /// Emitted ONLY on keyboard navigation (←/→/↑/↓) so mouse clicks and Shift/⌘
    /// selections never yank the horizontal card strip out from under the pointer.
    @Published var scrollRevealRequest: ScrollRevealRequest?
    private var scrollRevealToken: UInt64 = 0
    @Published var multiSelectedIDs: Set<UUID> = []
    private var lastMultiSelectID: UUID?
    /// Tracked imperatively for ⌥ secret reveal; non-@Published so gliding the mouse
    /// across cards never triggers full-drawer SwiftUI re-renders.
    var hoveredID: UUID?
    /// Drives the 40 ms staggered landing of the cards.
    @Published var presented = false
    @Published var pinned = false
    @Published var lensEjectCue: LensEjectCue?
    @Published var revealedID: UUID?
    @Published var recognizingIDs: Set<UUID> = []
    @Published var mdStrippedOverrides: [UUID: Bool] = [:]
    @Published var side: EdgeSide = .left
    /// The top floating film tray (default) or the side edge drawer.
    @Published var layout: DrawerLayout = .top
    /// The tray's group switcher: nil = every kind.
    @Published var kindFilter: ClipKind?
    @Published var dropTargetKey: String?
    @Published var drawerDropTargeted = false

    /// 最近 or one 常驻分组 (Paste-style shelves).
    @Published var shelf: Shelf = .recent
    /// The compact in-tray prompt (pin title / new group / rename / manual add).
    @Published var pinPrompt: PinPrompt?
    /// In-tray confirmation prompt before clearing all 「最近」 items.
    @Published var confirmClearRecent = false
    /// Temporary line-by-line plaintext inspector for secret/multi-line cards.
    /// Automatically suppresses 「最近」 clipboard capture while open so copied fields never leak.
    @Published var inspectedSecretItem: ClipItem? {
        didSet {
            ClipboardWatcher.suppressSecretInspectorCapture = (inspectedSecretItem != nil)
        }
    }
    /// The group tab a card is hovering over while dragged.
    @Published var shelfDropTarget: String?

    /// The card being dragged out right now, if it started in the drawer.
    var draggingItemID: UUID?
    /// True while a native AppKit `NSDraggingSource` session (from `CardDragOverlay` or
    /// `MultiDragHandle`) owns the drag lifecycle so `EdgeDrawer.poll()` never races its end callback.
    var nativeDragActive = false
    /// 「松手放入并同步到全部设备」 is for things dragged in from outside; a
    /// card of our own passing over the tray is not being "put in".
    var showsDropHint: Bool { drawerDropTargeted && draggingItemID == nil }
    var pinboard: Pinboard { Pinboard.shared }
    /// Drives the top tray's film strip for the ‹ › buttons and the mouse wheel.
    let stripScroller = StripScroller()
    /// True when the Mac has no trackpad/Magic Mouse (`.legacy` scroller style) or a notched wheel mouse was used.
    @Published var prefersMouseScrollControls: Bool = (NSScroller.preferredScrollerStyle == .legacy)
    var onToast: ((String, String, String?) -> Void)?

    /// nil mode = the left-click default.
    var onCopy: ((ClipItem, CopyMode?) -> Void)?
    var onDragStart: ((ClipItem) -> Void)?
    var onSingleDragEnd: ((ClipItem, NSDragOperation, NSPoint) -> Void)?
    var onBatchDragStart: (() -> Void)?
    var onBatchDragEnd: ((NSDragOperation, NSPoint) -> Void)?
    var onBatchCopy: (([ClipItem]) -> Void)?
    var onBatchDelete: (([ClipItem]) -> Void)?
    var onOCR: ((ClipItem) -> Void)?
    var onOCRMarkdown: ((ClipItem) -> Void)?
    var onOCRBlocks: ((ClipItem) -> Void)?
    var onColorLoupe: ((ClipItem) -> Void)?
    var onAnnotateImage: ((ClipItem) -> Void)?
    var onOpenHDPreview: ((ClipItem) -> Void)?
    var onHover: ((ClipItem, Bool, CGRect) -> Void)?
    var onSendToDevice: ((ClipItem, CrossSync.RemoteDevice) -> Void)?
    var onDropProviders: (([NSItemProvider], CrossSync.RemoteDevice?) -> Void)?
    var onPinChanged: ((Bool) -> Void)?
    var onOpenSettings: (() -> Void)?
    var onOpenSyncSettings: (() -> Void)?
    var onOpenUpdater: ((Bool) -> Void)?
    var onCaptureScreenshot: (() -> Void)?
    var onPinToDesktop: ((ClipItem, CGPoint?) -> Void)?
    var onExplodeText: ((ClipItem) -> Void)?

    private var lastShiftRange: Set<UUID> = []

    /// Keyboard arrow navigation: updates focus AND asks the strip to scroll the card
    /// minimally into view if it is outside the viewport.
    func selectByKeyboard(_ id: UUID) {
        selectedID = id
        scrollRevealToken &+= 1
        scrollRevealRequest = ScrollRevealRequest(id: id, token: scrollRevealToken)
    }

    func toggleMultiSelect(_ item: ClipItem, shift: Bool, store: ClipStore, fromKeyboard: Bool = false) {
        let items = visibleItems(store)
        if shift {
            // Allow Shift-clicking right after a normal single click (which sets selectedID)
            // so users can click Card A, hold Shift, and click Card E cleanly like Finder.
            let anchorID = lastMultiSelectID ?? selectedID
            if let anchorID,
               let a = items.firstIndex(where: { $0.id == anchorID }),
               let b = items.firstIndex(where: { $0.id == item.id }) {
                let lo = min(a, b), hi = max(a, b)
                let range = Set(items[lo...hi].map(\.id))
                multiSelectedIDs.subtract(lastShiftRange)
                multiSelectedIDs.formUnion(range)
                lastShiftRange = range
                // Keep anchor fixed so subsequent ⇧-clicks expand or shrink cleanly like Finder.
                lastMultiSelectID = anchorID
            } else {
                multiSelectedIDs.insert(item.id)
                lastShiftRange = [item.id]
                lastMultiSelectID = item.id
            }
        } else {
            lastShiftRange.removeAll()
            if multiSelectedIDs.contains(item.id) {
                multiSelectedIDs.remove(item.id)
            } else {
                multiSelectedIDs.insert(item.id)
            }
            lastMultiSelectID = item.id
        }
        if fromKeyboard {
            selectByKeyboard(item.id)
        } else {
            selectedID = item.id
        }
    }

    func selectedItems(in store: ClipStore) -> [ClipItem] {
        visibleItems(store).filter { multiSelectedIDs.contains($0.id) }
    }

    func pruneMultiSelect(using store: ClipStore) {
        guard !multiSelectedIDs.isEmpty else { return }
        let valid = Set(visibleItems(store).map(\.id))
        let kept = multiSelectedIDs.intersection(valid)
        if kept != multiSelectedIDs {
            multiSelectedIDs = kept
            lastShiftRange.formIntersection(kept)
            if let anchor = lastMultiSelectID, !valid.contains(anchor) {
                lastMultiSelectID = nil
            }
        }
    }

    func clearMultiSelect() {
        multiSelectedIDs.removeAll()
        lastShiftRange.removeAll()
        lastMultiSelectID = nil
    }

    func markNotSecret(_ item: ClipItem) {
        guard let text = item.text, PolaSettings.shared.markNotSecret(text) else {
            onToast?("exclamationmark.triangle", L10n.tr("无法保存显示设置"), nil)
            return
        }
        if revealedID == item.id { revealedID = nil }
        objectWillChange.send()
        onToast?("eye", L10n.tr("已解除密码隐藏，将显示原文"), nil)
    }

    func markAsSecret(_ item: ClipItem) {
        guard let text = item.text, PolaSettings.shared.markAsSecret(text) else {
            onToast?("exclamationmark.triangle", L10n.tr("无法保存密文设置"), nil)
            return
        }
        if revealedID == item.id { revealedID = nil }
        objectWillChange.send()
        onToast?("key.fill", L10n.tr("已标记为密文（暗盒胶卷保护）"), nil)
    }

    func recognizeText(_ item: ClipItem) {
        onOCR?(item)
    }

    func recognizeMarkdown(_ item: ClipItem) {
        onOCRMarkdown?(item)
    }

    func recognizeBlocks(_ item: ClipItem) {
        onOCRBlocks?(item)
    }

    func openColorLoupe(_ item: ClipItem) {
        onColorLoupe?(item)
    }

    func annotateImage(_ item: ClipItem) {
        onAnnotateImage?(item)
    }

    func openHDPreview(_ item: ClipItem) {
        guard item.kind == .image, item.imageURL != nil else { return }
        onOpenHDPreview?(item)
    }

    private var richToMarkdownOverrides: Set<UUID> = []

    func isMarkdownStripped(for item: ClipItem) -> Bool {
        guard item.looksLikeMarkdown else { return false }
        return mdStrippedOverrides[item.id] ?? PolaSettings.shared.stripMarkdownOnDefaultCopy
    }

    func toggleMarkdownStrip(for item: ClipItem) {
        guard item.looksLikeMarkdown else { return }
        mdStrippedOverrides[item.id] = !isMarkdownStripped(for: item)
        objectWillChange.send()
    }

    func isConvertedToMarkdown(for item: ClipItem) -> Bool {
        guard !item.looksLikeMarkdown else { return false }
        return richToMarkdownOverrides.contains(item.id)
    }

    func toggleRichToMarkdown(for item: ClipItem) {
        guard !item.looksLikeMarkdown, RichToMarkdown.canConvert(item) else { return }
        if richToMarkdownOverrides.contains(item.id) {
            richToMarkdownOverrides.remove(item.id)
        } else {
            richToMarkdownOverrides.insert(item.id)
        }
        objectWillChange.send()
    }

    func batchCopy(store: ClipStore) {
        let items = selectedItems(in: store)
        guard !items.isEmpty else { return }
        onBatchCopy?(items)
    }

    func batchDelete(store: ClipStore) {
        let items = selectedItems(in: store)
        guard !items.isEmpty else { return }
        if let onBatchDelete {
            onBatchDelete(items)
        } else {
            deleteItems(items, store: store)
        }
    }

    func deleteItems(_ items: [ClipItem], store: ClipStore) {
        guard !items.isEmpty else { return }
        var removedPinned = 0
        var removedRecent = 0
        for item in items {
            if item.isPinned {
                pinboard.remove(item.id)
                removedPinned += 1
            } else {
                store.remove(item)
                removedRecent += 1
            }
            multiSelectedIDs.remove(item.id)
            if selectedID == item.id { selectedID = nil }
            if hoveredID == item.id { hoveredID = nil }
        }
        clearMultiSelect()
        let total = removedPinned + removedRecent
        if removedPinned > 0 && removedRecent == 0 {
            onToast?("pin.slash", L10n.fmt("已从常驻移出 %@ 项", String(describing: total)), nil)
        } else {
            onToast?("trash", L10n.fmt("已删除 %@ 项", String(describing: total)), nil)
        }
    }

    /// Clears only the ephemeral 「最近」 strip (`ClipStore`), leaving all pinned
    /// groups (「常用」「密钥」 and custom groups in `Pinboard`) completely untouched.
    func clearRecent(store: ClipStore) {
        let count = store.items.count
        guard count > 0 else { return }
        store.clear()
        clearMultiSelect()
        selectedID = nil
        hoveredID = nil
        revealedID = nil
        onToast?("trash", L10n.fmt("已清空「最近」%@ 项", String(describing: count)), L10n.tr("常驻「常用」与「密钥」不受影响"))
    }

    func inspectSecret(_ item: ClipItem) {
        guard item.kind != .image, let t = item.text, !t.isEmpty else { return }
        pinPrompt = nil
        inspectedSecretItem = item
    }

    func closeSecretInspector() {
        inspectedSecretItem = nil
    }

    func pinToDesktop(_ item: ClipItem, near point: CGPoint? = nil) {
        if let onPinToDesktop {
            onPinToDesktop(item, point)
        } else {
            _ = FloatingStickyNoteManager.shared.pin(item, near: point)
        }
    }

    func explodeText(_ item: ClipItem) {
        if let onExplodeText {
            onExplodeText(item)
        } else {
            _ = FloatingStickyNoteManager.shared.pin(item, near: nil, initialMode: .explode)
        }
    }

    func visibleItems(_ store: ClipStore) -> [ClipItem] {
        if case .group(let name) = shelf {
            guard pinboard.group(named: name) != nil else { return [] }
            return pinboard.clipItems(in: name)
        }
        guard filterKey != nil || kindFilter != nil else { return store.items }
        return store.items.filter { item in
            guard filterKey == nil || item.sender.key == filterKey else { return false }
            guard let kindFilter else { return true }
            if kindFilter == .secret { return item.isEffectiveSecret }
            if item.isEffectiveSecret { return false }
            if kindFilter == .text && item.kind == .secret { return true }
            return item.kind == kindFilter
        }
    }

    /// A card on any shelf: the in-memory strip first, then the pinboard.
    func item(id: UUID, store: ClipStore) -> ClipItem? {
        if let hit = store.item(id: id) { return hit }
        return pinboard.item(id: id).map(pinboard.clipItem(for:))
    }

    // MARK: Shelves

    var shelves: [Shelf] { [.recent] + pinboard.groups.map { .group($0.name) } }

    func selectShelf(_ s: Shelf, store: ClipStore) {
        guard s != shelf else { return }
        let keyboard = selectedID != nil
        shelf = s
        clearMultiSelect()
        revealedID = nil
        selectedID = keyboard ? visibleItems(store).first?.id : nil
    }

    /// Tab / ⇧Tab, ⌘] / ⌘[.
    func cycleShelf(back: Bool, store: ClipStore) {
        let all = shelves
        let idx = all.firstIndex(of: shelf) ?? 0
        selectShelf(all[(idx + (back ? -1 : 1) + all.count) % all.count], store: store)
    }

    // MARK: Pinning

    static func canPin(_ item: ClipItem) -> Bool { item.kind != .image && !(item.text ?? "").isEmpty }

    private var pinFailureNotice: String {
        if pinboard.items.count >= PinSyncCore.maxItems { return L10n.tr("常驻条目已达上限 400") }
        if pinboard.groups.filter({ !$0.isBuiltIn }).count >= PinSyncCore.maxGroups { return L10n.tr("自定义分组已达上限 12") }
        return L10n.tr("无法收入常驻")
    }

    /// Drag onto a group tab: straight in immediately (even for 「密钥」, using a safe non-leaking
    /// default remark so the card is NEVER dropped if the user dismisses the optional rename card).
    func pinDirect(_ item: ClipItem, group: String) {
        if item.isPinned {
            guard item.pinGroup != group else { return }
            if pinboard.move(item.id, to: group) { onToast?("folder", L10n.fmt("已移动到「%@」", String(describing: group)), item.title) }
            return
        }
        guard Self.canPin(item), let text = item.text else { return }
        let source = item.isRemote ? item.sender.name : item.sourceApp
        let isSec = pinboard.isSecret(text: text, group: group)
        let title = isSec
            ? Pinboard.suggestedTitle(text: text, source: source, secret: true)
            : Pinboard.suggestedTitle(for: item)
        if let pinned = pinboard.pin(text: text, title: title, group: group, source: source) {
            onToast?("pin.fill", L10n.fmt("已收入常驻「%@」", String(describing: group)), title)
            if isSec {
                // Already safely persisted with a non-leaking remark; offer optional rename.
                let clip = pinboard.clipItem(for: pinned)
                pinPrompt = PinPrompt(mode: .rename, clip: clip, title: title, groupName: group, alreadyPinned: true)
            }
        } else {
            onToast?("exclamationmark.triangle", pinFailureNotice, nil)
        }
    }

    func pinText(_ text: String, group: String) {
        let secret = pinboard.isSecret(text: text, group: group)
        let title = Pinboard.suggestedTitle(text: text, source: nil, secret: secret)
        if let pinned = pinboard.pin(text: text, title: title, group: group) {
            onToast?("pin.fill", L10n.fmt("已收入常驻「%@」", String(describing: group)), title)
            if secret {
                let clip = pinboard.clipItem(for: pinned)
                pinPrompt = PinPrompt(mode: .rename, clip: clip, title: title, groupName: group, alreadyPinned: true)
            }
        } else {
            onToast?("exclamationmark.triangle", pinFailureNotice, nil)
        }
    }

    func beginPin(_ item: ClipItem, group: String) {
        guard Self.canPin(item) else { return }
        let source = item.isRemote ? item.sender.name : item.sourceApp
        let isSec = pinboard.isSecret(text: item.text ?? "", group: group)
        let suggested = Pinboard.suggestedTitle(text: item.text ?? "", source: source, secret: isSec)
        pinPrompt = PinPrompt(mode: .pin, clip: item, title: suggested, groupName: group)
    }

    func beginNewGroup(pending item: ClipItem? = nil) {
        let used = Set(pinboard.groups.compactMap { PinColor(hex: $0.colorHex) })
        let color = PinColor.allCases.first { !used.contains($0) } ?? .amber
        pinPrompt = PinPrompt(mode: .newGroup, clip: item, title: item.map(Pinboard.suggestedTitle(for:)) ?? "",
                              groupName: "", color: color)
    }

    func beginRename(_ item: ClipItem) {
        guard item.isPinned else { return }
        pinPrompt = PinPrompt(mode: .rename, clip: item, title: item.title ?? "", groupName: item.pinGroup ?? "")
    }

    func beginManualAdd(group: String) {
        pinPrompt = PinPrompt(mode: .manual, clip: nil, title: "", groupName: group)
    }

    func move(_ item: ClipItem, to group: String) {
        guard item.isPinned, pinboard.move(item.id, to: group) else { return }
        onToast?("folder", L10n.fmt("已移动到「%@」", String(describing: group)), item.title)
    }

    func unpin(_ item: ClipItem) {
        guard item.isPinned else { return }
        pinboard.remove(item.id)
        if selectedID == item.id { selectedID = nil }
        onToast?("pin.slash", L10n.tr("已移出常驻"), item.title)
    }

    /// Return / 收入 in the prompt. Returns false (and keeps the prompt) when
    /// something required is missing.
    @discardableResult
    func commitPrompt() -> Bool {
        guard var p = pinPrompt else { return false }
        switch p.mode {
        case .pin:
            guard let clip = p.clip, let text = clip.text else { return false }
            if pinboard.isSecret(text: text, group: p.groupName),
               Pinboard.cleanTitle(p.title) == text.trimmingCharacters(in: .whitespacesAndNewlines) {
                p.error = L10n.tr("备注名不能等于密钥内容（备注名会明文显示）")
                pinPrompt = p
                return false
            }
            guard pinboard.pin(text: text, title: p.title, group: p.groupName,
                               source: clip.isRemote ? clip.sender.name : clip.sourceApp) != nil else { p.error = pinFailureNotice; pinPrompt = p; return false }
            onToast?("pin.fill", L10n.fmt("已收入常驻「%@」", String(describing: p.groupName)), Pinboard.cleanTitle(p.title))
        case .newGroup:
            guard let g = pinboard.addGroup(name: p.newGroupName, color: p.color) else {
                p.error = Pinboard.cleanName(p.newGroupName).isEmpty ? L10n.tr("请输入分组名") : L10n.tr("分组名已存在")
                pinPrompt = p
                return false
            }
            if let clip = p.clip, let text = clip.text {
                pinboard.pin(text: text, title: p.title, group: g.name, source: clip.isRemote ? clip.sender.name : clip.sourceApp)
                onToast?("pin.fill", L10n.fmt("已新建「%@」并收入", String(describing: g.name)), Pinboard.cleanTitle(p.title))
            } else {
                onToast?("folder.badge.plus", L10n.fmt("已新建分组「%@」", String(describing: g.name)), nil)
            }
            shelf = .group(g.name)
        case .rename:
            guard let clip = p.clip, pinboard.rename(clip.id, title: p.title) else {
                p.error = L10n.tr("标签不能为空")
                pinPrompt = p
                return false
            }
        case .manual:
            guard !p.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                p.error = L10n.tr("请输入内容")
                pinPrompt = p
                return false
            }
            if pinboard.isSecret(text: p.text, group: p.groupName),
               Pinboard.cleanTitle(p.title) == p.text.trimmingCharacters(in: .whitespacesAndNewlines) {
                p.error = L10n.tr("备注名不能等于密钥内容（备注名会明文显示）")
                pinPrompt = p
                return false
            }
            guard pinboard.pin(text: p.text, title: p.title, group: p.groupName) != nil else { p.error = pinFailureNotice; pinPrompt = p; return false }
            shelf = .group(p.groupName)
        }
        pinPrompt = nil
        return true
    }

    func copy(_ item: ClipItem, mode: CopyMode? = nil) {
        selectedID = item.id
        onCopy?(item, mode)
    }

    /// `frame` is the card in the hosting view's (top-left) coordinates.
    func hover(_ item: ClipItem, inside: Bool, frame: CGRect = .zero) {
        // Ignore hover churn while actively dragging a card out toward the Sticky Drop Dock.
        guard draggingItemID == nil else { return }
        if inside { hoveredID = item.id } else if hoveredID == item.id { hoveredID = nil }
        onHover?(item, inside, frame)
    }

    func beginDrag(_ item: ClipItem) -> NSItemProvider {
        draggingItemID = item.id
        onDragStart?(item)
        switch item.kind {
        case .image:
            if let url = item.imageURL {
                let file = ClipStore.portableDragFile(for: url)
                if let p = NSItemProvider(contentsOf: file) {
                    p.suggestedName = file.lastPathComponent
                    return p
                }
            }
            return NSItemProvider()
        case .text, .link, .secret:
            return NSItemProvider(object: (item.text ?? "") as NSString)
        }
    }
}

enum DrawerLayout: Equatable {
    case side, top
}

/// One tab in the shelf strip.
enum Shelf: Hashable {
    case recent
    case group(String)

    var groupName: String? { if case .group(let n) = self { return n } else { return nil } }
}

/// The in-tray prompt's state.
struct PinPrompt {
    enum Mode { case pin, newGroup, rename, manual }
    var mode: Mode
    /// The card being pinned / renamed.
    var clip: ClipItem?
    var title: String
    var text = ""
    var groupName: String
    var newGroupName = ""
    var color: PinColor = .amber
    var error: String?
    /// True when drag-to-pin already saved the card safely and the prompt is just an optional rename.
    var alreadyPinned = false
}

/// Picks the tray or the side drawer.
struct DrawerRootView: View {
    @ObservedObject var model: DrawerModel
    @ObservedObject var store: ClipStore
    @ObservedObject var sync: CrossSync
    let size: CGSize
    /// The top tray's print size (卡片尺寸).
    var cardSize: CGSize = PolaroidCardView.traySize

    var body: some View {
        Group {
            switch model.layout {
            case .top: TopTrayView(model: model, store: store, sync: sync, size: size, cardSize: cardSize)
            case .side: DrawerView(model: model, store: store, sync: sync, width: size.width)
            }
        }
        .polaTint()
        .polaLocalizedRoot()
    }
}

struct DrawerView: View {
    @ObservedObject var model: DrawerModel
    @ObservedObject var store: ClipStore
    @ObservedObject var sync: CrossSync
    @ObservedObject private var settings = PolaSettings.shared
    @State private var showTempSession = false
    @ObservedObject private var updater = AppUpdater.shared
    let width: CGFloat
    @ObservedObject var pinboard: Pinboard = .shared

    private var cardWidth: CGFloat { width - 32 }
    /// The side drawer's outer corner radius at rest.
    static let cornerRadius: CGFloat = 26
    static let dropTypes: [UTType] = [.fileURL, .image, .png, .tiff, .plainText, .utf8PlainText, .url]

    var body: some View {
        VStack(spacing: 0) {
            header
            ShelfTabs(model: model, store: store, pinboard: pinboard)
                .padding(.horizontal, 12)
                .padding(.bottom, 6)
            DevicePortsBar(model: model, sync: sync, store: store)
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
            Divider().opacity(0.5)
            cards
            footer
        }
        .frame(width: width)
        // Specular highlight + luminous hairline, drawn inside the glass instead of on the layer.
        .glassRim(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .circular))
        .overlay {
            if model.showsDropHint {
                RoundedRectangle(cornerRadius: 22)
                    .strokeBorder(Paper.accent, style: StrokeStyle(lineWidth: 2.5, dash: [7, 5]))
                    .padding(6)
                    .overlay(Text(L10n.tr("松手放入并同步到全部设备")).font(.system(size: 12, weight: .semibold))
                        .padding(8).background(.ultraThinMaterial, in: Capsule()))
                    .allowsHitTesting(false)
            }
        }
        .overlay {
            if model.confirmClearRecent {
                ZStack {
                    Color.black.opacity(0.32)
                        .contentShape(Rectangle())
                        .onTapGesture { model.confirmClearRecent = false }
                    ClearRecentConfirmCard(count: store.items.count) {
                        model.confirmClearRecent = false
                    } onConfirm: {
                        model.confirmClearRecent = false
                        model.clearRecent(store: store)
                    }
                    .padding(12)
                }
            } else if model.pinPrompt != nil {
                ZStack {
                    Color.black.opacity(0.30)
                        .contentShape(Rectangle())
                        .onTapGesture { model.pinPrompt = nil }
                    PinPromptView(model: model, pinboard: pinboard).padding(12)
                }
            } else if let inspected = model.inspectedSecretItem {
                ZStack {
                    Color.black.opacity(0.32)
                        .contentShape(Rectangle())
                        .onTapGesture { model.closeSecretInspector() }
                    SecretInspectorOverlay(item: inspected, model: model).padding(12)
                }
            }
        }
        .overlay(alignment: .bottom) {
            if !model.multiSelectedIDs.isEmpty {
                BatchActionBar(model: model, store: store)
                    .padding(.bottom, 26)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.24, dampingFraction: 0.82), value: model.multiSelectedIDs.isEmpty)
        .overlayPreferenceValue(TopBarHoverTooltipPreferenceKey.self) { entries in
            TopBarHoverTooltipLayer(entries: entries)
        }
        .onDrop(of: Self.dropTypes, isTargeted: Binding(
            get: { model.drawerDropTargeted },
            set: { targeted in
                let next = model.draggingItemID == nil ? targeted : false
                if model.drawerDropTargeted != next { model.drawerDropTargeted = next }
            }
        )) { providers in
            guard model.draggingItemID == nil, model.shelf == .recent else { return false }
            model.onDropProviders?(providers, nil)
            return true
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            BrandMark().frame(width: 18, height: 18)
            Text("PolaClip").font(.system(size: 13, weight: .bold, design: .rounded))
            Text(L10n.tr("拍立贴")).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
            Spacer()
            if model.shelf == .recent && !store.items.isEmpty {
                Button { model.confirmClearRecent = true } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.plain)
                .help(L10n.fmt("清空「最近」全部 %@ 项（二次确认，不影响常驻常用与密钥）", String(describing: store.items.count)))
                .topBarHoverTooltip(title: L10n.tr("清空最近"), detail: L10n.tr("清空临时记录，不影响常驻常用与密钥"))
            }
            TempSessionHeaderButton(iconSize: 12)
                .topBarHoverTooltip(title: L10n.tr("临时互联"), detail: L10n.tr("纯内存端到端临时会话，不影响永久同步组"))
            let syncHasAlert: Bool = {
                if case .error = sync.state { return true }
                return !sync.incompatiblePinSyncPeers.isEmpty || (sync.group?.isOwner == true && !sync.relayReportedLeft.isEmpty)
            }()
            if syncHasAlert {
                SyncDot(state: sync.state,
                        hasLan: sync.otherDevices.contains(where: \.isLanDirect),
                        hasWarning: true)
            }
            UpdateHeaderButton(updater: updater) { checkNow in
                if let open = model.onOpenUpdater { open(checkNow) } else { UpdateWindowController.shared.showUpdate(checkNow: checkNow) }
            }
            .topBarHoverTooltip(
                title: updater.topBarPillLabel == nil ? L10n.tr("检查更新") : L10n.tr("发现新版本"),
                detail: updater.topBarPillLabel == nil ? L10n.tr("当前已是最新版，点按检查") : L10n.tr("点按查看更新说明并一键升级")
            )
            Button { model.pinned.toggle(); model.onPinChanged?(model.pinned) } label: {
                Image(systemName: model.pinned ? "pin.fill" : "pin")
                    .rotationEffect(.degrees(model.pinned ? 0 : 35))
                    .foregroundStyle(model.pinned ? Paper.accent : .secondary)
            }
            .buttonStyle(.plain)
            .help(model.pinned ? L10n.tr("已锁钉：抽屉常驻") : L10n.tr("锁钉：保持抽屉展开"))
            .topBarHoverTooltip(
                title: model.pinned ? L10n.tr("取消锁钉") : L10n.tr("锁钉常驻"),
                detail: model.pinned ? L10n.tr("移出后自动收起抽屉") : L10n.tr("保持抽屉展开，便于连续复制")
            )
            Button { model.onOpenSettings?() } label: {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: "gearshape").foregroundStyle(.secondary)
                    if settings.unreadUpdateBadgeCount > 0 {
                        Circle()
                            .fill(Color(nsColor: .systemBlue))
                            .frame(width: 6, height: 6)
                            .offset(x: 2, y: -2)
                    }
                }
            }
                .buttonStyle(.plain)
                .help(settings.unreadUpdateBadgeCount > 0 ? L10n.fmt("设置（有 %@ 项新改动）", String(describing: settings.unreadUpdateBadgeCount)) : L10n.tr("设置"))
                .topBarHoverTooltip(title: L10n.tr("偏好设置"), detail: L10n.tr("管理跨设备同步、快捷键与隐私"))
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 10)
    }

    private var cards: some View {
        let items = model.visibleItems(store)
        return ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(spacing: 16) {
                    if let group = model.shelf.groupName {
                        AddPinnedCard(width: cardWidth, height: 70) { model.beginManualAdd(group: group) }
                    } else if items.isEmpty {
                        EmptyDrawer().padding(.top, 40)
                    }
                    ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                        PolaroidCardView(item: item, model: model, index: idx, width: cardWidth)
                            .id(item.id)
                            .opacity(model.presented ? 1 : 0)
                            .offset(x: model.presented ? 0 : (model.side == .left ? -18 : 18), y: model.presented ? 0 : -10)
                            .animation(.spring(response: 0.34, dampingFraction: 0.76).delay(Double(min(idx, 10)) * 0.04),
                                       value: model.presented)
                            .transition(.asymmetric(insertion: .move(edge: .top).combined(with: .opacity),
                                                    removal: .opacity))
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .animation(.spring(response: 0.4, dampingFraction: 0.8), value: items.map(\.id))
            }
            .onChange(of: model.scrollRevealRequest) { _, req in
                guard let id = req?.id else { return }
                withAnimation(.easeOut(duration: 0.18)) { proxy.scrollTo(id, anchor: .center) }
            }
        }
    }

    private var footer: some View {
        Text(L10n.tr("⌘ 点击多选 · ⌘1–9 复制 · ↑↓ 选择 · Tab 切换分组 · ⌥ 翻看密钥 · Esc 收起"))
            .font(.system(size: 9.5, weight: .medium))
            .foregroundStyle(.tertiary)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
    }
}

struct EmptyDrawer: View {
    var body: some View {
        VStack(spacing: 8) {
            BrandMark().frame(width: 34, height: 34).opacity(0.85)
            Text(L10n.tr("还没有拍立贴")).font(.system(size: 13, weight: .semibold))
            Text(L10n.tr("复制文字、截图，或把图片拖进来\n其它设备复制的内容也会出现在这里"))
                .font(.system(size: 11)).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
    }
}

/// Shared native AppKit multi-item dragging builder used by both the `拖出 N 项` pill
/// and directly dragging any multi-selected card. Exports standardized file URLs +
/// fanned thumbnail previews so Electron (T3 Code), WeChat, Slack, and Finder receive all items.
@MainActor
enum MultiItemDragBuilder {
    static func dragItems(for items: [ClipItem], anchor: NSPoint) -> [NSDraggingItem] {
        var result: [NSDraggingItem] = []
        let total = items.count
        for (idx, item) in items.enumerated() {
            let writer: NSPasteboardWriting?
            if item.kind == .image, let url = item.imageURL {
                writer = ClipStore.portableDragFile(for: url).standardizedFileURL as NSURL
            } else if let text = item.text, !text.isEmpty {
                writer = text as NSString
            } else {
                writer = nil
            }
            guard let w = writer else { continue }
            let di = NSDraggingItem(pasteboardWriter: w)
            let offset = CGFloat(min(idx, 4)) * 7
            let preview = previewImage(for: item, index: idx, total: total)
            let sz = preview.size
            di.setDraggingFrame(
                NSRect(x: anchor.x - sz.width * 0.5 + offset,
                       y: anchor.y - sz.height * 0.5 + offset,
                       width: sz.width,
                       height: sz.height),
                contents: preview
            )
            result.append(di)
        }
        return result
    }

    private static func previewImage(for item: ClipItem, index: Int, total: Int) -> NSImage {
        if item.kind == .image, let url = item.imageURL {
            // Strictly memory-cache-only during mouseDragged so starting a drag never blocks
            // the main thread on disk decoding.
            let thumb = Thumbnails.cachedImage(for: url, maxPixel: Thumbnails.cardPixelSize)
                ?? Thumbnails.cachedImage(for: url, maxPixel: Thumbnails.previewPixelSize)
            let w: CGFloat = 78, h: CGFloat = 78
            return NSImage(size: NSSize(width: w, height: h), flipped: true) { r in
                let card = r.insetBy(dx: 2, dy: 2)
                NSColor.white.setFill()
                NSBezierPath(roundedRect: card, xRadius: 5, yRadius: 5).fill()
                NSColor.black.withAlphaComponent(0.18).setStroke()
                let border = NSBezierPath(roundedRect: card, xRadius: 5, yRadius: 5)
                border.lineWidth = 0.8
                border.stroke()

                let inner = card.insetBy(dx: 4, dy: 4)
                if let thumb {
                    NSGraphicsContext.current?.saveGraphicsState()
                    NSBezierPath(roundedRect: inner, xRadius: 3, yRadius: 3).addClip()
                    let imgSize = thumb.size
                    let scale = max(inner.width / max(1, imgSize.width), inner.height / max(1, imgSize.height))
                    let drawW = imgSize.width * scale
                    let drawH = imgSize.height * scale
                    let drawRect = NSRect(x: inner.midX - drawW * 0.5, y: inner.midY - drawH * 0.5, width: drawW, height: drawH)
                    thumb.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1.0, respectFlipped: true, hints: nil)
                    NSGraphicsContext.current?.restoreGraphicsState()
                } else {
                    NSColor.systemGray.withAlphaComponent(0.18).setFill()
                    NSBezierPath(roundedRect: inner, xRadius: 3, yRadius: 3).fill()
                }

                if index == 0 && total > 1 {
                    let badgeRect = NSRect(x: r.maxX - 24, y: 2, width: 22, height: 18)
                    Paper.accentNS.setFill()
                    NSBezierPath(roundedRect: badgeRect, xRadius: 9, yRadius: 9).fill()
                    let s = "\(total)" as NSString
                    let a: [NSAttributedString.Key: Any] = [
                        .font: NSFont.systemFont(ofSize: 10.5, weight: .bold),
                        .foregroundColor: NSColor.white,
                    ]
                    let ssz = s.size(withAttributes: a)
                    s.draw(at: NSPoint(x: badgeRect.midX - ssz.width * 0.5, y: badgeRect.midY - ssz.height * 0.5), withAttributes: a)
                }
                return true
            }
        }
        let labelText: String
        if total > 1 {
            labelText = L10n.fmt("%@ 项内容", String(describing: total))
        } else {
            let raw = (item.text ?? item.title ?? L10n.tr("内容"))
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "\n", with: " ")
            labelText = raw.count > 12 ? String(raw.prefix(11)) + "…" : (raw.isEmpty ? L10n.tr("1 项内容") : raw)
        }
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: NSColor.white,
        ]
        let s = labelText as NSString
        let sz = s.size(withAttributes: attrs)
        let pillW = max(84, min(170, ceil(sz.width) + 24))
        return NSImage(size: NSSize(width: pillW, height: 28), flipped: true) { r in
            Paper.accentNS.withAlphaComponent(0.92).setFill()
            NSBezierPath(roundedRect: r, xRadius: 14, yRadius: 14).fill()
            s.draw(at: NSPoint(x: (r.width - sz.width) / 2, y: (r.height - sz.height) / 2), withAttributes: attrs)
            return true
        }
    }
}

/// Floating pill bar shown when cards are multi-selected via ⌘+click / ⇧+click.
/// Includes a native AppKit multi-file/multi-text `NSDraggingSession` handle.
struct BatchActionBar: View {
    @ObservedObject var model: DrawerModel
    @ObservedObject var store: ClipStore

    var body: some View {
        let items = model.selectedItems(in: store)
        let isPinnedShelf = model.shelf != .recent
        HStack(spacing: 6) {
            Text(L10n.fmt("已选 %@ 项", String(describing: items.count)))
                .font(.system(size: 11, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(.primary)
                .fixedSize()
            MultiDragHandle(
                items: items,
                onStart: {
                    model.draggingItemID = items.first?.id
                    model.nativeDragActive = true
                    model.onBatchDragStart?()
                },
                onEnd: { op, pt in
                    model.nativeDragActive = false
                    model.onBatchDragEnd?(op, pt)
                },
                onClick: {
                    model.batchCopy(store: store)
                }
            )
            .frame(width: 78, height: 22)
            .help(L10n.fmt("按住拖出全部 %@ 项到 T3 / 微信 / 访达（或直接拖任意已选卡片）；轻点可批量复制", String(describing: items.count)))
            Button {
                model.batchCopy(store: store)
            } label: {
                HStack(spacing: 3.5) {
                    Image(systemName: "doc.on.doc")
                    Text(L10n.tr("复制"))
                }
                .font(.system(size: 10.5, weight: .semibold))
                .fixedSize()
                .padding(.horizontal, 8.5).padding(.vertical, 4)
                .background(Capsule().fill(Color.primary.opacity(0.08)))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help(L10n.fmt("批量复制已选 %@ 项 (Return)", String(describing: items.count)))
            Button {
                model.batchDelete(store: store)
            } label: {
                HStack(spacing: 3.5) {
                    Image(systemName: "trash")
                    Text(isPinnedShelf ? L10n.tr("移出") : L10n.tr("删除"))
                }
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(Color.red)
                .fixedSize()
                .padding(.horizontal, 8.5).padding(.vertical, 4)
                .background(Capsule().fill(Color.red.opacity(0.11)))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help(isPinnedShelf ? L10n.fmt("从常驻分组移出已选 %@ 项 (⌫)", String(describing: items.count)) : L10n.fmt("删除已选 %@ 项 (⌫)", String(describing: items.count)))
            Button {
                model.clearMultiSelect()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help(L10n.tr("取消多选 (Esc)"))
        }
        .fixedSize()
        .padding(.horizontal, 10)
        .padding(.vertical, 5.5)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Paper.accent.opacity(0.35), lineWidth: 1))
        .shadow(color: .black.opacity(0.22), radius: 10, y: 4)
    }
}

/// Native AppKit dragging source that exports multiple selected cards (file URLs and/or text)
/// in a single `NSDraggingSession` so T3 Code, WeChat, Finder, and Slack receive all items at once.
struct MultiDragHandle: NSViewRepresentable {
    let items: [ClipItem]
    let onStart: () -> Void
    let onEnd: (NSDragOperation, NSPoint) -> Void
    let onClick: () -> Void

    func makeNSView(context: Context) -> MultiDragView {
        let v = MultiDragView()
        v.items = items
        v.onStart = onStart
        v.onEnd = onEnd
        v.onClick = onClick
        return v
    }

    func updateNSView(_ nsView: MultiDragView, context: Context) {
        nsView.items = items
        nsView.onStart = onStart
        nsView.onEnd = onEnd
        nsView.onClick = onClick
        nsView.needsDisplay = true
    }

    final class MultiDragView: NSView, NSDraggingSource {
        var items: [ClipItem] = []
        var onStart: (() -> Void)?
        var onEnd: ((NSDragOperation, NSPoint) -> Void)?
        var onClick: (() -> Void)?
        private var downPoint: NSPoint?
        private var didDrag = false

        override var isFlipped: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func draw(_ dirtyRect: NSRect) {
            let path = NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2)
            Paper.accentNS.setFill()
            path.fill()
            let title = L10n.fmt("拖出 %@ 项", String(describing: items.count)) as NSString
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 10.5, weight: .semibold),
                .foregroundColor: NSColor.white,
            ]
            let sz = title.size(withAttributes: attrs)
            title.draw(at: NSPoint(x: (bounds.width - sz.width) / 2, y: (bounds.height - sz.height) / 2), withAttributes: attrs)
        }

        override func mouseDown(with event: NSEvent) {
            downPoint = convert(event.locationInWindow, from: nil)
            didDrag = false
        }

        override func mouseDragged(with event: NSEvent) {
            guard let start = downPoint else { return }
            let cur = convert(event.locationInWindow, from: nil)
            guard hypot(cur.x - start.x, cur.y - start.y) >= 3 else { return }
            downPoint = nil
            didDrag = true
            let dragItems = MultiItemDragBuilder.dragItems(for: items, anchor: cur)
            guard !dragItems.isEmpty else { return }
            onStart?()
            beginDraggingSession(with: dragItems, event: event, source: self)
        }

        override func mouseUp(with event: NSEvent) {
            let wasClick = downPoint != nil && !didDrag
            downPoint = nil
            didDrag = false
            if wasClick {
                onClick?()
            }
        }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            .copy
        }

        func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            onEnd?(operation, screenPoint)
        }
    }
}

/// Unified zero-lag native AppKit drag overlay attached to every standard card.
/// Handles BOTH single-card and multi-card drags via a single `NSDraggingSession`
/// (eliminating SwiftUI `.onDrag`'s pickup lag), while passing hover, scroll wheel,
/// right-click context menus, and any card-internal button zones straight through to SwiftUI.
struct CardDragOverlay: NSViewRepresentable {
    let itemsProvider: () -> [ClipItem]
    let passthroughRects: [CGRect]
    let onTap: (NSEvent.ModifierFlags) -> Void
    let onStart: ([ClipItem]) -> Void
    let onEnd: ([ClipItem], NSDragOperation, NSPoint) -> Void

    func makeNSView(context: Context) -> OverlayView {
        let v = OverlayView()
        v.itemsProvider = itemsProvider
        v.passthroughRects = passthroughRects
        v.onTap = onTap
        v.onStart = onStart
        v.onEnd = onEnd
        return v
    }

    func updateNSView(_ nsView: OverlayView, context: Context) {
        nsView.itemsProvider = itemsProvider
        nsView.passthroughRects = passthroughRects
        nsView.onTap = onTap
        nsView.onStart = onStart
        nsView.onEnd = onEnd
    }

    final class OverlayView: NSView, NSDraggingSource {
        var itemsProvider: (() -> [ClipItem])?
        var passthroughRects: [CGRect] = []
        var onTap: ((NSEvent.ModifierFlags) -> Void)?
        var onStart: (([ClipItem]) -> Void)?
        var onEnd: (([ClipItem], NSDragOperation, NSPoint) -> Void)?
        private var downPoint: NSPoint?
        private var downModifiers: NSEvent.ModifierFlags = []
        private var didDrag = false
        private var activeDraggedItems: [ClipItem] = []

        override var isFlipped: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func hitTest(_ point: NSPoint) -> NSView? {
            let local = convert(point, from: superview)
            guard bounds.contains(local) else { return nil }
            // Let card-internal floating action pills (OCR, Markdown strip, Explode, Open Link) handle their own clicks.
            for rect in passthroughRects where rect.contains(local) {
                return nil
            }
            guard let ev = NSApp.currentEvent else { return nil }
            switch ev.type {
            case .leftMouseDown, .leftMouseDragged, .leftMouseUp:
                return self
            default:
                return nil
            }
        }

        override func mouseDown(with event: NSEvent) {
            downPoint = convert(event.locationInWindow, from: nil)
            downModifiers = event.modifierFlags
            didDrag = false
        }

        override func mouseDragged(with event: NSEvent) {
            guard let start = downPoint else { return }
            let cur = convert(event.locationInWindow, from: nil)
            guard hypot(cur.x - start.x, cur.y - start.y) >= 5 else { return }
            downPoint = nil
            didDrag = true
            let items = itemsProvider?() ?? []
            let dragItems = MultiItemDragBuilder.dragItems(for: items, anchor: cur)
            guard !dragItems.isEmpty else { return }
            activeDraggedItems = items
            onStart?(items)
            beginDraggingSession(with: dragItems, event: event, source: self)
        }

        override func mouseUp(with event: NSEvent) {
            let wasClick = downPoint != nil && !didDrag
            let mods = downModifiers.union(event.modifierFlags)
            downPoint = nil
            downModifiers = []
            didDrag = false
            if wasClick {
                onTap?(mods)
            }
        }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            .copy
        }

        func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            let dragged = activeDraggedItems
            activeDraggedItems = []
            onEnd?(dragged, operation, screenPoint)
        }
    }
}

struct SyncDot: View {
    let state: CrossSync.ConnectionState
    var hasLan: Bool = false
    var hasWarning: Bool = false

    var body: some View {
        Group {
            if case .error = state {
                Circle().fill(Color.red).frame(width: 6.5, height: 6.5)
            } else if case .disabled = state {
                Circle().fill(Color.gray.opacity(0.45)).frame(width: 6, height: 6)
            } else if hasWarning {
                Circle().fill(Color.orange).frame(width: 6.5, height: 6.5)
            } else if case .connected = state, hasLan {
                Image(systemName: "bolt.fill")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(Color.green)
            } else if case .connected = state {
                Circle().fill(Color.green).frame(width: 6.5, height: 6.5)
            } else {
                Circle().fill(Color.orange).frame(width: 6, height: 6)
            }
        }
        .help(helpText)
    }

    private var helpText: String {
        if hasWarning { return L10n.tr("跨设备同步：有设备需要注意（可在设置中查看）") }
        if case .connected = state, hasLan { return L10n.tr("跨设备同步：局域网高速直连") }
        if case .connected = state { return L10n.tr("跨设备同步：端到端加密在线") }
        return L10n.fmt("跨设备同步：%@", String(describing: state.label))
    }
}

/// `全部` plus every other online device. Click to filter; drop a card on
/// a device to send it to that device only.
struct DevicePortsBar: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var model: DrawerModel
    @ObservedObject var sync: CrossSync
    @ObservedObject var store: ClipStore
    @ObservedObject private var settings = PolaSettings.shared

    static let maxPillLabelLength = 18

    /// Preferred pill text: user alias if set, otherwise the device's actual
    /// name (so multiple Macs stay distinguishable), falling back to platform.
    static func displayLabel(for dev: CrossSync.RemoteDevice, aliases: [String: String]) -> String {
        let alias = aliases[dev.id]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let raw = alias.isEmpty ? dev.name.trimmingCharacters(in: .whitespacesAndNewlines) : alias
        let chosen = raw.isEmpty ? dev.sourcePlatform.label(deviceName: dev.name) : raw
        if chosen.count > maxPillLabelLength {
            return String(chosen.prefix(maxPillLabelLength - 1)) + "…"
        }
        return chosen
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                pill(key: nil, label: L10n.tr("全部"), symbol: "square.stack", color: .secondary, device: nil)
                ForEach(sync.otherDevices) { dev in
                    let label = Self.displayLabel(for: dev, aliases: settings.deviceAliases)
                    let did = dev.deviceID ?? ""
                    let warnText: String? = (!did.isEmpty && sync.relayReportedLeft.contains(did))
                        ? L10n.tr("中继报告已退出")
                        : ((!did.isEmpty && sync.incompatiblePinSyncPeers.contains(did)) ? L10n.tr("对方版本过旧，常驻条目未同步") : nil)
                    let routeText = dev.isLanDirect ? L10n.tr("局域网直连") : L10n.tr("端到端加密在线")
                    pill(key: dev.id, label: label,
                         symbol: dev.sourcePlatform.symbol, color: dev.sourcePlatform.sprocketColor, device: dev)
                        .help(L10n.fmt("%@（%@）· 点击筛选，拖卡片到这里定向发送", String(describing: dev.name), String(describing: warnText ?? routeText)))
                }
                if sync.otherDevices.isEmpty {
                    Button {
                        if let openSync = model.onOpenSyncSettings {
                            openSync()
                        } else {
                            model.onOpenSettings?()
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: sync.isEnabled ? "qrcode" : "lock.shield")
                                .font(.system(size: 10, weight: .semibold))
                            Text(sync.isEnabled ? L10n.tr("添加设备") : L10n.tr("开启 E2EE 同步"))
                                .font(.system(size: 10.5, weight: .medium))
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .foregroundStyle(sync.isEnabled ? Color.secondary : Paper.accent)
                        .background(
                            Capsule().fill(sync.isEnabled ? Color.primary.opacity(0.05) : Paper.accent.opacity(0.11))
                        )
                        .overlay(
                            Capsule().strokeBorder(
                                sync.isEnabled ? Color.primary.opacity(0.10) : Paper.accent.opacity(0.32),
                                lineWidth: 0.75
                            )
                        )
                    }
                    .buttonStyle(.plain)
                    .help(sync.isEnabled
                          ? L10n.tr("当前暂无其它在线设备 · 点按打开「跨设备同步」添加手机或电脑")
                          : L10n.tr("内置局域网与 E2EE 跨网同步 · 点按 30 秒配对手机或其他电脑"))
                    .padding(.leading, 2)
                }
            }
            .padding(.vertical, 2)
        }
    }

    @ViewBuilder
    private func pill(key: String?, label: String, symbol: String, color: Color, device: CrossSync.RemoteDevice?) -> some View {
        let selected = model.filterKey == key
        let targeted = device != nil && model.dropTargetKey == device?.id
        let activeFill = scheme == .dark ? Color.white.opacity(0.92) : Color(red: 0.125, green: 0.125, blue: 0.140)
        let activeFg = scheme == .dark ? Color(red: 0.10, green: 0.10, blue: 0.12) : Color.white
        HStack(spacing: 4) {
            if let device {
                let did = device.deviceID ?? ""
                let hasWarning = !did.isEmpty && (sync.incompatiblePinSyncPeers.contains(did)
                    || sync.relayReportedLeft.contains(did))
                if hasWarning {
                    Circle().fill(Color.orange).frame(width: 5.5, height: 5.5)
                } else if device.isLanDirect {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(selected ? Color.green : Color.green)
                } else {
                    Circle().fill(Color.green).frame(width: 5.5, height: 5.5)
                }
            }
            Image(systemName: symbol).font(.system(size: 10, weight: .semibold))
            Text(label).font(.system(size: 11, weight: .semibold)).lineLimit(1)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .foregroundStyle(selected ? activeFg : Color.primary)
        .background(
            Capsule().fill(selected ? activeFill : Color.primary.opacity(0.07))
        )
        .overlay(Capsule().strokeBorder(targeted ? Paper.accent : (device != nil && !selected ? Color.primary.opacity(0.14) : .clear),
                                        lineWidth: targeted ? 2 : 0.9))
        .scaleEffect(targeted ? 1.12 : 1)
        .animation(.spring(response: 0.25, dampingFraction: 0.6), value: targeted)
        .background(DemoAnchor(key: DemoMode.portAnchor(device?.name ?? "")))
        .contentShape(Capsule())
        .onTapGesture { model.filterKey = key }
        .onDrop(of: DrawerView.dropTypes, isTargeted: Binding(
            get: { targeted },
            set: { on in
                guard let device else { return }
                if on { model.dropTargetKey = device.id } else if model.dropTargetKey == device.id { model.dropTargetKey = nil }
            })) { providers in
            guard let device else { return false }
            if let id = model.draggingItemID, let item = model.item(id: id, store: store) {
                model.onSendToDevice?(item, device)
            } else {
                model.onDropProviders?(providers, device)
            }
            return true
        }
    }
}

/// The small PolaClip mark at the top of the drawer, what the breathing dot
/// grows into: the final brand glyph (eyelet clip over a square card, three
/// lines) on a paper face, with the single vermilion chin dash.
struct BrandMark: View {
    var body: some View {
        Canvas { ctx, size in
            let k = min(size.width, size.height) / MenuBarIcon.size.width
            ctx.scaleBy(x: k, y: k)
            let face = CGRect(x: 2.35, y: 4.0, width: 13.3, height: 12.6)
            ctx.fill(Path(roundedRect: face, cornerRadius: 1), with: .color(Paper.light))
            ctx.stroke(Path(MenuBarIcon.card().cgPath), with: .color(.primary),
                       style: StrokeStyle(lineWidth: 1.35, lineCap: .round, lineJoin: .round))
            for line in MenuBarIcon.lines {
                ctx.fill(Path(roundedRect: line, cornerRadius: line.height / 2), with: .color(Paper.inkLight))
            }
            ctx.fill(Path(MenuBarIcon.clip().cgPath), with: .color(.primary), style: FillStyle(eoFill: true))
            let dash = MenuBarIcon.chinDash
            ctx.fill(Path(roundedRect: dash, cornerRadius: dash.height / 2), with: .color(Paper.vermilion))
        }
    }
}

// MARK: - Hover preview

/// Tier-2 calm hover preview card (T3-style compact floating popover):
/// reuses lightweight 720px preview cache (never decodes full HD on hover)
/// and offers one-tap / Space entry into the Tier-3 HD lightbox.
struct PreviewView: View {
    @ObservedObject var item: ClipItem
    @ObservedObject var model: DrawerModel
    @ObservedObject private var settings = PolaSettings.shared
    let revealed: Bool
    @Environment(\.colorScheme) private var scheme
    @State private var previewImage: NSImage?

    static let maxImageWidth: CGFloat = 320
    static let maxImageHeight: CGFloat = 250
    static let textPreviewWidth: CGFloat = 320
    static let textPreviewMaxHeight: CGFloat = 240

    private var previewText: String {
        if item.isEffectiveSecret && !revealed { return item.displayText }
        if item.looksLikeMarkdown && model.isMarkdownStripped(for: item), let text = item.text {
            return MarkdownStripper.strip(text)
        }
        return PolaSettings.shared.maskSecrets ? item.displayText : (item.text ?? "")
    }

    /// Deterministic aspect-fitted preview size computed purely from `item.imageSize`
    /// so `NSHostingView.fittingSize` never blocks waiting for disk image decoding.
    private var fittedImageSize: CGSize? {
        let sz = item.imageSize
        guard sz.width > 0, sz.height > 0 else { return nil }
        let scale = min(Self.maxImageWidth / sz.width, Self.maxImageHeight / sz.height, 1.0)
        return CGSize(width: max(80, (sz.width * scale).rounded()), height: max(60, (sz.height * scale).rounded()))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            switch item.kind {
            case .image:
                if let url = item.imageURL {
                    let cachedPreview = Thumbnails.cachedImage(for: url, maxPixel: Thumbnails.previewPixelSize)
                    let displayImg = cachedPreview ?? previewImage ?? Thumbnails.cachedImage(for: url, maxPixel: Thumbnails.cardPixelSize)
                    Group {
                        if let img = displayImg {
                            Image(nsImage: img).resizable().aspectRatio(contentMode: .fit)
                        } else {
                            RoundedRectangle(cornerRadius: 6)
                                .fill(Color.gray.opacity(0.16))
                                .overlay(Image(systemName: "photo").foregroundStyle(.tertiary))
                        }
                    }
                    .frame(
                        width: fittedImageSize?.width,
                        height: fittedImageSize?.height
                    )
                    .frame(maxWidth: Self.maxImageWidth, maxHeight: Self.maxImageHeight)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .task(id: url) {
                        if Thumbnails.cachedImage(for: url, maxPixel: Thumbnails.previewPixelSize) != nil { return }
                        let decoded = await Thumbnails.loadAsync(for: url, maxPixel: Thumbnails.previewPixelSize)
                        if !Task.isCancelled {
                            previewImage = decoded
                        }
                    }
                }
            case .text, .link, .secret:
                ScrollView(showsIndicators: false) {
                    Text(previewText)
                        .font(.system(size: 11.5, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
                .frame(maxHeight: Self.textPreviewMaxHeight)
            }
            HStack(spacing: 5) {
                Image(systemName: item.sender.sourcePlatform.symbol)
                Text(item.isRemote ? item.sender.name : (item.sourceApp ?? L10n.tr("本机")))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text("·")
                Text(PolaroidCardView.time(item.date))
                if item.kind == .image, item.imageSize.width > 0 {
                    Text("· \(Int(item.imageSize.width))×\(Int(item.imageSize.height))")
                }
                // A secret's length is part of what it hides (A6).
                if let t = item.text, item.kind != .image, !item.isEffectiveSecret || revealed { Text(L10n.fmt("· %@ 字", String(describing: t.count))) }
                if item.looksLikeMarkdown {
                    Text(model.isMarkdownStripped(for: item) ? L10n.tr("· 已去 MD") : L10n.tr("· MD"))
                        .foregroundStyle(Paper.accent)
                }
                Spacer(minLength: 4)
                if item.kind == .image {
                    Button {
                        model.openHDPreview(item)
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.system(size: 8.5, weight: .bold))
                            Text(L10n.tr("空格高清"))
                        }
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.primary.opacity(0.07)))
                    }
                    .buttonStyle(.plain)
                    .help(L10n.tr("按空格键或点此查看全分辨率高清大图"))
                }
            }
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(settings.highContrastMode ? Color.primary.opacity(0.86) : Color.secondary)
        }
        .padding(10)
        .frame(width: item.kind == .image ? nil : Self.textPreviewWidth)
        .fixedSize(horizontal: item.kind == .image, vertical: true)
        .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(.thinMaterial))
        .glassRim(RoundedRectangle(cornerRadius: 13, style: .continuous))
    }
}

// MARK: - Edge toast

struct ToastView: View {
    let symbol: String
    let title: String
    let detail: String?

    /// Transparent padding around the shadow so `FloatingPanel` never hard-clips it into a rectangle.
    static let shadowHorizontalInset: CGFloat = 18
    static let shadowTopInset: CGFloat = 10
    static let shadowBottomInset: CGFloat = 18

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Paper.accent)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 12.5, weight: .semibold))
                if let detail { Text(detail).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary) }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Capsule().fill(.thinMaterial))
        .glassRim(Capsule())
        .shadow(color: .black.opacity(0.16), radius: 10, y: 4)
        .padding(.horizontal, Self.shadowHorizontalInset)
        .padding(.top, Self.shadowTopInset)
        .padding(.bottom, Self.shadowBottomInset)
        .fixedSize()
    }
}

/// Compact in-tray secondary confirmation card before clearing all 「最近」 items.
struct ClearRecentConfirmCard: View {
    let count: Int
    let onCancel: () -> Void
    let onConfirm: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "trash.fill")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.red)
                Text(L10n.fmt("清空「最近」全部 %@ 项？", String(describing: count)))
                    .font(.system(size: 13.5, weight: .bold))
            }
            Text(L10n.tr("仅清空本机「最近」临时记录，常驻「常用」「密钥」与自定义分组不会受影响。"))
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Text(L10n.tr("Esc 取消 · Return 确认"))
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                Spacer()
                Button(L10n.tr("取消"), action: onCancel)
                Button(L10n.tr("确认清空"), role: .destructive, action: onConfirm)
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
            }
        }
        .padding(14)
        .frame(maxWidth: 340)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(nsColor: .windowBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.red.opacity(0.32), lineWidth: 1.1)
        )
        .shadow(color: .black.opacity(0.32), radius: 18, y: 8)
        .controlSize(.regular)
        .transition(.scale(scale: 0.96).combined(with: .opacity))
    }
}
