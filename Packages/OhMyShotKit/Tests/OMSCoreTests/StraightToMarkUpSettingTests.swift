import Testing
@testable import OMSCore

/// Settings › Capture › All-In-One › Go straight to Mark Up.
@MainActor
struct StraightToMarkUpSettingTests {
    @Test func whatIsChosenIsFramedUntilItIsTurnedOn() throws {
        try expectSettingPersists(\.allInOneMarksUpChosenArea, defaultValue: false)
    }

    @Test func resetTurnsItOffAgain() throws {
        try expectSettingResets(\.allInOneMarksUpChosenArea, defaultValue: false)
    }
}
