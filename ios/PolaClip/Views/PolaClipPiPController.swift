import AVFoundation
import AVKit
import CoreMedia
import CoreVideo
import SwiftUI
import UIKit

/// Compliant Picture-in-Picture live preview strip for PolaClip.
///
/// Renders real, glanceable clipboard & sync status into a sleek narrow Polaroid bar
/// (`640 × 176`, ~3.6:1 aspect ratio) using Apple's native `AVSampleBufferDisplayLayer`
/// Picture-in-Picture API — zero fake video files, zero hidden 1px hacks, user-initiated only.
///
/// Security invariants:
/// - Detected secrets are NEVER rendered in plaintext inside PiP (strictly `PolaClipSecurity.fullMask`).
/// - Audio session uses `.mixWithOthers` only while PiP is active so music/calls are never interrupted,
///   and deactivates cleanly when PiP stops.
@MainActor
final class PolaClipPiPController: NSObject, ObservableObject {
    struct Snapshot: Equatable {
        let isOnline: Bool
        let deviceCount: Int
        let sourceDevice: String
        let headline: String
        let badge: String
        let isOTP: Bool
        let isSecret: Bool
        let copiedNotice: Bool
    }

    #if POLACLIP_ENABLE_PIP_AUDIO
    @Published private(set) var isSupported = AVPictureInPictureController.isPictureInPictureSupported()
    #else
    @Published private(set) var isSupported = false
    #endif
    @Published private(set) var isActive = false
    @Published private(set) var statusMessage: String?

    private var pipController: AVPictureInPictureController?
    private weak var displayLayer: AVSampleBufferDisplayLayer?
    private var lastSnapshot: Snapshot?
    private var frameIndex: Int64 = 0

    static let renderSize = CGSize(width: 640, height: 176)

    func attach(layer: AVSampleBufferDisplayLayer) {
        #if POLACLIP_ENABLE_PIP_AUDIO
        guard displayLayer !== layer else { return }
        displayLayer = layer
        layer.videoGravity = .resizeAspect
        layer.backgroundColor = UIColor(red: 0.11, green: 0.11, blue: 0.10, alpha: 1).cgColor

        let source = AVPictureInPictureController.ContentSource(
            sampleBufferDisplayLayer: layer,
            playbackDelegate: self
        )
        let controller = AVPictureInPictureController(contentSource: source)
        controller.delegate = self
        controller.canStartPictureInPictureAutomaticallyFromInline = false
        // Hide seek/skip buttons since this is a live status strip, not a scrubbable movie.
        controller.requiresLinearPlayback = true
        pipController = controller
        isSupported = AVPictureInPictureController.isPictureInPictureSupported()

        if let snap = lastSnapshot {
            enqueueFrame(for: snap)
        }
        #endif
    }

    func update(snapshot: Snapshot) {
        lastSnapshot = snapshot
        enqueueFrame(for: snapshot)
    }

    func toggle(snapshot: Snapshot) {
        lastSnapshot = snapshot
        if isActive {
            stop()
        } else {
            start(snapshot: snapshot)
        }
    }

