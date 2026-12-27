import CoreMedia
import Foundation
import Synchronization

public enum LiveEngineError: Error {
    case noProgram, alreadyRunning, missingDestination
}

public struct LiveMonitor: Sendable {
    public fileprivate(set) var preview: LiveFrame?
    public fileprivate(set) var program: LiveFrame?
    public fileprivate(set) var previewScene: LiveScene?
    public fileprivate(set) var programScene: LiveScene?
    public fileprivate(set) var shownSources: Set<UUID> = []
    public fileprivate(set) var format: LiveFormat?
    public fileprivate(set) var renderedFrames = 0
    public fileprivate(set) var missedFrames = 0
    public fileprivate(set) var networkDrops = 0
    public fileprivate(set) var encoderDrops = 0
    public fileprivate(set) var movieDrops = 0
    public fileprivate(set) var kbps = 0
    public fileprivate(set) var reconnects = 0
    public fileprivate(set) var connection: LivePublishState = .idle
    public fileprivate(set) var streamDuration: Double = 0
    public fileprivate(set) var movieDuration: Double = 0
    public fileprivate(set) var movieFailed = false
    public fileprivate(set) var streamFailed = false
    public fileprivate(set) var renderingFailed = false

    public init() {}
}

/// A single serial clock renders the public canvas once. Each sink owns its epoch, bounded queues and failure
/// state. Finalizing a file or negotiating a connection must never hold up the other output.
public final class LiveEngine: @unchecked Sendable {
    public let mixer = LiveMixer()
    private let queue = DispatchQueue(label: "OhMyShot.Live.Render", qos: .userInitiated)
    private let frames: @Sendable (Set<UUID>) -> [UUID: LiveFrame]
    private let sendToCamera: @Sendable (LiveFrame) -> Void
    private struct Gate {
        var closed = false
        var publisher: LivePublisher?
    }

    // A lock or session change must be able to cut the network even if the render queue is busy.
    private let gate = Mutex(Gate())
    private let displayLock = NSLock()
    private var display = LiveMonitor()

    // Only accessed on queue, including timer callbacks. One retained frame per monitor bounds UI backpressure.
    private var timer: DispatchSourceTimer?
    private var timerRate = 0
    private var format = LiveFormat()
    private var preview: LiveScene?
    private var program = LiveProgram()
    private var hasAudio = false
    private var cameraEnabled = false
    private var audioClock = LiveAudioClock()
    private var movieStarting = false
    private var streamStarting = false
    private var streamCutoff: Double?
    private var streamAudio = false
    private var movie: LiveMovieRecorder?
    private var movieCutoff: Double?
    private var movieAudio = false
    private var movieTimeline = LiveTimeline(fps: 30)
    private var stream: LiveStreamEncoder?
    private var streamTimeline = LiveTimeline(fps: 30)
    private var publisher: LivePublisher?
    private var networkRate = LiveBitrate()
    private var monitor = LiveMonitor()
    private var lastMonitorTime = -Double.infinity
    private var failures = 0
    private let compositor = LiveCompositor()
    private let previewCompositor = LiveCompositor()
    private var visible: Set<UUID> = []

    public init(frames: @escaping @Sendable (Set<UUID>) -> [UUID: LiveFrame],
                sendToCamera: @escaping @Sendable (LiveFrame) -> Void = { _ in }) {
        self.frames = frames
        self.sendToCamera = sendToCamera
    }

    public static var now: Double { CMClockGetTime(CMClockGetHostTimeClock()).seconds }
    public var snapshot: LiveMonitor { displayLock.withLock { display } }

    public func update(preview: LiveScene, program: LiveProgram, format: LiveFormat, hasAudio: Bool,
                       connected: Set<UUID>? = nil, applied: (@Sendable () -> Void)? = nil) {
        queue.async { [self] in
            guard format.isValid else { return }
            if movie == nil && stream == nil && !movieStarting && !streamStarting && !cameraEnabled { self.format = format }
            self.preview = preview
            self.program = program
            self.hasAudio = hasAudio
            visible = program.visibleSources(preview: preview)
            if let connected { visible.formIntersection(connected) }
            schedule()
            applied?()
        }
    }

    /// Opening a slow volume or initializing an encoder runs outside the render queue. Before attaching any
    /// output, recheck the same program is still selected and that the desk didn't close while we waited.
    private func reserve(recording: Bool) async throws -> (LiveFormat, LiveScene) {
        try await perform { [self] in
            guard let current = program.current, !gate.withLock({ $0.closed }) else { throw LiveEngineError.noProgram }
            if recording {
                guard movie == nil, !movieStarting else { throw LiveEngineError.alreadyRunning }
                movieStarting = true
            } else {
                guard stream == nil, !streamStarting else { throw LiveEngineError.alreadyRunning }
                streamStarting = true
            }
            return (format, current)
        }
    }

