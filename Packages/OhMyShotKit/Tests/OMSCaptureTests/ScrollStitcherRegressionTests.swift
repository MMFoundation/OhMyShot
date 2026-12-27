import CoreGraphics
import Foundation
import Testing
@testable import OMSCapture

extension ScrollStitcherTests {
    /// Distinct, nonplain rows and columns, including in very narrow selections.
    private static func texture(_ x: Int, _ y: Int) -> UInt32 {
        var value = UInt32(truncatingIfNeeded: y * 4099 + x + 7841)
        value = (value ^ (value >> 13)) &* 2246822519
        value = (value ^ (value >> 16)) &* 3266489917
        return 0xFF00_0000 | ((value ^ (value >> 15)) & 0xFF_FFFF)
    }

    private static func frame(_ stitcher: ScrollStitcher, pixel: (Int, Int) -> UInt32) -> [UInt32] {
        let width = stitcher.width, height = stitcher.height
        var pixels = [UInt32](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width { pixels[y * width + x] = pixel(x, y) }
        }
        return pixels
    }

    @Test func matchingNeedsRoomForANonzeroOffset() {
        let square = Self.stitcher(width: 16, height: 16)
        #expect(ScrollStitcher.supportedAxes(width: 16, height: 16).isEmpty)
        #expect(Self.add(Self.frame(square, pixel: Self.texture), to: square) == .full)
        #expect(square.picture() == nil)
        #expect(ScrollStitcher.supportedAxes(width: 17, height: 17) == [.vertical, .horizontal])
    }

    @Test(arguments: [false, true])
    func narrowStripsAcceptOnlyTheLongDirection(sideways: Bool) {
        let width = sideways ? 400 : 16, height = sideways ? 16 : 400
        let viable: ScrollStitcher.Axis = sideways ? .horizontal : .vertical
        #expect(ScrollStitcher.supportedAxes(width: width, height: height) == [viable])
        let rejected = Self.stitcher(width: width, height: height)
        rejected.preferredAxis = sideways ? .vertical : .horizontal
        let first = Self.frame(rejected, pixel: Self.texture)
        #expect(Self.add(first, to: rejected) == .full)
        for preference: ScrollStitcher.Axis? in [nil, viable] {
            let strip = Self.stitcher(width: width, height: height)
            strip.preferredAxis = preference
            let moved = Self.frame(strip) { x, y in Self.texture(sideways ? x + 40 : x, sideways ? y : y + 40) }
            #expect(Self.add(first, to: strip) == .started)
            #expect(Self.add(moved, to: strip) == .scrolled(offset: 40))
            #expect(strip.axis == viable)
            #expect((sideways ? strip.pictureSize.width : strip.pictureSize.height) == 440)
        }
    }

    @Test(arguments: [false, true], [false, true])
    func firstFrameNeedsBothTracks(failRows: Bool, failColumns: Bool) throws {
        let width = 48, height = 32
        let stitcher = ScrollStitcher(width: width, height: height, pixelsPerPoint: 1, colorSpace: Self.space, maxBytes: width * height * 4)
        let pixels = Self.frame(stitcher, pixel: Self.texture)
        stitcher.makeInitialLines = { source, stride, width, height, turned, margin, corners in
            guard !(turned ? failColumns : failRows) else { return nil }
            return Lines.make(source, bytesPerRow: stride, width: width, height: height, turned: turned, margin: margin, corners: corners)
        }
        let result = Self.add(pixels, to: stitcher)
        if failRows || failColumns {
            #expect(result == .full && stitcher.isFull)
            stitcher.makeInitialLines = Lines.make
            #expect(Self.add(pixels, to: stitcher) == .full)
            #expect(stitcher.picture() == nil && stitcher.takePicture() == nil)
        } else {
            #expect(result == .started && !stitcher.isFull)
            #expect(Self.pixels(of: try #require(stitcher.takePicture())) == pixels)
        }
    }

