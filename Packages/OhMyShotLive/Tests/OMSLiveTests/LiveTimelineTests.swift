import Testing
@testable import OMSLive

struct LiveTimelineTests {
    @Test func twoOutputsCanStartMidBlockWithoutReplayingOldAudio() throws {
        var record = LiveTimeline(fps: 30)
        var stream = LiveTimeline(fps: 30)
        #expect(record.video(at: 10) == 0)
        #expect(record.video(at: 10.001) == nil)
        #expect(record.video(at: 10.1) == 0.1)
        #expect(record.skipped == 2)
        #expect(stream.video(at: 10.1) == 0)
        let shared = LivePCM(samples: (0..<1920).map(Float.init), hostTime: 10.09)
        let recorded = record.audio(shared)
        let (whole, firstTime) = try #require(recorded)
        let streamed = stream.audio(shared)
        let (tail, secondTime) = try #require(streamed)
        #expect(firstTime == 0.09 && secondTime == 0)
        #expect(whole.frames == 960 && tail.frames == 480)
        #expect(tail.samples.first == 960)
        #expect(stream.audio(shared) == nil)
        #expect(record.audio(shared) == nil)
    }

    @Test func stoppingOneOutputKeepsItsLastSamplesAndLeavesTheOtherRunning() throws {
        var stream = LiveTimeline(fps: 30)
        var file = LiveTimeline(fps: 30)
        _ = stream.video(at: 1)
        _ = file.video(at: 1.01)
        let audio = LivePCM(samples: (0..<2880).map(Float.init), hostTime: 1)
        let saved = file.audio(audio, until: 1.02)
        let sent = stream.audio(audio)
        #expect(saved?.0.frames == 480 && saved?.0.samples.last == 1919)
        #expect(sent?.0.frames == 1440)
    }

    @Test(arguments: [0.25, 0.5, 0.75], [false, true])
    func fractionalStopUsesTheSameSampleInTheMixerAndTheFinalDrain(phase: Double, draining: Bool) {
        let rate = Double(LivePCM.rate)
        let anchor = 12_345.0
        let stop = anchor + (8_639 + phase) / rate
        var clock = LiveAudioClock()
        _ = clock.next(at: anchor)
        var timeline = LiveTimeline(audioOrigin: anchor)
        let mixer = LiveMixer()
        // A late 40-ms block spans Stop. The first 20 ms must survive whether
        // the last render comes from the ordinary timer or the final drain.
        let signal = Array(repeating: Float(0.25), count: 1_920) + Array(repeating: Float(0.75), count: 1_920)
        mixer.push(LivePCM(samples: signal, hostTime: stop - 0.02), from: .microphone)
        var samples = [Float]()
        let through = draining ? stop : stop + LiveAudioClock.delay + 0.02
        while let slice = clock.next(at: through, draining: draining) {
            let mix = mixer.render(hostTime: slice.time, frames: slice.frames)
            if let (pcm, _) = timeline.audio(mix, until: stop) { samples.append(contentsOf: pcm.samples) }
        }
        #expect(samples.filter { $0 == 0.25 }.count == 1_920)
        #expect(!samples.contains(0.75))
    }

    @Test func aHalfSampleStartDoesNotRestartTheEncoder() {
        let anchor = 100_000.0
        let rate = Double(LivePCM.rate)
        var timeline = LiveTimeline(fps: 30)
        var clock = LiveAudioClock()
        _ = timeline.video(at: anchor + 6400.5 / rate)
        var expected: Int?
        var gaps = 0
        for tick in 0...3600 {
            while let block = clock.next(at: anchor + Double(tick) / 30) {
                let audio = LivePCM(samples: Array(repeating: 0, count: 2 * block.frames), hostTime: block.time)
                guard let (pcm, time) = timeline.audio(audio) else { continue }
                let start = Int((time * rate).rounded())
                if let expected, start != expected { gaps += 1 }
                expected = start + pcm.frames
            }
        }
        #expect(expected != nil && gaps == 0)
    }

    @Test func lateCallbacksDoNotAccumulateAudioDrift() {
        var clock = LiveAudioClock()
        var samples = 0
        let start = 37_123.0
        for t in 0...18_000 {
            let now = start + Double(t) / 30 + Double(t % 7) * 0.001
            while let block = clock.next(at: now) {
                samples += block.frames
            }
        }
        while let block = clock.next(at: start + 600, draining: true) { samples += block.frames }
        #expect(samples == 600 * LivePCM.rate)
        let later = clock.next(at: start + 3600)
        #expect(later?.frames == 4800)
    }
}
