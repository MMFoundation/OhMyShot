import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import OMSCore
import OSLog
import VideoToolbox

/// In-memory rolling hardware-encoded ring buffer for Instant Replay (15 seconds to 5 minutes, macOS 15+).
///
/// Video frames are hardware-encoded immediately via `VTCompressionSession` (H.264 or HEVC, real-time,
/// no B-frames, keyframe every 2 seconds) and stored as compact compressed `CMSampleBuffer`s. At most the
/// latest raw frame is kept for still-screen export; buffering never writes to SSD. Audio arrives as
/// Float32/Int16 PCM and is compacted into 16-bit interleaved PCM chunks (halving RAM usage) with instant,
/// stream-uninterrupted live microphone muting.
///
/// Saving snapshots only the requested GOP-aligned video and overlapping audio, then feeds the writer
/// on demand while live buffering continues.
public final class ReplayRingBuffer: @unchecked Sendable {
    public struct Stats: Equatable, Sendable {
        /// Approximate buffered duration currently available for export, clamped to `maxDuration`.
        public let bufferedSeconds: TimeInterval
        /// Configured maximum rolling window in seconds.
        public let maxDuration: TimeInterval
        /// Approximate RAM consumed by compressed video + audio samples in this ring.
        public let estimatedBytes: Int
        /// Number of compressed video frames currently retained.
        public let videoSampleCount: Int
        /// Whether at least one video frame has been captured.
        public let hasVideo: Bool
        /// The caller knows which tracks the stream requested. A quiet room
        /// still supplies audio chunks, unlike a disconnected microphone.
        public var microphoneStalled = false
        public var systemAudioStalled = false
    }

    public struct ExportOutcome: Equatable, Sendable {
        /// The `.mov` written by the export.
        public let url: URL
        /// Exact audio tracks written into the file, in track order, for `RecordingFinisher`.
        public let audioTracks: [RecordingWriter.Track]
        /// Duration of the exported clip in seconds.
        public let duration: TimeInterval
        /// An included track stopped producing samples, then resumed within this clip.
        public private(set) var hadAudioInterruption = false
    }

    public enum ExportError: Error, Equatable {
        case noFrames
        case encoderUnavailable(OSStatus)
        case writerFailed(String)
    }

    struct VideoEntry {
        let sample: CMSampleBuffer
        let pts: CMTime
        let isKeyFrame: Bool
        let byteCount: Int
    }

    struct AudioChunk {
        let pts: CMTime
        let end: CMTime
        let frameCount: Int
        let sampleRate: Double
        let channels: Int
        let data: Data

        init(pts: CMTime, duration: CMTime, frameCount: Int, sampleRate: Double, channels: Int, data: Data) {
            self.pts = pts
            self.end = pts + duration
            self.frameCount = frameCount
            self.sampleRate = sampleRate
            self.channels = channels
            self.data = data
        }
    }

    private enum SnapshotVideo {
        case encoded([VideoEntry])
        case still(CVPixelBuffer)
    }

    private struct ExportSnapshot {
        let video: SnapshotVideo
        let baseTime: CMTime
        let duration: CMTime
        let systemAudio: [AudioChunk]
        let microphoneAudio: [AudioChunk]
        let hadAudioInterruption: Bool
    }

    /// Per-display compressed video budget. The newest GOP is always kept so the ring stays decodable.
    public static let defaultMaxVideoBytes = 512 * 1024 * 1024
    /// Extra seconds kept past `maxDuration` so the IDR keyframe just before the window start stays intact.
    private static let keyframeGraceSeconds: TimeInterval = 3.0

    public let format: RecordingFormat
    private let maxVideoBytes: Int
    private let lock = NSLock()

    // Protected by `lock`.
    private var maxDurationStorage: TimeInterval
    private var microphoneMute = MicrophoneMute()
    private var startedAt: CMTime?
    private var lastFramePTS: CMTime?
    private var lastPixelBuffer: CVPixelBuffer?
    private var latestSeconds = -TimeInterval.infinity
    private var video = VideoHistory()
    private var systemAudio = AudioHistory()
    private var microphoneAudio = AudioHistory()
    private var microphoneLevel: Float = 0
    private var consecutiveFailures = 0
    private var failureStatus: OSStatus?
    private var failureHandler: (@MainActor @Sendable (OSStatus) async -> Void)?
    private var closed = false

    // Serializes submissions with draining the encoder and taking a snapshot; callbacks only take `lock`.
    private let encodeLock = NSLock()
    private var compressionSession: VTCompressionSession?

