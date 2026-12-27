#if DEBUG
import AppIntents
import AppKit
import AVFoundation
import CoreMedia
import CoreGraphics
import Foundation
import ImageIO
import OMSAnnotate
import OMSCapture
import OMSCore
import OMSDesign
import OMSOCR
import OMSRecording
import OMSStudio
import OMSUI
import OSLog
import ScreenCaptureKit
import UniformTypeIdentifiers

/// Endpoints for capturing over drawn screens, never the real one unless a hook says so: the overlay drawn and timed, areas,
/// windows, All-In-One, Self-Timer, freezing, in-place annotation, and what captures take in of the desktop.
extension DebugHooks {
    /// Capture checks should exercise History and card delivery even when the person's normal
    /// settings would also export, upload, or copy a link. The upload lab uses its own follow-ups.
    var checkOptions: ResolvedCaptureOptions {
        Self.checkOptions(settings: settings)
    }

    static func checkOptions(settings: SettingsStore) -> ResolvedCaptureOptions {
        var options = ResolvedCaptureOptions(settings: settings)
        options.copies = false
        options.saves = false
        options.uploads = false
        options.hidesDesktopIcons = false
        options.background = CustomCaptureShortcut.BackgroundOverride.none
        return options
    }

    func checkFollowUp(_ source: DebugCaptureSource? = nil, done: ((HistoryItem?) -> Void)? = nil) -> CaptureFollowUp {
        var request = CaptureFollowUp(kept: checkCaptures.register, done: done, options: checkOptions)
        request.demo = source
        return request
    }

    struct InvalidCaptureOption: Error {
        let name: String
    }

    static func captureTargetID(_ name: String, in url: URL) throws(InvalidCaptureOption) -> UInt32? {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.filter { $0.name == name } ?? []
        guard !items.isEmpty else { return nil }
        guard items.count == 1, let id = items[0].value.flatMap(UInt32.init), id != 0 else {
            throw InvalidCaptureOption(name: name)
        }
        return id
    }

    static func demoSeconds(in url: URL) throws(InvalidCaptureOption) -> Int {
        guard hasParameter("seconds", in: url) else { return 3 }
        guard let delay = intParameter("seconds", in: url), SettingsStore.selfTimerDelays.contains(delay) else {
            throw InvalidCaptureOption(name: "seconds")
        }
        return delay
    }

    static func demoArea(in url: URL) throws(InvalidCaptureOption) -> CGRect? {
        let names = ["x", "y", "w", "h"]
        guard names.contains(where: { hasParameter($0, in: url) }) else { return nil }
        let points = try names.map { name throws(InvalidCaptureOption) -> CGFloat in
            guard let value = parameter(name, in: url).flatMap(Int32.init), (name != "w" && name != "h") || value > 0 else {
                throw InvalidCaptureOption(name: name)
            }
            return CGFloat(value)
        }
        return CGRect(x: points[0], y: points[1], width: points[2], height: points[3])
    }

    /// A picture's average color as hex, from a 1×1 drawing of it.
    private static func averageColor(of image: CGImage) -> String {
        guard let context = CGContext(
            data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), let data = context.data else { return "?" }
        defer { withExtendedLifetime(context) {} }
        let pixel = data.assumingMemoryBound(to: UInt8.self)
        context.interpolationQuality = .medium
        context.setBlendMode(.copy)
        context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return String(format: "#%02X%02X%02X alpha %d", pixel[0], pixel[1], pixel[2], pixel[3])
    }

    /// Returns true when `hook` was one of these.
    func handleCaptureHook(_ hook: String, _ url: URL) -> Bool {
        do {
            return try runCaptureHook(hook, url)
        } catch {
            Log.app.error("debug.\(hook, privacy: .public): invalid \(error.name, privacy: .public)")
            return true
        }
    }