    func start(snapshot: Snapshot) {
        #if POLACLIP_ENABLE_PIP_AUDIO
        lastSnapshot = snapshot
        guard AVPictureInPictureController.isPictureInPictureSupported() else {
            statusMessage = "当前设备暂不支持画中画"
            return
        }
        guard let pipController else {
            statusMessage = "画中画正在初始化，请稍后再试"
            return
        }

        configureAudioSession(active: true)
        enqueueFrame(for: snapshot)

        // Allow the sample buffer display layer one render pass before starting PiP.
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(120))
            if pipController.isPictureInPicturePossible {
                pipController.startPictureInPicture()
                statusMessage = nil
            } else {
                // Retry once more after a short tick for first-time initialization.
                self.enqueueFrame(for: snapshot)
                try? await Task.sleep(for: .milliseconds(220))
                if pipController.isPictureInPicturePossible {
                    pipController.startPictureInPicture()
                    self.statusMessage = nil
                } else {
                    self.configureAudioSession(active: false)
                    self.statusMessage = "画中画尚未就绪，请再点一次"
                }
            }
        }
        #endif
    }

    func stop() {
        pipController?.stopPictureInPicture()
        configureAudioSession(active: false)
        isActive = false
    }

    /// Renders the exact same `640×176` Polaroid narrow-strip frame used by `AVSampleBufferDisplayLayer`
    /// as a `UIImage`, for the in-app live preview sheet and Simulator interactive preview.
    func renderPreviewImage(for snapshot: Snapshot) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: Self.renderSize, format: format)
        return renderer.image { _ in
            drawStrip(snapshot: snapshot, in: CGRect(origin: .zero, size: Self.renderSize))
        }
    }

    // MARK: - Audio Session (.mixWithOthers, active only while PiP runs)

    private func configureAudioSession(active: Bool) {
#if POLACLIP_ENABLE_PIP_AUDIO
        let session = AVAudioSession.sharedInstance()
        do {
            if active {
                try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
                try session.setActive(true)
            } else {
                try session.setActive(false, options: [.notifyOthersOnDeactivation])
            }
        } catch {
            // Non-fatal in simulator or restricted environments.
        }
#else
        _ = active
#endif
    }

    // MARK: - Live Polaroid Narrow Strip Renderer

    private func enqueueFrame(for snapshot: Snapshot) {
        guard let layer = displayLayer else { return }
        if layer.sampleBufferRenderer.status == .failed {
            layer.sampleBufferRenderer.flush()
        }
        guard let sampleBuffer = makeSampleBuffer(for: snapshot) else { return }
        layer.sampleBufferRenderer.flush()
        layer.sampleBufferRenderer.enqueue(sampleBuffer)
    }

    private func makeSampleBuffer(for snapshot: Snapshot) -> CMSampleBuffer? {
        let width = Int(Self.renderSize.width)
        let height = Int(Self.renderSize.height)

        var pixelBuffer: CVPixelBuffer?
        let attrs: [String: Any] = [
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:],
        ]
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            attrs as CFDictionary,
            &pixelBuffer
        )
        guard status == kCVReturnSuccess, let pb = pixelBuffer else { return nil }

        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }

        guard let base = CVPixelBufferGetBaseAddress(pb) else { return nil }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let ctx = CGContext(
            data: base,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(pb),
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else { return nil }

        // Flip CGContext to UIKit top-left coordinates.
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: 1, y: -1)

        UIGraphicsPushContext(ctx)
        drawStrip(snapshot: snapshot, in: CGRect(origin: .zero, size: Self.renderSize))
        UIGraphicsPopContext()

        var formatDesc: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pb,
            formatDescriptionOut: &formatDesc
        ) == noErr, let format = formatDesc else { return nil }

        frameIndex += 1
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: 30),
            presentationTimeStamp: CMTime(value: frameIndex, timescale: 30),
            decodeTimeStamp: .invalid
        )

        var sampleBuffer: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pb,
            formatDescription: format,
            sampleTiming: &timing,
            sampleBufferOut: &sampleBuffer
        ) == noErr, let sb = sampleBuffer else { return nil }

        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: true) as? [NSMutableDictionary],
           let first = attachments.first {
            first[kCMSampleAttachmentKey_DisplayImmediately as String] = true
        }
        return sb
    }

    private func drawStrip(snapshot: Snapshot, in rect: CGRect) {
        // Warm Polaroid darkroom card background
        let bg = UIColor(red: 0.114, green: 0.110, blue: 0.102, alpha: 1.0)
        bg.setFill()
        UIRectFill(rect)

        let coral = UIColor(red: 1.0, green: 0.353, blue: 0.212, alpha: 1.0)
        let ochre = UIColor(red: 0.96, green: 0.76, blue: 0.20, alpha: 1.0)
        let cobalt = UIColor(red: 0.20, green: 0.45, blue: 0.85, alpha: 1.0)
        let emerald = UIColor(red: 0.18, green: 0.78, blue: 0.50, alpha: 1.0)

        // Subtle inner card well
        let wellRect = rect.insetBy(dx: 14, dy: 12)
        let wellPath = UIBezierPath(roundedRect: wellRect, cornerRadius: 20)
        UIColor(red: 0.165, green: 0.160, blue: 0.148, alpha: 1.0).setFill()
        wellPath.fill()
        UIColor.white.withAlphaComponent(0.08).setStroke()
        wellPath.lineWidth = 1.5
        wellPath.stroke()

        // Status dot
        let dotColor = snapshot.isOnline ? emerald : ochre
        dotColor.setFill()
        UIBezierPath(ovalIn: CGRect(x: 34, y: 31, width: 12, height: 12)).fill()

        // Top header: 拍立贴 · 在线
        let headerText = snapshot.isOnline
            ? "拍立贴 · \(max(snapshot.deviceCount, 1)) 台在线"
            : "拍立贴 · 待机中"
        let headerAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 22, weight: .bold),
            .foregroundColor: UIColor.white.withAlphaComponent(0.92),
        ]
        (headerText as NSString).draw(at: CGPoint(x: 56, y: 24), withAttributes: headerAttrs)

        // Top-right badge pill (source device / copied / OTP)
        let pillText = snapshot.copiedNotice ? "✓ 已自动写入剪贴板" : "\(snapshot.sourceDevice) · \(snapshot.badge)"
        let pillColor = snapshot.copiedNotice ? emerald : (snapshot.isOTP || snapshot.isSecret ? coral : cobalt)
        let pillAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 18, weight: .bold),
            .foregroundColor: pillColor,
        ]
        let pillSize = (pillText as NSString).size(withAttributes: pillAttrs)
        let pillRect = CGRect(
            x: rect.width - pillSize.width - 54,
            y: 23,
            width: pillSize.width + 24,
            height: 30
        )
        pillColor.withAlphaComponent(0.18).setFill()
        UIBezierPath(roundedRect: pillRect, cornerRadius: 15).fill()
        (pillText as NSString).draw(
            at: CGPoint(x: pillRect.minX + 12, y: pillRect.minY + 4),
            withAttributes: pillAttrs
        )

        // Main preview text (single clean clamped line, secrets strictly masked)
        let displayBody: String
        if snapshot.isSecret {
            displayBody = PolaClipSecurity.fullMask
        } else {
            displayBody = snapshot.headline.replacingOccurrences(of: "\n", with: " ")
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let bodyFont = snapshot.isOTP
            ? UIFont.monospacedSystemFont(ofSize: 34, weight: .black)
            : UIFont.monospacedSystemFont(ofSize: 26, weight: .semibold)
        let bodyAttrs: [NSAttributedString.Key: Any] = [
            .font: bodyFont,
            .foregroundColor: snapshot.isSecret ? coral : UIColor(red: 0.969, green: 0.957, blue: 0.933, alpha: 1.0),
            .paragraphStyle: paragraph,
        ]
        let bodyRect = CGRect(x: 34, y: 74, width: rect.width - 68, height: 46)
        (displayBody as NSString).draw(in: bodyRect, withAttributes: bodyAttrs)

        // Bottom caption + vermilion Polaroid stripe
        let hintText = snapshot.isSecret
            ? "机密内容已隐藏 · 回到主界面 Face ID 解锁"
            : "新卡片自动同步 · 向屏幕侧边轻推可收起"
        let hintAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 16, weight: .medium),
            .foregroundColor: UIColor.white.withAlphaComponent(0.50),
        ]
        (hintText as NSString).draw(at: CGPoint(x: 34, y: 128), withAttributes: hintAttrs)

        let stripeY: CGFloat = 135
        let stripeW: CGFloat = 44
        let stripeH: CGFloat = 6
        coral.setFill()
        let r = CGRect(x: rect.width - 34 - stripeW, y: stripeY, width: stripeW, height: stripeH)
        UIBezierPath(roundedRect: r, cornerRadius: 3).fill()
    }
}

