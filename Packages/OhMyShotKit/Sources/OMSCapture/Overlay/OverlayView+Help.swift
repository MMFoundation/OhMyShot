import AppKit
import OMSCore
import OMSDesign

extension OverlayView {
    static var contrastHelp: String {
        String(localized: "Pick a second color to compare. Click, Option-click, or press Return or C to use it. Press Escape to return to the color card.", bundle: .module)
    }

    static var liveTranslationHelp: String {
        String(localized: "Drag over the text to watch. Press Space to choose a window or F to translate this display. Escape cancels.", bundle: .module)
    }

    static var adjustAreaHelp: String {
        String(localized: "Press Tab before or during a drag to adjust the selection. Then press Return to confirm.", bundle: .module)
    }

    /// The keys of what is being chosen, for VoiceOver's help and for ? to show: the purpose's while an area is chosen, and
    /// while pointing at a window, the window controls.
    func updateHelp() {
        var help = selectionHelp
        if purpose == .measure, delegate?.pinnedMeasurements(for: self) != nil {
            help = Sentences.joined(help, String(localized: "P pins the measurement to the screen. Right-click to pin one of its lines, or to clear pinned measurements.", bundle: .module))
        }
        if isAllInOne, mode == .area, !isDraggingSelection {
            let selectionKeys = toolbar.areaOnly
                ? String(localized: "Area only. Press Space or click Auto for automatic selection.", bundle: .module)
                : String(localized: "Press Space or A for area only. Use Tab to cycle windows and Return to choose.", bundle: .module)
            help = Sentences.joined(help, selectionKeys)
        }
        if canStepAreaElements {
            help = Sentences.joined(help, String(localized: "Scroll to choose a part of the window.", bundle: .module))
        }
        if supportsKeyboardFraming, adjustmentState != .kept { help = keyboardFramingHelp(after: help) }
        if selfTimerDelay != nil, !isDraggingSelection {
            let count = selfTimerBar.availableDelays.count
            let delayKeys = isAllInOne
                ? String(localized: "Press 1–\(count) to change the Self-Timer delay for this capture.", bundle: .module)
                : String(localized: "Press D or 1–\(count) to change the Self-Timer delay for this capture.", bundle: .module)
            help = Sentences.joined(help, delayKeys)
        }
        setAccessibilityHelp(help)
        if showsKeys, !isResetting, !isAnnotating { layoutKeys(help) }
        refreshShortcuts()
    }

    /// The keys of what is being chosen as the shortcut panel lists them, a few words each: built as `updateHelp` builds
    /// the sentences ? shows, from the same purpose, mode, and state, and asking what the key handling asks
    /// (`handleShortcut`), so the panel names only keys that work now. A drag in hand, the keyboard's frame once its first
    /// corner is set, and a box being drawn in Measure list their own few; Escape comes last.
    var shortcutRows: [ShortcutPanel.Row] {
        if isKeyboardFraming { return keyboardFramingRows }
        if purpose == .measure, measure?.isFindingEdges == true {
            return [ShortcutPanel.Row(key: KeyCap.optionReturn, label: String(localized: "Keep as drawn", bundle: .module)), .cancel]
        }
        if purpose == .measure, isDraggingMeasureBox {
            return [ShortcutPanel.Row(key: KeyCap.option, label: String(localized: "Hold to keep as drawn", bundle: .module)), cancelBoxRow]
        }
        if isDraggingSelection, mode == .area { return dragRows }
        var rows = mode == .window ? windowRows : areaRows
        if canStepAreaElements { rows.append(Self.wheelRow) }
        if supportsKeyboardFraming, adjustmentState != .kept {
            rows.append(ShortcutPanel.Row(key: KeyCap.shiftReturn, label: String(localized: "Set the first corner", bundle: .module)))
        }
        if selfTimerDelay != nil {
            // D steps through the delays outside All-In-One, where it is the Self-Timer's own letter; the digits pick one.
            let key = isAllInOne ? "1–\(selfTimerBar.availableDelays.count)" : "D"
            rows.append(ShortcutPanel.Row(key: key, label: String(localized: "Change the delay", bundle: .module)))
        }
        if selectsContrastColor {
            return rows + [.explainKeys, ShortcutPanel.Row(key: KeyCap.escape, label: String(localized: "Back to color card", bundle: .module))]
        }
        let escape = adjustmentState == .none
            ? ShortcutPanel.Row.cancel
            : ShortcutPanel.Row(key: KeyCap.escape, label: String(localized: "Start over", bundle: .module))
        return rows + [.explainKeys, escape]
    }

