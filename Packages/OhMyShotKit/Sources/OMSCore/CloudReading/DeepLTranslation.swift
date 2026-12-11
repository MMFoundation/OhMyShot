import Foundation
import OSLog

/// What DeepL says of a key's account (`CloudReader.deepLUsage`): the characters translated this billing period, and
/// the most it allows.
public struct DeepLUsage: Decodable, Equatable, Sendable {
    public let characterCount: Int
    public let characterLimit: Int

    /// Whether the account has a limit: DeepL gives 10¹² for one without.
    public var isLimited: Bool { characterLimit < 1_000_000_000_000 }

    enum CodingKeys: String, CodingKey {
        case characterCount = "character_count"
        case characterLimit = "character_limit"
    }
}

/// Translating with DeepL (Settings › Text › Cloud translation, Docs/ocr.md › Translation with a cloud model), which
/// takes the texts as a list, rather than in a prompt, and answers with their translations in the same order
/// (developers.deepl.com, checked 2026-12-09).
extension CloudReader {
    /// One batch's translations, by index; a text DeepL answered with nothing for is missing.
    /// - Throws: `CloudReadingError` for an error DeepL answered with, `.unexpectedAnswer` for an answer that doesn't
    ///   give one translation for each text, `.noTranslation` for one whose translations are all empty, or what
    ///   URLSession throws.
    func deepLTranslate(
        _ batch: [(index: Int, text: String)], from source: String?, into target: String, with model: CloudModel, endpoint: URL, key: String
    ) async throws -> [Int: String] {
        var request = Self.deepLRequest(to: endpoint, key: key)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // With no source language, DeepL detects each text's. Its formatting is kept, so a label's capitals and
        // punctuation stay as read.
        var body: [String: Any] = ["text": batch.map(\.text), "target_lang": Self.deepLTarget(target), "preserve_formatting": true]
        if let source { body["source_lang"] = Self.deepLSource(source) }
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys, .withoutEscapingSlashes])
        let data = try await deepLAnswer(to: request, origin: model.origin)
        guard let answer = try? JSONDecoder().decode(DeepLTranslations.self, from: data), answer.translations.count == batch.count else {
            throw CloudReadingError.unexpectedAnswer
        }
        var translations: [Int: String] = [:]
        for (item, translation) in zip(batch, answer.translations) {
            let text = translation.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { translations[item.index] = text }
        }
        guard !translations.isEmpty || batch.isEmpty else { throw CloudReadingError.noTranslation }
        return translations
    }

    /// Checks that DeepL takes `model`'s key, and what its account has used, with `/v2/usage`, which counts no
    /// characters: Settings' Test, before the key is kept.
    /// - Throws: `CloudReadingError`, as `translate` does, or `CancellationError` when the calling task is cancelled.
    @concurrent
    public func deepLUsage(with model: CloudModel) async throws -> DeepLUsage {
        let (endpoint, host, key) = try connection(for: model)
        guard let key else { throw CloudReadingError.keyMissing }
        do {
            let request = Self.deepLRequest(to: endpoint.deletingLastPathComponent().appending(path: "usage"), key: key)
            let data = try await deepLAnswer(to: request, origin: model.origin)
            guard let usage = try? JSONDecoder().decode(DeepLUsage.self, from: data) else { throw CloudReadingError.unexpectedAnswer }
            return usage
        } catch {
            throw Self.failure(error, of: "key check", at: host)
        }
    }

    private static func deepLRequest(to url: URL, key: String) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue("DeepL-Auth-Key \(key)", forHTTPHeaderField: "Authorization")
        return request
    }

    /// The body of DeepL's answer to `request`. Holds a lease and a session of its own until it is in, as
    /// `streamedAnswer` does.
    private func deepLAnswer(to request: URLRequest, origin: String?) async throws -> Data {
        let lease = resources.acquire(.cloudReading)
        defer { lease.end() }
        let session = URLSession(configuration: makeConfiguration())
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(for: request, delegate: CloudRedirect(origin: origin))
        guard let http = response as? HTTPURLResponse else { throw CloudReadingError.unexpectedAnswer }
        guard !(200..<300).contains(http.statusCode) else { return data }
        // `failure` logs the error itself; the trace beside it names the request in DeepL's own logs, for a support ticket.
        Log.cloud.notice("DeepL answered \(http.statusCode, privacy: .public), trace \(http.value(forHTTPHeaderField: "X-Trace-ID") ?? "none", privacy: .public)")
        throw CloudReadingError.from(status: http.statusCode, body: data)
    }

    /// The language DeepL is asked for by `target`, as translation targets are stored ("ja", "zh-Hans"): the same, in
    /// whatever case, but for English and Portuguese, which DeepL translates into only by variant.
    static func deepLTarget(_ target: String) -> String {
        switch target {
        case "en": "EN-US"
        case "pt": "PT-BR"
        default: target
        }
    }

    /// The language DeepL is told the texts are in, by `source` as translation languages are stored ("en", "zh-Hans"):
    /// its base code alone, the only form DeepL takes for a source ("EN", "ZH").
    static func deepLSource(_ source: String) -> String {
        (Locale.Language(identifier: source).languageCode?.identifier ?? source).uppercased()
    }
}

private struct DeepLTranslations: Decodable {
    struct Translation: Decodable {
        let text: String
    }

    let translations: [Translation]
}
