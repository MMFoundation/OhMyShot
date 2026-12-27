import Foundation

/// One timeline per output. Starting or stopping a second sink never resets the first clock.
struct LiveTimeline {
    private(set) var origin: Double?
    private(set) var skipped = 0
    private var videoIndex = -1
    private var audioIndex = 0
    private let fps: Double

    init(fps: Int) { self.fps = Double(max(1, fps)) }

    mutating func video(at hostTime: Double) -> Double? {
        guard hostTime.isFinite else { return nil }
        if origin == nil { origin = hostTime }
        guard let origin, hostTime >= origin else { return nil }
        let delta = (hostTime - origin) * fps
        guard delta < Double(Int.max) else { return nil }
        let index = Int(delta.rounded())
        guard index > videoIndex else { return nil }
        skipped += index - videoIndex - 1
        videoIndex = index
        return Double(index) / fps
    }

    /// Time from the first frame of this output. A mixer block can straddle a second output's first frame.
    mutating func audio(_ block: LivePCM, until cutoff: Double? = nil) -> (LivePCM, Double)? {
        guard let origin, block.hostTime.isFinite, block.frames > 0 else { return nil }
        let offset = ((block.hostTime - origin) * Double(LivePCM.rate)).rounded()
        guard offset > -Double(block.frames), offset < Double(Int.max / 2) else { return nil }
        // Rounding the host-clock difference at a half-sample boundary can alternate between
        // neighbouring integers. A one-sample discontinuity must not restart the AAC converter.
        let rounded = Int(offset)
        guard rounded + block.frames > audioIndex else { return nil }
        let start = audioIndex > 0 && abs(rounded - audioIndex) == 1 ? audioIndex : rounded
        let trim = max(0, audioIndex - start)
        var end = block.frames
        if let cutoff {
            let remaining = (cutoff - block.hostTime) * Double(LivePCM.rate)
            guard remaining > 0 else { return nil }
            end = Int(min(remaining.rounded(), Double(block.frames)))
        }
        guard trim < end else { return nil }
        let time = Double(start + trim) / Double(LivePCM.rate)
        audioIndex = start + end
        if trim == 0 && end == block.frames { return (block, time) }
        let samples = Array(block.samples[(2 * trim)..<(2 * end)])
        return (LivePCM(samples: samples, hostTime: origin + time), time)
    }
}

/// A small capture delay accommodates independently arriving microphone and system audio.
/// Use absolute sample positions so rounding every video interval cannot cause long-term drift.
struct LiveAudioClock {
    private var anchor: Double?
    private var position = 0
    static let delay: Double = 0.12

    mutating func next(at now: Double, draining: Bool = false) -> (time: Double, frames: Int)? {
        guard now.isFinite else { return nil }
        if anchor == nil { anchor = now }
        guard let anchor else { return nil }
        let rate = Double(LivePCM.rate)
        let elapsed = (now - anchor - (draining ? 0 : Self.delay)) * rate
        guard elapsed >= 1, elapsed < Double(Int.max / 2) else { return nil }
        let through = Int(elapsed)
        // Don't process minutes of stale silence after sleep or a stopped debugger.
        if through - position > LivePCM.rate / 2 { position = through - LivePCM.rate / 10 }
        let count = min(through - position, LivePCM.rate / 10)
        guard count > 0 else { return nil }
        let start = anchor + Double(position) / rate
        position += count
        return (start, count)
    }
}
