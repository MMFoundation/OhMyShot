import CoreGraphics
import Foundation
import Synchronization
import Testing
@_spi(StudioUI) @testable import OMSStudio
@testable import OMSStudioUI

struct StudioTimelineInteractionTests {
    @Test func editsPreserveDetailAndFitKeepsFollowingTheWholeMovie() {
        var viewport = StudioTimelineViewport(duration: 600)
        viewport.fit(198...202)
        let initial = viewport
        let x = viewport.position(of: 201, width: 640)
        for duration in [599.0, 475, 474.6, 475, 599, 600] {
            viewport.updateDuration(duration, playhead: 201)
            #expect(abs(viewport.span - initial.span) < 1e-8)
            #expect(abs(viewport.position(of: 201, width: 640) - x) < 1e-6)
        }
        viewport.fit(595...600)
        viewport.updateDuration(585, playhead: 585)
        #expect(viewport.end == 585 && !viewport.isFit)
        viewport.updateDuration(0.7, playhead: 0.7)
        #expect(viewport.isFit && viewport.start == 0 && viewport.end == 0.7)
        viewport.fit()
        viewport.updateDuration(601, playhead: 1)
        #expect(viewport.isFit && viewport.end == 601)
    }

    @Test func conversionToMovieTimeAndUndoKeepTheRulerPosition() {
        var viewport = StudioTimelineViewport(duration: 600)
        viewport.fit(198...202)
        let x = viewport.position(of: 201, width: 640)
        viewport.updateDuration(498, playhead: 99, previousPlayhead: 201)
        #expect(abs(viewport.position(of: 99, width: 640) - x) < 0.000_001)
        viewport.updateDuration(600, playhead: 201, previousPlayhead: 99)
        #expect(abs(viewport.position(of: 201, width: 640) - x) < 0.000_001)
    }

    @Test func zoomKeepsThePlayheadAnchoredAndDoesNotChangeRecordingTime() {
        var viewport = StudioTimelineViewport(duration: 3_600)
        let before = viewport.position(of: 1_200, width: 800)
        viewport.zoom(by: 8, around: 1_200)
        #expect(abs(viewport.position(of: 1_200, width: 800) - before) < 0.000_001)
        #expect(abs(viewport.time(at: before, width: 800) - 1_200) < 0.000_001)
        #expect(viewport.span == 450)
        viewport.fit(1_200...1_202)
        #expect(viewport.position(of: 1_202, width: 800) - viewport.position(of: 1_200, width: 800) > 500)
        #expect(viewport.contains(1_200, 1_202))
        viewport.fit()
        #expect(viewport.start == 0 && viewport.end == 3_600 && viewport.isFit)
    }

    @Test func scrollingAndZoomingStayInsideTheRecording() {
        var viewport = StudioTimelineViewport(duration: 600)
        viewport.zoom(by: 8, around: 0)
        #expect(viewport.start == 0 && viewport.span == 75)
        viewport.scroll(to: 1_000)
        #expect(viewport.end == 600)
        viewport.scroll(to: -100)
        #expect(viewport.start == 0)
        viewport.reveal(590)
        #expect(viewport.contains(590, 590))
        viewport.fit(598...600)
        #expect(viewport.end == 600 && viewport.start >= 0)
        viewport.zoom(by: 1_000, around: 600)
        #expect(viewport.span == 1 && !viewport.canZoomIn)
        #expect(viewport.end == 600)
    }

    @Test func emptyAndSubsecondRecordingsHaveValidViewports() {
        var empty = StudioTimelineViewport(duration: .nan)
        empty.zoom(by: 2, around: 5)
        empty.fit(0...1)
        #expect(empty.start == 0 && empty.end == 0 && empty.time(at: 200, width: 0) == 0)
        var short = StudioTimelineViewport(duration: 0.2)
        short.zoom(by: 2, around: 0.1)
        #expect(short.span == 0.2 && short.isFit && !short.canZoomIn)
    }

