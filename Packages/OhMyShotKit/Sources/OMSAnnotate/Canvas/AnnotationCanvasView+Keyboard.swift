import AppKit
import OMSCore
import OMSDesign

extension AnnotationCanvasView {
    func handleKey(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        // While dragging or in an active live change, ignore editing keys other than Escape so
        // mid-drag delete/nudge/tool/style keys cannot corrupt the Undo stack.
        if event.keyCode == 53 {
            // One press backs out one step, even if the key repeats after text editing ends.
            if !isInPlace, event.isARepeat { return true }
            return handleEscape()
        }
        if isDragging || session.isInLiveChange { return true }
        if let delta = arrowDelta(for: event, flags: flags) {
            nudge(by: delta)
            return true
        }
        return handleIdleKey(event, flags: flags)
    }

    private func handleIdleKey(_ event: NSEvent, flags: NSEvent.ModifierFlags) -> Bool {
        switch event.keyCode {
        case 49 where !isEditingText:
            holdSpace(event)
            return !isInPlace
        case 51, 117:
            session.deleteSelection()
            return true
        case 48 where !isEditingText && flags.subtracting(.capsLock) == .option:
            guard let onToolsMenu else { return false }
            if !event.isARepeat { onToolsMenu(event) }
            return true
        case 48 where !isEditingText && flags.subtracting([.shift, .capsLock]).isEmpty:
            return selectAdjacentMark(backward: flags.contains(.shift))
        case 36, 76:
            return handleReturn(flags: flags)
        default:
            return handleCharacter(event, flags: flags)
        }
    }

    private func arrowDelta(for event: NSEvent, flags: NSEvent.ModifierFlags) -> CGSize? {
        let step: CGFloat = flags.contains(.shift) ? 10 : 1
        switch event.keyCode {
        case 123: return CGSize(width: -step, height: 0)
        case 124: return CGSize(width: step, height: 0)
        case 125: return CGSize(width: 0, height: step)
        case 126: return CGSize(width: 0, height: -step)
        default: return nil
        }
    }

    private func handleEscape() -> Bool {
        // The in-place host owns a drag of the capture frame, even while the canvas has the keys.
        if isInPlace, session.isInLiveChange, !isDragging, !isEditingText { return false }
        if isPickingColor {
            cancelColorPicker()
        } else if keyboardPlacement != nil {
            keyboardPlacement = nil
        } else if cancelDragWithEscape() {
            return true
        } else if session.tool == .crop {
            cancelCropWithEscape()
        } else if session.tool == .background {
            session.leavePictureMode()
        } else if !session.selection.isEmpty {
            session.select([])
        } else if !isInPlace, session.tool != .select, session.tool != openingTool {
            // In place, the view around the canvas puts the tool down in its own order (InPlaceAnnotationView.keyDown).
            session.putToolDownToSelect()
        } else {
            return false
        }
        return true
    }

    private func handleReturn(flags: NSEvent.ModifierFlags) -> Bool {
        if keyboardPlacement != nil || flags.contains(.command), insertMark() { return true }
        if isPickingColor {
            cancelColorPicker()
            return true
        }
        if session.tool.isPictureMode {
            if session.tool == .crop { commitCrop() }
            session.leavePictureMode()
            return true
        }
        return editOrFinishWithReturn()
    }

    private func editOrFinishWithReturn() -> Bool {
        if session.selection.count == 1, let item = session.selectedItems.first, case .text = item.shape {
            beginEditing(item.id, isNew: false)
            return true
        }
        // A drag under way ends first; typing in a text mark never comes here (its field has the keys).
        if let onReturn, !isInPlace, !session.isInLiveChange, !isEditingText {
            onReturn()
            return true
        }
        return false
    }

    private func handleCharacter(_ event: NSEvent, flags: NSEvent.ModifierFlags) -> Bool {
        if let result = onBackgroundShortcut?(event) { return result }
        if !isEditingText, let index = colorIndex(for: event, flags: flags) { return chooseColor(at: index) }
        guard let action = shortcuts.action(for: event) else { return false }
        return performShortcut(action)
    }

    // Digits from the keypad too.
    private func colorIndex(for event: NSEvent, flags: NSEvent.ModifierFlags) -> Int? {
        guard flags.subtracting([.shift, .capsLock, .numericPad]).isEmpty,
              let digit = event.charactersIgnoringModifiers?.first?.wholeNumberValue, (1...9).contains(digit) else { return nil }
        return digit - 1
    }

