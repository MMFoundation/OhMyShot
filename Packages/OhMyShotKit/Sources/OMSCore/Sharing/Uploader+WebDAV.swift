import Foundation

extension Uploader {
    func uploadToWebDAV(
        _ fileURL: URL,
        name: String,
        directory: String?,
        destination: UploadDestination,
        settings: WebDAVSettings,
        transport: Transport, isProbe: Bool
    ) async throws -> UploadResult {
        guard let base = UploadAddress.base(settings.baseURL)?.absoluteString else {
            throw UploadError.invalidConfiguration(String(localized: "the WebDAV address isn’t an http or https address", bundle: .module))
        }
        let password = try secret(SecretField.webDAVPassword, of: destination)
        let credentials = Data("\(settings.username):\(password)".utf8).base64EncodedString()

        let folders = Self.normalizedFolder(settings.keyPrefix).split(separator: "/").map(String.init)
        let relativeKey = (folders + [directory, name].compactMap { $0 }).joined(separator: "/")
        guard let target = URL(string: "\(base)/\(SigV4Signer.encodePath(relativeKey))") else {
            throw UploadError.invalidConfiguration(String(localized: "the WebDAV address isn’t an address", bundle: .module))
        }

        func request(_ method: String, _ url: URL) -> URLRequest {
            var request = URLRequest(url: url)
            request.httpMethod = method
            request.setValue("Basic \(credentials)", forHTTPHeaderField: "Authorization")
            return request
        }
        func put() -> URLRequest {
            var put = request("PUT", target)
            if isProbe || directory != nil { put.setValue("*", forHTTPHeaderField: "If-None-Match") }
            put.setValue(Self.mimeType(of: fileURL), forHTTPHeaderField: "Content-Type")
            return put
        }

        func makeParents() async throws {
            var path = ""
            for folder in folders {
                path += (path.isEmpty ? "" : "/") + SigV4Signer.encode(folder)
                guard let folderURL = URL(string: "\(base)/\(path)/") else { throw UploadError.linkMissing }
                let made = try await transport.send(request("MKCOL", folderURL))
                // 201 made it; 405 means it was already there.
                guard made.status == 405 || (200..<300).contains(made.status) else {
                    throw Self.failure(status: made.status, message: nil)
                }
            }
        }

        let link = try Self.publicLink(base: settings.publicBaseURL, key: relativeKey, fallback: target)
        if directory != nil {
            // Try just the leaf first: a user may write into the configured folder without access to its parents.
            // Unlike an existing parent, a leaf that already exists is never safe to reuse.
            let create = request("MKCOL", target.deletingLastPathComponent())
            var made = try await transport.send(create)
            if made.status == 409, !folders.isEmpty {
                try await makeParents()
                made = try await transport.send(create)
            }
            guard [200, 201, 204].contains(made.status) else { throw Self.failure(status: made.status, message: nil) }
        }
        var response = try await transport.send(put(), body: fileURL)
        if directory == nil, response.status == 409, !folders.isEmpty {
            try await makeParents()
            response = try await transport.send(put(), body: fileURL)
        }
        guard response.status == 201 || response.status == 204 || response.status == 200 else {
            if response.status == 507 { throw UploadError.server(status: 507, message: String(localized: "the server is out of space", bundle: .module)) }
            throw Self.failure(status: response.status, message: nil)
        }

        return UploadResult(link: link, fileName: name, remoteKey: relativeKey)
    }

    func deleteFromWebDAV(key: String, destination: UploadDestination, settings: WebDAVSettings, transport: Transport) async throws {
        guard let base = UploadAddress.base(settings.baseURL)?.absoluteString else {
            throw UploadError.invalidConfiguration(String(localized: "the WebDAV address isn’t an http or https address", bundle: .module))
        }
        let password = try secret(SecretField.webDAVPassword, of: destination)
        let credentials = Data("\(settings.username):\(password)".utf8).base64EncodedString()
        guard let target = URL(string: "\(base)/\(SigV4Signer.encodePath(key))") else {
            throw UploadError.invalidConfiguration(String(localized: "the WebDAV address isn’t an address", bundle: .module))
        }
        var request = URLRequest(url: target)
        request.httpMethod = "DELETE"
        request.setValue("Basic \(credentials)", forHTTPHeaderField: "Authorization")
        let response = try await transport.send(request)
        guard response.url == target else {
            throw UploadError.invalidConfiguration(String(localized: "The server didn’t confirm deletion at the original address.", bundle: .module))
        }
        guard [200, 201, 204, 404].contains(response.status) else {
            throw Self.failure(status: response.status, message: nil)
        }
    }
}
