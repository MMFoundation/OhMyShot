import AppKit
import OMSCore
import OSLog

extension OverlayController {
    func overlayView(_ view: OverlayView, didPickColorAt point: CGPoint, modifiers: NSEvent.ModifierFlags, keyboard: Bool) {
        // After the arrow keys the crosshair says where the color is.
        let location = nudged ? (pointer ?? point) : point
        guard isActive, let display = currentLayout.display(at: location), let color = entries[display.id]?.view.color(at: location) else { return }
        Log.capture.notice("Picked \(color.hex, privacy: .public) (\(color.displayP3, privacy: .public)\(color.isInSRGB ? "" : ", outside sRGB", privacy: .public)) at \(NSStringFromPoint(location), privacy: .public)")
        end(.color(color, at: location, display: display, modifiers: modifiers, keyboard: keyboard))
    }

    func overlayView(_ view: OverlayView, didCopyMeasurement text: String, ending: Bool) {
        onCopyMeasurement?(text, pointer ?? NSEvent.mouseLocation, ending)
        if ending { end(.cancelled) }
    }

    func overlayView(_ view: OverlayView, didChangeColorFormat format: ColorFormat) {
        guard isActive, purpose == .color else { return }
        colorFormat = format
        for entry in entries.values {
            entry.view.setColorFormat(format)
        }
        onColorFormatChange?(format)
    }

    func overlayView(_ view: OverlayView, didChangeSelfTimerDelay seconds: Int) {
        guard isActive, currentSelfTimerDelay != nil else { return }
        let clamped = max(seconds, 1)
        currentSelfTimerDelay = clamped
        options.selfTimerDelay = clamped
        for entry in entries.values {
            entry.view.setSelfTimerDelay(clamped)
        }
        onSelfTimerDelayChange?(clamped)
    }

    func overlayView(_ view: OverlayView, didChangeSelectedWindows targets: [WindowTarget]) {
        selectedWindows = targets
        for entry in entries.values where entry.view !== view {
            entry.view.setSelectedWindows(targets)
        }
    }

    func overlayView(_ view: OverlayView, didCaptureMeasurement measurement: RulerMeasurement, of frame: CapturedFrame) {
        // The overlay goes first, so the screen comes back at once; the capture is kept after. Ending the session lets
        // its handlers go, so this one is held first.
        let capture = onCaptureMeasurement
        end(.cancelled)
        capture?(frame, measurement)
    }

    func overlayView(_ view: OverlayView, didChangeUnit unit: MeasureUnit) {
        measureUnit = unit
        for entry in entries.values {
            entry.view.setMeasureUnit(unit, announce: entry.view === view)
        }
        onMeasureUnitChange?(unit)
    }

    func overlayView(_ view: OverlayView, didChangeTolerance tolerance: MeasureTolerance) {
        guard isActive, purpose == .measure else { return }
        measureTolerance = tolerance
        for entry in entries.values {
            entry.view.setMeasureTolerance(tolerance, announce: entry.view === view)
        }
        onMeasureToleranceChange?(tolerance)
    }
}
