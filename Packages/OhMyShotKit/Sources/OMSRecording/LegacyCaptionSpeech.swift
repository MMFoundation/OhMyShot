import AVFoundation
import Foundation
import Speech

/// On macOS 15 and Macs without SpeechTranscriber, use only a locale the installed recognizer can
/// handle offline. Authorization is requested from Caption Settings, never when a recording starts.
@MainActor
public final class LegacyCaptionSpeech {
    private let recognizer: SFSpeechRecognizer
    private var tasks: [UUID: SFSpeechRecognitionTask] = [:]
    private var current: (id: UUID, start: TimeInterval, request: SFSpeechAudioBufferRecognitionRequest)?
    private var failed = false
    private var pauses = CaptionPauses()
    private let results: AsyncStream<CaptionPhrase>.Continuation

    private init(locale: Locale, results: AsyncStream<CaptionPhrase>.Continuation) throws {
        guard SFSpeechRecognizer.authorizationStatus() == .authorized, let engine = SFSpeechRecognizer(locale: locale),
              engine.supportsOnDeviceRecognition, engine.isAvailable else { throw CaptionSpeech.Failure.unavailable }
        engine.queue = .main
        recognizer = engine
        self.results = results
    }

    public static func transcribe(
        _ audio: AsyncStream<CaptionAudio>, locale: Locale, receive: @escaping CaptionSpeech.Output
    ) async throws {
        let (phrases, output) = AsyncStream<CaptionPhrase>.makeStream()
        let engine = try LegacyCaptionSpeech(locale: locale, results: output)
        let delivery = Task {
            for await phrase in phrases { await receive(phrase) }
        }
        defer {
            engine.cancel()
            delivery.cancel()
        }
        for await packet in audio {
            try Task.checkCancellation()
            guard !engine.failed else { throw CaptionSpeech.Failure.unavailable }
            try engine.accept(packet)
        }
        engine.current?.request.endAudio()
        let deadline = ContinuousClock.now + .seconds(2)
        while !engine.tasks.isEmpty && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(30))
        }
        output.finish()
        await delivery.value
    }

    private func accept(_ packet: CaptionAudio) throws {
        guard let buffer = packet.pcm() else { throw CaptionSpeech.Failure.audioFormat }
        if let current, packet.time - current.start >= 45 {
            current.request.endAudio()
            self.current = nil
        }
        if current == nil { try begin(at: packet.time) }
        pauses.append(packet)
        current?.request.append(buffer)
    }

    private func begin(at start: TimeInterval) throws {
        guard recognizer.supportsOnDeviceRecognition, recognizer.isAvailable else { throw CaptionSpeech.Failure.unavailable }
        let id = UUID()
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        current = (id, start, request)
        tasks[id] = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString ?? ""
            let segments = result?.bestTranscription.segments ?? []
            let first = segments.first?.timestamp ?? 0
            let end = segments.last.map { $0.timestamp + $0.duration } ?? first
            let final = result?.isFinal == true
            let words: [CaptionPauses.Word] = final ? segments.compactMap { segment in
                guard let range = Range(segment.substringRange, in: text) else { return nil }
                return .init(index: range.lowerBound, time: start + segment.timestamp)
            } : []
            let finished = final || error != nil
            // A request that ends in silence can start again on the next buffer.
            let noSpeech = (error as NSError?)?.domain == "kAFAssistantErrorDomain" && (error as NSError?)?.code == 1110
            let failed = error != nil && !noSpeech
            Task { @MainActor in
                guard let self, self.tasks[id] != nil else { return }
                if final {
                    for phrase in self.pauses.split(text, start: start + first, end: start + end, words: words) {
                        self.results.yield(phrase)
                    }
                } else if !text.isEmpty {
                    self.results.yield(CaptionPhrase(text: text, start: start + first, end: start + end, isFinal: false))
                }
                if finished {
                    self.tasks[id] = nil
                    if self.current?.id == id {
                        self.current = nil
                        self.failed = failed
                    }
                }
            }
        }
    }

    private func cancel() {
        current?.request.endAudio()
        current = nil
        let pending = tasks.values
        tasks.removeAll()
        for task in pending { task.cancel() }
        results.finish()
    }
}
