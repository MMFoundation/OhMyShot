import AppKit
import OMSCore
import OMSDesign

/// Pinning Measure's measurements to the screen: P pins what the ruler shows; a right-click opens a menu that pins it, or
/// one of its lines alone, and clears every pinned measurement.
extension OverlayView {
    /// Measure's menu: pin what the ruler shows, all of it or one of its lines, and clear what is pinned. Nil with nothing
    /// to pin or clear.
    func measureMenu() -> NSMenu? {
        guard purpose == .measure, let measure, let pinned = delegate?.pinnedMeasurements(for: self) else { return nil }
        let menu = NSMenu()
        menu.autoenablesItems = false
        if measure.pinnable(.all) != nil {
            menu.addItem(pinItem(String(localized: "Pin Measurement", bundle: .module), part: .all, key: "p"))
            if measure.pinnable(.across) != nil {
                menu.addItem(pinItem(String(localized: "Pin Width", bundle: .module), part: .across))
            }
            if measure.pinnable(.down) != nil {
                menu.addItem(pinItem(String(localized: "Pin Height", bundle: .module), part: .down))
            }
        }
        if !pinned.isEmpty {
            if !menu.items.isEmpty { menu.addItem(.separator()) }
            let clear = NSMenuItem(
                title: String(localized: "Clear Pinned Measurements", bundle: .module), action: #selector(clearPinnedMeasurementsChosen(_:)),
                keyEquivalent: ""
            )
            clear.target = self
            menu.addItem(clear)
        }
        return menu.items.isEmpty ? nil : menu
    }

    /// Pins `part` of what the ruler shows to the screen, and its reading says so a moment; with nothing measured, nothing.
    func pinMeasurement(_ part: RulerPart) {
        guard let measure, delegate?.pinnedMeasurements(for: self) != nil, let marks = measure.pinnable(part) else { return }
        delegate?.overlayView(self, didPin: marks)
        if let said = measure.flashPinned(part) { VoiceOver.announce(said, from: self) }
    }

    /// Draws `marks`, the measurements pinned on this display, over the frozen screen as the live screen shows them.
    func showPinnedMeasurements(_ marks: [RulerMarks]) {
        measure?.showPinned(marks)
    }

    /// What the measurements pinned on this display are drawn as, for tests.
    var debugPinnedMarks: [RulerMarks] { measure?.pinnedMarks ?? [] }

    private func pinItem(_ title: String, part: RulerPart, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(pinChosen(_:)), keyEquivalent: key)
        item.keyEquivalentModifierMask = []
        item.representedObject = part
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
