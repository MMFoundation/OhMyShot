import Foundation
import Observation

/// The destinations the user set up and which one is chosen by default, kept in the app's defaults.
///
/// Only what is not secret is saved there, as JSON. Secrets go to the `SecretStore` under the destination's
/// id, and are removed with the destination.
@MainActor
@Observable
public final class UploadDestinationStore {
    public private(set) var destinations: [UploadDestination]

    /// Nil when empty or when the saved choice could not be recovered.
    public private(set) var defaultDestinationID: UUID? {
        didSet { defaults.set(defaultDestinationID?.uuidString, forKey: Key.defaultDestinationID) }
    }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored public let secrets: any SecretStore
    @ObservationIgnored private var pendingMigrations: [UUID: UploadDestination] = [:]
    @ObservationIgnored private var originalForRecovery: Any?
    @ObservationIgnored private var removedIDs: Set<UUID> = []

    private enum Key {
        static let destinations = "uploadDestinations"
        static let defaultDestinationID = "uploadDefaultDestinationID"
        #if DEBUG
        static let labIDs = "debugUploadLabDestinationIDs"
        #endif
    }

    public init(defaults: UserDefaults = .standard, secrets: any SecretStore) {
        self.defaults = defaults
        self.secrets = secrets
        let original = defaults.object(forKey: Key.destinations)
        let list = (original as? Data).map { UploadList<UploadDestination>($0, decoder: JSONDecoder()) }
        if list?.needsBackup != false { originalForRecovery = Self.recoveryCopy(of: original) }
        let saved = list?.items ?? []
        destinations = saved
        let selection = defaults.object(forKey: Key.defaultDestinationID)
        let chosen = (selection as? String).flatMap(UUID.init(uuidString:))
        if selection == nil, list?.needsBackup == false {
            defaultDestinationID = saved.first?.id
        } else {
            // A damaged Work destination must not silently redirect automatic uploads to Personal.
            defaultDestinationID = saved.first { $0.id == chosen }?.id
        }
        var migrated = false
        for index in destinations.indices {
            let clean = Self.separatingQuery(in: destinations[index])
            guard clean.destination != destinations[index] else { continue }
            do {
                if case .customHTTP(let settings) = clean.destination.configuration { try settings.validateNames() }
                try secrets.replaceSecrets(clean.secrets, of: clean.destination.id)
                migrated = true
            } catch {
                // Keep the original until duplicate rows are resolved or the Keychain accepts the values.
                // The editor and uploader see just the clean address and the parameter names.
                pendingMigrations[clean.destination.id] = destinations[index]
            }
            destinations[index] = clean.destination
        }
        if migrated { persist() }
    }

    /// A damaged row can coexist with a legacy URL. Keep unknown fields, but never duplicate the
    /// URL's credentials in the backup, even if the row itself is too damaged to migrate.
    private static func recoveryCopy(of original: Any?) -> Any? {
        guard let data = original as? Data, let rows = try? JSONSerialization.jsonObject(with: data) as? [Any] else {
            return original
        }
        var changed = false
        func redacted(_ value: Any) -> Any {
            if let array = value as? [Any] { return array.map(redacted) }
            guard var row = value as? [String: Any] else { return value }
            if let url = row["requestURL"] as? String, let query = url.firstIndex(of: "?") {
                row["requestURL"] = String(url[..<query])
                changed = true
            }
            return row.mapValues(redacted)
        }
        let sanitized = rows.map(redacted)
        guard changed else { return original }
        return try? JSONSerialization.data(withJSONObject: sanitized)
    }

    public var defaultDestination: UploadDestination? {
        destinations.first { $0.id == defaultDestinationID }
    }

    public func destination(id: UUID) -> UploadDestination? {
        destinations.first { $0.id == id }
    }

