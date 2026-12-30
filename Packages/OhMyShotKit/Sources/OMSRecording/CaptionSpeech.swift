import AVFoundation
import CoreMedia
import Foundation
import Speech
import os

public struct CaptionPhrase: Equatable, Sendable {
    public let text: String
    public let start: TimeInterval
    public let end: TimeInterval
    public let isFinal: Bool
    /// Finalizing a long utterance must not replay earlier sentences over the live preview.
    public let updatesPreview: Bool

    public init(text: String, start: TimeInterval, end: TimeInterval, isFinal: Bool, updatesPreview: Bool = true) {
        self.text = text
        self.start = start
        self.end = end
        self.isFinal = isFinal
        self.updatesPreview = updatesPreview
    }
}

public enum CaptionSpeech {
    public enum Failure: Error { case unavailable, needsDownload, audioFormat }
    public typealias Output = @Sendable (CaptionPhrase) async -> Void

    /// No automatic downloads. The user chooses language packs in Settings.
    @available(macOS 26, *)
    @concurrent public static func transcribe(
        _ audio: AsyncStream<CaptionAudio>, locale: Locale, receive: @escaping Output
    ) async throws {
        guard SpeechTranscriber.isAvailable,
              let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else { throw Failure.unavailable }
        let recognizer = SpeechTranscriber(locale: supported, preset: .timeIndexedProgressiveTranscription)
        // A compatible installed speech pack can be usable even when AssetInventory reports
        // only "supported" for this module preset. Never download a missing language on record.
        let installed = await SpeechTranscriber.installedLocales
        guard installed.contains(where: { $0.identifier == supported.identifier }) else { throw Failure.needsDownload }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [recognizer]) else { throw Failure.audioFormat }
        let analyzer = SpeechAnalyzer(modules: [recognizer])
        let (inputs, writer) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .bufferingNewest(150))
        let pauses = OSAllocatedUnfairLock(initialState: CaptionPauses())
        let results = recognizer.results
        let delivery = Task {
            for try await result in results {
                try Task.checkCancellation()
                let text = String(result.text.characters)
                let start = result.range.start.seconds, end = result.range.end.seconds
                if result.isFinal {
                    let words = result.text.runs.compactMap { run -> CaptionPauses.Word? in
                        guard let time = run.audioTimeRange?.start, let range = Range(run.range, in: text),
                              let index = text[range].firstIndex(where: { !$0.isWhitespace }) else { return nil }
                        return .init(index: index, time: time.seconds)
                    }
                    let snapshot = pauses.withLock { $0 }
                    for phrase in snapshot.split(text, start: start, end: end, words: words) {
                        try Task.checkCancellation()
                        await receive(phrase)
                    }
                } else {
                    let partial = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !partial.isEmpty { await receive(.init(text: partial, start: start, end: end, isFinal: false)) }
                }
            }
        }
        do {
            try await analyzer.start(inputSequence: inputs)
            var conversion = Resampler()
            for await packet in audio {
                try Task.checkCancellation()
                let samples = try conversion.convert(packet, to: format)
                guard samples.frameLength > 0 else { continue }
                pauses.withLock { $0.append(packet) }
                let offset = CMTime(seconds: packet.time, preferredTimescale: CMTimeScale(format.sampleRate))
                if case .terminated = writer.yield(AnalyzerInput(buffer: samples, bufferStartTime: offset)) { break }
            }
            writer.finish()
            try Task.checkCancellation()
            try await withTaskCancellationHandler {
                try await analyzer.finalizeAndFinishThroughEndOfInput()
                try await delivery.value
            } onCancel: {
                delivery.cancel()
                Task { await analyzer.cancelAndFinishNow() }
            }
        } catch {
            writer.finish()
            delivery.cancel()
            await analyzer.cancelAndFinishNow()
            throw error
        }
    }

    /// Each recognition session owns one resampler. A new input format starts a new converter.
    private struct Resampler {
        var current: AVAudioConverter?

        mutating func convert(_ packet: CaptionAudio, to format: AVAudioFormat) throws -> AVAudioPCMBuffer {
            guard let input = AVAudioFormat(standardFormatWithSampleRate: packet.rate, channels: 1) else { throw Failure.audioFormat }
            if input == format, let buffer = packet.pcm() { return buffer }
            if current?.inputFormat != input {
                current = AVAudioConverter(from: input, to: format)
                current?.primeMethod = .none
            }
            let count = ceil(Double(packet.samples.count) * format.sampleRate / packet.rate) + 32
            guard let converter = current, let capacity = AVAudioFrameCount(exactly: count),
                  let result = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { throw Failure.audioFormat }
            var error: NSError?
            let supplied = OSAllocatedUnfairLock(initialState: false)
            let status = converter.convert(to: result, error: &error) { _, status in
                let first = supplied.withLock { used in
                    defer { used = true }
                    return !used
                }
                let buffer = first ? packet.pcm() : nil
                status.pointee = buffer == nil ? .noDataNow : .haveData
                return buffer
            }
            if let error { throw error }
            guard status != .error else { throw Failure.audioFormat }
            return result
        }
    }
}
