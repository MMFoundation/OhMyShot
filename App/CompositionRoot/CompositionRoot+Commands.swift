import AppKit
import Foundation
import ImageIO
import Observation
import OMSAnnotate
import OMSCapture
import OMSCore
import OMSOCR
import OMSRecording
import OMSUI
import OSLog
import UniformTypeIdentifiers

/// What the global shortcuts and the URL API's commands run.
extension CompositionRoot {
    func handle(_ shortcut: CaptureShortcut, from source: UsageTelemetry.Source, startup: HotkeyLatencyProbe? = nil) {
        let keepsLauncherOpen = StatusItemController.shouldKeepLauncherOpen(for: shortcut)
        let launcherWindowID = keepsLauncherOpen ? statusItem?.launcherWindowID : nil
        if !keepsLauncherOpen { statusItem?.dismissLauncher() }
        Log.signposter.emitEvent("hotkey")
        Log.hotkeys.notice("hotkey.\(shortcut.rawValue, privacy: .public)")
        recordUse(of: shortcut.rawValue, from: source)
        if shortcut == .captureArea, beginOnboardingCaptureIfReady() {
            startup?.mark(.cancelled)
            if keepsLauncherOpen { statusItem?.dismissLauncher() }
            return
        }
        // Ending an active session must never reopen permission repair or ask the
        // user to resolve an unrelated annotation before capture can stop.
        if (shortcut == .recordScreen || shortcut == .recordAudio) && (recordings.isRecording || recordings.isCountingDown) {
            record(shortcut)
            return
        }
        switch shortcut {
        case .liveTranslate where isLiveTranslationActive:
            liveTranslation.stop()
            return
        case .scrollingCapture where scrolling.isCapturing:
            scrolling.finish()
            return
        case .selfTimer where captures.isSelfTimerRunning:
            captures.cancelSelfTimer()
            return
        case .openHistory:
            showHistory()
            return
        case .copyLatestCapture:
            quickAccess.copyLatest()
            return
        case .annotateLatestCapture:
            annotateLatestCapture()
            return
        case .openFromClipboard:
            annotateClipboard()
            return
        case .pinFromClipboard:
            pinClipboard()
            return
        case .recognizeClipboard:
            textCapture.openClipboardImage()
            return
        case .togglePins:
            // From their shortcuts, with nothing to act on, both say so by the pointer: a beep alone, often muted, read
            // as a shortcut that did nothing. Their menu items are dimmed instead.
            if pins.isEmpty {
                failureNotice.show(String(localized: "No pins to hide or show."), near: NSEvent.mouseLocation)
            } else {
                pins.setHidden(!pins.areHidden)
            }
            return
        case .restoreRecentlyClosed:
            if quickAccess.canRestoreRecentlyClosed {
                quickAccess.restoreRecentlyClosed()
            } else {
                failureNotice.show(String(localized: "No recently closed card to restore."), near: NSEvent.mouseLocation)
            }
            return
        case .toggleDesktopIcons:
            setDesktopIconsHidden(!settings.hidesDesktopIcons)
            return
        case .pauseRecording:
            recordings.togglePause()
            return
        case .toggleRecordingMicrophone:
            recordings.toggleMicrophoneMute()
            return
        case .controlQuickAccess:
            quickAccess.focusLatest()
            return
        case .drawOnScreen:
            // Drawn over the screen, not taken from it: no Screen Recording needed.
            toggleScreenDrawing()
            return
        case .screenGuides:
            toggleScreenGuides()
            return
        case .toggleReplayOverlay:
            replay?.toggleOverlay()
            return
        case .toggleReplay where replay?.isArmed == true:
            replay?.setEnabled(false, showToast: true)
            return
        case .saveReplay:
            replay?.quickSave()
            return
        case .measure where clearsPinnedMeasurements(from: source):
            pinnedMeasurements.clear()
            return
        default:
            break
        }
        quickAccess.dismissFirstCaptureHint()
        permissions.refresh([.screenRecording])
        guard permissions.status(of: .screenRecording) == .granted else {
            startup?.mark(.failed)
            if keepsLauncherOpen { statusItem?.dismissLauncher() }
            usageTelemetry?.record(.permissionBlocked)
            showOnboarding()
            return
        }
        if isQuickRepeat(of: .builtIn(shortcut)) {
            startup?.mark(.cancelled)
            return
        }
        // Pressing the active capture mode's shortcut again toggles the overlay off; pressing a different capture
        // shortcut switches straight to the new mode without requiring Escape first.
        if handleActiveOverlaySwitch(for: .builtIn(shortcut), opensOverlay: Self.opensOverlay(shortcut)) {
            startup?.mark(.cancelled)
            if keepsLauncherOpen { statusItem?.dismissLauncher() }
            return
        }
        switch shortcut {
        case .captureArea:
            captures.captureArea(includingLauncherWindowID: launcherWindowID, startup: startup)
        case .allInOne:
            captures.allInOne(startup: startup)
        case .annotateArea:
            captures.annotateArea()
        case .pinArea:
            captures.pinArea(includingLauncherWindowID: launcherWindowID)
        case .captureAreaAndCopy:
            captures.captureArea(followUp: CaptureFollowUp(action: .copy), includingLauncherWindowID: launcherWindowID)
        case .captureAreaAndSave:
            captures.captureArea(followUp: CaptureFollowUp(action: .save), includingLauncherWindowID: launcherWindowID)
        case .captureAreaAndAnnotate:
            captures.captureArea(followUp: CaptureFollowUp(action: .annotate), includingLauncherWindowID: launcherWindowID)
        case .captureFullscreen:
            captures.captureFullscreen()
        case .captureAreaAndUpload:
            guard let followUp = followUp(for: .upload, asksForName: true) else {
                if keepsLauncherOpen { statusItem?.dismissLauncher() }
                return
            }
            captures.captureArea(followUp: followUp, includingLauncherWindowID: launcherWindowID)
        case .captureFullscreenAndUpload:
            guard let followUp = followUp(for: .upload, asksForName: true) else { return }
            captures.captureFullscreen(followUp: followUp)
        case .captureWindow:
            captures.captureWindow()
        case .selfTimer:
            captures.selfTimer()
        case .capturePreviousArea:
            captures.capturePreviousArea()
        case .captureText, .captureTextJoined, .captureTextInWindow, .captureFormula, .translateArea, .translateText:
            captures.cancelSelfTimer()
            startTextCapture(shortcut)
        case .liveTranslate:
            captures.cancelSelfTimer()
            liveTranslation.toggle()
        case .pickColor:
            captures.cancelSelfTimer()
            colorPicker.pickColor()
        case .measure:
            captures.cancelSelfTimer()
            measurer.measure()
        case .recordScreen, .recordAudio:
            captures.cancelSelfTimer()
            record(shortcut)
        case .toggleReplay:
            replay?.toggleEnabled()
        case .scrollingCapture:
            scrolling.begin()
        default:
            Log.hotkeys.notice("Not available yet: \(shortcut.rawValue, privacy: .public)")
        }
    }

