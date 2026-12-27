import Foundation

/// On-device audio silence / pause detector for removing dead air from recordings directly on the Studio timeline.
nonisolated public enum StudioSilenceDetector {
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
        guard duration.isFinite, duration > 0, !urls.isEmpty, !Task.isCancelled,
              let windowCount = Int(exactly: (duration / windowDuration).rounded(.up)) else { return [] }
        var combined = [Float](repeating: 0, count: windowCount)
        for url in urls {
            guard !Task.isCancelled, let rms = await rmsWindows(from: url, windowCount: windowCount, duration: duration) else { return [] }
            for index in combined.indices { combined[index] = max(combined[index], rms[index]) }
        }
        guard !Task.isCancelled else { return [] }
        let silences = findSilences(
            rmsWindows: combined,
            windowDuration: windowDuration,
            duration: duration,
            thresholdDB: thresholdDB,
            minimumDuration: minimumDuration,
            padding: padding
        )
        return Task.isCancelled ? [] : silences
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
        guard !rmsWindows.isEmpty, windowDuration.isFinite, windowDuration > 0, duration.isFinite, duration > 0 else { return [] }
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
            let trimmedEnd = rawEnd == duration ? duration : rawEnd - pad
            guard trimmedEnd - trimmedStart >= StudioProject.minimumKeptDuration else { return }
            silences.append(trimmedStart...trimmedEnd)
        }

        for index in rmsWindows.indices {
            let level = rmsWindows[index]
            if level.isFinite, level >= 0, level <= thresholdLinear {
                if runStart == nil { runStart = index }
            } else {
                closeRun(endIndex: index)
            }
        }
        closeRun(endIndex: rmsWindows.count)

        return StudioProject.normalizedCuts(silences, duration: duration)
    }

    private static func rmsWindows(from url: URL, windowCount: Int, duration: Double) async -> [Float]? {
        var sumSquares = [Double](repeating: 0, count: windowCount)
        var counts = [Int](repeating: 0, count: windowCount)
        let windowsPerSecond = 1 / windowDuration
        let complete = await StudioAudioReader.read(from: url, duration: duration) { time, value, _ in
            let bin = min(Int(time * windowsPerSecond), windowCount - 1)
            sumSquares[bin] += Double(value) * Double(value)
            counts[bin] += 1
        }
        guard complete else { return nil }
        return counts.indices.map { index in
            // Leave windows with no samples uncut.
            guard counts[index] > 0 else { return .infinity }
            return Float((sumSquares[index] / Double(counts[index])).squareRoot())
        }
    }
}
