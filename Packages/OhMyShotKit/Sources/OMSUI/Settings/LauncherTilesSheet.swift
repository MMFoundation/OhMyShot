import AppKit
import OMSCore
import SwiftUI

/// Settings › General › Menu bar › Customize…: lets users choose which items and sections appear in the menu bar
/// and drag them into their preferred order. Every change is persisted immediately; Done closes.
struct LauncherTilesSheet: View {
    private enum Mode: Hashable {
        case items
        case sections
    }

    @Bindable var settings: SettingsStore
    let choices: LauncherTileChoices
    @Environment(\.dismiss) private var dismiss
    @State private var mode: Mode = .items
    @State private var arrangedSections: [MenuBarSection]
    @State private var arrangedItems: [MenuBarSection: [LayoutChoice]]

    init(settings: SettingsStore, choices: LauncherTileChoices) {
        self.settings = settings
        self.choices = choices
        _arrangedSections = State(initialValue: settings.menuBarSections.arranged(
            MenuBarSection.allCases, includingHidden: true, id: \.rawValue
        ))
        var map: [MenuBarSection: [LayoutChoice]] = [:]
        for section in MenuBarSection.allCases {
            map[section] = settings.launcherTiles.arranged(
                choices.items(for: section), includingHidden: true, id: \.id, hiddenByDefault: \.hiddenByDefault
            )
        }
        _arrangedItems = State(initialValue: map)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Customize Menu Bar", bundle: .module)
                    .font(.headline)
                Spacer()
                Picker(selection: $mode) {
                    Text("Items", bundle: .module).tag(Mode.items)
                    Text("Categories", bundle: .module).tag(Mode.sections)
                } label: {
                    Text("Customize", bundle: .module)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
            }
            Text(
                mode == .items
                    ? String(localized: "Choose which commands and tools appear in the menu bar, and drag them into the order you want. Hidden commands keep their shortcuts.", bundle: .module)
                    : String(localized: "Choose which categories appear in the menu bar, and drag them into the order you want. Quit and Settings stay available.", bundle: .module)
            )
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

            if mode == .items {
                itemsList
            } else {
                sectionsList
            }

            HStack {
                Button {
                    settings.launcherTiles = ItemLayout()
                    settings.menuBarSections = ItemLayout()
                    arrangedSections = MenuBarSection.allCases
                    for section in MenuBarSection.allCases {
                        arrangedItems[section] = choices.items(for: section)
                    }
                } label: {
                    Text("Restore Defaults", bundle: .module)
                }
                .disabled(settings.launcherTiles.isDefault && settings.menuBarSections.isDefault)
                Spacer()
                Button {
                    dismiss()
                } label: {
                    Text("Done", bundle: .module)
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 430)
    }

    private var itemsList: some View {
        List {
            ForEach(arrangedSections) { section in
                let items = arrangedItems[section] ?? []
                if !items.isEmpty {
                    Section {
                        ForEach(items) { item in
                            LayoutChoiceRow(item: item, layout: $settings.launcherTiles) {
                                moveItem(item, by: $0, in: section)
                            }
                        }
                        .onMove { from, to in
                            arrangedItems[section]?.move(fromOffsets: from, toOffset: to)
                            saveItemOrder()
                        }
                    } header: {
                        HStack {
                            Text(verbatim: section.displayTitle)
                            if !settings.menuBarSections.shows(section.rawValue) {
                                Text("Hidden", bundle: .module)
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.bordered(alternatesRowBackgrounds: false))
        .frame(height: 440)
    }

    private var sectionsList: some View {
        List {
            ForEach(arrangedSections) { section in
                LayoutChoiceRow(
                    item: LayoutChoice(id: section.rawValue, title: section.displayTitle, systemImage: section.symbolName),
                    layout: $settings.menuBarSections
                ) { moveSection(section, by: $0) }
            }
            .onMove { from, to in
                arrangedSections.move(fromOffsets: from, toOffset: to)
                saveSectionOrder()
            }
        }
        .listStyle(.bordered(alternatesRowBackgrounds: false))
        .frame(height: 440)
    }

    private func moveItem(_ item: LayoutChoice, by step: Int, in section: MenuBarSection) {
        guard var list = arrangedItems[section],
              let index = list.firstIndex(of: item),
              list.indices.contains(index + step) else { return }
        list.swapAt(index, index + step)
        arrangedItems[section] = list
        saveItemOrder()
    }

    private func moveSection(_ section: MenuBarSection, by step: Int) {
        guard let index = arrangedSections.firstIndex(of: section),
              arrangedSections.indices.contains(index + step) else { return }
        arrangedSections.swapAt(index, index + step)
        saveSectionOrder()
    }

    private func saveItemOrder() {
        let current = MenuBarSection.allCases.flatMap { (arrangedItems[$0] ?? []).map(\.id) }
        let defaults = MenuBarSection.allCases.flatMap { choices.items(for: $0).map(\.id) }
        settings.launcherTiles.reorder(current, defaultOrder: defaults)
    }

    private func saveSectionOrder() {
        settings.menuBarSections.reorder(arrangedSections.map(\.rawValue), defaultOrder: MenuBarSection.allCases.map(\.rawValue))
    }
}

private extension MenuBarSection {
    var displayTitle: String {
        switch self {
        case .capture: String(localized: "Capture", bundle: .module)
        case .tools: String(localized: "Tools", bundle: .module)
        case .more: String(localized: "More", bundle: .module)
        case .imagesAndPins: String(localized: "Images & Pins", bundle: .module)
        case .app: String(localized: "App & Help", bundle: .module)
        }
    }

    var symbolName: String {
        switch self {
        case .capture: "camera.viewfinder"
        case .tools: "wrench.and.screwdriver"
        case .more: "ellipsis.circle"
        case .imagesAndPins: "photo.on.rectangle"
        case .app: "app.badge"
        }
    }
}

#if DEBUG
enum LauncherPreviewWindow {
    static func make<Content: View>(_ host: NSHostingController<Content>, dark: Bool) -> NSWindow {
        host.sizingOptions = [.preferredContentSize]
        let window = NSWindow(contentViewController: host)
        window.styleMask = [.borderless]
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        window.center()
        window.orderFront(nil)
        return window
    }
}

/// Customize Menu Bar… in a window behind the wallpaper, for scripted pictures of it.
public enum LauncherTilesSheetDebug {
    private static var window: NSWindow?

    public static func render(settings: SettingsStore, choices: LauncherTileChoices, dark: Bool) -> NSWindow {
        window?.close()
        let host = NSHostingController(rootView: LauncherTilesSheet(settings: settings, choices: choices)
            .background(Color(nsColor: .windowBackgroundColor)))
        let window = LauncherPreviewWindow.make(host, dark: dark)
        self.window = window
        return window
    }

    public static func close(_ expected: NSWindow? = nil) {
        guard let current = window, expected == nil || current === expected else { return }
        window = nil
        current.close()
    }
}
#endif
