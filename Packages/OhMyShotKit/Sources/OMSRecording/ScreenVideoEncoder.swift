import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

/// Encode SDR screen buffers directly, leaving AVAssetWriter in charge of
/// the movie, audio, timestamps and recoverable two-second fragments.
final class ScreenVideoEncoder {
    /// The stream limits the number of IOSurface-backed source frames.
    static let queueDepth = 5

    /// The measured fast path is for high-rate SDR window and display
    /// captures up to 1080p. Leave BGRA click rendering, larger formats,
    /// camera tracks and slower frame rates on their existing writer path.
    static func supports(_ format: RecordingFormat, showsClicks: Bool) -> Bool {
        !showsClicks && format.framesPerSecond == 60 &&
            max(format.width, format.height) <= 1920 && min(format.width, format.height) <= 1080
    }

    private let session: VTCompressionSession
    private let output: EncodedVideoOutput
    private var started = false
    private var invalidated = false

    static func makeCompressionSession(_ format: RecordingFormat) -> (OSStatus, VTCompressionSession?) {
        let codec: CMVideoCodecType = switch format.codec {
        case .h264: kCMVideoCodecType_H264
        case .hevc: kCMVideoCodecType_HEVC
        }
        let spec = [kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true] as CFDictionary
        var created: VTCompressionSession?
        let status = VTCompressionSessionCreate(
            allocator: nil, width: Int32(format.width), height: Int32(format.height), codecType: codec,
            encoderSpecification: spec, imageBufferAttributes: nil, compressedDataAllocator: nil,
            outputCallback: nil, refcon: nil, compressionSessionOut: &created
        )
        return (status, created)
    }

    init?(format: RecordingFormat, input: AVAssetWriterInput) {
        let (status, created) = Self.makeCompressionSession(format)
        guard status == noErr, let created else { return nil }
        let profile = format.codec == .h264 ? kVTProfileLevel_H264_High_AutoLevel : kVTProfileLevel_HEVC_Main_AutoLevel
        let properties: [CFString: Any] = [
            kVTCompressionPropertyKey_RealTime: true,
            kVTCompressionPropertyKey_AllowFrameReordering: false,
            kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration: 2.0,
            kVTCompressionPropertyKey_ExpectedFrameRate: format.framesPerSecond,
            kVTCompressionPropertyKey_Quality: format.quality,
            kVTCompressionPropertyKey_ProfileLevel: profile,
        ]
        guard VTSessionSetProperties(created, propertyDictionary: properties as CFDictionary) == noErr else {
            VTCompressionSessionInvalidate(created)
            return nil
        }
        session = created
        output = EncodedVideoOutput(input: input)
    }

    deinit { invalidate() }

    func invalidate() {
        guard !invalidated else { return }
        invalidated = true
        output.close()
        VTCompressionSessionInvalidate(session)
    }

    var error: String? { output.error }
    var isReady: Bool { output.ready }

    func append(_ sample: CMSampleBuffer, at time: CMTime, duration: CMTime? = nil) -> Bool {
        guard !invalidated, let image = sample.imageBuffer else { return false }
        if !started {
            // ScreenCaptureKit attaches its own color description to the pixels.
            for (attachment, property) in [
                (kCVImageBufferColorPrimariesKey, kVTCompressionPropertyKey_ColorPrimaries),
                (kCVImageBufferTransferFunctionKey, kVTCompressionPropertyKey_TransferFunction),
                (kCVImageBufferYCbCrMatrixKey, kVTCompressionPropertyKey_YCbCrMatrix),
            ] {
                if let value = CVBufferCopyAttachment(image, attachment, nil),
                   VTSessionSetProperty(session, key: property, value: value) != noErr { return false }
            }
            guard VTCompressionSessionPrepareToEncodeFrames(session) == noErr else { return false }
            started = true
        }
        output.willEncode()
        let result = VTCompressionSessionEncodeFrame(
            session, imageBuffer: image, presentationTimeStamp: time, duration: duration ?? sample.duration,
            frameProperties: nil, infoFlagsOut: nil
        ) { [output] status, flags, packet in
            output.receive(status, flags, packet)
        }
        if result != noErr { output.receive(result, [], nil) }
        return result == noErr && output.error == nil
    }

    func finish() async throws {
        defer { invalidate() }
        guard VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid) == noErr else {
            throw RecordingWriter.WriterError.writerFailed("Could not drain the screen encoder")
        }
        let limit = ContinuousClock.now + .seconds(2)
        while try !output.drained() {
            guard ContinuousClock.now < limit else {
                throw RecordingWriter.WriterError.writerFailed("Video output did not drain")
            }
            try await Task.sleep(for: .milliseconds(2))
        }
    }
}

/// VideoToolbox can invoke the callback before encodeFrame returns or on a
/// different thread. No callback waits on the writer actor. Finalization can
/// therefore drain the encoder without blocking its own delivery queue.
final class EncodedVideoOutput: @unchecked Sendable {
    private let lock = NSLock()
    private let input: AVAssetWriterInput
    private var failure: String?
    private var inFlight = 0
    private var closed = false
    private var pending: [CMSampleBuffer] = []

    init(input: AVAssetWriterInput) { self.input = input }

    var error: String? { lock.withLock { failure } }

    var ready: Bool {
        lock.withLock {
            drain()
            // A callback may still be delivering a compressed packet when a
            // source slot is reused. Bound submissions without raising the
            // stream's surface allocation or increasing its queue depth.
            return !closed && failure == nil && pending.isEmpty &&
                inFlight < 2 * ScreenVideoEncoder.queueDepth && input.isReadyForMoreMediaData
        }
    }

    func willEncode() {
        lock.withLock { inFlight += 1 }
    }

    func receive(_ status: OSStatus, _ flags: VTEncodeInfoFlags, _ packet: CMSampleBuffer?) {
        lock.withLock {
            guard !closed, failure == nil else { return }
            inFlight -= 1
            guard status == noErr, !flags.contains(.frameDropped), let packet else {
                failure = "Screen encoding failed (status \(status))"
                return
            }
            if pending.isEmpty && input.isReadyForMoreMediaData {
                if !input.append(packet) { failure = "Appending encoded video failed" }
            } else {
                // The writer became busy after submission. Keep the compressed
                // packet until the next frame or the final flush, in decode order.
                pending.append(packet)
            }
        }
    }

    func drained() throws -> Bool {
        try lock.withLock {
            drain()
            if let failure { throw RecordingWriter.WriterError.writerFailed(failure) }
            return inFlight == 0 && pending.isEmpty
        }
    }

    func close() {
        lock.withLock {
            closed = true
            pending.removeAll()
        }
    }

    private func drain() {
        while failure == nil, !pending.isEmpty, input.isReadyForMoreMediaData {
            if !input.append(pending.removeFirst()) { failure = "Appending queued video failed" }
        }
    }
}