    @Test(arguments: [104, 160], [false, true])
    func horizontalRetryHonorsThePendingFrameLimit(limit: Int, unmatched: Bool) throws {
        let stitcher = Self.stitcher(width: 48, height: 32, maxLength: limit)
        stitcher.preferredAxis = .horizontal
        func gradient(_ shift: Int) -> [UInt32] {
            Self.frame(stitcher) { x, y in 0xFF00_0000 | (UInt32(8 + 4 * x + 4 * (y % 2) + shift) * 0x010101) }
        }
        #expect(Self.add(gradient(0), to: stitcher) == .started)
        #expect(Self.add(gradient(32), to: stitcher) == .scrolled(offset: 8))
        let before = Self.pixels(of: try #require(stitcher.picture()))
        #expect(Self.add(gradient(49), to: stitcher) == .unchanged)
        let retry = unmatched ? Self.frame(stitcher, pixel: Self.texture) : gradient(16)
        let step = Self.add(retry, to: stitcher)
        if limit == 104 {
            #expect(step == .full && stitcher.isFull)
            #expect(Self.add(retry, to: stitcher) == .full)
            #expect(Self.pixels(of: try #require(stitcher.takePicture())) == before)
        } else {
            #expect(step == (unmatched ? .lost : .scrolled(offset: -8)))
            #expect(!stitcher.isFull && stitcher.pictureSize.width == 60)
        }
    }

    @Test(arguments: [false, true])
    func innerPaneAtViewportEdgeKeepsTheOriginalSidebar(atTop: Bool) throws {
        let stitcher = Self.stitcher(width: 800, height: 800)
        stitcher.preferredAxis = .vertical
        stitcher.isDriven = true
        stitcher.drivenAt = CGPoint(x: 0.5, y: 0.5)
        let pane = atTop ? 0..<500 : 300..<800
        let mark = atTop ? 188..<200 : 600..<612
        let shift = atTop ? -20 : 20
        func view(moving: Range<Int>) -> [UInt32] {
            Self.frame(stitcher) { x, y in
                if x < 80 { return Self.texture(x, 1000 + y) }
                // A small fixed mark lies entirely inside the skipped pane, away from any seeded row.
                if (144..<152).contains(x) { return mark.contains(y) && x.isMultiple(of: 2) ? 0xFF00_0000 : Self.white }
                return Self.texture(x, 20 + y + (moving.contains(y) ? shift : 0))
            }
        }
        #expect(Self.add(view(moving: 0..<0), to: stitcher) == .started)
        #expect(Self.add(view(moving: pane), to: stitcher) == .unchanged)
        let inner = try #require(stitcher.innerPart)
        #expect(atTop ? inner.minY == 0 : inner.maxY == 1)
        stitcher.drivenAt = CGPoint(x: 0.5, y: atTop ? 0.9 : 0.1)
        #expect(Self.add(view(moving: 0..<800), to: stitcher) == .scrolled(offset: shift))
        let picture = try #require(stitcher.takePicture())
        try #require(picture.height == 820)
        let pixels = Self.pixels(of: picture)
        let start = atTop ? 20 : 0
        let seeded = atTop ? 500..<800 : 0..<300
        #expect(seeded.allSatisfy { pixels[($0 + start) * 800 + 40] == Self.texture(40, 1000 + $0) })
        #expect((0..<820).allSatisfy { pixels[$0 * 800 + 504] == Self.texture(504, 20 + $0 - start) })
    }

    @Test(arguments: [false, true], [false, true])
    func narrowSelectionsKeepColoredBlankEdgesAligned(sideways: Bool, leading: Bool) throws {
        let blank: UInt32 = 0xFF37_6DA1
        let size = 96, step = 12
        for (scale, widths) in [(1, 69...71), (2, 105...143)] {
            for length in widths {
                let inset = Lines.inset(length: length, margin: 18 * scale)
                let bands = Lines.bands(length: length, margin: 18 * scale, turned: sideways)
                let canvas = Canvas(lineBytes: length * 4, endBytes: inset * 4, bands: bands)
                try #require(canvas.scrollingMiddle == [inset * 4 ..< (length - inset) * 4])
                let stitcher = ScrollStitcher(width: sideways ? size : length, height: sideways ? length : size,
                                              pixelsPerPoint: CGFloat(scale), colorSpace: Self.space)
                stitcher.preferredAxis = sideways ? .horizontal : .vertical
                func view(at offset: Int) -> [UInt32] {
                    Self.frame(stitcher) { x, y in
                        let line = offset + (sideways ? x : y)
                        if leading ? line < step : line >= size { return blank }
                        return Self.texture(sideways ? y : x, line)
                    }
                }
                let last = view(at: leading ? 0 : step)
                #expect(Self.add(view(at: leading ? step : 0), to: stitcher) == .started)
                #expect(Self.add(last, to: stitcher) == .scrolled(offset: leading ? -step : step))
                #expect(Self.add(last, to: stitcher) == .unchanged)
                let picture = try #require(stitcher.takePicture())
                try #require((sideways ? picture.width : picture.height) == size + step)
                let edge = leading ? 0 : size + step - 1
                let index = sideways ? (length / 2) * picture.width + edge : edge * picture.width + length / 2
                #expect(Self.pixels(of: picture)[index] == blank)
            }
        }
    }

    @Test(arguments: [false, true])
    func deferredImageRepairStaysOutOfTheMargin(leading: Bool) throws {
        for (repair, overlay, rows) in [(true, true, 60), (true, false, 60), (false, true, 60), (true, true, 20)] {
            let stitcher = Self.stitcher(width: 800, height: 500)
            stitcher.preferredAxis = .vertical
            let start = leading ? 320 : 120
            let span = start ..< start + rows
            let blue: UInt32 = 0xFF00_00FF, green: UInt32 = 0xFF00_FF00, red: UInt32 = 0xFFFF_0000
            let delta = leading ? -10 : 10
            for frame in 0...3 {
                let pixels = Self.frame(stitcher) { x, y in
                    let line = frame * delta + y
                    if span.contains(line) {
                        if (776..<782).contains(x) { return repair && frame != 0 ? green : blue }
                        if (782..<784).contains(x) { return overlay && frame == 3 ? red : blue }
                    }
                    return Self.texture(x, line)
                }
                #expect(Self.add(pixels, to: stitcher) == (frame == 0 ? .started : .scrolled(offset: delta)))
            }
            let picture = try #require(stitcher.takePicture())
            try #require(picture.height == 530)
            let data = try #require(picture.dataProvider?.data) as Data
            data.withUnsafeBytes { bytes in
                func pixel(_ x: Int, _ line: Int) -> UInt32 {
                    let row = line + (leading ? 30 : 0)
                    return bytes.load(fromByteOffset: row * picture.bytesPerRow + x * 4, as: UInt32.self)
                }
                #expect(span.allSatisfy { pixel(782, $0) == blue && pixel(783, $0) == blue })
                #expect(span.allSatisfy { pixel(779, $0) == (repair && rows >= 54 ? green : blue) })
            }
        }
    }

    @Test(arguments: [false, true])
    func relocationPrefersThePredictedPositionOnRepeatedRows(leading: Bool) throws {
        for (repaint, repeated) in [(false, false), (true, false), (true, true)] {
            let stitcher = Self.stitcher(width: 200, height: 100)
            stitcher.preferredAxis = .vertical
            let positions = leading ? [0, 40, 80, 40, 0] : [80, 40, 0, 40, 80]
            for (index, top) in positions.enumerated() {
                let frame = Self.frame(stitcher) { x, y in
                    var line = top + y
                    if index == 4, repaint {
                        if leading ? y >= 40 : y < 60 { line = 400 + y }
                        else if repeated { line = (leading ? 0 : 140) + y % 20 }
                    }
                    return Self.texture(x, line)
                }
                let expected: ScrollStitcher.Step = index == 0 ? .started : .scrolled(offset: top - positions[index - 1])
                #expect(Self.add(frame, to: stitcher) == expected)
            }
            #expect(stitcher.takePicture()?.height == 180)
        }
    }

    @Test func relocationKeepsEqualDistanceOrderAndRejectsRemoteTies() {
        var votes = [Int32](repeating: 0, count: 200)
        votes[80] = 20
        votes[120] = 20
        #expect(Canvas.placementSlot(in: votes, most: 20, near: 100, reach: 25) == 80)
        #expect(Canvas.placementSlot(in: votes, most: 20, near: 105, reach: 25) == 120)
        #expect(Canvas.placementSlot(in: votes, most: 20, near: 40, reach: 25) == nil)
    }

    @Test func signedChunkLookupDistinguishesMissingAndUnwrittenRows() {
        let canvas = Canvas(lineBytes: 32, endBytes: 0, bands: [0..<8])
        let pixels = [UInt32](repeating: Self.white, count: 8)
        pixels.withUnsafeBytes { bytes in
            for index in [-257, -256, -1, 256] { canvas.write(bytes.baseAddress!, at: index, as: .recovered) }
        }
        #expect(canvas.storage(for: -257)?.slot == 255)
        #expect(canvas.storage(for: -256)?.slot == 0)
        #expect(canvas.storage(for: -1)?.slot == 255)
        #expect(canvas.storage(for: -2) != nil && canvas.line(-2) == nil)
        #expect(canvas.storage(for: 0) == nil && canvas.storage(for: 512) == nil)
        canvas.truncate(at: -256, toward: .leading)
        #expect(canvas.line(-257) == nil && canvas.line(-256) != nil)
    }

    @Test func lineIndexDistinguishesDuplicatesAcrossWrappedCollisions() {
        let index = LineIndex(hashes: [15, 31, 47, 31, 63], plain: [false, false, false, false, true], count: 5)
        #expect(index.line(of: 15) == 0 && index.line(of: 47) == 2)
        #expect(index.holds(31) && index.line(of: 31) == nil)
        #expect(!index.holds(63) && index.line(of: 63) == nil)
        #expect(!index.holds(79) && index.line(of: 79) == nil)
    }
}
