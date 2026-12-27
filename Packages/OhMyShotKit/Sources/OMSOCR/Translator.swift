import Foundation
import NaturalLanguage
// The framework predates strict concurrency: its sessions and availability checks carry no Sendable
// annotations, though they are meant to be awaited from anywhere.
@preconcurrency import Translation

/// Translates recognized text with the system's on-device models (the Translation framework). Each unit's
/// language is detected on its own, so on a page of Chinese and English with a Chinese target only the
/// English is translated. Simplified and Traditional Chinese, which the framework does not translate
/// between, are converted character by character (ICU's Hans–Hant transform).
///
/// An actor, because sessions are not safe to share and each language pair's first session loads a
/// model (about 0.8 s, measured): sessions are kept per pair for the life of the translator. macOS 15 hands a
/// session only to a SwiftUI view that asks for one (`translationTask`), so there the translator's `host` holds them.
public actor Translator {
    public struct Outcome: Sendable, Equatable {
        /// The language translated into: the one asked for, or the one chosen for the page.
        public var target: Locale.Language
        /// Translated text by unit index, for the units that were translated.
        public var translations: [Int: String] = [:]
        /// The languages translated from.
        public var sources: [Locale.Language] = []
        /// Units already in the target language, left as they are.
        public var inTarget: [Int] = []
        /// Languages the system can translate once their model is downloaded.
        public var needsDownload: [Locale.Language] = []
        /// Languages the system cannot translate into the target at all.
        public var unsupported: [Locale.Language] = []
    }

    /// Translates texts, each known by its index, from the language `source` names, nil for the model to tell each text's,
    /// into the one `target` names, both as `identifier(of:)` gives them ("zh-Hans"), with a cloud model the app sets up
    /// (`CloudReader.translate`): the translations by index, an index left out for a text the model didn't translate.
    public typealias Cloud = @Sendable (_ texts: [Int: String], _ source: String?, _ target: String) async throws -> [Int: String]

    /// Where the system's sessions come from on macOS 15, which hands one only to a SwiftUI view that asks for it
    /// (`translationTask`): the app keeps such views out of sight (`SystemTranslationHost`). macOS 26 and later let a
    /// translator make its own (`TranslationSession(installedSource:target:)`), and a host is never asked there.
    public struct SessionHost: Sendable {
        /// Translates texts, each known by its identifier, from one language into another, both installed: the
        /// translations by identifier, an identifier left out for a text the system gave nothing back for.
        public var translate: @Sendable (_ texts: [(id: String, text: String)], _ source: Locale.Language, _ target: Locale.Language) async throws -> [String: String]
        /// Lets go of the sessions, and with them the system's loaded models.
        public var release: @Sendable () async -> Void

        public init(
            translate: @escaping @Sendable (_ texts: [(id: String, text: String)], _ source: Locale.Language, _ target: Locale.Language) async throws -> [String: String],
            release: @escaping @Sendable () async -> Void
        ) {
            self.translate = translate
            self.release = release
        }
    }

    /// The system's models can't be reached: on macOS 15 a session needs a host to hold it, and there was none, or it
    /// was never handed one.
    public struct SessionUnavailable: Error {
        public init() {}
    }

    private var sessions: [String: TranslationSession] = [:]
    private let host: SessionHost?
    /// Whether the translator makes its own sessions, as it can on macOS 26 and later; else `host` holds them.
    private let ownsSessions: Bool
    /// Whether the system translates one language into another here: installed, a download away, or not at all.
    private let status: @Sendable (_ source: Locale.Language, _ target: Locale.Language) async -> LanguageAvailability.Status

    /// The text of `units` one to a line, translated where `outcome` translated it, as read elsewhere,
    /// with the ranges that were translated (UTF-16), so they can be marked as in the target language.
    public nonisolated static func text(of units: [TranslationUnit], _ outcome: Outcome) -> (text: String, translated: [NSRange]) {
        let output = NSMutableString()
        var translated: [NSRange] = []
        for index in units.indices {
            if index > 0 { output.append("\n") }
            // A list item's bullet, taken off its text so it was not translated, comes back in front of it.
            if units[index].bulleted { output.append(Bullets.drawnMark) }
            let piece = outcome.translations[index] ?? units[index].text
            if outcome.translations[index] != nil { translated.append(NSRange(location: output.length, length: (piece as NSString).length)) }
            output.append(piece)
        }
        return (output as String, translated)
    }

    /// `text`, each line `units` were made of (`TranslationUnits.lines(of:)`) translated where `outcome` translated it,
    /// every other line, blank ones too, as it was.
    public nonisolated static func text(of text: String, lines units: [TranslationUnit], _ outcome: Outcome) -> String {
        var lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        for (index, unit) in units.enumerated() {
            guard let translation = outcome.translations[index], let line = unit.lines.first, lines.indices.contains(line) else { continue }
            lines[line] = (unit.bulleted ? Bullets.drawnMark : "") + translation
        }
        return lines.joined(separator: "\n")
    }

    /// `host`: where the system's sessions come from on macOS 15 (`SessionHost`); without one, text in a language
    /// already installed can't be translated there, and the translation fails with `SessionUnavailable`.
    public init(host: SessionHost? = nil) {
        let ownsSessions = if #available(macOS 26, *) { true } else { false }
        self.init(host: host, ownsSessions: ownsSessions) { source, target in
            await LanguageAvailability().status(from: source, to: target)
        }
    }

    /// A translator that asks `status` whether each language translates, and makes its own sessions only when
    /// `ownsSessions`: so the way macOS 15 goes can be taken on any Mac.
    init(
        host: SessionHost?, ownsSessions: Bool,
        status: @escaping @Sendable (_ source: Locale.Language, _ target: Locale.Language) async -> LanguageAvailability.Status
    ) {
        self.host = host
        self.ownsSessions = ownsSessions
        self.status = status
    }

    public func automaticTarget(for units: [TranslationUnit], preferred: [Locale.Language] = Translator.preferredLanguages()) -> Locale.Language {
        let texts = units.filter { $0.skip == nil }.map(\.text)
        let readings = Self.languages(of: texts, preferred: preferred)
        return Self.automaticTarget(for: zip(texts, readings).map { ($0, $1.language) }, preferred: preferred)
    }

    /// The languages the system translates, for a target menu.
    @concurrent
    public static func supportedLanguages() async -> [Locale.Language] {
        await LanguageAvailability().supportedLanguages
    }

    /// Translates every unit that is not skipped into `target`, or, when it is nil, into the first of
    /// `preferred` that most of the text is not already in: with English and Chinese preferred, an
    /// English page is translated into Chinese and a Chinese one into English. `language`: the language the text is
    /// in, when the person said; else each unit's is detected.
    public func translate(
        _ units: [TranslationUnit], to target: Locale.Language?, from language: Locale.Language? = nil,
        preferred: [Locale.Language] = Translator.preferredLanguages()
    ) async throws -> Outcome {
        let candidates = units.indices.filter { units[$0].skip == nil }
        let readings = Self.readings(of: candidates.map { units[$0].text }, in: language, preferred: preferred)
        let detected = readings.enumerated().map { (index: candidates[$0], language: $1.language) }
        let confident = Set(readings.indices.filter { readings[$0].confident }.map { candidates[$0] })
        let target = target ?? Self.automaticTarget(for: detected.map { (units[$0.index].text, $0.language) }, preferred: preferred)
        var outcome = Outcome(target: target)
        var groups: [Locale.Language: [Int]] = [:]
        var order: [Locale.Language] = []
        for (index, language) in detected {
            guard let source = language else { continue }
            if Self.isSame(source, target) || Self.isBilingual(units[index].text, in: target) {
                outcome.inTarget.append(index)
            } else if let transform = Self.chineseTransform(from: source, to: target) {
                outcome.translations[index] = units[index].text.applyingTransform(transform, reverse: false) ?? units[index].text
                if !outcome.sources.contains(source) { outcome.sources.append(source) }
            } else {
                if groups[source] == nil { order.append(source) }
                groups[source, default: []].append(index)
            }
        }
        var scraps: [Locale.Language] = []
        for source in order {
            guard let indices = groups[source] else { continue }
            let status = await status(source, target)
            // A scrap in a language not downloaded (a misread icon, a status bar) is left as read rather
            // than worth a download: only a line's worth of text read with confidence asks for one.
            if status == .supported, indices.filter(confident.contains).reduce(0, { $0 + Self.weight(units[$1].text) }) < 16 {
                scraps.append(source)
                continue
            }
            switch status {
            case .installed:
                let (batches, singles) = Self.batches(of: indices, in: units)
                var texts = singles.map { (id: "u\($0)", text: units[$0].text) }
                texts += batches.indices.map { batch in (id: "b\(batch)", text: batches[batch].map { units[$0].text }.joined(separator: " | ")) }
                func finished(_ translation: String, of index: Int) -> String {
                    Self.finished(translation, of: units[index], into: target)
                }
                var unsplit: [Int] = []
                for (identifier, translation) in try await translations(of: texts, from: source, to: target) {
                    guard let number = Int(identifier.dropFirst()) else { continue }
                    if identifier.hasPrefix("u") {
                        outcome.translations[number] = finished(translation, of: number)
                        continue
                    }
                    let members = batches[number]
                    let pieces = translation.split(separator: "|", omittingEmptySubsequences: false)
                        .map { $0.trimmingCharacters(in: .whitespaces) }
                    guard pieces.count == members.count, !pieces.contains(where: \.isEmpty) else {
                        unsplit += members
                        continue
                    }
                    for (index, piece) in zip(members, pieces) { outcome.translations[index] = finished(piece, of: index) }
                }
                // A batch that came back with its pieces merged or split: one by one after all.
                if !unsplit.isEmpty {
                    let retries = unsplit.sorted().map { (id: String($0), text: units[$0].text) }
                    for (identifier, translation) in try await translations(of: retries, from: source, to: target) {
                        guard let index = Int(identifier) else { continue }
                        outcome.translations[index] = finished(translation, of: index)
                    }
                }
                outcome.sources.append(source)
            case .supported:
                outcome.needsDownload.append(source)
            case .unsupported:
                outcome.unsupported.append(source)
            @unknown default:
                outcome.unsupported.append(source)
            }
        }
        // Scraps were all there was: say what they need rather than nothing at all.
        if outcome.translations.isEmpty, outcome.needsDownload.isEmpty { outcome.needsDownload = scraps }
        return outcome
    }

    /// Translates as `translate(_:to:from:preferred:)` does, with `cloud` in place of the system's models: the target is
    /// chosen the same way, and every unit that is not skipped and not surely in it already goes, in whatever language
    /// it is, whether the system translates that language or not, so nothing needs a download. A word or two read as the
    /// target only by a guess goes too, for the model to tell (`isSurely`); given back as it was, it is in the target.
    /// A unit the model leaves out stays as read. `language`: the language the text is in, when the person said; the
    /// model is told so, and otherwise tells each text's itself.
    /// - Throws: What `cloud` throws. The system's models don't stand in here: whoever asked says why and translates
    ///   with them (`translate(_:to:from:preferred:)`), as a cloud reading that fails leaves this Mac's.
    public func translate(
        _ units: [TranslationUnit], to target: Locale.Language?, from language: Locale.Language? = nil,
        preferred: [Locale.Language] = Translator.preferredLanguages(), with cloud: Cloud
    ) async throws -> Outcome {
        let candidates = units.indices.filter { units[$0].skip == nil }
        let readings = Self.readings(of: candidates.map { units[$0].text }, in: language, preferred: preferred)
        let target = target ?? Self.automaticTarget(for: zip(candidates, readings).map { (units[$0].text, $1.language) }, preferred: preferred)
        var outcome = Outcome(target: target)
        var texts: [Int: String] = [:]
        // Let the model identify unknown languages and check tentative guesses of the target language.
        var sources: [Int: Locale.Language] = [:]
        for (index, reading) in zip(candidates, readings) {
            let text = units[index].text
            if let source = reading.language {
                if Self.isSurely(text, in: target, readAs: source, confident: reading.confident, preferred: preferred) {
                    outcome.inTarget.append(index)
                    continue
                }
                if !Self.isSame(source, target) { sources[index] = source }
            } else if !text.contains(where: \.isLetter) {
                // Edited paragraphs can reach us without a skip reason. Keep standalone numbers and symbols local.
                continue
            }
            texts[index] = text
        }
        guard !texts.isEmpty else { return outcome }
        let translated = try await cloud(texts, language.map(Self.identifier(of:)), Self.identifier(of: target))
        for index in texts.keys.sorted() {
            guard let translation = translated[index] else { continue }
            Self.take(translation, of: units[index], at: index, from: sources[index], into: &outcome)
        }
        outcome.inTarget.sort()
        return outcome
    }

    /// Whether `text`, read as `source`, is surely in `target` already, so a cloud model needn't be asked: a bilingual
    /// label with a part in it, or read as the target with confidence or by its characters (Chinese, Japanese, Korean).
    /// A word or two in Latin letters is read as the page's language or a preferred one only by a guess ("Bonjour" as
    /// English), which the model can tell apart.
    static func isSurely(
        _ text: String, in target: Locale.Language, readAs source: Locale.Language, confident: Bool, preferred: [Locale.Language]
    ) -> Bool {
        if isBilingual(text, in: target) { return true }
        return isSame(source, target) && (confident || writtenLanguage(of: text, preferred: preferred) != nil)
    }

    /// With no known source distinct from the target, an unchanged answer counts as already in the target.
    /// For a translated unit, use the likeliest other language when Natural Language can identify one.
    private static func take(
        _ translation: String, of unit: TranslationUnit, at index: Int, from source: Locale.Language?, into outcome: inout Outcome
    ) {
        if source == nil, translation == unit.text.trimmingCharacters(in: .whitespacesAndNewlines) {
            outcome.inTarget.append(index)
            return
        }
        outcome.translations[index] = finished(translation, of: unit, into: outcome.target)
        guard let source = source ?? likeliestLanguage(of: unit.text, besides: outcome.target),
              !outcome.sources.contains(where: { isSame($0, source) }) else { return }
        outcome.sources.append(source)
    }

    /// The language Natural Language finds `text` likeliest to be in, other than `language`.
    static func likeliestLanguage(of text: String, besides language: Locale.Language) -> Locale.Language? {
        let recognizer = NLLanguageRecognizer()
        recognizer.languageConstraints = constraints
        recognizer.processString(text)
        return recognizer.languageHypotheses(withMaximum: 3).sorted { $0.value > $1.value }
            .map { Locale.Language(identifier: $0.key.rawValue) }
            .first { !isSame($0, language) }
    }

    /// A unit's translation as it is shown: tidied for the target, and with the unit's formulas as it wrote them.
    static func finished(_ translation: String, of unit: TranslationUnit, into target: Locale.Language) -> String {
        let tidied = tidied(translation, into: target)
        return unit.hasMath ? restoringMath(tidied, from: unit.text) : tidied
    }

    /// Lets go of the sessions, and with them the system's loaded models, when no translation is near.
    public func releaseSessions() async {
        sessions = [:]
        await host?.release()
    }

    /// The system's translations of `texts`, each known by its identifier, from `source` into `target`, both installed:
    /// with a session of the translator's own on macOS 26 and later, else with one its host holds.
    private func translations(
        of texts: [(id: String, text: String)], from source: Locale.Language, to target: Locale.Language
    ) async throws -> [String: String] {
        if ownsSessions, #available(macOS 26, *) {
            return try await Self.translations(of: texts, with: session(from: source, to: target))
        }
        guard let host else { throw SessionUnavailable() }
        return try await host.translate(texts, source, target)
    }

    /// `session`'s translations of `texts`, each known by its identifier: an identifier left out for a text the system
    /// gave nothing back for.
    public static func translations(of texts: [(id: String, text: String)], with session: TranslationSession) async throws -> [String: String] {
        let requests = texts.map { TranslationSession.Request(sourceText: $0.text, clientIdentifier: $0.id) }
        var translated: [String: String] = [:]
        for response in try await session.translations(from: requests) {
            if let identifier = response.clientIdentifier { translated[identifier] = response.targetText }
        }
        return translated
    }

    @available(macOS 26, *)
    private func session(from source: Locale.Language, to target: Locale.Language) -> TranslationSession {
        let key = "\(source.maximalIdentifier)>\(target.maximalIdentifier)"
        if let session = sessions[key] { return session }
        let session = TranslationSession(installedSource: source, target: target)
        sessions[key] = session
        return session
    }

    /// Short units (labels, cells, buttons) go together, " | " between them: alone, "Open" comes back
    /// as "户外" (outdoors) and "Free" as "未受困的" (not trapped); in a row with others, as "打开" and
    /// "免费", with every separator kept (measured on twelve lists of labels). Up to twenty to a batch,
    /// so a batch that comes back mangled costs little to redo.
    static func batches(of indices: [Int], in units: [TranslationUnit]) -> (batches: [[Int]], singles: [Int]) {
        let short = indices.filter { isShort(units[$0].text) }
        guard short.count >= 2 else { return ([], indices) }
        let batches = stride(from: 0, to: short.count, by: 20).map { Array(short[$0..<min($0 + 20, short.count)]) }
        return (batches, indices.filter { !short.contains($0) })
    }

    /// A label rather than a sentence: five words or fewer (a Han or kana character counted as half a
    /// word), no sentence ending inside it, and no bar to confuse the batch.
    static func isShort(_ text: String) -> Bool {
        guard text.count <= 40, !text.contains("|"), !text.contains("\n") else { return false }
        let words = text.split(whereSeparator: \.isWhitespace).count
        let square = text.count(where: Script.isHanOrKana)
        let inside = text.trimmingCharacters(in: .whitespaces).dropLast()
        let endsSentenceInside = inside.contains { "。！？".contains($0) } || text.range(of: #"[.!?]\s+\S"#, options: .regularExpression) != nil
        return Double(words) + Double(square) / 2 <= 5 && !endsSentenceInside
    }

    /// A bilingual label: one part in Latin and one in another script, side by side, one of them in the
    /// target language ("发布说明 Release Notes", "价格 Price" into Chinese or English); translated, it
    /// would only say the same thing twice. A word of one script inside a sentence of the other
    /// ("按住 Option 再松开鼠标", "Open the 设置 panel") makes three parts, and is translated as usual.
    /// The part's language is checked, not only its script: kanji are Chinese characters too.
    static func isBilingual(_ text: String, in target: Locale.Language) -> Bool {
        var parts: [(latin: Bool, text: String, weight: Int)] = []
        for character in text {
            guard character.isLetter else {
                if !parts.isEmpty { parts[parts.count - 1].text.append(character) }
                continue
            }
            let latin = character.unicodeScalars.allSatisfy { $0.value < 0x250 || (0x1E00...0x1EFF).contains($0.value) }
            let weight = Script.isCJK(character) ? 2 : 1
            if let last = parts.last, last.latin == latin {
                parts[parts.count - 1].text.append(character)
                parts[parts.count - 1].weight += weight
            } else {
                parts.append((latin, String(character), weight))
            }
        }
        guard parts.count == 2 else { return false }
        let total = parts[0].weight + parts[1].weight
        // Each a fair share: not a lone letter beside a sentence.
        guard parts.allSatisfy({ Double($0.weight) >= Double(total) * 0.2 }) else { return false }
        return parts.contains { part in
            part.text.contains(where: { isWritten($0, in: target) }) && isPlausibly(part.text, in: target)
        }
    }

    /// Whether `text` may well be in `language`: a word or two ("Plan", "套餐") reads as several
    /// languages at once, so the question is whether it is one of them, not the likeliest.
    static func isPlausibly(_ text: String, in language: Locale.Language) -> Bool {
        let recognizer = NLLanguageRecognizer()
        recognizer.languageConstraints = constraints
        recognizer.processString(text)
        return recognizer.languageHypotheses(withMaximum: 5).contains { candidate, probability in
            probability >= 0.2 && isSame(Locale.Language(identifier: candidate.rawValue), language)
        }
    }

    /// Whether `character` is a letter of the script `language` is written in.
    private static func isWritten(_ character: Character, in language: Locale.Language) -> Bool {
        guard character.isLetter, let value = character.unicodeScalars.first?.value else { return false }
        let han = (0x3400...0x4DBF).contains(value) || (0x4E00...0x9FFF).contains(value) || (0xF900...0xFAFF).contains(value) || (0x20000...0x2FA1F).contains(value)
        switch language.languageCode {
        case .chinese: return han
        case .japanese: return han || (0x3040...0x30FF).contains(value)
        case .korean: return Script.isHangul(character)
        case .russian, .ukrainian: return (0x0400...0x04FF).contains(value)
        case .arabic: return (0x0600...0x06FF).contains(value)
        case .thai: return (0x0E00...0x0E7F).contains(value)
        case .hindi: return (0x0900...0x097F).contains(value)
        default: return value < 0x250 || (0x1E00...0x1EFF).contains(value)
        }
    }

    /// A translation into Chinese or Japanese without the spaces the model leaves between sentences
    /// ("即可。 捕获"): between two square characters, Han, kana, or full-width punctuation.
    static func tidied(_ text: String, into target: Locale.Language) -> String {
        guard target.languageCode == .chinese || target.languageCode == .japanese else { return text }
        let characters = Array(text)
        var output = ""
        var index = 0
        while index < characters.count {
            if characters[index] == " ", let previous = output.last, Script.isHanKanaOrFullWidthMark(previous) {
                var end = index
                while end < characters.count, characters[end] == " " { end += 1 }
                if end < characters.count, Script.isHanKanaOrFullWidthMark(characters[end]) {
                    index = end
                    continue
                }
            }
            output.append(characters[index])
            index += 1
        }
        return output
    }

    /// `translated` with each formula the translator changed put back as `source` wrote it. The system's models keep a
    /// formula's LaTeX as it is and move it where the sentence needs it: so they did in eighteen of nineteen sentences
    /// with formulas, from and into English, Chinese, and Japanese; the nineteenth lost a trailing space command
    /// (`$a\,b\,$` came back as `$a\,b$`). A formula of the translation that the source holds stays; one that it doesn't
    /// takes the source's formula near it (a few characters apart) when that is the only one near, and stays as
    /// translated otherwise. Formulas are matched by their text, never by their order: a translation may put them in
    /// another.
    static func restoringMath(_ translated: String, from source: String) -> String {
        var unused = source.matches(of: TextAssembler.mathSpan).map { String($0.output) }
        let found = translated.matches(of: TextAssembler.mathSpan)
        guard !unused.isEmpty, !found.isEmpty else { return translated }
        var kept = Set<Int>()
        for (index, match) in found.enumerated() {
            guard let at = unused.firstIndex(of: String(match.output)) else { continue }
            unused.remove(at: at)
            kept.insert(index)
        }
        var result = ""
        var rest = translated.startIndex
        for (index, match) in found.enumerated() {
            result += translated[rest..<match.range.lowerBound]
            rest = match.range.upperBound
            let text = String(match.output)
            let near = kept.contains(index) ? [] : unused.indices.filter { other in
                editDistance(text, unused[other]) <= max(2, max(text.count, unused[other].count) / 4)
            }
            if near.count == 1 {
                result += unused.remove(at: near[0])
            } else {
                result += text
            }
        }
        return result + translated[rest...]
    }

    /// How many characters are put in, taken out, or changed to make `a` into `b`.
    static func editDistance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        guard !a.isEmpty else { return b.count }
        var previous = Array(0...b.count)
        for i in 1...a.count {
            var row = [i] + Array(repeating: 0, count: b.count)
            for j in stride(from: 1, through: b.count, by: 1) {
                row[j] = min(previous[j] + 1, row[j - 1] + 1, previous[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            }
            previous = row
        }
        return previous[b.count]
    }

    // MARK: Languages

    /// The person's preferred languages, as translation targets.
    public static func preferredLanguages() -> [Locale.Language] {
        var languages: [Locale.Language] = []
        for identifier in Locale.preferredLanguages {
            let language = normalized(Locale.Language(identifier: identifier))
            if !languages.contains(where: { isSame($0, language) }) { languages.append(language) }
        }
        return languages
    }

    /// The languages to offer as targets, once each (one English, Simplified and Traditional Chinese
    /// apart), by name in `locale`.
    @concurrent
    public static func targets(in locale: Locale = .current) async -> [Locale.Language] {
        var languages: [Locale.Language] = []
        for language in await LanguageAvailability().supportedLanguages.map(normalized) where !languages.contains(where: { isSame($0, language) }) {
            languages.append(language)
        }
        return languages.sorted { name(of: $0, in: locale).localizedStandardCompare(name(of: $1, in: locale)) == .orderedAscending }
    }

    /// A language as it is stored and named: its code alone, with the script for Chinese ("zh-Hans",
    /// "zh-Hant"); the framework's own list has "zh" and "zh-TW", "en" and "en-GB".
    public static func normalized(_ language: Locale.Language) -> Locale.Language {
        guard let code = language.languageCode else { return language }
        guard code == .chinese else { return Locale.Language(languageCode: code) }
        return Locale.Language(languageCode: .chinese, script: chineseScript(language) ?? .hanSimplified)
    }

    /// The identifier a language is stored and named by: "en", "ja", "zh-Hans".
    public static func identifier(of language: Locale.Language) -> String {
        let normal = normalized(language)
        guard let code = normal.languageCode else { return language.minimalIdentifier }
        guard code == .chinese, let script = normal.script else { return code.identifier }
        return "\(code.identifier)-\(script.identifier)"
    }

    /// The language's name in `locale`: "简体中文", "English".
    public static func name(of language: Locale.Language, in locale: Locale = .current) -> String {
        let identifier = identifier(of: language)
        return locale.localizedString(forIdentifier: identifier) ?? identifier
    }

    /// The first preferred language most of the text is not already in. Characters are counted, a Han
    /// or kana one as two letters (about a word, as in the assembler).
    static func automaticTarget(for texts: [(text: String, language: Locale.Language?)], preferred: [Locale.Language]) -> Locale.Language {
        let total = texts.reduce(0) { $0 + weight($1.text) }
        for language in preferred {
            let already = texts.filter { $0.language.map { isSame($0, language) } == true }.reduce(0) { $0 + weight($1.text) }
            if total == 0 || Double(already) < Double(total) * 0.5 { return language }
        }
        return preferred.first ?? Locale.Language(languageCode: .english)
    }

    /// The language of each of `texts`: `language` for all of them, as sure as can be, when the person said which;
    /// else as `languages(of:preferred:)` detects it.
    static func readings(
        of texts: [String], in language: Locale.Language?, preferred: [Locale.Language]
    ) -> [(language: Locale.Language?, confident: Bool)] {
        guard let language else { return languages(of: texts, preferred: preferred) }
        return texts.map { _ in (language, true) }
    }

    /// The language of each text, as the page has it, and whether it was read with confidence.
    ///
    /// Text mostly in Chinese, Japanese, or Korean characters is told by them (`writtenLanguage`). Other
    /// text is read by Natural Language, but a short text says little about its language: in a small
    /// selection "moraxcheng" and "Oct" read as Polish and "Grok" as Vietnamese, and a language not
    /// downloaded then left the whole selection untranslated. So only a confident reading of a text long
    /// enough counts on its own; the others take the page's confident language that writes their letters,
    /// or else the first preferred language that does (English, for Latin letters, on most Macs), or else
    /// their own reading. An icon read as kana among stray letters ("2っaくコiく") is not confident.
    static func languages(of texts: [String], preferred: [Locale.Language] = preferredLanguages()) -> [(language: Locale.Language?, confident: Bool)] {
        var hints: [NLLanguage: Double] = [:]
        for language in constraints {
            let rank = preferred.firstIndex { isSame($0, Locale.Language(identifier: language.rawValue)) }
            hints[language] = rank.map { $0 == 0 ? 0.6 : 0.3 } ?? 0.02
        }
        let readings = texts.map { text -> (language: Locale.Language?, confident: Bool) in
            if let (language, pure) = writtenLanguage(of: text, preferred: preferred) {
                return (language, pure && weight(text) >= 8)
            }
            let recognizer = NLLanguageRecognizer()
            recognizer.languageConstraints = constraints
            // The preferred languages are likelier to begin with: names and listings that read a little
            // like Indonesian or Polish lean back to them, while a sentence in another language still wins.
            recognizer.languageHints = hints
            // Names of files and handles say nothing about a language ("tsconfig.json" reads as
            // Indonesian): only the words are read, and only enough of them make a confident reading.
            let words = text.split(whereSeparator: \.isWhitespace).filter { !TranslationUnits.isIdentifier($0) && $0.contains(where: \.isLetter) }.joined(separator: " ")
            recognizer.processString(words.isEmpty ? text : words)
            guard let (best, probability) = recognizer.languageHypotheses(withMaximum: 1).first else { return (nil, false) }
            let language = Locale.Language(identifier: best.rawValue)
            // Mostly in the language's own script.
            let characters = text.filter { !$0.isWhitespace }
            let pure = Double(characters.filter { isWritten($0, in: language) }.count) >= Double(characters.count) * 0.7
            return (language, probability >= 0.75 && weight(words) >= 8 && pure)
        }
        // The page's languages: those of the confident readings, each with a fair share of the text.
        var shares: [(language: Locale.Language, weight: Int)] = []
        for (text, reading) in zip(texts, readings) where reading.confident {
            guard let language = reading.language else { continue }
            if let index = shares.firstIndex(where: { isSame($0.language, language) }) {
                shares[index].weight += weight(text)
            } else {
                shares.append((language, weight(text)))
            }
        }
        let total = shares.reduce(0) { $0 + $1.weight }
        let page = shares.filter { Double($0.weight) >= Double(total) * 0.15 }.sorted { $0.weight > $1.weight }.map(\.language)
        return zip(texts, readings).map { text, reading in
            // Confident, or told by its characters (only short): it stands.
            if reading.confident || writtenLanguage(of: text, preferred: preferred) != nil { return reading }
            let letters = text.filter(\.isLetter)
            guard !letters.isEmpty else { return reading }
            let writer = (page + preferred).first { language in
                Double(letters.filter { isWritten($0, in: language) }.count) >= Double(letters.count) * 0.5
            }
            return (writer ?? reading.language, false)
        }
    }

    /// The language of text mostly in Chinese, Japanese, or Korean characters (each counted as two
    /// letters), told by them: kana is Japanese, Hangul Korean, Han alone Chinese, Traditional when it
    /// has characters only Traditional writes, Simplified when it has characters only Simplified writes,
    /// else the preferred Chinese. `pure`: those characters are most of its letters, as in real text and
    /// not in an icon read as kana beside stray Latin letters. Nil for text mostly in other scripts.
    static func writtenLanguage(of text: String, preferred: [Locale.Language]) -> (language: Locale.Language, pure: Bool)? {
        var square = 0
        var squareLetters = 0
        var otherLetters = 0
        var kana = false
        var hangul = false
        for character in text where character.isLetter {
            let value = character.unicodeScalars.first?.value ?? 0
            if (0x3041...0x3096).contains(value) || (0x30A1...0x30FA).contains(value) {
                kana = true
            } else if Script.isHangul(character) {
                hangul = true
            } else if !Script.isCJK(character) {
                otherLetters += 1
                continue
            }
            square += 2
            squareLetters += 1
        }
        guard square > 0, square >= otherLetters else { return nil }
        let pure = Double(squareLetters) >= Double(squareLetters + otherLetters) * 0.7
        if kana { return (Locale.Language(identifier: "ja"), pure) }
        if hangul { return (Locale.Language(identifier: "ko"), pure) }
        if text.applyingTransform(StringTransform("Hant-Hans"), reverse: false) != text {
            return (Locale.Language(identifier: "zh-Hant"), pure)
        }
        if text.applyingTransform(StringTransform("Hans-Hant"), reverse: false) != text {
            return (Locale.Language(identifier: "zh-Hans"), pure)
        }
        return (preferred.first { $0.languageCode == .chinese } ?? Locale.Language(identifier: "zh-Hans"), pure)
    }

    /// Letters, a Han or kana character counted as two.
    private static func weight(_ text: String) -> Int {
        text.reduce(0) { $0 + (Script.isCJK($1) ? 2 : ($1.isLetter ? 1 : 0)) }
    }

    /// What Natural Language may answer: languages the Translation framework works with.
    private static let constraints: [NLLanguage] = [
        .english, .simplifiedChinese, .traditionalChinese, .japanese, .korean, .french, .german, .spanish,
        .italian, .portuguese, .russian, .arabic, .dutch, .polish, .thai, .turkish, .ukrainian, .vietnamese,
        .indonesian, .hindi,
    ]

    /// Same language, and for Chinese the same script: Simplified is not Traditional.
    static func isSame(_ a: Locale.Language, _ b: Locale.Language) -> Bool {
        guard a.languageCode == b.languageCode else { return false }
        guard a.languageCode == .chinese else { return true }
        return chineseScript(a) == chineseScript(b)
    }

    private static func chineseScript(_ language: Locale.Language) -> Locale.Script? {
        if let script = language.script { return script }
        return Locale.Language(identifier: language.maximalIdentifier).script
    }

    /// Between Simplified and Traditional Chinese, the character conversion to use.
    static func chineseTransform(from source: Locale.Language, to target: Locale.Language) -> StringTransform? {
        guard source.languageCode == .chinese, target.languageCode == .chinese else { return nil }
        switch (chineseScript(source), chineseScript(target)) {
        case (.hanTraditional?, .hanSimplified?): return StringTransform("Hant-Hans")
        case (.hanSimplified?, .hanTraditional?): return StringTransform("Hans-Hant")
        default: return nil
        }
    }
}
