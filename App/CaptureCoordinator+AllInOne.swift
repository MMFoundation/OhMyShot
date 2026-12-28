import AppKit
import OMSCapture
import OMSCore
#if DEBUG
import OSLog
#endif

extension CaptureCoordinator {
    func rememberedAllInOneArea(for captureOptions: ResolvedCaptureOptions?) -> CGRect? {
        guard captureOptions?.selection.fixedPixelSize == nil,
              settings.allInOneRemembersArea,
              let saved = settings.allInOneArea,
              let pointerDisplay = displays.layout.pointerDisplay,
              saved.displayID == pointerDisplay.id else {
            return nil
        }
        return saved.area(in: displays.layout)
    }

    func handleAllInOneOverlayOutcome(
        _ outcome: OverlayController.Outcome, scrollingWindowID: CGWindowID?, context: OverlayCaptureContext,
        desktopHide: TemporaryDesktopHide?
    ) {
        #if DEBUG
        if Self.handleAllInOneDemo(outcome, context: context, remember: { area, display in
            noteLastArea(area)
            remember(area, on: display)
        }, deliver: deliverDemoFrame) {
            desktopHide?.release()
            return
        }
        #endif
        noteTakenArea(outcome)
        switch outcome {
        case .allInOne(let choice, let rect, let display, let frozen):
            handleAllInOne(
                choice, windows: [], area: rect, display: display, frozen: frozen,
                windowID: scrollingWindowID, context: context, desktopHide: desktopHide
            )
        case .allInOneWindows(let choice, let targets, let rect, let display, let frozen):
            handleAllInOne(
                choice, windows: targets, area: rect, display: display, frozen: frozen,
                windowID: scrollingWindowID, context: context, desktopHide: desktopHide
            )
        default:
            desktopHide?.release()
            handleAllInOneDirectOutcome(outcome, context: context)
        }
    }

    #if DEBUG
    /// The overlay retains this request through hold, cancellation and manual input. No production
    /// handler is replaced, and even an unexpected outcome cannot fall through to a live capture.
    static func handleAllInOneDemo(
        _ outcome: OverlayController.Outcome, context: OverlayCaptureContext,
        remember: (CGRect, DisplayInfo) -> Void, deliver: (CapturedFrame, CGRect, CaptureFollowUp) -> Void
    ) -> Bool {
        let request = context.followUp
        guard request.demo != nil else { return false }
        guard case .allInOne(let keepsArea) = request.demo,
              case .allInOne(let choice, let area, let display, let frozen) = outcome else {
            request.finish(nil)
            return true
        }
        if keepsArea, choice != .copyWithoutHistory { remember(area, display) }
        switch choice {
        case .screenshot, .copyAndClose, .copyWithoutHistory:
            guard let frozen else {
                Log.app.error("debug.allinone-demo: no frozen frame")
                request.finish(nil)
                return true
            }
            // Explicit save, editor, pin and upload shortcuts exercise selection only.
            let capture: AllInOneChoice = if case .screenshot = choice { .screenshot(nil) } else { choice }
            deliver(frozen, area, request.doing(capture))
            return true
        case .text, .translate, .scroll:
            Log.app.notice("debug.allinone-demo handed on \(String(describing: choice), privacy: .public) of \(NSStringFromRect(area), privacy: .public) (simulated)")
        case .selfTimer:
            Log.app.notice("debug.allinone-demo: delayed capture disabled, use selftimer-demo")
        case .record, .markUp, .color:
            break
        }
        request.finish(nil)
        return true
    }
    #endif

    private func handleAllInOneDirectOutcome(_ outcome: OverlayController.Outcome, context: OverlayCaptureContext) {
        if captureWindowOutcome(outcome, context: context, desktopHide: nil) { return }
        switch outcome {
        case .allInOneWindowSnapshots:
            handleAllInOneWindowSnapshots(outcome, context: context)
        case .record(let target, let display, let choices):
            finishAllInOneRecord(target, on: display, choices: choices, app: context.app)
        case .color:
            handleColor(outcome, copiesToClipboard: context.copiesToClipboard, followUp: context.followUp)
        case .cancelled:
            if overlay.didSetUpRecording { recordingSetupCancelled?() }
        case .region, .annotated, .scroll, .allInOne, .allInOneWindows, .window, .windows:
            break
        }
    }

    private func finishAllInOneRecord(
        _ target: RecordingTarget, on display: DisplayInfo, choices: RecordingChoices, app: String?
    ) {
        var appName = app
        if case .area(let rect) = target {
            remember(rect, on: display)
            appName = overlay.window(framing: rect)?.ownerName ?? app
        }
        onRecord?(target, display, choices, appName)
    }

    private func handleAllInOne(
        _ choice: AllInOneChoice, windows: [WindowTarget], area: CGRect, display: DisplayInfo, frozen: CapturedFrame?,
        windowID: CGWindowID?, context: OverlayCaptureContext, desktopHide: TemporaryDesktopHide?
    ) {
        if choice != .copyWithoutHistory { remember(area, on: display) }
        switch choice {
        case .screenshot, .copyAndClose, .copyWithoutHistory:
            takeAllInOneScreenshot(choice, windows: windows, area: area, display: display, frozen: frozen,
                                   context: context, desktopHide: desktopHide)
        case .text:
            desktopHide?.release()
            readAllInOneText(windows: windows, area: area, frozen: frozen, context: context)
        case .translate:
            desktopHide?.release()
            translateAllInOne(windows: windows, area: area, frozen: frozen, context: context)
        case .selfTimer(let delay):
            desktopHide?.release()
            startAllInOneSelfTimer(delay: delay, windows: windows, area: area, context: context)
        case .scroll:
            desktopHide?.release()
            startAllInOneScroll(area, windowID: windowID, context: context)
        case .record, .markUp, .color:
            desktopHide?.release()
        }
    }

