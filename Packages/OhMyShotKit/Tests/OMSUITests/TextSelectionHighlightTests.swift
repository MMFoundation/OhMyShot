import AppKit
import Testing
@testable import OMSUI

/// How Capture Text's selection highlight moves while the text is read and once it is done, as Settings › Text ›
/// Capture Text › Animate the selection says.
@MainActor
struct TextSelectionHighlightTests {
    /// Off every display, so nothing shows over what is on screen.
    private static let area = CGRect(x: -300, y: -300, width: 80, height: 24)

    /// As it always has, the highlight breathes while a reading takes over a second and fades once it is done: slowly
    /// once text is copied, quickly when there was none. Reduce Motion keeps it still.
    @Test func itBreathesAndFadesUnlessReduceMotionKeepsItStill() {
        let highlight = TextSelectionHighlight()
        highlight.show(Self.area)
        defer { highlight.cancel() }
        let moves = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        #expect(highlight.moves == moves)
        #expect((highlight.breathing != nil) == moves)
        #expect(highlight.fadeDuration(copied: true) == (moves ? 0.35 : 0))
        #expect(highlight.fadeDuration(copied: false) == (moves ? 0.15 : 0))
    }

    /// Kept still by Settings, it never breathes, and it goes at once, whether text was copied or none was found.
    @Test func keptStillItNeitherBreathesNorFades() {
        let highlight = TextSelectionHighlight()
        highlight.animates = { false }
        highlight.show(Self.area)
        defer { highlight.cancel() }
        #expect(!highlight.moves)
        #expect(highlight.breathing == nil)
        #expect(highlight.fadeDuration(copied: true) == 0)
        #expect(highlight.fadeDuration(copied: false) == 0)
    }
}
