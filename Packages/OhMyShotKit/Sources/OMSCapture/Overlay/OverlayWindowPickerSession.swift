import AppKit
import OMSCore

/// Constructs the window picker and handles its confirmation and preview callbacks.
@MainActor
final class OverlayWindowPickerSession {
    private unowned let controller: OverlayController

    init(controller: OverlayController) {
        self.controller = controller
    }

    func show(on display: DisplayInfo, returningTo mode: OverlayController.Mode? = nil) {
        let controller = self.controller
        let records = controller.purpose == .record || controller.allInOneMode == .record
        if records {
            controller.prepareWindowPickerRecordingSetup()
        }
        let layout = controller.currentLayout
        let store = records ? nil : controller.windowSnapshotSession.snapshotStore
        let snapshotChoices = records ? nil : controller.windowSnapshotSession.loadSnapshotChoices
        let cursorStore = records ? nil : controller.windowSnapshotSession.cursorSnapshotStore
        controller.windowSnapshotSession.cancelHoverSnapshot()
        controller.windowSnapshotSession.cancelStartupSnapshots()
        controller.windowSnapshotSession.clearSelectionSnapshots(controller: controller)
        let picker = WindowPickerController(
            layout: layout, recording: records ? controller.recordingChoices : nil,
            preferredProcessID: controller.previousApp?.processIdentifier, offersBack: mode != nil,
            load: { [capturer = controller.capturer] in
                if let snapshotChoices { return try await snapshotChoices(false) }
                return try await capturer.availableWindows(in: layout)
            },
            preview: { [capturer = controller.capturer] target in try await capturer.windowPreview(target) }
        )
        if let store {
            configureSnapshotPreview(picker, store: store, cursorStore: cursorStore, loadChoices: snapshotChoices)
        }
        picker.onCancel = { [weak controller] in controller?.cancel() }
        controller.configureWindowPickerReturn(picker, mode: mode)
        picker.onRecordingChange = { [weak controller] target, choices in
            guard let controller, let display = target.display(in: controller.currentLayout) else { return }
            controller.recordingChoices = choices
            controller.onRecordingSetupChange?(.window(target), display, choices)
        }
        picker.onCameraCommand = { [weak controller] command in
            controller?.onRecordingCameraCommand?(command)
        }
        picker.cameraFills = { [weak controller] in controller?.recordingCameraFills() ?? false }
        picker.onChoose = { [weak self, weak picker] target, choices, modifiers in
            self?.confirmPickedWindow(
                target, choices: choices, modifiers: modifiers, snapshot: picker?.confirmedSnapshot
            )
        }
        controller.presentWindowPicker(picker, on: display)
    }

    private func confirmPickedWindow(
        _ target: WindowTarget, choices: RecordingChoices?, modifiers: NSEvent.ModifierFlags, snapshot: WindowSnapshot?
    ) {
        let controller = self.controller
        guard controller.isActive else { return }
        if let choices {
            confirmRecordingWindow(target, choices: choices)
            return
        }
        guard controller.windowSnapshotSession.snapshotStore != nil else {
            controller.end(.window(target, modifiers: modifiers))
            return
        }
        confirmSnapshotWindow(target, snapshot: snapshot, modifiers: modifiers)
    }

    private func confirmRecordingWindow(_ target: WindowTarget, choices: RecordingChoices) {
        let controller = self.controller
        guard !target.isOnScreenPopup else {
            controller.end(.cancelled)
            return
        }
        guard let display = target.display(in: controller.currentLayout) else {
            controller.end(.cancelled)
            return
        }
        controller.end(.record(.window(target), display: display, choices: choices))
    }

    private func confirmSnapshotWindow(
        _ target: WindowTarget, snapshot: WindowSnapshot?, modifiers: NSEvent.ModifierFlags
    ) {
        let controller = self.controller
        guard let snapshot else { return }
        if controller.isAllInOne {
            controller.end(.allInOneWindowSnapshots(
                [snapshot], action: nil, area: nil, display: nil, attribution: target, modifiers: modifiers
            ))
            return
        }
        controller.windowSnapshotSession.confirmPickerSnapshot(snapshot)
        controller.end(.window(target, modifiers: modifiers))
    }

    private func configureSnapshotPreview(
        _ picker: WindowPickerController, store: WindowSnapshotStore, cursorStore: WindowSnapshotStore?,
        loadChoices: ((Bool) async throws -> [WindowCatalog.Choice])?
    ) {
        let controller = self.controller
        let refreshPixels = !controller.holdsStill
        picker.onPreviewReset = {
            store.retainPins(for: [])
            if refreshPixels { store.discardUnpinned() }
            cursorStore?.retainPins(for: [])
            cursorStore?.discardUnpinned()
        }
        picker.refreshWindowList = {
            store.discardUnpinned()
            return try await loadChoices?(true) ?? []
        }
        picker.previewSnapshot = { target in
            try await OverlayController.previewSnapshot(for: target, store: store, cursorStore: cursorStore)
        }
    }
}