// MARK: - AVPictureInPictureControllerDelegate

extension PolaClipPiPController: AVPictureInPictureControllerDelegate {
    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        Task { @MainActor in
            self.isActive = true
            self.statusMessage = nil
        }
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        Task { @MainActor in
            self.isActive = false
            self.configureAudioSession(active: false)
        }
    }

    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        failedToStartPictureInPictureWithError error: Error
    ) {
        Task { @MainActor in
            self.isActive = false
            self.configureAudioSession(active: false)
            self.statusMessage = "画中画启动失败：\(error.localizedDescription)"
        }
    }
}

// MARK: - AVPictureInPictureSampleBufferPlaybackDelegate

extension PolaClipPiPController: AVPictureInPictureSampleBufferPlaybackDelegate {
    nonisolated func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, setPlaying playing: Bool) {}

    nonisolated func pictureInPictureControllerTimeRangeForPlayback(_ pictureInPictureController: AVPictureInPictureController) -> CMTimeRange {
        CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity)
    }

    nonisolated func pictureInPictureControllerIsPlaybackPaused(_ pictureInPictureController: AVPictureInPictureController) -> Bool {
        false
    }

    nonisolated func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, didTransitionToRenderSize newRenderSize: CMVideoDimensions) {}

    nonisolated func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, skipByInterval skipInterval: CMTime) async {}
}

// MARK: - Hidden Host View required by AVPictureInPictureController

struct PolaPiPHostView: UIViewRepresentable {
    let controller: PolaClipPiPController

    func makeUIView(context: Context) -> SampleBufferLayerView {
        let view = SampleBufferLayerView()
        view.isUserInteractionEnabled = false
        view.alpha = 0.01 // Must remain in view hierarchy with non-zero alpha for AVKit PiP
        controller.attach(layer: view.sampleLayer)
        return view
    }

    func updateUIView(_ uiView: SampleBufferLayerView, context: Context) {
        controller.attach(layer: uiView.sampleLayer)
    }

    final class SampleBufferLayerView: UIView {
        override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }
        var sampleLayer: AVSampleBufferDisplayLayer { layer as! AVSampleBufferDisplayLayer }
    }
}
