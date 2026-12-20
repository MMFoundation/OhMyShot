import CoreMedia
import Foundation
import OMSCore
import Testing
@testable import OMSUI

/// Covers the native in-app `RecordingTrimRange` model and `RecordingWindowController` trim + Timeline Editor handoff.
@MainActor
struct RecordingTrimBarTests {
    @Test func trimRangeClampsHandlesRespectsMinimumDurationAndResets() {
        var range = RecordingTrimRange(start: 0, end: 10, duration: 10)
        #expect(!range.isTrimmed)
        #expect(range.cmTimeRange == nil)
        #expect(range.keptDuration == 10)

        // Small sub-slack adjustment does not count as trimmed.
        range.setStart(0.005)
        #expect(!range.isTrimmed)

        // Real trim produces exact CMTimeRange.
        range.setStart(1.5)
        range.setEnd(7.25)
        #expect(range.isTrimmed)
        #expect(abs(range.keptDuration - 5.75) < 1e-6)
        let cm = range.cmTimeRange
        #expect(cm != nil)
        #expect(abs((cm?.start.seconds ?? 0) - 1.5) < 1e-3)
        #expect(abs((cm?.end.seconds ?? 0) - 7.25) < 1e-3)

        // Cannot cross handles past minimumDuration (0.1 s).
        range.setStart(9.5)
        #expect(abs(range.start - (7.25 - RecordingTrimRange.minimumDuration)) < 1e-6)
        range.setEnd(0.1)
        #expect(abs(range.end - (range.start + RecordingTrimRange.minimumDuration)) < 1e-6)

        // Reset restores full bounds.
        range.reset()
        #expect(!range.isTrimmed)
        #expect(range.start == 0 && range.end == 10)
    }

    @Test func clockFormattingHandlesSecondsMinutesAndHours() {
        #expect(RecordingTrimRange.formatClock(0) == "0:00.00")
        #expect(RecordingTrimRange.formatClock(12.349) == "0:12.34")
        #expect(RecordingTrimRange.formatClock(3661.5) == "1:01:01.50")
    }

    @Test func recordingWindowInAppTrimAndTimelineEditorHandoffWork() throws {
        let dummyURL = FileManager.default.temporaryDirectory.appending(path: "dummy-trim-\(UUID().uuidString).mp4")
        var handedOff: (URL, RecordingEdit)?
        let controller = RecordingWindowController(
            fileURL: dummyURL,
            title: "Test Clip",
            pixelWidth: 1280,
            pixelHeight: 720,
            pixelsPerPoint: 2,
            hasOriginal: false,
            actions: .init(
                keep: { _ in dummyURL },
                revert: { dummyURL },
                makeGIF: { _ in },
                save: { _ in nil },
                copy: { _ in },
                openInTimelineEditor: { url, edit in
                    handedOff = (url, edit)
                }
            )
        )

        // Updating trim range updates the active RecordingEdit without relying on Apple's AVPlayerView sheet.
        controller.updateTrimRange(RecordingTrimRange(start: 2.0, end: 6.0, duration: 10.0))
        let edit = controller.edit
        #expect(edit.timeRange != nil)
        #expect(abs((edit.timeRange?.start.seconds ?? 0) - 2.0) < 1e-3)
        #expect(abs((edit.timeRange?.end.seconds ?? 0) - 6.0) < 1e-3)

        // Clicking Timeline Editor hands over the current URL and active trim edit.
        controller.openInTimelineEditor()
        let result = try #require(handedOff)
        #expect(result.0 == dummyURL)
        #expect(result.1.timeRange == edit.timeRange)

        let pending = try #require(controller.beginTimelineHandoff())
        #expect(pending == edit)
        #expect(controller.beginTimelineHandoff() == nil)
        controller.finishTimelineHandoff(opened: false)
        #expect(controller.hasUnkeptEdits && controller.edit == pending)
        #expect(controller.beginTimelineHandoff() == pending)
        controller.finishTimelineHandoff(opened: true)
        #expect(!controller.hasUnkeptEdits)
    }
}
