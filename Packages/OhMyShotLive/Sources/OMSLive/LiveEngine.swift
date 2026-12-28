import CoreMedia
import Foundation
import Synchronization

public enum LiveEngineError: Error {
    case noProgram, alreadyRunning, missingDestination, sourceChanged
}

public struct LiveMonitor: Sendable {
    public fileprivate(set) var preview: LiveFrame?
    public fileprivate(set) var program: LiveFrame?
    public fileprivate(set) var previewScene: LiveScene?
    public fileprivate(set) var programScene: LiveScene?
    /// The outgoing scene of the displayed dissolve. Its deadline can pass while this
    /// picture is still on screen, so readiness must follow the rendered frame.
    public fileprivate(set) var programPreviousScene: LiveScene?
    public fileprivate(set) var shownSources: Set<UUID> = []
    public fileprivate(set) var format: LiveFormat?
    public fileprivate(set) var renderedFrames = 0
    public fileprivate(set) var missedFrames = 0
    public fileprivate(set) var networkDrops = 0
    public fileprivate(set) var encoderDrops = 0
    public fileprivate(set) var movieDrops = 0
    public fileprivate(set) var kbps = 0
    public fileprivate(set) var reconnects = 0
    public fileprivate(set) var retryStreak = 0
    public fileprivate(set) var pendingBytes = 0
    public fileprivate(set) var queueAgeMilliseconds = 0
    public fileprivate(set) var lastMediaAgeMilliseconds: Int?
    public fileprivate(set) var lastVideoAgeMilliseconds: Int?
    /// The first sync frame authorizes playback. A full second without a new
    /// picture pauses the on-air counter, even if sound is still arriving.
    public var isSendingVideo: Bool {
        connection == .publishing && hasSentVideo && (lastVideoAgeMilliseconds ?? .max) < 1000
    }
    public fileprivate(set) var acknowledgedWireBytes: UInt64?
    public fileprivate(set) var streamAttemptID: UUID?
    public fileprivate(set) var streamAccepted = false
    public fileprivate(set) var hasSentVideo = false
    public fileprivate(set) var hasEverSentVideo = false
    public fileprivate(set) var audioDropMilliseconds = 0
    public fileprivate(set) var audioClockDropMilliseconds = 0
    public fileprivate(set) var streamFailure: LivePublishFailure?
    public fileprivate(set) var programBusy = false
    public fileprivate(set) var previewBusy = false
    public fileprivate(set) var surfaceDrops = 0
    public fileprivate(set) var movieSurfaceDrops = 0
    public fileprivate(set) var movieSurfaceDropsDuringStream = 0
    // Immutable copies of the counters at the last monitor update, never the sinks.
    fileprivate var streamClock: LiveTimeline?
    fileprivate var movieClock: LiveTimeline?
    fileprivate var writerDrops = 0
    public fileprivate(set) var connection: LivePublishState = .idle
    public fileprivate(set) var streamDuration: Double = 0
    public fileprivate(set) var movieDuration: Double = 0
    public fileprivate(set) var movieFailed = false
    public fileprivate(set) var streamFailed = false
    public fileprivate(set) var renderingFailed = false

    public init() {}

    fileprivate mutating func resetStream(_ attempt: LiveStreamAttempt) {
        streamAttemptID = attempt.id
        streamFailed = false
        streamFailure = nil
        streamAccepted = false
        hasSentVideo = false
        hasEverSentVideo = false
        streamDuration = 0
        connection = .connecting
        kbps = 0
        reconnects = 0
        retryStreak = 0
        pendingBytes = 0
        queueAgeMilliseconds = 0
        acknowledgedWireBytes = nil
        lastMediaAgeMilliseconds = nil
        lastVideoAgeMilliseconds = nil
        streamClock = nil
        movieSurfaceDropsDuringStream = 0
        networkDrops = 0
        encoderDrops = 0
        missedFrames = 0
        surfaceDrops = 0
        audioDropMilliseconds = 0
        audioClockDropMilliseconds = 0
    }

