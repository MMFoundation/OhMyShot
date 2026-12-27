import AppKit
import OMSCore
import OMSDesign
import Testing
@testable import OMSCapture

/// The toolbar under All-In-One's area as Settings › Capture › All-In-One › Customize Toolbar… arranges it: as it always
/// read until chosen, Copy & Close left out until it is, a divider wherever neighbours are of different groups, and every
/// chip's key kept whether or not its chip shows.
@MainActor
struct AllInOneToolbarTests {
    /// A 2× display 800 × 600 points with its bottom-left corner at the origin.
    private static let display = OverlayPanelTestFixtures.retinaDisplay
    private static let area = CGRect(x: 100, y: 200, width: 300, height: 150)

    /// The frame with `toolbar`, and what it chose.
    private func setup(
        _ toolbar: ItemLayout = ItemLayout(), offersUpload: Bool = true, showsCopy: Bool = true
    ) -> (view: AllInOneSetupView, chose: () -> [AllInOneChoice]) {
        let view = AllInOneSetupView(display: Self.display, area: Self.area, offersUpload: offersUpload, showsCopy: showsCopy, toolbar: toolbar)
        var chose: [AllInOneChoice] = []
        view.onChoose = { choice, _, _ in chose.append(choice) }
        return (view, { chose })
    }

    private func click(_ item: AllInOneToolbarItem, in view: AllInOneSetupView) throws {
        let buttons = view.bar.arrangedViews.compactMap { $0 as? NSButton }
        let button = try #require(buttons.first(where: { $0.accessibilityLabel() == item.title }))
        button.performClick(nil)
    }

