import AVFoundation
import CoreImage
import CoreMedia
import Foundation
import ImageIO
import OMSRecording
import Testing
@_spi(StudioUI) @testable import OMSStudio

/// One at a time: with a third encoder session at once the same settings made movies two or three times as
/// large, which the tests that count bytes would measure (Docs/perf.md, "Studio movie quality").
@Suite(.serialized)
struct StudioExportTests {
    /// A movie of `seconds` at 30 fps, 320 × 200, its gray stepping up each second.
    static func movie(seconds: Int) async throws -> URL {
        try await StudioTestMedia.movie(width: 320, height: 200, frames: 0..<(seconds * 30)) { frame, base, row in
            memset(base, Int32(60 + frame / 30 * 40), row * 200)
        }
    }

    private static func telemetry() -> StudioTelemetry {
        StudioTelemetry(
            width: 160, height: 100, pixelsPerPoint: 2,
            samples: stride(from: 0.0, through: 3, by: 1.0 / 60).map { .init(time: $0, x: 20 + 30 * $0, y: 50, cursor: 0) },
            clicks: [.init(time: 1, x: 50, y: 50, button: .primary)]
        )
    }

    @Test func syntheticWritersCheckReadinessOnceAndStopOnFailureTimeoutOrCancellation() async throws {
        var probes = 0
        try await StudioTestMedia.waitUntilReady(deadline: .now, status: { .writing }) {
            probes += 1
            return true
        }
        #expect(probes == 1)
        await #expect(throws: StudioError.writingFailed("Writer stopped before append")) {
            try await StudioTestMedia.waitUntilReady(deadline: .now, status: { .failed }) {
                probes += 1
                return true
            }
        }
        #expect(probes == 1)
        await #expect(throws: StudioError.writingFailed("Timed out waiting for media input")) {
            try await StudioTestMedia.waitUntilReady(deadline: .now, status: { .writing }) { false }
        }
        let waiting = Task {
            try await StudioTestMedia.waitUntilReady(deadline: .now + .seconds(5), status: { .writing }) { false }
        }
        waiting.cancel()
        await #expect(throws: CancellationError.self) { try await waiting.value }
    }

    @Test func rejectedFinalAppendCleansUpTheSyntheticMovie() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "OMSRejected-\(UUID()).mov")
        defer { try? FileManager.default.removeItem(at: url) }
        await #expect(throws: StudioError.writingFailed("Writer rejected a sample")) {
            try await StudioTestMedia.write(to: url, as: .mov) { writer in
                let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
                    AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 320, AVVideoHeightKey: 200,
                ])
                try #require(writer.canAdd(input))
                writer.add(input)
                try StudioTestMedia.start(writer)
                try StudioTestMedia.checkAppend(false, writer: writer)
            }
        }
        #expect(!FileManager.default.fileExists(atPath: url.path(percentEncoded: false)))
    }

    @Test func aStudioMovieIsFramedAndCut() async throws {
        let source = try await Self.movie(seconds: 3)
        let output = FileManager.default.temporaryDirectory.appending(path: "OMSStudioTests-\(UUID().uuidString).mp4")
        defer { [source, output].forEach { try? FileManager.default.removeItem(at: $0) } }

        var project = StudioProject(background: .color(red: 1, green: 1, blue: 1), padding: 0.25, zooms: [
            .init(start: 0.5, end: 2, scale: 2, isAutomatic: true),
        ], cuts: [2...2.5])
        project.shadow = 0
        let renderer = StudioRenderer(telemetry: Self.telemetry(), project: project, duration: 3, recordingSize: CGSize(width: 320, height: 200), background: nil)
        // A quarter of the shorter side around it: 50 pixels each way.
        #expect(renderer.layout.canvas == CGSize(width: 420, height: 300))
        #expect(renderer.layout.frame == CGRect(x: 50, y: 50, width: 320, height: 200))

        let composition = try await StudioComposition.make(source: AVURLAsset(url: source), renderer: renderer, cuts: project.cuts)
        #expect(abs(composition.duration - 2.5) < 0.01)
        let movie = try await StudioExporter.export(composition, to: output)
        #expect((movie.pixelWidth, movie.pixelHeight) == (420, 300))
        let asset = AVURLAsset(url: output)
        #expect(abs(try await asset.load(.duration).seconds - 2.5) < 0.05)

        // The background is there around the frame; the recording's gray is inside it.
        let image = try await StudioTestMedia.exactFrame(AVAssetImageGenerator(asset: asset), at: 0.2)
        #expect(image.width == 420 && image.height == 300)
        #expect(try Self.gray(of: image, x: 10, y: 10) > 240)
        let inside = try Self.gray(of: image, x: 300, y: 100)
        #expect(inside > 40 && inside < 90, "\(inside)")
    }

    /// A second of 320 × 200 at 30 fps in two flat colors, a gray on the left and an orange on the right,
    /// tagged Rec. 709 as ScreenCaptureKit's frames are.
    private static func twoColorMovie(width: Int = 320, height: Int = 200) async throws -> URL {
        try await StudioTestMedia.movie(width: width, height: height, frames: 0..<30, settings: [
            AVVideoColorPropertiesKey: StudioTestMedia.rec709,
            AVVideoCompressionPropertiesKey: [AVVideoQualityKey: 1.0],
        ]) { _, address, row in
            let base = address.assumingMemoryBound(to: UInt8.self)
            for y in 0..<height {
                for x in 0..<width {
                    // BGRA: a gray of 100 on the left, an orange (230, 120, 40) on the right.
                    let (red, green, blue): (UInt8, UInt8, UInt8) = x < width / 2 ? (100, 100, 100) : (230, 120, 40)
                    let pixel = base + y * row + x * 4
                    pixel[0] = blue
                    pixel[1] = green
                    pixel[2] = red
                    pixel[3] = 255
                }
            }
        }
    }

    @Test func theRecordingsColorsComeThroughAsTheyWere() async throws {
        let source = try await Self.twoColorMovie()
        let output = FileManager.default.temporaryDirectory.appending(path: "OMSStudioTests-\(UUID().uuidString).mp4")
        defer { [source, output].forEach { try? FileManager.default.removeItem(at: $0) } }
        var project = StudioProject(background: .color(red: 1, green: 1, blue: 1), padding: 0)
        project.shadow = 0
        project.cornerRadius = 0
        let telemetry = StudioTelemetry(width: 160, height: 100, pixelsPerPoint: 2)
        let renderer = StudioRenderer(telemetry: telemetry, project: project, duration: 1, recordingSize: CGSize(width: 320, height: 200), background: nil)
        let composition = try await StudioComposition.make(source: AVURLAsset(url: source), renderer: renderer, cuts: [])
        _ = try await StudioExporter.export(composition, to: output)

        // Both read back as a player shows them, by their tags.
        let before = try await StudioTestMedia.exactFrame(AVAssetImageGenerator(asset: AVURLAsset(url: source)), at: 0.5)
        let after = try await StudioTestMedia.exactFrame(AVAssetImageGenerator(asset: AVURLAsset(url: output)), at: 0.5)
        for (x, y) in [(80, 100), (240, 100)] {
            let was = try studioRGB(of: before, x: x, y: y), now = try studioRGB(of: after, x: x, y: y)
            for channel in 0..<3 {
                #expect(abs(was[channel] - now[channel]) <= 4, "at \(x),\(y): \(was) became \(now)")
            }
        }
        // And the movie says how its colors are encoded, as the recording does.
        let exported = AVURLAsset(url: output)
        defer { withExtendedLifetime(exported) {} }
        let track = try #require(try await exported.loadTracks(withMediaType: .video).first)
        let format = try #require(try await track.load(.formatDescriptions).first)
        let extensions = CMFormatDescriptionGetExtensions(format) as? [String: Any] ?? [:]
        #expect(extensions[kCVImageBufferYCbCrMatrixKey as String] as? String == kCVImageBufferYCbCrMatrix_ITU_R_709_2 as String)
        #expect(extensions[kCVImageBufferTransferFunctionKey as String] as? String == kCVImageBufferTransferFunction_ITU_R_709_2 as String)
    }

    /// Four seconds of 640 × 400 at 30 fps: a page of text scrolling 16 pixels a frame, encoded as the recorder
    /// encodes (constant quality 0.6, real time, no B-frames, a key frame every two seconds), so it weighs what a
    /// recording of text does. Flat colors weigh the same at every quality.
    private static func scrollingText() async throws -> URL {
        let width = 640, height = 400, fps = 30
        let (page, sRGB, bitmapInfo) = try StudioTestMedia.textPage(
            width: width, pageHeight: height * 3, fontSize: 22, characters: 64, left: 24, top: 30, lineHeight: 32
        )
        return try await StudioTestMedia.movie(
            width: width, height: height, frames: 0..<(4 * fps), settings: StudioTestMedia.scrollingSettings
        ) { frame, base, row in
            let context = try #require(CGContext(
                data: base, width: width, height: height, bitsPerComponent: 8, bytesPerRow: row, space: sRGB, bitmapInfo: bitmapInfo
            ))
            context.draw(page, in: CGRect(x: 0, y: -height * 2 + frame * 16 % (height * 2), width: width, height: height * 3))
        }
    }

    /// The scrolling text exported at each quality with `project`: the movie's bytes at each, and the bytes the
    /// estimate gives for each.
    private static func exportedAtEveryQuality(
        _ source: URL, project: StudioProject
    ) async throws -> [StudioProject.Quality: (made: Int, estimated: Int?)] {
        let size = CGSize(width: 640, height: 400)
        let sourceBytes = try #require(try source.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        var results: [StudioProject.Quality: (made: Int, estimated: Int?)] = [:]
        for quality in StudioProject.Quality.allCases {
            var project = project
            project.quality = quality
            let output = FileManager.default.temporaryDirectory.appending(path: "OMSStudioTests-\(UUID().uuidString).mp4")
            defer { try? FileManager.default.removeItem(at: output) }
            let telemetry = StudioTelemetry(width: 320, height: 200, pixelsPerPoint: 2)
            let renderer = StudioRenderer(telemetry: telemetry, project: project, duration: 4, recordingSize: size, background: nil)
            let composition = try await StudioComposition.make(source: AVURLAsset(url: source), renderer: renderer, cuts: project.cuts)
            let movie = try await StudioExporter.export(composition, to: output)
            let estimate = StudioExporter.estimatedByteCount(
                sourceByteCount: sourceBytes, sourceSize: size, sourceDuration: 4, canvas: renderer.layout.canvas, keptDuration: composition.duration,
                quality: quality
            )
            results[quality] = (movie.byteCount, estimate)
        }
        return results
    }

    @Test func theEstimateIsCloseToTheMovieMadeAtEveryQuality() async throws {
        let source = try await Self.scrollingText()
        defer { try? FileManager.default.removeItem(at: source) }
        let results = try await Self.exportedAtEveryQuality(source, project: StudioProject())
        let smaller = try #require(results[.smaller]?.made)
        let standard = try #require(results[.standard]?.made)
        let best = try #require(results[.best]?.made)
        #expect(smaller < standard && standard < best, "\(smaller), \(standard), \(best) bytes")

        // The default frame around it. Within half again either way: ten exports of this page at Standard came out
        // 0.72 to 1.30 of the estimate (Docs/perf.md), and another Mac's encoder may spread wider.
        for (quality, result) in results {
            let estimate = try #require(result.estimated)
            #expect(Double(estimate) > Double(result.made) / 1.5 && Double(estimate) < Double(result.made) * 1.5, "\(quality): \(estimate) estimated, \(result.made) made")
        }
    }

    @Test func aClicksRingShowsOnAWhitePage() throws {
        // A white recording, a click in its middle at 1 s; the ring's line a tenth of a second later.
        var project = StudioProject(background: .color(red: 1, green: 1, blue: 1), padding: 0)
        project.shadow = 0
        project.cornerRadius = 0
        let telemetry = StudioTelemetry(
            width: 160, height: 100, pixelsPerPoint: 2, samples: [.init(time: 0, x: 80, y: 50, cursor: 0)],
            clicks: [.init(time: 1, x: 80, y: 50, button: .primary)]
        )
        let renderer = StudioRenderer(telemetry: telemetry, project: project, duration: 2, recordingSize: CGSize(width: 320, height: 200), background: nil)
        let white = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 320, height: 200))
        let context = CIContext()
        let frame = try #require(context.createCGImage(renderer.image(source: white, at: 1.1), from: CGRect(x: 0, y: 0, width: 320, height: 200)))
        // 0.1 s in, eased: the ring is 54 × (1/3 + 2/3 × 0.4375) points across, its line 2 points inside
        // that; the darkest pixel across it is the line's.
        let eased = 1 - 0.75 * 0.75
        let radius = 54 * 2 * (1.0 / 3 + 2.0 / 3 * eased) / 2
        let across = try (Int(160 + radius * 0.8)...Int(160 + radius + 2)).map { try studioRGB(of: frame, x: $0, y: 100) }
        let line = try #require(across.min { $0.min()! < $1.min()! })
        #expect(line.min()! < 200 && line[2] > 240, "\(line)")
        // Away from the ring, the page is still white.
        #expect(try studioRGB(of: frame, x: 20, y: 20).min()! > 250)
    }

    /// A camera's movie of `seconds` at 30 fps, 160 × 120, a flat color each second: red, green, blue, white.
    private static func cameraMovie(seconds: Int) async throws -> URL {
        let colors: [(UInt8, UInt8, UInt8)] = [(255, 0, 0), (0, 255, 0), (0, 0, 255), (255, 255, 255)]
        return try await StudioTestMedia.movie(
            width: 160, height: 120, frames: 0..<(seconds * 30), settings: [AVVideoCompressionPropertiesKey: [AVVideoQualityKey: 1.0]]
        ) { frame, address, row in
            let base = address.assumingMemoryBound(to: UInt8.self)
            let (red, green, blue) = colors[(frame / 30) % colors.count]
            for y in 0..<120 {
                for x in 0..<160 {
                    let pixel = base + y * row + x * 4
                    pixel[0] = blue
                    pixel[1] = green
                    pixel[2] = red
                    pixel[3] = 255
                }
            }
        }
    }

    @Test func theCameraKeepsInStepAroundCuts() async throws {
        let source = try await Self.movie(seconds: 4)
        defer { try? FileManager.default.removeItem(at: source) }
        let camera = try await Self.cameraMovie(seconds: 4)
        let output = FileManager.default.temporaryDirectory.appending(path: "OMSStudioTests-\(UUID().uuidString).mp4")
        defer { [camera, output].forEach { try? FileManager.default.removeItem(at: $0) } }
        var project = StudioProject(background: .color(red: 1, green: 1, blue: 1), padding: 0, cuts: [2...2.5])
        project.shadow = 0
        project.cornerRadius = 0
        project.camera = StudioProject.Camera(shape: .roundedSquare, size: 60, corner: .bottomLeft)
        // The camera's movie began a second after the recording's first frame.
        let telemetry = StudioTelemetry(
            width: 160, height: 100, pixelsPerPoint: 2, samples: [.init(time: 0, x: 150, y: 10, cursor: 0)],
            camera: .init(start: 1, bubble: project.camera)
        )
        let renderer = StudioRenderer(telemetry: telemetry, project: project, duration: 4, recordingSize: CGSize(width: 320, height: 200), background: nil)
        // 60 points across, 20 in from the bottom-left corner (the recording is only 100 high): in pixels, y up.
        #expect(renderer.camera?.bubble == CGRect(x: 40, y: 40, width: 120, height: 120))
        let composition = try await StudioComposition.make(
            source: AVURLAsset(url: source), renderer: renderer, cuts: project.cuts, camera: .init(asset: AVURLAsset(url: camera), start: 1)
        )
        _ = try await StudioExporter.export(composition, to: output)
        func center(at time: Double) async throws -> [Double] {
            let image = try await StudioTestMedia.exactFrame(AVAssetImageGenerator(asset: AVURLAsset(url: output)), at: time)
            return try studioRGB(of: image, x: 100, y: 100)
        }
        // Before the camera began, its first frame is held; then each second's color as the camera's movie
        // had it then, the cut left out of both: movie 2.2 s is the recording's 2.7 s, the camera's 1.7 s.
        let held = try await center(at: 0.5)
        #expect(held[0] > 200 && held[1] < 60 && held[2] < 60, "\(held)")
        let red = try await center(at: 1.5), green = try await center(at: 2.2), blue = try await center(at: 3)
        #expect(red[0] > 200 && red[1] < 60 && red[2] < 60, "\(red)")
        #expect(green[1] > 200 && green[0] < 60 && green[2] < 60, "\(green)")
        #expect(blue[2] > 200 && blue[0] < 60 && blue[1] < 60, "\(blue)")
    }

    @Test func aMovieWithTheCameraIsOneAPlayerCanDraw() async throws {
        // Times made from seconds round either way: a camera a 6000th of a second past the recording's end
        // made the composition one a player draws nothing of, though an export read it.
        let source = try await Self.movie(seconds: 4)
        defer { try? FileManager.default.removeItem(at: source) }
        let camera = try await Self.cameraMovie(seconds: 4)
        defer { try? FileManager.default.removeItem(at: camera) }
        var project = StudioProject()
        project.camera = StudioProject.Camera(size: 60)
        for start in [0.3, 0.1, -0.2, 0.7] {
            for cuts in [[], [1.01...2.02], [3.98...4.0], [0.0...0.3]] as [[ClosedRange<Double>]] {
                let telemetry = StudioTelemetry(width: 160, height: 100, pixelsPerPoint: 2, camera: .init(start: start, bubble: project.camera))
                let renderer = StudioRenderer(telemetry: telemetry, project: project, duration: 4, recordingSize: CGSize(width: 320, height: 200), background: nil)
                let composition = try await StudioComposition.make(
                    source: AVURLAsset(url: source), renderer: renderer, cuts: cuts, camera: .init(asset: AVURLAsset(url: camera), start: start)
                )
                let (allTracks, duration) = try await composition.asset.load(.tracks, .duration)
                let valid = composition.videoComposition.isValid(
                    for: allTracks, assetDuration: duration, timeRange: CMTimeRange(start: .zero, duration: duration), validationDelegate: nil
                )
                #expect(valid, "camera from \(start) s, cuts \(cuts)")
                // The camera is there from the first frame to the last.
                let tracks = try await composition.asset.loadTracks(withMediaType: .video)
                #expect(tracks.count == 2 && tracks[1].segments.allSatisfy { !$0.isEmpty }, "camera from \(start) s, cuts \(cuts)")
            }
        }
    }

    private static func cameraFillScene() -> (StudioTelemetry, StudioRenderer, CIImage, CIImage, CIContext) {
        var project = StudioProject(background: .color(red: 1, green: 1, blue: 1), padding: 0)
        project.shadow = 0
        project.cornerRadius = 0
        let telemetry = StudioTelemetry(width: 160, height: 100, pixelsPerPoint: 2, camera: .init(start: 0, fills: [2...3], bubble: project.camera))
        let renderer = StudioRenderer(telemetry: telemetry, project: project, duration: 4, recordingSize: CGSize(width: 320, height: 200), background: nil)
        let white = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 320, height: 200))
        let red = CIImage(color: CIColor(red: 1, green: 0, blue: 0)).cropped(to: CGRect(x: 0, y: 0, width: 160, height: 120))
        return (telemetry, renderer, white, red, CIContext())
    }

    @Test func theCameraFillsTheFrameWhenItDid() throws {
        let (telemetry, renderer, white, red, context) = Self.cameraFillScene()
        func corner(at time: Double) throws -> [Double] {
            let frame = try #require(context.createCGImage(renderer.image(source: white, camera: red, at: time), from: CGRect(x: 0, y: 0, width: 320, height: 200)))
            // The top-right corner: never under the bubble, at the bottom-left.
            return try studioRGB(of: frame, x: 300, y: 20)
        }
        #expect(try corner(at: 1.5).min()! > 250)
        let filled = try corner(at: 2.5)
        #expect(filled[0] > 250 && filled[1] < 5, "\(filled)")
        #expect(try corner(at: 3.5).min()! > 250)
        // Hidden, the camera shows nowhere.
        var project = renderer.project
        project.camera.isShown = false
        #expect(StudioRenderer(telemetry: telemetry, project: project, duration: 4, recordingSize: CGSize(width: 320, height: 200), background: nil).camera == nil)
    }

    @Test func theCameraIsNeverShownTwice() throws {
        // A white recording, a red camera that fills the frame from 2 s: the bubble (bottom-left) fades out over
        // the first half of the change, the frame fills over the second, and halfway there is neither.
        let (_, renderer, white, red, context) = Self.cameraFillScene()
        let bubble = try #require(renderer.camera?.bubble)
        func colors(at time: Double) throws -> (bubble: [Double], corner: [Double]) {
            let frame = try #require(context.createCGImage(renderer.image(source: white, camera: red, at: time), from: CGRect(x: 0, y: 0, width: 320, height: 200)))
            return (try studioRGB(of: frame, x: Int(bubble.midX), y: 199 - Int(bubble.midY)), try studioRGB(of: frame, x: 300, y: 20))
        }
        // A quarter of the way: the bubble half there, nothing filling.
        let quarter = try colors(at: 2 + StudioRenderer.cameraFade * 0.25)
        #expect(quarter.bubble[1] > 40 && quarter.bubble[1] < 230 && quarter.corner.min()! > 250, "\(quarter)")
        // Halfway: neither.
        let half = try colors(at: 2 + StudioRenderer.cameraFade * 0.5)
        #expect(half.bubble.min()! > 250 && half.corner.min()! > 250, "\(half)")
        // Three quarters: the frame half filled, the bubble gone (its spot only as red as the rest).
        let threeQuarters = try colors(at: 2 + StudioRenderer.cameraFade * 0.75)
        #expect(threeQuarters.corner[1] > 40 && threeQuarters.corner[1] < 230, "\(threeQuarters)")
        #expect(abs(threeQuarters.bubble[1] - threeQuarters.corner[1]) < 6, "\(threeQuarters)")
    }

    @Test func aFilledCameraLeavesNothingOfTheRecordingAtItsEdges() throws {
        // A green recording under a red camera filling the frame, its corners rounded, on a white background:
        // along the frame's soft edges only red over white, never green.
        var project = StudioProject(background: .color(red: 1, green: 1, blue: 1), padding: 0.1)
        project.shadow = 0
        project.cornerRadius = 20
        let telemetry = StudioTelemetry(width: 160, height: 100, pixelsPerPoint: 2, camera: .init(start: 0, fills: [0...4], bubble: project.camera))
        // Filmed smaller than the recording, as the preview is, so the frame's edges fall between pixels.
        let renderer = StudioRenderer(
            telemetry: telemetry, project: project, duration: 4, recordingSize: CGSize(width: 320, height: 200), background: nil, largestSide: 301
        )
        let green = CIImage(color: CIColor(red: 0, green: 1, blue: 0)).cropped(to: CGRect(x: 0, y: 0, width: 320, height: 200))
        let red = CIImage(color: CIColor(red: 1, green: 0, blue: 0)).cropped(to: CGRect(x: 0, y: 0, width: 160, height: 120))
        let canvas = CGRect(origin: .zero, size: renderer.layout.canvas)
        let frame = try #require(CIContext().createCGImage(renderer.image(source: green, camera: red, at: 2), from: canvas))
        let box = renderer.layout.frame
        // Along each rounded corner's diagonal, from outside the frame inward: the soft edge's pixels are red
        // over white (green and blue alike), and some are there to be checked.
        var soft = 0
        for (cornerX, cornerY, stepX, stepY) in [
            (box.minX, box.minY, 1.0, 1.0), (box.maxX - 1, box.minY, -1.0, 1.0), (box.minX, box.maxY - 1, 1.0, -1.0), (box.maxX - 1, box.maxY - 1, -1.0, -1.0),
        ] {
            for step in 0..<24 {
                let x = Int(cornerX + stepX * Double(step)), y = Int(canvas.height - 1 - (cornerY + stepY * Double(step)))
                let pixel = try studioRGB(of: frame, x: x, y: y)
                #expect(abs(pixel[1] - pixel[2]) < 6, "at \(x),\(y): \(pixel)")
                if pixel[0] > 200, pixel[2] > 10, pixel[2] < 245 { soft += 1 }
            }
        }
        #expect(soft >= 2, "\(soft) soft edge pixels")
        // And the straight edges' outermost pixels, where the camera scaled as it was blended with clear.
        for x in [Int(box.minX), Int(box.maxX) - 1] {
            let pixel = try studioRGB(of: frame, x: x, y: Int(canvas.height - box.midY))
            #expect(abs(pixel[1] - pixel[2]) < 6, "at \(x): \(pixel)")
        }
    }

    @Test func cutsLeaveTheRestEndToEnd() {
        let segments = StudioComposition.keptSegments(duration: 10, cuts: [2...3, 7...12, 2.5...4])
        #expect(segments == [
            .init(movieStart: 0, sourceStart: 0, duration: 2),
            .init(movieStart: 2, sourceStart: 4, duration: 3),
        ])
    }

    @Test func cutsPastTheEndOrEmptyLeaveNothingOut() {
        // Wholly past the recording's end, before its start, or empty once inside it: the whole recording is kept.
        let segments = StudioComposition.keptSegments(duration: 10, cuts: [12...15, 10...11, -3 ... -1, 5...5])
        #expect(segments == [.init(movieStart: 0, sourceStart: 0, duration: 10)])
    }

    @Test func theMoviesTimeAndTheRecordingsGoThroughTheSameParts() {
        // Kept: 0–2 at the movie's 0–2, 4–6 at 2–4, and 8–10 at 4–6.
        let segments = StudioComposition.keptSegments(duration: 10, cuts: [6...8, 2...4])
        for (movie, recording) in [(0.0, 0.0), (1, 1), (2, 4), (3, 5), (4, 8), (5, 9), (6, 10)] {
            #expect(StudioComposition.sourceTime(movie, in: segments) == recording, "movie \(movie)")
            #expect(StudioComposition.movieTime(forSource: recording, in: segments) == movie, "recording \(recording)")
        }
        // Inside a cut, where it was left out, which shows the cut's end; before the movie or past it, its ends.
        #expect(StudioComposition.movieTime(forSource: 3, in: segments) == 2 && StudioComposition.sourceTime(2, in: segments) == 4)
        #expect(StudioComposition.movieTime(forSource: -1, in: segments) == 0 && StudioComposition.movieTime(forSource: 12, in: segments) == 6)
        #expect(StudioComposition.sourceTime(-1, in: segments) == 0 && StudioComposition.sourceTime(7, in: segments) == 10)
        // A leading cut: the movie begins at its end.
        let late = StudioComposition.keptSegments(duration: 10, cuts: [0...1])
        #expect(StudioComposition.movieTime(forSource: 0.5, in: late) == 0 && StudioComposition.sourceTime(0, in: late) == 1)
    }

    @Test func aGIFOfAChangedProjectReadsAMovieMadeForItAloneThatGoesAfterwards() async throws {
        let source = try await Self.movie(seconds: 2)
        defer { try? FileManager.default.removeItem(at: source) }
        let renderer = StudioRenderer(
            telemetry: Self.telemetry(), project: StudioProject(cuts: [1...1.5]), duration: 2,
            recordingSize: CGSize(width: 320, height: 200), background: nil
        )
        let composition = try await StudioComposition.make(source: AVURLAsset(url: source), renderer: renderer, cuts: [1...1.5])
        let heard = StudioProgressLog()
        var read: URL?
        try await StudioExporter.withMovie(current: nil, composition: { composition }, progress: { heard.add($0) }) { movie, progress in
            read = movie
            // The movie as the export makes it, cuts left out, there to read while the GIF is made.
            let length = try await AVURLAsset(url: movie).load(.duration).seconds
            #expect(abs(length - 1.5) < 0.05)
            progress(0.5)
            progress(1)
        }
        let movie = try #require(read)
        #expect(movie != source && !FileManager.default.fileExists(atPath: movie.path(percentEncoded: false)))
        let values = heard.values
        #expect(values.last == 1 && values.contains(0.75))
        // The export says its part in the first half, the GIF in the second.
        #expect(values.prefix { $0 <= 0.5 }.count >= 1 && values.allSatisfy { (0...1).contains($0) })
    }

    @Test func previewAndMoviePassedToGIFExportRedactAtSourceTimeAfterCutsAndSpeedChanges() async throws {
        let source = try await Self.twoColorMovie()
        defer { try? FileManager.default.removeItem(at: source) }
        let project = StudioProject(padding: 0, cornerRadius: 0, shadow: 0, cuts: [0...0.2],
                                    speeds: [.init(start: 0.2, end: 0.6, rate: 2)], showsCursor: false,
                                    redactions: [.init(start: 0.4, end: 0.6, rect: CGRect(x: 0.1, y: 0.2, width: 0.25, height: 0.6))])
        let renderer = StudioRenderer(telemetry: .init(width: 320, height: 200, pixelsPerPoint: 1), project: project,
                                      duration: 1, recordingSize: CGSize(width: 320, height: 200), background: nil)
        let composition = try await StudioComposition.make(source: AVURLAsset(url: source), renderer: renderer, cuts: project.cuts, speeds: project.speeds)
        func verify(movie: URL?) async throws {
            let masked = try await Self.redactionFrame(composition: composition, movie: movie, time: 0.15)
            let clear = try await Self.redactionFrame(composition: composition, movie: movie, time: 0.3)
            #expect(try Self.gray(of: masked, x: 80, y: 100) < 5)
            #expect(try Self.gray(of: clear, x: 80, y: 100) > 90)
            #expect(try studioRGB(of: masked, x: 240, y: 100)[0] > 200)
        }
        try await verify(movie: nil)
        try await StudioExporter.withMovie(current: nil, composition: { composition }, progress: { _ in }) { movie, _ in
            try await verify(movie: movie)
        }
    }

    @Test func bothSourcesAreRedactedBeforeDissolveInPreviewMovieAndDecodedGIF() async throws {
        let primary = try await Self.twoColorMovie()
        defer { try? FileManager.default.removeItem(at: primary) }
        let imported = try await Self.twoColorMovie(width: 160, height: 320)
        let movie = primary.deletingPathExtension().appendingPathExtension("mp4")
        let gif = primary.deletingPathExtension().appendingPathExtension("gif")
        defer { for file in [imported, movie, gif] { try? FileManager.default.removeItem(at: file) } }
        let clipName = imported.lastPathComponent
        let rect = CGRect(x: 0.1, y: 0.2, width: 0.25, height: 0.6)
        let project = StudioProject(
            padding: 0, cornerRadius: 0, shadow: 0, framesPerSecond: 30, showsCursor: false,
            redactions: [
                .init(start: 0.7, end: 1, rect: rect),
                .init(start: 0, end: 0.4, rect: rect, mediaAsset: clipName)
            ],
            clips: [
                .init(sourceStart: 0.5, sourceEnd: 1),
                .init(mediaAsset: clipName, sourceStart: 0, sourceEnd: 0.8, speed: 2, transitionIn: .crossfade, transitionDuration: 0.15)
            ]
        )
        let renderer = StudioRenderer(telemetry: .init(width: 320, height: 200, pixelsPerPoint: 1), project: project,
                                      duration: 1, recordingSize: CGSize(width: 320, height: 200), background: nil)
        let composition: StudioComposition
        do {
            composition = try await StudioComposition.make(
                source: AVURLAsset(url: primary), renderer: renderer, cuts: [], clips: project.clips,
                mediaFolder: primary.deletingLastPathComponent()
            )
        } catch { Issue.record(error, "Composition setup"); return }
        #expect(composition.externalSizes[clipName] == CGSize(width: 160, height: 320))
        do { _ = try await StudioExporter.export(composition, to: movie) }
        catch { Issue.record(error, "Movie export"); return }
        do { _ = try await GIFMaker.make(from: movie, to: gif, options: .init(framesPerSecond: 20)) }
        catch { Issue.record(error, "GIF conversion"); return }
        let images = try #require(CGImageSourceCreateWithURL(gif as CFURL, nil))
        // The blend spans 0.35 to 0.5. At 0.4 its source times are 0.9 and 0.1.
        for (time, covered) in [(0.1, false), (0.3, true), (0.4, true), (0.5, true), (0.7, false)] {
            for file in [nil, movie, gif] {
                let sample: CGImage
                do {
                    if file == gif {
                        sample = try Self.gifFrame(images, at: time)
                    } else {
                        sample = try await Self.redactionFrame(composition: composition, movie: file, time: time)
                    }
                } catch {
                    Issue.record(error, "Failed to read \(file?.pathExtension ?? "preview") at \(time) s")
                    continue
                }
                let gray = try Self.gray(of: sample, x: 80, y: 100)
                #expect(covered ? gray < 12 : gray > 80, "At \(time) s, gray = \(gray)")
                #expect(try studioRGB(of: sample, x: 240, y: 100)[0] > 190)
            }
        }
    }

    private static func gifFrame(_ images: CGImageSource, at time: Double) throws -> CGImage {
        var elapsed = 0.0
        for index in 0..<CGImageSourceGetCount(images) {
            let properties = CGImageSourceCopyPropertiesAtIndex(images, index, nil) as? [CFString: Any]
            let gif = try #require(properties?[kCGImagePropertyGIFDictionary] as? [CFString: Any])
            elapsed += try #require((gif[kCGImagePropertyGIFUnclampedDelayTime] ?? gif[kCGImagePropertyGIFDelayTime]) as? Double)
            if time < elapsed - 1e-6 { return try #require(CGImageSourceCreateImageAtIndex(images, index, nil)) }
        }
        throw StudioError.noVideo
    }

    @concurrent private static func redactionFrame(composition: StudioComposition, movie: URL?, time: Double) async throws -> CGImage {
        let frames: AVAssetImageGenerator
        if let movie {
            frames = AVAssetImageGenerator(asset: AVURLAsset(url: movie))
        } else {
            frames = AVAssetImageGenerator(asset: composition.asset)
            frames.videoComposition = composition.videoComposition
        }
        return try await StudioTestMedia.exactFrame(frames, at: time)
    }

    @Test func aGIFOfAnExportedProjectReadsTheMovieInTheHistoryAndLeavesIt() async throws {
        let current = try await Self.movie(seconds: 1)
        defer { try? FileManager.default.removeItem(at: current) }
        var exported = false
        var read: URL?
        try await StudioExporter.withMovie(current: current, composition: {
            exported = true
            throw StudioError.noVideo
        }, progress: { _ in }) { movie, _ in read = movie }
        #expect(read == current && !exported)
        #expect(FileManager.default.fileExists(atPath: current.path(percentEncoded: false)))
    }

    private static func uncutMovie(_ source: URL, duration: Double) async throws -> StudioComposition {
        let renderer = StudioRenderer(
            telemetry: telemetry(), project: StudioProject(), duration: duration, recordingSize: CGSize(width: 320, height: 200), background: nil
        )
        return try await StudioComposition.make(source: AVURLAsset(url: source), renderer: renderer, cuts: [])
    }

    @Test func aGIFThatFailsLeavesNoMovieBehind() async throws {
        let source = try await Self.movie(seconds: 1)
        defer { try? FileManager.default.removeItem(at: source) }
        let composition = try await Self.uncutMovie(source, duration: 1)
        var read: URL?
        await #expect(throws: CancellationError.self) {
            try await StudioExporter.withMovie(current: nil, composition: { composition }, progress: { _ in }) { movie, _ in
                read = movie
                throw CancellationError()
            }
        }
        let movie = try #require(read)
        #expect(!FileManager.default.fileExists(atPath: movie.path(percentEncoded: false)))
    }

    @Test func aGIFCancelledWhileItIsMadeLeavesNoMovieBehind() async throws {
        let source = try await Self.movie(seconds: 1)
        defer { try? FileManager.default.removeItem(at: source) }
        let composition = try await Self.uncutMovie(source, duration: 1)
        let read = MovieRead()
        // As when the window closes while the GIF is being made of the exported movie.
        try await Self.cancelAtBoundary { arrive in
            try await StudioExporter.withMovie(current: nil, composition: { composition }, progress: { _ in }) { movie, _ in
                read.url = movie
                await arrive()
                try Task.checkCancellation()
            }
        }
        let movie = try #require(read.url)
        #expect(!FileManager.default.fileExists(atPath: movie.path(percentEncoded: false)))
    }

    @Test func cancellingAfterPackagingRemovesTheMovieAndAllowsRetry() async throws {
        let source = try await Self.movie(seconds: 1)
        let output = FileManager.default.temporaryDirectory.appending(path: "OMSStudioCancel-\(UUID()).mp4")
        defer { [source, output].forEach { try? FileManager.default.removeItem(at: $0) } }
        let composition = try await Self.uncutMovie(source, duration: 1)
        try await Self.cancelAtBoundary { arrive in
            _ = try await StudioExporter.export(composition, to: output, finishing: arrive)
        }
        try #require(!FileManager.default.fileExists(atPath: output.path))
        let retried = try await StudioExporter.export(composition, to: output)
        #expect(retried.byteCount > 0)
    }

    @Test func cancellingWhilePumpingStopsAndCleansUp() async throws {
        let source = try await Self.movie(seconds: 3)
        let output = FileManager.default.temporaryDirectory.appending(path: "OMSStudioCancelPump-\(UUID()).mp4")
        defer { [source, output].forEach { try? FileManager.default.removeItem(at: $0) } }
        let composition = try await Self.uncutMovie(source, duration: 3)
        try await StudioExportCancellation.check(composition, to: output) { _ in true }
        #expect(!FileManager.default.fileExists(atPath: output.path))
    }

    @Test func compositionHonorsProjectFramesPerSecondAndOutputMaxSide() async throws {
        let source = try await Self.movie(seconds: 1)
        defer { try? FileManager.default.removeItem(at: source) }
        var project = StudioProject(
            background: .color(red: 1, green: 1, blue: 1), padding: 0, outputMaxSide: 160, framesPerSecond: 30
        )
        project.shadow = 0
        let renderer = StudioRenderer(
            telemetry: Self.telemetry(), project: project, duration: 1, recordingSize: CGSize(width: 320, height: 200), background: nil
        )
        #expect(renderer.layout.canvas == CGSize(width: 160, height: 100))
        let composition = try await StudioComposition.make(source: AVURLAsset(url: source), renderer: renderer, cuts: [])
        #expect(composition.videoComposition.frameDuration == CMTime(value: 1, timescale: 30))
        #expect(composition.videoComposition.renderSize == CGSize(width: 160, height: 100))
    }

    private static func gray(of image: CGImage, x: Int, y: Int) throws -> Double {
        try studioRGB(of: image, x: x, y: y)[1]
    }
}

