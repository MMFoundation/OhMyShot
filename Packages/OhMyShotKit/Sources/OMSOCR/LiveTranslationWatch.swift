import CoreGraphics
import Foundation

public struct LiveTranslationWatch: Sendable {
    public enum Decision: Equatable, Sendable {
        case unchanged, settling, read
    }

    public private(set) var delay: Duration = .zero
    private var processed: [UInt8]?
    private var size: CGSize = .zero
    private var pending: (fingerprint: [UInt8], since: ContinuousClock.Instant)?
    private var idlePolls = 0

    public init() {}

    public mutating func observe(
        _ fingerprint: [UInt8]?, size: CGSize, at now: ContinuousClock.Instant = .now
    ) -> Decision {
        guard let fingerprint, let processed, self.size == size else {
            return .read
        }
        if let pending {
            if !LiveFrameDiff.hasChanged(pending.fingerprint, fingerprint) || now - pending.since >= .milliseconds(450) {
                return .read
            }
            self.pending = (fingerprint, pending.since)
        } else if LiveFrameDiff.hasChanged(processed, fingerprint) {
            pending = (fingerprint, now)
        } else {
            idlePolls = min(idlePolls + 1, 5)
            delay = idlePolls < 5 ? .milliseconds(250) : .milliseconds(700)
            return .unchanged
        }
        delay = .milliseconds(100)
        return .settling
    }

    public mutating func didRead(_ fingerprint: [UInt8]?, size: CGSize) {
        processed = fingerprint
        self.size = size
        pending = nil
        idlePolls = 0
        delay = .milliseconds(200)
    }
}

public struct LiveTranslationScroll: Sendable {
    public static let sampleInterval: Duration = .milliseconds(85)
    private static let quiet: Duration = .milliseconds(160)
    private var lastMotion: ContinuousClock.Instant?
    private var previous: [UInt8]?
    private var nearbyDeadline: ContinuousClock.Instant?
    public private(set) var inputDeadline: ContinuousClock.Instant?

    public init() {}

    public var isScrolling: Bool { lastMotion != nil }

    public mutating func wheel(at now: ContinuousClock.Instant = .now) {
        lastMotion = now
        inputDeadline = now + Self.quiet
        previous = nil
    }

    public func probingNearbyWheel(at now: ContinuousClock.Instant = .now) -> Bool {
        nearbyDeadline.map { now < $0 } ?? false
    }

    public mutating func nearbyWheel(at now: ContinuousClock.Instant = .now) -> Bool {
        let first = !probingNearbyWheel(at: now)
        nearbyDeadline = now + Self.quiet
        return first
    }

    public mutating func observe(_ fingerprint: [UInt8]?, detectsPageMotion: Bool = true, at now: ContinuousClock.Instant = .now) {
        if let inputDeadline, now < inputDeadline { return }
        inputDeadline = nil
        defer { previous = fingerprint }
        let checkPage = detectsPageMotion || probingNearbyWheel(at: now)
        if checkPage, let previous, let fingerprint, previous != fingerprint,
           Self.displaced(previous, fingerprint) || Self.pageReplaced(previous, fingerprint) {
            lastMotion = now
        } else if let lastMotion, now - lastMotion >= Self.quiet {
            if let fingerprint {
                guard let previous else { return }
                if checkPage, now - lastMotion < .milliseconds(450), LiveFrameDiff.hasChanged(previous, fingerprint) { return }
            }
            self.lastMotion = nil
        }
    }

    private static func displaced(_ before: [UInt8], _ after: [UInt8]) -> Bool {
        let w = LiveFrameDiff.sampleWidth, h = LiveFrameDiff.sampleHeight
        guard before.count == w * h, after.count == before.count else { return false }
        var beforeRows = [Int](repeating: 0, count: h), afterRows = beforeRows
        var beforeColumns = [Int](repeating: 0, count: w), afterColumns = beforeColumns
        for y in 1..<h {
            var a = 0, b = 0
            for x in 1..<w {
                let i = y * w + x
                a += abs(Int(before[i]) - Int(before[i - 1]))
                b += abs(Int(after[i]) - Int(after[i - 1]))
                beforeColumns[x] += abs(Int(before[i]) - Int(before[i - w]))
                afterColumns[x] += abs(Int(after[i]) - Int(after[i - w]))
            }
            beforeRows[y] = a
            afterRows[y] = b
        }
        return shifted(beforeRows, afterRows, crossSize: w) || shifted(beforeColumns, afterColumns, crossSize: h)
    }

    private static func pageReplaced(_ before: [UInt8], _ after: [UInt8]) -> Bool {
        let w = LiveFrameDiff.sampleWidth, h = LiveFrameDiff.sampleHeight
        guard before.count == w * h, after.count == before.count else { return false }
        var paper = [Int](repeating: 0, count: 16)
        var rows = [Int](repeating: 0, count: 6), columns = rows
        for y in stride(from: 0, to: h, by: 2) {
            for x in stride(from: 0, to: w, by: 2) {
                let i = y * w + x, a = Int(before[i]), difference = abs(a - Int(after[i]))
                if difference <= 4 {
                    paper[a / 16] += 1
                } else if difference >= 16 {
                    rows[y * 6 / h] += 1
                    columns[x * 6 / w] += 1
                }
            }
        }
        let samples = w * h / 4
        let perBand = samples / (6 * 50)
        return (paper.max() ?? 0) > samples / 2
            && rows.filter { $0 >= perBand }.count >= 4
            && columns.filter { $0 >= perBand }.count >= 2
    }

    private static func shifted(_ a: [Int], _ b: [Int], crossSize: Int) -> Bool {
        let n = a.count
        let changes = zip(a, b).filter { abs($0 - $1) >= crossSize * 2 }.count
        guard changes >= n / 6 else { return false }
        for distance in 2...(n / 2) {
            for shift in [distance, -distance] {
                var aligned = 0, stationary = 0, matched = 0
                for i in max(0, -shift)..<min(n, n - shift) {
                    let here = abs(a[i] - b[i]), moved = abs(a[i] - b[i + shift])
                    stationary += here
                    aligned += moved
                    if a[i] >= crossSize * 3, here >= crossSize * 2, moved * 2 < here { matched += 1 }
                }
                if matched >= n / 12, aligned * 2 < stationary { return true }
            }
        }
        return false
    }
}
