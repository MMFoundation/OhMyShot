import Foundation

typealias MixerStereo = SIMD2<Double>

/// Linked stereo dynamics keep one-sided transients from shifting the stereo image.
struct LiveEffects: Sendable {
    private static let rate = Double(LivePCM.rate)
    private static let gateHold = LivePCM.rate / 50
    private static let gateOpenStep = 1 / (0.001 * rate)
    private static let gateDecay = exp(-1 / (0.020 * rate))
    private static let compressorAttack = 1 - exp(-1 / (0.004 * rate))
    private static let compressorRelease = 1 - exp(-1 / (0.090 * rate))
    private static let rampFrames = LivePCM.rate / 500

    private var gateThreshold = 0.0
    private var gateGain = 0.0
    private var gateRemaining = 0
    private var compressorThreshold = 0.0
    private var compressorGain = 1.0
    private var low = EqualizerBand()
    private var mid = EqualizerBand()
    private var high = EqualizerBand()
    private var enabled = false
    private var fader = MixerStereo(repeating: 1)
    private var targetFader = MixerStereo(repeating: 1)
    private var faderStep = MixerStereo.zero
    private var remainingSteps = 0

    mutating func update(from old: LiveChannel, to new: LiveChannel, continuous: Bool) {
        if old.gainDB != new.gainDB || old.balance != new.balance {
            let balance = Double(new.balance)
            targetFader = MixerStereo(1 - max(0, balance), 1 + min(0, balance)) * Self.amplitude(new.gainDB)
            if continuous {
                remainingSteps = Self.rampFrames
                faderStep = (targetFader - fader) / Double(remainingSteps)
            } else {
                fader = targetFader
                remainingSteps = 0
            }
        }
        if old.gateDB != new.gateDB {
            gateThreshold = new.gateDB == -80 ? 0 : Self.amplitude(new.gateDB)
            gateGain = 0
            gateRemaining = 0
        }
        if old.compressorDB != new.compressorDB {
            compressorThreshold = new.compressorDB == 0 ? 0 : Self.amplitude(new.compressorDB)
            compressorGain = 1
        }
        if old.lowDB != new.lowDB { low = .shelf(decibels: new.lowDB, high: false) }
        if old.midDB != new.midDB { mid = .middle(decibels: new.midDB) }
        if old.highDB != new.highDB { high = .shelf(decibels: new.highDB, high: true) }
        enabled = !new.bypassEffects && (gateThreshold > 0 || compressorThreshold > 0 || low.enabled || mid.enabled || high.enabled)
        if old.bypassEffects != new.bypassEffects { restart() }
    }

    mutating func restart() {
        fader = targetFader
        remainingSteps = 0
        gateGain = 0
        gateRemaining = 0
        compressorGain = 1
        low.reset()
        mid.reset()
        high.reset()
    }

    mutating func process(_ sample: MixerStereo) -> MixerStereo {
        if remainingSteps > 0 {
            remainingSteps -= 1
            fader = remainingSteps == 0 ? targetFader : fader + faderStep
        }
        guard enabled else { return sample * fader }
        var output = sample
        if gateThreshold > 0 { output *= gate(peak: sample.peak) }
        if low.enabled { output = low.process(output) }
        if mid.enabled { output = mid.process(output) }
        if high.enabled { output = high.process(output) }
        if compressorThreshold > 0 { output *= compression(peak: output.peak) }
        return output * fader
    }

    /// Open in 1 ms, hold for 20 ms across zero crossings, then release exponentially.
    private mutating func gate(peak: Double) -> Double {
        if peak >= gateThreshold { gateRemaining = Self.gateHold }
        if gateRemaining > 0 {
            gateRemaining -= 1
            gateGain = min(1, gateGain + Self.gateOpenStep)
        } else {
            gateGain *= Self.gateDecay
            if gateGain < 1e-6 { gateGain = 0 }
        }
        return gateGain
    }

    /// Above threshold a 4 dB rise gives a 1 dB rise. A 4 ms attack and 90 ms release smooth gain changes.
    private mutating func compression(peak: Double) -> Double {
        var target = 1.0
        if peak > compressorThreshold {
            let root = sqrt(compressorThreshold / peak)
            target = root * sqrt(root)
        }
        let step = target < compressorGain ? Self.compressorAttack : Self.compressorRelease
        compressorGain += (target - compressorGain) * step
        return compressorGain
    }

    private static func amplitude(_ db: Float) -> Double {
        pow(10, Double(db) / 20)
    }
}

extension SIMD2 where Scalar == Double {
    var peak: Double { Swift.max(abs(x), abs(y)) }
}

/// Three normalized biquads, one pair of delay values per stereo band. Recompute coefficients only on control changes.
private struct EqualizerBand: Sendable {
    let enabled: Bool
    private let b0, b1, b2, a1, a2: Double
    private var first = MixerStereo.zero
    private var second = MixerStereo.zero

    init() {
        enabled = false
        b0 = 1
        b1 = 0
        b2 = 0
        a1 = 0
        a2 = 0
    }

    private init(_ b0: Double, _ b1: Double, _ b2: Double, _ a0: Double, _ a1: Double, _ a2: Double) {
        enabled = true
        self.b0 = b0 / a0
        self.b1 = b1 / a0
        self.b2 = b2 / a0
        self.a1 = a1 / a0
        self.a2 = a2 / a0
    }

    /// Low shelf at 160 Hz or high shelf at 5 kHz, slope 1.
    static func shelf(decibels: Float, high: Bool) -> Self {
        guard decibels != 0 else { return Self() }
        let angle = 2 * Double.pi * (high ? 5000 : 160) / Double(LivePCM.rate)
        let sign = high ? -1.0 : 1.0
        let gain = pow(10, Double(decibels) / 40)
        let cosine = sign * cos(angle)
        let beta = sqrt(2 * gain) * sin(angle)
        let sum = gain + 1, difference = gain - 1
        let numerator = sum - difference * cosine
        let denominator = sum + difference * cosine
        return Self(gain * (numerator + beta), 2 * gain * sign * (difference - sum * cosine), gain * (numerator - beta),
                    denominator + beta, -2 * sign * (difference + sum * cosine), denominator - beta)
    }

    /// A 1.2 kHz peak with Q = 1.
    static func middle(decibels: Float) -> Self {
        guard decibels != 0 else { return Self() }
        let angle = 2 * Double.pi * 1200 / Double(LivePCM.rate)
        let gain = pow(10, Double(decibels) / 40)
        let alpha = sin(angle) / 2, shared = -2 * cos(angle)
        return Self(1 + alpha * gain, shared, 1 - alpha * gain, 1 + alpha / gain, shared, 1 - alpha / gain)
    }

    mutating func process(_ input: MixerStereo) -> MixerStereo {
        let output = input * b0 + first
        first = input * b1 - output * a1 + second
        second = input * b2 - output * a2
        return output
    }

    mutating func reset() {
        first = .zero
        second = .zero
    }
}
