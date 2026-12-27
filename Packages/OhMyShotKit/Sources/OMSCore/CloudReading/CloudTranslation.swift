import Foundation
import OSLog

/// Translating text read from a picture with a cloud model, in place of this Mac's translation (Settings › Text ›
/// Cloud translation, Docs/ocr.md › Translation with a cloud model): the texts go as a JSON array, each with the index
/// it is known by, and the translations are read back by those indices, however the model wrapped them.
///
/// Only text goes, never the picture. Neither the texts nor their translations are logged.
enum CloudTranslation {
    /// The most texts one request carries: a page's labels go together, so each is translated beside the others.
    static let batchTexts = 40
    /// About the most characters one request carries, so its answer streams in within seconds rather than a minute,
    /// and stays far under any service's length limit. A text longer than this goes alone.
    static let batchCharacters = 2_000
    /// How many requests of a long page are out at once.
    static let concurrentRequests = 3

    /// The texts with something to translate, in the order of their indices (reading order, for a picture's units),
    /// in the requests they go in.
    static func batches(of texts: [Int: String]) -> [[(index: Int, text: String)]] {
        var batches: [[(index: Int, text: String)]] = []
        var current: [(index: Int, text: String)] = []
        var characters = 0
        for index in texts.keys.sorted() {
            guard let text = texts[index], !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            if !current.isEmpty, current.count == batchTexts || characters + text.count > batchCharacters {
                batches.append(current)
                current = []
                characters = 0
            }
            current.append((index, text))
            characters += text.count
        }
        if !current.isEmpty { batches.append(current) }
        return batches
    }

    /// What the model is asked, each language by its English name and its identifier: "Chinese, Simplified (zh-Hans)".
    /// `source`: the language the texts are in, when it is known; else the model tells each text's.
    static func instruction(from source: String? = nil, into target: String) -> String {
        let name = Self.name(of: target)
        let from = source.map { " from \(Self.name(of: $0))" } ?? ""
        return [
            "Translate each text in the JSON array below\(from) into \(name). The texts were read, in reading order, from one screenshot: an app's window, a web page, or a document.",
            "Answer with only a JSON array, with no Markdown fence and nothing before or after it: one object for each text, in the same order, {\"i\": its i, \"text\": its translation}.",
            "Translate each text on its own, using the others only as context. Don’t merge, split, or leave out texts, and don’t explain or add anything.",
            "Keep numbers, names of products and people, code, commands, file names, URLs, email addresses, and LaTeX between $ signs exactly as written, and keep each text's line breaks.",
            "Give back a text that needs no translation, such as one already in \(name) or a name alone, as it is.",
        ].joined(separator: "\n")
    }

    /// A language as the instruction names it: "Chinese, Simplified (zh-Hans)", or its identifier alone when it has no
    /// English name.
    private static func name(of identifier: String) -> String {
        Locale(identifier: "en").localizedString(forIdentifier: identifier).map { "\($0) (\(identifier))" } ?? identifier
    }

    /// The request's one text: the instruction, then the texts as a JSON array of `{"i": index, "text": text}`.
    static func prompt(for batch: [(index: Int, text: String)], from source: String? = nil, into target: String) throws -> String {
        let items = batch.map { ["i": $0.index, "text": $0.text] as [String: Any] }
        let data = try JSONSerialization.data(withJSONObject: items, options: [.sortedKeys, .withoutEscapingSlashes])
        return instruction(from: source, into: target) + "\n\n" + String(decoding: data, as: UTF8.self)
    }

    /// The translations an answer holds for `batch`, by index. The array is found wherever the answer put it: in a
    /// code fence, among words before and after it, inside an object, or cut off at the length limit, when the items
    /// whole before the cut are taken. Each item's index is its `i` (or `index`, `id`), a number or a number written
    /// as text; an array of bare strings as long as the batch goes in its order. An index the batch didn't ask for, an
    /// index again, and a translation that is no text or is empty are passed over, and an index the answer leaves out is
    /// missing: its text stays as read.
    /// - Throws: `CloudReadingError.noTranslation` when nothing in the answer translates the batch.
    static func translations(in answer: String, of batch: [(index: Int, text: String)]) throws -> [Int: String] {
        let asked = Set(batch.map(\.index))
        var found: [Int: String] = [:]
        for item in items(in: answer, order: batch.map(\.index)) {
            guard let index = item.index, asked.contains(index), found[index] == nil else { continue }
            let text = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { found[index] = text }
        }
        guard !found.isEmpty || batch.isEmpty else { throw CloudReadingError.noTranslation }
        return found
    }

    /// DeepL and Lara supply one result per input, in request order, without indices.
    static func ordered(_ texts: [String], for batch: [(index: Int, text: String)]) throws -> [Int: String] {
        guard texts.count == batch.count else { throw CloudReadingError.unexpectedAnswer }
        var translations: [Int: String] = [:]
        for (item, text) in zip(batch, texts) {
            let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { translations[item.index] = text }
        }
        guard !translations.isEmpty || batch.isEmpty else { throw CloudReadingError.noTranslation }
        return translations
    }