    public func record(to url: URL, audio: Bool) async throws {
        let (settings, scene) = try await reserve(recording: true)
        do {
            let writer = try await Task.detached(priority: .userInitiated) {
                try LiveMovieRecorder(url: url, format: settings, audio: audio)
            }.value
            do {
                try Task.checkCancellation()
                try await perform { [self] in
                    guard program.current == scene, !gate.withLock({ $0.closed }) else { throw CancellationError() }
                    movie = writer
                    movieStarting = false
                    movieCutoff = nil
                    movieAudio = audio
                    movieTimeline = LiveTimeline(fps: settings.framesPerSecond)
                    monitor.movieFailed = false
                    monitor.movieDuration = 0
                    monitor.movieDrops = 0
                    schedule()
                }
            } catch {
                try? await writer.finish()
                throw error
            }
        } catch {
            queue.async { [self] in movieStarting = false }
            throw error
        }
    }

    public func publish(to destination: LiveDestination, key: String, audio: Bool) async throws {
        try LivePublisher.validate(server: destination.server, key: key)
        let (settings, scene) = try await reserve(recording: false)
        let client = LivePublisher()
        do {
            let encoder = try await Task.detached(priority: .userInitiated) {
                try LiveStreamEncoder(format: settings, audio: audio) { packet in client.send(packet) }
            }.value
            do {
                try Task.checkCancellation()
                try await perform { [self] in
                    guard program.current == scene else { throw CancellationError() }
                    try gate.withLock { state in
                        guard !state.closed else { throw CancellationError() }
                        try client.start(server: destination.server, key: key)
                        state.publisher = client
                    }
                    stream = encoder
                    publisher = client
                    streamStarting = false
                    streamAudio = audio
                    streamCutoff = nil
                    streamTimeline = LiveTimeline(fps: settings.framesPerSecond)
                    networkRate = LiveBitrate()
                    monitor.streamFailed = false
                    monitor.streamDuration = 0
                    monitor.connection = .connecting
                    monitor.networkDrops = 0
                    monitor.encoderDrops = 0
                    monitor.missedFrames = 0
                    schedule()
                }
            } catch {
                try? await encoder.finish()
                throw error
            }
        } catch {
            client.stop()
            queue.async { [self] in streamStarting = false }
            throw error
        }
    }

    /// Terminal. No new output may start until a fresh window is opened.
    public func stopForPrivacy() {
        let instant = Self.now
        gate.withLock { state in
            state.closed = true
            state.publisher?.stop()
            state.publisher = nil
        }
        queue.async { [self] in
            cameraEnabled = false
            if movie != nil && movieCutoff == nil { movieCutoff = instant }
            if stream != nil && streamCutoff == nil { streamCutoff = instant }
            timer?.cancel()
            timer = nil
            timerRate = 0
            monitor = LiveMonitor()
            displayLock.withLock { display = LiveMonitor() }
            compositor.reset()
            previewCompositor.reset()
        }
    }

    public func setCameraEnabled(_ enabled: Bool) {
        queue.async { [self] in
            cameraEnabled = enabled && program.current != nil
            schedule()
        }
    }

    public func stopRecording() async throws {
        let pending: (LiveMovieRecorder, Double, Bool)? = try await perform { [self] in
            guard let movie else { return nil }
            if movieTimeline.origin == nil { tick(at: Self.now) }
            let end = movieCutoff ?? Self.now
            movieCutoff = end
            return (movie, end, movieAudio)
        }
        guard let (writer, end, audio) = pending else { return }
        if audio {
            // A microphone callback can arrive after Stop for audio captured before it. Keep rendering
            // the other sinks and clip the file at the user's original stop time, even during Quit.
            await withCheckedContinuation { reply in
                queue.asyncAfter(deadline: .now() + LiveAudioClock.delay) { reply.resume() }
            }
        }
        try await perform { [self] in
            guard movie === writer else { return }
            if audio { mix(through: end, draining: true) }
            movie = nil
            movieCutoff = nil
            schedule()
        }
        try await writer.finish()
    }

    public func stopStreaming() async throws {
        let pending: (LiveStreamEncoder, LivePublisher, Double, Bool, Bool)? = try await perform { [self] in
            guard let stream, let publisher else { return nil }
            let end = streamCutoff ?? Self.now
            streamCutoff = end
            let started = streamTimeline.origin != nil
            if !started { publisher.stop() }
            return (stream, publisher, end, started && streamAudio && !gate.withLock { $0.closed }, started)
        }
        guard let (encoder, client, end, audio, started) = pending else { return }
        if audio {
            await withCheckedContinuation { reply in
                queue.asyncAfter(deadline: .now() + LiveAudioClock.delay) { reply.resume() }
            }
        }
        try await perform { [self] in
            guard stream === encoder else { return }
            if audio { mix(through: end, draining: true) }
            stream = nil
            publisher = nil
            streamCutoff = nil
            monitor.connection = .idle
            monitor.kbps = 0
            schedule()
        }
        defer {
            client.stop()
            gate.withLock { if $0.publisher === client { $0.publisher = nil } }
        }
        do { try await encoder.finish() }
        catch LiveEncodingError.noVideo where !started { return }
        await client.finish()
    }

