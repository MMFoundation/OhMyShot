import AppKit
import Foundation
import OMSCore
import OMSDesign
import SwiftUI

/// Settings › Screenshots: what happens to a screenshot, and the file and picture it is kept as. The folder saves go to
/// is in General, since recordings and text are saved there too.
struct ScreenshotsSettingsView: View {
    @Bindable var settings: SettingsStore
    let destinations: UploadDestinationStore
    let backgrounds: SettingsDependencies.Backgrounds
    private var hasDestination: Bool { destinations.defaultDestination != nil }

    var body: some View {
        SettingsPane {
            SettingsHeading(title: SettingsSections.afterCapture, first: true)
            SettingsRow(String(localized: "After screenshot", bundle: .module), help: [
                HelpTopic(String(localized: "After screenshot", bundle: .module), hasDestination
                    ? Text("Copy puts the capture on the clipboard. Quick Access shows it as a card in the corner of the screen, to copy, save, or drag into another app. Save puts it in the folder chosen in General. Upload sends it to your default destination.", bundle: .module)
                    : Text("Copy puts the capture on the clipboard. Quick Access shows it as a card in the corner of the screen, to copy, save, or drag into another app. Save puts it in the folder chosen in General.", bundle: .module)),
            ]) {
                AfterCaptureChoices(
                    settings: settings, kind: .screenshot, hasDestination: hasDestination,
                    keptNowhere: Text("Captures won’t be kept anywhere.", bundle: .module),
                    keptInHistoryOnly: Text("Captures go only to History.", bundle: .module)
                )
            }
            SettingsRow(String(localized: "Background", bundle: .module), help: [
                HelpTopic(String(localized: "Background", bundle: .module), Text("Sets the automatic background for new captures. Rounded corners and shadow rounds area and display captures and adds a soft shadow. Window captures keep native rounded corners; their native shadow is controlled separately in Capture › Windows. In Capture › Windows, Screenshot background uses the saved preset selected here, skipping Rounded corners and shadow for windows. Save a background as a preset with the editor’s Background tool.", bundle: .module)),
                HelpTopic(String(localized: "Hide", bundle: .module), Text("Screenshots of an area or a display leave out the menu bar or the Dock, with the wallpaper in their place. They stay on your screen, and a window’s capture never has them.", bundle: .module)),
            ]) {
                let presets = backgrounds.snapshot
                Picker(selection: Binding(get: { presets.automatic }, set: { backgrounds.setAutomatic($0) })) {
                    Text("None", bundle: .module).tag(UUID?.none)
                    if !presets.choices.isEmpty { Divider() }
                    ForEach(presets.choices) { preset in
                        Text(preset.name).tag(Optional(preset.id))
                    }
                } label: {
                    Text("Background", bundle: .module)
                }
                .labelsHidden()
                .fixedSize()
                .disabled(presets.choices.isEmpty)
            }
            SettingsRow(String(localized: "Hide", bundle: .module)) {
                HStack(spacing: 12) {
                    Toggle(isOn: $settings.screenshotsHideMenuBar) {
                        Text("Menu bar", bundle: .module)
                    }
                    Toggle(isOn: $settings.screenshotsHideDock) {
                        Text("Dock", bundle: .module)
                    }
                }
            }

            SettingsHeading(title: SettingsSections.imageOutput)

            SettingsRow(String(localized: "Format", bundle: .module), help: [
                HelpTopic(String(localized: "Format", bundle: .module), Text("Screenshots you save, drag out, upload, or hand to a shortcut are written in this format; the slider sets how much JPEG and HEIC give up for size. History keeps every capture as a PNG, so editing and reading text are never affected. JPEG has no transparency, so a window’s clear corners turn white. With Freeze the screen and Convert to sRGB off, a HEIC saved as the screenshot is taken also keeps the brightness of an HDR display.", bundle: .module)),
                HelpTopic(String(localized: "Save Retina screenshots at 1×", bundle: .module), Text("A screenshot taken at 2× is scaled down to its size in points where it leaves the app. The clipboard’s picture follows too.", bundle: .module)),
                HelpTopic(String(localized: "Convert to sRGB", bundle: .module), Text("A wide-gamut display captures in Display P3. Converting makes colors look the same in apps that ignore color profiles.", bundle: .module)),
                HelpTopic(String(localized: "Add a 1 px border", bundle: .module), Text("Draws a faint dark line around the picture’s edge, so a light screenshot shows on a white page. A picture with clear corners or a shadow, like a window’s, gets none.", bundle: .module)),
            ]) {
                HStack(spacing: 8) {
                    Picker(selection: $settings.screenshotFormat) {
                        ForEach(ImageExporter.Format.allCases, id: \.self) { format in
                            Text(verbatim: format.title).tag(format)
                        }
                    } label: {
                        Text("Format", bundle: .module)
                    }
                    .labelsHidden()
                    .fixedSize()
                    // Only JPEG and HEIC give up anything for size; a PNG is lossless, and a slider shown dimmed for
                    // it looked stuck, so it says so in the slider's place. The label sits beside the slider rather
                    // than in it: a slider's own label shares the slider's width, and the track ran over it.
                    if settings.screenshotFormat == .png {
                        Text("Lossless", bundle: .module)
                            .foregroundStyle(.secondary)
                    } else {
                        HStack(spacing: 8) {
                            Text("Quality", bundle: .module)
                                .accessibilityHidden(true)
                            ScreenshotQualitySlider(quality: $settings.screenshotQuality)
                        }
                    }
                }
            }
            SettingsRow(String(localized: "Pictures", bundle: .module)) {
                VStack(alignment: .leading, spacing: 6) {
                    Toggle(isOn: $settings.savesRetinaAtOneX) {
                        Text("Save Retina screenshots at 1×", bundle: .module)
                    }
                    Toggle(isOn: $settings.convertsToSRGB) {
                        Text("Convert to sRGB", bundle: .module)
                    }
                    Toggle(isOn: $settings.addsBorder) {
                        Text("Add a 1 px border", bundle: .module)
                    }
                    Toggle(isOn: $settings.addsWatermark) {
                        Text("Add a watermark", bundle: .module)
                    }
                    .help(String(localized: "Tiles this text, faint, across every copy that leaves OhMyShot. The history keeps the capture as it was, and printing prints it so.", bundle: .module))
                    if settings.addsWatermark {
                        VStack(alignment: .leading, spacing: 8) {
                            TextField(text: $settings.watermarkText, prompt: Text("Watermark text", bundle: .module)) {
                                Text("Watermark text", bundle: .module)
                            }
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .frame(maxWidth: 260)

                            if settings.watermarkText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                Text("Enter watermark text above to apply it to exported screenshots.", bundle: .module)
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }

                            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                                GridRow {
                                    Text("Tone", bundle: .module)
                                        .foregroundStyle(.secondary)
                                    WatermarkToneSegmentedControl(selection: $settings.watermarkTone)
                                        .frame(width: 184, height: 22)
                                }
                                GridRow {
                                    Text("Opacity", bundle: .module)
                                        .foregroundStyle(.secondary)
                                        .accessibilityHidden(true)
                                    HStack(spacing: 8) {
                                        Slider(value: Binding {
                                            settings.watermarkOpacity
                                        } set: {
                                            let stepped = ($0 * 20).rounded() / 20
                                            settings.watermarkOpacity = min(max(stepped, Watermark.opacityRange.lowerBound), Watermark.opacityRange.upperBound)
                                        }, in: Watermark.opacityRange) {
                                            Text("Opacity", bundle: .module)
                                        }
                                        .labelsHidden()
                                        .accessibilityValue(Text(settings.watermarkOpacity, format: .percent.precision(.fractionLength(0))))
                                        Text(settings.watermarkOpacity, format: .percent.precision(.fractionLength(0)))
                                            .monospacedDigit()
                                            .foregroundStyle(.secondary)
                                            .frame(width: 38, alignment: .trailing)
                                            .accessibilityHidden(true)
                                    }
                                    .frame(width: 184)
                                }
                                GridRow {
                                    Text("Size", bundle: .module)
                                        .foregroundStyle(.secondary)
                                        .accessibilityHidden(true)
                                    HStack(spacing: 6) {
                                        Text("Small", bundle: .module)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .fixedSize()
                                            .accessibilityHidden(true)
                                        Slider(value: $settings.watermarkSize, in: Watermark.sizeRange) {
                                            Text("Size", bundle: .module)
                                        }
                                        .labelsHidden()
                                        .accessibilityValue(Text(watermarkSizeProgress, format: .percent.precision(.fractionLength(0))))
                                        Text("Large", bundle: .module)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .fixedSize()
                                            .accessibilityHidden(true)
                                    }
                                    .frame(width: 184)
                                }
                            }
                        }
                        .padding(.leading, 20)
                        .padding(.top, 2)
                    }
                }
            }