    fileprivate mutating func merge(_ stats: LivePublishStats, live: Bool) {
        streamAccepted = stats.accepted
        hasEverSentVideo = stats.hasEverSentVideo
        networkDrops = stats.droppedFrames
        audioDropMilliseconds = stats.audioDropMilliseconds
        reconnects = stats.reconnects
        retryStreak = stats.retryStreak
        if streamFailure == nil { streamFailure = stats.failure }
        streamFailed = streamFailure != nil || stats.state == .failed || stats.state == .rejected
        guard live else { return }
        connection = streamFailure == .sourceChanged ? .failed : stats.state
        hasSentVideo = stats.hasSentVideo
        pendingBytes = stats.pendingBytes
        queueAgeMilliseconds = stats.queueAgeMilliseconds
        lastMediaAgeMilliseconds = stats.lastMediaAgeMilliseconds
        acknowledgedWireBytes = stats.acknowledgedWireBytes
        lastVideoAgeMilliseconds = stats.lastVideoAgeMilliseconds
        kbps = connection == .publishing ? stats.payloadKbps : 0
    }
}

/// Compare only inputs that contribute to this monitor. The keys own no source buffers, so
/// a stopped input can release its last pixels and a recycled surface never hits an old key.
private struct MonitorPicture: Equatable {
    let scene: LiveScene
    let format: LiveFormat
    let revisions: [UInt64?]

    init(_ scene: LiveScene, format: LiveFormat, images: [UUID: LiveFrame]) {
        self.scene = scene
        self.format = format
        revisions = scene.layers.map {
            $0.visible && $0.opacity > 0 ? images[$0.sourceID]?.revision : nil
        }
    }
}

/// A single serial clock renders the public canvas once. Each sink owns its epoch, bounded queues and failure
/// state. Finalizing a file or negotiating a connection must never hold up the other output.
public final class LiveEngine: @unchecked Sendable {
    private let audioBus = LiveAudioBus()
    public var mixer: LiveMixer { audioBus.mixer }
    private let queue = DispatchQueue(label: "OhMyShot.Live.Render", qos: .userInitiated)
    private let frames: @Sendable (Set<UUID>) -> [UUID: LiveFrame]
    private let sendToCamera: @Sendable (LiveFrame) -> Void
    private struct Gate {
        var closed = false
        var movie: LiveOutputLease?
        var stream: LiveOutputLease?
        var publisher: LivePublisher?

        subscript(_ kind: LiveOutputLease.Kind) -> LiveOutputLease? {
            get { kind == .movie ? movie : stream }
            set {
                if kind == .movie { movie = newValue }
                else { stream = newValue }
            }
        }
    }

    // A lock or session change must be able to cut the network even if the render queue is busy.
    private let gate = Mutex(Gate())
    private let displayLock = NSLock()
    private var display = LiveMonitor()
    private var displayedAt: Double?
    private var wantsMonitor = true
    private var pendingMonitorChanges = 0

    // Only accessed on queue, including timer callbacks. One retained frame per monitor bounds UI backpressure.
    private var monitorVisible = true
    private var timer: DispatchSourceTimer?
    private var timerRate = 0
    private var format = LiveFormat()
    private var preview: LiveScene?
    private var program = LiveProgram()
    private var hasAudio = false
    private var cameraEnabled = false
    private var audioDropBaseline = 0
    private var movieStarting: LiveOutputLease?
    private var streamStarting: LiveOutputLease?
    private var approval: (scene: LiveScene, sources: Set<UUID>)?
    private var sourceChanged = false
    private var streamAudio = false
    private var movie: LiveMovieRecorder?
    private var movieAudio = false
    private var movieTimeline = LiveTimeline(fps: 30)
    private var stream: LiveStreamEncoder?
    private var streamTimeline = LiveTimeline(fps: 30)
    private var publisher: LivePublisher?
    private var completedMovieSurfaceDrops = 0
    private var movieDropsAtStreamStart = 0
    private var totalMovieSurfaceDrops: Int { completedMovieSurfaceDrops + (movie?.surfaceDrops ?? 0) }
    private var monitor = LiveMonitor()
    private var previewPicture: MonitorPicture?
    private var programPicture: MonitorPicture?
    private var lastMonitorTime = -Double.infinity
    private var failures = 0
    private let compositor = LiveCompositor()
    private let previewCompositor = LiveCompositor()
    private var visible: Set<UUID> = []
    private var hasOutput: Bool { movie != nil || stream != nil || cameraEnabled }

