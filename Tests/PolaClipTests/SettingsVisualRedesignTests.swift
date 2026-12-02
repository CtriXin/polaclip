import AppKit
import SwiftUI
import XCTest
@testable import PolaClip

final class SettingsVisualRedesignTests: XCTestCase {

    @MainActor
    func testSettingsHomeSkillsAndEdgeRenderCleanlyAndPreserveLivePreviewContract() throws {
        // Verify existing live-preview contract holds across new .home and .skills tabs
        XCTAssertTrue(SettingsWindowController.wantsLivePreview(windowVisible: true, tab: .edge, livePreview: true))
        XCTAssertFalse(SettingsWindowController.wantsLivePreview(windowVisible: true, tab: .home, livePreview: true))
        XCTAssertFalse(SettingsWindowController.wantsLivePreview(windowVisible: true, tab: .skills, livePreview: true))
        XCTAssertFalse(SettingsWindowController.wantsLivePreview(windowVisible: true, tab: .general, livePreview: true))

        let settings = PolaSettings()
        let sync = CrossSync.shared

        let exportDir = ProcessInfo.processInfo.environment["POLACLIP_EXPORT_SETTINGS_UI"]
        if let exportDir {
            try FileManager.default.createDirectory(at: URL(fileURLWithPath: exportDir, isDirectory: true), withIntermediateDirectories: true)
        }

        // Render pure-SwiftUI snapshots (bypassing AppKit NSScrollView/NSTextField which ImageRenderer omits)
        let homeTab = SettingsHomeTab(settings: settings, sync: sync, onJumpToTab: { _ in }, onTestShutter: {})
        let homeView = HStack(spacing: 0) {
            MockSidebarForSnapshot(selected: .home)
            Rectangle().fill(SettingsCanvasPalette.hairline(.light)).frame(width: 1)
            homeTab.pageContent
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .background(homeTab.homeAmbientBackground)
        }
        .frame(width: 780, height: 650)
        .environment(\.colorScheme, .light)

        let skillsTab = SettingsSkillsTab(settings: settings)
        let skillsView = HStack(spacing: 0) {
            MockSidebarForSnapshot(selected: .skills)
            Rectangle().fill(SettingsCanvasPalette.hairline(.light)).frame(width: 1)
            skillsTab.pageContent
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .background(SettingsCanvasPalette.canvas(.light))
        }
        .frame(width: 780, height: 740)
        .environment(\.colorScheme, .light)

        let edgeVisualCards = HStack(spacing: 0) {
            MockSidebarForSnapshot(selected: .edge)
            Rectangle().fill(SettingsCanvasPalette.hairline(.light)).frame(width: 1)
            VStack(alignment: .leading, spacing: 14) {
                PolaSettingsPageHeader(title: "唤出与外观", subtitle: "所见即所得——直接点选示意卡片，零参数负担")
                PolaSettingsIsland(padding: 16, cornerRadius: 18) {
                    Text("暗盒停靠边缘").font(.system(size: 13, weight: .semibold))
                    PlacementVisualPicker(settings: settings, onChanged: {})
                }
                PolaSettingsIsland(padding: 16, cornerRadius: 18) {
                    Text("暗盒功能栏位置").font(.system(size: 13, weight: .semibold))
                    TrayGripSideVisualPicker(settings: settings)
                }
                PolaSettingsIsland(padding: 16, cornerRadius: 18) {
                    Text("顶边提示样式").font(.system(size: 13, weight: .semibold))
                    TopGlowVisualPicker(settings: settings, onChanged: {})
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(SettingsCanvasPalette.canvas(.light))
        }
        .frame(width: 780, height: 820)
        .environment(\.colorScheme, .light)

        let privacyTab = PrivacyTab(settings: settings, sync: sync)
        let privacyView = HStack(spacing: 0) {
            MockSidebarForSnapshot(selected: .privacy)
            Rectangle().fill(SettingsCanvasPalette.hairline(.light)).frame(width: 1)
            privacyTab.privacyContent
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .background(SettingsCanvasPalette.canvas(.light))
        }
        .frame(width: 780, height: 700)
        .environment(\.colorScheme, .light)

        let cases: [(AnyView, CGSize, String)] = [
            (AnyView(homeView), CGSize(width: 780, height: 650), "settings_home.png"),
            (AnyView(skillsView), CGSize(width: 780, height: 740), "settings_skills.png"),
            (AnyView(edgeVisualCards), CGSize(width: 780, height: 820), "settings_edge.png"),
            (AnyView(privacyView), CGSize(width: 780, height: 760), "settings_privacy.png"),
        ]

        // Also export a 2x Retina preview of our upgraded authentic Polaroid photo print cards
        if let exportDir {
            let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: tmpDir) }
            let darkURL = tmpDir.appendingPathComponent("dark_shot.png")
            let darkRep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: 400, pixelsHigh: 360,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
            )!
            NSGraphicsContext.saveGraphicsState()
            let ctx = NSGraphicsContext(bitmapImageRep: darkRep)!
            NSGraphicsContext.current = ctx
            let cg = ctx.cgContext
            cg.setFillColor(NSColor(red: 0.12, green: 0.12, blue: 0.14, alpha: 1).cgColor)
            cg.fill(CGRect(x: 0, y: 0, width: 400, height: 360))
            cg.setFillColor(NSColor(red: 0.95, green: 0.42, blue: 0.28, alpha: 1).cgColor)
            cg.fill(CGRect(x: 24, y: 210, width: 352, height: 38))
            ("PolaClip Dark Code Preview" as NSString).draw(at: CGPoint(x: 34, y: 120), withAttributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 20, weight: .semibold),
                .foregroundColor: NSColor.white
            ])
            NSGraphicsContext.restoreGraphicsState()
            if let png = darkRep.representation(using: .png, properties: [:]) {
                try png.write(to: darkURL)
                _ = Thumbnails.decodeSync(for: darkURL, maxPixel: 720)
            }
            let sampleItem = ClipItem(
                kind: .image,
                text: nil,
                imageURL: darkURL,
                imageSize: CGSize(width: 1082, height: 1068),
                sender: ClipSender(name: "Xin MacBook Pro", id: "dev-1", platform: "macos"),
                isRemote: false,
                contentHash: "polaroid-photo-verify"
            )
            let dm = DrawerModel()
            let polaroidStage = HStack(spacing: 18) {
                PolaroidCardView(item: sampleItem, model: dm, index: 0, width: 164, fixedHeight: 198)
                PolaroidCardView(item: sampleItem, model: dm, index: 1, width: 164, fixedHeight: 198)
            }
            .padding(24)
            .background(Color(red: 0.90, green: 0.90, blue: 0.92))
            .environment(\.colorScheme, .light)

            let pr = ImageRenderer(content: polaroidStage)
            pr.scale = 2.0
            if let pcg = pr.cgImage,
               let ppng = NSBitmapImageRep(cgImage: pcg).representation(using: .png, properties: [:]) {
                try ppng.write(to: URL(fileURLWithPath: exportDir, isDirectory: true).appendingPathComponent("polaroid_cards_v2.png"))
            }
        }

        for (view, size, filename) in cases {
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2.0
            renderer.proposedSize = ProposedViewSize(size)
            let cg = try XCTUnwrap(renderer.cgImage, "Must render \(filename)")
            XCTAssertGreaterThanOrEqual(cg.width, 1500)
            XCTAssertGreaterThanOrEqual(cg.height, 1250)
            if let exportDir {
                let outURL = URL(fileURLWithPath: exportDir, isDirectory: true).appendingPathComponent(filename)
                let png = try XCTUnwrap(NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]))
                try png.write(to: outURL)
            }
        }
    }

    @MainActor
    func testPhotoPaperStylesAndVisualPickerRenderCleanly() throws {
        let suiteName = "polaclip.test.photoPaper.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = PolaSettings(defaults: defaults)
        XCTAssertEqual(settings.photoPaperStyle, .leicaWhite)
        for style in PhotoPaperStyle.allCases {
            settings.photoPaperStyle = style
            XCTAssertEqual(PolaSettings(defaults: defaults).photoPaperStyle, style)
        }

        // Create a scenic test photo for realistic 2× Retina verification of all 4 styles
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("polaclip-paper-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let imgURL = tmpDir.appendingPathComponent("seascape.png")
        let img = NSImage(size: NSSize(width: 480, height: 480))
        img.lockFocus()
        let sky = NSGradient(colors: [
            NSColor(srgbRed: 0.96, green: 0.72, blue: 0.56, alpha: 1),
            NSColor(srgbRed: 0.44, green: 0.63, blue: 0.78, alpha: 1),
            NSColor(srgbRed: 0.12, green: 0.25, blue: 0.38, alpha: 1),
        ])!
        sky.draw(in: NSRect(x: 0, y: 0, width: 480, height: 480), angle: -90)
        // Warm golden horizon sun glow
        NSColor(srgbRed: 1.0, green: 0.88, blue: 0.66, alpha: 0.88).setFill()
        NSBezierPath(ovalIn: NSRect(x: 290, y: 255, width: 76, height: 76)).fill()
        // Coastal headland silhouette
        NSColor(srgbRed: 0.14, green: 0.20, blue: 0.27, alpha: 0.90).setFill()
        let cliff = NSBezierPath()
        cliff.move(to: NSPoint(x: 0, y: 205))
        cliff.line(to: NSPoint(x: 185, y: 262))
        cliff.line(to: NSPoint(x: 285, y: 205))
        cliff.line(to: NSPoint(x: 0, y: 205))
        cliff.close()
        cliff.fill()
        // Ocean surf lines
        NSColor(white: 0.98, alpha: 0.62).setFill()
        NSBezierPath(rect: NSRect(x: 0, y: 126, width: 480, height: 10)).fill()
        NSBezierPath(rect: NSRect(x: 70, y: 82, width: 410, height: 7)).fill()
        img.unlockFocus()
        let tiff = try XCTUnwrap(img.tiffRepresentation)
        let rep = try XCTUnwrap(NSBitmapImageRep(data: tiff))
        let pngData = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        try pngData.write(to: imgURL)
        _ = Thumbnails.image(for: imgURL, maxPixel: 720)

        let model = DrawerModel()
        let prevStyle = PolaSettings.shared.photoPaperStyle
        defer { PolaSettings.shared.photoPaperStyle = prevStyle }

        let exportDir = ProcessInfo.processInfo.environment["POLACLIP_SNAPSHOT_DIR"]
        if let exportDir {
            try FileManager.default.createDirectory(atPath: exportDir, withIntermediateDirectories: true)
        }

        var renderedCards: [NSImage] = []
        for (idx, style) in PhotoPaperStyle.allCases.enumerated() {
            PolaSettings.shared.photoPaperStyle = style
            let item = ClipItem(
                kind: .image,
                text: nil,
                imageURL: imgURL,
                imageSize: CGSize(width: 1082, height: 1068),
                sender: ClipSender(name: "本机", id: "", platform: "macos"),
                isRemote: false,
                sourceApp: "PolaClip",
                contentHash: "test-paper-\(idx)"
            )
            let card = PolaroidCardView(item: item, model: model, index: idx, width: 196, fixedHeight: 236)
                .padding(14)
                .background(Color(red: 0.89, green: 0.90, blue: 0.92))
                .environment(\.colorScheme, .light)
            let renderer = ImageRenderer(content: card)
            renderer.scale = 2.0
            let cg = try XCTUnwrap(renderer.cgImage, "Must render style \(style.rawValue)")
            XCTAssertGreaterThanOrEqual(cg.width, 380)
            renderedCards.append(NSImage(cgImage: cg, size: NSSize(width: cg.width / 2, height: cg.height / 2)))
        }

        if let exportDir {
            let strip = HStack(spacing: 0) {
                ForEach(Array(renderedCards.enumerated()), id: \.offset) { _, cardImg in
                    Image(nsImage: cardImg)
                        .resizable()
                        .frame(width: cardImg.size.width, height: cardImg.size.height)
                }
            }
            let stripRenderer = ImageRenderer(content: strip)
            stripRenderer.scale = 2.0
            let stripCG = try XCTUnwrap(stripRenderer.cgImage)
            let stripPNG = try XCTUnwrap(NSBitmapImageRep(cgImage: stripCG).representation(using: .png, properties: [:]))
            try stripPNG.write(to: URL(fileURLWithPath: exportDir, isDirectory: true).appendingPathComponent("polaroid_4styles_v3.png"))

            settings.photoPaperStyle = .leicaWhite
            let pickerView = PolaSettingsIsland(padding: 16, cornerRadius: 18) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("图片相纸画框")
                            .font(.system(size: 12.5, weight: .semibold))
                        Spacer()
                        Text("自由切换暗盒中图片卡的装裱相纸风格")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    PhotoPaperStyleVisualPicker(settings: settings)
                }
            }
            .padding(16)
            .frame(width: 580)
            .background(SettingsCanvasPalette.canvas(.light))
            .environment(\.colorScheme, .light)
            let pickerRenderer = ImageRenderer(content: pickerView)
            pickerRenderer.scale = 2.0
            let pickerCG = try XCTUnwrap(pickerRenderer.cgImage)
            let pickerPNG = try XCTUnwrap(NSBitmapImageRep(cgImage: pickerCG).representation(using: .png, properties: [:]))
            try pickerPNG.write(to: URL(fileURLWithPath: exportDir, isDirectory: true).appendingPathComponent("settings_paper_picker_v3.png"))
        }
    }
}

