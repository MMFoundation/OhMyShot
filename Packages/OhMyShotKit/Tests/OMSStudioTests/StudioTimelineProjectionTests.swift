import CoreGraphics
import Foundation
import Testing
@_spi(StudioUI) @testable import OMSStudio
@testable import OMSStudioUI

@MainActor
struct StudioTimelineProjectionTests {
    private typealias Clip = StudioProject.TimelineClip
    private typealias Layout = StudioProject.CameraSegment
    private typealias Zoom = StudioProject.Zoom

    private func withDocument(_ project: StudioProject, _ check: (StudioDocument) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "StudioProjection-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data().write(to: folder.appending(path: StudioFiles.camera))
        let document = StudioDocument(
            source: folder.appending(path: "source.mp4"),
            telemetry: StudioTelemetry(
                width: 320, height: 200, pixelsPerPoint: 1,
                samples: [.init(time: 0, x: 160, y: 100, cursor: 0)],
                camera: .init(start: 0, bubble: .init())
            ),
            project: project, duration: 10, recordingSize: CGSize(width: 320, height: 200), folder: folder,
            hasBeenExported: false, managesProjectFiles: false, background: { _, _ in nil }
        )
        document.compositionLoader = { _, _ in throw CancellationError() }
        defer { document.releasePreview() }
        try check(document)
    }

    @Test func reversedSavedIntervalsCannotBeChosenOrFitted() throws {
        let badZoom = Zoom(start: 5, end: 3, scale: 2, isAutomatic: false)
        let badLayout = Layout(start: 8, end: 2, layout: .cameraOnly)
        let goodZoom = Zoom(start: 1, end: 2, scale: 2, isAutomatic: true)
        let project = StudioProject(zooms: [badZoom, goodZoom], cameraSegments: [badLayout])
        let saved = try JSONDecoder().decode(StudioProject.self, from: JSONEncoder().encode(project))
        try withDocument(saved) { doc in
            #expect(doc.canChangeLayoutAlongTheTimeline)
            #expect(doc.project.zooms == [goodZoom])
            #expect(doc.project.cameraSegments.isEmpty)
            // Even with unnormalized data supplied directly, no invalid ClosedRange is constructed.
            doc.project = saved
            #expect(StudioTimelineNavigation.items(for: doc).map(\.selection) == [.zoom(goodZoom.id)])
            for choice in [StudioSelection.zoom(badZoom.id), .cameraSegment(badLayout.id)] {
                doc.selection = choice
                #expect(StudioTimeline.selectionRange(for: doc) == nil)
            }
            doc.selection = .zoom(goodZoom.id)
            #expect(StudioTimeline.selectionRange(for: doc) == 1...2)
        }
    }