    /// Starts what a Text shortcut that reads an area or a window does: Capture Text, Capture Formula, Translate Area,
    /// or Translate Text.
    private func startTextCapture(_ shortcut: CaptureShortcut) {
        switch shortcut {
        case .captureText:
            textCapture.captureText(joinLines: !settings.textRecognitionKeepsLineBreaks)
        case .captureTextJoined:
            textCapture.captureText(joinLines: true)
        case .captureTextInWindow:
            textCapture.captureText(joinLines: !settings.textRecognitionKeepsLineBreaks, opensInWindow: true)
        case .captureFormula:
            textCapture.captureFormula()
        case .translateArea:
            textCapture.translateArea()
        case .translateText:
            textCapture.translateText()
        default:
            break
        }
    }

    func startHotkeys() {
        hotkeys.installDefaultShortcutsIfNeeded()
        hotkeys.activate { [weak self] shortcut in
            let started = ContinuousClock.now
            guard let self else { return }
            let startup: HotkeyLatencyProbe?
            switch shortcut {
            case .captureArea:
                let window = settings.remembersCaptureMethod && settings.captureAreaMethod == .window
                startup = HotkeyLatencyProbe(mode: window ? .window : .area, frozen: settings.freezeScreen, start: started)
            case .allInOne:
                startup = HotkeyLatencyProbe(mode: .allInOne, frozen: settings.freezeScreen, start: started)
            default:
                startup = nil
            }
            handle(shortcut, from: .hotkey, startup: startup)
        }
        hotkeys.syncCustomShortcuts(customShortcuts.shortcuts.map(\.id)) { [weak self] id in
            self?.handleCustomShortcut(id: id, from: .hotkey)
        }
        captures.onDeliveryProfile = { [weak self] id, profile in
            guard let self, let entry = history.item(id: id) else { return }
            keepOutputProfile(profile, for: entry)
        }
        observations.append(Task { [weak self] in
            guard let self else { return }
            for await ids in observeValues({ self.customShortcuts.shortcuts.map(\.id) }) {
                self.hotkeys.syncCustomShortcuts(ids)
            }
        })
    }