    private static var wheelRow: ShortcutPanel.Row {
        ShortcutPanel.Row(key: KeyCap.wheel, label: String(localized: "Part of the window", bundle: .module))
    }

    private var adjustsHighlight: Bool {
        mode == .area && snapsToElements && !isAllInOne && !isDraggingSelection
            && (highlightedWindow != nil || adjustmentState != .none)
    }

    private var highlightRows: [ShortcutPanel.Row] {
        var rows = [
            ShortcutPanel.Row(key: KeyCap.shift, label: String(localized: "Resize all edges", bundle: .module)),
            ShortcutPanel.Row(key: KeyCap.option, label: String(localized: "Resize opposite edges", bundle: .module)),
            ShortcutPanel.Row(key: freeKeyCap, label: String(localized: "Resize one edge", bundle: .module)),
            ShortcutPanel.Row(key: KeyCap.space, label: String(localized: "Choose a window", bundle: .module)),
            ShortcutPanel.Row(key: KeyCap.shift + KeyCap.space, label: String(localized: "Hold to move", bundle: .module)),
        ]
        if adjustmentState == .kept {
            rows.append(ShortcutPanel.Row(key: KeyCap.returnKey, label: String(localized: "Confirm selection", bundle: .module)))
        }
        if let adjustAreaRow { rows.append(adjustAreaRow) }
        if selectsLiveTranslation {
            rows.append(ShortcutPanel.Row(key: "F", label: String(localized: "Translate the whole screen", bundle: .module)))
        }
        if magnifiesWithZ { rows.append(Self.magnifyRow) }
        return rows + [Self.movePixelRow]
    }

    /// All-In-One's Window chip already names its W.
    private var windowRows: [ShortcutPanel.Row] {
        var rows: [ShortcutPanel.Row] = []
        if canCycleWindow { rows.append(ShortcutPanel.Row(key: KeyCap.tab, label: Self.nextWindow)) }
        rows.append(confirmWindowRow)
        if canAddWindows { rows.append(Self.addWindowsRow) }
        if canPickWindowElement { rows.append(Self.wheelRow) }
        rows.append(ShortcutPanel.Row(key: KeyCap.space, label: String(localized: "Choose an area", bundle: .module)))
        if opensWindowChooser, !isAllInOne { rows.append(Self.allWindowsRow) }
        return rows
    }

    /// Before a drag, as the purpose's help says.
    private var areaRows: [ShortcutPanel.Row] {
        if adjustsHighlight { return highlightRows }
        return switch purpose {
        case .color where selectsContrastColor:
            [
                ShortcutPanel.Row(key: KeyCap.returnKey, label: String(localized: "Compare this color", bundle: .module)),
                ShortcutPanel.Row(key: KeyCap.tab, label: String(localized: "Switch format", bundle: .module)),
                Self.movePixelRow,
            ]
        case .color:
            [
                ShortcutPanel.Row(key: KeyCap.returnKey, label: Self.copyColor),
                ShortcutPanel.Row(key: KeyCap.option, label: String(localized: "Click for details", bundle: .module)),
                ShortcutPanel.Row(key: KeyCap.tab, label: String(localized: "Switch format", bundle: .module)),
                Self.movePixelRow,
            ]
        case .measure:
            [
                ShortcutPanel.Row(key: "⌘C", label: String(localized: "Copy measurement", bundle: .module)),
                ShortcutPanel.Row(key: KeyCap.returnKey, label: String(localized: "Copy and close", bundle: .module)),
                ShortcutPanel.Row(key: "F", label: String(localized: "Capture the screen", bundle: .module)),
                ShortcutPanel.Row(key: KeyCap.tab, label: String(localized: "Points or pixels", bundle: .module)),
                ShortcutPanel.Row(key: "T", label: String(localized: "Edge tolerance", bundle: .module)),
            ] + (delegate?.pinnedMeasurements(for: self) != nil
                ? [ShortcutPanel.Row(key: "P", label: String(localized: "Pin to the screen", bundle: .module))] : [])
            + [Self.movePixelRow]
        case .text where selectsLiveTranslation:
            [
                ShortcutPanel.Row(key: KeyCap.space, label: Self.chooseAWindow),
                ShortcutPanel.Row(key: "F", label: String(localized: "Translate the whole screen", bundle: .module)),
                Self.movePixelRow,
            ]
        case .screenshot where isAllInOne && !toolbar.areaOnly:
            allInOneRows
        case .screenshot, .text, .annotate, .record, .scroll:
            choosingRows
        }
    }

