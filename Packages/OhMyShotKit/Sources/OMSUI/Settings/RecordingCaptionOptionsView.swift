import AppKit
import Foundation
import OMSCore
import OMSOCR
import Speech
import SwiftUI
import Translation

struct RecordingCaptionOptionsRow: View {
    @Binding var options: RecordingCaptionSettings
    @State private var showingOptions = false

    var body: some View {
        SettingsRow(String(localized: "Live Captions", bundle: .module)) {
            VStack(alignment: .leading, spacing: 8) {
                Toggle(isOn: $options.enabled) { Text("Caption recorded audio", bundle: .module) }
                Button { showingOptions = true } label: { Text("Caption Settings…", bundle: .module) }
            }
            .sheet(isPresented: $showingOptions) {
                RecordingCaptionOptionsView(options: $options)
            }
        }
    }
}

struct RecordingCaptionOptionsView: View {
    // Fit the appearance controls above the fixed buttons. The form can still scroll on
    // smaller screens or when a language needs download or permission controls.
    static let preferredSize = CGSize(width: 544, height: 740)
    @Binding var options: RecordingCaptionSettings
    @Environment(\.dismiss) private var dismiss
    @State private var preview: RecordingCaptionsPanel?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Live Captions", bundle: .module).font(.title2.bold())
                Spacer()
                Toggle(isOn: $options.enabled) { Text("Caption recorded audio", bundle: .module) }
                    .toggleStyle(.switch)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            CaptionSample(style: options)
                .padding(.horizontal, 20)
            Form {
                CaptionLanguageControls(options: $options)
                Section {
                    Toggle(isOn: $options.includesInVideo) {
                        Text("Include captions in the video", bundle: .module)
                    }
                    Toggle(isOn: $options.offersSubtitles) {
                        Text("Offer to save an SRT file after recording", bundle: .module)
                    }
                } footer: {
                    Text("Changes apply to the next recording. Captions use on-device speech recognition and translation.", bundle: .module)
                }
                CaptionAppearanceControls(options: $options)
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                Button(action: togglePreview) {
                    if preview == nil { Text("Preview on Screen", bundle: .module) }
                    else { Text("Hide Preview", bundle: .module) }
                }
                Spacer()
                Button { dismiss() } label: { Text("Done", bundle: .module) }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .frame(minWidth: 520, idealWidth: Self.preferredSize.width, maxWidth: 600,
               minHeight: 480, idealHeight: Self.preferredSize.height, maxHeight: 760)
        .onChange(of: options) { _, next in preview?.apply(next) }
        .onDisappear { closePreview() }
    }

    private func togglePreview() {
        if preview != nil { return closePreview() }
        guard let screen = NSApp.keyWindow?.screen ?? NSScreen.main else { return }
        let panel = RecordingCaptionsPanel(style: options, region: screen.visibleFrame)
        panel.onPlacement = { [binding = $options] box in
            var style = binding.wrappedValue
            style.position = .custom
            style.box = box
            binding.wrappedValue = style
        }
        preview = panel
        panel.show(String(localized: "Captions appear here", bundle: .module))
    }

    private func closePreview() {
        preview?.close()
        preview = nil
    }
}

private struct CaptionSample: View {
    let style: RecordingCaptionSettings
    @Environment(\.displayScale) private var scale
    private var sample: String { String(localized: "Captions appear here", bundle: .module) }

    var body: some View {
        GeometryReader { proxy in
            let size = CGSize(width: proxy.size.width * scale, height: proxy.size.height * scale)
            if let image = RecordingCaptionImage.draw(sample, in: size, style: style, scale: scale) {
                Image(decorative: image, scale: scale)
                    .resizable()
                    .accessibilityHidden(true)
            }
        }
        .frame(height: 64)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
    }
}

private struct CaptionAppearanceControls: View {
    @Binding var options: RecordingCaptionSettings
    @State private var families: [String] = []

