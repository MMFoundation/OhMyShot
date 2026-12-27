import AppKit
import Foundation
import OMSCore
import SwiftUI
import Testing
@testable import OMSUI

/// Settings › Text's menus of cloud services: Cloud translation's, with the services that only translate, the services
/// in the cloud, and the servers on this Mac under headings of their own, and Cloud reading's, likewise.
@MainActor
struct CloudTranslationMenuTests {
    private let preferences = UITestPreferences()

    @Test func cloudReadingListsTheServersOnThisMacApartFromTheServicesInTheCloud() throws {
        let store = try store()
        #expect(CloudReadingRow.services(local: false, in: store) == [.anthropic, .gemini, .openAI, .qwen])
        #expect(CloudReadingRow.services(local: true, in: store) == [.jan, .lmStudio, .ollama, .osaurus])

        // Each goes under the heading of the address it is set up at: LM Studio served from elsewhere is in the cloud,
        // and OpenAI's protocol served on this Mac is local.
        store.choose(.lmStudio)
        var lmStudio = try #require(store.model)
        lmStudio.address = "https://models.example.com/v1"
        store.update(lmStudio)
        store.choose(.openAI)
        var openAI = try #require(store.model)
        openAI.address = "http://localhost:8080/v1"
        store.update(openAI)
        #expect(CloudReadingRow.services(local: false, in: store) == [.anthropic, .gemini, .qwen, .lmStudio])
        #expect(CloudReadingRow.services(local: true, in: store) == [.openAI, .jan, .ollama, .osaurus])
    }

    @Test func everyAIServiceIsOfferedByItsModelOnceItCanTranslate() throws {
        let store = try store()
        store.choose(.anthropic)
        try store.setKey("sk-ant")
        let offers = CloudTranslationMenu.offers(in: store)
        #expect(offers.map(\.preset) == [.anthropic, .gemini, .openAI, .qwen, .jan, .lmStudio, .ollama, .osaurus])
        #expect(offers.filter(\.model.isLocal).map(\.preset) == [.jan, .lmStudio, .ollama, .osaurus])
        let ready = Set(store.configuredModels.map(\.id))
        #expect(offers.prefix(2).map { CloudTranslationMenu.title(of: $0.model, ready: ready.contains($0.model.id)) } == ["Claude · claude-opus-5-5", "Gemini"])

        // Other is offered once it has an address, under the heading its address puts it.
        store.choose(.other)
        var other = try #require(store.model)
        other.address = "http://192.168.1.20:8080/v1"
        store.update(other)
        let last = try #require(CloudTranslationMenu.offers(in: store).last)
        #expect(last.preset == .other && last.model.isLocal)
    }

    @Test func theMenuHeadsEachKindOfService() throws {
        let store = try store()
        let menu = NSHostingMenu(rootView: Picker(selection: .constant(CloudTranslationChoice.off)) {
            CloudTranslationMenu(store: store)
        } label: {
            Text(verbatim: "Cloud translation")
        })
        menu.update()
        var sections: [(heading: String, items: [String])] = [(heading: "", items: [])]
        func read(_ items: [NSMenuItem]) {
            for item in items {
                if let submenu = item.submenu {
                    submenu.update()
                    read(submenu.items)
                } else if item.isSectionHeader {
                    sections.append((heading: item.title, items: []))
                } else if !item.isSeparatorItem {
                    sections[sections.count - 1].items.append(item.title)
                }
            }
        }
        read(menu.items)
        #expect(sections.map(\.heading) == [
            "", String(localized: "Translation Services", bundle: .module),
            String(localized: "Cloud AI", bundle: .module), String(localized: "Local AI", bundle: .module),
        ])
        #expect(sections.map(\.items) == [
            [String(localized: "Off", bundle: .module)], ["DeepL", "Lara Translate"],
            ["Claude", "Gemini", "OpenAI", "Qwen"], ["Jan", "LM Studio", "Ollama", "Osaurus"],
        ])
    }

    private func store() throws -> CloudModelStore {
        CloudModelStore(defaults: try preferences.make(), secrets: InMemorySecretStore())
    }
}
