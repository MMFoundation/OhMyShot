import CoreMedia
import CoreVideo
import Foundation
import Synchronization
import VideoToolbox

/// Emits ready-to-mux AVC and AAC FLV tag bodies. The publisher owns the RTMP connection.
public final class LiveStreamEncoder: Sendable {
    private let queue: LiveEncodingQueue

    public init(format: LiveFormat, audio: Bool, emit: @escaping @Sendable (LivePacket) -> Void) throws {
        guard format.isValid else { throw LiveEncodingError.invalidFormat }
        let target = try StreamOutput(format: format, audio: audio, emit: emit)
        queue = LiveEncodingQueue(label: "org.ohmyshot.live.stream", target: target, format: format, audio: audio)
    }

    public var droppedFrames: Int { queue.droppedFrames }
    public var failed: Bool { queue.failed }

    public func append(video: LiveFrame, at seconds: Double) { queue.append(video: video, at: seconds) }
    public func append(audio: LivePCM, at seconds: Double) { queue.append(audio: audio, at: seconds) }
    public func finish() async throws { try await queue.finish() }
}

// VideoToolbox and the audio converter run on this output's serial worker. VideoToolbox
// callbacks return only a copied packet to that worker and never call the publisher directly.
private final class StreamOutput: LiveEncodingTarget, @unchecked Sendable {
    private let video: VTCompressionSession
    private let audio: LiveAAC?
    private let frameInterval: CMTime
    private let emit: @Sendable (LivePacket) -> Void
    private var lastKey: CMTime?
    private var configuration: Data?
    private var closed = false

    init(format: LiveFormat, audio: Bool, emit: @escaping @Sendable (LivePacket) -> Void) throws {
        self.audio = audio ? try LiveAAC(emit: emit) : nil
        video = try Self.session(format)
        self.emit = emit
        frameInterval = format.frameInterval
    }

    private static func session(_ format: LiveFormat) throws -> VTCompressionSession {
        // Some software encoders support real-time encoding but lack the optional low-latency
        // rate controller. Falling back may remove that option, never the chosen encoder mode.
        let modes = format.encoder == .software ? [false] : [true, false]
        for lowLatency in modes {
            var spec = format.encoderSpecification
            if lowLatency { spec[kVTVideoEncoderSpecification_EnableLowLatencyRateControl as String] = true }
            var session: VTCompressionSession?
            guard VTCompressionSessionCreate(
                allocator: nil, width: Int32(format.width), height: Int32(format.height), codecType: kCMVideoCodecType_H264,
                encoderSpecification: spec as CFDictionary, imageBufferAttributes: nil, compressedDataAllocator: nil,
                outputCallback: nil, refcon: nil, compressionSessionOut: &session
            ) == noErr, let session else { continue }
            let properties: [CFString: Any] = [
                kVTCompressionPropertyKey_RealTime: true,
                kVTCompressionPropertyKey_AllowFrameReordering: false,
                kVTCompressionPropertyKey_ProfileLevel: kVTProfileLevel_H264_High_AutoLevel,
                kVTCompressionPropertyKey_MaxKeyFrameInterval: 2 * format.framesPerSecond,
                kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration: 2.0,
                kVTCompressionPropertyKey_ExpectedFrameRate: format.framesPerSecond,
                kVTCompressionPropertyKey_AverageBitRate: 1_000 * format.bitrateKbps,
            ]
            if VTSessionSetProperties(session, propertyDictionary: properties as CFDictionary) == noErr,
               VTCompressionSessionPrepareToEncodeFrames(session) == noErr { return session }
            VTCompressionSessionInvalidate(session)
        }
        throw LiveEncodingError.videoEncoder
    }

    deinit { if !closed { VTCompressionSessionInvalidate(video) } }

    // Failures are synchronous on the worker and reported by LiveEncodingQueue.
    var failed: Bool { false }