    /// One translation an answer gave, and the index it gave it for, when it gave one.
    private struct Item {
        var index: Int?
        var text: String
    }

    /// Try the outside container first, even in a Markdown fence. A wrapper can identify which array holds the answer.
    private static func items(in answer: String, order: [Int]) -> [Item] {
        let candidates = [enclosed(in: answer, from: "[", to: "]"), enclosed(in: answer, from: "{", to: "}")]
            .compactMap { $0 }.sorted { $0.startIndex < $1.startIndex }
        let whole = candidates.lazy.compactMap { json($0).flatMap { items(of: $0, order: order) } }.first
        return whole ?? salvaged(from: answer)
    }

    /// The part of `text` from the first `open` to the last `close`, when it has both in that order.
    private static func enclosed(in text: String, from open: Character, to close: Character) -> Substring? {
        guard let start = text.firstIndex(of: open), let end = text.lastIndex(of: close), start < end else { return nil }
        return text[start...end]
    }

    /// The JSON value `text` is, if it is one.
    private static func json(_ text: Substring) -> Any? {
        try? JSONSerialization.jsonObject(with: Data(text.utf8))
    }

    /// The items in a JSON value: an array of them, an object holding such an array, an object of translations by
    /// index, or an item alone. Nil for anything else.
    private static func items(of value: Any, order: [Int]) -> [Item]? {
        if let array = value as? [Any] { return items(inArray: array, order: order) }
        return (value as? [String: Any]).flatMap { items(inObject: $0, order: order) }
    }

    /// An array's items: objects with their indices; or bare strings or objects without their indices, one for each
    /// text, in the texts' order.
    private static func items(inArray array: [Any], order: [Int]) -> [Item]? {
        if let strings = array as? [String] {
            return strings.count == order.count ? zip(order, strings).map { Item(index: $0, text: $1) } : nil
        }
        let items = array.compactMap { ($0 as? [String: Any]).flatMap(item(of:)) }
        if array.count == order.count, items.count == order.count, items.allSatisfy({ $0.index == nil }) {
            return zip(order, items).map { Item(index: $0, text: $1.text) }
        }
        return items.isEmpty ? nil : items
    }

    /// An object's items: itself as an item (without its index only when it answers the one text asked), the items of
    /// the array it holds, or its translations by index.
    private static func items(inObject object: [String: Any], order: [Int]) -> [Item]? {
        // A named result takes precedence over source text and metadata. An empty result stops
        // the caller from trying a different array inside the same, already parsed wrapper.
        if let translations = object["translations"] {
            return items(of: translations, order: order) ?? []
        }
        if let item = item(of: object), item.index != nil || order.count == 1 {
            return [Item(index: item.index ?? order[0], text: item.text)]
        }
        let byIndex = object.compactMap { key, value in
            Int(key.trimmingCharacters(in: .whitespaces)).flatMap { index in (value as? String).map { Item(index: index, text: $0) } }
        }
        if !byIndex.isEmpty { return byIndex }
        let arrays = object.values.compactMap { $0 as? [Any] }
        guard let only = arrays.first else { return nil }
        return arrays.count == 1 ? items(inArray: only, order: order) : []
    }

    /// An object read as an item: its translation as text under `text` or `translation`, and its index, if it gives
    /// one. Nil for an object whose index can't be read: where it goes can't be told, not even by its place.
    private static func item(of object: [String: Any]) -> Item? {
        guard let text = ["text", "translation", "translated"].lazy.compactMap({ object[$0] as? String }).first else { return nil }
        let given = ["i", "index", "id"].compactMap { object[$0] }
        let readable = given.lazy.compactMap(index(in:)).first
        guard readable != nil || given.isEmpty else { return nil }
        return Item(index: readable, text: text)
    }

    /// A JSON value read as an index: a whole number, or one written as text. Nil for anything else, true and false too.
    private static func index(in value: Any) -> Int? {
        if let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() { return Int(exactly: number.doubleValue) }
        return (value as? String).flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
    }

    /// The objects in text that isn't JSON as a whole (an array cut off at the length limit, inside an object or not,
    /// or items with words between them) that read as items with an index.
    private static func salvaged(from text: String) -> [Item] {
        var scanner = ObjectScanner()
        return text.indices.compactMap { position in
            scanner.read(text[position], at: position).flatMap { indexedItem(in: text[$0...position]) }
        }
    }

    /// The item an object written out in text reads as, when it gives its index.
    private static func indexedItem(in object: Substring) -> Item? {
        guard let item = (json(object) as? [String: Any]).flatMap(item(of:)), item.index != nil else { return nil }
        return item
    }

    /// Reads text a character at a time for the objects in it, however deep, each whole once its closing brace is read.
    /// Quotes count only inside an object, where they hold its strings.
    private struct ObjectScanner {
        /// Where each object begun and not yet closed begins, the innermost last.
        private var starts: [String.Index] = []
        private var inString = false
        private var escaped = false

