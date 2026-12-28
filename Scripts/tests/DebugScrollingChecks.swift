import AppKit
import CoreGraphics
import Foundation
import ImageIO
import OMSCapture
import OMSCore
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
        try await checkCompetingSelections(in: base)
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

    static func picture(width: Int, height: Int = 8, changedColumn: Int? = nil) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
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

    /// Stand in for a running scroll with a finished test picture. A competing selection must not
    /// deliver it. Both the ordinary command and the URL with an area still finish it exactly once.
    static func checkCompetingSelections(in base: URL) async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let suite = "ScrollRequests-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        let board = NSPasteboard(name: .init(suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            board.releaseGlobally()
        }
        let settings = SettingsStore(defaults: defaults)
        settings.playSounds = false
        settings.fileNamePattern = "Fixture-{counter}"
        settings.saveAfterCapture = false
        settings.uploadAfterCapture = false
        settings.copyAfterCapture = false
        let history = HistoryStore(directory: base.appending(path: "History"))
        let files = ScreenshotFiles(settings: settings, history: history)
        files.pasteboard = board
        let displays = DisplayTopology()
        let capturer = ScreenCapturer(content: ShareableContentCache())
        let overlay = OverlayController(topology: displays, capturer: capturer)
        let captures = CaptureCoordinator(settings: settings, displays: displays, capturer: capturer, overlay: overlay, history: history, files: files)
        let scroll = ScrollingCaptureCoordinator(displays: displays, capturer: capturer, overlay: overlay,
                                                 permissions: PermissionCenter(defaults: defaults), captures: captures)
        let a = DisplayInfo(id: 7, name: "A", frame: CGRect(x: 0, y: 0, width: 800, height: 600),
                            pixelSize: CGSize(width: 800, height: 600), backingScale: 1, maximumPotentialEDR: 1)
        let b = CGRect(x: 100_000, y: 50, width: 80, height: 80)
        let before = board.changeCount
        var completions = 0, refusals = 0, notices = 0, uploads = 0
        overlay.onNotice = { message in precondition(!message.isEmpty); notices += 1 }
        captures.uploadKept = { _, _ in uploads += 1 }
        for (index, url) in [false, true].enumerated() {
            let original = CaptureFollowUp(done: { entry in
                precondition(entry?.pixelWidth == 32)
                completions += 1
            })
            scroll.debugPrepareScroll(source(width: 32), on: a, picture: picture(width: 32), followUp: original)
            let blocked = CaptureFollowUp(action: .upload, done: { entry in precondition(entry == nil); refusals += 1 })
            scroll.beginFromAllInOne(area: b, windowID: nil, followUp: blocked, copiesToClipboard: true)
            precondition(scroll.isCapturing && completions == index && refusals == index + 1 && notices == refusals)
            precondition(history.items().count == index && board.changeCount == before && uploads == 0)
            if url { scroll.begin(area: b, starts: true, followUp: .init(asksForName: false, isManualScreenshot: false)) }
            else { scroll.begin() }
            scroll.finish()
            // Quit can run in the very same turn as Done, before the stitching task starts.
            precondition(captures.hasPendingManualWork && completions == index)
            await captures.waitForManualDeliveries()
            precondition(!captures.hasPendingManualWork)
            precondition(!scroll.isCapturing && completions == index + 1 && history.items().count == completions)
            precondition(board.changeCount == before && uploads == 0)
        }

        // F in Measure also bypasses the ordinary capture task. Exercise its actual handoff.
        let picker = ColorPickerCoordinator(settings: settings, overlay: overlay, pasteboard: board)
        let ruler = MeasureCoordinator(settings: settings, overlay: overlay, colorPicker: picker, captures: captures)
        var measured: HistoryItem?
        ruler.configureOverlay(copiesToClipboard: false, followUp: .init(done: { measured = $0 }))
        let frame = CapturedFrame(image: picture(width: 800, height: 600), hdrImage: nil, displayID: a.id, frame: a.frame)
        let marking = RulerMeasurement(shape: .box(CGRect(x: 20, y: 20, width: 80, height: 60)), unit: .pixels, pixelsPerPoint: 1)
        overlay.onCaptureMeasurement?(frame, marking)
        precondition(captures.hasPendingManualWork && measured == nil)
        await captures.waitForManualDeliveries()
        precondition(!captures.hasPendingManualWork && measured?.pixelWidth == 800)
        precondition(history.items().count == completions + 1 && board.changeCount == before && uploads == 0)

        // A long scroll is bound to the original destination, including
        // while the user is choosing Done and while stitching is finishing.
        var destination = UUID()
        captures.authorizeUpload = { automatic in
            precondition(!automatic)
            let selected = destination
            return { selected == destination }
        }
        var options = ResolvedCaptureOptions(settings: settings)
        options.uploads = true
        options.explicitlyUploads = true
        options.showsQuickAccess = false
        settings.copyLinkAfterUpload = true
        var requestedLink: Int?
        captures.uploadKept = { _, request in requestedLink = request.clipboardVersion }
        for change in [true, false] {
            requestedLink = nil
            ruler.configureOverlay(copiesToClipboard: false, followUp: .init(options: options))
            if change { destination = UUID() }
            board.clearContents()
            let committed = board.changeCount
            overlay.onCaptureMeasurement?(frame, marking)
            await captures.waitForManualDeliveries()
            precondition(requestedLink == (change ? nil : committed))
        }
        for change in ["before", "during", "none"] {
            requestedLink = nil
            let request = CaptureFollowUp(options: options)
            scroll.debugPrepareScroll(source(width: 32), on: a, picture: picture(width: 32), followUp: request)
            if change == "before" { destination = UUID() }
            board.clearContents()
            precondition(board.setString("Before Done", forType: .string))
            let accepted = board.changeCount
            scroll.finish()
            if change == "during" { destination = UUID() }
            board.clearContents()
            precondition(board.setString("After Done", forType: .string))
            await captures.waitForManualDeliveries()
            precondition(requestedLink == (change == "none" ? accepted : nil))
            precondition(board.string(forType: .string) == "After Done")
        }
        print("Done preserved the original target and protected the clipboard through asynchronous stitching.")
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
