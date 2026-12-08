import AppKit
import OMSCore
import SwiftUI

/// Settings › General › Menu bar › Customize Tiles…: which tiles the menu bar launcher shows, in two lists as it groups
/// them, each tile with a checkbox, dragged into the order wanted. Every change is kept at once; Done only closes.
struct LauncherTilesSheet: View {
    @Bindable var settings: SettingsStore
    let choices: LauncherTileChoices

    var body: some View {
        CustomizeLayoutSheet(
            title: Text("Menu Bar Tiles", bundle: .module),
            message: Text("Choose the tiles the menu bar shows, and drag them into the order you want. A command left out keeps its shortcut.", bundle: .module),
            lists: [
                .init(header: Text("Capture", bundle: .module), items: choices.capture),
                .init(header: Text("Tools", bundle: .module), items: choices.tools),
            ],
            layout: $settings.launcherTiles
        )
    }
}

#if DEBUG
/// Customize Tiles… in a window behind the wallpaper, for scripted pictures of it.
public enum LauncherTilesSheetDebug {
    private static var window: NSWindow?

    public static func render(settings: SettingsStore, choices: LauncherTileChoices, dark: Bool) -> NSWindow {
        window?.close()
        let host = NSHostingController(rootView: LauncherTilesSheet(settings: settings, choices: choices)
            .background(Color(nsColor: .windowBackgroundColor)))
        host.sizingOptions = [.preferredContentSize]
        let window = NSWindow(contentViewController: host)
        window.styleMask = [.borderless]
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        window.center()
        window.orderFront(nil)
        self.window = window
        return window
    }

    public static func close() {
        window?.close()
        window = nil
    }
}
#endif
