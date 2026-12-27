import CoreGraphics
import Foundation

nonisolated extension StudioProject {
    /// One old mask may have meant two different things. Keep the primary pixels it used to cover,
    /// plus the frames under the old timeline interval. Let the user inspect each distinct alternative.
    /// Do this only on initial migration. Subsequent edits, including trims, never infer the source again.
    mutating func normalizeRedactions(primaryDuration: Double) {
        let legacy = redactions.contains { $0.binding == nil }
        let segments = legacy ? StudioComposition.clipSegments(clips: clips, primaryDuration: primaryDuration) : []
        var result: [RedactionMask] = []
        for var mask in redactions {
            guard mask.binding == nil else {
                if let valid = mask.normalized(duration: primaryDuration) { result.append(valid) }
                continue
            }
            let alternatives = Self.legacyAlternatives(for: mask, segments: segments)
            let ambiguous = !segments.isEmpty && !alternatives.isEmpty
            if ambiguous { migratedRedactions = true }
            mask.binding = ambiguous ? .review : .source
            if let valid = mask.normalized(duration: primaryDuration) { result.append(valid) }
            for candidate in alternatives {
                if let valid = candidate.normalized(duration: primaryDuration) { result.append(valid) }
            }
        }
        redactions = result
    }

    private static func legacyAlternatives(
        for mask: RedactionMask, segments: [StudioComposition.Segment]
    ) -> [RedactionMask] {
        var alternatives: [RedactionMask] = []
        for segment in segments {
            let lower = max(mask.start, segment.movieStart)
            let upper = min(mask.end, segment.movieStart + segment.duration)
            guard lower < upper else { continue }
            let start = segment.sourceTime(at: lower), end = segment.sourceTime(at: upper)
            // An ordinary split leaves the same frames under the old mask. A retimed subset, even
            // when it sits inside the old source interval, represents a different possible edit.
            if segment.mediaAsset == nil {
                if abs(start - lower) < 1e-8 && abs(end - upper) < 1e-8 { continue }
                if abs(start - mask.start) < 1e-8 && abs(end - mask.end) < 1e-8 { continue }
            }
            if alternatives.contains(where: {
                $0.mediaAsset == segment.mediaAsset && abs($0.start - start) < 1e-8 && abs($0.end - end) < 1e-8
            }) { continue }
            var candidate = mask
            // Opening the same old file twice must produce equal projects, including during
            // History's export comparison. Distinguish suggestions by the old mask and its clip.
            if let clipID = segment.clipID {
                var bytes = mask.id.uuid
                withUnsafeMutableBytes(of: &bytes) { target in
                    withUnsafeBytes(of: clipID.uuid) { clip in
                        for index in target.indices { target[index] ^= clip[index] }
                    }
                }
                candidate.id = UUID(uuid: bytes)
            }
            candidate.binding = .review
            candidate.mediaAsset = segment.mediaAsset
            candidate.start = start
            candidate.end = end
            alternatives.append(candidate)
        }
        return alternatives
    }

    public var requiresRedactionReview: Bool {
        if redactions.contains(where: { $0.binding == .review }) { return true }
        guard !clips.isEmpty, redactions.contains(where: { $0.binding == nil }) else { return false }
        let segments = StudioComposition.clipSegments(clips: clips, primaryDuration: .greatestFiniteMagnitude)
        return redactions.contains { $0.binding == nil && !Self.legacyAlternatives(for: $0, segments: segments).isEmpty }
    }

    public static var redactionDeliveryMessage: String {
        String(localized: "Check the redactions in Studio and export an updated movie before sharing.", bundle: .module)
    }

    /// Check the actual export marker. Clearing a pending review alone can't make old pixels safe.
    public func canDeliverMovie(exportedProject: StudioProject?) -> Bool {
        if redactions.isEmpty, migratedRedactions != true,
           exportedProject?.redactions.isEmpty != false, exportedProject?.migratedRedactions != true { return true }
        guard let exportedProject, !requiresRedactionReview,
              exportedProject.redactions.allSatisfy({ $0.binding == .source }) else { return false }
        return self == exportedProject
    }

    /// For direct handovers from History, including when Studio has edits waiting to be written.
    public static func canDeliverMovie(in folder: URL, liveProject: StudioProject? = nil) -> Bool {
        guard !StudioFiles.hasPendingExport(in: folder) else { return false }
        guard liveProject != nil || FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)) else { return true }
        func read(_ file: String) -> Self? {
            guard let bytes = try? Data(contentsOf: folder.appending(path: file)) else { return nil }
            return try? JSONDecoder().decode(Self.self, from: bytes)
        }
        guard let current = liveProject ?? read(StudioFiles.project) else { return false }
        return current.canDeliverMovie(exportedProject: read(StudioFiles.exportedProject))
    }
}

@_spi(StudioUI) nonisolated public struct StudioRedactionReviewRequired: LocalizedError {
    public init() {}
    public var errorDescription: String? { StudioProject.redactionDeliveryMessage }
}

