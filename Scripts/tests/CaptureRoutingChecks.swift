import AppKit
import Foundation
import OMSCapture
import OMSCore
@testable import OhMyShot

/// Scripts/test-capture-delivery.sh --capture-routing. Uses generated pixels, callback spies,
/// display geometry and a private pasteboard. No overlay is presented or screen content read.
@main @MainActor
enum CaptureRoutingChecks {
    typealias Context = CaptureCoordinator.OverlayCaptureContext

    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let id = "CaptureRouting-\(UUID())"
        let root = URL.temporaryDirectory.appending(path: id, directoryHint: .isDirectory)
        let defaults = UserDefaults(suiteName: id)!
        let board = NSPasteboard(name: .init(id))
        defer {
            board.releaseGlobally()
            defaults.removePersistentDomain(forName: id)
            try? FileManager.default.removeItem(at: root)
        }
        let settings = SettingsStore(defaults: defaults)
        settings.playSounds = false
        settings.allInOneRemembersArea = false
        let history = HistoryStore(directory: root)
        let files = ScreenshotFiles(settings: settings, history: history)
        files.pasteboard = board
        let displays = DisplayTopology()
        let capturer = ScreenCapturer(content: ShareableContentCache())
        let captures = CaptureCoordinator(
            settings: settings, displays: displays, capturer: capturer,
            overlay: OverlayController(topology: displays, capturer: capturer), history: history, files: files
        )
        guard let display = displays.layout.primary else { preconditionFailure("Missing display geometry") }
        let area = CGRect(x: display.frame.midX, y: display.frame.midY, width: 20, height: 12)
        let canvas = CGContext(data: nil, width: 20, height: 12, bitsPerComponent: 8, bytesPerRow: 0,
                               space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        canvas.setFillColor(gray: 0.25, alpha: 1)
        canvas.fill(CGRect(origin: .zero, size: area.size))
        let frame = CapturedFrame(image: canvas.makeImage()!, hdrImage: nil, displayID: display.id, frame: area)
        let before = board.changeCount
        checkColors(captures, display: display)
        await checkRecallAndCancellation(captures, frame: frame, display: display)
        checkTranslation(captures, frame: frame, display: display)
        precondition(board.changeCount == before)
        try await checkCopyNotices(captures, frame: frame, board: board)
        precondition(history.items().isEmpty)
        print("Verified color and translation policies, previous-area recall, cancellation and copy feedback.")
    }

    static func checkColors(_ captures: CaptureCoordinator, display: DisplayInfo) {
        let color = ScreenColor(srgbRed: 0.3, green: 0.6, blue: 0.9)!
        let point = display.frame.origin
        for keyboard in [false, true] {
            for modifiers: NSEvent.ModifierFlags in [[], [.option]] {
                let outcome = OverlayController.Outcome.color(color, at: point, display: display, modifiers: modifiers, keyboard: keyboard)
                var policies: [Bool] = []
                captures.onColor = { sample, location, keys, fromKeyboard, allowed in
                    precondition(sample == color && point == location && keys == modifiers && keyboard == fromKeyboard)
                    policies.append(allowed)
                }
                for allowed in [false, true] {
                    let context = Context(app: nil, title: nil, copiesToClipboard: allowed, allowsCloud: true, followUp: .none)
                    captures.handleAllInOneOverlayOutcome(outcome, scrollingWindowID: nil, context: context, desktopHide: nil)
                }
                var request = CaptureFollowUp()
                request.debugUpload = .init(changeCount: { 0 }, write: { _ in false }, report: { _ in })
                captures.handleColor(outcome, copiesToClipboard: true, followUp: request)
                precondition(policies == [false, true, false])
            }
        }
        captures.onColor = nil
    }

    static func checkRecallAndCancellation(_ captures: CaptureCoordinator, frame: CapturedFrame, display: DisplayInfo) async {
        let area = frame.frame
        let prior = area.offsetBy(dx: -40, dy: 0)
        var finished: [Int] = []
        func select(_ choice: AllInOneChoice, request: CaptureFollowUp) {
            let context = Context(app: "Fixture", title: nil, copiesToClipboard: false, allowsCloud: false, followUp: request)
            captures.handleAllInOneOverlayOutcome(.allInOne(choice, area, display: display, frozen: frame),
                                                  scrollingWindowID: nil, context: context, desktopHide: nil)
        }
        precondition(captures.previousAreaTarget == nil && captures.lastRecalledArea == nil)
        let first = CaptureFollowUp(done: { entry in precondition(entry == nil); finished.append(1) })
        let second = CaptureFollowUp(done: { entry in precondition(entry == nil); finished.append(2) })
        select(.copyWithoutHistory, request: first)
        precondition(captures.previousAreaTarget == nil && captures.lastRecalledArea == area)
        captures.noteLastArea(prior)
        select(.copyWithoutHistory, request: second)
        precondition(captures.previousAreaTarget == prior && captures.lastRecalledArea == area)
        let cancel = captures.cancelRequest(_:)
        cancel(first.requestID)
        precondition(finished == [1])
        let deadline = ContinuousClock.now + .seconds(5)
        while finished.count < 2 {
            precondition(ContinuousClock.now < deadline)
            await Task.yield()
        }
        precondition(finished == [1, 2] && captures.settings.allInOneArea == nil)
        captures.previousArea = nil
        captures.allInOneTextWithPolicy = { _, _, _, copies, cloud in precondition(!copies && !cloud) }
        select(.text, request: .none)
        precondition(captures.previousAreaTarget == nil && captures.lastRecalledArea == area)
        captures.settings.allInOneRemembersArea = true
        let clipped = CGRect(x: display.frame.minX - 10, y: display.frame.minY, width: 20, height: 10)
        var remembered = RememberedArea(area: clipped, on: display)
        captures.settings.allInOneArea = remembered
        precondition(captures.previousAreaTarget == clipped.intersection(display.frame))
        let edge = captures.displays.layout.displays.map { $0.frame.maxX }.max()!
        captures.previousArea = CGRect(x: edge + 1, y: 0, width: 10, height: 10)
        precondition(captures.previousAreaTarget == nil)
        captures.previousArea = nil
        remembered.displayFrame.origin.x += 1
        captures.settings.allInOneArea = remembered
        precondition(captures.previousAreaTarget == nil)
        captures.settings.allInOneRemembersArea = false
    }

