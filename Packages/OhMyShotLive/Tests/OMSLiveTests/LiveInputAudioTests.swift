import AVFoundation
import CoreMedia
import Foundation
import Testing
@testable import OMSLive

struct LiveInputAudioTests {
    private func sample(rate: Int = 48_000, frames: Int = 480, channels: Int = 2, planar: Bool = false,
                        signed: Bool = false, start: Double = 200, left: Float = 0.25, right: Float = -0.5) throws -> CMSampleBuffer {
        let format = try #require(AVAudioFormat(commonFormat: signed ? .pcmFormatInt16 : .pcmFormatFloat32,
                                                sampleRate: Double(rate), channels: UInt32(channels), interleaved: !planar))
        // Each parallel case owns its sample storage until Core Media copies the bytes.
        let samples = (0..<(frames * channels)).map { index in
            (planar ? index / frames : index % channels) == 0 ? left : right
        }
        let block: CMBlockBuffer
        if signed {
            let integers = samples.map { Int16($0 * 32_768) }
            block = try integers.withUnsafeBytes(Self.audioBlock)
        } else {
            block = try samples.withUnsafeBytes(Self.audioBlock)
        }
        var result: CMSampleBuffer?
        let time = CMTime(seconds: start, preferredTimescale: CMTimeScale(rate))
        let status = CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil, dataBuffer: block, formatDescription: format.formatDescription,
            sampleCount: frames, presentationTimeStamp: time, packetDescriptions: nil, sampleBufferOut: &result
        )
        try #require(status == noErr)
        return try #require(result)
    }

    private static func audioBlock(_ samples: UnsafeRawBufferPointer) throws -> CMBlockBuffer {
        var result: CMBlockBuffer?
        let allocation = CMBlockBufferCreateWithMemoryBlock(
            allocator: nil, memoryBlock: nil, blockLength: samples.count, blockAllocator: nil, customBlockSource: nil,
            offsetToData: 0, dataLength: samples.count, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &result
        )
        try #require(allocation == noErr)
        let block = try #require(result)
        let data = try #require(samples.baseAddress)
        try #require(CMBlockBufferReplaceDataBytes(with: data, blockBuffer: block,
                                                  offsetIntoDestination: 0, dataLength: samples.count) == noErr)
        return block
    }

    @Test(arguments: [false, true], [false, true])
    func readsStereoInEitherLayout(planar: Bool, signed: Bool) throws {
        let source = try sample(planar: planar, signed: signed)
        let block = try #require(try LivePCMConverter().convert(source, clock: CMClockGetHostTimeClock()))
        #expect(block.hostTime == 200)
        #expect(block.frames == 480)
        #expect(Array(block.samples.prefix(4)) == [0.25, -0.5, 0.25, -0.5])
    }

    @Test(arguments: [16_000, 44_100, 48_000, 96_000])
    func microphoneMonoFillsBothChannelsAndStaysOnHostTime(rate: Int) throws {
        let converter = LivePCMConverter()
        var total = 0
        var previousEnd = 200.0
        for index in 0..<25 {
            let source = try sample(rate: rate, frames: rate / 100, channels: 1, signed: true, start: 200 + Double(index) / 100)
            let block = try #require(try converter.convert(source))
            #expect(abs(block.hostTime - previousEnd) < 0.000_001)
            total += block.frames
            previousEnd = block.hostTime + Double(block.frames) / 48_000
            let center = block.frames / 2 * 2
            #expect(abs(block.samples[center] - 0.25) < 0.002)
            #expect(block.samples[center] == block.samples[center + 1])
        }
        #expect(abs(total - 12_000) <= 2)
    }

    @Test func aGapOrFormatChangeResetsTheInputTimeline() throws {
        let converter = LivePCMConverter()
        _ = try converter.convert(sample())
        let afterGap = try #require(try converter.convert(sample(start: 205)))
        #expect(afterGap.hostTime == 205)
        let afterChange = try #require(try converter.convert(sample(rate: 24_000, channels: 1, start: 206)))
        #expect(afterChange.hostTime == 206)
        #expect(abs(afterChange.frames - 960) <= 2)
    }

    @Test func smallClockDriftDoesNotAccumulateOverManyBlocks() throws {
        let converter = LivePCMConverter()
        var expectedStart = 200.0
        var sawCorrection = false
        for index in 0..<200 {
            let time = 200 + Double(index) * 0.010_005
            let source = try sample(start: time)
            let block = try #require(try converter.convert(source))
            #expect(abs(block.hostTime - source.presentationTimeStamp.seconds) <= 1.5 / 48_000)
            #expect(abs(block.hostTime - expectedStart) < 0.000_001)
            if block.frames != 480 {
                sawCorrection = true
                #expect(block.frames == 481)
                #expect(block.samples[480] == 0.25 && block.samples[481] == -0.5)
            }
            expectedStart = block.hostTime + Double(block.frames) / Double(LivePCM.rate)
        }
        #expect(sawCorrection)
    }

    @Test(arguments: [-100.0, 100.0])
    func thirtyMinutesOfHardwareClockSkewKeepsEveryPacketContiguous(ppm: Double) throws {
        var clock = LivePCMClock()
        let rate = Double(LivePCM.rate)
        let start = 25_000.0
        let step = 0.010 * (1 + ppm / 1_000_000)
        var expectedFrame = Int(start * rate)
        var maxError = 0.0
        for index in 0..<180_000 {
            let stamp = start + Double(index) * step
            let span = try clock.next(at: stamp, frames: 480)
            guard Int((span.hostTime * rate).rounded()) == expectedFrame, (479...481).contains(span.frames) else {
                Issue.record("Non-contiguous packet at index \(index)")
                return
            }
            maxError = max(maxError, abs(span.hostTime - stamp) * rate)
            expectedFrame += span.frames
        }
        #expect(maxError < 1.1)
        #expect(abs(Double(expectedFrame) - (start + 180_000 * step) * rate) < 1.1)
    }

    @Test func malformedSamplesDoNotPoisonTheMixer() throws {
        let block = try #require(try LivePCMConverter().convert(sample(left: .nan, right: .infinity)))
        let finite = block.samples.allSatisfy(\.isFinite)
        #expect(finite)
        let tooLarge = try sample(frames: 32_769)
        #expect(throws: LiveInputError.self) { try LivePCMConverter().convert(tooLarge) }
    }
}
