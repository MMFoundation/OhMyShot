import CoreGraphics
import Foundation

/// Where a person put each button of a Quick Access card (Settings › Quick Access › Customize Buttons…): a tool to a
/// spot, each tool in one spot at most.
public struct CardSpots: Equatable, Sendable {
    /// The places a card has for a button: five down each side, from the top corner to the bottom one, the middle of the
    /// top and bottom edges, and three capsules in the middle.
    public enum Spot: String, CaseIterable, Sendable {
        case leading1, leading2, leading3, leading4, leading5
        case trailing1, trailing2, trailing3, trailing4, trailing5
        case topCenter, bottomCenter
        case middle1, middle2, middle3

        public static let leading: [Spot] = [.leading1, .leading2, .leading3, .leading4, .leading5]
        public static let trailing: [Spot] = [.trailing1, .trailing2, .trailing3, .trailing4, .trailing5]
        public static let middle: [Spot] = [.middle1, .middle2, .middle3]
    }

    /// What a spot can hold.
    public enum Tool: String, CaseIterable, Sendable {
        case close, more, copy, save, annotate, pin, upload, recognizeText, trash, airDrop, share
        case saveAs, copyText, quickLook, open, print

        /// Whether a capture has it: Pin, the text tools, and Print only a screenshot, Upload only with a destination.
        public func applies(onRecording: Bool, uploads: Bool) -> Bool {
            switch self {
            case .pin, .recognizeText, .copyText, .print: !onRecording
            case .upload: uploads
            default: true
            }
        }
    }

    public private(set) var tools: [Spot: Tool] = [:]
    /// What a click on the picture, away from every button, does; nil to give the card the keyboard. A tool here can
    /// stand in a spot too.
    public var picture: Tool?
    /// What a click on the picture can do. More is a right-click there already.
    public static let pictureTools = Tool.allCases.filter { $0 != .more }

    /// How large every button is.
    public var buttonSize = ButtonSize.medium

    public enum ButtonSize: String, CaseIterable, Sendable {
        case small, medium, large, extraLarge

        /// Against the buttons of a card nothing was chosen for.
        public var scale: CGFloat {
            switch self {
            case .small: 5.0 / 6
            case .medium: 1
            case .large: 1.25
            case .extraLarge: 1.5
            }
        }

        public var title: String {
            switch self {
            case .small: String(localized: "Small", bundle: .module)
            case .medium: String(localized: "Medium", bundle: .module)
            case .large: String(localized: "Large", bundle: .module)
            case .extraLarge: String(localized: "Extra Large", bundle: .module)
            }
        }
    }

    /// Whether the round buttons are black symbols on white, rather than white on black.
    public var hasLightButtons = false
    /// Whether the round buttons hide the picture under them, rather than let it through.
    public var hasSolidButtons = false

    private static let pictureKey = "picture"
    private static let buttonColorKey = "buttonColor"
    private static let buttonFillKey = "buttonFill"
    private static let buttonSizeKey = "buttonSize"

    public init(_ tools: [Spot: Tool] = [:], picture: Tool? = nil, buttonSize: ButtonSize = .medium) {
        self.buttonSize = buttonSize
        self.picture = picture.flatMap { Self.pictureTools.contains($0) ? $0 : nil }
        for spot in Spot.allCases {
            if let tool = tools[spot], !self.tools.values.contains(tool) { self.tools[spot] = tool }
        }
    }

    /// As kept in Settings: tool names by spot names. Names nothing has are passed over.
    public init(rawValues: [String: String]) {
        self.init(Dictionary(uniqueKeysWithValues: rawValues.compactMap { spot, tool in
            guard let spot = Spot(rawValue: spot), let tool = Tool(rawValue: tool) else { return nil }
            return (spot, tool)
        }), picture: rawValues[Self.pictureKey].flatMap(Tool.init(rawValue:)),
            buttonSize: rawValues[Self.buttonSizeKey].flatMap(ButtonSize.init(rawValue:)) ?? .medium)
        hasLightButtons = rawValues[Self.buttonColorKey] == "light"
        hasSolidButtons = rawValues[Self.buttonFillKey] == "solid"
    }

    public var rawValues: [String: String] {
        var values = Dictionary(uniqueKeysWithValues: tools.map { ($0.key.rawValue, $0.value.rawValue) })
        values[Self.pictureKey] = picture?.rawValue
        if buttonSize != .medium { values[Self.buttonSizeKey] = buttonSize.rawValue }
        if hasLightButtons { values[Self.buttonColorKey] = "light" }
        if hasSolidButtons { values[Self.buttonFillKey] = "solid" }
        return values
    }

    public subscript(spot: Spot) -> Tool? { tools[spot] }

    /// Puts `tool` in `spot`, or empties it. A tool that stood elsewhere changes places with what `spot` had.
    public mutating func assign(_ tool: Tool?, to spot: Spot) {
        if let tool, let old = tools.first(where: { $0.value == tool })?.key { tools[old] = tools[spot] }
        tools[spot] = tool
    }

