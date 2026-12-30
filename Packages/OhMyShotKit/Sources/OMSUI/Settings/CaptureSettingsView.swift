import Foundation
import OMSCore
import SwiftUI

/// Settings › Capture: choosing what to capture, how a window is taken, and the tools Mark Up starts with and keeps.
struct CaptureSettingsView: View {
    @Bindable var settings: SettingsStore
    var permissions: PermissionCenter? = nil
    /// All-In-One's modes and the buttons under its area, each in their own order, for Customize Toolbar…; nil leaves
    /// the row out.
    var allInOneToolbar: (() -> AllInOneToolbarChoices)? = nil
    /// The tool in-place Mark Up starts with, and whether tools stay in hand, in place and in the editor's window.
    @Bindable var toolPreferences: EditorToolPreferences = .shared
    @State private var customizesToolbar = false

    var body: some View {
        SettingsPane {
            SettingsHeading(title: SettingsSections.selection, first: true)
            SettingsRow(String(localized: "On Screen", bundle: .module), help: [
                HelpTopic(String(localized: "Freeze the screen", bundle: .module), Text("Hover states and open menus stay in place until the capture is taken.", bundle: .module)),
                HelpTopic(String(localized: "Show the pointer in screenshots", bundle: .module), Text("The pointer is in the picture where it was when you took it. With the screen frozen, that is where it was when you pressed the shortcut; All-In-One leaves it out then.", bundle: .module)),
                HelpTopic(String(localized: "Hide desktop icons while capturing", bundle: .module), Text("Covers desktop icons with the wallpaper while taking a capture or recording, then shows them again as soon as it finishes.", bundle: .module)),
                HelpTopic(String(localized: "Shift keeps", bundle: .module), Text("Hold Shift while you drag out an area to keep its shape. Press Tab while choosing an area to type its width and height in pixels; a shape you choose there is the one Shift keeps from then on.", bundle: .module)),
                HelpTopic(String(localized: "Snap to windows and panels", bundle: .module), Text("Before you drag out an area, the window, panel, list, or button under the pointer is highlighted, and a click takes it. The scroll wheel goes out to the whole window and into smaller parts. Dragging still chooses any area. Without Accessibility, only whole windows are found.", bundle: .module)),
                HelpTopic(String(localized: "Snap the selection to text", bundle: .module), Text("On a frozen screen, the edges of a selection snap to paragraphs, lists, code, and tables near them, with a little room around. Hold Command while dragging to place the edges freely.", bundle: .module)),
                HelpTopic(String(localized: "All-In-One remembers the last area", bundle: .module), Text("All-In-One opens with the area it last took, framed to adjust or take again. Without it, All-In-One opens with nothing chosen, and L brings back the last area you took since OhMyShot opened.", bundle: .module)),
                HelpTopic(String(localized: "Capture Area remembers Area or Window", bundle: .module), Text("Capture Area opens the way you last left it: dragging out an area, or clicking a window (Space or Window). Without it, Capture Area always opens on an area. Screen takes the whole display at once, so it isn’t remembered; Capture Fullscreen has its own shortcut.", bundle: .module)),
            ]) {
                VStack(alignment: .leading, spacing: 6) {
                    Toggle(isOn: $settings.freezeScreen) {
                        Text("Freeze the screen", bundle: .module)
                    }
                    Toggle(isOn: $settings.screenshotShowsCursor) {
                        Text("Show the pointer in screenshots", bundle: .module)
                    }
                    Toggle(isOn: $settings.hidesDesktopIconsWhileCapturing) {
                        Text("Hide desktop icons while capturing", bundle: .module)
                    }
                }
            }
            SettingsRow(String(localized: "Selecting", bundle: .module)) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Text("Shift keeps", bundle: .module)
                        Picker(selection: $settings.areaShape) {
                            Text("A square", bundle: .module).tag("")
                            ForEach(AspectRatio.presets.dropFirst(), id: \.label) { ratio in
                                Text(ratio.label).tag(ratio.label)
                            }
                        } label: {
                            Text("Shift keeps", bundle: .module)
                        }
                        .labelsHidden()
                        .fixedSize()
                    }
                    AccessibilityToggle(
                        isOn: $settings.snapSelectionToElements, permissions: permissions,
                        title: Text("Snap to windows and panels", bundle: .module),
                        warning: Text("Needs Accessibility to find panels.", bundle: .module)
                    )
                    Toggle(isOn: $settings.snapSelectionToText) {
                        Text("Snap the selection to text", bundle: .module)
                    }
                    .disabled(!settings.freezeScreen)
                    if !settings.freezeScreen {
                        Text("Requires Freeze the screen.", bundle: .module)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.leading, 20)
                    }
                    Toggle(isOn: $settings.showsCodesInSelection) {
                        Text("Find QR codes and barcodes", bundle: .module)
                    }
                }
            }
            SettingsRow(String(localized: "Previous Selection", bundle: .module)) {
                VStack(alignment: .leading, spacing: 6) {
                    Toggle(isOn: $settings.allInOneRemembersArea) {
                        Text("All-In-One remembers the last area", bundle: .module)
                    }
                    Toggle(isOn: $settings.remembersCaptureMethod) {
                        Text("Capture Area remembers Area or Window", bundle: .module)
                    }
                }
            }

            SettingsHeading(title: SettingsSections.captureControls)
            if let allInOneToolbar {
                SettingsRow(String(localized: "All-In-One", bundle: .module), help: [
                    HelpTopic(String(localized: "Go straight to Mark Up", bundle: .module), Text("In All-In-One, a window you click or an area you drag opens in Mark Up right away, as it would with Mark Up chosen, without framing it first. Windows chosen with Shift are marked up together with the one you click. An area All-In-One brings back, with L or because it remembers it, is still framed, and with All-In-One captures a window in one click on, a click still captures the window. Without it, what you choose is framed so you can choose what to do with it.", bundle: .module)),
                    HelpTopic(String(localized: "Customize Toolbar…", bundle: .module), Text("Choose the buttons on All-In-One’s two bars, and their order: the modes at the foot of the screen before an area is chosen, and the buttons under the area. Copy & Close, left out until you choose it, copies the capture and ends there, without a Quick Access card. A button left out keeps its key.", bundle: .module)),
                ]) {
                    VStack(alignment: .leading, spacing: 6) {
                        Toggle(isOn: $settings.allInOneMarksUpChosenArea) {
                            Text("Go straight to Mark Up", bundle: .module)
                        }
                        Button {
                            customizesToolbar = true
                        } label: {
                            Text("Customize Toolbar…", bundle: .module)
                        }
                        .sheet(isPresented: $customizesToolbar) {
                            AllInOneToolbarSheet(settings: settings, choices: allInOneToolbar())
                        }
                    }
                }
            }
            MagnifierSettings(settings: settings)
            SettingsRow(String(localized: "Shortcut Hints", bundle: .module)) {
                Picker(selection: $settings.shortcutHints) {
                    ForEach(ShortcutHints.allCases, id: \.self) { hints in
                        Text(verbatim: hints.title).tag(hints)
                    }
                } label: {
                    Text("Shortcut Hints", bundle: .module)
                }
                .labelsHidden()
                .fixedSize()
            }
            SettingsRow(String(localized: "Self-Timer", bundle: .module)) {
                Picker(selection: $settings.selfTimerDelay) {
                    ForEach(SettingsStore.selfTimerDelays, id: \.self) { seconds in
                        Text("\(seconds) seconds", bundle: .module).tag(seconds)
                    }
                } label: {
                    Text("Self-Timer", bundle: .module)
                }
                .labelsHidden()
                .fixedSize()
            }

            SettingsHeading(title: SettingsSections.windows)

            SettingsRow(String(localized: "Windows", bundle: .module), help: [
                HelpTopic(String(localized: "Windows", bundle: .module), Text("Include window shadow captures the window’s native shadow; Background around windows is added outside the captured window. Screenshot background uses the automatic background from Screenshots, except Rounded corners and shadow is skipped because windows already have native rounded corners and a separately controlled native shadow. Hold Option as you click a window to toggle the chosen background off or on (a saved preset becomes transparent); in All-in-One, Shift adds or removes windows from the selection.", bundle: .module)),
                HelpTopic(String(localized: "All-In-One captures a window in one click", bundle: .module), Text("In All-In-One’s Auto, a click on the highlighted window captures it right away, as Capture would, without framing it first. Windows chosen with Shift are captured together with the one you click. Without it, a click frames the window so you can choose what to do with it.", bundle: .module)),
            ]) {
                VStack(alignment: .leading, spacing: 6) {
                    Toggle(isOn: $settings.windowShadow) {
                        Text("Include window shadow", bundle: .module)
                    }
                    Picker(selection: $settings.windowBackground) {
                        Text("Screenshot background", bundle: .module).tag(WindowBackground.asScreenshots)
                        Text("Transparent background", bundle: .module).tag(WindowBackground.transparent)
                        Text("Desktop wallpaper", bundle: .module).tag(WindowBackground.desktopWallpaper)
                    } label: {
                        Text("Background around windows", bundle: .module)
                    }
                    .labelsHidden()
                    .fixedSize()
                    Toggle(isOn: $settings.allInOneCapturesClickedWindow) {
                        Text("All-In-One captures a window in one click", bundle: .module)
                    }
                }
            }

            SettingsHeading(title: SettingsSections.markup)

            SettingsRow(String(localized: "Mark Up", bundle: .module), help: [
                HelpTopic(String(localized: "Start with", bundle: .module), Text("The tool in hand when Mark Up starts on a chosen area, from Annotate Area or All-In-One. With Select, a drag inside the area moves it and its edges resize it until you pick a tool. Last tool used starts with the tool you last used in Mark Up. The editor’s window always opens with the tool you last used in it.", bundle: .module)),
                HelpTopic(String(localized: "Keep tools in hand", bundle: .module), Text("Arrow, Line, Rectangle, Ellipse, Highlight Box, Text, Spotlight, and Magnifier stay in hand after each mark, as Pen, Highlighter, Counter, and Redact always do, in place and in the editor’s window; a ring around the button shows it, as after a double-click. Press Escape or choose another tool to put one down; click its button to put it down after one more mark. The click that finishes a text starts no other; the next click does. When this is off, they are put down after one mark unless you double-click them.", bundle: .module)),
                HelpTopic(String(localized: "Close after Copy or Save", bundle: .module), Text("Close the editor after Copy, Save, or Save As… succeeds. The window stays open if you cancel, the action fails, or you make more edits. Copy Without Closing and Save a Copy as Project… always leave it open.", bundle: .module)),
                HelpTopic(String(localized: "Copy and Save replace the saved copy", bundle: .module), Text("In the screenshot editor, the Copy shortcut and Save both save your edits and copy the picture. They update the last copy in the current export folder only if it is unchanged and in the same format. Otherwise they save a new copy. Return, Copy & Close, Copy Without Closing and Save As keep their usual behavior.", bundle: .module)),
            ]) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Text("Start with", bundle: .module)
                        Picker(selection: $toolPreferences.inPlaceOpeningTool) {
                            Text(verbatim: EditorShortcut.select.title).tag(EditorToolPreferences.OpeningTool.default)
                            Text("Last tool used", bundle: .module).tag(EditorToolPreferences.OpeningTool.lastUsed)
                            ForEach(EditorToolPreferences.OpeningTool.toolGroups.dropFirst(), id: \.self) { group in
                                Divider()
                                ForEach(group, id: \.self) { tool in
                                    Text(verbatim: tool.title).tag(EditorToolPreferences.OpeningTool.tool(tool))
                                }
                            }
                        } label: {
                            Text("Start with", bundle: .module)
                        }
                        .labelsHidden()
                        .fixedSize()
                    }
                    Toggle(isOn: $toolPreferences.keepsToolsInHand) {
                        Text("Keep tools in hand", bundle: .module)
                    }
                    Toggle(isOn: $toolPreferences.closesAfterCopyOrSave) {
                        Text("Close after Copy or Save", bundle: .module)
                    }
                    Toggle(isOn: $toolPreferences.replacesSavedCopy) {
                        Text("Copy and Save replace the saved copy", bundle: .module)
                    }
                }
            }
        }
    }
}

