import AVFoundation
import CoreMedia
import Foundation

/// On-device audio silence / pause detector for removing dead air from recordings directly on the Studio timeline.
nonisolated public enum StudioSilenceDetector {
    /// Analysis sample rate (mono 8 kHz is fast and plenty accurate for speech/system pause boundaries).
    private static let sampleRate = 8_000.0
    /// RMS window duration in seconds (50 ms).
    public static let windowDuration = 0.05

    /// Detects silent stretches across one or more audio assets (such as separate system and microphone `.m4a` tracks).
    /// A window is silent only when ALL provided tracks are below `thresholdDB`.
    @concurrent
    public static func detectSilences(
        in urls: [URL],
        duration: Double,
        thresholdDB: Double = -40,
        minimumDuration: Double = 0.8,
        padding: Double = 0.15
    ) async -> [ClosedRange<Double>] {
        guard duration.isFinite, duration > 0, !urls.isEmpty, !Task.isCancelled else { return [] }
        let windowCount = max(1, Int((duration / windowDuration).rounded(.up)))
        var combined: [Float]?
        for url in urls {
            guard !Task.isCancelled else { return [] }
            guard let rms = await rmsWindows(from: url, windowCount: windowCount, duration: duration) else { continue }
            if var existing = combined {
                for index in 0..<min(existing.count, rms.count) {
                    existing[index] = max(existing[index], rms[index])
                }
                combined = existing
            } else {
                combined = rms
            }
        }
        guard let combined else { return [] }
        return findSilences(
            rmsWindows: combined,
            windowDuration: windowDuration,
            duration: duration,
            thresholdDB: thresholdDB,
            minimumDuration: minimumDuration,
            padding: padding
        )
    }

    /// Pure silence-interval finder operating on precomputed per-window RMS amplitudes (`0...1`).
    /// Keeps `padding` seconds on each side of speech so cuts sound natural instead of clipped.
    public static func findSilences(
        rmsWindows: [Float],
        windowDuration: Double = Self.windowDuration,
        duration: Double,
        thresholdDB: Double = -40,
        minimumDuration: Double = 0.8,
        padding: Double = 0.15
    ) -> [ClosedRange<Double>] {
        guard !rmsWindows.isEmpty, windowDuration > 0, duration.isFinite, duration > 0 else { return [] }
        let thresholdLinear = Float(pow(10.0, min(max(thresholdDB, -90), -6) / 20.0))
        let minSilence = max(0.1, minimumDuration)
        let pad = max(0, padding)

        var silences: [ClosedRange<Double>] = []
        var runStart: Int?

        func closeRun(endIndex: Int) {
            guard let startIndex = runStart else { return }
            runStart = nil
            let rawStart = Double(startIndex) * windowDuration
            let rawEnd = min(duration, Double(endIndex) * windowDuration)
            guard rawEnd - rawStart >= minSilence else { return }
            let trimmedStart = startIndex == 0 ? 0 : rawStart + pad
            let trimmedEnd = rawEnd >= duration - windowDuration * 0.5 ? duration : rawEnd - pad
            guard trimmedEnd - trimmedStart >= StudioProject.minimumKeptDuration else { return }
            silences.append(trimmedStart...trimmedEnd)
        }

        for index in rmsWindows.indices {
            let level = rmsWindows[index]
            let silent = !level.isFinite || level <= thresholdLinear
            if silent {
                if runStart == nil { runStart = index }
            } else {
                closeRun(endIndex: index)
            }
        }
        closeRun(endIndex: rmsWindows.count)

        return StudioProject.normalizedCuts(silences, duration: duration)
    }

    private static func rmsWindows(from url: URL, windowCount: Int, duration: Double) async -> [Float]? {
        let asset = AVURLAsset(url: url)
        guard
            let tracks = try? await asset.loadTracks(withMediaType: .audio),
            !tracks.isEmpty,
            let assetDuration = try? await asset.load(.duration).seconds,
            assetDuration.isFinite, assetDuration > 0
        else { return nil }
        guard !Task.isCancelled else { return nil }

        guard let reader = try? AVAssetReader(asset: asset) else { return nil }
        let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false,
            AVLinearPCMIsBigEndianKey: false,
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return nil }
        reader.add(output)
        guard reader.startReading() else { return nil }

        var sumSquares = [Double](repeating: 0, count: windowCount)
        var counts = [Int](repeating: 0, count: windowCount)
        var scratch: [Float] = []
        var buffersRead = 0
        let invSampleRate = 1.0 / sampleRate
        let invWindow = 1.0 / windowDuration

        while let sample = output.copyNextSampleBuffer() {
            buffersRead += 1
            if buffersRead.isMultiple(of: 16), Task.isCancelled {
                reader.cancelReading()
                return nil
            }
            guard let blockBuffer = CMSampleBufferGetDataBuffer(sample) else { continue }
            let pts = sample.presentationTimeStamp.seconds
            guard pts.isFinite else { continue }
            let byteLength = CMBlockBufferGetDataLength(blockBuffer)
            let floatCount = byteLength / MemoryLayout<Float>.stride
            guard floatCount > 0 else { continue }
            if scratch.count < floatCount {
                scratch = [Float](repeating: 0, count: floatCount)
            }
            let status = scratch.withUnsafeMutableBytes { destination in
                guard let baseAddress = destination.baseAddress else { return OSStatus(-1) }
                return CMBlockBufferCopyDataBytes(
                    blockBuffer,
                    atOffset: 0,
                    dataLength: floatCount * MemoryLayout<Float>.stride,
                    destination: baseAddress
                )
            }
            guard status == kCMBlockBufferNoErr else { continue }

            for index in 0..<floatCount {
                let value = scratch[index]
                guard value.isFinite else { continue }
                let time = pts + Double(index) * invSampleRate
                guard time >= 0, time < duration else { continue }
                let bin = min(max(Int(time * invWindow), 0), windowCount - 1)
                let d = Double(value)
                sumSquares[bin] += d * d
                counts[bin] += 1
            }
        }

        if Task.isCancelled {
            reader.cancelReading()
            return nil
        }

        return (0..<windowCount).map { index in
            let count = counts[index]
            guard count > 0 else { return 0 }
            return Float((sumSquares[index] / Double(count)).squareRoot())
        }
    }
}
