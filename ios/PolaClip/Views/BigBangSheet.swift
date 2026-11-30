import SwiftUI

private struct TokenFramesKey: PreferenceKey {
    static var defaultValue: [Int: CGRect] = [:]
    static func reduce(value: inout [Int: CGRect], nextValue: () -> [Int: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

private struct TokenFlow: Layout {
    var spacing: CGFloat = 8
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        positions(width: proposal.width ?? 320, subviews: subviews).1
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let points = positions(width: bounds.width, subviews: subviews).0
        for (index, view) in subviews.enumerated() {
            view.place(at: CGPoint(x: bounds.minX + points[index].x, y: bounds.minY + points[index].y), anchor: .topLeading,
                       proposal: ProposedViewSize(width: min(view.sizeThatFits(.unspecified).width, bounds.width), height: nil))
        }
    }
    private func positions(width: CGFloat, subviews: Subviews) -> ([CGPoint], CGSize) {
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0
        var points: [CGPoint] = []
        for view in subviews {
            let size = view.sizeThatFits(ProposedViewSize(width: width, height: nil))
            if x > 0, x + size.width > width { x = 0; y += rowHeight + spacing; rowHeight = 0 }
            points.append(CGPoint(x: x, y: y))
            x += min(size.width, width) + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return (points, CGSize(width: width, height: y + rowHeight))
    }
}

struct BigBangSheet: View {
    @Environment(\.dismiss) private var dismiss
    let text: String
    @State private var granularity: TokenGranularity = .word
    @State private var selected: Set<Int> = []
    @State private var frames: [Int: CGRect] = [:]
    @State private var painted: Set<Int> = []
    @State private var paintingSelects: Bool?
    @State private var notice: String?
    @ObservedObject private var speaker = SystemSpeechSpeaker.shared
    private var tokens: [ExplodedToken] { TextTokenizer.explode(text, granularity: granularity) }
    private var selection: String { TextTokenizer.joinSelected(tokens, selectedIDs: selected) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Picker("分词粒度", selection: $granularity) {
                        ForEach(TokenGranularity.allCases) { Text($0.title).tag($0) }
                    }.pickerStyle(.segmented)
                    HStack {
                        Text("轻点或按住滑过文字选择").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("全选") { selected = Set(tokens.map(\.id)) }
                        Button("清空") { selected = [] }
                    }
                    TokenFlow {
                        ForEach(tokens) { token in
                            Text(token.text)
                                .font(.body.weight(.medium))
                                .padding(.horizontal, 12).padding(.vertical, 10)
                                .foregroundStyle(selected.contains(token.id) ? .white : PolaTheme.ink)
                                .background(selected.contains(token.id) ? PolaTheme.cobalt : PolaTheme.card,
                                            in: RoundedRectangle(cornerRadius: 9))
                                .background(GeometryReader { geometry in
                                    Color.clear.preference(key: TokenFramesKey.self,
                                                           value: [token.id: geometry.frame(in: .named("tokens"))])
                                })
                                .onTapGesture { toggle(token.id) }
                                .accessibilityAddTraits(selected.contains(token.id) ? [.isSelected, .isButton] : .isButton)
                        }
                    }
                    .coordinateSpace(name: "tokens")
                    .onPreferenceChange(TokenFramesKey.self) { frames = $0 }
                    .highPriorityGesture(DragGesture(minimumDistance: 8, coordinateSpace: .named("tokens"))
                        .onChanged { value in
                            let area = CGRect(x: min(value.startLocation.x, value.location.x), y: min(value.startLocation.y, value.location.y),
                                              width: abs(value.location.x - value.startLocation.x) + 1,
                                              height: abs(value.location.y - value.startLocation.y) + 1)
                            // Only paint chips touched by the finger, not every chip in the enclosing rectangle.
                            for (id, rect) in frames where rect.contains(value.location) || (painted.isEmpty && rect.contains(value.startLocation)) {
                                guard !painted.contains(id), area.intersects(rect) else { continue }
                                if paintingSelects == nil { paintingSelects = !selected.contains(id) }
                                if paintingSelects == true { selected.insert(id) } else { selected.remove(id) }
                                painted.insert(id)
                            }
                        }
                        .onEnded { _ in painted = []; paintingSelects = nil })
                    if let notice { Text(notice).font(.footnote).foregroundStyle(PolaTheme.coral) }
                }.padding(18)
            }
            .background(PolaTheme.paper)
            .navigationTitle("💥 分词炸开")
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("完成") { dismiss() } } }
            .safeAreaInset(edge: .bottom) {
                HStack {
                    Button("复制已选") {
                        PolaClipSyncClient.writePasteboard(text: selection, expiresAfter: 60)
                        notice = "已复制选中文字（仅本机，60 秒后清除）"
                    }
                    .disabled(selection.isEmpty)
                    Spacer()
                    Button(PolaCast.buttonTitle(isSpeaking: speaker.isSpeaking)) {
                        PolaCast.speak(selection) { notice = $0 }
                    }
                    .disabled(selection.isEmpty && !speaker.isSpeaking)
                }
                .font(.subheadline.weight(.bold)).padding(18).background(PolaTheme.card)
            }
            .onDisappear { SystemSpeechSpeaker.shared.stop() }
            .onChange(of: granularity) { _, _ in selected = []; painted = []; paintingSelects = nil }
        }
    }

    private func toggle(_ id: Int) {
        if !selected.insert(id).inserted { selected.remove(id) }
    }
}
