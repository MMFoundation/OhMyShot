import AVFoundation
import CoreMedia
import Foundation
import Testing
@testable import OMSLive

/// Synthetic host timestamps and raw device buffers. No capture devices or permissions.
struct LiveMuteBoundaryTests {
    private let origin = 12_345.0

    private func time(_ offset: Double) -> Double { origin + offset / Double(LivePCM.rate) }

    private func mute(_ mixer: LiveMixer, _ input: LiveAudioInput, until time: Double) {
        var channel = LiveChannel()
        channel.muted = true
        mixer.set(channel, for: input)
        channel.muted = false
        mixer.set(channel, for: input, at: time)
    }

    @Test(arguments: LiveAudioInput.allCases)
    func delayedAndStraddlingSamplesAreTrimmedOnlyOnTheMutedInput(_ input: LiveAudioInput) {
        let mixer = LiveMixer()
        let other: LiveAudioInput = input == .computer ? .microphone : .computer
        mixer.push(LivePCM(samples: Array(repeating: 0.125, count: 12), hostTime: origin), from: other)
        mute(mixer, input, until: time(3.5))
        mixer.push(LivePCM(samples: [0.75, 0.75, 0.75, 0.75], hostTime: origin), from: input)
        let crossing = LivePCM(samples: [0.75, 0.75, 0.75, 0.75, 0.25, -0.25, 0.5, -0.5], hostTime: time(2))
        mixer.push(crossing, from: input)
        let mix = mixer.render(hostTime: origin, frames: 6)
        #expect(mix.samples == Array(repeating: 0.125, count: 8) + [0.375, -0.125, 0.625, -0.375])
    }

    @Test func exactSampleAndHalfSampleTimesUseTheOriginalCaptureInstant() {
        let mixer = LiveMixer()
        let first = time(0.5)
        mute(mixer, .microphone, until: time(0.75))
        // The two instants map to the same nearest mixer frame.
        mixer.push(LivePCM(samples: [1, 1, 0.5, 0.5], hostTime: first), from: .microphone)
        #expect(mixer.render(hostTime: first, frames: 2).samples == [0, 0, 0.5, 0.5])
        let edge = time(10)
        mute(mixer, .microphone, until: edge)
        mixer.push(LivePCM(samples: [1, 1, 0.25, 0.25], hostTime: time(9)), from: .microphone)
        #expect(mixer.render(hostTime: time(9), frames: 2).samples == [0, 0, 0.25, 0.25])
    }

    @Test func publicControlsUseTheSameClockAsCapturedAudio() {
        let mixer = LiveMixer()
        var channel = LiveChannel()
        channel.muted = true
        mixer.set(channel, for: .microphone)
        let before = LiveEngine.now - 0.010
        channel.muted = false
        mixer.set(channel, for: .microphone)
        let after = LiveEngine.now + 0.010
        for stamp in [before, after] {
            mixer.push(LivePCM(samples: [0.75, 0.75], hostTime: stamp), from: .microphone)
        }
        #expect(mixer.render(hostTime: before, frames: 1).samples == [0, 0])
        #expect(mixer.render(hostTime: after, frames: 1).samples == [0.75, 0.75])
    }

    @Test(arguments: LiveAudioInput.allCases)
    func repeatedMuteAndResetInvalidateInFlightConversions(_ input: LiveAudioInput) {
        let mixer = LiveMixer()
        mute(mixer, input, until: time(1))
        let first = mixer.captureBoundary(for: input)
        mixer.push(LivePCM(samples: [0.5, 0.5], hostTime: time(2)), from: input)
        mute(mixer, input, until: time(5))
        let second = mixer.captureBoundary(for: input)
        mixer.push(LivePCM(samples: [1, 1], hostTime: time(5)), from: input, convertedUnder: first)
        #expect(mixer.render(hostTime: origin, frames: 6).samples.allSatisfy { $0 == 0 })
        mixer.reset(input)
        mixer.push(LivePCM(samples: [1, 1], hostTime: time(6)), from: input, convertedUnder: second)
        mixer.push(LivePCM(samples: [1, 1], hostTime: time(4)), from: input)
        mixer.push(LivePCM(samples: [0.125, 0.125], hostTime: time(7)), from: input)
        #expect(mixer.render(hostTime: time(4), frames: 4).samples == [0, 0, 0, 0, 0, 0, 0.125, 0.125])
    }

