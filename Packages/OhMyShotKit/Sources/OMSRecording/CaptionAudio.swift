import AVFoundation
import CoreAudio
import CoreMedia
import Foundation
import OMSCore

/// An owned mono copy of a buffer accepted by the writer, on its pause-adjusted movie timeline.
/// Speech recognition can lag or be cancelled without retaining a capture pool buffer.
public struct CaptionAudio: Sendable {
    public let time: TimeInterval
    public let rate: Double
    public let samples: [Float]

    init(time: TimeInterval, rate: Double, samples: [Float]) {
        self.time = time
        self.rate = rate
        self.samples = samples
    }

    init?(_ sample: CMSampleBuffer, time: CMTime) {
        guard time.isNumeric, time >= .zero, let format = sample.formatDescription?.audioStreamBasicDescription,
              format.mFormatID == kAudioFormatLinearPCM, format.mSampleRate.isFinite, format.mSampleRate > 0,
              format.mFormatFlags & kAudioFormatFlagIsBigEndian == kAudioFormatFlagsNativeEndian else { return nil }
        let floating = format.mFormatFlags & kAudioFormatFlagIsFloat != 0
        guard floating ? format.mBitsPerChannel == 32
                : format.mBitsPerChannel == 16 && format.mFormatFlags & kAudioFormatFlagIsSignedInteger != 0 else { return nil }
        let frames = sample.numSamples
        guard (1...65_536).contains(frames), (1...32).contains(format.mChannelsPerFrame) else { return nil }
        let count = Int(format.mChannelsPerFrame)
        var mono = [Float](repeating: 0, count: frames)
        let copied = try? sample.withAudioBufferList { list, _ -> Int in
            var seen = 0
            for buffer in list {
                let channels = Int(buffer.mNumberChannels)
                guard let data = buffer.mData, channels > 0, seen + channels <= count,
                      Int(buffer.mDataByteSize) >= frames * channels * (floating ? 4 : 2) else { return 0 }
                for i in 0..<frames {
                    for channel in 0..<channels {
                        let index = i * channels + channel
                        mono[i] += floating ? data.assumingMemoryBound(to: Float.self)[index]
                            : Float(data.assumingMemoryBound(to: Int16.self)[index]) / 32768
                    }
                }
                seen += channels
            }
            return seen
        }
        guard copied == count else { return nil }
        if count > 1 { for i in mono.indices { mono[i] /= Float(count) } }
        self.init(time: time.seconds, rate: format.mSampleRate, samples: mono)
    }

    public func pcm() -> AVAudioPCMBuffer? {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = buffer.floatChannelData?[0] else { return nil }
        buffer.frameLength = buffer.frameCapacity
        samples.withUnsafeBufferPointer { if let source = $0.baseAddress { channel.update(from: source, count: $0.count) } }
        return buffer
    }
}

public extension RecordingCaptionSettings.Input {
    func track(microphone: Bool, system: Bool) -> RecordingWriter.Track? {
        switch self {
        case .automatic: microphone ? .microphone : (system ? .systemAudio : nil)
        case .microphone: microphone ? .microphone : nil
        case .system: system ? .systemAudio : nil
        }
    }
}
