import CoreGraphics
import CoreImage
import Foundation
import Testing
@_spi(StudioUI) @testable import OMSStudio

struct StudioRendererRegressionTests {
    private let size = CGSize(width: 320, height: 180)
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private let context = CIContext(options: [.cacheIntermediates: false])

    private func makeRenderer(
        _ project: StudioProject, telemetry: StudioTelemetry? = nil, recording: CGSize? = nil, maxSide: Double? = nil
    ) -> StudioRenderer {
        let pixels = recording ?? size
        return StudioRenderer(
            telemetry: telemetry ?? StudioTelemetry(width: pixels.width, height: pixels.height, pixelsPerPoint: 1),
            project: project, duration: 8, recordingSize: pixels, background: nil, largestSide: maxSide
        )
    }

    private func bytes(_ image: CIImage, in area: CGRect) -> [UInt8] {
        let row = Int(area.width) * 4
        var pixels = [UInt8](repeating: 0, count: row * Int(area.height))
        context.render(image, toBitmap: &pixels, rowBytes: row, bounds: area, format: .RGBA8, colorSpace: colorSpace)
        return pixels
    }

    private func red(_ image: CIImage, at x: Double = 160) -> UInt8 {
        bytes(image, in: CGRect(x: x, y: 90, width: 1, height: 1))[0]
    }