    public init(frames: @escaping @Sendable (Set<UUID>) -> [UUID: LiveFrame],
                sendToCamera: @escaping @Sendable (LiveFrame) -> Void = { _ in }) {
        self.frames = frames
        self.sendToCamera = sendToCamera
    }

    public static var now: Double { CMClockGetTime(CMClockGetHostTimeClock()).seconds }
    public var snapshot: LiveMonitor {
        let active = gate.withLock { state in
            (closed: state.closed, movie: state.movie != nil, movieEnd: state.movie?.cutoff,
             streamID: state.stream?.id, streamEnd: state.stream?.cutoff, client: state.publisher)
        }
        guard !active.closed else { return LiveMonitor() }
        var reading = displayLock.withLock {
            var value = display
            let now = Self.now
            guard let displayedAt, now - displayedAt > 0.5 else { return value }
            // Read only the immutable timelines published with this picture. The
            // same calculation at Stop prevents projected losses from disappearing.
            if active.movie, let clock = value.movieClock, let origin = clock.origin {
                let end = active.movieEnd ?? now
                value.movieDuration = max(0, end - origin)
                value.movieDrops = max(value.movieDrops, value.writerDrops + clock.missedBefore(end))
            }
            if let id = active.streamID, value.streamAttemptID == id,
               let clock = value.streamClock, let origin = clock.origin {
                let end = active.streamEnd ?? now
                value.streamDuration = max(0, end - origin)
                value.missedFrames = max(value.missedFrames, clock.missedBefore(end))
            }
            if value.program != nil {
                value.program = nil
                value.programBusy = true
            }
            if value.preview != nil {
                value.preview = nil
                value.previewBusy = true
            }
            return value
        }
        // A stranded renderer must not hide a rejection or keep showing Live after the socket
        // closes. Read transport state outside both locks, then verify the same attempt still owns it.
        guard let id = active.streamID, active.streamEnd == nil, reading.streamAttemptID == id,
              let client = active.client else { return reading }
        let stats = client.stats
        let current = gate.withLock { state in
            (closed: state.closed, matches: state.publisher === client && state.stream?.id == id && state.stream?.cutoff == nil)
        }
        guard !current.closed else { return LiveMonitor() }
        guard current.matches else { return displayLock.withLock { display } }
        reading.merge(stats, live: true)
        return reading
    }

    public func update(preview: LiveScene, program: LiveProgram, format: LiveFormat, hasAudio: Bool,
                       connected: Set<UUID>? = nil, applied: (@Sendable () -> Void)? = nil) {
        queue.async { [self] in
            guard format.isValid, !gate.withLock({ $0.closed }) else { return }
            if movie == nil && stream == nil && movieStarting == nil && streamStarting == nil && !cameraEnabled {
                self.format = format
            }
            self.preview = preview
            self.program = program
            if self.hasAudio != hasAudio { audioBus.monitor(hasAudio) }
            self.hasAudio = hasAudio
            visible = program.visibleSources(preview: preview)
            if let connected { visible.formIntersection(connected) }
            schedule()
            applied?()
        }
    }

    /// Hide the pictures synchronously, including across a quick minimize/restore while a
    /// previous source lookup is in flight. Keep the clock, source checks and outputs running.
    public func setMonitorVisible(_ visible: Bool) {
        displayLock.withLock {
            guard wantsMonitor != visible else { return }
            wantsMonitor = visible
            pendingMonitorChanges += 1
            display.program = nil
            display.preview = nil
            queue.async { [self] in
                monitorVisible = visible
                clearMonitorPictures()
                lastMonitorTime = -.infinity
                if !visible {
                    previewCompositor.reset()
                    if !hasOutput { compositor.reset() }
                }
                displayLock.withLock { pendingMonitorChanges -= 1 }
            }
        }
    }

