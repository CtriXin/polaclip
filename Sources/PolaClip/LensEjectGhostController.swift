import AppKit
import SwiftUI

struct LensEjectCue: Equatable {
    let id = UUID()
    let imageURL: URL?
}

struct LensEjectPrint: View {
    let imageURL: URL?
    var photo: NSImage? = nil
    let size: CGSize
    var rounded = true
    var border: CGFloat = 7

    var body: some View {
        let resolvedPhoto = photo ?? imageURL.flatMap { Thumbnails.image(for: $0) }
        VStack(spacing: 0) {
            GeometryReader { geometry in
                ZStack {
                    if let resolvedPhoto {
                        Image(nsImage: resolvedPhoto)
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
        let trayRectInPanel: CGRect
        let islandRectInPanel: CGRect
        if isIsland {
            frame = islandLayout.frame
            trayRectInPanel = CGRect(origin: .zero, size: frame.size)
            islandRectInPanel = CGRect(origin: .zero, size: frame.size)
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
            // Span from below the bottom ejection slot all the way up to the MacBook notch / top bar
            // so the Polaroid print can smoothly shrink and arc right into the notch at the finale!
            let minX = min(base.minX, islandLayout.frame.minX)
            let maxX = max(base.maxX, islandLayout.frame.maxX)
            let minY = base.minY - extraBottomPad
            let maxY = max(base.maxY, islandLayout.frame.maxY)
            frame = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
            trayRectInPanel = CGRect(
                x: base.minX - frame.minX,
                y: frame.maxY - base.maxY,
                width: base.width,
                height: base.height
            )
            islandRectInPanel = CGRect(
                x: islandLayout.frame.minX - frame.minX,
                y: frame.maxY - islandLayout.frame.maxY,
                width: islandLayout.frame.width,
                height: islandLayout.frame.height
            )
        }

        let preloadedPhoto = cue.imageURL.flatMap { Thumbnails.image(for: $0) }
        let content = LensEjectStage(
            cue: cue,
            photo: preloadedPhoto,
            startedAt: Date(),
            island: isIsland,
            islandLayout: islandLayout,
            size: frame.size,
            trayRectInPanel: trayRectInPanel,
            islandRectInPanel: islandRectInPanel,
            cardSize: settings.cardSize.size
        )
        panel.contentView = NSHostingView(rootView: content)
        panel.setFrame(frame, display: true)
        panel.orderFrontRegardless()
        dismissTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(isIsland ? 960 : 1420)) }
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
                Text(L10n.tr("刚体验了「拍立得大快门」"))
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundStyle(.primary)
                Text(L10n.tr("之后默认用轻巧的「灵动岛收片」，设置页可随时切换"))
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Button(action: onKeepFull) {
                Text(L10n.tr("保留大快门"))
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
            .help(L10n.tr("关闭提示（后续保持默认灵动岛收片）"))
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
    let photo: NSImage?
    let startedAt: Date
    let island: Bool
    let islandLayout: IslandEjectLayout
    let size: CGSize
    var trayRectInPanel: CGRect = .zero
    var islandRectInPanel: CGRect = .zero
    let cardSize: CGSize
    @ObservedObject private var settings = PolaSettings.shared

    var body: some View {
        Group {
            if island { islandStage }
            else { trayStage }
        }
        .frame(width: size.width, height: size.height)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// 120Hz ProMotion organic 4-beat Dynamic Island / compact-bar capture sequence:
    /// 1. 0.00s..0.15s: Instant shutter press + smooth warm Fresnel flash bloom as black island glides open.
    /// 2. 0.14s..0.36s: Photo print glides smoothly out from the lens (or notch edge) into the right thumbnail slot.
    /// 3. 0.36s..0.70s: Clean hold so the user effortlessly confirms the captured print.
    /// 4. 0.70s..0.90s: Elements gently tuck inward and the black island smoothly retracts.
    private var islandStage: some View {
        let isFloating: Bool = {
            switch islandLayout.mode {
            case .splitAroundCutout(_, let floating): return floating
            case .compactBar: return false
            }
        }()
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: isFloating ? size.height / 2 : 0,
            bottomLeadingRadius: isFloating ? size.height / 2 : 12,
            bottomTrailingRadius: isFloating ? size.height / 2 : 12,
            topTrailingRadius: isFloating ? size.height / 2 : 0
        )
        // GPU-cached static mini print so TimelineView NEVER decodes or re-layouts inside its 120Hz loop
        let cachedThumb = LensEjectPrint(imageURL: cue.imageURL, photo: photo, size: CGSize(width: 28, height: 22), border: 1.5)
            .drawingGroup()

        return TimelineView(.animation) { context in
            let t = min(0.92, max(0, context.date.timeIntervalSince(startedAt)))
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

            ZStack {
                shape.fill(.black)

                switch islandLayout.mode {
                case .splitAroundCutout(let cutoutWidth, _):
                    // Vermilion red dot on LEFT notch flank; Polaroid photo glides out cleanly on RIGHT flank (zero notch crossing!)
                    let redDotX = size.width / 2 - cutoutWidth / 2 - 24
                    let thumbStartX = size.width / 2 + cutoutWidth / 2 - 2
                    let thumbEndX = size.width / 2 + cutoutWidth / 2 + 28
                    let thumbX = thumbStartX + (thumbEndX - thumbStartX) * ejectProgress

                    ZStack {
                        shutterButton(diameter: 7.5, press: shutterPress, glow: flashIntensity)
                            .position(x: redDotX, y: size.height / 2)
                            .opacity(contentAlpha)

                        if t >= 0.12 {
                            cachedThumb
                                .scaleEffect(0.42 + 0.58 * ejectProgress)
                                .rotationEffect(.degrees(Double((1 - ejectProgress) * 6)))
                                .opacity(ejectAlpha * contentRetire)
                                .position(x: thumbX, y: size.height / 2)
                        }
                    }

                case .compactBar:
                    // Sleek compact black bar on plain external monitors: red dot on left, photo glides out on right
                    let redDotX: CGFloat = 22
                    let thumbStartX = redDotX + 4
                    let thumbEndX = size.width - 28
                    let thumbX = thumbStartX + (thumbEndX - thumbStartX) * ejectProgress

                    ZStack {
                        if t >= 0.12 {
                            cachedThumb
                                .scaleEffect(0.26 + 0.74 * ejectProgress)
                                .rotationEffect(.degrees(Double((1 - ejectProgress) * 7)))
                                .opacity(ejectAlpha * contentRetire)
                                .position(x: thumbX, y: size.height / 2)
                        }

                        shutterButton(diameter: 7.5, press: shutterPress, glow: flashIntensity)
                            .position(x: redDotX, y: size.height / 2)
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

    /// Silky 1.38s C²-continuous ProMotion Polaroid-to-Notch choreography (`快门拍照动效`):
    /// - Static GPU-cached `PolaroidBodyEtch` (`.drawingGroup()`) avoids 60fps Canvas re-tessellation completely
    ///   so every frame runs locked smooth on Metal with zero stutter.
    /// - Overlapped quintic `smootherStep` curves flow seamlessly without a single stop-start kink:
    ///   1. 0.00..0.24s: Soft camera exhale-in + smooth radial xenon flash bloom.
    ///   2. 0.14..0.64s: Print glides smoothly out of bottom slit, pitches upright (70° -> 0°) in one continuous arc
    ///                   beside the camera shoulder while the camera exhales smoothly down to 0.0.
    ///   3. 0.56..1.10s: Overlapping the deceleration seamlessly, print floats upward along a single grand Bézier arc
    ///                   while shrinking smoothly to dock right beside the MacBook Notch / Dynamic Island.
    ///   4. 1.06..1.36s: Mini print tucks softly into the notch as the island retracts and dissolves linearly to 0.0.
    private var trayStage: some View {
        let trayRect = trayRectInPanel.width > 1 ? trayRectInPanel : CGRect(origin: .zero, size: size)
        let islandRect = islandRectInPanel.width > 1 ? islandRectInPanel : CGRect(x: size.width / 2 - 60, y: 0, width: 120, height: 32)
        let bodyWidth = max(1, trayRect.width - TopTrayView.gripWidth - 0.75)
        let bodyHeight = max(1, trayRect.height - TrayLayout.topBarHeight)
        let bodyOriginX: CGFloat = trayRect.minX + (settings.trayGripSide == .leading ? (TopTrayView.gripWidth + 0.75) : 0)
        let bodyOriginY: CGFloat = trayRect.minY + TrayLayout.topBarHeight
        let bodySize = CGSize(width: bodyWidth, height: bodyHeight)
        let optics = PolaroidOptics(stripSize: bodySize)

        let bw = max(1, bodySize.width)
        let flashStop = min(0.82, max(0.10, Double(optics.flashCenter.x / bw)))
        let lensCenterStop = min(0.95, max(flashStop + 0.06, Double(optics.lensCenter.x / bw)))
        let lensRightStop = min(1.0, max(lensCenterStop + 0.03, Double((optics.lensCenter.x + optics.lensDiam * 0.48) / bw)))

        // Pre-built GPU-cached static camera & Polaroid card views so TimelineView ONLY animates cheap Metal transforms/opacities!
        let cachedCamera = PolaroidBodyEtch(itemCount: 0, limit: 0, flashPulse: false, showSpec: false)
            .frame(width: bodySize.width, height: bodySize.height)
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
            .drawingGroup()

        let cachedPrint = LensEjectPrint(imageURL: cue.imageURL, photo: photo, size: cardSize, rounded: true, border: 7)
            .drawingGroup()

        let slotPt = CGPoint(x: bodyOriginX + optics.slotCenter.x, y: bodyOriginY + optics.slotCenter.y)
        let flashPt = CGPoint(x: bodyOriginX + optics.flashCenter.x, y: bodyOriginY + optics.flashCenter.y)
        let minLeftX = bodyOriginX + 22 + cardSize.width / 2
        let shoulderLeftX = max(18, optics.flashLeftX - optics.lensDiam * 0.42)
        let besideCameraX = bodyOriginX + shoulderLeftX - cardSize.width / 2 - 24
        let restX = max(minLeftX, besideCameraX)
        let restY = bodyOriginY + TrayLayout.stripTopPadding + cardSize.height / 2

        let isFloatingIsland: Bool = {
            switch islandLayout.mode {
            case .splitAroundCutout(_, let floating): return floating
            case .compactBar: return false
            }
        }()
        // Dock on the RIGHT flank of the physical notch so the photo arcs smoothly upward without ever crossing behind the hardware camera cutout!
        let dockX: CGFloat = {
            switch islandLayout.mode {
            case .splitAroundCutout(let cutoutWidth, _):
                return islandRect.midX + cutoutWidth / 2 + 26
            case .compactBar:
                return islandRect.midX + 24
            }
        }()
        let dockY: CGFloat = islandRect.midY
        let tuckEndX: CGFloat = islandRect.midX + 8
        let slitFitScale = min(0.72, max(0.46, (optics.slotWidth * 0.80) / max(1, cardSize.width)))
        let notchThumbScale = min(26.0 / max(1, cardSize.width), 21.0 / max(1, cardSize.height))

        let islandShape = UnevenRoundedRectangle(
            topLeadingRadius: isFloatingIsland ? islandRect.height / 2 : 0,
            bottomLeadingRadius: isFloatingIsland ? islandRect.height / 2 : 12,
            bottomTrailingRadius: isFloatingIsland ? islandRect.height / 2 : 12,
            topTrailingRadius: isFloatingIsland ? islandRect.height / 2 : 0
        )

        return TimelineView(.animation) { context in
            let t = min(1.40, max(0, context.date.timeIntervalSince(startedAt)))

            // 1. Camera silky C² breath: gentle rise (0.00..0.16s) -> soft exhale down (0.20..0.70s) to exact 0.0
            let camIn = smootherStep(t / 0.16)
            let camRecede = smootherStep((t - 0.18) / 0.24)
            let camOut = smootherStep((t - 0.40) / 0.30)
            let ghostCameraOpacity = Double(camIn) * (0.82 - 0.54 * Double(camRecede)) * Double(1 - camOut)
            let cameraDriftY = CGFloat((1 - camIn) * -5.0)

            // Smooth warm radial xenon flash bloom (bell curve, zero harsh boolean snap!)
            let flashUp = smootherStep((t - 0.04) / 0.06)
            let flashDown = 1 - smootherStep((t - 0.10) / 0.18)
            let flashBloom = Double(flashUp * flashDown)

            // 2. Overlapped continuous print flight (quintic C² smootherStep everywhere -> zero velocity kinks!)
            let emerge = smootherStep((t - 0.14) / 0.44)      // 0.14..0.58s: smooth 3D slot emergence -> upright beside camera
            let fly = smootherStep((t - 0.54) / 0.52)         // 0.54..1.06s: overlapping gently, floats & shrinks to top notch
            let tuck = smootherStep((t - 1.04) / 0.28)        // 1.04..1.32s: softly tucks inward into the notch

            // Continuous trajectory with ZERO sharp direction reversals:
            // Starts right below slit lip, curves smoothly leftward & upward to rest beside camera, then arcs gently up into notch!
            let startX = slotPt.x
            let startY = slotPt.y + 8
            let emergeCtrlX = (startX + restX) * 0.42
            let emergeCtrlY = startY + 14
            let emt = 1 - emerge
            let p1X = emt * emt * startX + 2 * emt * emerge * emergeCtrlX + emerge * emerge * restX
            let p1Y = emt * emt * startY + 2 * emt * emerge * emergeCtrlY + emerge * emerge * restY

            let flyCtrlX = (restX + dockX) * 0.50 + 18
            let flyCtrlY = min(restY, dockY) + 14
            let fmt = 1 - fly
            let p2X = fmt * fmt * p1X + 2 * fmt * fly * flyCtrlX + fly * fly * dockX
            let p2Y = fmt * fmt * p1Y + 2 * fmt * fly * flyCtrlY + fly * fly * dockY

            let posX = p2X + (tuckEndX - p2X) * tuck
            let posY = p2Y

            // Smooth C² 3D tilt: 70° flat paper at slit -> gently stands upright 0° -> subtle airy glide tilt toward notch
            let pitchX: Double = 70.0 * Double(pow(1 - emerge, 1.35))
            let bankY: Double = -6.0 * sin(.pi * Double(emerge))
            let flyTilt: Double = -6.5 * sin(.pi * Double(fly))

            // Smooth C² scale: slit fit -> full 1.0 hero -> sleek notch thumbnail -> gentle tuck
            let heroScale = slitFitScale + (1.0 - slitFitScale) * emerge
            let scale = (heroScale + (notchThumbScale - heroScale) * fly) * (1.0 - 0.22 * tuck)

            // Smooth Polaroid developing haze clears gradually as paper stands upright
            let developHaze = 0.34 * Double(pow(1 - emerge, 1.4))

            // Print opacity: smooth linear-soft entry (0.14..0.24s) -> hero 0.96 -> smooth linear fade-out to exact 0.0 (1.10..1.36s)
            let printIn = smootherStep((t - 0.14) / 0.10)
            let printLinearOut = 1.0 - min(1.0, max(0.0, (t - 1.10) / 0.26))
            let ghostPrintOpacity = Double(printIn) * printLinearOut * 0.96
            // Soft shadow fades cleanly out before flight so there is never a dark smudge
            let shadowFade = Double(printIn) * Double(pow(max(0, 1 - fly), 2.0)) * printLinearOut

            // 3. Top Notch / Dynamic Island gentle bloom & retract (overlapped smoothly with print arrival)
            let notchOpen = smootherStep((t - 0.62) / 0.28)
            let notchClose = smootherStep((t - 1.06) / 0.28)
            let notchExpand = max(0, min(1, notchOpen * (1 - notchClose)))
            let notchMaskW = islandLayout.collapsedWidth + (islandRect.width - islandLayout.collapsedWidth) * notchExpand
            let notchFade: Double = islandLayout.mode == .compactBar
                ? Double(smootherStep((t - 0.62) / 0.16)) * (1.0 - min(1.0, max(0.0, (t - 1.14) / 0.22)))
                : Double(smootherStep((t - 0.60) / 0.12)) * (1.0 - min(1.0, max(0.0, (t - 1.18) / 0.18)))
            let dockGlow = Double(smootherStep((t - 0.98) / 0.10) * (1 - smootherStep((t - 1.08) / 0.16)))

            let slotGlow = Double(smootherStep((t - 0.12) / 0.10) * (1 - smootherStep((t - 0.28) / 0.18))) * Double(1 - camOut)

            ZStack {
                // 1. GPU-cached Ghost Polaroid Camera (butter-smooth locked frame rate!)
                if ghostCameraOpacity > 0.002 {
                    cachedCamera
                        .position(x: bodyOriginX + bodySize.width / 2,
                                  y: bodyOriginY + bodySize.height / 2 + cameraDriftY)
                        .opacity(ghostCameraOpacity)
                }

                // 2. Smooth radial xenon flash bloom overlaid cheaply on GPU
                if flashBloom > 0.005 {
                    Ellipse()
                        .fill(
                            RadialGradient(
                                colors: [
                                    Color(red: 1.0, green: 0.98, blue: 0.91).opacity(0.92 * flashBloom),
                                    Color(red: 1.0, green: 0.92, blue: 0.78).opacity(0.40 * flashBloom),
                                    .clear
                                ],
                                center: .center,
                                startRadius: 2,
                                endRadius: optics.flashSize.width * 0.95
                            )
                        )
                        .frame(width: optics.flashSize.width * 1.9, height: optics.flashSize.height * 2.2)
                        .position(x: flashPt.x, y: flashPt.y + cameraDriftY)
                }

                // 3. Soft warm slit lip glow while photo emerges
                if slotGlow > 0.005 {
                    Capsule()
                        .fill(Paper.accent.opacity(0.24 * slotGlow))
                        .frame(width: optics.slotWidth * 0.82, height: 3.0)
                        .blur(radius: 3.0)
                        .position(slotPt)
                }

                // 4. Top Notch / Dynamic Island receiver (minimalist red dot on right flank)
                if t >= 0.58 && notchFade > 0.004 {
                    ZStack {
                        islandShape.fill(.black)
                        islandShape
                            .strokeBorder(Color.white.opacity(0.20 * dockGlow), lineWidth: 0.9)

                        if case .splitAroundCutout(let cutoutWidth, _) = islandLayout.mode {
                            shutterButton(diameter: 7.0, press: 0, glow: CGFloat(dockGlow))
                                .position(x: islandRect.width / 2 - cutoutWidth / 2 - 24, y: islandRect.height / 2)
                                .opacity(Double(notchExpand))
                        } else {
                            shutterButton(diameter: 7.0, press: 0, glow: CGFloat(dockGlow))
                                .position(x: 22, y: islandRect.height / 2)
                                .opacity(Double(notchExpand))
                        }
                    }
                    .frame(width: islandRect.width, height: islandRect.height)
                    .mask {
                        islandShape.frame(width: max(18, notchMaskW), height: islandRect.height)
                    }
                    .opacity(notchFade)
                    .position(x: islandRect.midX, y: islandRect.midY)
                }

                // 5. GPU-cached Hero Polaroid Print: one unbroken silky ribbon from bottom slit -> upright -> top notch!
                if t >= 0.135 && ghostPrintOpacity > 0.002 {
                    cachedPrint
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(Color.white.opacity(developHaze))
                                .allowsHitTesting(false)
                        )
                        .compositingGroup()
                        .rotation3DEffect(.degrees(pitchX), axis: (x: 1, y: 0, z: 0), anchor: .top, perspective: 0.58)
                        .rotation3DEffect(.degrees(bankY), axis: (x: 0, y: 1, z: 0), anchor: .center, perspective: 0.58)
                        .rotationEffect(.degrees(flyTilt))
                        .scaleEffect(scale)
                        .shadow(
                            color: .black.opacity(0.14 * shadowFade),
                            radius: 10,
                            y: 4
                        )
                        .opacity(ghostPrintOpacity)
                        .position(x: posX, y: posY)
                }
            }
            .frame(width: size.width, height: size.height)
        }
    }

    /// Quintic C² smootherstep (`6x⁵ - 15x⁴ + 10x³`) — zero velocity AND zero acceleration kinks at 0 and 1.
    private func smootherStep(_ value: Double) -> CGFloat {
        let x = min(1, max(0, value))
        return CGFloat(x * x * x * (x * (x * 6 - 15) + 10))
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
