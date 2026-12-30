import AppKit
import KeyboardShortcuts
import OMSCore
import Testing
@testable import OMSUI

@MainActor
struct LauncherCommandRegressionTests {
    private typealias Entry = StatusItemController.Entry
    private typealias Cell = CaptureLauncherModel.Cell

    private func model(_ captures: [Entry], tools: [Entry] = [], priority: [Entry] = []) -> CaptureLauncherModel {
        CaptureLauncherModel(
            captureEntries: captures, toolEntries: tools, imageEntries: [], historyEntries: [],
            priorityEntries: priority, appEntries: [], debugEntries: [], openSettings: {}, editShortcut: { _ in }, quit: {}
        )
    }

    @Test(arguments: [MenuBarStyle.cards, .compactList])
    func priorityRefreshKeepsTheCommandUnderTheKeyboard(_ style: MenuBarStyle) {
        var waiting = false
        var enabled = true
        let area = Entry(title: "Area", shortcut: .captureArea, isEnabled: { enabled }) {}
        let update = Entry(title: "Update Model Packs", isHidden: { !waiting }) {}
        var launcher = model([area], priority: [update])
        launcher.style = style
        let controller = StatusItemController(captureEntries: [], openSettings: {}, editShortcut: { _ in }, quit: {})
        controller.launcherModel = launcher
        let focus = controller.launcherHighlight
        focus.move(.down, in: launcher.rows, pointer: .zero)
        #expect(focus.cell == Cell(row: 0, column: 0))

        waiting = true
        focus.hover(Cell(row: 0, column: 0), inside: true, pointer: .zero)
        #expect(focus.currentCell(in: launcher.layout.rows) == Cell(row: 1, column: 0))
        #expect(controller.handleLauncherKey(code: 36, modifiers: []))
        #expect(focus.presses == 1 && focus.didPress(area))
        #expect(!focus.didPress(update))

        waiting = false
        #expect(controller.handleLauncherKey(code: 49, modifiers: []))
        #expect(focus.cell == Cell(row: 0, column: 0))
        #expect(focus.presses == 2 && focus.didPress(area))

        enabled = false
        #expect(focus.currentCell(in: launcher.rows) == nil)
        #expect(controller.handleLauncherKey(code: 36, modifiers: []))
        #expect(focus.presses == 2 && !focus.fromKeys)
        #expect(!controller.handleLauncherKey(code: 49, modifiers: []))
    }

    @Test func aDisappearingToolCannotHandSpaceToAnotherWithTheSameTitle() {
        var hidden = false
        let replay = Entry(title: "Save", shortcut: .saveReplay, isHidden: { hidden }) {}
        let replacement = Entry(title: "Save", shortcut: .pickColor) {}
        let launcher = model([], tools: [replay, replacement])
        let focus = LauncherHighlight()
        focus.move(.down, in: launcher.rows, pointer: .zero)
        hidden = true
        #expect(focus.currentCell(in: launcher.rows) == nil)
        #expect(focus.press(in: launcher.rows))
        #expect(focus.presses == 0 && !focus.didPress(replacement))
        focus.move(.down, in: launcher.rows, pointer: .zero)
        #expect(focus.press(in: launcher.rows))
        #expect(focus.presses == 1 && focus.didPress(replacement))
    }

    @Test(arguments: [MenuBarStyle.cards, .compactList])
    func aRunningTimerOffersStopAndCannotHideOrActivateTheIdleCommand(_ style: MenuBarStyle) throws {
        var running = false
        let timer = Entry(title: "Timer", shortcut: .selfTimer, isActiveStatus: { running }) { running.toggle() }
        var launcher = model([timer])
        launcher.style = style
        let focus = LauncherHighlight()
        focus.move(.down, in: launcher.rows, pointer: .zero)
        #expect(timer.isCustomizableInMenuBar)
        timer.perform()
        #expect(launcher.captureTiles.isEmpty)
        let stop = try #require(launcher.activeEntries.first)
        #expect(!stop.isCustomizableInMenuBar)
        #expect(focus.currentCell(in: launcher.rows) == nil)
        #expect(focus.press(in: launcher.rows))
        #expect(focus.presses == 0)
        stop.perform()
        #expect(launcher.captureTiles.map(\.shortcut) == [.selfTimer])

        launcher.tileLayout.hidden = [timer.customizationID]
        timer.perform()
        #expect(launcher.activeEntries.count == 1)
        timer.perform()
        #expect(launcher.captureTiles.isEmpty)
    }

    @Test func aStaleStopClickCannotStartANewSession() throws {
        var running = true
        var actions = 0
        let toggle = Entry(title: "Record Screen", shortcut: .recordScreen,
                           currentTitle: { running ? "Stop Recording" : "Record Screen" },
                           isActiveStatus: { running }, immediate: true) { actions += 1 }
        let launcher = model([toggle])
        let stop = try #require(launcher.activeEntries.first)
        let target = StatusItemMenuTarget()
        let menuStop = target.item(for: stop)
        #expect(target.validateMenuItem(menuStop))
        running = false
        #expect(!target.validateMenuItem(menuStop))
        stop.invokeFromMenu()
        #expect(actions == 0)
        let start = try #require(launcher.captureTiles.first)
        running = true
        start.invokeFromMenu()
        #expect(actions == 0)
        launcher.activeEntries.first?.invokeFromMenu()
        #expect(actions == 1)
    }