    /// Called after detaching outputs. This releases camera/display surfaces even while no window is visible.
    public func clearPreview() {
        queue.async { [self] in
            preview = nil
            visible = []
            program = LiveProgram()
            cameraEnabled = false
            hasAudio = false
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
        let active = movie != nil || stream != nil || cameraEnabled
        let showing = !visible.isEmpty || hasAudio
        let rate = active ? format.framesPerSecond : (showing ? 12 : 0)
        displayLock.withLock { display = monitor }
        guard rate != timerRate else { return }
        timer?.cancel()
        timer = nil
        timerRate = rate
        guard rate > 0 else {
            audioClock = LiveAudioClock()
            failures = 0
            compositor.reset()
            previewCompositor.reset()
            visible = []
            monitor.preview = nil
            monitor.program = nil
            displayLock.withLock { display = monitor }
            return
        }
        let clock = DispatchSource.makeTimerSource(queue: queue)
        clock.schedule(deadline: .now(), repeating: .nanoseconds(1_000_000_000 / rate), leeway: .milliseconds(1))
        clock.setEventHandler { [weak self] in self?.tick(at: Self.now) }
        timer = clock
        clock.resume()
    }

    private func tick(at now: Double) {
        guard !gate.withLock({ $0.closed }) else { return }
        let images = frames(visible)
        let refresh = now - lastMonitorTime >= 1.0 / 15
        var rendered: LiveFrame?
        if let current = program.current {
            program.settle(at: now)
            do {
                let frame = try compositor.render(current, sources: images, format: format,
                                                  previous: program.previous, progress: program.progress(at: now))
                rendered = frame
                publishFrame(frame, at: now)
                failures = 0
                monitor.renderingFailed = false
                monitor.renderedFrames += 1
            } catch LiveCompositorError.busy {
                // Backpressure is transient. LiveTimeline counts the missed slot on the next good frame.
                // Never stop otherwise healthy outputs because a downstream consumer held extra surfaces.
            } catch {
                failures += 1
                monitor.renderingFailed = failures >= max(2, timerRate * 2)
            }
        }
        mix(through: now)
        guard refresh else { return }
        lastMonitorTime = now
        monitor.program = rendered
        monitor.programScene = program.current
        monitor.previewScene = preview
        monitor.shownSources = Set(images.keys)
        monitor.format = format
        if preview == program.current && program.previous == nil {
            monitor.preview = rendered
        } else if let preview, !preview.layers.isEmpty {
            var thumbnail = format
            if format.width > 960 {
                thumbnail.width = 960
                thumbnail.height = max(90, Int(960.0 * Double(format.height) / Double(format.width)) / 2 * 2)
            }
            monitor.preview = try? previewCompositor.render(preview, sources: images, format: thumbnail)
        } else {
            monitor.preview = nil
        }
        refreshStatistics(at: now)
        displayLock.withLock { display = monitor }
    }

    private func publishFrame(_ frame: LiveFrame, at now: Double) {
        guard !gate.withLock({ $0.closed }) else { return }
        if let movie, movieCutoff == nil, let time = movieTimeline.video(at: now) { movie.append(video: frame, at: time) }
        if let stream, streamCutoff == nil, streamTimeline.origin != nil || publisher?.stats.state == .publishing,
           let time = streamTimeline.video(at: now) { stream.append(video: frame, at: time) }
        if cameraEnabled { sendToCamera(frame) }
    }

    private func mix(through now: Double, draining: Bool = false) {
        while let slice = audioClock.next(at: now, draining: draining) {
            if hasAudio || movie != nil || stream != nil {
                publishAudio(mixer.render(hostTime: slice.time, frames: slice.frames))
            }
        }
    }

    private func publishAudio(_ audio: LivePCM) {
        if let movie, let (block, time) = movieTimeline.audio(audio, until: movieCutoff) { movie.append(audio: block, at: time) }
        if let stream, let (block, time) = streamTimeline.audio(audio, until: streamCutoff) { stream.append(audio: block, at: time) }
    }

    private func refreshStatistics(at now: Double) {
        if let movie {
            monitor.movieFailed = movie.failed
            monitor.movieDuration = now - (movieTimeline.origin ?? now)
            monitor.movieDrops = movie.droppedFrames + movieTimeline.skipped
        }
        if let stream, let stats = publisher?.stats {
            networkRate.measure(bytes: stats.bytesSent, now: now)
            monitor.connection = stats.state
            monitor.kbps = networkRate.kilobitsPerSecond
            monitor.networkDrops = stats.droppedFrames
            monitor.reconnects = stats.reconnects
            monitor.encoderDrops = stream.droppedFrames
            monitor.missedFrames = streamTimeline.skipped
            monitor.streamDuration = now - (streamTimeline.origin ?? now)
            monitor.streamFailed = stream.failed || stats.state == .failed || stats.state == .rejected
        }
    }
}
