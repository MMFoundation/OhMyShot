import Foundation
import Synchronization

/// A single 48 kHz program bus shared by the recording and live outputs.
/// Render once per time range. Missing and previously rendered frames produce silence.
public final class LiveMixer: Sendable {
    // At most 2.73 seconds per source, regardless of a stalled consumer or how many capture callbacks arrive.
    static let capacity = 1 << 17

    private let state = Mutex(State())

    public init() {}

    public func push(_ block: LivePCM, from input: LiveAudioInput) {
        guard block.frames > 0, let start = Self.frame(at: block.hostTime) else { return }
        state.withLock { state in
            switch input {
            case .computer: state.computer.push(block, at: start)
            case .microphone: state.microphone.push(block, at: start)
            }
        }
    }

    /// The caller supplies the first sample's host time. A block cannot exceed the mixer's entire history.
    public func render(hostTime: Double, frames: Int) -> LivePCM {
        guard (1...Self.capacity).contains(frames), let start = Self.frame(at: hostTime) else {
            return LivePCM(samples: [], hostTime: hostTime.isFinite ? hostTime : 0)
        }
        var output = [Float](repeating: 0, count: frames * 2)
        state.withLock { state in
            state.render(start: start, frames: frames, into: &output)
        }
        return LivePCM(samples: output, hostTime: hostTime)
    }

    public func set(_ channel: LiveChannel, for input: LiveAudioInput) {
        state.withLock { state in
            switch input {
            case .computer: state.computer.set(channel)
            case .microphone: state.microphone.set(channel)
            }
        }
    }

    public func meter(_ input: LiveAudioInput) -> LiveMeter {
        state.withLock { state in
            switch input {
            case .computer: state.computer.meter
            case .microphone: state.microphone.meter
            }
        }
    }

    /// Two individually clean sources can clip when summed.
    public var masterMeter: LiveMeter { state.withLock { $0.master } }

    /// Discard queued samples and filter tails when the source is removed or interrupted. Keep its controls.
    public func reset(_ input: LiveAudioInput) {
        state.withLock { state in
            switch input {
            case .computer: state.computer.reset()
            case .microphone: state.microphone.reset()
            }
        }
    }

    public func reset() {
        state.withLock { state in
            state.computer.reset()
            state.microphone.reset()
            state.master = LiveMeter()
        }
    }

    private static func frame(at time: Double) -> Int? {
        let index = time * Double(LivePCM.rate)
        guard index.isFinite, abs(index) < Double(Int.max / 4) else { return nil }
        return Int(index.rounded())
    }

    private struct State: Sendable {
        var computer = Source()
        var microphone = Source()
        var master = LiveMeter()

        mutating func render(start: Int, frames: Int, into output: inout [Float]) {
            var systemPeak = 0.0, micPeak = 0.0, mixedPeak = 0.0
            for offset in 0..<frames {
                let system = computer.pull(at: start + offset)
                let mic = microphone.pull(at: start + offset)
                let mixed = system + mic
                output[offset * 2] = Float(min(1, max(-1, mixed.x)))
                output[offset * 2 + 1] = Float(min(1, max(-1, mixed.y)))
                systemPeak = max(systemPeak, system.peak)
                micPeak = max(micPeak, mic.peak)
                mixedPeak = max(mixedPeak, mixed.peak)
            }
            computer.finish(before: start + frames, peak: systemPeak)
            microphone.finish(before: start + frames, peak: micPeak)
            master = LiveMeter(peak: Float(mixedPeak))
        }
    }

    private struct Source: Sendable {
        /// An absolute frame tag distinguishes a gap from audio left from an earlier trip around the ring.
        private struct Slot: Sendable {
            var frame: Int = .min
            var pair = SIMD2<Float>.zero
        }

        private var ring = [Slot]()
        private var channel = LiveChannel()
        private var effects = LiveEffects()
        private var earliest = Int.min
        private var lastFrame = Int.min
        private(set) var meter = LiveMeter()

        mutating func set(_ new: LiveChannel) {
            guard new != channel else { return }
            effects.update(from: channel, to: new, continuous: lastFrame != .min)
            channel = new
            if new.muted { reset() }
        }

        mutating func reset() {
            ring.removeAll()
            earliest = .min
            lastFrame = .min
            effects.restart()
            meter = LiveMeter()
        }

        mutating func push(_ block: LivePCM, at start: Int) {
            guard !channel.muted else { return }
            let end = start + block.frames
            earliest = max(earliest, end - LiveMixer.capacity)
            let first = max(start, earliest)
            guard first < end else { return }
            if ring.isEmpty { ring = Array(repeating: Slot(), count: LiveMixer.capacity) }
            for frame in first..<end {
                let index = (frame - start) * 2
                let pair = SIMD2(Self.safe(block.samples[index]), Self.safe(block.samples[index + 1]))
                ring[frame & (LiveMixer.capacity - 1)] = Slot(frame: frame, pair: pair)
            }
        }

        private static func safe(_ sample: Float) -> Float {
            // Keep plausible overshoots, but never let a corrupt sample poison a recursive filter.
            sample.isFinite ? min(64, max(-64, sample)) : 0
        }

        mutating func pull(at frame: Int) -> MixerStereo {
            guard frame >= earliest, !ring.isEmpty else { return .zero }
            let slot = ring[frame & (LiveMixer.capacity - 1)]
            guard slot.frame == frame else { return .zero }
            if lastFrame != frame - 1 { effects.restart() }
            lastFrame = frame
            return effects.process(MixerStereo(slot.pair))
        }

        mutating func finish(before end: Int, peak: Double) {
            earliest = max(earliest, end)
            meter = LiveMeter(peak: Float(peak))
        }
    }
}
