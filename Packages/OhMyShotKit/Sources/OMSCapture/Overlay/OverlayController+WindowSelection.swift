import AppKit
import OMSCore

extension OverlayController {
    static func framedWindow(_ framed: (window: WindowTarget, area: CGRect)?, matching area: CGRect) -> WindowTarget? {
        guard let framed, framed.area == area else { return nil }
        return framed.window
    }

    static func mostCoveredDisplay(by frames: [CGRect], in layout: DisplayLayout) -> (DisplayInfo, CGFloat)? {
        layout.displays.map { display in
            let area = frames.reduce(CGFloat.zero) { total, frame in
                let part = frame.intersection(display.frame)
                return total + (part.isNull ? 0 : part.width * part.height)
            }
            return (display, area)
        }.max { $0.1 < $1.1 }
    }

    static func displayForSetup(targets: [WindowTarget], in layout: DisplayLayout) -> DisplayInfo? {
        guard let (display, _) = mostCoveredDisplay(by: targets.map(\.frame), in: layout),
              targets.contains(where: { $0.frame.intersects(display.frame) }) else { return nil }
        return display
    }

    static func toggledWindow(_ target: WindowTarget, in selected: [WindowTarget]) -> [WindowTarget] {
        if let index = selected.firstIndex(of: target) {
            var selected = selected
            selected.remove(at: index)
            return selected
        }
        return selected + [target]
    }

    func validateLiveTargets(_ targets: [WindowTarget]) -> Bool {
        guard !holdsStill, !targets.isEmpty else { return true }
        let visible = windowSnapshot(currentLayout, windowsExcluded)
        guard targets.allSatisfy({ target in
            if purpose == .screenshot, allInOneMode != .record, allInOneMode != .scroll,
               target.isFocusSensitive, pregrabbedWindow(for: target) != nil { return true }
            return visible.contains { current in
                guard current.id == target.id, target.pid == nil || current.pid == target.pid else { return false }
                return current.frame == target.frame || (target.isOnScreenPopup && current.frame.insetBy(dx: -1, dy: -1).contains(target.frame))
            }
        }) else {
            previousApp = nil
            cancel()
            return false
        }
        return true
    }

    private var framesScreenshotWindows: Bool {
        isAllInOne && allInOneMode == nil && purpose == .screenshot
    }

    /// Whether windows clicked with nothing chosen yet are captured at once rather than framed: Settings' one-click
    /// window capture.
    var capturesClickedWindows: Bool {
        framesScreenshotWindows && options.allInOne?.capturesClickedWindow == true
    }

    /// Whether what a click on a window or a drag chooses with nothing chosen yet is marked up in place at once rather
    /// than framed: Settings' Go straight to Mark Up. A window captured in one click is captured still.
    var marksUpChosenAreas: Bool {
        framesScreenshotWindows && options.allInOne?.marksUpChosenArea == true
    }

    private func visibleArea(of rect: CGRect, on display: DisplayInfo) -> CGRect? {
        let area = rect.intersection(display.frame)
        guard !area.isNull, area.width >= 1, area.height >= 1 else { return nil }
        return area
    }

    func overlayView(_ view: OverlayView, didSelectWindow target: WindowTarget, modifiers: NSEvent.ModifierFlags) {
        guard validateLiveTargets([target]) else { return }
        let targetDisplay = target.display(in: currentLayout) ?? view.display
        if isAllInOne, let mode = allInOneMode {
            selectWindows([target], mode: mode, in: target.frame, on: targetDisplay, from: view.display)
            return
        }
        switch purpose {
        case .record:
            startRecordingSetup(on: targetDisplay, target: .window(target))
        case .scroll:
            // A window's frame where it is on screen: its title bar and toolbar stay put, as a header does.
            startScrollingSetup(on: targetDisplay, area: target.frame, windowID: target.id)
        case .annotate:
            // A window is annotated where it is on the frozen screen.
            annotateVisibleWindow(target.frame, on: targetDisplay, windows: [target])
        case .screenshot, .text, .color, .measure:
            end(.window(target, modifiers: modifiers))
        }
    }

    func overlayView(_ view: OverlayView, didSelectWindows targets: [WindowTarget], modifiers: NSEvent.ModifierFlags) {
        guard let first = targets.first else { return }
        if targets.count == 1, !framesScreenshotWindows {
            overlayView(view, didSelectWindow: first, modifiers: modifiers)
            return
        }
        guard validateLiveTargets(targets) else { return }
        let unionFrame = targets.dropFirst().reduce(first.frame) { $0.union($1.frame) }
        if framesScreenshotWindows {
            frameWindows(targets, in: unionFrame, modifiers: modifiers)
            return
        }
        if isAllInOne, let mode = allInOneMode {
            let targetDisplay = Self.displayForSetup(targets: targets, in: currentLayout) ?? view.display
            selectWindows(targets, mode: mode, in: unionFrame, on: targetDisplay, from: view.display)
            return
        }
        if purpose == .annotate {
            let targetDisplay = Self.displayForSetup(targets: targets, in: currentLayout) ?? view.display
            annotateVisibleWindow(unionFrame, on: targetDisplay, windows: targets)
            return
        }
        end(.windows(targets, modifiers: modifiers))
    }