    @Test(arguments: [16_000, 44_100, 48_000, 96_000], LiveAudioInput.allCases)
    func nativeSamplesAndResamplerHistoryCannotCrossUnmute(rate: Int, input: LiveAudioInput) throws {
        let mixer = LiveMixer()
        let lease = LiveInputLease(key: .audio(input), policy: input == .computer ? .computer : .microphone,
                                   mixer: mixer) { _ in Issue.record("Unexpected audio failure") }
        lease.started(at: origin)
        let converter = LivePCMConverter()
        let clock = input == .microphone ? CMClockGetHostTimeClock() : nil
        func deliver(_ index: Int, prefix: Int = 0, rest: Float = 0) throws {
            let raw = try sample(rate: rate, start: origin + Double(index) / 100,
                                 privateFrames: prefix, rest: rest, planar: input == .computer)
            try lease.deliver(raw, using: converter, clock: clock)
        }
        // Prime with a nonzero signal, then toggle twice between callbacks.
        try deliver(0, rest: 0.75)
        mute(mixer, input, until: origin + 0.010)
        try deliver(1)
        #expect(mixer.render(hostTime: origin + 0.010, frames: 480).samples.allSatisfy { $0 == 0 })

        // A fully late packet and a straddling packet must never prime the filter
        // with the private prefix. The next valid block must still be audible.
        let prefix = rate / 200
        let cutoff = origin + 0.030 + (Double(prefix) - 0.5) / Double(rate)
        mute(mixer, input, until: cutoff)
        try deliver(2, rest: 0.75)
        try deliver(3, prefix: prefix)
        try deliver(4)
        try deliver(5, rest: 0.25)
        let silence = mixer.render(hostTime: origin + 0.020, frames: 1_440)
        #expect(silence.samples.allSatisfy { $0 == 0 })
        let audible = mixer.render(hostTime: origin + 0.050, frames: 480)
        #expect(abs(audible.samples[480] - 0.25) < 0.002)
    }

    @Test(arguments: [16_000, 44_100, 48_000, 96_000], LiveAudioInput.allCases)
    func aNewOutputNeverInheritsEarlierCaptureOrResamplerHistory(rate: Int, input: LiveAudioInput) throws {
        for shift in [0, -24, -48, -90, -120, 48] {
            let mixer = LiveMixer()
            let lease = LiveInputLease(key: .audio(input), policy: input == .computer ? .computer : .microphone,
                                       mixer: mixer) { _ in Issue.record("Unexpected audio failure") }
            lease.started(at: origin)
            let converter = LivePCMConverter()
            func deliver(_ stamp: Double, value: Float) throws -> Double {
                let raw = try sample(rate: rate, start: stamp, privateFrames: 0, rest: value, planar: input == .computer)
                try lease.deliver(raw, using: converter, clock: input == .microphone ? CMClockGetHostTimeClock() : nil)
                return raw.presentationTimeStamp.seconds
            }
            for index in 0..<5 { _ = try deliver(origin + Double(index) / 100, value: 0) }
            // Only the existing output is allowed the 10 ms marker. A later,
            // quieter marker must still be audible on both outputs.
            let start = try deliver(time(2_400 + Double(shift)), value: 0.75) + 0.010
            for index in 0..<5 {
                _ = try deliver(start + Double(index) / 100, value: index == 3 ? 0.25 : 0)
            }
            var existing = LiveTimeline(audioOrigin: origin)
            var fresh = LiveTimeline(audioOrigin: start)
            let split = Int(((start - origin) * Double(LivePCM.rate)).rounded()) + 4
            var captured = [Float]()
            var original = [Float]()
            // Split across two mixer ticks so the filter tail extends past the first.
            for range in [0..<split, split..<5_000] {
                let pcm = mixer.render(hostTime: time(Double(range.lowerBound)), frames: range.count)
                let previous = existing.audio(pcm)
                #expect(previous?.0.samples == pcm.samples)
                original += pcm.samples
                if let (block, _) = fresh.audio(pcm) { captured += block.samples }
            }
            #expect(original.contains { $0 > 0.6 })
            #expect(captured.prefix(2_400).allSatisfy { $0 == 0 })
            #expect(captured.suffix(1_080).contains { $0 > 0.2 })
            #expect(captured.count == (5_000 - split + 4) * 2)
        }
    }