    static func checkTranslation(_ captures: CaptureCoordinator, frame: CapturedFrame, display: DisplayInfo) {
        let area = frame.frame
        let windows = [1, 2].map { WindowTarget(id: CGWindowID($0), frame: area, ownerName: "Fixture", title: nil) }
        for cloud in [false, true] {
            let context = Context(app: "Fixture", title: nil, copiesToClipboard: false, allowsCloud: cloud, followUp: .none)
            var regions: [Bool] = [], live = 0
            captures.allInOneTranslateWithPolicy = { rect, frozen, allowed in
                precondition(rect == area && allowed == cloud)
                if let frozen { precondition(frozen.image === frame.image) }
                regions.append(frozen != nil)
            }
            captures.onTranslateWindowsWithPolicy = { targets, allowed in
                precondition(targets == windows && allowed == cloud)
                live += 1
            }
            func route(_ outcome: OverlayController.Outcome) {
                captures.handleAllInOneOverlayOutcome(outcome, scrollingWindowID: nil, context: context, desktopHide: nil)
            }
            route(.allInOne(.translate, area, display: display, frozen: nil))
            route(.allInOneWindows(.translate, windows, area, display: display, frozen: frame))
            route(.allInOneWindows(.translate, windows, area, display: display, frozen: nil))
            captures.allInOneTranslateWithPolicy = nil
            route(.allInOneWindows(.translate, windows, area, display: display, frozen: frame))
            precondition(regions == [false, true] && live == 2)
        }
    }

    static func checkCopyNotices(_ captures: CaptureCoordinator, frame: CapturedFrame, board: NSPasteboard) async throws {
        let files = captures.files
        let convert = files.convertClipboardPicture, encode = files.encodeClipboardPNG
        var notices: [Bool] = []
        files.copyFailed = { notices.append(false) }
        captures.onCopyWithoutHistory = { notices.append($0) }
        var options = ResolvedCaptureOptions(settings: captures.settings)
        options.clipboardFormat = .fileAndPicture
        func deliver(_ output: ScreenshotOutput, expected: Bool) async {
            options.output = output
            notices.removeAll()
            let request = CaptureFollowUp(options: options).doing(.copyWithoutHistory)
            let result = await captures.deliver(frame, appName: nil, background: .none, followUp: request)
            precondition(result == nil && notices == [expected])
        }
        let before = board.changeCount
        files.convertClipboardPicture = { _, _, _ in nil }
        await deliver(.init(addsBorder: true), expected: false)
        files.convertClipboardPicture = convert
        files.encodeClipboardPNG = { _, _ in throw ImageExporter.ExportError.cannotEncode }
        await deliver(.standard, expected: false)
        precondition(board.changeCount == before)
        notices.removeAll()
        let ordinary = await files.copy(.init(frame.image), png: nil, name: "Fixture", scale: 1, withFile: false,
                                        profile: .init(output: .standard, clipboardFormat: .pictureOnly))
        precondition(!ordinary && notices == [false])
        notices.removeAll()
        var cancel: (() -> Void)?
        files.encodeClipboardPNG = { _, _ in
            cancel?()
            throw CancellationError()
        }
        let delivery = Task {
            await captures.deliver(frame, appName: nil, background: .none,
                                   followUp: CaptureFollowUp(options: options).doing(.copyWithoutHistory))
        }
        cancel = { delivery.cancel() }
        let cancelled = await delivery.value
        cancel = nil
        precondition(cancelled == nil && delivery.isCancelled && notices.isEmpty && board.changeCount == before)
        let png = try ImageExporter.encoded(frame.image, as: .png)
        files.encodeClipboardPNG = { _, _ in
            board.clearContents()
            precondition(board.setString("Newer", forType: .string))
            return png
        }
        await deliver(.standard, expected: false)
        precondition(board.string(forType: .string) == "Newer")
        files.encodeClipboardPNG = encode
        await deliver(.standard, expected: true)
        precondition(board.data(forType: .png) != nil && board.string(forType: .fileURL) == nil)
    }
}