    private func runCaptureHook(_ hook: String, _ url: URL) throws(InvalidCaptureOption) -> Bool {
        func count(default value: Int) throws(InvalidCaptureOption) -> Int {
            guard Self.hasParameter("n", in: url) else { return value }
            guard let count = Self.intParameter("n", in: url), count > 0 else { throw InvalidCaptureOption(name: "n") }
            return count
        }
        switch hook {
        case "capture-display":
            // save=1 also writes the last capture of each display: a picture of the real screen, so off
            // unless asked for.
            let count = try count(default: 10)
            Task { await benchmarkDisplayCaptures(count: count, saves: Self.intParameter("save", in: url) == 1) }
        case "capture-timing":
            // Times captures of the pointer's display, each read and dropped (nothing is kept or looked
            // at), n= of them 400 ms apart; activity=1 holds a user-initiated activity meanwhile, which
            // keeps App Nap away.
            // display=<id> times that display instead of the pointer's.
            let count = try count(default: 8)
            let displayID: CGDirectDisplayID? = try Self.captureTargetID("display", in: url)
            Task { await timeCaptures(count: count, holdsActivity: Self.intParameter("activity", in: url) == 1, displayID: displayID) }
        case "overlay-demo":
            // Optional px/py: the pointer in display points from the top-left corner.
            var pointer: CGPoint?
            if Self.hasParameter("px", in: url) || Self.hasParameter("py", in: url) {
                guard let x = Self.parameter("px", in: url).flatMap(Int32.init),
                      let y = Self.parameter("py", in: url).flatMap(Int32.init) else { throw InvalidCaptureOption(name: "px/py") }
                pointer = CGPoint(x: CGFloat(x), y: CGFloat(y))
            }
            // mode=window, purpose=text, select=0 (no selection, as when the overlay first appears).
            let windowMode = Self.parameter("mode", in: url) == "window"
            let purpose: OverlayController.Purpose = Self.parameter("purpose", in: url) == "text" ? .text : .screenshot
            let selects = Self.parameter("select", in: url) != "0"
            Task { await renderOverlayDemo(pointerFromTopLeft: pointer, mode: windowMode ? .window : .area, purpose: purpose, selects: selects) }
        case "capture-test":
            // A real 400×300 point region at the center of the primary display, with no automatic exports.
            if let display = displays.layout.primary {
                let rect = CGRect(x: display.frame.midX - 200, y: display.frame.midY - 150, width: 400, height: 300)
                Task { await captures.captureArea(rect, appName: "Test", copiesToClipboard: false, followUp: checkFollowUp()) }
            }
        case "capture-window-test":
            // The frontmost window of the app named `owner` (default Finder), with and without shadow.
            let owner = Self.parameter("owner", in: url) ?? "Finder"
            Task { await testWindowCapture(owner: owner) }
        case "bench-overlay":
            // freeze=1 measures a frozen overlay, which appears once the pointer's display is captured.
            let count = try count(default: 10)
            Task { await benchmarkOverlay(count: count, freezes: Self.intParameter("freeze", in: url) == 1) }
        case "inplace-demo":
            // In-place annotation over a drawn screen, never the real one: x, y, w, h choose the area in
            // the display's points from its top-left corner (default: just around the drawn page).
            let area = try Self.demoArea(in: url)
            Task { await openInPlaceDemo(area: area) }
        case "freeze-demo":
            // A frozen screenshot over drawn screens, never the real one, chosen without the mouse and kept
            // off the clipboard: logs whether what was kept is the frozen selection, then removes it. x, y,
            // w, h choose the area in the display's points from its top-left corner (default: the page);
            // span=1 takes an area across the edge two displays share, span=2 the same at the lower of
            // their bottom edges, reaching where no display is.
            let area = try Self.demoArea(in: url)
            let span = Self.hasParameter("span", in: url) ? Self.intParameter("span", in: url) : 0
            guard let span, (0...2).contains(span) else { throw InvalidCaptureOption(name: "span") }
            Task { await runFreezeDemo(area: area, span: span) }
        case "window-wallpaper-demo":
            // The drawn page as a window centered on the pointer's display, put on the desktop picture around it as a
            // window screenshot would be; writes window-wallpaper.png to the snapshot folder (it holds a piece of the
            // wallpaper, nothing else of the screen) and keeps nothing in the history.
            Task {
                let layout = displays.layout
                guard let display = layout.display(at: NSEvent.mouseLocation) ?? layout.primary, let page = DebugPanelDemo.image() else { return }
                let size = DebugPanelDemo.size
                let frame = CGRect(x: display.frame.midX - size.width / 2, y: display.frame.midY - size.height / 2, width: size.width, height: size.height)
                guard let picture = await captures.debugWindowOnWallpaper(page, frame: frame, displayID: display.id) else {
                    return Log.app.notice("debug.window-wallpaper-demo: no picture")
                }
                let url = Self.snapshotDirectory.appending(path: "window-wallpaper.png")
                do {
                    try await Self.writeSnapshot(picture, to: url)
                    Log.app.notice("debug.window-wallpaper-demo \(url.path(percentEncoded: false), privacy: .public) \(picture.width, privacy: .public)x\(picture.height, privacy: .public)")
                } catch {
                    Log.app.error("debug.window-wallpaper-demo snapshot failed: \(error.localizedDescription, privacy: .public)")
                }
            }
        case "allinone-render":
            // All-In-One behind the desktop picture, captured alone: part=setup (the framed area and its bar, default) or
            // part=modes (the bar before an area); mode=dark; upload=0 without the Upload chip. Writes allinone-<part>.png.
            let setup = Self.parameter("part", in: url) != "modes"
            let window = AllInOneRenders.hiddenWindow(
                setup: setup, dark: Self.parameter("mode", in: url) == "dark", offersUpload: Self.intParameter("upload", in: url) != 0,
                showsCopy: Self.intParameter("copy", in: url) != 0,
                marksText: Self.intParameter("text", in: url) == 1,
                actions: (Self.parameter("act", in: url) ?? "").split(separator: ",").map(String.init)
            )
            Task {
                await captureHiddenWindow(window, name: setup ? "allinone-setup" : "allinone-modes")
                window.close()
            }
        case "selftimer-demo":
            // Self-Timer over a drawn screen, never the real one: the area chosen without the mouse on drawn
            // frames, the countdown shown over an app-drawn backdrop with a picture of the display taken
            // partway (selftimer-demo-<display>-<light|dark>.png), and at zero the drawn area delivered in place of a
            // capture, clipboard untouched, checked, and removed. seconds= sets the delay (default 3).
            let seconds = try Self.demoSeconds(in: url)
            Task { await runSelfTimerDemo(seconds: seconds) }
        case "inplace-act":
            // Acts on the in-place annotation: tool=<tool>, drag=x1,y1,x2,y2 (display points from the
            // top-left), shift=1, clicks=2, key=<characters>&code=<key code>[&cmd=1], type=<text>, redactall=1,
            // action=undo|redo|copy|save|cancel|openInEditor. Logs a summary.
            actInPlace { Self.parameter($0, in: url) }
        case "allinone-demo":
            // All-In-One on drawn screens (never the real one), the clipboard left alone: the area (x, y, w, h in the
            // display's points from its top-left corner) is framed, then `key` is pressed in the frame (return, cmd-c,
            // e, p, o, s, r, f, escape…; default return). A capture is compared with the frozen area and removed; text
            // and scrolling only log what would be read or scrolled. Translation and Self-Timer never run.
            // ahead=1 hands the area to All-In-One as the URL API does instead of dragging it; drag=0 neither hands nor
            // drags one, so the area remembered from the last run comes back; keep=1 leaves the area it took
            // remembered (else the one remembered before is left alone).
            let area = try Self.demoArea(in: url)
            let key = Self.parameter("key", in: url) ?? "return"
            let ahead = Self.intParameter("ahead", in: url) == 1
            let drags = Self.intParameter("drag", in: url) != 0
            let keeps = Self.intParameter("keep", in: url) == 1
            // hold=1 presses nothing and leaves the frame up, for allinone-act and snapshots; escape ends it.
            let holds = Self.intParameter("hold", in: url) == 1
            Task {
                await runAllInOneDemo(
                    area: area, key: key, ahead: ahead,
                    drags: drags, keepsArea: keeps, holds: holds
                )
            }
        case "allinone-act":
            // key=… presses a key in All-In-One's frame; none logs what is framed.
            guard overlay.debugDemoIsActive else {
                Log.app.error("debug.allinone-act: no active demo")
                return true
            }
            let key = Self.parameter("key", in: url)
            let state = overlay.debugAllInOneSetup(key) ?? "nothing framed"
            Log.app.notice("debug.allinone-act \(key ?? "state", privacy: .public): \(state, privacy: .public)")
        case "overlay-state":
            // Whether the overlay is up and has the keyboard, and who is in front: for runs started from Shortcuts.
            let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "none"
            Log.app.notice("debug.overlay-state active=\(overlay.isActive, privacy: .public) appActive=\(NSApp.isActive, privacy: .public) key=\(NSApp.keyWindow.map { String(describing: type(of: $0)) } ?? "none", privacy: .public) front=\(front, privacy: .public) panels \(overlay.panelStates, privacy: .public)")
        case "overlay-select":
            // Chooses an area in the open overlay as a drag would: x, y, w, h in the pointer's display's points from its
            // top-left corner.
            guard let rect = try Self.demoArea(in: url) else { throw InvalidCaptureOption(name: "x/y/w/h") }
            if let display = displays.layout.display(at: NSEvent.mouseLocation) ?? displays.layout.primary {
                let area = DebugToolsDemo.global(rect, on: display)
                overlay.simulateSelection(area)
                Log.app.notice("debug.overlay-select \(NSStringFromRect(area), privacy: .public) active=\(overlay.isActive, privacy: .public)")
            }
        case "copy-after-capture":
            // value=0|1 sets the Dev app's Copy after capture and after recording, so a scripted capture leaves the
            // clipboard alone; put it back afterwards.
            if let value = Self.intParameter("value", in: url) {
                settings.copyAfterCapture = value == 1
                settings.copyAfterRecording = value == 1
            }
            Log.app.notice("debug.copy-after-capture \(settings.copyAfterCapture, privacy: .public)")
        case "hide-chrome-check":
            // The display under the pointer captured as it is, without the menu bar, and without the Dock (Settings ›
            // Screenshots › Hide), and its wallpaper twice: logs how far the menu bar's band and the Dock's are from the
            // wallpaper each way (the wallpaper against itself measures a moving one); the pixels themselves are dropped.
            Task { await checkHiddenChromeInCaptures() }
        case "desktop-cover-check":
            // The covers' windows, then the display under the pointer captured as a screenshot is (covers in) and with
            // them left out: logs how much of the picture they change and where, the pixels themselves dropped.
            Log.app.notice("debug.desktop-cover \(desktopIcons.debugSummary, privacy: .public)")
            Task { await checkDesktopCoverInCaptures() }
        case "wallpaper-check":
            // Takes each display's wallpaper as Hide Desktop Icons does and logs its size, time, and average color;
            // nothing is kept or shown.
            Task {
                let start = ContinuousClock.now
                do {
                    let pictures = try await capturer.captureWallpapers(of: displays.layout.displays)
                    let elapsed = ContinuousClock.now - start
                    for display in displays.layout.displays {
                        let found = pictures[display.id].map { "\($0.width)x\($0.height), average \(Self.averageColor(of: $0))" } ?? "none"
                        Log.app.notice("debug.wallpaper-check display \(display.id, privacy: .public): \(found, privacy: .public) (all in \(elapsed.formatted(.units(allowed: [.milliseconds])), privacy: .public))")
                    }
                } catch {
                    Log.app.notice("debug.wallpaper-check failed: \(String(describing: error), privacy: .public)")
                }
            }
        default:
            return false
        }
        return true
    }

