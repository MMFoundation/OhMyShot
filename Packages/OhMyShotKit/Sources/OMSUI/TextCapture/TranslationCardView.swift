import AppKit
import OMSDesign
import OMSOCR
import SwiftUI

/// What the Translation Card holds, and translating it again as it changes.
@Observable
final class TranslationCardModel {
    enum Phase: Equatable {
        /// Translating, with nothing translated yet.
        case translating
        case translated(TranslationCard.Result)
        /// Nothing came of it, and why.
        case nothing(Nothing)
        /// The translation failed: the system's models couldn't be reached, or the cloud model and this Mac both failed.
        case failed
    }

    enum Nothing: Equatable {
        /// There is no text.
        case noText
        /// All of it is in the language to translate into already.
        case inTarget(Locale.Language)
        /// Translating the language into the target needs a download.
        case needsDownload(Locale.Language, into: Locale.Language)
        /// The system doesn't translate the language into the target.
        case unsupported(Locale.Language, into: Locale.Language)
        /// Nothing in it is translated: links, numbers, code.
        case other
    }

    /// The text to translate, as read and as changed since.
    private(set) var source = ""
    /// The language the text is in, an identifier as `Translator.identifier(of:)` gives it; empty to detect it.
    private(set) var sourceLanguage = ""
    /// The language to translate into, an identifier; empty for Automatic.
    private(set) var targetLanguage = ""
    /// The languages the menus offer.
    private(set) var languages: [Locale.Language] = []
    private(set) var phase: Phase = .translating {
        didSet { clearCopyFeedback() }
    }
    /// Whether a translation is under way over the one shown.
    private(set) var isTranslating = false
    enum CopyFeedback { case idle, copied, failed }
    private(set) var copyFeedback = CopyFeedback.idle
    /// Keep Open: the card stays as another window takes the keys.
    var isPinned = false
    private(set) var canOpenInWindow = false
    private(set) var canDownload = false

    @ObservationIgnored var onChangeTarget: ((String) -> Void)?
    @ObservationIgnored var onOpenInWindow: (() -> Void)? {
        didSet { canOpenInWindow = onOpenInWindow != nil }
    }
    /// Asks for what translating one language into another needs downloaded.
    @ObservationIgnored var onDownload: TranslationCard.Download? {
        didSet { canDownload = onDownload != nil }
    }
    @ObservationIgnored private var downloadID: UUID?
    @ObservationIgnored var onClose: (() -> Void)?
    /// What is translating the text now.
    @ObservationIgnored private(set) var translation: Task<Void, Never>?
    @ObservationIgnored private var translate: TranslationCard.Translate?
    @ObservationIgnored private var translateAfterDownload: TranslationCard.Translate?
    @ObservationIgnored private(set) var copiedReset: Task<Void, Never>?
    @ObservationIgnored private var announces = false
    /// How long the card waits, as the text is changed, before translating it.
    @ObservationIgnored let typingPause: Duration

    init(typingPause: Duration = .milliseconds(600)) {
        self.typingPause = typingPause
    }

    /// Holds `text` in place of what the card held, its language to be detected, and translates it with `translate`
    /// into `target` (empty for Automatic).
    func fill(_ text: String, target: String, languages: [Locale.Language], completed: TranslationCard.Result? = nil,
              translateAfterDownload: TranslationCard.Translate? = nil, translate: @escaping TranslationCard.Translate) {
        source = text
        sourceLanguage = ""
        targetLanguage = target
        self.languages = languages
        self.translate = translate
        self.translateAfterDownload = translateAfterDownload
        if let completed {
            stop()
            announces = false
            phase = Self.phase(for: completed)
            if completed.overlayUnavailable { VoiceOver.announce(TranslationProblem.rendering.message) }
            return
        }
        phase = .translating
        announces = true
        translateAgain(after: .zero)
    }

    /// The text as it was changed, translated once typing pauses.
    func edit(_ text: String) {
        guard text != source else { return }
        source = text
        translateAgain(after: typingPause)
    }

    func chooseSource(_ identifier: String) {
        guard identifier != sourceLanguage else { return }
        sourceLanguage = identifier
        translateAgain(after: .zero)
    }

    /// Translates into the language chosen, and keeps it for what is translated next.
    func chooseTarget(_ identifier: String) {
        guard identifier != targetLanguage else { return }
        targetLanguage = identifier
        onChangeTarget?(identifier)
        translateAgain(after: .zero)
    }

    func retry() {
        translateAgain(after: .zero)
    }

