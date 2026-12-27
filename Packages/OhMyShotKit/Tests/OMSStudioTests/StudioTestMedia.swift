import AVFoundation
import CoreGraphics
import CoreText
import Foundation
import Testing
import VideoToolbox
@testable import OMSStudio

/// The pixel's red, green, and blue in sRGB, counted from the top-left.
func studioRGB(of image: CGImage, x: Int, y: Int) throws -> [Double] {
    let sRGB = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    let context = try #require(CGContext(
        data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: sRGB,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ))
    context.draw(image, in: CGRect(x: -x, y: -(image.height - 1 - y), width: image.width, height: image.height))
    let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
    return withExtendedLifetime(context) { (0..<3).map { Double(bytes[$0]) } }
}

/// A packed, interleaved, 440 Hz PCM tone with sample-accurate timestamps.
func studioSineAudioSample(at sampleOffset: Int, frames: Int, channels: Int, sampleRate: Int, amplitude: Float) throws -> CMSampleBuffer {
    var asbd = AudioStreamBasicDescription(
        mSampleRate: Double(sampleRate),
        mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
        mBytesPerPacket: UInt32(4 * channels),
        mFramesPerPacket: 1,
        mBytesPerFrame: UInt32(4 * channels),
        mChannelsPerFrame: UInt32(channels),
        mBitsPerChannel: 32,
        mReserved: 0
    )
    var format: CMAudioFormatDescription?
    let formatStatus = CMAudioFormatDescriptionCreate(
        allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil,
        extensions: nil, formatDescriptionOut: &format
    )
    try #require(formatStatus == noErr)
    let description = try #require(format)

    let totalFloats = frames * channels
    var samples = [Float](repeating: 0, count: totalFloats)
    for frame in 0..<frames {
        let value = Float(sin(Double(sampleOffset + frame) / Double(sampleRate) * 440 * 2 * .pi)) * amplitude
        for channel in 0..<channels {
            samples[frame * channels + channel] = value
        }
    }
    let byteCount = totalFloats * MemoryLayout<Float>.stride
    var block: CMBlockBuffer?
    let allocationStatus = CMBlockBufferCreateWithMemoryBlock(
        allocator: nil, memoryBlock: nil, blockLength: byteCount, blockAllocator: nil, customBlockSource: nil,
        offsetToData: 0, dataLength: byteCount, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block
    )
    try #require(allocationStatus == kCMBlockBufferNoErr)
    let blockBuffer = try #require(block)
    let copyStatus = try samples.withUnsafeBytes { bytes in
        CMBlockBufferReplaceDataBytes(with: try #require(bytes.baseAddress), blockBuffer: blockBuffer, offsetIntoDestination: 0, dataLength: byteCount)
    }
    try #require(copyStatus == kCMBlockBufferNoErr)
    var sampleBuffer: CMSampleBuffer?
    let pts = CMTime(value: CMTimeValue(sampleOffset), timescale: CMTimeScale(sampleRate))
    let sampleStatus = CMAudioSampleBufferCreateReadyWithPacketDescriptions(
        allocator: nil, dataBuffer: blockBuffer, formatDescription: description, sampleCount: frames,
        presentationTimeStamp: pts, packetDescriptions: nil, sampleBufferOut: &sampleBuffer
    )
    try #require(sampleStatus == noErr)
    return try #require(sampleBuffer)
}

/// The values reported by a package or GIF export, in callback order.
nonisolated final class StudioProgressLog: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [Double] = []
    var values: [Double] { lock.withLock { events } }
    func add(_ value: Double) { lock.withLock { events.append(value) } }
}

enum StudioTestMedia {
    /// An AVFoundation call may block its thread. Give the test a deadline without joining a blocked task.
    static func within<Value: Sendable>(
        _ timeout: Duration, _ work: @escaping @Sendable () async -> Value
    ) async -> Value? {
        let result = AsyncStream<Value>.makeStream()
        let worker = Task.detached {
            guard !Task.isCancelled else { return }
            result.continuation.yield(await work())
        }
        let timer = Task.detached {
            try await Task.sleep(for: timeout)
            result.continuation.finish()
        }
        defer {
            worker.cancel()
            timer.cancel()
            result.continuation.finish()
        }
        var iterator = result.stream.makeAsyncIterator()
        return await iterator.next()
    }

    nonisolated static func exactFrame(_ generator: sending AVAssetImageGenerator, at seconds: Double) async throws -> CGImage {
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        return try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image
    }

    /// Check status even on the fast path. A failed encoder may never signal readiness again.
    static func waitUntilReady(_ input: AVAssetWriterInput, writer: AVAssetWriter, deadline: ContinuousClock.Instant) async throws {
        try await waitUntilReady(deadline: deadline, status: { writer.status }, error: { writer.error }) {
            input.isReadyForMoreMediaData
        }
    }

    static func waitUntilReady(
        deadline: ContinuousClock.Instant, status: () -> AVAssetWriter.Status,
        error: () -> Error? = { nil }, ready: () -> Bool
    ) async throws {
        while true {
            try Task.checkCancellation()
            guard status() == .writing else { throw error() ?? StudioError.writingFailed("Writer stopped before append") }
            if ready() { return }
            guard .now < deadline else { throw StudioError.writingFailed("Timed out waiting for media input") }
            try await Task.sleep(for: .milliseconds(1))
        }
    }