    /// Same nearest-rank convention as Scripts/performance.py.
    static func displayCaptureP95(sorted: [Double]) -> Double {
        sorted[Int(ceil(0.95 * Double(sorted.count))) - 1]
    }

    /// Captures every display `count` times and logs per-display timing and the output size; the
    /// last capture of each display is saved next to the window snapshots.
    func benchmarkDisplayCaptures(count: Int, saves: Bool) async {
        for display in displays.layout.displays {
            var durations: [Double] = []
            var last: CapturedFrame?
            for _ in 0..<max(count, 1) {
                let probe = LatencyProbe("capture.display")
                do {
                    last = try await capturer.captureDisplay(display)
                } catch {
                    probe.discard()
                    Log.app.error("debug.capture display=\(display.id, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
                    return
                }
                durations.append(probe.end())
            }
            let sorted = durations.sorted()
            let first = durations.first ?? 0
            let p50 = sorted[(sorted.count - 1) / 2]
            let p95 = Self.displayCaptureP95(sorted: sorted)
            let size = last.map { "\($0.image.width)x\($0.image.height)" } ?? "?"
            Log.app.notice("debug.capture.summary display=\(display.id, privacy: .public) n=\(sorted.count, privacy: .public) first=\(first, format: .fixed(precision: 1), privacy: .public) p50=\(p50, format: .fixed(precision: 1), privacy: .public) p95=\(p95, format: .fixed(precision: 1), privacy: .public) max=\(sorted.last ?? 0, format: .fixed(precision: 1), privacy: .public) ms size=\(size, privacy: .public)")
            if saves, let image = last?.image {
                do {
                    try await Self.writeSnapshot(image, to: Self.snapshotDirectory.appending(path: "display-\(display.id).png"))
                } catch {
                    Log.app.error("debug.capture display=\(display.id, privacy: .public) snapshot failed: \(error.localizedDescription, privacy: .public)")
                }
            }
        }
    }

    static func captureTimings(
        count: Int, interval: Duration = .milliseconds(400), capture: () async throws -> Void
    ) async -> (durations: [Double], failures: Int) {
        var durations: [Double] = []
        var failures = 0
        for index in 0..<max(count, 0) {
            if Task.isCancelled { break }
            let probe = LatencyProbe("debug.capture-timing")
            do {
                try await capture()
                durations.append(probe.end())
            } catch {
                probe.discard()
                failures += 1
            }
            if index + 1 < count, interval > .zero {
                do { try await Task.sleep(for: interval) } catch { break }
            }
        }
        return (durations, failures)
    }

    /// How long captures of the pointer's display take with the app as it is between shortcuts (in the
    /// background, no window shown), or holding an activity that keeps App Nap away.
    func timeCaptures(count: Int, holdsActivity: Bool, displayID: CGDirectDisplayID?) async {
        let layout = displays.layout
        let target = if let displayID { layout.display(id: displayID) } else { layout.display(at: NSEvent.mouseLocation) ?? layout.primary }
        guard let display = target else {
            Log.app.error("debug.capture-timing: display unavailable")
            return
        }
        let activity = holdsActivity
            ? ProcessInfo.processInfo.beginActivity(options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical], reason: "Timing captures")
            : nil
        defer { activity.map(ProcessInfo.processInfo.endActivity) }
        let (durations, failures) = await Self.captureTimings(count: count) {
            _ = try await capturer.captureDisplay(display)
        }
        guard !durations.isEmpty else {
            Log.app.error("debug.capture-timing: no successful samples, failures=\(failures, privacy: .public)")
            return
        }
        let list = durations.map { String(format: "%.1f", $0) }.joined(separator: " ")
        Log.app.notice("debug.capture-timing activity=\(holdsActivity, privacy: .public) display=\(display.id, privacy: .public) active=\(NSApp.isActive, privacy: .public) failures=\(failures, privacy: .public) ms: \(list, privacy: .public)")
    }