    @Test(arguments: [CaptureShortcut.selfTimer, .scrollingCapture])
    func replacementCaptureInvalidatesThePreviousStop(_ shortcut: CaptureShortcut) throws {
        var request = UUID()
        var actions = 0
        let toggle = Entry(title: "Stop", shortcut: shortcut, isActiveStatus: { true },
                           activeRequestID: { request }, immediate: true) { actions += 1 }
        let launcher = model([toggle])
        let stop = try #require(launcher.activeEntries.first)
        let target = StatusItemMenuTarget()
        let menuStop = target.item(for: stop)
        let focus = LauncherHighlight()
        focus.move(.down, in: launcher.rows, pointer: .zero)
        #expect(target.validateMenuItem(menuStop))

        request = UUID()
        #expect(!target.validateMenuItem(menuStop))
        stop.invokeFromMenu()
        #expect(focus.currentCell(in: launcher.rows) == nil)
        #expect(focus.press(in: launcher.rows, perform: { $0.invokeFromMenu() }))
        #expect(actions == 0)
        launcher.activeEntries.first?.invokeFromMenu()
        #expect(actions == 1)
    }

    @Test func editingCaptureOrderPreservesPromotedAndUnavailableTools() {
        var active = true
        let captures = [
            Entry(title: "Area", shortcut: .captureArea) {},
            Entry(title: "Window", shortcut: .captureWindow) {},
        ]
        let tools = [
            Entry(title: "Color", shortcut: .pickColor) {},
            Entry(title: "Live Translate", shortcut: .liveTranslate, isActiveStatus: { active }) {},
            Entry(title: "Quick Save Replay", shortcut: .saveReplay, isHidden: { active }) {},
        ]
        let controller = StatusItemController(
            captureEntries: captures, toolEntries: tools, openSettings: {}, editShortcut: { _ in }, quit: {}
        )
        let choices = controller.launcherTileChoices()
        var launcher = model(captures, tools: tools)
        launcher.tileLayout.order = ["liveTranslate", "saveReplay", "pickColor"]
        #expect(launcher.toolTiles.map(\.shortcut) == [.pickColor])
        #expect(launcher.activeEntries.map(\.shortcut) == [.liveTranslate])
        let orderedTools = launcher.tileLayout.arranged(choices.tools, includingHidden: true, id: \.id)
        launcher.tileLayout.reorder(
            choices.capture.reversed().map(\.id) + orderedTools.map(\.id),
            defaultOrder: (choices.capture + choices.tools).map(\.id)
        )
        active = false
        #expect(launcher.captureTiles.map(\.shortcut) == [.captureWindow, .captureArea])
        #expect(launcher.toolTiles.map(\.shortcut) == [.liveTranslate, .saveReplay, .pickColor])
    }

    @Test(arguments: [MenuBarStyle.cards, .compactList])
    func partialRowsStillLeadToTheFooterWhenAppIsHidden(_ style: MenuBarStyle) {
        let captures = CaptureLauncherModel.captureShortcuts.prefix(5).map { Entry(title: $0.rawValue, shortcut: $0) {} }
        var launcher = model(captures)
        launcher.style = style
        launcher.sectionLayout.hidden = [MenuBarSection.app.rawValue]
        let layout = launcher.layout
        #expect(layout.slices.last?.firstRow == (style == .cards ? 2 : 5))
        #expect(layout.rows.last?.entries.first?.keyEquivalent == "q")
    }

    @Test(arguments: [false, true])
    func recordingMenuLetsYouUseAppCommandsWithoutStopping(paused: Bool) throws {
        _ = NSApplication.shared
        var captures = 0
        var stops = 0
        let entry = Entry(title: "Fixture area", shortcut: .captureArea, immediate: true) { captures += 1 }
        let controller = StatusItemController(captureEntries: [entry], openSettings: {}, editShortcut: { _ in }, quit: {})
        let controls = controller.makeRecordingMenu(actions: .init(stop: { stops += 1 }), paused: paused)
        let menu = try #require(controls.items.compactMap(\.submenu).first)
        let command = try #require(menu.items.first { $0.title == entry.title })
        let action = try #require(command.action)
        #expect(NSApplication.shared.sendAction(action, to: command.target, from: command))
        #expect(captures == 1 && stops == 0)
        #expect(menu.items.contains { $0.keyEquivalent == "," })
    }

