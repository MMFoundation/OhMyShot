import CoreMedia
import CoreVideo
import Foundation
import Synchronization
import VideoToolbox

/// Emits ready-to-mux AVC and AAC FLV tag bodies. The publisher owns the RTMP connection.
public final class LiveStreamEncoder: Sendable {
    private let queue: LiveEncodingQueue
    private let output: StreamOutput

    public init(format: LiveFormat, audio: Bool, emit: @escaping @Sendable (LivePacket) -> Void) throws {
        guard format.isValid else { throw LiveEncodingError.invalidFormat }
        output = try StreamOutput(format: format, audio: audio, emit: emit)
        queue = LiveEncodingQueue(label: "org.ohmyshot.live.stream", target: output, format: format, audio: audio,
                                  preferLatestVideo: format.prefersLatestStreamFrame)
    }

    public var droppedFrames: Int { queue.droppedFrames }
    public var failed: Bool { queue.failed }
    public var oversizedFrame: Bool { queue.failure == .oversizedFrame }

    /// RTMP's 24-bit message length includes the five-byte FLV AVC header.
    /// Reject an unrepresentable access unit before allocating a copy.
    static func avcPacketSize(sampleBytes: Int) throws(LiveEncodingError) -> Int {
        guard sampleBytes > 0 else { throw .videoEncoder }
        guard sampleBytes <= 0xff_ffff - 5 else { throw .oversizedFrame }
        return sampleBytes + 5
    }

    /// Signal the encoder without waiting for its worker or calling into VideoToolbox.
    public func requestKeyframe() { output.requestKeyframe() }

    public func append(video: LiveFrame, at seconds: Double) { queue.append(video: video, at: seconds) }
    public func append(audio: LivePCM, at seconds: Double) { queue.append(audio: audio, at: seconds) }
    public func finish() async throws { try await queue.finish() }
}

/// Owned by the encoder worker. A force option is a request. Only an actual sync
/// sample resets the two-second cadence and cancels retries for a declined request.
struct LiveKeyframeSchedule {
    private(set) var hasKeyframe = false
    private var nextPeriodic: CMTime? = .zero
    private var retryAfter: CMTime = .zero
    private var pending = false

    mutating func shouldForce(at time: CMTime, requested: Bool) -> Bool {
        let due = nextPeriodic.map { time >= $0 } ?? false
        pending = pending || requested || due
        guard pending, due || time >= retryAfter else { return false }
        if due { nextPeriodic = nil }
        retryAfter = time + CMTime(value: 1, timescale: 5)
        return true
    }

    mutating func receivedSync(at time: CMTime) {
        // A normal periodic IDR should never delay a new recovery request.
        if nextPeriodic == nil { retryAfter = .zero }
        pending = false
        hasKeyframe = true
        nextPeriodic = time + CMTime(value: 2, timescale: 1)
    }
}

// VideoToolbox and the audio converter run on this output's serial worker. VideoToolbox
// callbacks return only a copied packet to that worker and never call the publisher directly.
private final class StreamOutput: LiveEncodingTarget, @unchecked Sendable {
    private let video: VTCompressionSession
    private let audio: LiveAAC?
    private let frameInterval: CMTime
    private let emit: @Sendable (LivePacket) -> Void
    private let keyframeRequested = Mutex(false)
    private var keyframes = LiveKeyframeSchedule()
    private var configuration: Data?
    private var closed = false

    init(format: LiveFormat, audio: Bool, emit: @escaping @Sendable (LivePacket) -> Void) throws {
        self.audio = audio ? try LiveAAC(emit: emit) : nil
        video = try Self.session(format)
        self.emit = emit
        frameInterval = format.frameInterval
    }

