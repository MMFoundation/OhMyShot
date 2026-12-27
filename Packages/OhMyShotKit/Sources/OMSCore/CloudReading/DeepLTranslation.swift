import Foundation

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
        let data = try await bufferedAnswer(to: request, origin: model.origin, traceDeepL: true)
        guard let answer = try? JSONDecoder().decode(DeepLTranslations.self, from: data) else {
            throw CloudReadingError.unexpectedAnswer
        }
        return try CloudTranslation.ordered(answer.translations.map(\.text), for: batch)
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
            let data = try await bufferedAnswer(to: request, origin: model.origin, traceDeepL: true)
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
