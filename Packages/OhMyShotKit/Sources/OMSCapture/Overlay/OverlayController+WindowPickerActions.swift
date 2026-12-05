import AppKit
import OMSCore
import OMSDesign
import OSLog

extension OverlayController {
    func overlayViewDidRequestWindowPicker(_ view: OverlayView) {
        guard isActive, windowPicker == nil, !regionSelection.hasActiveDrag, !isAnnotating,
              purpose == .screenshot || purpose == .record else { return }
        if allInOneMode == .text || allInOneMode == .scroll {
            overlayView(view, didSwitchTo: .window)
            return
        }
        noteCaptureMethod(.window)
        showWindowPicker(on: view.display, returningTo: view.mode == .area ? .area : .window)
    }

    /// Tells how Capture Area was left, for it to open that way next time: only a session begun to remember it, which
    /// is a plain Capture Area's (never All-In-One's, whose Auto already points at windows and areas both).
    func noteCaptureMethod(_ method: CaptureMethod) {
        guard options.remembersMethod, !isAllInOne, purpose == .screenshot else { return }
        onCaptureMethodChange?(method)
    }

    func showWindowPicker(on display: DisplayInfo, returningTo mode: Mode? = nil) {
        windowPickerSession.show(on: display, returningTo: mode)
    }

    func presentWindowPicker(_ picker: WindowPickerController, on display: DisplayInfo) {
        windowPicker = picker
        // Choosing an off-Space window needs no screen-sized overlay and no frame over the wrong app.
        cursorVisibility.end()
        if presentsPanels { NSCursor.arrow.set() }
        for entry in entries.values {
            entry.panel.orderOut(nil)
            entry.view.clear()
        }
        frameLeases.removeAll()
        textSnapSession.cancel()
        if presentsPanels { picker.show(on: display) }
    }

    func configureWindowPickerReturn(_ picker: WindowPickerController, mode: Mode?) {
        guard let completion else { return }
        let purpose = purpose
        let options = options
        let chosenMode = allInOneMode
        let areaOnly = allInOneAreaOnly
        let restart: (Mode) -> Void = { [weak self] mode in
            guard let self else { return }
            let handoff = windowCaptureScene?.targets.compactMap { target -> WindowSnapshot? in
                guard target.isFocusSensitive else { return nil }
                return pregrabbedWindow(for: target) ?? frozenWindowSnapshot(for: target)
            } ?? []
            self.completion = nil
            end(.cancelled)
            windowSnapshotSession.preservePickerHandoff(handoff)
            beginSession(
                mode: mode, purpose: purpose, options: options, choosing: nil,
                includingOwnWindowID: nil, transientCaptureWantsHDR: false,
                restoringAllInOneMode: chosenMode, restoringAllInOneAreaOnly: areaOnly,
                completion: completion
            )
            for entry in entries.values {
                entry.view.markPurpose(chosenMode.flatMap(AllInOneBar.Choice.init(purpose:)))
            }
            automaticWindowSelection.updateHover(at: pointer ?? NSEvent.mouseLocation)
        }
        picker.onSelectOnScreen = { restart(.window) }
        if let mode { picker.onBack = { restart(mode) } }
    }
}
