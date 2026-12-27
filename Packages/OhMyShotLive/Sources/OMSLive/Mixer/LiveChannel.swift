import Foundation

/// One source's controls. Bypass affects the gate, EQ and compressor. The fader, balance and mute always apply.
public struct LiveChannel: Codable, Equatable, Sendable {
    public var gainDB: Float = 0 { didSet { gainDB = gainDB.limited(to: -60...12) } }
    public var balance: Float = 0 { didSet { balance = balance.limited(to: -1...1) } }
    public var gateDB: Float = -80 { didSet { gateDB = gateDB.limited(to: -80...0, fallback: -80) } }
    public var compressorDB: Float = 0 { didSet { compressorDB = compressorDB.limited(to: -60...0) } }
    public var lowDB: Float = 0 { didSet { lowDB = lowDB.limited(to: -12...12) } }
    public var midDB: Float = 0 { didSet { midDB = midDB.limited(to: -12...12) } }
    public var highDB: Float = 0 { didSet { highDB = highDB.limited(to: -12...12) } }
    public var muted = false
    public var bypassEffects = false

    public init() {}

    /// Missing fields in an older profile keep their neutral values. Decoding uses the same limits as the sliders.
    public init(from decoder: Decoder) throws {
        var channel = LiveChannel()
        let values = try decoder.container(keyedBy: CodingKeys.self)
        channel.gainDB = try values.decodeIfPresent(Float.self, forKey: .gainDB) ?? channel.gainDB
        channel.balance = try values.decodeIfPresent(Float.self, forKey: .balance) ?? channel.balance
        channel.gateDB = try values.decodeIfPresent(Float.self, forKey: .gateDB) ?? channel.gateDB
        channel.compressorDB = try values.decodeIfPresent(Float.self, forKey: .compressorDB) ?? channel.compressorDB
        channel.lowDB = try values.decodeIfPresent(Float.self, forKey: .lowDB) ?? channel.lowDB
        channel.midDB = try values.decodeIfPresent(Float.self, forKey: .midDB) ?? channel.midDB
        channel.highDB = try values.decodeIfPresent(Float.self, forKey: .highDB) ?? channel.highDB
        channel.muted = try values.decodeIfPresent(Bool.self, forKey: .muted) ?? channel.muted
        channel.bypassEffects = try values.decodeIfPresent(Bool.self, forKey: .bypassEffects) ?? channel.bypassEffects
        self = channel
    }
}

private extension Float {
    func limited(to range: ClosedRange<Float>, fallback: Float = 0) -> Float {
        isFinite ? min(max(self, range.lowerBound), range.upperBound) : fallback
    }
}

/// Linear peak after processing the last rendered block. Full scale lights the clipping indicator.
public struct LiveMeter: Equatable, Sendable {
    public let peak: Float
    public let clipped: Bool

    public init(peak: Float = 0, clipped: Bool = false) {
        self.peak = peak.limited(to: 0...1)
        self.clipped = clipped || peak >= 1
    }
}
