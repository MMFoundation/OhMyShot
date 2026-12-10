import AVFoundation
import CoreMedia
import Foundation
import OMSCore
import OSLog
import ScreenCaptureKit

/// Continuous hardware-encoded rolling Instant Replay buffer for one display (macOS 15+).
///
/// Runs a low-overhead ScreenCaptureKit stream feeding `ReplayRingBuffer` directly on the stream's serial
/// utility queue. Video frames are hardware-encoded (HEVC or H.264) into a rolling in-memory GOP ring
/// (15 seconds up to 5 minutes) with zero SSD writes while buffering and instant passthrough clip export.
@MainActor
public final class ReplayBuffer {
    /// What to buffer and how.
    public struct Request {
        public var filter: SCContentFilter
        /// The frames' size in pixels (even dimensions).
        public var width: Int
        public var height: Int
        public var framesPerSecond: Int
        /// Rolling buffer duration in seconds (e.g. 15, 30, 60, 120, 180, 300).
        public var duration: TimeInterval
        /// Whether to prefer HEVC hardware encoding (smaller RAM ring and >4096 px support).
        public var prefersHEVC: Bool
        public var showsCursor: Bool
        /// Whether system audio is captured into the rolling buffer.
        public var capturesSystemAudio: Bool
        /// The microphone buffered alongside system audio, or nil when excluded.
        public var microphone: RecordingAudio.Microphone?
        /// Initial live mute state for the microphone.
        public var isMicrophoneMuted: Bool
        /// Leaves this app's own sounds out. A stream of one of this app's windows hears only this app, so
        /// scripted debug checks may set this to false.
        public var excludesOwnSound: Bool

        public init(
            filter: SCContentFilter,
            width: Int,
            height: Int,
            framesPerSecond: Int,
            duration: TimeInterval = 30,
            prefersHEVC: Bool = true,
            showsCursor: Bool,
            capturesSystemAudio: Bool = true,
            microphone: RecordingAudio.Microphone?,
            isMicrophoneMuted: Bool = false,
            excludesOwnSound: Bool = true
        ) {
            self.filter = filter
            self.width = width
            self.height = height
            self.framesPerSecond = framesPerSecond
            self.duration = duration
            self.prefersHEVC = prefersHEVC
            self.showsCursor = showsCursor
            self.capturesSystemAudio = capturesSystemAudio
            self.microphone = microphone
            self.isMicrophoneMuted = isMicrophoneMuted
            self.excludesOwnSound = excludesOwnSound
        }
    }

    public enum ReplayError: Error, Equatable {
        case notRunning
        /// No video frames have arrived yet since buffering began.
        case nothingChanged
    }

    /// Why a buffer stopped on its own.
    public enum Ending: Sendable {
        /// The stream ended: its display went away, or Screen Recording was turned off.
        case streamStopped
        /// The buffer failed while the stream went on; the stream is stopped too.
        case bufferFailed
    }

    /// Legacy 15-second baseline constant.
    nonisolated public static let length: TimeInterval = 15
    /// The longest side H.264 hardware encoding accepts.
    nonisolated public static let largestSide = RecordingFormat.largestH264Side
    /// The longest side HEVC hardware encoding accepts (8K UHD).
    nonisolated public static let largestHEVCSide = 8192

    public let request: Request
    public private(set) var isRunning = false
    private var isStarting = false
    private var stopRequestedWhileStarting = false
    /// The buffer stopped on its own, and why: the stream ended (the display went away, Screen Recording was
    /// turned off) or the buffer failed. Either way it is gone.
    public var onStopped: ((Ending) -> Void)?

    private var stream: SCStream?
    private var ring: ReplayRingBuffer?
    private let output = ReplayOutput()
    private let queue = DispatchSerialQueue(label: "OhMyShot.replay", qos: .utility)
    private var leases: [ActiveResources.Lease] = []
    private var activity: (any NSObjectProtocol)?
    /// Kept from App Nap so frames keep arriving; never blocks idle sleep or display sleep because Instant Replay
    /// runs continuously in the background, unlike an active screen recording.
    static let activityOptions: ProcessInfo.ActivityOptions = [.userInitiatedAllowingIdleSystemSleep]

    public init(_ request: Request) {
        self.request = request
    }

    /// The audio tracks configured for this buffer, in track order.
    public var audioTracks: [RecordingWriter.Track] {
        (request.capturesSystemAudio ? [.systemAudio] : []) + (request.microphone == nil ? [] : [.microphone])
    }

