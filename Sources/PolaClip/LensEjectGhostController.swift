import AppKit
import SwiftUI

struct LensEjectCue: Equatable {
    let id = UUID()
    let imageURL: URL?
}

/// A disposable print, separate from the live cards and their interactions.
struct LensEjectPrint: View {
    let imageURL: URL?
    let size: CGSize
    var rounded = true
    var border: CGFloat = 7

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { geometry in
                ZStack {
                    Color(white: 0.22)
                    if let imageURL, let photo = Thumbnails.image(for: imageURL) {
                        Image(nsImage: photo)
                            .resizable()
                            .scaledToFill()
                            .frame(width: geometry.size.width, height: geometry.size.height)
                    }
                }
                .clipped()
            }
            .padding([.top, .horizontal], border)
            Color.clear.frame(height: min(size.height * 0.19, border * 4))
        }
        .frame(width: size.width, height: size.height)
        .background(Paper.light)
        .clipShape(RoundedRectangle(cornerRadius: rounded ? border : size.height / 2))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

@MainActor
final class LensEjectGhostController {
    private var panel: FloatingPanel?
    private var dismissTask: Task<Void, Never>?

    func play(_ cue: LensEjectCue, style: ScreenshotAnimationStyle, on screen: NSScreen) {
        guard style != .off else { return }
        dismissTask?.cancel()
        let panel = panel ?? FloatingPanel()
        self.panel = panel
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        panel.sharingType = ScreenCaptureProtection.currentSharingType

        let anchor = NotchShutterOverlay.anchor(for: screen).rect
        let island = style == .dynamicIsland
        let width = island ? anchor.width + 116 : 280
        let height = island ? max(anchor.height, 34) : 104
        let top = island ? screen.frame.maxY : min(anchor.minY, screen.visibleFrame.maxY) - 4
        let frame = CGRect(x: anchor.midX - width / 2, y: top - height, width: width, height: height)
        let content = LensEjectStage(cue: cue, island: island, anchorWidth: anchor.width, size: frame.size)
        panel.contentView = NSHostingView(rootView: content)
        panel.setFrame(frame, display: true)
        panel.orderFrontRegardless()
        dismissTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(island ? 720 : 580)) }
            catch { return }
            self?.cancel()
        }
    }

    func cancel() {
        dismissTask?.cancel()
        dismissTask = nil
        panel?.orderOut(nil)
        panel?.contentView = nil
    }

    func applyScreenCaptureProtection(_ hide: Bool) {
        panel?.sharingType = ScreenCaptureProtection.sharingType(hide: hide)
    }
}

private struct LensEjectStage: View {
    let cue: LensEjectCue
    let island: Bool
    let anchorWidth: CGFloat
    let size: CGSize
    @State private var expanded = false
    @State private var flash = false
    @State private var film = false
    @State private var retiring = false

    private var rightWing: CGFloat { size.width / 2 + anchorWidth / 2 + 29 }
    private var leftWing: CGFloat { size.width / 2 - anchorWidth / 2 - 29 }

    var body: some View {
        Group {
            if island { islandStage }
            else { ghostStage }
        }
        .frame(width: size.width, height: size.height)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: cue.id) { await animate() }
    }

    private var islandStage: some View {
        let lip = UnevenRoundedRectangle(bottomLeadingRadius: 12, bottomTrailingRadius: 12)
        return ZStack {
            lip.fill(.black)
            ZStack {
                HStack(spacing: 5) {
                    fresnel(width: 7, height: 16)
                    lens(diameter: 18, opacity: 0.75)
                }
                .position(x: rightWing, y: size.height / 2)
                LensEjectPrint(imageURL: cue.imageURL, size: CGSize(width: 28, height: 22), border: 1.5)
                    .scaleEffect(film ? 1 : 0.75)
                    .opacity(film ? 1 : 0)
                    .position(x: leftWing + (film ? 5 : -4), y: size.height / 2)
            }
            .opacity(expanded && !retiring ? 1 : 0)
        }
        .frame(width: size.width, height: size.height)
        .mask {
            lip.frame(width: expanded ? size.width : anchorWidth, height: size.height)
        }
    }

    private var ghostStage: some View {
        ZStack {
            HStack(spacing: 18) {
                fresnel(width: 19, height: 35)
                lens(diameter: 64, opacity: 0.45)
            }
            .position(x: 157, y: 49)
            LensEjectPrint(imageURL: cue.imageURL, size: CGSize(width: 57, height: 68), rounded: film, border: 3)
                .rotationEffect(.degrees(film ? -7 : 0))
                .scaleEffect(film ? 0.92 : 0.22)
                .opacity(film ? 1 : 0.15)
                .position(x: film ? 63 : 175, y: film ? 60 : 49)
        }
        .opacity(expanded && !retiring ? 1 : 0)
    }

    private func fresnel(width: CGFloat, height: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: width / 4)
            .fill(flash ? Color(red: 1, green: 0.96, blue: 0.87) : Color(white: 0.23))
            .overlay {
                HStack(spacing: width / 10) {
                    ForEach(0..<3, id: \.self) { _ in
                        Capsule().fill(.white.opacity(flash ? 0.5 : 0.15)).frame(width: width / 12)
                    }
                }
                .padding(.vertical, 2)
            }
            .frame(width: width, height: height)
            .shadow(color: .white.opacity(flash ? 0.56 : 0), radius: 8)
    }

    private func lens(diameter: CGFloat, opacity: Double) -> some View {
        ZStack {
            Circle().fill(.black.opacity(opacity))
            Circle().strokeBorder(.gray.opacity(opacity), lineWidth: 1)
            Circle().strokeBorder(.gray.opacity(opacity * 0.8), lineWidth: 1)
                .padding(diameter * 0.17)
            Circle().fill(.gray.opacity(opacity * 0.65)).padding(diameter * 0.32)
        }
        .frame(width: diameter, height: diameter)
    }

    @MainActor
    private func animate() async {
        do {
            // Commit the collapsed frame before expanding on the next display tick.
            try await Task.sleep(for: .milliseconds(10))
            withAnimation(island ? .spring(response: 0.14, dampingFraction: 0.85) : .easeOut(duration: 0.06)) {
                expanded = true
            }
            try await Task.sleep(for: .milliseconds(island ? 40 : 30))
            flash = true
            try await Task.sleep(for: .milliseconds(island ? 10 : 20))
            withAnimation(.spring(response: 0.32, dampingFraction: 0.80)) { film = true }
            try await Task.sleep(for: .milliseconds(20))
            withAnimation(.easeOut(duration: 0.13)) { flash = false }
            try await Task.sleep(for: .milliseconds(island ? 420 : 340))
            withAnimation(.easeInOut(duration: island ? 0.22 : 0.16)) {
                retiring = true
                expanded = false
            }
        } catch { /* Removing the hosting view cancels this cue. */ }
    }
}
