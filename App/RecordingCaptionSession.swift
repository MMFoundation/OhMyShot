import AppKit
import Foundation
import OMSCore
import OMSOCR
import OMSRecording
import OMSUI
import Speech

/// Owns one recording's local speech stream and its optional translation. A stopped session may
/// finish its transcript but can never put its window back over a newer recording.
@MainActor
final class RecordingCaptionSession {
    struct Transcript {
        let options: RecordingCaptionSettings
        let cues: [RecordingCaption]
        let incomplete: Bool
    }

    private(set) var options: RecordingCaptionSettings
    private let panel: RecordingCaptionsPanel?
    private let warn: (String) -> Void
    private let translator: Translator?
    private let retainsText: Bool
    private var recognition: Task<Void, Never>?
    private var partialTranslation: Task<Void, Never>?
    private var expiry: Task<Void, Never>?
    private var revision = 0
    private var paused = false
    private var muted = false
    private var microphone = false
    private var stopped = false
    private var closed = false
    private var failed = false
    private var translationFailed = false
    private var phrases: [RecordingCaption] = []
    private var pending: RecordingCaption?
    private var moved = false
    private var canShow: Bool { !paused && !muted && !stopped && !closed }
    private(set) var displayedText = ""

    init(options: RecordingCaptionSettings, panel: RecordingCaptionsPanel?, warn: @escaping (String) -> Void) {
        self.options = options
        self.panel = panel
        self.warn = warn
        retainsText = options.offersSubtitles || options.includesInVideo
        translator = options.translation == nil ? nil : Translator(host: SystemTranslationHost.shared.sessionHost)
        panel?.onPlacement = { [weak self] box in
            guard let self, canShow else { return }
            self.options.position = .custom
            self.options.box = box
            moved = true
        }
    }

    func start(audio: AsyncStream<CaptionAudio>, microphone: Bool = false, recorder: ScreenRecorder? = nil) {
        guard recognition == nil, !closed else { return }
        self.microphone = microphone
        let locale = Locale(identifier: options.language)
        let output: CaptionSpeech.Output = { [weak self] phrase in await self?.receive(phrase) }
        recognition = Task { [weak self, weak recorder] in
            do {
                if #available(macOS 26, *), SpeechTranscriber.isAvailable {
                    try await CaptionSpeech.transcribe(audio, locale: locale, receive: output)
                } else {
                    try await LegacyCaptionSpeech.transcribe(audio, locale: locale, receive: output)
                }
            } catch {
                if !Task.isCancelled { self?.recognitionFailed() }
            }
            await recorder?.stopCaptionAudio()
        }
    }

    private func recognitionFailed() {
        failed = true
        hide()
        if canShow {
            warn(String(localized: "Live captions are unavailable. Check the spoken language in Caption Settings."))
        }
    }

    func receive(_ phrase: CaptionPhrase) async {
        guard !closed, !phrase.text.isEmpty, phrase.start.isFinite, phrase.end.isFinite,
              phrase.updatesPreview || retainsText else { return }
        revision &+= 1
        let current = revision
        partialTranslation?.cancel()
        if phrase.updatesPreview { show(phrase.text) }
        let cue = RecordingCaption(start: phrase.start, end: phrase.end, text: phrase.text, box: options.placement)
        if retainsText { pending = cue }
        guard phrase.isFinal else {
            if options.translation != nil, canShow {
                partialTranslation = Task { [weak self] in
                    do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
                    guard let self, self.canShow, self.revision == current else { return }
                    let text = await self.translated(phrase.text)
                    guard !Task.isCancelled, self.revision == current else { return }
                    self.show(text)
                }
            }
            return
        }
        let text = await translated(phrase.text)
        guard !closed else { return }
        if phrase.updatesPreview, revision == current { show(text) }
        if pending == cue { pending = nil }
        if retainsText {
            phrases.append(.init(start: cue.start, end: cue.end, text: text, box: options.placement))
        }
    }

    private func translated(_ text: String) async -> String {
        guard let translator, let target = options.translation, !translationFailed else { return text }
        let source = Locale(identifier: options.language).language
        guard Translator.identifier(of: source) != target else { return text }
        do {
            let unit = TranslationUnit(lines: [0], text: text, box: .zero)
            let outcome = try await translator.translate([unit], to: .init(identifier: target), from: source)
            if let value = outcome.translations[0], !value.isEmpty { return value }
            if !outcome.inTarget.isEmpty { return text }
        } catch {
            if Task.isCancelled { return text }
        }
        if !Task.isCancelled && !closed && !translationFailed {
            translationFailed = true
            if canShow { warn(String(localized: "Translation unavailable. Showing captions in the spoken language.")) }
        }
        return text
    }

    private func show(_ text: String) {
        guard canShow else { return }
        displayedText = text
        panel?.show(text)
        expiry?.cancel()
        expiry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            self?.hide()
        }
    }

    private func hide() {
        expiry?.cancel()
        expiry = nil
        partialTranslation?.cancel()
        partialTranslation = nil
        displayedText = ""
        panel?.hide()
    }

    func pause(_ value: Bool) {
        revision &+= 1
        paused = value
        if value { hide() }
    }

    func muteMicrophone(_ value: Bool) {
        guard microphone else { return }
        revision &+= 1
        muted = value
        if value { hide() }
    }

    func stopPreview(savingTo settings: SettingsStore? = nil) {
        guard !stopped else { return }
        stopped = true
        hide()
        panel?.close()
        if moved, let settings {
            settings.recordingCaptions.box = options.box
            settings.recordingCaptions.position = .custom
        }
    }

    func cancel() {
        stopPreview()
        closed = true
        recognition?.cancel()
        recognition = nil
        phrases.removeAll()
        pending = nil
        if let translator { Task { await translator.releaseSessions() } }
    }

    /// A speech service still loading a model must never hold Stop or Quit open indefinitely.
    func finish(duration: TimeInterval) async -> Transcript {
        stopPreview()
        if retainsText, let recognition {
            let (completion, signal) = AsyncStream<Bool>.makeStream()
            let completed = Task { await recognition.value; signal.yield(true) }
            let timeout = Task {
                do { try await Task.sleep(for: .seconds(6)) } catch { return }
                signal.yield(false)
            }
            var iterator = completion.makeAsyncIterator()
            if await iterator.next() != true { failed = true }
            completed.cancel()
            timeout.cancel()
            signal.finish()
        }
        if let pending {
            phrases.append(pending)
            failed = true
        }
        let transcript = Transcript(options: options, cues: RecordingCaption.timed(phrases, duration: duration),
                                    incomplete: failed || translationFailed)
        cancel()
        return transcript
    }

    isolated deinit {
        recognition?.cancel()
        partialTranslation?.cancel()
        expiry?.cancel()
        panel?.close()
    }
}