extension StudioExportTests {
    private enum BoundaryFailure: Error { case timedOut, neverArrived, ignoredCancellation }

    /// A setup failure and arrival must wake the same waiter. On every exit also release a child
    /// that reached the callback while the timeout or parent cancellation was being handled.
    private static func cancelAtBoundary(
        timeout: Duration = .seconds(30),
        _ operation: @escaping @MainActor (@escaping @Sendable () async -> Void) async throws -> Void
    ) async throws {
        let events = AsyncThrowingStream<Void, Error>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        let child = Task {
            do {
                try await operation {
                    events.continuation.yield()
                    var gate = release.stream.makeAsyncIterator()
                    _ = await gate.next()
                }
                events.continuation.finish()
            } catch {
                events.continuation.finish(throwing: error)
            }
        }
        let timer = Task {
            try await Task.sleep(for: timeout)
            events.continuation.finish(throwing: BoundaryFailure.timedOut)
        }
        defer {
            child.cancel()
            timer.cancel()
            release.continuation.finish()
            events.continuation.finish()
        }
        var iterator = events.stream.makeAsyncIterator()
        guard try await iterator.next() != nil else {
            try Task.checkCancellation()
            throw BoundaryFailure.neverArrived
        }
        child.cancel()
        release.continuation.finish()
        do {
            _ = try await iterator.next()
            throw BoundaryFailure.ignoredCancellation
        } catch is CancellationError {
            try Task.checkCancellation()
        }
    }

