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
        /// Configure the source before handing it to the buffer; it is read-only while starting or capturing.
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
    private var isStopping = false
    private var stopRequestedWhileStarting = false
    /// The buffer stopped on its own, and why: the stream ended (the display went away, Screen Recording was
    /// turned off) or the buffer failed. Either way it is gone.
    public var onStopped: ((Ending) -> Void)?

    private var stream: SCStream?
    private var ring: ReplayRingBuffer?
    private let exports = ReplayExports()
    private var output: ReplayOutput?
    private let worker = ReplayCaptureWorker()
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

    public var hasStalledAudio: Bool {
        let stats = stats
        return request.capturesSystemAudio && stats.systemAudioStalled || request.microphone != nil && stats.microphoneStalled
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

    static func configuration(for request: Request) -> sending SCStreamConfiguration {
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

    /// Starts buffering if the display is still wanted after preparation. A failed or withdrawn start leaves no stream running.
    public func start(whileWanted wanted: @MainActor () -> Bool = { true }) async throws {
        try await start(whileWanted: wanted) { stream, _ in try await stream.startCapture() }
    }

    func start(
        whileWanted wanted: @MainActor () -> Bool, beginCapture: @MainActor (SCStream, any SCStreamDelegate) async throws -> Void
    ) async throws {
        guard !isRunning, !isStarting, !isStopping, wanted() else { return }
        isStarting = true
        stopRequestedWhileStarting = false
        defer {
            isStarting = false
            stopRequestedWhileStarting = false
        }

        let format = encodingFormat
        // ScreenCaptureKit can report a stop before startCapture returns. Keep
        // that error on the individual attempt, including across retries.
        let output = ReplayOutput()
        nonisolated(unsafe) let filter = request.filter
        let (ringBuffer, stream) = try await worker.prepare(
            format: format, duration: request.duration, filter: filter,
            configuration: Self.configuration(for: request), output: output
        )
        if stopRequestedWhileStarting || Task.isCancelled || !wanted() {
            await worker.close(ringBuffer)
            try Task.checkCancellation()
            return
        }

        ringBuffer.isMicrophoneMuted = request.isMicrophoneMuted
        ringBuffer.observeEncoderFailure { [weak self, weak ringBuffer] status in
            guard let self, let ringBuffer, self.ring === ringBuffer else { return }
            await self.stopped(.bufferFailed, ReplayRingBuffer.ExportError.encoderUnavailable(status))
        }
        output.attach(ring: ringBuffer)
        output.onStop = { [weak self, weak output] error in
            Task { @MainActor in
                guard let self, let output, self.output === output else { return }
                await self.stopped(.streamStopped, error)
            }
        }

        do {
            try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: worker.queue)
            if request.capturesSystemAudio {
                try stream.addStreamOutput(output, type: .audio, sampleHandlerQueue: worker.queue)
            }
            if request.microphone != nil {
                try stream.addStreamOutput(output, type: .microphone, sampleHandlerQueue: worker.queue)
            }
            try await beginCapture(stream, output)
            try Task.checkCancellation()
            if let failure = output.streamFailure { throw failure }
            if let status = ringBuffer.encoderFailure {
                throw ReplayRingBuffer.ExportError.encoderUnavailable(status)
            }
        } catch {
            output.detach()
            try? await stream.stopCapture()
            await worker.close(ringBuffer)
            throw error
        }

        if stopRequestedWhileStarting || !wanted() {
            output.detach()
            try? await stream.stopCapture()
            await worker.close(ringBuffer)
            Log.recording.notice("Instant Replay cancelled during startup")
            return
        }

        self.ring = ringBuffer
        self.output = output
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
        let export = beginSaving(to: url, duration: duration, sound: sound)
        return try await withTaskCancellationHandler { try await export.value } onCancel: { export.cancel() }
    }

    /// Reserve the ring and its host-clock cutoff synchronously, even if a display
    /// disappears or new content arrives before the export task can run.
    public func beginSaving(
        to url: URL, duration: TimeInterval?, sound: ReplaySound,
        endingAt cutoff: CMTime = CMClockGetTime(CMClockGetHostTimeClock())
    ) -> Task<ReplayRingBuffer.ExportOutcome, any Error> {
        guard isRunning, let ring, ring.encoderFailure == nil else { return Task { throw ReplayError.notRunning } }
        let system = request.capturesSystemAudio && sound.keepsSystem
        let mic = request.microphone != nil && sound.keepsMicrophone
        return exports.begin {
            do {
                return try await ring.export(to: url, duration: duration, now: cutoff, includeSystemAudio: system, includeMicrophone: mic)
            } catch ReplayRingBuffer.ExportError.noFrames {
                throw ReplayError.nothingChanged
            }
        }
    }

    /// Stops capture first, retaining only the ring while a save is still reading it.
    public func stop() async {
        if isStarting {
            stopRequestedWhileStarting = true
            return
        }
        guard isRunning else { return }
        await tearDown(stopStream: true)
        Log.recording.notice("Instant Replay stopped")
    }

    private func stopped(_ ending: Ending, _ error: any Error) async {
        guard isRunning else { return }
        Log.recording.error("Instant Replay stopped on its own (\(String(describing: ending), privacy: .public)): \(String(describing: error), privacy: .public)")
        await tearDown(stopStream: ending == .bufferFailed)
        onStopped?(ending)
    }

    private func tearDown(stopStream: Bool) async {
        isRunning = false
        isStopping = true
        defer { isStopping = false }
        output?.detach()
        output = nil
        if stopStream, let stream { try? await stream.stopCapture() }
        stream = nil
        release()
        await exports.finish()
        if let ring { await worker.close(ring) }
        ring = nil
    }

    private func release() {
        leases.removeAll()
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
    }
}

