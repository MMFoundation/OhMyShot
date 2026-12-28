import CoreMedia
import CoreVideo
import Foundation
import Synchronization
import Testing
@testable import OMSLive

/// Generated pixels and a single controllable source lookup. No screen or capture device is opened.
final class LiveBoundarySource: Sendable {
    let programID = UUID()
    let previewID = UUID()
    let format = LiveFormat(width: 320, height: 180, framesPerSecond: 30, bitrateKbps: 650)
    private let red: LiveFrame
    private let blue: LiveFrame
    private let pause = Mutex<Set<UUID>?>(nil)
    private let entered = Mutex(false)
    private let resume = DispatchSemaphore(value: 0)
    let changed = Mutex(false)
    let missing = Mutex(false)

    init() throws {
        red = try Self.picture(0xffff_0000)
        blue = try Self.picture(0xff00_00ff)
    }

    var isWaiting: Bool { entered.withLock { $0 } }
    func pauseNextLookup(includePreview: Bool) {
        pause.withLock { $0 = includePreview ? [programID, previewID] : [programID] }
    }
    func release() { resume.signal() }

    func makeEngine(extraLayer: LiveLayer? = nil, camera: @escaping @Sendable (LiveFrame) -> Void = { _ in }) -> LiveEngine {
        let engine = LiveEngine(frames: frames, sendToCamera: camera)
        var scene = LiveScene(name: "Public")
        scene.layers = [LiveLayer(sourceID: programID)]
        if let extraLayer { scene.layers.append(extraLayer) }
        var preview = LiveScene(name: "Private")
        preview.layers = [LiveLayer(sourceID: previewID)]
        var program = LiveProgram()
        program.take(scene, duration: 0, at: LiveEngine.now)
        engine.update(preview: preview, program: program, format: format, hasAudio: true)
        return engine
    }

    private func frames(_ requested: Set<UUID>) -> [UUID: LiveFrame] {
        if pause.withLock({ keys in
            guard keys == requested else { return false }
            keys = nil
            return true
        }) {
            entered.withLock { $0 = true }
            _ = resume.wait(timeout: .now() + 4)
            entered.withLock { $0 = false }
        }
        var images: [UUID: LiveFrame] = [:]
        if requested.contains(previewID) { images[previewID] = blue }
        if requested.contains(programID) && !missing.withLock({ $0 }) {
            images[programID] = changed.withLock { $0 } ? blue : red
        }
        return images
    }

    static func picture(_ argb: UInt32) throws -> LiveFrame {
        let pool = try LiveCanvasPool(width: 160, height: 90)
        let pixels = try pool.take()
        try #require(CVPixelBufferLockBaseAddress(pixels, []) == kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(pixels, []) }
        let address = try #require(CVPixelBufferGetBaseAddress(pixels))
        address.assumingMemoryBound(to: UInt32.self).update(repeating: argb,
                                                            count: 90 * CVPixelBufferGetBytesPerRow(pixels) / 4)
        return LiveFrame(pixels)
    }

    static func until(_ ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(7)
        while !ready() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(3)) }
        try #require(ready())
    }
}

@Suite(.serialized)
struct LiveOutputBoundaryTests {
    private func destination() throws -> LiveDestination {
        let port = try PublisherInteropTests().loopbackPort()
        return try #require(LiveDestination("rtmp://127.0.0.1:\(port)/live"))
    }