    /// Before the drag, including All-In-One's Area only.
    private var choosingRows: [ShortcutPanel.Row] {
        var rows: [ShortcutPanel.Row] = []
        if purpose != .text { rows.append(Self.keepShapeRow) }
        if snapsToText { rows.append(placeFreelyRow) }
        if let adjustAreaRow { rows.append(adjustAreaRow) }
        rows.append(ShortcutPanel.Row(key: KeyCap.space, label: isAllInOne ? String(localized: "Back to Auto", bundle: .module) : Self.chooseAWindow))
        if opensWindowChooser, !isAllInOne { rows.append(Self.allWindowsRow) }
        if purpose.recallsLastArea { rows.append(Self.lastAreaRow) }
        if magnifiesWithZ { rows.append(Self.magnifyRow) }
        if takesColorWithC { rows.append(ShortcutPanel.Row(key: "C", label: Self.copyColor)) }
        rows.append(Self.movePixelRow)
        return isAllInOne ? rows + modesLeftOutRows : rows
    }

    private var confirmWindowRow: ShortcutPanel.Row {
        let label = selectedWindows.isEmpty
            ? String(localized: "Choose the window", bundle: .module)
            : String(localized: "Confirm selection", bundle: .module)
        return ShortcutPanel.Row(key: KeyCap.returnKey, label: label)
    }

    private var allInOneRows: [ShortcutPanel.Row] {
        var rows = [
            ShortcutPanel.Row(key: KeyCap.space, label: String(localized: "Area only", bundle: .module)),
            ShortcutPanel.Row(key: KeyCap.tab, label: Self.nextWindow),
            confirmWindowRow,
        ]
        if canAddWindows { rows.append(Self.addWindowsRow) }
        if purpose.recallsLastArea { rows.append(Self.lastAreaRow) }
        if magnifiesWithZ { rows.append(Self.magnifyRow) }
        if takesColorWithC { rows.append(ShortcutPanel.Row(key: "C", label: Self.copyColor)) }
        rows.append(Self.movePixelRow)
        return rows + modesLeftOutRows
    }

    /// The bar tags visible modes with their letters. Modes omitted in Customize Toolbar… keep their keys.
    private var modesLeftOutRows: [ShortcutPanel.Row] {
        toolbar.modesLeftOut.compactMap { mode in
            mode.choice.key.map { ShortcutPanel.Row(key: $0.uppercased(), label: mode.title) }
        }
    }

    /// Tab keeps the selection adjustable even if the drag has already started. Once framed, the frame
    /// lists Return for its primary action and Tab for its size fields instead.
    private var adjustAreaRow: ShortcutPanel.Row? {
        guard purpose.opensSizeControl(allInOne: isAllInOne) else { return nil }
        return ShortcutPanel.Row(key: KeyCap.tab, label: String(localized: "Adjust selection, then ↩", bundle: .module))
    }

    private var dragRows: [ShortcutPanel.Row] {
        var rows: [ShortcutPanel.Row] = []
        if purpose != .text {
            rows.append(Self.keepShapeRow)
            rows.append(ShortcutPanel.Row(key: KeyCap.option, label: String(localized: "Hold to grow from center", bundle: .module)))
        }
        rows.append(ShortcutPanel.Row(key: KeyCap.space, label: String(localized: "Hold to move", bundle: .module)))
        if let adjustAreaRow { rows.append(adjustAreaRow) }
        if snapsToText { rows.append(placeFreelyRow) }
        if magnifiesWithZ { rows.append(Self.magnifyRow) }
        return rows + [
            Self.moveCornerRow,
            ShortcutPanel.Row(key: KeyCap.delete, label: String(localized: "Start over", bundle: .module)),
            .cancel,
        ]
    }

