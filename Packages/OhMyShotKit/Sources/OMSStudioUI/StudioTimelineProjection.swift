@_spi(StudioUI) import OMSStudio
import Foundation

/// The ruler shows recording time until clips are explicit, then movie time. An empty clip
/// plan is distinct from a recording without clips: an invalid plan has no visible source.
nonisolated struct StudioTimelineProjection {
    let segments: [StudioComposition.Segment]?

    init(segments: [StudioComposition.Segment]? = nil) {
        self.segments = segments
    }

    @MainActor init(_ document: StudioDocument) {
        segments = document.isMultiClip
            ? StudioComposition.clipSegments(clips: document.project.clips, primaryDuration: document.duration)
            : nil
    }

    func spans<Edit: StudioPrimaryEdit>(_ edits: [Edit]) -> [StudioTimelineSpan<Edit>] {
        guard !edits.isEmpty else { return [] }
        guard let segments else { return edits.compactMap { StudioTimelineSpan($0, segment: nil) } }
        return segments.filter(\.isPrimarySource).flatMap { segment in
            edits.compactMap { StudioTimelineSpan($0, segment: segment) }
        }
    }

    func span<Edit: StudioPrimaryEdit>(for edit: Edit, at time: Double) -> StudioTimelineSpan<Edit>? {
        let matches = spans([edit])
        // At an overlap prefer the incoming clip, as the player does.
        return matches.last { $0.start <= time && time < $0.end }
            ?? matches.last { $0.clipRange?.contains(time) == true }
            ?? matches.last { $0.start <= time } ?? matches.first
    }

    func events(_ times: [Double], in viewport: StudioTimelineViewport? = nil) -> [Double] {
        guard let segments else { return times }
        guard !times.isEmpty else { return [] }
        let ordered = times.filter(\.isFinite).sorted()
        var result: [Double] = []
        for segment in segments where segment.isPrimarySource {
            if let viewport, !viewport.contains(segment.movieStart, segment.movieStart + segment.duration) { continue }
            // Seek into the event list once per visible clip, including repeated or reordered footage.
            var lower = 0, upper = ordered.count
            while lower < upper {
                let middle = (lower + upper) / 2
                if ordered[middle] < segment.sourceStart { lower = middle + 1 } else { upper = middle }
            }
            for time in ordered[lower...] {
                let offset = (time - segment.sourceStart) / segment.speed
                // Compare on the same clock as playedDuration: multiplying it back can round past a split.
                guard offset < segment.duration else { break }
                result.append(segment.movieStart + offset)
            }
        }
        return result
    }
}

nonisolated protocol StudioPrimaryEdit: Identifiable<UUID>, Equatable, Sendable {
    var start: Double { get }
    var end: Double { get }
    static var shortest: Double { get }
    @MainActor func limits(in document: StudioDocument) -> ClosedRange<Double>
    @MainActor func move(in document: StudioDocument, by shift: Double)
    @MainActor func setEdge(in document: StudioDocument, start: Bool, to time: Double) -> ClosedRange<Double>?
}

nonisolated extension StudioProject.Zoom: StudioPrimaryEdit {
    static var shortest: Double { StudioProject.shortestZoom }
    @MainActor func limits(in document: StudioDocument) -> ClosedRange<Double> { 0...max(0, document.duration) }

    @MainActor func move(in document: StudioDocument, by shift: Double) {
        document.updateZoom(id) { $0.start = start + shift; $0.end = end + shift }
    }

    @MainActor func setEdge(in document: StudioDocument, start: Bool, to time: Double) -> ClosedRange<Double>? {
        document.setZoomEdge(id, start: start, to: time)
    }
}

