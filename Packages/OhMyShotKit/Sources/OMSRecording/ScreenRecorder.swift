import AVFoundation
import CoreGraphics
import CoreMedia
import Foundation
import OMSCore
import OSLog
import ScreenCaptureKit

/// Records the screen into a movie: a ScreenCaptureKit stream feeding a `RecordingWriter`.
///
/// What is recorded comes ready-made as a content filter (the app's composition root knows the displays,
/// the windows to leave out, and the ones to keep in); this only runs the stream. Frames arrive only when
/// something on screen changed, in 4:2:0 or, for native click circles, BGRA, on one serial queue
/// that the writer runs on as well. Sound alone is recorded by the same stream, its pictures thrown away.
@MainActor
public final class ScreenRecorder {
    /// What to record and how.
    public struct Request {
        public var filter: SCContentFilter
        /// The part of the filter's content to record, in points from its top-left corner; nil for all of it.
        public var sourceRect: CGRect?
        public var format: RecordingFormat
        public var audio: RecordingAudio
        public var showsCursor: Bool
        public var showsClicks: Bool
        public var usesDisplayBoundWindowFilter: Bool
        /// Where the movie is written while recording: a `.mov`, readable up to its last fragment if the app
        /// stops before finishing it.
        public var movieURL: URL

        public init(
            filter: SCContentFilter, sourceRect: CGRect?, format: RecordingFormat, audio: RecordingAudio,
            showsCursor: Bool, showsClicks: Bool, movieURL: URL, usesDisplayBoundWindowFilter: Bool = false
        ) {
            self.filter = filter
            self.sourceRect = sourceRect
            self.format = format
            self.audio = audio
            self.showsCursor = showsCursor
            self.showsClicks = showsClicks
            self.usesDisplayBoundWindowFilter = usesDisplayBoundWindowFilter
            self.movieURL = movieURL
        }
    }

    public enum State: Equatable, Sendable {
        case idle
        case recording
        case paused
        case finishing
        case finished
    }

    private enum Target {
        case request(Request)
        /// Sound alone, from a stream of `filter`, which takes pictures whatever it is asked for.
        case sound(filter: SCContentFilter, audio: RecordingAudio)

        var format: RecordingFormat? {
            switch self {
            case .request(let request): request.format
            case .sound: nil
            }
        }

        var audio: RecordingAudio {
            switch self {
            case .request(let request): request.audio
            case .sound(_, let audio): audio
            }
        }
    }

    public private(set) var state: State = .idle
    public var request: Request {
        guard case .request(let request) = target else {
            preconditionFailure("ScreenRecorder was created without a ScreenCaptureKit Request")
        }
        return request
    }
    /// The stream stopped on its own (a display went away, Screen Recording was turned off, or the system's
    /// own control stopped it): the recording so far should be finished and kept.
    public var onStreamStopped: ((any Error) -> Void)?
    /// The movie writer failed while recording (disk full, encoder error, etc.): the session should stop
    /// immediately and salvage what was written up to the last committed fragment.
    public var onWriterFailed: ((RecordingWriter.Failure) -> Void)?
    /// Fired once when the first video frame lands in the movie, with its host-clock timestamp.
    public var onFirstFrame: ((CMTime) -> Void)?

    private var target: Target
    let writer: RecordingWriter
    let queue = DispatchSerialQueue(label: "OhMyShot.recording", qos: .userInitiated)
    private let output: StreamOutput
    private var windowAcknowledgement: (generation: Int, time: CMTime)?
    private var motionBridge: Task<Void, Never>?
    private var stream: SCStream?
    private var windowTracker: WindowRecordingTracker?
    private var leases: [ActiveResources.Lease] = []
    private var activity: (any NSObjectProtocol)?
    /// What a recording keeps from happening until it ends: App Nap, idle sleep, and the display going dark when
    /// nothing is touched, which would leave a long walkthrough or a build recorded against a black screen.
    static let activityOptions: ProcessInfo.ActivityOptions = [.userInitiated, .idleDisplaySleepDisabled]
    private var startedAt: ContinuousClock.Instant?
    private var pausedFor: Duration = .zero
    private var pausedSince: ContinuousClock.Instant?
    private var starting = false
    private var requestedStop: CMTime?
    private(set) var pendingWriterFailure: RecordingWriter.Failure?
    private(set) var pendingStreamInterruption: (any Error)?