    @Test func thumbnailRequestsStayBoundedAndReuseFramesWhilePanning() {
        var viewport = StudioTimelineViewport(duration: 3_600)
        viewport.fit(1_200...1_220)
        let first = StudioFilmstripRequest(viewport: viewport, width: 900, aspect: 1.6)
        viewport.scroll(to: viewport.start + 1)
        let next = StudioFilmstripRequest(viewport: viewport, width: 900, aspect: 1.6)
        let firstKeys = Set(first.samples.map(\.tick)), nextKeys = Set(next.samples.map(\.tick))
        #expect(first.samples.count <= 65 && next.samples.count <= 65)
        #expect(!firstKeys.intersection(nextKeys).isEmpty)
        #expect(next.samples.allSatisfy { viewport.contains($0.start, $0.end) })
        #expect(next.samples.allSatisfy { ($0.start...$0.end).contains(Double($0.tick) / 600) })
        #expect(nextKeys.count == next.samples.count)
        let large = StudioFilmstripRequest(viewport: StudioTimelineViewport(duration: 3_600), width: 40_000, aspect: 0.25)
        #expect(large.samples.count <= 65)
    }

    @Test func thumbnailCacheEvictsLeastRecentlyUsedAndRespectsBytes() {
        var cache = StudioFrameCache<String>(limit: 2, byteLimit: 10)
        cache.insert("a", for: 1, cost: 4)
        cache.insert("b", for: 2, cost: 4)
        #expect(cache.value(for: 1) == "a")
        cache.insert("c", for: 3, cost: 4)
        #expect(cache.value(for: 2) == nil && cache.value(for: 1) == "a")
        cache.insert("large", for: 4, cost: 8)
        #expect(cache.count == 1 && cache.byteCount == 8)
        cache.insert("too large", for: 5, cost: 11)
        #expect(cache.value(for: 5) == nil && cache.count == 1)
        cache.insert("replaced", for: 4, cost: 3)
        #expect(cache.byteCount == 3)
    }

    @Test func keyboardNavigationReachesEveryEditInTimeOrder() throws {
        let zoom = StudioProject.Zoom(start: 2, end: 3, scale: 2, isAutomatic: true)
        let layout = StudioProject.CameraSegment(start: 2, end: 4, layout: .cameraOnly)
        let items = StudioTimelineNavigation.items(zooms: [zoom], cuts: [2...2.5, 10...12], layouts: [layout])
        #expect(items.map(\.selection) == [.zoom(zoom.id), .cut(2), .cameraSegment(layout.id), .cut(10)])
        let first = try #require(StudioTimelineNavigation.adjacent(in: items, selection: .none, time: 0, forward: true))
        #expect(first.selection == .zoom(zoom.id))
        #expect(StudioTimelineNavigation.adjacent(in: items, selection: first.selection, time: 2, forward: true)?.selection == .cut(2))
        #expect(StudioTimelineNavigation.adjacent(in: items, selection: .cameraSegment(layout.id), time: 2, forward: false)?.selection == .cut(2))
        #expect(StudioTimelineNavigation.adjacent(in: items, selection: .none, time: 11, forward: false)?.selection == .cut(10))
        #expect(StudioTimelineNavigation.adjacent(in: [], selection: .none, time: 0, forward: true) == nil)
    }

    @Test func preciseTimeInputAcceptsTimecodesAndRejectsInvalidParts() {
        #expect(StudioTimeInput.parse("12.125") == 12.125)
        #expect(StudioTimeInput.parse("1:02.500") == 62.5)
        #expect(StudioTimeInput.parse("1:02:03.125") == 3_723.125)
        #expect(StudioTimeInput.parse(StudioTimeInput.format(3_723.25)) == 3_723.25)
        for invalid in ["", "NaN", "inf", "-2", "1:60", "1::2", "0.5:12", "1:02:03:04"] {
            #expect(StudioTimeInput.parse(invalid) == nil)
        }
    }

