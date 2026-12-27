import AppKit
import QuartzCore
import Testing
@testable import OMSDesign

@MainActor
struct SelectionChromeTests {
    @Test func cornerArmsFitTheShorterSideAndStopAtEighteenPoints() throws {
        for (frame, arm) in [(CGRect(x: 10, y: 20, width: 800, height: 600), CGFloat(18)), (CGRect(x: 10, y: 20, width: 15, height: 9), 3)] {
            let path = SelectionChromeView.cornerPath(for: frame)
            var points = [CGPoint]()
            path.applyWithBlock { element in points.append(element.pointee.points[0]) }
            try #require(points.count == 12)
            let outside = frame.insetBy(dx: -1.5, dy: -1.5)
            #expect(path.boundingBoxOfPath == outside)
            #expect(points[0] == CGPoint(x: outside.minX + arm, y: outside.minY))
            #expect(points[2] == CGPoint(x: outside.minX, y: outside.minY + arm))
            #expect(points[6] == CGPoint(x: outside.maxX - arm, y: outside.maxY))
            #expect(points[8] == CGPoint(x: outside.maxX, y: outside.maxY - arm))
        }
    }

    @Test func repeatedFractionalPlacementKeepsTheReadingAndShadowAligned() throws {
        let chrome = SelectionChromeView(frame: CGRect(x: 0, y: 0, width: 1000, height: 800))
        chrome.reading = "480 × 320"
        let font = Theme.Typeface.reading()
        let width = ceil((chrome.reading as NSString).size(withAttributes: [.font: font]).width) + 22
        let height = ceil(font.ascender - font.descender) + 9
        let capsule = try #require(chrome.layer?.sublayers?.first { $0.sublayers?.first is CATextLayer })
        let label = try #require(capsule.sublayers?.first as? CATextLayer)
        for x in [CGFloat(100.5), 101.5, 100.5, 100] {
            chrome.selection = CGRect(x: x, y: 150.5, width: 480, height: 320)
            #expect(capsule.frame == CGRect(x: x, y: 150.5 - height - 10, width: width, height: height).integral)
            #expect(capsule.shadowPath?.boundingBoxOfPath == capsule.bounds)
            #expect(capsule.cornerRadius == height / 2)
            #expect(label.alignmentMode == .center && label.frame == CGRect(x: 0, y: 4, width: width, height: height - 9))
        }
        chrome.avoiding = capsule.frame
        #expect(capsule.frame.minY == 158)
        chrome.reading = ""
        #expect(capsule.isHidden)
    }

    @Test(arguments: [CGFloat(1), 2])
    func centeredTextKeepsItsMeasuredSizeAtEachScale(_ scale: CGFloat) throws {
        let capsule = ReadingCapsule()
        capsule.setScale(scale)
        let label = try #require(capsule.layer.sublayers?.first as? CATextLayer)
        let size = capsule.measureCenteredReading("123 × 456")
        for _ in 0..<3 {
            capsule.layer.frame = CGRect(origin: CGPoint(x: 4.5, y: 9.5), size: size).integral
            capsule.updateShadowPath()
            #expect(capsule.layer.shadowPath?.boundingBoxOfPath == capsule.layer.bounds)
            #expect(capsule.measureCenteredReading("123 × 456") == size)
            #expect(capsule.layer.contentsScale == scale && label.contentsScale == scale)
        }
    }

    @Test(arguments: [true, false])
    func glassBoundsAndColorUseTheSameSurface(reduceTransparency: Bool) {
        let container = GlassSurface.makeContainer(reduceTransparency: reduceTransparency)
        container.frame = CGRect(x: 0, y: 0, width: 100, height: 44)
        let backing = NSView(frame: CGRect(x: 0, y: 0, width: 88, height: 32))
        backing.wantsLayer = true
        let expected: NSView
        if #available(macOS 26, *), !reduceTransparency {
            expected = backing
        } else {
            expected = container
        }
        #expect(GlassSurface.contentBounds(of: container, backing: backing) == expected.bounds)
        let color = CGColor(gray: 0.4, alpha: 0.8)
        GlassSurface.setBackgroundColor(color, container: container, backing: backing)
        #expect(expected.layer?.backgroundColor == color)
    }
}
