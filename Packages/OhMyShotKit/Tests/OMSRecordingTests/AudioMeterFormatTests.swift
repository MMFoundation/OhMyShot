import CoreAudio
import CoreMedia
import Testing
@testable import OMSRecording

struct AudioMeterFormatTests {
    private static func sample(_ value: UInt16, flags: AudioFormatFlags) throws -> CMSampleBuffer {
        var format = AudioStreamBasicDescription(
            mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM, mFormatFlags: flags | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0
        )
        var description: CMAudioFormatDescription?
        try #require(CMAudioFormatDescriptionCreate(
            allocator: nil, asbd: &format, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil,
            formatDescriptionOut: &description
        ) == 0)
        var data: CMBlockBuffer?
        try #require(CMBlockBufferCreateWithMemoryBlock(
            allocator: nil, memoryBlock: nil, blockLength: 2, blockAllocator: nil, customBlockSource: nil,
            offsetToData: 0, dataLength: 2, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &data
        ) == 0)
        let block = try #require(data)
        var sample = value
        try #require(CMBlockBufferReplaceDataBytes(with: &sample, blockBuffer: block, offsetIntoDestination: 0, dataLength: 2) == 0)
        return try CMSampleBuffer(
            dataBuffer: block, formatDescription: description, numSamples: 1,
            sampleTimings: [.init(duration: CMTime(value: 1, timescale: 48_000), presentationTimeStamp: .zero, decodeTimeStamp: .invalid)],
            sampleSizes: [2]
        )
    }

    @Test func unsignedSilenceAndBigEndianPCMDoNotRegisterAsLoudNativeSamples() throws {
        let unsigned = try Self.sample(0x8000, flags: 0)
        let bigEndian = try Self.sample(0x8000, flags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsBigEndian)
        let signed = try Self.sample(0x4000, flags: kAudioFormatFlagIsSignedInteger)
        #expect(AudioLevel.rms(of: unsigned) == nil)
        #expect(AudioLevel.rms(of: bigEndian) == nil)
        #expect(AudioLevel.rms(of: signed) == 0.5)
        #expect(try #require(AudioLevel.rms(of: TestMedia.audio(at: 0))) > 0)
    }
}