    /// The video encoding format chosen for this buffer.
    public var encodingFormat: RecordingFormat {
        RecordingFormat.choose(
            width: request.width,
            height: request.height,
            framesPerSecond: request.framesPerSecond,
            prefersHEVC: request.prefersHEVC
        )
    }

    /// Current rolling buffer duration in seconds; updates the live ring immediately without restarting the stream.
    public var maxDuration: TimeInterval {
        get { ring?.maxDuration ?? request.duration }
        set { ring?.maxDuration = newValue }
    }

    /// Live microphone mute state; toggles immediately without restarting the stream.
    public var isMicrophoneMuted: Bool {
        get { ring?.isMicrophoneMuted ?? request.isMicrophoneMuted }
        set { ring?.isMicrophoneMuted = newValue }
    }

    /// Live fill and memory stats for HUD, overlay, and menu bar display.
    public var stats: ReplayRingBuffer.Stats {
        ring?.stats() ?? ReplayRingBuffer.Stats(
            bufferedSeconds: 0,
            maxDuration: request.duration,
            estimatedBytes: 0,
            videoSampleCount: 0,
            hasVideo: false
        )
    }

    /// Loudest microphone meter reading (`0...1`) since last call; nil when the microphone is not buffered.
    public func takeMicrophoneLevel() -> Double? {
        guard request.microphone != nil else { return nil }
        return ring?.takeMicrophoneLevel() ?? 0
    }

    /// The size a display of `width` × `height` pixels is buffered at within H.264's 4096-pixel hardware limit; both even.
    nonisolated public static func size(fitting width: Int, _ height: Int) -> (width: Int, height: Int) {
        size(fitting: width, height, maxSide: largestSide)
    }

    /// The size a display of `width` × `height` pixels is buffered at for `resolution` and codec preference; both even.
    nonisolated public static func size(
        fitting width: Int,
        _ height: Int,
        resolution: RecordingResolution,
        prefersHEVC: Bool
    ) -> (width: Int, height: Int) {
        let resolved = resolution.resolvedSize(sourceWidth: width, sourceHeight: height)
        let cap = prefersHEVC ? largestHEVCSide : largestSide
        return size(fitting: resolved.width, resolved.height, maxSide: cap)
    }

    nonisolated private static func size(fitting width: Int, _ height: Int, maxSide: Int) -> (width: Int, height: Int) {
        let scale = min(1, Double(maxSide) / Double(max(width, height, 1)))
        func fitted(_ side: Int) -> Int { max(2, min(maxSide, Int((Double(side) * scale).rounded())) & ~1) }
        return (fitted(width), fitted(height))
    }