    private func takeAllInOneScreenshot(
        _ choice: AllInOneChoice, windows: [WindowTarget], area: CGRect, display: DisplayInfo, frozen: CapturedFrame?,
        context: OverlayCaptureContext, desktopHide: TemporaryDesktopHide?
    ) {
        if choice != .copyWithoutHistory { previousArea = area }
        let followUp = acceptingScreenshot(context.followUp.doing(choice))
        if !windows.isEmpty {
            desktopHide?.release()
            captureAllInOneWindows(windows, display: display, copiesToClipboard: context.copiesToClipboard, followUp: followUp)
            return
        }
        let region = OverlayCaptureContext(
            app: context.app, title: context.title, copiesToClipboard: context.copiesToClipboard,
            allowsCloud: context.allowsCloud, followUp: followUp
        )
        handleRegionOutcome(area, frozen: frozen, context: region, transientSnapshots: overlay.transientCaptureSnapshots, desktopHide: desktopHide)
    }

    private func captureAllInOneWindows(_ windows: [WindowTarget], display: DisplayInfo, copiesToClipboard: Bool, followUp: CaptureFollowUp) {
        runCaptureTask(for: followUp) { [self] in
            if windows.count == 1 {
                await captureWindow(windows[0], copiesToClipboard: copiesToClipboard, followUp: followUp, clipTo: display)
            } else {
                await captureWindows(windows, copiesToClipboard: copiesToClipboard, followUp: followUp)
            }
        }
    }

    private func readAllInOneText(windows: [WindowTarget], area: CGRect, frozen: CapturedFrame?, context: OverlayCaptureContext) {
        if windows.isEmpty {
            return readAllInOneArea(area, frozen: frozen, context: context)
        }
        if let frozen, let allInOneTextWithPolicy {
            allInOneTextWithPolicy(area, frozen, windows, context.copiesToClipboard, context.allowsCloud)
            return
        }
        if let onCaptureWindowsTextWithPolicy {
            onCaptureWindowsTextWithPolicy(windows, context.copiesToClipboard, context.allowsCloud)
        } else if context.allowsCloud, let onCaptureWindowsText {
            onCaptureWindowsText(windows, context.copiesToClipboard)
        } else {
            reportCaptureFailure()
        }
    }

    private func readAllInOneArea(_ area: CGRect, frozen: CapturedFrame?, context: OverlayCaptureContext) {
        if let allInOneTextWithPolicy {
            allInOneTextWithPolicy(area, frozen, [], context.copiesToClipboard, context.allowsCloud)
        } else if context.allowsCloud, let allInOneText {
            allInOneText(area, frozen, [])
        }
        else { reportCaptureFailure() }
    }

    private func translateAllInOne(windows: [WindowTarget], area: CGRect, frozen: CapturedFrame?, context: OverlayCaptureContext) {
        if windows.isEmpty || frozen != nil, let allInOneTranslateWithPolicy {
            allInOneTranslateWithPolicy(area, frozen, context.allowsCloud)
        } else if !windows.isEmpty, let onTranslateWindowsWithPolicy {
            onTranslateWindowsWithPolicy(windows, context.allowsCloud)
        } else {
            reportCaptureFailure()
        }
    }

    private func startAllInOneSelfTimer(delay: Int?, windows: [WindowTarget], area: CGRect, context: OverlayCaptureContext) {
        let effective = effectiveOptions(context.followUp.options)
        let seconds = max(delay ?? effective.selfTimerDelay, 1)
        let target: SelfTimerTarget
        if windows.isEmpty {
            noteLastArea(area)
            target = .area(area)
        } else if windows.count == 1 {
            target = .window(windows[0], [])
        } else {
            target = .windows(windows, [])
        }
        countDown(to: target, seconds: seconds, copiesToClipboard: context.copiesToClipboard, followUp: context.followUp)
    }

    private func startAllInOneScroll(_ area: CGRect, windowID: CGWindowID?, context: OverlayCaptureContext) {
        let hasOverrides = context.followUp.options != nil || !context.followUp.asksForName
        if let allInOneScrollWithOptions, context.copiesToClipboard || hasOverrides || allInOneScroll == nil {
            allInOneScrollWithOptions(area, windowID, context.followUp, context.copiesToClipboard)
        } else if let allInOneScroll, !hasOverrides { allInOneScroll(area) }
        else { reportCaptureFailure() }
    }

    /// Keeps All-In-One's area for next time, while Settings say to; the whole display is no area to keep.
    func remember(_ area: CGRect, on display: DisplayInfo) {
        guard settings.allInOneRemembersArea, area != display.frame else { return }
        settings.allInOneArea = RememberedArea(area: area, on: display)
    }
}