    public init(_ request: Request) throws {
        self.target = .request(request)
        writer = try RecordingWriter(
            url: request.movieURL, format: request.format, audio: request.audio, queue: queue,
            encodeScreenDirectly: ScreenVideoEncoder.supports(request.format, showsClicks: request.showsClicks)
        )
        output = StreamOutput(writer: writer, blocksWindowFrames: request.usesDisplayBoundWindowFilter)
    }

    /// Records sound alone, what the Mac plays, a microphone, or both, into a movie without a picture at `movieURL`.
    /// A stream needs something on screen to take: `filter`, whose pictures are taken as small and as seldom as a stream
    /// takes them, and thrown away.
    public init(soundOf audio: RecordingAudio, filter: SCContentFilter, movieURL: URL) throws {
        self.target = .sound(filter: filter, audio: audio)
        writer = try RecordingWriter(url: movieURL, format: nil, audio: audio, queue: queue)
        output = StreamOutput(writer: writer, takesFrames: false)
    }

    isolated deinit { stopWindowTracking() }

    /// Observe one of the tracks already selected by the recording. No extra device or capture stream.
    public func captionAudio(for track: RecordingWriter.Track) async -> AsyncStream<CaptionAudio> {
        await writer.captionAudio(for: track)
    }

    /// Drop the tap immediately if speech becomes unavailable while recording continues.
    public func stopCaptionAudio() async {
        await writer.finishCaptions()
    }

    /// Returns and clears any writer failure that arrived while `start()` was awaiting capture startup.
    public func takePendingWriterFailure() -> RecordingWriter.Failure? {
        defer { pendingWriterFailure = nil }
        return pendingWriterFailure
    }

    public func takePendingStreamInterruption() -> (any Error)? {
        defer { pendingStreamInterruption = nil }
        return pendingStreamInterruption
    }

    /// The stream's settings for a request.
    static func configuration(for request: Request) -> SCStreamConfiguration {
        let configuration = SCStreamConfiguration()
        configuration.width = request.format.width
        configuration.height = request.format.height
        if let rect = request.sourceRect { configuration.sourceRect = rect }
        configuration.minimumFrameInterval = request.format.frameInterval
        configuration.pixelFormat = request.showsClicks ? kCVPixelFormatType_32BGRA : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        configuration.colorSpaceName = CGColorSpace.sRGB
        configuration.captureDynamicRange = .SDR
        // Room for a few frames while the encoder catches up; more only holds more of the screen in memory.
        configuration.queueDepth = ScreenVideoEncoder.queueDepth
        configuration.showsCursor = request.showsCursor
        configuration.showMouseClicks = request.showsClicks
        // A window that is resized keeps its place in the frame, scaled to fit.
        configuration.scalesToFit = true
        configuration.preservesAspectRatio = true
        configuration.ignoreShadowsSingleWindow = !request.usesDisplayBoundWindowFilter
        configuration.ignoreShadowsDisplay = request.usesDisplayBoundWindowFilter
        if request.usesDisplayBoundWindowFilter { configuration.includeChildWindows = false }
        configureAudio(request.audio, on: configuration)
        configuration.streamName = "OhMyShot Recording"
        return configuration
    }

    /// The stream's settings for sound alone: its sound as a recording's, and pictures as small and as seldom as a
    /// stream takes them, which are thrown away.
    static func soundConfiguration(for audio: RecordingAudio) -> SCStreamConfiguration {
        let configuration = SCStreamConfiguration()
        configuration.width = 2
        configuration.height = 2
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        configuration.queueDepth = 3
        configuration.showsCursor = false
        configureAudio(audio, on: configuration)
        configuration.streamName = "OhMyShot Audio Recording"
        return configuration
    }

    private static func configureAudio(_ audio: RecordingAudio, on configuration: SCStreamConfiguration) {
        configuration.capturesAudio = audio.system
        configuration.excludesCurrentProcessAudio = true
        configuration.sampleRate = RecordingAudio.sampleRate
        configuration.channelCount = 2
        configuration.captureMicrophone = audio.microphone != nil
        configuration.microphoneCaptureDeviceID = audio.microphone?.deviceID
    }

