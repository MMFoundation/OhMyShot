import Foundation

/// What the file settings make of the app's own files: how a screenshot is written and what a saved file is called.
extension SettingsStore {
    /// How screenshots are written where they leave the app.
    public var screenshotOutput: ScreenshotOutput {
        screenshotOutput(overrides: .init())
    }

    func screenshotOutput(overrides: CustomCaptureShortcut.OutputOverrides) -> ScreenshotOutput {
        let wantsWatermark = overrides.addsWatermark ?? addsWatermark
        return ScreenshotOutput(
            format: overrides.format ?? screenshotFormat,
            quality: overrides.quality ?? screenshotQuality,
            retinaAtOneX: overrides.retinaAtOneX ?? savesRetinaAtOneX,
            convertsToSRGB: overrides.convertsToSRGB ?? convertsToSRGB,
            addsBorder: overrides.addsBorder ?? addsBorder,
            watermark: wantsWatermark ? Watermark(text: watermarkText, tone: watermarkTone, opacity: watermarkOpacity, size: watermarkSize) : nil
        )
    }

    public var fileNameTemplate: FilenameTemplate {
        FilenameTemplate(pattern: fileNamePattern)
    }

    /// The name the next capture or saved file would take: the pattern with the number it would take, which is not
    /// taken until a file is saved under it (`reserveFileName`). For a capture's name in the history and a preview in
    /// Settings.
    public func nextFileName(date: Date, appName: String?, windowTitle: String?) -> String {
        let template = fileNameTemplate
        let name = template.name(date: date, appName: appName, windowTitle: windowTitle, counter: nextFileNumber)
        guard nextFileNumber == .max, template.usesCounter else { return name }
        // An exhausted counter still offers distinct names until the user resets it.
        let suffix = "-" + fileCounterGeneration.uuidString
        return FilenameTemplate.cut(name, toBytes: FilenameTemplate.longestName - suffix.utf8.count) + suffix
    }

    /// A name made from the pattern for a file that is about to be saved, and the number it took.
    public struct ReservedFileName: Equatable, Sendable {
        public let name: String
        /// The `{counter}` value the name holds; nil when the pattern has none, and then no number was taken.
        public let number: Int?
        fileprivate let generation: UUID?
    }

    /// Makes the name the next file saved from the pattern takes and takes its number now, so a file that is named
    /// while another still waits (a name asked for, a Save As panel up) never gets the same one. The number is taken
    /// only when the pattern has `{counter}`. Whoever reserved it saves the file under `name`, or gives the number
    /// back with `release`.
    public func reserveFileName(date: Date, appName: String?, windowTitle: String?) -> ReservedFileName {
        let name = nextFileName(date: date, appName: appName, windowTitle: windowTitle)
        guard fileNameTemplate.usesCounter else { return ReservedFileName(name: name, number: nil, generation: nil) }
        let number = nextFileNumber
        fileCounterGeneration = UUID()
        if number < .max { nextFileNumber += 1 }
        return ReservedFileName(name: name, number: number, generation: fileCounterGeneration)
    }

    /// Gives a reserved number back: no file was saved under the name (the person cancelled, or typed a name of their
    /// own). Only the latest number can be taken back; when another file has reserved one since, the gap stays, since
    /// that file's number is not to change.
    public func release(_ reservation: ReservedFileName) {
        guard let number = reservation.number, reservation.generation == fileCounterGeneration,
              number < .max, nextFileNumber == number + 1 else { return }
        nextFileNumber = number
    }
}
