@_spi(StudioUI) import OMSStudio
import SwiftUI

nonisolated protocol StudioLaneInterval: Identifiable {
    var start: Double { get }
    var end: Double { get }
    var sourceID: UUID { get }
}

nonisolated extension StudioProject.TextOverlay: StudioLaneInterval {
    var sourceID: UUID { id }
}

nonisolated extension StudioRedactionSpan: StudioLaneInterval {
    var sourceID: UUID { id.mask }
}

private let studioLaneRowHeight = 26.0

/// Pack before clipping to the viewport, so panning never moves an interval to a different row.
struct StudioLaneLayout<Item: StudioLaneInterval> {
    let items: [Item]
    let rows: [Item.ID: Int]
    let count: Int
    var height: Double { studioLaneRowHeight * Double(min(3, count)) }

    init(_ items: [Item]) {
        self.items = items
        var ends: [Double] = []
        var rows: [Item.ID: Int] = [:]
        for item in items.sorted(by: { $0.start < $1.start || ($0.start == $1.start && $0.sourceID.uuidString < $1.sourceID.uuidString) }) {
            let row = ends.firstIndex(where: { $0 <= item.start }) ?? ends.count
            if row == ends.count { ends.append(item.end) } else { ends[row] = item.end }
            rows[item.id] = row
        }
        self.rows = rows
        count = ends.count
    }

    func track(
        named name: String, viewport: StudioTimelineViewport, time: Double, dragging: Item.ID?,
        @ViewBuilder chip: @escaping (Item, Double) -> some View
    ) -> some View {
        GeometryReader { geometry in
            let span = max(1, geometry.size.width)
            ScrollView(.vertical) {
                ZStack(alignment: .topLeading) {
                    ForEach(items.filter { $0.id == dragging || viewport.contains($0.start, $0.end) }) { item in
                        chip(item, span)
                            .offset(x: viewport.position(of: item.start, width: span), y: Double(rows[item.id] ?? 0) * studioLaneRowHeight)
                    }
                    Rectangle().fill(Color.accentColor)
                        .frame(width: 2)
                        .offset(x: viewport.position(of: time, width: span) - 1)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                .frame(width: span, height: studioLaneRowHeight * Double(count), alignment: .topLeading)
                .coordinateSpace(name: name)
            }
            .scrollDisabled(count <= 3)
        }
        .frame(height: height)
    }
}

struct StudioLaneChip<Label: View>: View {
    let width: Double
    let minimum: Double
    let chosen: Bool
    @ViewBuilder let label: () -> Label
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let shape = Capsule()
        let edge = contrast == .increased ? StudioTimeline.contrastHairline : Color(nsColor: .separatorColor)
        shape
            .fill(contrast == .increased ? StudioTimeline.chipFillStrong : StudioTimeline.chipFill)
            .overlay {
                shape.strokeBorder(chosen ? Color.accentColor : edge, lineWidth: chosen ? 2 : contrast == .increased ? 1 : 0.5)
            }
            .overlay {
                if width > 20 {
                    HStack(spacing: 4) {
                        if chosen { Capsule().fill(Color.accentColor).frame(width: 3, height: 12) }
                        Spacer(minLength: 0)
                        label()
                        Spacer(minLength: 0)
                        if chosen { Capsule().fill(Color.accentColor).frame(width: 3, height: 12) }
                    }
                    .font(.system(size: 11, weight: chosen ? .semibold : .regular))
                    .padding(.horizontal, 5)
                }
            }
            .frame(width: max(minimum, width), height: studioLaneRowHeight - 3)
            .contentShape(Rectangle())
    }
}

struct StudioLaneDrag<Item: StudioLaneInterval> {
    let original: Item
    let edit: StudioRedactionSpan.Edit
    private let secondsPerPoint: Double
    private var moved = false

    init(_ item: Item, from x: Double, left: Double, right: Double, secondsPerPoint: Double) {
        original = item
        let grip = min(7.0, max(1.0, (right - left) / 3))
        edit = abs(x - left) <= grip ? .start : abs(x - right) <= grip ? .end : .move
        self.secondsPerPoint = secondsPerPoint
    }

    /// Once a drag has begun, even returning exactly to the press is an edit.
    mutating func shift(for translation: Double) -> Double? {
        guard moved || abs(translation) > 2 else { return nil }
        moved = true
        return translation * secondsPerPoint
    }
}