    @Test func studioShowsEveryTimeInOneClockToTheHundredth() {
        // The inspector rounds to the nearest hundredth, the transport down (never a time not yet reached).
        #expect(StudioTimeInput.format(0.2) == "0:00.20")
        #expect(StudioTimeInput.format(3.829) == "0:03.83")
        #expect(StudioTimeInput.format(3_723.125) == "1:02:03.13")
        #expect(StudioTimeInput.clock(4.039, rounding: .down) == "0:04.03")
        #expect(StudioTimeInput.clock(-1, rounding: .down) == "0:00.00")
        // The ruler's ticks drop the zeros a round step leaves, even from a step summed in binary.
        #expect(StudioTimeInput.tick(1) == "0:01")
        #expect(StudioTimeInput.tick(0.5) == "0:00.5")
        #expect(StudioTimeInput.tick(0.1 * 3) == "0:00.3")
        #expect(StudioTimeInput.tick(70) == "1:10")
        #expect(StudioTimeInput.tick(3_600) == "1:00:00")
    }

    @Test func aLateThumbnailCannotReplaceTheNewViewport() async throws {
        typealias Continuation = AsyncStream<StudioTimelineFilmstrip.Frame>.Continuation
        let streams = Mutex<[Int64: Continuation]>([:])
        let loader = StudioTimelineFilmstrip { _, samples, _ in
            AsyncStream { continuation in
                if let key = samples.first?.tick { streams.withLock { $0[key] = continuation } }
            }
        }
        let source = URL(filePath: "/unused.mp4")
        var viewport = StudioTimelineViewport(duration: 100)
        viewport.fit(10...12)
        let first = StudioFilmstripRequest(viewport: viewport, width: 500, aspect: 1.6)
        viewport.fit(70...72)
        let second = StudioFilmstripRequest(viewport: viewport, width: 500, aspect: 1.6)
        let firstSample = try #require(first.samples.first), secondSample = try #require(second.samples.first)
        let firstKey = firstSample.tick, secondKey = secondSample.tick
        let firstTask = Task { await loader.load(source: source, request: first) }
        defer { firstTask.cancel() }
        for _ in 0..<100 where streams.withLock({ $0[firstKey] == nil }) { try await Task.sleep(for: .milliseconds(10)) }
        let firstStream = try #require(streams.withLock { $0[firstKey] })
        let secondTask = Task { await loader.load(source: source, request: second) }
        defer { secondTask.cancel() }
        for _ in 0..<100 where streams.withLock({ $0[secondKey] == nil }) { try await Task.sleep(for: .milliseconds(10)) }
        let secondStream = try #require(streams.withLock { $0[secondKey] })
        let context = try #require(CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 8,
                                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let picture = try #require(context.makeImage())
        firstStream.yield(.init(key: firstKey, image: picture, actualTime: Double(firstKey) / 600, tolerance: first.tolerance))
        firstStream.finish()
        secondStream.yield(.init(key: secondKey, image: picture, actualTime: Double(secondKey) / 600, tolerance: second.tolerance))
        secondStream.finish()
        await firstTask.value
        await secondTask.value
        #expect(loader.frame(for: firstSample, in: .init(source: source, request: first)) == nil)
        #expect(loader.frame(for: secondSample, in: .init(source: source, request: second)) != nil)
    }

