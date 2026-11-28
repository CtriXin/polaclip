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

enum IslandEjectMode: Equatable {
    /// MacBook notch or Dynamic Island screen: expand symmetrically on the left & right flanks of the cutout.
    case splitAroundCutout(cutoutWidth: CGFloat, floating: Bool)
    /// Standard external monitor without notch/island: compact centered black bar with thumbnail + shutter + flash + lens.
    case compactBar
}

struct IslandEjectLayout: Equatable {
    let mode: IslandEjectMode
    let frame: CGRect
    let collapsedWidth: CGFloat

    static let compactBarWidth: CGFloat = 118
    static let compactBarHeight: CGFloat = 32
    static let splitWingAllowance: CGFloat = 128

    /// Resolves the island animation geometry for the screen under the mouse pointer.
    static func resolve(topGlowStyle: TopGlowStyle, screenFrame sf: CGRect,
                        hardwareAnchor: (rect: CGRect, hasNotch: Bool),
                        glow: TopGlowGeometry) -> IslandEjectLayout {
        // 1. Hardware notch always splits left/right so the physical camera housing never occludes elements.
        if hardwareAnchor.hasNotch {
            let w = hardwareAnchor.rect.width + splitWingAllowance
            let h = max(hardwareAnchor.rect.height, 34)
            let frame = CGRect(x: (hardwareAnchor.rect.midX - w / 2).rounded(),
                               y: sf.maxY - h, width: w, height: h)
            return IslandEjectLayout(mode: .splitAroundCutout(cutoutWidth: hardwareAnchor.rect.width, floating: false),
                                     frame: frame, collapsedWidth: hardwareAnchor.rect.width)
        }

        // 2. Auto mode: only split if a real physical Dynamic Island exists; plain monitors get a compact black bar.
        //    Explicit .notch / .island overrides split around that synthetic cutout.
        let useCutout: Bool
        switch topGlowStyle {
        case .auto:
            useCutout = glow.isPhysical && (glow.shape == .notch || glow.shape == .island)
        case .notch, .island:
            useCutout = true
        case .bar:
            useCutout = false
        }

        if useCutout {
            let floating = glow.shape == .island
            let w = glow.rect.width + splitWingAllowance
            let h = max(glow.rect.height, floating ? 30 : 34)
            let y = floating ? glow.rect.minY - (h - glow.rect.height) / 2 : sf.maxY - h
            let frame = CGRect(x: (glow.rect.midX - w / 2).rounded(),
                               y: y.rounded(), width: w, height: h)
            return IslandEjectLayout(mode: .splitAroundCutout(cutoutWidth: glow.rect.width, floating: floating),
                                     frame: frame, collapsedWidth: glow.rect.width)
        }

        // 3. Standard monitor (no notch, no island): tight centered black bar flush at the top edge.
        let w = min(compactBarWidth, sf.width)
        let h = compactBarHeight
        let frame = CGRect(x: (sf.midX - w / 2).rounded(), y: sf.maxY - h, width: w, height: h)
        return IslandEjectLayout(mode: .compactBar, frame: frame, collapsedWidth: 42)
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

        let settings = PolaSettings.shared
        let hardware = NotchShutterOverlay.anchor(for: screen)
        let glow = TopGlowGeometry.resolve(style: settings.topGlowStyle, screen: screen, tuning: settings.glowTuning)
        let islandLayout = IslandEjectLayout.resolve(topGlowStyle: settings.topGlowStyle,
                                                     screenFrame: screen.frame,
                                                     hardwareAnchor: hardware,
                                                     glow: glow)
        let isIsland = style == .dynamicIsland
        let frame: CGRect
        if isIsland {
            frame = islandLayout.frame
        } else {
            let span = settings.topConfig.span
            let anchorX = screen.frame.minX + screen.frame.width * CGFloat((span.left + span.right) / 2)
            frame = trayFrame ?? TopGeometry.trayFrame(
                visibleFrame: screen.visibleFrame,
                screenFrame: screen.frame,
                anchorX: anchorX,
                widthRatio: settings.trayWidthRatio,
                cardSize: settings.cardSize
            )
        }

        let content = LensEjectStage(cue: cue, island: isIsland, islandLayout: islandLayout,
                                     size: frame.size, cardSize: settings.cardSize.size)
        panel.contentView = NSHostingView(rootView: content)
        panel.setFrame(frame, display: true)
        panel.orderFrontRegardless()
        dismissTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(isIsland ? 920 : 680)) }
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
    let islandLayout: IslandEjectLayout
    let size: CGSize
    let cardSize: CGSize
    @ObservedObject private var settings = PolaSettings.shared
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
            try? await Task.sleep(for: .milliseconds(island ? 920 : 680))
        }
    }

    /// 60fps organic 4-beat Dynamic Island / compact-bar capture sequence:
    /// 1. 0.00s..0.15s: Instant shutter press + smooth warm Fresnel flash bloom as black island glides open.
    /// 2. 0.14s..0.36s: Photo print glides smoothly out from the lens (or notch edge) into the left thumbnail slot.
    /// 3. 0.36s..0.70s: Clean hold so the user effortlessly confirms the captured print.
    /// 4. 0.70s..0.90s: Elements gently tuck inward and the black island smoothly retracts.
    private var islandStage: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { context in
            let t = min(0.92, max(0, context.date.timeIntervalSince(startedAt)))
            let isFloating: Bool = {
                switch islandLayout.mode {
                case .splitAroundCutout(_, let floating): return floating
                case .compactBar: return false
                }
            }()
            // Beat 1: Organic open (0.00..0.15s) and Beat 4: smooth retract (0.74..0.90s)
            let openProgress = easeOutCubic(t / 0.15)
            let closeProgress = easeInOutCubic((t - 0.74) / 0.16)
            let expandFactor = max(0, min(1, openProgress * (1 - closeProgress)))
            let maskWidth = islandLayout.collapsedWidth + (size.width - islandLayout.collapsedWidth) * expandFactor
            let wholeFade: CGFloat = islandLayout.mode == .compactBar
                ? min(1, easeOutCubic(t / 0.06)) * (1 - smoothStep((t - 0.80) / 0.11))
                : 1

            // Instant 0ms shutter press + silky warm Fresnel flash curve (fast rise 0..35ms, soft decay 35..170ms)
            let flashRise = easeOutCubic(t / 0.035)
            let flashDecay = 1 - easeOutCubic((t - 0.04) / 0.15)
            let flashIntensity = max(0, min(1, flashRise * flashDecay))
            let shutterPress = max(0, min(1, easeOutCubic(t / 0.03) * (1 - easeOutCubic((t - 0.04) / 0.10))))

            // Beat 2: Photo glides out AFTER the flash peaks (0.14s..0.36s), never simultaneously teleporting
            let ejectProgress = easeOutBackSoft((t - 0.14) / 0.22)
            let ejectAlpha = smoothStep((t - 0.13) / 0.08)
            let contentRetire = 1 - smoothStep((t - 0.70) / 0.11)
            let contentAlpha = smoothStep(t / 0.07) * contentRetire

            let shape = UnevenRoundedRectangle(
                topLeadingRadius: isFloating ? size.height / 2 : 0,
                bottomLeadingRadius: isFloating ? size.height / 2 : 12,
                bottomTrailingRadius: isFloating ? size.height / 2 : 12,
                topTrailingRadius: isFloating ? size.height / 2 : 0
            )

            ZStack {
                shape.fill(.black)

                switch islandLayout.mode {
                case .splitAroundCutout(let cutoutWidth, _):
                    let rightClusterX = size.width / 2 + cutoutWidth / 2 + 32
                    let thumbStartX = size.width / 2 - cutoutWidth / 2 + 2
                    let thumbEndX = size.width / 2 - cutoutWidth / 2 - 28
                    let thumbX = thumbStartX + (thumbEndX - thumbStartX) * ejectProgress

                    ZStack {
                        HStack(spacing: 4.5) {
                            shutterButton(diameter: 6.5, press: shutterPress, glow: flashIntensity)
                            fresnel(width: 4.2, height: 9.5, intensity: flashIntensity)
                            lens(diameter: 20, opacity: 0.84, ringGlow: flashIntensity)
                        }
                        .position(x: rightClusterX, y: size.height / 2)
                        .opacity(contentAlpha)

                        if t >= 0.12 {
                            LensEjectPrint(imageURL: cue.imageURL, size: CGSize(width: 28, height: 22), border: 1.5)
                                .scaleEffect(0.42 + 0.58 * ejectProgress)
                                .rotationEffect(.degrees(Double((1 - ejectProgress) * -6)))
                                .opacity(ejectAlpha * contentRetire)
                                .position(x: thumbX, y: size.height / 2)
                        }
                    }

                case .compactBar:
                    // Sleek compact black bar on plain external monitors: photo emerges from lens and glides left
                    let cameraClusterX = size.width - 36
                    let thumbStartX = cameraClusterX + 4
                    let thumbEndX: CGFloat = 28
                    let thumbX = thumbStartX + (thumbEndX - thumbStartX) * ejectProgress

                    ZStack {
                        if t >= 0.12 {
                            LensEjectPrint(imageURL: cue.imageURL, size: CGSize(width: 28, height: 22), border: 1.5)
                                .scaleEffect(0.26 + 0.74 * ejectProgress)
                                .rotationEffect(.degrees(Double((1 - ejectProgress) * -7)))
                                .opacity(ejectAlpha * contentRetire)
                                .position(x: thumbX, y: size.height / 2)
                        }

                        HStack(spacing: 4.5) {
                            shutterButton(diameter: 6.5, press: shutterPress, glow: flashIntensity)
                            fresnel(width: 4.2, height: 9.5, intensity: flashIntensity)
                            lens(diameter: 20, opacity: 0.86, ringGlow: flashIntensity)
                        }
                        .position(x: cameraClusterX, y: size.height / 2)
                        .opacity(contentAlpha)
                    }
                }
            }
            .frame(width: size.width, height: size.height)
            .mask {
                shape.frame(width: max(18, maskWidth), height: size.height)
            }
            .opacity(wholeFade)
        }
    }

    private func shutterButton(diameter: CGFloat, press: CGFloat, glow: CGFloat) -> some View {
        let stops = settings.accentTheme.shutterGradientColors.map(Color.init(nsColor:))
        return Circle()
            .fill(RadialGradient(colors: stops, center: .topLeading, startRadius: 1, endRadius: diameter))
            .overlay(Circle().strokeBorder(.white.opacity(0.28 + 0.25 * glow), lineWidth: 0.6))
            .frame(width: diameter, height: diameter)
            .scaleEffect(1 - 0.22 * press)
            .shadow(color: settings.accentTheme.color(for: .dark).opacity(0.28 + 0.52 * glow), radius: 1.5 + 3.5 * glow)
    }

    private var trayStage: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { context in
            let t = min(0.68, max(0, context.date.timeIntervalSince(startedAt)))
            GeometryReader { geometry in
                let bodySize = CGSize(width: max(1, geometry.size.width - TopTrayView.gripWidth - 0.75),
                                      height: max(1, geometry.size.height - TrayLayout.topBarHeight))
                let optics = PolaroidOptics(stripSize: bodySize)
                let lensCenter = CGPoint(x: optics.lensCenter.x,
                                         y: TrayLayout.topBarHeight + optics.lensCenter.y)
                let coreDiam = optics.lensDiam * 0.386
                // Beat 1 (0.00s..0.13s): Zero-delay Fresnel flash right at screenshot completion (photo not visible yet)
                let isFlashing = t <= 0.13
                // Beat 2 (0.10s..0.22s): Photo develops / materializes cleanly at full scale as flash fades
                let develop = smoothStep((t - 0.10) / 0.12)
                // Beat 3 (0.21s..0.50s): Developed photo shrinks smoothly large (1.04x) -> small (0.14x) into center gray lens core
                let absorb = smoothStep((t - 0.21) / 0.29)
                let filmScale = 1.04 - 0.90 * absorb
                let filmY = lensCenter.y + 10 * (1 - absorb)
                let filmDisappear = 1 - smoothStep((t - 0.43) / 0.08)
                // Subtle aperture catch ring pulse right when photo lands inside the small center circle
                let catchIn = smoothStep((t - 0.44) / 0.06)
                let catchOut = 1 - smoothStep((t - 0.50) / 0.10)
                let catchRing = catchIn * catchOut
                // Beat 4 (0.53s..0.67s): Lens + flash silhouette gently fades away
                let fade = 1 - smoothStep((t - 0.53) / 0.14)

                ZStack {
                    PolaroidBodyEtch(itemCount: 0, limit: 0, flashPulse: isFlashing,
                                     showSpec: false)
                        .frame(width: bodySize.width, height: bodySize.height)
                        .position(x: bodySize.width / 2,
                                  y: TrayLayout.topBarHeight + bodySize.height / 2)
                        .opacity(fade)

                    Circle()
                        .strokeBorder(Paper.accent.opacity(0.68 * catchRing), lineWidth: 1.6)
                        .frame(width: coreDiam, height: coreDiam)
                        .scaleEffect(0.86 + 0.22 * catchIn)
                        .position(lensCenter)

                    if t >= 0.095 {
                        LensEjectPrint(imageURL: cue.imageURL, size: cardSize, rounded: absorb < 0.62, border: 7)
                            .scaleEffect(filmScale)
                            .opacity(develop * filmDisappear)
                            .shadow(color: .black.opacity(0.22 * Double(1 - absorb)), radius: 10, y: 4)
                            .position(x: lensCenter.x, y: filmY)
                    }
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

    private func easeOutCubic(_ value: Double) -> CGFloat {
        let x = min(1, max(0, value))
        let inv = 1 - x
        return CGFloat(1 - inv * inv * inv)
    }

    private func easeInOutCubic(_ value: Double) -> CGFloat {
        let x = min(1, max(0, value))
        return CGFloat(x < 0.5 ? 4 * x * x * x : 1 - pow(-2 * x + 2, 3) / 2)
    }

    private func easeOutBackSoft(_ value: Double) -> CGFloat {
        let x = min(1, max(0, value))
        let c1 = 0.85
        let c3 = c1 + 1
        let shifted = x - 1
        return CGFloat(1 + c3 * shifted * shifted * shifted + c1 * shifted * shifted)
    }

    private func fresnel(width: CGFloat, height: CGFloat, intensity: CGFloat) -> some View {
        let k = min(1, max(0, intensity))
        let corner = max(1.2, width * 0.28)
        return RoundedRectangle(cornerRadius: corner)
            .fill(Color(white: 0.24))
            .overlay {
                RoundedRectangle(cornerRadius: corner)
                    .fill(Color(red: 1, green: 0.96, blue: 0.87).opacity(Double(k)))
            }
            .overlay {
                HStack(spacing: max(0.5, width / 9)) {
                    ForEach(0..<3, id: \.self) { _ in
                        Capsule()
                            .fill(.white.opacity(0.16 + 0.48 * Double(k)))
                            .frame(width: max(0.5, width / 10))
                    }
                }
                .padding(.vertical, 1.5)
            }
            .frame(width: width, height: height)
            .shadow(color: Color(red: 1, green: 0.95, blue: 0.84).opacity(0.65 * Double(k)),
                    radius: 4.5 * k)
    }

    private func lens(diameter: CGFloat, opacity: Double, ringGlow: CGFloat = 0) -> some View {
        let k = Double(min(1, max(0, ringGlow)))
        return ZStack {
            Circle().fill(.black.opacity(opacity))
            Circle().strokeBorder(.gray.opacity(opacity), lineWidth: 1)
            Circle().strokeBorder(.white.opacity(0.42 * k), lineWidth: 1.1)
            Circle().strokeBorder(.gray.opacity(opacity * 0.8), lineWidth: 1).padding(diameter * 0.17)
            Circle().fill(.gray.opacity(opacity * 0.65)).padding(diameter * 0.32)
        }
        .frame(width: diameter, height: diameter)
    }
}