    @Test func exportFailureBeforeTheCallbackWakesTheCancellingTest() async {
        await #expect(throws: StudioError.noVideo) {
            try await Self.cancelAtBoundary { arrive in
                try await StudioExporter.withMovie(current: nil, composition: { throw StudioError.noVideo }, progress: { _ in }) { _, _ in
                    await arrive()
                }
            }
        }
        await #expect(throws: BoundaryFailure.neverArrived) {
            try await Self.cancelAtBoundary { _ in }
        }
        let blocked = AsyncStream<Void>.makeStream()
        defer { blocked.continuation.finish() }
        await #expect(throws: BoundaryFailure.timedOut) {
            try await Self.cancelAtBoundary(timeout: .zero) { _ in
                var iterator = blocked.stream.makeAsyncIterator()
                _ = await iterator.next()
            }
        }
    }
}

/// The movie a GIF was made from, told from the task making it.
nonisolated private final class MovieRead: @unchecked Sendable {
    private let lock = NSLock()
    private var read: URL?

    var url: URL? {
        get { lock.withLock { read } }
        set { lock.withLock { read = newValue } }
    }
}

/// Cancels from the export's progress handler, even if it fires before the task handle is installed.
nonisolated final class StudioExportCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var task: Task<StudioExporter.Movie, Error>?
    private var cancelled = false

    @MainActor
    static func check(
        _ composition: StudioComposition, to destination: URL, when shouldCancel: @escaping @Sendable (Double) -> Bool
    ) async throws {
        let cancellation = StudioExportCancellation()
        let export = Task {
            try await StudioExporter.export(composition, to: destination, progress: { fraction in
                if shouldCancel(fraction) { cancellation.cancel() }
            })
        }
        cancellation.set(export)
        defer { export.cancel() }
        let stopped = await StudioTestMedia.within(.seconds(30)) { await export.result }
        let result = try #require(stopped, "Export did not stop within 30 seconds")
        try #require(throws: CancellationError.self) { try result.get() }
    }

    private func set(_ task: Task<StudioExporter.Movie, Error>) {
        let cancelNow = lock.withLock {
            self.task = task
            return cancelled
        }
        if cancelNow { task.cancel() }
    }

    private func cancel() {
        let running = lock.withLock {
            cancelled = true
            return task
        }
        running?.cancel()
    }
}

