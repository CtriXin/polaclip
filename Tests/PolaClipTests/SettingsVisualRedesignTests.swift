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
            (AnyView(privacyView), CGSize(width: 780, height: 700), "settings_privacy.png"),
        ]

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
