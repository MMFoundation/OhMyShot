import Foundation
import Synchronization

/// A capture callback can span Unmute or finish after a second change. Keep the original
/// transition time for the device's sample rate as well as for the 48 kHz mixer.
struct LiveAudioBoundary: Equatable, Sendable {
    var revision: UInt64 = 0
    var muted = false
    var notBefore: Double?

    func skippedFrames(start: Double, rate: Double, count: Int) -> Int {
        guard !muted else { return count }
        guard let notBefore, start < notBefore else { return 0 }
        let distance = (notBefore - start) * rate
        guard distance < Double(count) else { return count }
        // Compare the sample itself. Rounding both timestamps to the nearest frame
        // can admit a sample captured just before a half-frame transition.
        let index = Int(distance)
        return start + Double(index) / rate < notBefore ? index + 1 : index
    }
}

/// A single 48 kHz program bus shared by the recording and live outputs.
/// Render once per time range. Missing and previously rendered frames produce silence.
public final class LiveMixer: Sendable {
    // At most 2.73 seconds per source, regardless of a stalled consumer or how many capture callbacks arrive.
    static let capacity = 1 << 17

    private let state = Mutex(State())

    public init() {}

    public func push(_ block: LivePCM, from input: LiveAudioInput) {
        push(block, from: input, convertedUnder: nil)
    }

    /// If a mute cycle or source reset raced the resampler, discard that conversion
    /// under the same lock used to admit samples. Its filter history may be stale.
    func push(_ block: LivePCM, from input: LiveAudioInput, convertedUnder boundary: LiveAudioBoundary?) {
        guard block.frames > 0, let start = Self.frame(at: block.hostTime) else { return }
        state.withLock { state in
            switch input {
            case .computer: state.computer.push(block, at: start, convertedUnder: boundary)
            case .microphone: state.microphone.push(block, at: start, convertedUnder: boundary)
            }
        }
    }

    func captureBoundary(for input: LiveAudioInput) -> LiveAudioBoundary {
        state.withLock { state in
            switch input {
            case .computer: state.computer.boundary
            case .microphone: state.microphone.boundary
            }
        }
    }

    /// The caller supplies the first sample's host time. A block cannot exceed the mixer's entire history.
    public func render(hostTime: Double, frames: Int) -> LivePCM {
        guard (1...Self.capacity).contains(frames), let start = Self.frame(at: hostTime) else {
            return LivePCM(samples: [], hostTime: hostTime.isFinite ? hostTime : 0)
        }
        var output = [Float](repeating: 0, count: frames * 2)
        var timing = [LivePCM.CaptureTiming]()
        state.withLock { state in
            state.render(start: start, frames: frames, into: &output)
            let range = start..<(start + frames)
            state.computer.collectTiming(in: range, into: &timing)
            state.microphone.collectTiming(in: range, into: &timing)
        }
        var mix = LivePCM(samples: output, hostTime: hostTime)
        mix.captureTiming = timing
        return mix
    }

    public func set(_ channel: LiveChannel, for input: LiveAudioInput) {
        set(channel, for: input, at: nil)
    }

    /// Tests may supply the corresponding instant on a synthetic capture clock.
    func set(_ channel: LiveChannel, for input: LiveAudioInput, at hostTime: Double?) {
        state.withLock { state in
            switch input {
            case .computer: state.computer.set(channel, at: hostTime)
            case .microphone: state.microphone.set(channel, at: hostTime)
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
        private var timing = [LivePCM.CaptureTiming]()
        private var channel = LiveChannel()
        private var effects = LiveEffects()
        private var earliest = Int.min
        private var lastFrame = Int.min
        private var revision: UInt64 = 0
        private var notBefore: Double?
        private(set) var meter = LiveMeter()

        var boundary: LiveAudioBoundary {
            LiveAudioBoundary(revision: revision, muted: channel.muted, notBefore: notBefore)
        }

        mutating func set(_ new: LiveChannel, at hostTime: Double?) {
            guard new != channel else { return }
            if channel.muted && !new.muted {
                let time = hostTime ?? LiveEngine.now
                guard time.isFinite else { return }
                notBefore = max(notBefore ?? -.infinity, time)
                revision &+= 1
            }
            effects.update(from: channel, to: new, continuous: lastFrame != .min)
            channel = new
            if new.muted { reset() }
        }

        mutating func reset() {
            // A reconnect starts a new converter but must never reopen a muted interval.
            revision &+= 1
            ring.removeAll()
            timing.removeAll()
            earliest = .min
            lastFrame = .min
            effects.restart()
            meter = LiveMeter()
        }

        mutating func push(_ block: LivePCM, at start: Int, convertedUnder captured: LiveAudioBoundary?) {
            guard captured == nil || captured == boundary else { return }
            let skip = boundary.skippedFrames(start: block.hostTime, rate: Double(LivePCM.rate), count: block.frames)
            guard skip < block.frames else { return }
            let end = start + block.frames
            earliest = max(earliest, end - LiveMixer.capacity)
            let first = max(start + skip, earliest)
            guard first < end else { return }
            if let oldest = timing.first, oldest.through <= earliest {
                timing.removeAll { $0.through <= earliest }
            }
            // One entry per shifted packet, never per sample. Overlapping callbacks
            // share the stricter bound. Disjoint ranges cannot outgrow the audio ring.
            for var packet in block.captureTiming {
                packet.range = packet.range.clamped(to: first..<end)
                guard !packet.range.isEmpty else { continue }
                while let old = timing.last, old.range.upperBound > packet.range.lowerBound {
                    timing.removeLast()
                    let lower = min(old.range.lowerBound, packet.range.lowerBound)
                    packet.range = lower..<max(old.range.upperBound, packet.range.upperBound)
                    packet.advance = max(old.advance, packet.advance)
                    packet.delay = max(old.delay, packet.delay)
                    packet.tail = max(old.tail, packet.tail)
                    packet.capturedAt = min(old.capturedAt, packet.capturedAt)
                }
                timing.append(packet)
            }
            if ring.isEmpty { ring = Array(repeating: Slot(), count: LiveMixer.capacity) }
            for frame in first..<end {
                let index = (frame - start) * 2
                let pair = SIMD2(Self.safe(block.samples[index]), Self.safe(block.samples[index + 1]))
                ring[frame & (LiveMixer.capacity - 1)] = Slot(frame: frame, pair: pair)
            }
        }

        mutating func collectTiming(in range: Range<Int>, into mix: inout [LivePCM.CaptureTiming]) {
            guard !timing.isEmpty else { return }
            for packet in timing where packet.range.lowerBound < range.upperBound && packet.through > range.lowerBound {
                mix.append(packet)
            }
            timing.removeAll { $0.through <= earliest }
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