    /// Left as it is, the toolbar reads as it always has: Capture; Copy, Save, Mark Up, Pin, and Upload; then the
    /// Self-Timer, Capture Text, Translate, Pick Color, Scrolling Capture, and Record. Copy & Close waits to be chosen.
    @Test func leftAsItIsTheToolbarReadsAsItAlwaysHas() {
        let view = setup().view
        #expect(view.barRuns == [
            [.capture],
            [.copy, .save, .markUp, .pin, .upload],
            [.selfTimer, .text, .translate, .color, .scroll, .record],
        ])
        #expect(view.barChoiceCount == 12)
        #expect(view.primaryActionTitle == "Capture")
        #expect(AllInOneToolbarItem.allCases.filter(\.isHiddenByDefault) == [.copyAndClose, .copyWithoutHistory])
    }

    /// Copy shows only while Settings leave copying to it, and Upload once a destination is set up, wherever they were
    /// put; Copy & Close, which ends without a card, shows either way once chosen.
    @Test func copyAndUploadShowOnlyWhereTheyCan() {
        #expect(setup(offersUpload: false, showsCopy: false).view.barRuns == [
            [.capture], [.save, .markUp, .pin], [.selfTimer, .text, .translate, .color, .scroll, .record],
        ])
        let chosen = ItemLayout(order: [
            "upload", "copy", "copyAndClose", "capture", "save", "markUp", "pin", "selfTimer", "text", "translate", "color",
            "scroll", "record",
        ], shown: ["copyAndClose"])
        let otherWays: [AllInOneToolbarItem] = [.selfTimer, .text, .translate, .color, .scroll, .record]
        #expect(setup(chosen).view.barRuns == [[.upload, .copy, .copyAndClose], [.capture], [.save, .markUp, .pin], otherWays])
        #expect(setup(chosen, offersUpload: false, showsCopy: false).view.barRuns == [
            [.copyAndClose], [.capture], [.save, .markUp, .pin], otherWays,
        ])
    }

    /// A chip the order chosen doesn't name (one added in a later version) comes at the end, set apart from a neighbour of
    /// another group, as a tile added does in the menu bar launcher.
    @Test func aChipTheOrderDoesNotNameComesAtTheEnd() {
        let order = [
            "record", "scroll", "color", "translate", "text", "selfTimer", "upload", "pin", "markUp", "save", "copy", "capture",
        ]
        #expect(setup(ItemLayout(order: order, shown: ["copyAndClose"])).view.barRuns == [
            [.record, .scroll, .color, .translate, .text, .selfTimer], [.upload, .pin, .markUp, .save, .copy], [.capture], [.copyAndClose],
        ])
    }

    /// Chosen, Copy & Close takes its place after Copy, and its chip takes the area for it: a screenshot copied as Copy
    /// copies it.
    @Test func copyAndCloseOnceChosenFollowsCopyAndTakesTheArea() throws {
        let (view, chose) = setup(ItemLayout(shown: ["copyAndClose"]))
        #expect(view.barRuns == [
            [.capture],
            [.copy, .copyAndClose, .save, .markUp, .pin, .upload],
            [.selfTimer, .text, .translate, .color, .scroll, .record],
        ])
        try click(.copyAndClose, in: view)
        #expect(chose() == [.copyAndClose])
        #expect(AllInOneChoice.copyAndClose.screenshotAction == .copy)
        #expect(AllInOneChoice.screenshot(.pin).screenshotAction == .pin)
        #expect(AllInOneChoice.screenshot(nil).screenshotAction == nil)
        #expect(AllInOneChoice.markUp.screenshotAction == nil)
    }

    @Test func copyWithoutHistoryIsIndependentOfAutomaticCopyAndUpload() throws {
        for showsCopy in [true, false] {
            let (view, chose) = setup(ItemLayout(shown: ["copyWithoutHistory"]), offersUpload: true, showsCopy: showsCopy)
            #expect(view.barRuns.joined().contains(.copyWithoutHistory))
            try click(.copyWithoutHistory, in: view)
            #expect(chose() == [.copyWithoutHistory])
            #expect(AllInOneChoice.copyWithoutHistory.screenshotAction == .copy)
            #expect(AllInOneChoice.copyWithoutHistory.usesWindowSnapshots)
        }
    }

    /// Each chip takes the area as its key does.
    @Test func eachChipTakesTheAreaAsItsKeyDoes() throws {
        let expected: [AllInOneToolbarItem: AllInOneChoice] = [
            .capture: .screenshot(nil), .copy: .screenshot(.copy), .save: .screenshot(.save), .markUp: .markUp,
            .pin: .screenshot(.pin), .upload: .screenshot(.upload), .text: .text, .translate: .translate, .color: .color,
            .scroll: .scroll, .record: .record,
        ]
        for (item, choice) in expected {
            let (view, chose) = setup()
            try click(item, in: view)
            #expect(chose() == [choice], "\(item)")
            #expect(item.choice == choice, "\(item)")
        }
        #expect(AllInOneToolbarItem.selfTimer.choice == nil)
    }

    /// In another order, a divider stands wherever two neighbours are of different groups.
    @Test func anOrderChosenSetsNeighboursOfDifferentGroupsApart() {
        let order = [
            "record", "capture", "save", "copy", "copyAndClose", "text", "markUp", "pin", "upload", "selfTimer", "translate",
            "color", "scroll",
        ]
        #expect(setup(ItemLayout(order: order)).view.barRuns == [
            [.record], [.capture], [.save, .copy], [.text], [.markUp, .pin, .upload], [.selfTimer, .translate, .color, .scroll],
        ])
    }

    /// A chip left out keeps its key: Return still captures, and the letters and Command-C take the area as before.
    @Test func aChipLeftOutKeepsItsKey() throws {
        let (view, chose) = setup(ItemLayout(hidden: ["capture", "copy", "markUp", "pin", "selfTimer", "record"]))
        #expect(view.barRuns == [[.save, .upload], [.text, .translate, .color, .scroll]])
        view.keyDown(with: try OverlayPanelTestFixtures.key(36, "\r"))
        let copy = try OverlayPanelTestFixtures.key(8, "c", modifiers: .command)
        #expect(view.performKeyEquivalent(with: copy))
        for (code, letter) in [(UInt16(14), "e"), (35, "p"), (2, "d"), (15, "r")] {
            view.keyDown(with: try OverlayPanelTestFixtures.key(code, letter))
        }
        #expect(chose() == [.screenshot(nil), .screenshot(.copy), .markUp, .screenshot(.pin), .selfTimer(nil), .record])
        #expect(view.primaryActionTitle == "Capture")
    }

    /// With every chip left out, the bar keeps the size, the shape, and Cancel, and Return still captures.
    @Test func withEveryChipLeftOutTheBarKeepsTheRest() throws {
        let (view, chose) = setup(ItemLayout(hidden: Set(AllInOneToolbarItem.allCases.map(\.rawValue))))
        #expect(view.barRuns.isEmpty)
        #expect(view.barChoiceCount == 0)
        #expect(view.barSummary.contains("600"))
        view.keyDown(with: try OverlayPanelTestFixtures.key(36, "\r"))
        #expect(chose() == [.screenshot(nil)])
    }

    @Test func hiddenCaptureKeepsJustOneReturnShortcut() {
        for hidden in [Set(["capture"]), Set(AllInOneToolbarItem.allCases.map(\.rawValue))] {
            let view = setup(ItemLayout(hidden: hidden)).view
            let rows = view.shortcutRows
            #expect(rows.first?.key == KeyCap.returnKey)
            #expect(rows.filter { $0.key == KeyCap.returnKey }.map(\.label) == [view.primaryActionTitle])
            #expect(rows.contains { $0.key == "D" } == hidden.contains("selfTimer"))
        }
    }

    /// Capture Area's size control keeps its own bar, whatever the toolbar.
    @Test func theSizeControlKeepsItsOwnBar() {
        let view = AllInOneSetupView(
            display: Self.display, area: Self.area, offersUpload: true, kind: .sizing,
            toolbar: ItemLayout(order: ["record", "capture"], hidden: ["capture"], shown: ["copyAndClose"])
        )
        #expect(view.barChoiceCount == 1)
        #expect(view.barRuns.isEmpty)
        #expect(view.primaryActionTitle == "Capture")
    }

    /// Every chip has its symbol, and a name of its own.
    @Test func everyChipHasItsSymbolAndAName() {
        for item in AllInOneToolbarItem.allCases {
            #expect(NSImage(systemSymbolName: item.systemImage, accessibilityDescription: nil) != nil, "\(item)")
        }
        #expect(Set(AllInOneToolbarItem.allCases.map(\.title)).count == AllInOneToolbarItem.allCases.count)
        #expect(AllInOneToolbarItem.copyAndClose.help(showsCopy: true) == "Capture and copy, without a Quick Access card")
    }
}