    private func clearMonitorPictures() {
        programPicture = nil
        previewPicture = nil
        monitor.program = nil
        monitor.preview = nil
    }

    private func updateDisplay(refreshed: Bool = false) {
        displayLock.withLock {
            display = monitor
            if pendingMonitorChanges > 0 {
                // An outstanding tick can still report its statistics, never its old picture.
                display.program = nil
                display.preview = nil
            }
            if refreshed { displayedAt = Self.now }
        }
    }

    /// Reserve synchronously before the first queue hop. A pending Stop then has an identity to
    /// revoke even if the render worker is inside a slow lookup or encoder creation is suspended.
    private func reserve(_ lease: LiveOutputLease) async throws -> (LiveFormat, LiveScene) {
        try Task.checkCancellation()
        try gate.withLock { state in
            guard !state.closed else { throw LiveEngineError.noProgram }
            guard state[lease.kind] == nil else { throw LiveEngineError.alreadyRunning }
            try lease.claim()
            state[lease.kind] = lease
        }
        do {
            return try await perform { [self] in
                guard let current = program.current else { throw LiveEngineError.noProgram }
                try gate.withLock { state in
                    guard !state.closed, state[lease.kind] === lease, lease.cutoff == nil else {
                        throw CancellationError()
                    }
                }
                if lease.kind == .movie { movieStarting = lease }
                else { streamStarting = lease }
                return (format, current)
            }
        } catch {
            release(lease)
            throw error
        }
    }

    /// Keep a draining publisher reachable by the privacy stop until its final write is over.
    /// A delayed cancellation or error from an older reservation cannot detach a newer one.
    private func release(_ lease: LiveOutputLease) {
        gate.withLock { state in
            guard state[lease.kind] === lease else { return }
            state[lease.kind] = nil
            if lease.kind == .stream { state.publisher = nil }
        }
        queue.async { [self] in
            if movieStarting === lease { movieStarting = nil }
            if streamStarting === lease { streamStarting = nil }
        }
    }

    public func record(to url: URL, audio: Bool) async throws {
        let lease = LiveOutputLease(.movie)
        let (settings, scene) = try await reserve(lease)
        do {
            try await withTaskCancellationHandler {
                try Task.checkCancellation()
                let writer = try await Task.detached(priority: .userInitiated) {
                    try LiveMovieRecorder(url: url, format: settings, audio: audio)
                }.value
                do {
                    try Task.checkCancellation()
                    try await perform { [self] in
                        guard program.current == scene else { throw CancellationError() }
                        try gate.withLock { state in
                            guard !state.closed, state.movie === lease, lease.cutoff == nil else {
                                throw CancellationError()
                            }
                            movie = writer
                        }
                        movieStarting = nil
                        movieAudio = audio
                        movieTimeline = LiveTimeline(fps: settings.framesPerSecond)
                        monitor.movieFailed = false
                        monitor.movieDuration = 0
                        monitor.movieDrops = 0
                        monitor.movieSurfaceDrops = 0
                        monitor.movieClock = nil
                        monitor.writerDrops = 0
                        if stream == nil { monitor.surfaceDrops = 0 }
                        schedule()
                    }
                } catch {
                    try? await writer.finish()
                    throw error
                }
            } onCancel: {
                self.requestStop(.movie, matching: lease)
            }
        } catch {
            release(lease)
            throw error
        }
        if Task.isCancelled {
            requestStop(.movie, matching: lease)
            try? await finish(lease)
            throw CancellationError()
        }
    }

