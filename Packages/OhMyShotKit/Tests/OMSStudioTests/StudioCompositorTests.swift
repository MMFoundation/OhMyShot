import AppKit
import AVFoundation
import CoreImage
import Foundation
import OMSCore
import QuartzCore
import Testing
@testable import OMSStudio
@testable import OMSRecording

extension StudioExportTests {
    /// The compositor draws a few frames at once and hands back the last one where nothing changed: neither may
    /// change a pixel of what it draws. Nested in the export tests to run one at a time with them: encoder sessions
    /// at once change what each makes, and those tests count the bytes made.
    @Suite
    struct StudioCompositorTests {
        /// Six seconds of 320 × 200 made as ScreenRecorder makes them, a frame only when the picture changed:
        /// one frame held for the first two seconds, a bar moving across the next 0.6 s at 30 fps, then held again.
        private static func movie() async throws -> URL {
            let frames = [0] + Array(60..<78)
            return try await StudioTestMedia.movie(
                width: 320, height: 200, frames: frames, settings: [AVVideoCompressionPropertiesKey: [AVVideoQualityKey: 1.0]],
                end: CMTime(value: 6, timescale: 1)
            ) { frame, base, row in
                // A gray page, a light bar 20 pixels wide where it has moved to.
                let bar = 20 + max(0, frame - 60) * 14
                for y in 0..<200 {
                    memset(base + y * row, 90, row)
                    if y >= 60, y < 140 { memset(base + y * row + bar * 4, 230, 80) }
                }
            }
        }

        /// The pointer rests, moves while the bar does, clicking on the way, and rests again; two keys are typed
        /// over the still page, so their caption stands at full opacity while nothing else changes.
        private static func telemetry() -> StudioTelemetry {
            func pointer(at time: Double) -> (x: Double, y: Double) {
                let u = min(max((time - 2) / 0.6, 0), 1)
                return (40 + 80 * u, 50 - 10 * u)
            }
            let arrow = NSCursor.arrow
            return StudioTelemetry(
                width: 160, height: 100, pixelsPerPoint: 2,
                samples: stride(from: 0.0, through: 6, by: 1.0 / 60).map { time in
                    let place = pointer(at: time)
                    return .init(time: time, x: place.x, y: place.y, cursor: 0)
                },
                cursors: [.init(
                    png: TelemetryRecorder.png(of: arrow.image, scale: 4) ?? Data(), scale: 4, width: arrow.image.size.width,
                    height: arrow.image.size.height, hotSpotX: arrow.hotSpot.x, hotSpotY: arrow.hotSpot.y
                )],
                clicks: [.init(time: 2.3, x: pointer(at: 2.3).x, y: pointer(at: 2.3).y, button: .primary)],
                keys: [
                    .init(time: 4.6, keyCode: 0, modifiers: 0, characters: "a", keyCharacters: "a", isRepeat: false),
                    .init(time: 4.7, keyCode: 11, modifiers: 0, characters: "b", keyCharacters: "b", isRepeat: false),
                ],
                keystrokeMode: .all
            )
        }

        /// The default look, zoomed in and out over the first still stretch.
        private static func project() -> StudioProject {
            StudioProject(zooms: [.init(start: 0.2, end: 1.8, scale: 2, isAutomatic: false)])
        }

        private static func composition(of source: URL, reusesFrames: Bool) async throws -> StudioComposition {
            let renderer = StudioRenderer(
                telemetry: telemetry(), project: project(), duration: 6, recordingSize: CGSize(width: 320, height: 200), background: nil
            )
            return try await StudioComposition.make(source: AVURLAsset(url: source), renderer: renderer, cuts: [], reusesFrames: reusesFrames)
        }

        /// Each frame the composition's compositor makes, read without encoding: its time and both planes' rows,
        /// without their padding.
        private static func composedFrames(_ composition: StudioComposition) async throws -> [(time: CMTime, bytes: Data)] {
            let reader = try AVAssetReader(asset: composition.asset)
            let output = AVAssetReaderVideoCompositionOutput(videoTracks: try await composition.asset.loadTracks(withMediaType: .video), videoSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            ])
            output.videoComposition = composition.videoComposition
            reader.add(output)
            try #require(reader.startReading())
            var frames: [(time: CMTime, bytes: Data)] = []
            while let sample = output.copyNextSampleBuffer() {
                guard let buffer = CMSampleBufferGetImageBuffer(sample) else { continue }
                frames.append((sample.presentationTimeStamp, try bytes(of: buffer)))
            }
            try #require(reader.status == .completed, "\(String(describing: reader.error))")
            return frames
        }

