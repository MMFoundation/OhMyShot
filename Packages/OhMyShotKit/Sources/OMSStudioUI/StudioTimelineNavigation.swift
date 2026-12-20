import OMSStudio
import Foundation

nonisolated enum StudioTimelineNavigation {
    struct Item: Equatable, Sendable {
        let selection: StudioSelection
        let start: Double
        let order: Int
        let key: String
    }

    static func items(
        zooms: [StudioProject.Zoom], cuts: [ClosedRange<Double>], layouts: [StudioProject.CameraSegment], speeds: [StudioProject.Speed] = [],
        redactions: [StudioProject.RedactionMask] = [], textOverlays: [StudioProject.TextOverlay] = [],
        freezeFrames: [StudioProject.FreezeFrame] = []
    ) -> [Item] {
        let zoomItems = zooms.map { Item(selection: .zoom($0.id), start: $0.start, order: 0, key: $0.id.uuidString) }
        let textItems = textOverlays.map { Item(selection: .textOverlay($0.id), start: $0.start, order: 1, key: $0.id.uuidString) }
        let cutItems = cuts.map { Item(selection: .cut($0.lowerBound), start: $0.lowerBound, order: 2, key: String($0.lowerBound)) }
        let freezeItems = freezeFrames.map { Item(selection: .freezeFrame($0.id), start: $0.at, order: 3, key: $0.id.uuidString) }
        let layoutItems = layouts.map { Item(selection: .cameraSegment($0.id), start: $0.start, order: 4, key: $0.id.uuidString) }
        let speedItems = speeds.map { Item(selection: .speed($0.start), start: $0.start, order: 5, key: String($0.start)) }
        let maskItems = redactions.map { Item(selection: .redaction($0.id), start: $0.start, order: 6, key: $0.id.uuidString) }
        return (zoomItems + textItems + cutItems + freezeItems + layoutItems + speedItems + maskItems).sorted {
            if $0.start != $1.start { return $0.start < $1.start }
            if $0.order != $1.order { return $0.order < $1.order }
            return $0.key < $1.key
        }
    }

    static func adjacent(in items: [Item], selection: StudioSelection, time: Double, forward: Bool) -> Item? {
        guard !items.isEmpty else { return nil }
        // A mask can appear in several clips. Navigate from the occurrence under the playhead.
        if let index = items.lastIndex(where: { $0.selection == selection && $0.start <= time })
            ?? items.firstIndex(where: { $0.selection == selection }) {
            return items[min(max(index + (forward ? 1 : -1), 0), items.count - 1)]
        }
        return forward
            ? (items.first { $0.start >= time } ?? items.last)
            : (items.last { $0.start <= time } ?? items.first)
    }
}
