import CryptoKit
import Foundation

/// A Lara Translate access key: the ID and the secret Lara's account page makes as a pair. Both are kept in the
/// Keychain as one item, written as JSON, where the other services keep their keys (`CloudModelStore.keyField(for:)`).
public struct LaraAccessKey: Codable, Equatable, Sendable {
    public var id: String
    public var secret: String

    /// The key, with the spaces and line breaks around each part left out.
    public init(id: String, secret: String) {
        self.id = id.trimmingCharacters(in: .whitespacesAndNewlines)
        self.secret = secret.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The key a Keychain item holds; nil for one that isn't a Lara access key, or lacks a part.
    public init?(stored: String) {
        guard let key = try? JSONDecoder().decode(Self.self, from: Data(stored.utf8)), !key.id.isEmpty, !key.secret.isEmpty
        else { return nil }
        self = key
    }

    /// The key as the Keychain keeps it.
    public var stored: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: (try? encoder.encode(self)) ?? Data(), as: UTF8.self)
    }
}

/// Translating with Lara Translate (Settings › Text › Cloud translation, Docs/ocr.md › Translation with a cloud model),
/// as Lara's own client libraries do (developers.laratranslate.com and github.com/translated, checked 2026-12-11): the
/// access key is traded for a token at `/v2/auth`, in a request signed with its secret, and the token carries each
/// batch to `/v2/translate`, which takes the texts as a list and answers with their translations in the same order.
/// Every translation asks Lara not to keep the texts or their translations (`X-No-Trace`, its Incognito Mode).
extension CloudReader {
    /// The token Lara gives for the access key the Keychain holds for `model` (`key`), which every request of one
    /// translation carries.
    /// - Throws: `CloudReadingError.keyMissing` for a key that isn't a Lara access key, an error Lara answered with
    ///   (`.keyRejected` for a key it doesn't take), `.unexpectedAnswer` for an answer with no token, or what
    ///   URLSession throws.
    func laraToken(for model: CloudModel, endpoint: URL, key: String?) async throws -> String {
        guard let key = key.flatMap(LaraAccessKey.init(stored:)) else { throw CloudReadingError.keyMissing }
        let request = try Self.laraAuthRequest(to: endpoint.deletingLastPathComponent().appending(path: "auth"), key: key, date: .now)
        let data = try await laraAnswer(to: request, origin: model.origin)
        guard let token = (try? JSONDecoder().decode(LaraToken.self, from: data))?.token, !token.isEmpty else {
            throw CloudReadingError.unexpectedAnswer
        }
        return token
    }

    /// The request that trades `key` for a token: its ID in the body, signed with its secret as Lara's libraries sign
    /// it, an HMAC-SHA256 in Base64 of the method, the path, the body's MD5 in Base64, its type, and the date, a line each.
    static func laraAuthRequest(to url: URL, key: LaraAccessKey, date: Date) throws -> URLRequest {
        let body = try JSONSerialization.data(withJSONObject: ["id": key.id], options: [.sortedKeys, .withoutEscapingSlashes])
        let type = "application/json"
        let digest = Data(Insecure.MD5.hash(data: body)).base64EncodedString()
        let sent = laraDate(date)
        let challenge = ["POST", url.path(), digest, type, sent].joined(separator: "\n")
        let signature = HMAC<SHA256>.authenticationCode(for: Data(challenge.utf8), using: SymmetricKey(data: Data(key.secret.utf8)))
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(type, forHTTPHeaderField: "Content-Type")
        request.setValue(digest, forHTTPHeaderField: "Content-MD5")
        request.setValue(sent, forHTTPHeaderField: "X-Lara-Date")
        request.setValue("Lara:\(Data(signature).base64EncodedString())", forHTTPHeaderField: "Authorization")
        request.httpBody = body
        return request
    }