    static func configuration(for request: Request) -> SCStreamConfiguration {
        let configuration = SCStreamConfiguration()
        configuration.width = request.width
        configuration.height = request.height
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(max(1, request.framesPerSecond)))
        configuration.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        configuration.colorSpaceName = CGColorSpace.sRGB
        configuration.captureDynamicRange = .SDR
        configuration.queueDepth = 3
        configuration.showsCursor = request.showsCursor
        configuration.scalesToFit = true
        configuration.preservesAspectRatio = true
        configuration.capturesAudio = request.capturesSystemAudio
        configuration.excludesCurrentProcessAudio = request.excludesOwnSound
        configuration.sampleRate = RecordingAudio.sampleRate
        configuration.channelCount = 2
        configuration.captureMicrophone = request.microphone != nil
        configuration.microphoneCaptureDeviceID = request.microphone?.deviceID
        configuration.streamName = "OhMyShot Instant Replay"
        return configuration
    }

    /// Starts buffering. Throws when the hardware encoder or stream cannot start; nothing is left running then.
    public func start() async throws {
        guard !isRunning, !isStarting else { return }
        isStarting = true
        stopRequestedWhileStarting = false

        let format = encodingFormat
        let ringBuffer: ReplayRingBuffer
        do {
            ringBuffer = try ReplayRingBuffer(format: format, maxDuration: request.duration)
            ringBuffer.isMicrophoneMuted = request.isMicrophoneMuted
        } catch {
            isStarting = false
            stopRequestedWhileStarting = false
            throw error
        }

        let stream = SCStream(filter: request.filter, configuration: Self.configuration(for: request), delegate: output)
        output.attach(ring: ringBuffer)
        output.onStop = { [weak self] error in
            Task { @MainActor in await self?.stopped(.streamStopped, error) }
        }

        do {
            try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: queue)
            if request.capturesSystemAudio {
                try stream.addStreamOutput(output, type: .audio, sampleHandlerQueue: queue)
            }
            if request.microphone != nil {
                try stream.addStreamOutput(output, type: .microphone, sampleHandlerQueue: queue)
            }
            try await stream.startCapture()
        } catch {
            isStarting = false
            stopRequestedWhileStarting = false
            output.detach()
            ringBuffer.close()
            try? await stream.stopCapture()
            throw error
        }

        isStarting = false
        if stopRequestedWhileStarting {
            stopRequestedWhileStarting = false
            output.detach()
            ringBuffer.close()
            try? await stream.stopCapture()
            Log.recording.notice("Instant Replay cancelled during startup")
            return
        }

        self.ring = ringBuffer
        self.stream = stream
        isRunning = true
        leases = [ActiveResources.shared.acquire(.captureStream)]
        activity = ProcessInfo.processInfo.beginActivity(options: Self.activityOptions, reason: "Keeping Instant Replay buffer")
        Log.recording.notice("Instant Replay buffering \(format.width, privacy: .public)x\(format.height, privacy: .public) \(format.codec.rawValue, privacy: .public) at \(format.framesPerSecond, privacy: .public) fps for \(Int(self.request.duration), privacy: .public)s (mic: \(self.request.microphone != nil, privacy: .public))")
    }

    /// Exports the most recent `duration` seconds (defaults to the buffer's configured window) to `url` (a `.mov`)
    /// without interrupting ongoing buffering.
    @discardableResult
    public func save(
        to url: URL,
        duration: TimeInterval? = nil,
        sound: ReplaySound = .all
    ) async throws -> ReplayRingBuffer.ExportOutcome {
        guard isRunning, let ring else { throw ReplayError.notRunning }
        do {
            return try await ring.export(
                to: url,
                duration: duration,
                includeSystemAudio: request.capturesSystemAudio && sound.keepsSystem,
                includeMicrophone: request.microphone != nil && sound.keepsMicrophone
            )
        } catch ReplayRingBuffer.ExportError.noFrames {
            throw ReplayError.nothingChanged
        }
    }

    /// Stops buffering and releases all encoder and ring-buffer memory immediately.
    public func stop() async {
        if isStarting {
            stopRequestedWhileStarting = true
            return
        }
        guard isRunning else { return }
        isRunning = false
        output.detach()
        if let stream { try? await stream.stopCapture() }
        stream = nil
        ring?.close()
        ring = nil
        release()
        Log.recording.notice("Instant Replay stopped")
    }

    private func stopped(_ ending: Ending, _ error: any Error) async {
        guard isRunning else { return }
        Log.recording.error("Instant Replay stopped on its own (\(String(describing: ending), privacy: .public)): \(String(describing: error), privacy: .public)")
        isRunning = false
        output.detach()
        if ending == .bufferFailed, let stream {
            try? await stream.stopCapture()
        }
        stream = nil
        ring?.close()
        ring = nil
        release()
        onStopped?(ending)
    }

    private func release() {
        leases.removeAll()
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
    }
}

/// Receives screen, system audio, and microphone sample buffers directly on the stream's serial utility queue
/// and feeds `ReplayRingBuffer` with zero main-actor hops.
nonisolated private final class ReplayOutput: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    var onStop: (@Sendable (any Error) -> Void)?
    private let lock = NSLock()
    private var ring: ReplayRingBuffer?

    func attach(ring: ReplayRingBuffer) {
        lock.withLock { self.ring = ring }
    }

    func detach() {
        lock.withLock { self.ring = nil }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard sampleBuffer.isValid else { return }
        let target = lock.withLock { ring }
        guard let target else { return }
        switch type {
        case .screen:
            guard Self.isComplete(sampleBuffer), let pixelBuffer = sampleBuffer.imageBuffer else { return }
            target.appendVideoFrame(pixelBuffer, presentationTime: sampleBuffer.presentationTimeStamp)
        case .audio:
            target.appendAudio(sampleBuffer, to: .systemAudio)
        case .microphone:
            target.appendAudio(sampleBuffer, to: .microphone)
        @unknown default:
            break
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        onStop?(error)
    }

    private static func isComplete(_ sample: CMSampleBuffer) -> Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = attachments.first?[.status] as? Int,
              let status = SCFrameStatus(rawValue: raw)
        else { return false }
        return status == .complete && sample.imageBuffer != nil
    }
}