    var body: some View {
        Section {
            Picker(selection: $options.position) {
                Text("Top", bundle: .module).tag(RecordingCaptionSettings.Position.top)
                Text("Middle", bundle: .module).tag(RecordingCaptionSettings.Position.middle)
                Text("Bottom", bundle: .module).tag(RecordingCaptionSettings.Position.bottom)
                Text("Custom", bundle: .module).tag(RecordingCaptionSettings.Position.custom)
            } label: { Text("Position", bundle: .module) }
            Picker(selection: $options.fontFamily) {
                Text("System font", bundle: .module).tag("")
                if !options.fontFamily.isEmpty, !families.contains(options.fontFamily) {
                    Text(verbatim: options.fontFamily).tag(options.fontFamily)
                }
                ForEach(families, id: \.self) { family in Text(verbatim: family).tag(family) }
            } label: { Text("Font", bundle: .module) }
            .task {
                var names = Set(NSFontManager.shared.availableFontFamilies)
                if !options.fontFamily.isEmpty { names.insert(options.fontFamily) }
                families = names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            }
            Stepper(value: $options.fontSize, in: 12...80, step: 1) {
                LabeledContent {
                    Text("\(Int(options.pointSize)) pt", bundle: .module).monospacedDigit()
                } label: { Text("Font size", bundle: .module) }
            }
            Picker(selection: $options.background) {
                Text("Black", bundle: .module).tag(RecordingCaptionSettings.Background.dark)
                Text("White", bundle: .module).tag(RecordingCaptionSettings.Background.light)
                Text("Blue", bundle: .module).tag(RecordingCaptionSettings.Background.blue)
            } label: { Text("Background", bundle: .module) }
            LabeledContent {
                Slider(value: $options.backgroundOpacity, in: 0...1, step: 0.05) {
                    Text("Background opacity", bundle: .module)
                }.labelsHidden().frame(maxWidth: 162)
                Text(options.opacity, format: .percent.precision(.fractionLength(0))).monospacedDigit().frame(width: 52, alignment: .trailing)
            } label: { Text("Background opacity", bundle: .module) }
        } footer: {
            Text("Drag the captions to move them. Drag a corner to resize.", bundle: .module)
        }
    }
}

private struct CaptionLanguageControls: View {
    enum Readiness { case checking, ready, missing, denied, unsupported }
    @Binding var options: RecordingCaptionSettings
    @State private var spoken: [String] = []
    @State private var targets: [String] = []
    @State private var speech = Readiness.checking
    @State private var translation = Readiness.checking
    @State private var installing = false
    @State private var failed = false
    @State private var download: TranslationSession.Configuration?
    @State private var packRequest: Task<Void, Never>?

    var body: some View {
        Section {
            Picker(selection: $options.input) {
                Text("Automatic", bundle: .module).tag(RecordingCaptionSettings.Input.automatic)
                Text("Microphone", bundle: .module).tag(RecordingCaptionSettings.Input.microphone)
                Text("Computer audio", bundle: .module).tag(RecordingCaptionSettings.Input.system)
            } label: { Text("Audio source", bundle: .module) }

            Picker(selection: $options.language) {
                if !spoken.contains(options.language) { Text(verbatim: name(options.language)).tag(options.language) }
                ForEach(spoken, id: \.self) { id in Text(verbatim: name(id)).tag(id) }
            } label: { Text("Spoken language", bundle: .module) }
            speechPreparation

            Picker(selection: $options.translation) {
                Text("Off", bundle: .module).tag(String?.none)
                if let target = options.translation, !targets.contains(target) {
                    Text(verbatim: name(target)).tag(Optional(target))
                }
                ForEach(targets, id: \.self) { id in Text(verbatim: name(id)).tag(Optional(id)) }
            } label: { Text("Translate to", bundle: .module) }
            if translation == .missing, let target = options.translation {
                Button {
                    download = .init(source: Locale(identifier: options.language).language, target: .init(identifier: target))
                } label: { Text("Download Translation Languages…", bundle: .module) }
                .disabled(download != nil)
            } else if translation == .unsupported {
                Text("Translation unavailable for this pair. Captions will use the spoken language.", bundle: .module)
                    .foregroundStyle(.secondary)
            }
            if failed {
                Text("Couldn’t prepare this language. Try again in Caption Settings.", bundle: .module)
                    .foregroundStyle(.secondary)
            }
        } footer: {
            Text("Select audio on the recording bar. Automatic uses the microphone when enabled, otherwise computer audio.", bundle: .module)
        }
        .task { await loadLanguages() }
        .task(id: options.language) { await checkSpeech() }
        .task(id: [options.language, options.translation ?? ""]) { await checkTranslation() }
        .translationTask(download) { session in
            guard download != nil else { return }
            let done = await TranslationLanguageDownload.prepare(session)
            guard !Task.isCancelled else { return }
            failed = !done
            download = nil
            await checkTranslation()
        }
        .onDisappear { packRequest?.cancel() }
    }

