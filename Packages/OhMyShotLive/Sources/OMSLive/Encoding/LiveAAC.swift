import AVFoundation
import Foundation

/// One continuous AAC-LC converter per stream. The audio clock advances in source samples;
/// rounding each 1024-sample packet to a fixed number of milliseconds would accumulate drift.
final class LiveAAC {
    private let converter: AVAudioConverter
    private let destination: AVAudioCompressedBuffer
    private let emit: @Sendable (LivePacket) -> Void
    private var sentConfiguration = false
    private var nextInput: Int64?
    private var origin: Int64 = 0
    private var outputOffset: Int64 = 0

    init(emit: @escaping @Sendable (LivePacket) -> Void) throws {
        guard let source = LivePCM.encoderInputFormat,
              let aac = AVAudioFormat(settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: LivePCM.rate, AVNumberOfChannelsKey: 2,
              ]), let converter = AVAudioConverter(from: source, to: aac) else {
            throw LiveEncodingError.audioEncoder
        }
        converter.bitRate = 160_000
        converter.primeMethod = .none
        let size = converter.maximumOutputPacketSize
        guard size > 0 else { throw LiveEncodingError.audioEncoder }
        self.converter = converter
        destination = AVAudioCompressedBuffer(format: aac, packetCapacity: 1, maximumPacketSize: size)
        self.emit = emit
    }

    func write(_ samples: ArraySlice<Float>, at start: Int64) throws(LiveEncodingError) {
        if let nextInput, nextInput != start {
            // Keep a discontinuity in the timestamps. Never concatenate sound across a lost interval.
            try finish()
            converter.reset()
        }
        if nextInput == nil {
            origin = start
            outputOffset = -Int64(converter.primeInfo.leadingFrames)
        }
        let frames = AVAudioFrameCount(samples.count / 2)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: converter.inputFormat, frameCapacity: frames),
              let data = buffer.floatChannelData?.pointee else { throw .audioEncoder }
        buffer.frameLength = frames
        samples.withUnsafeBufferPointer { source in
            data.update(from: source.baseAddress!, count: source.count)
        }
        nextInput = start + Int64(frames)
        try convert(buffer)
    }

    func finish() throws(LiveEncodingError) {
        guard nextInput != nil else { return }
        try convert(nil)
        nextInput = nil
    }

    private func convert(_ input: AVAudioPCMBuffer?) throws(LiveEncodingError) {
        var supplied = false
        // A final flush can return extra packets from AAC priming and the partially filled tail.
        let limit = Int(input?.frameLength ?? 0) / 1024 + 8
        for _ in 0..<limit {
            destination.packetCount = 0
            destination.byteLength = 0
            var error: NSError?
            let status = converter.convert(to: destination, error: &error) { _, signal in
                guard let input else { signal.pointee = .endOfStream; return nil }
                guard !supplied else { signal.pointee = .noDataNow; return nil }
                supplied = true
                signal.pointee = .haveData
                return input
            }
            guard status != .error, error == nil else { throw .audioEncoder }
            if destination.packetCount > 0 { try emitPacket() }
            switch status {
            case .haveData: continue
            case .inputRanDry where input != nil && supplied: return
            case .endOfStream where input == nil: return
            default: throw .audioEncoder
            }
        }
        throw .audioEncoder
    }

    /// AAC-LC at 48 kHz, stereo. This format is fixed at converter creation, even
    /// if the first input block is still waiting for the capture delay.
    func emitConfiguration(at timestamp: UInt32) {
        guard !sentConfiguration else { return }
        sentConfiguration = true
        emit(LivePacket(kind: .audio, timestampMS: timestamp, payload: Data([0xaf, 0, 0x11, 0x90]), isConfiguration: true))
    }

    private func emitPacket() throws(LiveEncodingError) {
        // AAC-LC has 1024 PCM frames per packet. Skip only packets consisting entirely of
        // encoder delay. FLV has neither negative timestamps nor an edit list for that delay.
        defer { outputOffset += 1024 }
        guard outputOffset + 1024 > 0, let end = nextInput, origin + outputOffset < end else { return }
        let size = Int(destination.byteLength)
        guard size > 0, size <= destination.maximumPacketSize else { throw .audioEncoder }
        let sampleIndex = origin + max(0, outputOffset)
        let timestamp = UInt32(truncatingIfNeeded: (sampleIndex + 24) / 48)
        emitConfiguration(at: timestamp)
        var body = Data([0xaf, 1])
        body.append(destination.data.assumingMemoryBound(to: UInt8.self), count: size)
        emit(LivePacket(kind: .audio, timestampMS: timestamp, payload: body))
    }
}