    /// Once the keyboard's frame has its first corner.
    private var keyboardFramingRows: [ShortcutPanel.Row] {
        let confirm = ShortcutPanel.Row(key: KeyCap.returnKey, label: String(localized: "Confirm", bundle: .module))
        guard purpose == .measure else { return [Self.moveCornerRow, confirm, .cancel] }
        return [
            Self.moveCornerRow, confirm,
            ShortcutPanel.Row(key: KeyCap.optionReturn, label: String(localized: "Keep as drawn", bundle: .module)), cancelBoxRow,
        ]
    }

    /// Escape while Measure's box is being drawn: the box goes, Measure stays.
    private var cancelBoxRow: ShortcutPanel.Row {
        ShortcutPanel.Row(key: KeyCap.escape, label: String(localized: "Cancel the box", bundle: .module))
    }

    private static var chooseAWindow: String { String(localized: "Choose a window", bundle: .module) }
    private static var copyColor: String { String(localized: "Copy color", bundle: .module) }
    private static var nextWindow: String { String(localized: "Next window", bundle: .module) }
    private static var keepShapeRow: ShortcutPanel.Row {
        ShortcutPanel.Row(key: KeyCap.shift, label: String(localized: "Hold to keep shape", bundle: .module))
    }
    /// The key that resizes one edge and places edges freely: Control where Command shows the guide lines.
    private var freeKeyCap: String { guideLinesShow == .whileCommandHeld ? KeyCap.control : KeyCap.command }
    private var placeFreelyRow: ShortcutPanel.Row {
        ShortcutPanel.Row(key: freeKeyCap, label: String(localized: "Hold to place freely", bundle: .module))
    }
    private static var addWindowsRow: ShortcutPanel.Row {
        ShortcutPanel.Row(key: KeyCap.shift, label: String(localized: "Click to add windows", bundle: .module))
    }
    private static var allWindowsRow: ShortcutPanel.Row {
        ShortcutPanel.Row(key: "W", label: String(localized: "All windows", bundle: .module))
    }
    private static var lastAreaRow: ShortcutPanel.Row {
        ShortcutPanel.Row(key: "L", label: String(localized: "Last area", bundle: .module))
    }
    private static var magnifyRow: ShortcutPanel.Row {
        ShortcutPanel.Row(key: "Z", label: String(localized: "Hold to magnify", bundle: .module))
    }
    private static var movePixelRow: ShortcutPanel.Row {
        ShortcutPanel.Row(key: KeyCap.arrows, label: String(localized: "Move a pixel", bundle: .module))
    }
    private static var moveCornerRow: ShortcutPanel.Row {
        ShortcutPanel.Row(key: KeyCap.arrows, label: String(localized: "Move the corner", bundle: .module))
    }

    private var highlightHelp: String {
        if guideLinesShow == .whileCommandHeld {
            return String(localized: "Click to use the highlight. Hold Shift, Option or Control and move the pointer to resize all edges, opposite edges or one edge. Press Space to choose a window, or hold Shift and Space to move the highlight. After adjusting, press Return to confirm or Escape to start over.", bundle: .module)
        }
        return String(localized: "Click to use the highlight. Hold Shift, Option or Command and move the pointer to resize all edges, opposite edges or one edge. Press Space to choose a window, or hold Shift and Space to move the highlight. After adjusting, press Return to confirm or Escape to start over.", bundle: .module)
    }