    /// Starts recording. Throws when the stream cannot start; nothing is left behind then.
    public func start() async throws {
        let (filter, configuration, audio): (SCContentFilter, SCStreamConfiguration, RecordingAudio) = switch target {
        case .request(let request): (request.filter, Self.configuration(for: request), request.audio)
        case .sound(let filter, let audio): (filter, Self.soundConfiguration(for: audio), audio)
        }
        try await start { delegate in
            let stream = SCStream(filter: filter, configuration: configuration, delegate: delegate)
            // Sound alone takes the pictures too, into an output that drops them, else the stream logs each one it drops.
            try stream.addStreamOutput(self.output, type: .screen, sampleHandlerQueue: self.queue)
            if audio.system { try stream.addStreamOutput(self.output, type: .audio, sampleHandlerQueue: self.queue) }
            if audio.microphone != nil { try stream.addStreamOutput(self.output, type: .microphone, sampleHandlerQueue: self.queue) }
            try await stream.startCapture()
            self.stream = stream
        }
    }

    func start(beginCapture: (any SCStreamDelegate) async throws -> Void) async throws {
        guard state == .idle, !starting else { return }
        starting = true
        defer { starting = false }
        output.onStop = { [weak self] error in
            Task { @MainActor in self?.streamStopped(error) }
        }
        await writer.setCallbacks(
            onFirstFrame: { [weak self] time in
                Task { @MainActor in self?.onFirstFrame?(time) }
            },
            onFailure: { [weak self] failure in
                Task { @MainActor in self?.writerFailed(failure) }
            }
        )
        do {
            // Stop can arrive during callback setup or while startCapture is
            // waiting for the stream to deliver its first samples.
            guard requestedStop == nil else { throw CancellationError() }
            try await beginCapture(output)
        } catch {
            stopWindowTracking()
            pendingWriterFailure = nil
            pendingStreamInterruption = nil
            await writer.cancel()
            throw error
        }
        state = .recording
        windowTracker?.start()
        startedAt = .now
        output.watchAudio(microphone: target.audio.microphone != nil, systemAudio: target.audio.system, from: Self.hostTime().seconds)
        leases = [ActiveResources.shared.acquire(.captureStream), ActiveResources.shared.acquire(.activity)]
        // Sound alone keeps the display awake too: the stream it is recorded through is of the display.
        activity = ProcessInfo.processInfo.beginActivity(options: Self.activityOptions, reason: target.format == nil ? "Recording sound" : "Recording the screen")
        if let format = target.format {
            Log.recording.notice("Recording \(format.width, privacy: .public)x\(format.height, privacy: .public) \(format.codec.rawValue, privacy: .public) at \(format.framesPerSecond, privacy: .public) fps")
        } else {
            Log.recording.notice("Recording sound alone: system audio \(self.target.audio.system, privacy: .public), microphone \(self.target.audio.microphone != nil, privacy: .public)")
        }
    }

    /// How long the recording has run, pauses left out.
    public var elapsed: Duration {
        guard let startedAt else { return .zero }
        let now = ContinuousClock.now
        return (now - startedAt) - pausedFor - (pausedSince.map { now - $0 } ?? .zero)
    }

    public func pause() {
        guard state == .recording else { return }
        state = .paused
        pausedSince = .now
        let time = Self.hostTime()
        queue.async { [writer] in
            writer.assumeIsolated { $0.pause(at: time) }
        }
        output.pauseWatchingAudio(at: time.seconds)
    }

    public func resume() {
        guard state == .paused else { return }
        state = .recording
        if let since = pausedSince { pausedFor += .now - since }
        pausedSince = nil
        let time = Self.hostTime()
        queue.async { [writer] in
            writer.assumeIsolated { $0.resume(at: time) }
        }
        output.resumeWatchingAudio(at: time.seconds)
    }

    /// Changes what the stream takes in while it records, as when a window it must show (Draw on Screen's canvas)
    /// opens after it began: the frames that follow show what `filter` says.
    public func updateFilter(_ filter: SCContentFilter) async throws {
        try await stream?.updateContentFilter(filter)
    }

