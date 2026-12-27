import Testing
@testable import OMSCore

@MainActor
struct SnapSelectionSettingTests {
    @Test func selectionsDoNotSnapToTextUnlessAskedFor() throws {
        try expectSettingPersists(\.snapSelectionToText, defaultValue: false)
    }
}