    @Test func aCroppedEndTileRechecksItsDecodedTimeBeforeShowingTheNextZoomOrSource() async throws {
        let source = URL(filePath: "/first.mp4"), other = URL(filePath: "/second.mp4")
        var viewport = StudioTimelineViewport(duration: 65)
        let fit = StudioFilmstripRequest(viewport: viewport, width: 640, aspect: 2)
        viewport.zoom(by: 8, around: 65)
        let zoom = StudioFilmstripRequest(viewport: viewport, width: 640, aspect: 2)
        let sample = try #require(zoom.samples.last)
        try #require(fit.samples.last == sample && sample.tick == 38_700)
        try #require(fit.tolerance == 2 && zoom.tolerance == 0.25)
        let context = try #require(CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 8,
                                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let picture = try #require(context.makeImage())
        let reads = Mutex<[Double]>([])
        let strip = StudioTimelineFilmstrip { url, samples, tolerance in
            AsyncStream { stream in
                if samples.contains(sample) {
                    let actual = url == other ? 64.6 : tolerance == 2 ? 63.0 : 64.5
                    reads.withLock { $0.append(actual) }
                    stream.yield(.init(key: sample.tick, image: picture, actualTime: actual, tolerance: tolerance))
                }
                stream.finish()
            }
        }
        let wide = StudioTimelineFilmstrip.Input(source: source, request: fit)
        let tight = StudioTimelineFilmstrip.Input(source: source, request: zoom)
        let next = StudioTimelineFilmstrip.Input(source: other, request: zoom)
        await strip.load(source: source, request: fit)
        #expect(strip.frame(for: sample, in: wide)?.actualTime == 63)
        // The new body runs before its new load task. Never flash the old pixels in the meantime.
        #expect(strip.frame(for: sample, in: tight) == nil)
        await strip.load(source: source, request: zoom)
        #expect(strip.frame(for: sample, in: tight)?.actualTime == 64.5)
        await strip.load(source: source, request: fit)
        #expect(strip.frame(for: sample, in: wide)?.actualTime == 64.5)
        #expect(strip.frame(for: sample, in: next) == nil)
        await strip.load(source: other, request: zoom)
        #expect(strip.frame(for: sample, in: next)?.actualTime == 64.6)
        #expect(reads.withLock { $0 } == [63, 64.5, 64.6])
    }

    @Test func filmstripCoversFollowOrientedPixelsAndEarlierHeldFrames() throws {
        let context = try #require(CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 8,
                                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let picture = try #require(context.makeImage())
        let sample = StudioFilmstripRequest.Sample(tick: 38_700, start: 64, end: 65)
        let held = StudioTimelineFilmstrip.Frame(key: sample.tick, image: picture, actualTime: 63, tolerance: 0.25)
        let unknown = StudioTimelineFilmstrip.Frame(key: sample.tick, image: picture, actualTime: .nan, tolerance: 0.25)
        #expect(held.matches(tolerance: 0.25))
        #expect(!unknown.matches(tolerance: 0.25))
        let mask = StudioProject.RedactionMask(start: 63, end: 63.6, rect: CGRect(x: 0.125, y: 0.25, width: 0.25, height: 0.5))
        var external = mask
        external.mediaAsset = "other.mov"
        #expect(held.covers(for: sample, tolerance: 0.25, masks: [mask], composition: nil) == nil)
        #expect(held.covers(for: sample, tolerance: 0.25, masks: [external], composition: nil)?.isEmpty == true)
        let size = CGSize(width: 160, height: 80)
        let renderer = StudioRenderer(telemetry: .init(width: 160, height: 80, pixelsPerPoint: 1),
                                      project: StudioProject(), duration: 65, recordingSize: size, background: nil)
        var preview = studioPreview(renderer: renderer, duration: 65)
        let cases: [(CGAffineTransform, CGRect)] = [
            (.identity, mask.rect),
            (.init(scaleX: -1, y: 1), .init(x: 0.625, y: 0.25, width: 0.25, height: 0.5)),
            (.init(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: 160), .init(x: 0.25, y: 0.625, width: 0.5, height: 0.25)),
        ]
        for (transform, expected) in cases {
            let geometry = try StudioVideoGeometry(naturalSize: size, preferredTransform: transform)
            preview.redactionTransforms[nil] = geometry.normalizedTransform
            let covers = try #require(held.covers(for: sample, tolerance: 0.25, masks: [mask, external], composition: preview))
            #expect(covers.map(\.rect) == [expected])
            #expect(covers.first?.color == .black)
        }
    }

