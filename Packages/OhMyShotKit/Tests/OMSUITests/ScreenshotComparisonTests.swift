import AppKit
import Foundation
import ImageIO
import OMSCore
import Testing
import UniformTypeIdentifiers
@testable import OMSUI

@MainActor
struct ScreenshotComparisonTests {
    private let store = HistoryStore(directory: URL.temporaryDirectory.appending(path: "Comparison-\(UUID().uuidString)"))

    private func png(width: Int = 40, height: Int = 32, green: Bool = false) throws -> Data {
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(srgbRed: green ? 0 : 1, green: green ? 1 : 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: 4))
        return try ImageExporter.encoded(#require(context.makeImage()), as: .png)
    }

    private func add(_ name: String, width: Int = 40, height: Int = 32, density: Double = 1) throws -> HistoryItem {
        try store.add(
            data: png(width: width, height: height), name: name, fileExtension: "png",
            kind: .screenshot, pixelWidth: width, pixelHeight: height, appName: nil, pixelsPerPoint: density
        )
    }

    private func key(_ code: UInt16, _ characters: String, up: Bool = false, repeatPress: Bool = false,
                     modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: up ? .keyUp : .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
            windowNumber: 0, context: nil, characters: characters, charactersIgnoringModifiers: characters,
            isARepeat: repeatPress, keyCode: code
        ))
    }

    @Test func differentSizesShareOneTopLeftAndOnePhysicalPixelScale() {
        var viewport = ComparisonViewport()
        viewport.resize(to: CGSize(width: 500, height: 300), backing: 2)
        let a = CGSize(width: 2400, height: 960), b = CGSize(width: 720, height: 1200)
        viewport.setPictures(a, b)
        #expect(viewport.frame(for: a).origin == viewport.frame(for: b).origin)
        #expect(viewport.frame(for: a).width == 500)
        let anchor = CGPoint(x: 100, y: 120)
        let point = viewport.sourcePoint(at: anchor)
        viewport.setZoom(1, at: anchor)
        #expect(viewport.sourcePoint(at: anchor) == point)
        #expect(viewport.frame(for: a).width == 1200 && viewport.frame(for: b).width == 360)
        #expect(viewport.frame(for: a).height == 480 && viewport.frame(for: b).height == 600)
        viewport.pan(dx: 9000, dy: 9000)
        #expect(viewport.offset == CGPoint(x: 700, y: 300))
        #expect(viewport.frame(for: a).origin == viewport.frame(for: b).origin)
        viewport.fit()
        #expect(viewport.isFitted && viewport.offset == .zero)
    }

    @Test func comparesOnlyTheVisibleEditsInTheGivenOrderAndRestoresSpaceOnFocusLoss() async throws {
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let original = try add("first", density: 2)
        let other = try add("second")
        let edited = try store.replaceImage(of: original, with: png(green: true), pixelWidth: 40, pixelHeight: 32, annotations: Data([1]))
        let before = store.items().map(\.id)
        let batch = try HistoryImageBatch([edited, other], store: store)
        var released = 0
        var closed = 0
        let comparison = ScreenshotComparisonWindowController(batch: batch, release: { released += 1 }, onFailure: { Issue.record("\($0)") })
        comparison.onClose = { closed += 1 }
        comparison.startLoading()
        await comparison.loading?.value
        let canvas = comparison.canvas
        let first = try #require(canvas.pictures.first)
        let color = try #require(NSBitmapImageRep(cgImage: first.image).colorAt(x: 1, y: 1)?.usingColorSpace(.sRGB))
        #expect(color.greenComponent > 0.9 && color.redComponent < 0.1)
        #expect(canvas.accessibilityLabel()?.contains("40 × 32 px  ·  2×") == true)
        #expect(canvas.accessibilityHelp()?.contains("Space") == true)
        canvas.setFrameSize(CGSize(width: 160, height: 120))
        canvas.zoom(to: 20)
        canvas.pan(dx: 5, dy: 8)
        let beforeSwitch = canvas.viewport.frame(for: first.size)
        #expect(comparison.handleKey(try key(49, " ")))
        #expect(comparison.handleKey(try key(49, " ", repeatPress: true)))
        #expect(comparison.peeking && canvas.displayedIndex == 1)
        #expect(canvas.accessibilityLabel()?.contains("1×") == true)
        #expect(comparison.handleKey(try key(49, " ", up: true, modifiers: .shift)))
        #expect(!comparison.peeking && canvas.displayedIndex == 0)
        comparison.select(1)
        #expect(comparison.handleKey(try key(49, " ")))
        comparison.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification))
        #expect(canvas.displayedIndex == 1 && !comparison.peeking)
        comparison.swapPictures()
        #expect(comparison.swapped && canvas.displayedIndex == 0)
        #expect(canvas.viewport.frame(for: canvas.pictures[1].size) == beforeSwitch)
        #expect(comparison.handleKey(try key(53, "\u{1b}")))
        comparison.close()
        #expect(canvas.pictures.isEmpty && canvas.details.isEmpty)
        #expect(released == 1 && closed == 1)
        #expect(store.items().map(\.id) == before)
    }

    @Test func aLongCaptureDecodesAVisibleRegionAtItsNativeResolution() async throws {
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let first = try add("scroll", width: 32, height: 50_000)
        let second = try add("wide", width: 1200, height: 60)
        let batch = try HistoryImageBatch([first, second], store: store)
        let pictures = try await ComparisonPicture.load(batch)
        let picture = pictures[0]
        #expect(picture.size == CGSize(width: 32, height: 50_000))
        #expect(picture.image.height <= 8192)
        var viewport = ComparisonViewport()
        viewport.resize(to: CGSize(width: 500, height: 400), backing: 2)
        viewport.setPictures(picture.size, pictures[1].size)
        #expect(viewport.detail(for: picture) == nil)
        viewport.setZoom(1, at: .zero)
        viewport.pan(dx: 0, dy: 50_000)
        let crop = try #require(viewport.detail(for: picture))
        #expect(crop.rect.maxY == 50_000 && crop.rect.height < 1000)
        let image = try await ComparisonPicture.detail(crop, index: 0, batch: batch)
        #expect(image.width == 32 && image.height == Int(crop.rect.height))
        let color = try #require(NSBitmapImageRep(cgImage: image).colorAt(x: 1, y: image.height - 1)?.usingColorSpace(.sRGB))
        #expect(color.blueComponent > 0.9)
    }

    @Test func zoomKeepsALargeJPEGOverviewAndStillLoadsTheOtherCrop() async throws {
        let source = URL.temporaryDirectory.appending(path: "Comparison-\(UUID()).jpg")
        defer {
            try? FileManager.default.removeItem(at: store.directory)
            try? FileManager.default.removeItem(at: source)
        }
        try autoreleasepool {
            let context = try #require(CGContext(
                data: nil, width: 9_000, height: 8_000, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            ))
            let destination = try #require(CGImageDestinationCreateWithURL(source as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
            try #require(CGImageDestinationFinalize(destination))
        }
        let first = try await store.add(copyOf: source)
        let batch = try HistoryImageBatch([first, add("scroll", width: 32, height: 12_000)], store: store)
        var released = 0
        var failures = [String]()
        let controller = ScreenshotComparisonWindowController(batch: batch, release: { released += 1 }, onFailure: { failures.append($0) })
        defer { controller.close() }
        controller.startLoading()
        await controller.loading?.value
        let canvas = controller.canvas
        let picture = try #require(canvas.pictures.first)
        #expect(picture.size == CGSize(width: 9_000, height: 8_000) && picture.previewScale < 1)
        controller.window?.contentView?.layoutSubtreeIfNeeded()
        let fittedLabel = try #require(canvas.accessibilityLabel())
        canvas.zoom(to: 1, at: .zero)
        try #require(canvas.pictures.allSatisfy { canvas.viewport.detail(for: $0) != nil })
        // AppKit may complete layout while the detail read is pending, replacing that request.
        let deadline = ContinuousClock.now + .seconds(5)
        while let read = controller.readingDetails {
            try #require(ContinuousClock.now < deadline)
            await read.value
        }
        #expect(failures.isEmpty && released == 0 && canvas.pictures.count == 2)
        #expect(canvas.details[0] == nil && canvas.details[1] != nil)
        #expect(canvas.accessibilityLabel() != fittedLabel)
        controller.select(1)
        #expect(canvas.displayedIndex == 1)
        controller.select(0)
        canvas.fit()
        #expect(canvas.accessibilityLabel() == fittedLabel)

        _ = try store.replacePicture(of: first, with: png(), pixelWidth: 40, pixelHeight: 32)
        controller.select(1)
        #expect(failures == [HistoryImageBatch.Failure.changed.localizedDescription])
        #expect(released == 1 && canvas.pictures.isEmpty)
    }

    @Test func aZoomedImageNeverPaintsOverTheComparisonControls() async throws {
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let batch = try HistoryImageBatch([add("A"), add("B")], store: store)
        let canvas = ScreenshotComparisonCanvas(frame: CGRect(x: 0, y: 0, width: 100, height: 60))
        canvas.show(try await ComparisonPicture.load(batch))
        canvas.zoom(to: 12)
        let context = try #require(CGContext(
            data: nil, width: 160, height: 120, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(srgbRed: 0, green: 1, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 160, height: 120))
        context.translateBy(x: 30, y: 90)
        context.scaleBy(x: 1, y: -1)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        canvas.draw(canvas.bounds.insetBy(dx: -30, dy: -30))
        let image = NSBitmapImageRep(cgImage: try #require(context.makeImage()))
        for y in [12, 108] {
            let outside = try #require(image.colorAt(x: 80, y: y)?.usingColorSpace(.sRGB))
            #expect(outside.greenComponent > 0.9)
        }
        let middle = try #require(image.colorAt(x: 80, y: 60)?.usingColorSpace(.sRGB))
        #expect(middle.redComponent > 0.9)
    }

    @Test func corruptInputAndSingleImageBatchesAreRejected() async throws {
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let first = try add("first")
        let broken = try store.add(data: Data([0, 0]), fileExtension: "png", kind: .screenshot, pixelWidth: 5, pixelHeight: 5, appName: nil)
        for entries in [[first], [first, broken]] {
            let batch = try HistoryImageBatch(entries, store: store)
            var errors = [String]()
            var released = false
            let controller = ScreenshotComparisonWindowController(batch: batch, release: { released = true },
                                                                  onFailure: { errors.append($0) })
            controller.startLoading()
            await controller.loading?.value
            #expect(released && errors.count == 1)
            #expect(controller.canvas.pictures.isEmpty)
        }
    }

    @Test func replacingAnOpenScreenshotInvalidatesBothPicturesWithoutUserInput() async throws {
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let first = try add("one")
        let batch = try HistoryImageBatch([first, add("two")], store: store)
        let (stream, continuation) = AsyncStream<String>.makeStream()
        let events = AsyncEventReader(stream)
        var releases = 0
        let comparison = ScreenshotComparisonWindowController(batch: batch, release: { releases += 1 },
                                                               onFailure: { continuation.yield($0) })
        defer { comparison.close(); continuation.finish() }
        comparison.startLoading()
        await comparison.loading?.value
        #expect(comparison.canvas.pictures.count == 2)
        _ = try store.replacePicture(of: first, with: png(green: true), pixelWidth: 40, pixelHeight: 32)
        let error = await waitForEvent(from: events)
        #expect(error == HistoryImageBatch.Failure.changed.errorDescription)
        #expect(comparison.canvas.pictures.isEmpty && releases == 1)
    }

    @Test func aMissingFileOrAClosedWindowNeverPublishesPendingResults() async throws {
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let first = try add("one"), second = try add("two")
        let batch = try HistoryImageBatch([first, second], store: store)
        var closed = 0
        var errors = [String]()
        let loading = ScreenshotComparisonWindowController(batch: batch, release: { closed += 1 }, onFailure: { errors.append($0) })
        loading.startLoading()
        let task = loading.loading
        loading.close()
        await task?.value
        #expect(loading.canvas.pictures.isEmpty && closed == 1 && errors.isEmpty)
        store.delete(second)
        let missing = ScreenshotComparisonWindowController(batch: batch, release: { closed += 1 }, onFailure: { errors.append($0) })
        missing.startLoading()
        #expect(closed == 2 && errors == [HistoryImageBatch.Failure.changed.localizedDescription])
        #expect(missing.canvas.pictures.isEmpty)
    }
}