        /// A frame's planes, row by row, without their padding.
        private static func bytes(of buffer: CVPixelBuffer) throws -> Data {
            guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { throw StudioError.renderFailed }
            defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
            var data = Data()
            let planes = CVPixelBufferGetPlaneCount(buffer)
            for plane in 0..<max(planes, 1) {
                guard let base = planes > 0 ? CVPixelBufferGetBaseAddressOfPlane(buffer, plane) : CVPixelBufferGetBaseAddress(buffer) else {
                    throw StudioError.renderFailed
                }
                let row = planes > 0 ? CVPixelBufferGetBytesPerRowOfPlane(buffer, plane) : CVPixelBufferGetBytesPerRow(buffer)
                let height = planes > 0 ? CVPixelBufferGetHeightOfPlane(buffer, plane) : CVPixelBufferGetHeight(buffer)
                let used = planes > 0 ? CVPixelBufferGetWidthOfPlane(buffer, plane) * (plane == 0 ? 1 : 2) : CVPixelBufferGetWidth(buffer) * 4
                guard used > 0, used <= row, height > 0 else { throw StudioError.renderFailed }
                for y in 0..<height { data.append((base + y * row).assumingMemoryBound(to: UInt8.self), count: used) }
            }
            return data
        }

        @Test(arguments: [false, true])
        func aFreezeUsesOneInputSampleEvenWhenExportingAtHalfTheFrameRate(cameraOnly: Bool) async throws {
            let url = try await StudioTestMedia.movie(
                width: 160, height: 80, frames: 0..<120,
                time: { CMTime(value: CMTimeValue($0), timescale: 60) }, end: CMTime(value: 2, timescale: 1)
            ) { index, base, row in
                memset(base, index.isMultiple(of: 2) ? 35 : 220, row * 80)
            }
            defer { try? FileManager.default.removeItem(at: url) }
            let camera = StudioProject.Camera(mirrored: false, layout: cameraOnly ? .cameraOnly : .screenOnly)
            let project = StudioProject(
                padding: 0, cornerRadius: 0, shadow: 0, camera: camera, framesPerSecond: 30, showsCursor: false,
                freezeFrames: [.init(at: 1, duration: 1), .init(at: 2, duration: 1)]
            )
            let renderer = StudioRenderer(
                telemetry: .init(width: 160, height: 80, pixelsPerPoint: 1, camera: cameraOnly ? .init(start: 0, bubble: camera) : nil),
                project: project, duration: 2, recordingSize: CGSize(width: 160, height: 80), background: nil
            )
            let composition = try await StudioComposition.make(
                source: AVURLAsset(url: url), renderer: renderer, cuts: [],
                camera: cameraOnly ? .init(asset: AVURLAsset(url: url), start: 0) : nil, freezeFrames: project.freezeFrames
            )
            let frames = try await Self.composedFrames(composition)
            for (start, bright) in [(1.0, false), (3.0, true)] {
                let held = frames.filter { (start..<(start + 1)).contains($0.time.seconds) }
                try #require(held.count == 30)
                let luma = held.map { $0.bytes[40 * 160 + 80] }
                #expect(luma.allSatisfy { bright ? $0 > 160 : $0 < 80 })
            }
        }