    public func publish(to destination: LiveDestination, key: String, audio: Bool,
                        attempt: LiveStreamAttempt = LiveStreamAttempt()) async throws {
        try LivePublisher.validate(server: destination.server, key: key)
        let lease = attempt.lease
        let (settings, scene) = try await reserve(lease)
        let client = LivePublisher()
        do {
            try await withTaskCancellationHandler {
                try Task.checkCancellation()
                let encoder = try await Task.detached(priority: .userInitiated) {
                    try LiveStreamEncoder(format: settings, audio: audio) { packet in client.send(packet) }
                }.value
                do {
                    try Task.checkCancellation()
                    try await perform { [self] in
                        guard program.current == scene, lease.cutoff == nil else { throw CancellationError() }
                        let approved = attempt.requiredSourceIDs
                        if !approved.isEmpty {
                            let requested = Self.programInputs(scene).intersection(visible)
                            let available = Set(frames(requested).keys).intersection(requested)
                            guard available == approved else { throw LiveEngineError.sourceChanged }
                        }
                        // This is the only place a new connection can become attached. Recheck
                        // after all potentially slow work, including the source health check.
                        try gate.withLock { state in
                            guard !state.closed, state.stream === lease, lease.cutoff == nil else {
                                throw CancellationError()
                            }
                            try client.start(server: destination.server, key: key, format: settings, audio: audio)
                            state.publisher = client
                            stream = encoder
                            publisher = client
                        }
                        streamStarting = nil
                        streamAudio = audio
                        approval = approved.isEmpty ? nil : (scene, approved)
                        sourceChanged = false
                        streamTimeline = LiveTimeline(fps: settings.framesPerSecond)
                        movieDropsAtStreamStart = totalMovieSurfaceDrops
                        audioDropBaseline = audioBus.droppedMilliseconds
                        monitor.resetStream(attempt)
                        schedule()
                    }
                } catch {
                    try? await encoder.finish()
                    throw error
                }
            } onCancel: {
                self.requestStopStreaming(attempt: attempt)
            }
        } catch {
            client.stop()
            release(lease)
            throw error
        }
        if Task.isCancelled {
            try? await stopStreaming(attempt: attempt)
            throw CancellationError()
        }
    }

    /// These synchronous entry points belong directly in button and menu handlers. Performing
    /// async teardown later cannot move the capture boundary or permit another network retry.
    public func requestStopRecording() { requestStop(.movie) }

    public func requestStopStreaming(attempt: LiveStreamAttempt? = nil) {
        requestStop(.stream, matching: attempt?.lease)
    }

    @discardableResult
    private func requestStop(_ kind: LiveOutputLease.Kind, matching lease: LiveOutputLease? = nil) -> LiveOutputLease? {
        let instant = Self.now
        return gate.withLock { state in
            guard let target = lease ?? state[kind] else { return nil }
            guard state[kind] === target else {
                target.cancelPreparation(at: instant)
                return nil
            }
            let first = target.stop(at: instant)
            if first && kind == .stream { state.publisher?.beginGracefulStop() }
            return target
        }
    }

    /// Terminal. No new output may start until a fresh window is opened.
    public func stopForPrivacy() {
        let instant = Self.now
        gate.withLock { state in
            state.closed = true
            state.movie?.stop(at: instant)
            state.stream?.stop(at: instant)
            state.publisher?.stop()
        }
        audioBus.stopForPrivacy()
        queue.async { [self] in
            cameraEnabled = false
            timer?.cancel()
            timer = nil
            timerRate = 0
            monitor = LiveMonitor()
            clearMonitorPictures()
            updateDisplay()
            compositor.reset()
            previewCompositor.reset()
        }
    }

    public func setCameraEnabled(_ enabled: Bool) {
        queue.async { [self] in
            cameraEnabled = enabled && program.current != nil && !gate.withLock { $0.closed }
            schedule()
        }
    }

    public func stopRecording() async throws {
        if let lease = requestStop(.movie) { try await finish(lease) }
    }

    public func stopStreaming(attempt: LiveStreamAttempt? = nil) async throws {
        if let lease = requestStop(.stream, matching: attempt?.lease) { try await finish(lease) }
    }

