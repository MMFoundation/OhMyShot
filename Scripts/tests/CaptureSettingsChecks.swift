import AppKit
import Foundation
import OMSCapture
import OMSCore
@testable import OhMyShot

/// The URL and Shortcuts preset routes use generated pixels, a temporary history and
/// a temporary export folder. No overlay, live capture, clipboard or name panel.
@main @MainActor
enum CaptureSettingsChecks {
    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        try await checkLaunchAndClose()
        let id = "CaptureSettings-\(UUID())"
        let root = URL.temporaryDirectory.appending(path: id, directoryHint: .isDirectory)
        let defaults = UserDefaults(suiteName: id)!
        defer {
            defaults.removePersistentDomain(forName: id)
            try? FileManager.default.removeItem(at: root)
        }
        let settings = SettingsStore(defaults: defaults)
        settings.playSounds = false
        settings.asksForFileName = true
        settings.saveAfterCapture = false
        settings.allInOneRemembersArea = false
        settings.fileNamePattern = "Fixture-{counter}"
        settings.exportDirectory = root.appending(path: "Output", directoryHint: .isDirectory)
        let history = HistoryStore(directory: root.appending(path: "History"))
        let files = ScreenshotFiles(settings: settings, history: history)
        let displays = DisplayTopology()
        let capturer = ScreenCapturer(content: ShareableContentCache())
        let captures = CaptureCoordinator(
            settings: settings, displays: displays, capturer: capturer,
            overlay: OverlayController(topology: displays, capturer: capturer), history: history, files: files
        )
        let canvas = CGContext(data: nil, width: 20, height: 12, bitsPerComponent: 8, bytesPerRow: 0,
                               space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let area = CGRect(x: 0, y: 0, width: 20, height: 12)
        canvas.setFillColor(gray: 0.25, alpha: 1)
        canvas.fill(area)
        let frame = CapturedFrame(image: canvas.makeImage()!, hdrImage: nil, displayID: 0, frame: area)
        var preset = CustomCaptureShortcut(name: "Fixture", mode: .fullscreen)
        preset.afterCapture.save = true
        preset.afterCapture.copy = false
        preset.afterCapture.upload = false
        preset.afterCapture.showQuickAccess = false
        preset.output.format = .png
        let url = URL(string: "ohmyshot://run-preset?name=Fixture")!
        guard case .runPreset(let byName) = try AutomationURLParser.parseAction(url, scheme: "ohmyshot").get() else {
            preconditionFailure("Expected the URL to select a preset.")
        }
        // The app intent passes the selected preset's ID to the same dispatcher.
        for (index, selector) in [byName, .id(preset.id), byName].enumerated() {
            if index == 2 { preset.mode = .allInOne }
            let options = preset.resolved(with: settings)
            var request: CaptureFollowUp?
            let problem = CompositionRoot.dispatchAutomationPreset(selector, in: [preset]) { selected, source in
                precondition(selected == preset.id && source == .automation)
                request = CaptureFollowUp(preset: options, from: source)
            }
            guard problem == nil, var followUp = request else { preconditionFailure("Expected one matched preset.") }
            precondition(options.saves && !followUp.asksForName)
            precondition(!followUp.isManualScreenshot && !followUp.doing(.screenshot(.save)).isManualScreenshot)
            precondition(CaptureFollowUp(preset: options, from: .hotkey).isManualScreenshot)
            precondition(CaptureFollowUp(preset: options, from: .menu).isManualScreenshot)
            precondition(followUp.doing(.screenshot(.save)).asksForName)
            precondition(!followUp.doing(.screenshot(.copy)).asksForName)
            precondition(CaptureFollowUp(preset: options, from: .menu).asksForName)
            precondition(CaptureFollowUp(preset: options, from: .hotkey).asksForName)
            var saved = false
            followUp.savedCopy = { saved = $0 }
            let entry: HistoryItem?
            if preset.mode == .allInOne {
                var handedOff: CaptureFollowUp?
                captures.allInOneScrollWithOptions = { _, _, next, copies in
                    precondition(!copies)
                    handedOff = next
                }
                let display = DisplayInfo(id: 0, name: "Fixture", frame: area, pixelSize: area.size,
                                          backingScale: 1, maximumPotentialEDR: 1)
                captures.handleAllInOneOverlayOutcome(
                    .allInOne(.scroll, area, display: display, frozen: nil), scrollingWindowID: nil,
                    context: .init(app: nil, title: nil, copiesToClipboard: false, allowsCloud: false, followUp: followUp),
                    desktopHide: nil
                )
                guard let next = handedOff, !next.isManualScreenshot, !next.asksForName,
                      next.options == followUp.options, next.requestID == followUp.requestID else {
                    preconditionFailure("Scrolling lost the automated capture's delivery policy.")
                }
                entry = await captures.deliverScrollingCapture(
                    frame.image, area: area, pixelsPerPoint: 1, displayID: 0, appName: nil, copiesToClipboard: false, followUp: next
                )
            } else {
                entry = await captures.deliver(frame, appName: nil, copiesToClipboard: false, background: .none, followUp: followUp)
            }
            precondition(entry != nil && saved && settings.asksForFileName)
            let outputs = try FileManager.default.contentsOfDirectory(at: settings.exportDirectory, includingPropertiesForKeys: nil)
            precondition(outputs.count == index + 1)
            for output in outputs {
                let bytes = try Data(contentsOf: output)
                precondition(output.lastPathComponent.hasPrefix("Fixture-") && bytes.starts(with: [137, 80, 78, 71]))
            }
        }
        let ambiguous = CompositionRoot.dispatchAutomationPreset(byName, in: [preset, preset]) { _, _ in
            preconditionFailure("An ambiguous name must not run a preset.")
        }
        precondition(ambiguous != nil)
        print("Verified unattended preset saves by name, by ID and through scrolling with Ask for a name enabled.")
    }

    private static func checkLaunchAndClose() async throws {
        var waiting = false
        var cancelled = false
        let request = Task { @MainActor in
            waiting = true
            do {
                _ = try await ShortcutsBridge.current()
                preconditionFailure("Delivered an action before startup")
            } catch is CancellationError {
                cancelled = true
            }
        }
        let deadline = ContinuousClock.now + .seconds(5)
        while !waiting && ContinuousClock.now < deadline { await Task.yield() }
        precondition(waiting)
        request.cancel()
        while !cancelled && ContinuousClock.now < deadline { await Task.yield() }
        precondition(cancelled, "A cancelled action is still waiting for launch")
        try await request.value

        var current: NSObject? = NSObject()
        weak var first: NSObject?
        first = current
        let close = MemoryRelief.unlinkOnClose(current!) { closing in
            if current === closing { current = nil }
        }
        close()
        precondition(current == nil && first != nil)
        let replacement = NSObject()
        current = replacement
        close()
        while first != nil && ContinuousClock.now < deadline { await Task.yield() }
        precondition(first == nil && current === replacement)
    }
}