    private var selectionHelp: String {
        if mode == .window {
            if !selectedWindows.isEmpty {
                return String(localized: "Click or press Return to confirm the selection. Shift-click to add or remove a window. Press Space to drag over an area instead. Press Escape to cancel.", bundle: .module)
            }
            return String(localized: "Click a window to choose it, or press Tab to go through the windows and Return to choose one. Press Space to drag over an area instead. Press Escape to cancel.", bundle: .module)
        }
        if adjustsHighlight { return highlightHelp }
        var help = isDraggingSelection && purpose.takesPicture && !isKeyboardFraming
            ? String(localized: "Hold Space to move the selection. Use the arrow keys to move the corner. Press Delete to start over.", bundle: .module)
            : areaSelectionHelp
        if purpose.opensSizeControl(allInOne: isAllInOne) { help = Sentences.joined(help, Self.adjustAreaHelp) }
        guard snapsToText else { return help }
        return Sentences.joined(help, guideLinesShow == .whileCommandHeld
            ? String(localized: "The selection’s edges snap to text; hold Control to place them freely.", bundle: .module)
            : String(localized: "The selection’s edges snap to text; hold Command to place them freely.", bundle: .module))
    }

    private func keyboardFramingHelp(after help: String) -> String {
        let help = Sentences.joined(help, String(localized: "Use the arrow keys to move to the first corner, then press Shift-Return to set it. Use the arrows to extend the other corner one pixel, ten with Shift, then press Return to confirm.", bundle: .module))
        guard purpose == .measure else { return help }
        return Sentences.joined(help, String(localized: "Option-Return keeps the box exactly as drawn. Return again copies the measurement and closes.", bundle: .module))
    }

    private var areaSelectionHelp: String {
        switch purpose {
        case .text where selectsLiveTranslation: Self.liveTranslationHelp
        case .text: String(localized: "Drag over text to copy it. Press Space to choose a window instead. Press Escape to cancel.", bundle: .module)
        case .annotate: String(localized: "Drag over an area to mark it up. The arrow keys move the corner a pixel, ten with Shift. Hold Shift to keep its shape. Press Space to choose a window instead. Press Escape to cancel.", bundle: .module)
        case .screenshot where isAllInOne: String(localized: "Drag to select an area. In Auto, you can also click a window. Press W to choose a window, F to capture the whole screen, E to mark up, O to copy text, T to translate, S for a scrolling capture, R to record, D for a self-timer, I to pick a color, or M to measure. Press Escape to cancel.", bundle: .module)
        case .screenshot: String(localized: "Drag to capture an area. The arrow keys move the corner a pixel, ten with Shift. Hold Shift to keep its shape. Press Space to capture a window instead. Press Escape to cancel.", bundle: .module)
        case .color where selectsContrastColor:
            Sentences.joined(Self.contrastHelp, String(localized: "Press Tab to switch notations. The arrow keys move the crosshair a pixel, ten with Shift.", bundle: .module))
        case .color: String(localized: "Click or press Return to copy the color under the crosshair; with Option, see it in every notation. Press Tab to switch notations. The arrow keys move the crosshair a pixel, ten with Shift. Press Escape to cancel.", bundle: .module)
        case .measure: String(localized: "Point at something to measure it, or drag a box around it. Command-C copies the measurement, Return copies it and closes, F captures the screen with the measurement on it, and Tab switches between points and pixels. T cycles edge tolerance; plus and minus adjust it. The arrow keys move a pixel. Press Escape to cancel.", bundle: .module)
        case .record where snapsToElements: String(localized: "Drag over an area to record it, or click to record what is highlighted. Clicking the desktop records the whole screen. Press Space to choose a window instead. Press Escape to cancel.", bundle: .module)
        case .record: String(localized: "Drag over an area to record it, or click to record the whole screen. Press Space to choose a window instead. Press Escape to cancel.", bundle: .module)
        case .scroll: String(localized: "Drag over the part that scrolls to capture all of it as one long picture. Press Space to choose a window instead. Press Escape to cancel.", bundle: .module)
        }
    }

    /// The keys of the overlay's purpose, as its VoiceOver help says them.
    var keyHelp: String { accessibilityHelp() ?? "" }

    /// Whether the keys show on this display.
    var showsKeys: Bool { !keyList.layer.isHidden }

    /// What the keys show, a sentence a line, for tests.
    var debugKeys: String { keyList.text }

