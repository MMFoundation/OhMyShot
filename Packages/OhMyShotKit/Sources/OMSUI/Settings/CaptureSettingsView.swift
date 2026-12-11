import Foundation
import OMSCore
import SwiftUI

/// Settings › Capture: choosing what to capture, and how a window is taken.
struct CaptureSettingsView: View {
    @Bindable var settings: SettingsStore
    /// All-In-One's modes and the buttons under its area, each in their own order, for Customize Toolbar…; nil leaves
    /// the row out.
    var allInOneToolbar: (() -> AllInOneToolbarChoices)? = nil
    @State private var customizesToolbar = false

    var body: some View {
        SettingsPane {
            SettingsRow(String(localized: "Selecting", bundle: .module), help: [
                HelpTopic(String(localized: "Freeze the screen", bundle: .module), Text("Hover states and open menus stay in place until the capture is taken.", bundle: .module)),
                HelpTopic(String(localized: "Show the pointer in screenshots", bundle: .module), Text("The pointer is in the picture where it was when you took it. With the screen frozen, that is where it was when you pressed the shortcut; All-In-One leaves it out then.", bundle: .module)),
                HelpTopic(String(localized: "Shift keeps", bundle: .module), Text("Hold Shift while you drag out an area to keep its shape. Press Tab while choosing an area to type its width and height in pixels; a shape you choose there is the one Shift keeps from then on.", bundle: .module)),
                HelpTopic(String(localized: "Snap the selection to text", bundle: .module), Text("On a frozen screen, the edges of a selection snap to paragraphs, lists, code, and tables near them, with a little room around. Hold Command while dragging to place the edges freely.", bundle: .module)),
                HelpTopic(String(localized: "All-In-One remembers the last area", bundle: .module), Text("All-In-One opens with the area it last took, framed to adjust or take again. Without it, All-In-One opens with nothing chosen, and L brings back the last area you took since OhMyShot opened.", bundle: .module)),
                HelpTopic(String(localized: "Capture Area remembers Area or Window", bundle: .module), Text("Capture Area opens the way you last left it: dragging out an area, or clicking a window (Space or Window). Without it, Capture Area always opens on an area. Screen takes the whole display at once, so it isn’t remembered; Capture Fullscreen has its own shortcut.", bundle: .module)),
                HelpTopic(String(localized: "Hide desktop icons while capturing", bundle: .module), Text("Covers desktop icons with the wallpaper while taking a capture or recording, then shows them again as soon as it finishes.", bundle: .module)),
                HelpTopic(String(localized: "Magnifier", bundle: .module), Text("What the screenshot and Annotate Area overlays show at the pointer before you choose an area. Magnified enlarges the pixels around it, to place an edge on the exact pixel. Actual Size shows them at their own size in a clear circle centered on the pointer, which goes when you start dragging; the crosshair stays.", bundle: .module)),
            ]) {
                VStack(alignment: .leading, spacing: 6) {
                    Toggle(isOn: $settings.freezeScreen) {
                        Text("Freeze the screen", bundle: .module)
                    }
                    Toggle(isOn: $settings.screenshotShowsCursor) {
                        Text("Show the pointer in screenshots", bundle: .module)
                    }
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
                    Toggle(isOn: $settings.allInOneRemembersArea) {
                        Text("All-In-One remembers the last area", bundle: .module)
                    }
                    Toggle(isOn: $settings.remembersCaptureMethod) {
                        Text("Capture Area remembers Area or Window", bundle: .module)
                    }
                    Toggle(isOn: $settings.hidesDesktopIconsWhileCapturing) {
                        Text("Hide desktop icons while capturing", bundle: .module)
                    }
                }
            }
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
            SettingsRow(String(localized: "Magnifier", bundle: .module)) {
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
                    if settings.captureLoupeStyle == .actualSize {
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

            SettingsDivider()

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
        }
    }
}