    @Test func timelineLaneHitDistinguishesRulerZoomHandlesClipRangeAndCuts() throws {
        let viewport = StudioTimelineViewport(duration: 10)
        let zoom = StudioProject.Zoom(start: 2, end: 4, scale: 2, isAutomatic: false)
        let layout = StudioProject.CameraSegment(start: 6, end: 8, layout: .cameraOnly)
        let zoomSpan = try #require(StudioTimelineSpan(zoom, segment: nil))
        let layoutSpan = try #require(StudioTimelineSpan(layout, segment: nil))
        let cuts: [ClosedRange<Double>] = [4.5...5.5]
        let width: CGFloat = 1032 // span = 1000 -> 100 pt per second, inset = 16

        #expect(StudioTimeline.laneHit(at: CGPoint(x: 200, y: 10), width: width, viewport: viewport, zooms: [zoom], cuts: cuts) == .ruler)
        #expect(StudioTimeline.laneHit(at: CGPoint(x: 16 + 200, y: 40), width: width, viewport: viewport, zooms: [zoom], cuts: cuts) == .zoomResize(zoomSpan, start: true))
        #expect(StudioTimeline.laneHit(at: CGPoint(x: 16 + 300, y: 40), width: width, viewport: viewport, zooms: [zoom], cuts: cuts) == .zoomMove(zoomSpan))
        #expect(StudioTimeline.laneHit(at: CGPoint(x: 16 + 500, y: 80), width: width, viewport: viewport, zooms: [zoom], cuts: cuts) == .cut(4.5))
        #expect(StudioTimeline.laneHit(at: CGPoint(x: 16 + 100, y: 80), width: width, viewport: viewport, zooms: [zoom], cuts: cuts) == .clipRange)
        #expect(StudioTimeline.laneHit(
            at: CGPoint(x: 16 + 700, y: 120), width: width, viewport: viewport, zooms: [zoom], cuts: cuts, cameraSegments: [layout]
        ) == .layoutMove(layoutSpan))
        // The other ends; between the lanes, the ruler's scrub.
        #expect(StudioTimeline.laneHit(at: CGPoint(x: 16 + 403, y: 40), width: width, viewport: viewport, zooms: [zoom], cuts: cuts) == .zoomResize(zoomSpan, start: false))
        #expect(StudioTimeline.laneHit(
            at: CGPoint(x: 16 + 598, y: 120), width: width, viewport: viewport, zooms: [zoom], cuts: cuts, cameraSegments: [layout]
        ) == .layoutResize(layoutSpan, start: true))
        #expect(StudioTimeline.laneHit(at: CGPoint(x: 16 + 300, y: 60), width: width, viewport: viewport, zooms: [zoom], cuts: cuts) == .ruler)
        // The zooms' lane off every zoom, where a double click adds one, and the layouts' lane where the layout can't
        // change along the timeline (the timeline gives it no layouts then): nothing there.
        #expect(StudioTimeline.laneHit(at: CGPoint(x: 16 + 700, y: 40), width: width, viewport: viewport, zooms: [zoom], cuts: cuts) == .ruler)
        #expect(StudioTimeline.laneHit(at: CGPoint(x: 16 + 700, y: 120), width: width, viewport: viewport, zooms: [zoom], cuts: cuts) == .ruler)
    }

    @Test func magneticSnappingAlignsWithinFivePointsAndRespectsCommandBypass() {
        let viewport = StudioTimelineViewport(duration: 10)
        let width: CGFloat = 1032 // span = 1000 -> 100 pt/s -> 5 pt = 0.05 s
        let candidates: [Double] = [2.0, 4.5]

        // Within 5 pt (2.03 s is 3 pt away from 2.0 s) -> snaps to 2.0
        let snapped = StudioTimeline.snappedTime(2.03, candidates: candidates, duration: 10, width: width, viewport: viewport, enabled: true)
        #expect(snapped.snapped && abs(snapped.time - 2.0) < 0.0001)

        // Outside 5 pt (2.08 s is 8 pt away from 2.0 s) -> does not snap
        let unsnapped = StudioTimeline.snappedTime(2.08, candidates: candidates, duration: 10, width: width, viewport: viewport, enabled: true)
        #expect(!unsnapped.snapped && abs(unsnapped.time - 2.08) < 0.0001)

        // Disabled (Command held) -> does not snap even within 5 pt
        let bypassed = StudioTimeline.snappedTime(2.03, candidates: candidates, duration: 10, width: width, viewport: viewport, enabled: false)
        #expect(!bypassed.snapped && abs(bypassed.time - 2.03) < 0.0001)
    }

    @Test func timelineLaneHitDetectsCutResizeHandlesAndBody() {
        let viewport = StudioTimelineViewport(duration: 10)
        let cuts: [ClosedRange<Double>] = [4.5...5.5]
        let width: CGFloat = 1032 // span = 1000 -> 100 pt/s, inset = 16

        #expect(StudioTimeline.laneHit(at: CGPoint(x: 16 + 450, y: 80), width: width, viewport: viewport, zooms: [], cuts: cuts) == .cutResize(4.5, start: true))
        #expect(StudioTimeline.laneHit(at: CGPoint(x: 16 + 446, y: 80), width: width, viewport: viewport, zooms: [], cuts: cuts) == .cutResize(4.5, start: true))
        #expect(StudioTimeline.laneHit(at: CGPoint(x: 16 + 553, y: 80), width: width, viewport: viewport, zooms: [], cuts: cuts) == .cutResize(4.5, start: false))
        #expect(StudioTimeline.laneHit(at: CGPoint(x: 16 + 500, y: 80), width: width, viewport: viewport, zooms: [], cuts: cuts) == .cut(4.5))
    }

    @Test func snappedMoveAlignsBothEdgesForZoomAndLayoutWithinLimits() throws {
        let viewport = StudioTimelineViewport(duration: 10)
        let width: CGFloat = 1032 // span = 1000 -> 100 pt/s -> 5 pt = 0.05 s

        // Zoom 1...3 moving right: trailing edge (5.97) snaps to cut boundary at 6.0 -> shift = 3.0.
        let zoomRightSnap = StudioTimeline.snappedMove(
            start: 1.0, end: 3.0, rawShift: 2.97, limits: 0...10,
            candidates: [6.0], duration: 10, width: width, viewport: viewport, enabled: true
        )
        #expect(abs(zoomRightSnap.shift - 3.0) < 0.0001)
        #expect(abs(try #require(zoomRightSnap.snappedTime) - 6.0) < 0.0001)

        // Zoom 1...3 moving left: leading edge (0.03) snaps to 0.0 -> shift = -1.0.
        let zoomLeftSnap = StudioTimeline.snappedMove(
            start: 1.0, end: 3.0, rawShift: -0.97, limits: 0...10,
            candidates: [6.0], duration: 10, width: width, viewport: viewport, enabled: true
        )
        #expect(abs(zoomLeftSnap.shift - (-1.0)) < 0.0001)
        #expect(abs(try #require(zoomLeftSnap.snappedTime) - 0.0) < 0.0001)

        // Command bypass disables dual-edge snapping.
        let zoomBypassed = StudioTimeline.snappedMove(
            start: 1.0, end: 3.0, rawShift: 2.97, limits: 0...10,
            candidates: [6.0], duration: 10, width: width, viewport: viewport, enabled: false
        )
        #expect(abs(zoomBypassed.shift - 2.97) < 0.0001 && zoomBypassed.snappedTime == nil)

        // Layout 4...5 bounded by neighbors to 2...7: snaps both leading and trailing edges while ignoring out-of-limits candidates.
        let layoutLeftSnap = StudioTimeline.snappedMove(
            start: 4.0, end: 5.0, rawShift: -1.97, limits: 2.0...7.0,
            candidates: [1.99, 2.0, 6.0, 7.0], duration: 10, width: width, viewport: viewport, enabled: true
        )
        #expect(abs(layoutLeftSnap.shift - (-2.0)) < 0.0001)
        #expect(abs(try #require(layoutLeftSnap.snappedTime) - 2.0) < 0.0001)

        let layoutRightSnap = StudioTimeline.snappedMove(
            start: 4.0, end: 5.0, rawShift: 0.97, limits: 2.0...7.0,
            candidates: [2.0, 6.0, 7.0], duration: 10, width: width, viewport: viewport, enabled: true
        )
        #expect(abs(layoutRightSnap.shift - 1.0) < 0.0001)
        #expect(abs(try #require(layoutRightSnap.snappedTime) - 6.0) < 0.0001)

        let layoutRightNeighborSnap = StudioTimeline.snappedMove(
            start: 4.0, end: 5.0, rawShift: 1.98, limits: 2.0...7.0,
            candidates: [2.0, 5.5, 7.0], duration: 10, width: width, viewport: viewport, enabled: true
        )
        #expect(abs(layoutRightNeighborSnap.shift - 2.0) < 0.0001)
        #expect(abs(try #require(layoutRightNeighborSnap.snappedTime) - 7.0) < 0.0001)
    }

    @Test func livePreviewScrubbingDeduplicatesSubFrameDeltas() {
        #expect(StudioTimeline.shouldSeekPreview(to: 2.0, lastSeeked: nil))
        #expect(!StudioTimeline.shouldSeekPreview(to: 2.005, lastSeeked: 2.0))
        #expect(!StudioTimeline.shouldSeekPreview(to: 1.99, lastSeeked: 2.0))
        #expect(StudioTimeline.shouldSeekPreview(to: 2.02, lastSeeked: 2.0))
        #expect(StudioTimeline.shouldSeekPreview(to: 1.98, lastSeeked: 2.0))
        // Forced snap seeks once to the snapped boundary and suppresses duplicate identical seeks.
        #expect(StudioTimeline.shouldSeekPreview(to: 2.005, lastSeeked: 2.0, force: true))
        #expect(!StudioTimeline.shouldSeekPreview(to: 2.0, lastSeeked: 2.0, force: true))
    }
}