nonisolated extension StudioProject.CameraSegment: StudioPrimaryEdit {
    static var shortest: Double { StudioProject.shortestSegment }
    @MainActor func limits(in document: StudioDocument) -> ClosedRange<Double> { document.limits(ofCameraSegment: id) }

    @MainActor func move(in document: StudioDocument, by shift: Double) {
        document.updateCameraSegment(id) { $0.start = start + shift; $0.end = end + shift }
    }

    @MainActor func setEdge(in document: StudioDocument, start: Bool, to time: Double) -> ClosedRange<Double>? {
        document.setCameraSegmentEdge(id, start: start, to: time)
    }
}

/// A visible piece of an edit. The source is kept intact so drags on a clipped or repeated
/// piece update the original edit in source seconds, including its part outside this clip.
nonisolated struct StudioTimelineSpan<Edit: StudioPrimaryEdit>: Identifiable, Equatable, Sendable {
    struct ID: Hashable, Sendable {
        let edit: UUID
        let clip: UUID?
    }

    let source: Edit
    let segment: StudioComposition.Segment?
    let range: ClosedRange<Double>
    var start: Double { range.lowerBound }
    var end: Double { range.upperBound }
    var id: ID { ID(edit: source.id, clip: segment?.clipID) }
    private var speed: Double { segment?.speed ?? 1 }

    init?(_ source: Edit, segment: StudioComposition.Segment?) {
        guard source.start.isFinite, source.end.isFinite, source.start < source.end,
              let range = Self.project(source.start...source.end, onto: segment) else { return nil }
        self.source = source
        self.segment = segment
        self.range = range
    }

    private static func project(
        _ source: ClosedRange<Double>, onto segment: StudioComposition.Segment?
    ) -> ClosedRange<Double>? {
        guard let segment else { return source }
        guard segment.isPrimarySource, segment.speed > 0 else { return nil }
        let lower = max(0, (source.lowerBound - segment.sourceStart) / segment.speed)
        let upper = min(segment.duration, (source.upperBound - segment.sourceStart) / segment.speed)
        guard lower < upper else { return nil }
        let start = segment.movieStart + lower
        let end = segment.movieStart + upper
        guard start < end else { return nil }
        return start...end
    }

    var clipRange: ClosedRange<Double>? {
        segment.map { $0.movieStart...($0.movieStart + $0.duration) }
    }

    /// Moving translates the whole source edit. Its hidden ends do not snap to other clips.
    var fullRange: ClosedRange<Double> {
        guard let segment else { return range }
        let lower = segment.movieStart + (source.start - segment.sourceStart) / speed
        let upper = segment.movieStart + (source.end - segment.sourceStart) / speed
        return lower...upper
    }

    @MainActor func moveLimits(in document: StudioDocument) -> ClosedRange<Double> {
        let limits = source.limits(in: document)
        guard let clipRange else { return limits }
        let earlier = max(clipRange.lowerBound - start, (limits.lowerBound - source.start) / speed)
        let later = min(clipRange.upperBound - end, (limits.upperBound - source.end) / speed)
        return (fullRange.lowerBound + min(0, earlier))...(fullRange.upperBound + max(0, later))
    }

    @MainActor func move(in document: StudioDocument, by shift: Double) {
        source.move(in: document, by: shift * speed)
    }

    @discardableResult
    @MainActor func setEdge(in document: StudioDocument, start leading: Bool, to time: Double) -> ClosedRange<Double> {
        guard time.isFinite else { return range }
        let target: Double
        if let segment {
            let shortest = min(Edit.shortest / speed, end - start)
            let bounded = leading ? min(time, end - shortest) : max(time, start + shortest)
            // Returning a clipped handle to its original position must restore its hidden tail.
            if leading && bounded <= segment.movieStart && source.start < segment.sourceStart {
                target = source.start
            } else if !leading && bounded >= segment.movieStart + segment.duration
                        && source.end > segment.sourceStart + segment.sourceDuration {
                target = source.end
            } else {
                target = segment.sourceTime(at: bounded)
            }
        } else {
            target = time
        }
        guard let result = source.setEdge(in: document, start: leading, to: target) else { return range }
        return Self.project(result, onto: segment) ?? range
    }
}
