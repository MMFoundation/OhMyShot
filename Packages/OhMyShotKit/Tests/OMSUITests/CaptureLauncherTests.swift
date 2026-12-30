import AppKit
import Carbon.HIToolbox
import KeyboardShortcuts
import OMSCapture
import OMSCore
import SwiftUI
import Testing
@testable import OMSUI

@MainActor
struct CaptureLauncherTests {
    private func model(
        _ captures: [StatusItemController.Entry],
        tools: [StatusItemController.Entry] = [],
        images: [StatusItemController.Entry] = [],
        pins: [StatusItemController.Entry] = [],
        history: [StatusItemController.Entry] = [],
        app: [StatusItemController.Entry] = []
    ) -> CaptureLauncherModel {
        CaptureLauncherModel(captureEntries: captures, toolEntries: tools, imageEntries: images, historyEntries: history, pinEntries: pins,
                             priorityEntries: [], appEntries: app, debugEntries: [], openSettings: {},
                             editShortcut: { _ in }, quit: {})
    }

    @Test func tileUsesTheExistingCommandAndAvailability() {
        var captured = 0
        var hidden = false
        let launcher = model([
            .init(title: "Area", shortcut: .captureArea, isHidden: { hidden }) { captured += 1 },
        ])
        launcher.captureTiles.first?.perform()
        #expect(captured == 1)
        hidden = true
        #expect(launcher.captureTiles.isEmpty)
    }

    /// Customize Tiles… leaves tiles out and puts them in another order, in each group; the arrow keys follow the tiles
    /// as they then stand.
    @Test func tilesFollowTheLayoutChosenInSettings() {
        var launcher = model(
            [
                .init(title: "Capture Area", shortcut: .captureArea) {},
                .init(title: "Capture Window", shortcut: .captureWindow) {},
                .init(title: "Capture Fullscreen", shortcut: .captureFullscreen) {},
            ],
            tools: [
                .init(title: "Capture Text", shortcut: .captureText) {},
                .init(title: "Pick Color", shortcut: .pickColor) {},
            ]
        )
        #expect(launcher.captureTiles.map(\.title) == ["Capture Area", "Capture Window", "Capture Fullscreen"])
        launcher.tileLayout = LauncherTileLayout(order: ["captureFullscreen", "captureArea", "pickColor"], hidden: ["captureWindow"])
        #expect(launcher.captureTiles.map(\.title) == ["Capture Fullscreen", "Capture Area"])
        #expect(launcher.toolTiles.map(\.title) == ["Pick Color", "Capture Text"])
        // Customize Tiles… still lists every tile, in its own order.
        #expect(launcher.allCaptureTiles.map(\.title) == ["Capture Area", "Capture Window", "Capture Fullscreen"])
        #expect(launcher.rows.prefix(2).map { $0.entries.map(\.title) } == [["Capture Fullscreen", "Capture Area"], ["Pick Color", "Capture Text"]])
        launcher.tileLayout = LauncherTileLayout(hidden: ["captureText", "pickColor"])
        #expect(launcher.toolTiles.isEmpty)
    }

    @Test func customizeTilesListsEveryTileWhateverIsLeftOut() {
        let controller = StatusItemController(
            captureEntries: [
                .init(title: "Capture Area", systemImage: "rectangle.dashed", shortcut: .captureArea) {},
                .init(title: "Capture Window", systemImage: "macwindow", shortcut: .captureWindow) {},
                .init(title: "Getting Started…") {},
            ],
            toolEntries: [.init(title: "Pick Color", systemImage: "eyedropper", shortcut: .pickColor) {}],
            openSettings: {}, editShortcut: { _ in }, quit: {}
        )
        controller.tileLayout = { LauncherTileLayout(order: ["captureWindow"], hidden: ["captureArea"]) }
        let choices = controller.launcherTileChoices()
        #expect(choices.capture.map(\.id) == ["captureArea", "captureWindow"])
        #expect(choices.capture.first?.systemImage == "rectangle.dashed")
        #expect(choices.tools.map(\.title) == ["Pick Color"])
    }

    @Test func stillCaptureShortcutsKeepAnOpenLauncherAvailable() {
        for shortcut: CaptureShortcut in [.captureArea, .captureAreaAndCopy, .captureAreaAndSave, .captureAreaAndAnnotate,
                                          .captureAreaAndUpload, .pinArea, .captureFullscreen, .captureFullscreenAndUpload,
                                          .captureWindow, .allInOne, .annotateArea] {
            #expect(StatusItemController.shouldKeepLauncherOpen(for: shortcut))
        }
        for shortcut: CaptureShortcut in [.captureText, .recordScreen, .scrollingCapture, .toggleReplay] {
            #expect(!StatusItemController.shouldKeepLauncherOpen(for: shortcut))
        }
    }