/// One visible occurrence of a source mask. A split or a duplicate creates more occurrences but editing
/// any of them changes the same mask. In single-clip mode the ruler already uses recording seconds.
@_spi(StudioUI) nonisolated public struct StudioRedactionSpan: Identifiable, Equatable, Sendable {
    public struct ID: Hashable, Sendable {
        public let mask: UUID
        public let clip: UUID?
    }

    public let source: StudioProject.RedactionMask
    public let segment: StudioComposition.Segment?
    public let start: Double
    public let end: Double
    public var id: ID { ID(mask: source.id, clip: segment?.clipID) }
    public var speed: Double { segment?.speed ?? 1 }
    public var middle: Double { (start + end) / 2 }
    public func contains(_ time: Double) -> Bool { start <= time && time < end }

    public init?(_ mask: StudioProject.RedactionMask, segment: StudioComposition.Segment?) {
        guard mask.mediaAsset == segment?.mediaAsset else { return nil }
        self.source = mask
        self.segment = segment
        if let segment {
            let lower = max(mask.start, segment.sourceStart)
            let upper = min(mask.end, segment.sourceStart + segment.sourceDuration)
            guard lower < upper else { return nil }
            start = segment.movieStart + (lower - segment.sourceStart) / segment.speed
            end = segment.movieStart + (upper - segment.sourceStart) / segment.speed
        } else {
            start = mask.start
            end = mask.end
        }
    }

    public var timelineMask: StudioProject.RedactionMask {
        var copy = source
        copy.start = start
        copy.end = end
        return copy
    }
    public enum Edit { case move, start, end }

    public static func edited(_ mask: StudioProject.RedactionMask, edge: Edit, shift: Double, duration: Double) -> StudioProject.RedactionMask {
        var result = mask
        let minimum = min(StudioProject.minimumKeptDuration, mask.end - mask.start)
        switch edge {
        case .start: result.start = min(max(mask.start + shift, 0), mask.end - minimum)
        case .end: result.end = max(min(mask.end + shift, duration), mask.start + minimum)
        case .move:
            let delta = min(max(shift, -mask.start), duration - mask.end)
            result.start += delta
            result.end += delta
        }
        return result
    }
}

extension StudioDocument {
    @_spi(StudioUI) public var redactionSpans: [StudioRedactionSpan] {
        guard !project.redactions.isEmpty else { return [] }
        guard isMultiClip else { return project.redactions.compactMap { StudioRedactionSpan($0, segment: nil) } }
        return StudioComposition.clipSegments(clips: project.clips, primaryDuration: duration).flatMap { segment in
            project.redactions.compactMap { StudioRedactionSpan($0, segment: segment) }
        }
    }

    @_spi(StudioUI) public func redactionSpan(for id: UUID) -> StudioRedactionSpan? {
        let matches = redactionSpans.filter { $0.source.id == id }
        return matches.first { $0.contains(time) } ?? matches.first
    }

    /// A dissolve has two active source frames. Both are available in the inspector.
    @_spi(StudioUI) public var redactionTargets: [StudioComposition.Segment] {
        guard isMultiClip else { return [] }
        let at = shownTime
        return StudioComposition.clipSegments(clips: project.clips, primaryDuration: duration)
            .filter { $0.movieStart <= at && at < $0.movieStart + $0.duration }
    }

    @_spi(StudioUI) public func redactionBounds(for segment: StudioComposition.Segment?, at time: Double) -> CGRect? {
        guard let composition else { return nil }
        let renderer = composition.renderer
        if let asset = segment?.mediaAsset {
            guard let size = composition.externalSizes[asset] else { return nil }
            return StudioRenderer.filledBounds(size: size, in: renderer.layout.frame)
        }
        let sourceTime = segment?.sourceTime(at: time) ?? time
        let view = renderer.view(at: sourceTime)
        let origin = renderer.moviePoint(of: .init(x: 0, y: 1), in: view)
        let upper = renderer.moviePoint(of: .init(x: 1, y: 0), in: view)
        return CGRect(x: origin.x, y: origin.y, width: upper.x - origin.x, height: upper.y - origin.y)
    }

    /// Resize/move in ruler seconds, preserving the portion hidden by a trim or split on an untouched edge.
    @discardableResult
    @_spi(StudioUI) public func editRedaction(
        _ span: StudioRedactionSpan, edge: StudioRedactionSpan.Edit, shift: Double
    ) -> StudioRedactionSpan? {
        let limit: Double
        if let asset = span.source.mediaAsset {
            limit = max(span.source.end, project.clips.filter { $0.mediaAsset == asset }.map(\.sourceEnd).max() ?? 0)
        } else {
            limit = duration
        }
        var original = span.source
        switch edge {
        case .start: original.start = span.segment?.sourceTime(at: span.start) ?? span.start
        case .end: original.end = span.segment?.sourceTime(at: span.end) ?? span.end
        case .move: break
        }
        let edited = StudioRedactionSpan.edited(original, edge: edge, shift: shift * span.speed, duration: limit)
        updateRedaction(edited)
        return StudioRedactionSpan(edited, segment: span.segment) ?? redactionSpan(for: edited.id)
    }
}