    private func finish(_ lease: LiveOutputLease) async throws {
        try await lease.finishOnce { [self] in
            defer { release(lease) }
            // No more video can enter this sink. The separate audio queue can still receive
            // pre-cutoff samples while the renderer services another sink or a stalled lookup.
            await audioBus.detach(lease)
            switch lease.kind {
            case .movie:
                let writer: LiveMovieRecorder? = try await perform { [self] in
                    guard gate.withLock({ $0.movie === lease }) else { return nil }
                    let writer = movie
                    if let writer, let end = lease.cutoff {
                        updateMovie(writer, through: end, stopping: true)
                        completedMovieSurfaceDrops += writer.surfaceDrops
                    }
                    movie = nil
                    movieStarting = nil
                    schedule()
                    return writer
                }
                // An empty movie is an explicit failure. Never perform a fresh capture during Stop.
                try await writer?.finish()
            case .stream:
                let sink: (LiveStreamEncoder, LivePublisher, Bool)? = try await perform { [self] in
                    guard gate.withLock({ $0.stream === lease }) else { return nil }
                    streamStarting = nil
                    guard let stream, let publisher else { return nil }
                    if let end = lease.cutoff {
                        monitor.missedFrames = max(monitor.missedFrames, streamTimeline.missedBefore(end))
                    }
                    self.stream = nil
                    self.publisher = nil
                    approval = nil
                    monitor.connection = .idle
                    monitor.hasSentVideo = false
                    monitor.kbps = 0
                    schedule()
                    return (stream, publisher, streamTimeline.origin != nil)
                }
                guard let (encoder, client, started) = sink else { return }
                defer { client.stop() }
                do { try await encoder.finish() }
                catch LiveEncodingError.noVideo where !started {
                    // Canceling an incomplete negotiation intentionally produces no video.
                } catch {
                    client.stop()
                    try await finalStatistics(for: lease, stats: client.stats, encoder: encoder)
                    throw error
                }
                await client.finish()
                try await finalStatistics(for: lease, stats: client.stats, encoder: started ? encoder : nil)
            }
        }
    }

    /// Called after detaching outputs. This releases camera/display surfaces even while no window is visible.
    public func clearPreview() {
        queue.async { [self] in
            preview = nil
            visible = []
            program = LiveProgram()
            cameraEnabled = false
            hasAudio = false
            audioBus.monitor(false)
            mixer.reset()
            monitor = LiveMonitor()
            schedule()
        }
    }