    /// Only a fully finalized fixture belongs to the caller. On failure, clean the partial file here.
    static func write(to url: URL, as type: AVFileType, _ feed: (AVAssetWriter) async throws -> Void) async throws -> URL {
        try Task.checkCancellation()
        guard !FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else { throw CocoaError(.fileWriteFileExists) }
        let writer = try AVAssetWriter(outputURL: url, fileType: type)
        do {
            try await feed(writer)
            try Task.checkCancellation()
            guard writer.status == .writing else { throw writer.error ?? StudioError.writingFailed("Writer stopped before finish") }
            await writer.finishWriting()
            try Task.checkCancellation()
            guard writer.status == .completed else { throw writer.error ?? StudioError.writingFailed("Writer did not finish") }
            return url
        } catch {
            if writer.status == .writing { writer.cancelWriting() }
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    static func start(_ writer: AVAssetWriter) throws {
        guard writer.startWriting() else { throw writer.error ?? StudioError.writingFailed("Writer did not start") }
        writer.startSession(atSourceTime: .zero)
    }

    static func checkAppend(_ appended: Bool, writer: AVAssetWriter) throws {
        guard appended else { throw writer.error ?? StudioError.writingFailed("Writer rejected a sample") }
    }

    static func frame(in pool: CVPixelBufferPool, draw: (UnsafeMutableRawPointer, Int) throws -> Void) throws -> CVPixelBuffer {
        var made: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made) == kCVReturnSuccess, let pixels = made,
              CVPixelBufferLockBaseAddress(pixels, []) == kCVReturnSuccess else { throw StudioError.renderFailed }
        defer { CVPixelBufferUnlockBaseAddress(pixels, []) }
        guard let base = CVPixelBufferGetBaseAddress(pixels) else { throw StudioError.renderFailed }
        try draw(base, CVPixelBufferGetBytesPerRow(pixels))
        return pixels
    }

    static func movie(
        width: Int, height: Int, frames: some Sequence<Int>, settings: [String: Any] = [:],
        time: (Int) -> CMTime = { CMTime(value: CMTimeValue($0), timescale: 30) }, end: CMTime? = nil,
        draw: (Int, UnsafeMutableRawPointer, Int) throws -> Void
    ) async throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "OMSStudioTests-\(UUID()).mov")
        return try await write(to: url, as: .mov) { writer in
            var output = settings
            output[AVVideoCodecKey] = AVVideoCodecType.h264
            output[AVVideoWidthKey] = width
            output[AVVideoHeightKey] = height
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: output)
            let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
            ])
            try #require(writer.canAdd(input))
            writer.add(input)
            try start(writer)
            let pool = try #require(adaptor.pixelBufferPool)
            for index in frames {
                try await waitUntilReady(input, writer: writer, deadline: .now + .seconds(30))
                let pixels = try frame(in: pool) { try draw(index, $0, $1) }
                try checkAppend(adaptor.append(pixels, withPresentationTime: time(index)), writer: writer)
            }
            input.markAsFinished()
            if let end {
                guard writer.status == .writing else { throw writer.error ?? StudioError.writingFailed("Writer stopped before session end") }
                writer.endSession(atSourceTime: end)
            }
        }
    }

    static var rec709: [String: String] {
        [
            AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2, AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
            AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
        ]
    }

    static var scrollingSettings: [String: Any] {
        [
            AVVideoColorPropertiesKey: rec709,
            AVVideoCompressionPropertiesKey: [
                AVVideoQualityKey: 0.6, AVVideoExpectedSourceFrameRateKey: 30, AVVideoMaxKeyFrameIntervalDurationKey: 2,
                AVVideoAllowFrameReorderingKey: false, kVTCompressionPropertyKey_RealTime as String: true,
            ],
        ]
    }

    /// The same seeded sequence of words serves both quality checks and the scrolling benchmark.
    static func textPage(
        width: Int, pageHeight: Int, fontSize: CGFloat, characters: Int, left: CGFloat, top: Double, lineHeight: Double
    ) throws -> (CGImage, CGColorSpace, UInt32) {
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        let sRGB = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let pageContext = try #require(CGContext(
            data: nil, width: width, height: pageHeight, bitsPerComponent: 8, bytesPerRow: 0, space: sRGB, bitmapInfo: bitmapInfo
        ))
        pageContext.setFillColor(CGColor(red: 0.97, green: 0.97, blue: 0.97, alpha: 1))
        pageContext.fill(CGRect(x: 0, y: 0, width: width, height: pageHeight))
        let words = ["screen", "capture", "studio", "movie", "quality", "export", "pointer", "zoom", "frame", "cursor", "the", "of", "and", "a", "to", "in", "is", "that", "for", "with"]
        let attributes: [NSAttributedString.Key: Any] = [
            kCTFontAttributeName as NSAttributedString.Key: CTFontCreateWithName("Helvetica" as CFString, fontSize, nil),
            kCTForegroundColorAttributeName as NSAttributedString.Key: CGColor(red: 0.1, green: 0.1, blue: 0.12, alpha: 1),
        ]
        var seed: UInt64 = 12345
        var baseline = Double(pageHeight) - top
        while baseline > 20 {
            var line = ""
            while line.count < characters {
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                line += words[Int(seed >> 33) % words.count] + " "
            }
            pageContext.textPosition = CGPoint(x: left, y: baseline)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: line, attributes: attributes)), pageContext)
            baseline -= lineHeight
        }
        return (try #require(pageContext.makeImage()), sRGB, bitmapInfo)
    }
}
