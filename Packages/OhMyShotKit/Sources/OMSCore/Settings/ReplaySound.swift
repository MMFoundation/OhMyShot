/// The audio sources Instant Replay requests for buffering and includes in saved clips.
public enum ReplaySound: String, CaseIterable, Codable, Sendable {
    case all
    case system
    case microphone
    case none

    /// Whether the clip keeps what the Mac played.
    public var keepsSystem: Bool {
        self == .all || self == .system
    }

    /// Whether the clip keeps the microphone.
    public var keepsMicrophone: Bool {
        self == .all || self == .microphone
    }
}
