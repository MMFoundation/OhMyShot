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
/// no B-frames, keyframe every 2 seconds) and stored as compact compressed `CMSampleBuffer`s — holding zero
/// ScreenCaptureKit IOSurfaces and writing zero bytes to SSD while idle or buffering. Audio arrives as
/// Float32/Int16 PCM and is compacted into 16-bit interleaved PCM chunks (halving RAM usage) with instant,
/// stream-uninterrupted live microphone muting.
///
/// Saving snapshots the current ring under lock in microseconds and remuxes video passthrough (zero
/// video re-encoding) alongside AAC-encoded audio on a background queue while live buffering continues.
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
    }

    public struct ExportOutcome: Equatable, Sendable {
        /// The `.mov` written by the export.
        public let url: URL
        /// Exact audio tracks written into the file, in track order, for `RecordingFinisher`.
        public let audioTracks: [RecordingWriter.Track]
        /// Duration of the exported clip in seconds.
        public let duration: TimeInterval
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
        let duration: CMTime
        let frameCount: Int
        let sampleRate: Double
        let channels: Int
        let data: Data
    }

    private struct ExportSnapshot {
        let video: [VideoEntry]
        let systemAudio: [AudioChunk]
        let microphoneAudio: [AudioChunk]
        let lastPixelBuffer: CVPixelBuffer?
        let lastFramePTS: CMTime?
        let startedAt: CMTime?
        let maxDuration: TimeInterval
    }

    /// Hard per-display RAM ceiling for compressed video samples (512 MB) so chaotic 5-minute 4K motion
    /// cannot exhaust memory.
    public static let defaultMaxVideoBytes = 512 * 1024 * 1024
    /// Extra seconds kept past `maxDuration` so the IDR keyframe just before the window start stays intact.
    private static let keyframeGraceSeconds: TimeInterval = 3.0

    public let format: RecordingFormat
    private let maxVideoBytes: Int
    private let lock = NSLock()

    // Protected by `lock`.
    private var maxDurationStorage: TimeInterval
    private var microphoneMutedStorage = false
    private var startedAt: CMTime?
    private var lastFramePTS: CMTime?
    private var lastPixelBuffer: CVPixelBuffer?
    private var video: [VideoEntry] = []
    private var videoHead = 0
    private var videoBytes = 0
    private var systemAudio: [AudioChunk] = []
    private var systemAudioHead = 0
    private var systemAudioBytes = 0
    private var microphoneAudio: [AudioChunk] = []
    private var microphoneAudioHead = 0
    private var microphoneAudioBytes = 0
    private var microphoneLevel: Float = 0
    private var closed = false

    // Accessed only on the caller's serial ingestion queue (or during teardown after ingestion stops).
    private let encodeLock = NSLock()
    private var compressionSession: VTCompressionSession?
    private var lastSubmittedPTS: CMTime?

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

    /// Current maximum rolling window in seconds; may be updated live without restarting the stream.
    public var maxDuration: TimeInterval {
        get { lock.withLock { maxDurationStorage } }
        set {
            let clamped = max(1, newValue)
            lock.withLock {
                maxDurationStorage = clamped
                if let latest = latestTimestampLocked() {
                    trimLocked(latestSeconds: latest)
                }
            }
        }
    }

    /// Whether incoming microphone buffers are muted live without restarting the stream.
    public var isMicrophoneMuted: Bool {
        get { lock.withLock { microphoneMutedStorage } }
        set {
            lock.withLock {
                microphoneMutedStorage = newValue
                if newValue { microphoneLevel = 0 }
            }
        }
    }

    /// Live buffer fill and memory statistics as of `now` (defaults to current host clock).
    public func stats(at now: CMTime = CMClockGetTime(CMClockGetHostTimeClock())) -> Stats {
        lock.withLock {
            let available: TimeInterval = if let start = startedAt {
                min(max(0, now.seconds - start.seconds), maxDurationStorage)
            } else {
                0
            }
            let count = max(0, video.count - videoHead)
            return Stats(
                bufferedSeconds: available,
                maxDuration: maxDurationStorage,
                estimatedBytes: videoBytes + systemAudioBytes + microphoneAudioBytes,
                videoSampleCount: count,
                hasVideo: count > 0 || lastPixelBuffer != nil
            )
        }
    }

    /// Loudest microphone level since last read, normalized to `0...1`.
    public func takeMicrophoneLevel() -> Double {
        let rms = lock.withLock { () -> Float in
            if microphoneMutedStorage {
                microphoneLevel = 0
                return 0
            }
            let level = microphoneLevel
            microphoneLevel = 0
            return level
        }
        return AudioLevel.meterValue(rms: rms)
    }

    /// Submits a raw display frame for immediate hardware encoding into the ring buffer.
    public func appendVideoFrame(_ pixelBuffer: CVPixelBuffer, presentationTime pts: CMTime, forceKeyFrame: Bool = false) {
        guard pts.isValid else { return }
        let shouldEncode = lock.withLock { () -> Bool in
            guard !closed else { return false }
            if startedAt == nil { startedAt = pts }
            if let last = lastFramePTS, pts <= last { return false }
            lastFramePTS = pts
            lastPixelBuffer = pixelBuffer
            return true
        }
        guard shouldEncode else { return }

        encodeLock.lock()
        guard let session = compressionSession else {
            encodeLock.unlock()
            return
        }
        if let lastSubmittedPTS, pts <= lastSubmittedPTS {
            encodeLock.unlock()
            return
        }
        lastSubmittedPTS = pts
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
            guard encodeStatus == noErr,
                  !infoFlags.contains(.frameDropped),
                  let sampleBuffer,
                  let self
            else { return }
            self.storeEncodedVideo(sampleBuffer)
        }
        encodeLock.unlock()
        if status != noErr {
            Log.recording.error("Replay encoder rejected frame (status \(status, privacy: .public))")
        }
    }

    /// Submits an audio `CMSampleBuffer` (system audio or microphone) into the rolling audio ring.
    public func appendAudio(_ sampleBuffer: CMSampleBuffer, to track: RecordingWriter.Track) {
        guard sampleBuffer.isValid else { return }
        let pts = sampleBuffer.presentationTimeStamp
        guard pts.isValid else { return }
        let isMuted = lock.withLock { track == .microphone && microphoneMutedStorage }
        if track == .microphone {
            if isMuted {
                lock.withLock { microphoneLevel = 0 }
                return
            }
            if let rms = AudioLevel.rms(of: sampleBuffer) {
                lock.withLock {
                    if !microphoneMutedStorage { microphoneLevel = max(microphoneLevel, rms) }
                }
            }
        }
        guard let chunk = Self.convertToInterleavedInt16(sampleBuffer) else { return }
        appendAudioChunk(chunk, to: track)
    }

    /// Direct chunk ingestion helper (also used by headless unit tests).
    func appendAudioChunk(_ chunk: AudioChunk, to track: RecordingWriter.Track) {
        lock.withLock {
            guard !closed else { return }
            switch track {
            case .systemAudio:
                if let last = systemAudio.last, chunk.pts < last.pts + last.duration - CMTime(value: 1, timescale: 1000) {
                    return
                }
                systemAudio.append(chunk)
                systemAudioBytes += chunk.data.count
            case .microphone:
                guard !microphoneMutedStorage else { return }
                if let last = microphoneAudio.last, chunk.pts < last.pts + last.duration - CMTime(value: 1, timescale: 1000) {
                    return
                }
                microphoneAudio.append(chunk)
                microphoneAudioBytes += chunk.data.count
            }
            if let latest = latestTimestampLocked() {
                trimLocked(latestSeconds: latest)
            }
        }
    }

    /// Flushes pending frames synchronously through the hardware encoder without ending the session.
    public func flushPendingFrames() {
        encodeLock.lock()
        let session = compressionSession
        encodeLock.unlock()
        if let session {
            VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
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
            video.removeAll()
            videoHead = 0
            videoBytes = 0
            systemAudio.removeAll()
            systemAudioHead = 0
            systemAudioBytes = 0
            microphoneAudio.removeAll()
            microphoneAudioHead = 0
            microphoneAudioBytes = 0
            lastPixelBuffer = nil
            microphoneLevel = 0
        }
    }

    /// Exports the most recent `requestedDuration` seconds (defaults to `maxDuration`) to `url` (a `.mov`)
    /// without interrupting ongoing buffering.
    public func export(
        to url: URL,
        duration requestedDuration: TimeInterval? = nil,
        now: CMTime = CMClockGetTime(CMClockGetHostTimeClock()),
        includeSystemAudio: Bool = true,
        includeMicrophone: Bool = true
    ) async throws -> ExportOutcome {
        flushPendingFrames()
        let snapshot = lock.withLock { () -> ExportSnapshot in
            ExportSnapshot(
                video: videoHead < video.count ? Array(video[videoHead...]) : [],
                systemAudio: includeSystemAudio && systemAudioHead < systemAudio.count ? Array(systemAudio[systemAudioHead...]) : [],
                microphoneAudio: includeMicrophone && microphoneAudioHead < microphoneAudio.count ? Array(microphoneAudio[microphoneAudioHead...]) : [],
                lastPixelBuffer: lastPixelBuffer,
                lastFramePTS: lastFramePTS,
                startedAt: startedAt,
                maxDuration: maxDurationStorage
            )
        }

        let targetSeconds = min(max(1, requestedDuration ?? snapshot.maxDuration), snapshot.maxDuration)
        let effectiveNow: CMTime = if let last = snapshot.lastFramePTS, last > now { last } else { now }
        let windowStart = CMTime(seconds: effectiveNow.seconds - targetSeconds, preferredTimescale: 600)

        let selection = try prepareVideoSelection(
            from: snapshot,
            windowStart: windowStart,
            effectiveNow: effectiveNow,
            targetSeconds: targetSeconds
        )

        let baseTime = selection.baseTime
        let rawDuration = max(format.frameInterval.seconds, effectiveNow.seconds - baseTime.seconds)
        let endTime = CMTime(seconds: rawDuration, preferredTimescale: 600)

        let systemChunks = snapshot.systemAudio.filter { $0.pts + $0.duration > baseTime && $0.pts < effectiveNow }
        let micChunks = snapshot.microphoneAudio.filter { $0.pts + $0.duration > baseTime && $0.pts < effectiveNow }

        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        guard let firstVideo = selection.samples.first, let videoFormat = firstVideo.sample.formatDescription else {
            throw ExportError.noFrames
        }

        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: videoFormat)
        videoInput.expectsMediaDataInRealTime = false
        guard writer.canAdd(videoInput) else {
            throw ExportError.writerFailed("Could not add passthrough video input to replay writer")
        }
        writer.add(videoInput)

        var writtenTracks: [RecordingWriter.Track] = []
        var systemInput: AVAssetWriterInput?
        if let firstSystem = systemChunks.first {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: RecordingAudio.settings(channels: firstSystem.channels))
            input.expectsMediaDataInRealTime = false
            if writer.canAdd(input) {
                writer.add(input)
                systemInput = input
                writtenTracks.append(.systemAudio)
            }
        }
        var micInput: AVAssetWriterInput?
        if let firstMic = micChunks.first {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: RecordingAudio.settings(channels: firstMic.channels))
            input.expectsMediaDataInRealTime = false
            if writer.canAdd(input) {
                writer.add(input)
                micInput = input
                writtenTracks.append(.microphone)
            }
        }

        guard writer.startWriting() else {
            throw ExportError.writerFailed(writer.error.map { "\($0)" } ?? "startWriting failed")
        }
        writer.startSession(atSourceTime: .zero)

        let videoFeeder = SampleFeeder(
            samples: buildRetimedVideoSamples(selection.samples, baseTime: baseTime, endTime: endTime),
            input: videoInput, label: "video"
        )
        let systemFeeder = systemInput.map {
            SampleFeeder(samples: buildAudioSamples(systemChunks, baseTime: baseTime, endTime: endTime), input: $0, label: "systemAudio")
        }
        let micFeeder = micInput.map {
            SampleFeeder(samples: buildAudioSamples(micChunks, baseTime: baseTime, endTime: endTime), input: $0, label: "microphone")
        }

        async let videoDone: Void = videoFeeder.run()
        async let systemDone: Void = systemFeeder?.run() ?? ()
        async let micDone: Void = micFeeder?.run() ?? ()
        _ = await (videoDone, systemDone, micDone)

        writer.endSession(atSourceTime: endTime)
        await writer.finishWriting()
        guard writer.status == .completed else {
            try? FileManager.default.removeItem(at: url)
            throw ExportError.writerFailed(writer.error.map { "\($0)" } ?? "status \(writer.status.rawValue)")
        }
        return ExportOutcome(url: url, audioTracks: writtenTracks, duration: endTime.seconds)
    }

    // MARK: - Video Selection & Still-Screen Handling

    private struct VideoSelection {
        let samples: [VideoEntry]
        let baseTime: CMTime
    }

    private func prepareVideoSelection(
        from snapshot: ExportSnapshot,
        windowStart: CMTime,
        effectiveNow: CMTime,
        targetSeconds: TimeInterval
    ) throws -> VideoSelection {
        let all = snapshot.video
        guard !all.isEmpty else {
            guard let pixelBuffer = snapshot.lastPixelBuffer else { throw ExportError.noFrames }
            let base = stillBaseTime(startedAt: snapshot.startedAt, windowStart: windowStart, effectiveNow: effectiveNow, targetSeconds: targetSeconds)
            let entry = try encodeSingleStillFrame(pixelBuffer, at: base)
            return VideoSelection(samples: [entry], baseTime: base)
        }

        let lastKeyBefore = all.lastIndex { $0.isKeyFrame && $0.pts <= windowStart }
        let firstKeyIn = all.firstIndex { $0.isKeyFrame && $0.pts >= windowStart }

        // Normal case: a recent keyframe just before windowStart (within 4 seconds of windowStart).
        if let idx = lastKeyBefore, windowStart.seconds - all[idx].pts.seconds <= 4.0 {
            return VideoSelection(samples: Array(all[idx...]), baseTime: all[idx].pts)
        }

        // Long still pause spanning windowStart (or entire clip window was static):
        if let lastSample = all.last, lastSample.pts < windowStart {
            // Completely static screen for the entire requested duration!
            let base = stillBaseTime(startedAt: snapshot.startedAt, windowStart: windowStart, effectiveNow: effectiveNow, targetSeconds: targetSeconds)
            if let pixelBuffer = snapshot.lastPixelBuffer {
                let fresh = try encodeSingleStillFrame(pixelBuffer, at: base)
                return VideoSelection(samples: [fresh], baseTime: base)
            }
            if let lastKey = all.last(where: \.isKeyFrame),
               let restamped = Self.retimed(lastKey.sample, to: base, duration: format.frameInterval) {
                let entry = VideoEntry(sample: restamped, pts: base, isKeyFrame: true, byteCount: lastKey.byteCount)
                return VideoSelection(samples: [entry], baseTime: base)
            }
            throw ExportError.noFrames
        }

        // Screen was still across windowStart and then resumed motion inside the window at `firstKeyIn`.
        if let firstKeyIn {
            // If `lastKeyBefore` had no trailing P-frames before the still pause, we can prepend it at `windowStart`
            // cleanly as an independent IDR frame before the motion IDR at `firstKeyIn`.
            if let before = lastKeyBefore, before + 1 == firstKeyIn,
               let restamped = Self.retimed(all[before].sample, to: windowStart, duration: all[firstKeyIn].pts - windowStart) {
                let leading = VideoEntry(sample: restamped, pts: windowStart, isKeyFrame: true, byteCount: all[before].byteCount)
                return VideoSelection(samples: [leading] + Array(all[firstKeyIn...]), baseTime: windowStart)
            }
            return VideoSelection(samples: Array(all[firstKeyIn...]), baseTime: all[firstKeyIn].pts)
        }

        // Buffer has not yet filled to `targetSeconds`: start from its earliest keyframe.
        if let earliestKey = all.firstIndex(where: \.isKeyFrame) {
            return VideoSelection(samples: Array(all[earliestKey...]), baseTime: all[earliestKey].pts)
        }

        // Fallback if only non-sync frames remained (should never occur because trim keeps a keyframe).
        guard let pixelBuffer = snapshot.lastPixelBuffer else { throw ExportError.noFrames }
        let base = stillBaseTime(startedAt: snapshot.startedAt, windowStart: windowStart, effectiveNow: effectiveNow, targetSeconds: targetSeconds)
        let fresh = try encodeSingleStillFrame(pixelBuffer, at: base)
        return VideoSelection(samples: [fresh], baseTime: base)
    }

    private func stillBaseTime(startedAt: CMTime?, windowStart: CMTime, effectiveNow: CMTime, targetSeconds: TimeInterval) -> CMTime {
        let earliest = startedAt ?? CMTime(seconds: effectiveNow.seconds - targetSeconds, preferredTimescale: 600)
        return max(windowStart, earliest)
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
        VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
        guard let sample = box.get(), let dataBuffer = CMSampleBufferGetDataBuffer(sample) else {
            throw ExportError.noFrames
        }
        return VideoEntry(sample: sample, pts: pts, isKeyFrame: true, byteCount: CMBlockBufferGetDataLength(dataBuffer))
    }

    private func buildRetimedVideoSamples(_ entries: [VideoEntry], baseTime: CMTime, endTime: CMTime) -> [CMSampleBuffer] {
        var result: [CMSampleBuffer] = []
        result.reserveCapacity(entries.count)
        var lastPTS: CMTime?
        for (index, entry) in entries.enumerated() {
            let shifted = max(.zero, entry.pts - baseTime)
            if let lastPTS, shifted <= lastPTS { continue }
            let duration: CMTime
            if index + 1 < entries.count {
                let nextShifted = max(shifted, entries[index + 1].pts - baseTime)
                let delta = nextShifted - shifted
                duration = delta > .zero ? delta : format.frameInterval
            } else {
                // Extend the final compressed frame's presentation duration to cover the clip end cleanly
                // without duplicating a compressed P-frame.
                let remaining = endTime - shifted
                duration = remaining > format.frameInterval ? remaining : format.frameInterval
            }
            if let copy = Self.retimed(entry.sample, to: shifted, duration: duration) {
                result.append(copy)
                lastPTS = shifted
            }
        }
        return result
    }

    private func buildAudioSamples(_ chunks: [AudioChunk], baseTime: CMTime, endTime: CMTime) -> [CMSampleBuffer] {
        var result: [CMSampleBuffer] = []
        result.reserveCapacity(chunks.count)
        var cachedFormat: (sampleRate: Double, channels: Int, description: CMAudioFormatDescription)?
        var lastEnd: CMTime = .zero
        for chunk in chunks {
            let shifted = chunk.pts - baseTime
            guard shifted < endTime else { continue }
            let targetPTS = max(.zero, shifted)
            if targetPTS < lastEnd - CMTime(value: 1, timescale: 1000) { continue }
            let description: CMAudioFormatDescription
            if let cached = cachedFormat, cached.sampleRate == chunk.sampleRate, cached.channels == chunk.channels {
                description = cached.description
            } else if let created = Self.makeInt16FormatDescription(sampleRate: chunk.sampleRate, channels: chunk.channels) {
                cachedFormat = (chunk.sampleRate, chunk.channels, created)
                description = created
            } else {
                continue
            }
            if let buffer = Self.makeSampleBuffer(from: chunk, presentationTime: targetPTS, formatDescription: description) {
                result.append(buffer)
                lastEnd = targetPTS + chunk.duration
            }
        }
        return result
    }

    // MARK: - Internal Ring Storage

    private func storeEncodedVideo(_ sample: CMSampleBuffer) {
        guard CMSampleBufferDataIsReady(sample),
              let dataBuffer = CMSampleBufferGetDataBuffer(sample)
        else { return }
        let pts = sample.presentationTimeStamp
        guard pts.isValid else { return }
        let bytes = CMBlockBufferGetDataLength(dataBuffer)
        let isKeyFrame = Self.isSyncFrame(sample)
        let entry = VideoEntry(sample: sample, pts: pts, isKeyFrame: isKeyFrame, byteCount: bytes)
        lock.withLock {
            guard !closed else { return }
            video.append(entry)
            videoBytes += bytes
            trimLocked(latestSeconds: pts.seconds)
        }
    }

    private func latestTimestampLocked() -> TimeInterval? {
        var latest: TimeInterval?
        if let lastVideo = video.last?.pts.seconds { latest = max(latest ?? lastVideo, lastVideo) }
        if let lastRaw = lastFramePTS?.seconds { latest = max(latest ?? lastRaw, lastRaw) }
        if let lastSys = systemAudio.last?.pts.seconds { latest = max(latest ?? lastSys, lastSys) }
        if let lastMic = microphoneAudio.last?.pts.seconds { latest = max(latest ?? lastMic, lastMic) }
        return latest
    }

    private func trimLocked(latestSeconds: TimeInterval) {
        let cutoff = latestSeconds - (maxDurationStorage + Self.keyframeGraceSeconds)

        // Video: drop oldest GOPs before cutoff while ALWAYS keeping the ring starting on an IDR keyframe
        // and retaining at least the latest GOP so static screens stay valid.
        if videoHead < video.count {
            var newHead = videoHead
            for i in videoHead ..< video.count {
                let entry = video[i]
                if entry.pts.seconds > cutoff { break }
                if entry.isKeyFrame {
                    newHead = i
                }
            }
            if newHead > videoHead {
                for i in videoHead ..< newHead {
                    videoBytes -= video[i].byteCount
                }
                videoHead = newHead
            }

            // Hard RAM ceiling safety valve: drop oldest GOPs if compressed bytes exceed cap.
            while videoBytes > maxVideoBytes, videoHead + 1 < video.count {
                guard let nextKey = ((videoHead + 1) ..< video.count).first(where: { video[$0].isKeyFrame }) else { break }
                for i in videoHead ..< nextKey {
                    videoBytes -= video[i].byteCount
                }
                videoHead = nextKey
            }

            if videoHead > 256 && videoHead * 2 >= video.count {
                video.removeFirst(videoHead)
                videoHead = 0
            }
        }

        // System audio trim.
        while systemAudioHead < systemAudio.count {
            let chunk = systemAudio[systemAudioHead]
            if (chunk.pts + chunk.duration).seconds >= cutoff { break }
            systemAudioBytes -= chunk.data.count
            systemAudioHead += 1
        }
        if systemAudioHead > 256 && systemAudioHead * 2 >= systemAudio.count {
            systemAudio.removeFirst(systemAudioHead)
            systemAudioHead = 0
        }

        // Microphone audio trim.
        while microphoneAudioHead < microphoneAudio.count {
            let chunk = microphoneAudio[microphoneAudioHead]
            if (chunk.pts + chunk.duration).seconds >= cutoff { break }
            microphoneAudioBytes -= chunk.data.count
            microphoneAudioHead += 1
        }
        if microphoneAudioHead > 256 && microphoneAudioHead * 2 >= microphoneAudio.count {
            microphoneAudio.removeFirst(microphoneAudioHead)
            microphoneAudioHead = 0
        }
    }

    // MARK: - Hardware VideoToolbox & Media Utilities

    private static func makeCompressionSession(for format: RecordingFormat) throws -> VTCompressionSession {
        let codecType: CMVideoCodecType = switch format.codec {
        case .h264: kCMVideoCodecType_H264
        case .hevc: kCMVideoCodecType_HEVC
        }
        let spec: [CFString: Any] = [
            kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: kCFBooleanTrue as Any,
        ]
        var created: VTCompressionSession?
        let status = VTCompressionSessionCreate(
            allocator: nil,
            width: Int32(format.width),
            height: Int32(format.height),
            codecType: codecType,
            encoderSpecification: spec as CFDictionary,
            imageBufferAttributes: nil,
            compressedDataAllocator: nil,
            outputCallback: nil,
            refcon: nil,
            compressionSessionOut: &created
        )
        guard status == noErr, let session = created else {
            throw ExportError.encoderUnavailable(status)
        }
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, value: NSNumber(value: 2.0))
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
        VTCompressionSessionPrepareToEncodeFrames(session)
        return session
    }

    private static func isSyncFrame(_ sample: CMSampleBuffer) -> Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]],
              let first = attachments.first
        else { return true }
        return (first[kCMSampleAttachmentKey_NotSync] as? Bool) != true
    }

    private static func retimed(_ sample: CMSampleBuffer, to time: CMTime, duration: CMTime) -> CMSampleBuffer? {
        var timing = CMSampleTimingInfo(duration: duration, presentationTimeStamp: time, decodeTimeStamp: .invalid)
        var copy: CMSampleBuffer?
        let status = CMSampleBufferCreateCopyWithNewTiming(
            allocator: nil, sampleBuffer: sample, sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleBufferOut: &copy
        )
        return status == noErr ? copy : nil
    }

    // MARK: - Audio Conversion (PCM -> Compact Int16 Interleaved)

    static func convertToInterleavedInt16(_ sampleBuffer: CMSampleBuffer) -> AudioChunk? {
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

        var bufferListSize = 0
        let sizeStatus = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: &bufferListSize,
            bufferListOut: nil,
            bufferListSize: 0,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: 0,
            blockBufferOut: nil
        )
        guard sizeStatus == noErr || sizeStatus == kCMSampleBufferError_BufferHasNoSampleSizes, bufferListSize > 0 else {
            return nil
        }
        let rawList = UnsafeMutableRawPointer.allocate(byteCount: bufferListSize, alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { rawList.deallocate() }
        let listPtr = rawList.bindMemory(to: AudioBufferList.self, capacity: 1)
        var blockBuffer: CMBlockBuffer?
        let fetchStatus = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: nil,
            bufferListOut: listPtr,
            bufferListSize: bufferListSize,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
            blockBufferOut: &blockBuffer
        )
        guard fetchStatus == noErr else { return nil }
        let buffers = UnsafeMutableAudioBufferListPointer(listPtr)
        guard !buffers.isEmpty else { return nil }

        var output = Data(count: frameCount * outChannels * MemoryLayout<Int16>.size)
        let converted: Bool = output.withUnsafeMutableBytes { outRaw in
            guard let dst = outRaw.bindMemory(to: Int16.self).baseAddress else { return false }
            if isFloat, asbd.mBitsPerChannel == 32 {
                if isNonInterleaved {
                    guard buffers.count >= outChannels else { return false }
                    for ch in 0 ..< outChannels {
                        guard let srcData = buffers[ch].mData else { return false }
                        let src = srcData.assumingMemoryBound(to: Float.self)
                        let available = Int(buffers[ch].mDataByteSize) / MemoryLayout<Float>.size
                        let count = min(frameCount, available)
                        for i in 0 ..< count {
                            dst[i * outChannels + ch] = floatToInt16(src[i])
                        }
                    }
                    return true
                } else {
                    guard let srcData = buffers[0].mData else { return false }
                    let src = srcData.assumingMemoryBound(to: Float.self)
                    let availableFrames = Int(buffers[0].mDataByteSize) / (MemoryLayout<Float>.size * sourceChannels)
                    let count = min(frameCount, availableFrames)
                    for i in 0 ..< count {
                        for ch in 0 ..< outChannels {
                            dst[i * outChannels + ch] = floatToInt16(src[i * sourceChannels + ch])
                        }
                    }
                    return true
                }
            } else if isSignedInt, asbd.mBitsPerChannel == 16 {
                if isNonInterleaved {
                    guard buffers.count >= outChannels else { return false }
                    for ch in 0 ..< outChannels {
                        guard let srcData = buffers[ch].mData else { return false }
                        let src = srcData.assumingMemoryBound(to: Int16.self)
                        let count = min(frameCount, Int(buffers[ch].mDataByteSize) / MemoryLayout<Int16>.size)
                        for i in 0 ..< count {
                            dst[i * outChannels + ch] = src[i]
                        }
                    }
                    return true
                } else {
                    guard let srcData = buffers[0].mData else { return false }
                    let src = srcData.assumingMemoryBound(to: Int16.self)
                    let count = min(frameCount, Int(buffers[0].mDataByteSize) / (MemoryLayout<Int16>.size * sourceChannels))
                    if sourceChannels == outChannels {
                        memcpy(dst, src, count * outChannels * MemoryLayout<Int16>.size)
                    } else {
                        for i in 0 ..< count {
                            for ch in 0 ..< outChannels {
                                dst[i * outChannels + ch] = src[i * sourceChannels + ch]
                            }
                        }
                    }
                    return true
                }
            }
            return false
        }
        guard converted else { return nil }
        let sampleRate = asbd.mSampleRate > 0 ? asbd.mSampleRate : Double(RecordingAudio.sampleRate)
        let duration = sampleBuffer.duration.isValid && sampleBuffer.duration > .zero
            ? sampleBuffer.duration
            : CMTime(value: CMTimeValue(frameCount), timescale: CMTimeScale(sampleRate.rounded()))
        return AudioChunk(
            pts: sampleBuffer.presentationTimeStamp,
            duration: duration,
            frameCount: frameCount,
            sampleRate: sampleRate,
            channels: outChannels,
            data: output
        )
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
        from chunk: AudioChunk,
        presentationTime pts: CMTime,
        formatDescription: CMAudioFormatDescription
    ) -> CMSampleBuffer? {
        let length = chunk.data.count
        guard length > 0, chunk.frameCount > 0 else { return nil }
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
        let copyStatus = chunk.data.withUnsafeBytes { bytes -> OSStatus in
            guard let base = bytes.baseAddress else { return -1 }
            return CMBlockBufferReplaceDataBytes(
                with: base, blockBuffer: block, offsetIntoDestination: 0, dataLength: length
            )
        }
        guard copyStatus == kCMBlockBufferNoErr else { return nil }
        var sample: CMSampleBuffer?
        let status = CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil,
            dataBuffer: block,
            formatDescription: formatDescription,
            sampleCount: chunk.frameCount,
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

/// Feeds an immutable array of `CMSampleBuffer`s into an `AVAssetWriterInput` on a dedicated serial queue,
/// honoring `isReadyForMoreMediaData` backpressure without dropping samples.
private final class SampleFeeder: @unchecked Sendable {
    private let samples: [CMSampleBuffer]
    private let input: AVAssetWriterInput
    private let queue: DispatchQueue
    private var index = 0
    private var finished = false

    init(samples: [CMSampleBuffer], input: AVAssetWriterInput, label: String) {
        self.samples = samples
        self.input = input
        self.queue = DispatchQueue(label: "OhMyShot.replay.export.\(label)")
    }

    func run() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            input.requestMediaDataWhenReady(on: queue) { [self] in
                guard !finished else { return }
                while input.isReadyForMoreMediaData {
                    guard index < samples.count else {
                        input.markAsFinished()
                        finished = true
                        continuation.resume()
                        return
                    }
                    let ok = input.append(samples[index])
                    index += 1
                    if !ok {
                        input.markAsFinished()
                        finished = true
                        continuation.resume()
                        return
                    }
                }
            }
        }
    }
}