    /// Shows `help`'s keys a sentence a line in a reading capsule near this display's edge (`keysFrame`), over everything
    /// the overlay shows, in the shortcut panel's place; it is part of the overlay, so it is never in a capture.
    func showKeys(_ help: String) {
        guard !help.isEmpty else { return }
        layoutKeys(help)
        refreshShortcuts()
        VoiceOver.announce(help, from: self)
    }

    private func layoutKeys(_ help: String) {
        let lines = Sentences.split(help)
        guard !lines.isEmpty else { return }
        let mouse = NSEvent.mouseLocation
        withoutAnimation {
            keyList.maximumTextWidth = max(bounds.width - 2 * Self.keysInset - 22, 160)
            keyList.text = lines.joined(separator: "\n")
            let avoidingBar = visibleOverlayControls.reduce(nil as CGRect?) { area, rect in area.map { $0.union(rect) } ?? rect }
            keyList.layer.frame = Self.keysFrame(
                size: keyList.layer.bounds.size, pointer: display.frame.contains(mouse) ? local(mouse) : currentPointer, in: bounds,
                avoiding: avoidingBar
            )
            keyList.layer.isHidden = false
        }
    }

    func handlesKeyHelp(_ event: NSEvent) -> Bool {
        // ? shows the keys of what is being chosen by the display's edge; Escape, or any other key, puts them away, and
        // Escape does nothing more then.
        if event.charactersIgnoringModifiers == "?", event.modifierFlags.intersection([.command, .control, .option]).isEmpty {
            delegate?.overlayViewDidToggleKeys(self)
            return true
        }
        return delegate?.overlayViewDidPutKeysAway(self) == true && event.keyCode == 53
    }

    /// ? steps on from what it shows: where Settings show the shortcut panel only when asked, the panel first, then
    /// `help`'s keys in full sentences in its place; otherwise the sentences. What ? showed goes with the next ?.
    func toggleKeys(_ help: String) {
        if showsKeys {
            putKeysAway()
        } else if shortcutHints == .whenAsked, !shortcutsRequested {
            requestShortcuts(true)
        } else {
            shortcutsRequested = false
            showKeys(help)
        }
    }

    /// Puts away what ? showed, the keys in full sentences or the panel it brought up; true when either showed. A panel
    /// Settings show always stays.
    @discardableResult
    func putKeysAway() -> Bool {
        guard showsKeys || shortcutsRequested else { return false }
        shortcutsRequested = false
        withoutAnimation {
            keyList.layer.isHidden = true
            updateHintPill()
        }
        refreshShortcuts()
        return true
    }

    /// Brings up the shortcut panel as ? does where Settings show it only when asked, or takes it down; the controller
    /// keeps every display's in step, so it follows the pointer.
    func requestShortcuts(_ requested: Bool) {
        guard shortcutsRequested != requested else { return }
        shortcutsRequested = requested
        withoutAnimation { updateHintPill() }
        refreshShortcuts()
    }

    var visibleOverlayControls: [CGRect] {
        [
            (!toolbar.isHidden && toolbar.alphaValue > 0) ? toolbar.frame : nil,
            (!selfTimerBar.isHidden && selfTimerBar.alphaValue > 0) ? selfTimerBar.frame : nil,
            !hintPill.layer.isHidden ? hintPill.layer.frame : nil,
        ].compactMap(\.self)
    }

    /// Where the keys go (y up, as this view lays out): centered across `bounds`, `keysInset` in from its top or bottom
    /// edge, whichever is further from `pointer` (the bottom without one), so they never cover what it points at; at the
    /// bottom, 12 pt over `bar` when it shows. Kept 6 pt inside, as every reading is.
    static func keysFrame(size: CGSize, pointer: CGPoint?, in bounds: CGRect, avoiding bar: CGRect?) -> CGRect {
        let bottom = max(bounds.minY + keysInset, (bar?.maxY ?? -.greatestFiniteMagnitude) + 12)
        let top = bounds.maxY - keysInset - size.height
        let pointsLow = pointer.map { $0.y < bounds.midY } ?? false
        let y = pointsLow ? top : bottom
        let room = bounds.insetBy(dx: 6, dy: 6)
        return CGRect(
            x: min(max(bounds.midX - size.width / 2, room.minX), room.maxX - size.width),
            y: min(max(y, room.minY), room.maxY - size.height), width: size.width, height: size.height
        )
    }