    private func perform<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result(catching: work)) }
        }
    }

    private func schedule() {
        guard !gate.withLock({ $0.closed }) else { return }
        // The mixer has an independent clock. An empty desk needs no video lookups for its meters.
        let showing = !visible.isEmpty || (hasAudio && (program.current != nil || preview?.layers.isEmpty == false))
        let rate = hasOutput ? format.framesPerSecond : (showing ? 12 : 0)
        updateDisplay()
        guard rate != timerRate else { return }
        timer?.cancel()
        timer = nil
        timerRate = rate
        guard rate > 0 else {
            failures = 0
            compositor.reset()
            previewCompositor.reset()
            visible = []
            clearMonitorPictures()
            monitor.shownSources = []
            monitor.programBusy = false
            monitor.previewBusy = false
            updateDisplay()
            return
        }
        let clock = DispatchSource.makeTimerSource(queue: queue)
        clock.schedule(deadline: .now(), repeating: .nanoseconds(1_000_000_000 / rate), leeway: .milliseconds(1))
        clock.setEventHandler { [weak self] in self?.tick() }
        timer = clock
        clock.resume()
    }

    private func tick() {
        guard !gate.withLock({ $0.closed }) else { return }
        let images = frames(visible)
        // Date the retrieved images before variable GPU work. Admission is checked again
        // after composition, so a lookup or draw spanning Stop still cannot enter that sink.
        let now = Self.now
        guard !gate.withLock({ $0.closed }) else { return }
        validateApproval(images)
        let refresh = now - lastMonitorTime >= 1.0 / 15
        var rendered: LiveFrame?
        var busy = false
        var picture: MonitorPicture?
        program.settle(at: now)
        if let current = program.current, monitorVisible || hasOutput {
            // Always look up and validate inputs above. Every output and every dissolve gets
            // a fresh render. Only the inactive Program monitor can reuse the previous result.
            if !hasOutput, program.previous == nil {
                picture = MonitorPicture(current, format: format, images: images)
            }
            do {
                if let picture, picture == programPicture, let previous = monitor.program {
                    rendered = previous
                } else {
                    let frame = try compositor.render(current, sources: images, format: format,
                                                      previous: program.previous, progress: program.progress(at: now))
                    rendered = frame
                    publishFrame(frame, at: now)
                    monitor.renderedFrames += 1
                }
                failures = 0
                monitor.renderingFailed = false
            } catch LiveCompositorError.busy {
                // Count pressure now, even if a consumer never returns a surface. Clear the monitor
                // rather than presenting stale pixels after a source loss or a scene change.
                busy = true
                monitor.surfaceDrops += 1
            } catch {
                failures += 1
                monitor.renderingFailed = failures >= max(2, timerRate * 2)
            }
        }
        guard refresh else { return }
        lastMonitorTime = now
        programPicture = picture
        monitor.program = monitorVisible ? rendered : nil
        monitor.programBusy = busy
        monitor.previewBusy = false
        monitor.programScene = program.current
        monitor.programPreviousScene = program.previous
        monitor.previewScene = preview
        monitor.shownSources = Set(images.keys)
        monitor.format = format
        if !monitorVisible {
            monitor.preview = nil
        } else if preview == program.current && program.previous == nil {
            previewPicture = nil
            monitor.preview = rendered
            monitor.previewBusy = busy
        } else if let preview, !preview.layers.isEmpty {
            var thumbnail = format
            if format.width > 960 {
                thumbnail.width = 960
                thumbnail.height = max(90, Int(960.0 * Double(format.height) / Double(format.width)) / 2 * 2)
            }
            let picture = MonitorPicture(preview, format: thumbnail, images: images)
            if previewPicture != picture || monitor.preview == nil {
                previewPicture = picture
                do {
                    monitor.preview = try previewCompositor.render(preview, sources: images, format: thumbnail)
                } catch {
                    monitor.preview = nil
                    monitor.previewBusy = error as? LiveCompositorError == .busy
                }
            }
        } else {
            previewPicture = nil
            monitor.preview = nil
        }
        refreshStatistics(at: Self.now)
        updateDisplay(refreshed: true)
    }

    private static func programInputs(_ scene: LiveScene) -> Set<UUID> {
        Set(scene.layers.filter { $0.visible && $0.opacity > 0 }.map(\.sourceID))
    }

    /// Check the agreed picture through the first transmitted frame, including a missing source
    /// that silently returns. Hidden layers and private Preview never authorize a public input.
    private func validateApproval(_ images: [UUID: LiveFrame]) {
        guard let approval, let publisher else { return }
        if publisher.stats.hasEverSentVideo {
            self.approval = nil
            return
        }
        let available = Self.programInputs(approval.scene).intersection(images.keys)
        guard program.current != approval.scene || available != approval.sources else { return }
        gate.withLock { state in
            guard state.stream?.stop(at: Self.now) == true else { return }
            sourceChanged = true
            publisher.stop()
        }
        self.approval = nil
    }

    private func publishFrame(_ frame: LiveFrame, at now: Double) {
        // Server acceptance permits the first frame, independently of the operator's Live state.
        let ready = stream != nil && (streamTimeline.origin != nil || publisher?.stats.state == .publishing)
        var candidate = streamTimeline
        let streamTime = ready ? candidate.video(at: now) : nil
        // Polling consumes the publisher's rate-limited request. Do not spend it on a duplicate
        // timer slot, and never wait for the publisher while holding the admission gate.
        let requestKeyframe = streamTime != nil && publisher?.needsKeyframe == true
        let deliverCamera = gate.withLock { state in
            guard !state.closed else { return false }
            // Never rely on the tick's original timestamp. Retrieval and composition may have
            // spanned Stop. Check the current authorization at the point of each queue admission.
            if let movie, let lease = state.movie, lease.cutoff == nil, let time = movieTimeline.video(at: now) {
                movie.append(video: frame, at: time)
                if time == 0 && movieAudio {
                    audioBus.attach(lease, origin: now, append: movie.append(audio:at:))
                }
            }
            if let time = streamTime, let stream, let lease = state.stream, lease.cutoff == nil {
                streamTimeline = candidate
                if requestKeyframe { stream.requestKeyframe() }
                stream.append(video: frame, at: time)
                if time == 0 && streamAudio {
                    audioBus.attach(lease, origin: now, append: stream.append(audio:at:))
                }
            }
            return cameraEnabled
        }
        if deliverCamera { sendToCamera(frame) }
    }

    private func updateMovie(_ movie: LiveMovieRecorder, through end: Double, stopping: Bool) {
        monitor.movieFailed = movie.failed
        monitor.movieDuration = max(0, end - (movieTimeline.origin ?? end))
        let missed = stopping ? movieTimeline.missedBefore(end)
            : monitor.programBusy ? movieTimeline.missed(through: end) : movieTimeline.skipped
        monitor.writerDrops = movie.droppedFrames
        monitor.movieClock = movieTimeline
        monitor.movieDrops = monitor.writerDrops + missed
        monitor.movieSurfaceDrops = movie.surfaceDrops
    }

    private func refreshStatistics(at now: Double) {
        let cutoffs = gate.withLock { ($0.movie?.cutoff, $0.stream?.cutoff) }
        if let movie {
            updateMovie(movie, through: min(now, cutoffs.0 ?? now), stopping: cutoffs.0 != nil)
        }
        if let stream, let stats = publisher?.stats {
            let end = min(now, cutoffs.1 ?? now)
            updateTotals(stats: stats, encoder: stream, through: end, live: true, stopping: cutoffs.1 != nil)
        }
    }

    private func updateTotals(stats: LivePublishStats, encoder: LiveStreamEncoder?, through end: Double,
                              live: Bool, stopping: Bool) {
        monitor.streamClock = streamTimeline
        monitor.movieSurfaceDropsDuringStream = max(0, totalMovieSurfaceDrops - movieDropsAtStreamStart)
        monitor.audioClockDropMilliseconds = max(0, audioBus.droppedMilliseconds - audioDropBaseline)
        monitor.encoderDrops = encoder?.droppedFrames ?? 0
        let missed = stopping ? streamTimeline.missedBefore(end)
            : monitor.programBusy ? streamTimeline.missed(through: end) : streamTimeline.skipped
        monitor.missedFrames = live ? missed : max(monitor.missedFrames, missed)
        monitor.streamDuration = max(0, end - (streamTimeline.origin ?? end))
        if sourceChanged { monitor.streamFailure = .sourceChanged }
        else if encoder?.oversizedFrame == true { monitor.streamFailure = .oversizedFrame }
        else if encoder?.failed == true { monitor.streamFailure = .encoder }
        else { monitor.streamFailure = stats.failure }
        monitor.merge(stats, live: live)
    }

    /// A final network timeout can discard media after the last on-air poll. Merge only the
    /// matching attempt's counters. Keep its last real queue, throughput and ACK observations.
    private func finalStatistics(for lease: LiveOutputLease, stats: LivePublishStats,
                                 encoder: LiveStreamEncoder?) async throws {
        try await perform { [self] in
            guard monitor.streamAttemptID == lease.id, let end = lease.cutoff,
                  gate.withLock({ !$0.closed && $0.stream === lease }) else { return }
            updateTotals(stats: stats, encoder: encoder, through: end, live: false, stopping: true)
            updateDisplay()
        }
    }
}

private extension LiveTimeline {
    /// At cutoff the slot being rendered can no longer be submitted. Only count
    /// slots already missed before that slot, matching the next successful tick.
    func missedBefore(_ end: Double) -> Int { max(skipped, missed(through: end) - 1) }
}