        @Test(arguments: [(0.0, 1.3, 1.0), (0.1 + 0.2, 1.3, 1.0), (0.30008, 1.3, 1.0),
                          (0.0, 28.0 / 30, 3.0), (0.0, 25.0 / 30, 3.0)])
        func theFirstFrameAfterAFractionalCutUsesTheIncomingClipsMask(start: Double, end: Double, speed: Double) async throws {
            let primary = try await StudioTestMedia.movie(width: 160, height: 80, frames: 0..<60) { _, base, row in
                memset(base, 0, row * 80)
            }
            defer { try? FileManager.default.removeItem(at: primary) }
            let other = try await StudioTestMedia.movie(width: 160, height: 80, frames: 0..<60) { _, base, row in
                memset(base, 255, row * 80)
            }
            defer { try? FileManager.default.removeItem(at: other) }
            let name = other.lastPathComponent
            // The second clip starts at 0.1 movie seconds. At 3× its mask starts six frames later.
            let maskStart = speed == 1 ? start : 0.6
            let firstProtectedFrame: CMTimeValue = speed == 1 ? 3 : 9
            let project = StudioProject(
                padding: 0, cornerRadius: 0, shadow: 0, framesPerSecond: 30, showsCursor: false,
                redactions: [.init(start: maskStart, end: end, rect: CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5), mediaAsset: name)],
                clips: [.init(sourceStart: 1, sourceEnd: 1.1), .init(mediaAsset: name, sourceStart: start, sourceEnd: end, speed: speed)]
            )
            let renderer = StudioRenderer(
                telemetry: .init(width: 160, height: 80, pixelsPerPoint: 1), project: project, duration: 2,
                recordingSize: CGSize(width: 160, height: 80), background: nil
            )
            let composition = try await StudioComposition.make(
                source: AVURLAsset(url: primary), renderer: renderer, cuts: [], clips: project.clips,
                mediaFolder: primary.deletingLastPathComponent()
            )
            let frames = try await Self.composedFrames(composition)
            let cut = try #require(frames.first { $0.time == CMTime(value: firstProtectedFrame, timescale: 30) })
            if speed != 1 {
                let before = try #require(frames.first { $0.time == CMTime(value: firstProtectedFrame - 1, timescale: 30) })
                #expect(before.bytes[40 * 160 + 80] > 180)
            }
            #expect(cut.bytes[40 * 160 + 10] > 180)
            #expect(cut.bytes[40 * 160 + 80] < 24)
        }

        @Test(arguments: [0.3, 0.3005])
        func aMaskCoversTheWholeFreezeEvenAfterItsOriginalEnd(start: Double) async throws {
            let source = try await Self.movie()
            defer { try? FileManager.default.removeItem(at: source) }
            let project = StudioProject(
                padding: 0, cornerRadius: 0, shadow: 0, framesPerSecond: 10, showsCursor: false,
                redactions: [.init(start: start, end: 0.5, rect: CGRect(x: 0.1, y: 0.2, width: 0.4, height: 0.6))],
                freezeFrames: [.init(at: start, duration: 1.0)]
            )
            let renderer = StudioRenderer(
                telemetry: .init(width: 320, height: 200, pixelsPerPoint: 1), project: project,
                duration: 6, recordingSize: CGSize(width: 320, height: 200), background: nil
            )
            let composition = try await StudioComposition.make(
                source: AVURLAsset(url: source), renderer: renderer, cuts: [], freezeFrames: project.freezeFrames
            )
            let frames = try await Self.composedFrames(composition)
            let held = frames.filter { $0.time.seconds > start && $0.time.seconds < start + 1 }
            let sampleIndex = 100 * 320 + 80
            try #require(!held.isEmpty && held.allSatisfy { $0.bytes.indices.contains(sampleIndex) })
            #expect(held.allSatisfy { $0.bytes[sampleIndex] < 22 })
            let later = try #require(frames.first { $0.time.seconds > 1.6 })
            try #require(later.bytes.indices.contains(sampleIndex))
            #expect(later.bytes[sampleIndex] > 60)
        }

        @Test func framesHandedBackAreTheOnesThatWouldBeDrawn() async throws {
            let source = try await Self.movie()
            defer { try? FileManager.default.removeItem(at: source) }
            let reusing = try await Self.composition(of: source, reusesFrames: true)
            let drawing = try await Self.composition(of: source, reusesFrames: false)
            let handedBack = try await Self.composedFrames(reusing)
            let drawn = try await Self.composedFrames(drawing)

            #expect(handedBack.count == 360 && drawn.count == 360, "\(handedBack.count), \(drawn.count) frames")
            let different = zip(handedBack, drawn).enumerated().filter { $0.element.0.time != $0.element.1.time || $0.element.0.bytes != $0.element.1.bytes }
            #expect(different.isEmpty, "frames \(different.map(\.offset)) differ")
            // Frames were handed back (before the zoom, in its hold, the still page under the caption once the cursor
            // has settled: 70 of them when this was written), and none where reuse is off.
            let counts = reusing.frameCounts
            #expect(counts.reused >= 30 && counts.drawn + counts.reused == 360, "\(counts)")
            #expect(drawing.frameCounts.reused == 0 && drawing.frameCounts.drawn == 360, "\(drawing.frameCounts)")
            print("StudioCompositorTests: \(counts.reused) of 360 frames handed back, \(counts.mostInFlight) at once at most")
        }

        @Test func anExportKeepsSingleRepeatsAndShortensOnlyTheLongHolds() async throws {
            // Two runs of 30 fps motion, each followed by a still hold of 72 output ticks.
            // A 60 fps export should have a regular cadence while moving, including after the first hold.
            let ticks = Array(stride(from: 0, through: 48, by: 2)) + Array(stride(from: 120, through: 168, by: 2))
            let source = try await StudioTestMedia.movie(
                width: 320, height: 200, frames: ticks,
                time: { CMTime(value: CMTimeValue($0), timescale: 60) }, end: CMTime(value: 4, timescale: 1)
            ) { tick, base, row in
                memset(base, Int32(40 + tick), row * 200)
            }
            let output = FileManager.default.temporaryDirectory.appending(path: "OMSStudioCadence-\(UUID()).mp4")
            defer { [source, output].forEach { try? FileManager.default.removeItem(at: $0) } }
            let renderer = StudioRenderer(
                telemetry: .init(width: 160, height: 100, pixelsPerPoint: 2),
                project: .init(framesPerSecond: 60, showsCursor: false), duration: 4,
                recordingSize: CGSize(width: 320, height: 200), background: nil
            )
            let composition = try await StudioComposition.make(source: AVURLAsset(url: source), renderer: renderer, cuts: [])
            _ = try await StudioExporter.export(composition, to: output)
            let movie = AVURLAsset(url: output)
            let track = try #require(try await movie.loadTracks(withMediaType: .video).first)
            let reader = try AVAssetReader(asset: movie)
            let packets = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            reader.add(packets)
            try #require(reader.startReading())
            var encoded: [Int] = []
            while let packet = packets.copyNextSampleBuffer() {
                guard packet.numSamples > 0 else { continue } // Ignore AVAssetReader's empty boundary markers.
                let time = packet.presentationTimeStamp.convertScale(60, method: .roundHalfAwayFromZero)
                try #require(time.isNumeric)
                encoded.append(Int(time.value))
            }
            try #require(reader.status == .completed)
            #expect(encoded.filter { $0 < 48 } == Array(0..<48))
            #expect(encoded.filter { (120..<168).contains($0) } == Array(120..<168))
            for start in [48, 168] {
                let hold = encoded.filter { (start..<(start + 72)).contains($0) }
                #expect(hold.first == start && hold.count < 72)
            }
            #expect(encoded.last == 239)
            #expect(abs(try await track.load(.timeRange).end.seconds - 4) < 0.001)
        }

        @Test func aMovieExportedWithFramesHandedBackShowsWhatOneWithEveryFrameShows() async throws {
            let source = try await Self.movie()
            let outputs = (0..<2).map { _ in FileManager.default.temporaryDirectory.appending(path: "OMSStudioCompositor-\(UUID().uuidString).mp4") }
            defer { ([source] + outputs).forEach { try? FileManager.default.removeItem(at: $0) } }
            let reusing = try await Self.composition(of: source, reusesFrames: true)
            let drawing = try await Self.composition(of: source, reusesFrames: false)
            _ = try await StudioExporter.export(reusing, to: outputs[0])
            _ = try await StudioExporter.export(drawing, to: outputs[1])
            let reused = reusing.frameCounts.reused
            #expect(reused > 0)

            /// Every frame of the movie, decoded as a player decodes it, in RGB.
            func decoded(_ url: URL) async throws -> [(time: CMTime, bytes: Data)] {
                let asset = AVURLAsset(url: url)
                let reader = try AVAssetReader(asset: asset)
                let output = AVAssetReaderTrackOutput(track: try #require(try await asset.loadTracks(withMediaType: .video).first), outputSettings: [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                ])
                reader.add(output)
                try #require(reader.startReading())
                var frames: [(time: CMTime, bytes: Data)] = []
                while let sample = output.copyNextSampleBuffer() {
                    guard let buffer = CMSampleBufferGetImageBuffer(sample) else { continue }
                    frames.append((sample.presentationTimeStamp, try Self.bytes(of: buffer)))
                }
                try #require(reader.status == .completed, "\(String(describing: reader.error))")
                return frames
            }
            let held = try await decoded(outputs[0])
            let every = try await decoded(outputs[1])
            // A long hold saves frames while the first repeat and the final picture keep their timestamps.
            try #require(every.count == 360 && !held.isEmpty && held.count < 360 && held.count >= 360 - reused, "\(held.count) and \(every.count) frames, \(reused) handed back")
            #expect(held.first?.time == every.first?.time && held.last?.time == every.last?.time, "\(String(describing: held.last?.time.seconds))")
            for url in outputs {
                let asset = AVURLAsset(url: url)
                let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
                let length = try await asset.load(.duration).seconds, videoEnd = try await track.load(.timeRange).end.seconds
                #expect(abs(length - 6) < 0.02 && abs(videoEnd - 6) < 0.02, "\(url.lastPathComponent): \(length) s, video to \(videoEnd) s")
            }

            // At every time, the frame showing then (the last one at or before it) is the same picture. The encoder
            // may encode the same pixels a little differently when other encoder sessions run (Docs/perf.md, "Studio
            // movie quality"), so to within a trace of compression.
            var shown = 0, same = 0
            var worst = 0.0
            for (index, frame) in every.enumerated() {
                while shown + 1 < held.count, held[shown + 1].time <= frame.time { shown += 1 }
                let showing = held[shown]
                if showing.bytes == frame.bytes {
                    same += 1
                    continue
                }
                let difference = zip(showing.bytes, frame.bytes).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
                let mean = Double(difference) / Double(frame.bytes.count)
                worst = max(worst, mean)
                #expect(showing.bytes.count == frame.bytes.count && mean < 1.5, "at \(frame.time.seconds) s (frame \(index)): mean difference \(mean)")
            }

            // Seeking into a held frame finds it: in the zoom's hold, and in the still end.
            func picture(_ url: URL, at seconds: Double) async throws -> CGImage {
                try await StudioTestMedia.exactFrame(AVAssetImageGenerator(asset: AVURLAsset(url: url)), at: seconds)
            }
            for seconds in [1.0, 1.95, 5.5, 5.99] {
                let a = try Self.rgba(try await picture(outputs[0], at: seconds)), b = try Self.rgba(try await picture(outputs[1], at: seconds))
                let mean = Double(zip(a, b).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }) / Double(max(a.count, 1))
                #expect(a.count == b.count && mean < 1.5, "at \(seconds) s: mean difference \(mean)")
            }
            print("StudioCompositorTests: \(held.count) of \(every.count) frames encoded, \(same) shown exactly the same, worst mean difference \(worst)")
        }

        /// A picture's pixels, as sRGB bytes.
        private static func rgba(_ image: CGImage) throws -> [UInt8] {
            var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
            let sRGB = try #require(CGColorSpace(name: CGColorSpace.sRGB))
            try bytes.withUnsafeMutableBytes { storage in
                let context = try #require(CGContext(
                    data: storage.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                    bytesPerRow: image.width * 4, space: sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ))
                context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            }
            return bytes
        }

        @Test func drawingWithoutWaitingDrawsWhatRenderingDrew() throws {
            // Frames with all there is on them: the zoom moving (several exposures) and holding, the cursor and the
            // click's effect, the caption.
            let renderer = StudioRenderer(
                telemetry: Self.telemetry(), project: Self.project(), duration: 6, recordingSize: CGSize(width: 320, height: 200), background: nil
            )
            let source = CIImage(color: CIColor(red: 0.35, green: 0.4, blue: 0.5)).cropped(to: CGRect(x: 0, y: 0, width: 320, height: 200))
            let canvas = renderer.layout.canvas
            func buffer() throws -> CVPixelBuffer {
                var made: CVPixelBuffer?
                CVPixelBufferCreate(nil, Int(canvas.width), Int(canvas.height), kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, [
                    kCVPixelBufferMetalCompatibilityKey: true, kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
                ] as CFDictionary, &made)
                let buffer = try #require(made)
                // Tagged as the composition tags the movie's frames.
                CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
                CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
                CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
                return buffer
            }
            for time in [0.1, 0.35, 1.0, 2.35, 4.8] {
                let image = renderer.image(source: source, at: time)
                let rendered = try buffer(), drawn = try buffer()
                let space = try #require(CVBufferCopyAttachments(rendered, .shouldPropagate).flatMap { CVImageBufferCreateColorSpaceFromAttachments($0)?.takeRetainedValue() })
                StudioCompositor.context.render(image, to: rendered, bounds: CGRect(origin: .zero, size: canvas), colorSpace: space)
                _ = try StudioCompositor.startDrawing(image, into: drawn, canvas: canvas, colorSpace: space).waitUntilCompleted()
                #expect(try Self.bytes(of: rendered) == Self.bytes(of: drawn), "at \(time) s")
            }
        }

        @Test func cancellingFinishesEveryFrameAskedFor() async throws {
            let source = try await Self.movie()
            defer { try? FileManager.default.removeItem(at: source) }
            let composition = try await Self.composition(of: source, reusesFrames: true)
            let reader = try AVAssetReader(asset: composition.asset)
            let output = AVAssetReaderVideoCompositionOutput(videoTracks: try await composition.asset.loadTracks(withMediaType: .video), videoSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            ])
            output.videoComposition = composition.videoComposition
            reader.add(output)
            try #require(reader.startReading())
            defer { if reader.status == .reading { reader.cancelReading() } }
            for _ in 0..<20 { _ = output.copyNextSampleBuffer() }
            let compositor = try #require(output.customVideoCompositor as? StudioCompositor)
            // Cancelling while frames are on their way finishes each, and returns. (AVFoundation cancels too, from
            // its own threads: when reading starts and stops, and when a player seeks.)
            let cancelledBefore = compositor.cancelCount
            let returned = await StudioTestMedia.within(.seconds(10)) {
                compositor.cancelAllPendingVideoCompositionRequests()
                return true
            }
            try #require(returned == true && compositor.cancelCount > cancelledBefore)
            reader.cancelReading()
            let deadline = ContinuousClock.now + .seconds(10)
            while compositor.pendingCount > 0, .now < deadline {
                try await Task.sleep(for: .milliseconds(1))
            }
            try #require(compositor.pendingCount == 0)

            // An export cancelled partway stops, leaves no file, and the same composition exports after.
            let destination = FileManager.default.temporaryDirectory.appending(path: "OMSStudioCompositor-\(UUID().uuidString).mp4")
            defer { try? FileManager.default.removeItem(at: destination) }
            try await StudioExportCancellation.check(composition, to: destination) { $0 > 0.4 }
            try #require(!FileManager.default.fileExists(atPath: destination.path))
            let movie = try await StudioExporter.export(composition, to: destination)
            #expect(movie.byteCount > 0)
        }

        @Test func aPlayerDrawsTheMovieAndGoesOnAfterASeek() async throws {
            let source = try await Self.movie()
            defer { try? FileManager.default.removeItem(at: source) }
            let composition = try await Self.composition(of: source, reusesFrames: true)
            let item = AVPlayerItem(asset: composition.asset)
            item.videoComposition = composition.videoComposition
            let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            ])
            item.add(output)
            let player = AVPlayer(playerItem: item)
            player.isMuted = true
            defer { player.pause() }
            /// How many new frames the player shows over `seconds`.
            func framesShown(over seconds: Double) async throws -> Int {
                var shown = 0
                let end = Date().addingTimeInterval(seconds)
                while Date() < end {
                    let time = output.itemTime(forHostTime: CACurrentMediaTime())
                    if output.hasNewPixelBuffer(forItemTime: time), output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) != nil { shown += 1 }
                    try await Task.sleep(for: .milliseconds(5))
                }
                return shown
            }
            player.play()
            let first = try await framesShown(over: 1)
            #expect(first > 10, "\(first) frames shown")
            let compositor = try #require(item.customVideoCompositor as? StudioCompositor)
            let cancelledBefore = compositor.cancelCount
            // Seeking cancels the frames on their way; drawing goes on from the new place.
            await player.seek(to: CMTime(value: 2, timescale: 1), toleranceBefore: .zero, toleranceAfter: .zero)
            await player.seek(to: CMTime(value: 1, timescale: 2), toleranceBefore: .zero, toleranceAfter: .zero)
            player.play()
            let after = try await framesShown(over: 1)
            #expect(after > 10, "\(after) frames shown after seeking")
            #expect(compositor.cancelCount > cancelledBefore && compositor.pendingCount <= StudioCompositor.framesInFlight)
            #expect(item.status == .readyToPlay && item.error == nil, "\(String(describing: item.error))")
        }
    }
}
