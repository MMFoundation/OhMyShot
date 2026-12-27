import Foundation
import Testing
@testable import OMSLive

struct LiveMixerTests {
    private let origin = 178_103.12345

    private func time(_ frame: Int) -> Double {
        origin + Double(frame) / Double(LivePCM.rate)
    }

    @Test func alignsBothInputsAcrossGapsAndOverlapsWithoutRepeatingFrames() {
        let mixer = LiveMixer()
        mixer.push(LivePCM(samples: [0.5, -0.5, 0.75, -0.75], hostTime: time(1)), from: .computer)
        mixer.push(LivePCM(samples: [0.25, -0.25], hostTime: time(0)), from: .computer)
        mixer.push(LivePCM(samples: [-0.125, 0.25, 0.125, 0.25], hostTime: time(1)), from: .microphone)
        let pcm = mixer.render(hostTime: time(0), frames: 4)
        #expect(pcm.hostTime == time(0) && pcm.frames == 4)
        #expect(pcm.samples == [0.25, -0.25, 0.375, -0.25, 0.875, -0.5, 0, 0])
        #expect(mixer.meter(.computer) == LiveMeter(peak: 0.75))
        #expect(mixer.meter(.microphone) == LiveMeter(peak: 0.25))
        #expect(mixer.masterMeter == LiveMeter(peak: 0.875))

        // The block arrived late. Only its last two frames are still due.
        mixer.push(LivePCM(samples: [1, 1, 1, 1, 0.5, 0.5, 0.25, -0.5], hostTime: time(2)), from: .computer)
        #expect(mixer.render(hostTime: time(3), frames: 2).samples == [0, 0, 0.5, 0.5])
        #expect(mixer.render(hostTime: time(5), frames: 1).samples == [0.25, -0.5])
        #expect(mixer.render(hostTime: time(0), frames: 2).samples == [0, 0, 0, 0])
    }

    @Test func fadersAndStereoBalanceAreIndependent() {
        let mixer = LiveMixer()
        var mic = LiveChannel(), computer = LiveChannel()
        mic.balance = -1
        mic.gainDB = -6.0206
        computer.balance = 1
        mixer.set(mic, for: .microphone)
        mixer.set(computer, for: .computer)
        mixer.push(LivePCM(samples: [0.5, 0.75], hostTime: origin), from: .microphone)
        mixer.push(LivePCM(samples: [-0.25, -0.375], hostTime: origin), from: .computer)
        let pcm = mixer.render(hostTime: origin, frames: 1)
        #expect(abs(pcm.samples[0] - 0.25) < 0.0001)
        #expect(pcm.samples[1] == -0.375)
        #expect(abs(mixer.meter(.microphone).peak - 0.25) < 0.0001)
        #expect(mixer.meter(.computer) == LiveMeter(peak: 0.375))
    }

    @Test func clippingIsMeasuredBeforeTheOutputClamp() {
        let mixer = LiveMixer()
        let block = LivePCM(samples: [0.625, -0.75], hostTime: origin)
        for input in LiveAudioInput.allCases { mixer.push(block, from: input) }
        #expect(mixer.render(hostTime: origin, frames: 1).samples == [1, -1])
        #expect(mixer.masterMeter.clipped)
        #expect(!mixer.meter(.computer).clipped && !mixer.meter(.microphone).clipped)

        var channel = LiveChannel()
        channel.gainDB = 12
        mixer.set(channel, for: .microphone)
        mixer.push(LivePCM(samples: [0.5, 0], hostTime: time(10)), from: .microphone)
        #expect(mixer.render(hostTime: time(10), frames: 1).samples == [1, 0])
        #expect(mixer.meter(.microphone).clipped && mixer.meter(.computer).peak == 0)
        mixer.reset()
        #expect(mixer.meter(.microphone) == LiveMeter() && mixer.masterMeter == LiveMeter())
    }