    /// Runs a user-defined custom capture shortcut with its per-shortcut overrides applied over global settings.
    func handleCustomShortcut(id: UUID, from source: UsageTelemetry.Source) {
        guard let preset = customShortcuts.shortcut(id: id) else { return }
        let keepsLauncherOpen = source == .hotkey && preset.mode.keepsLauncherOpen
        let launcherWindowID = keepsLauncherOpen ? statusItem?.launcherWindowID : nil
        if !keepsLauncherOpen { statusItem?.dismissLauncher() }
        Log.signposter.emitEvent("hotkey")
        Log.hotkeys.notice("hotkey.custom.\(preset.mode.rawValue, privacy: .public)")
        recordCustomUse(mode: preset.mode, from: source)
        // The keys shown on Done or Cancel must keep working even if the preset's
        // destination was removed. Only the original request owns the result.
        switch preset.mode {
        case .scrolling where scrolling.isCapturing:
            scrolling.finish()
            return
        case .selfTimer where captures.isSelfTimerRunning:
            captures.cancelSelfTimer()
            return
        default:
            break
        }
        if isQuickRepeat(of: .custom(preset.id)) { return }
        let options = preset.resolved(with: settings, hasUploadDestination: uploads.canUpload)
        quickAccess.dismissFirstCaptureHint()
        guard canStartCustomShortcut(preset, options: options) else {
            if keepsLauncherOpen { statusItem?.dismissLauncher() }
            return
        }
        dispatchCustomShortcut(preset, options: options, launcherWindowID: launcherWindowID, from: source)
    }

    func runAutomationPreset(_ selector: AutomationURLParser.Preset) {
        if let message = Self.dispatchAutomationPreset(selector, in: customShortcuts.shortcuts, run: handleCustomShortcut) {
            NSSound.beep()
            openingNotice.show(message, near: NSEvent.mouseLocation)
        }
    }

    /// URL commands and the Shortcuts action have the same unattended delivery policy.
    static func dispatchAutomationPreset(
        _ selector: AutomationURLParser.Preset, in shortcuts: [CustomCaptureShortcut], run: (UUID, UsageTelemetry.Source) -> Void
    ) -> String? {
        let matches: [CustomCaptureShortcut]
        switch selector {
        case .id(let id): matches = shortcuts.filter { $0.id == id }
        case .name(let title): matches = shortcuts.filter { $0.displayTitle == title }
        }
        guard matches.count == 1, let preset = matches.first else {
            return matches.isEmpty
                ? String(localized: "That custom capture shortcut wasn’t found.")
                : String(localized: "More than one custom capture shortcut has that name. Use its ID instead.")
        }
        run(preset.id, .automation)
        return nil
    }

