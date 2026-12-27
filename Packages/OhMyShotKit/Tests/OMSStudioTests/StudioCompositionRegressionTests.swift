import AVFoundation
import CoreGraphics
import CoreImage
import CoreMedia
import Foundation
import Testing
@_spi(StudioUI) @testable import OMSStudio

extension StudioExportTests {
    /// Serialize movie writers with the other export fixtures.
    @Suite
    struct StudioCompositionRegressionTests {
        private let context = CIContext(options: [.cacheIntermediates: false])

        /// Identical encoded pixels in each file. Only the track's display transform differs.
        private func pattern(at url: URL, transform: CGAffineTransform) async throws {
            let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 320, AVVideoHeightKey: 180,
            ])
            input.transform = transform
            let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: 320, kCVPixelBufferHeightKey as String: 180,
            ])
            writer.add(input)
            try #require(writer.startWriting())
            writer.startSession(atSourceTime: .zero)
            let pool = try #require(adaptor.pixelBufferPool)
            for index in 0..<10 {
                for _ in 0..<5000 where !input.isReadyForMoreMediaData {
                    try await Task.sleep(for: .milliseconds(1))
                }
                try #require(input.isReadyForMoreMediaData)
                var made: CVPixelBuffer?
                CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made)
                let buffer = try #require(made)
                CVPixelBufferLockBaseAddress(buffer, [])
                let base = try #require(CVPixelBufferGetBaseAddress(buffer))
                for y in 0..<180 {
                    let row = (base + y * CVPixelBufferGetBytesPerRow(buffer)).assumingMemoryBound(to: UInt32.self)
                    row.update(repeating: 0xFFFF0000, count: 160)
                    (row + 160).update(repeating: 0xFF0000FF, count: 160)
                }
                CVPixelBufferUnlockBaseAddress(buffer, [])
                try #require(adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(index), timescale: 10)))
            }
            input.markAsFinished()
            writer.endSession(atSourceTime: CMTime(value: 1, timescale: 1))
            await writer.finishWriting()
            try #require(writer.status == .completed)
        }

        private func image(_ composition: StudioComposition, movie: URL?, at time: Double) async throws -> CIImage {
            let frames: AVAssetImageGenerator
            if let movie {
                frames = AVAssetImageGenerator(asset: AVURLAsset(url: movie))
            } else {
                frames = AVAssetImageGenerator(asset: composition.asset)
                frames.videoComposition = composition.videoComposition
            }
            frames.requestedTimeToleranceBefore = .zero
            frames.requestedTimeToleranceAfter = .zero
            let frame = try await frames.image(at: StudioComposition.time(time)).image
            return CIImage(cgImage: frame)
        }

        /// Normalized coordinates, y up.
        private func rgb(_ image: CIImage, _ x: Double, _ y: Double) -> [UInt8] {
            var values = [UInt8](repeating: 0, count: 4)
            let bounds = CGRect(x: floor(x * image.extent.width), y: floor(y * image.extent.height), width: 1, height: 1)
            context.render(image, toBitmap: &values, rowBytes: 4, bounds: bounds, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
            return values
        }

        @Test func previewAndExportOrientThePrimaryImportedAndCameraPixelsBeforeFraming() async throws {
            let folder = try StudioSoundTests.folder()
            defer { try? FileManager.default.removeItem(at: folder) }
            let normal = folder.appending(path: "normal.mov")
            let rotated = folder.appending(path: "rotated.mov")
            let mirrored = folder.appending(path: "mirrored.mov")
            try await pattern(at: normal, transform: .identity)
            try await pattern(at: rotated, transform: .init(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: 320))
            try await pattern(at: mirrored, transform: .init(a: -1, b: 0, c: 0, d: 1, tx: 320, ty: 0))

            func make(_ url: URL, clips: [StudioProject.TimelineClip] = [], camera: URL? = nil) async throws -> StudioComposition {
                let asset = AVURLAsset(url: url)
                let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
                let size = try await StudioVideoGeometry.displaySize(of: track)
                let settings = StudioProject.Camera(mirrored: false, layout: .cameraOnly)
                let project = StudioProject(
                    padding: 0, cornerRadius: 0, shadow: 0, camera: settings, framesPerSecond: 10, showsCursor: false, clips: clips
                )
                // Older packages kept the encoded size even for the rotated movie.
                let telemetry = StudioTelemetry(width: 320, height: 180, pixelsPerPoint: 1, camera: camera.map { _ in .init(start: 0, bubble: settings) })
                let renderer = StudioRenderer(telemetry: telemetry, project: project, duration: 1, recordingSize: size, background: nil)
                return try await StudioComposition.make(
                    source: asset, renderer: renderer, cuts: [], camera: camera.map { .init(asset: AVURLAsset(url: $0), start: 0) },
                    clips: clips, mediaFolder: folder
                )
            }
            func checkPortrait(_ frame: CIImage) {
                #expect(rgb(frame, 0.25, 0.75)[2] > 200)
                #expect(rgb(frame, 0.75, 0.25)[0] > 200)
            }
            let portrait = try await make(rotated)
            let mixed = try await make(normal, clips: [
                .init(sourceStart: 0, sourceEnd: 1),
                .init(mediaAsset: rotated.lastPathComponent, sourceStart: 0, sourceEnd: 1, transitionIn: .crossfade, transitionDuration: 0.4),
                .init(mediaAsset: mirrored.lastPathComponent, sourceStart: 0, sourceEnd: 1),
            ])
            let camera = try await make(normal, camera: rotated)
            let portraitSize = CGSize(width: 180, height: 320)
            #expect(portrait.videoComposition.renderSize == portraitSize)
            #expect(mixed.externalSizes[rotated.lastPathComponent] == portraitSize)
            let portraitMovie = try await StudioSoundTests.exported(portrait)
            defer { try? FileManager.default.removeItem(at: portraitMovie) }
            let mixedMovie = try await StudioSoundTests.exported(mixed)
            defer { try? FileManager.default.removeItem(at: mixedMovie) }
            let cameraMovie = try await StudioSoundTests.exported(camera)
            defer { try? FileManager.default.removeItem(at: cameraMovie) }
            for preview in [true, false] {
                let primary = try await image(portrait, movie: preview ? nil : portraitMovie, at: 0.5)
                #expect(primary.extent.size == portraitSize)
                checkPortrait(primary)
                checkPortrait(try await image(camera, movie: preview ? nil : cameraMovie, at: 0.5))
                let output = preview ? nil : mixedMovie
                let control = try await image(mixed, movie: output, at: 0.2)
                #expect(rgb(control, 0.25, 0.75)[0] > 200 && rgb(control, 0.75, 0.25)[2] > 200)
                let blend = try await image(mixed, movie: output, at: 0.8)
                let purple = rgb(blend, 0.25, 0.75)
                #expect(purple[0] > 75 && purple[2] > 75)
                checkPortrait(try await image(mixed, movie: output, at: 1.2))
                let reflected = try await image(mixed, movie: output, at: 2)
                #expect(rgb(reflected, 0.25, 0.25)[2] > 200 && rgb(reflected, 0.75, 0.75)[0] > 200)
            }
        }

        @MainActor
        @Test func savedMasksCoverTheSameEncodedPixelsOnRotatedAndMirroredDissolves() async throws {
            let folder = try StudioSoundTests.folder()
            defer { try? FileManager.default.removeItem(at: folder) }
            let rotated = folder.appending(path: "portrait.mov")
            let mirrored = folder.appending(path: "reflection.mov")
            try await pattern(at: rotated, transform: .init(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: 320))
            try await pattern(at: mirrored, transform: .init(a: -1, b: 0, c: 0, d: 1, tx: 320, ty: 0))
            // Both old masks covered a red marker at (0.375, 0.5) in the encoded landscape frame.
            let encoded = CGRect(x: 0.04, y: 0.2, width: 0.39, height: 0.6)
            for primary in [rotated, mirrored] {
                let portrait = primary == rotated
                let other = (portrait ? mirrored : rotated).lastPathComponent
                let project = StudioProject(padding: 0, cornerRadius: 0, shadow: 0, framesPerSecond: 10, showsCursor: false,
                    redactions: [
                        .init(start: 0, end: 1, rect: encoded),
                        .init(start: 0, end: 1, rect: encoded, mediaAsset: other),
                    ], clips: [
                        .init(sourceStart: 0, sourceEnd: 1),
                        .init(mediaAsset: other, sourceStart: 0, sourceEnd: 1, transitionIn: .crossfade, transitionDuration: 0.4),
                    ]
                )
                let saved = try JSONDecoder().decode(StudioProject.self, from: JSONEncoder().encode(project))
                let document = StudioDocument(
                    source: primary, telemetry: .init(width: 320, height: 180, pixelsPerPoint: 1), project: saved, duration: 1,
                    recordingSize: portrait ? CGSize(width: 180, height: 320) : CGSize(width: 320, height: 180),
                    folder: folder, hasBeenExported: false, managesProjectFiles: false, background: { _, _ in nil }
                )
                defer { document.releasePreview() }
                await document.makeComposition()
                let preview = try #require(document.composition)
                let movie = try await StudioSoundTests.exported(document.makeExportComposition())
                defer { try? FileManager.default.removeItem(at: movie) }
                for output in [nil, movie] {
                    let first = try await image(preview, movie: output, at: 0.2)
                    let blend = try await image(preview, movie: output, at: 0.8)
                    let second = try await image(preview, movie: output, at: 1.2)
                    // The second source is aspect-filled. The shared point in the blend must be masked on both sides.
                    if portrait {
                        #expect(rgb(first, 0.5, 0.375)[0] < 12 && rgb(first, 0.1, 0.375)[0] > 200)
                        #expect(rgb(blend, 0.76, 0.33)[0] < 12)
                        #expect(rgb(second, 0.895, 0.5)[0] < 12 && rgb(second, 0.895, 0.1)[0] > 200)
                    } else {
                        #expect(rgb(first, 0.625, 0.5)[0] < 12 && rgb(first, 0.625, 0.1)[0] > 200)
                        #expect(rgb(blend, 0.65, 0.24)[0] < 12)
                        #expect(rgb(second, 0.5, 0.105)[0] < 12 && rgb(second, 0.1, 0.105)[0] > 200)
                    }
                }
                #expect(document.project.redactions == saved.redactions)
                document.time = 0.8
                let targets = document.redactionTargets
                try #require(targets.map(\.clipID) == project.clips.map(\.id))
                for target in targets {
                    let id = try #require(document.addRedaction(at: 0.8, segment: target))
                    let span = try #require(document.redactionSpan(for: id))
                    #expect(span.segment?.clipID == target.clipID && span.source.mediaAsset == target.mediaAsset)
                    let bounds = try #require(document.redactionBounds(for: target, at: 0.8))
                    let displayed = preview.displayedRedactionRect(span.source)
                    #expect(abs(displayed.width * bounds.width - preview.renderer.layout.frame.width * 0.4) < 1e-6)
                    #expect(abs(displayed.height * bounds.height - preview.renderer.layout.frame.height * 0.3) < 1e-6)
                    var edited = span.source
                    let moved = displayed.offsetBy(dx: 0.1, dy: -0.05)
                    edited.rect = preview.sourceRedactionRect(moved, mediaAsset: target.mediaAsset)
                    document.updateRedaction(edited)
                    let shown = preview.displayedRedactionRect(try #require(document.redactionSpan(for: id)).source)
                    #expect(abs(shown.minX - moved.minX) < 1e-6 && abs(shown.minY - moved.minY) < 1e-6)
                }
            }
        }

        @Test func explicitSegmentsNeverSkipInvalidClipsOrFallBackToTheSource() async throws {
            let url = try await StudioSoundTests.movie(seconds: 1, sounds: [])
            defer { try? FileManager.default.removeItem(at: url) }
            let retained = StudioProject.TimelineClip(sourceStart: 0.5, sourceEnd: 0.55)
            let invalid = StudioProject.TimelineClip(sourceStart: 0, sourceEnd: 0.01)
            let unrepresentable = StudioProject.TimelineClip(mediaAsset: "a.mov", sourceStart: 0, sourceEnd: 1e100)
            #expect(StudioComposition.clipSegments(clips: [retained], primaryDuration: 1).map(\.clipID) == [retained.id])
            for clips in [[invalid], [invalid, retained], [retained, retained], [unrepresentable]] {
                #expect(StudioComposition.clipSegments(clips: clips, primaryDuration: 1).isEmpty)
                let renderer = StudioSoundTests.renderer(.init(clips: clips), duration: 1)
                await #expect(throws: StudioError.noVideo) {
                    try await StudioComposition.make(source: AVURLAsset(url: url), renderer: renderer, cuts: [], clips: clips)
                }
            }
        }

        @Test func aHoldAtASpeedBoundaryAppearsOnceInThePlanAndDecodedExport() async throws {
            let speed = StudioProject.Speed(start: 1, end: 3, rate: 2)
            let boundaries = StudioComposition.keptSegments(
                duration: 4, cuts: [1.5...2.5], speeds: [speed],
                freezeFrames: [0.0, 1, 1, 1.5, 2, 2.5, 3, 4].map { .init(at: $0, duration: 1) }
            )
            #expect(boundaries.filter(\.isFreeze).map(\.sourceStart) == [0, 1, 1, 1.5, 2.5, 3, 4])
            let url = try await StudioSoundTests.movie(seconds: 4, sounds: [])
            defer { try? FileManager.default.removeItem(at: url) }
            let project = StudioProject(framesPerSecond: 30, speeds: [speed], freezeFrames: [.init(at: 1, duration: 1)])
            let composition = try await StudioComposition.make(
                source: AVURLAsset(url: url), renderer: StudioSoundTests.renderer(project, duration: 4),
                cuts: [], speeds: project.speeds, freezeFrames: project.freezeFrames, reusesFrames: false
            )
            #expect(composition.segments.filter(\.isFreeze).count == 1)
            #expect(abs(composition.duration - 4) < 1e-6)
            let movie = try await StudioSoundTests.exported(composition)
            defer { try? FileManager.default.removeItem(at: movie) }
            let asset = AVURLAsset(url: movie)
            let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            ])
            reader.add(output)
            try #require(reader.startReading())
            var frameCount = 0
            while output.copyNextSampleBuffer() != nil { frameCount += 1 }
            #expect(reader.status == .completed && frameCount == 120)
        }

        @Test func copiedAndRetimedPrimaryClipsShowATitleOnlyAtTheChosenMovieTime() async throws {
            let url = try await StudioSoundTests.movie(seconds: 3, sounds: [])
            defer { try? FileManager.default.removeItem(at: url) }
            let project = StudioProject(padding: 0, cornerRadius: 0, shadow: 0, framesPerSecond: 30, clips: [
                .init(sourceStart: 1, sourceEnd: 3, speed: 2), .init(sourceStart: 1, sourceEnd: 3, speed: 2),
                .init(sourceStart: 0, sourceEnd: 1),
            ], textOverlays: [.init(start: 0, end: 0.8, y: 0.5, backgroundColor: .white, fadeDuration: 0)])
            let composition = try await StudioComposition.make(
                source: AVURLAsset(url: url), renderer: StudioSoundTests.renderer(project, duration: 3), cuts: [], clips: project.clips
            )
            let movie = try await StudioSoundTests.exported(composition)
            defer { try? FileManager.default.removeItem(at: movie) }
            for output in [nil, movie] {
                for time in [0.5, 1.5, 2.5] {
                    let frame = try await image(composition, movie: output, at: time)
                    let red = rgb(frame, 0.5, 0.5)[0]
                    #expect(time == 0.5 ? red > 230 : red < 180)
                }
            }
        }

        /// RMS over 200 ms of the decoded 48 kHz tone, away from codec and edit boundaries.
        private func level(_ samples: [Float], at seconds: Double) throws -> Double {
            let start = Int((seconds * 48_000).rounded())
            try #require(samples.count >= start + 9600)
            let values = samples[start..<(start + 9600)]
            return (values.reduce(0.0) { $0 + Double($1 * $1) } / 9600).squareRoot()
        }

        private func renderedTone(_ project: StudioProject, source url: URL) async throws -> (samples: [Float], early: Double) {
            let composition = try await StudioComposition.make(
                source: AVURLAsset(url: url), renderer: StudioSoundTests.renderer(project, duration: 2),
                cuts: [], clips: project.clips, mediaFolder: url.deletingLastPathComponent()
            )
            let movie = try await StudioSoundTests.exported(composition)
            defer { try? FileManager.default.removeItem(at: movie) }
            let samples = try #require(try await StudioSoundTests.samples(of: movie))
            let early = try level(samples, at: 0.2)
            try #require(early > 0.08)
            return (samples, early)
        }

        @Test func dissolvesRespectTheGainOfEachInsertedAudioRange() async throws {
            let url = try await StudioSoundTests.movie(seconds: 2, sounds: [(2, 0.3)])
            defer { try? FileManager.default.removeItem(at: url) }
            // Reuse the same tone in phase on the imported track so the two gains add during the overlap.
            for (external, muted) in [(false, true), (false, false), (true, false)] {
                let project = StudioProject(framesPerSecond: 10, clips: [
                    .init(sourceStart: 0, sourceEnd: 1, volume: 0.8),
                    .init(mediaAsset: external ? url.lastPathComponent : nil, sourceStart: 0.6, sourceEnd: 1.6,
                          isMuted: muted, volume: 0.2, transitionIn: .crossfade, transitionDuration: 0.4),
                ])
                let (samples, early) = try await renderedTone(project, source: url)
                let overlap = try level(samples, at: 0.7) / early
                #expect(abs(overlap - (external ? 1.25 : 1)) < 0.12)
                if !muted { #expect(try abs(level(samples, at: 1.2) / early - 0.25) < 0.06) }
            }
        }

        @Test func retimedImportedAudioAfterAGapSwitchesGainOnlyWhenTheOutgoingAudioEnds() async throws {
            let url = try await StudioSoundTests.movie(seconds: 2, sounds: [(2, 0.3)])
            defer { try? FileManager.default.removeItem(at: url) }
            let project = StudioProject(framesPerSecond: 10, clips: [
                .init(sourceStart: 0, sourceEnd: 0.5, volume: 0.8),
                .init(sourceStart: 0.5, sourceEnd: 1, isMuted: true),
                .init(mediaAsset: url.lastPathComponent, sourceStart: 0, sourceEnd: 1, speed: 2, volume: 0.2),
                .init(mediaAsset: url.lastPathComponent, sourceStart: 1, sourceEnd: 2, speed: 2, volume: 0.4,
                      transitionIn: .crossfade, transitionDuration: 0.2),
                .init(sourceStart: 1, sourceEnd: 2, speed: 2, volume: 0.8),
            ])
            let (samples, early) = try await renderedTone(project, source: url)
            #expect(try level(samples, at: 0.6) < 0.005)
            #expect(try abs(level(samples, at: 1.28) / early - 0.25) < 0.06)
            #expect(try abs(level(samples, at: 1.55) / early - 0.5) < 0.09)
            #expect(try abs(level(samples, at: 2) / early - 1) < 0.1)
        }
    }
}
