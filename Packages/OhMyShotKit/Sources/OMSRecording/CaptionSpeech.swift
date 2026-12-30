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

    public init(text: String, start: TimeInterval, end: TimeInterval, isFinal: Bool) {
        self.text = text
        self.start = start
        self.end = end
        self.isFinal = isFinal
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
        let results = recognizer.results
        let delivery = Task {
            for try await result in results {
                try Task.checkCancellation()
                let text = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                await receive(CaptionPhrase(text: text, start: result.range.start.seconds,
                                            end: result.range.end.seconds, isFinal: result.isFinal))
            }
        }
        do {
            try await analyzer.start(inputSequence: inputs)
            var conversion = Resampler()
            for await packet in audio {
                try Task.checkCancellation()
                let samples = try conversion.convert(packet, to: format)
                guard samples.frameLength > 0 else { continue }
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
