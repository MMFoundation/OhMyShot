import CoreGraphics
import Foundation
import Testing
@testable import OMSCore

@MainActor
struct CaptionSettingsTests {
    @Test func captionPreferencesAreOptInAndResettable() throws {
        let (settings, defaults, cleanUp) = try makeSettings()
        defer { cleanUp() }
        #expect(!settings.recordingCaptions.enabled && !settings.recordingCaptions.includesInVideo)
        settings.recordingCaptions.enabled = true
        settings.recordingCaptions.language = "ja-JP"
        settings.recordingCaptions.translation = "en"
        settings.recordingCaptions.input = .system
        settings.recordingCaptions.fontFamily = "Menlo"
        settings.recordingCaptions.background = .blue
        settings.recordingCaptions.backgroundOpacity = 0.5
        #expect(SettingsStore(defaults: defaults).recordingCaptions == settings.recordingCaptions)
        settings.resetToDefaults()
        #expect(SettingsStore(defaults: defaults).recordingCaptions == RecordingCaptionSettings())
    }

    @Test func movingAcrossDisplaysAndResizingUsesTheRecordingsCoordinateSpace() {
        var style = RecordingCaptionSettings()
        let region = CGRect(x: -800, y: -400, width: 600, height: 300)
        let placement = CGRect(x: -740, y: -340, width: 480, height: 90)
        style.place(placement, in: region)
        #expect(style.position == .custom && style.frame(in: region) == placement)
        #expect(style.frame(in: CGRect(x: 0, y: 0, width: 1200, height: 600)) == CGRect(x: 120, y: 120, width: 960, height: 180))
        style.position = .top
        #expect(style.frame(in: region).maxY <= region.maxY)
        style.place(CGRect(x: 10, y: 40, width: 1000, height: 500), in: region)
        #expect(style.frame(in: region) == region)
        style.box = .infinite
        #expect(style.placement == RecordingCaptionSettings().box)
    }

    @Test func theDefaultBoxFitsTwoLinesAndManualPlacementWins() {
        let region = CGRect(x: 0, y: 0, width: 3000, height: 1800)
        var options = RecordingCaptionSettings()
        let box = options.sized(for: region).frame(in: region)
        #expect(box.width < 900 && box.height >= options.pointSize * 2.5)
        options.place(CGRect(x: 0, y: 0, width: 1600, height: 150), in: region)
        #expect(options.sized(for: region) == options)
    }

    @Test func subtitlesAreOrderedDeduplicatedAndClampedToTheRecording() {
        func line(_ time: Double, _ value: String) -> RecordingCaption {
            RecordingCaption(start: time, end: time + 2, text: value, box: RecordingCaptionSettings().box)
        }
        let cues = RecordingCaption.timed([line(1.5, "次の電車"), line(0, "old"), line(0, "Hello"), line(4, "late")], duration: 3)
        #expect(cues.count == 2)
        #expect(RecordingCaption.subtitles(cues) == "1\n00:00:00,000 --> 00:00:01,500\nHello\n\n2\n00:00:01,500 --> 00:00:03,000\n次の電車\n")
        #expect(RecordingCaption.subtitles(cues, offset: 59.875).contains("00:00:59,875 --> 00:01:01,375"))
    }
}
