import AppKit
import OMSCore

extension OverlayController {
    /// Gives the overlay on `display` the keyboard, so its view hears the keys: they act on what is under the crosshair
    /// there.
    func giveKeyboard(to display: DisplayInfo?) {
        guard let id = display?.id, let entry = entries[id] else { return }
        keyDisplayID = id
        if presentsPanels, !entry.panel.isKeyWindow { entry.panel.makeKey() }
        if entry.panel.firstResponder !== entry.view { entry.panel.makeFirstResponder(entry.view) }
    }

    /// Moves keyboard focus to the display covering `point` when the user is hovering freely across displays,
    /// so keyboard shortcuts (`Return`, `⌘C`, `C`, `F`, `W`, `Tab`, `[`, `]`) act on the pointer's display.
    func focusDisplay(at point: CGPoint) {
        guard isActive, hasInputForKeyboardFocus, !hasActiveDrag, setup?.superview == nil,
              windowPicker == nil, !isAnnotating,
              !entries.values.contains(where: { $0.view.isDraggingMeasureBox }),
              (!presentsPanels || NSEvent.pressedMouseButtons == 0),
              let target = currentLayout.display(at: point),
              let entry = entries[target.id] else { return }
        if keyDisplayID == target.id, (!presentsPanels || entry.panel.isKeyWindow), entry.panel.firstResponder === entry.view {
            return
        }
        keyDisplayID = target.id
        if presentsPanels { entry.panel.makeKey() }
        entry.panel.makeFirstResponder(entry.view)
    }
}
