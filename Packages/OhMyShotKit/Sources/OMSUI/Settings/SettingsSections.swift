import Foundation
import OMSCore

/// Search uses the same labels as the forms, including before a pane is built.
/// The jump menu reads the rendered headings directly so its order always follows the form.
enum SettingsSections {
    static let startup = String(localized: "Language & Startup", bundle: .module)
    static let appearance = String(localized: "Menu Bar & Appearance", bundle: .module)
    static let files = String(localized: "Files & History", bundle: .module)
    static let privacy = String(localized: "Privacy & Maintenance", bundle: .module)

    static let selection = String(localized: "Selection & Pointer", bundle: .module)
    static let captureControls = String(localized: "Capture Controls", bundle: .module)
    static let windows = String(localized: "Window Capture", bundle: .module)
    static let markup = String(localized: "In-Place Markup", bundle: .module)

    static let afterCapture = String(localized: "After Capture", bundle: .module)
    static let imageOutput = String(localized: "Image Output", bundle: .module)
    static let filenames = String(localized: "File Names & Clipboard", bundle: .module)

    static let recordingControls = String(localized: "Recording Controls", bundle: .module)
    static let pointer = String(localized: "Pointer & Keystrokes", bundle: .module)
    static let videoQuality = String(localized: "Video Quality", bundle: .module)
    static let replay = String(localized: "Instant Replay", bundle: .module)
    static let afterRecording = String(localized: "When Recording Ends", bundle: .module)

    static let cardLayout = String(localized: "Card Layout", bundle: .module)
    static let closing = String(localized: "Closing & Deleting", bundle: .module)

    static let textCapture = String(localized: "Text Capture", bundle: .module)
    static let textRecognition = String(localized: "Text Recognition", bundle: .module)
    static let translation = String(localized: "Translation Options", bundle: .module)
    static let models = String(localized: "Models & Formulas", bundle: .module)
    static let cloud = String(localized: "Cloud Services", bundle: .module)

    static let measurement = String(localized: "Color & Measurement", bundle: .module)
    static let pins = String(localized: "Pinned Items", bundle: .module)
    static let guides = String(localized: "Guides", bundle: .module)

    static let upload = String(localized: "Upload Settings", bundle: .module)
    static let uploadHistory = String(localized: "Upload History", bundle: .module)

    static let appAccess = String(localized: "App Access", bundle: .module)
    static let videoEditing = String(localized: "Video Editing", bundle: .module)

    static let devices = String(localized: "Capture Devices", bundle: .module)
    static let keyboard = String(localized: "Keyboard & Mouse", bundle: .module)

    // Custom shortcuts and Annotation Editor already have their own searchable rows.
    private static let shortcutGroups = CaptureShortcut.settingsGroups(CaptureShortcut.allCases.filter(\.isAvailable))
        .compactMap { $0.first?.groupTitle }

    static func titles(in pane: SettingsTab, hiding hidden: Set<String>) -> [String] {
        switch pane {
        case .general: return [startup, appearance, files, privacy]
        case .capture: return [selection, captureControls, windows, markup]
        case .screenshots: return [afterCapture, imageOutput, filenames]
        case .recording: return [recordingControls, pointer, videoQuality, replay, afterRecording]
        case .quickAccess: return [cardLayout, closing]
        case .text:
            var names = [textCapture, textRecognition, translation]
            if !hidden.contains(String(localized: "Model packs", bundle: .module)) {
                names.append(models)
            } else if !hidden.contains(String(localized: "Cloud reading", bundle: .module)) {
                names.append(cloud)
            }
            return names
        case .tools: return [measurement, pins, guides]
        case .sharing:
            return hidden.contains(String(localized: "Recent uploads", bundle: .module)) ? [upload] : [upload, uploadHistory]
        case .automation: return [appAccess, videoEditing]
        case .permissions: return [devices, keyboard]
        case .shortcuts: return shortcutGroups
        case .about: return []
        }
    }
}