    /// Opens the overlay, draws a 600×360 selection centered on the pointer's display with the pointer
    /// at its lower-right corner, captures the display including the overlay, and closes it again.
    func renderOverlayDemo(
        pointerFromTopLeft: CGPoint? = nil,
        mode: OverlayController.Mode = .area,
        purpose: OverlayController.Purpose = .screenshot,
        selects: Bool = true
    ) async {
        let layout = displays.layout
        guard canBeginDemo, let display = layout.display(at: NSEvent.mouseLocation) ?? layout.primary else { return }
        overlay.freezesScreen = false
        overlay.begin(mode: mode, purpose: purpose) { _ in }
        guard await waitForOverlayFrames(), let session = overlay.debugSessionID else { return }
        defer { if overlay.debugSessionID == session { overlay.cancel() } }
        let selection = CGRect(x: display.frame.midX - 300, y: display.frame.midY - 180, width: 600, height: 360)
        let pointer = pointerFromTopLeft.map { CGPoint(x: display.frame.minX + $0.x, y: display.frame.maxY - $0.y) }
            ?? CGPoint(x: selection.maxX, y: selection.minY)
        overlay.simulate(selection: selects ? selection : CGRect(origin: pointer, size: .zero), pointer: pointer)
        try? await Task.sleep(for: .milliseconds(60))
        guard overlay.debugSessionID == session, !Task.isCancelled else { return }
        Log.app.notice("debug.overlay-demo frontmost=\(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "?", privacy: .public) panels: \(overlay.panelStates, privacy: .public)")
        do {
            let frame = try await capturer.captureDisplay(display, includingOwnWindows: true)
            guard overlay.debugSessionID == session else { return }
            let file = Self.snapshotDirectory.appending(path: "overlay-demo-\(display.id).png")
            try await Self.writeSnapshot(frame.image, to: file)
            Log.app.notice("debug.overlay-demo \(file.path(percentEncoded: false), privacy: .public)")
        } catch {
            Log.app.error("debug.overlay-demo failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Opens and closes the overlay `count` times; read the results with Scripts/latency.sh
    /// overlay.visible and overlay.frozen.
    func benchmarkOverlay(count: Int, freezes: Bool) async {
        for _ in 0..<max(count, 1) {
            guard canBeginDemo, !Task.isCancelled else { return }
            overlay.freezesScreen = freezes
            overlay.begin { _ in }
            guard await waitForOverlayFrames() else { return }
            overlay.cancel()
            try? await Task.sleep(for: .milliseconds(150))
        }
        Log.app.notice("debug.bench-overlay done n=\(count, privacy: .public)")
    }

    func testWindowCapture(owner: String) async {
        let layout = displays.layout
        guard let target = WindowCatalog.snapshot(layout: layout).first(where: { $0.ownerName == owner }) else {
            let owners = Set(WindowCatalog.snapshot(layout: layout).map(\.ownerName)).sorted().joined(separator: ", ")
            Log.app.error("debug.window-test no window owned by \(owner, privacy: .public); on screen: \(owners, privacy: .public)")
            return
        }
        for shadow in [true, false] {
            do {
                let frame = try await capturer.captureWindow(target, shadow: shadow, layout: layout)
                let alpha = frame.image.alphaInfo
                let hasAlpha = alpha != .none && alpha != .noneSkipFirst && alpha != .noneSkipLast
                let file = Self.snapshotDirectory.appending(path: "window-test-\(shadow ? "shadow" : "plain").png")
                try await Self.writeSnapshot(frame.image, to: file)
                Log.app.notice("debug.window-test shadow=\(shadow, privacy: .public) frame=\(Int(target.frame.width), privacy: .public)x\(Int(target.frame.height), privacy: .public)pt image=\(frame.image.width, privacy: .public)x\(frame.image.height, privacy: .public) alpha=\(hasAlpha, privacy: .public)")
            } catch {
                Log.app.error("debug.window-test failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private func drawnScreens() -> (layout: DisplayLayout, display: DisplayInfo, frames: [CGDirectDisplayID: CapturedFrame])? {
        let layout = displays.layout
        guard canBeginDemo, let display = layout.display(at: NSEvent.mouseLocation) ?? layout.primary,
              let frames = Self.demoFrames(in: layout, draw: { DebugPanelDemo.screen(for: $0, page: $0.id == display.id) }) else {
            Log.app.error("debug.capture-demo: overlay busy or drawn frames unavailable")
            return nil
        }
        return (layout, display, frames)
    }

    /// The request's own completion runs once, including when a held session is cancelled. Other
    /// deliveries and retention can change the History list while a selection is open.
    private func checkDemo(_ name: String, entry: HistoryItem?, expected: CGImage, detail: String = "") {
        guard let entry else {
            Log.app.notice("debug.\(name, privacy: .public) kept nothing")
            return
        }
        guard let current = checkCaptures.current(entry),
              let source = CGImageSourceCreateWithURL(captures.history.fileURL(for: current) as CFURL, nil),
              let kept = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            Log.app.error("debug.\(name, privacy: .public) capture changed, expired, or unreadable")
            return
        }
        let difference = Self.pixelDifference(kept, expected)
        Log.app.notice("debug.\(name, privacy: .public) kept \(kept.width, privacy: .public)x\(kept.height, privacy: .public), expected \(expected.width, privacy: .public)x\(expected.height, privacy: .public), largest channel difference \(difference.map(String.init) ?? "n/a (sizes differ)", privacy: .public) \(detail, privacy: .public)")
        checkCaptures.remove(current)
    }

    /// In-place annotation on a drawn screen: every display shows a plain desktop, the pointer's the demo
    /// page too, so nothing on the real screen is recorded. Its copy never reaches the clipboard.
    func openInPlaceDemo(area: CGRect?) async {
        guard let (_, display, frames) = drawnScreens(), overlay.injectDemoFrames(frames) else { return }
        captures.annotateArea(copiesToClipboard: false, options: checkOptions)
        guard await waitForOverlayFrames(), let session = overlay.debugSessionID else { return }
        let chosen = area ?? DebugPanelDemo.pageRect(on: display).insetBy(dx: -24, dy: -24)
        overlay.simulateAnnotation(selection: CGRect(
            x: display.frame.minX + chosen.minX, y: display.frame.maxY - chosen.maxY, width: chosen.width, height: chosen.height
        ))
        try? await Task.sleep(for: .milliseconds(100))
        guard overlay.debugSessionID == session else { return }
        if let view = captures.inPlaceView {
            Log.app.notice("debug.inplace-demo \(view.debugSummary, privacy: .public)")
        } else {
            Log.app.error("debug.inplace-demo did not start: annotating=\(self.overlay.isAnnotating, privacy: .public)")
        }
    }

    func runFreezeDemo(area: CGRect?, span: Int) async {
        guard let (layout, display, frames) = drawnScreens() else { return }
        let rect: CGRect
        if span > 0 {
            guard let spanning = layout.displays.lazy.compactMap({ other in
                other.id == display.id ? nil : Self.areaAcross(display, other, atBottom: span == 2)
            }).first else {
                Log.app.error("debug.freeze-demo: no two displays share an edge")
                return
            }
            rect = spanning
        } else {
            let chosen = area ?? DebugPanelDemo.pageRect(on: display)
            rect = CGRect(x: display.frame.minX + chosen.minX, y: display.frame.maxY - chosen.maxY, width: chosen.width, height: chosen.height)
        }
        // Do not allocate a stitching canvas larger than the displays the drag could cover.
        let bounds = layout.displays.reduce(CGRect.null) { $0.union($1.frame) }
        guard rect.width <= bounds.width, rect.height <= bounds.height else {
            Log.app.error("debug.freeze-demo: area exceeds the display layout")
            return
        }
        // What the frozen screens hold under the area: one display's crop, or each one's put together.
        let parts = layout.displays.compactMap { frames[$0.id]?.cropped(to: rect) }
        let scale = layout.displays.filter { !$0.frame.intersection(rect).isEmpty }.map(\.pixelsPerPoint).max() ?? 2
        guard let expected = parts.count == 1 ? parts.first : CapturedFrame.stitched(parts, covering: rect, pixelsPerPoint: scale) else { return }
        guard overlay.injectDemoFrames(frames) else { return }
        let count = parts.count
        let request = checkFollowUp(.frozen) { entry in
            checkDemo("freeze-demo", entry: entry, expected: expected.image, detail: "from \(count) display(s)")
        }
        captures.captureArea(followUp: request)
        guard await waitForOverlayFrames(), let session = overlay.debugSessionID else { return }
        overlay.simulateSelection(rect)
        if overlay.debugSessionID == session { captures.cancelRequest(request.requestID) }
    }

    func runAllInOneDemo(area: CGRect?, key: String, ahead: Bool, drags: Bool = true, keepsArea: Bool = false, holds: Bool = false) async {
        guard let (_, display, frames) = drawnScreens() else { return }
        let chosen = area ?? DebugPanelDemo.pageRect(on: display)
        let rect = CGRect(x: display.frame.minX + chosen.minX, y: display.frame.maxY - chosen.maxY, width: chosen.width, height: chosen.height)
        guard let expected = frames[display.id]?.cropped(to: rect), overlay.injectDemoFrames(frames) else { return }
        let request = checkFollowUp(.allInOne(keepsArea: keepsArea)) { entry in
            let kept = settings.allInOneArea.map { NSStringFromRect($0.area) } ?? "none"
            checkDemo("allinone-demo", entry: entry, expected: expected.image, detail: "remembered \(kept)")
        }
        let context = CaptureCoordinator.OverlayCaptureContext(
            app: "Demo", title: nil, copiesToClipboard: false, allowsCloud: false, followUp: request
        )
        captures.allInOne(choosing: ahead ? rect : nil, freezes: true, context: context)
        guard await waitForOverlayFrames(), let session = overlay.debugSessionID else { return }
        if !ahead, drags { overlay.simulateSelection(rect) }
        for _ in 0..<20 where overlay.debugSessionID == session && overlay.debugAllInOneSetup(nil) == nil {
            do { try await Task.sleep(for: .milliseconds(25)) } catch { break }
        }
        guard overlay.debugSessionID == session else { return }
        guard !Task.isCancelled else { return captures.cancelRequest(request.requestID) }
        let framed = overlay.debugAllInOneSetup(nil) ?? "nothing framed"
        Log.app.notice("debug.allinone-demo framed: \(framed, privacy: .public), key window \(NSApp.keyWindow.map { String(describing: type(of: $0)) } ?? "none", privacy: .public), first responder \(NSApp.keyWindow?.firstResponder.map { String(describing: type(of: $0)) } ?? "none", privacy: .public)")
        if holds { return }
        _ = overlay.debugAllInOneSetup(key)
        try? await Task.sleep(for: .milliseconds(150))
        if overlay.debugSessionID == session {
            let recording = overlay.debugRecordingSetup(nil)
            let keyWindow = NSApp.keyWindow.map { String(describing: type(of: $0)) } ?? "none"
            Log.app.notice("debug.allinone-demo still open after \(key, privacy: .public): recording bar \(recording ?? "none", privacy: .public), app active \(NSApp.isActive, privacy: .public), key window \(keyWindow, privacy: .public), first responder \(NSApp.keyWindow?.firstResponder.map { String(describing: type(of: $0)) } ?? "none", privacy: .public); cancelled")
            overlay.cancel()
        }
    }

    /// The display under the pointer captured with the desktop covers (as every screenshot is) and without them: how
    /// many of its pixels the covers change, and the box around them. Nothing is kept.
    func checkDesktopCoverInCaptures() async {
        let layout = displays.layout
        guard let display = layout.display(at: NSEvent.mouseLocation) ?? layout.primary else { return }
        do {
            let covered = try await capturer.captureDisplay(display)
            let included = capturer.includedWindowIDs
            let covers = desktopIcons.windowIDs
            capturer.includedWindowIDs = { included?().subtracting(covers) ?? [] }
            defer { capturer.includedWindowIDs = included }
            let bare = try await capturer.captureDisplay(display)
            let (count, box) = Self.differingPixels(covered.image, bare.image)
            Log.app.notice("debug.desktop-cover capture of display \(display.id, privacy: .public) with covers \(covers.sorted().map(String.init).joined(separator: ","), privacy: .public): \(count, privacy: .public) of every 16 pixels differ from the capture without them, within \(box.map { NSStringFromRect($0) } ?? "nothing", privacy: .public) (pixels of the display, top left)")
            // The same way of letting the covers in (this app left out, its covers excepted), with every other app's
            // windows left out too, so the desktop shows even where windows hide it.
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let scDisplay = content.displays.first(where: { $0.displayID == display.id }) else { return }
            let keeps: Set<String> = ["com.apple.finder", "com.apple.WindowManager", "com.apple.dock"]
            let others = content.applications.filter { !keeps.contains($0.bundleIdentifier) && !$0.bundleIdentifier.contains("Wallpaper") }
            let coverWindows = content.windows.filter { covers.contains($0.windowID) }
            func desktop(_ excepting: [SCWindow]) async throws -> CGImage? {
                let filter = SCContentFilter(display: scDisplay, excludingApplications: others, exceptingWindows: excepting)
                if #available(macOS 26, *) {
                    let configuration = SCScreenshotConfiguration()
                    configuration.showsCursor = false
                    configuration.dynamicRange = .sdr
                    configuration.width = Int(display.pixelSize.width)
                    configuration.height = Int(display.pixelSize.height)
                    return try await SCScreenshotManager.captureScreenshot(contentFilter: filter, configuration: configuration).sdrImage
                }
                let configuration = SCStreamConfiguration()
                configuration.showsCursor = false
                configuration.captureDynamicRange = .SDR
                configuration.width = Int(display.pixelSize.width)
                configuration.height = Int(display.pixelSize.height)
                return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
            }
            guard let withCovers = try await desktop(coverWindows), let withoutCovers = try await desktop([]) else { return }
            let (shown, shownBox) = Self.differingPixels(withCovers, withoutCovers)
            let wallpaper = try await capturer.captureWallpapers(of: [display])[display.id]
            let (off, _) = wallpaper.map { Self.differingPixels(withCovers, $0) } ?? (-1, nil)
            Log.app.notice("debug.desktop-cover desktop alone (\(others.count, privacy: .public) apps left out, \(coverWindows.count, privacy: .public) cover window(s) found): \(shown, privacy: .public) of every 16 pixels differ with the covers excepted, within \(shownBox.map { NSStringFromRect($0) } ?? "nothing", privacy: .public); with them, \(off, privacy: .public) differ from the bare wallpaper")
        } catch {
            Log.app.error("debug.desktop-cover capture failed: \(String(describing: error), privacy: .public)")
        }
    }

    /// The display under the pointer captured as it is, without the menu bar, and without the Dock, beside its
    /// wallpaper taken before and after: how many pixels of the menu bar's band (whole, and its outer thirds, clear of
    /// other apps' notch windows) and of the Dock's band differ each way. Nothing is kept. On macOS 27 the band left
    /// without the menu bar keeps a faint shade (mean ~12 of 255) from Window Server's "underbelly" window, which the
    /// content filter's menu-bar switch leaves in.
    func checkHiddenChromeInCaptures() async {
        let layout = displays.layout
        guard let display = layout.display(at: NSEvent.mouseLocation) ?? layout.primary else { return }
        do {
            let screen = NSScreen.screens.first { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == display.id }
            let band = Int((screen.map { $0.frame.maxY - $0.visibleFrame.maxY } ?? 24) * display.backingScale)
            let dockBand = Int((screen.map { $0.visibleFrame.minY - $0.frame.minY } ?? 0) * display.backingScale)
            let wallpaperBefore = try await capturer.captureWallpapers(of: [display])[display.id]
            let plain = try await capturer.captureDisplay(display)
            let noMenuBar = try await capturer.captureDisplay(display, hiding: HiddenChrome(menuBar: true))
            let noDock = try await capturer.captureDisplay(display, hiding: HiddenChrome(dock: true))
            let wallpaperAfter = try await capturer.captureWallpapers(of: [display])[display.id]
            func top(_ image: CGImage?, _ height: Int) -> CGImage? {
                guard let image, height > 0 else { return nil }
                return image.cropping(to: CGRect(x: 0, y: 0, width: image.width, height: height))
            }
            func bottom(_ image: CGImage?, _ height: Int) -> CGImage? {
                guard let image, height > 0 else { return nil }
                return image.cropping(to: CGRect(x: 0, y: image.height - height, width: image.width, height: height))
            }
            func compare(_ first: CGImage?, _ second: CGImage?) -> String {
                guard let first, let second else { return "n/a" }
                let samples = ((first.width + 3) / 4) * ((first.height + 3) / 4)
                let (count, box) = Self.differingPixels(first, second)
                return "\(count)/\(samples)\(box.map { " in " + NSStringFromRect($0) } ?? "")"
            }
            let w = wallpaperAfter
            // Outside the notch's middle third: the menu bar's own items, without other apps' notch windows.
            func sides(_ image: CGImage?) -> [CGImage] {
                guard let image = top(image, band) else { return [] }
                let third = image.width / 3
                return [CGRect(x: 0, y: 0, width: third, height: band), CGRect(x: image.width - third, y: 0, width: third, height: band)]
                    .compactMap { image.cropping(to: $0) }
            }
            func spread(_ first: CGImage?, _ second: CGImage?) -> String {
                let a = sides(first), b = sides(second)
                guard a.count == 2, b.count == 2 else { return "n/a" }
                var total = 0, samples = 0, big = 0, sum = 0
                for (x, y) in zip(a, b) {
                    guard x.width == y.width, x.height == y.height,
                          let da = Self.pixels32(x), let db = Self.pixels32(y),
                          let pa = CFDataGetBytePtr(da), let pb = CFDataGetBytePtr(db) else { return "n/a" }
                    defer { withExtendedLifetime((da, db)) {} }
                    for row in stride(from: 0, to: x.height, by: 2) {
                        for column in stride(from: 0, to: x.width, by: 2) {
                            let i = row * x.bytesPerRow + column * 4, j = row * y.bytesPerRow + column * 4
                            let d = (0..<3).map { abs(Int(pa[i + $0]) - Int(pb[j + $0])) }.max()!
                            samples += 1; sum += d
                            if d > 8 { total += 1 }
                            if d > 48 { big += 1 }
                        }
                    }
                }
                return "mean \(samples > 0 ? sum / samples : -1), >8 \(total)/\(samples), >48 \(big)/\(samples)"
            }
            let sidesLine = "outer thirds: as is vs wallpaper \(spread(plain.image, w)), hidden vs wallpaper \(spread(noMenuBar.image, w)), wallpaper vs itself \(spread(wallpaperBefore, w))"
            let menu = sidesLine + "; " + "menu bar band \(band) px: as is vs wallpaper \(compare(top(plain.image, band), top(w, band))), hidden vs wallpaper \(compare(top(noMenuBar.image, band), top(w, band))), as is vs hidden \(compare(top(plain.image, band), top(noMenuBar.image, band))), wallpaper vs itself \(compare(top(wallpaperBefore, band), top(w, band)))"
            let dock = "Dock band \(dockBand) px: as is vs hidden \(compare(bottom(plain.image, dockBand), bottom(noDock.image, dockBand))), hidden vs wallpaper \(compare(bottom(noDock.image, dockBand), bottom(w, dockBand)))"
            Log.app.notice("debug.hide-chrome display \(display.id, privacy: .public) \(plain.image.width, privacy: .public)x\(plain.image.height, privacy: .public), wallpaper \(w.map { "\($0.width)x\($0.height)" } ?? "none", privacy: .public); \(menu, privacy: .public); \(dock, privacy: .public)")
        } catch {
            Log.app.error("debug.hide-chrome capture failed: \(String(describing: error), privacy: .public)")
        }
    }

    private static func pixels32(_ image: CGImage) -> CFData? {
        guard image.bitsPerPixel == 32, image.bitsPerComponent == 8, image.bytesPerRow > 0,
              image.bytesPerRow / 4 >= image.width, let data = image.dataProvider?.data else { return nil }
        // A crop can end immediately after the last visible pixel, without the rest of the stride.
        let length = CFDataGetLength(data), visible = image.width * 4
        guard length >= visible, (length - visible) / image.bytesPerRow >= image.height - 1 else { return nil }
        return data
    }

    /// Pixels (every fourth row and column) whose channels differ by more than 8, and the box around them in the
    /// pictures' pixels from the top left.
    static func differingPixels(_ first: CGImage, _ second: CGImage) -> (count: Int, box: CGRect?) {
        guard first.width == second.width, first.height == second.height,
              let a = pixels32(first), let b = pixels32(second),
              let pa = CFDataGetBytePtr(a), let pb = CFDataGetBytePtr(b) else { return (-1, nil) }
        defer { withExtendedLifetime((a, b)) {} }
        var count = 0
        var box = CGRect.null
        for y in stride(from: 0, to: first.height, by: 4) {
            for x in stride(from: 0, to: first.width, by: 4) {
                let i = y * first.bytesPerRow + x * 4, j = y * second.bytesPerRow + x * 4
                if (0..<3).contains(where: { abs(Int(pa[i + $0]) - Int(pb[j + $0])) > 8 }) {
                    count += 1
                    box = box.union(CGRect(x: x, y: y, width: 4, height: 4))
                }
            }
        }
        return (count, box.isNull ? nil : box)
    }

    /// An area 600 × 400 points across the edge two displays share, in the middle of the stretch they
    /// share, or with `atBottom` from the lower of their bottom edges, so part of it lies where no
    /// display is. Nil when they share no edge.
    private static func areaAcross(_ first: DisplayInfo, _ second: DisplayInfo, atBottom: Bool) -> CGRect? {
        let a = first.frame, b = second.frame
        let sideBySide = abs(a.minX - b.maxX) < 1 || abs(b.minX - a.maxX) < 1
        let stacked = abs(a.minY - b.maxY) < 1 || abs(b.minY - a.maxY) < 1
        if sideBySide {
            let edge = abs(a.minX - b.maxX) < 1 ? a.minX : a.maxX
            let low = max(a.minY, b.minY), high = min(a.maxY, b.maxY)
            guard high - low >= 400 else { return nil }
            let y = atBottom ? min(a.minY, b.minY) : (low + high) / 2 - 200
            return CGRect(x: edge - 300, y: y, width: 600, height: 400)
        }
        if stacked {
            let edge = abs(a.minY - b.maxY) < 1 ? a.minY : a.maxY
            let low = max(a.minX, b.minX), high = min(a.maxX, b.maxX)
            guard high - low >= 600 else { return nil }
            let x = atBottom ? min(a.minX, b.minX) : (low + high) / 2 - 300
            return CGRect(x: x, y: edge - 200, width: 600, height: 400)
        }
        return nil
    }

    /// Self-Timer on drawn screens. The backdrop under the countdown is the drawn page too, so neither the
    /// picture taken partway nor the countdown's glass holds anything of the real screen.
    func runSelfTimerDemo(seconds: Int) async {
        guard SettingsStore.selfTimerDelays.contains(seconds), let (_, display, frames) = drawnScreens(),
              let drawn = frames[display.id] else { return }
        let rect = DebugToolsDemo.global(DebugPanelDemo.pageRect(on: display), on: display)
        guard let expected = drawn.cropped(to: rect), overlay.injectDemoFrames(frames) else { return }
        let backdrop = DemoBackdropPanel(frame: display.frame, image: drawn.image)
        let request = checkFollowUp(.timer(drawn)) { entry in
            backdrop.orderOut(nil)
            checkDemo("selftimer-demo", entry: entry, expected: expected.image)
        }
        backdrop.orderFrontRegardless()
        captures.selfTimer(copiesToClipboard: false, freezes: true, delay: seconds, followUp: request)
        guard await waitForOverlayFrames() else { return }
        overlay.simulateSelection(rect)
        guard captures.debugTimerRequestID == request.requestID else {
            captures.cancelRequest(request.requestID)
            return
        }
        try? await Task.sleep(for: .milliseconds(1200))
        guard !Task.isCancelled, captures.debugTimerRequestID == request.requestID else { return }
        Log.app.notice("debug.selftimer-demo counting=1")
        do {
            let picture = try await timerSnapshot(on: display, backdrop: backdrop, requestID: request.requestID)
            let tone = NSApp.effectiveAppearance.isDark ? "dark" : "light"
            let file = Self.snapshotDirectory.appending(path: "selftimer-demo-\(display.id)-\(tone).png")
            try await Self.writeSnapshot(picture, to: file)
            Log.app.notice("debug.selftimer-demo \(file.path(percentEncoded: false), privacy: .public)")
        } catch {
            Log.app.error("debug.selftimer-demo picture failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// An unfiltered display read could include someone else's window if the countdown ends mid-shot.
    private func timerSnapshot(on display: DisplayInfo, backdrop: NSWindow, requestID: UUID) async throws -> CGImage {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        guard let timer = captures.debugTimerWindowIDs(for: requestID),
              let background = CGWindowID(exactly: backdrop.windowNumber), backdrop.isVisible,
              let screen = content.displays.first(where: { $0.displayID == display.id }) else { throw CaptureError.emptyResult }
        let ids = timer.union([background])
        let windows = content.windows.filter { $0.owningApplication?.processID == getpid() && $0.isOnScreen && ids.contains($0.windowID) }
        guard Set(windows.map(\.windowID)) == ids else { throw CaptureError.emptyResult }
        let filter = SCContentFilter(display: screen, including: windows)
        filter.includeMenuBar = false
        guard let picture = try await Self.snapshotImage(filter, pixels: display.pixelSize),
              captures.debugTimerWindowIDs(for: requestID) == timer,
              backdrop.isVisible, CGWindowID(exactly: backdrop.windowNumber) == background else { throw CaptureError.emptyResult }
        return picture
    }

    func actInPlace(_ value: (String) -> String?) {
        guard let view = captures.inPlaceView, view.window != nil else {
            Log.app.error("debug.inplace-act: no in-place annotation")
            return
        }
        let drag = value("drag")?.split(separator: ",", omittingEmptySubsequences: false).map { Double($0) ?? .nan }
        guard let clicks = Int(value("clicks") ?? "1"), clicks > 0, clicks <= Int32.max,
              let code = UInt16(value("code") ?? "0"),
              drag.map({ $0.count == 4 && $0.allSatisfy { abs($0) <= Double(Int32.max) } }) ?? true else {
            Log.app.error("debug.inplace-act: invalid drag, click count or key code")
            return
        }
        if let tool = value("tool").flatMap(AnnotationTool.init(rawValue:)) { view.session.tool = tool }
        if value("redactall") == "1" { view.session.acceptAllRedactionSuggestions() }
        if let drag {
            var modifiers: NSEvent.ModifierFlags = value("shift") == "1" ? .shift : []
            // With a drag and no key, cmd=1 holds ⌘ through the drag.
            if value("cmd") == "1", value("key") == nil { modifiers.insert(.command) }
            view.simulateDrag(
                from: CGPoint(x: drag[0], y: drag[1]), to: CGPoint(x: drag[2], y: drag[3]),
                modifiers: modifiers, clickCount: clicks
            )
        }
        if let key = value("key") {
            view.simulateKey(key, keyCode: code, modifiers: value("cmd") == "1" ? (value("shift") == "1" ? [.command, .shift] : .command) : [])
        }
        if let text = value("type") { view.simulateTyping(text) }
        let summary = view.debugSummary
        if let action = value("action") { view.simulateAction(action) }
        Log.app.notice("debug.inplace-act \(summary, privacy: .public) annotating=\(self.overlay.isAnnotating, privacy: .public)")
    }
}

/// A drawn screen behind Self-Timer's countdown in scripted checks: one level under it, above
/// everything else, and letting clicks through.
private final class DemoBackdropPanel: NSPanel {
    init(frame: CGRect, image: CGImage) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .popUpMenu
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        ignoresMouseEvents = true
        isReleasedWhenClosed = false
        animationBehavior = .none
        let view = NSView(frame: CGRect(origin: .zero, size: frame.size))
        view.wantsLayer = true
        view.layer?.contents = image
        view.layer?.contentsGravity = .resize
        contentView = view
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }
}
#endif
