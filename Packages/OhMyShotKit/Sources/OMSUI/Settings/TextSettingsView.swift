import AppKit
import Foundation
import OMSCore
import OMSOCR
import SwiftUI

/// Settings › Text: reading text out of pictures, from Capture Text's card to the model packs and cloud reading.
struct TextSettingsView: View {
    @Bindable var settings: SettingsStore
    var permissions: PermissionCenter?
    var modelPacks: ModelPackCenter?
    var cloudModels: CloudModelStore?
    @State private var translationTargets: [Locale.Language] = []

    var body: some View {
        SettingsPane {
            SettingsRow(String(localized: "Capture Text", bundle: .module), help: [
                HelpTopic(String(localized: "Open in Recognized Text window", bundle: .module), Text("Opens the full Recognized Text window directly after selecting an area, instead of copying straight to the clipboard. Hold Option while selecting to do the opposite.", bundle: .module)),
                HelpTopic(String(localized: "Animate the selection", bundle: .module), Text("The selection stays highlighted while its text is read, breathes slowly when that takes a while, and fades once the text is copied. Turn this off to keep it still and have it go as soon as the text is copied or none is found. With Reduce Motion on, it keeps still either way.", bundle: .module)),
                HelpTopic(String(localized: "Show the copied text", bundle: .module), Text("A card with the copied text and a switch for its line breaks. Choose when it closes below; hovering keeps it open.", bundle: .module)),
                HelpTopic(String(localized: "Text card position", bundle: .module), Text("Shows the result on the display where the text or formula was selected.", bundle: .module)),
                HelpTopic(String(localized: "Close text card", bundle: .module), Text("How long the copied-text card stays. It stays open while the pointer is over it and closes the chosen time after the pointer leaves; Never keeps it until you close it. A card that says nothing was found, or that the text was not copied, always stays at least as long as it used to.", bundle: .module)),
            ]) {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle(isOn: $settings.captureTextOpensInWindow) {
                        Text("Open in Recognized Text window", bundle: .module)
                    }
                    Toggle(isOn: $settings.animatesTextSelection) {
                        Text("Animate the selection", bundle: .module)
                    }
                    Toggle(isOn: $settings.showTextResult) {
                        Text("Show the copied text", bundle: .module)
                    }
                }
            }
            SettingsRow(String(localized: "Text card position", bundle: .module)) {
                Picker(selection: $settings.textResultPosition) {
                    Text("Below selection", bundle: .module).tag(TextResultPosition.belowSelection)
                    Text("Bottom left", bundle: .module).tag(TextResultPosition.bottomLeft)
                } label: {
                    Text("Text card position", bundle: .module)
                }
                .labelsHidden()
                .fixedSize()
            }
            SettingsRow(String(localized: "Close text card", bundle: .module)) {
                Picker(selection: $settings.textResultCloseAfter) {
                    ForEach(SettingsStore.textResultCloseDelays, id: \.self) { seconds in
                        if seconds == 0 {
                            Text("Never", bundle: .module).tag(seconds)
                        } else if seconds == 1 {
                            Text("After 1 second", bundle: .module).tag(seconds)
                        } else {
                            Text("After \(seconds) seconds", bundle: .module).tag(seconds)
                        }
                    }
                } label: {
                    Text("Close text card", bundle: .module)
                }
                .labelsHidden()
                .fixedSize()
                .disabled(!settings.showTextResult)
            }

            SettingsDivider()

            SettingsRow(String(localized: "Image line breaks", bundle: .module), help: [
                HelpTopic(String(localized: "Image line breaks", bundle: .module), Text("Keep the detected lines from the image, or join wrapped lines within each paragraph. Sets the default for Capture Text and new Recognized Text windows; the window’s Line Breaks menu changes only that window.", bundle: .module)),
                HelpTopic(String(localized: "Wrap text to window", bundle: .module), Text("Sets the default for new Recognized Text windows. You can change wrapping in each window without changing this setting. Wrapping only changes the display.", bundle: .module)),
                HelpTopic(String(localized: "Recognition languages", bundle: .module), Text("Automatic uses your macOS preferred languages. Choose a language preset or enter comma-separated BCP-47 tags (such as ko-KR, ru-RU, ar-SA, fr-FR) to read scripts Vision does not run by default.", bundle: .module)),
                AppTextSetting.help,
                HelpTopic(String(localized: "Translate into", bundle: .module), Text("Automatic picks the first of your preferred languages that the text isn’t already in. Translation runs on this Mac; a language is downloaded the first time it’s needed.", bundle: .module)),
                HelpTopic(String(localized: "Live Translate", bundle: .module), Text("Continuously translates text on your screen—including vertical manga speech bubbles—without re-selecting each page. Replace original text overlays the translation in place; Beside original text floats callouts next to each block. Turn on Show live translations in recordings to include the overlay in screen recordings.", bundle: .module)),
            ] + (cloudModels == nil ? [] : [CloudTranslationSetting.help])) {
                Picker(selection: $settings.textRecognitionKeepsLineBreaks) {
                    Text("Keep line breaks", bundle: .module).tag(true)
                    Text("Join lines", bundle: .module).tag(false)
                } label: {
                    Text("Image line breaks", bundle: .module)
                }
                .labelsHidden()
                .fixedSize()
            }
            SettingsRow(String(localized: "Recognized Text", bundle: .module)) {
                Toggle(isOn: $settings.textRecognitionWrapsText) {
                    Text("Wrap text to window", bundle: .module)
                }
            }
            SettingsRow(String(localized: "Recognition languages", bundle: .module)) {
                OCRLanguagesSetting(settings: settings)
            }
            SettingsRow(String(localized: "Text from apps", bundle: .module)) {
                AppTextSetting(settings: settings, permissions: permissions)
            }
            SettingsRow(String(localized: "Translate into", bundle: .module)) {
                TranslationTargetPicker(selection: $settings.translationTarget, targets: translationTargets) {
                    Text("Automatic", bundle: .module)
                } label: {
                    Text("Translate into", bundle: .module)
                }
                .labelsHidden()
                .fixedSize()
                .task { translationTargets = await Translator.targets() }
            }
            SettingsRow(String(localized: "Live Translate", bundle: .module)) {
                VStack(alignment: .leading, spacing: 8) {
                    Picker(selection: $settings.liveTranslationPlacement) {
                        Text("Replace original text", bundle: .module).tag(LiveTranslationPlacement.replace)
                        Text("Beside original text", bundle: .module).tag(LiveTranslationPlacement.beside)
                    } label: {
                        Text("Live Translate placement", bundle: .module)
                    }
                    .labelsHidden()
                    .fixedSize()

                    Toggle(isOn: $settings.liveTranslationAppearsInRecordings) {
                        Text("Show live translations in recordings", bundle: .module)
                    }
                }
            }
            if let cloudModels {
                SettingsRow(String(localized: "Cloud translation", bundle: .module)) {
                    CloudTranslationSetting(settings: settings, store: cloudModels)
                }
            }
            // The last group is headed by whichever of its rows the build shows first.
            if let modelPacks, !modelPacks.isEmpty {
                SettingsDivider()
                ModelPacksRow(
                    center: modelPacks,
                    settings: settings,
                    help: [
                        ModelPacksRow.help(center: modelPacks),
                        ModelPackMirrorRow.help,
                        HelpTopic(String(localized: "Formula format", bundle: .module), Text("How recognized LaTeX formulas are wrapped when copied by Capture Formula or the Recognized Text window.", bundle: .module)),
                    ] + (cloudModels.map(CloudReadingRow.help(store:)) ?? [])
                )
                ModelPackMirrorRow(settings: settings)
                SettingsRow(String(localized: "Formula format", bundle: .module)) {
                    Picker(selection: $settings.formulaDelimiter) {
                        Text("Plain LaTeX", bundle: .module).tag(FormulaDelimiter.raw)
                        Text(verbatim: "$…$").tag(FormulaDelimiter.inlineDollar)
                        Text(verbatim: "$$…$$").tag(FormulaDelimiter.displayDollar)
                        Text(verbatim: #"\(…\)"#).tag(FormulaDelimiter.inlineParen)
                    } label: {
                        Text("Formula format", bundle: .module)
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                if let cloudModels {
                    CloudReadingRow(store: cloudModels)
                }
            } else if let cloudModels {
                SettingsDivider()
                CloudReadingRow(store: cloudModels, help: CloudReadingRow.help(store: cloudModels))
            }
        }
    }
}

/// Settings › Text › Cloud translation: a translation service (DeepL, Lara Translate), or a model under Cloud AI or Local
/// AI, to translate with in place of this Mac (Docs/ocr.md › Translation with a cloud model). Off until one is chosen.
/// DeepL's and Lara Translate's keys are entered here and kept once Test has checked them with the service, as Cloud
/// reading keeps a key once its Test has read with it; a model is set up under Cloud reading, which one chosen here
/// before then says.
private struct CloudTranslationSetting: View {
    @Bindable var settings: SettingsStore
    let store: CloudModelStore
    @State private var key = ""
    @State private var test = SettingsTestState.idle
    @State private var testTask: Task<Void, Never>?
    @State private var confirmingClearKey = false

    /// Its part of its group's help, which the Image line breaks row holds.
    static var help: HelpTopic {
        HelpTopic(String(localized: "Cloud translation", bundle: .module), Text("Translates with DeepL or Lara Translate, or with a model you set up under Cloud reading, in place of this Mac: Translate Area and the Recognized Text window send the text read from the picture, never the picture, from this Mac straight to the service, which may charge for it. A model under Local AI runs on this Mac or your local network, and the text goes no further. When the service can’t translate, this Mac translates and says why.", bundle: .module))
    }

    var body: some View {
        let choice = self.choice
        VStack(alignment: .leading, spacing: 6) {
            Picker(selection: Binding(get: { choice }, set: choose)) {
                CloudTranslationMenu(store: store)
            } label: {
                Text("Cloud translation", bundle: .module)
            }
            .labelsHidden()
            .fixedSize()
            switch choice {
            case .service(.deepL):
                deepLKey
            case .service(.lara):
                LaraKeySetting(store: store)
            case .service(let preset) where store.model(chosen: settings.translationModel) == nil:
                Text("To translate with \(store.savedModel(preset)?.displayName ?? preset.title), set it up under Cloud reading. It keeps translating here after Cloud reading is switched to another service or turned off.", bundle: .module)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: 340, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            case .off, .service:
                EmptyView()
            }
        }
        .confirmationDialog(
            Text("Remove saved API key?", bundle: .module),
            isPresented: $confirmingClearKey,
            titleVisibility: .visible
        ) {
            Button(role: .destructive) {
                store.clearDeepLKey()
                key = ""
                cancelTest()
            } label: {
                Text("Remove Key", bundle: .module)
            }
        } message: {
            Text("The API key saved for \(CloudModel.Preset.deepL.title) will be deleted from the Keychain.", bundle: .module)
        }
        .onDisappear {
            cancelTest()
            key = ""
        }
    }

    /// The menu's item for the choice kept in Settings: the service of the model it names, or Off for one whose model is
    /// gone, or no longer at the origin it was chosen at, as translating treats it. A service stays chosen before it is
    /// set up (DeepL and Lara Translate without their keys, a model not yet set up under Cloud reading), so that it can
    /// be; DeepL's address follows its key's kind, and its Test chooses it again there.
    private var choice: CloudTranslationChoice {
        guard let chosen = settings.translationModel,
              let preset = CloudModel.Preset.allCases.first(where: { store.savedModel($0)?.id == chosen.id })
        else { return .off }
        return preset == .deepL || store.savedModel(preset)?.origin == chosen.origin ? .service(preset) : .off
    }

    private func choose(_ choice: CloudTranslationChoice) {
        guard choice != self.choice else { return }
        cancelTest()
        key = ""
        switch choice {
        case .off:
            settings.translationModel = nil
        case .service(let preset):
            settings.translationModel = CloudModel.Choice(store.prepare(preset))
        }
    }

    @ViewBuilder private var deepLKey: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("API key", bundle: .module)
                .foregroundStyle(.secondary)
                .fixedSize()
            keyField
                .frame(width: 250)
        }
        if let issue = store.deepLModel?.issue(hasKey: store.hasDeepLKey || keyTyped) {
            SettingsWarning(Text(issue))
                .frame(maxWidth: 340, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        } else if keyTyped {
            // A key is kept only once DeepL has taken it, which nothing else here says.
            SettingsWarning(Text("This key isn’t saved yet. Press Test to check it and save it.", bundle: .module))
                .frame(maxWidth: 340, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        SettingsTestRow(state: test, title: Text("Test", bundle: .module), cancel: cancelTest, run: runTest)
    }

    /// The key's field, and once a key is saved the lock and Clear beside it.
    private var keyField: some View {
        HStack(spacing: 6) {
            SecureField(
                text: Binding(get: { key }, set: {
                    guard $0 != key else { return }
                    cancelTest()
                    key = $0
                }),
                prompt: store.hasDeepLKey ? Text("Saved in Keychain", bundle: .module) : Text("Required", bundle: .module)
            ) { Text("API key", bundle: .module) }
                .labelsHidden()
                .onSubmit(runTest)
            if store.hasDeepLKey {
                Image(systemName: "lock.fill")
                    .foregroundStyle(.secondary)
                    .help(Text("Saved in the Keychain. Type a new key to replace it.", bundle: .module))
                    .accessibilityHidden(true)
                Button {
                    confirmingClearKey = true
                } label: {
                    Text("Clear", bundle: .module)
                }
                .controlSize(.small)
                .help(Text("Remove saved API key from the Keychain", bundle: .module))
            }
        }
    }

    /// Whether a key is typed in the field, not yet saved: spaces alone are none.
    private var keyTyped: Bool {
        !key.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private func cancelTest() {
        testTask?.cancel()
        testTask = nil
        test = .idle
    }

    /// Asks DeepL about the typed key, at the address for its kind, or else the saved one, and keeps a typed key DeepL
    /// takes. Checking costs no characters (`CloudReader.deepLUsage`).
    private func runTest() {
        cancelTest()
        let typed = keyTyped ? key : nil
        let model = typed.map { store.deepLModel(forKey: $0) } ?? store.prepareDeepL()
        if let issue = model.issue(hasKey: typed != nil || store.hasDeepLKey) {
            test = .failed(issue)
            return
        }
        let reader = CloudReader(secrets: store.secrets(typing: typed, for: model), sessionConfiguration: CloudReader.testConfiguration)
        test = .running
        testTask = Task {
            do {
                let usage = try await reader.deepLUsage(with: model)
                guard !Task.isCancelled else { return }
                if let typed {
                    try store.setDeepLKey(typed)
                    settings.translationModel = CloudModel.Choice(model)
                    key = ""
                }
                test = .succeeded(Self.sentence(for: usage))
            } catch {
                guard !Task.isCancelled else { return }
                test = error is CancellationError ? .idle : .failed(error.localizedDescription)
            }
        }
    }

    private static func sentence(for usage: DeepLUsage) -> String {
        let used = usage.characterCount.formatted()
        guard usage.isLimited else {
            return String(localized: "DeepL accepted the key: \(used) characters used this billing period.", bundle: .module)
        }
        return String(localized: "DeepL accepted the key: \(used) of \(usage.characterLimit.formatted()) characters used this billing period.", bundle: .module)
    }
}

/// Settings › Text › Recognition languages: automatic (macOS preferred languages), common script presets, or
/// custom comma-separated BCP-47 language tags.
private struct OCRLanguagesSetting: View {
    @Bindable var settings: SettingsStore
    @State private var customMode = false
    @State private var customText = ""

    enum Preset: String, CaseIterable, Identifiable {
        case automatic
        case english
        case chineseSimplified
        case chineseTraditional
        case japanese
        case korean
        case russian
        case arabic
        case french
        case german
        case spanish
        case portuguese
        case italian
        case thai
        case vietnamese
        case ukrainian
        case custom

        var id: String { rawValue }

        var languages: [String]? {
            switch self {
            case .automatic: []
            case .english: ["en-US"]
            case .chineseSimplified: ["zh-Hans", "en-US"]
            case .chineseTraditional: ["zh-Hant", "en-US"]
            case .japanese: ["ja-JP", "en-US"]
            case .korean: ["ko-KR", "en-US"]
            case .russian: ["ru-RU", "en-US"]
            case .arabic: ["ar-SA", "en-US"]
            case .french: ["fr-FR", "en-US"]
            case .german: ["de-DE", "en-US"]
            case .spanish: ["es-ES", "en-US"]
            case .portuguese: ["pt-BR", "en-US"]
            case .italian: ["it-IT", "en-US"]
            case .thai: ["th-TH", "en-US"]
            case .vietnamese: ["vi-VN", "en-US"]
            case .ukrainian: ["uk-UA", "en-US"]
            case .custom: nil
            }
        }

        var title: String {
            switch self {
            case .automatic: String(localized: "Automatic", bundle: .module)
            case .english: String(localized: "English", bundle: .module)
            case .chineseSimplified: String(localized: "Chinese (Simplified) & English", bundle: .module)
            case .chineseTraditional: String(localized: "Chinese (Traditional) & English", bundle: .module)
            case .japanese: String(localized: "Japanese & English", bundle: .module)
            case .korean: String(localized: "Korean & English", bundle: .module)
            case .russian: String(localized: "Russian & English", bundle: .module)
            case .arabic: String(localized: "Arabic & English", bundle: .module)
            case .french: String(localized: "French & English", bundle: .module)
            case .german: String(localized: "German & English", bundle: .module)
            case .spanish: String(localized: "Spanish & English", bundle: .module)
            case .portuguese: String(localized: "Portuguese & English", bundle: .module)
            case .italian: String(localized: "Italian & English", bundle: .module)
            case .thai: String(localized: "Thai & English", bundle: .module)
            case .vietnamese: String(localized: "Vietnamese & English", bundle: .module)
            case .ukrainian: String(localized: "Ukrainian & English", bundle: .module)
            case .custom: String(localized: "Custom…", bundle: .module)
            }
        }

        static func matching(_ languages: [String]) -> Preset {
            allCases.first { $0.languages == languages } ?? .custom
        }
    }

    private var selectedPreset: Preset {
        if customMode { return .custom }
        return Preset.matching(settings.ocrLanguages)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker(selection: Binding(get: { selectedPreset }, set: choose)) {
                Text(verbatim: Preset.automatic.title).tag(Preset.automatic)
                Divider()
                ForEach(Preset.allCases.filter { $0 != .automatic && $0 != .custom }) { preset in
                    Text(verbatim: preset.title).tag(preset)
                }
                Divider()
                Text(verbatim: Preset.custom.title).tag(Preset.custom)
            } label: {
                Text("Recognition languages", bundle: .module)
            }
            .labelsHidden()
            .fixedSize()

            if selectedPreset == .custom {
                TextField(text: $customText, prompt: Text(verbatim: "ko-KR, ru-RU, en-US")) {
                    Text("Custom recognition languages", bundle: .module)
                }
                .labelsHidden()
                .frame(width: 250)
                .onSubmit(commitCustom)
                .onChange(of: customText) { _, _ in commitCustom() }
                Text("Comma-separated BCP-47 language tags, most preferred first.", bundle: .module)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .onAppear {
            syncFromSettings()
        }
        .onChange(of: settings.ocrLanguages) { _, newValue in
            let parsed = customText
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if Preset.matching(newValue) == .custom {
                customMode = true
                if parsed != newValue {
                    customText = newValue.joined(separator: ", ")
                }
            } else if parsed != newValue {
                customMode = false
                customText = ""
            }
        }
    }

    private func syncFromSettings() {
        if Preset.matching(settings.ocrLanguages) == .custom {
            customMode = true
            customText = settings.ocrLanguages.joined(separator: ", ")
        } else {
            customMode = false
            customText = ""
        }
    }

    private func choose(_ preset: Preset) {
        if let languages = preset.languages {
            customMode = false
            settings.ocrLanguages = languages
        } else {
            customMode = true
            customText = settings.ocrLanguages.joined(separator: ", ")
        }
    }

    private func commitCustom() {
        let tags = customText
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        settings.ocrLanguages = tags
    }
}

/// Settings › Text › Text from apps: Capture Text and the Recognized Text window take the characters the app under the
/// selection shows (L0, Docs/ocr.md › Text from apps). Turning it on asks for Accessibility; while OhMyShot doesn't
/// have it, a line under the switch says so, with the way to it.
private struct AppTextSetting: View {
    @Bindable var settings: SettingsStore
    let permissions: PermissionCenter?
    @State private var askRevision = 0

    /// Its part of its group's help, which the Image line breaks row holds.
    static var help: HelpTopic {
        HelpTopic(String(localized: "Use the app’s own characters", bundle: .module), Text("Capture Text and the Recognized Text window ask the app under the selection for the text it shows, through Accessibility, and use its own characters for the lines that read the same, so code, names, and numbers come out as the app has them. Apps that don’t share their text, such as Chrome and most apps built with Electron, are read from the picture alone. Nothing leaves this Mac.", bundle: .module))
    }

    var body: some View {
        let _ = askRevision
        VStack(alignment: .leading, spacing: 6) {
            Toggle(isOn: Binding(get: { settings.readsAppText }, set: { on in
                settings.readsAppText = on
                if on { allow() }
            })) {
                Text("Use the app’s own characters", bundle: .module)
            }
            if settings.readsAppText, let permissions, permissions.status(of: .accessibility) != .granted {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    SettingsWarning(Text("Needs Accessibility to ask apps for their text.", bundle: .module))
                    Button(action: allow) {
                        permissions.hasAsked(.accessibility) ? Text("Open System Settings", bundle: .module) : Text("Allow…", bundle: .module)
                    }
                    .controlSize(.small)
                }
            }
        }
        .onAppear { permissions?.refresh([.accessibility]) }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            permissions?.refresh([.accessibility])
        }
    }

    /// macOS asks once; after that, System Settings.
    private func allow() {
        guard let permissions else { return }
        permissions.refresh([.accessibility])
        guard permissions.status(of: .accessibility) != .granted else { return }
        if permissions.hasAsked(.accessibility) {
            permissions.openSystemSettings(for: .accessibility)
        } else {
            Task {
                await permissions.request(.accessibility)
                askRevision += 1
            }
        }
    }
}
