import Foundation
import Testing
import OMSLive

struct LiveEffectsTests {
    private func process(_ samples: [Float], with channel: LiveChannel) -> [Float] {
        let mixer = LiveMixer()
        mixer.set(channel, for: .microphone)
        mixer.push(LivePCM(samples: samples, hostTime: 0), from: .microphone)
        return mixer.render(hostTime: 0, frames: samples.count / 2).samples
    }

    @Test func aLinkedNoiseGateHoldsAcrossZeroCrossingsThenCloses() {
        var channel = LiveChannel()
        channel.gateDB = -40
        let quiet = [Float](repeating: 0.001, count: 128)
        let speech = [Float](repeating: 0.125, count: 192)
        let tail = [Float](repeating: 0.001, count: 32_000)
        let output = process(quiet + speech + tail, with: channel)
        #expect(output.prefix(quiet.count).allSatisfy { $0 == 0 })
        #expect(output[quiet.count] > 0 && output[quiet.count] < 0.125)
        #expect(output[quiet.count + 128] == 0.125)
        #expect(output[quiet.count + speech.count + 512] == 0.001)
        #expect(output.suffix(128).allSatisfy { $0 == 0 })
    }

    @Test func compressorReducesTheLoudSideWithoutChangingStereoBalance() {
        var channel = LiveChannel()
        channel.compressorDB = -20
        let input = Array(repeating: [Float(0.8), Float(-0.2)], count: 4800).flatMap { $0 }
        let output = process(input, with: channel)
        let expected = Float(0.1 * pow(8.0, 0.25))
        #expect(output[0] > expected)
        #expect(abs(output[output.count - 2] - expected) < 0.0001)
        #expect(abs(output[output.count - 1] + expected * 0.25) < 0.0001)
        #expect(process([0.05, -0.05], with: channel) == [0.05, -0.05])
    }

    /// Compare steady-state RMS after the filter settles. The right channel must remain silent.
    private func response(_ channel: LiveChannel, at frequency: Double) -> Double {
        let count = LivePCM.rate / 5
        var tone = [Float](repeating: 0, count: count * 2)
        for i in 0..<count {
            tone[i * 2] = Float(0.05 * sin(2 * .pi * frequency * Double(i) / Double(LivePCM.rate)))
        }
        let output = process(tone, with: channel)
        func energy(_ samples: [Float]) -> Double {
            samples.suffix(count).reduce(0.0) { $0 + Double($1) * Double($1) }
        }
        #expect(stride(from: 1, to: output.count, by: 2).allSatisfy { output[$0] == 0 })
        return 10 * log10(energy(output) / energy(tone))
    }

    @Test(arguments: [Float(-12), 12])
    func equalizerBoostsAndCutsAtTheIntendedFrequencies(_ db: Float) {
        var bass = LiveChannel(), voice = LiveChannel(), treble = LiveChannel()
        bass.lowDB = db
        voice.midDB = db
        treble.highDB = db
        for (channel, center, far) in [(bass, 40.0, 12_000.0), (voice, 1_200, 40), (treble, 16_000, 100)] {
            let inBand = response(channel, at: center)
            let outOfBand = response(channel, at: far)
            #expect(abs(inBand - Double(db)) < 0.4)
            #expect(abs(outOfBand) < 0.1)
        }
    }

    @Test func bypassDisablesAllEffectsButLeavesGainAndBalanceInTheSignalPath() {
        var channel = LiveChannel()
        channel.gateDB = 0
        channel.compressorDB = -55
        channel.lowDB = -10
        channel.midDB = 12
        channel.highDB = 7
        channel.gainDB = -6.0206
        channel.balance = 0.5
        #expect(process([0.125, -0.375], with: channel) == [0, 0])
        channel.bypassEffects = true
        let clean = process([0.125, -0.375], with: channel)
        #expect(abs(clean[0] - 0.03125) < 0.0001)
        #expect(abs(clean[1] + 0.1875) < 0.0001)
    }

    @Test func continuousFaderStepsAreSmoothedButMuteIsImmediate() {
        let mixer = LiveMixer()
        mixer.push(LivePCM(samples: Array(repeating: 0.5, count: 1024), hostTime: 0), from: .computer)
        _ = mixer.render(hostTime: 0, frames: 1)
        var channel = LiveChannel()
        channel.gainDB = -60
        mixer.set(channel, for: .computer)
        let ramp = mixer.render(hostTime: 1 / 48_000, frames: 128).samples
        #expect(ramp[0] > 0.49 && ramp[0] < 0.5)
        #expect(abs(ramp[254] - 0.0005) < 0.00001)
        #expect(zip(ramp, ramp.dropFirst()).allSatisfy { $0 >= $1 })
        channel.muted = true
        mixer.set(channel, for: .computer)
        #expect(mixer.render(hostTime: 129 / 48_000, frames: 1).samples == [0, 0])
    }

    @Test func blockBoundariesCarryStateAndMissingFramesBreakIt() {
        var channel = LiveChannel()
        channel.lowDB = 12
        let mixer = LiveMixer()
        mixer.set(channel, for: .computer)
        mixer.push(LivePCM(samples: [0.5, 0, 0, 0], hostTime: 0), from: .computer)
        mixer.push(LivePCM(samples: [0, 0], hostTime: 3 / 48_000), from: .computer)
        let first = mixer.render(hostTime: 0, frames: 1)
        let second = mixer.render(hostTime: 1 / 48_000, frames: 1)
        #expect(first.samples + second.samples == process([0.5, 0, 0, 0], with: channel))
        #expect(second.samples[0] != 0)
        #expect(mixer.render(hostTime: 2 / 48_000, frames: 2).samples == [0, 0, 0, 0])
    }
}
