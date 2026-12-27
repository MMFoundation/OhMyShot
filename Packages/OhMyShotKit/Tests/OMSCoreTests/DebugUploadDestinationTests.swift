#if DEBUG
import Foundation
import Testing
@testable import OMSCore

@MainActor
struct DebugUploadDestinationTests {
    private func webDAV(_ name: String) -> UploadDestination {
        UploadDestination(name: name, configuration: .webDAV(.init(baseURL: URL(string: "https://dav.invalid/")!, username: "fixture")))
    }

    @Test func cleanupOwnsOnlySuccessfulLabAdditionsAcrossRenamesAndRestarts() throws {
        let suite = "OMSUploadLab-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let secrets = InMemorySecretStore()
        let store = UploadDestinationStore(defaults: defaults, secrets: secrets)
        let ordinary = webDAV("Lab Archive")
        try store.save(ordinary, secrets: [SecretField.webDAVPassword: "keep"])
        #expect(throws: CocoaError.self) { try store.debugAddLabDestination(ordinary, secrets: [:]) }
        var added = webDAV("Custom fixture")
        try store.debugAddLabDestination(added, secrets: [SecretField.webDAVPassword: "discard"])
        added.name = "Renamed"
        try store.save(added)
        let refused = webDAV("Ordinary")
        var invalid = refused
        invalid.configuration = .webDAV(.init(baseURL: URL(string: "file:///")!, username: "fixture"))
        #expect(throws: UploadError.self) { try store.debugAddLabDestination(invalid, secrets: [:]) }
        try store.save(refused)
        let reused = webDAV("Lab Reused")
        try store.debugAddLabDestination(reused, secrets: [:])
        store.remove(id: reused.id)
        try store.save(reused)

        let reopened = UploadDestinationStore(defaults: defaults, secrets: secrets)
        let result = reopened.debugRemoveLabDestinations()
        #expect(result.removed == 1 && result.secretsLeft == 0)
        #expect(reopened.destinations == [ordinary, refused, reused])
        #expect(reopened.hasSecret(SecretField.webDAVPassword, of: ordinary))
        #expect(secrets.count == 1)
        #expect(reopened.debugRemoveLabDestinations().removed == 0)
    }

    private final class PartialRemoval: SecretStore {
        let base = InMemorySecretStore()
        let retained: Set<String>

        init(_ retained: [String]) { self.retained = Set(retained) }
        func secret(_ field: String, of id: UUID) -> String? { base.secret(field, of: id) }
        func setSecret(_ value: String, field: String, of id: UUID) throws { try base.setSecret(value, field: field, of: id) }
        func removeSecret(_ field: String, of id: UUID) {
            if !retained.contains(field) { base.removeSecret(field, of: id) }
        }
    }

    @Test(arguments: [[], [SecretField.webDAVPassword], [StoredWebDAVPassword.field], [SecretField.webDAVPassword, StoredWebDAVPassword.field]])
    func removalChecksBothPasswordAccounts(_ retained: [String]) throws {
        let suite = "OMSUploadLab-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let secrets = PartialRemoval(retained)
        let store = UploadDestinationStore(defaults: defaults, secrets: secrets)
        let fixture = webDAV("Test")
        try store.debugAddLabDestination(fixture, secrets: [SecretField.webDAVPassword: "bound"])
        try secrets.setSecret("legacy", field: SecretField.webDAVPassword, of: fixture.id)
        #expect(secrets.base.count == 2)
        let result = store.debugRemoveLabDestinations()
        // Keep the origin-bound password while a legacy password could otherwise become active again.
        let remaining = retained.contains(SecretField.webDAVPassword) ? 2 : retained.count
        #expect(result.removed == (remaining == 0 ? 1 : 0))
        #expect(result.secretsLeft == remaining && secrets.base.count == remaining)
        let reopened = UploadDestinationStore(defaults: defaults, secrets: secrets.base)
        #expect(reopened.destinations == (remaining == 0 ? [] : [fixture]))
        let retry = reopened.debugRemoveLabDestinations()
        #expect(retry.removed == (remaining == 0 ? 0 : 1))
        #expect(retry.secretsLeft == 0 && secrets.base.count == 0)
        #expect(reopened.destinations.isEmpty)
    }
}
#endif
