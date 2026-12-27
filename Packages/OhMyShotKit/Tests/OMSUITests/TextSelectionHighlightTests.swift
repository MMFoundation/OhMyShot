import AppKit
import Testing
@testable import OMSUI

/// How Capture Text's selection highlight moves while the text is read and once it is done, as Settings › Text ›
/// Capture Text › Animate the selection says.
@MainActor
struct TextSelectionHighlightTests {
    /// Off every display, so nothing shows over what is on screen.
    private static func area(avoiding displays: [CGRect]) throws -> CGRect {
        let left = displays.map(\.minX).min() ?? 0
        let area = CGRect(x: left.rounded(.down) - 180, y: -300, width: 80, height: 24)
        try #require(displays.allSatisfy { !$0.intersects(area) })
        return area
    }

    @Test func aDisplayBelowAndToTheLeftStaysClear() throws {
        let lower = CGRect(x: -1920, y: -500, width: 1920, height: 1080)
        let main = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let area = try Self.area(avoiding: [main, lower])
        #expect(area.maxX < lower.minX)
    }

    /// As it always has, the highlight breathes while a reading takes over a second and fades once it is done: slowly
    /// once text is copied, quickly when there was none. Reduce Motion keeps it still.
    @Test func itBreathesAndFadesUnlessReduceMotionKeepsItStill() throws {
        let highlight = TextSelectionHighlight()
        highlight.show(try Self.area(avoiding: NSScreen.screens.map(\.frame)))
        defer { highlight.cancel() }
        let moves = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        #expect(highlight.moves == moves)
        #expect((highlight.breathing != nil) == moves)
        #expect(highlight.fadeDuration(copied: true) == (moves ? 0.35 : 0))
        #expect(highlight.fadeDuration(copied: false) == (moves ? 0.15 : 0))
    }

    /// Kept still by Settings, it never breathes, and it goes at once, whether text was copied or none was found.
    @Test func keptStillItNeitherBreathesNorFades() throws {
        let highlight = TextSelectionHighlight()
        highlight.animates = { false }
        highlight.show(try Self.area(avoiding: NSScreen.screens.map(\.frame)))
        defer { highlight.cancel() }
        #expect(!highlight.moves)
        #expect(highlight.breathing == nil)
        #expect(highlight.fadeDuration(copied: true) == 0)
        #expect(highlight.fadeDuration(copied: false) == 0)
    }
}
