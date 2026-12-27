import Foundation

/// A layout stores source identifiers only. The input hub must supply fresh frames each session.
public struct LiveScene: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID()
    public var name: String
    /// Drawn back to front. Separate layers may share a single input.
    public var layers: [LiveLayer] = []

    public init(name: String) {
        self.name = name
    }
}

public struct LiveLayer: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID()
    public var sourceID: UUID
    /// Destination on the program canvas, relative to its top-left corner.
    public var frame = CGRect(x: 0, y: 0, width: 1, height: 1)
    /// Part of the input to include, relative to its top-left corner.
    public var crop = CGRect(x: 0, y: 0, width: 1, height: 1)
    public var visible = true
    public var opacity: Double = 1

    public init(sourceID: UUID) {
        self.sourceID = sourceID
    }
}
