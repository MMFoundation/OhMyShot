import AppKit
import CoreGraphics
import OMSCore
import Testing
@testable import OMSCapture

#if DEBUG
@MainActor
struct OverlayPurposeTransitionTests: OverlayControllerTestSupport {
    /// `M-04`: `L` recalls the last area in `.record` and `.scroll` sessions, and Annotate Area's
    /// Tab sizing bar labels its primary action "Annotate".
    @Test func lastAreaWorksInRecordAndScrollAndAnnotateSizingUsesAnnotateLabel() async throws {
        let recalled = CGRect(x: 100_120, y: 120, width: 320, height: 200)

        for purpose in [OverlayController.Purpose.record, .scroll] {
            let controller = try makeController()
            defer { controller.cancel() }
            controller.freezesScreen = false
            controller.lastArea = recalled
            controller.begin(mode: .area, purpose: purpose) { _ in }
            let viewA = try #require(controller.overlayView(for: Self.displayA.id))
            controller.overlayViewDidRequestLastArea(viewA)
            if purpose == .record {
                let setup = try #require(controller.recordingSetup)
                #expect(setup.target == .area(recalled))
            } else {
                let setup = try #require(controller.scrollingSetup)
                #expect(setup.area == recalled)
            }
        }

        // Annotate Area always freezes the screen (hasInput becomes true once the first frame loads)
        // and labels its sizing bar's primary action "Annotate" instead of "Capture".
        do {
            let controller = try makeController()
            defer { controller.cancel() }
            controller.lastArea = recalled
            controller.begin(mode: .area, purpose: .annotate) { _ in }
            try await waitUntil(50, interval: .milliseconds(5)) { controller.hasFrames }
            try #require(controller.hasFrames)
            let viewA = try #require(controller.overlayView(for: Self.displayA.id))
            controller.overlayViewDidRequestLastArea(viewA)
            let setup = try #require(controller.allInOneSetup)
            #expect(setup.primaryActionTitle == "Annotate")
        }
    }
}
#endif