    /// Does what a key Settings › Shortcuts gives the editor does: picks its tool, or does its action where that applies
    /// (the eyedropper and the sizes not while text is typed, Copy only on the canvas). False where it doesn't, so the
    /// key goes on.
    func performShortcut(_ action: EditorShortcut) -> Bool {
        switch action {
        case .pickColor:
            guard !isEditingText else { return false }
            toggleColorPicker()
            return true
        case .smaller, .larger:
            return !isEditingText && stepSize(by: action == .larger ? 1 : -1)
        case .copy:
            guard !isEditingText, let onCopy else { return false }
            onCopy()
            return true
        case .save:
            guard let onSave else { return false }
            onSave()
            return true
        default:
            return action.tool.map(chooseTool) ?? false
        }
    }

    /// A key Settings › Shortcuts gave the editor with ⌘ or ⌃, answered ahead of the menu bar, whose keys every window
    /// shares. While text is typed only Save is: the text's own Copy and the rest keep the keys.
    func handleShortcutEquivalent(_ event: NSEvent, isCanvas: Bool) -> Bool {
        guard let key = EditorKey(event: event), !key.modifiers.isEmpty, let action = shortcuts.action(for: key) else { return false }
        switch action {
        case .save: return performShortcut(action)
        case .copy: return isCanvas && performShortcut(action)
        default: return isCanvas && !isDragging && !session.isInLiveChange && performShortcut(action)
        }
    }

    private func chooseTool(_ tool: AnnotationTool) -> Bool {
        guard !isInPlace || tool.isOfferedInPlace else { return false }
        cancelColorPicker()
        toolChosen(tool)
        session.tool = tool
        if canInsertMark {
            keyboardPlacement = defaultPlacement
            VoiceOver.announce(String(localized: "Use the arrow keys to position the mark, then press Return to insert it.", bundle: .module), from: self)
        }
        return true
    }

    func handleCommandKey(_ event: NSEvent, flags: NSEvent.ModifierFlags, isCanvas: Bool) -> Bool {
        guard flags == .command || flags == [.command, .shift] else { return false }
        switch event.charactersIgnoringModifiers {
        case "=", "+", "-", "0", "1":
            return handleZoomKey(event, flags: flags)
        default:
            guard isCanvas, !isDragging, !session.isInLiveChange else { return false }
            if flags == .command, event.keyCode == 36 || event.keyCode == 76, insertMark() { return true }
            return handleOrderKey(event, flags: flags)
        }
    }

    private func handleZoomKey(_ event: NSEvent, flags: NSEvent.ModifierFlags) -> Bool {
        // In place nothing zooms: ⌘+, ⌘−, ⌘0, and ⌘1 pass on.
        guard !isInPlace else { return false }
        switch event.charactersIgnoringModifiers {
        case "=", "+":
            zoomIn()
        case "-":
            zoomOut()
        case "0" where flags == .command:
            zoomToFit()
        case "1" where flags == .command:
            zoomToActualSize()
        default:
            return false
        }
        return true
    }

    private func handleOrderKey(_ event: NSEvent, flags: NSEvent.ModifierFlags) -> Bool {
        switch (event.charactersIgnoringModifiers, flags) {
        case ("d", .command): duplicateSelection(nil)
        case ("]", .command): bringForward(nil)
        case ("[", .command): sendBackward(nil)
        case ("]", [.command, .shift]), ("}", [.command, .shift]): bringToFront(nil)
        case ("[", [.command, .shift]), ("{", [.command, .shift]): sendToBack(nil)
        default: return false
        }
        return true
    }

    @objc func duplicateSelection(_ sender: Any?) {
        session.duplicateSelection()
    }

    @objc func bringToFront(_ sender: Any?) {
        session.bringSelectionToFront()
    }

    @objc func bringForward(_ sender: Any?) {
        session.bringForward()
    }

    @objc func sendBackward(_ sender: Any?) {
        session.sendBackward()
    }

    @objc func sendToBack(_ sender: Any?) {
        session.sendSelectionToBack()
    }

    /// The keys for marks and their style, chosen from the rail's menu, where the menu lists them.
    @objc func selectNextMark(_ sender: Any?) {
        _ = selectAdjacentMark(backward: false)
    }

    @objc func selectPreviousMark(_ sender: Any?) {
        _ = selectAdjacentMark(backward: true)
    }

    /// The color numbered by the item's tag, from 0.
    @objc func chooseKeyedColor(_ sender: NSMenuItem) {
        _ = chooseColor(at: sender.tag)
    }

    @objc func makeSmaller(_ sender: Any?) {
        _ = stepSize(by: -1)
    }

    @objc func makeLarger(_ sender: Any?) {
        _ = stepSize(by: 1)
    }
}
