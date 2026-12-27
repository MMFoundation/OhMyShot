/// How the menu bar icon opens on a left click: the four-column card launcher, a compact single-column list popover,
/// or a native macOS pull-down menu.
public enum MenuBarStyle: String, CaseIterable, Identifiable, Codable, Sendable {
    case cards
    case compactList
    case nativeMenu

    public var id: String { rawValue }
}

/// The categories shown in the menu bar launcher and menu, each independently toggleable and reorderable.
public enum MenuBarSection: String, CaseIterable, Identifiable, Codable, Sendable {
    case capture
    case tools
    case more
    case imagesAndPins
    case app

    public var id: String { rawValue }
}
