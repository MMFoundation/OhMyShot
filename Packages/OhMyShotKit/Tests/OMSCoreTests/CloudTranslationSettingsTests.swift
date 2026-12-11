import Foundation
import Testing
@testable import OMSCore

/// Settings › Text › Cloud translation: which models it offers, the choice kept in the settings, and the model a choice
/// still finds.
@MainActor
struct CloudTranslationSettingsTests {
    @Test func deepLIsSetUpApartFromCloudReadingAtItsKeysAddress() throws {
        let suite = "OMSCoreTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let secrets = InMemorySecretStore()
        let store = CloudModelStore(defaults: defaults, secrets: secrets)
        store.choose(.anthropic)
        let reading = try #require(store.model)

        // A Free key goes to the Free API, and cloud reading stays as it was.
        try store.setDeepLKey("free:fx")
        let free = try #require(store.deepLModel)
        #expect(free.endpoint?.absoluteString == "https://api-free.deepl.com/v2/translate")
        #expect(store.model == reading)
        #expect(store.model(chosen: CloudModel.Choice(free)) == free)

        // A Pro key moves DeepL to the Pro API: the Free key goes, and so does a choice made of the Free API.
        try store.setDeepLKey("pro")
        let pro = try #require(store.deepLModel)
        #expect(pro.id == free.id)
        #expect(pro.endpoint?.absoluteString == "https://api.deepl.com/v2/translate")
        #expect(store.model(chosen: CloudModel.Choice(free)) == nil)
        #expect(secrets.secret(try #require(CloudModelStore.keyField(for: free)), of: free.id) == nil)

        let reloaded = CloudModelStore(defaults: defaults, secrets: secrets)
        #expect(reloaded.model(chosen: CloudModel.Choice(pro)) == pro)
        #expect(reloaded.hasDeepLKey)
        reloaded.clearDeepLKey()
        #expect(!reloaded.hasDeepLKey)
        #expect(reloaded.model(chosen: CloudModel.Choice(pro)) == nil)
        #expect(secrets.secret(try #require(CloudModelStore.keyField(for: pro)), of: pro.id) == nil)
    }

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

    @Test func laraIsSetUpApartFromCloudReadingWithItsAccessKey() throws {
        let suite = "OMSCoreTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let secrets = InMemorySecretStore()
        let store = CloudModelStore(defaults: defaults, secrets: secrets)
        store.choose(.anthropic)
        let reading = try #require(store.model)

        // Chosen before its key is kept, Lara is kept too, but translates nothing yet.
        let lara = store.prepare(.lara)
        #expect(store.prepare(.lara) == lara)
        #expect(store.savedModel(.lara) == lara)
        #expect(!store.hasSavedKey(lara))
        #expect(store.model(chosen: CloudModel.Choice(lara)) == nil)

        // Its key, an ID and a secret, is one Keychain item; cloud reading stays as it was, and spaces keep the key.
        let key = LaraAccessKey(id: "AK-TEST", secret: "lara-secret").stored
        try store.setKey(key, for: .lara)
        try store.setKey("  ", for: .lara)
        let field = try #require(CloudModelStore.keyField(for: lara))
        #expect(secrets.secret(field, of: lara.id) == key)
        #expect(store.hasSavedKey(lara))
        #expect(store.model == reading && !store.hasKey)
        #expect(store.configuredModels == [lara])
        #expect(store.model(chosen: CloudModel.Choice(lara)) == lara)

        // It is kept across a relaunch, until Clear removes its key.
        let relaunched = CloudModelStore(defaults: defaults, secrets: secrets)
        #expect(relaunched.model(chosen: CloudModel.Choice(lara)) == lara)
        relaunched.clearKey(for: .lara)
        #expect(!relaunched.hasSavedKey(lara))
        #expect(relaunched.configuredModels.isEmpty)
        #expect(secrets.secret(field, of: lara.id) == nil)
    }

    @Test func aModelChosenBeforeItIsSetUpIsFoundOnceItIs() throws {
        let suite = "OMSCoreTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = CloudModelStore(defaults: defaults, secrets: InMemorySecretStore())

        // LM Studio, chosen for translating before Cloud reading set it up: kept, but not found yet.
        let choice = try #require(CloudModel.Choice(store.prepare(.lmStudio)))
        #expect(store.model == nil)
        #expect(store.model(chosen: choice) == nil)

        // Set up under Cloud reading, it is the model chosen, and it goes on translating once Cloud reading is off.
        store.choose(.lmStudio)
        var lmStudio = try #require(store.model)
        #expect(lmStudio.id == choice.id)
        lmStudio.model = "qwen3-8b"
        store.update(lmStudio)
        #expect(store.model(chosen: choice) == lmStudio)
        store.choose(nil)
        #expect(store.model(chosen: choice) == lmStudio)
    }
}
