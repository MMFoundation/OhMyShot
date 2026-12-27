import CoreVideo
import Foundation
import Testing
@testable import OMSLive

@Suite(.serialized)
struct LiveCompositorTests {
    private let format = LiveFormat(width: 160, height: 100)
    private let background = UUID(), foreground = UUID()

    private struct Pixel: Equatable {
        let red: Int
        let green: Int
        let blue: Int
        var alpha: Int = 255

        static let red = Self(red: 255, green: 0, blue: 0)
        static let green = Self(red: 0, green: 255, blue: 0)
        static let blue = Self(red: 0, green: 0, blue: 255)
        static let black = Self(red: 0, green: 0, blue: 0)

        func near(_ other: Pixel, tolerance: Int = 2) -> Bool {
            abs(red - other.red) <= tolerance && abs(green - other.green) <= tolerance
                && abs(blue - other.blue) <= tolerance && alpha == other.alpha
        }
    }

    private func scene(_ layers: LiveLayer...) -> LiveScene {
        var scene = LiveScene(name: "Layout")
        scene.layers = layers
        return scene
    }

    /// Write real BGRA samples in memory order, row zero at the top. No Core Image transformations
    /// are shared by this generator and the renderer under test.
    private func frame(
        width: Int = 16, height: Int = 10, _ fill: (Int, Int) -> Pixel
    ) throws -> LiveFrame {
        let attrs = [kCVPixelBufferIOSurfacePropertiesKey as String: [:]] as CFDictionary
        var result: CVPixelBuffer?
        try #require(CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, attrs, &result) == kCVReturnSuccess)
        let buffer = try #require(result)
        try #require(CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let start = try #require(CVPixelBufferGetBaseAddress(buffer)).assumingMemoryBound(to: UInt8.self)
        for y in 0..<height {
            let row = start.advanced(by: y * CVPixelBufferGetBytesPerRow(buffer))
            for x in 0..<width {
                let pixel = fill(x, y)
                row[4 * x] = UInt8(pixel.blue)
                row[4 * x + 1] = UInt8(pixel.green)
                row[4 * x + 2] = UInt8(pixel.red)
                row[4 * x + 3] = UInt8(pixel.alpha)
            }
        }
        return LiveFrame(buffer)
    }

    private func read(_ frame: LiveFrame, _ x: Int, _ y: Int) throws -> Pixel {
        let buffer = frame.buffer
        try #require(x >= 0 && x < CVPixelBufferGetWidth(buffer) && y >= 0 && y < CVPixelBufferGetHeight(buffer))
        try #require(CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let start = try #require(CVPixelBufferGetBaseAddress(buffer)).assumingMemoryBound(to: UInt8.self)
        let pixel = start.advanced(by: y * CVPixelBufferGetBytesPerRow(buffer) + 4 * x)
        return Pixel(red: Int(pixel[2]), green: Int(pixel[1]), blue: Int(pixel[0]), alpha: Int(pixel[3]))
    }

    @Test func sceneRoundTripKeepsIndependentLayerIdentityAndOrdering() throws {
        var layer = LiveLayer(sourceID: background)
        layer.frame = CGRect(x: 0.5, y: 0, width: 0.5, height: 1)
        layer.crop = CGRect(x: 0.25, y: 0, width: 0.75, height: 1)
        layer.visible = false
        layer.opacity = 0.3
        let layout = scene(layer, LiveLayer(sourceID: background))
        #expect(layout.layers[0].id != layout.layers[1].id)
        #expect(layout.id != LiveScene(name: layout.name).id)
        let encoded = try JSONEncoder().encode(layout)
        #expect(try JSONDecoder().decode(LiveScene.self, from: encoded) == layout)
    }

    @Test func outputIsOpaqueBGRAAndKeepsTheInputUpright() throws {
        let compositor = LiveCompositor()
        let source = try frame { x, y in
            if y < 5 { return x < 8 ? .red : .green }
            return x < 8 ? .blue : .black
        }
        let result = try compositor.render(scene(LiveLayer(sourceID: background)), sources: [background: source], format: format)
        #expect(CVPixelBufferGetWidth(result.buffer) == format.width)
        #expect(CVPixelBufferGetHeight(result.buffer) == format.height)
        #expect(CVPixelBufferGetPixelFormatType(result.buffer) == kCVPixelFormatType_32BGRA)
        #expect(try read(result, 0, 0).near(.red))
        #expect(try read(result, 159, 0).near(.green))
        #expect(try read(result, 0, 99).near(.blue))
        #expect(try read(result, 159, 99).near(.black))
    }

