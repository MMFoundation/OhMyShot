import CoreGraphics
import Foundation
@testable import OMSOCR
import Testing

/// A page turned in the picture (a photograph of it) is put in order and assembled as it lies turned level.
struct PageSlantTests {
    static let page = TableMergeTests.page.map { line in
        var copy = line
        copy.corners = OCRLine.Corners(line.box)
        return copy
    }

    /// Turns the picture's points by `degrees` (positive down to the right) about the page's middle.
    private static func turning(_ degrees: Double) -> CGAffineTransform {
        let middle = CGPoint(x: 430, y: 290)
        return CGAffineTransform(translationX: middle.x, y: middle.y)
            .rotated(by: degrees * .pi / 180)
            .translatedBy(x: -middle.x, y: -middle.y)
    }

    private static func turned(_ lines: [OCRLine], by degrees: Double) -> [OCRLine] {
        lines.map { line in
            var turned = line
            turned.corners = line.corners!.applying(turning(degrees))
            turned.box = turned.corners!.bounds
            return turned
        }
    }

    @Test func aTurnedPagesAngleIsItsLinesSlant() throws {
        #expect(PageSlant.angle(of: Self.page) == nil)
        for degrees in [12.0, -25, 4] {
            let angle = try #require(PageSlant.angle(of: Self.turned(Self.page, by: degrees)))
            #expect(abs(angle * 180 / .pi - degrees) < 0.01)
        }
        // Under 3° the page is level: Vision's corners stray that far on screenshots.
        #expect(PageSlant.angle(of: Self.turned(Self.page, by: 2)) == nil)
        // Lines without corners, short lines, and lines running down the page say nothing.
        #expect(PageSlant.angle(of: Self.turned(Self.page, by: 12).map { var line = $0; line.corners = nil; return line }) == nil)
        #expect(PageSlant.angle(of: Self.turned(Self.page.map { var line = $0; line.box.size.width = 50; line.corners = OCRLine.Corners(line.box); return line }, by: 12)) == nil)
        #expect(PageSlant.angle(of: Self.turned(Self.page, by: 90)) == nil)
    }

    @Test func aFewTurnedLinesOnALevelPageLeaveItLevel() {
        // A small photograph turned on a level screen: its three lines among nine level ones.
        let photo = Self.turned(Array(Self.page.prefix(3)), by: 18).map { line in
            var moved = line
            moved.corners = line.corners!.applying(CGAffineTransform(translationX: 900, y: 0))
            moved.box = moved.corners!.bounds
            return moved
        }
        #expect(PageSlant.angle(of: Self.page + photo) == nil)
        // Half of the lines or more must run with the median: lines at all angles are no page.
        let scattered = Self.page.enumerated().map { index, line in Self.turned([line], by: [5, 20, -8, 33, 12, -15, 26, 7, 40][index])[0] }
        #expect(PageSlant.angle(of: scattered) == nil)
    }

    @Test func aTurnedPageReadsInTheOrderOfTheLevelOne() {
        let level = ReadingOrder.sorted(Self.page).map(\.text)
        let text = TextAssembler.assemble(Self.page)
        for degrees in [12.0, -25, 8] {
            let turned = Self.turned(Self.page, by: degrees)
            // Their upright boxes, sorted as they are, interleave the lines.
            #expect(ReadingOrder.sorted(turned).map(\.text) == level)
            #expect(TextAssembler.assemble(turned) == text)
            // Shuffled, they come back in order too, as the lines they are in the picture.
            let sorted = ReadingOrder.sorted(turned.reversed())
            #expect(sorted.map(\.text) == level)
            #expect(sorted.allSatisfy { line in turned.contains(line) })
        }
    }

    @Test func aRegionsCornersComeFromItsUprightBox() throws {
        let region = CGRect(x: 100, y: 200, width: 600, height: 300)
        let corners = OCRLine.Corners(region).applying(Self.turning(-25))
        let found = try #require(PageSlant.corners(of: corners.bounds, turnedBy: -25 * .pi / 180))
        for (a, b) in zip(found.all, corners.all) {
            #expect(hypot(a.x - b.x, a.y - b.y) < 0.01)
        }
        // At 45° an upright box could be any region.
        #expect(PageSlant.corners(of: corners.bounds, turnedBy: .pi / 4) == nil)
    }

    @Test func aTableOnATurnedPageTakesItsPlaceAmongTheLines() throws {
        for degrees in [12.0, -25] {
            let turned = Self.turned(Self.page, by: degrees)
            // The layout model's region: upright around the turned table.
            let region = OCRLine.Corners(TableMergeTests.box).applying(Self.turning(degrees)).bounds
            let merge = TableMerge.merged(turned, with: [TableMerge.Table(kind: .table, box: region, rows: TableMergeTests.read, isWhole: true)])
            #expect(merge.taken == [0])
            // Its rows stand where Vision's lines of it stood, the paragraphs around them untouched.
            let texts = ReadingOrder.sorted(merge.lines).map(\.text)
            #expect(texts == [
                Self.page[0].text, Self.page[1].text,
                "Region\tQ1\tQ2\tChange", "North\t1,240\t1,385\t+11.7%", "South\t980\t912\t-6.9%", "West\t1,105\t1,230\t+11.3%", "East\t860\t940\t+9.3%",
                Self.page[7].text, Self.page[8].text,
            ])
            let rows = merge.lines.filter(\.isTableRow)
            let slant = try #require(rows.first?.corners?.slant)
            #expect(abs(slant * 180 / .pi - degrees) < 0.01)
        }
    }
}
