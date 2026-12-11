import Foundation
import Testing
@testable import OMSOCR

struct LiveTranslationScrollTests {
    private let w = LiveFrameDiff.sampleWidth, h = LiveFrameDiff.sampleHeight

    private func page(at offset: Int, horizontal: Bool = false) -> [UInt8] {
        var image = [UInt8](repeating: 246, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                let row = (horizontal ? x : y) + offset
                let column = horizontal ? y : x
                let line = row / 13
                if (2...8).contains(row % 13), (10..<(58 + line * 7 % 47)).contains(column),
                   (column + line * 5) % 7 < 4 {
                    image[y * w + x] = 24
                }
            }
        }
        return image
    }

    @Test(arguments: [false, true])
    func sustainedDisplacementDoesNotTimeOutAndTheFinalPageSettles(horizontal: Bool) {
        let start = ContinuousClock.now
        var scroll = LiveTranslationScroll()
        for step in 0...18 {
            let page = page(at: 120 - step * 6, horizontal: horizontal)
            scroll.observe(page, at: start + .milliseconds(90 * step))
            #expect(scroll.isScrolling == (step > 0))
        }
        scroll.observe(page(at: 12, horizontal: horizontal), at: start + .milliseconds(1700))
        #expect(scroll.isScrolling)
        scroll.observe(page(at: 12, horizontal: horizontal), at: start + .milliseconds(1800))
        #expect(!scroll.isScrolling)
        #expect(scroll.inputDeadline == nil)
    }

    @Test func wheelAndMomentumShareOneQuietPeriodBeforeResampling() {
        let start = ContinuousClock.now
        var scroll = LiveTranslationScroll()
        scroll.observe(page(at: 0), at: start)
        for i in 0...24 {
            scroll.wheel(at: start + .milliseconds(i * 90))
            scroll.observe(page(at: 2 * i), at: start + .milliseconds(i * 90 + 70))
            #expect(scroll.isScrolling)
        }
        let final = page(at: 60)
        scroll.observe(final, at: start + .milliseconds(2320))
        #expect(scroll.isScrolling)
        scroll.observe(final, at: start + .milliseconds(2410))
        #expect(!scroll.isScrolling)
    }

    @Test func anAnimatedBackgroundOrOneChangingSubtitleIsNotScrolling() {
        let start = ContinuousClock.now
        var scroll = LiveTranslationScroll()
        for step in 0..<12 {
            scroll.observe(Array(repeating: UInt8(step * 15), count: w * h), at: start + .milliseconds(step * 100))
            #expect(!scroll.isScrolling)
        }
        scroll = LiveTranslationScroll()
        let original = page(at: 0)
        scroll.observe(original, at: start)
        var caption = original
        for y in 88...93 {
            for x in 30..<150 { caption[y * w + x] = x.isMultiple(of: 3) ? 30 : 234 }
        }
        scroll.observe(caption, at: start + .milliseconds(300))
        #expect(!scroll.isScrolling)
    }

    @Test func jumpingByWholePagesStaysSuppressedEvenWithoutMatchingRows() {
        let start = ContinuousClock.now
        var scroll = LiveTranslationScroll()
        var image = [UInt8](repeating: 248, count: w * h)
        for step in 0...15 {
            for y in 0..<h {
                for x in 8..<(w - 8) {
                    image[y * w + x] = y % 13 < 6 && (x + step * 3 + y / 13) % 9 < 3 ? 32 : 248
                }
            }
            scroll.observe(image, at: start + .milliseconds(step * 100))
            #expect(scroll.isScrolling == (step != 0))
        }
        scroll.observe(image, at: start + .milliseconds(1700))
        #expect(!scroll.isScrolling)
    }

    @Test func aPanningBackdropUnderASubtitleStripDoesNotOverrideTheWheel() {
        var scroll = LiveTranslationScroll()
        let start = ContinuousClock.now
        for i in 0...10 {
            scroll.observe(page(at: i * 4), detectsPageMotion: false, at: start + .milliseconds(i * 100))
            #expect(!scroll.isScrolling)
        }
        scroll.wheel(at: start + .milliseconds(1010))
        #expect(scroll.isScrolling)
        scroll.observe(page(at: 48), detectsPageMotion: false, at: start + .milliseconds(1180))
        scroll.observe(page(at: 52), detectsPageMotion: false, at: start + .milliseconds(1270))
        #expect(!scroll.isScrolling)
    }

    @Test func scrollingOutsideASelectionOnlySuspendsItIfTheWatchedPixelsMove() {
        var scroll = LiveTranslationScroll()
        let start = ContinuousClock.now
        let still = page(at: 0)
        scroll.observe(still, detectsPageMotion: false, at: start)
        let first = scroll.nearbyWheel(at: start + .milliseconds(50))
        #expect(first)
        scroll.observe(still, detectsPageMotion: false, at: start + .milliseconds(70))
        #expect(!scroll.isScrolling)
        let repeated = scroll.nearbyWheel(at: start + .milliseconds(100))
        #expect(!repeated)
        scroll.observe(page(at: 7), detectsPageMotion: false, at: start + .milliseconds(150))
        #expect(scroll.isScrolling)
        scroll.observe(page(at: 7), detectsPageMotion: false, at: start + .milliseconds(350))
        #expect(!scroll.isScrolling && !scroll.probingNearbyWheel(at: start + .milliseconds(350)))
    }
}