    public func startWindowTracking(
        windowID: CGWindowID, pid: pid_t?, applied: WindowTrackingSource, independentFilter: SCContentFilter? = nil,
        isCurrent: @escaping WindowTrackingValidity,
        refresh: @escaping @MainActor (@escaping WindowTrackingValidity) async throws -> WindowTrackingSource
    ) {
        stopWindowTracking()
        guard isCurrent(), state == .idle || state == .recording || state == .paused else { return }
        let owner = pid ?? WindowCaptureScene.read(windowID: windowID, expectedPID: nil)?.pid
        let read: @Sendable () -> WindowCaptureScene?
        if let owner {
            read = WindowCaptureScene.reader(windowID: windowID, expectedPID: owner)
        } else {
            read = { nil }
        }
        let timer = WindowTrackingTimer()
        let readForFrame: @Sendable () -> WindowCaptureScene? = {
            let scene = read()
            timer.observed(scene)
            return scene
        }
        let didApply: @MainActor (WindowTrackingSource) -> Void = { [weak self] source in
            self?.resumeWindowFrames(source: source, read: readForFrame)
        }
        let tracker = WindowRecordingTracker(applied: applied, isCurrent: isCurrent, read: read, timer: timer, crop: { [weak self] rect, valid in
            guard let self else { throw CancellationError() }
            try await updateWindowSourceRect(rect, isCurrent: valid)
        }, cachedFilter: independentFilter.map(motionFilterUpdate), refresh: refresh, didApply: didApply,
           onTargetClosed: { [weak self] in self?.interruptWindowCapture(SCStreamError(.noCaptureSource)) },
           onFailure: { [weak self] error in self?.interruptWindowCapture(error) })
        windowTracker = tracker
        output.frames.reset(to: .window(applied, from: Self.hostTime(), read: readForFrame))
        if state != .idle { tracker.start() }
    }

    public func stopWindowTracking() {
        guard let windowTracker else { return }
        windowTracker.cancel()
        motionBridge?.cancel()
        motionBridge = nil
        self.windowTracker = nil
        windowAcknowledgement = nil
        output.frames.reset(to: .blocked)
    }

    private func resumeWindowFrames(source: WindowTrackingSource, read: @escaping @Sendable () -> WindowCaptureScene?) {
        guard let acknowledgement = windowAcknowledgement else { return }
        windowAcknowledgement = nil
        let policy = WindowFrameAdmission.window(source, from: acknowledgement.time, read: read)
        queue.async { [output] in
            output.frames.resume(with: policy, generation: acknowledgement.generation, append: output.appendFrame)
        }
    }

    private func interruptWindowCapture(_ error: any Error) {
        guard let stream else { return }
        stopWindowTracking()
        Task {
            try? await stream.stopCapture()
            guard self.stream === stream else { return }
            streamStopped(error)
        }
    }

    private func motionFilterUpdate(_ independent: SCContentFilter) -> WindowRecordingTracker.CachedFilter {
        var backdrop: SCContentFilter?
        return { [weak self] rect, valid in
            guard let self, valid() else { throw CancellationError() }
            if rect == nil, request.usesDisplayBoundWindowFilter { backdrop = request.filter }
            guard let filter = rect == nil ? independent : backdrop else { throw CancellationError() }
            try await updateWindowCapture(filter: filter, rect: rect, displayBound: rect != nil,
                                          bridgeWhile: rect == nil ? valid : nil, isCurrent: valid)
        }
    }

    private func checkWindowUpdate(_ stream: SCStream, isCurrent: WindowTrackingValidity) throws {
        guard self.stream === stream, isCurrent(), state == .recording || state == .paused else {
            throw CancellationError()
        }
    }

    public func updateWindowSourceRect(_ rect: CGRect, isCurrent: WindowTrackingValidity) async throws {
        guard case .request(var request) = target, let stream else { throw CancellationError() }
        request.sourceRect = rect
        try await applyWindowConfiguration(request, to: stream, isCurrent: isCurrent)
    }

    public func updateWindowCapture(
        filter: SCContentFilter, sourceRect: CGRect?, usesDisplayBoundWindowFilter: Bool,
        isCurrent: WindowTrackingValidity
    ) async throws {
        try await updateWindowCapture(filter: filter, rect: sourceRect, displayBound: usesDisplayBoundWindowFilter,
                                      bridgeWhile: nil, isCurrent: isCurrent)
    }

    private func updateWindowCapture(filter: SCContentFilter, rect: CGRect?, displayBound: Bool,
                                     bridgeWhile: WindowTrackingValidity?, isCurrent: WindowTrackingValidity) async throws {
        guard case .request(var request) = target, let stream else { throw CancellationError() }
        request.filter = filter
        request.sourceRect = rect
        request.usesDisplayBoundWindowFilter = displayBound
        try await applyWindowConfiguration(request, to: stream, filter: filter, bridgeWhile: bridgeWhile, isCurrent: isCurrent)
    }