private struct MockSidebarForSnapshot: View {
    let selected: SettingsTab

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                        .fill(Color(red: 0.094, green: 0.094, blue: 0.106))
                        .frame(width: 24, height: 24)
                    Circle().fill(Color.white).frame(width: 13, height: 13)
                    Circle().fill(Paper.vermilion).frame(width: 9, height: 9)
                }
                Text("PolaClip")
                    .font(.system(size: 14.5, weight: .bold))
                    .foregroundStyle(SettingsCanvasPalette.ink(.light))
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.top, 16)
            .padding(.bottom, 12)

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(SettingsCanvasPalette.muted(.light))
                Text("搜索设置…").font(.system(size: 12)).foregroundStyle(SettingsCanvasPalette.muted(.light))
                Spacer()
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.black.opacity(0.045)))
            .padding(.horizontal, 10)
            .padding(.bottom, 12)

            VStack(spacing: 3) {
                ForEach(SettingsTab.primarySidebarTabs) { row($0) }
            }
            .padding(.horizontal, 10)

            Rectangle().fill(SettingsCanvasPalette.hairline(.light)).frame(height: 1)
                .padding(.horizontal, 14).padding(.vertical, 10)

            VStack(spacing: 3) {
                ForEach(SettingsTab.systemSidebarTabs) { row($0) }
            }
            .padding(.horizontal, 10)

            Spacer()

            HStack(spacing: 6) {
                Circle().fill(Color.green).frame(width: 6.5, height: 6.5)
                Text("本机运行中").font(.system(size: 11, weight: .medium)).foregroundStyle(SettingsCanvasPalette.muted(.light))
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 14)
        }
        .frame(width: 184)
        .background(SettingsCanvasPalette.sidebar(.light))
    }

    private func row(_ tab: SettingsTab) -> some View {
        let active = tab == selected
        return HStack(spacing: 9) {
            Image(systemName: tab.symbol)
                .font(.system(size: 12.5, weight: active ? .semibold : .regular))
                .frame(width: 16)
                .foregroundStyle(active ? SettingsCanvasPalette.ink(.light) : SettingsCanvasPalette.muted(.light))
            Text(tab.title)
                .font(.system(size: 12.5, weight: active ? .semibold : .medium))
                .foregroundStyle(active ? SettingsCanvasPalette.ink(.light) : SettingsCanvasPalette.muted(.light))
            Spacer()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(active ? Color.white : Color.clear)
                .shadow(color: active ? SettingsCanvasPalette.cardShadow(.light) : .clear, radius: 3, y: 1)
        )
    }
}
