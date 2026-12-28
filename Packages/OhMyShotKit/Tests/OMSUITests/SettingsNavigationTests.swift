import AppKit
import Foundation
import OMSCore
import SwiftUI
import Testing
@testable import OMSUI

@MainActor
struct SettingsNavigationTests {
    @Test func everyPaneHasOneHomeAndKeepsItsURL() {
        let tabs = SettingsCategory.allCases.flatMap(\.tabs)
        #expect(Set(tabs) == Set(SettingsTab.allCases))
        #expect(tabs.count == SettingsTab.allCases.count)
        #expect(tabs.first == .general && tabs.last == .about)
        #expect(Set(tabs.map(\.paneTitle)).count == tabs.count)
        for tab in tabs {
            #expect(SettingsTab(urlTab: tab.rawValue) == tab)
            #expect(SettingsTab.found(tab.title).contains { $0.tab == tab })
            #expect(SettingsTab.found(tab.paneTitle).contains { $0.tab == tab })
        }
    }

    @Test func searchGoesToTheChosenMatchAndCanRepeatIt() throws {
        let nav = SettingsNavigator()
        nav.query = "record"
        let group = try #require(SettingsTab.found(nav.query).first { $0.tab == .recording })
        #expect(group.hits.count >= 2)
        #expect(Set(group.hits.map(\.id)).count == group.hits.count)
        nav.openFirstResult()
        #expect(nav.tab == .recording)
        #expect(nav.target.request?.destination == group.hits.first?.id)
        let second = SettingsDestination(tab: group.tab, anchor: group.hits[1].id)
        nav.open(second)
        let first = try #require(nav.target.request)
        #expect(first.destination == second.anchor && nav.selection == second)
        nav.open(second)
        nav.target.clear(first)
        #expect(nav.target.request?.destination == second.anchor && nav.target.request?.id != first.id)
        nav.goBack()
        #expect(nav.tab == .general && nav.target.request == nil && nav.selection == nil)
        nav.goForward()
        #expect(nav.tab == .recording)
        nav.query = "  \n "
        #expect(SettingsTab.found(nav.query).isEmpty)
        nav.openFirstResult()
        #expect(nav.tab == .recording && nav.target.request == nil)
    }

    @Test func controlAliasesAndPanePathsKeepTheirRealDestinations() {
        #expect(SettingsTab.general.row(matching: "save location") == "Save to")
        #expect(SettingsTab.general.row(matching: "General › Save to") == "Save to")
        #expect(SettingsTab.recording.row(matching: " Recording fps ") == "Frame rate")
        #expect(SettingsTab.recording.row(matching: "Recording & Replay › Frame rate") == "Frame rate")
        #expect(SettingsTab.capture.row(matching: "Capture Setup › Snap to windows") == "Selecting")
        #expect(SettingsTab.capture.row(matching: "mouse") == "On Screen")
        #expect(SettingsTab.capture.row(matching: "last area") == "Previous Selection")
        #expect(SettingsTab.capture.row(matching: "aspect ratio") == "Selecting")
        #expect(SettingsTab.found("screen recorder").first?.tab == .recording)
        #expect(SettingsTab.recording.matches("fileless-gibberish") == nil)
        #expect(SettingsTab.general.row(matching: "General › Updates", hiding: ["Updates"]) == nil)
    }

    @Test func copiedHelpPathsResolveOnlyInsideTheirNamedParent() {
        let nav = SettingsNavigator()
        nav.query = "Settings › Capture Setup › Mark Up › Close after Copy or Save"
        nav.openFirstResult()
        #expect(nav.tab == .capture && nav.target.request?.destination == .row("Mark Up"))
        #expect(SettingsTab.capture.row(matching: "Capture › Mark Up › Keep tools in hand") == "Mark Up")
        #expect(SettingsTab.capture.row(matching: "Settings… › Capture Setup › Mark Up › Close after Copy or Save") == "Mark Up")
        #expect(SettingsTab.capture.row(matching: "「Settings」›「Capture Setup」›「Selecting」›「Shift keeps」") == "Selecting")
        #expect(SettingsTab.capture.row(matching: "Settings › Capture Setup › All-In-One › Go straight to Mark Up") == "All-In-One")
        #expect(SettingsTab.capture.row(matching: "Settings › Capture Setup › Mark Up") == "Mark Up")
        #expect(SettingsTab.capture.row(matching: "Settings › Capture Setup › All-In-One") == "All-In-One")
        #expect(SettingsTab.capture.row(matching: "Settings › Capture Setup › All-In-One", hiding: ["Customize Toolbar…"]) == nil)
        #expect(SettingsTab.recording.row(matching: "Settings › Recording & Replay › Save") == "After recording")
        #expect(SettingsTab.found("Settings › Capture Setup › Windows › Close after Copy or Save").isEmpty)
        #expect(SettingsTab.found("Settings › Capture Setup › Mark Up › Voice Isolation").isEmpty)
        #expect(SettingsTab.found("Capture Setup › Mark Up › ").isEmpty)
        #expect(SettingsTab.recording.row(matching: "Recording & Replay › Audio › Voice Isolation") == "Audio")
    }