    @Test(arguments: [16_000, 44_100, 48_000, 96_000], [false, true])
    func startingWithNoEarlierSignalKeepsTheRealAttack(rate: Int, afterSilence: Bool) throws {
        let mixer = LiveMixer()
        let lease = LiveInputLease(key: .audio(.microphone), policy: .microphone, mixer: mixer) { _ in }
        lease.started(at: origin - 0.010)
        let converter = LivePCMConverter()
        if afterSilence {
            let silent = try sample(rate: rate, start: origin - 0.010, privateFrames: 0, rest: 0, planar: false)
            try lease.deliver(silent, using: converter)
        }
        let prefix = afterSilence ? rate / 200 : 0
        let first = try sample(rate: rate, start: origin, privateFrames: prefix, rest: 0.5, planar: false, prefixValue: 0)
        try lease.deliver(first, using: converter)
        let mixed = mixer.render(hostTime: origin, frames: 480)
        let start = origin + Double(prefix) / Double(rate)
        let offset = Int(((start - origin) * Double(LivePCM.rate)).rounded())
        var stream = LiveTimeline(audioOrigin: start)
        let starting = stream.audio(mixed)
        #expect(starting?.0.samples == Array(mixed.samples.dropFirst(offset * 2)))
        #expect(starting?.1 == 0)
        #expect(mixed.samples.contains { $0 > 0.4 })
    }

    @Test(arguments: [8_000, 16_000, 44_100])
    func bufferedOutputFromALargeFirstPacketRetainsItsCaptureTime(rate: Int) throws {
        // At these ratios the converter may initially return only 4,096 frames
        // and place the rest of the first signal in the following callback.
        let frames = rate == 44_100 ? 4_096 : rate * 128 / 1_000
        let duration = Double(frames) / Double(rate)
        let mixer = LiveMixer()
        let converter = LivePCMConverter()
        let lease = LiveInputLease(key: .audio(.microphone), policy: .microphone, mixer: mixer) { _ in }
        lease.started(at: origin)
        for (i, value) in [Float(0.75), 0, 0, 0.25].enumerated() {
            let raw = try sample(rate: rate, start: origin + Double(i) * duration, privateFrames: 0,
                                 rest: value, planar: false, frameCount: frames)
            try lease.deliver(raw, using: converter)
        }
        let count = Int(duration * Double(LivePCM.rate))
        let mix = mixer.render(hostTime: origin, frames: 4 * count)
        var fresh = LiveTimeline(audioOrigin: origin + duration)
        let result = fresh.audio(mix)
        let output = try #require(result).0
        #expect(mix.samples.contains { $0 > 0.6 })
        #expect(output.samples.prefix(2 * count).allSatisfy { $0 == 0 })
        #expect(output.samples.contains { $0 > 0.2 })
    }

    @Test func mutedMicrophoneReceivesHeartbeatsButStillFailsIfCallbacksStop() throws {
        let mixer = LiveMixer()
        var channel = LiveChannel()
        channel.muted = true
        mixer.set(channel, for: .microphone)
        let lease = LiveInputLease(key: .audio(.microphone), policy: .microphone, mixer: mixer) { _ in }
        lease.started(at: origin)
        let converter = LivePCMConverter()
        let raw = try sample(rate: 48_000, start: origin, privateFrames: 480, rest: 0, planar: false)
        try lease.deliver(raw, using: converter, at: origin + 4)
        lease.validate(at: origin + 8)
        #expect(lease.active)
        #expect(mixer.render(hostTime: origin, frames: 480).samples.allSatisfy { $0 == 0 })
        lease.validate(at: origin + 10)
        #expect(!lease.active)
    }

