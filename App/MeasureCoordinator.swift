import AppKit
import OMSAnnotate
import OMSCapture
import OMSCore
import OMSUI

/// Measure: the frozen screen with the ruler, on its own or turned to from All-In-One (M). ⌘C copies the measurement
/// and Return copies it and closes; F keeps the display as a capture with the measurement on it as marks to edit; Tab
/// switches units, T cycles edge tolerance; both are remembered. C takes the color under the crosshair.
final class MeasureCoordinator {
    private let settings: SettingsStore
    private let overlay: OverlayController
    private let colorPicker: ColorPickerCoordinator
    private let captures: CaptureCoordinator
    private let copied = CopiedHUD()

    init(settings: SettingsStore, overlay: OverlayController, colorPicker: ColorPickerCoordinator, captures: CaptureCoordinator) {
        self.settings = settings
        self.overlay = overlay
        self.colorPicker = colorPicker
        self.captures = captures
    }

    /// Shows the overlay with the ruler.
    /// - Parameter copiesToClipboard: false for scripted checks, which never touch the clipboard.
    func measure(copiesToClipboard: Bool = true, options: ResolvedCaptureOptions? = nil, asksForName: Bool = true) {
        measure(followUp: .init(asksForName: asksForName, options: options), copiesToClipboard: copiesToClipboard)
    }

    /// Preserve the originating request for a screenshot taken with F, including URL requests.
    func measure(followUp: CaptureFollowUp, copiesToClipboard: Bool = true) {
        guard !overlay.isActive else { return }
        configureOverlay(copiesToClipboard: copiesToClipboard, followUp: followUp)
        overlay.begin(mode: .area, purpose: .measure) { [weak self] outcome in
            guard let self else { return }
            overlay.onMeasureUnitChange = nil
            overlay.onMeasureToleranceChange = nil
            overlay.onCopyMeasurement = nil
            overlay.onCaptureMeasurement = nil
            if case .color(let color, let point, _, let modifiers, let keyboard) = outcome {
                colorPicker.deliver(color, at: point, modifiers: modifiers, keyboard: keyboard, copiesToClipboard: copiesToClipboard)
            }
        }
    }

    /// The ruler as Settings have it, and what remembers a change to it and copies its measurement: for Measure, and for
    /// All-In-One turning into Measure in its own session (whose end hands any color taken on, as a capture's does).
    func configureOverlay(copiesToClipboard: Bool, followUp: CaptureFollowUp) {
        overlay.measureUnit = settings.measureUnit
        overlay.measureTolerance = settings.measureTolerance
        overlay.measureSnapsToContent = settings.measureSnapsToContent
        overlay.colorFormat = settings.colorFormat
        overlay.onMeasureUnitChange = { [weak self] unit in self?.settings.measureUnit = unit }
        overlay.onMeasureToleranceChange = { [weak self] tolerance in self?.settings.measureTolerance = tolerance }
        overlay.onCopyMeasurement = { [weak self] text, point, closing in
            self?.copy(text, toClipboard: copiesToClipboard, closingAt: closing ? point : nil)
        }
        let context = captures.overlayContext(copiesToClipboard: copiesToClipboard, followUp: followUp)
        overlay.onCaptureMeasurement = { [weak self] frame, measurement in
            guard let self else { return }
            let marks = AnnotationDocument(pixelSize: CGSize(width: frame.image.width, height: frame.image.height), measurement: measurement)
            let followUp = captures.acceptingScreenshot(context.followUp)
            // Register the confirmed measurement before yielding the main actor to a possible Quit.
            let endDelivery = followUp.isManualScreenshot ? captures.beginManualDelivery() : nil
            Task {
                defer { endDelivery?() }
                await self.captures.deliverMeasured(
                    frame, marks: marks, appName: context.app, windowTitle: context.title, copiesToClipboard: copiesToClipboard, followUp: followUp
                )
            }
        }
    }

    /// Copies the measurement. ⌘C leaves the overlay up, and its reading says "Copied"; Return closes it, and
    /// the copied reading shows by where the crosshair was.
    private func copy(_ text: String, toClipboard: Bool, closingAt point: CGPoint?) {
        if toClipboard {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
        }
        if let point { copied.show(String(localized: "Copied \(text)"), near: point) }
    }
}
