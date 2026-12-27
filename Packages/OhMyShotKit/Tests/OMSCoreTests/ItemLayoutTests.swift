import Foundation
import Testing
@testable import OMSCore

/// Which items a Customize sheet in Settings shows, and in what order: the order chosen, items added since in their own
/// places, those left out, and one hidden until it is chosen.
struct ItemLayoutTests {
    private struct Item: Equatable {
        let name: String
        var hiddenByDefault = false
    }

    private let items = ["a", "b", "c", "d"]

    private func names(_ layout: ItemLayout, _ items: [String], includingHidden: Bool = false) -> [String] {
        layout.arranged(items, includingHidden: includingHidden) { $0 }
    }

    @Test func leftAsItIsEveryItemShowsInItsOwnOrderButOneHiddenUntilChosen() {
        let layout = ItemLayout()
        #expect(layout.isDefault)
        #expect(names(layout, items) == items)
        let withHidden = [Item(name: "a"), Item(name: "new", hiddenByDefault: true), Item(name: "b")]
        #expect(layout.arranged(withHidden, id: \.name, hiddenByDefault: \.hiddenByDefault).map(\.name) == ["a", "b"])
        #expect(layout.arranged(withHidden, includingHidden: true, id: \.name, hiddenByDefault: \.hiddenByDefault).map(\.name) == ["a", "new", "b"])
    }

    @Test func theOrderChosenArrangesTheItems() {
        let layout = ItemLayout(order: ["d", "b", "a", "c"])
        #expect(!layout.isDefault)
        #expect(names(layout, items) == ["d", "b", "a", "c"])
    }

    /// An item the order doesn't name, such as one added since it was chosen, comes after those it names, those not named
    /// in their own order.
    @Test func anItemTheOrderDoesNotNameKeepsItsOwnPlaceAfterThem() {
        #expect(names(ItemLayout(order: ["c", "a", "b"]), ["a", "b", "x", "c"]) == ["c", "a", "b", "x"])
        #expect(names(ItemLayout(order: ["b", "c", "a"]), ["a", "x", "b", "c"]) == ["b", "c", "a", "x"])
        #expect(names(ItemLayout(order: ["b", "a"]), ["x", "a", "b"]) == ["b", "a", "x"])
        #expect(names(ItemLayout(order: ["b"]), ["a", "y", "b", "x"]) == ["b", "a", "y", "x"])
        #expect(names(ItemLayout(order: ["c", "a", "b"], hidden: ["b"]), ["a", "b", "x", "c"]) == ["c", "a", "x"])
        #expect(names(ItemLayout(order: ["d", "a"]), items) == ["d", "a", "b", "c"])
    }

    /// A name no item has any longer (an item gone, or renamed), and a name listed twice, change nothing else; a renamed
    /// item is one the order doesn't name, in its own place.
    @Test func namesNoItemHasArePassedOver() {
        let odd = ItemLayout(order: ["gone", "c", "c", "a", "b", "d"], hidden: ["also gone"], shown: ["gone too"])
        #expect(names(odd, items) == names(ItemLayout(order: ["c", "a", "b", "d"]), items))
        #expect(names(odd, items) == ["c", "a", "b", "d"])
        let renamed = ItemLayout(order: ["d", "c", "b", "old a"], hidden: ["old a"])
        #expect(names(renamed, ["new a", "b", "c", "d"]) == ["d", "c", "b", "new a"])
        #expect(names(ItemLayout(order: ["gone"], hidden: ["gone"]), items) == items)
        #expect(names(ItemLayout(order: ["gone", "c", "c", "a"]), items) == ["c", "a", "b", "d"])
    }

    @Test func anItemLeftOutIsDroppedUnlessAskedFor() {
        let layout = ItemLayout(order: ["d", "a", "b", "c"], hidden: ["b"])
        #expect(names(layout, items) == ["d", "a", "c"])
        #expect(names(layout, items, includingHidden: true) == ["d", "a", "b", "c"])
        let partial = ItemLayout(order: ["d"], hidden: ["b"])
        #expect(!partial.isDefault)
        #expect(names(partial, items) == ["d", "a", "c"])
        #expect(names(partial, items, includingHidden: true) == ["d", "a", "b", "c"])
    }

