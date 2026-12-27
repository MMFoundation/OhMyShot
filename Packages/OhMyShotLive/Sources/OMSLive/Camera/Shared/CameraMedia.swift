import CoreMedia
import CoreVideo
import Foundation

/// The app and the CMIO system extension compile this contract independently.
enum CameraMedia {
    static let width = 1280
    static let height = 720
    static let fps: Int32 = 30
    static let frameDuration = CMTime(value: 1, timescale: fps)
    static let timerInterval = DispatchTimeInterval.nanoseconds(1_000_000_000 / Int(fps))
    static let pixelFormat = kCVPixelFormatType_32BGRA
    static let queueDepth = 3

    /// Different device and stream IDs let a development camera coexist with the release camera.
    static func identifiers(development: Bool) -> (device: UUID, source: UUID, sink: UUID) {
        let suffix: UInt8 = development ? 1 : 0
        func id(_ index: UInt8) -> UUID {
            UUID(uuid: (0xe6, 0xc4, 0xb3, 0x95, 0xf3, 0x59, 0x45, 0xc0,
                        0xaf, 0x5e, 0xfc, 0x85, 0x7b, 0x47, index, suffix))
        }
        return (id(1), id(2), id(3))
    }

    static var attributes: CFDictionary {
        [
            kCVPixelBufferWidthKey: width,
            kCVPixelBufferHeightKey: height,
            kCVPixelBufferPixelFormatTypeKey: pixelFormat,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any],
            kCVPixelBufferMetalCompatibilityKey: true,
        ] as CFDictionary
    }

    static var now: CMTime { CMClockGetTime(CMClockGetHostTimeClock()) }

    static func nanoseconds(_ time: CMTime) -> UInt64 {
        UInt64(clamping: time.convertScale(1_000_000_000, method: .roundTowardZero).value)
    }

    static func matches(_ image: CVPixelBuffer) -> Bool {
        CVPixelBufferGetWidth(image) == width && CVPixelBufferGetHeight(image) == height
            && CVPixelBufferGetPixelFormatType(image) == pixelFormat
    }

    static func black() throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        guard CVPixelBufferCreate(nil, width, height, pixelFormat, attributes, &buffer) == kCVReturnSuccess,
              let buffer, CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess else {
            throw CameraMediaError.buffer
        }
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let address = CVPixelBufferGetBaseAddress(buffer) else { throw CameraMediaError.buffer }
        // BGRA, fully opaque, including the padding at the end of each scanline.
        let words = CVPixelBufferGetBytesPerRow(buffer) * height / MemoryLayout<UInt32>.stride
        address.initializeMemory(as: UInt32.self, repeating: 0xff00_0000, count: words)
        return buffer
    }

    static func description(for image: CVPixelBuffer) throws -> CMVideoFormatDescription {
        var format: CMVideoFormatDescription?
        guard matches(image),
              CMVideoFormatDescriptionCreateForImageBuffer(
                  allocator: nil, imageBuffer: image, formatDescriptionOut: &format
              ) == noErr, let format else { throw CameraMediaError.format }
        return format
    }

    static func sample(_ image: CVPixelBuffer, at time: CMTime) throws -> CMSampleBuffer {
        let format = try description(for: image)
        var timing = CMSampleTimingInfo(duration: frameDuration, presentationTimeStamp: time, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(
            allocator: nil, imageBuffer: image, formatDescription: format, sampleTiming: &timing, sampleBufferOut: &sample
        ) == noErr, let sample else { throw CameraMediaError.buffer }
        return sample
    }
}

enum CameraMediaError: Error {
    case buffer, format
}

/// Only an immutable image crosses from the CMIO completion handler to its serial client queue.
struct CameraImage: @unchecked Sendable {
    let buffer: CVPixelBuffer
    let timestamp: Double

    init?(sample: CMSampleBuffer) {
        guard sample.isValid, let image = sample.imageBuffer, CameraMedia.matches(image) else { return nil }
        buffer = image
        timestamp = sample.presentationTimeStamp.seconds
    }
}

/// The extension publishes black until a fresh frame arrives, including on a rapid stop and restart.
/// A slow input can supply just one frame per second, so allow a little more than one such interval.
struct CameraFeed {
    static let maximumAge: Double = 1.2
    private(set) var session: UUID?
    private var openedAt: Double = 0
    private var latest: CameraImage?

    mutating func start(at time: Double) {
        session = UUID()
        openedAt = time
        latest = nil
    }

    mutating func stop() {
        session = nil
        latest = nil
    }

    mutating func receive(_ image: CameraImage, session: UUID, at time: Double) {
        guard self.session == session, image.timestamp >= openedAt, image.timestamp <= time,
              time - image.timestamp <= Self.maximumAge else { return }
        if let latest, latest.timestamp >= image.timestamp { return }
        latest = image
    }

    mutating func current(at time: Double) -> CVPixelBuffer? {
        guard let image = latest else { return nil }
        guard (0...Self.maximumAge).contains(time - image.timestamp) else {
            latest = nil
            return nil
        }
        return image.buffer
    }
}