extension StudioTimelineInteractionTests {
    @Test func aPannedViewportDoesNotHitInvisibleHandlesOnEitherSide() {
        var viewport = StudioTimelineViewport(duration: 30)
        viewport.setSpan(10, around: 15)
        #expect(viewport.start == 10 && viewport.end == 20)
        for (x, range) in [(17.0, 9.0...9.98), (1_015.0, 20.02...21.0)] {
            let zoom = StudioProject.Zoom(start: range.lowerBound, end: range.upperBound, scale: 2, isAutomatic: false)
            let layout = StudioProject.CameraSegment(start: range.lowerBound, end: range.upperBound, layout: .cameraOnly)
            let speed = StudioProject.Speed(start: range.lowerBound, end: range.upperBound, rate: 2)
            @MainActor func hit(_ y: Double, cuts: [ClosedRange<Double>] = []) -> StudioTimeline.LaneHit {
                StudioTimeline.laneHit(
                    at: CGPoint(x: x, y: y), width: 1_032, viewport: viewport,
                    zooms: [zoom], cuts: cuts, cameraSegments: [layout], speeds: [speed]
                )
            }
            #expect(hit(40) == .ruler && hit(120) == .ruler)
            #expect(hit(80, cuts: [range]) == .clipRange && hit(96) == .clipRange)
        }
        let visible = StudioTimeline.laneHit(
            at: CGPoint(x: 17, y: 80), width: 1_032, viewport: viewport, zooms: [], cuts: [10.05...11]
        )
        #expect(visible == .cutResize(10.05, start: true))
    }