    private static func session(_ format: LiveFormat, limitBursts: Bool = true) throws -> VTCompressionSession {
        // Use the real-time encoder without the optional conferencing rate controller.
        // In that mode some encoders accept a burst limit but ignore it on scene cuts.
        var session: VTCompressionSession?
        guard VTCompressionSessionCreate(
            allocator: nil, width: Int32(format.width), height: Int32(format.height), codecType: kCMVideoCodecType_H264,
            encoderSpecification: format.encoderSpecification as CFDictionary, imageBufferAttributes: nil,
            compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &session
        ) == noErr, let session else { throw LiveEncodingError.videoEncoder }
        let properties: [CFString: Any] = [
            kVTCompressionPropertyKey_RealTime: true,
            kVTCompressionPropertyKey_AllowFrameReordering: false,
            kVTCompressionPropertyKey_ProfileLevel: kVTProfileLevel_H264_High_AutoLevel,
            kVTCompressionPropertyKey_MaxKeyFrameInterval: 2 * format.framesPerSecond,
            kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration: 2.0,
            kVTCompressionPropertyKey_ExpectedFrameRate: format.framesPerSecond,
            kVTCompressionPropertyKey_AverageBitRate: 1_000 * format.bitrateKbps,
            // The compositor writes sRGB BGRA. Preserve its primaries and transfer
            // function, and specify the Y'CbCr conversion in the H.264 bitstream.
            kVTCompressionPropertyKey_ColorPrimaries: kCVImageBufferColorPrimaries_ITU_R_709_2,
            kVTCompressionPropertyKey_TransferFunction: kCVImageBufferTransferFunction_sRGB,
            kVTCompressionPropertyKey_YCbCrMatrix: kCVImageBufferYCbCrMatrix_ITU_R_709_2,
        ]
        guard VTSessionSetProperties(session, propertyDictionary: properties as CFDictionary) == noErr else {
            VTCompressionSessionInvalidate(session)
            throw LiveEncodingError.videoEncoder
        }
        // Probe this exact encoder mode. Request one second at 110% of target, at
        // most 6,875,000 bytes. The publisher still bounds exceptional IDRs because
        // individual implementations can overshoot or reject this optional property.
        let limit = [format.bitrateKbps * 1_100 / 8, 1] as CFArray
        let limited = limitBursts && VTSessionSetProperty(
            session, key: kVTCompressionPropertyKey_DataRateLimits, value: limit
        ) == noErr
        guard VTCompressionSessionPrepareToEncodeFrames(session) == noErr else {
            VTCompressionSessionInvalidate(session)
            if limited { return try Self.session(format, limitBursts: false) }
            throw LiveEncodingError.videoEncoder
        }
        return session
    }

    deinit { if !closed { VTCompressionSessionInvalidate(video) } }

    // Failures are synchronous on the worker and reported by LiveEncodingQueue.
    var failed: Bool { false }

    func requestKeyframe() { keyframeRequested.withLock { $0 = true } }

    func write(_ frame: LiveFrame, at time: CMTime) throws(LiveEncodingError) -> Bool {
        // Consume before encoding so a request arriving during the callback survives.
        let requested = keyframeRequested.withLock { pending in
            defer { pending = false }
            return pending
        }
        let force = keyframes.shouldForce(at: time, requested: requested)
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
            keyframes.receivedSync(at: time)
            if configuration != header {
                configuration = header
                emit(LivePacket(kind: .video, timestampMS: timestamp, payload: header, isConfiguration: true))
                // A single 4K IDR can exhaust a receiver's entire stream probe.
                // Announce both configured tracks before sending that picture.
                audio?.emitConfiguration(at: timestamp)
            }
        }
        guard keyframes.hasKeyframe else { throw .videoEncoder }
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
        completion(keyframes.hasKeyframe ? nil : .noVideo)
    }
}

private struct AVCUnit: Sendable {
    let configuration: Data?
    let payload: Data

    init(_ sample: CMSampleBuffer) throws(LiveEncodingError) {
        guard let block = sample.dataBuffer else { throw .videoEncoder }
        let count = CMBlockBufferGetDataLength(block)
        let size = try LiveStreamEncoder.avcPacketSize(sampleBytes: count)
        let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]]
        let key = attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool != true
            && attachments?.first?[kCMSampleAttachmentKey_PartialSync] as? Bool != true
        if key {
            guard let description = sample.formatDescription,
                  let atoms = CMFormatDescriptionGetExtension(
                      description, extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms
                  ) as? [String: Any],
                  let avcC = atoms["avcC"] as? Data, avcC.count >= 7, avcC.first == 1 else { throw .videoEncoder }
            configuration = Data([0x17, 0, 0, 0, 0]) + avcC
        } else {
            configuration = nil
        }
        // VideoToolbox returns length-prefixed NAL units matching avcC. With reordering
        // disabled the FLV composition offset (PTS − DTS) is always zero.
        var bytes = Data(count: size)
        bytes[0] = key ? 0x17 : 0x27
        bytes[1] = 1
        let copied = bytes.withUnsafeMutableBytes { destination in
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: count, destination: destination.baseAddress! + 5)
        }
        guard copied == noErr else { throw .videoEncoder }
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
        else if let sample {
            do throws(LiveEncodingError) { result = .success(try AVCUnit(sample)) }
            catch { result = .failure(error) }
        } else { result = .failure(.videoEncoder) }
        value.withLock { $0 = result }
    }

    func unit() throws(LiveEncodingError) -> AVCUnit? {
        guard let result = value.withLock({ $0 }) else { throw .videoEncoder }
        return try result.get()
    }
}
