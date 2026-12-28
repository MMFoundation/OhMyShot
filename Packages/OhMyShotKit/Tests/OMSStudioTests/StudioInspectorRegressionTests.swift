import AVFoundation
import CoreGraphics
import Foundation
import SwiftUI
import Testing
@_spi(StudioUI) @testable import OMSStudio
@testable import OMSStudioUI

@MainActor
struct StudioInspectorRegressionTests {
    private func inspector(
        _ project: StudioProject = StudioProject(), duration: Double = 10, folder: URL? = nil
    ) -> StudioInspector {
        let folder = folder ?? FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let document = StudioDocument(
            source: folder.appending(path: "source.mp4"), telemetry: .init(width: 320, height: 180, pixelsPerPoint: 1),
            project: project, duration: duration, recordingSize: CGSize(width: 320, height: 180),
            folder: folder, hasBeenExported: true, managesProjectFiles: false, background: { _, _ in nil }
        )
        document.compositionLoader = { _, _ in throw StudioError.noVideo }
        return StudioInspector(document: document, model: StudioWindowModel(), swatches: [], seekToMask: { _ in })
    }

    @Test func endFieldCanUntrimTheImportedSourceAfterSplitAndReopen() async throws {
        let folder = try StudioSoundTests.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let name = "long.mp4"
        try await StudioMCPTests().writeSyntheticMovie(to: folder.appending(path: name), duration: 10, width: 64, height: 64)
        let view = inspector(.init(clips: [
            .init(sourceStart: 0, sourceEnd: 2),
            .init(mediaAsset: name, sourceStart: 0, sourceEnd: 10)
        ]), duration: 2, folder: folder)
        let document = view.document
        defer { document.releasePreview() }
        let limit = try #require(await view.importedDuration(of: name))
        #expect(abs(limit - 10) < 0.04)
        #expect(await view.importedDuration(of: "../long.mp4") == nil)
        #expect(await view.importedDuration(of: "missing.mp4") == nil)
        for end in [6.0, 8.0] {
            let clip = try #require(document.project.clips.last)
            var draft = StudioTimeRangeDraft(endText: String(end))
            draft.commit(.end, start: clip.sourceStart, end: clip.sourceEnd) { value, start in
                view.trim(clip, start: start, to: value, sourceLimit: limit)
            }
            #expect(document.project.clips.last?.sourceEnd == end)
            #expect(draft.endText == StudioTimeInput.format(end))
        }

        let tail = try #require(document.splitAt(5))
        let saved = try JSONDecoder().decode(StudioProject.self, from: JSONEncoder().encode(document.project))
        let reopened = inspector(saved, duration: 2, folder: folder)
        defer { reopened.document.releasePreview() }
        let clip = try #require(reopened.document.project.clips.last)
        #expect(clip.id == tail && clip.sourceStart == 3)
        let reloaded = try #require(await reopened.importedDuration(of: name))
        #expect(reopened.trim(clip, start: false, to: 9, sourceLimit: reloaded) == 3...9)
        #expect(reopened.trim(clip, start: false, to: 12, sourceLimit: reloaded) == 3...limit)
        #expect(reopened.trim(clip, start: false, to: 4, sourceLimit: nil) == 3...limit)
        #expect(reopened.document.project.clips[1].sourceEnd == 3)
    }

    @Test func durationSurvivesAnUnavailablePreviewAndIncludesSourceEdits() async {
        let multi = inspector(.init(clips: [
            .init(sourceStart: 0, sourceEnd: 2),
            .init(mediaAsset: "long.mov", sourceStart: 0, sourceEnd: 10, transitionIn: .crossfade, transitionDuration: 0.5)
        ]), duration: 2).document
        defer { multi.releasePreview() }
        multi.time = 6
        #expect(multi.composition == nil && TransportBar.movieDuration(of: multi) == 11.5)
        await multi.makeComposition()
        #expect(multi.compositionFailed && TransportBar.movieDuration(of: multi) == 11.5)
        let single = inspector(.init(
            cuts: [0...2], speeds: [.init(start: 2, end: 4, rate: 2)], freezeFrames: [.init(at: 6, duration: 2)]
        )).document
        #expect(TransportBar.movieDuration(of: single) == 9)
    }

