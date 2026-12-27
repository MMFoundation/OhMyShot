import CoreGraphics
import Foundation
import ImageIO
import OMSPixels
import Testing
import zlib
@testable import OMSCore

struct PNGRowRegressionTests {
    /// An sRGB picture with a red left half and a row-dependent right half.
    private func picture(
        height: Int = 30, metadata: (String, [UInt8])? = nil, firstChunk: Int? = nil, invalidRow: Int? = nil
    ) throws -> Data {
        func word(_ value: Int) -> [UInt8] {
            withUnsafeBytes(of: UInt32(value).bigEndian) { Array($0) }
        }
        var png = Data([137, 80, 78, 71, 13, 10, 26, 10])
        func chunk(_ name: String, _ body: [UInt8]) {
            let bytes = Array(name.utf8) + body
            png += word(body.count)
            png += bytes
            png += word(Int(crc32(0, bytes, uInt(bytes.count))))
        }
        chunk("IHDR", word(40) + word(height) + [8, 2, 0, 0, 0])
        chunk("sRGB", [0])
        if let metadata { chunk(metadata.0, metadata.1) }
        var raw: [UInt8] = []
        for y in 0..<height {
            raw.append(y == invalidRow ? 5 : 0)
            for x in 0..<40 { raw += x < 20 ? [255, 0, 0] : [0, UInt8(truncatingIfNeeded: y), 255] }
        }
        var length = compressBound(uLong(raw.count))
        var compressed = [UInt8](repeating: 0, count: Int(length))
        let status = compress(&compressed, &length, raw, uLong(raw.count))
        try #require(status == Z_OK)
        if let firstChunk {
            chunk("IDAT", Array(compressed.prefix(firstChunk)))
            chunk("IDAT", [])
        }
        chunk("IDAT", Array(compressed[(firstChunk ?? 0)..<Int(length)]))
        chunk("IEND", [])
        return png
    }

    @Test func cardThumbnailsKeepTransparentKeysAndOrientation() async throws {
        let transparent: [UInt8] = [0, 255, 0, 0, 0, 0]
        // Little-endian TIFF, a single orientation tag with value 6 (rotate 90° clockwise).
        let turned: [UInt8] = [73, 73, 42, 0, 8, 0, 0, 0, 1, 0, 18, 1, 3, 0, 1, 0, 0, 0, 6, 0, 0, 0, 0, 0, 0, 0]
        var upright = turned
        upright[18] = 1
        let ordinary = try picture(metadata: ("eXIf", upright))
        #expect(PNGThumbnail.make(from: ordinary, maxPixels: 40, part: CardPicture.shownRect) != nil)
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).png")
        defer { try? FileManager.default.removeItem(at: url) }
        for (name, payload, height) in [("tRNS", transparent, 30), ("eXIf", turned, 30), ("eXIf", turned, 10)] {
            let data = try picture(height: height, metadata: (name, payload))
            try data.write(to: url)
            #expect(PNGThumbnail.make(from: data, maxPixels: 40, part: CardPicture.shownRect) == nil)
            let decoded = try #require(await HistoryStore.thumbnail(of: data, maxPixels: 40))
            let reference = CardPicture.shownPart(of: decoded)
            let expected = try pixels(reference)
            if name == "tRNS" {
                #expect(expected[3] == 0 && expected[39 * 4 + 3] == 255)
            } else {
                #expect(reference.width == height && reference.height == (height == 30 ? 40 : 8))
            }
            let memory = try #require(await HistoryStore.cardThumbnail(of: data, maxPixels: 40))
            let disk = try #require(await HistoryStore.cardThumbnail(of: url, maxPixels: 40))
            for image in [memory, disk] {
                #expect(image.width == reference.width && image.height == reference.height)
                #expect(try pixels(image) == expected)
            }
        }
    }

    @Test(arguments: [0, 1, 2])
    func theZlibHeaderCanSpanEmptyChunks(_ firstChunk: Int) throws {
        let data = try picture(height: 3072, firstChunk: firstChunk)
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let bytes = try #require(image.dataProvider?.data as Data?)
        let bands = try #require(PNGBands(data: data, overlap: 1))
        for y in stride(from: 0, to: image.height, by: 128) {
            let rows = try #require(bands.rows(y..<(y + 128))?.data as Data?)
            for i in 0..<128 {
                let offset = (y + i) * image.bytesPerRow
                let start = i * bands.bytesPerRow
                try #require(rows[start..<(start + bands.bytesPerRow)].elementsEqual(bytes[offset..<(offset + bands.bytesPerRow)]))
            }
        }
        let entire = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let fast = try #require(PNGThumbnail.make(from: data, maxPixels: image.height) { _, _ in entire })
        #expect(try pixels(fast) == pixels(image))
    }

    @Test func unknownRowFiltersStopBothReadersEvenOnRetry() throws {
        let data = try picture(invalidRow: 1)
        #expect(PNGThumbnail.make(from: data, maxPixels: 40, part: CardPicture.shownRect) == nil)
        let bands = try #require(PNGBands(data: data, overlap: 1))
        #expect(bands.rows(0..<1) != nil)
        #expect(bands.rows(1..<2) == nil)
        #expect(bands.rows(1..<2) == nil)
        #expect(bands.rows(2..<3) == nil)
    }

    private func pixels(_ image: CGImage) throws -> Data {
        let context = try #require(CGContext(
            data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return Data(bytes: try #require(context.data), count: context.bytesPerRow * image.height)
    }
}