/// Unplugging a screen must stop both audio and video immediately, even during a long clip export.
@MainActor
final class ReplayExports {
    private var pending: [UUID: Task<ReplayRingBuffer.ExportOutcome, any Error>] = [:]

    func begin(
        _ export: @escaping @MainActor () async throws -> ReplayRingBuffer.ExportOutcome
    ) -> Task<ReplayRingBuffer.ExportOutcome, any Error> {
        let id = UUID()
        let task = Task {
            defer { pending[id] = nil }
            return try await export()
        }
        pending[id] = task
        return task
    }

    func finish() async {
        for export in pending.values { _ = await export.result }
    }
}

private actor ReplayCaptureWorker {
    nonisolated let queue = DispatchSerialQueue(label: "OhMyShot.replay", qos: .utility)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    func prepare(
        format: RecordingFormat, duration: TimeInterval, filter: sending SCContentFilter,
        configuration: sending SCStreamConfiguration, output: ReplayOutput
    ) throws -> sending (ReplayRingBuffer, SCStream) {
        try Task.checkCancellation()
        let ring = try ReplayRingBuffer(format: format, maxDuration: duration)
        return (ring, SCStream(filter: filter, configuration: configuration, delegate: output))
    }

    func close(_ ring: ReplayRingBuffer) {
        ring.close()
    }
}

/// Receives screen, system audio, and microphone sample buffers directly on the stream's serial utility queue
/// and feeds `ReplayRingBuffer` with zero main-actor hops.
nonisolated private final class ReplayOutput: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    var onStop: (@Sendable (any Error) -> Void)?
    private let lock = NSLock()
    private var ring: ReplayRingBuffer?
    private var failure: (any Error)?
    var streamFailure: (any Error)? { lock.withLock { failure } }

    func attach(ring: ReplayRingBuffer) {
        lock.withLock { self.ring = ring }
    }

    func detach() {
        lock.withLock { self.ring = nil }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard sampleBuffer.isValid else { return }
        switch type {
        case .screen:
            guard let pixelBuffer = sampleBuffer.completedScreenImage else { return }
            lock.withLock { ring }?.appendVideoFrame(pixelBuffer, presentationTime: sampleBuffer.presentationTimeStamp)
        case .audio:
            lock.withLock { ring }?.appendAudio(sampleBuffer, to: .systemAudio)
        case .microphone:
            lock.withLock { ring }?.appendAudio(sampleBuffer, to: .microphone)
        @unknown default:
            break
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        lock.withLock { failure = error }
        onStop?(error)
    }
}
