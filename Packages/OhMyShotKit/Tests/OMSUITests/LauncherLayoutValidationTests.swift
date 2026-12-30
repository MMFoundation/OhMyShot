import AppKit
import OMSCore
import SwiftUI
import Testing
@testable import OMSUI

@MainActor
struct LauncherLayoutValidationTests {
    private typealias Entry = StatusItemController.Entry

    private func launcher(_ entries: [Entry], style: MenuBarStyle) -> CaptureLauncherModel {
        CaptureLauncherModel(
            captureEntries: entries, toolEntries: [], imageEntries: [], historyEntries: [],
            priorityEntries: [], appEntries: [], debugEntries: [], openSettings: {}, editShortcut: { _ in }, quit: {},
            style: style
        )
    }

    @Test(arguments: [MenuBarStyle.cards, .compactList, .nativeMenu])
    func aLayoutReadsDynamicVisibilityAndPromotionOncePerCommand(_ style: MenuBarStyle) {
        var visibility = 0
        var promotion = 0
        var running = false
        let entries: [Entry] = [
            Entry(title: "Area", shortcut: .captureArea, isHidden: { visibility += 1; return false },
                  isActiveStatus: { promotion += 1; return false }) {},
            Entry(title: "Translate", shortcut: .liveTranslate, isHidden: { visibility += 1; return false },
                  isActiveStatus: { promotion += 1; return running }) {},
            Entry(id: "liveProduction", title: "Studio", isHidden: { visibility += 1; return false },
                  isActiveStatus: { promotion += 1; return running }) {},
            Entry(title: "Unavailable", isHidden: { visibility += 1; return true },
                  isActiveStatus: { promotion += 1; return true }) {},
        ]
        let model = launcher(entries, style: style)
        let controller = StatusItemController(captureEntries: entries, openSettings: {}, editShortcut: { _ in }, quit: {})
        for phase in [false, true, false] {
            running = phase
            visibility = 0
            promotion = 0
            let names = style == .nativeMenu
                ? controller.makeMenu().items.map(\.title)
                : model.rows.flatMap { $0.entries.map(\.title) }
            #expect(visibility == 4 && promotion == 3)
            #expect(names.filter { ["Area", "Translate", "Studio", "Unavailable"].contains($0) }
                    == (phase ? ["Translate", "Studio", "Area"] : ["Area", "Translate", "Studio"]))
        }
    }

    @Test func streamStatusIsSecondaryAndTheNativeStopRouteRevalidates() throws {
        _ = NSApplication.shared
        var status: String? = "Preparing…"
        var stops = 0
        var canStop = true
        let studio = Entry(id: "liveProduction", title: "Live Production…", currentDetail: { status },
                           isActiveStatus: { status != nil }) {}
        let stop = Entry(title: "Stop Streaming", isEnabled: { canStop },
                         currentTitle: { status == "Preparing…" ? "Cancel Stream Start" : "Stop Streaming" },
                         isHidden: { status == nil }, isActiveStatus: { status != nil }, immediate: true) { stops += 1 }
        let controller = StatusItemController(
            captureEntries: [studio, stop], openSettings: {}, editShortcut: { _ in }, quit: {}
        )
        controller.sectionLayout = { ItemLayout(hidden: ["more"]) }
        controller.tileLayout = { ItemLayout(hidden: ["liveProduction"]) }
        let menu = controller.makeMenu()
        let route = try #require(menu.items.first)
        let target = try #require(route.target as? StatusItemMenuTarget)
        #expect(route.title == studio.title && route.subtitle == status)
        let action = try #require(menu.items.dropFirst().first)
        #expect(action.title == "Cancel Stream Start")
        #expect(controller.launcherTileChoices().more.map(\.id) == ["liveProduction"])
        status = "Recovering…"
        #expect(target.validateMenuItem(route))
        #expect(route.title == studio.title && route.subtitle == status)
        #expect(target.validateMenuItem(action))
        #expect(action.title == "Stop Streaming")
        let selector = try #require(action.action)
        #expect(NSApplication.shared.sendAction(selector, to: action.target, from: action))
        #expect(stops == 1)
        canStop = false
        #expect(NSApplication.shared.sendAction(selector, to: action.target, from: action))
        #expect(stops == 1)
        canStop = true
        status = nil
        #expect(NSApplication.shared.sendAction(selector, to: action.target, from: action))
        #expect(stops == 1)
        #expect(target.validateMenuItem(route))
        #expect(route.subtitle == nil)
        #expect(!controller.makeMenu().items.contains { $0.title == studio.title })
    }

    @Test func recordingMenuReturnsToTheDeskAndKeepsBothStopsSeparate() throws {
        _ = NSApplication.shared
        var status: String? = "Preparing…"
        var opened = 0
        var streamStops = 0
        var movieStops = 0
        let studio = Entry(id: "liveProduction", title: "Production", currentDetail: { status },
                           isActiveStatus: { status != nil }, immediate: true) { opened += 1 }
        let stop = Entry(title: "Stop Streaming", currentTitle: { status == "Preparing…" ? "Cancel" : "Stop Streaming" },
                         isHidden: { status == nil || status == "Stopping…" }, immediate: true) { streamStops += 1 }
        let controller = StatusItemController(
            captureEntries: [studio, stop], openSettings: {}, editShortcut: { _ in }, quit: {}
        )
        controller.streamControl = stop
        let actions = StatusItemController.RecordingActions(stop: { movieStops += 1 })
        func commands() -> [NSMenuItem] {
            controller.makeRecordingMenu(actions: actions, paused: false).items.filter { !$0.isSeparatorItem && $0.submenu == nil }
        }
        let before = commands()
        try #require(before.count == 3)
        #expect(before.first?.title == studio.title && before.first?.subtitle == status)
        #expect(before[1].title == "Cancel")
        let route = try #require(before.first)
        let show = try #require(route.action)
        #expect(NSApplication.shared.sendAction(show, to: route.target, from: route))
        #expect(opened == 1 && movieStops == 0 && streamStops == 0)
        status = "Live"
        let live = commands()
        try #require(live.count == 3)
        let movieStopTitle = live[2].title
        #expect(live.first?.subtitle == status && live[1].title == stop.title)
        let stopAction = try #require(live[1].action)
        #expect(NSApplication.shared.sendAction(stopAction, to: live[1].target, from: live[1]))
        #expect(opened == 1 && movieStops == 0 && streamStops == 1)
        status = "Stopping…"
        #expect(commands().map(\.title) == [studio.title, movieStopTitle])
        status = nil
        #expect(commands().map(\.title) == [movieStopTitle])
    }

    @Test(arguments: [MenuBarStyle.cards, .compactList])
    func immediateReturnFollowsTheCommandAcrossInsertedAndRemovedLiveRows(_ style: MenuBarStyle) throws {
        _ = NSApplication.shared
        var active = false
        var invoked: [String] = []
        let area = Entry(title: "Area", shortcut: .captureArea, immediate: true) { invoked.append("area") }
        let studio = Entry(id: "liveProduction", title: "Studio", isActiveStatus: { active }, immediate: true) { invoked.append("desk") }
        let stop = Entry(title: "Stop", isHidden: { !active }, isActiveStatus: { active }, immediate: true) { invoked.append("stop") }
        let controller = StatusItemController(captureEntries: [area, studio, stop], openSettings: {}, editShortcut: { _ in }, quit: {})
        let model = launcher([area, studio, stop], style: style)
        controller.launcherModel = model
        func press(_ code: UInt16) throws {
            try #require(controller.handleLauncherKey(code: code, modifiers: []))
        }
        try press(125)
        active = true
        // The key arrives before the view at the new row has mounted.
        try press(36)
        #expect(invoked == ["area"])
        active = false
        try press(49)
        #expect(invoked == ["area", "area"])
        controller.launcherHighlight.clear()
        active = true
        try press(125)
        try press(125)
        try press(76)
        #expect(invoked == ["area", "area", "stop"])
        let previous = controller.launcherHighlight.presses
        active = false
        try press(36)
        active = true
        #expect(!controller.launcherHighlight.consumeMenuPress(previous, for: stop))
        #expect(invoked == ["area", "area", "stop"])
    }

    @Test func onlyTheMatchingSubmenuCanConsumeAKeyAndOnlyOnce() throws {
        let menu = Entry(id: "pins", title: "Pins") { [] }
        let other = Entry(id: "other", title: "Pins") { [] }
        let model = launcher([menu, other], style: .cards)
        let focus = LauncherHighlight()
        focus.move(.down, in: model.rows, pointer: .zero)
        var directActions = 0
        try #require(focus.press(in: model.rows) { _ in directActions += 1 })
        let request = focus.presses
        #expect(directActions == 0)
        #expect(!focus.consumeMenuPress(request, for: other))
        #expect(focus.consumeMenuPress(request, for: menu))
        #expect(!focus.consumeMenuPress(request, for: menu))
        try #require(focus.press(in: model.rows))
        #expect(!focus.consumeMenuPress(request, for: menu))
        focus.cancelMenuPress(request)
        #expect(focus.consumeMenuPress(focus.presses, for: menu))
        try #require(focus.press(in: model.rows))
        focus.cancelMenuPress(focus.presses)
        #expect(!focus.consumeMenuPress(focus.presses, for: menu))
        #expect(focus.fromKeys)
    }

    @Test(arguments: [MenuBarStyle.cards, .compactList])
    func statusChangesKeepTheSelectedCommandAndFitLongTranslations(_ style: MenuBarStyle) {
        _ = NSApplication.shared
        var state: String? = "Live"
        let studio = Entry(id: "liveProduction", title: "Ouvrir la régie de production en direct…",
                           systemImage: "video.badge.waveform", currentDetail: { state }, isActiveStatus: { state != nil }) {}
        let model = launcher([studio], style: style)
        let focus = LauncherHighlight()
        focus.move(.down, in: model.rows, pointer: .zero)
        func measure() -> CGSize {
            let view = CaptureLauncherView(model: model, highlight: focus, perform: { _ in }, showMenu: { _, _ in })
            let host = NSHostingController(rootView: view)
            host.sizingOptions = [.preferredContentSize]
            host.view.layoutSubtreeIfNeeded()
            return host.preferredContentSize
        }
        let original = measure()
        #expect(original.width == (style == .cards ? 420 : 280))
        state = "En attente de la première image du flux vidéo en provenance de la caméra…"
        let wrapped = measure()
        #expect(wrapped.width == original.width && wrapped.height > original.height)
        #expect(focus.press(in: model.rows) && focus.didPress(studio))
        state = nil
        #expect(focus.press(in: model.rows))
        #expect(!focus.didPress(studio) && !focus.fromKeys)
    }
}
