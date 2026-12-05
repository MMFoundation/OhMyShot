import CoreGraphics
import Testing
@testable import OMSCapture

struct OverlayTextSnapSessionTests {
    @Test @MainActor func combinesDisplaysAndRejectsResultsFromAnOldSession() throws {
        let firstFrame = OverlayTextSnapSession.TextFrameGeometry(
            displayID: 1, frame: CGRect(x: -100, y: 50, width: 100, height: 100), pixelsPerPoint: 1
        )
        let secondFrame = OverlayTextSnapSession.TextFrameGeometry(
            displayID: 2, frame: CGRect(x: 0, y: 0, width: 50, height: 50), pixelsPerPoint: 2
        )
        let session = OverlayTextSnapSession()
        session.begin(session: 3, snappingToText: true)

        #expect(session.recordDetectedBlocks(
            [CGRect(x: 8, y: 12, width: 20, height: 10)], in: firstFrame, session: 3
        ))
        #expect(session.recordDetectedBlocks(
            [CGRect(x: 4, y: 6, width: 20, height: 10)], in: secondFrame, session: 3
        ))
        #expect(session.snap?.blocks.count == 2)
        #expect(session.snap?.blocks.contains(CGRect(x: -92, y: 128, width: 20, height: 10)) == true)
        #expect(session.snap?.blocks.contains(CGRect(x: 2, y: 42, width: 10, height: 5)) == true)

        session.begin(session: 4, snappingToText: true)
        #expect(!session.recordDetectedBlocks([], in: firstFrame, session: 3))
        #expect(session.snap == nil)
    }
}