    @Test func cancellationsLeadOnlyWhileSomethingRuns() {
        var scrolling = false
        var formula = false
        let launcher = model([
            .init(title: "Scrolling Capture", shortcut: .scrollingCapture,
                  currentTitle: { scrolling ? "Finish Scrolling Capture" : "Scrolling Capture" }) {},
            .init(title: "Cancel Scrolling Capture", isHidden: { !scrolling }) {},
            .init(title: "Capture Formula", shortcut: .captureFormula, isHidden: { !formula }) {},
        ])
        #expect(launcher.activeEntries.isEmpty)
        scrolling = true
        #expect(launcher.activeEntries.map(\.title) == ["Cancel Scrolling Capture"])
        #expect(launcher.captureTiles.first?.currentTitle?() == "Finish Scrolling Capture")
        // An optional tool with a shortcut stays in Tools while available.
        #expect(launcher.toolTiles.isEmpty)
        formula = true
        #expect(launcher.toolTiles.map(\.title) == ["Capture Formula"])
        #expect(launcher.activeEntries.map(\.title) == ["Cancel Scrolling Capture"])
    }

    #if DEBUG
    @Test(arguments: [true, false])
    func launcherAndPreviewShareOneCancellationRequest(launcherFirst: Bool) throws {
        let panel = ScrollingPanel(hasPendingPicture: { true })
        var cancelled = 0
        panel.onCancel = { cancelled += 1 }
        let launcher = model([
            .init(title: "Cancel Scrolling Capture",
                  currentTitle: { panel.isConfirmingCancellation ? "Discard Scrolling Capture" : "Cancel Scrolling Capture" },
                  isHidden: { cancelled > 0 }) { panel.requestCancel() },
        ])
        let menu = try #require(launcher.activeEntries.first)
        if launcherFirst { menu.perform() } else { panel.debugPressCancel() }
        #expect(menu.currentTitle?() == "Discard Scrolling Capture")
        #expect(cancelled == 0)
        if launcherFirst { panel.debugPressCancel() } else { menu.perform() }
        #expect(launcher.activeEntries.isEmpty)
        menu.perform()
        #expect(cancelled == 1)
    }
    #endif

    /// The arrow keys cross the launcher as it is laid out: tiles four to a row, then the rows two to a row.
    @Test func arrowKeysFollowTheLayoutAndKeepTheirSide() {
        typealias Cell = CaptureLauncherModel.Cell
        // Two rows of tiles (the second one short), then two rows of menu rows (the second one short).
        let rows: [(count: Int, columns: Int)] = [(4, 4), (3, 4), (2, 2), (1, 2)]
        func move(_ cell: Cell?, _ direction: CaptureLauncherModel.Direction) -> Cell? {
            CaptureLauncherModel.move(from: cell, direction, rows: rows)
        }
        // From nothing, Down and Right start at the first command, Up and Left in the last row.
        #expect(move(nil, .down) == Cell(row: 0, column: 0))
        #expect(move(nil, .right) == Cell(row: 0, column: 0))
        #expect(move(nil, .up) == Cell(row: 3, column: 0))
        // Along a row, and no further than its ends.
        #expect(move(Cell(row: 0, column: 0), .right) == Cell(row: 0, column: 1))
        #expect(move(Cell(row: 0, column: 3), .right) == Cell(row: 0, column: 3))
        #expect(move(Cell(row: 0, column: 0), .left) == Cell(row: 0, column: 0))
        // Down a column; a short row gives its last place.
        #expect(move(Cell(row: 0, column: 2), .down) == Cell(row: 1, column: 2))
        #expect(move(Cell(row: 0, column: 3), .down) == Cell(row: 1, column: 2))
        // From the tiles to the rows and back, the highlight stays on its side of the launcher.
        #expect(move(Cell(row: 1, column: 0), .down) == Cell(row: 2, column: 0))
        #expect(move(Cell(row: 1, column: 2), .down) == Cell(row: 2, column: 1))
        #expect(move(Cell(row: 2, column: 1), .up) == Cell(row: 1, column: 2))
        #expect(move(Cell(row: 2, column: 1), .down) == Cell(row: 3, column: 0))
        // At the top and the bottom it stays.
        #expect(move(Cell(row: 0, column: 1), .up) == Cell(row: 0, column: 1))
        #expect(move(Cell(row: 3, column: 0), .down) == Cell(row: 3, column: 0))
        // A place that is no longer there (a command went away) starts over.
        #expect(move(Cell(row: 9, column: 0), .down) == Cell(row: 0, column: 0))
    }

