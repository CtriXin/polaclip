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
                    if let imageURL, let photo = Thumbnails.image(for: imageURL) {
                        Image(nsImage: photo)
                            .resizable()
                            .scaledToFill()
                            .frame(width: geometry.size.width, height: geometry.size.height)
                    } else {
                        Color(white: 0.92)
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
        .compositingGroup()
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
        let extraBottomPad: CGFloat = isIsland ? 0 : 64
        let frame: CGRect
        if isIsland {
            frame = islandLayout.frame
        } else {
            let span = settings.topConfig.span
            let anchorX = screen.frame.minX + screen.frame.width * CGFloat((span.left + span.right) / 2)
            let base = trayFrame ?? TopGeometry.trayFrame(
                visibleFrame: screen.visibleFrame,
                screenFrame: screen.frame,
                anchorX: anchorX,
                widthRatio: settings.trayWidthRatio,
                cardSize: settings.cardSize
            )
            // Extend ghost panel slightly downward so 3D film emerging out of the bottom ejection slot is never clipped
            frame = CGRect(x: base.minX, y: base.minY - extraBottomPad, width: base.width, height: base.height + extraBottomPad)
        }

        let content = LensEjectStage(cue: cue, island: isIsland, islandLayout: islandLayout,
                                     size: frame.size, extraBottomPad: extraBottomPad, cardSize: settings.cardSize.size)
        panel.contentView = NSHostingView(rootView: content)
        panel.setFrame(frame, display: true)
        panel.orderFrontRegardless()
        dismissTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(isIsland ? 920 : 880)) }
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

extension Notification.Name {
    static let polaPreviewScreenshotAnimation = Notification.Name("PolaClip.previewScreenshotAnimation")
}

/// Lightweight 5.5-second auto-dismissing floating banner shown once after the user's
/// very first full-camera shutter showcase, letting them lock in full shutter with 1 click
/// or simply ignore it to enjoy zero-burden Dynamic Island from the 2nd screenshot onward.
@MainActor
final class ShutterShowcaseBannerController {
    private var panel: FloatingPanel?
    private var dismissTask: Task<Void, Never>?
    private var hovering = false

    func show(on screen: NSScreen) {
        dismissTask?.cancel()
        hovering = false
        let panel = panel ?? FloatingPanel()
        self.panel = panel
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        panel.sharingType = ScreenCaptureProtection.currentSharingType
        panel.ignoresMouseEvents = false

        let bannerW: CGFloat = 424
        let bannerH: CGFloat = 58
        let vis = screen.visibleFrame
        let originX = (vis.midX - bannerW / 2).rounded()
        let originY = (vis.maxY - bannerH - 12).rounded()
        let frame = NSRect(x: originX, y: originY, width: bannerW, height: bannerH)

        let view = ShutterShowcaseBannerView(
            onKeepFull: { [weak self] in
                PolaSettings.shared.screenshotAnimationStyle = .ghostLens
                self?.cancel()
            },
            onDismiss: { [weak self] in
                self?.cancel()
            },
            onHoverChanged: { [weak self] isHovering in
                guard let self else { return }
                self.hovering = isHovering
                if isHovering {
                    self.dismissTask?.cancel()
                } else {
                    self.scheduleDismiss(seconds: 2.2)
                }
            }
        )
        panel.contentView = NSHostingView(rootView: view)
        panel.setFrame(frame, display: true)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.20
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
        }
        scheduleDismiss(seconds: 5.5)
    }

    private func scheduleDismiss(seconds: Double) {
        dismissTask?.cancel()
        dismissTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(Int(seconds * 1000))) }
            catch { return }
            guard let self, !self.hovering else { return }
            self.cancel()
        }
    }

    func cancel() {
        dismissTask?.cancel()
        dismissTask = nil
        hovering = false
        panel?.orderOut(nil)
        panel?.contentView = nil
    }

    func applyScreenCaptureProtection(_ hide: Bool) {
        panel?.sharingType = ScreenCaptureProtection.sharingType(hide: hide)
    }
}

private struct ShutterShowcaseBannerView: View {
    let onKeepFull: () -> Void
    let onDismiss: () -> Void
    let onHoverChanged: (Bool) -> Void
    @ObservedObject private var settings = PolaSettings.shared
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let accent = settings.accentTheme.color(for: scheme)
        let bg = scheme == .dark
            ? Color(.sRGB, red: 0.13, green: 0.13, blue: 0.145, opacity: 0.96)
            : Color(.sRGB, red: 0.99, green: 0.985, blue: 0.972, opacity: 0.97)
        let edge = scheme == .dark ? Color.white.opacity(0.16) : Color.black.opacity(0.12)