    @Test func zoomedScrubSeeksTheReleaseOnceWithAndWithoutSnapping() {
        let viewport = StudioTimelineViewport(duration: 1)
        let press = viewport.time(at: 492, width: 1_000)
        let release = viewport.time(at: 502, width: 1_000)
        #expect(!StudioTimeline.shouldSeekPreview(to: release, lastSeeked: press))
        for enabled in [false, true] {
            var seeks: [Double] = []
            let target = StudioTimeline.finishScrub(
                at: release, candidates: [0.5], duration: 1, width: 1_032, viewport: viewport, enabled: enabled, lastSeeked: press
            ) { seeks.append($0) }
            #expect(target == (enabled ? 0.5 : 0.502))
            #expect(seeks == [target])
            StudioTimeline.finishScrub(
                at: release, candidates: [0.5], duration: 1, width: 1_032, viewport: viewport, enabled: enabled, lastSeeked: target
            ) { seeks.append($0) }
            #expect(seeks == [target])
        }
    }

    @Test func leavingAnUnchangedTimeFieldKeepsTheOtherFieldsError() {
        let start = 1.004, end = 3.006
        let displayed = StudioTimeRangeDraft(startText: StudioTimeInput.format(start), endText: StudioTimeInput.format(end))
        let unexpected: (Double, Bool) -> ClosedRange<Double> = { _, _ in
            Issue.record("An unchanged rounded value must keep its exact time")
            return start...end
        }
        for field in [StudioTimeRangeDraft.Field.start, .end] {
            var draft = displayed
            if field == .start { draft.startText = "oops" } else { draft.endText = "oops" }
            draft.commit(field, start: start, end: end, change: unexpected)
            draft.commit(field == .start ? .end : .start, start: start, end: end, change: unexpected)
            #expect(draft.invalid == [field])
            if field == .start { draft.startText = displayed.startText } else { draft.endText = displayed.endText }
            draft.commit(field, start: start, end: end, change: unexpected)
            #expect(draft.invalid.isEmpty)
        }
    }