    @Test func arrowKeysPassOverDimmedCommands() {
        typealias Cell = CaptureLauncherModel.Cell
        let rows: [(count: Int, columns: Int)] = [(4, 4), (2, 2), (2, 2)]
        let dimmed: Set<Cell> = [Cell(row: 0, column: 1), Cell(row: 1, column: 0), Cell(row: 1, column: 1)]
        func move(_ cell: Cell?, _ direction: CaptureLauncherModel.Direction) -> Cell? {
            CaptureLauncherModel.move(from: cell, direction, rows: rows) { !dimmed.contains($0) }
        }
        #expect(move(Cell(row: 0, column: 0), .right) == Cell(row: 0, column: 2))
        // A row with nothing to choose is passed over whole.
        #expect(move(Cell(row: 0, column: 0), .down) == Cell(row: 2, column: 0))
        #expect(move(Cell(row: 2, column: 1), .up) == Cell(row: 0, column: 2))
        // With every command dimmed there is nothing to light.
        #expect(CaptureLauncherModel.move(from: nil, .down, rows: rows) { _ in false } == nil)
    }

    @Test func theArrowKeysRowsAreTheLaunchersOwnOrder() {
        var scrolling = true
        let launcher = model(
            [
                .init(title: "Capture Area", shortcut: .captureArea) {},
                .init(title: "Capture Window", shortcut: .captureWindow) {},
                .init(title: "Cancel Scrolling Capture", isHidden: { !scrolling }) {},
                .init(title: "More Area Captures") { [] },
            ],
            tools: [.init(title: "Pick Color", shortcut: .pickColor) {}],
            images: [.init(title: "Open Image") { [] }]
        )
        // What is running leads, one to a row; then the capture tiles, the tools, and the rows.
        #expect(launcher.rows.map { $0.entries.map(\.title) }.prefix(4) == [
            ["Cancel Scrolling Capture"], ["Capture Area", "Capture Window"], ["Pick Color"], ["More Area Captures"],
        ])
        #expect(launcher.rows.map(\.columns).prefix(4) == [1, 4, 2, 2])
        scrolling = false
        #expect(launcher.rows.first?.entries.map(\.title) == ["Capture Area", "Capture Window"])
    }

    /// The launcher replaces the status menu on a left click, so every command in it is there exactly once: a
    /// command with a shortcut exposes an editor on its card or Tools row.
    @Test func everyShortcutCommandAppearsOnceWithAnInlineEditor() {
        let launcher = model(
            [
                .init(title: "All-In-One", shortcut: .allInOne) {},
                .init(title: "Capture Area", shortcut: .captureArea) {},
                .init(title: "Annotate Area", shortcut: .annotateArea) {},
                .init(title: "Capture Area and Pin", shortcut: .pinArea) {},
                .init(title: "More Area Captures") { [] },
                .init(title: "Record Screen", shortcut: .recordScreen) {},
                .init(title: "Cancel Studio Export", isHidden: { true }) {},
                .init(title: "Translate Area", shortcut: .translateArea) {},
            ],
            tools: [
                .init(title: "Pick Color", shortcut: .pickColor) {},
                .separator,
                .init(title: "Hide Desktop Icons") {},
            ],
            images: [.init(title: "Pins") { [] }],
            history: [
                .init(title: "Capture History…", shortcut: .openHistory) {},
                .init(title: "Restore Recently Closed") {},
            ],
            app: [.init(title: "Join Discord") {}, .init(title: "What’s New…", isHidden: { true }) {}]
        )
        let tiles = launcher.captureTiles + launcher.toolTiles
        let rows = launcher.activeEntries + launcher.moreRows + launcher.imageRows + launcher.appRows
        #expect(launcher.captureTiles.map(\.title) == ["Capture Area", "Record Screen", "All-In-One", "Capture Area and Pin"])
        #expect(launcher.toolTiles.map(\.title) == ["Annotate Area", "Translate Area", "Pick Color", "Capture History…"])
        #expect(tiles.allSatisfy { $0.shortcut != nil } && rows.allSatisfy { $0.shortcut == nil })
        let shown = (tiles + rows).map(\.title)
        #expect(shown.count == Set(shown).count)
        #expect(Set(shown).isSuperset(of: [
            "All-In-One", "Capture Area", "Annotate Area", "Capture Area and Pin", "More Area Captures", "Record Screen",
            "Translate Area", "Pick Color", "Hide Desktop Icons", "Pins", "Capture History…", "Restore Recently Closed",
            "Join Discord",
        ]))
        #expect(!shown.contains("Cancel Studio Export") && !shown.contains("What’s New…"))
    }

    /// The status menu keeps Pin from Clipboard and Hide Pins in Images & Pins' menus; with shortcuts of their own they
    /// also appear in Tools alongside Restore Recently Closed and the other history commands.
    @Test func thePinCommandsAndRestoreRecentlyClosedStayInPairedToolsRows() {
        let launcher = model(
            [.init(title: "Capture Area", shortcut: .captureArea) {}],
            tools: [.init(title: "Pick Color", shortcut: .pickColor) {}],
            images: [.init(title: "From Clipboard") { [] }, .init(title: "Pins") { [] }],
            pins: [
                .init(title: "Pin from Clipboard", shortcut: .pinFromClipboard) {},
                .init(title: "Hide Pins", shortcut: .togglePins) {},
            ],
            history: [
                .init(title: "Capture History…", shortcut: .openHistory) {},
                .init(title: "Restore Recently Closed", shortcut: .restoreRecentlyClosed) {},
            ]
        )
        #expect(launcher.toolTiles.map(\.title) == ["Pick Color", "Pin from Clipboard", "Hide Pins", "Capture History…", "Restore Recently Closed"])
        #expect(launcher.moreRows.isEmpty)
        #expect(launcher.imageRows.map(\.title) == ["From Clipboard", "Pins"])
        #expect(launcher.rows.map { $0.entries.map(\.title) }[1...3] == [
            ["Pick Color", "Pin from Clipboard"], ["Hide Pins", "Capture History…"], ["Restore Recently Closed"],
        ])
    }

    /// The launcher scrolling the arrow keys' command into view moves another under a pointer that stays still: that
    /// one is not lit, and Return still presses the keys' command. A pointer that moves lights what it is over.
    @Test func aCommandScrolledUnderAStillPointerLeavesTheKeysCommandLit() {
        let highlight = LauncherHighlight()
        let keys = CaptureLauncherModel.Cell(row: 5, column: 0)
        let under = CaptureLauncherModel.Cell(row: 3, column: 1)
        highlight.cell = keys
        highlight.fromKeys = true
        highlight.keysPointer = CGPoint(x: 600, y: 400)
        highlight.hover(under, inside: true, pointer: CGPoint(x: 600, y: 400))
        #expect(highlight.cell == keys && highlight.fromKeys)
        highlight.hover(under, inside: true, pointer: CGPoint(x: 602, y: 400))
        #expect(highlight.cell == under && !highlight.fromKeys)
        highlight.hover(under, inside: false, pointer: CGPoint(x: 640, y: 400))
        #expect(highlight.cell == nil)
    }

    @Test func theLauncherIsAsTallAsItsRowsUpToTheRoomItHasAndThenScrolls() {
        func rows(_ count: Int) -> [StatusItemController.Entry] {
            (1 ... count).map { StatusItemController.Entry(title: "Row \($0)", systemImage: "viewfinder") {} }
        }
        func launcher(_ count: Int) -> CaptureLauncherView {
            CaptureLauncherView(model: model([], tools: rows(count)), perform: { _ in }, showMenu: { _, _ in }, maxHeight: 300)
        }
        // The popover takes the preferred size, which follows the rows as they change while it is open.
        let host = NSHostingController(rootView: launcher(2))
        host.sizingOptions = [.preferredContentSize]
        host.view.layoutSubtreeIfNeeded()
        let short = host.preferredContentSize
        #expect(short.width == 420 && short.height > 0 && short.height < 300)
        host.rootView = launcher(40)
        host.view.layoutSubtreeIfNeeded()
        #expect(host.preferredContentSize == CGSize(width: 420, height: 300))
        host.rootView = launcher(2)
        host.view.layoutSubtreeIfNeeded()
        #expect(host.preferredContentSize == short)
    }

    @Test func activeStatusEntriesWithShortcutsSurfaceAtTopWithoutDuplication() {
        var timerRunning = false
        var drawing = false
        let launcher = model(
            [
                .init(title: "Capture Area", shortcut: .captureArea) {},
                .init(
                    title: "Self-Timer",
                    shortcut: .selfTimer,
                    currentTitle: { timerRunning ? "Cancel Self-Timer" : "Self-Timer" },
                    isActiveStatus: { timerRunning }
                ) {},
            ],
            tools: [
                .init(
                    title: "Draw on Screen",
                    shortcut: .drawOnScreen,
                    currentTitle: { drawing ? "Stop Drawing on Screen" : "Draw on Screen" },
                    isActiveStatus: { drawing }
                ) {},
            ]
        )

        #expect(launcher.activeEntries.isEmpty)
        #expect(launcher.captureTiles.map(\.title) == ["Capture Area", "Self-Timer"])
        #expect(launcher.toolTiles.map(\.title) == ["Draw on Screen"])

        timerRunning = true
        drawing = true
        #expect(launcher.activeEntries.map { $0.currentTitle?() ?? $0.title } == [
            "Cancel Self-Timer",
            "Stop Drawing on Screen",
        ])
        #expect(launcher.captureTiles.map(\.title) == ["Capture Area"])
        #expect(launcher.toolTiles.isEmpty)

        timerRunning = false
        drawing = false
        #expect(launcher.activeEntries.isEmpty)
        #expect(launcher.captureTiles.map(\.title) == ["Capture Area", "Self-Timer"])
        #expect(launcher.toolTiles.map(\.title) == ["Draw on Screen"])
    }

    @Test func tabAndBacktabClearArrowKeyHighlightSoFocusNeverDesyncs() {
        let entries: [StatusItemController.Entry] = [
            .init(title: "Capture Area", shortcut: .captureArea) {},
            .init(title: "Capture Window", shortcut: .captureWindow) {},
        ]
        let controller = StatusItemController(captureEntries: entries, openSettings: {}, editShortcut: { _ in }, quit: {})
        controller.launcherModel = model(entries)

        // Down arrow activates arrow-key highlight.
        #expect(controller.handleLauncherKey(code: 125, modifiers: []))
        #expect(controller.launcherHighlight.cell == CaptureLauncherModel.Cell(row: 0, column: 0))
        #expect(controller.launcherHighlight.fromKeys)

        // Tab hands focus back to AppKit and clears arrow-key highlight.
        #expect(!controller.handleLauncherKey(code: 48, modifiers: []))
        #expect(controller.launcherHighlight.cell == nil)
        #expect(!controller.launcherHighlight.fromKeys)

        // Return after Tab is not swallowed by the cleared arrow-key highlight.
        let pressesBefore = controller.launcherHighlight.presses
        #expect(!controller.handleLauncherKey(code: 36, modifiers: []))
        #expect(controller.launcherHighlight.presses == pressesBefore)

        // Arrow Down again, then Shift+Tab (Backtab) also clears highlight.
        #expect(controller.handleLauncherKey(code: 125, modifiers: []))
        #expect(controller.launcherHighlight.fromKeys)
        #expect(!controller.handleLauncherKey(code: 48, modifiers: [.shift]))
        #expect(controller.launcherHighlight.cell == nil)
        #expect(!controller.launcherHighlight.fromKeys)
    }

    @Test func recordingMenuIncludesPauseMicrophoneDrawStopAndDelete() {
        let controller = StatusItemController(captureEntries: [], openSettings: {}, editShortcut: { _ in }, quit: {})
        let active = controller.makeRecordingMenu(
            actions: .init(togglePause: {}, toggleMicrophone: {}, microphoneMuted: false, drawOnScreen: {}, stop: {}, delete: {}),
            paused: false
        )
        let activeTitles = active.items.filter { !$0.isSeparatorItem }.map(\.title)
        #expect(activeTitles.count == 6)
        #expect(activeTitles.contains(String(localized: "Pause", bundle: .module)))
        #expect(activeTitles.contains(String(localized: "Mute Microphone", bundle: .module)))
        #expect(activeTitles.contains(String(localized: "Draw on Screen", bundle: .module)))
        #expect(activeTitles.contains(String(localized: "Stop Recording", bundle: .module)))
        #expect(activeTitles.contains(String(localized: "Delete Recording", bundle: .module)))

        let paused = controller.makeRecordingMenu(
            actions: .init(togglePause: {}, toggleMicrophone: {}, microphoneMuted: true, stop: {}),
            paused: true
        )
        let pausedTitles = paused.items.filter { !$0.isSeparatorItem }.map(\.title)
        #expect(pausedTitles.count == 4)
        #expect(pausedTitles.contains(String(localized: "Resume", bundle: .module)))
        #expect(pausedTitles.contains(String(localized: "Unmute Microphone", bundle: .module)))
    }

    @Test func recordingMenuOffersTheCamerasWayBackWhileItFillsTheRecording() {
        let controller = StatusItemController(captureEntries: [], openSettings: {}, editShortcut: { _ in }, quit: {})
        var toggles = 0
        let titles = { (fills: Bool) in
            controller.makeRecordingMenu(
                actions: .init(toggleCameraFill: { toggles += 1 }, cameraFills: fills, stop: {}), paused: false
            ).items.filter { !$0.isSeparatorItem }.map(\.title)
        }
        #expect(titles(true) == [String(localized: "Show Camera in a Bubble", bundle: .module), AppIdentity.displayName,
                                 String(localized: "Stop Recording", bundle: .module)])
        #expect(titles(false).first == String(localized: "Fill the Recording with the Camera", bundle: .module))
        #expect(controller.makeRecordingMenu(actions: .init(stop: {}), paused: false).items.count == 3)
    }

    /// The launcher watches for a click in another app while it is open, once however often it is shown, and such a
    /// click closes it: a transient popover misses one while this app isn't the active one.
    @Test func aClickInAnotherAppClosesTheOpenLauncher() {
        let controller = StatusItemController(captureEntries: [], openSettings: {}, editShortcut: { _ in }, quit: {})
        var started = 0, stopped = 0
        var click: (() -> Void)?
        controller.launcherClicks = OutsideClickWatch { onClick in
            started += 1
            click = onClick
            return { stopped += 1 }
        }
        controller.launcherOpened()
        #expect(started == 1 && stopped == 0)
        controller.launcherOpened()
        #expect(started == 2 && stopped == 1)
        controller.launcherClosed()
        controller.launcherClosed()
        #expect(stopped == 2)

        controller.launcherOpened()
        click?()
        #expect(started == 3 && stopped == 3)
        controller.dismissLauncher()
        #expect(stopped == 3)
    }

    @Test func theClickWatchEndsWithTheController() {
        var stopped = 0
        var controller: StatusItemController? = StatusItemController(
            captureEntries: [], openSettings: {}, editShortcut: { _ in }, quit: {}
        )
        controller?.launcherClicks = OutsideClickWatch { _ in { stopped += 1 } }
        controller?.launcherOpened()
        controller = nil
        #expect(stopped == 1)
    }

    @Test func customizationAppliesAcrossMoreImagesAppAndSections() {
        var launcher = model(
            [
                .init(title: "Capture Area", shortcut: .captureArea) {},
                .init(id: "moreAreaCaptures", title: "More Area Captures") { [] },
            ],
            tools: [.init(title: "Pick Color", shortcut: .pickColor) {}],
            images: [
                .init(id: "openImage", title: "Open Image") { [] },
                .init(id: "pins", title: "Pins") { [] },
            ],
            app: [
                .init(id: "joinDiscord", title: "Join Discord") {},
                .init(id: "donate", title: "Donate") {},
            ]
        )
        launcher.tileLayout = ItemLayout(order: ["pins", "openImage"], hidden: ["moreAreaCaptures", "donate"])
        launcher.sectionLayout = ItemLayout(order: ["tools", "imagesAndPins", "capture"], hidden: ["app"])

        #expect(launcher.moreRows.isEmpty)
        #expect(launcher.imageRows.map(\.title) == ["Pins", "Open Image"])
        #expect(launcher.customizableAppRows.map(\.title) == ["Join Discord", String(localized: "Keyboard Shortcuts…", bundle: .module)])
        #expect(launcher.orderedSections == [.tools, .imagesAndPins, .capture, .more])
        // Even with the App section hidden, Quit remains reachable in the final footer slice.
        #expect(launcher.rows.first?.entries.map(\.title) == ["Pick Color"])
        #expect(launcher.rows.last?.entries.contains(where: { $0.keyEquivalent == "q" }) == true)
    }

    @Test func compactListUsesSingleColumnLayoutAndNarrowWidth() {
        var launcher = model(
            [
                .init(title: "Capture Area", shortcut: .captureArea) {},
                .init(title: "Capture Window", shortcut: .captureWindow) {},
            ],
            tools: [.init(title: "Pick Color", shortcut: .pickColor) {}]
        )
        launcher.style = .compactList
        #expect(launcher.rows.allSatisfy { $0.columns == 1 && $0.entries.count == 1 })
        let host = NSHostingController(rootView: CaptureLauncherView(model: launcher, perform: { _ in }, showMenu: { _, _ in }, maxHeight: 500))
        host.sizingOptions = [.preferredContentSize]
        host.view.layoutSubtreeIfNeeded()
        #expect(host.preferredContentSize.width == CaptureLauncherView.compactListWidth)
    }

    @Test func nativeMenuReflectsCustomizedOrderAndHiddenItems() {
        let controller = StatusItemController(
            captureEntries: [
                .init(title: "Capture Area", shortcut: .captureArea) {},
                .init(title: "Capture Window", shortcut: .captureWindow) {},
            ],
            toolEntries: [
                .init(title: "Pick Color", shortcut: .pickColor) {},
            ],
            imageEntries: [
                .init(id: "openImage", title: "Open Image") { [] },
            ],
            openSettings: {},
            editShortcut: { _ in },
            quit: {}
        )
        controller.tileLayout = { ItemLayout(hidden: ["captureWindow"]) }
        controller.sectionLayout = { ItemLayout(order: ["tools", "capture"], hidden: ["imagesAndPins", "app"]) }
        let titles = controller.makeMenu().items.filter { !$0.isSeparatorItem }.map(\.title)
        #expect(titles.contains("Pick Color"))
        #expect(titles.contains("Capture Area"))
        #expect(!titles.contains("Capture Window"))
        #expect(!titles.contains("Open Image"))
        let pickIndex = titles.firstIndex(of: "Pick Color")
        let areaIndex = titles.firstIndex(of: "Capture Area")
        #expect(pickIndex != nil && areaIndex != nil && pickIndex! < areaIndex!)
    }

    @Test func inlineShortcutSessionRecordsClearsCancelsAndPausesGlobalHotkeys() throws {
        let suite = "CaptureLauncherTests-Inline-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let session = LauncherShortcutSession()
        let input = ShortcutTestKeyboard()
        input.connect(session)
        session.defaults = defaults
        defer { session.stop() }
        let existing = KeyboardShortcuts.Shortcut(.k, modifiers: [.command, .shift])
        let unrelated = KeyboardShortcuts.Shortcut(.u, modifiers: [.command, .shift])
        input.keys[CaptureShortcut.captureWindow.name] = existing
        input.keys[CaptureShortcut.captureFullscreen.name] = existing
        input.keys[CaptureShortcut.captureText.name] = unrelated
        func assignment(_ shortcut: CaptureShortcut) -> AssignedShortcut? {
            HotkeyCenter.assignedShortcut(for: shortcut.name, in: defaults, keyboard: input.keyboard)
        }

        session.begin(.captureArea)
        #expect(session.isRecording && session.editing == .captureArea)
        #expect(input.isPausedForRecording && !input.isEnabled)

        // A conflict asks before either command is changed. Escape or Cancel leaves both owners alone.
        var ownerNames = ""
        session.confirmReassignment = { ownerNames = $0; return false }
        let assignEvent = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.command, .shift],
            timestamp: 1, windowNumber: 0, context: nil, characters: "K",
            charactersIgnoringModifiers: "k", isARepeat: false, keyCode: UInt16(kVK_ANSI_K)
        ))
        #expect(session.processEvent(assignEvent, menu: nil, takenBySystem: { _ in false }))
        #expect(ownerNames.contains(CaptureShortcut.captureWindow.title) && ownerNames.contains(CaptureShortcut.captureFullscreen.title))
        #expect(assignment(.captureArea) == nil && assignment(.captureWindow) == .keys(existing))
        #expect(assignment(.captureFullscreen) == .keys(existing))
        #expect(!session.isRecording && input.isEnabled && !input.isPausedForRecording)
        session.confirmReassignment = { _ in true }
        session.begin(.captureArea)
        #expect(session.processEvent(assignEvent, menu: nil, takenBySystem: { _ in false }))
        #expect(!session.isRecording)
        #expect(!input.isPausedForRecording && input.isEnabled)
        #expect(assignment(.captureArea) == .keys(existing))
        #expect(assignment(.captureWindow) == nil)
        #expect(assignment(.captureFullscreen) == nil)
        #expect(assignment(.captureText) == .keys(unrelated))

        // Escape cancels without modifying the stored shortcut.
        session.begin(.captureArea)
        let escEvent = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 2, windowNumber: 0, context: nil, characters: "\u{1b}",
            charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: UInt16(kVK_Escape)
        ))
        #expect(session.processEvent(escEvent))
        #expect(!session.isRecording)
        #expect(assignment(.captureArea) == .keys(existing))

        // Delete clears the shortcut.
        session.begin(.captureArea)
        let delEvent = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 3, windowNumber: 0, context: nil, characters: "\u{7f}",
            charactersIgnoringModifiers: "\u{7f}", isARepeat: false, keyCode: UInt16(kVK_Delete)
        ))
        #expect(session.processEvent(delEvent))
        #expect(!session.isRecording)
        #expect(assignment(.captureArea) == nil)
        #expect(input.keys == [CaptureShortcut.captureText.name: unrelated])
    }

    @Test func launcherKeysYieldWhileInlineShortcutRecordingIsActive() {
        let controller = StatusItemController(
            captureEntries: [.init(title: "Capture Area", shortcut: .captureArea) {}],
            openSettings: {}, editShortcut: { _ in }, quit: {}
        )
        controller.launcherModel = model([.init(title: "Capture Area", shortcut: .captureArea) {}])
        ShortcutTestKeyboard().connect(controller.launcherShortcutSession)
        controller.launcherShortcutSession.begin(.captureArea)
        defer { controller.launcherShortcutSession.stop() }
        #expect(!controller.handleLauncherKey(code: 125, modifiers: []))
    }

    /// The menu bar status item never sets AppKit's native `toolTip` (which sticks on screen in an inactive
    /// accessory app when `NSToolTipManager` misses `mouseExited`), while keeping VoiceOver accessibility intact.
    @Test func statusBarButtonAvoidsNativeToolTipAcrossStatesWhilePreservingAccessibility() throws {
        _ = NSApplication.shared
        let controller = StatusItemController(captureEntries: [], openSettings: {}, editShortcut: { _ in }, quit: {})
        defer {
            controller.endRecording()
            controller.setVisible(false)
        }

        controller.setVisible(true)
        let button = try #require(controller.statusBarButton)
        let appName = AppIdentity.displayName

        // Idle default.
        #expect(button.toolTip == nil)
        #expect(button.accessibilityLabel() == appName)
        #expect(button.accessibilityHelp() == nil)

        // Update available.
        let version = "1.2.3"
        let updateHelp = String(localized: "Update to Version \(version)…", bundle: .module)
        controller.setUpdateVersion(version)
        #expect(button.toolTip == nil)
        #expect(button.accessibilityLabel() == appName)
        #expect(button.accessibilityHelp() == updateHelp)

        // Replay active alongside update, then without update.
        controller.setReplayActive(true)
        #expect(button.toolTip == nil)
        #expect(button.accessibilityLabel() == String(localized: "\(appName), Instant Replay on", bundle: .module))
        #expect(button.accessibilityHelp() == updateHelp)

        controller.setUpdateVersion(nil)
        #expect(button.toolTip == nil)
        #expect(button.accessibilityLabel() == String(localized: "\(appName), Instant Replay on", bundle: .module))
        #expect(button.accessibilityHelp() == nil)

        controller.setReplayActive(false)
        #expect(button.toolTip == nil)
        #expect(button.accessibilityLabel() == appName)
        #expect(button.accessibilityHelp() == nil)

        // Active recording and paused recording.
        let elapsed = "0:12"
        controller.showRecording(elapsed: elapsed, paused: false, stop: {})
        #expect(button.toolTip == nil)
        #expect(button.accessibilityLabel() == String(localized: "Stop Recording, \(elapsed)", bundle: .module))
        #expect(button.accessibilityHelp() == String(localized: "Click to stop recording, or right-click for options", bundle: .module))

        controller.showRecording(elapsed: elapsed, paused: true, stop: {})
        #expect(button.toolTip == nil)
        #expect(button.accessibilityLabel() == String(localized: "Recording controls, paused at \(elapsed)", bundle: .module))
        #expect(button.accessibilityHelp() == String(localized: "Recording paused — click for options", bundle: .module))

        // Post-recording progress clears recording accessibility help and never sets a native tooltip.
        controller.showProgress(.makingGIF(0.42))
        #expect(button.toolTip == nil)
        #expect(button.accessibilityLabel() == String(localized: "Making the GIF, \(42) percent", bundle: .module))
        #expect(button.accessibilityHelp() == nil)

        controller.showProgress(.exportingStudio(0.75))
        #expect(button.toolTip == nil)
        #expect(button.accessibilityLabel() == String(localized: "Exporting the Studio movie, \(75) percent", bundle: .module))
        #expect(button.accessibilityHelp() == nil)

        // Ending recording restores idle accessibility and keeps toolTip nil.
        let newerVersion = "2.0.0"
        controller.setUpdateVersion(newerVersion)
        controller.endRecording()
        #expect(button.toolTip == nil)
        #expect(button.accessibilityLabel() == appName)
        #expect(button.accessibilityHelp() == String(localized: "Update to Version \(newerVersion)…", bundle: .module))
    }
}
