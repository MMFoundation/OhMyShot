import Foundation
import Synchronization
import Testing
@testable import OMSCore

@MainActor
struct UploadDestinationStoreTests {
    private func makeStore(_ secrets: InMemorySecretStore = InMemorySecretStore()) throws -> (UploadDestinationStore, UserDefaults, InMemorySecretStore, () -> Void) {
        let (defaults, suite) = try makeIsolatedDefaults()
        return (UploadDestinationStore(defaults: defaults, secrets: secrets), defaults, secrets, { defaults.removePersistentDomain(forName: suite) })
    }

    private func s3(_ name: String) -> UploadDestination {
        UploadDestination(name: name, configuration: .s3(S3Settings(endpoint: URL(string: "http://127.0.0.1:9000")!, bucket: "b")))
    }

    private final class FailingSecrets: SecretStore {
        let base: InMemorySecretStore
        let failedWrites: Set<Int>
        private let writes = Mutex(0)

        init(_ base: InMemorySecretStore, failedWrites: Set<Int> = [2]) {
            self.base = base
            self.failedWrites = failedWrites
        }

        func secret(_ field: String, of id: UUID) -> String? { base.secret(field, of: id) }
        func removeSecret(_ field: String, of id: UUID) { base.removeSecret(field, of: id) }

        func setSecret(_ value: String, field: String, of id: UUID) throws {
            let count = writes.withLock { $0 += 1; return $0 }
            if failedWrites.contains(count) { throw CocoaError(.fileWriteNoPermission) }
            try base.setSecret(value, field: field, of: id)
        }
    }

    @Test(arguments: [false, true])
    func aRefusedSecondSecretLeavesBothAccountsAndTheListAsTheyWere(editing: Bool) throws {
        let (store, defaults, secrets, cleanup) = try makeStore()
        defer { cleanup() }
        let original = s3("Original")
        if editing { try store.save(original, secrets: [SecretField.s3AccessKeyID: "old-id", SecretField.s3SecretAccessKey: "old-key"]) }
        let before = defaults.data(forKey: "uploadDestinations")
        let failing = UploadDestinationStore(defaults: defaults, secrets: FailingSecrets(secrets))
        var edited = original
        edited.name = "Edited"
        let change = [SecretField.s3AccessKeyID: "new-id", SecretField.s3SecretAccessKey: "new-key"]
        #expect(throws: CocoaError.self) { try failing.save(edited, secrets: change) }
        #expect(defaults.data(forKey: "uploadDestinations") == before)
        #expect(failing.destinations == store.destinations)
        #expect(failing.defaultDestinationID == store.defaultDestinationID)
        let reopened = UploadDestinationStore(defaults: defaults, secrets: secrets)
        #expect(reopened.destinations == store.destinations)
        #expect(secrets.count == (editing ? 2 : 0))
        #expect(secrets.secret(SecretField.s3AccessKeyID, of: original.id) == (editing ? "old-id" : nil))
        #expect(secrets.secret(SecretField.s3SecretAccessKey, of: original.id) == (editing ? "old-key" : nil))
        try failing.save(edited, secrets: change)
        #expect(failing.destinations == [edited])
        #expect(secrets.secret(SecretField.s3SecretAccessKey, of: original.id) == "new-key")
    }

    @Test func aFailedRollbackIsReportedAndAnEncodingFailureNeverWritesCredentials() throws {
        let (store, defaults, secrets, cleanup) = try makeStore()
        defer { cleanup() }
        let original = s3("Original")
        try store.save(original, secrets: [SecretField.s3AccessKeyID: "old-id", SecretField.s3SecretAccessKey: "old-key"])
        let change = [SecretField.s3AccessKeyID: "new-id", SecretField.s3SecretAccessKey: "new-key"]
        var edited = original
        edited.configuration = .s3(.init(endpoint: URL(string: "https://s3.test")!, bucket: "b", presignedExpiry: .infinity))
        #expect(throws: EncodingError.self) { try store.save(edited, secrets: change) }
        #expect(secrets.secret(SecretField.s3AccessKeyID, of: original.id) == "old-id")
        #expect(secrets.secret(SecretField.s3SecretAccessKey, of: original.id) == "old-key")
        let failing = UploadDestinationStore(defaults: defaults, secrets: FailingSecrets(secrets, failedWrites: [2, 3]))
        #expect(failing.destinations == [original])
        #expect(throws: SecretRollbackError.self) { try failing.save(original, secrets: change) }
    }