    private func canStartCustomShortcut(_ preset: CustomCaptureShortcut, options: ResolvedCaptureOptions) -> Bool {
        permissions.refresh([.screenRecording])
        guard permissions.status(of: .screenRecording) == .granted else {
            usageTelemetry?.record(.permissionBlocked)
            showOnboarding()
            return false
        }
        if handleActiveOverlaySwitch(for: .custom(preset.id), opensOverlay: preset.mode.opensOverlay) {
            return false
        }
        if options.explicitlyUploads, !uploads.canUpload {
            // No overlay comes of this press, so none is its own.
            activeOverlayShortcut = nil
            uploads.tellNoDestination()
            return false
        }
        return true
    }

    private func dispatchCustomShortcut(
        _ preset: CustomCaptureShortcut, options: ResolvedCaptureOptions, launcherWindowID: CGWindowID?, from source: UsageTelemetry.Source
    ) {
        let followUp = CaptureFollowUp(preset: options, from: source)
        switch preset.mode {
        case .area:
            dispatchAreaCustomShortcut(options: options, followUp: followUp, launcherWindowID: launcherWindowID)
        case .fullscreen:
            captures.captureFullscreen(followUp: followUp)
        case .window:
            captures.captureWindow(followUp: followUp)
        case .previousArea:
            captures.capturePreviousArea(followUp: followUp)
        case .scrolling:
            scrolling.begin(followUp: followUp, doneKeys: hotkeys.keys(forCustomShortcut: preset.id))
        case .allInOne:
            captures.allInOne(followUp: followUp, allowsCloud: source != .automation)
        case .selfTimer:
            captures.selfTimer(cancelKeys: hotkeys.keys(forCustomShortcut: preset.id), followUp: followUp)
        }
    }

    private func dispatchAreaCustomShortcut(
        options: ResolvedCaptureOptions, followUp: CaptureFollowUp, launcherWindowID: CGWindowID?
    ) {
        if options.annotate == .inPlace {
            captures.annotateArea(options: options, asksForName: followUp.asksForName, isManualScreenshot: followUp.isManualScreenshot)
        } else {
            captures.captureArea(followUp: followUp, includingLauncherWindowID: launcherWindowID)
        }
    }

    private func recordCustomUse(mode: CustomCaptureShortcut.Mode, from source: UsageTelemetry.Source) {
        let feature = switch mode {
        case .area: "captureArea"
        case .fullscreen: "captureFullscreen"
        case .window: "captureWindow"
        case .previousArea: "capturePreviousArea"
        case .scrolling: "scrollingCapture"
        case .allInOne: "allInOne"
        case .selfTimer: "selfTimer"
        }
        recordUse(of: feature, from: source)
    }

    /// Whether Measure, run from `source`, clears the measurements pinned from it rather than measure: from its shortcut or
    /// its menu item while any are pinned and no overlay is up, and never from the URL API or a Shortcuts action.
    func clearsPinnedMeasurements(from source: UsageTelemetry.Source) -> Bool {
        source != .automation && pinnedMeasurements.clearsOnShortcut(overlayIsUp: overlay.isActive || captures.preparingRequestID != nil)
    }

    /// Whether `trigger` was pressed again right after it asked for the overlay now up or on its way: that asks for the
    /// overlay again, not for it to go.
    private func isQuickRepeat(of trigger: OverlayShortcutTrigger) -> Bool {
        guard overlay.isActive || captures.preparingRequestID != nil, activeOverlayShortcut == trigger,
              let pressed = activeOverlayShortcutPressed else { return false }
        return pressed.duration(to: .now) < .milliseconds(500)
    }

    /// Cancels an active overlay when another shortcut fires; returns true if pressing the same shortcut toggled it off.
    private func handleActiveOverlaySwitch(for trigger: OverlayShortcutTrigger, opensOverlay: Bool) -> Bool {
        if overlay.isActive || captures.preparingRequestID != nil {
            let previous = activeOverlayShortcut
            guard captures.handOffAnnotation() else { return true }
            if let id = captures.preparingRequestID { captures.cancelRequest(id) }
            if overlay.isActive { overlay.cancel() }
            activeOverlayShortcut = nil
            if previous == trigger {
                return true
            }
        }
        activeOverlayShortcut = opensOverlay ? trigger : nil
        activeOverlayShortcutPressed = .now
        return false
    }