    /// `date` as a signature dates it, in HTTP's form: "Fri, 11 Dec 2026 10:58:37 GMT".
    static func laraDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        return formatter.string(from: date)
    }

    /// One batch's translations, by index; a text Lara answered with nothing for is missing.
    /// - Throws: `CloudReadingError` for an error Lara answered with, `.unexpectedAnswer` for an answer that doesn't
    ///   give one translation for each text, `.noTranslation` for one whose translations are all empty, or what
    ///   URLSession throws.
    func laraTranslate(
        _ batch: [(index: Int, text: String)], from source: String?, into target: String, with model: CloudModel, endpoint: URL, token: String
    ) async throws -> [Int: String] {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("true", forHTTPHeaderField: "X-No-Trace")
        // With no source language, Lara detects it. The texts are plain text, so one that looks like markup stays as read.
        var body: [String: Any] = ["q": batch.map(\.text), "target": Self.laraLanguage(target), "content_type": "text/plain"]
        if let source { body["source"] = Self.laraLanguage(source) }
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys, .withoutEscapingSlashes])
        let texts = try Self.laraTranslations(in: try await laraAnswer(to: request, origin: model.origin))
        guard texts.count == batch.count else { throw CloudReadingError.unexpectedAnswer }
        var translations: [Int: String] = [:]
        for (item, text) in zip(batch, texts) {
            let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { translations[item.index] = text }
        }
        guard !translations.isEmpty || batch.isEmpty else { throw CloudReadingError.noTranslation }
        return translations
    }

    /// The translations in Lara's answer to a batch, in the texts' order. Lara streams its result a line at a time, the
    /// last one whole: the result itself, or the result under `data` (`content` before its second version) beside a
    /// `status`.
    /// - Throws: `CloudReadingError` for a line whose status is an error, `.unexpectedAnswer` for an answer with no
    ///   translations in it.
    static func laraTranslations(in data: Data) throws -> [String] {
        let whole = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let lines = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).compactMap { line in
            (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any]
        }
        guard let last = whole ?? lines.last else { throw CloudReadingError.unexpectedAnswer }
        let result = (last["data"] ?? last["content"]) as? [String: Any] ?? last
        if let status = last["status"] as? Int, !(200..<300).contains(status) {
            let detail = (try? JSONSerialization.data(withJSONObject: result)) ?? Data()
            throw CloudReadingError.from(status: status, body: detail)
        }
        switch result["translation"] {
        case let texts as [String]: return texts
        case let text as String: return [text]
        default: throw CloudReadingError.unexpectedAnswer
        }
    }

    /// A language as Lara names it, a target or a source, by `language` as translation languages are stored ("ja",
    /// "zh-Hans"): the same, which Lara takes as the language's main locale, but for Chinese, which Lara names by region.
    static func laraLanguage(_ language: String) -> String {
        switch language {
        case "zh-Hans": "zh-CN"
        case "zh-Hant": "zh-TW"
        default: language
        }
    }

    /// Checks that Lara takes `model`'s access key, by trading it for a token, which translates nothing: Settings'
    /// Test, before the key is kept.
    /// - Throws: `CloudReadingError`, as `translate` does, or `CancellationError` when the calling task is cancelled.
    @concurrent
    public func checkLaraKey(with model: CloudModel) async throws {
        let (endpoint, host, key) = try connection(for: model)
        do {
            _ = try await laraToken(for: model, endpoint: endpoint, key: key)
        } catch {
            throw Self.failure(error, of: "key check", at: host)
        }
    }

    /// The body of Lara's answer to `request`, once it is all in. Holds a lease and a session of its own until then, as
    /// `streamedAnswer` does.
    private func laraAnswer(to request: URLRequest, origin: String?) async throws -> Data {
        let lease = resources.acquire(.cloudReading)
        defer { lease.end() }
        let session = URLSession(configuration: makeConfiguration())
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(for: request, delegate: CloudRedirect(origin: origin))
        guard let http = response as? HTTPURLResponse else { throw CloudReadingError.unexpectedAnswer }
        guard !(200..<300).contains(http.statusCode) else { return data }
        throw CloudReadingError.from(status: http.statusCode, body: data)
    }
}

private struct LaraToken: Decodable {
    let token: String
}