        HStack(spacing: 10) {
            Image(systemName: "camera.aperture")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(accent)
            VStack(alignment: .leading, spacing: 2) {
                Text("刚体验了「拍立得大快门」")
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundStyle(.primary)
                Text("之后默认用轻巧的「灵动岛收片」，设置页可随时切换")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Button(action: onKeepFull) {
                Text("保留大快门")
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(accent))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
                    .background(Circle().fill(Color.primary.opacity(0.08)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("关闭提示（后续保持默认灵动岛收片）")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(bg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(edge, lineWidth: 1))
        .shadow(color: .black.opacity(scheme == .dark ? 0.36 : 0.16), radius: 10, y: 4)
        .padding(4)
        .onHover(perform: onHoverChanged)
    }
}

private struct LensEjectStage: View {
    let cue: LensEjectCue
    let island: Bool
    let islandLayout: IslandEjectLayout
    let size: CGSize
    var extraBottomPad: CGFloat = 0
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
            try? await Task.sleep(for: .milliseconds(island ? 920 : 880))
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

    /// 4-beat 60fps Apple-grade 3D film-ejection choreography (`快门拍照动效`):
    /// 1. 0.00s..0.14s: Camera fades smoothly IN to high clarity (~0.86) and triggers the Fresnel flash + iris wink.
    /// 2. 0.14s..0.34s: Right after flash, camera recedes softly to low opacity (~0.28) as the Polaroid print emerges
    ///                  from the bottom horizontal slit in 3D perspective at peak hero opacity (~0.96).
    /// 3. 0.32s..0.56s: Photo stands upright face-forward (76° -> 0°) and hops cleanly beside the camera shoulder,
    ///                  while the ghost camera & flash glow smoothly dissolve all the way to 0.0.
    /// 4. 0.58s..0.84s: Hero photo linearly dissolves all the way to 0.0 (with compositingGroup + early shadow fade, zero dark smudge).
    private var trayStage: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { context in
            let t = min(0.88, max(0, context.date.timeIntervalSince(startedAt)))
            GeometryReader { geometry in
                let trayHeight = max(1, geometry.size.height - extraBottomPad)
                let bodyWidth = max(1, geometry.size.width - TopTrayView.gripWidth - 0.75)
                let bodyHeight = max(1, trayHeight - TrayLayout.topBarHeight)
                let bodyOriginX: CGFloat = settings.trayGripSide == .leading ? (TopTrayView.gripWidth + 0.75) : 0
                let bodySize = CGSize(width: bodyWidth, height: bodyHeight)
                let optics = PolaroidOptics(stripSize: bodySize)

                let slotPt = CGPoint(
                    x: bodyOriginX + optics.slotCenter.x,
                    y: TrayLayout.topBarHeight + optics.slotCenter.y
                )
                // Short intimate landing cleanly clear of the camera's outer left shoulder (24pt breathing gap, never overlapping!)
                let minLeftX = bodyOriginX + 22 + cardSize.width / 2
                let shoulderLeftX = max(18, optics.flashLeftX - optics.lensDiam * 0.42)
                let besideCameraX = bodyOriginX + shoulderLeftX - cardSize.width / 2 - 24
                let slotTargetX = max(minLeftX, besideCameraX)
                let slotTargetY = TrayLayout.topBarHeight + TrayLayout.stripTopPadding + cardSize.height / 2

                // Beat 1 (0.00..0.14s): Linear fade-in to clear high-opacity camera -> Fresnel flash fires
                let cameraIn = min(1.0, max(0.0, t / 0.08))
                let isFlashing = t >= 0.03 && t <= 0.14

                // Beat 2 (0.14..0.34s): Camera steps back from high (0.86) -> low (0.28) as photo emerges from bottom slit
                let cameraStepBack = min(1.0, max(0.0, (t - 0.14) / 0.16))
                // Beat 3 (0.34..0.54s): Camera finishes fading cleanly all the way down from 0.28 -> 0.0
                let cameraRetire = min(1.0, max(0.0, (t - 0.34) / 0.20))
                let cameraLevel: Double = (0.86 - 0.58 * cameraStepBack) * (1.0 - cameraRetire)
                let ghostCameraOpacity = cameraIn * cameraLevel

                // 3D film emergence & upright flip
                let feed = easeOutCubic((t - 0.11) / 0.22)
                let standUp = easeInOutCubic((t - 0.31) / 0.22)
                let glide = easeOutCubic((t - 0.33) / 0.22)

                // Soft slit lip glow during emergence, retiring alongside the camera
                let slotGlow = smoothStep((t - 0.10) / 0.06) * (1 - smoothStep((t - 0.30) / 0.12)) * CGFloat(1.0 - cameraRetire)

                // 3D X-axis pitch: emerges flat at 76° -> 56° -> stands upright 0° face-forward
                let pitchX: Double = (76.0 - 20.0 * Double(feed)) * Double(1 - standUp)
                let bankY: Double = -7.5 * sin(.pi * Double(glide))

                let emergeY = slotPt.y + 4 + 24 * feed
                let posX = slotPt.x + (slotTargetX - slotPt.x) * glide
                let posY = emergeY + (slotTargetY - emergeY) * standUp

                let slitFitScale = min(0.76, max(0.50, (optics.slotWidth * 0.84) / max(1, cardSize.width)))
                let scale = slitFitScale + (1.0 - slitFitScale) * (0.34 * feed + 0.66 * standUp)

                let developHaze = max(0.0, 0.38 * (1 - Double(feed) * 0.45) * (1 - Double(standUp) * 0.96))

                // Beat 4 (0.58..0.84s): Hero photo shines at peak 0.96 opacity, then linearly dissolves cleanly to exact 0.0!
                let printLinearIn = min(1.0, max(0.0, (t - 0.11) / 0.07))
                let printLinearOut = 1.0 - min(1.0, max(0.0, (t - 0.58) / 0.26))
                let cameraEntryDrop = CGFloat((1.0 - cameraIn) * -4.0)
                let ghostPrintOpacity = printLinearIn * printLinearOut * 0.96
                // Drop shadow evaporates ahead of the paper so closing NEVER leaves any dark smudge ("黑影")
                let shadowFade = pow(printLinearOut, 2.6) * printLinearIn
                let slitMaskTop = max(0, (slotPt.y - 1) * max(0, 1 - standUp * 6.0))

                // Normalized horizontal stops across `bodySize.width` for atmospheric right-to-left ghost camera fade
                let bw = max(1, bodySize.width)
                let flashStop = min(0.82, max(0.10, Double(optics.flashCenter.x / bw)))
                let lensCenterStop = min(0.95, max(flashStop + 0.06, Double(optics.lensCenter.x / bw)))
                let lensRightStop = min(1.0, max(lensCenterStop + 0.03, Double((optics.lensCenter.x + optics.lensDiam * 0.48) / bw)))

                ZStack {
                    if ghostCameraOpacity > 0.001 {
                        PolaroidBodyEtch(itemCount: 0, limit: 0, flashPulse: isFlashing, showSpec: false)
                            .frame(width: bodySize.width, height: bodySize.height)
                            .compositingGroup()
                            .mask(
                                LinearGradient(
                                    stops: [
                                        .init(color: .white.opacity(1.0), location: 0.0),
                                        .init(color: .white.opacity(0.96), location: flashStop),
                                        .init(color: .white.opacity(0.46), location: lensCenterStop),
                                        .init(color: .white.opacity(0.06), location: lensRightStop),
                                        .init(color: .white.opacity(0.0), location: 1.0)
                                    ],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                            .position(x: bodyOriginX + bodySize.width / 2,
                                      y: TrayLayout.topBarHeight + bodySize.height / 2 + cameraEntryDrop)
                            .opacity(ghostCameraOpacity)
                    }

                    // Whisper-subtle slit lip glow while photo emerges
                    if slotGlow > 0.005 {
                        Capsule()
                            .fill(Paper.accent.opacity(0.28 * Double(slotGlow)))
                            .frame(width: optics.slotWidth * 0.84, height: 3.0)
                            .blur(radius: 3.0)
                            .position(slotPt)
                    }

                    if t >= 0.105 && ghostPrintOpacity > 0.001 {
                        LensEjectPrint(imageURL: cue.imageURL, size: cardSize, rounded: true, border: 7)
                            .overlay(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(Color.white.opacity(developHaze))
                                    .allowsHitTesting(false)
                            )
                            .compositingGroup()
                            .rotation3DEffect(.degrees(pitchX), axis: (x: 1, y: 0, z: 0), anchor: .top, perspective: 0.58)
                            .rotation3DEffect(.degrees(bankY), axis: (x: 0, y: 1, z: 0), anchor: .center, perspective: 0.58)
                            .scaleEffect(scale)
                            .shadow(
                                color: .black.opacity(0.14 * shadowFade),
                                radius: 4 + 7 * standUp,
                                y: 2 + 4 * standUp
                            )
                            .opacity(ghostPrintOpacity)
                            .position(x: posX, y: posY)
                            .mask {
                                VStack(spacing: 0) {
                                    Color.clear.frame(height: slitMaskTop)
                                    Color.white
                                }
                                .frame(width: geometry.size.width, height: geometry.size.height)
                            }
                    }
                }
                .frame(width: geometry.size.width, height: geometry.size.height)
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