    /// Creates a hardware-encoded ring buffer for `format` retaining up to `maxDuration` seconds.
    public init(
        format: RecordingFormat,
        maxDuration: TimeInterval,
        maxVideoBytes: Int = ReplayRingBuffer.defaultMaxVideoBytes
    ) throws {
        self.format = format
        self.maxDurationStorage = max(1, maxDuration)
        self.maxVideoBytes = max(4 * 1024 * 1024, maxVideoBytes)
        self.compressionSession = try Self.makeCompressionSession(for: format)
    }

    deinit {
        close()
    }

    var encoderFailure: OSStatus? { lock.withLock { failureStatus } }

    /// Installed before the capture stream submits its first frame.
    func observeEncoderFailure(_ handler: @escaping @MainActor @Sendable (OSStatus) async -> Void) {
        lock.withLock { failureHandler = handler }
    }

    /// Current maximum rolling window in seconds; may be updated live without restarting the stream.
    public var maxDuration: TimeInterval {
        get { lock.withLock { maxDurationStorage } }
        set {
            let clamped = max(1, newValue)
            lock.withLock {
                maxDurationStorage = clamped
                trimLocked()
            }
        }
    }

    /// Whether incoming microphone buffers are muted live without restarting the stream.
    public var isMicrophoneMuted: Bool {
        get { lock.withLock { microphoneMute.isMuted } }
        set { setMicrophoneMuted(newValue, at: CMClockGetTime(CMClockGetHostTimeClock())) }
    }

    func setMicrophoneMuted(_ muted: Bool, at time: CMTime) {
        lock.withLock {
            guard muted != microphoneMute.isMuted else { return }
            if muted {
                microphoneAudio.noteGap(until: time.seconds, listeningSince: microphoneMute.resumedAt?.seconds ?? startedAt?.seconds)
                microphoneLevel = 0
            }
            microphoneMute.setMuted(muted, at: time)
        }
    }

    /// Live buffer fill and memory statistics as of `now` (defaults to current host clock).
    public func stats(at now: CMTime = CMClockGetTime(CMClockGetHostTimeClock())) -> Stats {
        lock.withLock {
            let available: TimeInterval = if let start = video.samples.first?.pts ?? startedAt {
                min(max(0, now.seconds - start.seconds), maxDurationStorage)
            } else {
                0
            }
            let count = video.samples.count
            func stalled(_ audio: AudioHistory, resumedAt: Double? = nil) -> Bool {
                guard let startedAt else { return false }
                let last = max(startedAt.seconds, audio.latestEnd ?? 0, resumedAt ?? 0)
                return now.seconds - last >= AudioWatch.stallAfter
            }
            return Stats(
                bufferedSeconds: failureStatus == nil ? available : 0,
                maxDuration: maxDurationStorage,
                estimatedBytes: video.bytes + systemAudio.bytes + microphoneAudio.bytes,
                videoSampleCount: count,
                hasVideo: failureStatus == nil && (count > 0 || lastPixelBuffer != nil),
                microphoneStalled: !microphoneMute.isMuted && stalled(microphoneAudio, resumedAt: microphoneMute.resumedAt?.seconds),
                systemAudioStalled: stalled(systemAudio)
            )
        }
    }

    /// Loudest microphone level since last read, normalized to `0...1`.
    public func takeMicrophoneLevel() -> Double {
        let rms = lock.withLock { () -> Float in
            let level = microphoneLevel
            microphoneLevel = 0
            return level
        }
        return AudioLevel.meterValue(rms: rms)
    }

    /// Submits a raw display frame for immediate hardware encoding into the ring buffer.
    public func appendVideoFrame(_ pixelBuffer: CVPixelBuffer, presentationTime pts: CMTime, forceKeyFrame: Bool = false) {
        guard pts.isNumeric else { return }
        encodeLock.lock()
        defer { encodeLock.unlock() }
        guard let session = compressionSession else { return }
        let shouldEncode = lock.withLock {
            failureStatus == nil && (lastFramePTS.map { pts > $0 } ?? true)
        }
        guard shouldEncode else { return }
        let frameProperties: CFDictionary? = forceKeyFrame
            ? [kVTEncodeFrameOptionKey_ForceKeyFrame: kCFBooleanTrue] as CFDictionary
            : nil
        let status = VTCompressionSessionEncodeFrame(
            session,
            imageBuffer: pixelBuffer,
            presentationTimeStamp: pts,
            duration: format.frameInterval,
            frameProperties: frameProperties,
            infoFlagsOut: nil
        ) { [weak self] encodeStatus, infoFlags, sampleBuffer in
            self?.receiveEncodedFrame(encodeStatus, infoFlags, sampleBuffer)
        }
        guard status == noErr else { return receiveEncodedFrame(status, [], nil) }
        lock.withLock {
            guard failureStatus == nil else { return }
            if startedAt == nil { startedAt = pts }
            lastFramePTS = pts
            // VideoToolbox is allowed to deliver the compressed sample before EncodeFrame returns.
            let last = video.samples.last
            lastPixelBuffer = last?.pts == pts && last?.isKeyFrame == true ? nil : pixelBuffer
            latestSeconds = max(latestSeconds, pts.seconds)
        }
    }