    func write(_ frame: LiveFrame, at time: CMTime) throws(LiveEncodingError) -> Bool {
        // Low-latency rate control can use an infinite GOP. Request an IDR even across
        // skipped program frames, so a reconnect never waits more than two seconds of video.
        let force = lastKey.map { time - $0 >= CMTime(value: 2, timescale: 1) } ?? true
        let options = force ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
        let result = AVCResult()
        let status = VTCompressionSessionEncodeFrame(
            video, imageBuffer: frame.buffer, presentationTimeStamp: time, duration: frameInterval,
            frameProperties: options, infoFlagsOut: nil
        ) { status, flags, sample in
            result.receive(status, flags, sample)
        }
        // Drain just this timestamp on the private worker. This bounds VideoToolbox's retained
        // surfaces even with a slow software encoder and serializes AVC and AAC delivery.
        guard status == noErr, VTCompressionSessionCompleteFrames(video, untilPresentationTimeStamp: time) == noErr else {
            throw .videoEncoder
        }
        guard let unit = try result.unit() else { return false }
        let milliseconds = CMTimeConvertScale(time, timescale: 1_000, method: .roundHalfAwayFromZero).value
        let timestamp = UInt32(truncatingIfNeeded: milliseconds)
        if let header = unit.configuration {
            lastKey = time
            if configuration != header {
                configuration = header
                emit(LivePacket(kind: .video, timestampMS: timestamp, payload: header, isConfiguration: true))
            }
        }
        guard lastKey != nil else { throw .videoEncoder }
        emit(LivePacket(kind: .video, timestampMS: timestamp, payload: unit.payload, isKeyframe: unit.configuration != nil))
        return true
    }

    func write(_ samples: ArraySlice<Float>, at startFrame: Int64) throws(LiveEncodingError) {
        try audio?.write(samples, at: startFrame)
    }

    func close(_ completion: @escaping @Sendable (LiveEncodingError?) -> Void) {
        let status = VTCompressionSessionCompleteFrames(video, untilPresentationTimeStamp: .invalid)
        VTCompressionSessionInvalidate(video)
        closed = true
        guard status == noErr else { return completion(.videoEncoder) }
        do throws(LiveEncodingError) { try audio?.finish() }
        catch { return completion(error) }
        completion(lastKey == nil ? .noVideo : nil)
    }
}

private struct AVCUnit: Sendable {
    let configuration: Data?
    let payload: Data

    init?(_ sample: CMSampleBuffer) {
        let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]]
        let key = attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool != true
        if key {
            guard let description = sample.formatDescription,
                  let atoms = CMFormatDescriptionGetExtension(
                      description, extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms
                  ) as? [String: Any],
                  let avcC = atoms["avcC"] as? Data, avcC.count >= 7, avcC.first == 1 else { return nil }
            configuration = Data([0x17, 0, 0, 0, 0]) + avcC
        } else {
            configuration = nil
        }
        guard let block = sample.dataBuffer else { return nil }
        let count = CMBlockBufferGetDataLength(block)
        guard count > 0, count <= 0xFF_FFFF - 5 else { return nil }
        // VideoToolbox returns length-prefixed NAL units matching avcC. With reordering
        // disabled the FLV composition offset (PTS − DTS) is always zero.
        var bytes = Data(count: count + 5)
        bytes[0] = key ? 0x17 : 0x27
        bytes[1] = 1
        let copied = bytes.withUnsafeMutableBytes { destination in
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: count, destination: destination.baseAddress! + 5)
        }
        guard copied == noErr else { return nil }
        payload = bytes
    }
}

/// The callback can be synchronous or run on a VideoToolbox thread. An absent callback
/// must not be mistaken for an intentionally dropped frame.
private final class AVCResult: Sendable {
    private let value = Mutex<Result<AVCUnit?, LiveEncodingError>?>(nil)

    func receive(_ status: OSStatus, _ flags: VTEncodeInfoFlags, _ sample: CMSampleBuffer?) {
        let result: Result<AVCUnit?, LiveEncodingError>
        if status != noErr { result = .failure(.videoEncoder) }
        else if flags.contains(.frameDropped) { result = .success(nil) }
        else if let sample, let unit = AVCUnit(sample) { result = .success(unit) }
        else { result = .failure(.videoEncoder) }
        value.withLock { $0 = result }
    }

    func unit() throws(LiveEncodingError) -> AVCUnit? {
        guard let result = value.withLock({ $0 }) else { throw .videoEncoder }
        return try result.get()
    }
}
