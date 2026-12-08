import AppKit
import OMSCore
import OMSDesign

/// Measure's own keys and menu: U switches the ruler's unit, F captures what it measures, and P pins that to the screen;
/// a right-click opens a menu that pins it, or one of its lines alone, and clears every pinned measurement.
extension OverlayView {
    /// U, and P or F without ⌘, ⌃ or ⌥, while measuring: false for any other key, and for P where Measure pins nothing.
    func handleMeasureCharacter(_ character: String?, event: NSEvent) -> Bool {
        guard purpose == .measure else { return false }
        if character == "u" { return toggleRulerUnit() }
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }
        if character == "p" { return pinMeasurement(.all) }
        guard character == "f" else { return false }
        if let imprint = measure?.imprint { delegate?.overlayView(self, didCaptureMeasurement: imprint.measurement, of: imprint.frame) }
        return true
    }

    /// Measure's menu: pin what the ruler shows, all of it or one of its lines, and clear what is pinned. Nil with nothing
    /// to pin or clear.
    func measureMenu() -> NSMenu? {
        guard purpose == .measure, let measure, let pinned = delegate?.pinnedMeasurements(for: self) else { return nil }
        let pins = pinItems(for: measure)
        let clear = pinned.isEmpty ? [] : [clearPinnedItem()]
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.items = pins + (pins.isEmpty || clear.isEmpty ? [] : [.separator()]) + clear
        return menu.items.isEmpty ? nil : menu
    }

    /// Pins `part` of what the ruler shows to the screen, and its reading says so a moment; with nothing measured, nothing.
    /// False where Measure pins nothing.
    @discardableResult
    func pinMeasurement(_ part: RulerPart) -> Bool {
        guard let measure, delegate?.pinnedMeasurements(for: self) != nil else { return false }
        guard let marks = measure.pinnable(part) else { return true }
        delegate?.overlayView(self, didPin: marks)
        if let said = measure.flashPinned(part) { VoiceOver.announce(said, from: self) }
        return true
    }

    /// Draws `marks`, the measurements pinned on this display, over the frozen screen as the live screen shows them.
    func showPinnedMeasurements(_ marks: [RulerMarks]) {
        measure?.showPinned(marks)
    }

    /// What the measurements pinned on this display are drawn as, for tests.
    var debugPinnedMarks: [RulerMarks] { measure?.pinnedMarks ?? [] }

    /// Pin Measurement, with Pin Width and Pin Height for the lines the ruler shows; none with nothing to pin.
    private func pinItems(for measure: MeasureOverlay) -> [NSMenuItem] {
        guard measure.pinnable(.all) != nil else { return [] }
        var items = [pinItem(String(localized: "Pin Measurement", bundle: .module), part: .all, key: "p")]
        if measure.pinnable(.across) != nil { items.append(pinItem(String(localized: "Pin Width", bundle: .module), part: .across)) }
        if measure.pinnable(.down) != nil { items.append(pinItem(String(localized: "Pin Height", bundle: .module), part: .down)) }
        return items
    }

    private func pinItem(_ title: String, part: RulerPart, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(pinChosen(_:)), keyEquivalent: key)
        item.keyEquivalentModifierMask = []
        item.representedObject = part
        item.target = self
        return item
    }

    private func clearPinnedItem() -> NSMenuItem {
        let item = NSMenuItem(
            title: String(localized: "Clear Pinned Measurements", bundle: .module), action: #selector(clearPinnedMeasurementsChosen(_:)),
            keyEquivalent: ""
        )
        item.target = self
        return item
    }

    @objc private func pinChosen(_ sender: NSMenuItem) {
        guard let part = sender.representedObject as? RulerPart else { return }
        pinMeasurement(part)
    }

    @objc private func clearPinnedMeasurementsChosen(_ sender: NSMenuItem) {
        delegate?.overlayViewDidClearPinnedMeasurements(self)
    }
}