    @Test func projectedEditsAndEventsFollowOnlyPrimaryOccurrences() throws {
        let zoom = Zoom(start: 6, end: 8, scale: 2, isAutomatic: false)
        let layout = Layout(start: 4, end: 6, layout: .cameraOnly)
        let clips = [
            Clip(sourceStart: 5, sourceEnd: 10, speed: 2),
            Clip(mediaAsset: "external.mov", sourceStart: 0, sourceEnd: 2),
            Clip(sourceStart: 0, sourceEnd: 5),
            Clip(sourceStart: 5, sourceEnd: 10, speed: 0.5),
        ]
        let project = StudioProject(
            zooms: [zoom], cuts: [2.75...3], cameraSegments: [layout], speeds: [.init(start: 3.25, end: 4.25, rate: 2)],
            clips: clips, textOverlays: [.init(start: 3, end: 3.25, text: "External title")], freezeFrames: [.init(at: 3.625)]
        )
        try withDocument(project) { doc in
            let projection = StudioTimelineProjection(doc)
            let zooms = projection.spans([zoom])
            let layouts = projection.spans([layout])
            #expect(zooms.map(\.range) == [0.5...1.5, 11.5...15.5])
            #expect(zooms.map(\.id.clip) == [clips[0].id, clips[3].id])
            #expect(layouts.map(\.range) == [0...0.5, 8.5...9.5, 9.5...11.5])
            #expect(projection.events([0, 5, 6, 8, 10]) == [0, 0.5, 1.5, 4.5, 9.5, 11.5, 15.5])
            let snap = StudioTimeline.snapCandidates(for: doc)
            #expect(snap.contains(0.5) && snap.contains(8.5) && snap.contains(15.5))
            #expect(!snap.contains { $0 > 2.5 && $0 < 4.5 })
            #expect(!StudioTimeline.snapCandidates(for: doc, excludingZoom: zoom.id).contains(15.5))
            let items = StudioTimelineNavigation.items(for: doc)
            #expect(items.filter { $0.selection == .zoom(zoom.id) }.map(\.start) == [0.5, 11.5])
            #expect(items.filter { $0.selection == .cameraSegment(layout.id) }.map(\.start) == [0, 8.5, 9.5])
            #expect(items.filter { $0.start > 2.5 && $0.start < 4.5 }.map(\.start) == [3])
            doc.selection = .zoom(zoom.id)
            doc.time = 12
            #expect(StudioTimeline.selectionRange(for: doc) == 11.5...15.5)
            doc.time = 1
            #expect(StudioTimeline.selectionRange(for: doc) == 0.5...1.5)
            let viewport = StudioTimelineViewport(duration: doc.timelineDuration)
            @MainActor func hit(_ time: Double, _ y: Double) -> StudioTimeline.LaneHit {
                StudioTimeline.laneHit(
                    at: CGPoint(x: 16 + 100 * time, y: y), width: 1_982, viewport: viewport,
                    zooms: [zoom], cuts: [], cameraSegments: [layout], projection: projection
                )
            }
            let first = try #require(zooms.first), last = try #require(zooms.last)
            let left = try #require(layouts.first)
            #expect(hit(1, 40) == .zoomMove(first))
            #expect(hit(11.5, 40) == .zoomResize(last, start: true))
            #expect(hit(0.25, 120) == .layoutMove(left))
            #expect(hit(3, 40) == .ruler && hit(3, 120) == .ruler)
            first.move(in: doc, by: 0.25)
            #expect(doc.project.zooms.first?.start == 6.5 && doc.project.zooms.first?.end == 8.5)
            #expect(first.setEdge(in: doc, start: true, to: 1) == 1...1.75)
            #expect(doc.project.zooms.first?.start == 7)
            // A resize through a split updates the visible edge. Returning restores the original hidden part.
            left.setEdge(in: doc, start: true, to: 0.125)
            #expect(doc.project.cameraSegments.first?.start == 5.25)
            left.setEdge(in: doc, start: true, to: 0)
            #expect(doc.project.cameraSegments.first == layout)
        }
    }

    @Test func keyboardTraversalUsesOverlappingClipStartsAndIgnoresInvisibleSourceEdits() throws {
        let a = Clip(sourceStart: 5, sourceEnd: 10)
        let b = Clip(mediaAsset: "import.mov", sourceStart: 0, sourceEnd: 3, transitionIn: .crossfade, transitionDuration: 0.5)
        let zoom = Zoom(start: 1, end: 2, scale: 2, isAutomatic: false)
        try withDocument(StudioProject(zooms: [zoom], clips: [a, b])) { doc in
            let items = StudioTimelineNavigation.items(for: doc)
            #expect(items.map(\.selection) == [.clip(a.id), .clip(b.id)])
            #expect(items.map(\.start) == [0, 4.5])
            let next = try #require(StudioTimelineNavigation.adjacent(in: items, selection: .clip(a.id), time: 0, forward: true))
            #expect(next.selection == .clip(b.id))
            let previous = StudioTimelineNavigation.adjacent(in: items, selection: next.selection, time: next.start, forward: false)
            #expect(previous?.selection == .clip(a.id))
            var viewport = StudioTimelineViewport(duration: doc.timelineDuration)
            viewport.setSpan(1, around: 0)
            #expect(!viewport.contains(next.start, next.start))
            viewport.reveal(next.start)
            #expect(viewport.contains(next.start, next.start))
            doc.selection = next.selection
            #expect(StudioTimeline.selectionRange(for: doc) == 4.5...7.5)
            doc.selection = .zoom(zoom.id)
            #expect(StudioTimeline.selectionRange(for: doc) == nil)
            doc.project.clips = [a, a]
            #expect(StudioTimelineNavigation.items(for: doc).isEmpty)
            #expect(StudioTimelineProjection(doc).events([1, 6]).isEmpty)
        }
    }

