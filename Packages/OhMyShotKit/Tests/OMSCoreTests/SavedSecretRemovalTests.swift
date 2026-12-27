import Foundation
import Synchronization
import Testing
@testable import OMSCore

@MainActor
struct SavedSecretRemovalTests {
    private final class Secrets: SecretStore {
        let base = InMemorySecretStore()
        let reads = Mutex<[UUID: Int]>([:])
        let blocked = Mutex<Set<String>>([])

        func secret(_ field: String, of id: UUID) -> String? {
            reads.withLock { $0[id, default: 0] += 1 }
            return base.secret(field, of: id)
        }

        func setSecret(_ value: String, field: String, of id: UUID) throws {
            try base.setSecret(value, field: field, of: id)
        }

        func removeSecret(_ field: String, of id: UUID) {
            if !blocked.withLock({ $0.contains(field) }) { base.removeSecret(field, of: id) }
        }
    }

    @Test func backfillReadsEachSavedModelOnceIncludingTheActiveOne() throws {
        let suite = "CloudKeyBackfill-\(UUID())", secrets = Secrets()
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let original = CloudModelStore(defaults: defaults, secrets: secrets.base)
        original.choose(.anthropic)
        let inactive = try #require(original.model)
        try original.setKey("inactive")
        original.choose(.qwen)
        let active = try #require(original.model)
        try original.setKey("active")
        defaults.removeObject(forKey: "cloudModelsWithKey")

        let migrated = CloudModelStore(defaults: defaults, secrets: secrets)
        #expect(migrated.hasKey && migrated.usableModel == active)
        #expect(migrated.configuredModels == [inactive, active])
        #expect(defaults.stringArray(forKey: "cloudModelsWithKey") == [inactive.id.uuidString, active.id.uuidString].sorted())
        #expect(secrets.reads.withLock { $0 } == [inactive.id: 1, active.id: 1])
    }

    @Test func backfillNeverUsesAKeyFromAnotherOriginWithTheSameModelID() throws {
        let suite = "CloudKeyOrigin-\(UUID())", secrets = InMemorySecretStore()
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let old = CloudModel.Preset.anthropic.makeModel()
        var active = CloudModel.Preset.qwen.makeModel()
        active.id = old.id
        defaults.set(try JSONEncoder().encode(active), forKey: "cloudModel")
        defaults.set(try JSONEncoder().encode(["anthropic": old]), forKey: "cloudModelsByPreset")
        try secrets.setSecret("old", field: try #require(CloudModelStore.keyField(for: old)), of: old.id)

        let store = CloudModelStore(defaults: defaults, secrets: secrets)
        #expect(!store.hasKey && store.usableModel == nil)
        #expect(!store.hasSavedKey(active))
        #expect(defaults.stringArray(forKey: "cloudModelsWithKey") == [])
    }

    @Test func aRefusedClearKeepsEveryKeyVisibleUntilRetrySucceeds() throws {
        let suite = "CloudRemoval-\(UUID())", secrets = Secrets()
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = CloudModelStore(defaults: defaults, secrets: secrets)
        store.choose(.anthropic)
        try store.setKey("reading")
        try store.setKey("pair", for: .lara)
        try store.setDeepLKey("free:fx")
        let active = try #require(store.model)
        let lara = try #require(store.savedModel(.lara))
        let deepL = try #require(store.deepLModel)
        let saved = defaults.stringArray(forKey: "cloudModelsWithKey")
        let fields = [active, lara, deepL].compactMap(CloudModelStore.keyField(for:))
        secrets.blocked.withLock { $0 = Set(fields) }
        #expect(!store.clearKey())
        #expect(!store.clearKey(for: .lara))
        #expect(!store.clearDeepLKey())
        #expect(store.hasKey && store.hasSavedKey(lara) && store.hasDeepLKey)
        #expect(store.usableModel == active && secrets.base.count == 3)
        #expect(defaults.stringArray(forKey: "cloudModelsWithKey") == saved)
        let reopened = CloudModelStore(defaults: defaults, secrets: secrets)
        #expect(reopened.configuredModels == [active, deepL, lara])

        // A legacy account that cannot be removed must not leave the scoped key inaccessible to Clear.
        try secrets.setSecret("legacy", field: CloudModelStore.keyField, of: active.id)
        secrets.blocked.withLock { $0 = [CloudModelStore.keyField] }
        #expect(!reopened.clearKey())
        #expect(reopened.hasKey && secrets.base.count == 4)
        secrets.blocked.withLock { $0.removeAll() }
        #expect(reopened.clearKey())
        #expect(reopened.clearKey(for: .lara))
        secrets.base.removeSecret(try #require(CloudModelStore.keyField(for: deepL)), of: deepL.id)
        #expect(reopened.clearDeepLKey())
        #expect(!reopened.hasKey && !reopened.hasSavedKey(lara) && !reopened.hasDeepLKey)
        #expect(secrets.base.count == 0 && reopened.configuredModels.isEmpty)
        #expect(defaults.stringArray(forKey: "cloudModelsWithKey") == [])
    }

    enum Position: CaseIterable { case only, primary, secondary }

    @Test(arguments: Position.allCases)
    func partialRemovalKeepsTheDestinationAndDefaultUntilRetry(_ position: Position) throws {
        let suite = "DestinationRemoval-\(UUID())", secrets = Secrets()
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = UploadDestinationStore(defaults: defaults, secrets: secrets)
        let endpoint = try #require(URL(string: "https://storage.invalid"))
        let target = UploadDestination(name: "Target", configuration: .s3(.init(endpoint: endpoint, bucket: "one")))
        let other = UploadDestination(name: "Other", configuration: .s3(.init(endpoint: endpoint, bucket: "two")))
        try store.save(target, secrets: [SecretField.s3AccessKeyID: "fixture", SecretField.s3SecretAccessKey: "fixture"])
        if position != .only { try store.save(other) }
        if position == .secondary { store.setDefault(id: other.id) }
        let before = defaults.data(forKey: "uploadDestinations")
        let originalDefault = store.defaultDestinationID
        secrets.blocked.withLock { $0 = [SecretField.s3SecretAccessKey] }
        #expect(!store.remove(id: target.id))
        #expect(store.destination(id: target.id) == target && store.defaultDestinationID == originalDefault)
        #expect(defaults.data(forKey: "uploadDestinations") == before)
        #expect(!store.hasSecret(SecretField.s3AccessKeyID, of: target))
        #expect(store.hasSecret(SecretField.s3SecretAccessKey, of: target))

        let reopened = UploadDestinationStore(defaults: defaults, secrets: secrets)
        #expect(reopened.destination(id: target.id) == target && reopened.defaultDestinationID == originalDefault)
        secrets.blocked.withLock { $0.removeAll() }
        #expect(reopened.remove(id: target.id))
        #expect(reopened.defaultDestination == (position == .only ? nil : other))
        #expect(reopened.destination(id: target.id) == nil && secrets.base.count == 0)
        #expect(reopened.remove(id: target.id))
    }
}
