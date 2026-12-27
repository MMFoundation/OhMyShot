import AVFoundation
import CoreMedia
import Foundation

/// One converter per serial sample queue. Keep the resampler running across adjacent buffers
/// to preserve fractional samples and reset it at a clock discontinuity or a format change.
final class LivePCMConverter {
    private var converter: AVAudioConverter?
    private var expectedInput: Double?
    private var timeline = LivePCMClock()
    private let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(LivePCM.rate),
                                       channels: 2, interleaved: true)

    func convert(_ sample: CMSampleBuffer, clock: CMClock? = nil) throws -> LivePCM? {
        let host = CMClockGetHostTimeClock()
        let pts = sample.presentationTimeStamp
        let time = clock.map { CMSyncConvertTime(pts, from: $0, to: host) } ?? pts
        guard time.isNumeric, time.seconds.isFinite, sample.isValid, CMSampleBufferDataIsReady(sample),
              let description = sample.formatDescription, let asbd = description.audioStreamBasicDescription,
              asbd.mFormatID == kAudioFormatLinearPCM, (8_000...384_000).contains(asbd.mSampleRate),
              (1...32).contains(asbd.mChannelsPerFrame), (1...256).contains(asbd.mBytesPerFrame),
              (1...32_768).contains(sample.numSamples), let target else { throw LiveInputError.invalidFormat }
        let format = AVAudioFormat(cmAudioFormatDescription: description)
        let input = try Self.copy(sample, format: format)
        let stamp = time.seconds
        if converter?.inputFormat != format {
            guard let engine = AVAudioConverter(from: format, to: target) else { throw LiveInputError.invalidFormat }
            engine.primeMethod = .none
            engine.channelMap = format.channelCount == 1 ? [0, 0] : [0, 1]
            converter = engine
            timeline = LivePCMClock()
        }
        guard let converter else { throw LiveInputError.invalidFormat }
        if let expectedInput, abs(stamp - expectedInput) > 0.002 {
            converter.reset()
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
        guard output.frameLength > 0, let data = output.floatChannelData?[0] else { return nil }
        let length = Int(output.frameLength)
        let span = try timeline.next(at: stamp, frames: length)
        // floatChannelData borrows the buffer's allocation. The pointer alone cannot
        // keep it alive across the interpolation and copy in an optimized build.
        return withExtendedLifetime(output) {
            let stereo = UnsafeBufferPointer(start: data, count: length * 2)
            return LivePCM(samples: Self.samples(stereo, frames: span.frames), hostTime: span.hostTime)
        }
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

    private static func copy(_ sample: CMSampleBuffer, format: AVAudioFormat) throws -> AVAudioPCMBuffer {
        let frames = AVAudioFrameCount(sample.numSamples)
        guard let input = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else {
            throw LiveInputError.invalidFormat
        }
        input.frameLength = frames
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(frames),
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