    @Test func topLeftPlacementAndCropKeepExcludedPixelsOutOfEveryEdge() throws {
        let compositor = LiveCompositor()
        let source = try frame { x, y in
            (4..<8).contains(x) && (1..<6).contains(y) ? .red : .green
        }
        var layer = LiveLayer(sourceID: foreground)
        layer.crop = CGRect(x: 0.25, y: 0.1, width: 0.25, height: 0.5)
        layer.frame = CGRect(x: 0.25, y: 0.15, width: 0.25, height: 0.5)
        let result = try compositor.render(scene(layer), sources: [foreground: source], format: format)
        for (x, y) in [(40, 15), (79, 15), (40, 64), (79, 64), (60, 30)] {
            #expect(try read(result, x, y).near(.red), "Unexpected source at \(x), \(y)")
        }
        for (x, y) in [(39, 15), (40, 14), (80, 15), (40, 65)] {
            #expect(try read(result, x, y).near(.black))
        }
    }

    @Test func aWholePixelBoundarySurvivesNormalizationRoundoff() throws {
        let compositor = LiveCompositor()
        let source = try frame(width: 100, height: 100) { x, y in
            guard (14..<30).contains(x), (14..<24).contains(y) else { return .red }
            if y == 14 { return .green }
            return x == 14 ? .blue : .black
        }
        var layer = LiveLayer(sourceID: foreground)
        layer.crop = CGRect(x: 0.14, y: 0.14, width: 0.16, height: 0.1)
        let result = try compositor.render(scene(layer), sources: [foreground: source], format: format)
        #expect(try read(result, 80, 0).near(.green))
        #expect(try read(result, 0, 50).near(.blue))
        #expect(try read(result, 159, 99).near(.black))
    }

