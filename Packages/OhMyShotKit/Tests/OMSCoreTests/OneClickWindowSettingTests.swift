import Testing
@testable import OMSCore

/// Settings › Capture › Windows › All-In-One captures a window in one click.
@MainActor
struct OneClickWindowSettingTests {
    @Test func aClickFramesTheWindowUntilOneClickIsTurnedOn() throws {
        try expectSettingPersists(\.allInOneCapturesClickedWindow, defaultValue: false)
    }

    @Test func resetTurnsItOffAgain() throws {
        try expectSettingResets(\.allInOneCapturesClickedWindow, defaultValue: false)
    }
}