    private func applyWindowConfiguration(_ request: Request, to stream: SCStream, filter: SCContentFilter? = nil,
                                          bridgeWhile: WindowTrackingValidity? = nil, isCurrent: WindowTrackingValidity) async throws {
        try checkWindowUpdate(stream, isCurrent: isCurrent)
        let start = bridgeWhile.map { _ in Self.hostTime() }
        let generation = output.frames.reset(to: .blocked, buffering: true, bridgeFrom: start)
        let bridge = bridgeWhile.map { bridgeMotion(request, generation: generation, valid: $0) }
        defer {
            bridge?.cancel()
            output.frames.endBridge(generation: generation)
        }
        do {
            if let filter {
                try await stream.updateContentFilter(filter)
                try checkWindowUpdate(stream, isCurrent: isCurrent)
            }
            let time = try await Self.updateConfiguration(Self.configuration(for: request), of: stream)
            try checkWindowUpdate(stream, isCurrent: isCurrent)
            windowAcknowledgement = (generation, time)
            target = .request(request)
        } catch {
            output.frames.abandon(generation: generation)
            throw error
        }
    }

    private func bridgeMotion(_ request: Request, generation: Int, valid: @escaping WindowTrackingValidity) -> Task<Void, Never> {
        let configuration = Self.configuration(for: request)
        configuration.includeChildWindows = false
        configuration.capturesAudio = false
        configuration.captureMicrophone = false
        let deadline = ContinuousClock.now + .seconds(1)
        let task = Task { [output, queue] in
            while !Task.isCancelled, valid(), ContinuousClock.now < deadline {
                let next = ContinuousClock.now + .milliseconds(100)
                do {
                    nonisolated(unsafe) let sample = try await SCScreenshotManager.captureSampleBuffer(
                        contentFilter: request.filter, configuration: configuration
                    )
                    guard !Task.isCancelled, valid(), sample.isValid, let pixels = sample.imageBuffer,
                          CVPixelBufferGetWidth(pixels) == configuration.width, CVPixelBufferGetHeight(pixels) == configuration.height,
                          CVPixelBufferGetPixelFormatType(pixels) == configuration.pixelFormat else { return }
                    queue.async {
                        output.frames.receiveIsolated(sample, generation: generation, now: Self.hostTime(), append: output.appendFrame)
                    }
                    try await Task.sleep(until: next, clock: .continuous)
                } catch { return }
            }
        }
        motionBridge = task
        return task
    }

