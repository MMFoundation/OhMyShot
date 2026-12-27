import CoreGraphics
import CoreImage
import Foundation
import OMSCore
import Testing
@_spi(StudioUI) @testable import OMSStudio
@testable import OMSStudioUI

/// Covers issue #119 features: 10× sharp text zoom, single-click auto-zoom, continuous follow-mouse camera,
/// multi-clip split/reorder/duplicate/delete/transitions, titles, freeze frames, direct trims, and silence detection.
@MainActor
struct StudioTimelineExpansionTests {
    private func makeTempFolder() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: "oms-timeline-exp-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeDocument(
        duration: Double = 10,
        project: StudioProject = StudioProject()
    ) throws -> (StudioDocument, URL, UndoManager) {
        let folder = try makeTempFolder()
        let source = folder.appending(path: "source.mp4")
        let telemetry = StudioTelemetry(
            width: 1600, height: 900, pixelsPerPoint: 2,
            samples: [
                .init(time: 0, x: 200, y: 200, cursor: 0),
                .init(time: 5, x: 800, y: 450, cursor: 0),
                .init(time: 10, x: 1400, y: 700, cursor: 0),
            ],
            clicks: [.init(time: 2.0, x: 600, y: 350, button: .primary)]
        )
        let undo = UndoManager()
        let doc = StudioDocument(
            source: source, telemetry: telemetry, project: project, duration: duration,
            recordingSize: CGSize(width: 3200, height: 1800), folder: folder,
            hasBeenExported: false, background: { _, _ in nil }
        )
        doc.undoManagerProvider = { undo }
        return (doc, folder, undo)
    }

    // MARK: 10× Zoom, Easing & Single-Click Auto-Zoom

    @Test func zoomClampsUpTo10xAndPreservesEasingThroughCodable() throws {
        #expect(StudioProject.clampedZoomScale(0.5) == 1.2)
        #expect(StudioProject.clampedZoomScale(10.0) == 10.0)
        #expect(StudioProject.clampedZoomScale(25.0) == 10.0)
        #expect(StudioProject.zoomPresets.contains(10.0))

        #expect(StudioProject.Zoom.Easing.snappy.transitionDuration < StudioProject.Zoom.Easing.smooth.transitionDuration)
        #expect(StudioProject.Zoom.Easing.smooth.transitionDuration < StudioProject.Zoom.Easing.cinematic.transitionDuration)

        var project = StudioProject(
            zooms: [.init(start: 1, end: 4, scale: 10.0, isAutomatic: false, easing: .snappy)],
            clickZoomScale: 8.0,
            zoomsOnSingleClick: true,
            followMouse: true,
            followZoomScale: 3.5,
            sharpTextZoom: true
        )
        project.textOverlays = [.init(start: 0.5, end: 3.0, text: "Hello 10×", style: .banner)]
        project.freezeFrames = [.init(at: 4.5, duration: 1.5)]
        let data = try JSONEncoder().encode(project)
        let decoded = try JSONDecoder().decode(StudioProject.self, from: data)
        #expect(decoded.zooms.first?.scale == 10.0)
        #expect(decoded.zooms.first?.easing == .snappy)
        #expect(decoded.clickZoomScale == 8.0)
        #expect(decoded.zoomsOnSingleClick == true)
        #expect(decoded.followMouse == true)
        #expect(decoded.followZoomScale == 3.5)
        #expect(decoded.sharpTextZoom == true)
        #expect(decoded.textOverlays.count == 1)
        #expect(decoded.freezeFrames.count == 1)
    }

    @Test func singleClickAutoZoomReachesUpTo10x() {
        let telemetry = StudioTelemetry(
            width: 1600, height: 900, pixelsPerPoint: 2,
            samples: [.init(time: 0, x: 800, y: 450, cursor: 0)],
            clicks: [.init(time: 3.0, x: 800, y: 450, button: .primary)]
        )
        // Default Studio auto-zoom skips a lone click.
        #expect(AutoZoom.zooms(for: telemetry, duration: 10).isEmpty)

        // Single-click mode at 10× zooms directly onto that click at full 10× scale.
        let zooms = AutoZoom.zooms(
            for: telemetry, duration: 10,
            options: .init(targetScale: 10.0, zoomsOnSingleClick: true)
        )
        #expect(zooms.count == 1)
        #expect(abs((zooms.first?.scale ?? 0) - 10.0) < 0.01)
    }

    @Test func sharpTextZoomPreservesHighContrastEdgesAt10x() throws {
        // Create a crisp black-on-white vertical stripe test pattern (simulating UI text strokes).
        let width = 640
        let height = 360
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            Issue.record("Failed to allocate CGContext")
            return
        }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        for offset in stride(from: 300, through: 340, by: 4) {
            ctx.fill(CGRect(x: offset, y: 160, width: 2, height: 40))
        }
        let cg = try #require(ctx.makeImage())
        let source = CIImage(cgImage: cg)

        let telemetry = StudioTelemetry(
            width: Double(width), height: Double(height), pixelsPerPoint: 1,
            samples: [.init(time: 0, x: 320, y: 180, cursor: 0)]
        )
        let zoom = StudioProject.Zoom(start: 0, end: 4, scale: 10.0, isAutomatic: false, target: .init(x: 0.5, y: 0.5))
        let sharpProject = StudioProject(background: .color(red: 0, green: 0, blue: 0), padding: 0, cornerRadius: 0, shadow: 0, zooms: [zoom], showsCursor: false, sharpTextZoom: true)
        let softProject = StudioProject(background: .color(red: 0, green: 0, blue: 0), padding: 0, cornerRadius: 0, shadow: 0, zooms: [zoom], showsCursor: false, sharpTextZoom: false)

        let sharpRenderer = StudioRenderer(telemetry: telemetry, project: sharpProject, duration: 4, recordingSize: CGSize(width: width, height: height), background: nil)
        let softRenderer = StudioRenderer(telemetry: telemetry, project: softProject, duration: 4, recordingSize: CGSize(width: width, height: height), background: nil)

        let ciContext = CIContext(options: [.workingColorSpace: NSNull()])
        let sharpOut = sharpRenderer.image(source: source, at: 2.0)
        let softOut = softRenderer.image(source: source, at: 2.0)

        let bounds = CGRect(origin: .zero, size: sharpRenderer.layout.canvas)
        let sharpCG = try #require(ciContext.createCGImage(sharpOut, from: bounds, format: .RGBA8, colorSpace: nil))
        let softCG = try #require(ciContext.createCGImage(softOut, from: bounds, format: .RGBA8, colorSpace: nil))

        func horizontalEdgeEnergy(_ image: CGImage) throws -> Double {
            let data = try #require(image.dataProvider?.data)
            defer { withExtendedLifetime(data) {} }
            let ptr = try #require(CFDataGetBytePtr(data))
            let rowBytes = image.bytesPerRow
            let y = image.height / 2
            try #require(image.width > 2 && image.bitsPerPixel == 32 && rowBytes >= image.width * 4)
            try #require(CFDataGetLength(data) >= (y + 1) * rowBytes)
            var sum = 0.0
            for x in 1..<(image.width - 1) {
                let a = Double(ptr[y * rowBytes + (x - 1) * 4])
                let b = Double(ptr[y * rowBytes + x * 4])
                sum += abs(b - a)
            }
            return sum
        }

        let sharpEnergy = try horizontalEdgeEnergy(sharpCG)
        let softEnergy = try horizontalEdgeEnergy(softCG)
        #expect(sharpEnergy > softEnergy, "Sharp text zoom (\(sharpEnergy)) should preserve crisper edges than bilinear (\(softEnergy)) at 10×")
    }

    // MARK: Continuous Follow-Mouse Camera

    @Test func followMouseTracksPointerSmoothlyAndYieldsToFixedTargetZoom() {
        let telemetry = StudioTelemetry(
            width: 1600, height: 900, pixelsPerPoint: 1,
            samples: [
                .init(time: 0.0, x: 200, y: 200, cursor: 0),
                .init(time: 1.5, x: 1300, y: 700, cursor: 0),
                .init(time: 3.0, x: 1300, y: 700, cursor: 0),
                .init(time: 5.0, x: 1350, y: 720, cursor: 0),
            ]
        )
        let fixedZoom = StudioProject.Zoom(start: 3.5, end: 4.8, scale: 4.0, isAutomatic: false, target: .init(x: 0.15, y: 0.15))
        let project = StudioProject(
            zooms: [fixedZoom],
            automaticZooms: false,
            followMouse: true,
            followZoomScale: 2.5
        )
        let track = StudioTrack(telemetry: telemetry, project: project, duration: 6.0)

        // Outside explicit zooms, camera maintains followZoomScale and moves smoothly with cursor.
        let early = track.frame(at: 0.2)
        let mid = track.frame(at: 2.8)
        #expect(abs(early.zoom - 2.5) < 0.01)
        #expect(mid.centerX > early.centerX + 500)
        #expect(mid.centerY > early.centerY + 250)

        // During fixed-spot zoom, camera yields to fixed target on the left side.
        let aimed = track.frame(at: 4.2)
        #expect(aimed.zoom > 3.5)
        #expect(aimed.centerX < 400)
    }

    // MARK: Multi-Clip Editing, Transitions, Trims, Titles & Freeze Frames

    @Test func splitMoveDuplicateDeleteAndTransitionsSupportSingleStepUndo() throws {
        let (doc, folder, undo) = try makeDocument(duration: 10)
        defer { doc.releasePreview(); try? FileManager.default.removeItem(at: folder) }

        undo.groupsByEvent = false
        #expect(!doc.isMultiClip)
        let rightID = try #require(undo.step { doc.splitAt(4.0) })
        #expect(doc.isMultiClip)
        try #require(doc.project.clips.count == 2)
        #expect(abs(doc.project.clips[0].sourceEnd - 4.0) < 1e-6)
        #expect(abs(doc.project.clips[1].sourceStart - 4.0) < 1e-6)

        // Configure crossfade transition on second clip.
        undo.step {
            doc.updateClip(rightID, named: "Change Transition") {
                $0.transitionIn = .crossfade
                $0.transitionDuration = 0.5
            }
        }
        let segments = StudioComposition.clipSegments(clips: doc.project.clips, primaryDuration: doc.duration)
        try #require(segments.count == 2)
        #expect(abs(segments[1].movieStart - 3.5) < 1e-6) // overlapped by 0.5 s crossfade

        // Move second clip before first, duplicate it, then delete the duplicate.
        undo.step { doc.moveClip(rightID, by: -1) }
        #expect(doc.project.clips.first?.id == rightID)

        let dupID = try #require(undo.step { doc.duplicateClip(rightID) })
        #expect(doc.project.clips.count == 3)

        undo.step { doc.deleteClip(dupID) }
        #expect(doc.project.clips.count == 2)

        // Undo steps cleanly unwind delete -> duplicate -> move -> transition -> split.
        undo.undo()
        #expect(doc.project.clips.count == 3)
        undo.undo()
        #expect(doc.project.clips.count == 2)
    }

    @Test func redactionsFollowSourceFramesThroughSplitDuplicatesSpeedTrimAndUndo() async throws {
        let (doc, folder, undo) = try makeDocument()
        defer { doc.releasePreview(); try? FileManager.default.removeItem(at: folder) }
        doc.compositionLoader = { _, _ in throw CancellationError() }
        undo.groupsByEvent = false
        let tail = try #require(undo.step { doc.splitAt(5) })
        undo.step { doc.moveClip(tail, by: -1) }
        let id = try #require(undo.step { doc.addRedaction(at: 1) })
        #expect(doc.project.redactions.first?.start == 6)
        #expect(doc.project.redactions.first?.end == 8)
        let duplicate = try #require(undo.step { doc.duplicateClip(tail) })
        undo.step { doc.updateClip(duplicate, named: "Change Speed") { $0.speed = 2 } }
        #expect(doc.redactionSpans.map(\.start) == [1, 5.5])
        #expect(doc.redactionSpans.map(\.end) == [3, 6.5])
        let second = try #require(doc.redactionSpans.last)
        let resized = undo.step { doc.editRedaction(second, edge: .start, shift: 0.25) }
        #expect(resized?.start == 5.75)
        #expect(doc.redactionSpans.map(\.start) == [1.5, 5.75])
        #expect(doc.project.redactions.map(\.id) == [id])
        var mask = try #require(doc.project.redactions.first)
        mask.rect = CGRect(x: 0.1, y: 0.2, width: 0.5, height: 0.4)
        undo.step { doc.updateRedaction(mask) }
        #expect(doc.redactionSpans.allSatisfy { $0.source.rect == mask.rect })
        let right = try #require(undo.step { doc.splitAt(2) })
        #expect(doc.redactionSpans.map(\.start) == [1.5, 2, 5.75])
        #expect(Set(doc.redactionSpans.map(\.id)).count == 3)
        undo.step { doc.updateClip(right, named: "Trim") { $0.sourceStart = 7.5 } }
        #expect(doc.redactionSpans.dropFirst().first?.end == 2.5)
        undo.step { doc.deleteClip(duplicate) }
        #expect(doc.redactionSpans.count == 2)
        undo.undo()
        #expect(doc.redactionSpans.count == 3)
        undo.undo()
        #expect(doc.redactionSpans.dropFirst().first?.end == 3)
        try await doc.flushSave()
        let saved = try JSONDecoder().decode(StudioProject.self, from: Data(contentsOf: folder.appending(path: StudioFiles.project)))
        #expect(saved.redactions == [mask] && !saved.requiresRedactionReview)
    }

    @Test func importedMasksMayOutlastTheOriginalAndRetainTheirSourceWhenDuplicated() async throws {
        let asset = "clip-long.mov"
        let clips: [StudioProject.TimelineClip] = [
            .init(sourceStart: 0, sourceEnd: 2),
            .init(mediaAsset: asset, sourceStart: 8, sourceEnd: 16, speed: 2),
            .init(mediaAsset: "other.mov", sourceStart: 8, sourceEnd: 16)
        ]
        let (doc, folder, _) = try makeDocument(duration: 2, project: .init(clips: clips))
        defer { doc.releasePreview(); try? FileManager.default.removeItem(at: folder) }
        doc.compositionLoader = { _, _ in throw CancellationError() }
        let id = try #require(doc.addRedaction(at: 3))
        let mask = try #require(doc.project.redactions.first)
        #expect(mask.mediaAsset == asset && mask.start == 10 && mask.end == 14)
        #expect(doc.redactionSpans.map(\.start) == [3])
        _ = doc.duplicateClip(clips[1].id)
        #expect(doc.redactionSpans.map(\.start) == [3, 7])
        doc.time = 8
        #expect(doc.redactionSpan(for: id)?.start == 7)
        let reopened = doc.project.opened(for: doc.telemetry, duration: 2)
        #expect(reopened.redactions == [mask])
        try await doc.flushSave()
    }

    @Test func trimStartAndTrimEndCutEdgesSafely() throws {
        let (doc, folder, _) = try makeDocument(duration: 10)
        defer { doc.releasePreview(); try? FileManager.default.removeItem(at: folder) }

        doc.trimStart(to: 1.5)
        doc.trimEnd(to: 8.5)
        #expect(doc.project.cuts.count == 2)
        #expect(abs(doc.movieTime(doc.duration) - 7.0) < 1e-6)
    }

    @Test func titlesRenderAndInvalidateStillFrames() throws {
        let (doc, folder, _) = try makeDocument(duration: 6)
        defer { doc.releasePreview(); try? FileManager.default.removeItem(at: folder) }

        let id = try #require(doc.addTextOverlay(at: 1.0, text: "Chapter 1"))
        #expect(doc.project.textOverlays.count == 1)
        var overlay = try #require(doc.project.textOverlays.first(where: { $0.id == id }))
        overlay.end = 3.0
        overlay.fadeDuration = 0.25
        doc.updateTextOverlay(overlay)

        func makeRenderer() -> StudioRenderer {
            StudioRenderer(
                telemetry: doc.telemetry, project: doc.project, duration: doc.duration,
                recordingSize: CGSize(width: 640, height: 360), background: nil
            )
        }
        let renderer = makeRenderer()
        doc.removeTextOverlay(id)
        #expect(doc.project.textOverlays.isEmpty)
        let control = makeRenderer()

        // The title fade alone invalidates a still frame.
        #expect(control.isStill(from: 1.10, to: 1.15))
        #expect(!renderer.isStill(from: 1.10, to: 1.15))
        // Well outside title (4.5 -> 4.6), static frames can reuse.
        #expect(renderer.isStill(from: 4.5, to: 4.6))

        // Sample the same instant so the click at two seconds appears in both frames.
        let blank = CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: 640, height: 360))
        let ciContext = CIContext(options: [.workingColorSpace: NSNull()])
        let bounds = CGRect(origin: .zero, size: renderer.layout.canvas)
        try #require(bounds.width >= 1 && bounds.height >= 2 && renderer.layout.canvas == control.layout.canvas)
        let rowBytes = Int(bounds.width) * 4
        func pixels(_ renderer: StudioRenderer, at time: Double) throws -> Data {
            let image = renderer.image(source: blank, at: time)
            var data = Data(count: rowBytes * Int(bounds.height))
            try data.withUnsafeMutableBytes { bytes in
                ciContext.render(image, toBitmap: try #require(bytes.baseAddress), rowBytes: rowBytes, bounds: bounds, format: .RGBA8, colorSpace: nil)
            }
            return data
        }
        let titled = try pixels(renderer, at: 2)
        let untitled = try pixels(control, at: 2)
        // White glyphs cover the black recording. The row through the middle of the movie is clear of the title.
        let hasGlyphs = stride(from: 0, to: titled.count, by: 4).contains { index in
            titled[index] > 220 && titled[index + 1] > 220 && titled[index + 2] > 220
                && untitled[index] < 40 && untitled[index + 1] < 40 && untitled[index + 2] < 40
        }
        #expect(hasGlyphs)
        let middle = Int(bounds.midY) * rowBytes
        #expect(titled[middle..<(middle + rowBytes)] == untitled[middle..<(middle + rowBytes)])
        #expect(try pixels(renderer, at: 5) == pixels(control, at: 5))
    }

    @Test func freezeFramesHoldSingleSourceFrameInKeptSegments() throws {
        let (doc, folder, _) = try makeDocument(duration: 8)
        defer { doc.releasePreview(); try? FileManager.default.removeItem(at: folder) }

        let freezeID = try #require(doc.addFreezeFrame(at: 3.0, duration: 2.0))
        #expect(doc.project.freezeFrames.count == 1)

        let segments = StudioComposition.keptSegments(
            duration: doc.duration, cuts: doc.project.cuts, speeds: doc.project.speeds,
            freezeFrames: doc.project.freezeFrames
        )
        // Before freeze (0...3), freeze hold (2s at source 3), after freeze (3...8) -> total 10s movie.
        try #require(segments.count == 3)
        #expect(segments[1].isFreeze)
        #expect(abs(segments[1].sourceStart - 3.0) < 1e-6)
        #expect(abs(segments[1].duration - 2.0) < 1e-6)
        let total = segments.reduce(0.0) { $0 + $1.duration }
        #expect(abs(total - 10.0) < 1e-6)

        doc.removeFreezeFrame(freezeID)
        #expect(doc.project.freezeFrames.isEmpty)
    }

    // MARK: Silence / Pause Detector

    @Test func silenceDetectorFindsQuietGapsAndRespectsPadding() throws {
        // 20 ms RMS windows, 6 seconds total (300 windows): loud (0–1s), silent (1–4s), loud (4–6s).
        let windowDuration = 0.02
        var rms = [Float](repeating: 0.0, count: 300)
        for i in 0..<50 { rms[i] = 0.25 }
        for i in 200..<300 { rms[i] = 0.25 }
        let silences = StudioSilenceDetector.findSilences(
            rmsWindows: rms, windowDuration: windowDuration, duration: 6.0,
            thresholdDB: -40, minimumDuration: 0.8, padding: 0.15
        )
        try #require(silences.count == 1)
        #expect(abs(silences[0].lowerBound - 1.15) < 0.05)
        #expect(abs(silences[0].upperBound - 3.85) < 0.05)

        // All-loud signal produces zero pauses.
        let loud = [Float](repeating: 0.2, count: 200)
        #expect(StudioSilenceDetector.findSilences(rmsWindows: loud, windowDuration: windowDuration, duration: 4.0).isEmpty)
    }
}