    @Test func transitionReadingFollowsTheExportClockThroughTrimmingRetimingAndUndo() async throws {
        let folder = try StudioSoundTests.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try await StudioMCPTests().writeSyntheticMovie(to: folder.appending(path: "source.mp4"), duration: 4)
        for style in [StudioProject.TransitionStyle.crossfade, .fadeBlack] {
            let doc = inspector(.init(clips: [
                .init(sourceStart: 0, sourceEnd: 1),
                .init(sourceStart: 1, sourceEnd: 4, transitionIn: style, transitionDuration: 1)
            ]), duration: 4, folder: folder).document
            doc.compositionLoader = nil // Exercise the real export path with the synthetic source.
            defer { doc.releasePreview() }
            let undo = UndoManager()
            undo.groupsByEvent = false
            doc.undoManagerProvider = { undo }
            let id = doc.project.clips[0].id
            func verify(_ expected: Double) async throws {
                let clips = doc.project.clips
                let used = clips[1].effectiveTransitionDuration(after: clips[0])
                #expect(abs(used - expected) < 1e-8 && clips[1].transitionDuration == 1)
                let composition = try await doc.makeExportComposition()
                let instruction = try #require(composition.videoComposition.instructions.first as? StudioInstruction)
                let actual = instruction.transitions.first.map { $0.end - $0.start } ?? 0
                #expect(abs(actual - used) < 1e-5)
            }
            try await verify(0.45)
            undo.beginUndoGrouping()
            doc.updateClip(id) { $0.speed = 2 }
            undo.endUndoGrouping()
            try await verify(0.225)
            undo.beginUndoGrouping()
            doc.updateClip(id, named: "Trim") { $0.sourceEnd = 0.1 }
            undo.endUndoGrouping()
            try await verify(0)
            undo.undo()
            try await verify(0.225)
            undo.undo()
            try await verify(0.45)
            undo.beginUndoGrouping()
            doc.updateClip(id) { $0.sourceEnd = 3 }
            undo.endUndoGrouping()
            try await verify(1)
        }
    }

    @Test func customRatesStayDistinctAndTransitionsUseTheDocumentLimits() {
        let view = inspector(.init(framesPerSecond: 24))
        defer { view.document.releasePreview() }
        let fps = view.frameRateChoice
        #expect(fps.wrappedValue == 24)
        for rate in [30, 120, 60, 24] {
            fps.wrappedValue = rate
            #expect(fps.wrappedValue == rate)
            #expect(view.document.project.framesPerSecond == (rate == 60 ? nil : rate))
        }
        for rate in [0.25, 1.25, 2.0.nextUp, 2, 4] {
            let tags = TransportBar.speedRates(including: rate)
            #expect(tags.filter { $0 == rate }.count == 1)
            #expect(Set(tags.map(TransportBar.speed)).count == tags.count)
        }
        #expect(TransportBar.speedRates(including: 1) == StudioProject.speedRates)
        #expect(TransportBar.speed(1.25) == 1.25.formatted() + "×")
        #expect(TransportBar.speed(0.25) == 0.25.formatted() + "×")
        typealias Clip = StudioProject.TimelineClip
        #expect(Clip.transitionDurationRange == 0.15...1.5)
        #expect(Clip.clampedTransitionDuration(0.1) == Clip.transitionDurationRange.lowerBound)
        #expect(Clip.clampedTransitionDuration(2) == Clip.transitionDurationRange.upperBound)
        #expect(Clip.clampedTransitionDuration(0.4) == 0.4)
    }