    private static func updateConfiguration(_ configuration: SCStreamConfiguration, of stream: SCStream) async throws -> CMTime {
        try await withCheckedThrowingContinuation { continuation in
            stream.updateConfiguration(configuration) { @Sendable error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume(returning: Self.hostTime()) }
            }
        }
    }

    /// Put the cutoff on the stream's serial delivery queue before a UI action
    /// yields. A second Stop or slow stopCapture must not extend the movie.
    @discardableResult
    public func requestStop() -> CMTime {
        requestStop(at: Self.hostTime())
    }

    @discardableResult
    func requestStop(at time: CMTime) -> CMTime {
        if let requestedStop { return requestedStop }
        guard starting || state == .recording || state == .paused else { return time }
        requestedStop = time
        // A later packet or a slow stream shutdown must not change the decision at Stop.
        let interrupted = output.hadAudioInterruption(at: time.seconds)
        queue.async { [writer] in
            writer.assumeIsolated { $0.stopAcceptingSamples(at: time, hadAudioInterruption: interrupted) }
        }
        return time
    }

    /// Stops and closes the movie. Throws `RecordingWriter.WriterError.noFrames` when nothing was recorded.
    @discardableResult
    public func stop() async throws -> RecordingWriter.Statistics {
        let end = requestStop()
        stopWindowTracking()
        guard state == .recording || state == .paused else { return await writer.currentStatistics }
        state = .finishing
        if let stream { try? await stream.stopCapture() }
        stream = nil
        defer {
            state = .finished
            release()
        }
        let statistics = try await writer.finish(at: end)
        Log.recording.notice("Recording finished: \(statistics.duration.seconds, format: .fixed(precision: 2), privacy: .public) s, \(statistics.framesWritten, privacy: .public) frames written, \(statistics.framesDropped, privacy: .public) dropped, \(statistics.audioBuffersWritten + statistics.microphoneBuffersWritten, privacy: .public) audio buffers")
        return statistics
    }

    /// The writer's statistics as recorded so far, including the first frame's host time and pauses.
    public func currentStatistics() async -> RecordingWriter.Statistics {
        await writer.currentStatistics
    }

    /// Checks for an asynchronous writer failure when no new samples are arriving (such as a still screen).
    public func checkWriterHealth() async {
        guard state == .recording || state == .paused else { return }
        await writer.checkHealth()
    }

    /// Stops and throws the movie away.
    public func cancel() async {
        stopWindowTracking()
        // A camera or source can still be preparing after the movie writer
        // has been created, before the stream ever started.
        guard (state == .idle && !starting) || state == .recording || state == .paused else { return }
        state = .finished
        if let stream { try? await stream.stopCapture() }
        stream = nil
        await writer.cancel()
        release()
        Log.recording.notice("Recording cancelled")
    }

    /// Frames counted by the stream so far, for scripted checks.
    public var frameCounts: (complete: Int, idle: Int) {
        output.counts
    }

    // MARK: Private

    private func streamStopped(_ error: any Error) {
        if state == .idle {
            pendingStreamInterruption = error
            return
        }
        guard state == .recording || state == .paused else { return }
        Log.recording.error("The recording stream stopped: \(String(describing: error), privacy: .public)")
        stopWindowTracking()
        stream = nil
        onStreamStopped?(error)
    }

    private func writerFailed(_ failure: RecordingWriter.Failure) {
        guard state == .recording || state == .paused else {
            if state == .idle {
                Log.recording.error("The recording writer failed while starting after \(failure.writtenDuration.seconds, format: .fixed(precision: 2), privacy: .public) s: \(failure.message, privacy: .public)")
                pendingWriterFailure = failure
            }
            return
        }
        Log.recording.error("The recording writer failed after \(failure.writtenDuration.seconds, format: .fixed(precision: 2), privacy: .public) s: \(failure.message, privacy: .public)")
        stopWindowTracking()
        onWriterFailed?(failure)
    }

    private func release() {
        pendingWriterFailure = nil
        pendingStreamInterruption = nil
        leases.removeAll()
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
    }

    /// How loud the microphone has been since this was last read, from 0 to 1 on a meter's scale; nil when
    /// the microphone isn't recorded.
    public func takeMicrophoneLevel() -> Double? {
        guard target.audio.microphone != nil else { return nil }
        return AudioLevel.meterValue(rms: output.takeMicrophoneLevel())
    }

    /// Whether the microphone is muted live without stopping the recording stream.
    public var isMicrophoneMuted: Bool {
        get { writer.isMicrophoneMuted }
        set { output.setMicrophoneMuted(newValue, at: Self.hostTime()) }
    }

    /// Whether the microphone has stopped sending sound, as when a headset is switched off: nothing has come
    /// from it for `AudioWatch.stallAfter` seconds of recording. A quiet room still sends buffers, of silence.
    /// False when the microphone isn't recorded, while paused, and for that long after starting or resuming.
    public var isMicrophoneStalled: Bool {
        output.isStalled(.microphone, at: Self.hostTime().seconds)
    }

    /// Whether what the Mac plays has stopped arriving, by the same rule as the microphone.
    public var isSystemAudioStalled: Bool {
        output.isStalled(.systemAudio, at: Self.hostTime().seconds)
    }

    /// The host clock's time now, which stream samples are stamped with.
    nonisolated static func hostTime() -> CMTime {
        CMClockGetTime(CMClockGetHostTimeClock())
    }
}

