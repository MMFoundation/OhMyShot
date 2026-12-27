import AVFoundation
import CoreMedia
import Foundation

/// Reads an asset's audio off the main actor into normalized peak amplitude bins (`0...1`) for rendering
/// a lightweight waveform silhouette along the Studio timeline.
nonisolated public enum StudioWaveform {
    /// Extracts `binCount` normalized peak amplitude bins (`0...1`) across the duration of `url` (or `duration` when specified).
    /// Returns an empty array when `url` has no audio tracks, cannot be read, or the task is cancelled.
    @concurrent
    public static func extract(from url: URL, binCount: Int = 200, duration: Double? = nil) async -> [Float] {
        await extract(from: [url], binCount: binCount, duration: duration)
    }

    /// Extracts `binCount` normalized peak amplitude bins (`0...1`) combined across all readable audio assets in `urls`
    /// (for example, Studio's separate system audio and microphone `.m4a` tracks).
    @concurrent
    public static func extract(from urls: [URL], binCount: Int = 200, duration: Double? = nil) async -> [Float] {
        guard binCount > 0, !urls.isEmpty, !Task.isCancelled else { return [] }
        var combined: [Float]?
        for url in urls {
            guard !Task.isCancelled else { return [] }
            guard let peaks = await rawPeaks(from: url, binCount: binCount, referenceDuration: duration) else { continue }
            if var current = combined {
                for index in 0..<min(current.count, peaks.count) {
                    current[index] = max(current[index], peaks[index])
                }
                combined = current
            } else {
                combined = peaks
            }
        }
        guard let combined, !Task.isCancelled else { return [] }
        return normalize(peaks: combined)
    }

    private static func rawPeaks(from url: URL, binCount: Int, referenceDuration: Double?) async -> [Float]? {
        var bins = [Float](repeating: 0, count: binCount)
        let complete = await StudioAudioReader.read(from: url, duration: referenceDuration) { time, value, duration in
            let bin = min(Int(time / duration * Double(binCount)), binCount - 1)
            bins[bin] = max(bins[bin], abs(value))
        }
        return complete ? bins : nil
    }

    /// Downsamples linear PCM mono `samples` into `binCount` normalized peak amplitude bins (`0...1`).
    public static func binPeaks(samples: [Float], binCount: Int) -> [Float] {
        guard binCount > 0 else { return [] }
        guard !samples.isEmpty else { return [Float](repeating: 0, count: binCount) }
        var bins = [Float](repeating: 0, count: binCount)
        let count = samples.count
        for index in 0..<count {
            let value = samples[index]
            guard value.isFinite else { continue }
            let bin = min(max((index * binCount) / count, 0), binCount - 1)
            let magnitude = abs(value)
            if magnitude > bins[bin] {
                bins[bin] = magnitude
            }
        }
        return normalize(peaks: bins)
    }

    /// Normalizes raw peak amplitudes into `0...1`. Non-finite and negative values clamp to `0`;
    /// silent inputs (peak `<= 1e-6`) return all zeros.
    public static func normalize(peaks: [Float]) -> [Float] {
        var maximum: Float = 0
        for value in peaks where value.isFinite && value > maximum {
            maximum = value
        }
        guard maximum > 1e-6 else {
            return [Float](repeating: 0, count: peaks.count)
        }
        return peaks.map { value in
            guard value.isFinite, value > 0 else { return 0 }
            return min(max(value / maximum, 0), 1)
        }
    }
}

/// Streams a timed 8 kHz mono mix. Reductions must discard their partial results on failure.
nonisolated enum StudioAudioReader {
    private static let analysisSampleRate = 8_000.0

    static func read(
        from url: URL, duration referenceDuration: Double?, sample: (_ time: Double, _ value: Float, _ duration: Double) -> Void
    ) async -> Bool {
        guard !Task.isCancelled else { return false }
        let asset = AVURLAsset(url: url)
        guard
            let tracks = try? await asset.loadTracks(withMediaType: .audio),
            !tracks.isEmpty,
            let assetDuration = try? await asset.load(.duration).seconds,
            assetDuration.isFinite, assetDuration > 0
        else { return false }
        let duration = referenceDuration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? assetDuration
        guard !Task.isCancelled else { return false }

        guard let reader = try? AVAssetReader(asset: asset) else { return false }
        let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: analysisSampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false,
            AVLinearPCMIsBigEndianKey: false,
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return false }
        reader.add(output)
        guard reader.startReading() else { return false }

        defer { if reader.status == .reading { reader.cancelReading() } }
        var scratch: [Float] = []
        var buffersRead = 0
        while let buffer = output.copyNextSampleBuffer() {
            buffersRead += 1
            if buffersRead.isMultiple(of: 16), Task.isCancelled { return false }
            let pts = buffer.presentationTimeStamp.seconds
            guard pts.isFinite, let block = CMSampleBufferGetDataBuffer(buffer) else { return false }
            let byteLength = CMBlockBufferGetDataLength(block)
            let count = byteLength / MemoryLayout<Float>.stride
            guard count > 0, count == buffer.numSamples, byteLength.isMultiple(of: MemoryLayout<Float>.stride) else { return false }
            if scratch.count < count { scratch = [Float](repeating: 0, count: count) }
            let status = scratch.withUnsafeMutableBytes { destination in
                guard let address = destination.baseAddress else { return OSStatus(-1) }
                return CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: byteLength, destination: address)
            }
            guard status == kCMBlockBufferNoErr else { return false }
            for index in 0..<count {
                let value = scratch[index]
                guard value.isFinite else { return false }
                let time = pts + Double(index) / analysisSampleRate
                if time >= 0, time < duration { sample(time, value, duration) }
            }
        }
        return buffersRead > 0 && reader.status == .completed && !Task.isCancelled
    }
}
