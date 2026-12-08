import Foundation

/// Which of a set of items show, and in what order, as a Customize sheet in Settings chooses them: the menu bar
/// launcher's tiles (Settings › General › Menu bar › Customize Tiles…) and the toolbar under All-In-One's area
/// (Settings › Capture › All-In-One › Customize Toolbar…). Items go by a name that stays the same from version to
/// version. Left as it is, every item shows in its own order, but one hidden until it is chosen.
public struct ItemLayout: Equatable, Sendable {
    /// The items in the order chosen. One not listed, such as an item added since, keeps its own place after them. A name
    /// no item has any longer is passed over.
    public var order: [String]
    /// The items left out. What they do keeps its keys and shortcuts.
    public var hidden: Set<String>
    /// The items hidden until chosen that were chosen.
    public var shown: Set<String>

    public init(order: [String] = [], hidden: Set<String> = [], shown: Set<String> = []) {
        self.order = order
        self.hidden = hidden
        self.shown = shown
    }

    /// Whether nothing was chosen: every item shows as it does by default, in its own order.
    public var isDefault: Bool { order.isEmpty && hidden.isEmpty && shown.isEmpty }

    /// Whether the item named `name` shows: unless it was left out, or, `hiddenByDefault`, once it was chosen.
    public func shows(_ name: String, hiddenByDefault: Bool = false) -> Bool {
        hiddenByDefault ? shown.contains(name) : !hidden.contains(name)
    }

    /// Shows the item named `name` or leaves it out, keeping only what differs from how it shows by default.
    public mutating func set(_ name: String, shown isShown: Bool, hiddenByDefault: Bool = false) {
        hidden.remove(name)
        shown.remove(name)
        if isShown, hiddenByDefault { shown.insert(name) }
        if !isShown, !hiddenByDefault { hidden.insert(name) }
    }

    /// Keeps `names` as the order chosen, or none while it is the items' own, `defaultOrder`.
    public mutating func reorder(_ names: [String], defaultOrder: [String]) {
        order = names == defaultOrder ? [] : names
    }

    /// `items`, given in their own order, in the order chosen, those left out dropped unless `includingHidden`.
    public func arranged<Item>(
        _ items: [Item], includingHidden: Bool = false, id: (Item) -> String, hiddenByDefault: (Item) -> Bool = { _ in false }
    ) -> [Item] {
        var rank: [String: Int] = [:]
        for (index, name) in order.enumerated() where rank[name] == nil { rank[name] = index }
        return items.enumerated()
            .filter { includingHidden || shows(id($0.element), hiddenByDefault: hiddenByDefault($0.element)) }
            .sorted { (rank[id($0.element)] ?? Int.max, $0.offset) < (rank[id($1.element)] ?? Int.max, $1.offset) }
            .map(\.element)
    }
}

/// Which tiles the menu bar launcher shows, and in what order (Settings › General › Menu bar › Customize Tiles…): its
/// tiles go by their shortcut's name, and none is hidden until chosen.
public typealias LauncherTileLayout = ItemLayout