    /// Submits an audio `CMSampleBuffer` (system audio or microphone) into the rolling audio ring.
    public func appendAudio(_ sampleBuffer: CMSampleBuffer, to track: RecordingWriter.Track) {
        let microphone = track == .microphone
        guard sampleBuffer.isValid, sampleBuffer.presentationTimeStamp.isNumeric,
              !microphone || !isMicrophoneMuted,
              let (chunk, rms) = Self.convertToInterleavedInt16(sampleBuffer, meter: microphone) else { return }
        appendAudioChunk(chunk, to: track, rms: rms)
    }

    /// Direct chunk ingestion helper (also used by headless unit tests).
    func appendAudioChunk(_ chunk: AudioChunk, to track: RecordingWriter.Track, rms: Float = 0) {
        lock.withLock {
            guard !closed, failureStatus == nil, chunk.pts.isNumeric, chunk.end > chunk.pts else { return }
            switch track {
            case .systemAudio:
                systemAudio.append(chunk, listeningSince: startedAt?.seconds)
            case .microphone:
                guard microphoneMute.permits(chunk.pts) else { return }
                microphoneLevel = max(microphoneLevel, rms)
                microphoneAudio.append(chunk, listeningSince: microphoneMute.resumedAt?.seconds ?? startedAt?.seconds)
            }
            latestSeconds = max(latestSeconds, chunk.pts.seconds)
            trimLocked()
        }
    }

    /// Flushes pending frames synchronously through the hardware encoder without ending the session.
    public func flushPendingFrames() {
        encodeLock.withLock { drainEncoderLocked() }
    }

    private func drainEncoderLocked() {
        if let compressionSession {
            let status = VTCompressionSessionCompleteFrames(compressionSession, untilPresentationTimeStamp: .invalid)
            if status != noErr { recordEncoderFailure(status) }
        }
    }

    /// Tears down the hardware encoder and frees all retained samples immediately.
    public func close() {
        encodeLock.lock()
        let session = compressionSession
        compressionSession = nil
        encodeLock.unlock()
        if let session {
            VTCompressionSessionInvalidate(session)
        }
        lock.withLock {
            closed = true
            failureHandler = nil
            video = VideoHistory()
            systemAudio = AudioHistory()
            microphoneAudio = AudioHistory()
            startedAt = nil
            lastFramePTS = nil
            lastPixelBuffer = nil
            microphoneLevel = 0
        }
    }