    /// Counts a feature's use in usage data, unless running it now only stops what it started: a recording or its
    /// countdown, a Self-Timer countdown, a scrolling capture, or the measurements pinned from Measure, which its shortcut
    /// and menu item clear.
    private func recordUse(of feature: String, from source: UsageTelemetry.Source) {
        let stops = switch feature {
        case "recordScreen", "recordAudio": recordings.isRecording || recordings.isCountingDown
        case "selfTimer": captures.isSelfTimerRunning
        case "scrollingCapture": scrolling.isCapturing
        case "screenGuides": isGuidesActive
        case "liveTranslate": isLiveTranslationActive
        case "toggleReplay": replay?.isArmed == true
        case "measure": clearsPinnedMeasurements(from: source)
        default: false
        }
        if !stops { usageTelemetry?.recordFeature(feature, from: source) }
    }

    /// Runs a URL API command from an approved caller, as CleanShot X runs it under the same name and parameters, and a
    /// shortcut's. `done` is told the record of a capture command's capture once it is kept, or nil when none is: it was
    /// cancelled or failed, or never began (no Screen Recording, an area on no display, an upload with nowhere to go). Any
    /// other command keeps no capture, and tells it nil at once. `kept` is told the record as soon as the capture is
    /// kept, before anything can let it go.
    func perform(_ command: AutomationCommand, target initialTarget: AutomationRegion.Target? = nil,
                 kept: ((HistoryItem) -> Void)? = nil, done: ((HistoryItem?) -> Void)? = nil,
                 requestID: UUID? = nil) {
        // Told once: by the capture's follow-up when one takes it on, else as this returns.
        var followUpTakesDone = false
        defer { if !followUpTakesDone { done?(nil) } }
        // An approved stop requires neither a fresh permission nor the
        // original display. Only a new recording needs the requested target.
        if case .recordScreen = command, recordings.isRecording || recordings.isCountingDown {
            recordings.recordScreen()
            return
        }
        if case .scrollingCapture = command, scrolling.isCapturing {
            scrolling.finish()
            return
        }
        func followUp(doing action: CaptureAction?) -> CaptureFollowUp? {
            guard let followUp = self.followUp(for: action, kept: kept, done: done, requestID: requestID, isManualScreenshot: false) else { return nil }
            followUpTakesDone = true
            return followUp
        }
        let target: AutomationRegion.Target?
        do throws(AutomationURLError) {
            if let initialTarget {
                guard initialTarget.isAvailable(in: displays.layout) else { throw .displayChanged }
                target = initialTarget
            } else {
                target = try command.screenRegion?.resolved(in: displays.layout, pointer: NSEvent.mouseLocation)
            }
        } catch {
            Log.automation.error("Capture target unavailable: \(String(describing: error), privacy: .private)")
            failureNotice.show(error.noticeText, near: NSEvent.mouseLocation)
            return
        }
        let area = target?.area
        recordUse(of: command.usageName, from: .automation)
        if case .selfTimer = command, captures.isSelfTimerRunning {
            captures.cancelSelfTimer()
            return
        }
        guard canPerform(command) else { return }
        switch command {
        case .allInOne:
            captures.allInOne(choosing: area, followUp: .init(asksForName: false, isManualScreenshot: false), allowsCloud: false)
        case .captureArea(_, let action):
            guard let followUp = followUp(doing: action) else { return }
            if let area { captures.captureArea(at: area, followUp: followUp) } else { captures.captureArea(followUp: followUp) }
        case .capturePreviousArea(let action):
            guard let followUp = followUp(doing: action) else { return }
            captures.capturePreviousArea(followUp: followUp)
        case .captureFullscreen(let action, _, let cursor):
            guard let target, var followUp = followUp(doing: action) else { return }
            followUp.cursorOverride = cursor
            captures.captureFullscreen(on: target.display, followUp: followUp)
        case .captureWindow(let action):
            guard let followUp = followUp(doing: action) else { return }
            captures.captureWindow(followUp: followUp)
        case .selfTimer(let action, let region, let seconds, let cursor):
            guard let target, var followUp = followUp(doing: action) else { return }
            followUp.cursorOverride = cursor
            captures.selfTimer(delay: seconds, area: area, on: region.display == nil ? nil : target.display, followUp: followUp)
        case .scrollingCapture(_, let start, let autoScrolls):
            scrolling.begin(autoScrolls: autoScrolls, area: area, starts: start, followUp: .init(origin: .automation, asksForName: false))
        case .pin(let file):
            if let file { pin(fileAt: file) } else { choosePicturesToPin() }
        case .recordScreen:
            captures.cancelSelfTimer()
            recordings.recordScreen(area: area)
        case .captureText(let file?, _, let lineBreaks):
            let joinLines = !(lineBreaks ?? settings.textRecognitionKeepsLineBreaks)
            Task { await textCapture.recognize(fileAt: file, joinLines: joinLines) }
        case .captureText(nil, _, let lineBreaks):
            captures.cancelSelfTimer()
            let joinLines = !(lineBreaks ?? settings.textRecognitionKeepsLineBreaks)
            if let area {
                Task { await textCapture.recognize(region: area, joinLines: joinLines) }
            } else {
                textCapture.captureText(joinLines: joinLines, opensInWindow: false, allowsCloud: false)
            }
        case .captureFormula(let file?, _):
            Task { await textCapture.readFormula(fileAt: file) }
        case .captureFormula(nil, _):
            captures.cancelSelfTimer()
            if let area {
                Task { await textCapture.readFormula(region: area, allowsCloud: false) }
            } else {
                textCapture.captureFormula(allowsCloud: false)
            }
        case .annotateArea:
            captures.cancelSelfTimer()
            if let area {
                guard let followUp = followUp(doing: .annotate) else { return }
                captures.captureArea(at: area, followUp: followUp)
            } else {
                captures.annotateArea(asksForName: false, isManualScreenshot: false)
            }
        case .translateArea:
            captures.cancelSelfTimer()
            if let area {
                Task { await textCapture.translate(region: area, frozen: nil, inPanel: false, allowsCloud: false) }
            } else {
                textCapture.translateArea(allowsCloud: false)
            }
        case .pickColor:
            captures.cancelSelfTimer()
            colorPicker.pickColor()
        case .measure:
            captures.cancelSelfTimer()
            measurer.measure(followUp: .init(origin: .automation, asksForName: false))
        case .drawOnScreen:
            toggleScreenDrawing()
        case .screenGuides:
            toggleScreenGuides()
        case .saveReplay:
            replay?.save()
        case .toggleReplay:
            replay?.toggleEnabled()
        case .toggleReplayOverlay:
            replay?.toggleOverlay()
        case .openAnnotate(let file):
            if let file { open([file]) } else { chooseFilesToAnnotate() }
        case .openFromClipboard:
            annotateClipboard()
        case .pinFromClipboard:
            pinClipboard()
        case .togglePins:
            pins.setHidden(!pins.areHidden)
        case .toggleDesktopIcons:
            setDesktopIconsHidden(!settings.hidesDesktopIcons)
        case .hideDesktopIcons:
            setDesktopIconsHidden(true)
        case .showDesktopIcons:
            setDesktopIconsHidden(false)
        case .addQuickAccessOverlay(let file):
            Task { await addToQuickAccess(file) }
        case .openHistory:
            showHistory()
        case .restoreRecentlyClosed:
            quickAccess.restoreRecentlyClosed()
        case .openSettings(let tab):
            showSettings(tab)
        }
    }