    @Test func sectionSearchWorksBeforeOpeningThePaneAndRespectsAvailability() {
        let nav = SettingsNavigator()
        nav.query = "Settings › Recording & Replay › Video Quality"
        nav.openFirstResult()
        #expect(nav.tab == .recording)
        #expect(nav.target.request?.destination == .section("Video Quality"))
        #expect(SettingsTab.general.anchor(matching: "Files & History") == .section("Files & History"))
        #expect(SettingsTab.recording.anchor(matching: "Instant Replay") == .row("Instant Replay"))
        #expect(SettingsTab.text.anchor(matching: "Cloud Services") == nil)
        #expect(SettingsTab.text.anchor(matching: "Cloud Services", hiding: ["Model packs"]) == .section("Cloud Services"))
        #expect(SettingsTab.text.anchor(matching: "Models & Formulas", hiding: ["Model packs"]) == nil)
        #expect(SettingsTab.text.anchor(matching: "Cloud Services", hiding: ["Cloud reading", "Model packs"]) == nil)
        #expect(SettingsTab.sharing.anchor(matching: "Upload History", hiding: ["Recent uploads"]) == nil)
        #expect(SettingsTab.general.row(matching: "Settings › General › Save to") == "Save to")
    }

    @Test func changingAvailabilityIsNotCachedWithLocalizedSearchLabels() {
        let nav = SettingsNavigator()
        nav.query = "Upload"
        let hidden: Set<String> = ["Upload"]
        nav.hiddenRows = { hidden }
        nav.openFirstResult()
        #expect(nav.tab == .sharing && nav.target.request?.row == "Destinations")
        #expect(SettingsTab.screenshots.matches("Upload", hiding: hidden) == nil)
        nav.hiddenRows = { [] }
        #expect(SettingsTab.screenshots.row(matching: "Upload", hiding: nav.hiddenRows()) == "After screenshot")
        nav.query = "hotkey"
        nav.openFirstResult()
        #expect(nav.tab == .shortcuts && nav.target.request == nil)
        nav.start(at: .general)
        #expect(nav.query.isEmpty && nav.selection == nil && !nav.canGoBack)
    }

    @Test func sectionNavigationIsScopedToTheVisiblePane() {
        let nav = SettingsNavigator()
        nav.go(to: .recording)
        nav.target.setSections(["Video Quality", "Instant Replay", "Instant Replay"], for: .recording)
        #expect(nav.target.sections[.recording] == ["Video Quality", "Instant Replay"])
        #expect(nav.target.menuSections(for: .recording).isEmpty)
        nav.target.setScrollable(true, for: .recording)
        #expect(nav.target.menuSections(for: .recording) == ["Video Quality", "Instant Replay"])
        #expect(nav.target.menuSections(for: .general).isEmpty)
        nav.query = "Replay"
        nav.jump(to: "Missing")
        #expect(nav.query == "Replay" && nav.target.request == nil)
        nav.jump(to: "Instant Replay")
        #expect(nav.query.isEmpty)
        #expect(nav.target.request(for: .recording)?.destination == .section("Instant Replay"))
        #expect(nav.target.request?.row == nil)
        #expect(nav.target.request(for: .shortcuts) == nil)
        nav.go(to: .text)
        nav.jump(to: "Instant Replay")
        #expect(nav.target.request == nil)
        nav.target.setScrollable(false, for: .recording)
        #expect(nav.target.menuSections(for: .recording).isEmpty)
    }

    @Test func jumpMenuTracksRenderedSectionsAndHiddenCapabilities() async throws {
        let id = "SettingsNavigationTests-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: id))
        defer { defaults.removePersistentDomain(forName: id) }
        let controller = SettingsWindowController(dependencies: settingsDependencies(defaults: defaults))
        let window = try #require(controller.window)
        defer { window.close() }
        let host = try #require(window.contentViewController as? NSHostingController<SettingsRootView>)
        let nav = host.rootView.navigator
        for tab in SettingsTab.allCases where tab != .about {
            nav.go(to: tab)
            var expected = SettingsSections.titles(in: tab, hiding: nav.hiddenRows())
            if tab == .shortcuts { expected = ["Custom shortcuts"] + expected + [EditorShortcutsGroup.title] }
            let laidOut = try await waitForSettingsLayout(window) {
                nav.target.sections[tab] == expected
            }
            #expect(laidOut, "Sections for \(tab): \(String(describing: nav.target.sections[tab]))")
        }
        #expect(nav.target.sections[.recording]?.contains("Instant Replay") == true)
        #expect(nav.target.sections[.shortcuts]?.contains(EditorShortcutsGroup.title) == true)
        #expect(nav.target.sections[.text]?.contains("Models & Formulas") == false)
    }
}
