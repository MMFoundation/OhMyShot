import Foundation

/// What a recording is kept as: a movie, an animated GIF for places that show pictures but not movies, a Studio
/// recording, filmed again in the Studio window with zooms, a smooth cursor, and a background, or sound alone.
public enum RecordingOutput: String, CaseIterable, Codable, Sendable {
    case video
    case gif
    case studio
    /// Sound alone, kept as an M4A: Record Audio's, with nothing on screen recorded. Never chosen on the recording bar.
    case audio

    /// What the recording bar offers, in its order.
    public static let barChoices: [RecordingOutput] = [.video, .gif, .studio]

    /// A GIF has no sound.
    public var hasAudio: Bool {
        self != .gif
    }

    /// Whether anything on screen is recorded: sound alone records none of it.
    public var recordsScreen: Bool {
        self != .audio
    }
}