private final class StreamOutput: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let writer: RecordingWriter
    /// False for sound alone, whose pictures are thrown away.
    private let takesFrames: Bool
    /// Set before the stream starts; called on the stream's own thread.
    var onStop: (@Sendable (any Error) -> Void)?
    private let lock = NSLock()
    private var complete = 0
    private var idle = 0
    let frames: WindowFrameBuffer
    /// The loudest microphone buffer since the meter last read it.
    private var microphoneLevel: Float = 0
    /// Whether each audio track still sends buffers; nil for one that isn't recorded.
    private var microphoneWatch: AudioWatch?
    private var systemAudioWatch: AudioWatch?

    init(writer: RecordingWriter, blocksWindowFrames: Bool = false, takesFrames: Bool = true) {
        self.writer = writer
        self.takesFrames = takesFrames
        frames = WindowFrameBuffer(admission: blocksWindowFrames ? .blocked : .unrestricted)
    }

    func setMicrophoneMuted(_ muted: Bool, at time: CMTime) {
        lock.withLock {
            writer.setMicrophoneMuted(muted, at: time)
            microphoneWatch?.setMuted(muted, at: time.seconds)
            if muted { microphoneLevel = 0 }
        }
    }

    var counts: (complete: Int, idle: Int) {
        lock.withLock { (complete, idle) }
    }

    /// The loudest microphone buffer since the last call, as an RMS fraction of full scale.
    func takeMicrophoneLevel() -> Float {
        lock.withLock {
            let level = microphoneLevel
            microphoneLevel = 0
            return level
        }
    }

    /// Begins watching the audio tracks that are recorded, from `time` (host clock seconds).
    func watchAudio(microphone: Bool, systemAudio: Bool, from time: Double) {
        lock.withLock {
            microphoneWatch = microphone ? AudioWatch(startedAt: time) : nil
            if writer.isMicrophoneMuted { microphoneWatch?.setMuted(true, at: time) }
            systemAudioWatch = systemAudio ? AudioWatch(startedAt: time) : nil
        }
    }

    func pauseWatchingAudio(at time: Double) {
        lock.withLock {
            microphoneWatch?.pause(at: time)
            systemAudioWatch?.pause(at: time)
        }
    }

    func hadAudioInterruption(at time: Double) -> Bool {
        lock.withLock {
            microphoneWatch?.hadInterruption(at: time) == true || systemAudioWatch?.hadInterruption(at: time) == true
        }
    }

    func resumeWatchingAudio(at time: Double) {
        lock.withLock {
            microphoneWatch?.resume(at: time)
            systemAudioWatch?.resume(at: time)
        }
    }

    /// Whether `track` has stopped sending buffers by `time` (host clock seconds); false for one that isn't recorded.
    func isStalled(_ track: RecordingWriter.Track, at time: Double) -> Bool {
        lock.withLock {
            switch track {
            case .microphone: microphoneWatch?.isStalled(at: time) ?? false
            case .systemAudio: systemAudioWatch?.isStalled(at: time) ?? false
            }
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard sampleBuffer.isValid else { return }
        // The stream hands the buffer over and keeps no hold on it; the writer runs on this same queue.
        nonisolated(unsafe) let sample = sampleBuffer
        switch type {
        case .screen:
            guard takesFrames else { return }
            receiveScreenFrame(sample)
        case .audio:
            let arrival = ScreenRecorder.hostTime().seconds
            lock.withLock { systemAudioWatch?.bufferArrived(at: arrival) }
            writer.assumeIsolated { $0.appendAudio(sample, to: .systemAudio) }
        case .microphone:
            updateMicrophoneLevel(sample, at: ScreenRecorder.hostTime().seconds)
            writer.assumeIsolated { $0.appendAudio(sample, to: .microphone) }
        @unknown default:
            break
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        frames.reset(to: .blocked)
        onStop?(error)
    }

    func appendFrame(_ sampleBuffer: CMSampleBuffer) {
        nonisolated(unsafe) let sample = sampleBuffer
        writer.assumeIsolated { $0.appendFrame(sample) }
    }

    private func updateMicrophoneLevel(_ sample: CMSampleBuffer, at arrival: Double) {
        let time = sample.presentationTimeStamp
        let accepted = lock.withLock {
            guard writer.permitsMicrophone(at: time) else { return false }
            microphoneWatch?.bufferArrived(at: arrival)
            return true
        }
        guard accepted, let level = AudioLevel.rms(of: sample) else { return }
        lock.withLock {
            if writer.permitsMicrophone(at: time) { microphoneLevel = max(microphoneLevel, level) }
        }
    }

    private func receiveScreenFrame(_ sample: CMSampleBuffer) {
        guard sample.completedScreenImage != nil else {
            lock.withLock { idle += 1 }
            return
        }
        lock.withLock { complete += 1 }
        frames.receive(sample, append: appendFrame)
    }
}

/// ScreenCaptureKit supplies many attachments. Read the one status directly on
/// the delivery queue, without bridging the whole array and every dictionary.
extension CMSampleBuffer {
    private static let screenStatusKey = PerSampleAttachmentsDictionary.Key(rawValue: SCStreamFrameInfo.status.rawValue as CFString)

    var completedScreenImage: CVPixelBuffer? {
        guard let image = imageBuffer,
              sampleAttachments.first?[Self.screenStatusKey] as? Int == SCFrameStatus.complete.rawValue else { return nil }
        return image
    }
}