    @ViewBuilder private var speechPreparation: some View {
        switch speech {
        case .missing:
            Button {
                packRequest = Task { await prepareSpeech() }
            } label: {
                if usesAnalyzer { Text("Download Speech Model", bundle: .module) }
                else { Text("Allow Speech Recognition…", bundle: .module) }
            }
            .disabled(installing)
            if installing { ProgressView().controlSize(.small) }
        case .denied:
            Text("Allow Speech Recognition in System Settings to use captions.", bundle: .module).foregroundStyle(.secondary)
        case .unsupported:
            Text("On-device speech recognition is unavailable for this language.", bundle: .module).foregroundStyle(.secondary)
        case .ready, .checking: EmptyView()
        }
    }

    private var usesAnalyzer: Bool {
        if #available(macOS 26, *) { return SpeechTranscriber.isAvailable }
        return false
    }

    private func name(_ id: String) -> String { Locale.current.localizedString(forIdentifier: id) ?? id }

    private func loadLanguages() async {
        let languages: [Locale]
        let initial = options.language
        if #available(macOS 26, *), usesAnalyzer {
            languages = await SpeechTranscriber.supportedLocales
            if let selected = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: initial)),
               !Task.isCancelled, initial == options.language {
                options.language = selected.identifier
            }
        } else {
            languages = Array(SFSpeechRecognizer.supportedLocales())
        }
        guard !Task.isCancelled else { return }
        let all = Set(languages.map(\.identifier) + [options.language])
        spoken = all.sorted { name($0).localizedStandardCompare(name($1)) == .orderedAscending }
        targets = await Translator.targets().map { Translator.identifier(of: $0) }
    }

    private func checkSpeech() async {
        failed = false
        speech = .checking
        let locale = Locale(identifier: options.language)
        if #available(macOS 26, *), usesAnalyzer {
            guard let actual = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else {
                if !Task.isCancelled { speech = .unsupported }
                return
            }
            let available = await SpeechTranscriber.installedLocales.contains { $0.identifier == actual.identifier }
            guard !Task.isCancelled else { return }
            speech = available ? .ready : .missing
        } else {
            guard SFSpeechRecognizer(locale: locale)?.supportsOnDeviceRecognition == true else {
                speech = .unsupported
                return
            }
            switch SFSpeechRecognizer.authorizationStatus() {
            case .authorized: speech = .ready
            case .notDetermined: speech = .missing
            default: speech = .denied
            }
        }
    }

    private func prepareSpeech() async {
        installing = true
        defer { installing = false }
        let locale = Locale(identifier: options.language)
        do {
            if #available(macOS 26, *), usesAnalyzer {
                guard let actual = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else { return }
                let module = SpeechTranscriber(locale: actual, preset: .timeIndexedProgressiveTranscription)
                let request = try await AssetInventory.assetInstallationRequest(supporting: [module])
                try await request?.downloadAndInstall()
            } else {
                await withCheckedContinuation { done in
                    SFSpeechRecognizer.requestAuthorization { _ in done.resume() }
                }
            }
            if !Task.isCancelled { await checkSpeech() }
        } catch {
            if !Task.isCancelled { failed = true }
        }
    }

    private func checkTranslation() async {
        translation = .checking
        guard let language = options.translation else { return }
        let source = Locale(identifier: options.language).language
        if Translator.identifier(of: source) == language { translation = .ready; return }
        let status = await LanguageAvailability().status(from: source, to: .init(identifier: language))
        guard !Task.isCancelled else { return }
        switch status {
        case .installed: translation = .ready
        case .supported: translation = .missing
        default: translation = .unsupported
        }
    }
}