    /// Stops what is translating.
    func stop() {
        downloadID = nil
        clearCopyFeedback()
        translation?.cancel()
        translation = nil
        isTranslating = false
    }

    private func clearCopyFeedback() {
        copiedReset?.cancel()
        copiedReset = nil
        copyFeedback = .idle
    }

    /// Copies the translation; the button says so for a moment.
    func copy(to pasteboard: any OCRPasteboard = NSPasteboard.general) {
        guard case .translated(let result) = phase else { return }
        copiedReset?.cancel()
        let copied = pasteboard.writeOCRText(result.text)
        copyFeedback = copied ? .copied : .failed
        VoiceOver.announce(copied
            ? String(localized: "Translation copied", bundle: .module)
            : String(localized: "Couldn’t copy", bundle: .module))
        copiedReset = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.2))
            guard !Task.isCancelled else { return }
            self?.copyFeedback = .idle
            self?.copiedReset = nil
        }
    }

    /// Opens the area in the Recognized Text window; the card closes, unless Keep Open holds it.
    func openInWindow() {
        let open = onOpenInWindow
        if !isPinned { onClose?() }
        open?()
    }

    /// A mixed-language page can have both useful translated text and a missing language.
    var downloadPair: TranslationLanguagePair? {
        guard !isTranslating else { return nil }
        switch phase {
        case .nothing(.needsDownload(let source, let target)):
            return TranslationLanguagePair(source: source, target: target)
        case .translated(let result):
            return result.outcome.needsDownload.first.map { TranslationLanguagePair(source: $0, target: result.outcome.target) }
        default: return nil
        }
    }

    /// Asks for the languages the translation shown needs, from the language it is from into the one it is into. Keep
    /// Open turns on, so the card and its text stay while they download.
    func download() {
        guard let pair = downloadPair, let onDownload else { return }
        isPinned = true
        let id = UUID()
        downloadID = id
        onDownload(pair.source, pair.target) { [weak self] succeeded in
            guard let self, downloadID == id else { return }
            downloadID = nil
            guard succeeded, downloadPair == pair else { return }
            // A macOS language download resumes this reading locally, even if another provider
            // became available while the card was open. Later edits use the normal translator.
            translateAgain(after: .zero, using: translateAfterDownload)
        }
    }

    /// "English → Chinese, Simplified", and "· Claude" after it when the cloud model translated it.
    var summary: String? {
        guard case .translated(let result) = phase, !result.outcome.sources.isEmpty else { return nil }
        let sources = ListFormatter.localizedString(byJoining: result.outcome.sources.map { Translator.name(of: $0) })
        let summary = "\(sources) → \(Translator.name(of: result.outcome.target))"
        return result.translatedBy.map { "\(summary) · \($0)" } ?? summary
    }

    /// The languages detected, for the source menu's first entry, while it detects them.
    var detected: [Locale.Language] {
        guard sourceLanguage.isEmpty, case .translated(let result) = phase else { return [] }
        return result.outcome.sources
    }

    /// The language Automatic chose, for the target menu's first entry, while it is chosen.
    var chosenTarget: Locale.Language? {
        guard targetLanguage.isEmpty else { return nil }
        return switch phase {
        case .translated(let result): result.outcome.target
        case .nothing(.inTarget(let target)), .nothing(.needsDownload(_, let target)), .nothing(.unsupported(_, let target)): target
        case .translating, .failed, .nothing: nil
        }
    }

    /// What a translation shows: the translation where anything was translated, else why nothing was.
    static func phase(for result: TranslationCard.Result) -> Phase {
        let outcome = result.outcome
        if !outcome.translations.isEmpty { return .translated(result) }
        if let language = outcome.needsDownload.first { return .nothing(.needsDownload(language, into: outcome.target)) }
        if let language = outcome.unsupported.first { return .nothing(.unsupported(language, into: outcome.target)) }
        if !outcome.inTarget.isEmpty { return .nothing(.inTarget(outcome.target)) }
        return .nothing(.other)
    }

    /// Translates the text after `pause`, in place of what was translating.
    private func translateAgain(after pause: Duration, using replacement: TranslationCard.Translate? = nil) {
        stop()
        let text = source
        guard let translate = replacement ?? translate, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            phase = .nothing(.noText)
            return
        }
        // A download offered by the old result must not start while a new edit is waiting to translate.
        if case .nothing(.needsDownload) = phase { phase = .translating }
        let source = sourceLanguage.isEmpty ? nil : Locale.Language(identifier: sourceLanguage)
        let target = targetLanguage.isEmpty ? nil : Locale.Language(identifier: targetLanguage)
        isTranslating = true
        translation = Task { [weak self] in
            if pause > .zero { try? await Task.sleep(for: pause) }
            guard !Task.isCancelled, let self else { return }
            let phase: Phase
            do {
                phase = Self.phase(for: try await translate(text, source, target))
            } catch {
                phase = .failed
            }
            guard !Task.isCancelled else { return }
            self.phase = phase
            isTranslating = false
            if phase == .failed {
                VoiceOver.announce(TranslationProblem.translation.message)
            } else if let pair = downloadPair {
                VoiceOver.announce(pair.title)
            } else if announces, let summary {
                announces = false
                VoiceOver.announce(String(localized: "Translated, \(summary). Escape closes it.", bundle: .module))
            }
        }
    }
}