    /// Adds a destination, or replaces the one with the same id, and stores its secrets.
    ///
    /// - Parameter secrets: Field name to value (see `SecretField`). A field left out keeps the value it
    ///   has, so a form that shows saved secrets as dots need not send them back; one that no longer
    ///   belongs to the destination is removed. The first destination becomes the default.
    /// - Throws: If validation, encoding or a secret write fails, the destination is not saved.
    public func save(_ destination: UploadDestination, secrets values: [String: String] = [:]) throws {
        let clean = Self.separatingQuery(in: destination)
        var destination = clean.destination
        let embedded = pendingMigrations[destination.id].map(Self.separatingQuery)?.secrets ?? [:]
        let values = embedded.merging(clean.secrets) { _, edited in edited }.merging(values) { _, typed in typed }
        try validate(destination, secrets: values)
        var updated = destinations
        if let index = updated.firstIndex(where: { $0.id == destination.id }) {
            let previous = updated[index]
            destination.requestRevision = previous.requestRevision
            if case .customHTTP = destination.configuration {
                let fields = Set(destination.secretFields)
                if fields != Set(previous.secretFields) || values.contains(where: { field, value in
                    fields.contains(field) && secrets.secret(field, of: destination.id) != value
                }) {
                    destination.requestRevision = UUID()
                }
            }
            updated[index] = destination
        } else {
            if removedIDs.contains(destination.id) { destination.requestRevision = UUID() }
            updated.append(destination)
        }
        let data = try encoded(updated, replacing: destination.id)
        try updateSecrets(values, of: destination)
        let first = destinations.isEmpty
        destinations = updated
        removedIDs.remove(destination.id)
        if first { defaultDestinationID = destination.id }
        pendingMigrations[destination.id] = nil
        persist(data)
    }

    private func validate(_ destination: UploadDestination, secrets values: [String: String]) throws {
        switch destination.configuration {
        case .s3(let settings):
            guard destination.storageIdentity != nil, settings.publicBaseURL.map({ UploadAddress.base($0) != nil }) ?? true else {
                throw UploadError.invalidConfiguration(String(localized: "Enter the endpoint, such as https://s3.example.com.", bundle: .module))
            }
        case .webDAV(let settings):
            try validateWebDAV(settings, of: destination, password: values[SecretField.webDAVPassword])
        case .customHTTP(let settings):
            try settings.validateNames()
            guard let url = UploadAddress.http(settings.requestURL), url.fragment == nil else {
                throw UploadError.invalidConfiguration(String(localized: "the request URL isn’t an http or https address", bundle: .module))
            }
            if let issue = settings.deletionRequest?.issue { throw UploadError.invalidConfiguration(issue) }
        }
    }

    private func validateWebDAV(_ settings: WebDAVSettings, of destination: UploadDestination, password: String?) throws {
        guard destination.storageIdentity != nil, settings.publicBaseURL.map({ UploadAddress.base($0) != nil }) ?? true else {
            throw UploadError.invalidConfiguration(String(localized: "Enter the folder’s address, starting with http:// or https://.", bundle: .module))
        }
        if case .webDAV(let old)? = self.destination(id: destination.id)?.configuration,
           UploadAddress.origin(old.baseURL) != UploadAddress.origin(settings.baseURL),
           password?.isEmpty != false {
            throw UploadError.secretMissing(field: SecretField.webDAVPassword)
        }
    }

    private func updateSecrets(_ values: [String: String], of destination: UploadDestination) throws {
        let kept = Set(destination.secretFields)
        if case .webDAV(let settings) = destination.configuration,
           let password = values[SecretField.webDAVPassword], let origin = UploadAddress.origin(settings.baseURL) {
            try StoredWebDAVPassword(origin: origin, password: password).save(id: destination.id, to: secrets)
        } else {
            try secrets.replaceSecrets(values.filter { kept.contains($0.key) }, of: destination.id)
        }
        guard let old = self.destination(id: destination.id) else { return }
        secrets.removeSecrets(old.secretFields.filter { !kept.contains($0) }, of: destination.id)
        if case .webDAV = old.configuration, !kept.contains(SecretField.webDAVPassword) {
            secrets.removeSecret(StoredWebDAVPassword.field, of: destination.id)
        }
    }

    /// Adds a destination read from a ShareX file, with the secrets that came with it.
    public func add(_ imported: ImportedUploader) throws {
        try save(imported.destination, secrets: imported.secrets)
    }

    /// Keep the destination and its default selection until all accounts are gone, so removal can be retried.
    @discardableResult
    public func remove(id: UUID) -> Bool {
        guard let destination = destination(id: id) else { return true }
        guard secrets.removeSecrets(destination.secretFields, of: id) else { return false }
        // A WebDAV account without its origin-bound password falls back to the legacy field. Delete that first.
        if case .webDAV = destination.configuration, !secrets.removeSecretIfPresent(StoredWebDAVPassword.field, of: id) {
            return false
        }
        #if DEBUG
        if labIDs.contains(id) { labIDs.remove(id) }
        #endif
        destinations.removeAll { $0.id == id }
        removedIDs.insert(id)
        if defaultDestinationID == id { defaultDestinationID = destinations.first?.id }
        pendingMigrations[id] = nil
        persist()
        return true
    }