    @Test func cancelBeforeCredentialReadReturnsAndIgnoreItsLateStop() async throws {
        let source = try LiveBoundarySource()
        let engine = source.makeEngine()
        defer { engine.stopForPrivacy() }
        let canceled = LiveStreamAttempt(requiredSourceIDs: [source.programID])
        let next = LiveStreamAttempt(requiredSourceIDs: [source.programID])
        let address = try destination()
        engine.requestStopStreaming(attempt: canceled)
        await #expect(throws: CancellationError.self) {
            try await engine.publish(to: address, key: "test", audio: false, attempt: canceled)
        }
        try await engine.publish(to: address, key: "test", audio: false, attempt: next)
        let oldDesk = LiveEngine { _ in [:] }
        oldDesk.requestStopStreaming(attempt: next)
        #expect(next.lease.cutoff == nil)
        engine.requestStopStreaming(attempt: canceled)
        try await engine.stopStreaming(attempt: canceled)
        let status = engine.snapshot
        #expect(status.streamAttemptID == next.id)
        #expect(status.connection != .idle && !status.hasSentVideo && !status.streamAccepted)
        async let one: Void = engine.stopStreaming(attempt: next)
        async let two: Void = engine.stopStreaming(attempt: next)
        _ = try await (one, two)
        #expect(engine.snapshot.connection == .idle)
        await #expect(throws: CancellationError.self) {
            try await engine.publish(to: address, key: "test", audio: false, attempt: next)
        }
    }

    @Test func cancellationDuringFinalSourceLookupForbidsAttachment() async throws {
        let source = try LiveBoundarySource()
        let engine = source.makeEngine()
        defer { source.release(); engine.stopForPrivacy() }
        let attempt = LiveStreamAttempt(requiredSourceIDs: [source.programID])
        let address = try destination()
        // Regular ticks ask for both images. Only the final approval checks Program by itself.
        source.pauseNextLookup(includePreview: false)
        let job = Task { try await engine.publish(to: address, key: "test", audio: true, attempt: attempt) }
        try await LiveBoundarySource.until { source.isWaiting }
        engine.requestStopStreaming(attempt: attempt)
        source.release()
        await #expect(throws: CancellationError.self) { try await job.value }
        try await engine.stopStreaming(attempt: attempt)
        #expect(engine.snapshot.streamAttemptID == nil && engine.snapshot.connection == .idle)
    }

    @Test func missingSourceBlocksAttachmentAndLossBeforeFirstPictureEndsTheAttempt() async throws {
        let source = try LiveBoundarySource()
        let engine = source.makeEngine()
        defer { engine.stopForPrivacy() }
        let address = try destination()
        source.missing.withLock { $0 = true }
        await #expect(throws: LiveEngineError.sourceChanged) {
            let attempt = LiveStreamAttempt(requiredSourceIDs: [source.programID])
            try await engine.publish(to: address, key: "test", audio: false, attempt: attempt)
        }
        source.missing.withLock { $0 = false }
        let attempt = LiveStreamAttempt(requiredSourceIDs: [source.programID])
        try await engine.publish(to: address, key: "test", audio: false, attempt: attempt)
        source.missing.withLock { $0 = true }
        try await LiveBoundarySource.until { engine.snapshot.streamFailure == .sourceChanged }
        #expect(engine.snapshot.streamFailed && !engine.snapshot.hasSentVideo)
        try await engine.stopStreaming(attempt: attempt)
    }

    @Test func extraVisibleSourceRequiresFreshApprovalButHiddenAndPrivateLayersDoNot() async throws {
        let source = try LiveBoundarySource()
        let address = try destination()
        var extra = LiveLayer(sourceID: source.previewID)
        let changed = source.makeEngine(extraLayer: extra)
        defer { changed.stopForPrivacy() }
        await #expect(throws: LiveEngineError.sourceChanged) {
            try await changed.publish(to: address, key: "test", audio: false,
                                      attempt: LiveStreamAttempt(requiredSourceIDs: [source.programID]))
        }
        extra.visible = false
        let hidden = source.makeEngine(extraLayer: extra)
        defer { hidden.stopForPrivacy() }
        try await hidden.publish(to: address, key: "test", audio: false,
                                 attempt: LiveStreamAttempt(requiredSourceIDs: [source.programID]))
        try await hidden.stopStreaming()
        #expect(!hidden.snapshot.streamFailed)
    }

    @Test func stopBeforeFirstMoviePictureCannotCaptureAFreshFrame() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "Empty-\(UUID()).mov")
        defer { try? FileManager.default.removeItem(at: file) }
        let entered = Mutex(false)
        let resume = DispatchSemaphore(value: 0)
        let engine = LiveEngine { _ in
            let first = entered.withLock { flag in
                defer { flag = true }
                return !flag
            }
            if first { _ = resume.wait(timeout: .now() + 4) }
            return [:]
        }
        defer { resume.signal(); engine.stopForPrivacy() }
        // An empty canvas has no preview timer. Recording schedules the first lookup.
        let scene = LiveScene(name: "Black")
        var program = LiveProgram()
        program.take(scene, duration: 0, at: LiveEngine.now)
        engine.update(preview: scene, program: program, format: LiveFormat(width: 320, height: 180), hasAudio: false)
        try await engine.record(to: file, audio: false)
        try await LiveBoundarySource.until { entered.withLock { $0 } }
        engine.requestStopRecording()
        resume.signal()
        await #expect(throws: LiveEncodingError.noVideo) { try await engine.stopRecording() }
    }

    @Test func blockingVideoCannotConcealServerClosure() async throws {
        let receiver = try RTMPCreditReceiver(window: nil)
        defer { receiver.stop() }
        let url = try await receiver.listen()
        let destination = try #require(LiveDestination(url.absoluteString))
        let source = try LiveBoundarySource()
        let engine = source.makeEngine()
        defer { source.release(); engine.stopForPrivacy() }
        try await engine.publish(to: destination, key: "fixture", audio: true)
        try await LiveBoundarySource.until { engine.snapshot.hasSentVideo && engine.snapshot.streamDuration > 0.3 }
        source.pauseNextLookup(includePreview: true)
        try await LiveBoundarySource.until { source.isWaiting }
        receiver.sendStatus("NetConnection.Connect.Closed")
        try await LiveBoundarySource.until { receiver.stats.closed == 1 }
        let status = engine.snapshot
        #expect(source.isWaiting)
        #expect(status.connection == .failed && status.streamFailure == .serverClosed)
        #expect(status.streamFailed && !status.hasSentVideo && status.hasEverSentVideo)
        source.release()
        try await engine.stopStreaming()
    }

    @Test func lateAudioIsClippedToTheFirstRequestAndTheOtherOutputKeepsRunning() async throws {
        let bus = LiveAudioBus()
        defer { bus.stopForPrivacy() }
        let stream = LiveOutputLease(.stream)
        let movie = LiveOutputLease(.movie)
        let sent = Mutex([Float]())
        let saved = Mutex([Float]())
        let origin = LiveEngine.now
        bus.attach(stream, origin: origin) { block, _ in sent.withLock { $0.append(contentsOf: block.samples) } }
        bus.attach(movie, origin: origin) { block, _ in saved.withLock { $0.append(contentsOf: block.samples) } }
        try await Task.sleep(for: .milliseconds(180))
        let end = LiveEngine.now
        #expect(stream.stop(at: end))
        #expect(!stream.stop(at: end + 1))
        async let stopped: Void = bus.detach(stream)
        try await Task.sleep(for: .milliseconds(25))
        // One late packet spans Stop. Only the second 20 ms carry the post-cutoff marker.
        let signal = Array(repeating: Float(0.25), count: 1920) + Array(repeating: Float(0.75), count: 1920)
        bus.mixer.push(LivePCM(samples: signal, hostTime: end - 0.02), from: .microphone)
        await stopped
        movie.stop(at: LiveEngine.now)
        await bus.detach(movie)
        #expect(sent.withLock { $0.filter { $0 == 0.25 }.count } == 1920)
        #expect(sent.withLock { !$0.contains(0.75) })
        #expect(saved.withLock { $0.filter { $0 == 0.75 }.count } == 1920)
    }

    @Test func movieSurfacesAreIndependentBoundedAndColorMatched() throws {
        let picture = try LiveBoundarySource.picture(0xffff_0000)
        let pool = try LiveMovieSurfaces(format: LiveFormat(width: 160, height: 90))
        var held: [CVPixelBuffer] = []
        for _ in 0..<LiveMovieSurfaces.limit { held.append(try #require(try pool.copy(picture.buffer))) }
        #expect(try pool.copy(picture.buffer) == nil)
        held.removeLast()
        let video = try #require(try pool.copy(picture.buffer))
        #expect(CVPixelBufferGetPixelFormatType(video) == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        #expect(CVPixelBufferGetPixelFormatType(picture.buffer) == kCVPixelFormatType_32BGRA)
        #expect(CVBufferCopyAttachment(video, kCVImageBufferTransferFunctionKey, nil) as? String ==
                kCVImageBufferTransferFunction_sRGB as String)
        #expect(CVBufferCopyAttachment(video, kCVImageBufferYCbCrMatrixKey, nil) as? String ==
                kCVImageBufferYCbCrMatrix_ITU_R_709_2 as String)
        try #require(CVPixelBufferLockBaseAddress(video, .readOnly) == kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(video, .readOnly) }
        let luma = try #require(CVPixelBufferGetBaseAddressOfPlane(video, 0)).assumingMemoryBound(to: UInt8.self)
        let chroma = try #require(CVPixelBufferGetBaseAddressOfPlane(video, 1)).assumingMemoryBound(to: UInt8.self)
        #expect(abs(Int(luma[0]) - 63) < 4 && abs(Int(chroma[0]) - 102) < 4 && abs(Int(chroma[1]) - 240) < 4)
    }

    @Test func slowSoftwareStreamKeepsFirstAndMostRecentPictureWithoutLosingAudio() async throws {
        var format = LiveFormat(width: 3840, height: 2160, framesPerSecond: 60, encoder: .software)
        #expect(format.prefersLatestStreamFrame)
        format.encoder = .hardware
        #expect(!format.prefersLatestStreamFrame)
        #expect(!LiveFormat(width: 2560, height: 1440, encoder: .software).prefersLatestStreamFrame)

        let target = BlockedVideoWorker()
        defer { target.release.signal() }
        let queue = LiveEncodingQueue(label: "test.live.latest", target: target,
                                      format: LiveFormat(width: 160, height: 90), audio: true, preferLatestVideo: true)
        let picture = try LiveBoundarySource.picture(0xffff_0000)
        queue.append(video: picture, at: 0)
        try await LiveBoundarySource.until { target.seen.withLock { !$0.isEmpty } }
        for index in 1...10 {
            queue.append(video: picture, at: Double(index) / 10)
            queue.append(audio: LivePCM(samples: [0.25, 0.25], hostTime: 0), at: Double(index) / 48_000)
        }
        // An older frame arriving late must not displace the newest pending frame.
        queue.append(video: picture, at: 0.25)
        target.release.signal()
        try await queue.finish()
        #expect(target.seen.withLock { $0 } == [0, 1])
        #expect(target.samples.withLock { $0 } == Array(1...10))
        #expect(queue.droppedFrames == 10 && !queue.failed)
    }

    @Test func pressureReportsOutstandingSlotsAndNeverReplaysRetainedPixels() async throws {
        let source = try LiveBoundarySource()
        let held = Mutex([LiveFrame]())
        let engine = source.makeEngine { frame in held.withLock { $0.append(frame) } }
        defer { engine.stopForPrivacy() }
        engine.setCameraEnabled(true)
        try await LiveBoundarySource.until { engine.snapshot.programBusy }
        let first = engine.snapshot.surfaceDrops
        source.missing.withLock { $0 = true }
        try await LiveBoundarySource.until { engine.snapshot.surfaceDrops > first + 2 }
        let monitor = engine.snapshot
        #expect(monitor.program == nil && monitor.programBusy && !monitor.renderingFailed)
        #expect(!monitor.shownSources.contains(source.programID))
        #expect(monitor.preview != nil && !monitor.previewBusy)
        engine.setCameraEnabled(false)
        held.withLock { $0.removeAll() }
        try await LiveBoundarySource.until { engine.snapshot.program != nil && !engine.snapshot.programBusy }
        var timeline = LiveTimeline(fps: 30)
        _ = timeline.video(at: 10)
        #expect(timeline.missed(through: 10.1) == 3)
        _ = timeline.video(at: 10.2)
        #expect(timeline.skipped == 5 && timeline.missed(through: 10.2) == 5)
    }

    @Test func audioClockBoundsCatchUpAndAccountsForDiscardedSamples() {
        var clock = LiveAudioClock()
        _ = clock.next(at: 0)
        var count = 0
        while let slice = clock.next(at: 0.82) { count += slice.frames }
        #expect(count == 33_600 && clock.skipped == 0)
        let afterPause = clock.next(at: 5.12)
        #expect(afterPause?.frames == 4_800 && clock.skipped == 201_600)
    }
}