    @Test func timerClickHonorsThePreferenceAndKeepsControlsReachable() throws {
        _ = NSApplication.shared
        let controller = StatusItemController(captureEntries: [], openSettings: {}, editShortcut: { _ in }, quit: {})
        defer { controller.endRecording(); controller.setVisible(false) }
        var opens = false
        controller.recordingTimerOpensMenu = { opens }
        for paused in [false, true] {
            for enabled in [false, true] {
                opens = enabled
                controller.showRecording(elapsed: "0:12", paused: paused, stop: { Issue.record("Unexpected Stop") })
                #expect(controller.recordingClick(right: true, modifiers: []) == .controls)
                #expect(controller.recordingClick(right: false, modifiers: .control) == .controls)
                #expect(controller.recordingClick(right: false, modifiers: .option) == .launcher)
                let expected: StatusItemController.RecordingClick = enabled ? .launcher : (paused ? .controls : .stop)
                #expect(controller.recordingClick(right: false, modifiers: []) == expected)
                if enabled {
                    let button = try #require(controller.statusBarButton)
                    #expect(button.accessibilityLabel()?.contains("OhMyShot") == true)
                    #expect(button.accessibilityLabel()?.contains("0:12") == true)
                }
            }
        }
    }

    @Test func recordingWithHiddenControlsCanReportTheActualAudioSource() throws {
        let controller = StatusItemController(captureEntries: [], openSettings: {}, editShortcut: { _ in }, quit: {})
        let menu = controller.makeRecordingMenu(actions: .init(audioStatus: "Computer audio only", stop: {}), paused: false)
        let source = try #require(menu.items.first)
        #expect(source.title == "Computer audio only" && source.action == nil)
        #expect(menu.items.last?.action != nil)
    }

    @Test func recordingMenuSeparatesOnlyTheGroupsPresent() {
        let controller = StatusItemController(captureEntries: [], openSettings: {}, editShortcut: { _ in }, quit: {})
        func separators(_ actions: StatusItemController.RecordingActions) -> [Bool] {
            controller.makeRecordingMenu(actions: actions, paused: false).items.map(\.isSeparatorItem)
        }
        #expect(separators(.init(stop: {})) == [false, true, false])
        #expect(separators(.init(togglePause: {}, stop: {})) == [false, true, false, true, false])
        let all = StatusItemController.RecordingActions(
            togglePause: {}, toggleMicrophone: {}, drawOnScreen: {}, toggleCameraFill: {}, stop: {}, delete: {}
        )
        #expect(separators(all) == [false, false, false, false, true, false, true, false, true, false])
    }

    @Test func nativeMenuKeepsExactlyOneDebugSettingsAndQuitWithOrWithoutApp() {
        let controller = StatusItemController(
            captureEntries: [], appEntries: [
                .init(id: "intro", title: "Intro") {},
                .init(id: "update", title: "Check for Updates", isHidden: { true }) {},
            ],
            openSettings: {}, editShortcut: { _ in }, quit: {}, debugEntries: [.init(title: "Fixture") {}]
        )
        #expect(!controller.launcherTileChoices().app.contains { $0.id == "update" })
        controller.tileLayout = { ItemLayout(order: ["update", "intro"]) }
        #expect(controller.launcherTileChoices().app.contains { $0.id == "update" })
        for hideApp in [true, false] {
            controller.sectionLayout = { ItemLayout(hidden: hideApp ? ["app"] : []) }
            let items = controller.makeMenu().items
            #expect(items.filter { $0.keyEquivalent == "q" }.count == 1)
            #expect(items.filter { $0.keyEquivalent == "," }.count == 1)
            #expect(items.filter { $0.submenu != nil }.count == 1)
            #expect(items.contains { $0.title == "Intro" } == !hideApp)
            #expect(!items.contains { $0.title == "Check for Updates" })
        }
    }

    @Test func shortcutConflictsRequireAnExplicitOverrideBeforeReassignment() throws {
        let copy = KeyboardShortcuts.Shortcut(.c, modifiers: .command)
        let original = KeyboardShortcuts.Shortcut(.k, modifiers: [.control, .option])
        let menu = NSMenu()
        let equivalent = try #require(copy.nsMenuItemKeyEquivalent)
        menu.addItem(withTitle: "Copy", action: nil, keyEquivalent: equivalent).keyEquivalentModifierMask = .command
        var prompts: [String] = []
        var response = NSApplication.ModalResponse.alertFirstButtonReturn
        let check = ShortcutConflictCheck { alert in
            prompts.append(alert.messageText)
            #expect(alert.buttons.count == 2)
            #expect(alert.buttons.first?.keyEquivalent == "\u{1b}")
            return response
        }
        #expect(!check.allows(copy, current: original, in: menu, takenBySystem: false))
        #expect(prompts.count == 1 && prompts.first?.contains("Copy") == true)
        #expect(check.allows(copy, current: copy, in: menu, takenBySystem: false))
        #expect(prompts.count == 1)
        #expect(!check.allows(copy, current: copy, in: menu, takenBySystem: true))
        #expect(prompts.count == 2)
        response = .alertSecondButtonReturn
        #expect(check.allows(copy, current: original, in: menu, takenBySystem: true))
        #expect(prompts.count == 4)
    }
}
