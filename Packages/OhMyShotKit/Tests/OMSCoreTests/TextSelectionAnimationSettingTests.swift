import Testing
@testable import OMSCore

/// Settings › Text › Capture Text › Animate the selection.
@MainActor
struct TextSelectionAnimationSettingTests {
    /// The selection breathes and fades as it always has until Settings keep it still, and what is chosen is kept.
    @Test func itMovesUntilKeptStillAndThenStaysStill() throws {
        try expectSettingPersists(\.animatesTextSelection, defaultValue: true)
    }

    @Test func resetMovesItAgain() throws {
        try expectSettingResets(\.animatesTextSelection, defaultValue: true)
    }
}
