import AppKit
import SwiftUI
import XCTest
@testable import PolaClip

final class AppUpdaterVisualHighlightsTests: XCTestCase {

    func testReleaseNoteEntryDecodesWithAndWithoutHighlights() throws {
        let json = """
        {
          "schema": 1,
          "releases": [
            {
              "version": "1.0.0",
              "build": 48,
              "date": "2026-12-02",
              "features": ["暗房标注器新增指针工具与悬浮样式面板"],
              "improvements": ["4 款画廊相纸文字卡去灰雾并提升对比度"],
              "fixes": ["修复 OCR 框选点击命中错位"],
              "highlights": [
                {
                  "title": "暗房标注器：悬浮样式条 + 指针缩放 + 仅文字无底",
                  "caption": "顶部主栏大幅留白并保留 Shift 直线引导，颜色、字号与线宽收入悬浮子面板，落笔即收。",
                  "imageUrl": "https://polaclip.evilsngx.ccwu.cc/downloads/releases/b48/annotator-popover.png",
                  "badge": "新体验"
                }
              ]
            },
            {
              "version": "1.0.0",
              "build": 47,
              "date": "2026-12-02",
              "features": ["4 款画廊相纸风格自由切换"]
            }
          ]
        }
        """
        let manifest = try JSONDecoder().decode(UpdateManifest.self, from: Data(json.utf8))
        XCTAssertEqual(manifest.releases.count, 2)
        XCTAssertEqual(manifest.releases[0].highlights.count, 1)
        XCTAssertEqual(manifest.releases[0].highlights[0].badge, "新体验")
        XCTAssertEqual(manifest.releases[0].highlights[0].title, "暗房标注器：悬浮样式条 + 指针缩放 + 仅文字无底")
        // Legacy release entries without highlights decode cleanly to empty array
        XCTAssertTrue(manifest.releases[1].highlights.isEmpty)
    }

    @MainActor
    func testVisualReleaseNotesViewRendersCrispPreviewCards() throws {
        let rawDir = "/Users/xin/auto-skills/polaclip/media-kit/raw-ui"
        let img1 = URL(fileURLWithPath: "\(rawDir)/raw-annotator-popover-text.png").absoluteString
        let img2 = URL(fileURLWithPath: "\(rawDir)/raw-photo-pocket-text-4styles.png").absoluteString

        let entry = ReleaseNoteEntry(
            version: "1.0.0",
            build: 48,
            date: "2026-12-02",
            features: [
                "图片便利贴支持原地 OCR 识字与分词炸词，无需返回顶栏暗盒",
                "暗房标注器新增指针工具（V），支持拖拽移动、右下角无级缩放、双击重编辑"
            ],
            improvements: [
                "4 款画廊相纸文字卡去显影灰雾，纯白与柔彩纸面通透清晰"
            ],
            fixes: [
                "修复 OCR 框选浮层点击上方文字块错位高亮底部的问题"
            ],
            highlights: [
                ReleaseHighlight(
                    title: "暗房标注器：悬浮样式条 + 指针缩放 + 仅文字无底",
                    caption: "顶部主栏大幅留白并常驻保留 Shift 直线引导；颜色、字号（A- / A+）与仅文字/胶囊底收入悬浮子面板，落笔即自动收起。",
                    imageUrl: img1,
                    badge: "新体验"
                ),
                ReleaseHighlight(
                    title: "4 款画廊相纸文字卡：通透无灰雾、高对比墨水",
                    caption: "徕卡白、暗房黑、复古拍立得与柔彩相纸同步联动，正文与来源标头清晰锐利。",
                    imageUrl: img2,
                    badge: "视觉升级"
                )
            ]
        )

        let view = VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                BrandMark().frame(width: 28, height: 28)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("更新到 v1.0.0")
                            .font(.system(size: 16, weight: .bold))
                        Text("Build 48")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Paper.vermilion)
                            .padding(.horizontal, 6).padding(.vertical, 1.5)
                            .background(Capsule().fill(Paper.vermilion.opacity(0.12)))
                    }
                    Text("自 v1.0.0 (Build 47) 以来的更新内容")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
            Divider()
            ReleaseNotesListView(releases: [entry]).releaseBodyContent
        }
        .frame(width: 580)
        .background(Color(NSColor.windowBackgroundColor))

        let renderer = ImageRenderer(content: view)
        renderer.scale = 2.0
        renderer.proposedSize = ProposedViewSize(width: 580, height: nil)
        let cg = try XCTUnwrap(renderer.cgImage)
        XCTAssertGreaterThan(cg.width, 1000)

        if let outDir = ProcessInfo.processInfo.environment["POLACLIP_EXPORT_ANNOTATOR_UI"] {
            let dirURL = URL(fileURLWithPath: outDir, isDirectory: true)
            try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
            if let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) {
                try png.write(to: dirURL.appendingPathComponent("whats_new_visual_preview.png"))
            }
        }
    }
}
