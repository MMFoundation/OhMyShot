import Foundation

/// A recognizer can finalize several sentences together and even include the intervening
/// silence in a word. Keep only recent pause times, then align those with the final words.
struct CaptionPauses: Sendable {
    struct Word: Sendable {
        let index: String.Index
        let time: TimeInterval
    }

    private var quietSince: TimeInterval?
    private var ranges: [Range<TimeInterval>] = []

    mutating func append(_ packet: CaptionAudio) {
        guard packet.time.isFinite, packet.rate > 0, packet.rate.isFinite else { return }
        let window = max(1, Int(min(packet.rate / 100, Double(packet.samples.count))))
        for offset in stride(from: 0, to: packet.samples.count, by: window) {
            let time = packet.time + Double(offset) / packet.rate
            let samples = packet.samples[offset..<min(offset + window, packet.samples.count)]
            if samples.contains(where: { abs($0) > 0.01 }) {
                if let start = quietSince, time - start >= 0.2 {
                    ranges.append(start..<time)
                    ranges.removeAll { $0.upperBound < time - 120 }
                }
                quietSince = nil
            } else if quietSince == nil {
                quietSince = time
            }
        }
    }

    func split(_ text: String, start: TimeInterval, end: TimeInterval, words: [Word]) -> [CaptionPhrase] {
        var result: [CaptionPhrase] = []
        var index = text.startIndex
        var time = start
        let trim = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",，、"))
        for pause in ranges where pause.lowerBound - time >= 0.8 && end - pause.upperBound >= 0.6 {
            // A comma can have a timestamp of its own. Keep punctuation with the preceding text.
            let center = (pause.lowerBound + pause.upperBound) / 2
            let nearby = words.lazy.filter { word in
                word.time >= pause.lowerBound - 0.2 && word.time <= pause.upperBound + 0.2 &&
                    word.index > index && word.index < text.endIndex &&
                    (text[word.index].isLetter || text[word.index].isNumber)
            }
            guard let word = nearby.min(by: { abs($0.time - center) < abs($1.time - center) }) else { continue }
            let part = text[index..<word.index].trimmingCharacters(in: trim)
            guard !part.isEmpty else { continue }
            result.append(.init(text: part, start: time, end: pause.lowerBound, isFinal: true, updatesPreview: false))
            index = word.index
            time = pause.upperBound
        }
        let last = text[index...].trimmingCharacters(in: .whitespacesAndNewlines)
        if !last.isEmpty {
            result.append(.init(text: last, start: time, end: end, isFinal: true))
        }
        return result
    }
}
