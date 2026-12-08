import OMSCore
import SwiftUI

/// All-In-One's two bars as Customize Toolbar… lists them, each in its own order: the modes the bar at the foot of the
/// screen shows before an area is chosen, after Auto, Area, Window, and Screen, which always show and aren't listed; and
/// the buttons of the bar under the area.
public struct AllInOneToolbarChoices: Sendable {
    public let modes: [LayoutChoice]
    public let actions: [LayoutChoice]

    public init(modes: [LayoutChoice], actions: [LayoutChoice]) {
        self.modes = modes
        self.actions = actions
    }
}

/// Settings › Capture › All-In-One › Customize Toolbar…: which buttons All-In-One's two bars show, each with a checkbox,
/// dragged into the order wanted: the modes before an area is chosen, and the buttons under the area, Copy & Close left
/// out until it is checked. Each bar keeps its own layout in Settings; the sheet arranges them as one, in a list apart
/// for each. Every change is kept at once; Done only closes.
struct AllInOneToolbarSheet: View {
    @Bindable var settings: SettingsStore
    let choices: AllInOneToolbarChoices

    var body: some View {
        CustomizeLayoutSheet(
            title: Text("All-In-One Toolbar", bundle: .module),
            message: Text("Choose the buttons each All-In-One bar shows, and drag them into the order you want. Auto, Area, Window, and Screen always show before an area is chosen. A button left out keeps its key. Copy shows only while screenshots aren’t copied after capture, and Upload once a destination is set up.", bundle: .module),
            lists: [
                .init(header: Text("Before an area is chosen", bundle: .module), items: choices.modes.map(Self.marked)),
                .init(header: Text("Under the area", bundle: .module), items: choices.actions),
            ],
            layout: Binding(
                get: { Self.joined(modes: settings.allInOneModes, actions: settings.allInOneToolbar) },
                set: { joined in
                    settings.allInOneModes = Self.modes(of: joined, ownOrder: choices.modes.map(\.id))
                    settings.allInOneToolbar = Self.actions(of: joined, ownOrder: choices.actions.map(\.id))
                }
            )
        )
    }

    /// The mark a mode's name has in the sheet's one layout, as some modes have a button's name (Mark Up, Record).
    private static let modeMark = "mode:"

    private static func marked(_ mode: LayoutChoice) -> LayoutChoice {
        LayoutChoice(id: modeMark + mode.id, title: mode.title, systemImage: mode.systemImage, hiddenByDefault: mode.hiddenByDefault)
    }

    /// Both bars' layouts as the sheet's one, the modes' names marked.
    static func joined(modes: ItemLayout, actions: ItemLayout) -> ItemLayout {
        ItemLayout(
            order: modes.order.map { modeMark + $0 } + actions.order,
            hidden: Set(modes.hidden.map { modeMark + $0 }).union(actions.hidden),
            shown: Set(modes.shown.map { modeMark + $0 }).union(actions.shown)
        )
    }

    /// The modes' part of the sheet's one layout, unmarked; its order none while it is their own, `ownOrder`.
    static func modes(of joined: ItemLayout, ownOrder: [String]) -> ItemLayout {
        part(of: joined, ownOrder: ownOrder) { $0.hasPrefix(modeMark) ? String($0.dropFirst(modeMark.count)) : nil }
    }

    /// The part of the sheet's one layout for the buttons under the area; its order none while it is their own,
    /// `ownOrder`.
    static func actions(of joined: ItemLayout, ownOrder: [String]) -> ItemLayout {
        part(of: joined, ownOrder: ownOrder) { $0.hasPrefix(modeMark) ? nil : $0 }
    }

    private static func part(of joined: ItemLayout, ownOrder: [String], name: (String) -> String?) -> ItemLayout {
        var part = ItemLayout(hidden: Set(joined.hidden.compactMap(name)), shown: Set(joined.shown.compactMap(name)))
        part.reorder(joined.order.compactMap(name), defaultOrder: ownOrder)
        return part
    }
}
