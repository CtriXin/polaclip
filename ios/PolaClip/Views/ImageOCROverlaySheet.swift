import SwiftUI
import UIKit

struct ImageOCROverlaySheet: View {
    @Environment(\.dismiss) private var dismiss
    let image: UIImage
    let blocks: [ImageOCR.LineBlock]
    @State private var selected: Set<Int> = []
    @State private var marquee: CGRect?
    @State private var dragBase: Set<Int> = []
    @State private var bangText: String?
    @State private var showBang = false
    @State private var notice: String?
    @ObservedObject private var speaker = SystemSpeechSpeaker.shared
    private var selection: String {
        blocks.filter { selected.contains($0.id) }.map(\.text).joined(separator: "\n")
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                HStack {
                    Text("轻点或拖动框选 · 复杂排版建议核对").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("全选") { selected = Set(blocks.map(\.id)) }
                    Button("清空") { selected = [] }
                }.padding(.horizontal, 16)
                GeometryReader { geometry in
                    let fitted = ImageOCR.fittedRect(image: image.size, container: geometry.size)
                    ZStack(alignment: .topLeading) {
                        Image(uiImage: image).resizable().scaledToFit()
                            .frame(width: geometry.size.width, height: geometry.size.height)
                        ForEach(blocks) { block in
                            let rect = ImageOCR.displayRect(block.box, in: fitted)
                            RoundedRectangle(cornerRadius: 3)
                                .fill(PolaTheme.cobalt.opacity(selected.contains(block.id) ? 0.42 : 0.12))
                                .overlay(RoundedRectangle(cornerRadius: 3).stroke(PolaTheme.cobalt, lineWidth: selected.contains(block.id) ? 2 : 1))
                                .frame(width: rect.width, height: rect.height).offset(x: rect.minX, y: rect.minY)
                                .onTapGesture {
                                    if !selected.insert(block.id).inserted { selected.remove(block.id) }
                                }
                                .accessibilityLabel(block.text)
                                .accessibilityAddTraits(selected.contains(block.id) ? [.isSelected, .isButton] : .isButton)
                        }
                        if let marquee {
                            Rectangle().fill(PolaTheme.coral.opacity(0.12))
                                .overlay(Rectangle().stroke(PolaTheme.coral, style: StrokeStyle(lineWidth: 1, dash: [4])))
                                .frame(width: marquee.width, height: marquee.height).offset(x: marquee.minX, y: marquee.minY)
                                .allowsHitTesting(false)
                        }
                    }
                    .contentShape(Rectangle())
                    .simultaneousGesture(DragGesture(minimumDistance: 8)
                        .onChanged { value in
                            if marquee == nil { dragBase = selected }
                            let rect = CGRect(x: min(value.startLocation.x, value.location.x), y: min(value.startLocation.y, value.location.y),
                                              width: abs(value.location.x - value.startLocation.x), height: abs(value.location.y - value.startLocation.y))
                            marquee = rect
                            selected = dragBase.union(blocks.filter { ImageOCR.displayRect($0.box, in: fitted).intersects(rect) }.map(\.id))
                        }
                        .onEnded { _ in marquee = nil; dragBase = [] })
                }
                if let notice { Text(notice).font(.footnote).foregroundStyle(PolaTheme.coral).padding(.horizontal) }
            }
            .background(PolaTheme.paper)
            .navigationTitle("识别文字（原位框选）")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("完成") { dismiss() } } }
            .safeAreaInset(edge: .bottom) {
                ViewThatFits {
                    HStack(spacing: 14) { actions }
                    VStack(spacing: 12) { actions }
                }
                .font(.subheadline.weight(.bold)).padding(16).frame(maxWidth: .infinity).background(PolaTheme.card)
            }
            .onDisappear { SystemSpeechSpeaker.shared.stop() }
            .sheet(isPresented: $showBang) { BigBangSheet(text: bangText ?? "") }
        }
    }

    @ViewBuilder private var actions: some View {
        Button("💥 分词炸开") { bangText = selection; showBang = true }
            .disabled(selected.isEmpty)
        Button("📋 复制选区") {
            PolaClipSyncClient.writePasteboard(text: selection, expiresAfter: 60)
            notice = "已复制选区（仅本机，60 秒后清除）"
        }
        .disabled(selected.isEmpty)
        Button(PolaCast.buttonTitle(isSpeaking: speaker.isSpeaking)) {
            PolaCast.speak(selection) { notice = $0 }
        }
        .disabled(selected.isEmpty && !speaker.isSpeaking)
    }
}
