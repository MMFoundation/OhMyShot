import Foundation

enum UploadAddress {
    static func http(_ text: String) -> URL? {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              ["http", "https"].contains(parts.scheme?.lowercased() ?? ""),
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil
        else { return nil }
        return url
    }

    static func base(_ url: URL) -> URL? {
        guard http(url.absoluteString) != nil,
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.query == nil, parts.fragment == nil else { return nil }
        parts.scheme = parts.scheme?.lowercased()
        parts.host = parts.host?.lowercased()
        if parts.port == (parts.scheme == "https" ? 443 : 80) { parts.port = nil }
        if parts.percentEncodedPath.hasSuffix("/") { parts.percentEncodedPath.removeLast() }
        return parts.url
    }

    static func origin(_ url: URL) -> URL? {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        parts.percentEncodedPath = ""
        parts.query = nil
        parts.fragment = nil
        return parts.url.flatMap(base)
    }

    struct Query {
        let address: String
        var names: [String] = []
        /// Only unambiguous values can move to a single secret per name.
        var parameters: [String: String] = [:]
        var hasDuplicates: Bool { names.count != parameters.count }
    }

    /// Preserve template braces in the path. Explicit rows take precedence over all inline values of that name.
    static func splitQuery(_ text: String, excluding explicit: Set<String>) -> Query {
        guard let question = text.firstIndex(of: "?") else { return Query(address: text) }
        var query = Query(address: String(text[..<question]))
        var seen = Set<String>()
        for pair in text[text.index(after: question)...].prefix(while: { $0 != "#" }).split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let name = String(parts[0]).removingPercentEncoding ?? String(parts[0])
            guard !name.isEmpty, !explicit.contains(name) else { continue }
            query.names.append(name)
            guard seen.insert(name).inserted else {
                query.parameters[name] = nil
                continue
            }
            let value = parts.count > 1 ? String(parts[1]) : ""
            query.parameters[name] = value.removingPercentEncoding ?? value
        }
        return query
    }
}

public enum UploadStorageIdentity: Codable, Equatable, Sendable {
    case s3(endpoint: URL, bucket: String, usesPathStyle: Bool)
    case webDAV(baseURL: URL, username: String)
}

extension UploadDestination {
    public var storageIdentity: UploadStorageIdentity? {
        switch configuration {
        case .s3(let s):
            UploadAddress.base(s.endpoint).map { .s3(endpoint: $0, bucket: s.bucket, usesPathStyle: s.usesPathStyle) }
        case .webDAV(let s):
            UploadAddress.base(s.baseURL).map { .webDAV(baseURL: $0, username: s.username) }
        case .customHTTP:
            nil
        }
    }
}
