import CoreMedia
import Foundation

/// A circular deque whose logical indices survive eviction and growth. Snapshots copy only the selected range.
struct ReplayDeque<Element>: RandomAccessCollection {
    private var slots: [Element?] = []
    private(set) var startIndex = 0
    private(set) var endIndex = 0

    subscript(index: Int) -> Element {
        precondition(indices.contains(index))
        return slots[index & (slots.count - 1)]!
    }

    mutating func append(_ element: Element) {
        if count == slots.count {
            let capacity = Swift.max(16, slots.count * 2)
            var grown = [Element?](repeating: nil, count: capacity)
            for index in indices { grown[index & (capacity - 1)] = self[index] }
            slots = grown
        }
        slots[endIndex & (slots.count - 1)] = element
        endIndex += 1
    }

    @discardableResult
    mutating func removeFirst() -> Element {
        precondition(!isEmpty)
        let slot = startIndex & (slots.count - 1)
        let element = slots[slot]!
        slots[slot] = nil
        startIndex += 1
        return element
    }

    func lowerBound(where matches: (Element) -> Bool) -> Int {
        var low = startIndex
        var high = endIndex
        while low < high {
            let mid = low + (high - low) / 2
            if matches(self[mid]) { high = mid } else { low = mid + 1 }
        }
        return low
    }
}

extension ReplayRingBuffer {
    struct VideoHistory {
        private(set) var samples = ReplayDeque<VideoEntry>()
        private var keyframes = ReplayDeque<Int>()
        private(set) var bytes = 0

        mutating func append(_ entry: VideoEntry) {
            guard samples.last.map({ $0.pts < entry.pts }) ?? entry.isKeyFrame else { return }
            if entry.isKeyFrame { keyframes.append(samples.endIndex) }
            samples.append(entry)
            bytes += entry.byteCount
        }

        mutating func trim(before cutoff: TimeInterval, maxBytes: Int) {
            while keyframes.count > 1 {
                let next = keyframes[keyframes.startIndex + 1]
                guard bytes > maxBytes || samples[next].pts.seconds <= cutoff else { break }
                keyframes.removeFirst()
                while samples.startIndex < next { bytes -= samples.removeFirst().byteCount }
            }
        }

        func keyframes(around time: CMTime) -> (before: Int?, after: Int?) {
            let split = keyframes.lowerBound { samples[$0].pts > time }
            return (
                split > keyframes.startIndex ? keyframes[split - 1] : nil,
                split < keyframes.endIndex ? keyframes[split] : nil
            )
        }
    }

    struct AudioHistory {
        private var chunks = ReplayDeque<AudioChunk>()
        private(set) var bytes = 0
        var latestEnd: Double? { chunks.last?.end.seconds }
        // New sound can arrive while a Save command waits for its export.
        // Retain gaps in the rolling window, excluding intentional mute.
        private var gaps = ReplayDeque<(start: Double, end: Double)>()

        mutating func noteGap(until end: Double, listeningSince start: Double?) {
            guard let start else { return }
            let last = max(start, latestEnd ?? start)
            if end - last >= AudioWatch.stallAfter { gaps.append((last, end)) }
        }

        func includesGap(from start: CMTime, until end: CMTime) -> Bool {
            let index = gaps.lowerBound { $0.end > start.seconds }
            guard index < gaps.endIndex else { return false }
            let gap = gaps[index]
            return min(gap.end, end.seconds) - gap.start >= AudioWatch.stallAfter
        }

        mutating func append(_ chunk: AudioChunk, listeningSince start: Double? = nil) {
            if let last = chunks.last {
                guard chunk.pts > last.pts, chunk.end > last.end,
                      chunk.pts >= last.end - CMTime(value: 1, timescale: 1000) else { return }
            }
            noteGap(until: chunk.pts.seconds, listeningSince: start)
            chunks.append(chunk)
            bytes += chunk.data.count
        }

        mutating func trim(before cutoff: TimeInterval) {
            while let first = chunks.first, first.end.seconds < cutoff {
                bytes -= chunks.removeFirst().data.count
            }
            while let first = gaps.first, first.end <= cutoff { gaps.removeFirst() }
        }

        func snapshot(from start: CMTime, until end: CMTime) -> [AudioChunk] {
            guard end > start else { return [] }
            let first = chunks.lowerBound { $0.end > start }
            let past = chunks.lowerBound { $0.pts >= end }
            return Array(chunks[first..<past])
        }
    }
}