    @Test(arguments: LiveAudioInput.allCases)
    func muteImmediatelyDropsQueuedAudioAndFiltersWithoutSilencingTheOtherInput(_ input: LiveAudioInput) {
        let other: LiveAudioInput = input == .computer ? .microphone : .computer
        let mixer = LiveMixer()
        var channel = LiveChannel()
        channel.lowDB = 12
        mixer.set(channel, for: input)
        mixer.push(LivePCM(samples: [0.75, 0.5, 0.5, 0.5, 0.75, 0.75], hostTime: origin), from: input)
        mixer.push(LivePCM(samples: [0.125, 0.25, 0.25, 0.25, 0.5, 0.5], hostTime: time(1)), from: other)
        _ = mixer.render(hostTime: origin, frames: 1)
        #expect(mixer.meter(input).peak > 0)
        channel.muted = true
        mixer.set(channel, for: input)
        #expect(mixer.meter(input) == LiveMeter())
        mixer.push(LivePCM(samples: [1, 1, 1, 1], hostTime: time(1)), from: input)
        #expect(mixer.render(hostTime: time(1), frames: 1).samples == [0.125, 0.25])
        channel.muted = false
        mixer.set(channel, for: input)
        #expect(mixer.render(hostTime: time(2), frames: 1).samples == [0.25, 0.25])
        mixer.push(LivePCM(samples: [1, 1], hostTime: time(3)), from: input)
        mixer.reset(input)
        #expect(mixer.render(hostTime: time(3), frames: 1).samples == [0.5, 0.5])
    }

    @Test func aStalledConsumerRetainsOnlyTheLatestRingAndNeverReplaysWrappedAudio() {
        let mixer = LiveMixer()
        let count = LiveMixer.capacity
        var samples = [Float](repeating: 0.25, count: (count + 3) * 2)
        samples[samples.count - 1] = -0.375
        mixer.push(LivePCM(samples: samples, hostTime: origin), from: .computer)
        #expect(mixer.render(hostTime: origin, frames: 4).samples == [0, 0, 0, 0, 0, 0, 0.25, 0.25])
        #expect(mixer.render(hostTime: time(count + 2), frames: 2).samples == [0.25, -0.375, 0, 0])
        #expect(mixer.render(hostTime: time(2 * count + 2), frames: 1).samples == [0, 0])
    }

    @Test func corruptInputCannotPoisonTheMixOrAllocateAnUnboundedBuffer() {
        let mixer = LiveMixer()
        for timestamp in [Double.nan, .infinity, -.infinity, Double.greatestFiniteMagnitude] {
            mixer.push(LivePCM(samples: [1, 1], hostTime: timestamp), from: .computer)
            #expect(mixer.render(hostTime: timestamp, frames: 1).samples.isEmpty)
        }
        for size in [Int.min, -1, 0, LiveMixer.capacity + 1, Int.max] {
            #expect(mixer.render(hostTime: origin, frames: size).samples.isEmpty)
        }
        mixer.push(LivePCM(samples: [.nan, .infinity, -.infinity, 0.25, .greatestFiniteMagnitude, -2, 1], hostTime: origin), from: .computer)
        #expect(mixer.render(hostTime: origin, frames: 4).samples == [0, 0, 0, 0.25, 1, -1, 0, 0])
    }

    @Test func concurrentlyDeliveredDisjointBlocksKeepTheirHostTimes() async {
        let mixer = LiveMixer()
        let base = origin
        await withTaskGroup(of: Void.self) { group in
            for i in 0..<128 {
                group.addTask {
                    let samples: [Float] = [Float(i) / 256, 0]
                    let block = LivePCM(samples: samples, hostTime: base + Double(i) / 48_000)
                    mixer.push(block, from: .computer)
                    mixer.push(block, from: .microphone)
                    _ = mixer.meter(.computer)
                }
            }
        }
        let output = mixer.render(hostTime: origin, frames: 128)
        for i in 0..<128 {
            #expect(output.samples[i * 2] == Float(i) / 128)
            #expect(output.samples[i * 2 + 1] == 0)
        }
    }

    @Test func malformedAndOlderProfilesUseSafeParameterRanges() throws {
        let raw = #"{"gainDB":100,"balance":-20,"gateDB":-96,"compressorDB":7,"lowDB":-22,"midDB":20,"highDB":-13,"muted":true}"#
        var channel = try JSONDecoder().decode(LiveChannel.self, from: Data(raw.utf8))
        #expect(channel.gainDB == 12 && channel.balance == -1 && channel.gateDB == -80)
        #expect(channel.compressorDB == 0 && channel.lowDB == -12 && channel.midDB == 12 && channel.highDB == -12)
        #expect(channel.muted && !channel.bypassEffects)
        channel.gainDB = -.infinity
        channel.balance = .nan
        channel.gateDB = .nan
        #expect(channel.gainDB == 0 && channel.balance == 0 && channel.gateDB == -80)
        let data = try JSONEncoder().encode(channel)
        #expect(try JSONDecoder().decode(LiveChannel.self, from: data) == channel)
    }
}
