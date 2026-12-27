import CoreGraphics
import Testing
@testable import OMSOCR

struct BulletsTests {
    @Test func separatorsAreNotListItems() {
        for text in ["• •", " •　●", "※　※　※ ", "▪  ○ ·", "·5", "1·5"] {
            #expect(Bullets.strippingMark(from: text) == nil)
        }
        #expect(Bullets.strippingMark(from: "•　复制截图") == "复制截图")
        #expect(Bullets.strippingMark(from: "·保存") == "保存")
        #expect(Bullets.strippingMark(from: "• 5 GB") == "5 GB")
    }

    @Test func aPixelBulletStillNeedsAnItemBody() throws {
        let context = try #require(CGContext(
            data: nil, width: 80, height: 20, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 80, height: 20))
        context.setFillColor(gray: 0, alpha: 1)
        for x in [24, 42] { context.fill(CGRect(x: x, y: 7, width: 6, height: 6)) }
        let image = try #require(context.makeImage())
        let box = CGRect(x: 40, y: 0, width: 40, height: 20)
        let lines = ["• •", "Save"].map { OCRLine(text: $0, box: box, confidence: 1) }
        #expect(Pixels.reading(image) { Bullets.items(lines, in: $0) } == [false, true])
    }
}