    @Test func aFailedLegacyMigrationRetriesTheWholeQueryWhenSecretsBecomeAvailable() throws {
        let (_, defaults, secrets, cleanup) = try makeStore()
        defer { cleanup() }
        let legacy = UploadDestination(name: "Legacy", configuration: .customHTTP(.init(requestURL: "https://up.test?key=a&token=b")))
        let old = try JSONEncoder().encode([legacy])
        defaults.set(old, forKey: "uploadDestinations")
        let locked = UploadDestinationStore(defaults: defaults, secrets: FailingSecrets(secrets))
        #expect(locked.defaultDestinationID == legacy.id)
        #expect(secrets.count == 0)
        #expect(defaults.data(forKey: "uploadDestinations") == old)
        _ = UploadDestinationStore(defaults: defaults, secrets: secrets)
        #expect(secrets.secret(SecretField.parameter("key"), of: legacy.id) == "a")
        #expect(secrets.secret(SecretField.parameter("token"), of: legacy.id) == "b")
    }

    @Test(arguments: [false, true])
    func recoveryDoesNotSaveASecondCopyOfLegacySecrets(initiallyLocked: Bool) throws {
        let (defaults, suite) = try makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let legacy = UploadDestination(name: "Legacy", configuration: .customHTTP(.init(requestURL: "https://up.test?token=sentinel-value")))
        var rows = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode([legacy, legacy])) as? [[String: Any]])
        rows[0]["id"] = "bad-id"
        defaults.set(try JSONSerialization.data(withJSONObject: rows), forKey: "uploadDestinations")
        let secrets = InMemorySecretStore()
        let store = UploadDestinationStore(defaults: defaults, secrets: FailingSecrets(secrets, failedWrites: initiallyLocked ? [1] : []))
        try store.save(s3("Other"))
        let before = try #require(defaults.data(forKey: "uploadDestinations"))
        #expect(String(decoding: before, as: UTF8.self).contains("sentinel-value") == initiallyLocked)
        let reopened = UploadDestinationStore(defaults: defaults, secrets: secrets)
        #expect(secrets.secret(SecretField.parameter("token"), of: legacy.id) == "sentinel-value")
        #expect(reopened.remove(id: legacy.id))
        #expect(secrets.count == 0)
        let domain = try #require(defaults.persistentDomain(forName: suite))
        let backups = domain.filter { $0.key.hasPrefix("uploadDestinations.recovery.") }
        #expect(backups.count == 1)
        let backup = try #require(backups.values.first as? Data)
        let recovered = try #require(JSONSerialization.jsonObject(with: backup) as? [[String: Any]])
        #expect(recovered.first?["id"] as? String == "bad-id")
        for data in domain.values.compactMap({ $0 as? Data }) {
            #expect(!String(decoding: data, as: UTF8.self).contains("sentinel-value"))
        }
    }

    @Test func unreadableEntriesPreserveTheirOriginalArrayWithoutHidingOtherDestinations() throws {
        let suite = "OMSRecovery-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let secrets = InMemorySecretStore()
        let first = s3("First"), last = s3("Last"), added = s3("Added")
        var list = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode([first, last])) as? [[String: Any]])
        var damaged = list[0]
        damaged["id"] = "bad-id"
        list.insert(damaged, at: 1)
        let original = try JSONSerialization.data(withJSONObject: list)
        defaults.set(original, forKey: "uploadDestinations")
        defaults.set(last.id.uuidString, forKey: "uploadDefaultDestinationID")
        let store = UploadDestinationStore(defaults: defaults, secrets: secrets)
        #expect(store.destinations == [first, last])
        #expect(store.defaultDestinationID == last.id)
        #expect(defaults.data(forKey: "uploadDestinations") == original)
        try store.save(added)
        let reopened = UploadDestinationStore(defaults: defaults, secrets: secrets)
        #expect(reopened.destinations == [first, last, added])
        #expect(reopened.defaultDestinationID == last.id)
        reopened.remove(id: added.id)
        let domain = try #require(defaults.persistentDomain(forName: suite))
        let backups = domain.filter { $0.key.hasPrefix("uploadDestinations.recovery.") }
        #expect(backups.count == 1)
        #expect(backups.values.first as? Data == original)
    }

    @Test(arguments: [false, true])
    func damageCannotRedirectAutomaticUploadsToASurvivingAccount(savedSelection: Bool) throws {
        let (_, defaults, secrets, cleanup) = try makeStore()
        defer { cleanup() }
        let personal = s3("Personal"), work = s3("Work"), other = s3("Other")
        var rows = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode([personal, work])) as? [[String: Any]])
        rows[1]["configuration"] = nil
        defaults.set(try JSONSerialization.data(withJSONObject: rows), forKey: "uploadDestinations")
        if savedSelection { defaults.set(work.id.uuidString, forKey: "uploadDefaultDestinationID") }
        let store = UploadDestinationStore(defaults: defaults, secrets: secrets)
        #expect(store.defaultDestination == nil)
        #expect(store.destination(id: personal.id) == personal)
        #expect(!store.menu.hasDefault)
        try store.save(other)
        #expect(store.move(id: other.id, direction: .up))
        let reopened = UploadDestinationStore(defaults: defaults, secrets: secrets)
        #expect(reopened.defaultDestination == nil && !reopened.menu.hasDefault)
        #expect(reopened.destinations == [other, personal])
        reopened.setDefault(id: personal.id)
        #expect(UploadDestinationStore(defaults: defaults, secrets: secrets).defaultDestination == personal)
    }

    @Test func aDamagedDestinationListIsBackedUpOnlyWhenReplaced() throws {
        let suite = "OMSRecovery-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let secrets = InMemorySecretStore()
        let damaged = Data("damaged".utf8)
        defaults.set(damaged, forKey: "uploadDestinations")
        let store = UploadDestinationStore(defaults: defaults, secrets: secrets)
        #expect(store.destinations.isEmpty)
        #expect(defaults.data(forKey: "uploadDestinations") == damaged)
        let added = s3("Added")
        try store.save(added)
        #expect(UploadDestinationStore(defaults: defaults, secrets: secrets).destinations == [added])
        let domain = try #require(defaults.persistentDomain(forName: suite))
        #expect(domain.contains { $0.key.hasPrefix("uploadDestinations.recovery.") && $0.value as? Data == damaged })
    }

    @Test func duplicateLegacyParametersStayRedactedAndUnchangedUntilExplicitlyResolved() throws {
        let (_, defaults, secrets, cleanup) = try makeStore()
        defer { cleanup() }
        let legacy = UploadDestination(name: "Legacy", configuration: .customHTTP(.init(requestURL: "https://up.test?tag=first&t%61g=second")))
        let original = try JSONEncoder().encode([legacy])
        defaults.set(original, forKey: "uploadDestinations")
        let store = UploadDestinationStore(defaults: defaults, secrets: secrets)
        let redacted = try #require(store.defaultDestination)
        var draft = UploadDestinationDraft(destination: redacted, storedSecrets: [])
        #expect(draft.requestURL == "https://up.test" && draft.parameters.map(\.name) == ["tag", "tag"])
        #expect(draft.firstIssue() == "Two rows have the same name.")
        #expect(secrets.count == 0)
        #expect(throws: UploadError.self) { try store.save(legacy) }
        #expect(throws: UploadError.self) { try store.save(redacted) }
        #expect(defaults.data(forKey: "uploadDestinations") == original)
        try store.save(s3("Other"))
        let persisted = try #require(defaults.data(forKey: "uploadDestinations"))
        #expect(try JSONDecoder().decode([UploadDestination].self, from: persisted).first == legacy)
        let again = UploadDestinationStore(defaults: defaults, secrets: secrets)
        #expect(again.defaultDestination == redacted)
        draft.parameters = [.init(name: "tag", value: "chosen")]
        let built = try #require(draft.build())
        try again.save(built.destination, secrets: built.secrets)
        #expect(secrets.secret(SecretField.parameter("tag"), of: legacy.id) == "chosen")
        #expect(UploadDestinationStore(defaults: defaults, secrets: secrets).defaultDestination == built.destination)
    }

    @Test func draftDefaultsKeepTheCustomNameAndTheTwoS3AddressingStyles() {
        for kind in UploadDestinationDraft.Kind.allCases {
            let draft = UploadDestinationDraft(kind: kind)
            #expect(draft.name == (kind == .customHTTP ? "Custom server" : UploadDestinationDraft.title(for: kind)))
        }
        let compatible = UploadDestinationDraft(kind: .s3Compatible)
        #expect(compatible.usesPathStyle && compatible.region == "auto")
        #expect(!UploadDestinationDraft(kind: .amazonS3).usesPathStyle)
        let saved = UploadDestination(name: "Saved", configuration: .s3(.init(endpoint: URL(string: "https://up.test")!, bucket: "b", usesPathStyle: false)))
        #expect(!UploadDestinationDraft(destination: saved, storedSecrets: []).usesPathStyle)
    }

    @Test(arguments: CustomHTTPSettings.BodyType.allCases)
    func draftHeaderNamesAreCaseInsensitiveWhileQueryAndFormNamesAreDistinct(body: CustomHTTPSettings.BodyType) throws {
        var draft = UploadDestinationDraft(kind: .customHTTP)
        draft.bodyType = body
        draft.requestURL = "https://up.test/path?tag=first&t%61g=second&Tag=third"
        #expect(draft.firstIssue() == "The upload address has more than one value for the same query parameter.")
        #expect(draft.build() == nil)
        draft.parameters = [.init(name: " tag ", value: "explicit")]
        draft.headers = [.init(name: " X-Label ", value: "one"), .init(name: "x-label", value: "two")]
        #expect(draft.firstIssue() == "Two rows have the same name.")
        #expect(draft.build() == nil)
        draft.headers.removeLast()
        draft.arguments = [.init(name: "key", value: "1"), .init(name: "Key", value: "2")]
        let built = try #require(draft.build())
        #expect(built.secrets[SecretField.parameter("tag")] == "explicit")
        #expect(built.secrets[SecretField.parameter("Tag")] == "third")
        #expect(built.secrets[SecretField.header("X-Label")] == "one")
        #expect(built.secrets[SecretField.argument("key")] == (body == .multipartFormData ? "1" : nil))
        #expect(built.secrets[SecretField.argument("Key")] == (body == .multipartFormData ? "2" : nil))
    }

    @Test func destinationsAreKeptWithoutTheirSecrets() throws {
        let (store, defaults, secrets, cleanup) = try makeStore()
        defer { cleanup() }
        let one = s3("Home")
        try store.save(one, secrets: [SecretField.s3AccessKeyID: "AKIDEXAMPLE", SecretField.s3SecretAccessKey: "very-secret"])
        #expect(store.defaultDestinationID == one.id)

        let saved = try #require(defaults.data(forKey: "uploadDestinations"))
        let text = String(decoding: saved, as: UTF8.self)
        #expect(text.contains("Home"))
        #expect(!text.contains("AKIDEXAMPLE") && !text.contains("very-secret"))

        let reopened = UploadDestinationStore(defaults: defaults, secrets: secrets)
        #expect(reopened.destinations == [one])
        #expect(reopened.defaultDestinationID == one.id)
        #expect(reopened.secrets.secret(SecretField.s3SecretAccessKey, of: one.id) == "very-secret")
    }

    @Test func removingADestinationRemovesItsSecretsAndMovesTheDefault() throws {
        let (store, _, secrets, cleanup) = try makeStore()
        defer { cleanup() }
        let one = s3("One"), two = s3("Two")
        try store.save(one, secrets: [SecretField.s3AccessKeyID: "a", SecretField.s3SecretAccessKey: "b"])
        try store.save(two, secrets: [SecretField.s3AccessKeyID: "c", SecretField.s3SecretAccessKey: "d"])
        store.setDefault(id: two.id)
        #expect(secrets.count == 4)
        store.remove(id: two.id)
        #expect(secrets.count == 2)
        #expect(store.defaultDestinationID == one.id)
        store.remove(id: one.id)
        #expect(secrets.count == 0)
        #expect(store.defaultDestination == nil)
    }

    @Test func savingWithoutASecretKeepsItAndDroppedFieldsGoAway() throws {
        let (store, _, secrets, cleanup) = try makeStore()
        defer { cleanup() }
        var custom = CustomHTTPSettings(requestURL: "https://h/up", headerNames: ["A", "B"])
        var destination = UploadDestination(name: "C", configuration: .customHTTP(custom))
        try store.save(destination, secrets: [SecretField.header("A"): "1", SecretField.header("B"): "2"])
        custom.headerNames = ["A"]
        destination.configuration = .customHTTP(custom)
        try store.save(destination)
        #expect(secrets.secret(SecretField.header("A"), of: destination.id) == "1")
        #expect(secrets.secret(SecretField.header("B"), of: destination.id) == nil)
    }

    @Test(arguments: [SecretField.parameter("folder"), SecretField.header("X-Account"), SecretField.argument("album")])
    func customTargetsTrackChangesWithoutPersistingPrivateValues(_ field: String) throws {
        let (store, defaults, _, cleanup) = try makeStore()
        defer { cleanup() }
        let settings = CustomHTTPSettings(requestURL: "https://up.test", parameterNames: ["folder"],
                                          headerNames: ["X-Account"], argumentNames: ["album"])
        var destination = UploadDestination(name: "Shared", configuration: .customHTTP(settings))
        try store.save(destination, secrets: [field: "first-private-value"])
        let initial = try #require(store.defaultDestination)
        destination.name = "Renamed"
        try store.save(destination)
        #expect(store.defaultDestination?.hasSameUploadSettings(as: initial) == true)
        try store.save(destination, secrets: [field: "second-private-value"])
        let revised = try #require(store.defaultDestination)
        #expect(!revised.hasSameUploadSettings(as: initial))
        try store.save(destination)
        #expect(store.defaultDestination?.hasSameUploadSettings(as: revised) == true)
        let persisted = try #require(defaults.data(forKey: "uploadDestinations"))
        let json = String(decoding: persisted, as: UTF8.self)
        #expect(!json.contains("private-value") && !json.contains("requestRevision"))
        #expect(store.remove(id: destination.id))
        try store.save(destination, secrets: [field: "first-private-value"])
        #expect(store.defaultDestination?.hasSameUploadSettings(as: initial) == false)
    }

    @Test func anImportedUploaderIsAddedWithItsSecrets() throws {
        let (store, _, secrets, cleanup) = try makeStore()
        defer { cleanup() }
        let imported = try ShareXImporter.importUploader(from: Data(ShareXImporterTests.imgur.utf8))
        try store.add(imported)
        #expect(secrets.secret(SecretField.header("Authorization"), of: imported.destination.id) == "Client-ID 0123456789")
        #expect(store.hasSecret(SecretField.parameter("album"), of: imported.destination))
    }

    @Test func destinationsReorder() throws {
        let (store, defaults, secrets, cleanup) = try makeStore()
        defer { cleanup() }
        let list = ["A", "B", "C"].map(s3)
        for item in list { try store.save(item) }
        store.move(fromOffsets: IndexSet(integer: 0), toOffset: 3)
        #expect(store.destinations.map(\.name) == ["B", "C", "A"])

        // Persists across relaunch and ignores out-of-bounds indices.
        store.move(fromOffsets: IndexSet(integer: 99), toOffset: 0)
        #expect(UploadDestinationStore(defaults: defaults, secrets: secrets).destinations.map(\.name) == ["B", "C", "A"])

        // Stepwise move by id & direction with boundary guards and persistence.
        let a = list[0], b = list[1]
        #expect(!store.move(id: b.id, direction: .up))
        #expect(!store.move(id: a.id, direction: .down))
        #expect(!store.move(id: UUID(), direction: .up))

        #expect(store.move(id: a.id, direction: .up))
        #expect(store.destinations.map(\.name) == ["B", "A", "C"])
        #expect(store.move(id: b.id, direction: .down))
        #expect(store.destinations.map(\.name) == ["A", "B", "C"])
        #expect(UploadDestinationStore(defaults: defaults, secrets: secrets).destinations.map(\.name) == ["A", "B", "C"])
    }
}
