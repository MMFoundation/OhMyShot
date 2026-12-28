import CoreVideo
import Foundation
import Synchronization

public enum LiveEncoderMode: String, CaseIterable, Codable, Sendable {
    case automatic, hardware, software
}

/// Both the local movie and the publisher consume one program canvas. Bitrate is in decimal kilobits per second.
public struct LiveFormat: Codable, Equatable, Sendable {
    public var width: Int
    public var height: Int
    public var framesPerSecond: Int
    public var bitrateKbps: Int
    public var encoder: LiveEncoderMode

    public init(width: Int = 1280, height: Int = 720, framesPerSecond: Int = 30,
                bitrateKbps: Int = 4500, encoder: LiveEncoderMode = .automatic) {
        self.width = width
        self.height = height
        self.framesPerSecond = framesPerSecond
        self.bitrateKbps = bitrateKbps
        self.encoder = encoder
    }

    public var isValid: Bool {
        (160...3840).contains(width) && (90...2160).contains(height)
            && width.isMultiple(of: 2) && height.isMultiple(of: 2)
            && (10...60).contains(framesPerSecond) && (200...50_000).contains(bitrateKbps)
    }
}

/// A retained, read-only image. Producers must stop writing before handing the buffer to the program.
public struct LiveFrame: @unchecked Sendable {
    private static let sequence = Atomic<UInt64>(0)

    public let buffer: CVPixelBuffer
    /// Copies of one delivery share its revision. A new delivery gets its own
    /// even if Core Video recycled the address of a previously released buffer.
    public let revision: UInt64

    public init(_ buffer: CVPixelBuffer) {
        self.buffer = buffer
        revision = Self.sequence.wrappingAdd(1, ordering: .relaxed).newValue
    }
}

public enum LiveAudioInput: String, CaseIterable, Codable, Sendable {
    case computer, microphone
}

/// Stereo Float32 in left/right order, 48 kHz. Host times are measured against CMClockGetHostTimeClock().
public struct LivePCM: Sendable {
    public static let rate = 48_000
    public let samples: [Float]
    public let hostTime: Double
    public var frames: Int { samples.count / 2 }

    /// Source timing on the absolute mixer grid. Only a sink crossing its own
    /// start or stop boundary needs to account for retiming and resampler history.
    struct CaptureTiming: Sendable {
        var range: Range<Int>
        var capturedAt: Double
        var advance: Int
        var delay: Int
        var tail: Int
        var through: Int { range.upperBound + tail }
    }
    var captureTiming: [CaptureTiming] = []

    public init(samples: [Float], hostTime: Double) {
        self.samples = samples
        self.hostTime = hostTime
    }
}

/// A complete FLV tag body, without the FLV file or tag headers. The publisher supplies RTMP framing.
public struct LivePacket: Sendable {
    public enum Kind: UInt8, Sendable { case audio = 8, video = 9 }
    public let kind: Kind
    public let timestampMS: UInt32
    public let payload: Data
    public let isConfiguration: Bool
    public let isKeyframe: Bool

    public init(kind: Kind, timestampMS: UInt32, payload: Data, isConfiguration: Bool = false, isKeyframe: Bool = false) {
        self.kind = kind
        self.timestampMS = timestampMS
        self.payload = payload
        self.isConfiguration = isConfiguration
        self.isKeyframe = isKeyframe
    }
}
