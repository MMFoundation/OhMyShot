import Foundation
import Testing
@testable import OMSCore

struct QuickAccessSavedFileTests {
    /// Finder tags the file seconds after it is written; a card that took that for a change saved a second copy as it closed.
    @Test func aCardsCopyStaysSavedAsFinderTagsIt() throws {
        let copy = FileManager.default.temporaryDirectory.appending(path: "QuickAccessSavedFileTests-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: copy) }
        try Data([1]).write(to: copy)
        let before = try #require(RegularFileStamp(copy))
        let saved = QuickAccessItem.SavedFile(copy)
        #expect(setxattr(copy.path(percentEncoded: false), "com.apple.lastuseddate#PS", [1, 2], 2, 0, 0) == 0)
        #expect(RegularFileStamp(copy) != before)
        #expect(saved.validatedURL == copy)
        try Data([1, 2]).write(to: copy)
        #expect(saved.validatedURL == nil)
    }
}