        /// Reads the character at `position`: where the object it closes begins, when it closes one.
        mutating func read(_ character: Character, at position: String.Index) -> String.Index? {
            if inString {
                readInString(character)
            } else if character == "{" {
                starts.append(position)
            } else if character == "}" {
                return starts.popLast()
            } else if character == "\"" {
                inString = !starts.isEmpty
            }
            return nil
        }

        private mutating func readInString(_ character: Character) {
            if escaped {
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else {
                inString = character != "\""
            }
        }
    }
}

public extension CloudReader {
    /// Translates `texts`, each known by its index (a unit's, for a picture's text), into the language `target` names
    /// as translation targets are stored ("zh-Hans", "ja"), with `model`. `source`: the language the texts are in, named
    /// the same way, when the person said; nil leaves it to the service or model to tell each text's. A long list goes
    /// as several requests, a few at a time (`CloudTranslation.batches`); cancelling the task that awaits this stops
    /// them all.
    ///
    /// - Returns: The translations by index. An index the model left out, or answered with no text for, is missing, and
    ///   whoever shows the translation leaves that text as read, as it does one this Mac couldn't translate.
    /// - Throws: `CloudReadingError`, as `read` does (`.noTranslation` for an answer with no translation in it,
    ///   `.translationRefused` for a refusal), or `CancellationError` when the calling task is cancelled. One request
    ///   failing fails them all.
    @concurrent
    func translate(_ texts: [Int: String], from source: String? = nil, into target: String, with model: CloudModel) async throws -> [Int: String] {
        let (endpoint, host, key) = try connection(for: model)
        let batches = CloudTranslation.batches(of: texts)
        guard !batches.isEmpty else { return [:] }
        try Task.checkCancellation()

        let started = ContinuousClock.now
        let characters = batches.joined().reduce(0) { $0 + $1.text.count }
        Log.cloud.notice("Cloud translation at \(host, privacy: .private) with \(model.model, privacy: .public) from \(source ?? "each text's language", privacy: .public) into \(target, privacy: .public) started: \(texts.count, privacy: .public) texts, \(characters, privacy: .public) characters, \(batches.count, privacy: .public) requests")
        do {
            // Lara Translate's access key is traded for a token once, which each request carries in the key's place.
            let key = model.preset == .lara ? try await laraToken(for: model, endpoint: endpoint, key: key) : key
            let translations = try await withThrowingTaskGroup(of: [Int: String].self) { group in
                var waiting = batches[...]
                for _ in 0..<min(CloudTranslation.concurrentRequests, waiting.count) {
                    let batch = waiting.removeFirst()
                    group.addTask { try await self.translate(batch, from: source, into: target, with: model, endpoint: endpoint, key: key) }
                }
                var translations: [Int: String] = [:]
                while let found = try await group.next() {
                    translations.merge(found) { first, _ in first }
                    if let batch = waiting.popFirst() {
                        group.addTask { try await self.translate(batch, from: source, into: target, with: model, endpoint: endpoint, key: key) }
                    }
                }
                return translations
            }
            Log.cloud.notice("Cloud translation at \(host, privacy: .private) answered: \(translations.count, privacy: .public) of \(texts.count, privacy: .public) texts translated in \(String(describing: ContinuousClock.now - started), privacy: .public)")
            return translations
        } catch {
            throw Self.failure(error, of: "translation", at: host)
        }
    }

    /// One request's translations. `key` is the service's, or for Lara Translate the token it was traded for.
    private func translate(
        _ batch: [(index: Int, text: String)], from source: String?, into target: String, with model: CloudModel, endpoint: URL, key: String?
    ) async throws -> [Int: String] {
        guard let preset = model.preset, preset.onlyTranslates else {
            return try await modelTranslate(batch, from: source, into: target, with: model, endpoint: endpoint, key: key)
        }
        guard let key else { throw CloudReadingError.keyMissing }
        if preset == .lara {
            return try await laraTranslate(batch, from: source, into: target, with: model, endpoint: endpoint, token: key)
        }
        return try await deepLTranslate(batch, from: source, into: target, with: model, endpoint: endpoint, key: key)
    }

    /// One request's translations from a model, asked with the texts by index (`CloudTranslation.prompt(for:from:into:)`).
    private func modelTranslate(
        _ batch: [(index: Int, text: String)], from source: String?, into target: String, with model: CloudModel, endpoint: URL, key: String?
    ) async throws -> [Int: String] {
        let prompt = try CloudTranslation.prompt(for: batch, from: source, into: target)
        let request = try Self.request(for: model, endpoint: endpoint, key: key, parts: [.text(prompt)])
        let answer = try await streamedAnswer(to: request, from: model, progress: nil)
        do {
            try answer.checkAnswered()
        } catch CloudReadingError.refused(let detail) {
            throw CloudReadingError.translationRefused(detail)
        }
        return try CloudTranslation.translations(in: answer.text, of: batch)
    }
}
