import AppKit
import SwiftUI

struct LensEjectCue: Equatable {
    let id = UUID()
    let imageURL: URL?
}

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

    func play(_ cue: LensEjectCue, style: ScreenshotAnimationStyle, on screen: NSScreen,
              trayFrame: CGRect? = nil) {
        guard style != .off else { return }
        dismissTask?.cancel()
        let panel = panel ?? FloatingPanel()
        self.panel = panel
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        panel.sharingType = ScreenCaptureProtection.currentSharingType
        panel.ignoresMouseEvents = true

        let anchor = NotchShutterOverlay.anchor(for: screen).rect
        let isIsland = style == .dynamicIsland
        let frame: CGRect
        if isIsland {
            let width = anchor.width + 116
            let height = max(anchor.height, 34)
            frame = CGRect(x: anchor.midX - width / 2, y: screen.frame.maxY - height,
                           width: width, height: height)
        } else {
            let span = PolaSettings.shared.topConfig.span
            let anchorX = screen.frame.minX + screen.frame.width * CGFloat((span.left + span.right) / 2)
            frame = trayFrame ?? TopGeometry.trayFrame(
                visibleFrame: screen.visibleFrame,
                screenFrame: screen.frame,
                anchorX: anchorX,
                widthRatio: PolaSettings.shared.trayWidthRatio,
                cardSize: PolaSettings.shared.cardSize
            )
        }

        let content = LensEjectStage(cue: cue, island: isIsland, anchorWidth: anchor.width,
                                     size: frame.size, cardSize: PolaSettings.shared.cardSize.size)
        panel.contentView = NSHostingView(rootView: content)
        panel.setFrame(frame, display: true)
        panel.orderFrontRegardless()
        dismissTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(isIsland ? 720 : 600)) }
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
    let cardSize: CGSize
    @State private var expanded = false
    @State private var flash = false
    @State private var film = false
    @State private var retiring = false
    @State private var startedAt = Date()

    var body: some View {
        Group {
            if island { islandStage }
            else { trayStage }
        }
        .frame(width: size.width, height: size.height)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: cue.id) {
            startedAt = Date()
            if island { await animateIsland() }
            else { try? await Task.sleep(for: .milliseconds(600)) }
        }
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
                .position(x: size.width / 2 + anchorWidth / 2 + 29, y: size.height / 2)
                LensEjectPrint(imageURL: cue.imageURL, size: CGSize(width: 28, height: 22), border: 1.5)
                    .scaleEffect(film ? 1 : 0.75)
                    .opacity(film ? 1 : 0)
                    .position(x: size.width / 2 - anchorWidth / 2 - 24, y: size.height / 2)
            }
            .opacity(expanded && !retiring ? 1 : 0)
        }
        .frame(width: size.width, height: size.height)
        .mask { lip.frame(width: expanded ? size.width : anchorWidth, height: size.height) }
    }

    private var trayStage: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { context in
            let t = min(0.60, max(0, context.date.timeIntervalSince(startedAt)))
            GeometryReader { geometry in
                let bodySize = CGSize(width: max(1, geometry.size.width - TopTrayView.gripWidth - 0.75),
                                      height: max(1, geometry.size.height - TrayLayout.topBarHeight))
                let optics = PolaroidOptics(stripSize: bodySize)
                let lensCenter = CGPoint(x: optics.lensCenter.x,
                                         y: TrayLayout.topBarHeight + optics.lensCenter.y)
                let coreDiam = optics.lensDiam * 0.386
                // 1) Crisp Fresnel flash right after capture (0.02s..0.16s)
                let isFlashing = t >= 0.02 && t <= 0.16
                // 2) Screenshot shrinks smoothly from large (1.06x) straight INTO the small gray inner lens circle (0.14x)
                let intro = smoothStep(t / 0.06)
                let absorb = smoothStep((t - 0.08) / 0.34)
                let filmScale = 1.06 - 0.92 * absorb
                let filmY = lensCenter.y + 12 * (1 - absorb)
                let filmDisappear = 1 - smoothStep((t - 0.34) / 0.09)
                // Subtle aperture catch ring pulse right as the photo lands inside the small center circle
                let catchIn = smoothStep((t - 0.33) / 0.06)
                let catchOut = 1 - smoothStep((t - 0.39) / 0.11)
                let catchRing = catchIn * catchOut
                // 3) Restrained lens + flash silhouette fades out cleanly
                let fade = 1 - smoothStep((t - 0.44) / 0.15)

                ZStack {
                    PolaroidBodyEtch(itemCount: 0, limit: 0, flashPulse: isFlashing,
                                     showSpec: false)
                        .frame(width: bodySize.width, height: bodySize.height)
                        .position(x: bodySize.width / 2,
                                  y: TrayLayout.topBarHeight + bodySize.height / 2)
                        .opacity(intro * fade)

                    // Inner gray-circle aperture catch pulse when the image finishes shrinking into the core
                    Circle()
                        .strokeBorder(Paper.accent.opacity(0.65 * catchRing), lineWidth: 1.6)
                        .frame(width: coreDiam, height: coreDiam)
                        .scaleEffect(0.86 + 0.22 * catchIn)
                        .position(lensCenter)

                    LensEjectPrint(imageURL: cue.imageURL, size: cardSize, rounded: absorb < 0.62, border: 7)
                        .scaleEffect(filmScale)
                        .opacity(intro * filmDisappear)
                        .shadow(color: .black.opacity(0.22 * Double(1 - absorb)), radius: 10, y: 4)
                        .position(x: lensCenter.x, y: filmY)
                }
                .frame(width: geometry.size.width, height: geometry.size.height)
                .clipped()
            }
        }
    }

    private func smoothStep(_ value: Double) -> CGFloat {
        let x = min(1, max(0, value))
        return CGFloat(x * x * (3 - 2 * x))
    }

    private func shutterScale(at t: Double) -> CGFloat {
        if t < 0.04 { return 1 }
        if t < 0.08 { return CGFloat(1 - 0.18 * ((t - 0.04) / 0.04)) }
        return 0.82 + 0.18 * smoothStep((t - 0.08) / 0.08)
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
            Circle().strokeBorder(.gray.opacity(opacity * 0.8), lineWidth: 1).padding(diameter * 0.17)
            Circle().fill(.gray.opacity(opacity * 0.65)).padding(diameter * 0.32)
        }
        .frame(width: diameter, height: diameter)
    }

    @MainActor
    private func animateIsland() async {
        do {
            try await Task.sleep(for: .milliseconds(10))
            withAnimation(.spring(response: 0.14, dampingFraction: 0.85)) { expanded = true }
            try await Task.sleep(for: .milliseconds(40))
            flash = true
            try await Task.sleep(for: .milliseconds(10))
            withAnimation(.spring(response: 0.32, dampingFraction: 0.80)) { film = true }
            try await Task.sleep(for: .milliseconds(20))
            withAnimation(.easeOut(duration: 0.13)) { flash = false }
            try await Task.sleep(for: .milliseconds(420))
            withAnimation(.easeInOut(duration: 0.22)) {
                retiring = true
                expanded = false
            }
        } catch { }
    }
}
