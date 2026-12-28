import AVFoundation
import CoreMedia
import Foundation

/// One converter per serial sample queue. Keep the resampler running across adjacent buffers
/// to preserve fractional samples and reset it at a clock discontinuity or a format change.
final class LivePCMConverter {
    private var converter: AVAudioConverter?
    private var expectedInput: Double?
    private var timeline = LivePCMClock()
    private var filterFrames = 0
    private var pendingFrames = 0.0
    private var pendingStart: Double?
    private var boundary = LiveAudioBoundary()
    private let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(LivePCM.rate),
                                       channels: 2, interleaved: true)

    func convert(_ sample: CMSampleBuffer, clock: CMClock? = nil,
                 boundary: LiveAudioBoundary = LiveAudioBoundary()) throws -> LivePCM? {
        let host = CMClockGetHostTimeClock()
        let pts = sample.presentationTimeStamp
        let time = clock.map { CMSyncConvertTime(pts, from: $0, to: host) } ?? pts
        guard time.isNumeric, time.seconds.isFinite, sample.isValid, CMSampleBufferDataIsReady(sample),
              let description = sample.formatDescription, let asbd = description.audioStreamBasicDescription,
              asbd.mFormatID == kAudioFormatLinearPCM, (8_000...384_000).contains(asbd.mSampleRate),
              (1...32).contains(asbd.mChannelsPerFrame), (1...256).contains(asbd.mBytesPerFrame),
              (1...32_768).contains(sample.numSamples), let target else { throw LiveInputError.invalidFormat }
        if self.boundary != boundary {
            // Only the serial sample queue touches the converter. A rapid mute/unmute
            // between callbacks must also discard the previous resampling filter tail.
            self.boundary = boundary
            converter = nil
            expectedInput = nil
            timeline = LivePCMClock()
        }
        guard !boundary.muted else { return nil }
        // Remove the private prefix at its native sample rate. Filtering a complete
        // block before trimming would carry private samples into the allowed suffix.
        var rate = asbd.mSampleRate
        if let clock, let cutoff = boundary.notBefore, time.seconds < cutoff {
            rate *= CMSyncGetRelativeRate(clock, relativeTo: host)
            guard rate.isFinite, rate > 0 else { throw LiveInputError.invalidFormat }
        }
        let skip = boundary.skippedFrames(start: time.seconds, rate: rate, count: sample.numSamples)
        guard skip < sample.numSamples else { return nil }
        let format = AVAudioFormat(cmAudioFormatDescription: description)
        let input = try Self.copy(sample, format: format, skipping: skip)
        let stamp = time.seconds + Double(skip) / rate
        if converter?.inputFormat != format {
            guard let engine = AVAudioConverter(from: format, to: target) else { throw LiveInputError.invalidFormat }
            engine.primeMethod = .none
            engine.channelMap = format.channelCount == 1 ? [0, 0] : [0, 1]
            // In real-time mode the trailing latency and the leading filter
            // support can both bring earlier input into a new output packet.
            filterFrames = 0
            if format.sampleRate != target.sampleRate {
                let prime = engine.primeInfo
                let support = Double(prime.leadingFrames) + Double(prime.trailingFrames)
                filterFrames = Int(ceil(support * target.sampleRate / format.sampleRate))
                guard filterFrames <= LiveMixer.capacity else { throw LiveInputError.invalidFormat }
            }
            converter = engine
            pendingFrames = 0
            pendingStart = nil
            timeline = LivePCMClock()
        }
        guard let converter else { throw LiveInputError.invalidFormat }
        if let expectedInput, abs(stamp - expectedInput) > 0.002 {
            converter.reset()
            pendingFrames = 0
            pendingStart = nil
            timeline = LivePCMClock()
        }
        expectedInput = stamp + Double(input.frameLength) / format.sampleRate
        let capacity = AVAudioFrameCount(ceil(Double(input.frameLength) * target.sampleRate / format.sampleRate)) + 64
        guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else {
            throw LiveInputError.invalidFormat
        }
        var supplied = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, inputStatus in
            if supplied {
                inputStatus.pointee = .noDataNow
                return nil
            }
            supplied = true
            inputStatus.pointee = .haveData
            return input
        }
        guard status != .error, error == nil else { throw LiveInputError.invalidFormat }
        // Keep fractional phase and any buffered native input across callbacks.
        // At some ratios a single conversion returns fewer frames than requested.
        let buffered = max(0, pendingFrames)
        pendingFrames += Double(input.frameLength) * target.sampleRate / format.sampleRate - Double(output.frameLength)
        guard abs(pendingFrames) <= Double(LiveMixer.capacity) else { throw LiveInputError.invalidFormat }
        guard output.frameLength > 0, let data = output.floatChannelData?[0] else {
            if pendingStart == nil { pendingStart = Self.firstSignal(input, at: stamp, rate: rate) }
            return nil
        }
        let length = Int(output.frameLength)
        let span = try timeline.next(at: stamp, frames: length)
        // floatChannelData borrows the buffer's allocation. The pointer alone cannot
        // keep it alive across the interpolation and copy in an optimized build.
        return withExtendedLifetime(output) {
            let stereo = UnsafeBufferPointer(start: data, count: length * 2)
            var block = LivePCM(samples: Self.samples(stereo, frames: span.frames), hostTime: span.hostTime)
            // The interpolator maps both endpoints. With expansion the first frame
            // has the greatest advance, with compression the last frame does.
            let first = Int((span.hostTime * target.sampleRate).rounded())
            let advance = Int((stamp * target.sampleRate).rounded(.up)) - first + max(0, length - span.frames)
            let delay = max(0, first - Int((stamp * target.sampleRate).rounded(.down)) + max(0, span.frames - length))
            let history = filterFrames + Int(ceil(buffered))
            let tail = filterFrames + max(0, Int(ceil(pendingFrames)))
            let delayed = delay + history > 0 || tail > 0
            guard advance > 0 || delayed else { return block }
            let current = delayed ? Self.firstSignal(input, at: stamp, rate: rate) : stamp
            // A partial conversion can return buffered samples at the next
            // packet's timestamp. Keep their original capture boundary across that gap.
            let signal = pendingStart ?? current
            if pendingFrames < 1 { pendingStart = nil }
            else { pendingStart = buffered > Double(length) ? signal : current }
            guard advance > 0 || signal != nil else { return block }
            block.captureTiming = [.init(range: first..<(first + span.frames), capturedAt: signal ?? stamp,
                                         advance: max(0, advance), delay: signal == nil ? 0 : delay + history,
                                         tail: signal == nil ? 0 : tail)]
            return block
        }
    }

    /// Silence has no filter tail. Preserve an attack at the exact instant a sink
    /// starts, even if the capture packet also contains an earlier silent prefix.
    /// Check the native input: its last samples may still be inside the resampler.
    private static func firstSignal(_ input: AVAudioPCMBuffer, at stamp: Double, rate: Double) -> Double? {
        let bytes = Int(input.format.streamDescription.pointee.mBytesPerFrame)
        guard input.format.commonFormat != .otherFormat, bytes > 0 else { return stamp }
        var first = Int(input.frameLength)
        for channel in UnsafeMutableAudioBufferListPointer(input.mutableAudioBufferList) {
            guard let data = channel.mData, Int(channel.mDataByteSize) >= first * bytes else { return stamp }
            let values = UnsafeRawBufferPointer(start: data, count: first * bytes)
            if let index = values.firstIndex(where: { $0 != 0 }) {
                first = index / bytes
                if first == 0 { return stamp }
            }
        }
        return first < input.frameLength ? stamp + Double(first) / rate : nil
    }

    /// Spread a clock correction over the packet instead of dropping or duplicating a
    /// sample at the boundary. Both channels use the same interpolation and endpoints.
    private static func samples(_ input: UnsafeBufferPointer<Float>, frames: Int) -> [Float] {
        let count = input.count / 2
        guard frames != count else { return input.map { $0.isFinite ? $0 : 0 } }
        let step = Double(count - 1) / Double(frames - 1)
        var output = [Float](repeating: 0, count: frames * 2)
        for frame in 0..<frames {
            let position = Double(frame) * step
            let first = min(Int(position), count - 1)
            let second = min(first + 1, count - 1)
            let weight = Float(position - Double(first))
            for channel in 0..<2 {
                let value = input[first * 2 + channel] * (1 - weight) + input[second * 2 + channel] * weight
                output[frame * 2 + channel] = value.isFinite ? value : 0
            }
        }
        return output
    }

    private static func copy(_ sample: CMSampleBuffer, format: AVAudioFormat, skipping skip: Int) throws -> AVAudioPCMBuffer {
        let frames = AVAudioFrameCount(sample.numSamples - skip)
        guard let input = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else {
            throw LiveInputError.invalidFormat
        }
        input.frameLength = frames
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: Int32(skip), frameCount: Int32(frames),
                                                          into: input.mutableAudioBufferList) == noErr else {
            throw LiveInputError.invalidFormat
        }
        return input
    }
}

/// Hardware and host clocks run at slightly different rates. A timestamp-only correction
/// would leave holes or overlaps in the mixer's sample history, so vary the packet length
/// by a bounded amount instead. Discontinuities start a new span on the observed clock.
struct LivePCMClock {
    private var nextFrame: Int?

    mutating func next(at time: Double, frames: Int) throws -> (hostTime: Double, frames: Int) {
        let rate = Double(LivePCM.rate)
        let observed = time * rate
        guard observed.isFinite, abs(observed) < Double(Int.max / 4), (1...262_144).contains(frames) else {
            throw LiveInputError.invalidFormat
        }
        var start = nextFrame ?? Int(observed.rounded())
        if abs(observed - Double(start)) > 0.002 * rate { start = Int(observed.rounded()) }
        let error = Int(observed - Double(start))
        let limit = min(max(0, frames - 2), (frames + 499) / 500)
        let corrected = frames + min(limit, max(-limit, error))
        nextFrame = start + corrected
        return (Double(start) / rate, corrected)
    }
}