    @Test func titleLanePacksRowsBeforeClippingAndRestoresMoveAndResizeDrags() throws {
        let titles = (0..<5).map { _ in StudioProject.TextOverlay(start: 1, end: 3, text: "Title") }
        let next = StudioProject.TextOverlay(start: 3, end: 4, text: "Next")
        let layout = StudioLaneLayout(titles + [next])
        #expect(layout.count == 5 && layout.height == 78 && layout.rows[next.id] == 0)
        let title = try #require(titles.first)
        for x in [0.0, 50, 100] {
            var drag = StudioLaneDrag(title, from: x, left: 0, right: 100, secondsPerPoint: 0.01)
            #expect(drag.shift(for: 2) == nil)
            let motion = drag.shift(for: 15)
            let shift = try #require(motion)
            let changed = StudioTextOverlayLane.edited(title, edge: drag.edit, shift: shift, duration: 10)
            #expect(changed != title)
            #expect(drag.shift(for: 1) == 0.01)
            let release = drag.shift(for: 0)
            let restored = StudioTextOverlayLane.edited(title, edge: drag.edit, shift: try #require(release), duration: 10)
            #expect(restored == title)
        }
    }

    @Test func distinctShortMovieTilesShareDecoderTicksAndCancelledLoadsReadNothing() async {
        let short = StudioFilmstripRequest(viewport: .init(duration: 0.05005), width: 1_664, aspect: 1.6)
        let normal = StudioFilmstripRequest(viewport: .init(duration: 1), width: 1_664, aspect: 1.6)
        #expect(short.samples.count == 31 && Set(short.samples.map(\.id)).count == 31)
        let ticks = Set(short.samples.map(\.tick))
        #expect(ticks.count < short.samples.count)
        #expect(Set(normal.samples.map(\.id)).count == normal.samples.count)
        #expect(Set(normal.samples.map(\.tick)).count == normal.samples.count)
        let reads = Mutex<[Int64]>([])
        let loader = StudioTimelineFilmstrip { _, samples, _ in
            reads.withLock { $0.append(contentsOf: samples.map(\.tick)) }
            return AsyncStream { $0.finish() }
        }
        let source = URL(filePath: "/unused.mp4")
        let cancelled = Task { await loader.load(source: source, request: normal) }
        cancelled.cancel()
        await cancelled.value
        #expect(reads.withLock { $0.isEmpty })
        await loader.load(source: source, request: short)
        let decoded = reads.withLock { $0 }
        #expect(decoded.count == ticks.count && Set(decoded) == ticks)
    }
}