    @Test func titleBindingsReadTheLatestOverlayAndIgnoreLateWritesAfterRemoval() throws {
        let title = StudioProject.TextOverlay(start: 1, end: 4, text: "Before")
        let view = inspector(.init(textOverlays: [title]))
        let doc = view.document
        defer { doc.releasePreview() }
        let undo = UndoManager()
        undo.groupsByEvent = false
        doc.undoManagerProvider = { undo }
        let text = view.titleBinding(title, \.text)
        let size = view.titleBinding(title, \.fontSize)
        undo.beginUndoGrouping()
        doc.beginContinuousChange()
        text.wrappedValue = "After"
        view.titleBinding(title, \.style).wrappedValue = .banner
        view.titleBinding(title, \.x).wrappedValue = 0.6
        view.titleBinding(title, \.y).wrappedValue = 0.4
        view.titleBinding(title, \.fadeDuration).wrappedValue = 0.7
        size.wrappedValue = 36
        size.wrappedValue = 42
        doc.endContinuousChange()
        undo.endUndoGrouping()
        let edited = try #require(doc.project.textOverlays.first)
        #expect(text.wrappedValue == "After" && size.wrappedValue == 42)
        #expect(edited.style == .banner && edited.x == 0.6 && edited.y == 0.4 && edited.fadeDuration == 0.7)
        undo.undo()
        #expect(doc.project.textOverlays == [title] && text.wrappedValue == title.text)
        undo.redo()
        undo.beginUndoGrouping()
        doc.removeTextOverlay(title.id)
        undo.endUndoGrouping()
        text.wrappedValue = "Late"
        #expect(doc.project.textOverlays.isEmpty && text.wrappedValue == title.text)
        undo.undo()
        #expect(doc.project.textOverlays == [edited])
    }

    @Test func cropEdgesPreserveOppositeInsetsAndUndo() {
        let initial = CGRect(x: 0.2, y: 0.1, width: 0.55, height: 0.65)
        let view = inspector(.init(crop: initial))
        let doc = view.document
        defer { doc.releasePreview() }
        let undo = UndoManager()
        undo.groupsByEvent = false
        doc.undoManagerProvider = { undo }
        let edges: [(CGRectEdge, CGRectEdge)] = [
            (.minXEdge, .maxXEdge), (.maxXEdge, .minXEdge), (.minYEdge, .maxYEdge), (.maxYEdge, .minYEdge)
        ]
        for (edge, opposite) in edges {
            let binding = view.cropBinding(edge)
            let stationary = view.cropBinding(opposite)
            let inset = stationary.wrappedValue
            undo.beginUndoGrouping()
            binding.wrappedValue = 0.9
            undo.endUndoGrouping()
            #expect(abs(stationary.wrappedValue - inset) < 1e-9)
            #expect(abs(binding.wrappedValue - (0.9 - inset)) < 1e-9)
            let crop = doc.project.effectiveCrop
            if edge == .minXEdge || edge == .maxXEdge {
                #expect(crop.minY == initial.minY && crop.height == initial.height)
            } else {
                #expect(crop.minX == initial.minX && crop.width == initial.width)
            }
            undo.undo()
            #expect(doc.project.crop == initial)
        }
        undo.beginUndoGrouping()
        for (edge, _) in edges { view.cropBinding(edge).wrappedValue = 0 }
        undo.endUndoGrouping()
        #expect(doc.project.crop == nil)
        undo.undo()
        #expect(doc.project.crop == initial)
    }

    @Test func sectionsFollowSelectionWhileRangesAndDeselectingKeepTheScrollPosition() {
        let id = UUID()
        let cases: [StudioSelection] = [.zoom(id), .clip(id), .textOverlay(id), .freezeFrame(id), .redaction(id), .cut(2), .speed(3), .cameraSegment(id)]
        #expect(Set(cases.compactMap(StudioInspector.sectionID)).count == cases.count)
        #expect(StudioInspector.sectionID(for: .zoom(UUID())) == StudioInspector.sectionID(for: .zoom(id)))
        #expect(StudioInspector.sectionID(for: .range(1...2)) == nil)
        #expect(StudioInspector.sectionID(for: .none) == nil)
    }
}