    /// Tells VoiceOver what the crosshair is on now (the color, or the measurement), for keys that move it
    /// or change the reading; the pointer's own moves only update the value.
    func announceValue() {
        if supportsKeyboardFraming, purpose != .measure, !isDraggingSelection, highlightedWindow == nil, let pointer = currentPointer {
            let pixel = pixelCoordinate(at: pointer)
            setAccessibilityValue(String(localized: "Crosshair at \(pixel.x), \(pixel.y) pixels from the top left.", bundle: .module))
        }
        guard let value = accessibilityValue() as? String, !value.isEmpty else { return }
        VoiceOver.announce(value, from: self, priority: .medium)
    }

    /// Shows a compact, non-intrusive shortcut hint capsule at bottom-center in Pick Color and Window modes, and,
    /// before an area is chosen, for the purposes nothing else names (`OverlayController.Purpose.hintName`);
    /// hidden while dragging, annotating, or when the pointer is on another display. While the shortcut panel lists the
    /// keys, the capsule keeps only what the panel doesn't say: the purpose's name, or Live Translation's instructions.
    func updateHintPill() {
        guard let text = pointerHint else {
            hintPill.layer.isHidden = true
            return
        }
        hintPill.text = text
        let pillSize = hintPill.layer.bounds.size
        let toolbarVisible = !toolbar.isHidden && toolbar.alphaValue > 0
        let selfTimerVisible = !selfTimerBar.isHidden && selfTimerBar.alphaValue > 0
        var y = hintOriginY(for: pillSize, toolbarVisible: toolbarVisible, timerVisible: selfTimerVisible)
        let maxX = max(6, bounds.maxX - pillSize.width - 6)
        let maxY = max(6, bounds.maxY - pillSize.height - 6)
        let x = min(max((bounds.width - pillSize.width) / 2, 6), maxX)
        y = min(max(y, 6), maxY)
        if selfTimerVisible,
           CGRect(x: x, y: y, width: pillSize.width, height: pillSize.height).intersects(selfTimerBar.frame.insetBy(dx: -4, dy: -4)) {
            y = min(selfTimerBar.frame.maxY + 8, maxY)
        }
        hintPill.layer.frame.origin = CGPoint(x: x, y: y)
        hintPill.layer.isHidden = false
    }

    private var pointerHint: String? {
        guard !isAnnotating, !isDraggingSelection, currentPointer != nil else { return nil }
        let listsKeys = listsShortcuts
        if mode == .window, listsKeys { return nil }
        if mode == .window {
            if !canAddWindows { return String(localized: "Tab Cycle", bundle: .module) }
            if canPickWindowElement {
                return String(localized: "Scroll Element · Tab Cycle · ⇧ Click Multi-select", bundle: .module)
            }
            return String(localized: "Tab Cycle · ⇧ Click Multi-select", bundle: .module)
        }
        if selectsContrastColor { return listsKeys ? nil : String(localized: "Pick a comparison color · Esc Back", bundle: .module) }
        if purpose == .color { return listsKeys ? nil : String(localized: "⌥ Click for details · Tab Format", bundle: .module) }
        if selectsLiveTranslation, selection.rect == nil { return Self.liveTranslationHelp }
        guard selection.rect == nil, let name = purpose.hintName else { return nil }
        return listsKeys ? name : String(localized: "\(name) · ? Keys · Esc Cancel", bundle: .module)
    }

    private func hintOriginY(for pillSize: CGSize, toolbarVisible: Bool, timerVisible: Bool) -> CGFloat {
        if toolbarVisible {
            let below = toolbar.frame.minY - pillSize.height - 8
            if below >= 6 { return below }
            return timerVisible ? max(toolbar.frame.maxY, selfTimerBar.frame.maxY) + 8 : toolbar.frame.maxY + 8
        }
        guard timerVisible else { return 18 }
        let below = selfTimerBar.frame.minY - pillSize.height - 8
        return below >= 6 ? below : selfTimerBar.frame.maxY + 8
    }
}