    #if DEBUG
    /// A name can be changed or chosen by a person. Only successful lab additions belong to the lab.
    private var labIDs: Set<UUID> {
        get { Set((defaults.stringArray(forKey: Key.labIDs) ?? []).compactMap(UUID.init(uuidString:))) }
        set { defaults.set(newValue.map(\.uuidString), forKey: Key.labIDs) }
    }

    public func debugAddLabDestination(_ destination: UploadDestination, secrets: [String: String]) throws {
        guard self.destination(id: destination.id) == nil else { throw CocoaError(.fileWriteFileExists) }
        try save(destination, secrets: secrets)
        labIDs.insert(destination.id)
    }

    public func debugRemoveLabDestinations() -> (removed: Int, secretsLeft: Int?) {
        let ids = labIDs
        let lab = destinations.filter { ids.contains($0.id) }
        var removed = 0
        for destination in lab {
            if remove(id: destination.id) { removed += 1 }
        }
        if removed == lab.count { defaults.removeObject(forKey: Key.labIDs) }
        var count = 0
        do {
            for destination in lab {
                var fields = destination.secretFields
                if case .webDAV = destination.configuration { fields.append(StoredWebDAVPassword.field) }
                for field in fields where try secrets.checkedSecret(field, of: destination.id) != nil { count += 1 }
            }
            return (removed, count)
        } catch {
            return (removed, nil)
        }
    }
    #endif

    public func setDefault(id: UUID) {
        guard destinations.contains(where: { $0.id == id }) else { return }
        defaultDestinationID = id
    }

    public enum MoveDirection: Sendable {
        case up
        case down
    }

    public func move(fromOffsets source: IndexSet, toOffset target: Int) {
        let valid = IndexSet(source.filter { destinations.indices.contains($0) })
        guard !valid.isEmpty else { return }
        var list = destinations
        let moving = valid.sorted().map { list[$0] }
        for index in valid.sorted(by: >) { list.remove(at: index) }
        let shift = valid.filter { $0 < target }.count
        list.insert(contentsOf: moving, at: max(0, min(list.count, target - shift)))
        destinations = list
        persist()
    }

    /// Moves a single destination one step up or down and persists the new order.
    @discardableResult
    public func move(id: UUID, direction: MoveDirection) -> Bool {
        guard let index = destinations.firstIndex(where: { $0.id == id }) else { return false }
        let target: Int = switch direction {
        case .up: index - 1
        case .down: index + 1
        }
        guard destinations.indices.contains(target) else { return false }
        destinations.swapAt(index, target)
        persist()
        return true
    }

    /// Whether a secret is saved, without reading its value into the interface.
    public func hasSecret(_ field: String, of destination: UploadDestination) -> Bool {
        if field == SecretField.webDAVPassword, case .webDAV(let settings) = destination.configuration {
            guard let origin = UploadAddress.origin(settings.baseURL) else { return false }
            return StoredWebDAVPassword.read(at: origin, id: destination.id, from: secrets) != nil
        }
        return secrets.secret(field, of: destination.id) != nil
    }

    private func encoded(_ list: [UploadDestination], replacing id: UUID? = nil) throws -> Data {
        try JSONEncoder().encode(list.map { $0.id == id ? $0 : pendingMigrations[$0.id] ?? $0 })
    }

    private func persist(_ encodedList: Data? = nil) {
        guard let data = encodedList ?? (try? encoded(destinations)) else { return }
        if defaultDestinationID == nil, !destinations.isEmpty, defaults.object(forKey: Key.defaultDestinationID) == nil {
            // An empty choice survives repair and relaunch. A missing key denotes an older list with no preference.
            defaults.set("", forKey: Key.defaultDestinationID)
        }
        if let originalForRecovery {
            defaults.set(originalForRecovery, forKey: "\(Key.destinations).recovery.\(UUID())")
            self.originalForRecovery = nil
        }
        defaults.set(data, forKey: Key.destinations)
    }

    private static func separatingQuery(in destination: UploadDestination) -> (destination: UploadDestination, secrets: [String: String]) {
        guard case .customHTTP(var settings) = destination.configuration else { return (destination, [:]) }
        let query = UploadAddress.splitQuery(settings.requestURL, excluding: Set(settings.parameterNames))
        guard query.address != settings.requestURL else { return (destination, [:]) }
        settings.requestURL = query.address
        settings.parameterNames += query.names.sorted()
        var clean = destination
        clean.configuration = .customHTTP(settings)
        return (clean, Dictionary(uniqueKeysWithValues: query.parameters.map { (SecretField.parameter($0.key), $0.value) }))
    }
}
