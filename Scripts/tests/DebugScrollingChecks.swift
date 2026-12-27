import CoreGraphics
import Foundation
import ImageIO
import OMSCapture
import ScreenCaptureKit
import Synchronization
@testable import OhMyShot

/// Empty filters and synthetic pixels only. Neither capture creates an SCStream or opens a window.
@main @MainActor
struct DebugScrollingChecks {
    static func main() async throws {
        let base = FileManager.default.temporaryDirectory.appending(path: "DebugScrolling-\(UUID())", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: base) }
        checkSteps()
        checkLongPages()
        checkComparisons()
        await checkSeparateStreams()
        try await checkFiles(in: base)
        print("Debug scrolling checks passed for geometry, replay diagnostics, comparisons and PNG output.")
    }

    static func options(_ query: String) -> DebugScrollingDemo.Options? {
        DebugHooks.scrollingOptions(in: URL(string: "ohmyshot-dev://debug/scroll-demo?\(query)")!)
    }

    static func checkSteps() {
        for value in ["step=0", "step=-1", "step=bad", "step", "w=-10", "h=1", "w=240&forum=1"] {
            precondition(options(value) == nil)
        }
        for query in ["step=1", "step=1&forum=1", "step=37&forum=1"] {
            let positions = options(query)!.positions(until: 400, jumpDistance: 50)
            precondition(positions.last == 400 && positions.count <= 400)
            precondition(zip([0] + positions, positions).allSatisfy { $0 < $1 })
        }
        let forum = options("step=37&forum=1")!
        precondition(forum.positions(until: 400, jumpDistance: 50).prefix(6) == [56, 90, 117, 163, 198, 217])
        var horizontal = options("step=37&forum=1&axis=horizontal")!
        precondition(!horizontal.forum && horizontal.positions(until: 100, jumpDistance: 50) == [37, 74, 100])
        horizontal.step = 0
        horizontal.back = true
        precondition(horizontal.positions(until: 10, jumpDistance: 50).isEmpty)
    }

    static func checkLongPages() {
        typealias Page = DebugScrollingDemo.LongPage
        for width in [Int.min, 0, 480, 747, Int.max] {
            precondition(Page(width: width, height: 256, length: 352, maxMB: 256) == nil)
        }
        precondition(Page(width: 3346, height: 2404, length: 50000, maxMB: 256) != nil)
        precondition(Page(width: 748, height: 0, length: 352, maxMB: 256) == nil)
        precondition(Page(width: 748, height: 256, length: 1, maxMB: 256) == nil)
        precondition(Page(width: 748, height: 256, length: 352, maxMB: 0) == nil)
        let single = Page(width: 748, height: 256, length: 256, maxMB: 1)!
        let double = Page(width: 748, height: 256, length: 352, maxMB: 1)!
        let first = single.stitch { offset in precondition(offset == 0); return .started }
        precondition(first.views == 1 && first.lost == 0 && !first.full)
        var offsets: [Int] = []
        let next = double.stitch { offset in
            offsets.append(offset)
            return offset == 0 ? .started : .lost
        }
        precondition(offsets == [0, 96] && next.views == 2 && next.lost == 1 && !next.full)
        let refused = double.stitch { _ in .full }
        precondition(refused.views == 1 && refused.full)
    }

    static func picture(width: Int, changedColumn: Int? = nil) -> CGImage {
        let context = CGContext(data: nil, width: width, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: 8))
        if let changedColumn {
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            context.fill(CGRect(x: changedColumn, y: 4, width: 1, height: 1))
        }
        return context.makeImage()!
    }

    static func checkComparisons() {
        let sideways = DebugScrollingDemo.compare(
            picture(width: 4200, changedColumn: 4198), picture(width: 4200),
            options: options("forum=1&axis=horizontal")!, scale: 1
        )
        precondition(sideways.hasPrefix("1 of 4200 lines differ") && sideways.contains("4198…4198"))
        let upright = DebugScrollingDemo.compare(
            picture(width: 640, changedColumn: 631), picture(width: 640),
            options: options("forum=1")!, scale: 1
        )
        precondition(upright.hasPrefix("page and sidebar: 0 of 8") && upright.contains("timeline column: 1 of 8"))
    }

    static func source(width: Int) -> ScrollingCapture.Source {
        ScrollingCapture.Source(filter: SCContentFilter(), sourceRect: nil, pixelWidth: width, pixelHeight: 8,
                                pixelsPerPoint: 1, frame: CGRect(x: 0, y: 0, width: width, height: 8), displayID: 7)
    }

    static func checkSeparateStreams() async {
        let firstEvents = Mutex<[String]>([])
        let secondEvents = Mutex<[String]>([])
        var left = source(width: 16), right = source(width: 32)
        left.diagnostics.onEvent = { event in firstEvents.withLock { $0.append(event) } }
        right.diagnostics.onEvent = { event in secondEvents.withLock { $0.append(event) } }
        let first = ScrollingCapture(left, preview: (16, 8))
        let second = ScrollingCapture(right, preview: (32, 8))
        first.setDriven(true)
        second.setDriven(false)
        _ = await first.summary()
        await first.cancel()
        first.setDriven(false)
        second.setDriven(true)
        _ = await first.summary()
        _ = await second.summary()
        precondition(firstEvents.withLock { $0 } == ["driven true -"])
        precondition(secondEvents.withLock { $0 } == ["driven false -", "driven true -"])
        let empty = await second.finish()
        precondition(empty == nil)
        second.setDriven(false)
        _ = await second.summary()
        precondition(secondEvents.withLock { $0.count } == 2)
    }

    static func checkFiles(in base: URL) async throws {
        let first = try DebugScrollingDemo.replayFolder(in: base, name: "same")
        let second = try DebugScrollingDemo.replayFolder(in: base, name: "same")
        precondition(first != second)
        do {
            _ = try DebugScrollingDemo.replayFolder(in: base, name: "../outside")
            preconditionFailure("A label escaped the snapshot folder")
        } catch CocoaError.fileWriteInvalidFileName {}
        let writer = DebugScrollingDemo.FrameWriter(folder: first, source: source(width: 16))
        var pixels = [UInt8](repeating: 255, count: 80 * 8)
        pixels.withUnsafeBytes { bytes in
            writer.enqueue(bytes.baseAddress!, bytesPerRow: 80, index: 7)
            writer.enqueue(bytes.baseAddress!, bytesPerRow: 8, index: 8)
        }
        pixels = [UInt8](repeating: 0, count: pixels.count)
        await writer.finish()
        let png = first.appending(path: "frame-00007.png")
        let image = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithURL(png as CFURL, nil)!, 0, nil)!
        precondition(DebugScrollingDemo.compare(image, picture(width: 16), options: .init(), scale: 1).hasPrefix("0 of 8"))
        precondition(!FileManager.default.fileExists(atPath: first.appending(path: "frame-00008.png").path))
        precondition(DebugScrollingDemo.stepName(.scrolled(offset: -15), why: "") == "scrolled -15")
        precondition(DebugScrollingDemo.stepName(.lost, why: "gap") == "LOST (gap)")
        let kept = await ScrollingCaptureCoordinator.DebugRun(folder: second).save(image)
        let failed = await ScrollingCaptureCoordinator.DebugRun(folder: png).save(image)
        precondition(kept && !failed)
        precondition(FileManager.default.fileExists(atPath: second.appending(path: "scroll-flow.png").path))
        precondition(!FileManager.default.fileExists(atPath: first.appending(path: "scroll-flow.png").path))
    }
}
