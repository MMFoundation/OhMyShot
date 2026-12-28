import AppKit
import Foundation
import OMSAnnotate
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
        try await checkOrdinaryCopyRace(captures, frame: frame, board: board)
        print("Verified color and translation policies, previous-area recall, cancellation and copy feedback.")
    }

    static func checkColors(_ captures: CaptureCoordinator, display: DisplayInfo) {
        let color = ScreenColor(srgbRed: 0.3, green: 0.6, blue: 0.9)!
        let point = display.frame.origin
        let board = captures.files.pasteboard
        let before = board.changeCount
        let picker = ColorPickerCoordinator(settings: captures.settings, overlay: captures.overlay, pasteboard: board)
        for keyboard in [false, true] {
            for modifiers: NSEvent.ModifierFlags in [[], [.option]] {
                let outcome = OverlayController.Outcome.color(color, at: point, display: display, modifiers: modifiers, keyboard: keyboard)
                picker.finishContrast(outcome)
                precondition(board.changeCount == before)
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
        picker.finishContrast(.cancelled)
        precondition(board.changeCount == before)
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

    static func checkOrdinaryCopyRace(_ captures: CaptureCoordinator, frame: CapturedFrame, board: NSPasteboard) async throws {
        let settings = captures.settings
        settings.historyRetention = .never
        settings.showQuickAccess = false
        settings.saveAfterCapture = false
        settings.uploadAfterCapture = false
        settings.copyAfterCapture = true
        var options = ResolvedCaptureOptions(settings: settings)
        options.output = .init(addsBorder: true)
        options.clipboardFormat = .pictureOnly
        let files = captures.files
        let boardName = board.name.rawValue
        let convert = files.convertClipboardPicture
        files.convertClipboardPicture = { image, scale, output in
            let result = await PictureExport.clipboardPicture(image, pixelsPerPoint: scale, output: output)
            await MainActor.run {
                let board = NSPasteboard(name: .init(boardName))
                board.clearContents()
                precondition(board.setString("Newer ordinary", forType: .string))
            }
            return result
        }
        let retention = CaptureRetention(settings: settings, history: captures.history, cards: { _ in [] },
                                         editors: { [] }, recordingWindows: { [] }, uploads: { [] }, historyChanged: { _ in })
        captures.acquireDeliveryLease = { retention.acquireDeliveryLease($0) }
        let recovery = files.recovery
        recovery.suppressPresentationForChecks()
        var cards = 0, uploads = 0, notices = 0
        captures.onCaptured = { _, _ in cards += 1 }
        captures.uploadKept = { _, _ in uploads += 1 }
        files.copyFailed = { notices += 1 }
        _ = await captures.deliver(frame, appName: nil, background: .none, followUp: .none.doing(.copyWithoutHistory))
        precondition(!recovery.hasPending)
        let mask = Annotation(shape: .redaction(Redaction(rect: CGRect(x: 6, y: 2, width: 8, height: 8))),
                              style: Style(color: .black, shadow: false))
        let marked = AnnotationDocument(pixelSize: CGSize(width: frame.image.width, height: frame.image.height), scale: 1, items: [mask])
        _ = await captures.deliver(frame, appName: nil, marks: marked, background: .none, followUp: .init(options: options))
        precondition(board.string(forType: .string) == "Newer ordinary")
        precondition(recovery.count == 1 && recovery.firstProblem == .clipboardChanged)
        precondition(cards == 0 && uploads == 0 && notices == 0 && captures.history.items().isEmpty)
        files.choosePictureDestination = { _, _, _, _ in nil }
        let previousDecision = recovery.revision
        await recovery.saveAs()
        precondition(recovery.count == 1 && board.string(forType: .string) == "Newer ordinary")
        precondition(recovery.revision != previousDecision)
        await recovery.copyAgain()
        precondition(recovery.count == 1 && recovery.firstProblem == .clipboardChanged)
        files.convertClipboardPicture = { _, _, _ in nil }
        _ = await captures.deliver(frame, appName: nil, background: .none, followUp: .init(options: options).doing(.copyAndClose))
        precondition(recovery.count == 2 && cards == 0 && uploads == 0)
        files.convertClipboardPicture = convert
        await recovery.copyAgain()
        precondition(recovery.count == 1 && board.data(forType: .png) != nil && board.string(forType: .fileURL) == nil)
        // The first result must be the masked picture, never the source behind it or the second capture.
        let copied = NSBitmapImageRep(data: board.data(forType: .png)!)!
        let center = copied.colorAt(x: copied.pixelsWide / 2, y: copied.pixelsHigh / 2)!.usingColorSpace(.sRGB)!
        precondition(center.alphaComponent > 0.99 && max(center.redComponent, center.greenComponent, center.blueComponent) < 0.02)
        let beforeSave = board.changeCount
        let output = captures.history.directory.appending(path: "Recovered.png")
        files.choosePictureDestination = { _, profile, _, _ in (output, profile) }
        await recovery.saveAs()
        let saved = try Data(contentsOf: output)
        precondition(!recovery.hasPending && board.changeCount == beforeSave && !saved.isEmpty)
        try FileManager.default.removeItem(at: output)

        // A regular file in place of the folder forces History.add to fail, even when running as root.
        let folder = captures.history.directory
        try FileManager.default.removeItem(at: folder)
        try Data([1]).write(to: folder)
        settings.copyAfterCapture = false
        _ = await captures.deliver(frame, appName: nil, background: .none, followUp: .none)
        precondition(recovery.count == 1 && recovery.firstProblem == .historyFailed)
        // A failed annotated Copy must keep the flattened image without
        // opening an editor containing the unmasked source.
        var editorOpened = false
        captures.openNotKeptInEditor = { _, _, _, _, _, _ in editorOpened = true }
        files.convertClipboardPicture = { _, _, _ in nil }
        _ = await captures.deliver(frame, appName: nil, marks: marked, background: .none, followUp: .init(options: options))
        files.convertClipboardPicture = convert
        captures.openNotKeptInEditor = nil
        precondition(!editorOpened && recovery.count == 2)
        try FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        await recovery.saveAs()
        precondition(recovery.count == 1 && recovery.firstProblem == .copyFailed)
        try FileManager.default.removeItem(at: output)
        await recovery.saveAs()
        let rescued = NSBitmapImageRep(data: try Data(contentsOf: output))!
        let protected = rescued.colorAt(x: rescued.pixelsWide / 2, y: rescued.pixelsHigh / 2)!.usingColorSpace(.sRGB)!
        precondition(protected.alphaComponent > 0.99 && max(protected.redComponent, protected.greenComponent, protected.blueComponent) < 0.02)
        precondition(!recovery.hasPending && board.changeCount == beforeSave && uploads == 0 && cards == 0)
        try FileManager.default.removeItem(at: output)

        // Cancelling the name panel isn't a disk error, but it mustn't throw away a
        // finished manual capture when no other destination kept anything.
        settings.asksForFileName = true
        files.chooseFileName = { _, _, _ in nil }
        _ = await captures.deliver(frame, appName: nil, background: .none, followUp: .init(action: .save))
        precondition(recovery.count == 1 && recovery.firstProblem == .saveCancelled)
        settings.asksForFileName = false
        await recovery.saveAs()
        precondition(!recovery.hasPending && board.changeCount == beforeSave)
        try FileManager.default.removeItem(at: output)

        settings.uploadAfterCapture = true
        let practice = CaptureFollowUp(origin: .practice, deliverCard: { _, _ in cards += 1 })
        _ = await captures.deliver(frame, appName: nil, background: .none, followUp: practice)
        precondition(cards == 1 && uploads == 0 && settings.uploadAfterCapture)
        let ordinary = await captures.deliver(frame, appName: nil, background: .none, followUp: .none)
        precondition(cards == 1 && uploads == 1 && !recovery.hasPending)
        if let ordinary { files.uploadEnded(ordinary.id, failed: false) { preconditionFailure("Unnecessary lease") } }
        // A requested destination is not proof of delivery. Simulate a missing callback and
        // an upload that fails after capture delivery, before releasing the last History hold.
        files.hasLocalResult = { _ in false }
        files.uploadStarted = { _ in false }
        _ = await captures.deliver(frame, appName: nil, background: .none, followUp: .none)
        precondition(recovery.firstProblem == .uploadFailed && recovery.count == 1)
        settings.uploadAfterCapture = false
        _ = await captures.deliver(frame, appName: nil, background: .none, followUp: .init(action: .pin))
        var editorTried = false
        captures.openInEditor = { entry, _ in
            await Task.yield()
            editorTried = true
            precondition(captures.history.item(id: entry.id) != nil && captures.hasPendingManualWork)
            return false
        }
        _ = await captures.deliver(frame, appName: nil, background: .none, followUp: .init(action: .annotate))
        captures.openInEditor = nil
        precondition(editorTried && recovery.count == 3)
        for _ in 0..<3 { await recovery.saveAs() }
        precondition(!recovery.hasPending)
        settings.uploadAfterCapture = true
        files.uploadStarted = { _ in true }
        var releaseUpload: (() -> Void)?
        captures.uploadKept = { item, _ in releaseUpload = retention.acquireDeliveryLease(item.id) }
        guard let uploading = await captures.deliver(frame, appName: nil, background: .none, followUp: .none) else {
            preconditionFailure("Missing synthetic upload")
        }
        precondition(!recovery.hasPending)
        // The working file's name and History metadata alone are insufficient proof
        // of its pixel identity. Recovery must use the original rendered image.
        try Data("unrelated replacement".utf8).write(to: captures.history.fileURL(for: uploading), options: .atomic)
        files.uploadEnded(uploading.id, failed: true, acquireLease: { retention.acquireDeliveryLease(uploading.id) })
        releaseUpload?()
        let deadline = ContinuousClock.now + .seconds(5)
        while recovery.count == 0, ContinuousClock.now < deadline { await Task.yield() }
        precondition(recovery.count == 1 && recovery.firstProblem == .uploadFailed)
        precondition(captures.history.items().isEmpty && board.changeCount == beforeSave)
        await recovery.saveAs()
        precondition(!recovery.hasPending)
        let recoveredPixels = NSBitmapImageRep(data: try Data(contentsOf: output))
        precondition(recoveredPixels?.pixelsWide == frame.image.width && recoveredPixels?.pixelsHigh == frame.image.height)
        try FileManager.default.removeItem(at: output)
        // If a different quit check vetoes termination, a cancelled upload's only screenshot
        // must survive the gap between service shutdown and the recovery queue taking it.
        for quitting in [false, true] {
            guard let pending = await captures.deliver(frame, appName: nil, background: .none, followUp: .none) else {
                preconditionFailure("Missing upload-only capture")
            }
            precondition(files.hasUnreviewedSoleUpload)
            precondition(!files.confirmStoppingSoleUploads { false })
            precondition(files.hasUnreviewedSoleUpload)
            precondition(files.confirmStoppingSoleUploads { true })
            precondition(!files.hasUnreviewedSoleUpload)
            files.uploadEnded(pending.id, failed: false, cancelled: true) { retention.acquireDeliveryLease(pending.id) }
            releaseUpload?()
            precondition(captures.history.item(id: pending.id) != nil)
            files.finishUploadShutdown(quitting: quitting)
            if !quitting {
                let until = ContinuousClock.now + .seconds(5)
                while recovery.count == 0, ContinuousClock.now < until { await Task.yield() }
                precondition(recovery.count == 1 && recovery.firstProblem == .uploadFailed)
                await recovery.saveAs()
                try FileManager.default.removeItem(at: output)
            }
            precondition(captures.history.items().isEmpty && !recovery.hasPending && board.changeCount == beforeSave)
        }
        // Delay the final handoff past revocation. A manual Upload must
        // check its own destination without inheriting automatic consent.
        var permitted = true, checks = [Bool](), requested = 0
        captures.authorizeUpload = { automatic in
            checks.append(automatic)
            return { permitted }
        }
        captures.uploadKept = { _, request in precondition(request.whileAuthorized()); requested += 1 }
        settings.historyRetention = .oneWeek
        captures.onKept = nil
        let revoke = CaptureFollowUp(kept: { _ in permitted = false })
        _ = await captures.deliver(frame, appName: nil, background: .none, followUp: revoke)
        precondition(requested == 0 && checks == [true])
        settings.uploadAfterCapture = false
        permitted = true
        _ = await captures.deliver(frame, appName: nil, background: .none, followUp: .init(action: .upload))
        precondition(requested == 1 && checks == [true, false])
        // A failed save or pending upload protects the only card without a
        // misleading Copy Again badge. Successful copies need no such hold.
        settings.historyRetention = .never
        settings.showQuickAccess = true
        settings.copyAfterCapture = false
        files.hasLocalResult = { _ in true }
        var holds = [Bool]()
        files.holdUnsavedCard = { _, failed in holds.append(failed) }
        settings.asksForFileName = true
        settings.saveAfterCapture = true
        _ = await captures.deliver(frame, appName: nil, background: .none)
        settings.saveAfterCapture = false
        settings.uploadAfterCapture = true
        _ = await captures.deliver(frame, appName: nil, background: .none)
        settings.copyAfterCapture = true
        _ = await captures.deliver(frame, appName: nil, background: .none)
        precondition(holds == [false, false])
        // The user intentionally replaces the clipboard *after* Copy succeeded.
        // This must not resurrect the old picture or create another notice.
        settings.showQuickAccess = false
        settings.uploadAfterCapture = false
        files.hasLocalResult = { _ in false }
        var replacedAfterCopy = false
        let postCopy = CaptureFollowUp(kept: { _ in
            precondition(board.data(forType: .png) != nil)
            board.clearContents()
            replacedAfterCopy = board.setString("After success", forType: .string)
        }, options: options)
        _ = await captures.deliver(frame, appName: nil, background: .none, followUp: postCopy)
        precondition(replacedAfterCopy && board.string(forType: .string) == "After success")
        precondition(!recovery.hasPending && holds == [false, false])

        // Reservations and failed deliveries share a single limit. The next
        // request cannot displace the oldest screenshot even if its ID repeats.
        let pixels = try ImageExporter.encoded(frame.image, as: .png, pixelsPerPoint: 1)
        let ids = (0..<20).map { _ in UUID() }
        for id in ids {
            precondition(recovery.reserveUpload(id, png: pixels, scale: 1, profile: files.defaultProfile))
        }
        precondition(!recovery.reserveUpload(ids[0], png: pixels, scale: 1, profile: files.defaultProfile))
        recovery.resolveUpload(ids[0], recover: true)
        precondition(recovery.count == 1 && !recovery.reserveUpload(UUID(), png: pixels, scale: 1, profile: files.defaultProfile))
        for id in ids.dropFirst() { recovery.resolveUpload(id, recover: false) }
        precondition(recovery.count == 1 && recovery.reserveUpload(ids[1], png: pixels, scale: 1, profile: files.defaultProfile))
        recovery.resolveUpload(ids[1], recover: false)
        await recovery.copyAgain()
        precondition(!recovery.hasPending && board.data(forType: .png) != nil)
        print("Verified private clipboard recovery, held cards, History failure, local practice and revocation before delivery.")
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
        // Window compositing can take place between the click and deliver().
        // Copy Without History uses the same clipboard boundary as a kept shot.
        notices.removeAll()
        let pending = captures.acceptingScreenshot(.init(options: options).doing(.copyWithoutHistory))
        board.clearContents()
        precondition(board.setString("After selection", forType: .string))
        _ = await captures.deliver(frame, appName: nil, background: .none, followUp: pending)
        precondition(notices == [false] && board.string(forType: .string) == "After selection")
        precondition(!files.recovery.hasPending && captures.history.items().isEmpty)
        await deliver(.standard, expected: true)
        precondition(board.data(forType: .png) != nil && board.string(forType: .fileURL) == nil)
    }
}