    /// Only what differs from how an item shows by default is kept, so showing again what was left out, or leaving out
    /// again what is hidden until chosen, leaves the layout as it was.
    @Test func showingAndLeavingOutKeepOnlyWhatDiffersFromTheDefault() {
        var layout = ItemLayout()
        layout.set("b", shown: false)
        #expect(layout == ItemLayout(hidden: ["b"]))
        #expect(!layout.shows("b"))
        layout.set("b", shown: true)
        #expect(layout.isDefault && layout.shows("b"))
        #expect(!layout.shows("new", hiddenByDefault: true))
        layout.set("new", shown: true, hiddenByDefault: true)
        #expect(layout == ItemLayout(shown: ["new"]))
        #expect(layout.shows("new", hiddenByDefault: true))
        layout.set("new", shown: false, hiddenByDefault: true)
        #expect(layout.isDefault)
    }

    /// The order is kept only while it is not the items' own.
    @Test func anOrderLikeTheItemsOwnIsNotKept() {
        var layout = ItemLayout(hidden: ["c"])
        layout.reorder(["b", "a", "c", "d"], defaultOrder: items)
        #expect(layout.order == ["b", "a", "c", "d"])
        layout.reorder(items, defaultOrder: items)
        #expect(layout.order.isEmpty)
        #expect(layout == ItemLayout(hidden: ["c"]))
    }

    @Test func restoringDefaultsPutsEveryItemBack() {
        let chosen = ItemLayout(order: ["d", "c", "b", "a"], hidden: ["a"], shown: ["new"])
        let items = [Item(name: "a"), Item(name: "b"), Item(name: "new", hiddenByDefault: true)]
        #expect(chosen.arranged(items, id: \.name, hiddenByDefault: \.hiddenByDefault).map(\.name) == ["b", "new"])
        let restored = ItemLayout()
        #expect(restored.isDefault)
        #expect(restored.arranged(items, id: \.name, hiddenByDefault: \.hiddenByDefault).map(\.name) == ["a", "b"])
    }

    /// Settings › Capture › All-In-One › Customize Toolbar…: kept in three lists of names, read back as it was set, and
    /// put back by Reset.
    @MainActor
    @Test func settingsKeepTheAllInOneToolbarAndResetPutsItBack() throws {
        let (defaults, suite) = try makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        #expect(settings.allInOneToolbar.isDefault)
        let chosen = ItemLayout(order: ["record", "capture", "copy"], hidden: ["pin", "save"], shown: ["copyAndClose"])
        settings.allInOneToolbar = chosen
        #expect(defaults.stringArray(forKey: "allInOneToolbarOrder") == ["record", "capture", "copy"])
        #expect(defaults.stringArray(forKey: "allInOneToolbarHidden") == ["pin", "save"])
        #expect(defaults.stringArray(forKey: "allInOneToolbarShown") == ["copyAndClose"])
        #expect(SettingsStore(defaults: defaults).allInOneToolbar == chosen)
        // The launcher's layout is apart from it.
        #expect(SettingsStore(defaults: defaults).launcherTiles.isDefault)
        settings.resetToDefaults()
        #expect(settings.allInOneToolbar.isDefault)
        #expect(SettingsStore(defaults: defaults).allInOneToolbar.isDefault)
    }

    /// Customize Toolbar…'s modes, before an area is chosen: kept in two lists of names of their own, apart from the
    /// buttons under the area, read back as they were set, and put back by Reset.
    @MainActor
    @Test func settingsKeepTheAllInOneModesAndResetPutsThemBack() throws {
        let (defaults, suite) = try makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        #expect(settings.allInOneModes.isDefault)
        let chosen = ItemLayout(order: ["measure", "markUp"], hidden: ["text", "record"])
        settings.allInOneModes = chosen
        #expect(defaults.stringArray(forKey: "allInOneModesOrder") == ["measure", "markUp"])
        #expect(defaults.stringArray(forKey: "allInOneModesHidden") == ["record", "text"])
        #expect(SettingsStore(defaults: defaults).allInOneModes == chosen)
        #expect(SettingsStore(defaults: defaults).allInOneToolbar.isDefault)
        settings.resetToDefaults()
        #expect(settings.allInOneModes.isDefault)
        #expect(SettingsStore(defaults: defaults).allInOneModes.isDefault)
    }
}
