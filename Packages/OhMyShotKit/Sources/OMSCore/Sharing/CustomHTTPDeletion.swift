import Foundation

extension CustomHTTPSettings.DeletionRequest {
    /// What stands for the credential in the address.
    static let keyPlaceholder = "{key}"

    /// The scheme, host and port the request goes to, as the address names them before `{key}`; nil when it isn't an
    /// http or https address.
    public var origin: URL? {
        let written = urlTemplate.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: Self.keyPlaceholder, with: "")
        return UploadAddress.http(written).flatMap(UploadAddress.origin)
    }

    /// The address for one upload: the template with `key` percent-encoded where `{key}` is, so it stays one path
    /// segment or query value whatever it holds.
    ///
    /// - Throws: `UploadError.invalidConfiguration` when the template holds a `{…}` other than `{key}`, or doesn't
    ///   make an http or https address on the server it names.
    func address(for key: String) throws -> URL {
        let text = urlTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: Self.keyPlaceholder, with: SigV4Signer.encode(key))
        guard !text.contains("{"), !text.contains("}"), let url = UploadAddress.http(text), url.fragment == nil,
              let origin, UploadAddress.origin(url) == origin else {
            throw UploadError.invalidConfiguration(String(localized: "the deletion address isn’t an http or https address", bundle: .module))
        }
        return url
    }

    /// What is wrong with the request as it is set up, as a sentence for the person; nil when it can be sent.
    var issue: String? {
        let template = urlTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
        if template.replacingOccurrences(of: Self.keyPlaceholder, with: "").contains(where: { $0 == "{" || $0 == "}" }) {
            return String(localized: "The deletion address can only use {key}. Put a token in a header instead: the headers are sent with the deletion request.", bundle: .module)
        }
        guard template.contains(Self.keyPlaceholder), (try? address(for: "key")) != nil else {
            return String(localized: "Enter the deletion address, such as https://example.com/delete/{key}.", bundle: .module)
        }
        guard !credentialPath.isEmpty else { return nil }
        guard !credentialPath.contains(where: { $0 == "{" || $0 == "}" }) else {
            return ShareXTemplateError.unsupportedJSONPath(credentialPath).localizedDescription
        }
        do {
            _ = try JSONPath(credentialPath)
        } catch {
            return error.localizedDescription
        }
        return nil
    }

    /// The credential an upload's answer gives: the value at `credentialPath`, or the link when that is empty.
    ///
    /// A value that isn't text or a number, `.` or `..`, or one the request carried (a token the server echoed
    /// back) is not kept, and the credential says there was none.
    func credential(in response: UploadResponse, link: URL, excluding sent: Set<String>) -> DeletionCredential {
        let found: String? = if credentialPath.isEmpty {
            link.absoluteString
        } else {
            try? JSONPath(credentialPath).scalar(in: response.text)
        }
        let key = found?.trimmingCharacters(in: .whitespacesAndNewlines)
        let usable = key.flatMap { $0.isEmpty || $0 == "." || $0 == ".." || sent.contains($0) ? nil : $0 }
        return DeletionCredential(key: usable, origin: origin)
    }
}

extension UploadDestination {
    /// Where a custom server's upload is deleted: this destination's deletion address with the credential the
    /// upload's answer gave. It reads no secrets, so it also says whether Delete from Storage… can be offered.
    ///
    /// - Throws: `UploadError`: the destination sends no deletion request, it now sends it to another server than
    ///   the one that gave the credential, the answer had no credential, or the address isn't an http or https one.
    public func deletionAddress(for record: UploadRecord) throws -> URL {
        guard case .customHTTP(let settings) = configuration, let request = settings.deletionRequest,
              let credential = record.deletionCredential else {
            throw UploadError.invalidConfiguration(String(localized: "this kind of destination can’t delete files itself", bundle: .module))
        }
        guard record.destinationID == id, let origin = credential.origin, origin == request.origin else {
            throw UploadError.storageChanged
        }
        guard let key = credential.key else { throw UploadError.deletionCredentialMissing }
        try settings.validateNames(forDeletion: true)
        return try request.address(for: key)
    }
}
