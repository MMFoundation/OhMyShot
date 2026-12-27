import AppKit
import Foundation
import ImageIO
import OMSCapture
import OMSCore
import OMSOCR
@testable import OhMyShot

/// Model-level checks only. No overlay, hardware, AppKit windows or general pasteboard are opened.
@main @MainActor
struct DebugCaptureChecks {
    static func main() async throws {
        let suite = "DebugCaptureChecks-\(UUID())"
        let root = FileManager.default.temporaryDirectory.appending(path: suite, directoryHint: .isDirectory)
        let defaults = UserDefaults(suiteName: suite)!
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let display = DisplayInfo(id: 7, name: "Fixture", frame: CGRect(x: 0, y: 0, width: 40, height: 30),
                                  pixelSize: CGSize(width: 40, height: 30), backingScale: 1, maximumPotentialEDR: 1)
        let second = DisplayInfo(id: 8, name: "Second", frame: display.frame.offsetBy(dx: 40, dy: 0),
                                 pixelSize: display.pixelSize, backingScale: 1, maximumPotentialEDR: 1)
        let layout = DisplayLayout(displays: [display, second])
        let canvas = CGContext(data: nil, width: 40, height: 30, bitsPerComponent: 8, bytesPerRow: 0,
                               space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        canvas.setFillColor(CGColor(gray: 0.3, alpha: 1))
        canvas.fill(display.frame)
        let image = canvas.makeImage()!
        precondition(DebugHooks.demoFrames(in: layout) { $0.id == display.id ? image : nil } == nil)
        let frames = DebugHooks.demoFrames(in: layout) { _ in image }!
        precondition(frames.count == 2 && frames[second.id]?.frame == second.frame)
        try checkHistory(in: root, data: ImageExporter.encoded(image, as: .png))
        await checkAllInOne(frame: frames[display.id]!, display: display, settings: SettingsStore(defaults: defaults))
        try await checkOutput(in: root, image: image)
        try checkParameters()
        checkTextTargets(layout: layout)
        checkAccessibility()
        checkCaptureMetrics()
        print("Debug capture checks passed for ownership, routing, output, input validation, app text and accessibility.")
    }

    static func checkCaptureMetrics() {
        for (count, expected) in [(1, 1), (2, 2), (10, 10), (20, 19), (50, 48)] {
            precondition(DebugHooks.displayCaptureP95(sorted: (1...count).map(Double.init)) == Double(expected))
        }
        let full = CGContext(data: nil, width: 3839, height: 96, bitsPerComponent: 8, bytesPerRow: 15360,
                             space: CGColorSpaceCreateDeviceRGB(),
                             bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue)!.makeImage()!
        let gray = CGContext(data: nil, width: 1279, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
                             space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!.makeImage()!
        for x in [0, 2560] {
            let crop = full.cropping(to: CGRect(x: x, y: 32, width: 1279, height: 64))!
            precondition(DebugHooks.differingPixels(crop, crop).count == 0)
            precondition(DebugHooks.differingPixels(full, crop).count == -1)
            precondition(DebugHooks.differingPixels(crop, gray).count == -1)
        }
    }

    static func checkHistory(in root: URL, data: Data) throws {
        let history = HistoryStore(directory: root.appending(path: "History"))
        var removed: [UUID] = []
        let checks = DebugCaptureFixtures(history: history) { removed += $0 }
        let search = DebugCaptureFixtures(history: history) { removed += $0 }
        func add(_ owner: String, name: String = "Capture") throws -> HistoryItem {
            try history.add(data: data, name: name, fileExtension: "png", kind: .screenshot, pixelWidth: 40, pixelHeight: 30, appName: owner)
        }
        func request() -> CaptureFollowUp {
            CaptureFollowUp(kept: checks.register, done: { if let entry = $0 { checks.remove(entry) } })
        }
        let first = request(), other = request(), cancelled = request()
        let a = try add("Demo"), b = try add("Demo")
        first.kept?(a)
        other.kept?(b)
        let ordinary = try ["Demo", "Test", "OhMyShot Test"].map { try add($0) }
        cancelled.finish(nil)
        cancelled.finish(ordinary.last)
        other.finish(b)
        precondition(removed == [b.id] && checks.current(a) != nil)
        first.finish(a)
        precondition(removed == [b.id, a.id])
        let expired = try add("Test", name: "Reused")
        checks.register(expired)
        precondition(history.deleteIfPresent(expired))
        let reused = try add("Test", name: "Reused")
        precondition(expired.fileName == reused.fileName && reused.id != expired.id)
        checks.remove(expired)
        let replaced = try add("Test")
        checks.register(replaced)
        try data.write(to: history.fileURL(for: replaced), options: .atomic)
        let overwritten = try add("Demo")
        let file = history.fileURL(for: overwritten)
        let date = Date(timeIntervalSince1970: 1_600_000_000)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
        checks.register(overwritten)
        precondition(checks.current(overwritten) != nil)
        let writer = try FileHandle(forWritingTo: file)
        try writer.write(contentsOf: Data([data[0] ^ 1]))
        try writer.close()
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
        precondition(checks.current(overwritten) == nil)
        checks.remove(overwritten)
        precondition(!removed.contains(overwritten.id))
        let favorite = try add("Demo")
        checks.register(favorite)
        _ = try history.setFavorite(true, of: favorite)
        let test = try add("OhMyShot Test"), capture = try add("Test")
        search.register(test)
        checks.register(capture)
        precondition(search.removeAll() == 1 && removed.last == test.id && checks.current(capture) != nil)
        precondition(checks.removeAll() == 1 && removed.last == capture.id)
        let survivors = ordinary + [reused, replaced, favorite, overwritten]
        precondition(Set(history.items().map(\.id)) == Set(survivors.map(\.id)))
        for entry in survivors {
            let bytes = try Data(contentsOf: history.fileURL(for: entry))
            precondition((entry.id == overwritten.id ? bytes != data : bytes == data) && !removed.contains(entry.id))
        }
    }

    static func checkAllInOne(frame: CapturedFrame, display: DisplayInfo, settings: SettingsStore) async {
        settings.copyAfterCapture = true
        settings.saveAfterCapture = true
        settings.uploadAfterCapture = true
        settings.copyLinkAfterUpload = true
        let options = DebugHooks.checkOptions(settings: settings)
        let profile = ScreenshotFiles.OutputProfile(output: options.output, clipboardFormat: options.clipboardFormat)
        let actions: [AllInOneChoice] = [.scroll, .text, .translate, .selfTimer(nil), .selfTimer(5), .record,
                                         .screenshot(.upload), .screenshot(.save), .screenshot(nil), .copyAndClose, .copyWithoutHistory]
        let choices = actions.map { OverlayController.Outcome.allInOne($0, frame.frame, display: display, frozen: frame) }
            + [.cancelled, .allInOne(.screenshot(nil), frame.frame, display: display, frozen: nil)]
        var normal = 0
        for held in [false, true] {
            for outcome in choices {
                var finishes = 0, deliveries = 0
                var request = CaptureFollowUp(done: { _ in finishes += 1 }, options: options)
                request.demo = .allInOne(keepsArea: false)
                let context = CaptureCoordinator.OverlayCaptureContext(
                    app: "Demo", title: nil, copiesToClipboard: false, allowsCloud: false, followUp: request
                )
                if held { await Task.yield() }
                let handled = CaptureCoordinator.handleAllInOneDemo(outcome, context: context, remember: { _, _ in
                    preconditionFailure("Demo changed the remembered area")
                }, deliver: { frozen, _, followUp in
                    deliveries += 1
                    precondition(frozen.image === frame.image && followUp.requestID == request.requestID)
                    let plan = CaptureDeliveryPlan.resolve(
                        .init(followUp: followUp, copiesToClipboard: false, copy: .asSet, savesCopy: false, showsCard: true),
                        settings: settings, defaultProfile: profile
                    )
                    precondition(!plan.copies && !plan.saves && !plan.uploads && !plan.pins && !plan.opensEditor)
                    followUp.finish(nil)
                })
                if !handled { normal += 1 }
                let expected: Int
                switch outcome {
                case .allInOne(.screenshot, _, _, .some), .allInOne(.copyAndClose, _, _, .some), .allInOne(.copyWithoutHistory, _, _, .some):
                    expected = 1
                default: expected = 0
                }
                precondition(deliveries == expected && finishes == 1 && normal == 0)
            }
        }
        let real = CaptureCoordinator.OverlayCaptureContext(app: nil, title: nil, copiesToClipboard: true, allowsCloud: true, followUp: .none)
        let intercepted = CaptureCoordinator.handleAllInOneDemo(choices[0], context: real, remember: { _, _ in }, deliver: { _, _, _ in })
        precondition(!intercepted && settings.copyAfterCapture && settings.saveAfterCapture && settings.uploadAfterCapture)
    }

    static func checkOutput(in root: URL, image: CGImage) async throws {
        var attempts = 0
        let mixed = await DebugHooks.captureTimings(count: 3, interval: .zero) {
            attempts += 1
            if attempts == 2 { throw CocoaError(.fileReadUnknown) }
        }
        precondition(mixed.durations.count == 2 && mixed.failures == 1)
        let failed = await DebugHooks.captureTimings(count: 2, interval: .zero) { throw CocoaError(.fileReadUnknown) }
        precondition(failed.durations.isEmpty && failed.failures == 2)
        let snapshot = root.appending(path: "fresh/snapshot.png")
        try await DebugHooks.writeSnapshot(image, to: snapshot)
        do {
            try await DebugHooks.writeSnapshot(image, to: snapshot.appending(path: "blocked.png"))
            preconditionFailure("A regular file cannot be a snapshot directory")
        } catch {}
        let icon = NSImage(cgImage: image, size: CGSize(width: image.width, height: image.height))
        for size in [72, 256] {
            let directory = root.appending(path: "empty-\(size)")
            DebugHooks.snapshotIcon(icon, name: "test", pixels: size, whiteBackground: size == 72, directory: directory)
            let source = CGImageSourceCreateWithURL(directory.appending(path: "test.png") as CFURL, nil)!
            let output = CGImageSourceCreateImageAtIndex(source, 0, nil)!
            precondition(output.width == size && output.height == size)
        }
    }

    static func checkParameters() throws {
        func url(_ query: String) -> URL { URL(string: "ohmyshot-dev://debug/probe?\(query)")! }
        func invalid(_ parse: () throws -> Void) {
            do { try parse(); preconditionFailure("Malformed input was accepted") } catch {}
        }
        for name in ["display", "window"] {
            let missing = try DebugHooks.captureTargetID(name, in: url("x=1"))
            let valid = try DebugHooks.captureTargetID(name, in: url("\(name)=42"))
            precondition(missing == nil && valid == 42)
            for value in ["", "=0", "=-1", "=foo", "=4294967296", "=42&\(name)=43"] {
                invalid { _ = try DebugHooks.captureTargetID(name, in: url(name + value)) }
            }
        }
        for value in ["-5", "0", "99", "abc", String(Int.max)] {
            invalid { _ = try DebugHooks.demoSeconds(in: url("seconds=\(value)")) }
        }
        invalid { _ = try DebugHooks.demoArea(in: url("x=0&y=\(Int.max)&w=30&h=40")) }
        invalid { _ = try DebugHooks.demoArea(in: url("x=0&y=1&w=-30&h=40")) }
        let delay = try DebugHooks.demoSeconds(in: url("seconds=5"))
        let area = try DebugHooks.demoArea(in: url("x=-5&y=10&w=30&h=40"))
        precondition(delay == 5 && area == CGRect(x: -5, y: 10, width: 30, height: 40))
    }

    static func checkTextTargets(layout: DisplayLayout) {
        let info: [String: Any] = [
            kCGWindowNumber as String: CGWindowID(4), kCGWindowOwnerPID as String: pid_t(12),
            kCGWindowOwnerName as String: "Fixture",
            kCGWindowBounds as String: ["X": 0, "Y": 0, "Width": 40, "Height": 20] as [String: CGFloat]
        ]
        let window = DebugHooks.appTextTarget(4, in: [info], layout: layout)!
        precondition(window.pid == 12 && DebugHooks.appTextTarget(4, in: [], layout: layout) == nil)
        precondition(DebugHooks.appTextTarget(5, in: [info], layout: layout) == nil)
        let incomplete = info.filter { $0.key != kCGWindowBounds as String }
        precondition(DebugHooks.appTextTarget(4, in: [incomplete], layout: layout) == nil)
        let fixture = AppTextLine(box: .zero, pieces: ["fixture"], app: "Fixture")
        let other = AppTextLine(box: .zero, pieces: ["unrelated"], app: "Other")
        precondition(!DebugHooks.permitsAppText(only: "Fixture", target: nil, current: nil, answers: [fixture, other]))
        precondition(!DebugHooks.permitsAppText(only: "Fixture", target: window, current: nil, answers: [fixture]))
        precondition(!DebugHooks.permitsAppText(only: "Fixture", target: window, current: window, answers: [fixture, other]))
        precondition(DebugHooks.permitsAppText(only: "Fixture", target: window, current: window, answers: [fixture]))
    }

    static func checkAccessibility() {
        let small = AccessibilityAudit.Window(name: "Small", frame: CGRect(x: 10, y: 3, width: 20, height: 40))
        let tall = AccessibilityAudit.Window(name: "Tall", frame: CGRect(x: 10, y: 3, width: 20, height: 80))
        precondition(AccessibilityAudit.matchingWindow(tall.frame, in: [small, tall])?.name == tall.name)
        precondition(AccessibilityAudit.matchingWindow(tall.frame, in: [tall, tall]) == nil)
        var deep = AccessibilityAudit.WindowReport(name: "Deep")
        for depth in 0..<60 { precondition(deep.visit(depth: depth)) }
        precondition(deep.truncatedBy.isEmpty && !deep.visit(depth: 60) && deep.truncatedBy == [.depth])
        var wide = AccessibilityAudit.WindowReport(name: "Wide")
        for _ in 0..<20_000 { precondition(wide.visit(depth: 1)) }
        precondition(wide.truncatedBy.isEmpty && !wide.visit(depth: 1) && wide.truncatedBy == [.elements])
        var report = AccessibilityAudit.Report()
        report.append(deep)
        report.append(wide)
        precondition(report.error != nil)
    }
}
