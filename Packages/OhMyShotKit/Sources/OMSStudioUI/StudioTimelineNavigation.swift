@_spi(StudioUI) import OMSStudio
import Foundation

nonisolated enum StudioTimelineNavigation {
    struct Item: Equatable, Sendable {
        let selection: StudioSelection
        let start: Double
        let order: Int
        let key: String
        var redactionSpanID: StudioRedactionSpan.ID?
    }

    @MainActor static func items(for document: StudioDocument) -> [Item] {
        let project = document.project
        return items(
            zooms: project.zooms, cuts: document.isMultiClip ? [] : project.cuts,
            layouts: document.canChangeLayoutAlongTheTimeline ? project.cameraSegments : [],
            speeds: document.isMultiClip ? [] : project.speeds,
            textOverlays: project.textOverlays, freezeFrames: document.isMultiClip ? [] : project.freezeFrames,
            projection: StudioTimelineProjection(document), redactionSpans: document.redactionSpans
        )
    }

    static func items(
        zooms: [StudioProject.Zoom], cuts: [ClosedRange<Double>], layouts: [StudioProject.CameraSegment], speeds: [StudioProject.Speed] = [],
        redactions: [StudioProject.RedactionMask] = [], textOverlays: [StudioProject.TextOverlay] = [],
        freezeFrames: [StudioProject.FreezeFrame] = [], projection: StudioTimelineProjection = .init(),
        redactionSpans: [StudioRedactionSpan]? = nil
    ) -> [Item] {
        var items = projection.spans(zooms).map {
            Item(selection: .zoom($0.source.id), start: $0.start, order: 0, key: $0.source.id.uuidString)
        }
        items += textOverlays.map { Item(selection: .textOverlay($0.id), start: $0.start, order: 1, key: $0.id.uuidString) }
        items += cuts.map { Item(selection: .cut($0.lowerBound), start: $0.lowerBound, order: 2, key: String($0.lowerBound)) }
        items += freezeFrames.map { Item(selection: .freezeFrame($0.id), start: $0.at, order: 3, key: $0.id.uuidString) }
        items += projection.spans(layouts).map {
            Item(selection: .cameraSegment($0.source.id), start: $0.start, order: 4, key: $0.source.id.uuidString)
        }
        items += speeds.map { Item(selection: .speed($0.start), start: $0.start, order: 5, key: String($0.start)) }
        let masks = redactionSpans ?? redactions.compactMap { StudioRedactionSpan($0, segment: nil) }
        items += masks.map {
            Item(selection: .redaction($0.source.id), start: $0.start, order: 6, key: $0.source.id.uuidString, redactionSpanID: $0.id)
        }
        for segment in projection.segments ?? [] {
            if let id = segment.clipID {
                items.append(Item(selection: .clip(id), start: segment.movieStart, order: 7, key: id.uuidString))
            }
        }
        return items.sorted {
            if $0.start != $1.start { return $0.start < $1.start }
            if $0.order != $1.order { return $0.order < $1.order }
            return $0.key < $1.key
        }
    }

    static func adjacent(
        in items: [Item], selection: StudioSelection, time: Double, forward: Bool,
        focusedRedactionSpan: StudioRedactionSpan.ID? = nil
    ) -> Item? {
        // A source edit can appear in several clips. Focus disambiguates overlapping mask chips.
        let focused = focusedRedactionSpan.flatMap { id in
            items.firstIndex { $0.selection == selection && $0.redactionSpanID == id }
        }
        if let index = focused ?? items.lastIndex(where: { $0.selection == selection && $0.start <= time })
            ?? items.firstIndex(where: { $0.selection == selection }) {
            let step = forward ? 1 : -1
            var next = index + step
            // During a dissolve two pieces of the same source edit can begin at the same instant.
            // Unless focus distinguishes the chips, these are one keyboard stop.
            while focused == nil, items.indices.contains(next),
                  items[next].selection == selection, items[next].start == items[index].start {
                next += step
            }
            return items[min(max(next, 0), items.count - 1)]
        }
        return forward
            ? (items.first { $0.start >= time } ?? items.last)
            : (items.last { $0.start <= time } ?? items.first)
    }
}