    @Test(arguments: [16_000, 44_100, 48_000, 96_000], LiveAudioInput.allCases)
    func retimingNeverMovesANativePacketAcrossStop(rate: Int, input: LiveAudioInput) throws {
        let mixer = LiveMixer()
        let lease = LiveInputLease(key: .audio(input), policy: input == .computer ? .computer : .microphone,
                                   mixer: mixer) { _ in Issue.record("Unexpected audio failure") }
        lease.started(at: origin)
        let converter = LivePCMConverter()
        let clock = input == .microphone ? CMClockGetHostTimeClock() : nil
        for index in 0..<5 {
            let raw = try sample(rate: rate, start: origin + Double(index) / 100,
                                 privateFrames: 0, rest: 0, planar: input == .computer)
            try lease.deliver(raw, using: converter, clock: clock)
        }
        // The clock smooths a 1.875 ms gap to keep the running output contiguous.
        // Every nonzero sample in this packet was captured after the other output stopped.
        let marker = try sample(rate: rate, start: time(2_490), privateFrames: 0, rest: 0.75,
                                planar: input == .computer)
        let stop = marker.presentationTimeStamp.seconds - 0.5 / Double(LivePCM.rate)
        try lease.deliver(marker, using: converter, clock: clock)
        var stopped = LiveTimeline(audioOrigin: origin)
        var running = LiveTimeline(audioOrigin: origin)
        let block = mixer.render(hostTime: origin, frames: 2_880)
        let clipped = stopped.audio(block, until: stop)
        let complete = running.audio(block)
        let end = try #require(clipped).0
        #expect(end.frames >= 2_400)
        #expect(end.samples.allSatisfy { $0 == 0 })
        let other = try #require(complete).0
        #expect(other.frames == block.frames)
        #expect(other.samples[2 * 2_700] > 0.7)
    }

    @Test func stopInsideACorrectedPacketKeepsItsPrefixAndLeavesLaterCleanPacketsAlone() throws {
        let mixer = LiveMixer()
        let lease = LiveInputLease(key: .audio(.microphone), policy: .microphone, mixer: mixer) { _ in }
        lease.started(at: origin)
        let converter = LivePCMConverter()
        func deliver(_ start: Int, prefix: Int = 0, rest: Float) throws {
            let raw = try sample(rate: 48_000, start: time(Double(start)),
                                 privateFrames: prefix, rest: rest, planar: false)
            try lease.deliver(raw, using: converter)
        }
        try deliver(0, rest: 0.25)
        try deliver(570, prefix: 240, rest: -0.75)
        try deliver(2_400, rest: 0.5) // Discontinuity starts a fresh, uncorrected packet.

        // Split the shifted packet across mixer ticks. Only its positive prefix is
        // eligible at sample 810. A later Stop in this same mix must keep its clean tail.
        let first = mixer.render(hostTime: origin, frames: 600)
        let second = mixer.render(hostTime: time(600), frames: 2_280)
        var early = LiveTimeline(audioOrigin: origin)
        _ = early.audio(first, until: time(810))
        let clipped = early.audio(second, until: time(810))
        let prefix = try #require(clipped).0
        #expect(prefix.frames == 120)
        #expect(prefix.samples.allSatisfy { $0 == 0.75 })

        var later = LiveTimeline(audioOrigin: origin)
        _ = later.audio(first)
        let tail = later.audio(second, until: time(2_640))
        let clean = try #require(tail).0
        #expect(clean.frames == 2_040)
        #expect(clean.samples.suffix(480).allSatisfy { $0 == 0.5 })
    }