    @Test func cameraEdgeActionsRespectMinimumAndNeighborsAndSkipHiddenLayoutSnaps() throws {
        let segment = Layout(start: 2, end: 2.5, layout: .cameraOnly)
        let layouts = [Layout(start: 1, end: 1.875, layout: .screenOnly), segment,
                       Layout(start: 2.625, end: 4, layout: .screenOnly)]
        try withDocument(StudioProject(cameraSegments: layouts)) { doc in
            let span = try #require(StudioTimelineProjection(doc).span(for: segment, at: 2))
            #expect(span.setEdge(in: doc, start: true, to: 2.25) == 2...2.5)
            #expect(span.setEdge(in: doc, start: false, to: 2.25) == 2...2.5)
            #expect(span.setEdge(in: doc, start: true, to: 1.75) == 1.875...2.5)
            #expect(span.setEdge(in: doc, start: false, to: 2.75) == 1.875...2.625)
            let before = StudioTimeline.snapCandidates(for: doc)
            #expect(before.contains(1.875) && before.contains(2.625))
            doc.project.camera.layout = .sideBySide
            #expect(StudioTimeline.snapCandidates(for: doc).isEmpty)
            #expect(StudioTimelineNavigation.items(for: doc).isEmpty)
            doc.project.camera.layout = .pictureInPicture
            #expect(StudioTimeline.snapCandidates(for: doc) == before)
        }
    }

    @Test func aimUsesTheDisplayedPrimaryFrameAndIncomingClipAtADissolve() throws {
        let zoom = Zoom(start: 5, end: 8, scale: 2, isAutomatic: false, target: .init(x: 0.3, y: 0.6))
        let project = StudioProject(
            zooms: [zoom], cameraSegments: [.init(start: 5.5, end: 7.5, layout: .cameraOnly)],
            clips: [
                Clip(sourceStart: 5, sourceEnd: 10),
                Clip(sourceStart: 0, sourceEnd: 5),
                Clip(mediaAsset: "other.mov", sourceStart: 0, sourceEnd: 2, transitionIn: .crossfade, transitionDuration: 0.5),
                Clip(sourceStart: 8, sourceEnd: 10, transitionIn: .crossfade, transitionDuration: 0.5),
            ])
        try withDocument(project) { doc in
            let renderer = StudioRenderer(telemetry: doc.telemetry, project: doc.project, duration: doc.duration,
                                          recordingSize: doc.recordingSize, background: nil)
            doc.selection = .zoom(zoom.id)
            doc.time = 1
            let time = try #require(StudioZoomAim.sourceTime(in: doc, rendering: renderer.project))
            #expect(time == 6)
            #expect(renderer.view(at: time) != renderer.view(at: doc.time))
            let point = CGPoint(x: renderer.layout.frame.midX, y: renderer.layout.frame.midY)
            #expect(!renderer.showsRecording(atMovie: point, at: time))
            #expect(renderer.showsRecording(atMovie: point, at: doc.time))
            for imported in [9.75, 10.5] {
                doc.time = imported
                #expect(StudioZoomAim.sourceTime(in: doc, rendering: renderer.project) == nil)
            }
            doc.time = 11.25
            #expect(StudioZoomAim.sourceTime(in: doc, rendering: renderer.project) == 8.25)
            doc.project.clips.swapAt(0, 1)
            #expect(StudioZoomAim.sourceTime(in: doc, rendering: renderer.project) == nil)
        }
    }

