import Foundation
import Testing
@testable import OMSCore

/// Settings › Text › Cloud translation: which models it offers, the choice kept in the settings, and the model a choice
/// still finds.
@MainActor
struct CloudTranslationSettingsTests {
    @Test func theChoiceIsOffByDefaultKeptAndPutBackByAReset() throws {
        let suite = "OMSCoreTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        #expect(settings.translationModel == nil)
        let choice = CloudModel.Choice(id: UUID(), origin: "https://api.anthropic.com:443")
        settings.translationModel = choice
        #expect(SettingsStore(defaults: defaults).translationModel == choice)

        settings.resetToDefaults()
        #expect(settings.translationModel == nil)
        #expect(SettingsStore(defaults: defaults).translationModel == nil)
    }

    @Test func modelsSetUpWithTheirKeysAreOfferedWithoutAskingTheKeychainAgain() throws {
        let suite = "OMSCoreTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let secrets = InMemorySecretStore()
        let store = CloudModelStore(defaults: defaults, secrets: secrets)
        #expect(store.configuredModels.isEmpty)

        // Claude is filled in as its service documents it, but has no key yet.
        store.choose(.anthropic)
        #expect(store.configuredModels.isEmpty)
        try store.setKey("sk-ant")
        let claude = try #require(store.model)
        #expect(store.configuredModels == [claude])

        // Ollama on this Mac needs no key, only a model's name; Claude stays offered once switched away from.
        store.choose(.ollama)
        #expect(store.configuredModels == [claude])
        var ollama = try #require(store.model)
        ollama.model = "qwen3"
        store.update(ollama)
        #expect(store.configuredModels.map(\.id) == [claude.id, ollama.id])

        // Claude's key was stored, so after a relaunch it is offered without the Keychain being asked for it.
        let relaunched = CloudModelStore(defaults: defaults, secrets: secrets)
        #expect(relaunched.configuredModels.map(\.id) == [claude.id, ollama.id])
    }

    @Test func modelsSavedWithTheirKeysBeforeKeysWereKeptAreOffered() throws {
        let suite = "OMSCoreTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let secrets = InMemorySecretStore()
        let store = CloudModelStore(defaults: defaults, secrets: secrets)
        store.choose(.anthropic)
        try store.setKey("sk-ant")
        let claude = try #require(store.model)
        store.choose(nil)
        // As saved by a version that didn't keep which models have a key.
        defaults.removeObject(forKey: "cloudModelsWithKey")

        let updated = CloudModelStore(defaults: defaults, secrets: secrets)
        #expect(updated.model == nil)
        #expect(updated.configuredModels == [claude])
        #expect(defaults.stringArray(forKey: "cloudModelsWithKey") == [claude.id.uuidString])
    }

    @Test func aChoiceFindsItsModelOnlyWhereItWasChosen() throws {
        let suite = "OMSCoreTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = CloudModelStore(defaults: defaults, secrets: InMemorySecretStore())
        store.choose(.anthropic)
        try store.setKey("sk-ant")
        let claude = try #require(store.model)
        let choice = try #require(CloudModel.Choice(claude))
        #expect(choice.origin == "https://api.anthropic.com:443")
        #expect(store.model(chosen: choice) == claude)
        #expect(store.model(chosen: nil) == nil)

        // The same model at another address, with a key there too: the text isn't sent there.
        var moved = claude
        moved.address = "https://claude.example.com"
        store.update(moved)
        try store.setKey("sk-other")
        #expect(store.configuredModels.map(\.id) == [claude.id])
        #expect(store.model(chosen: choice) == nil)

        // Back where it was chosen, it is found again, until its key is removed.
        store.update(claude)
        #expect(store.model(chosen: choice) == claude)
        store.clearKey()
        #expect(store.model(chosen: choice) == nil)
        #expect(store.configuredModels.isEmpty)
    }
}
