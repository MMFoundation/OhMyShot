import Foundation
import Security
import Synchronization

/// Where the secrets of upload destinations are kept: access keys, passwords, and the values of headers and
/// form fields that carry API tokens.
///
/// Secrets never go in the defaults the destinations are saved in, and never in a log. Reads are
/// synchronous and may take a moment (the Keychain), so the uploader reads them off the main actor.
public protocol SecretStore: Sendable {
    func secret(_ field: String, of destinationID: UUID) -> String?
    /// Stores a secret, replacing the one there. Throws only when the store itself refuses.
    func setSecret(_ value: String, field: String, of destinationID: UUID) throws
    func removeSecret(_ field: String, of destinationID: UUID)
    /// True if the item was removed or was already absent. A refusal must leave the caller able to retry.
    func removeSecretIfPresent(_ field: String, of destinationID: UUID) -> Bool
}

struct StoredWebDAVPassword: Codable {
    static let field = "webdav.passwordWithOrigin"
    let origin: URL
    let password: String

    static func read(at origin: URL, id: UUID, from secrets: any SecretStore) -> String? {
        guard let bound = secrets.secret(field, of: id) else { return secrets.secret(SecretField.webDAVPassword, of: id) }
        guard let saved = try? JSONDecoder().decode(Self.self, from: Data(bound.utf8)), saved.origin == origin else { return nil }
        return saved.password
    }

    func save(id: UUID, to secrets: any SecretStore) throws {
        try secrets.setSecret(String(decoding: JSONEncoder().encode(self), as: UTF8.self), field: Self.field, of: id)
        secrets.removeSecret(SecretField.webDAVPassword, of: id)
    }
}

public extension SecretStore {
    /// Older stores have no deletion status. Check their result before forgetting the account.
    func removeSecretIfPresent(_ field: String, of destinationID: UUID) -> Bool {
        removeSecret(field, of: destinationID)
        return secret(field, of: destinationID) == nil
    }

    /// Removes every secret named, for a destination that is deleted or whose fields changed.
    @discardableResult
    func removeSecrets(_ fields: [String], of destinationID: UUID) -> Bool {
        var complete = true
        for field in fields {
            if !removeSecretIfPresent(field, of: destinationID) { complete = false }
        }
        return complete
    }
}

struct SecretRollbackError: LocalizedError {
    var errorDescription: String? {
        String(localized: "Couldn’t restore all the saved secrets. Enter them again before uploading.", bundle: .module)
    }
}

extension SecretStore {
    /// A locked or unreadable Keychain item is different from a missing one.
    func checkedSecret(_ field: String, of id: UUID) throws -> String? {
        if let keychain = self as? KeychainSecretStore { return try keychain.readSecret(field, of: id) }
        return secret(field, of: id)
    }

    /// A destination can have several Keychain accounts. Capture their old values before changing any.
    func replaceSecrets(_ values: [String: String], of id: UUID) throws {
        guard values.count > 1 else {
            if let (field, value) = values.first { try setSecret(value, field: field, of: id) }
            return
        }
        let changes = try values.map { (field: $0.key, value: $0.value, old: try checkedSecret($0.key, of: id)) }
        var written = 0
        do {
            for change in changes {
                try setSecret(change.value, field: change.field, of: id)
                written += 1
            }
        } catch {
            var restored = true
            for change in changes.prefix(written).reversed() {
                do {
                    if let old = change.old {
                        try setSecret(old, field: change.field, of: id)
                    } else {
                        removeSecret(change.field, of: id)
                        if try checkedSecret(change.field, of: id) != nil { restored = false }
                    }
                } catch {
                    restored = false
                }
            }
            guard restored else { throw SecretRollbackError() }
            throw error
        }
    }
}

public struct SecretStoreError: Error, LocalizedError, Equatable {
    public let status: OSStatus

    public var errorDescription: String? {
        let text = SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)"
        return String(localized: "The Keychain wouldn’t keep the secret: \(text)", bundle: .module)
    }
}

/// Secrets in the user's login Keychain, one generic password each: the service is this app's, the account
/// is the destination's id and the field.
///
/// This is the file-based keychain rather than the data protection one, which needs a provisioning profile
/// the app does not have. A build signed differently from the one that stored an item asks the user to allow
/// access, which is why a development build prompts after each rebuild.
public struct KeychainSecretStore: SecretStore {
    private let service: String

    public init(service: String = "OhMyShot Uploads (\(AppIdentity.bundleIdentifier))") {
        self.service = service
    }

    private func query(_ field: String, of destinationID: UUID) -> [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: "\(destinationID.uuidString)/\(field)",
        ]
    }

    public func secret(_ field: String, of destinationID: UUID) -> String? {
        try? readSecret(field, of: destinationID)
    }

    fileprivate func readSecret(_ field: String, of destinationID: UUID) throws -> String? {
        var request = query(field, of: destinationID)
        request[kSecReturnData] = true
        request[kSecMatchLimit] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw SecretStoreError(status: status) }
        guard let data = item as? Data, let value = String(data: data, encoding: .utf8) else {
            throw SecretStoreError(status: errSecDecode)
        }
        return value
    }

    public func setSecret(_ value: String, field: String, of destinationID: UUID) throws {
        let data = Data(value.utf8)
        let key = query(field, of: destinationID)
        var status = SecItemUpdate(key as CFDictionary, [kSecValueData: data] as CFDictionary)
        if status == errSecItemNotFound {
            var add = key
            add[kSecValueData] = data
            status = SecItemAdd(add as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw SecretStoreError(status: status) }
    }

    public func removeSecret(_ field: String, of destinationID: UUID) {
        _ = removeSecretIfPresent(field, of: destinationID)
    }

    public func removeSecretIfPresent(_ field: String, of destinationID: UUID) -> Bool {
        let status = SecItemDelete(query(field, of: destinationID) as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}

/// Secrets in memory, for tests: real Keychain calls would put dialogs in front of the person running them.
public final class InMemorySecretStore: SecretStore {
    private struct Key: Hashable {
        let destinationID: UUID
        let field: String
    }

    private let values = Mutex<[Key: String]>([:])

    public init() {}

    public func secret(_ field: String, of destinationID: UUID) -> String? {
        values.withLock { $0[Key(destinationID: destinationID, field: field)] }
    }

    public func setSecret(_ value: String, field: String, of destinationID: UUID) throws {
        values.withLock { $0[Key(destinationID: destinationID, field: field)] = value }
    }

    public func removeSecret(_ field: String, of destinationID: UUID) {
        values.withLock { $0[Key(destinationID: destinationID, field: field)] = nil }
    }

    /// How many secrets are held, so a test can see a removal leave none behind.
    public var count: Int { values.withLock { $0.count } }
}
