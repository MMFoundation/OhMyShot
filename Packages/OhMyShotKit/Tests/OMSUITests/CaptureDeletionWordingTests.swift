import Foundation
import Testing
@testable import OMSUI

/// A card and Capture History say Delete, with a crossed bin, while captures are erased at once.
struct CaptureDeletionWordingTests {
    @Test func theTrashUnlessDeletedAtOnce() {
        let trash = CaptureDeletionWording(immediately: false), delete = CaptureDeletionWording(immediately: true)
        #expect(trash.action == String(localized: "Move to Trash", bundle: .module))
        #expect(trash.done == String(localized: "Moved to Trash", bundle: .module))
        #expect(trash.failed == String(localized: "Couldn’t Move to Trash", bundle: .module))
        #expect(trash.symbol == "trash")
        #expect(delete.action == String(localized: "Delete", bundle: .module))
        #expect(delete.done == String(localized: "Deleted", bundle: .module))
        #expect(delete.failed == String(localized: "Couldn’t Delete", bundle: .module))
        #expect(delete.symbol == "xmark.bin")
        #expect(trash.failed != delete.failed)
    }
}
