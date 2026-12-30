import Foundation
import Testing
@testable import OMSRecording

struct CaptionPausesTests {
    @Test func aPauseCanStartInOneBufferAndEndInTheNext() {
        var pauses = CaptionPauses()
        func feed(_ time: Double, _ count: Int, _ level: Float) {
            pauses.append(.init(time: time, rate: 1000, samples: .init(repeating: level, count: count)))
        }
        feed(0, 1000, 0.2)
        feed(1, 120, 0)
        feed(1.12, 130, 0.002)
        feed(1.25, 1000, 0.5)
        feed(2.25, 240, 0)
        feed(2.49, 1100, 0.5)
        // One word includes the first pause. The second pause has its own punctuation run.
        let text = "到了下一站 ，谢谢"
        let words = zip(text.indices, [0.0, 0.5, 0.90, 1.46, 1.8, 2.19, 2.23, 2.52, 2.9]).map {
            CaptionPauses.Word(index: $0, time: $1)
        }
        let result = pauses.split(text, start: 0, end: 3.59, words: words)
        #expect(result.map(\.text) == ["到了", "下一站", "谢谢"])
        #expect(result.map(\.start) == [0, 1.25, 2.49])
        #expect(result.map(\.end) == [1, 2.25, 3.59])
        #expect(result.allSatisfy { $0.isFinal })
        #expect(result.map(\.updatesPreview) == [false, false, true])
    }

    @Test func noSplitWithoutBothAPauseAndAWordBoundary() {
        var pauses = CaptionPauses()
        let text = "  Take a breath. Then go!  "
        let boundary = text.range(of: "Then")!.lowerBound
        let words = [CaptionPauses.Word(index: boundary, time: 1.09)]
        func feed(_ time: Double, _ count: Int, _ level: Float) {
            pauses.append(.init(time: time, rate: 1000, samples: .init(repeating: level, count: count)))
        }
        feed(0, 1000, 0.2)
        feed(1, 90, 0)
        feed(1.09, 900, 0.2)
        feed(1.99, 290, 0)
        feed(2.28, 900, 0.2)
        let whole = [CaptionPhrase(text: "Take a breath. Then go!", start: 0, end: 3.2, isFinal: true)]
        #expect(pauses.split(text, start: 0, end: 3.2, words: []) == whole)
        #expect(pauses.split(text, start: 0, end: 3.2, words: words) == whole)
        let matched = pauses.split(text, start: 0, end: 3.2, words: [.init(index: boundary, time: 2.14)])
        #expect(matched.map(\.text) == ["Take a breath.", "Then go!"])
        #expect(pauses.split("  ", start: 0, end: 1, words: []).isEmpty)
    }
}