/// The modes on the All-In-One bar before an area is chosen, as Customize Toolbar… arranges them: as they always read
/// until chosen, after Auto, Area, Window, and Screen, which always show; the divider before them gone with none left.
@MainActor
struct AllInOneModesBarTests {
    private let howAnAreaIsChosen: [AllInOneBar.Choice] = [.auto, .area, .window, .fullscreen]
    private let modes: [AllInOneBar.Choice] = [.markUp, .text, .translate, .scroll, .record, .selfTimer, .color, .measure]

    private func bar(_ layout: ItemLayout = ItemLayout(), allInOne: Bool = true) -> AllInOneBar {
        let bar = AllInOneBar()
        bar.showModes(allInOne, layout: layout)
        return bar
    }

    @Test func leftAsItIsTheBarReadsAsItAlwaysHas() {
        #expect(bar().shownRuns == [howAnAreaIsChosen, modes, [.cancel]])
        #expect(AllInOneBar.Choice.modeChoices == modes)
        #expect(AllInOneModeItem.allCases.map(\.choice) == modes)
        #expect(AllInOneBar.Choice.allCases.compactMap(\.mode) == AllInOneModeItem.allCases)
    }

    @Test func anOrderChosenArrangesTheModes() {
        let order = ["measure", "record", "markUp", "text", "translate", "scroll", "selfTimer", "color"]
        #expect(bar(ItemLayout(order: order)).shownRuns == [
            howAnAreaIsChosen, [.measure, .record, .markUp, .text, .translate, .scroll, .selfTimer, .color], [.cancel],
        ])
    }

    @Test func modesLeftOutGoAndWithNoneLeftSoDoesTheirDivider() {
        #expect(bar(ItemLayout(hidden: ["text", "measure"])).shownRuns == [
            howAnAreaIsChosen, [.markUp, .translate, .scroll, .record, .selfTimer, .color], [.cancel],
        ])
        #expect(bar(ItemLayout(hidden: Set(AllInOneModeItem.allCases.map(\.rawValue)))).shownRuns == [howAnAreaIsChosen, [.cancel]])
    }

    /// Auto, Area, Window, and Screen aren't the layout's to move or leave out: names it gives them change nothing.
    @Test func howAnAreaIsChosenAlwaysShowsFirst() {
        let layout = ItemLayout(order: ["fullscreen", "area", "record"], hidden: ["auto", "area", "window", "fullscreen", "text"])
        #expect(bar(layout).shownRuns == [howAnAreaIsChosen, [.record, .markUp, .translate, .scroll, .selfTimer, .color, .measure], [.cancel]])
    }

    /// Capture Area's bar has Area, Window, and Screen alone, whatever All-In-One's layout; and each session arranges the
    /// bar afresh.
    @Test func captureAreasBarKeepsItsThreeAndEachSessionArrangesTheBarAfresh() {
        let bar = bar(ItemLayout(order: ["measure"], hidden: ["text", "record"]), allInOne: false)
        #expect(bar.shownRuns == [[.area, .window, .fullscreen], [.cancel]])
        bar.showModes(true, layout: ItemLayout(order: ["measure"], hidden: ["text", "record"]))
        #expect(bar.shownRuns == [howAnAreaIsChosen, [.measure, .markUp, .translate, .scroll, .selfTimer, .color], [.cancel]])
        bar.showModes(true)
        #expect(bar.shownRuns == [howAnAreaIsChosen, modes, [.cancel]])
    }

    @Test func everyModeHasItsSymbolNameAndHelp() {
        let bar = bar()
        for mode in AllInOneModeItem.allCases {
            #expect(NSImage(systemSymbolName: mode.systemImage, accessibilityDescription: nil) != nil, "\(mode)")
            #expect(bar.help(for: mode.choice) == mode.help, "\(mode)")
        }
        #expect(Set(AllInOneModeItem.allCases.map(\.title)).count == AllInOneModeItem.allCases.count)
    }
}