    private func canPerform(_ command: AutomationCommand) -> Bool {
        guard command.requiresScreenRecording(replayArmed: replay?.isArmed == true) else { return true }
        quickAccess.dismissFirstCaptureHint()
        permissions.refresh([.screenRecording])
        if permissions.status(of: .screenRecording) == .granted { return true }
        usageTelemetry?.record(.permissionBlocked)
        showOnboarding()
        return false
    }

    /// The URL API's `action` (or an upload shortcut's) as a capture's follow-up, telling `done` the capture's record; nil
    /// when it cannot be done: an upload with no destination, which is said by the pointer. A URL command never asks for
    /// a file name, being nobody's to answer; an upload shortcut, pressed at the keyboard, does.
    private func followUp(
        for action: CaptureAction?, asksForName: Bool = false, kept: ((HistoryItem) -> Void)? = nil, done: ((HistoryItem?) -> Void)? = nil,
        requestID: UUID? = nil, isManualScreenshot: Bool = true
    ) -> CaptureFollowUp? {
        if action == .upload, !uploads.canUpload {
            uploads.tellNoDestination()
            return nil
        }
        return CaptureFollowUp(action: action, asksForName: asksForName, kept: kept, done: done,
                               requestID: requestID, isManualScreenshot: isManualScreenshot)
    }