/// The Translation Card: Keep Open, Open in Window, and Close; the text, which can be changed; the languages; and the
/// translation, or why there is none, with what can be done.
struct TranslationCardView: View {
    let model: TranslationCardModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var sourceHeight: CGFloat = 0
    @State private var translationHeight: CGFloat = 0

    private static let textFont = Font.system(size: 13)

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
        let dark = scheme == .dark
        let increased = contrast == .increased
        VStack(alignment: .leading, spacing: 8) {
            header
            sourceField
            languageMenus
            Divider()
            result
        }
        .padding(12)
        .frame(width: TranslationCard.width, alignment: .leading)
        .background(reduceTransparency ? Color(nsColor: .windowBackgroundColor) : Color(cgColor: Theme.Material.cardFill(dark: dark)), in: shape)
        .overlay(shape.strokeBorder(Color(cgColor: Theme.Material.edge(dark: dark, contrast: increased)), lineWidth: Theme.Material.edgeWidth(contrast: increased)))
        .onKeyPress(.escape) {
            model.onClose?()
            return .handled
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Translation", bundle: .module))
    }

    private var header: some View {
        HStack(spacing: 4) {
            iconButton(model.isPinned ? "pin.fill" : "pin", title: Text("Keep Open", bundle: .module), on: model.isPinned) {
                model.isPinned.toggle()
            }
            .accessibilityAddTraits(.isToggle)
            .accessibilityAddTraits(model.isPinned ? .isSelected : [])
            Spacer(minLength: 0)
            if model.canOpenInWindow {
                iconButton("macwindow", title: Text("Open in Window", bundle: .module)) { model.openInWindow() }
            }
            iconButton("xmark", title: Text("Close", bundle: .module), filled: true) { model.onClose?() }
        }
        .contentShape(Rectangle())
        .gesture(WindowDragGesture())
    }