/// The selection lens, its appearance and the optional full-display guides share the same size preference.
private struct MagnifierSettings: View {
    @Bindable var settings: SettingsStore

    /// A pop-up menu with its name before it.
    private func choice<Value: Hashable>(
        _ name: Text, _ selection: Binding<Value>, _ values: [Value], _ title: KeyPath<Value, String>
    ) -> some View {
        Picker(selection: selection) {
            ForEach(values, id: \.self) { Text(verbatim: $0[keyPath: title]).tag($0) }
        } label: {
            name
        }
        .fixedSize()
    }

    /// The same on a line of a grid, so that menus one under another line up.
    private func choiceRow<Value: Hashable>(
        _ name: Text, _ selection: Binding<Value>, _ values: [Value], _ title: KeyPath<Value, String>
    ) -> some View {
        GridRow {
            name
            choice(name, selection, values, title).labelsHidden()
        }
    }

    var body: some View {
        SettingsRow(String(localized: "Magnifier", bundle: .module), help: [
            HelpTopic(String(localized: "Magnifier", bundle: .module), Text("What the screenshot and Annotate Area overlays show at the pointer before you choose an area. Round and Square enlarge the pixels around it, to place an edge on the exact pixel. Actual Size shows them at their own size in a clear circle centered on the pointer, which goes when you start dragging; the crosshair stays. Off shows the crosshair alone.", bundle: .module)),
            HelpTopic(String(localized: "Shortcut Hints", bundle: .module), Text("A small panel in a corner of the screen lists the keys that work at that moment, each with a few words: while you choose an area or a window, pick a color, measure, or adjust the area you chose. It steps out of the pointer’s way and is never in a capture. Always shows it as soon as the overlay opens. When ? Is Pressed shows it once you press ?, and ? again shows the keys in full sentences. With Off, ? shows the full sentences alone.", bundle: .module)),
        ]) {
            HStack(spacing: 6) {
                Picker(selection: $settings.captureLoupeStyle) {
                    ForEach(CaptureLoupeStyle.allCases, id: \.self) { style in
                        Text(verbatim: style.title).tag(style)
                    }
                } label: {
                    Text("Magnifier", bundle: .module)
                }
                .labelsHidden()
                .fixedSize()
                if settings.captureLoupeStyle.hasSize {
                    Picker(selection: $settings.captureLoupeSize) {
                        ForEach(CaptureLoupeSize.allCases, id: \.self) { size in
                            Text(verbatim: size.title).tag(size)
                        }
                    } label: {
                        Text("Size", bundle: .module)
                    }
                    .labelsHidden()
                    .fixedSize()
                }
            }
        }
        SettingsRow(String(localized: "Magnifier Style", bundle: .module)) {
            VStack(alignment: .leading, spacing: 6) {
                Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
                    choiceRow(Text("Position", bundle: .module), $settings.captureLoupeLook.position, CaptureLoupeLook.Position.allCases, \.title)
                    choiceRow(Text("Zoom", bundle: .module), $settings.captureLoupeLook.zoom, CaptureLoupeLook.Zoom.allCases, \.title)
                    // The Magnifier row has it where the magnifier there has a size.
                    if !settings.captureLoupeStyle.hasSize {
                        choiceRow(Text("Size", bundle: .module), $settings.captureLoupeSize, CaptureLoupeSize.allCases, \.title)
                    }
                    choiceRow(Text("Border", bundle: .module), $settings.captureLoupeLook.border, CaptureLoupeLook.Border.allCases, \.title)
                }
                Toggle(isOn: $settings.captureLoupeLook.showsLines) {
                    Text("Cross or grid", bundle: .module)
                }
                Toggle(isOn: $settings.captureLoupeLook.showsReading) {
                    Text("Position and color", bundle: .module)
                }
            }
        }
        SettingsRow(String(localized: "Guide Lines", bundle: .module)) {
            VStack(alignment: .leading, spacing: 6) {
                Picker(selection: $settings.captureGuideLines) {
                    ForEach(CaptureGuideLines.allCases, id: \.self) { lines in
                        Text(verbatim: lines.title).tag(lines)
                    }
                } label: {
                    Text("Guide Lines", bundle: .module)
                }
                .labelsHidden()
                .fixedSize()
                if settings.captureGuideLines == .whileCommandHeld {
                    choice(Text("Magnifier with ⌘", bundle: .module), $settings.captureLoupeLook.withCommand, CaptureLoupeStyle.allCases, \.title)
                }
            }
        }
    }
}