    /// Exports the `requestedDuration` seconds before `now` (defaults to `maxDuration`) to `url` (a `.mov`).
    /// The live ring can already contain later samples when this task starts.
    @concurrent
    public func export(
        to url: URL,
        duration requestedDuration: TimeInterval? = nil,
        now: CMTime = CMClockGetTime(CMClockGetHostTimeClock()),
        includeSystemAudio: Bool = true,
        includeMicrophone: Bool = true
    ) async throws -> ExportOutcome {
        try Task.checkCancellation()
        guard now.isNumeric else { throw ExportError.noFrames }
        let snapshot = try encodeLock.withLock {
            drainEncoderLocked()
            return try lock.withLock {
                let end = now
                let seconds = min(max(1, requestedDuration ?? maxDurationStorage), maxDurationStorage)
                let windowStart = end - CMTime(seconds: seconds, preferredTimescale: 600)
                let (source, base) = try selectVideoLocked(from: windowStart, until: end)
                // A keyframe can precede the requested clip. The finisher
                // removes that lead-in, so it must not affect this decision.
                let start = max(windowStart, base)
                return ExportSnapshot(
                    video: source, baseTime: base, duration: max(format.frameInterval, end - base),
                    systemAudio: includeSystemAudio ? systemAudio.snapshot(from: base, until: end) : [],
                    microphoneAudio: includeMicrophone ? microphoneAudio.snapshot(from: base, until: end) : [],
                    hadAudioInterruption: (includeSystemAudio && systemAudio.includesGap(from: start, until: end))
                        || (includeMicrophone && microphoneAudio.includesGap(from: start, until: end))
                )
            }
        }

        let baseTime = snapshot.baseTime
        let endTime = snapshot.duration
        let samples: [VideoEntry] = switch snapshot.video {
        case .encoded(let entries): entries
        case .still(let frame): [try encodeSingleStillFrame(frame, at: baseTime)]
        }
        guard let videoFormat = samples.first?.sample.formatDescription else { throw ExportError.noFrames }
        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)

        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: videoFormat)
        videoInput.expectsMediaDataInRealTime = false
        guard writer.canAdd(videoInput) else {
            throw ExportError.writerFailed("Could not add passthrough video input to replay writer")
        }
        writer.add(videoInput)

        var writtenTracks: [RecordingWriter.Track] = []
        func addAudio(_ first: AudioChunk?, track: RecordingWriter.Track) -> AVAssetWriterInput? {
            guard let first else { return nil }
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: RecordingAudio.settings(channels: first.channels))
            input.expectsMediaDataInRealTime = false
            guard writer.canAdd(input) else { return nil }
            writer.add(input)
            writtenTracks.append(track)
            return input
        }
        let systemInput = addAudio(snapshot.systemAudio.first, track: .systemAudio)
        let micInput = addAudio(snapshot.microphoneAudio.first, track: .microphone)

        guard writer.startWriting() else {
            throw ExportError.writerFailed(writer.error.map { "\($0)" } ?? "startWriting failed")
        }
        writer.startSession(atSourceTime: .zero)

        let videoFeeder = videoFeeder(samples, baseTime: baseTime, endTime: endTime, input: videoInput)
        // A very short clip still shows one full video frame. Never extend the
        // sound to that minimum duration past the user's Save command.
        let systemFeeder = systemInput.map {
            Self.audioFeeder(snapshot.systemAudio, baseTime: baseTime, until: now, input: $0, label: "systemAudio")
        }
        let micFeeder = micInput.map {
            Self.audioFeeder(snapshot.microphoneAudio, baseTime: baseTime, until: now, input: $0, label: "microphone")
        }

        do {
            try await withThrowingTaskGroup(of: Void.self) { group in
                for feeder in [videoFeeder, systemFeeder, micFeeder].compactMap({ $0 }) {
                    group.addTask { try await feeder.run() }
                }
                for try await _ in group {}
            }
        } catch {
            if writer.status == .writing { writer.cancelWriting() }
            try? FileManager.default.removeItem(at: url)
            throw error
        }

        writer.endSession(atSourceTime: endTime)
        await writer.finishWriting()
        guard writer.status == .completed else {
            try? FileManager.default.removeItem(at: url)
            throw ExportError.writerFailed(writer.error.map { "\($0)" } ?? "status \(writer.status.rawValue)")
        }
        return ExportOutcome(url: url, audioTracks: writtenTracks, duration: endTime.seconds,
                             hadAudioInterruption: snapshot.hadAudioInterruption)
    }

    // MARK: - Video Selection & Still-Screen Handling

    private func selectVideoLocked(from windowStart: CMTime, until end: CMTime) throws -> (SnapshotVideo, CMTime) {
        let past = video.samples.lowerBound { $0.pts >= end }
        let samples = video.samples[..<past]
        if samples.last.map({ $0.pts <= windowStart }) ?? true {
            let base = max(windowStart, startedAt ?? windowStart)
            if let lastFramePTS, lastFramePTS < end, let lastPixelBuffer {
                return (.still(lastPixelBuffer), base)
            }
            if let last = samples.last, last.isKeyFrame { return (.encoded([last]), base) }
            // A newer raw frame can replace a still while saving. Decode the
            // eligible frame from its original keyframe in that case.
        }
        let (before, after) = video.keyframes(around: windowStart)
        if let before {
            // A dependent frame can stay on screen for minutes. Keep its whole GOP for decoding,
            // including the sound across the gap. RecordingFinisher trims the pre-roll at presentation.
            let base = before + 1 == after ? windowStart : samples[before].pts
            return (.encoded(Array(samples[before...])), base)
        }
        if let after, after < past { return (.encoded(Array(samples[after...])), samples[after].pts) }
        throw ExportError.noFrames
    }

    /// Encodes a single independent IDR frame from `pixelBuffer` for static-screen export.
    private func encodeSingleStillFrame(_ pixelBuffer: CVPixelBuffer, at pts: CMTime) throws -> VideoEntry {
        let session = try Self.makeCompressionSession(for: format)
        defer { VTCompressionSessionInvalidate(session) }
        let box = SampleBox()
        let properties = [kVTEncodeFrameOptionKey_ForceKeyFrame: kCFBooleanTrue] as CFDictionary
        let status = VTCompressionSessionEncodeFrame(
            session,
            imageBuffer: pixelBuffer,
            presentationTimeStamp: pts,
            duration: format.frameInterval,
            frameProperties: properties,
            infoFlagsOut: nil
        ) { encodeStatus, _, sampleBuffer in
            if encodeStatus == noErr, let sampleBuffer {
                box.set(sampleBuffer)
            }
        }
        guard status == noErr else { throw ExportError.encoderUnavailable(status) }
        let completion = VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
        guard completion == noErr else { throw ExportError.encoderUnavailable(completion) }
        guard let sample = box.get(), let dataBuffer = CMSampleBufferGetDataBuffer(sample) else {
            throw ExportError.noFrames
        }
        return VideoEntry(sample: sample, pts: pts, isKeyFrame: true, byteCount: CMBlockBufferGetDataLength(dataBuffer))
    }

    private func videoFeeder(
        _ entries: [VideoEntry], baseTime: CMTime, endTime: CMTime, input: AVAssetWriterInput
    ) -> SampleFeeder {
        var index = 0
        let frameInterval = format.frameInterval
        return SampleFeeder(input: input, label: "video") {
            guard index < entries.count else { return nil }
            let entry = entries[index]
            index += 1
            let shifted = max(.zero, entry.pts - baseTime)
            let duration = index < entries.count
                ? entries[index].pts - baseTime - shifted
                : max(frameInterval, endTime - shifted)
            guard let sample = RecordingWriter.retimed(entry.sample, to: shifted, duration: duration) else {
                throw ExportError.writerFailed("Could not retime replay video")
            }
            return sample
        }
    }

    private static func audioFeeder(
        _ chunks: [AudioChunk], baseTime: CMTime, until end: CMTime, input: AVAssetWriterInput, label: String
    ) -> SampleFeeder {
        var cursor = AudioCursor(chunks: chunks, baseTime: baseTime, end: end)
        return SampleFeeder(input: input, label: label) { try cursor.next() }
    }

    struct AudioCursor {
        private let chunks: [AudioChunk]
        private let baseTime: CMTime
        private let end: CMTime
        private var index = 0
        private var lastEnd: CMTime
        private var cachedFormat: (sampleRate: Double, channels: Int, description: CMAudioFormatDescription)?

        init(chunks: [AudioChunk], baseTime: CMTime, end: CMTime) {
            self.chunks = chunks
            self.baseTime = baseTime
            self.end = end
            lastEnd = baseTime
        }

        mutating func next() throws -> CMSampleBuffer? {
            while index < chunks.count {
                let start = index
                let chunk = chunks[index]
                index += 1
                let rate = CMTimeScale(chunk.sampleRate.rounded())
                // Only complete PCM samples inside the requested interval.
                let first = chunk.pts < lastEnd
                    ? Int((lastEnd - chunk.pts).convertScale(rate, method: .roundTowardPositiveInfinity).value) : 0
                let past = chunk.end > end
                    ? min(chunk.frameCount, Int((end - chunk.pts).convertScale(rate, method: .roundTowardZero).value)) : chunk.frameCount
                guard first < past else { continue }
                let pts = chunk.pts + CMTime(value: Int64(first), timescale: rate)
                var frames = past - first
                lastEnd = chunk.pts + CMTime(value: Int64(past), timescale: rate)
                while index < chunks.count {
                    let next = chunks[index]
                    guard frames + next.frameCount <= 4096, next.pts == lastEnd, next.end <= end,
                          next.channels == chunk.channels, next.sampleRate == chunk.sampleRate else { break }
                    frames += next.frameCount
                    lastEnd = next.pts + CMTime(value: Int64(next.frameCount), timescale: rate)
                    index += 1
                }
                if cachedFormat?.sampleRate != chunk.sampleRate || cachedFormat?.channels != chunk.channels {
                    guard let description = makeInt16FormatDescription(sampleRate: chunk.sampleRate, channels: chunk.channels) else {
                        throw ExportError.writerFailed("Could not describe replay PCM")
                    }
                    cachedFormat = (chunk.sampleRate, chunk.channels, description)
                }
                guard let description = cachedFormat?.description,
                      let sample = makeSampleBuffer(
                          from: chunks[start..<index], skipping: first, frames: frames,
                          presentationTime: pts - baseTime, formatDescription: description
                      )
                else { throw ExportError.writerFailed("Could not prepare replay PCM") }
                return sample
            }
            return nil
        }
    }

    // MARK: - Internal Ring Storage

    func receiveEncodedFrame(_ status: OSStatus, _ flags: VTEncodeInfoFlags, _ sample: CMSampleBuffer?) {
        guard status == noErr, !flags.contains(.frameDropped), let sample,
              CMSampleBufferDataIsReady(sample), sample.presentationTimeStamp.isNumeric,
              let dataBuffer = CMSampleBufferGetDataBuffer(sample), CMBlockBufferGetDataLength(dataBuffer) > 0
        else { return recordEncoderFailure(status) }
        let pts = sample.presentationTimeStamp
        let bytes = CMBlockBufferGetDataLength(dataBuffer)
        let isKeyFrame = Self.isSyncFrame(sample)
        let entry = VideoEntry(sample: sample, pts: pts, isKeyFrame: isKeyFrame, byteCount: bytes)
        lock.withLock {
            guard !closed else { return }
            consecutiveFailures = 0
            video.append(entry)
            if isKeyFrame, pts == lastFramePTS { lastPixelBuffer = nil }
            trimLocked()
        }
    }

    private static func isTerminal(_ status: OSStatus) -> Bool {
        switch status {
        case kVTInvalidSessionErr, kVTSessionMalfunctionErr, kVTVideoEncoderMalfunctionErr,
             kVTVideoEncoderAuthorizationErr, kVTCouldNotFindVideoEncoderErr: true
        default: false
        }
    }

    private func recordEncoderFailure(_ status: OSStatus) {
        let error = status == noErr ? kVTVideoEncoderMalfunctionErr : status
        let handler = lock.withLock { () -> (@MainActor @Sendable (OSStatus) async -> Void)? in
            guard !closed, failureStatus == nil else { return nil }
            consecutiveFailures += 1
            // Allow isolated rejections and a short burst of dropped frames under load.
            let limit = status == noErr ? max(3, format.framesPerSecond) : 3
            guard Self.isTerminal(status) || consecutiveFailures >= limit else { return nil }
            failureStatus = error
            defer { failureHandler = nil }
            return failureHandler
        }
        // Callbacks can run inline under encodeLock. Never tear down a stream on the encoder's stack.
        if let handler { Task { await handler(error) } }
    }

    private func trimLocked() {
        let cutoff = latestSeconds - (maxDurationStorage + Self.keyframeGraceSeconds)
        video.trim(before: cutoff, maxBytes: maxVideoBytes)
        systemAudio.trim(before: cutoff)
        microphoneAudio.trim(before: cutoff)
    }

    // MARK: - Hardware VideoToolbox & Media Utilities

    private static func makeCompressionSession(for format: RecordingFormat) throws -> VTCompressionSession {
        let (status, created) = ScreenVideoEncoder.makeCompressionSession(format)
        guard status == noErr, let session = created else {
            throw ExportError.encoderUnavailable(status)
        }
        // Ring order and whole-GOP eviction depend on these two settings. Other tuning is optional.
        let required = VTSessionSetProperties(session, propertyDictionary: [
            kVTCompressionPropertyKey_AllowFrameReordering: false,
            kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration: 2.0
        ] as CFDictionary)
        guard required == noErr else {
            VTCompressionSessionInvalidate(session)
            throw ExportError.encoderUnavailable(required)
        }
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: NSNumber(value: format.framesPerSecond))
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_Quality, value: NSNumber(value: format.quality))
        let profileLevel: CFString = switch format.codec {
        case .h264: kVTProfileLevel_H264_High_AutoLevel
        case .hevc: kVTProfileLevel_HEVC_Main_AutoLevel
        }
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ProfileLevel, value: profileLevel)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ColorPrimaries, value: kCVImageBufferColorPrimaries_ITU_R_709_2)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_TransferFunction, value: kCVImageBufferTransferFunction_ITU_R_709_2)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_YCbCrMatrix, value: kCVImageBufferYCbCrMatrix_ITU_R_709_2)
        let prepared = VTCompressionSessionPrepareToEncodeFrames(session)
        if isTerminal(prepared) {
            VTCompressionSessionInvalidate(session)
            throw ExportError.encoderUnavailable(prepared)
        } else if prepared != noErr {
            // Preallocation is optional. The encoder can retry allocation on its first frame.
            Log.recording.notice("Replay encoder will prepare on first use (status \(prepared, privacy: .public))")
        }
        return session
    }

    static func isSyncFrame(_ sample: CMSampleBuffer) -> Bool {
        // An absent NotSync flag denotes a keyframe.
        (sample.sampleAttachments.first?[.notSync] as? Bool) != true
    }

    // MARK: - Audio Conversion (PCM -> Compact Int16 Interleaved)

    static func convertToInterleavedInt16(_ sampleBuffer: CMSampleBuffer, meter: Bool) -> (chunk: AudioChunk, rms: Float)? {
        guard let description = sampleBuffer.formatDescription,
              let asbd = description.audioStreamBasicDescription,
              asbd.mFormatID == kAudioFormatLinearPCM
        else { return nil }
        let frameCount = CMSampleBufferGetNumSamples(sampleBuffer)
        guard frameCount > 0 else { return nil }
        let sourceChannels = Int(asbd.mChannelsPerFrame)
        guard sourceChannels > 0 else { return nil }
        let outChannels = min(sourceChannels, 2)
        let isFloat = (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0
        let isNonInterleaved = (asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0
        let isSignedInt = (asbd.mFormatFlags & kAudioFormatFlagIsSignedInteger) != 0
        guard (isFloat && asbd.mBitsPerChannel == 32) || (isSignedInt && asbd.mBitsPerChannel == 16) else { return nil }
        let sampleRate = asbd.mSampleRate > 0 ? asbd.mSampleRate : Double(RecordingAudio.sampleRate)
        guard (1...Double(Int32.max)).contains(sampleRate) else { return nil }
        let sampleBytes = isFloat ? MemoryLayout<Float>.stride : MemoryLayout<Int16>.stride
        let sourceStride = isNonInterleaved ? 1 : sourceChannels
        var output = Data(count: frameCount * outChannels * MemoryLayout<Int16>.size)
        let level = try? sampleBuffer.withAudioBufferList(flags: .audioBufferListAssure16ByteAlignment) { buffers, _ -> Float? in
            guard buffers.count >= (isNonInterleaved ? outChannels : 1) else { return nil }
            let converted = output.withUnsafeMutableBytes { outRaw in
                guard let dst = outRaw.bindMemory(to: Int16.self).baseAddress else { return false }
                if sourceStride == outChannels {
                    let buffer = buffers[0]
                    guard let data = buffer.mData else { return false }
                    let count = min(frameCount, Int(buffer.mDataByteSize) / (sampleBytes * sourceStride)) * outChannels
                    if isFloat {
                        let src = data.assumingMemoryBound(to: Float.self)
                        for i in 0..<count { dst[i] = floatToInt16(src[i]) }
                    } else {
                        memcpy(dst, data, count * sampleBytes)
                    }
                    return true
                }
                for ch in 0..<outChannels {
                    let buffer = buffers[isNonInterleaved ? ch : 0]
                    guard let data = buffer.mData else { return false }
                    let count = min(frameCount, Int(buffer.mDataByteSize) / (sampleBytes * sourceStride))
                    let offset = isNonInterleaved ? 0 : ch
                    if isFloat {
                        let src = data.assumingMemoryBound(to: Float.self) + offset
                        for i in 0..<count { dst[i * outChannels + ch] = floatToInt16(src[i * sourceStride]) }
                    } else {
                        let src = data.assumingMemoryBound(to: Int16.self) + offset
                        for i in 0..<count { dst[i * outChannels + ch] = src[i * sourceStride] }
                    }
                }
                return true
            }
            guard converted else { return nil }
            return meter ? AudioLevel.rms(of: buffers, isFloat: isFloat) ?? 0 : 0
        }
        guard let level else { return nil }
        let duration = sampleBuffer.duration.isNumeric && sampleBuffer.duration > .zero
            ? sampleBuffer.duration
            : CMTime(value: CMTimeValue(frameCount), timescale: CMTimeScale(sampleRate.rounded()))
        return (AudioChunk(
            pts: sampleBuffer.presentationTimeStamp,
            duration: duration,
            frameCount: frameCount,
            sampleRate: sampleRate,
            channels: outChannels,
            data: output
        ), level)
    }

    @inline(__always)
    private static func floatToInt16(_ value: Float) -> Int16 {
        let clamped = max(-1.0, min(1.0, value))
        return Int16((clamped * 32767.0).rounded())
    }

    private static func makeInt16FormatDescription(sampleRate: Double, channels: Int) -> CMAudioFormatDescription? {
        var asbd = AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
            mBytesPerPacket: UInt32(channels * MemoryLayout<Int16>.size),
            mFramesPerPacket: 1,
            mBytesPerFrame: UInt32(channels * MemoryLayout<Int16>.size),
            mChannelsPerFrame: UInt32(channels),
            mBitsPerChannel: 16,
            mReserved: 0
        )
        var description: CMAudioFormatDescription?
        let status = CMAudioFormatDescriptionCreate(
            allocator: nil,
            asbd: &asbd,
            layoutSize: 0,
            layout: nil,
            magicCookieSize: 0,
            magicCookie: nil,
            extensions: nil,
            formatDescriptionOut: &description
        )
        return status == noErr ? description : nil
    }

    private static func makeSampleBuffer(
        from chunks: ArraySlice<AudioChunk>,
        skipping firstFrame: Int,
        frames: Int,
        presentationTime pts: CMTime,
        formatDescription: CMAudioFormatDescription
    ) -> CMSampleBuffer? {
        guard let first = chunks.first else { return nil }
        let stride = first.channels * MemoryLayout<Int16>.stride
        let length = frames * stride
        var block: CMBlockBuffer?
        let allocStatus = CMBlockBufferCreateWithMemoryBlock(
            allocator: nil,
            memoryBlock: nil,
            blockLength: length,
            blockAllocator: nil,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: length,
            flags: kCMBlockBufferAssureMemoryNowFlag,
            blockBufferOut: &block
        )
        guard allocStatus == kCMBlockBufferNoErr, let block else { return nil }
        var written = 0
        for index in chunks.indices {
            let chunk = chunks[index]
            let offset = index == chunks.startIndex ? firstFrame * stride : 0
            let count = min(chunk.frameCount * stride - offset, length - written)
            guard offset >= 0, count > 0, offset + count <= chunk.data.count else { return nil }
            let status = chunk.data.withUnsafeBytes { bytes in
                CMBlockBufferReplaceDataBytes(
                    with: bytes.baseAddress!.advanced(by: offset), blockBuffer: block, offsetIntoDestination: written, dataLength: count
                )
            }
            guard status == kCMBlockBufferNoErr else { return nil }
            written += count
        }
        guard written == length else { return nil }
        var sample: CMSampleBuffer?
        let status = CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil,
            dataBuffer: block,
            formatDescription: formatDescription,
            sampleCount: frames,
            presentationTimeStamp: pts,
            packetDescriptions: nil,
            sampleBufferOut: &sample
        )
        return status == noErr ? sample : nil
    }
}