    /// The card as it looks while nothing is put anywhere, with the buttons `layout` shows: Close and More in the top
    /// corners, Copy and Save in the middle, and the rest spread down the sides (`CardControlLayout`).
    public static func standard(for layout: ItemLayout) -> CardSpots {
        var tools: [Spot: Tool] = [:]
        for (spot, capsule) in zip(Spot.middle, CardControlLayout.capsules(in: layout)) {
            tools[spot] = Tool(rawValue: capsule.rawValue)
        }
        let extras = CardControlLayout.arrangement(of: CardControlLayout.Extra.allCases, in: layout)
        let leading = (extras.count + 1) / 2
        for (spots, corner, column) in [
            (Spot.leading, Tool.close, extras.prefix(leading)), (Spot.trailing, Tool.more, extras.dropFirst(leading)),
        ] {
            let column = [corner] + column.compactMap { Tool(rawValue: $0.rawValue) }
            for (index, tool) in column.enumerated() {
                let row = column.count > 1 ? (Double(index * (spots.count - 1)) / Double(column.count - 1)).rounded() : 0
                tools[spots[Int(row)]] = tool
            }
        }
        return CardSpots(tools)
    }
}

/// Where the buttons of a card whose spots were chosen stand.
public enum CardSpotLayout {
    /// The frame of each of the `occupied` spots on a card of `size`, measured from its top-left corner; none for a spot
    /// the card has no room for. A side's five rows are spread from the top corner to the bottom one; a card too short
    /// for those taken gives up the fourth row, then the second, then the third, so the corners stay. Capsules are
    /// `pillWidth` wide, before `scale`, where the side columns leave that much; where not even one fits between the top and
    /// bottom buttons, those give way.
    public static func frames(in size: CGSize, occupied: Set<CardSpots.Spot>, pillWidth: CGFloat, scale: CGFloat = 1) -> [CardSpots.Spot: CGRect] {
        let button = (CardControlLayout.buttonSize * scale).rounded(), inset = CardControlLayout.inset
        let pitch = button + CardControlLayout.gap
        let centered = ((size.width - button) / 2).rounded()
        let bottom = size.height - inset - button
        var frames: [CardSpots.Spot: CGRect] = [:]
        func place(_ spot: CardSpots.Spot, x: CGFloat, y: CGFloat) {
            frames[spot] = CGRect(x: x, y: y, width: button, height: button)
        }

        for (column, x) in [(CardSpots.Spot.leading, inset), (CardSpots.Spot.trailing, size.width - inset - button)] {
            var rows = column.indices.filter { occupied.contains(column[$0]) }
            let fits = max(1, Int((bottom - inset) / pitch) + 1)
            for row in [3, 1, 2] where rows.count > fits { rows.removeAll { $0 == row } }
            rows = Array(rows.prefix(fits))
            guard !rows.isEmpty else { continue }
            var tops = rows.map { (inset + CGFloat($0) * (bottom - inset) / CGFloat(column.count - 1)).rounded() }
            for index in tops.indices.dropFirst() { tops[index] = max(tops[index], tops[index - 1] + pitch) }
            tops[tops.count - 1] = min(tops[tops.count - 1], bottom)
            for index in tops.indices.dropLast().reversed() { tops[index] = min(tops[index], tops[index + 1] - pitch) }
            for (row, y) in zip(rows, tops) { place(column[row], x: x, y: y) }
        }

        let pills = CardSpots.Spot.middle.filter(occupied.contains)
        let tall = (30 * scale).rounded(), short = (26 * scale).rounded()
        let edges = [CardSpots.Spot.topCenter, .bottomCenter].filter(occupied.contains)
        let beside = size.height - (inset + button + 4) * 2
        let keepsEdges = !edges.isEmpty && (pills.isEmpty || beside >= short)
        if keepsEdges { for spot in edges { place(spot, x: centered, y: spot == .topCenter ? inset : bottom) } }
        guard !pills.isEmpty else { return frames }
        let room = keepsEdges ? beside : size.height - inset * 2
        let count = max(1, min(pills.count, Int((room + 4) / (short + 4))))
        func height(_ pill: CGFloat, _ gap: CGFloat) -> CGFloat { CGFloat(count) * (pill + gap) - gap }
        let regular = size.height >= 124 && height(tall, 8) <= room
        let (pillHeight, gap): (CGFloat, CGFloat) = regular ? (tall, 8) : (short, 4)
        let width = min((pillWidth * scale).rounded(), size.width - (inset + button + 4) * 2)
        let top = ((size.height - height(pillHeight, gap)) / 2).rounded()
        for (index, spot) in pills.prefix(count).enumerated() {
            frames[spot] = CGRect(
                x: ((size.width - width) / 2).rounded(), y: top + CGFloat(index) * (pillHeight + gap), width: width, height: pillHeight
            )
        }
        return frames
    }
}