    /// Frames the windows chosen together, their part on the display most of them are on, to choose what to do with
    /// them; with Settings' one-click window capture they are captured at once instead, and with Go straight to Mark Up
    /// that part is marked up in place.
    private func frameWindows(_ targets: [WindowTarget], in unionFrame: CGRect, modifiers: NSEvent.ModifierFlags) {
        guard let display = Self.displayForSetup(targets: targets, in: currentLayout) else { return }
        let area = unionFrame.intersection(display.frame)
        if capturesClickedWindows {
            captureClickedWindows(targets, area: area, on: display, modifiers: modifiers)
        } else if marksUpChosenAreas {
            guard let visible = visibleArea(of: unionFrame, on: display) else { return }
            startAllInOneAnnotation(on: display, area: visible, windows: targets)
        } else {
            startAllInOneSetup(on: display, area: area, targets: targets)
        }
    }

    private func selectWindows(
        _ targets: [WindowTarget], mode: AllInOneChoice, in rect: CGRect, on display: DisplayInfo, from source: DisplayInfo
    ) {
        let single = targets.count == 1 ? targets.first : nil
        switch mode {
        case .record:
            if let single {
                guard !single.isOnScreenPopup else { return }
                setUpRecording(on: display, target: .window(single))
            } else {
                recordWindows(in: rect, from: source, fallback: display)
            }
        case .color: turnToColor()
        case .markUp, .selfTimer, .text, .translate:
            guard let area = visibleArea(of: rect, on: display) else { return }
            selectAllInOne(area, on: display, targets: targets, scrollingWindowID: nil)
        case .scroll, .screenshot, .copyAndClose, .copyWithoutHistory:
            guard let area = visibleArea(of: rect, on: display) else { return }
            endAllInOne(mode, area, on: display, windowID: single?.id, targets: [])
        }
    }

    private func annotateVisibleWindow(_ rect: CGRect, on display: DisplayInfo, windows: [WindowTarget]) {
        guard let area = visibleArea(of: rect, on: display) else { return }
        startAnnotating(on: display.id, area: area, windows: windows)
    }

    private func recordWindows(in unionFrame: CGRect, from display: DisplayInfo, fallback: DisplayInfo) {
        let recordDisplay = AreaFrame.fitted(unionFrame, in: display.frame) != nil
            ? display
            : (startDisplay(of: unionFrame) ?? fallback)
        if let fitted = AreaFrame.fitted(unionFrame, in: recordDisplay.frame) {
            setUpRecording(on: recordDisplay, target: fitted == recordDisplay.frame ? .display : .area(fitted))
        } else {
            setUpRecording(on: recordDisplay, target: .display)
        }
    }

    func overlayView(_ view: OverlayView, cycleAutomaticWindowBackward backward: Bool) -> Bool {
        guard canSelectAutomaticWindow else { return false }
        let point = pointer ?? NSEvent.mouseLocation
        let candidates = hoverWindows.filter { AreaFrame.fitted($0.frame, in: view.display.frame) != nil }
        guard let target = WindowCatalog.cycledTarget(
            from: hovered?.window, at: point, in: candidates, backward: backward, hits: pointerHitsWindow
        ),
              let area = AreaFrame.fitted(target.frame, in: view.display.frame) else { return false }
        pointer = point
        pointerSelectionWasCycled = true
        hovered = HoveredWindow(window: target, area: area, display: view.display)
        showHover()
        view.announceValue()
        return true
    }

    func overlayView(_ view: OverlayView, confirmAutomaticWindowWith modifiers: NSEvent.ModifierFlags) -> Bool {
        if takeAdjusted() { return true }
        guard canSelectAutomaticWindow, let hovered, hovered.display.id == view.display.id else { return false }
        if let element = view.snappedElement {
            takeSnapped(element.frame, of: hovered, modifiers: modifiers)
        } else {
            frameWindow(hovered, modifiers: modifiers)
        }
        return true
    }

    func overlayView(_ view: OverlayView, didCycleWindow target: WindowTarget?) {
        pointerSelectionWasCycled = true
        for entry in entries.values where entry.view !== view {
            entry.view.setHoveredWindow(target)
        }
        if let targetDisplay = target?.display(in: currentLayout), targetDisplay.id != view.display.id {
            giveKeyboard(to: targetDisplay)
        }
    }
}