    @Test func negativeMissingAndOutOfBoundsCursorIndicesUseTheMissingImageFallback() throws {
        let source = CIImage(color: .black).cropped(to: CGRect(origin: .zero, size: size))
        let cursor = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 8, height: 8))
        let png = try #require(context.pngRepresentation(of: cursor, format: .RGBA8, colorSpace: colorSpace))
        let look = StudioTelemetry.Cursor(png: png, scale: 1, width: 8, height: 8, hotSpotX: 4, hotSpotY: 4)
        for style in [StudioProject.Cursor.Style.recorded, .highlight] {
            let project = StudioProject(padding: 0, shadow: 0, cursor: .init(style: style))
            func value(index: Int, cursors: [StudioTelemetry.Cursor]) -> UInt8 {
                let telemetry = StudioTelemetry(
                    width: 320, height: 180, pixelsPerPoint: 1, samples: [.init(time: 0, x: 160, y: 90, cursor: index)], cursors: cursors
                )
                let renderer = makeRenderer(project, telemetry: telemetry)
                return red(renderer.image(source: source, at: 0.1))
            }
            let missing = value(index: 0, cursors: [])
            #expect(value(index: -1, cursors: []) == missing)
            #expect(value(index: -1, cursors: [look]) == missing)
            #expect(value(index: .max, cursors: [look]) == missing)
            #expect(value(index: 0, cursors: [look]) > missing)
        }
    }

    @Test func titlesFollowMovieTimeOnCopiesAndBothSidesOfADissolveWhileMasksFollowTheirSource() throws {
        let source = CIImage(color: .black).cropped(to: CGRect(origin: .zero, size: size))
        let project = StudioProject(
            padding: 0, cornerRadius: 0, shadow: 0, showsCursor: false,
            redactions: [.init(start: 5.9, end: 6.1, rect: CGRect(x: 0, y: 0.1, width: 0.15, height: 0.8),
                               color: .init(red: 1, green: 0, blue: 0))],
            clips: [
                .init(sourceStart: 5, sourceEnd: 7, speed: 2),
                .init(sourceStart: 5, sourceEnd: 7, speed: 2),
                .init(sourceStart: 0, sourceEnd: 1),
                .init(mediaAsset: "clip.mov", sourceStart: 3, sourceEnd: 4, transitionIn: .crossfade, transitionDuration: 0.4),
            ], textOverlays: [
                .init(start: 0, end: 0.8, y: 0.5, backgroundColor: .white, fadeDuration: 0),
                .init(start: 2.65, end: 3.1, y: 0.5, backgroundColor: .white, fadeDuration: 0),
            ]
        )
        let renderer = makeRenderer(project)
        let plan = StudioComposition.clipSegments(clips: project.clips, primaryDuration: 8)
        try #require(plan.count == 4)
        func frame(_ index: Int, _ movieTime: Double) -> CIImage {
            renderer.image(source: source, camera: nil, segment: plan[index], at: movieTime)
        }
        #expect(red(frame(0, 0.5)) > 240)
        #expect(red(frame(1, 1.5)) < 10)
        #expect(red(frame(2, 2.5)) < 10)
        #expect(red(frame(0, 0.5), at: 20) > 240 && red(frame(1, 1.5), at: 20) > 240)
        #expect(red(frame(2, 2.8)) > 240 && red(frame(3, 2.8)) > 240)
        #expect(!renderer.isStill(from: plan[0].frameTime(at: 0.5), to: plan[1].frameTime(at: 1.5)))
        #expect(renderer.isStill(from: plan[0].frameTime(at: 0.48), to: plan[0].frameTime(at: 0.5)))

        let single = StudioComposition.keptSegments(duration: 8, cuts: [0...5], speeds: [.init(start: 5, end: 7, rate: 2)])
        let kept = try #require(single.first)
        #expect(kept.frameTime(at: 0.5).title == 6)
    }

    @Test func previewAndExportKeepTheSameRelativeTitleSize() throws {
        let recording = CGSize(width: 3840, height: 2160)
        let source = CIImage(color: .black).cropped(to: CGRect(origin: .zero, size: recording))
        let project = StudioProject(padding: 0, cornerRadius: 0, shadow: 0, textOverlays: [
            .init(start: 0, end: 1, text: "Chapter One", y: 0.5, fontSize: 32, backgroundColor: .white),
        ])
        func visibleWidth(at side: Double) -> Double {
            let renderer = makeRenderer(project, recording: recording, maxSide: side)
            let image = renderer.image(source: source, at: 0.5)
            let row = bytes(image, in: CGRect(x: 0, y: image.extent.midY, width: image.extent.width, height: 1))
            return Double(stride(from: 0, to: row.count, by: 4).count { row[$0] > 127 })
        }
        let full = visibleWidth(at: 3840)
        try #require(full > 100)
        for side in [640.0, 1920] {
            #expect(abs(visibleWidth(at: side) - full * side / 3840) < 2)
        }
    }

    @Test func longTitlesRenderTheirDistinctSuffixAtSmallAndFullSize() {
        let recording = CGSize(width: 1920, height: 1080)
        let source = CIImage(color: .black).cropped(to: CGRect(origin: .zero, size: recording))
        for side in [320.0, 1920] {
            func suffix(_ text: String) -> [UInt8] {
                let project = StudioProject(padding: 0, cornerRadius: 0, shadow: 0, textOverlays: [
                    .init(start: 0, end: 1, text: "Chapter 24 · account settings and preferences " + text,
                          y: 0.5, fontSize: 120, style: .plain),
                ])
                let renderer = makeRenderer(project, recording: recording, maxSide: side)
                let image = renderer.image(source: source, at: 0.5)
                return bytes(image, in: CGRect(x: side * 0.8, y: 0, width: side * 0.2, height: image.extent.height))
            }
            let first = suffix("11111"), second = suffix("88888")
            #expect(first != second)
        }
    }

    @Test func concurrentCacheMissesAndBackwardSeeksPreserveBothKindsOfText() {
        var project = StudioProject(padding: 0, shadow: 0)
        var telemetry = StudioTelemetry(width: 320, height: 180, pixelsPerPoint: 1)
        for i in 0..<(StudioRenderer.captionCacheLimit + 4) {
            let time = Double(i) * 2
            project.textOverlays.append(.init(start: time, end: time + 1, text: "Title \(i)", y: 0.25))
            telemetry.keys.append(.init(time: time, keyCode: 0, modifiers: 0, characters: "word\(i)", keyCharacters: "a", isRepeat: false))
        }
        let renderer = StudioRenderer(telemetry: telemetry, project: project, duration: 150, recordingSize: size, background: nil)
        let source = CIImage(color: .black).cropped(to: CGRect(origin: .zero, size: size))
        let before = bytes(renderer.image(source: source, at: 0.5), in: source.extent)
        DispatchQueue.concurrentPerform(iterations: 4) { _ in
            let input = CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: 320, height: 180))
            for i in 1..<(StudioRenderer.captionCacheLimit + 4) {
                _ = renderer.image(source: input, at: Double(i) * 2 + 0.5)
            }
        }
        #expect(renderer.cachedCaptionCount == StudioRenderer.captionCacheLimit)
        #expect(bytes(renderer.image(source: source, at: 0.5), in: source.extent) == before)
    }
}
