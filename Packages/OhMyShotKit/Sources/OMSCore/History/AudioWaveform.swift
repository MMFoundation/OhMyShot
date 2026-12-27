import AVFoundation
import CoreGraphics
import CoreMedia
import Foundation

/// A recording of sound alone, as its card and Capture History show it: how loud it is along its length, in bars.
enum AudioWaveform {
    /// How many bars the picture has.
    static let barCount = 48
    /// The quietest the bars show, in decibels below full scale: quieter is no taller than silence.
    static let floor: Float = -54
    /// The rate the sound is read at: enough for its loudness, and quick to read.
    private static let sampleRate = 8_000.0

    /// The picture of the sound at `url`, `maxPixels` wide and half as tall: bars of its loudness, from start to end, on
    /// nothing, so the card's or the grid's background shows behind them. Nil when it holds no sound that can be read.
    @concurrent
    static func picture(of url: URL, maxPixels: Int) async -> CGImage? {
        guard let peaks = await peaks(of: url, count: barCount), !Task.isCancelled else { return nil }
        return picture(of: peaks, width: max(maxPixels, 2 * barCount), height: max(maxPixels / 2, 2))
    }

    /// How loud each of `count` equal parts of the sound at `url` is at its loudest, from 0 (`floor` or quieter) to 1 (full
    /// scale), all its tracks mixed into one.
    static func peaks(of url: URL, count: Int, isCancelled: @Sendable () -> Bool = { Task.isCancelled }) async -> [Float]? {
        let asset = AVURLAsset(url: url)
        guard count > 0, !isCancelled(),
              let tracks = try? await asset.loadTracks(withMediaType: .audio), !tracks.isEmpty,
              let duration = try? await asset.load(.duration), duration.seconds > 0,
              let sampleCount = Int(exactly: (duration.seconds * sampleRate).rounded(.down)),
              let reader = try? AVAssetReader(asset: asset)
        else { return nil }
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
        guard !isCancelled(), reader.startReading() else { return nil }
        let total = max(1, sampleCount)
        var loudest = [Float](repeating: 0, count: count)
        var position = 0
        var samples: [Float] = []
        while let buffer = output.copyNextSampleBuffer() {
            if isCancelled() {
                reader.cancelReading()
                return nil
            }
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let frames = CMSampleBufferGetNumSamples(buffer)
            guard frames > 0, CMBlockBufferGetDataLength(block) >= frames * MemoryLayout<Float>.size else { continue }
            if samples.count < frames { samples = [Float](repeating: 0, count: frames) }
            let copied = samples.withUnsafeMutableBytes { bytes in
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: frames * MemoryLayout<Float>.size, destination: bytes.baseAddress!)
            }
            guard copied == kCMBlockBufferNoErr else { continue }
            for index in 0..<frames {
                if index.isMultiple(of: 4096), isCancelled() {
                    reader.cancelReading()
                    return nil
                }
                let bar = min(count - 1, (position + index) * count / total)
                loudest[bar] = max(loudest[bar], abs(samples[index]))
            }
            position += frames
        }
        guard reader.status == .completed, !isCancelled() else { return nil }
        return loudest.map(level)
    }

    /// Where a sample at `amplitude` (of full scale) comes between `floor` and full scale, from 0 to 1.
    static func level(_ amplitude: Float) -> Float {
        guard amplitude > 0 else { return 0 }
        let decibels = 20 * log10(amplitude)
        return min(max((decibels - floor) / -floor, 0), 1)
    }

    /// Bars of `levels`, across the middle of a picture `width` by `height` pixels; silence is a dot.
    static func picture(of levels: [Float], width: Int, height: Int) -> CGImage? {
        guard !levels.isEmpty, let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return nil }
        let inset = CGFloat(width) * 0.06
        let step = (CGFloat(width) - 2 * inset) / CGFloat(levels.count)
        let barWidth = max(1, (step * 0.6).rounded())
        let tallest = CGFloat(height) * 0.7
        // A gray that reads on a light card and a dark one alike.
        context.setFillColor(CGColor(gray: 0.55, alpha: 1))
        for (index, level) in levels.enumerated() {
            let barHeight = max(barWidth, (tallest * CGFloat(level)).rounded())
            let bar = CGRect(
                x: (inset + step * CGFloat(index) + (step - barWidth) / 2).rounded(), y: ((CGFloat(height) - barHeight) / 2).rounded(),
                width: barWidth, height: barHeight
            )
            context.addPath(CGPath(roundedRect: bar, cornerWidth: barWidth / 2, cornerHeight: barWidth / 2, transform: nil))
        }
        context.fillPath()
        return context.makeImage()
    }
}
