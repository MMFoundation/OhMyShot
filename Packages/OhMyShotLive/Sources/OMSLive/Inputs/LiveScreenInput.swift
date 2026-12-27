import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import ScreenCaptureKit

@MainActor
final class LiveScreenInput: LiveInputDriver {
    private let filter: SCContentFilter
    private let stream: SCStream
    private let output: LiveScreenSamples
    private var started = false
    private var stopped = false

    init(filter: SCContentFilter, format: LiveFormat?, lease: LiveInputLease) throws {
        self.filter = filter
        let configuration = Self.configuration(source: filter.contentRect.size, scale: CGFloat(filter.pointPixelScale), format: format)
        output = LiveScreenSamples(lease: lease)
        stream = SCStream(filter: filter, configuration: configuration, delegate: output)
        let queue = DispatchQueue(label: "OhMyShot.live.screen", qos: .userInitiated)
        // ScreenCaptureKit also supplies pictures for an audio-only stream. Consume and
        // discard the tiny images on its own queue, without admitting them to any scene.
        try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: queue)
        if format == nil { try stream.addStreamOutput(output, type: .audio, sampleHandlerQueue: queue) }
    }

    static func configuration(source: CGSize, scale: CGFloat, format: LiveFormat?) -> SCStreamConfiguration {
        let settings = SCStreamConfiguration()
        settings.queueDepth = 3
        settings.pixelFormat = kCVPixelFormatType_32BGRA
        settings.captureDynamicRange = .SDR
        settings.colorSpaceName = CGColorSpace.sRGB
        settings.excludesCurrentProcessAudio = true
        settings.captureMicrophone = false
        settings.includeChildWindows = false
        settings.ignoreShadowsSingleWindow = true
        settings.streamName = "OhMyShot Live"
        if let format {
            let size = fittedSize(source, scale: scale, format: format)
            settings.width = Int(size.width)
            settings.height = Int(size.height)
            settings.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(format.framesPerSecond))
            settings.scalesToFit = true
            settings.preservesAspectRatio = true
            settings.capturesAudio = false
            settings.showsCursor = true
        } else {
            settings.width = 2
            settings.height = 2
            settings.minimumFrameInterval = CMTime(value: 1, timescale: 1)
            settings.showsCursor = false
            settings.capturesAudio = true
            settings.sampleRate = LivePCM.rate
            settings.channelCount = 2
        }
        return settings
    }

    static func fittedSize(_ size: CGSize, scale: CGFloat, format: LiveFormat) -> CGSize {
        guard size.width.isFinite, size.height.isFinite, scale.isFinite,
              size.width > 0, size.height > 0, scale > 0 else { return CGSize(width: format.width, height: format.height) }
        let fit = min(scale, CGFloat(format.width) / size.width, CGFloat(format.height) / size.height)
        return CGSize(width: max(2, floor(size.width * fit / 2) * 2), height: max(2, floor(size.height * fit / 2) * 2))
    }

    func start() async throws {
        try await stream.startCapture()
        guard !stopped else {
            try? await stream.stopCapture()
            throw CancellationError()
        }
        started = true
    }

    func update(format: LiveFormat) async throws {
        guard started, !stopped else { throw LiveInputError.unavailable }
        let settings = Self.configuration(source: filter.contentRect.size, scale: CGFloat(filter.pointPixelScale), format: format)
        try await stream.updateConfiguration(settings)
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        if started { stream.stopCapture(completionHandler: nil) }
    }
}

/// Samples are delivered on one serial queue. Delegate failures can arrive concurrently
/// and revoke the lease directly, without accessing the converter.
final class LiveScreenSamples: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let lease: LiveInputLease
    private let audio = LivePCMConverter()
    private static let statusKey = CMSampleBuffer.PerSampleAttachmentsDictionary.Key(rawValue: SCStreamFrameInfo.status.rawValue as CFString)

    init(lease: LiveInputLease) { self.lease = lease }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard lease.active else { return }
        switch (type, lease.key) {
        case (.screen, .video):
            let status = (sample.sampleAttachments.first?[Self.statusKey] as? Int).flatMap(SCFrameStatus.init(rawValue:))
            accept(status: status, pixels: sample.isValid ? sample.imageBuffer : nil)
        case (.audio, .audio(.computer)):
            guard sample.isValid, sample.numSamples > 0 else { return }
            do {
                if let block = try audio.convert(sample) { lease.deliver(block) }
            } catch { lease.fail() }
        default: break
        }
    }

    func accept(status: SCFrameStatus?, pixels: CVPixelBuffer?) {
        switch status {
        case .idle, .started:
            return
        case .complete:
            guard let pixels, CVPixelBufferGetPixelFormatType(pixels) == kCVPixelFormatType_32BGRA else {
                lease.fail()
                return
            }
            lease.publish(LiveFrame(pixels))
        default:
            lease.fail()
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) { lease.fail() }

    func streamDidBecomeInactive(_ stream: SCStream) { lease.fail() }
}
