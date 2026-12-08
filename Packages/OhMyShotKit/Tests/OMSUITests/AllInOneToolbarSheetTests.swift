import OMSCore
import Testing
@testable import OMSUI

/// Customize Toolbar…'s one layout for All-In-One's two bars: each bar's part goes back to its own layout, the names the
/// bars share kept apart, and an order that is a bar's own kept as none.
@MainActor
struct AllInOneToolbarSheetTests {
    private let modes = ["markUp", "text", "record", "measure"]
    private let actions = ["capture", "copy", "markUp", "record"]

    @Test func eachBarsPartGoesBackToItsOwnLayout() {
        let modesLayout = ItemLayout(order: ["measure", "markUp", "text", "record"], hidden: ["text"])
        let actionsLayout = ItemLayout(order: ["record", "capture", "copy", "markUp"], hidden: ["markUp"], shown: ["copyAndClose"])
        let joined = AllInOneToolbarSheet.joined(modes: modesLayout, actions: actionsLayout)
        #expect(AllInOneToolbarSheet.modes(of: joined, ownOrder: modes) == modesLayout)
        #expect(AllInOneToolbarSheet.actions(of: joined, ownOrder: actions) == actionsLayout)
        #expect(!joined.isDefault)
    }

    /// The sheet keeps one order for all its lists; a bar left in its own order keeps none.
    @Test func aBarInItsOwnOrderKeepsNone() {
        let markedModes = AllInOneToolbarSheet.joined(modes: ItemLayout(order: modes), actions: ItemLayout()).order
        let ownOrder = markedModes + actions
        var joined = ItemLayout()
        joined.reorder(markedModes + ["copy", "capture", "markUp", "record"], defaultOrder: ownOrder)
        #expect(AllInOneToolbarSheet.modes(of: joined, ownOrder: modes).isDefault)
        #expect(AllInOneToolbarSheet.actions(of: joined, ownOrder: actions) == ItemLayout(order: ["copy", "capture", "markUp", "record"]))
        joined.reorder([markedModes[2], markedModes[0], markedModes[1], markedModes[3]] + actions, defaultOrder: ownOrder)
        #expect(AllInOneToolbarSheet.modes(of: joined, ownOrder: modes) == ItemLayout(order: ["record", "markUp", "text", "measure"]))
        #expect(AllInOneToolbarSheet.actions(of: joined, ownOrder: actions).isDefault)
    }

    /// Leaving out a mode leaves out only the mode, though a button under the area has its name.
    @Test func aModeLeftOutIsNotTheButtonOfTheSameName() {
        let markedMarkUp = AllInOneToolbarSheet.joined(modes: ItemLayout(order: ["markUp"]), actions: ItemLayout()).order[0]
        var joined = ItemLayout()
        joined.set(markedMarkUp, shown: false)
        #expect(AllInOneToolbarSheet.modes(of: joined, ownOrder: modes) == ItemLayout(hidden: ["markUp"]))
        #expect(AllInOneToolbarSheet.actions(of: joined, ownOrder: actions).isDefault)
    }

    @Test func restoringDefaultsPutsBothBarsBack() {
        #expect(AllInOneToolbarSheet.joined(modes: ItemLayout(), actions: ItemLayout()).isDefault)
        #expect(AllInOneToolbarSheet.modes(of: ItemLayout(), ownOrder: modes).isDefault)
        #expect(AllInOneToolbarSheet.actions(of: ItemLayout(), ownOrder: actions).isDefault)
    }
}