    @Test func cropAffectsTheSpokenSpotAndTheFirstNudgeWithoutChangingTheStoredTarget() {
        let target = Zoom.Spot(x: 0.1, y: 0.9)
        let crop = CGRect(x: 0.3, y: 0.2, width: 0.6, height: 0.6)
        let shown = StudioZoomAim.effectiveSpot(target, crop: crop)
        #expect(shown.x == crop.minX && shown.y == crop.maxY)
        let moved = StudioZoomAim.effectiveSpot(target, crop: crop, x: StudioZoomAim.step, y: -StudioZoomAim.spokenStep)
        #expect(abs(moved.x - 0.306) < 1e-9 && abs(moved.y - 0.77) < 1e-9)
        #expect(StudioZoomAim.effectiveSpot(target, crop: CGRect(x: 0, y: 0, width: 1, height: 1)) == target)
    }

    @Test func splitMaskDragCanRestoreItsExactSourceEvenWhenTheGrabbedEdgeWasClipped() throws {
        let mask = StudioProject.RedactionMask(start: 4, end: 6, rect: CGRect(x: 0.1, y: 0.2, width: 0.3, height: 0.4))
        let project = StudioProject(redactions: [mask], clips: [
            Clip(sourceStart: 0, sourceEnd: 5), Clip(sourceStart: 5, sourceEnd: 10, speed: 2),
        ])
        try withDocument(project) { doc in
            let original = doc.redactionSpans
            #expect(original.count == 2)
            for (item, press, translation) in [(try #require(original.first), 100.0, -15.0), (try #require(original.last), 0, 15)] {
                var drag = StudioLaneDrag(item, from: press, left: 0, right: 100, secondsPerPoint: 0.01)
                #expect(drag.shift(for: 0) == nil)
                let motion = drag.shift(for: translation)
                let shift = try #require(motion)
                _ = StudioRedactionLane.apply(drag, shift: shift, in: doc)
                #expect(doc.project.redactions != [mask])
                let atOrigin = drag.shift(for: 0)
                let release = try #require(atOrigin)
                _ = StudioRedactionLane.apply(drag, shift: release, in: doc)
                #expect(doc.project.redactions == [mask])
            }
        }
    }
}

extension StudioTimelineProjectionTests {
    @Test func aRetimedSplitDoesNotInventAnExtraEventOrChipAtTheSeam() throws {
        // (3.6 / 1.75) * 1.75 rounds above 3.6. The event belongs only to the next piece.
        let clips = [Clip(sourceStart: 3.6, sourceEnd: 8), Clip(sourceStart: 0, sourceEnd: 3.6, speed: 1.75)]
        let zoom = Zoom(start: 3.6, end: 5, scale: 2, isAutomatic: false)
        try withDocument(StudioProject(zooms: [zoom], clips: clips)) { doc in
            let projection = StudioTimelineProjection(doc)
            #expect(projection.events([3.6]) == [0])
            #expect(projection.spans([zoom]).map(\.id.clip) == [clips[0].id])
        }
    }

    @Test func keyboardTraversalDoesNotGetStuckAtCoincidentEditsInADissolve() throws {
        let a = Clip(sourceStart: 0, sourceEnd: 5)
        let b = Clip(sourceStart: 4.5, sourceEnd: 9, transitionIn: .crossfade, transitionDuration: 0.5)
        let zoom = Zoom(start: 4.5, end: 6, scale: 2, isAutomatic: false)
        try withDocument(StudioProject(zooms: [zoom], clips: [a, b])) { doc in
            let items = StudioTimelineNavigation.items(for: doc)
            #expect(items.filter { $0.selection == .zoom(zoom.id) }.map(\.start) == [4.5, 4.5])
            #expect(StudioTimelineNavigation.adjacent(in: items, selection: .zoom(zoom.id), time: 4.5, forward: false)?.selection == .clip(a.id))
            #expect(StudioTimelineNavigation.adjacent(in: items, selection: .zoom(zoom.id), time: 4.5, forward: true)?.selection == .clip(b.id))
        }
    }
}