    private func toggleScreenDrawing() {
        guard sketch.isActive || recordings.canDrawOnScreen else { return recordings.warnDrawingUnavailable() }
        sketch.toggle()
        avoidCanvasToolbarOverlap(forNewlyOpened: .drawing)
        synchronizeCanvasInput(selecting: sketch.isActive ? .drawing : nil)
    }

    private func toggleScreenGuides() {
        let controller = guides
        controller.toggle()
        avoidCanvasToolbarOverlap(forNewlyOpened: .guides)
        synchronizeCanvasInput(selecting: controller.isActive ? .guides : nil)
    }

    func setDesktopIconsHidden(_ hidden: Bool) {
        settings.hidesDesktopIcons = hidden
        desktopIcons.setShown(hidden)
    }

    /// Open from Clipboard, a shortcut and the URL API's `open-from-clipboard`: the clipboard's picture in the editor,
    /// added to the history first. Beeps when the clipboard holds none.
    private func annotateClipboard() {
        switch PasteboardImage.read(files.pasteboard) {
        case .file(let url):
            Task { await annotateImage(at: url) }
        case .data(let data):
            // As a file opened with Open With is: at the resolution it says, else one pixel per point. It is named as a
            // capture is, from the file name pattern.
            Task {
                guard let loaded = await Self.loadImage(data) else { return NSSound.beep() }
                await annotate(loaded, name: nil)
            }
        case nil:
            Log.automation.notice("Open from Clipboard: no picture on the clipboard")
            NSSound.beep()
        }
    }

    /// Annotate Latest Capture: the newest screenshot in the history, in the editor, whether its card is still up or not.
    /// Beeps when there is none.
    private func annotateLatestCapture() {
        guard latestAnnotationTask == nil else { return }
        latestAnnotationTask = Task { [weak self, history] in
            let listed = await history.loadItems().first { $0.kind == .screenshot }
            // After a cancelled quit a new command may already own the slot.
            guard let self, !Task.isCancelled else { return }
            latestAnnotationTask = nil
            // A capture may be deleted and its name reused while the listing runs off the main actor.
            guard let listed, let entry = history.item(forFileAt: history.fileURL(for: listed)),
                  entry.id == listed.id, entry.kind == .screenshot else {
                Log.hotkeys.notice("Annotate Latest Capture: no screenshot in the history")
                return NSSound.beep()
            }
            annotate(entry, displayID: quickAccess.item(entry.id)?.displayID)
        }
    }

    func cancelLatestAnnotation() {
        latestAnnotationTask?.cancel()
        latestAnnotationTask = nil
    }