#if DEBUG
/// Settings' toolbar as an All-In-One session shows it, and Copy & Close ending the session.
@MainActor
struct OverlayAllInOneToolbarTests: OverlayControllerTestSupport {
    /// Settings' modes reach the bar before an area is chosen, and a mode left out keeps its letter.
    @Test func modesLeftOutKeepTheirLetters() throws {
        let controller = try makeController()
        defer { controller.cancel() }
        controller.freezesScreen = false
        controller.begin(options: .init(allInOne: .init(modes: ItemLayout(order: ["record"], hidden: ["text", "translate"])))) { _ in }
        let view = try #require(controller.overlayView(for: Self.displayA.id))
        #expect(view.toolbar.shownRuns == [
            [.auto, .area, .window, .fullscreen], [.record, .markUp, .scroll, .selfTimer, .color, .measure], [.cancel],
        ])
        view.keyDown(with: try key("o", code: 31))
        #expect(controller.allInOneMode == .text)
        view.keyDown(with: try key("t", code: 17))
        #expect(controller.allInOneMode == .translate)
    }

    @Test func copyAndCloseEndsTheSessionWithTheArea() throws {
        let controller = try makeController()
        defer { controller.cancel() }
        controller.freezesScreen = false
        let area = CGRect(x: 100_100, y: 120, width: 320, height: 200)
        var outcomes: [OverlayController.Outcome] = []
        let options = OverlayController.SessionOptions(allInOne: .init(toolbar: ItemLayout(hidden: ["save"], shown: ["copyAndClose"])))
        controller.begin(mode: .area, purpose: .screenshot, options: options, choosing: area) { outcomes.append($0) }
        let setup = try #require(controller.allInOneSetup)
        #expect(setup.barRuns.joined().contains(.copyAndClose))
        #expect(!setup.barRuns.joined().contains(.save))
        setup.debugClick(.copyAndClose)
        #expect(!controller.isActive)
        guard case .allInOne(.copyAndClose, let taken, let display, _) = outcomes.first else {
            Issue.record("Expected Copy & Close, got \(String(describing: outcomes.first))")
            return
        }
        #expect(taken == area)
        #expect(display == Self.displayA)
    }

    /// A window taken with Copy & Close goes out as its own pixels, as one taken with Capture does.
    @Test(arguments: [AllInOneToolbarItem.copyAndClose, .copyWithoutHistory])
    func copyAndCloseHandsOffTheWindowsOwnPixels(button: AllInOneToolbarItem) async throws {
        let controller = try makeController()
        defer { controller.cancel() }
        controller.freezesScreen = false
        var outcome: OverlayController.Outcome?
        controller.begin(options: .init(allInOne: .init(toolbar: ItemLayout(shown: [button.rawValue])))) { outcome = $0 }
        let frame = CGRect(x: 100_150, y: 220, width: 250, height: 180)
        let target = WindowTarget(id: 71, frame: frame, ownerName: "App", title: nil)
        let pixels = try Self.solidFrame(on: Self.displayA, red: 0, green: 1, blue: 0)
        controller.injectWindowSnapshots { sessionID, selected in
            WindowSnapshot(
                sessionID: sessionID, target: selected,
                frame: CapturedFrame(image: pixels.image, hdrImage: nil, displayID: Self.displayA.id, frame: selected.frame),
                pictureFrame: selected.frame, pixelsPerPoint: 2, capturedAt: Date()
            )
        }
        let view = try #require(controller.overlayView(for: Self.displayA.id))
        controller.injectHoverWindows([target])
        controller.overlayView(view, didMovePointerTo: CGPoint(x: frame.midX, y: frame.midY))
        controller.overlayView(view, didSelectWindows: [target], modifiers: [])
        let setup = try #require(controller.allInOneSetup)
        setup.debugClick(button)
        for _ in 0..<100 where outcome == nil { try await Task.sleep(for: .milliseconds(2)) }
        guard case .allInOneWindowSnapshots(let snapshots, let choice, _, _, let attribution, _) = outcome else {
            Issue.record("Expected the window's own pixels for Copy & Close, got \(String(describing: outcome))")
            return
        }
        #expect(choice == button.choice)
        #expect(snapshots.map(\.target.id) == [target.id])
        #expect(snapshots.first?.frame.image === pixels.image)
        #expect(attribution == target)
    }
}
#endif