            SettingsHeading(title: SettingsSections.filenames)

            SettingsRow(String(localized: "File name", bundle: .module), help: FileNameSettings.help + [
                HelpTopic(String(localized: "Clipboard", bundle: .module), Text("File and picture also puts the file on the clipboard, in the format above, so Finder, Mail, and chat apps paste the file while image editors paste the picture. Some apps paste the file where you wanted the picture.", bundle: .module)),
            ]) {
                FileNameSettings(settings: settings)
            }
            SettingsRow(String(localized: "Clipboard", bundle: .module)) {
                Picker(selection: $settings.clipboardFormat) {
                    Text("Picture only", bundle: .module).tag(ClipboardFormat.pictureOnly)
                    Text("File and picture", bundle: .module).tag(ClipboardFormat.fileAndPicture)
                } label: {
                    Text("Clipboard", bundle: .module)
                }
                .labelsHidden()
                .fixedSize()
            }
        }
    }
}

/// Shared by Screenshots and the per-shortcut output settings, each with its own visible label.
struct ScreenshotQualitySlider: View {
    @Binding var quality: Double

    var body: some View {
        let percent = Text(quality, format: .percent.precision(.fractionLength(0)))
        // Round to 5 percent here. A stepped slider draws eleven crowded dots under the short track.
        Slider(value: Binding {
            quality
        } set: {
            quality = ($0 * 20).rounded() / 20
        }, in: ScreenshotOutput.qualities) {
            Text("Quality", bundle: .module)
        }
        .labelsHidden()
        .frame(width: 110)
        // VoiceOver should read the actual percent, not progress through the 50 to 100 percent range.
        .accessibilityValue(percent)
        percent.monospacedDigit()
            .foregroundStyle(.secondary)
            .frame(width: 40, alignment: .trailing)
            .accessibilityHidden(true)
    }
}

extension ScreenshotsSettingsView {
    fileprivate var watermarkSizeProgress: Double {
        let span = Watermark.sizeRange.upperBound - Watermark.sizeRange.lowerBound
        return min(max((settings.watermarkSize - Watermark.sizeRange.lowerBound) / span, 0), 1)
    }
}

/// Full-width two-option segmented control for watermark tone so Dark/Light aligns cleanly with the sliders below in every locale.
private struct WatermarkToneSegmentedControl: View {
    @Binding var selection: Watermark.Tone
    @Environment(\.locale) private var locale

    var body: some View {
        NativeSegmentedControl(
            selection: $selection, options: [(.dark, localized("Dark")), (.light, localized("Light"))],
            accessibilityLabel: localized("Tone"), invalidSelection: .dark
        )
    }

    private func localized(_ key: String.LocalizationValue) -> String {
        var resource = LocalizedStringResource(key, bundle: .atURL(Bundle.module.bundleURL))
        resource.locale = locale
        return String(localized: resource)
    }
}