    /// The URL API's `add-quick-access-overlay`: a copy of a picture or a recording joins the history and gets a card,
    /// whatever Settings says about cards: it is what was asked for. The file itself stays where it is.
    private func addToQuickAccess(_ url: URL) async {
        do {
            let entry = try await history.add(copyOf: url)
            let release = retention.acquireDeliveryLease(entry.id)
            defer { release() }
            guard let item = await quickAccessItem(for: entry) else {
                history.delete(entry)
                historyWindow?.reload()
                throw CocoaError(.fileReadCorruptFile)
            }
            historyWindow?.reload()
            if entry.kind == .screenshot { readTextSoon(entry) }
            files.prepareHandOver(item.fileURL, scale: entry.pixelsPerPoint, output: outputProfile(for: entry)?.output)
            quickAccess.add(item)
            retention.removeExpired()
        } catch {
            Log.automation.error("Could not add \(url.lastPathComponent, privacy: .private) to Quick Access: \(Log.kind(of: error), privacy: .public), \(error.localizedDescription, privacy: .private)")
            NSSound.beep()
        }
    }

    /// Record Screen, or Record Audio for sound alone; either stops a recording that runs.
    private func record(_ shortcut: CaptureShortcut) {
        if shortcut == .recordAudio { recordings.recordAudio() } else { recordings.recordScreen() }
    }

    private static func opensOverlay(_ shortcut: CaptureShortcut) -> Bool {
        switch shortcut {
        case .captureArea, .allInOne, .annotateArea, .pinArea, .captureAreaAndCopy, .captureAreaAndSave,
             .captureAreaAndAnnotate, .captureAreaAndUpload, .captureWindow, .selfTimer,
             .captureText, .captureTextJoined, .captureTextInWindow, .captureFormula, .translateArea, .liveTranslate, .translateText,
             .pickColor, .measure, .recordScreen, .scrollingCapture:
            true
        default:
            false
        }
    }
}

/// Tracks which capture shortcut opened the currently active selection overlay so pressing the same shortcut
/// toggles it off while pressing another capture shortcut switches directly to the new mode.
enum OverlayShortcutTrigger: Equatable {
    case builtIn(CaptureShortcut)
    case custom(UUID)
}

extension AutomationCommand {
    /// Its feature's name in usage data: that of the keyboard shortcut doing the same, else the command's own.
    var usageName: String {
        switch self {
        case .allInOne: "allInOne"
        case .captureArea(_, let action):
            switch action {
            case nil: "captureArea"
            case .copy?: "captureAreaAndCopy"
            case .save?: "captureAreaAndSave"
            case .annotate?: "captureAreaAndAnnotate"
            case .upload?: "captureAreaAndUpload"
            case .pin?: "pinArea"
            }
        case .capturePreviousArea: "capturePreviousArea"
        case .captureFullscreen(let action, _, _): action == .upload ? "captureFullscreenAndUpload" : "captureFullscreen"
        case .captureWindow: "captureWindow"
        case .selfTimer: "selfTimer"
        case .scrollingCapture: "scrollingCapture"
        case .pin: "pinImage"
        case .recordScreen: "recordScreen"
        case .captureText(_, _, let lineBreaks): lineBreaks == false ? "captureTextJoined" : "captureText"
        case .captureFormula: "captureFormula"
        case .openAnnotate: "openAnnotate"
        case .openFromClipboard: "openFromClipboard"
        case .pinFromClipboard: "pinFromClipboard"
        case .togglePins: "togglePins"
        case .toggleDesktopIcons, .hideDesktopIcons, .showDesktopIcons: "toggleDesktopIcons"
        case .addQuickAccessOverlay: "addToQuickAccess"
        case .openHistory: "openHistory"
        case .restoreRecentlyClosed: "restoreRecentlyClosed"
        case .openSettings: "openSettings"
        case .annotateArea: "annotateArea"
        case .translateArea: "translateArea"
        case .pickColor: "pickColor"
        case .measure: "measure"
        case .drawOnScreen: "drawOnScreen"
        case .screenGuides: "screenGuides"
        case .saveReplay: "saveReplay"
        case .toggleReplay: "toggleReplay"
        case .toggleReplayOverlay: "toggleReplayOverlay"
        }
    }
}
