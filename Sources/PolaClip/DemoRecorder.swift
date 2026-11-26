import AVFoundation
import CoreMedia
import ScreenCaptureKit

/// Records one area of one display to a ProRes master with ScreenCaptureKit.
///
/// `.app` captures this process's windows only (stage, tray, capsule, the
/// pointer); `.display` captures the display with every other application
/// excluded, which also keeps windows the system draws on our behalf (the
/// drag image). Either way no other app's window can end up in the video.
final class DemoRecorder: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    enum FilterMode: String {
        case app, display
    }

    struct Summary {
        let url: URL
        let filter: FilterMode
        /// Host time (seconds, `CACurrentMediaTime` base) of the first frame.
        let firstFrameTime: TimeInterval
        let lastFrameTime: TimeInterval
        let frames: Int
    }

    enum RecorderError: Error, CustomStringConvertible {
        case displayNotFound, noFrames, writer(String)
        var description: String {
            switch self {
            case .displayNotFound: return "display not found in shareable content"
            case .noFrames: return "no frame was captured"
            case .writer(let m): return "asset writer: \(m)"
            }
        }
    }

    private let displayID: CGDirectDisplayID
    /// Display-local, top-left origin, points.
    private let sourceRect: CGRect
    private let pixelSize: CGSize
    private let url: URL
    private let requested: FilterMode
    private let queue = DispatchQueue(label: "io.github.ctrixin.polaclip.demo.recorder")

    private var stream: SCStream?
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var firstPTS: CMTime?
    private var lastPTS: CMTime?
    private var lastBuffer: CVPixelBuffer?
    private var frames = 0
    private var failure: String?
    private(set) var filterUsed: FilterMode = .app

    init(displayID: CGDirectDisplayID, sourceRect: CGRect, pixelSize: CGSize, url: URL, filter: FilterMode) {
        self.displayID = displayID
        self.sourceRect = sourceRect
        self.pixelSize = pixelSize
        self.url = url
        self.requested = filter
    }

    func start() async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
            throw RecorderError.displayNotFound
        }
        let pid = getpid()
        let me = content.applications.first { $0.processID == pid }
        let filter: SCContentFilter
        if requested == .app, let me {
            filter = SCContentFilter(display: display, including: [me], exceptingWindows: [])
            filterUsed = .app
        } else {
            let others = content.applications.filter { $0.processID != pid }
            filter = SCContentFilter(display: display, excludingApplications: others, exceptingWindows: [])
            filterUsed = .display
        }

        let config = SCStreamConfiguration()
        config.sourceRect = sourceRect
        config.width = Int(pixelSize.width)
        config.height = Int(pixelSize.height)
        config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        config.showsCursor = true
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.colorSpaceName = CGColorSpace.sRGB
        config.queueDepth = 8
        config.capturesAudio = false
        config.captureResolution = .best

        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.proRes422,
            AVVideoWidthKey: Int(pixelSize.width),
            AVVideoHeightKey: Int(pixelSize.height),
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
        ])
        input.expectsMediaDataInRealTime = true
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: Int(pixelSize.width),
            kCVPixelBufferHeightKey as String: Int(pixelSize.height),
        ])
        guard writer.canAdd(input) else { throw RecorderError.writer("cannot add the video input") }
        writer.add(input)
        guard writer.startWriting() else { throw RecorderError.writer(writer.error?.localizedDescription ?? "start") }
        self.writer = writer
        self.input = input
        self.adaptor = adaptor

        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await stream.startCapture()
        self.stream = stream
    }

    /// Stops the capture, holds the last frame up to "now" (ScreenCaptureKit
    /// sends nothing while the screen is still) and closes the file.
    func stop() async throws -> Summary {
        if let stream { try? await stream.stopCapture() }
        stream = nil
        let end = CMClockGetTime(CMClockGetHostTimeClock())
        let state: (first: CMTime?, last: CMTime?, frames: Int, failure: String?) = queue.sync {
            if let last = lastPTS, let buffer = lastBuffer, let input, let adaptor, input.isReadyForMoreMediaData,
               CMTimeCompare(end, last) > 0, adaptor.append(buffer, withPresentationTime: end) {
                lastPTS = end
                frames += 1
            }
            lastBuffer = nil
            input?.markAsFinished()
            return (firstPTS, lastPTS, frames, failure)
        }
        guard let writer else { throw RecorderError.writer("not started") }
        guard let first = state.first, let last = state.last else {
            writer.cancelWriting()
            throw RecorderError.noFrames
        }
        writer.endSession(atSourceTime: last)
        await writer.finishWriting()
        if writer.status != .completed {
            throw RecorderError.writer(writer.error?.localizedDescription ?? state.failure ?? "status \(writer.status.rawValue)")
        }
        return Summary(url: url, filter: filterUsed, firstFrameTime: CMTimeGetSeconds(first),
                       lastFrameTime: CMTimeGetSeconds(last), frames: state.frames)
    }

    // MARK: SCStreamOutput

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid, let buffer = sampleBuffer.imageBuffer else { return }
        // Only complete frames carry new pixels; idle ones repeat nothing.
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let raw = attachments.first?[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete else { return }
        guard let writer, let input, let adaptor, writer.status == .writing else { return }
        let pts = sampleBuffer.presentationTimeStamp
        if firstPTS == nil {
            writer.startSession(atSourceTime: pts)
            firstPTS = pts
        }
        if let last = lastPTS, CMTimeCompare(pts, last) <= 0 { return }
        guard input.isReadyForMoreMediaData else { return }
        if adaptor.append(buffer, withPresentationTime: pts) {
            lastPTS = pts
            lastBuffer = buffer
            frames += 1
        } else if failure == nil {
            failure = writer.error?.localizedDescription ?? "append failed"
        }
    }

    // MARK: SCStreamDelegate

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        queue.async { if self.failure == nil { self.failure = error.localizedDescription } }
    }
}
