import Foundation

/// The application URL is intentionally separate from the stream name (a credential).
/// Never save pasted URLs containing an account, query, fragment or trailing stream key.
public struct LiveDestination: Codable, Equatable, Sendable {
    public let server: URL

    public static let youtube = LiveDestination("rtmps://a.rtmps.youtube.com/live2")!
    public static let twitch = LiveDestination("rtmps://ingest.global-contribute.live-video.net/app")!

    public var encrypted: Bool { server.scheme == "rtmps" }

    public init?(_ text: String) {
        let address = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: address, encodingInvalidCharacters: false),
              let server = try? RTMPServer(url), let canonical = URL(string: server.tcURL) else { return nil }
        self.server = canonical
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let text = try container.decode(String.self)
        guard let value = LiveDestination(text) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid application URL")
        }
        self = value
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(server.absoluteString)
    }
}

public struct LiveProfile: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public var name: String
    public var format: LiveFormat
    public var destination: LiveDestination?

    public init(name: String, format: LiveFormat = LiveFormat(), destination: LiveDestination? = nil) {
        id = UUID()
        self.name = name
        self.format = format
        self.destination = destination
    }

    public var isValid: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name.count <= 80 && format.isValid
    }

    /// A copied profile must never inherit the original's Keychain account.
    public func duplicate(name: String) -> LiveProfile {
        LiveProfile(name: name, format: format, destination: destination)
    }
}

/// Stored *only* as a Keychain value. A changed destination must be confirmed with a newly supplied key.
public struct LiveStreamCredential: Sendable {
    private struct Record: Codable {
        let server: LiveDestination
        let key: String
    }

    public static func storedValue(key: String, for destination: LiveDestination) throws -> String {
        String(decoding: try JSONEncoder().encode(Record(server: destination, key: key)), as: UTF8.self)
    }

    public static func read(_ value: String?, for destination: LiveDestination) -> String? {
        guard let value, let record = try? JSONDecoder().decode(Record.self, from: Data(value.utf8)),
              record.server == destination, !record.key.isEmpty else { return nil }
        return record.key
    }
}

public struct LiveBitrate: Sendable {
    private var sample: (time: Double, bytes: UInt64)?
    public private(set) var kilobitsPerSecond: Int = 0

    public init() {}

    /// Count bytes sent, not the configured encoder target. A reconnect can reset a transport's counters.
    public mutating func measure(bytes: UInt64, now: Double) {
        guard now.isFinite else { return }
        guard let last = sample, now >= last.time, bytes >= last.bytes else {
            sample = (now, bytes)
            kilobitsPerSecond = 0
            return
        }
        let elapsed = now - last.time
        guard elapsed >= 1 else { return }
        let rate = Double(bytes - last.bytes) * 0.008 / elapsed
        kilobitsPerSecond = Int(min(rate.rounded(), Double(Int32.max)))
        sample = (now, bytes)
    }
}
