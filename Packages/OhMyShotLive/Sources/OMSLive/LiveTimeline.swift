import Foundation

/// One timeline per output. Starting or stopping a second sink never resets the first clock.
struct LiveTimeline {
    private(set) var origin: Double?
    private(set) var skipped = 0
    private var videoIndex = -1
    private var audioIndex = 0
    private let fps: Double

    init(fps: Int) { self.fps = Double(max(1, fps)) }

    /// The audio worker receives the first video timestamp once, then advances independently.
    init(audioOrigin: Double) {
        fps = 1
        origin = audioOrigin
    }

    /// Project outstanding slots without advancing videoIndex. When the next good frame arrives
    /// video(at:) accounts for the same interval once, even after prolonged surface pressure.
    func missed(through hostTime: Double) -> Int {
        guard let origin else { return skipped }
        let index = ((hostTime - origin) * fps).rounded()
        guard index >= 0, index < Double(Int.max / 2) else { return skipped }
        return skipped + max(0, Int(index) - videoIndex)
    }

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
            // Mixer slots and the final drain use the same absolute sample grid.
            // Rounding the difference instead loses precision at a half-sample Stop.
            let rate = Double(LivePCM.rate)
            let firstFrame = (block.hostTime * rate).rounded()
            let remaining = (cutoff * rate).rounded() - firstFrame
            guard remaining > 0 else { return nil }
            end = Int(min(remaining, Double(block.frames)))
            if !block.captureTiming.isEmpty {
                let first = Int(firstFrame)
                for packet in block.captureTiming where packet.advance > 0 {
                    // The retimed packet may begin before Stop while its actual
                    // samples were captured afterwards. Preserve the preceding audio.
                    let limit = min(remaining - Double(packet.advance), Double(block.frames))
                    let firstExcluded = max(0, packet.range.lowerBound - first, Int(limit))
                    if firstExcluded < packet.range.upperBound - first { end = min(end, firstExcluded) }
                }
            }
        }
        guard trim < end else { return nil }
        let time = Double(start + trim) / Double(LivePCM.rate)
        audioIndex = start + end
        let whole = trim == 0 && end == block.frames
        var samples = whole ? block.samples : Array(block.samples[(2 * trim)..<(2 * end)])
        // A prior packet can end inside the new output, either through a negative
        // clock step or the resampler filter tail. Silence only those positions
        // on this output's copy. The shared mix and its timestamps stay intact.
        for packet in block.captureTiming where packet.delay > 0 && packet.capturedAt < origin {
            let rate = Double(LivePCM.rate)
            let first = Int((block.hostTime * rate).rounded())
            let limit = Int((origin * rate).rounded(.up)) + packet.delay
            let from = max(trim, packet.range.lowerBound - first)
            let until = min(end, min(packet.through, limit) - first)
            if from < until {
                for index in (2 * (from - trim))..<(2 * (until - trim)) { samples[index] = 0 }
            }
        }
        return (LivePCM(samples: samples, hostTime: whole ? block.hostTime : origin + time), time)
    }
}

/// A small capture delay accommodates independently arriving microphone and system audio.
/// Use absolute sample positions so rounding every video interval cannot cause long-term drift.
struct LiveAudioClock {
    private var anchor: Double?
    private var position = 0
    private(set) var skipped = 0
    static let delay: Double = 0.12

    mutating func next(at now: Double, draining: Bool = false) -> (time: Double, frames: Int)? {
        guard now.isFinite else { return nil }
        let rate = Double(LivePCM.rate)
        // The mixer's ring uses absolute sample positions. Put the shared origin on the same grid
        // so a half-sample offset cannot shift a Stop boundary by one sample in one of the sinks.
        if anchor == nil { anchor = (now * rate).rounded() / rate }
        guard let anchor else { return nil }
        let elapsed = draining
            ? (now * rate).rounded() - (anchor * rate).rounded()
            : (now - anchor - Self.delay) * rate
        guard elapsed >= 1, elapsed < Double(Int.max / 2) else { return nil }
        let through = Int(elapsed)
        // Catch up short scheduling delays within the mixer's history. Report longer pauses and
        // discard stale audio instead of replaying minutes of silence after a stopped debugger.
        if through - position > LivePCM.rate {
            let resume = through - LivePCM.rate / 10
            skipped += resume - position
            position = resume
        }
        let count = min(through - position, LivePCM.rate / 10)
        guard count > 0 else { return nil }
        let start = anchor + Double(position) / rate
        position += count
        return (start, count)
    }
}
