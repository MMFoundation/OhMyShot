import CoreMedia
import CoreVideo
import Foundation
import Synchronization
import VideoToolbox

enum LiveEncodingError: Error, Equatable {
    case invalidFormat, invalidFrame, invalidAudio, noVideo
    case videoEncoder, audioEncoder, writer, audioOverrun, oversizedFrame
    case invalidDestination
}

extension LiveFormat {
    var frameInterval: CMTime { CMTime(value: 1, timescale: CMTimeScale(framesPerSecond)) }

    /// Four outstanding UHD BGRA frames retain about 127 MiB of the shared Program pool.
    /// When a software stream would exceed 64 MiB, keep one frame in flight and the newest
    /// pending frame. Smaller streams and the local movie keep the usual burst capacity.
    var prefersLatestStreamFrame: Bool {
        encoder == .software && isValid && width * height * 4 * 4 > 64 * 1024 * 1024
    }

    var encoderSpecification: [String: Bool] {
        switch encoder {
        case .automatic: [:]
        case .hardware: [kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder as String: true]
        case .software: [kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder as String: false]
        }
    }
}

/// All mutations, including the start of finalization, run on one serial queue per output.
/// A busy disk must never hold up the stream, or a slow encoder hold up the program canvas.
protocol LiveEncodingTarget: AnyObject, Sendable {
    var failed: Bool { get }
    func write(_ frame: LiveFrame, at time: CMTime) throws(LiveEncodingError) -> Bool
    func write(_ samples: ArraySlice<Float>, at startFrame: Int64) throws(LiveEncodingError)
    func close(_ completion: @escaping @Sendable (LiveEncodingError?) -> Void)
}

final class LiveEncodingQueue: Sendable {
    private struct State {
        var videoCount = 0
        var pendingVideo: [(LiveFrame, CMTime)] = []
        var audioCount = 0
        var pendingSamples = 0
        var dropped = 0
        var lastVideo: CMTime?
        var nextAudio: Int64 = 0
        var closing = false
        var closed = false
        var failure: LiveEncodingError?
        var waiters: [CheckedContinuation<Void, any Error>] = []
    }

    private let state = Mutex(State())
    private let worker: DispatchQueue
    private let target: any LiveEncodingTarget
    private let format: LiveFormat
    private let audioEnabled: Bool
    private let preferLatestVideo: Bool

    init(label: String, target: any LiveEncodingTarget, format: LiveFormat, audio: Bool,
         preferLatestVideo: Bool = false) {
        worker = DispatchQueue(label: label, qos: .userInitiated, autoreleaseFrequency: .workItem)
        self.target = target
        self.format = format
        self.preferLatestVideo = preferLatestVideo
        audioEnabled = audio
    }

    var droppedFrames: Int { state.withLock { $0.dropped } }
    var failure: LiveEncodingError? { state.withLock { $0.failure } }
    var failed: Bool { failure != nil || target.failed }

    // The lock protects admission and enqueueing together. No frame can slip behind close().
    func append(video: LiveFrame, at seconds: Double) {
        state.withLock { state in
            guard !state.closing, state.failure == nil else { return }
            guard CVPixelBufferGetWidth(video.buffer) == format.width,
                  CVPixelBufferGetHeight(video.buffer) == format.height,
                  CVPixelBufferGetPixelFormatType(video.buffer) == kCVPixelFormatType_32BGRA else {
                state.failure = .invalidFrame
                return
            }
            guard Self.valid(seconds) else {
                state.dropped += 1
                return
            }
            let time = CMTime(seconds: seconds, preferredTimescale: 90_000)
            if let last = state.lastVideo, time <= last {
                state.dropped += 1
                return
            }
            if state.videoCount >= (preferLatestVideo ? 2 : 4) {
                // Only replace a picture the worker has not started. The very first picture
                // and queued audio stay in order. A replaced picture counts as an encoder drop.
                if preferLatestVideo, !state.pendingVideo.isEmpty {
                    state.pendingVideo[state.pendingVideo.count - 1] = (video, time)
                    state.lastVideo = time
                }
                state.dropped += 1
                return
            }
            state.lastVideo = time
            state.pendingVideo.append((video, time))
            state.videoCount += 1
            worker.async { [self] in
                let (picture, timestamp) = self.state.withLock { $0.pendingVideo.removeFirst() }
                defer { self.state.withLock { $0.videoCount -= 1 } }
                do throws(LiveEncodingError) {
                    if try !target.write(picture, at: timestamp) {
                        self.state.withLock { $0.dropped += 1 }
                    }
                } catch { fail(error) }
            }
        }
    }

    func append(audio: LivePCM, at seconds: Double) {
        guard audioEnabled, !audio.samples.isEmpty, Self.valid(seconds) else { return }
        state.withLock { state in
            guard !state.closing, state.failure == nil else { return }
            guard audio.samples.count.isMultiple(of: 2), audio.frames <= LivePCM.rate else {
                state.failure = .invalidAudio
                return
            }
            // Capture time has already been converted to this output's origin by the producer.
            let requested = Int64((seconds * Double(LivePCM.rate)).rounded())
            let start = max(state.nextAudio, requested)
            let end = requested + Int64(audio.frames)
            guard start < end else { return }
            guard state.audioCount < 64, state.pendingSamples + audio.frames <= 2 * LivePCM.rate else {
                // Unlike a skipped image, sustained lost audio cannot be hidden by holding a frame.
                state.failure = .audioOverrun
                return
            }
            state.nextAudio = end
            state.audioCount += 1
            state.pendingSamples += audio.frames
            let skip = Int(start - requested) * 2
            worker.async { [self] in
                defer {
                    self.state.withLock {
                        $0.audioCount -= 1
                        $0.pendingSamples -= audio.frames
                    }
                }
                do throws(LiveEncodingError) {
                    let samples = audio.samples.dropFirst(skip)
                    guard samples.allSatisfy(\.isFinite) else { throw .invalidAudio }
                    try target.write(samples, at: start)
                } catch { fail(error) }
            }
        }
    }

    private static func valid(_ seconds: Double) -> Bool {
        // Leave ample space for both 90 kHz and 48 kHz clocks, even on malformed input.
        seconds >= 0 && seconds < Double(Int64.max / 90_000 - 1)
    }

    private func fail(_ error: LiveEncodingError) {
        state.withLock { if $0.failure == nil { $0.failure = error } }
    }

    /// Concurrent callers await the same flush. Cancellation of a UI task cannot abandon a partial movie.
    func finish() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            state.withLock { state in
                if state.closed {
                    if let error = state.failure { continuation.resume(throwing: error) }
                    else { continuation.resume() }
                    return
                }
                state.waiters.append(continuation)
                guard !state.closing else { return }
                state.closing = true
                worker.async { [self] in
                    target.close { [self] error in complete(error) }
                }
            }
        }
    }

    private func complete(_ error: LiveEncodingError?) {
        let (waiters, failure) = state.withLock { state in
            if state.failure == nil { state.failure = error }
            state.closed = true
            defer { state.waiters.removeAll() }
            return (state.waiters, state.failure)
        }
        for waiter in waiters {
            if let failure { waiter.resume(throwing: failure) }
            else { waiter.resume() }
        }
    }
}