    @Test func downsamplingDoesNotBleedBrightNeighborsAcrossTheCrop() throws {
        let compositor = LiveCompositor()
        let source = try frame(width: 512, height: 320) { x, y in
            (128..<384).contains(x) && (80..<240).contains(y) ? .blue : .green
        }
        var layer = LiveLayer(sourceID: foreground)
        layer.crop = CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)
        let result = try compositor.render(scene(layer), sources: [foreground: source], format: format)
        for (x, y) in [(0, 0), (159, 0), (0, 99), (159, 99), (80, 50)] {
            #expect(try read(result, x, y).near(.blue))
        }
    }

    @Test func inputAlphaMultipliesLayerOpacityExactlyOnce() throws {
        let compositor = LiveCompositor()
        let inputs = [
            background: try frame { _, _ in .blue },
            foreground: try frame { _, _ in Pixel(red: 128, green: 0, blue: 0, alpha: 128) }
        ]
        var top = LiveLayer(sourceID: foreground)
        top.opacity = 0.5
        let result = try compositor.render(scene(LiveLayer(sourceID: background), top), sources: inputs, format: format)
        #expect(try read(result, 80, 50).near(Pixel(red: 64, green: 0, blue: 191)))
    }

    @Test func squareInputFitsWithoutStretchingOrHidingTheBackground() throws {
        let compositor = LiveCompositor()
        let inputs = [
            background: try frame { _, _ in .blue },
            foreground: try frame(width: 20, height: 20) { _, _ in .red }
        ]
        let base = LiveLayer(sourceID: background), square = LiveLayer(sourceID: foreground)
        let result = try compositor.render(scene(base, square), sources: inputs, format: format)
        #expect(try read(result, 29, 50).near(.blue))
        #expect(try read(result, 30, 50).near(.red))
        #expect(try read(result, 129, 50).near(.red))
        #expect(try read(result, 130, 50).near(.blue))
        let reversed = try compositor.render(scene(square, base), sources: inputs, format: format)
        #expect(try read(reversed, 80, 50).near(.blue))
    }

    @Test func layerOpacityAndVisibilityAreIndependentOfTheInput() throws {
        let compositor = LiveCompositor()
        let inputs = [background: try frame { _, _ in .blue }, foreground: try frame { _, _ in .red }]
        let base = LiveLayer(sourceID: background)
        var top = LiveLayer(sourceID: foreground)
        top.opacity = 0.25
        let quarter = try compositor.render(scene(base, top), sources: inputs, format: format)
        #expect(try read(quarter, 80, 50).near(Pixel(red: 64, green: 0, blue: 191)))
        top.visible = false
        let hidden = try compositor.render(scene(base, top), sources: inputs, format: format)
        #expect(try read(hidden, 80, 50).near(.blue))
        top.visible = true
        top.opacity = 0
        let transparent = try compositor.render(scene(base, top), sources: inputs, format: format)
        #expect(try read(transparent, 80, 50).near(.blue))
    }

    @Test func lostSourceCoversItsOldLocationAndDoesNotReuseAnyPixels() throws {
        let compositor = LiveCompositor()
        let base = LiveLayer(sourceID: background)
        var top = LiveLayer(sourceID: foreground)
        top.frame = CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5)
        top.opacity = 0.2
        let layout = scene(base, top)
        var inputs = [background: try frame { _, _ in .green }, foreground: try frame { _, _ in .red }]
        let prior = try compositor.render(layout, sources: inputs, format: format)
        inputs.removeValue(forKey: foreground)
        let missing = try compositor.render(layout, sources: inputs, format: format)
        let placeholder = try read(missing, 120, 75)
        #expect(placeholder.alpha == 255 && placeholder.blue > 0)
        #expect(placeholder.red < 80 && placeholder.green < 80 && placeholder.blue < 80)
        #expect(try read(missing, 20, 75).near(.green))
        #expect(try read(prior, 120, 75) != placeholder)
        let blank = try compositor.render(scene(), sources: inputs, format: format)
        #expect(try read(blank, 120, 75).near(.black))
    }

    @Test func dissolveUsesTheSameSourceSnapshotAndPreservesBrightness() throws {
        let compositor = LiveCompositor()
        let sharedID = UUID()
        var shared = LiveLayer(sourceID: sharedID)
        shared.frame = CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5)
        let inputs = [
            background: try frame { _, _ in .red }, foreground: try frame { _, _ in .blue },
            sharedID: try frame { _, _ in .green }
        ]
        let old = scene(LiveLayer(sourceID: background), shared)
        let next = scene(LiveLayer(sourceID: foreground), shared)
        for progress in [-1.0, 0, 0.25, 0.5, 0.75, 1, 2] {
            let result = try compositor.render(next, sources: inputs, format: format, previous: old, progress: progress)
            let mix = try read(result, 30, 30)
            let blue = Int((min(1, max(0, progress)) * 255).rounded())
            #expect(mix.near(Pixel(red: 255 - blue, green: 0, blue: blue)), "Dissolve at \(progress) gave \(mix)")
            #expect(try read(result, 120, 25).near(.green))
        }
    }

    @Test func malformedGeometryFailsClosedAndInvalidOutputIsRejected() throws {
        let compositor = LiveCompositor()
        let inputs = [foreground: try frame { _, _ in .red }]
        var layer = LiveLayer(sourceID: foreground)
        for rect in [
            CGRect(x: 0, y: 0, width: -1, height: 1),
            CGRect(x: CGFloat.nan, y: 0, width: 1, height: 1),
            CGRect(x: 0, y: 0, width: 0.01, height: 0.01),
            CGRect(x: 3, y: 2, width: 1, height: 1)
        ] {
            layer.crop = rect
            let result = try compositor.render(scene(layer), sources: inputs, format: format)
            #expect(try read(result, 80, 50).red < 80)
        }
        layer.frame = .null
        let blank = try compositor.render(scene(layer), sources: inputs, format: format)
        #expect(try read(blank, 80, 50).near(.black))
        #expect(throws: LiveCompositorError.invalidFormat) {
            try compositor.render(scene(), sources: [:], format: LiveFormat(width: .max))
        }
        #expect(throws: LiveCompositorError.invalidProgress) {
            try compositor.render(scene(), sources: [:], format: format, progress: .nan)
        }
    }

    @Test func thePoolAppliesBackpressureAndRecoversAfterRelease() throws {
        let compositor = LiveCompositor()
        var held: [LiveFrame] = []
        for _ in 0..<LiveCanvasPool.limit {
            held.append(try compositor.render(scene(), sources: [:], format: format))
        }
        #expect(throws: LiveCompositorError.busy) {
            try compositor.render(scene(), sources: [:], format: format)
        }
        held.removeLast()
        let next = try compositor.render(scene(), sources: [:], format: format)
        #expect(try read(next, 0, 0).near(.black))
        let changed = try compositor.render(scene(), sources: [:], format: LiveFormat(width: 320, height: 180))
        compositor.reset()
        #expect(CVPixelBufferGetWidth(changed.buffer) == 320)
        #expect(CVPixelBufferGetHeight(changed.buffer) == 180)
        #expect(try read(held[0], 159, 99).near(.black))
        let resumed = try compositor.render(scene(), sources: [:], format: format)
        #expect(CVPixelBufferGetWidth(resumed.buffer) == 160)
    }
}
