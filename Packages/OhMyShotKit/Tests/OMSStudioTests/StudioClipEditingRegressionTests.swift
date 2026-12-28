import CoreGraphics
import Foundation
import Testing
@_spi(StudioUI) @testable import OMSStudio

@MainActor
struct StudioClipEditingRegressionTests {
    private func document(
        _ project: StudioProject = StudioProject(), duration: Double = 10, camera: Bool = false
    ) throws -> StudioDocument {
        let folder = FileManager.default.temporaryDirectory.appending(path: "OMSStudioClipTests-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let source = folder.appending(path: "source.mp4")
        try Data(count: 10_000).write(to: source)
        var telemetry = StudioTelemetry(
            width: 1600, height: 1000, pixelsPerPoint: 1,
            samples: [.init(time: 0, x: 400, y: 200, cursor: 0)],
            clicks: [2.0, 2.3].map { .init(time: $0, x: 400, y: 200, button: .primary) }
        )
        if camera {
            telemetry.camera = .init(start: 0, bubble: StudioProject.Camera())
            try Data().write(to: folder.appending(path: StudioFiles.camera))
        }
        let doc = StudioDocument(
            source: source, telemetry: telemetry, project: project, duration: duration,
            recordingSize: CGSize(width: 1600, height: 1000), folder: folder, hasBeenExported: false, background: { _, _ in nil }
        )
        doc.compositionLoader = { _, _ in throw CancellationError() }
        return doc
    }

    private func finish(_ doc: StudioDocument) {
        doc.releasePreview()
        try? FileManager.default.removeItem(at: doc.folder)
    }

    private func undoManager(for doc: StudioDocument) -> UndoManager {
        let undo = UndoManager()
        undo.groupsByEvent = false
        doc.undoManagerProvider = { undo }
        return undo
    }

    private func step<T>(_ undo: UndoManager, _ body: () -> T) -> T {
        undo.beginUndoGrouping()
        defer { undo.endUndoGrouping() }
        return body()
    }

    @Test func splitEligibilityMatchesSourceTimeAtJoinsAndRetimedEdges() throws {
        for (time, possible) in [(0.0, false), (0.049, false), (0.05, true), (4, false),
                                 (4.024, false), (4.025, true), (6.975, true), (6.976, false), (7, false)] {
            let doc = try document(.init(clips: [
                .init(sourceStart: 0, sourceEnd: 4), .init(sourceStart: 4, sourceEnd: 10, speed: 2)
            ]))
            defer { finish(doc) }
            let undo = undoManager(for: doc)
            doc.time = time
            #expect((doc.splitIssue == nil) == possible)
            #expect((step(undo) { doc.splitAt() } != nil) == possible)
            #expect(doc.splitIssue != nil)
            if possible {
                undo.undo()
                #expect(doc.splitIssue == nil)
            }
        }
        let doc = try document(.init(cuts: [2...4]))
        defer { finish(doc) }
        doc.time = 3
        #expect(doc.splitIssue != nil && doc.splitAt() == nil)
        doc.time = 5
        #expect(doc.splitIssue == nil && doc.splitAt() != nil)
    }

    @Test func splittingInsideACrossfadeKeepsTheNewJoinAtThePlayhead() throws {
        let doc = try document(.init(clips: [
            .init(sourceStart: 0, sourceEnd: 3),
            .init(sourceStart: 3, sourceEnd: 6, transitionIn: .crossfade, transitionDuration: 0.9)
        ]))
        defer { finish(doc) }
        let undo = undoManager(for: doc)
        doc.time = 2.3
        let source = try #require(doc.shownPrimaryTime)
        let second = try #require(step(undo) { doc.splitAt() })
        #expect(doc.selectedClip == second && abs(doc.time - 3.11) < 0.000_001)
        #expect(abs((doc.shownPrimaryTime ?? 0) - source) < 0.000_001)
        #expect(doc.splitIssue != nil && doc.splitAt() == nil)
        undo.undo()
        #expect(abs(doc.time - 2.3) < 0.000_001 && doc.splitIssue == nil)
        undo.redo()
        #expect(abs(doc.time - 3.11) < 0.000_001 && doc.splitIssue != nil)
    }

    @Test func splitKeepsThePausedFrameAndTitleThroughUndoAndRedo() throws {
        let project = StudioProject(
            cuts: [0...2], speeds: [.init(start: 2, end: 4, rate: 2)],
            textOverlays: [.init(start: 5, end: 7, text: "After the cut")]
        )
        let doc = try document(project)
        defer { finish(doc) }
        let undo = undoManager(for: doc)
        doc.time = 5
        let second = try #require(step(undo) { doc.splitAt() })
        let split = doc.project
        #expect(split.clips.map(\.sourceStart) == [2, 4, 5])
        #expect(split.clips.map(\.speed) == [2, 1, 1])
        #expect(split.cuts.isEmpty && split.speeds.isEmpty)
        #expect(split.textOverlays.first?.start == 2 && split.textOverlays.first?.end == 4)
        #expect(doc.selectedClip == second && doc.time == 2 && doc.shownPrimaryTime == 5)
        #expect(doc.movieDuration == 7)
        undo.undo()
        #expect(doc.project == project && doc.time == 5 && doc.movieTime(doc.time) == 2)
        undo.redo()
        #expect(doc.project == split && doc.time == 2 && doc.shownPrimaryTime == 5)
    }

    @Test func conversionRejectsFreezeHoldsAndShortRetainedSlicesBeforeCopying() async throws {
        for project in [
            StudioProject(freezeFrames: [.init(at: 3, duration: 2)]),
            StudioProject(cuts: [0.04...1]),
            StudioProject(speeds: [.init(start: 0.04, end: 1, rate: 2)])
        ] {
            let doc = try document(project)
            defer { finish(doc) }
            doc.videoClipImporter = { _, _ in Issue.record("The import must stop before copying"); return 1 }
            let before = doc.movieTime(5)
            #expect(doc.clipConversionIssue != nil && doc.materializeClips().isEmpty)
            #expect(doc.splitIssue == doc.clipConversionIssue)
            #expect(doc.splitAt(5) == nil)
            await #expect(throws: (any Error).self) { try await doc.appendVideoClip(from: doc.source) }
            #expect(doc.project == project && doc.movieTime(5) == before)
            if !project.freezeFrames.isEmpty { #expect(doc.movieDuration == 12 && before == 7) }
        }
    }

    @Test func minimumTrimKeepsIdentityAndInvalidTimelinesNeverRevertToSingleMode() async throws {
        let doc = try document()
        defer { finish(doc) }
        let tail = try #require(doc.splitAt(2))
        doc.deleteClip(try #require(doc.project.clips.first?.id))
        doc.trimEnd(to: 0)
        #expect(doc.selectedClip == tail && abs(doc.movieDuration - 0.05) < 1e-9)
        let saved = try JSONDecoder().decode(StudioProject.self, from: JSONEncoder().encode(doc.project))
        #expect(saved.opened(for: doc.telemetry, duration: doc.duration).clips.map(\.id) == [tail])
        doc.updateClip(tail) { $0.speed = 2 }
        #expect(doc.project.clips.first?.sourceStart == 2 && abs(doc.timelineDuration - 0.025) < 1e-9)

        let invalid = StudioProject.TimelineClip(sourceStart: 2, sourceEnd: 2.04)
        let valid = StudioProject.TimelineClip(sourceStart: 3, sourceEnd: 5)
        for clips in [[invalid], [invalid, valid], [valid, valid]] {
            doc.project = StudioProject(clips: clips).opened(for: doc.telemetry, duration: doc.duration)
            #expect(doc.isMultiClip && doc.project.clips == clips)
            #expect(doc.clipConversionIssue != nil && doc.splitAt(1) == nil)
            await #expect(throws: StudioError.noVideo) { try await doc.makeExportComposition() }
        }
        doc.deleteClip(valid.id)
        #expect(doc.isMultiClip)
    }

    @Test func trimsBeyondPrimaryDurationUseEachClipsSpeedOnce() throws {
        let primary = StudioProject.TimelineClip(sourceStart: 0, sourceEnd: 2)
        let slow = StudioProject.TimelineClip(mediaAsset: "clip.mov", sourceStart: 0, sourceEnd: 8, speed: 0.5)
        let doc = try document(.init(clips: [primary, slow]), duration: 2)
        defer { finish(doc) }
        let undo = undoManager(for: doc)
        doc.time = 8
        step(undo) { doc.trimEnd() }
        #expect(doc.project.clips.last?.sourceEnd == 3 && doc.timelineDuration == 8)
        undo.undo()
        #expect(doc.timelineDuration == 18)
        step(undo) { doc.moveClip(slow.id, by: -1) }
        doc.time = 10
        step(undo) { doc.trimStart() }
        #expect(doc.project.clips.first?.sourceStart == 5 && doc.timelineDuration == 8)
        undo.undo()
        #expect(doc.project.clips == [slow, primary])
    }

    @Test func explicitClipsRejectRangeEditsAndLatePauseDetection() async throws {
        let doc = try document(.init(
            cuts: [2...3], speeds: [.init(start: 1, end: 2, rate: 2)],
            clips: [.init(sourceStart: 2, sourceEnd: 7)], freezeFrames: [.init(at: 2)]
        ))
        defer { finish(doc) }
        let before = doc.project
        let freeze = try #require(before.freezeFrames.first)
        for selection in [StudioSelection.range(0...1), .cut(2), .speed(1), .freezeFrame(freeze.id)] {
            doc.selection = selection
            #expect(doc.selection == .none && !doc.canSetSpeed && !doc.canCutChosenRange)
        }
        doc.cut(0...1)
        doc.keepOnly(2...4)
        doc.restoreCut(at: 2)
        #expect(doc.resizeCut(at: 2, start: 2, end: 4) == nil)
        #expect(!doc.canAddSpeed)
        doc.addSpeed()
        doc.setSpeed(3)
        doc.removeSpeed(at: 1)
        #expect(doc.moveSpeed(at: 1, to: 4) == nil)
        #expect(doc.resizeSpeed(at: 1, start: 1, end: 4) == nil)
        #expect(doc.addFreezeFrame() == nil)
        doc.removeFreezeFrame(freeze.id)
        #expect(await doc.removePauses() == 0)
        #expect(doc.applyDetectedPauses([0...1]) == 0)
        #expect(doc.project == before)
    }

    @Test func pauseRemovalRefusesAnEmptyUnionAndCountsOnlyNewPauses() throws {
        let doc = try document(.init(cuts: [5...10]))
        defer { finish(doc) }
        let undo = undoManager(for: doc)
        #expect(doc.applyDetectedPauses([0...6]) == 0)
        #expect(doc.project.cuts == [5...10] && doc.recordingTime(0) == 0 && doc.movieDuration == 5)
        #expect(!undo.canUndo)
        let count = step(undo) { doc.applyDetectedPauses([1...2, 4...6, 7...8]) }
        #expect(count == 2 && doc.project.cuts == [1...2, 4...10])
        undo.undo()
        #expect(doc.project.cuts == [5...10])
    }

    @Test func undoRedoBatchAndDragEndUnnamedCoalescing() throws {
        let doc = try document()
        defer { finish(doc) }
        let undo = undoManager(for: doc)
        let initial = doc.project
        step(undo) { doc.project.padding = 0.15 }
        undo.undo()
        step(undo) { doc.project.padding = 0.2 }
        #expect(!undo.canRedo && undo.canUndo)
        undo.undo()
        #expect(doc.project == initial)
        undo.redo()
        step(undo) { doc.project.padding = 0.21 }
        step(undo) { doc.performBatchEdit(named: "Batch") { doc.project.shadow = 0.8 } }
        step(undo) { doc.project.padding = 0.22 }
        undo.undo()
        #expect(doc.project.padding == 0.21 && doc.project.shadow == 0.8)
        undo.undo()
        #expect(doc.project.shadow == initial.shadow)
        step(undo) { doc.project.padding = 0.23 }
        step(undo) {
            doc.beginContinuousChange()
            doc.project.shadow = 0.6
            doc.project.shadow = 0.7
            doc.endContinuousChange()
        }
        step(undo) { doc.project.padding = 0.24 }
        undo.undo()
        #expect(doc.project.padding == 0.23 && doc.project.shadow == 0.7)
        undo.undo()
        #expect(doc.project.shadow == initial.shadow)
    }

    @Test func zoomAndLayoutUseTheCurrentPrimaryOccurrence() throws {
        let doc = try document(.init(clips: [
            .init(sourceStart: 5, sourceEnd: 10, speed: 2),
            .init(mediaAsset: "external.mov", sourceStart: 0, sourceEnd: 2),
            .init(sourceStart: 0, sourceEnd: 5)
        ]), camera: true)
        defer { finish(doc) }
        doc.time = 1
        doc.addZoom()
        doc.addCameraSegment()
        #expect(doc.project.zooms.first?.start == 7 && doc.project.zooms.first?.end == 9)
        #expect(doc.project.cameraSegments.first?.start == 7 && doc.project.cameraSegments.first?.end == 10)
        doc.time = 2
        doc.addZoom()
        #expect(doc.project.zooms.last?.end == 10)
        doc.time = 3
        #expect(doc.shownPrimaryTime == nil && !doc.canAddZoom && !doc.canAddCameraSegment)
        let before = doc.project
        doc.addZoom()
        doc.addCameraSegment()
        #expect(doc.project == before)
    }

    @Test func cropAndResetRefreshOnlyAutomaticZoomsInOneGesture() throws {
        let manual = StudioProject.Zoom(start: 7, end: 9, scale: 2, isAutomatic: false)
        let doc = try document(.init(zooms: [manual]))
        defer { finish(doc) }
        doc.setAutomaticZooms(true)
        let before = doc.project
        #expect(before.zooms.count == 2)
        let undo = undoManager(for: doc)
        step(undo) {
            doc.beginContinuousChange()
            doc.setCrop(CGRect(x: 0.4, y: 0, width: 0.6, height: 1))
            doc.setCrop(CGRect(x: 0.5, y: 0, width: 0.5, height: 1))
            doc.endContinuousChange()
        }
        #expect(!doc.hasEventsToFollow && doc.project.zooms == [manual])
        undo.undo()
        #expect(doc.project == before)
        undo.redo()
        step(undo) { doc.resetCrop() }
        #expect(doc.project.zooms.count == 2 && doc.project.zooms.last == manual)
    }

    @Test func touchingUnsortedIntervalsLeaveTheSameGapInEveryLane() throws {
        let doc = try document(camera: true)
        defer { finish(doc) }
        let ranges = [1.0...2.0, 2.0...3.0, 0.0...1.0, 5.0...8.0]
        doc.project.zooms = ranges.map { .init(start: $0.lowerBound, end: $0.upperBound, scale: 2, isAutomatic: false) }
        doc.project.cameraSegments = ranges.map { .init(start: $0.lowerBound, end: $0.upperBound, layout: .cameraOnly) }
        doc.project.speeds = ranges.map { .init(start: $0.lowerBound, end: $0.upperBound, rate: 2) }
        doc.time = 0.5
        doc.addZoom()
        doc.addCameraSegment()
        doc.addSpeed()
        #expect(doc.project.zooms.contains { $0.start == 3 && $0.end == 5 })
        #expect(doc.project.cameraSegments.contains { $0.start == 3 && $0.end == 5 })
        #expect(doc.project.speeds.contains { $0.start == 3 && $0.end == 5 })
    }

    @Test func estimateUsesOnlyThePlayedDurationOfADissolve() throws {
        let doc = try document(.init(padding: 0, clips: [
            .init(sourceStart: 0, sourceEnd: 1),
            .init(sourceStart: 1, sourceEnd: 2, transitionIn: .crossfade)
        ]), duration: 2)
        defer { finish(doc) }
        #expect(doc.timelineDuration == 1.6 && doc.estimatedMovieByteCount == 8_000)
        let second = try #require(doc.project.clips.last)
        doc.updateClip(second.id) { $0.transitionIn = .none }
        #expect(doc.timelineDuration == 2 && doc.estimatedMovieByteCount == 10_000)
    }

    @Test func cancelledOrIncompatibleImportsRemoveOnlyTheirOwnCopy() async throws {
        for cancel in [true, false] {
            let doc = try document()
            defer { finish(doc) }
            let copied = AsyncStream.makeStream(of: URL.self)
            let release = AsyncStream.makeStream(of: Void.self)
            doc.videoClipImporter = { _, destination in
                try Data("clip".utf8).write(to: destination)
                copied.continuation.yield(destination)
                for await _ in release.stream { break }
                return 3
            }
            let importing = Task {
                defer { copied.continuation.finish() }
                return try await doc.appendVideoClip(from: doc.source)
            }
            var iterator = copied.stream.makeAsyncIterator()
            let destination = try #require(await iterator.next())
            if cancel { importing.cancel() }
            else { _ = doc.addFreezeFrame(at: 3) }
            let expected = doc.project
            release.continuation.finish()
            await #expect(throws: (any Error).self) { try await importing.value }
            #expect(doc.project == expected)
            #expect(!FileManager.default.fileExists(atPath: destination.path))
            #expect(FileManager.default.fileExists(atPath: doc.source.path))
        }
    }

    @Test func deletingObjectsClearsOnlyTheirOwnSelection() throws {
        let doc = try document()
        defer { finish(doc) }
        let title = try #require(doc.addTextOverlay(at: 0))
        let mask = try #require(doc.addRedaction(at: 1))
        let freeze = try #require(doc.addFreezeFrame(at: 2))
        doc.removeTextOverlay(title)
        doc.deleteRedaction(mask)
        #expect(doc.selection == .freezeFrame(freeze))
        doc.removeFreezeFrame(freeze)
        #expect(doc.selection == .none)
        let anotherTitle = try #require(doc.addTextOverlay(at: 1))
        doc.removeTextOverlay(anotherTitle)
        #expect(doc.selection == .none)
        let anotherMask = try #require(doc.addRedaction(at: 1))
        doc.deleteRedaction(anotherMask)
        #expect(doc.selection == .none)
        let tail = try #require(doc.splitAt(5))
        let copy = try #require(doc.duplicateClip(tail))
        doc.deleteClip(tail)
        #expect(doc.selection == .clip(copy))
        doc.deleteClip(copy)
        #expect(doc.selection == .none)
    }

    @Test func splitAndDuplicatePreserveClipPropertiesWithoutCopyingItsTransition() throws {
        let original = StudioProject.TimelineClip(
            mediaAsset: "import.mov", sourceStart: 1, sourceEnd: 9, speed: 2, isMuted: true, volume: 0.6,
            transitionIn: .fadeBlack, transitionDuration: 0.3
        )
        let doc = try document(.init(clips: [.init(sourceStart: 0, sourceEnd: 2), original]))
        defer { finish(doc) }
        let right = try #require(doc.splitAt(4))
        let copy = try #require(doc.duplicateClip(original.id))
        let clips = doc.project.clips
        #expect(clips[1].id == original.id && clips[1].transitionIn == .fadeBlack && clips[1].sourceEnd == 5)
        #expect(clips[2].id == copy && clips[2].sourceStart == 1 && clips[2].sourceEnd == 5)
        #expect(clips[3].id == right && clips[3].sourceStart == 5 && clips[3].sourceEnd == 9)
        for clip in clips.suffix(2) {
            #expect(clip.transitionIn == .none && clip.transitionDuration == 0.3)
            #expect(clip.speed == 2 && clip.volume == 0.6 && clip.isMuted && clip.mediaAsset == original.mediaAsset)
        }
    }

    @Test func nonOwningReadersLeaveUnreferencedPicturesAlone() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "OMSStudioReader-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let extra = folder.appending(path: "background-alternate.png")
        try Data("keep".utf8).write(to: extra)
        let project = StudioProject()
        try JSONEncoder().encode(project).write(to: folder.appending(path: StudioFiles.project))
        let doc = StudioDocument(
            source: folder.appending(path: "source.mp4"), telemetry: .init(width: 160, height: 100, pixelsPerPoint: 1),
            project: project, duration: 4, recordingSize: CGSize(width: 160, height: 100), folder: folder,
            hasBeenExported: true, managesProjectFiles: false, background: { _, _ in nil }
        )
        #expect(doc.project == project)
        #expect(try Data(contentsOf: extra) == Data("keep".utf8))
    }
}