    private var sourceField: some View {
        TextEditor(text: Binding(get: { model.source }, set: { model.edit($0) }))
            .font(Self.textFont)
            .scrollContentBackground(.hidden)
            .frame(height: min(max(sourceHeight, 17), 112))
            .background(alignment: .topLeading) {
                Text(verbatim: model.source.isEmpty || model.source.hasSuffix("\n") ? model.source + " " : model.source)
                    .font(Self.textFont)
                    .padding(.horizontal, 5)
                    .fixedSize(horizontal: false, vertical: true)
                    .hidden()
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { sourceHeight = $0 }
            }
            .padding(.vertical, 5)
            .padding(.horizontal, 3)
            .background(
                Color(cgColor: Theme.ChipFill.hoverColor(dark: scheme == .dark, contrast: contrast == .increased)),
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .accessibilityLabel(Text("Text to translate", bundle: .module))
    }

    private var languageMenus: some View {
        HStack(spacing: 6) {
            TranslationTargetPicker(selection: Binding(get: { model.sourceLanguage }, set: { model.chooseSource($0) }), targets: model.languages) {
                if model.detected.isEmpty {
                    Text("Detect Language", bundle: .module)
                } else {
                    Text("Detected: \(ListFormatter.localizedString(byJoining: model.detected.map { Translator.name(of: $0) }))", bundle: .module)
                }
            } label: {
                Text("Translate From", bundle: .module)
            }
            .frame(maxWidth: .infinity)
            Image(systemName: "arrow.right")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TranslationTargetPicker(selection: Binding(get: { model.targetLanguage }, set: { model.chooseTarget($0) }), targets: model.languages) {
                if let chosen = model.chosenTarget {
                    Text("Automatic: \(Translator.name(of: chosen))", bundle: .module)
                } else {
                    Text("Automatic", bundle: .module)
                }
            } label: {
                Text("Translate Into", bundle: .module)
            }
            .frame(maxWidth: .infinity)
        }
        .labelsHidden()
        .controlSize(.small)
    }

    @ViewBuilder private var result: some View {
        switch model.phase {
        case .translating:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Translating…", bundle: .module)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
        case .translated(let result):
            translated(result)
        case .nothing(let reason):
            nothing(reason)
        case .failed:
            notice(
                symbol: "exclamationmark.triangle", title: Text("Couldn’t translate", bundle: .module),
                message: Text("Translation isn’t available right now.", bundle: .module)
            ) {
                Button { model.retry() } label: { Text("Try Again", bundle: .module) }
            }
        }
    }

    private func translated(_ result: TranslationCard.Result) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ScrollView {
                Text(verbatim: result.text)
                    .font(Self.textFont)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { translationHeight = $0 }
            }
            .frame(height: min(max(translationHeight, 17), 220))
            .opacity(model.isTranslating ? 0.55 : 1)
            if result.overlayUnavailable {
                Text(verbatim: TranslationProblem.rendering.message)
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let pair = model.downloadPair, model.canDownload {
                Button { model.download() } label: { Text(verbatim: pair.title) }
                    .controlSize(.small)
            }
            if let failedWith = result.failedWith {
                Text("Couldn’t translate with \(failedWith). Translated into \(Translator.name(of: result.outcome.target)) on this Mac.", bundle: .module)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 6) {
                if let summary = model.summary {
                    Text(verbatim: summary)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                if model.isTranslating {
                    ProgressView().controlSize(.mini)
                }
                Spacer(minLength: 0)
                Button { model.copy() } label: {
                    HStack(spacing: 4) {
                        switch model.copyFeedback {
                        case .idle:
                            Image(systemName: "doc.on.doc")
                            Text("Copy", bundle: .module)
                        case .copied:
                            Image(systemName: "checkmark")
                            Text("Copied", bundle: .module)
                        case .failed:
                            Image(systemName: "exclamationmark.triangle")
                            Text("Couldn’t copy", bundle: .module)
                        }
                    }
                    .font(.system(size: 12, weight: .medium))
                    .padding(.horizontal, 10)
                    .frame(height: 26)
                    .contentShape(Capsule())
                }
                .buttonStyle(LauncherButtonStyle(cornerRadius: 13, filled: true))
                .accessibilityLabel(Text("Copy Translation", bundle: .module))
                .help(Text("Copy Translation", bundle: .module))
            }
        }
    }

    @ViewBuilder private func nothing(_ reason: TranslationCardModel.Nothing) -> some View {
        switch reason {
        case .noText:
            notice(symbol: "character.cursor.ibeam", title: Text("Nothing to translate", bundle: .module), message: nil) {}
        case .inTarget(let target):
            notice(
                symbol: "checkmark.circle", title: Text("Already in \(Translator.name(of: target))", bundle: .module),
                message: Text("Choose another language above.", bundle: .module)
            ) {}
        case .needsDownload(_, let target):
            notice(
                symbol: "arrow.down.circle",
                title: Text("Translating into \(Translator.name(of: target)) needs a download", bundle: .module),
                message: Text("After the download, this Mac translates the current text offline. New translations use the service selected in Settings.", bundle: .module)
            ) {
                if let pair = model.downloadPair, model.canDownload {
                    Button { model.download() } label: { Text(verbatim: pair.title) }
                }
            }
        case .unsupported(let language, let target):
            notice(
                symbol: "character.bubble",
                title: Text("\(Translator.name(of: language)) can’t be translated into \(Translator.name(of: target))", bundle: .module),
                message: Text("Choose another language above.", bundle: .module)
            ) {}
        case .other:
            notice(
                symbol: "text.magnifyingglass", title: Text("Nothing to translate", bundle: .module),
                message: Text("Links, numbers, code, and formulas stay as they are.", bundle: .module)
            ) {}
        }
    }

    private func notice<Actions: View>(symbol: String, title: Text, message: Text?, @ViewBuilder actions: () -> Actions) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 17))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                title
                    .font(.system(size: 13, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                if let message {
                    message
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                actions()
                    .controlSize(.small)
                    .padding(.top, 4)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
    }

    private func iconButton(_ symbol: String, title: Text, filled: Bool = false, on: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: symbol == "xmark" ? 10 : 12, weight: .medium))
                .frame(width: 24, height: 24)
                .contentShape(Circle())
        }
        .buttonStyle(LauncherButtonStyle(cornerRadius: 12, filled: filled, highlighted: on ? true : nil))
        .foregroundStyle(on ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
        .accessibilityLabel(title)
        .help(title)
    }
}