extension StudioExportTests {
    @MainActor
    @Test func minimumTrimRetainsOnlyTheChosenFramesInPreviewAndExportAfterReopening() async throws {
        let source = try await Self.movie(seconds: 4)
        let folder = FileManager.default.temporaryDirectory.appending(path: "OMSStudioTrim-\(UUID())")
        defer { for file in [source, folder] { try? FileManager.default.removeItem(at: file) } }
        func document(_ project: StudioProject) -> StudioDocument {
            StudioDocument(
                source: source, telemetry: Self.telemetry(), project: project, duration: 4,
                recordingSize: CGSize(width: 320, height: 200), folder: folder, hasBeenExported: false, background: { _, _ in nil }
            )
        }
        let doc = document(.init(padding: 0, cornerRadius: 0, shadow: 0, showsCursor: false))
        defer { doc.releasePreview() }
        let tail = try #require(doc.splitAt(2))
        doc.deleteClip(try #require(doc.project.clips.first?.id))
        doc.trimEnd(to: 0)
        try await doc.flushSave()
        let data = try Data(contentsOf: folder.appending(path: StudioFiles.project))
        let reopened = document(try JSONDecoder().decode(StudioProject.self, from: data))
        defer { reopened.releasePreview() }
        #expect(reopened.project.clips.map(\.id) == [tail])
        await reopened.makeComposition()
        let preview = try #require(reopened.composition)
        let export = try await reopened.makeExportComposition()
        for composition in [preview, export] {
            #expect(abs(composition.duration - 0.05) < 1e-6)
            #expect(composition.segments.map(\.sourceStart) == [2])
        }
        let output = folder.appending(path: "trim.mp4")
        _ = try await StudioExporter.export(export, to: output)
        for movie in [nil, output] {
            let frame = try await Self.redactionFrame(composition: preview, movie: movie, time: 0)
            // The discarded first second is gray 60. The retained third second is gray 140.
            #expect(try Self.gray(of: frame, x: 160, y: 100) > 110)
        }
    }

    @MainActor
    @Test func appendingVideoPreservesCutsSpeedAndPausedSourceTime() async throws {
        let source = try await Self.movie(seconds: 4)
        let folder = FileManager.default.temporaryDirectory.appending(path: "OMSStudioAppend-\(UUID())")
        defer { for file in [source, folder] { try? FileManager.default.removeItem(at: file) } }
        let doc = StudioDocument(
            source: source, telemetry: Self.telemetry(),
            project: .init(cuts: [0...1], speeds: [.init(start: 1, end: 2, rate: 2)]), duration: 4,
            recordingSize: CGSize(width: 320, height: 200), folder: folder, hasBeenExported: false, background: { _, _ in nil }
        )
        defer { doc.releasePreview() }
        doc.time = 3
        let imported = try await doc.appendVideoClip(from: source)
        #expect(doc.time == 1.5 && doc.shownPrimaryTime == 3)
        #expect(doc.selectedClip == imported && doc.project.clips.map(\.sourceStart) == [1, 2, 0])
        #expect(doc.project.clips.map(\.speed) == [2, 1, 1])
        let composition = try await doc.makeExportComposition()
        #expect(abs(composition.duration - (2.5 + 4 - 0.4)) < 1e-6)
        #expect(StudioComposition.sourceTime(doc.time, in: composition.segments) == 3)
        try await doc.flushSave()
    }
}