    @MainActor @Test func reconnectKeepsTheCutoffAndRejectsTheOldDriver() async throws {
        let mixer = LiveMixer()
        let hub = LiveInputHub()
        defer { hub.stopAll() }
        func connect() async throws -> LiveInputLease {
            var active: LiveInputLease?
            try await hub.activate(.audio(.microphone), policy: .microphone, mixer: mixer) { lease in
                active = lease
                return NamedMicrophone("Synthetic")
            }
            return try #require(active)
        }
        let original = try await connect()
        mute(mixer, .microphone, until: origin + 0.010)
        hub.stopAudio(.microphone)
        mixer.reset(.microphone)
        let replacement = try await connect()
        let converter = LivePCMConverter()
        try replacement.deliver(sample(rate: 48_000, start: origin, privateFrames: 480, rest: 0, planar: false),
                                using: converter)
        try replacement.deliver(sample(rate: 48_000, start: origin + 0.010, privateFrames: 0, rest: 0.25, planar: false),
                                using: converter)
        original.deliver(LivePCM(samples: [1, 1], hostTime: origin + 0.010))
        let output = mixer.render(hostTime: origin, frames: 960)
        #expect(output.samples.prefix(960).allSatisfy { $0 == 0 })
        #expect(output.samples.suffix(960).allSatisfy { $0 == 0.25 })
    }

    @MainActor @Test(.timeLimit(.minutes(1)))
    func microphoneIdentityFollowsOnlySuccessfulConnections() async throws {
        let hub = LiveInputHub()
        defer { hub.stopAll() }
        let key = LiveInputKey.audio(.microphone)
        try await hub.activate(key, policy: .microphone) { _ in NamedMicrophone("USB") }
        #expect(hub.microphoneName == "USB")
        hub.stopAudio(.microphone)
        #expect(hub.microphoneName == nil)
        await #expect(throws: LiveInputError.self) {
            try await hub.activate(key, policy: .microphone) { _ in NamedMicrophone("Offline", unavailable: true) }
        }
        #expect(hub.microphoneName == nil)
        let (events, source) = AsyncStream<LiveAudioInput>.makeStream()
        defer { source.finish() }
        hub.onAudioFailure = { source.yield($0) }
        var active: LiveInputLease?
        try await hub.activate(key, policy: .microphone) { lease in
            active = lease
            return NamedMicrophone("Built-in")
        }
        #expect(hub.microphoneName == "Built-in")
        active?.fail()
        var failures = events.makeAsyncIterator()
        #expect(await failures.next() == .microphone)
        #expect(hub.microphoneName == nil)
        try await hub.activate(key, policy: .microphone) { _ in NamedMicrophone("USB") }
        hub.stopAll()
        #expect(hub.microphoneName == nil)
    }

    private func sample(rate: Int, start: Double, privateFrames: Int, rest: Float, planar: Bool,
                        prefixValue: Float = 0.75, frameCount: Int? = nil) throws -> CMSampleBuffer {
        let frames = frameCount ?? rate / 100
        let format = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(rate),
                                                channels: planar ? 2 : 1, interleaved: !planar))
        let channel = Array(repeating: prefixValue, count: privateFrames) + Array(repeating: rest, count: frames - privateFrames)
        let values = planar ? channel + channel : channel
        var buffer: CMBlockBuffer?
        let size = values.count * MemoryLayout<Float>.stride
        let status = CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: size,
                                                        blockAllocator: nil, customBlockSource: nil, offsetToData: 0,
                                                        dataLength: size, flags: 0, blockBufferOut: &buffer)
        try #require(status == noErr)
        let bytes = try #require(buffer)
        let copy = values.withUnsafeBytes {
            CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: bytes, offsetIntoDestination: 0, dataLength: size)
        }
        try #require(copy == noErr)
        let stamp = CMTime(seconds: start, preferredTimescale: CMTimeScale(rate))
        var result: CMSampleBuffer?
        let created = CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil, dataBuffer: bytes, formatDescription: format.formatDescription, sampleCount: frames,
            presentationTimeStamp: stamp, packetDescriptions: nil, sampleBufferOut: &result
        )
        try #require(created == noErr)
        return try #require(result)
    }
}

@MainActor
private final class NamedMicrophone: LiveInputDriver {
    let microphoneName: String?
    private let unavailable: Bool

    init(_ name: String, unavailable: Bool = false) {
        microphoneName = name
        self.unavailable = unavailable
    }

    func start() async throws {
        if unavailable { throw LiveInputError.unavailable }
    }

    func update(format: LiveFormat) async throws {}
    func stop() {}
}