private final class BlockedVideoWorker: LiveEncodingTarget {
    let seen = Mutex([Double]())
    let samples = Mutex([Int]())
    let release = DispatchSemaphore(value: 0)
    let failed = false

    func write(_ frame: LiveFrame, at time: CMTime) throws(LiveEncodingError) -> Bool {
        seen.withLock { $0.append(time.seconds) }
        if time == .zero { _ = release.wait(timeout: .now() + 4) }
        return true
    }

    func write(_ audio: ArraySlice<Float>, at index: Int64) throws(LiveEncodingError) {
        samples.withLock { $0.append(Int(index)) }
    }

    func close(_ completion: @escaping @Sendable (LiveEncodingError?) -> Void) { completion(nil) }
}

extension LiveOutputBoundaryTests {
    @Test(arguments: [false, true])
    func frozenSourceKeepsSeparateAudioAndVideoActivityAndFinalMissedCount(audio: Bool) async throws {
        let source = try LiveBoundarySource()
        let engine = source.makeEngine()
        defer { source.release(); engine.stopForPrivacy() }
        let receiver = try RTMPCreditReceiver(window: nil)
        defer { receiver.stop() }
        let server = try await receiver.listen()
        let destination = try #require(LiveDestination(server.absoluteString))
        try await engine.publish(to: destination, key: "fixture", audio: audio)
        try await LiveBoundarySource.until { engine.snapshot.isSendingVideo && engine.snapshot.streamDuration > 1.2 }
        source.pauseNextLookup(includePreview: true)
        try await LiveBoundarySource.until { source.isWaiting }
        let before = engine.snapshot
        try await Task.sleep(for: .milliseconds(1450))
        let frozen = engine.snapshot
        try #require(source.isWaiting)
        #expect(frozen.connection == .publishing && frozen.hasEverSentVideo && !frozen.isSendingVideo)
        #expect(frozen.programBusy && frozen.program == nil)
        #expect((frozen.lastVideoAgeMilliseconds ?? 0) > 1000)
        if audio {
            #expect((frozen.lastMediaAgeMilliseconds ?? Int.max) < 500 && frozen.kbps > 0)
        } else {
            #expect((frozen.lastMediaAgeMilliseconds ?? 0) > 1000 && frozen.kbps == 0)
        }
        #expect(frozen.streamDuration > before.streamDuration + 1)
        #expect(frozen.missedFrames >= before.missedFrames + 30)
        engine.requestStopStreaming()
        #expect(engine.snapshot.missedFrames >= frozen.missedFrames)
        source.release()
        try await engine.stopStreaming()
        #expect(engine.snapshot.missedFrames >= frozen.missedFrames)
        #expect(engine.snapshot.connection == .idle && !engine.snapshot.isSendingVideo)
    }
}