private final class SampleBox: @unchecked Sendable {
    private let lock = NSLock()
    private var sample: CMSampleBuffer?

    func set(_ sample: CMSampleBuffer) {
        lock.withLock { self.sample = sample }
    }

    func get() -> CMSampleBuffer? {
        lock.withLock { sample }
    }
}

/// Materializes the next sample only when its input has room. Each track's cursor lives on its own queue.
private final class SampleFeeder: @unchecked Sendable {
    private let input: AVAssetWriterInput
    private let queue: DispatchQueue
    private let next: () throws -> CMSampleBuffer?
    private var continuation: CheckedContinuation<Void, any Error>?
    private var finished = false

    init(input: AVAssetWriterInput, label: String, next: @escaping () throws -> CMSampleBuffer?) {
        self.input = input
        self.next = next
        queue = DispatchQueue(label: "OhMyShot.replay.export.\(label)", autoreleaseFrequency: .workItem)
    }

    func run() async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                queue.async { [self] in
                    guard !finished else { return continuation.resume(throwing: CancellationError()) }
                    self.continuation = continuation
                    input.requestMediaDataWhenReady(on: queue) { [weak self] in self?.feed() }
                }
            }
        } onCancel: {
            self.queue.async { self.finish(.failure(CancellationError())) }
        }
    }

    private func feed() {
        guard !finished else { return }
        do {
            while input.isReadyForMoreMediaData {
                guard let sample = try next() else { return finish(.success(())) }
                guard input.append(sample) else {
                    throw ReplayRingBuffer.ExportError.writerFailed("Could not append replay \(input.mediaType.rawValue) sample")
                }
            }
        } catch {
            finish(.failure(error))
        }
    }

    private func finish(_ result: Result<Void, any Error>) {
        guard !finished else { return }
        finished = true
        if case .success = result { input.markAsFinished() }
        continuation?.resume(with: result)
        continuation = nil
    }
}
