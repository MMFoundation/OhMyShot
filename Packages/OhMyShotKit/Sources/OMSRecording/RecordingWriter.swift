import AVFoundation
import CoreMedia
import Foundation
import OMSCore
import OSLog
import Synchronization

/// Writes a recording's samples into a QuickTime movie, on the queue the stream delivers them on.
///
/// The actor's executor is that serial queue, so frames are appended where they arrive, with no hop
/// between threads per frame; the app's calls (pause, resume, finish) hop onto it. The movie is written in
/// fragments every two seconds, so a recording cut short by a crash is still readable up to the last one.
///
/// Times: samples carry the host clock's time. The movie starts at the first frame; pauses are cut out by
/// moving every later sample earlier by the paused time. The screen sends a frame only when something
/// changed, so the last frame is written again a frame before the end: the video lasts as long as the
/// recording did, whatever the other tracks do (ending the session alone stretches it only without audio).
///
/// Sound alone (no format): the movie has no picture, and starts at the first sound instead.
public actor RecordingWriter {
    public enum Track: Sendable {
        case systemAudio
        case microphone
    }

    public struct Statistics: Equatable, Sendable {
        public var framesWritten = 0
        /// Frames left out because the encoder was not ready for them.
        public var framesDropped = 0
        /// Frames that came while paused.
        public var framesWhilePaused = 0
        /// The last frame written once more before the end (1), when the screen stopped changing before it.
        public var framesRepeated = 0
        public var audioBuffersWritten = 0
        public var microphoneBuffersWritten = 0
        /// A requested input stalled during the take, even if it recovered before Stop.
        public var hadAudioInterruption = false
        /// Audio buffers left out: before the first frame, reaching into a pause, or with the encoder busy.
        public var audioBuffersDropped = 0
        /// The movie's length: from the first frame to the end, pauses left out.
        public var duration: CMTime = .zero
        /// Where the movie began on the host clock (its first frame), and the pauses cut out of it, so what
        /// happened while recording can be placed in the movie's time.
        public var start: CMTime?
        public var pauses: [CMTimeRange] = []
    }

    public enum WriterError: Error, Equatable {
        /// Stopped before the first frame arrived: there is nothing to keep.
        case noFrames
        case writerFailed(String)
    }

    /// Reported once when writing fails mid-recording so the session stops immediately instead of
    /// silently dropping every later frame.
    public struct Failure: Equatable, Sendable {
        public let message: String
        /// How much of the movie had been written before the failure, pauses left out.
        public let writtenDuration: CMTime

        public init(message: String, writtenDuration: CMTime) {
            self.message = message
            self.writtenDuration = writtenDuration
        }
    }

    private struct Pause {
        let start: CMTime
        var end: CMTime?
    }

    public nonisolated let url: URL
    /// How the picture is encoded; nil for sound alone.
    public nonisolated let format: RecordingFormat?
    private nonisolated let queue: DispatchSerialQueue
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
    private nonisolated let microphoneMute = Mutex(MicrophoneMute())

    /// Whether incoming microphone buffers are silenced live without stopping the stream.
    public nonisolated var isMicrophoneMuted: Bool {
        get { microphoneMute.withLock { $0.isMuted } }
        set { setMicrophoneMuted(newValue, at: CMClockGetTime(CMClockGetHostTimeClock())) }
    }

    nonisolated func setMicrophoneMuted(_ muted: Bool, at time: CMTime) {
        microphoneMute.withLock { $0.setMuted(muted, at: time) }
    }

    nonisolated func permitsMicrophone(at time: CMTime) -> Bool {
        microphoneMute.withLock { $0.permits(time) }
    }

    private let writer: AVAssetWriter
    private let video: AVAssetWriterInput?
    private let encoder: ScreenVideoEncoder?
    private let systemAudio: AVAssetWriterInput?
    private let microphone: AVAssetWriterInput?

    /// The first frame's time, where the movie starts.
    private var start: CMTime?
    /// A pause before the first sample sets a lower bound without shortening the movie.
    private var earliestStart: CMTime?
    /// Every pause so far, in host time; the last one is still going on while its end is nil.
    private var pauses: [Pause] = []
    /// Updated once per resume. Most samples arrive after the most recent completed pause.
    private var completedPauseDuration = CMTime.zero
    /// The newest frame written and its time in the movie.
    private var lastFrame: (sample: CMSampleBuffer, time: CMTime)?
    /// The newest frame that came during the current pause: what the screen shows when recording resumes.
    private var heldFrame: CMSampleBuffer?
    /// Where each audio track's last buffer ends in the movie, so none overlaps the one before it.
    private var audioEnds: [Track: CMTime] = [:]
    private var captionFeed: (track: Track, audio: AsyncStream<CaptionAudio>.Continuation)?

    /// Where the last sound written ends, for a movie of sound alone, whose length it is.
    private var soundEnd: CMTime?
    private var statistics = Statistics()
    private var isFinished = false
    private var stopTime: CMTime?
    private var reportedFailure: Failure?
    private var hasReportedFailure: Bool { reportedFailure != nil }
    private var onFirstFrame: (@Sendable (CMTime) -> Void)?
    private var onFailure: (@Sendable (Failure) -> Void)?

    /// Creates the movie at `url` (a `.mov`; anything there already is replaced), without a picture when `format` is
    /// nil. Samples are then appended on `queue`, the queue the stream delivers them on.
    public init(
        url: URL, format: RecordingFormat?, audio: RecordingAudio, queue: DispatchSerialQueue,
        onFirstFrame: (@Sendable (CMTime) -> Void)? = nil,
        onFailure: (@Sendable (Failure) -> Void)? = nil
    ) throws {
        try self.init(
            url: url, format: format, audio: audio, queue: queue, encodeScreenDirectly: false,
            onFirstFrame: onFirstFrame, onFailure: onFailure
        )
    }

    init(
        url: URL, format: RecordingFormat?, audio: RecordingAudio, queue: DispatchSerialQueue, encodeScreenDirectly: Bool,
        onFirstFrame: (@Sendable (CMTime) -> Void)? = nil,
        onFailure: (@Sendable (Failure) -> Void)? = nil
    ) throws {
        self.url = url
        self.format = format
        self.queue = queue
        self.onFirstFrame = onFirstFrame
        self.onFailure = onFailure
        try? FileManager.default.removeItem(at: url)
        writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        writer.movieFragmentInterval = CMTime(seconds: 2, preferredTimescale: 600)
        if let format {
            guard writer.canApply(outputSettings: format.videoSettings, forMediaType: .video) else {
                throw WriterError.writerFailed("video settings refused for \(format)")
            }
            // Prefer passthrough only when the hardware encoder accepts the
            // complete configuration. Fall back before starting the movie.
            let passthrough = encodeScreenDirectly ? AVAssetWriterInput(mediaType: .video, outputSettings: nil) : nil
            if let passthrough, writer.canAdd(passthrough), let direct = ScreenVideoEncoder(format: format, input: passthrough) {
                encoder = direct
                passthrough.expectsMediaDataInRealTime = true
                writer.add(passthrough)
                video = passthrough
            } else {
                encoder = nil
                let input = AVAssetWriterInput(mediaType: .video, outputSettings: format.videoSettings)
                input.expectsMediaDataInRealTime = true
                writer.add(input)
                video = input
            }
        } else {
            guard !audio.isEmpty else { throw WriterError.writerFailed("neither a picture nor sound to write") }
            encoder = nil
            video = nil
        }
        systemAudio = audio.system ? Self.addAudioInput(to: writer, channels: 2) : nil
        microphone = audio.microphone != nil ? Self.addAudioInput(to: writer, channels: 1) : nil
        guard writer.startWriting() else {
            throw WriterError.writerFailed(writer.error.map { "\($0)" } ?? "could not start writing")
        }
    }

    private static func addAudioInput(to writer: AVAssetWriter, channels: Int) -> AVAssetWriterInput {
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: RecordingAudio.settings(channels: channels))
        input.expectsMediaDataInRealTime = true
        writer.add(input)
        return input
    }

    public var isPaused: Bool {
        pauses.last.map { $0.end == nil } ?? false
    }

    public var currentStatistics: Statistics {
        var snapshot = statistics
        if !isFinished, video != nil { snapshot.duration = writtenDuration }
        return snapshot
    }

    /// Derive this when a client asks or the writer stops. A still frame may
    /// have to be extended when the session ends.
    private var writtenDuration: CMTime {
        guard let start, let last = lastFrame, let format else { return statistics.duration }
        return max(.zero, last.time - start + format.frameInterval)
    }

    public func setCallbacks(
        onFirstFrame: (@Sendable (CMTime) -> Void)? = nil,
        onFailure: (@Sendable (Failure) -> Void)? = nil
    ) {
        self.onFirstFrame = onFirstFrame
        self.onFailure = onFailure
    }

    /// Checks whether `AVAssetWriter` transitioned to `.failed` asynchronously (such as while flushing a
    /// fragment on a still screen) and fires `onFailure` once if so.
    public func checkHealth() {
        guard !isFinished, !hasReportedFailure else { return }
        _ = isWriting
    }

    private var isWriting: Bool {
        if let failure = encoder?.error {
            reportFailure(failure)
            return false
        }
        let status = writer.status
        if status == .failed { reportFailure() }
        return status == .writing
    }

    var usesDirectEncoder: Bool { encoder != nil }

    /// Whether the encoder would take a frame now, for tests that feed frames faster than a stream would.
    var isReadyForFrame: Bool {
        encoder?.isReady ?? video?.isReadyForMoreMediaData ?? false
    }

    /// Whether the encoder would take sound on `track` now, for tests that feed sound faster than a stream would.
    func isReady(for track: Track) -> Bool {
        input(for: track)?.isReadyForMoreMediaData ?? false
    }

    // MARK: Samples

    /// A stop can precede the stream's asynchronous shutdown by many samples.
    /// Late delivery of data captured before the stop remains valid.
    func stopAcceptingSamples(at time: CMTime, hadAudioInterruption: Bool = false) {
        guard stopTime == nil else { return }
        stopTime = time
        statistics.hadAudioInterruption = hadAudioInterruption
    }

    /// Appends a frame that has new content. Frames during a pause are held back, the newest written when
    /// recording resumes.
    public func appendFrame(_ sample: CMSampleBuffer) {
        guard !isFinished, !hasReportedFailure, video != nil else { return }
        guard isWriting else { return }
        let time = sample.presentationTimeStamp
        guard time.isNumeric, stopTime.map({ time < $0 }) ?? true else { return }
        if isPaused, time >= pauses[pauses.count - 1].start {
            heldFrame = sample
            statistics.framesWhilePaused += 1
            return
        }
        guard let output = movieTime(of: time) else {
            // Taken during a pause that has ended since: the frame held back then stands for it.
            statistics.framesWhilePaused += 1
            return
        }
        if start == nil {
            writer.startSession(atSourceTime: time)
            start = time
            statistics.start = time
        }
        write(sample, at: output, retiming: !pauses.isEmpty && time != output)
    }

    /// Attach before the stream starts. Keep only a short backlog when the speech engine is busy.
    func captionAudio(for track: Track) -> AsyncStream<CaptionAudio> {
        finishCaptions()
        let (samples, audio) = AsyncStream<CaptionAudio>.makeStream(bufferingPolicy: .bufferingNewest(150))
        if !isFinished, input(for: track) != nil { captionFeed = (track, audio) } else { audio.finish() }
        return samples
    }

    func finishCaptions() {
        captionFeed?.audio.finish()
        captionFeed = nil
    }

    private func sendCaptionAudio(_ sample: CMSampleBuffer, track: Track, at time: CMTime) {
        guard let feed = captionFeed, feed.track == track, let packet = CaptionAudio(sample, time: time) else { return }
        if case .terminated = feed.audio.yield(packet) { captionFeed = nil }
    }

    /// Appends audio to its track. Only whole buffers between pauses are kept, so the track never overlaps
    /// itself once a pause is cut out. A buffer spanning Stop keeps only its complete pre-stop PCM frames.
    /// Audio before the first video frame is left out. Sound alone starts the movie with its first buffer.
    public func appendAudio(_ sample: CMSampleBuffer, to track: Track) {
        guard !isFinished, !hasReportedFailure, let input = input(for: track) else { return }
        guard isWriting else { return }
        let time = sample.presentationTimeStamp
        guard time.isNumeric, sample.duration.isNumeric, sample.duration > .zero,
              let sample = Self.audioPrefix(sample, before: stopTime),
              let output = movieTime(of: time, duration: sample.duration) else {
            statistics.audioBuffersDropped += 1
            return
        }
        let duration = sample.duration
        if video == nil, start == nil {
            writer.startSession(atSourceTime: time)
            start = time
            statistics.start = time
            onFirstFrame?(time)
        }
        guard let start, time >= start else {
            statistics.audioBuffersDropped += 1
            return
        }
        if let end = audioEnds[track], output < end - CMTime(value: 1, timescale: 1000) {
            statistics.audioBuffersDropped += 1
            return
        }
        guard input.isReadyForMoreMediaData else {
            statistics.audioBuffersDropped += 1
            return
        }
        let prepared: CMSampleBuffer?
        if track == .microphone, !permitsMicrophone(at: time) {
            prepared = Self.silenced(sample, at: output)
        } else {
            prepared = output == time ? sample : Self.retimed(sample, to: output)
        }
        guard let prepared else {
            statistics.audioBuffersDropped += 1
            return
        }
        if input.append(prepared) {
            // This is the post-mute, post-pause, stop-trimmed sample. Never hand raw microphone input to speech.
            if captionFeed != nil { sendCaptionAudio(prepared, track: track, at: output - start) }
            audioEnds[track] = output + duration
            if video == nil {
                let end = max(soundEnd ?? output, output + duration)
                soundEnd = end
                statistics.duration = end - start
            }
            switch track {
            case .systemAudio: statistics.audioBuffersWritten += 1
            case .microphone: statistics.microphoneBuffersWritten += 1
            }
        } else {
            Log.recording.error("Appending audio failed: \(String(describing: self.writer.error), privacy: .public)")
            reportFailure(writer.error.map { "\($0)" } ?? "appending audio failed")
        }
    }

    // MARK: Pausing

    /// Pauses at `time` (host clock): samples from then on are left out until `resume`.
    public func pause(at time: CMTime) {
        guard !isFinished, !isPaused else { return }
        pauses.append(Pause(start: time, end: nil))
    }

    /// Resumes at `time` (host clock). The newest frame that came while paused is written at once, so the
    /// movie shows the screen as it is now even when nothing changes after resuming.
    public func resume(at time: CMTime) {
        guard !isFinished, isPaused else { return }
        let pause = pauses[pauses.count - 1]
        let end = max(time, pause.start)
        let held = heldFrame
        heldFrame = nil
        guard start != nil else {
            // Paused before the first frame (or sound) arrived: the movie has not begun, so there is nothing to cut
            // out, and the frame held back begins it now.
            pauses.removeLast()
            earliestStart = end
            if let held, let first = Self.retimed(held, to: end) { appendFrame(first) }
            return
        }
        pauses[pauses.count - 1].end = end
        completedPauseDuration = completedPauseDuration + (end - pause.start)
        statistics.pauses.append(CMTimeRange(start: pause.start, end: end))
        if let held, let output = movieTime(of: end) {
            write(held, at: output, retiming: held.presentationTimeStamp != output)
        }
    }

    // MARK: Finishing

    /// Ends the movie at `time` (host clock), or where the current pause began, and closes the file.
    /// Throws `noFrames` when no frame ever came; the file is then removed.
    @discardableResult
    public func finish(at time: CMTime) async throws -> Statistics {
        guard !isFinished else { return statistics }
        finishCaptions()
        guard let video, let format else { return try await finishSound(at: time) }
        isFinished = true
        defer { encoder?.invalidate() }
        guard let start, let last = lastFrame else {
            if writer.status == .writing { writer.cancelWriting() }
            try? FileManager.default.removeItem(at: url)
            throw WriterError.noFrames
        }
        let endSource = pauses.last.flatMap { $0.end == nil ? $0.start : nil } ?? time
        // At least a frame's length after the last frame, which shows for that long.
        let interval = format.frameInterval
        let end = max(endSource - completedPauseDuration, last.time + interval)
        statistics.start = start
        statistics.pauses = pauses.map { pause in
            CMTimeRange(start: pause.start, end: pause.end ?? max(time, pause.start))
        }
        statistics.duration = writtenDuration
        guard !hasReportedFailure, writer.status == .writing else {
            throw WriterError.writerFailed(
                reportedFailure?.message ?? writer.error.map { "\($0)" } ?? "status \(writer.status.rawValue)"
            )
        }
        // The last frame again for the final frame's length, so the video reaches the end.
        let repeatTime = end - interval
        if let encoder {
            // The final picture reuses an already retained surface. It must
            // reach the end even when all live input slots are occupied.
            if repeatTime > last.time {
                guard encoder.append(last.sample, at: repeatTime, duration: interval) else {
                    throw WriterError.writerFailed(encoder.error ?? "Appending the last screen frame failed")
                }
                statistics.framesRepeated = 1
            }
            try await encoder.finish()
        } else if repeatTime > last.time, video.isReadyForMoreMediaData,
                  let repeated = Self.retimed(last.sample, to: repeatTime, duration: interval), video.append(repeated) {
            statistics.framesRepeated = 1
        }
        return try await complete(from: start, at: end)
    }

    /// Ends a movie of sound alone at `time` (host clock), or where the current pause began, and closes the file.
    /// Throws `noFrames` when no sound ever came; the file is then removed.
    private func finishSound(at time: CMTime) async throws -> Statistics {
        isFinished = true
        guard let start, let soundEnd else {
            if writer.status == .writing { writer.cancelWriting() }
            try? FileManager.default.removeItem(at: url)
            throw WriterError.noFrames
        }
        let endSource = pauses.last.flatMap { $0.end == nil ? $0.start : nil } ?? time
        // Never before the last sound written, which comes in on the stream a little after it is heard.
        let end = max(endSource - completedPauseDuration, soundEnd)
        statistics.start = start
        statistics.pauses = pauses.map { pause in
            CMTimeRange(start: pause.start, end: pause.end ?? max(time, pause.start))
        }
        guard !hasReportedFailure, writer.status == .writing else {
            statistics.duration = max(.zero, soundEnd - start)
            throw WriterError.writerFailed(
                reportedFailure?.message ?? writer.error.map { "\($0)" } ?? "status \(writer.status.rawValue)"
            )
        }
        return try await complete(from: start, at: end)
    }

    private func complete(from start: CMTime, at end: CMTime) async throws -> Statistics {
        writer.endSession(atSourceTime: end)
        video?.markAsFinished()
        systemAudio?.markAsFinished()
        microphone?.markAsFinished()
        await writer.finishWriting()
        statistics.duration = end - start
        guard writer.status == .completed else {
            throw WriterError.writerFailed(writer.error.map { "\($0)" } ?? "status \(writer.status.rawValue)")
        }
        return statistics
    }

    /// Abandons the movie and removes its file.
    public func cancel() {
        finishCaptions()
        guard !isFinished else { return }
        statistics.duration = writtenDuration
        encoder?.invalidate()
        isFinished = true
        if writer.status == .writing { writer.cancelWriting() }
        try? FileManager.default.removeItem(at: url)
    }

    // MARK: Private

    private func input(for track: Track) -> AVAssetWriterInput? {
        switch track {
        case .systemAudio: systemAudio
        case .microphone: microphone
        }
    }

    private func write(_ sample: CMSampleBuffer, at time: CMTime, retiming: Bool) {
        guard let video else { return }
        // Times must keep increasing, or the writer fails the whole movie.
        if let last = lastFrame?.time, time <= last {
            statistics.framesDropped += 1
            return
        }
        guard isReadyForFrame else {
            statistics.framesDropped += 1
            return
        }
        let appended: Bool
        if let encoder {
            appended = encoder.append(sample, at: time)
        } else {
            guard let retimed = retiming ? Self.retimed(sample, to: time) : sample else { return }
            appended = video.append(retimed)
        }
        if appended {
            let wasFirst = lastFrame == nil
            lastFrame = (sample, time)
            statistics.framesWritten += 1
            if wasFirst, let start { onFirstFrame?(start) }
        } else {
            Log.recording.error("Appending a frame failed: \(String(describing: self.writer.error), privacy: .public)")
            reportFailure(encoder?.error ?? writer.error.map { "\($0)" } ?? "appending a video frame failed")
        }
    }

    private func reportFailure(_ detail: String? = nil) {
        guard !hasReportedFailure, !isFinished else { return }
        let message = detail ?? writer.error.map { "\($0)" } ?? "status \(writer.status.rawValue)"
        let failure = Failure(message: message, writtenDuration: writtenDuration)
        reportedFailure = failure
        Log.recording.error("Recording writer failed after \(failure.writtenDuration.seconds, format: .fixed(precision: 2), privacy: .public) s: \(message, privacy: .public)")
        onFailure?(failure)
    }

    /// The time a sample taken at `time` (host clock) has in the movie: earlier by every pause that ended
    /// before it. Nil if any part of the sample overlaps a pause.
    private func movieTime(of time: CMTime, duration: CMTime = .zero) -> CMTime? {
        if let earliestStart, time < earliestStart { return nil }
        guard let last = pauses.last else { return time }
        if time >= last.start {
            guard let end = last.end, time >= end else { return nil }
            return time - completedPauseDuration
        }
        // A delayed video frame or sound buffer may predate one or more pauses.
        var offset = CMTime.zero
        for pause in pauses {
            if time < pause.start {
                if pause.end == pause.start { continue }
                // The buffer may span an entire short pause, even with both endpoints outside it.
                if time + duration > pause.start { return nil }
                break
            }
            guard let end = pause.end, time >= end else { return nil }
            offset = offset + (end - pause.start)
        }
        return time - offset
    }

    /// A copy of `sample` presented at `time`, with its own duration unless another is given.
    static func retimed(_ sample: CMSampleBuffer, to time: CMTime, duration: CMTime? = nil) -> CMSampleBuffer? {
        if sample.numSamples > 1 {
            // PCM timing describes individual frames, while sample.duration is their sum.
            guard var timings = try? sample.sampleTimingInfos(), !timings.isEmpty else { return nil }
            let shift = time - sample.presentationTimeStamp
            for index in timings.indices {
                timings[index].presentationTimeStamp = timings[index].presentationTimeStamp + shift
                if timings[index].decodeTimeStamp.isNumeric {
                    timings[index].decodeTimeStamp = timings[index].decodeTimeStamp + shift
                }
            }
            return try? CMSampleBuffer(copying: sample, withNewTiming: timings)
        }
        var timing = CMSampleTimingInfo(duration: duration ?? sample.duration, presentationTimeStamp: time, decodeTimeStamp: .invalid)
        var copy: CMSampleBuffer?
        let status = CMSampleBufferCreateCopyWithNewTiming(
            allocator: nil, sampleBuffer: sample, sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleBufferOut: &copy
        )
        return status == noErr ? copy : nil
    }

    /// Stream shutdown may deliver one last packet that straddles Stop. Trim in host time before
    /// retiming for pauses or silencing a muted microphone. The usual path needs no copy.
    static func audioPrefix(_ sample: CMSampleBuffer, before stop: CMTime?) -> CMSampleBuffer? {
        guard let stop else { return sample }
        let time = sample.presentationTimeStamp
        guard time < stop else { return nil }
        guard time + sample.duration > stop else { return sample }
        guard let description = sample.formatDescription, let pcm = description.audioStreamBasicDescription,
              pcm.mFormatID == kAudioFormatLinearPCM, pcm.mFramesPerPacket == 1,
              let rate = CMTimeScale(exactly: pcm.mSampleRate), rate > 0 else { return nil }
        let frames = (stop - time).convertScale(rate, method: .roundTowardZero).value
        guard frames > 0, frames <= sample.numSamples else { return nil }
        let count = Int(frames)
        if pcm.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0 {
            return try? CMSampleBuffer(copying: sample, forRange: 0..<count)
        }
        // Core Media's range copy cannot slice planar audio. Shorten each plane independently.
        guard pcm.mBytesPerFrame > 0, frames <= UInt32.max / pcm.mBytesPerFrame else { return nil }
        let bytes = UInt32(frames) * pcm.mBytesPerFrame
        return try? sample.withAudioBufferList { buffers, _ -> CMSampleBuffer? in
            for index in buffers.indices {
                guard buffers[index].mDataByteSize >= bytes else { return nil }
                buffers[index].mDataByteSize = bytes
            }
            let timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: rate), presentationTimeStamp: time, decodeTimeStamp: .invalid)
            let prefix = try CMSampleBuffer(dataBuffer: nil, formatDescription: description, numSamples: count, sampleTimings: [timing], sampleSizes: [])
            try prefix.setDataBuffer(fromAudioBufferList: buffers.unsafePointer)
            return prefix
        }
    }

    /// A zeroed linear-PCM copy of `sample` presented at `time`, keeping audio track timing continuous while muted.
    static func silenced(_ sample: CMSampleBuffer, at time: CMTime) -> CMSampleBuffer? {
        guard
            let description = sample.formatDescription,
            let asbd = description.audioStreamBasicDescription,
            asbd.mFormatID == kAudioFormatLinearPCM,
            let sourceBlock = CMSampleBufferGetDataBuffer(sample)
        else { return nil }
        let length = CMBlockBufferGetDataLength(sourceBlock)
        let sampleCount = CMSampleBufferGetNumSamples(sample)
        guard length > 0, sampleCount > 0 else { return nil }
        var block: CMBlockBuffer?
        let allocStatus = CMBlockBufferCreateWithMemoryBlock(
            allocator: nil, memoryBlock: nil, blockLength: length, blockAllocator: nil, customBlockSource: nil,
            offsetToData: 0, dataLength: length, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block
        )
        guard allocStatus == kCMBlockBufferNoErr, let block else { return nil }
        guard CMBlockBufferFillDataBytes(with: 0, blockBuffer: block, offsetIntoDestination: 0, dataLength: length) == kCMBlockBufferNoErr else {
            return nil
        }
        var silent: CMSampleBuffer?
        let status = CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil, dataBuffer: block, formatDescription: description, sampleCount: sampleCount,
            presentationTimeStamp: time, packetDescriptions: nil, sampleBufferOut: &silent
        )
        return status == noErr ? silent : nil
    }
}
