import Foundation
import Testing
@testable import OMSCore

@MainActor
struct IssueFeaturesSettingsTests {
    @Test func newSettingsPersistAndResetToDefaults() throws {
        let (defaults, suite) = try makeIsolatedDefaults(prefix: "IssueFeaturesSettingsTests-")
        defer { defaults.removePersistentDomain(forName: suite) }

        func expectDefaults(_ store: SettingsStore, phase: Comment) {
            #expect(!store.captureTextOpensInWindow, phase)
            #expect(store.menuBarStyle == .cards, phase)
            #expect(store.menuBarSections.isDefault, phase)
            #expect(store.recordingResolution == .native, phase)
            #expect(store.recordingTargetSizeMB == 0, phase)
            #expect(!store.recordingStopsAtTargetSize, phase)
            #expect(store.liveTranslationPlacement == .replace, phase)
            #expect(store.liveTranslationAppearsInRecordings, phase)
        }

        let store = SettingsStore(defaults: defaults)
        expectDefaults(store, phase: "First launch")
        store.captureTextOpensInWindow = true
        store.menuBarStyle = .compactList
        store.menuBarSections = ItemLayout(order: ["tools", "capture"], hidden: ["app"])
        store.recordingResolution = .p1080
        store.recordingTargetSizeMB = 25
        store.recordingStopsAtTargetSize = true
        store.liveTranslationPlacement = .beside
        store.liveTranslationAppearsInRecordings = false

        let reloaded = SettingsStore(defaults: defaults)
        #expect(reloaded.captureTextOpensInWindow)
        #expect(reloaded.menuBarStyle == .compactList)
        #expect(reloaded.menuBarSections == ItemLayout(order: ["tools", "capture"], hidden: ["app"]))
        #expect(reloaded.recordingResolution == .p1080)
        #expect(reloaded.recordingTargetSizeMB == 25)
        #expect(reloaded.recordingStopsAtTargetSize)
        #expect(reloaded.liveTranslationPlacement == .beside)
        #expect(!reloaded.liveTranslationAppearsInRecordings)

        reloaded.resetToDefaults()
        expectDefaults(reloaded, phase: "After reset")
    }

    @Test func recordingTargetSizeClampsInvalidValues() throws {
        let (defaults, suite) = try makeIsolatedDefaults(prefix: "IssueFeaturesSettingsTests-")
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = SettingsStore(defaults: defaults)
        store.recordingTargetSizeMB = -50
        #expect(store.recordingTargetSizeMB == 0)
        store.recordingTargetSizeMB = 999_999
        #expect(store.recordingTargetSizeMB == RecordingSizeTarget.maxCustomMB)
    }

    @Test func recordingResolutionScalesProportionallyWithoutUpscaling() {
        #expect(RecordingResolution.native.resolvedSize(sourceWidth: 1, sourceHeight: 301) == (2, 300))
        #expect(RecordingResolution.p720.resolvedSize(sourceWidth: -10, sourceHeight: 0) == (2, 2))
        // 5K 16:9 display
        #expect(RecordingResolution.native.resolvedSize(sourceWidth: 5120, sourceHeight: 2880) == (5120, 2880))
        #expect(RecordingResolution.p2160.resolvedSize(sourceWidth: 5120, sourceHeight: 2880) == (3840, 2160))
        #expect(RecordingResolution.p1440.resolvedSize(sourceWidth: 5120, sourceHeight: 2880) == (2560, 1440))
        #expect(RecordingResolution.p1080.resolvedSize(sourceWidth: 5120, sourceHeight: 2880) == (1920, 1080))
        #expect(RecordingResolution.p720.resolvedSize(sourceWidth: 5120, sourceHeight: 2880) == (1280, 720))

        // MacBook Pro 14" (3024 × 1964) keeps aspect ratio and even dimensions
        #expect(RecordingResolution.p1080.resolvedSize(sourceWidth: 3024, sourceHeight: 1964) == (1662, 1080))
        #expect(RecordingResolution.p1440.resolvedSize(sourceWidth: 3024, sourceHeight: 1964) == (2216, 1440))

        // Never upscales a smaller window
        #expect(RecordingResolution.p1440.resolvedSize(sourceWidth: 1280, sourceHeight: 720) == (1280, 720))
        #expect(!RecordingResolution.p1440.isApplicable(toWidth: 1280, height: 720))
        #expect(RecordingResolution.applicableOptions(forWidth: 1920, height: 1080) == [.native, .p720])
        #expect(RecordingResolution.applicableOptions(forWidth: 3024, height: 1964) == [.native, .p1440, .p1080, .p720])

        // Portrait window caps by oriented bounds
        let portrait = RecordingResolution.p1080.resolvedSize(sourceWidth: 1200, sourceHeight: 2400)
        #expect(portrait == (960, 1920))
    }

    @Test func recordingSizeReportEvaluatesPassAndOverage() {
        let met = RecordingSizeReport(actualBytes: 6_400_000, targetBytes: 10_000_000)
        #expect(met.metTarget)
        #expect(met.overageBytes == 0)
        #expect(!met.summary.isEmpty && !met.badgeText.isEmpty)

        let over = RecordingSizeReport(actualBytes: 12_800_000, targetBytes: 10_000_000)
        #expect(!over.metTarget)
        #expect(over.overageBytes == 2_800_000)
        #expect(!over.summary.isEmpty && !over.badgeText.isEmpty)

        // Auto-stop threshold leaves positive finalization headroom below target
        let threshold = RecordingSizeTarget.autoStopThresholdBytes(forTargetBytes: 10_000_000)
        #expect(threshold > 9_000_000 && threshold < 10_000_000)
    }

    @Test func recordingReportMeasuresTheFileLeftAfterRenderOrFallback() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "Recording.mp4")
        let target = RecordingSizeTarget.bytes(forMB: 10)
        #expect(RecordingSizeReport.measuring(file, targetBytes: target) == nil)
        for bytes in [target - 1, target, target + 1] {
            let next = folder.appending(path: "Render.mp4")
            try Data().write(to: next)
            let handle = try FileHandle(forWritingTo: next)
            try handle.truncate(atOffset: UInt64(bytes))
            try handle.close()
            if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
            try FileManager.default.moveItem(at: next, to: file)
            let report = try #require(RecordingSizeReport.measuring(file, targetBytes: target))
            #expect(report.actualBytes == bytes)
            #expect(report.metTarget == (bytes <= target))
            #expect(report.overageBytes == max(0, bytes - target))
        }
        #expect(RecordingSizeReport.measuring(file, targetBytes: 0) == nil)
        let missing = folder.appending(path: "Failed render.mp4")
        #expect(throws: (any Error).self) {
            try AtomicFileCopy.perform(from: missing, to: file, copy: { try FileManager.default.copyItem(at: $0, to: $1) })
        }
        #expect(RecordingSizeReport.measuring(file, targetBytes: target)?.actualBytes == target + 1)
    }
}
