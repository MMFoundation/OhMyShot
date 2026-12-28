@_spi(StudioUI) import OMSStudio
import AppKit
import OMSCore
import OMSDesign
import SwiftUI

/// The timeline: a ruler of seconds, the clip with its pictures and its cuts, the zooms above it, the camera's
/// layouts under it when the recording has a camera, and the playhead.
///
/// Click anywhere to move the playhead, drag on the ruler to scrub, drag along the clip to choose a stretch for
/// Cut. A zoom or a layout is chosen with a click; its ends drag to change when it starts and stops, its middle
/// to move it (a layout stays between its neighbors). A cut is chosen with a click; Delete takes it back (or
/// removes a chosen zoom or layout). A stretch played faster or slower is a band along the clip's foot, chosen with
/// a click; Delete plays it as recorded again. With the timeline focused, ← and → move the playhead (⇧ by a second), I and
/// O choose a stretch from or to it, and Delete removes what is chosen or cuts the chosen stretch. Zooms,
/// layouts, cuts, and speeds have their commands in a menu and for VoiceOver too.
struct StudioTimeline: View {
    @Bindable var document: StudioDocument
    @Bindable var model: StudioWindowModel
    @Environment(\.colorSchemeContrast) private var contrast

    private static let inset: CGFloat = 16
    private static let rulerHeight: CGFloat = 24
    private static let zoomTop: CGFloat = 30
    private static let zoomHeight: CGFloat = 26
    private static let clipTop: CGFloat = 64
    private static let clipHeight: CGFloat = 40
    /// A stretch played faster or slower, as a band along the clip's foot, never narrower than `speedWidth`.
    private static let speedHeight: CGFloat = 16
    private static let speedWidth: CGFloat = 6
    /// The camera's layouts, as chips under the clip, when it has any: 26 pt high, 6 pt below it.
    private static let layoutTop: CGFloat = 110
    private static let layoutHeight: CGFloat = 26
    /// How tall the timeline is, with and without the lane for the camera's layouts.
    static let height: CGFloat = 180
    static let heightWithLayouts: CGFloat = 208
    /// How near an edit's end a press grabs that end, in points.
    private static let handleReach: CGFloat = 7
    typealias ZoomSpan = StudioTimelineSpan<StudioProject.Zoom>
    typealias LayoutSpan = StudioTimelineSpan<StudioProject.CameraSegment>
    /// Minimum change in recording seconds before issuing another live preview seek during a drag (one 60 fps frame).
    static let scrubStep: Double = 1.0 / 60.0

    private enum Drag {
        case scrub
        case select(from: Double)
        case moveZoom(ZoomSpan, grabbedAt: Double)
        case resizeZoom(ZoomSpan, start: Bool)
        case moveLayout(LayoutSpan, grabbedAt: Double)
        case resizeLayout(LayoutSpan, start: Bool)
        case moveSpeed(currentStart: Double, grabbedAt: Double, initialStart: Double, initialEnd: Double)
        case resizeSpeed(Double, start: Bool)
        case cutResize(Double, leading: Bool)
    }

    enum LaneHit: Equatable, Sendable {
        case ruler
        case zoomResize(ZoomSpan, start: Bool)
        case zoomMove(ZoomSpan)
        case layoutResize(LayoutSpan, start: Bool)
        case layoutMove(LayoutSpan)
        case cutResize(Double, start: Bool)
        case cut(Double)
        case speedResize(Double, start: Bool)
        case speed(Double)
        case clipRange
    }

    @State private var drag: Drag?
    @State private var dragMoved = false
    @State private var dragStartPlayhead: Double?
    @State private var lastScrubTime: Double?
    @State private var hoverX: CGFloat?
    @State private var snappedX: CGFloat?
    @State private var lastClick: (uptime: TimeInterval, location: CGPoint)?
    @State private var viewport: StudioTimelineViewport
    private struct TimelineClock: Equatable {
        let duration: Double
        let playhead: Double
        let usesMovieTime: Bool
    }
    @State private var filmstrip = StudioTimelineFilmstrip()
    @State private var rangeCapsuleWidth: CGFloat = 150
    @State private var pinchStartSpan: Double?
    @State private var pinchAnchorTime: Double?
    @State private var pinchAnchorFraction: Double?
    @FocusState private var timelineFocused: Bool

    init(document: StudioDocument, model: StudioWindowModel) {
        self.document = document
        self.model = model
        _viewport = State(initialValue: StudioTimelineViewport(duration: document.timelineDuration))
    }

    var body: some View {
        VStack(spacing: 4) {
            viewportControls
            GeometryReader { geometry in
                let width = geometry.size.width
                let projection = StudioTimelineProjection(document)
                ZStack(alignment: .topLeading) {
                    ruler(width: width)
                    zooms(width: width, projection: projection)
                    telemetryTicks(width: width, projection: projection)
                    clip(width: width, projection: projection)
                    if document.canChangeLayoutAlongTheTimeline { layouts(width: width, projection: projection) }
                    guide(at: snappedX, opacity: 0.65, height: geometry.size.height)
                    guide(at: drag == nil ? hoverX : nil, opacity: 0.28, height: geometry.size.height)
                    playhead(width: width, height: geometry.size.height)
                }
                .frame(width: width, height: geometry.size.height, alignment: .topLeading)
                .clipped()
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let location):
                        hoverX = location.x >= Self.inset && location.x <= width - Self.inset ? location.x : nil
                    case .ended:
                        hoverX = nil
                    }
                }
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            timelineFocused = true
                            dragChanged(value, width: width)
                        }
                        .onEnded { value in dragEnded(value, width: width) }
                )
                .simultaneousGesture(
                    MagnifyGesture()
                        .onChanged { value in
                            if pinchStartSpan == nil {
                                let anchor = hoverX.map { time($0, width: width) } ?? document.time
                                pinchStartSpan = viewport.span
                                pinchAnchorTime = anchor
                                pinchAnchorFraction = viewport.span > 0 ? (anchor - viewport.start) / viewport.span : 0.5
                            }
                            guard let startSpan = pinchStartSpan, let anchor = pinchAnchorTime else { return }
                            let magnification = max(0.05, Double(value.magnification))
                            viewport.setSpan(startSpan / magnification, around: anchor, anchorFraction: pinchAnchorFraction)
                        }
                        .onEnded { _ in
                            pinchStartSpan = nil
                            pinchAnchorTime = nil
                            pinchAnchorFraction = nil
                        }
                )
                .overlay {
                    StudioTimelineWheel { delta in
                        viewport.scroll(to: viewport.start + delta / max(width - Self.inset * 2, 1) * viewport.span)
                    }
                    .accessibilityHidden(true)
                }
                .overlay(alignment: .topLeading) {
                    rangeActionCapsule(width: width)
                }
            }
            if !document.project.textOverlays.isEmpty {
                StudioTextOverlayLane(document: document, model: model, viewport: viewport)
                    .padding(.horizontal, Self.inset)
            }
            let masks = document.redactionSpans
            if !masks.isEmpty {
                StudioRedactionLane(document: document, model: model, viewport: viewport, masks: masks)
                    .padding(.horizontal, Self.inset)
            }
            if viewport.isFit {
                Color.clear.frame(height: 14)
            } else {
                StudioTimelineScroller(
                    position: Binding(get: { viewport.start }, set: { viewport.scroll(to: $0) }),
                    visible: viewport.span, duration: document.timelineDuration
                )
                .frame(height: 14)
                .padding(.horizontal, Self.inset)
            }
        }
        .padding(.vertical, 8)
        .background(Color(nsColor: .controlBackgroundColor))
        .focusable()
        .focused($timelineFocused)
        .onDeleteCommand { if timelineFocused { document.deleteSelection() } }
        .onChange(of: TimelineClock(duration: document.timelineDuration, playhead: document.time, usesMovieTime: document.isMultiClip)) { old, next in
            if old.duration != next.duration || old.usesMovieTime != next.usesMovieTime {
                viewport.updateDuration(next.duration, playhead: next.playhead, previousPlayhead: old.playhead)
            }
            if document.isPlaying { viewport.reveal(next.playhead) }
        }
        .onChange(of: model.revealRequest?.id) { _, _ in
            if let time = model.revealRequest?.time { viewport.reveal(time) }
        }
        .onChange(of: model.timelineZoomRequest?.id) { _, _ in
            guard let action = model.timelineZoomRequest?.action else { return }
            switch action {
            case .zoomIn:
                viewport.zoom(by: 2, around: document.time)
            case .zoomOut:
                viewport.zoom(by: 0.5, around: document.time)
            case .reset:
                viewport.fit()
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Timeline", bundle: .module))
        .accessibilityIdentifier("studio-timeline")
        .help(Text("← and → move the playhead; comma and period step a frame; J, K, and L play back, pause, and play on. ⌘B splits at playhead; [ and ] trim start/end; Z adds a zoom; T adds a title. Option-← and Option-→ choose an edit. I and O mark a range; Delete removes it.", bundle: .module))
    }

    /// Multi-clip track showing split segments and imported external video clips with clickable transitions.
    @ViewBuilder
    private func multiClipTrack(width: CGFloat, segments: [StudioComposition.Segment]) -> some View {
        let clips = document.project.clips
        ZStack(alignment: .topLeading) {
            ForEach(Array(segments.enumerated()), id: \.element.clipID) { index, seg in
                if clips.indices.contains(index), clips[index].id == seg.clipID,
                   viewport.contains(seg.movieStart, seg.movieStart + seg.duration) {
                    let clip = clips[index]
                    let segLeft = x(seg.movieStart, width: width)
                    let segRight = x(seg.movieStart + seg.duration, width: width)
                    let blockWidth = max(segRight - segLeft - 2, 10)
                    let chosen = document.selectedClip == clip.id
                    let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
                    Button {
                        document.selection = .clip(clip.id)
                        model.controller?.seek(toRecordingTime: seg.movieStart)
                    } label: {
                        ZStack {
                            shape.fill(clip.isPrimarySource
                                ? Color(nsColor: .quaternaryLabelColor)
                                : Color.accentColor.opacity(0.14))
                            HStack(spacing: 4) {
                                Image(systemName: clip.isPrimarySource ? "film" : "plus.rectangle.on.rectangle")
                                    .font(.system(size: 10, weight: .medium))
                                if blockWidth >= 56 {
                                    Text(verbatim: "\(TransportBar.oneDecimal(seg.duration))s")
                                        .font(.system(size: 10, weight: chosen ? .semibold : .regular).monospacedDigit())
                                }
                                if abs(clip.speed - 1) > 0.01, blockWidth >= 82 {
                                    Text(verbatim: TransportBar.speed(clip.speed))
                                        .font(.system(size: 10, weight: .medium).monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                                if clip.isMuted, blockWidth >= 44 {
                                    Image(systemName: "speaker.slash.fill")
                                        .font(.system(size: 9))
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 6)
                        }
                        .overlay(shape.strokeBorder(chosen ? Color.accentColor : lineColor, lineWidth: chosen ? 2 : lineWidth))
                        .frame(width: blockWidth, height: Self.clipHeight)
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button { _ = document.splitAt(document.time) } label: { Text("Split at Playhead", bundle: .module) }
                            .disabled(document.splitIssue != nil)
                        if index > 0 {
                            Button { document.moveClip(clip.id, by: -1) } label: { Text("Move Left", bundle: .module) }
                        }
                        if index + 1 < clips.count {
                            Button { document.moveClip(clip.id, by: 1) } label: { Text("Move Right", bundle: .module) }
                        }
                        Button { _ = document.duplicateClip(clip.id) } label: { Text("Duplicate Clip", bundle: .module) }
                        Button { document.updateClip(clip.id, named: clip.isMuted ? String(localized: "Unmute Clip", bundle: .module) : String(localized: "Mute Clip", bundle: .module)) { $0.isMuted.toggle() } } label: {
                            Text(clip.isMuted ? "Unmute Clip" : "Mute Clip", bundle: .module)
                        }
                        if index > 0 {
                            Menu {
                                transitionChoices(for: clip.id)
                            } label: {
                                Text("Transition", bundle: .module)
                            }
                        }
                        if clips.count > 1 {
                            Divider()
                            Button(role: .destructive) { document.deleteClip(clip.id) } label: { Text("Delete Clip", bundle: .module) }
                        }
                    }
                    .offset(x: segLeft + 1, y: Self.clipTop)
                    .accessibilityLabel(Text("Clip \(index + 1), \(TransportBar.oneDecimal(seg.duration)) seconds", bundle: .module))
                    .accessibilityAddTraits(chosen ? .isSelected : [])

                    if index > 0 {
                        Menu {
                            transitionChoices(for: clip.id)
                        } label: {
                            Image(systemName: clip.transitionIn == .none ? "circle.dotted" : "circle.lefthalf.filled")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(clip.transitionIn == .none ? Color.secondary : Color.accentColor)
                                .frame(width: 18, height: 18)
                                .background(Color(nsColor: .windowBackgroundColor).opacity(0.92), in: Circle())
                                .overlay(Circle().strokeBorder(lineColor, lineWidth: lineWidth))
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .frame(width: 18, height: 18)
                        .help(Text("Transition: \(clip.transitionIn.displayName)", bundle: .module))
                        .offset(x: segLeft - 9, y: Self.clipTop + (Self.clipHeight - 18) / 2)
                    }
                }
            }
        }
    }

    private func transitionChoices(for id: UUID) -> some View {
        ForEach(StudioProject.TransitionStyle.allCases, id: \.self) { style in
            Button {
                document.updateClip(id, named: String(localized: "Change Transition", bundle: .module)) { $0.transitionIn = style }
            } label: {
                Text(verbatim: style.displayName)
            }
        }
    }

    private var viewportControls: some View {
        let selectionRange = Self.selectionRange(for: document)
        return HStack(spacing: 8) {
            // Bordered: words alone in a borderless row read as labels, not as buttons.
            Button { viewport.fit() } label: { Text("Fit", bundle: .module) }
                .buttonStyle(.bordered)
                .help(Text("Show the whole recording", bundle: .module))
                .disabled(viewport.isFit)
            Button {
                if let range = selectionRange { viewport.fit(range) }
            } label: { Text("Fit Selection", bundle: .module) }
                .buttonStyle(.bordered)
                .disabled(selectionRange == nil)
                .help(Text("Show the chosen edit or range in detail", bundle: .module))
            Spacer(minLength: 4)
            if !viewport.isFit {
                Button {
                    viewport.fit()
                } label: {
                    Text(verbatim: TransportBar.scale(viewport.zoomLevel))
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help(Text("Reset timeline zoom (⌘0)", bundle: .module))
                .accessibilityLabel(Text("Reset timeline zoom, currently \(TransportBar.oneDecimal(viewport.zoomLevel)) times", bundle: .module))
            }
            // Plain minus and plus beside the scale's reading: the magnifying glass with a plus is Add Zoom's, a row above.
            Button { viewport.zoom(by: 0.5, around: document.time) } label: { Image(systemName: "minus") }
                .accessibilityLabel(Text("Zoom Out Timeline", bundle: .module))
                .help(Text("Zoom Out Timeline (⌘-)", bundle: .module))
                .disabled(viewport.isFit)
            Button { viewport.zoom(by: 2, around: document.time) } label: { Image(systemName: "plus") }
                .accessibilityLabel(Text("Zoom In Timeline", bundle: .module))
                .help(Text("Zoom In Timeline (⌘+)", bundle: .module))
                .disabled(!viewport.canZoomIn)
        }
        .buttonStyle(.borderless)
        .controlSize(.small)
        .padding(.horizontal, Self.inset)
        .frame(height: 26)
    }

    static func selectionRange(for document: StudioDocument) -> ClosedRange<Double>? {
        lazy var projection = StudioTimelineProjection(document)
        func range(_ lower: Double, _ upper: Double) -> ClosedRange<Double>? {
            guard lower.isFinite, upper.isFinite, lower <= upper else { return nil }
            return lower...upper
        }
        switch document.selection {
        case .redaction(let id):
            return document.redactionSpan(for: id).flatMap { range($0.start, $0.end) }
        case .textOverlay(let id):
            return document.project.textOverlays.first { $0.id == id }.flatMap { range($0.start, $0.end) }
        case .clip(let id):
            return projection.segments?.first { $0.clipID == id }.flatMap { range($0.movieStart, $0.movieStart + $0.duration) }
        case .freezeFrame(let id):
            return document.project.freezeFrames.first { $0.id == id }.flatMap { range(max(0, $0.at - 0.5), min(document.duration, $0.at + 0.5)) }
        case .range(let selection):
            return selection
        case .zoom(let id):
            return document.project.zooms.first { $0.id == id }.flatMap { projection.span(for: $0, at: document.time)?.range }
        case .cut(let start):
            return document.project.cuts.first { $0.lowerBound == start }
        case .speed(let start):
            return document.project.speeds.first { $0.start == start }.flatMap { range($0.start, $0.end) }
        case .cameraSegment(let id):
            guard document.canChangeLayoutAlongTheTimeline else { return nil }
            return document.project.cameraSegments.first { $0.id == id }.flatMap { projection.span(for: $0, at: document.time)?.range }
        case .none:
            return nil
        }
    }

    // MARK: Drawing

    private func x(_ time: Double, width: CGFloat) -> CGFloat {
        Self.inset + viewport.position(of: time, width: width - Self.inset * 2)
    }

    private func time(_ x: CGFloat, width: CGFloat) -> Double {
        viewport.time(at: x - Self.inset, width: max(width - Self.inset * 2, 1))
    }

    /// Lines around the clip, the cuts, and the zooms: the separator's hairline, or the contrast hairline
    /// under Increase Contrast.
    private var lineColor: Color {
        contrast == .increased ? Self.contrastHairline : Color(nsColor: .separatorColor)
    }

    private var lineWidth: CGFloat {
        contrast == .increased ? 1 : 0.5
    }

    /// Ticks at a step that keeps their labels apart, each labeled with monospaced digits.
    private func ruler(width: CGFloat) -> some View {
        let span = max(width - Self.inset * 2, 1)
        let steps: [Double] = [0.1, 0.2, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 1800, 3600]
        let step = steps.first { Double(span) / (max(viewport.span, 0.001) / $0) >= 64 }
            ?? max(3600, viewport.span / max(Double(span) / 64, 1))
        let first = (viewport.start / step).rounded(.up) * step
        let marks = Array(stride(from: first, through: viewport.end, by: step))
        return ZStack(alignment: .topLeading) {
            ForEach(marks, id: \.self) { mark in
                let position = x(mark, width: width)
                Rectangle()
                    .fill(Color(nsColor: .tertiaryLabelColor))
                    .frame(width: 1, height: 6)
                    .offset(x: position, y: Self.rulerHeight - 6)
                // A tick too near the end for its label keeps only the tick.
                if position + 44 <= width {
                    Text(verbatim: StudioTimeInput.tick(mark))
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .fixedSize()
                        .offset(x: position + 3, y: 2)
                }
            }
        }
        .frame(width: width, height: Self.rulerHeight, alignment: .topLeading)
        .accessibilityHidden(true)
    }

    /// Zooms as chips: the chip fill with the scale in label ink (and a subtle sparkles mark on automatic zooms);
    /// the chosen one ringed in the accent, its scale semibold, with grips at its ends.
    private func zooms(width: CGFloat, projection: StudioTimelineProjection) -> some View {
        ForEach(projection.spans(document.project.zooms).filter { viewport.contains($0.start, $0.end) }) { span in
            let zoom = span.source
            let left = x(span.start, width: width), right = x(span.end, width: width)
            let chosen = document.selectedZoom == zoom.id
            let shape = RoundedRectangle(cornerRadius: Self.zoomHeight / 2, style: .continuous)
            shape
                .fill(contrast == .increased ? Self.chipFillStrong : Self.chipFill)
                .overlay(shape.strokeBorder(chosen ? Color.accentColor : lineColor, lineWidth: chosen ? 2 : lineWidth))
                .overlay(
                    HStack(spacing: 2) {
                        if zoom.isAutomatic, right - left >= 40 {
                            Image(systemName: "sparkles")
                                .font(.system(size: 9, weight: chosen ? .semibold : .regular))
                                .foregroundStyle(chosen ? Color.accentColor : Color.secondary)
                                .accessibilityHidden(true)
                        }
                        Text(verbatim: TransportBar.scale(zoom.scale))
                            .font(.system(size: 11, weight: chosen ? .semibold : .regular).monospacedDigit())
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 4)
                )
                .overlay(alignment: .leading) { grip(chosen: chosen, leading: true) }
                .overlay(alignment: .trailing) { grip(chosen: chosen, leading: false) }
                .frame(width: max(right - left, 8), height: Self.zoomHeight)
                .contentShape(shape)
                .contextMenu {
                    Button { document.removeZoom(zoom.id) } label: { Text("Remove Zoom", bundle: .module) }
                }
                .offset(x: left, y: Self.zoomTop)
                .accessibilityElement()
                .accessibilityLabel(
                    zoom.isAutomatic
                        ? Text("Automatic zoom \(TransportBar.oneDecimal(zoom.scale)) times, \(TransportBar.format(span.start)) to \(TransportBar.format(span.end))", bundle: .module)
                        : Text("Zoom \(TransportBar.oneDecimal(zoom.scale)) times, \(TransportBar.format(span.start)) to \(TransportBar.format(span.end))", bundle: .module)
                )
                .accessibilityAddTraits(chosen ? .isSelected : [])
                .accessibilityAction {
                    choose(zoom: zoom.id)
                    model.controller?.seek(toRecordingTime: span.start)
                }
                .accessibilityAction(named: Text("Remove Zoom", bundle: .module)) { document.removeZoom(zoom.id) }
                .timelineEdgeActions { start, shift in span.setEdge(in: document, start: start, to: (start ? span.start : span.end) + shift) }
        }
    }

    /// Floating capsule over a selected clip range offering Cut and Keep Only: in the ruler's band, clear of the zoom lane's chips.
    @ViewBuilder
    private func rangeActionCapsule(width: CGFloat) -> some View {
        if let range = document.selectedRange, drag == nil, viewport.contains(range.lowerBound, range.upperBound) {
            let visibleLeft = max(Self.inset, x(range.lowerBound, width: width))
            let visibleRight = min(width - Self.inset, x(range.upperBound, width: width))
            let midX = (visibleLeft + visibleRight) / 2
            let halfWidth = rangeCapsuleWidth / 2
            let minX = Self.inset
            let maxX = max(minX, width - Self.inset - rangeCapsuleWidth)
            let originX = min(max(midX - halfWidth, minX), maxX)
            let capsule = Capsule()
            HStack(spacing: 8) {
                Button {
                    document.cut(range)
                } label: {
                    Label { Text("Cut", bundle: .module) } icon: { Image(systemName: "scissors") }
                }
                .accessibilityLabel(Text("Cut", bundle: .module))
                .disabled(!document.canCutChosenRange)
                .help(document.canCutChosenRange
                    ? Text("Leave the chosen range out of the movie", bundle: .module)
                    : Text("Cutting this stretch would leave nothing of the movie", bundle: .module))
                Divider()
                    .frame(height: 12)
                Button {
                    document.keepOnly(range)
                } label: {
                    Label { Text("Keep Only", bundle: .module) } icon: { Image(systemName: "timeline.selection") }
                }
                .accessibilityLabel(Text("Keep Only", bundle: .module))
                .help(Text("Trim the movie to only the chosen range", bundle: .module))
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
            .font(.system(size: 11, weight: .medium))
            .fixedSize()
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Color(nsColor: .windowBackgroundColor), in: capsule)
            .overlay(capsule.strokeBorder(lineColor, lineWidth: lineWidth))
            .shadow(color: .black.opacity(0.18), radius: 8, y: 2)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { rangeCapsuleWidth = $0 }
            .offset(x: originX, y: 0)
        }
    }

    /// Subtle click dots and displayable keystroke ticks along the hairline above the clip track, hidden when empty.
    @ViewBuilder
    private func telemetryTicks(width: CGFloat, projection: StudioTimelineProjection) -> some View {
        let clicks = document.telemetry.clicks
        let keys = document.telemetry.keys.filter { $0.keyCode != StudioTelemetry.Key.unrecordedKeyCode }
        if !clicks.isEmpty || !keys.isEmpty {
            let clipWidth = max(width - Self.inset * 2, 1)
            let clickPositions = Self.visibleEventPositions(
                times: projection.events(clicks.map(\.time), in: viewport), viewport: viewport, width: clipWidth, minimumSpacing: 3.5
            )
            let keyPositions = Self.visibleEventPositions(
                times: projection.events(keys.map(\.time), in: viewport), viewport: viewport, width: clipWidth, minimumSpacing: 2.5
            )
            let strong = contrast == .increased
            Canvas { context, _ in
                let keyColor = Color(nsColor: .tertiaryLabelColor).opacity(strong ? 0.95 : 0.7)
                for px in keyPositions {
                    let rect = CGRect(x: px - 0.75, y: 0.5, width: 1.5, height: 3)
                    context.fill(Path(roundedRect: rect, cornerRadius: 0.75), with: .color(keyColor))
                }
                let clickColor = Color(nsColor: .secondaryLabelColor).opacity(strong ? 1.0 : 0.75)
                for px in clickPositions {
                    let rect = CGRect(x: px - 1.5, y: 0.5, width: 3, height: 3)
                    context.fill(Path(ellipseIn: rect), with: .color(clickColor))
                }
            }
            .frame(width: clipWidth, height: 4)
            .offset(x: Self.inset, y: Self.clipTop - 5)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    /// Filters event `times` to those inside `viewport`, mapping each to its x position in `0...width` and
    /// coalescing marks closer than `minimumSpacing` points so dense recordings remain legible.
    static func visibleEventPositions(
        times: [Double], viewport: StudioTimelineViewport, width: CGFloat, minimumSpacing: CGFloat
    ) -> [CGFloat] {
        guard !times.isEmpty, viewport.span > 0, width > 0 else { return [] }
        let visible = times.filter { $0 >= viewport.start && $0 <= viewport.end }.sorted()
        var result: [CGFloat] = []
        var lastX: CGFloat = -.infinity
        for eventTime in visible {
            let pos = CGFloat(viewport.position(of: eventTime, width: Double(width)))
            guard pos - lastX >= minimumSpacing else { continue }
            result.append(pos)
            lastX = pos
        }
        return result
    }

    /// An edit's end: a resize pointer within reach of it, and a grip while the edit is chosen.
    private func grip(chosen: Bool, leading: Bool, height: CGFloat = 12) -> some View {
        ZStack {
            Color.clear
            if chosen {
                Capsule()
                    .fill(Color.accentColor)
                    .frame(width: 3, height: height)
            }
        }
        .frame(width: Self.handleReach * 2)
        .contentShape(Rectangle())
        .pointerStyle(.frameResize(position: leading ? .leading : .trailing))
    }

    /// The camera's layouts as chips under the clip, like the zooms above it: the chip fill with the layout's
    /// symbol, and its name where there is room, in label ink; the chosen one ringed in the accent with grips.
    private func layouts(width: CGFloat, projection: StudioTimelineProjection) -> some View {
        ForEach(projection.spans(document.project.cameraSegments).filter { viewport.contains($0.start, $0.end) }) { span in
            let segment = span.source
            let left = x(span.start, width: width), right = x(span.end, width: width)
            let chosen = document.selectedSegment == segment.id
            let shape = RoundedRectangle(cornerRadius: Self.layoutHeight / 2, style: .continuous)
            shape
                .fill(contrast == .increased ? Self.chipFillStrong : Self.chipFill)
                .overlay(shape.strokeBorder(chosen ? Color.accentColor : lineColor, lineWidth: chosen ? 2 : lineWidth))
                .overlay(
                    HStack(spacing: 4) {
                        Image(systemName: segment.layout.symbol)
                            .font(.system(size: 11, weight: chosen ? .semibold : .regular))
                        if right - left >= 120 {
                            Text(verbatim: segment.layout.name)
                                .font(.system(size: 11, weight: chosen ? .semibold : .regular))
                                .lineLimit(1)
                        }
                    }
                    .foregroundStyle(.primary)
                )
                .overlay(alignment: .leading) { grip(chosen: chosen, leading: true) }
                .overlay(alignment: .trailing) { grip(chosen: chosen, leading: false) }
                .frame(width: max(right - left, 8), height: Self.layoutHeight)
                .contentShape(shape)
                .contextMenu {
                    ForEach(StudioProject.Camera.Layout.stretchLayouts, id: \.self) { layout in
                        Button { document.setCameraSegmentLayout(segment.id, layout) } label: {
                            Label { Text(verbatim: layout.name) } icon: { Image(systemName: layout.symbol) }
                        }
                    }
                    Divider()
                    Button { document.removeCameraSegment(segment.id) } label: { Text("Remove Layout", bundle: .module) }
                }
                .offset(x: left, y: Self.layoutTop)
                .accessibilityElement()
                .accessibilityLabel(Text("\(segment.layout.name), \(TransportBar.format(span.start)) to \(TransportBar.format(span.end))", bundle: .module))
                .accessibilityAddTraits(chosen ? .isSelected : [])
                .accessibilityAction {
                    choose(layout: segment.id)
                    model.controller?.seek(toRecordingTime: span.start)
                }
                .accessibilityAction(named: Text("Remove Layout", bundle: .module)) { document.removeCameraSegment(segment.id) }
                .timelineEdgeActions { start, shift in span.setEdge(in: document, start: start, to: (start ? span.start : span.end) + shift) }
                .accessibilityAction(named: Text("Picture in Picture", bundle: .module)) { document.setCameraSegmentLayout(segment.id, .pictureInPicture) }
                .accessibilityAction(named: Text("Camera Only", bundle: .module)) { document.setCameraSegmentLayout(segment.id, .cameraOnly) }
                .accessibilityAction(named: Text("Screen Only", bundle: .module)) { document.setCameraSegmentLayout(segment.id, .screenOnly) }
        }
    }

    private func clip(width: CGFloat, projection: StudioTimelineProjection) -> some View {
        let left = Self.inset, right = width - Self.inset
        let clipWidth = max(right - left, 1)
        return ZStack(alignment: .topLeading) {
            if let segments = projection.segments {
                multiClipTrack(width: width, segments: segments)
            } else {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color(nsColor: .quaternaryLabelColor))
                    .overlay(alignment: .leading) { filmstrip(width: clipWidth) }
                    .overlay(alignment: .bottomLeading) { waveformOverlay(width: clipWidth) }
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(lineColor, lineWidth: lineWidth))
                    .frame(width: clipWidth, height: Self.clipHeight)
                    .pointerStyle(.horizontalText)
                    .offset(x: left, y: Self.clipTop)
                ForEach(document.project.freezeFrames.filter { viewport.contains($0.at, $0.at) }) { freeze in
                    let chosen = document.selectedFreezeFrame == freeze.id
                    let fx = x(freeze.at, width: width)
                    Button {
                        document.selection = .freezeFrame(freeze.id)
                        model.controller?.seek(toRecordingTime: freeze.at)
                    } label: {
                        HStack(spacing: 2) {
                            Image(systemName: "snowflake")
                                .font(.system(size: 9, weight: .semibold))
                            Text(verbatim: "\(TransportBar.oneDecimal(freeze.duration))s")
                                .font(.system(size: 9, weight: .medium).monospacedDigit())
                        }
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Color(nsColor: .windowBackgroundColor).opacity(0.92), in: Capsule())
                        .overlay(Capsule().strokeBorder(chosen ? Color.accentColor : lineColor, lineWidth: chosen ? 1.5 : lineWidth))
                        .foregroundStyle(chosen ? Color.accentColor : Color.primary)
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button { document.removeFreezeFrame(freeze.id) } label: { Text("Remove Freeze Frame", bundle: .module) }
                    }
                    .offset(x: max(Self.inset, fx - 20), y: Self.clipTop + 2)
                    .accessibilityLabel(Text("Freeze frame at \(TransportBar.format(freeze.at)), \(TransportBar.oneDecimal(freeze.duration)) seconds", bundle: .module))
                }
                ForEach(document.project.speeds.filter { viewport.contains($0.start, $0.end) }, id: \.start) { speed in
                    let chosen = document.selectedSpeed == speed.start
                    let speedLeft = x(speed.start, width: width), speedRight = x(speed.end, width: width)
                    let showHandles = speedRight - speedLeft >= Self.handleReach * 3
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Color(nsColor: .windowBackgroundColor).opacity(0.85))
                        .overlay(
                            HStack(spacing: 3) {
                                Image(systemName: speed.rate < 1 ? "tortoise.fill" : "hare.fill")
                                    .font(.system(size: 9, weight: .semibold))
                                if speedRight - speedLeft >= 40 {
                                    Text(verbatim: TransportBar.speed(speed.rate))
                                        .font(.system(size: 10, weight: chosen ? .semibold : .regular).monospacedDigit())
                                        .lineLimit(1)
                                }
                            }
                            .foregroundStyle(chosen ? Color.accentColor : Color.primary)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .strokeBorder(chosen ? Color.accentColor : lineColor, lineWidth: chosen ? 2 : lineWidth)
                        )
                        .overlay(alignment: .leading) { if showHandles { grip(chosen: chosen, leading: true, height: 10) } }
                        .overlay(alignment: .trailing) { if showHandles { grip(chosen: chosen, leading: false, height: 10) } }
                        .frame(width: max(speedRight - speedLeft, Self.speedWidth), height: Self.speedHeight)
                        .pointerStyle(.link)
                        .contextMenu {
                            ForEach(StudioProject.speedRates, id: \.self) { rate in
                                Button {
                                    choose(speed: speed.start)
                                    document.setSpeed(rate)
                                } label: {
                                    Text(verbatim: TransportBar.speed(rate))
                                }
                            }
                            Divider()
                            Button { document.removeSpeed(at: speed.start) } label: { Text("Remove Speed", bundle: .module) }
                        }
                        .offset(x: speedLeft, y: Self.clipTop + Self.clipHeight - Self.speedHeight)
                        .accessibilityElement()
                        .accessibilityLabel(Text("\(TransportBar.speed(speed.rate)) speed, \(TransportBar.format(speed.start)) to \(TransportBar.format(speed.end))", bundle: .module))
                        .accessibilityAddTraits(chosen ? .isSelected : [])
                        .accessibilityAction { choose(speed: speed.start) }
                        .accessibilityAction(named: Text("Remove Speed", bundle: .module)) { document.removeSpeed(at: speed.start) }
                        .timelineEdgeActions { start, shift in nudge(speedAt: speed.start, start: start, by: shift) }
                }
                ForEach(document.project.cuts.filter { viewport.contains($0.lowerBound, $0.upperBound) }, id: \.lowerBound) { cut in
                    let chosen = document.selectedCut == cut.lowerBound
                    let cutLeft = x(cut.lowerBound, width: width), cutRight = x(cut.upperBound, width: width)
                    let showCutHandles = cutRight - cutLeft >= Self.handleReach * 3
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Color(nsColor: .windowBackgroundColor).opacity(0.85))
                        .overlay(
                            HStack(spacing: 4) {
                                Image(systemName: "scissors")
                                    .font(.system(size: 11, weight: .semibold))
                                if cutRight - cutLeft >= 64 {
                                    Text(verbatim: "−" + TransportBar.oneDecimal(document.project.playedLength(of: cut)) + " s")
                                        .font(.system(size: 11).monospacedDigit())
                                        .lineLimit(1)
                                }
                            }
                            .foregroundStyle(chosen ? Color.accentColor : Color.secondary)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .strokeBorder(chosen ? Color.accentColor : lineColor, lineWidth: chosen ? 2 : lineWidth)
                        )
                        .overlay(alignment: .leading) { if showCutHandles { grip(chosen: chosen, leading: true) } }
                        .overlay(alignment: .trailing) { if showCutHandles { grip(chosen: chosen, leading: false) } }
                        .frame(width: max(cutRight - cutLeft, 6), height: Self.clipHeight)
                        .pointerStyle(.link)
                        .contextMenu {
                            Button { document.restoreCut(at: cut.lowerBound) } label: { Text("Restore Cut", bundle: .module) }
                        }
                        .offset(x: cutLeft, y: Self.clipTop)
                        .accessibilityElement()
                        .accessibilityLabel(Text("Cut, \(TransportBar.format(cut.lowerBound)) to \(TransportBar.format(cut.upperBound))", bundle: .module))
                        .accessibilityAddTraits(chosen ? .isSelected : [])
                        .accessibilityAction { choose(cut: cut.lowerBound) }
                        .accessibilityAction(named: Text("Restore Cut", bundle: .module)) { document.restoreCut(at: cut.lowerBound) }
                        .timelineEdgeActions { start, shift in nudge(cutAt: cut.lowerBound, start: start, by: shift) }
                }
            }
            if let range = document.selectedRange, viewport.contains(range.lowerBound, range.upperBound) {
                let rangeLeft = x(range.lowerBound, width: width), rangeRight = x(range.upperBound, width: width)
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(Color.accentColor.opacity(0.22))
                    .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Color.accentColor, lineWidth: 1.5))
                    .frame(width: max(rangeRight - rangeLeft, 2), height: Self.clipHeight)
                    .offset(x: rangeLeft, y: Self.clipTop)
                    .accessibilityHidden(true)
            }
        }
    }

    /// Missing frames keep their own slot, so a failed decode cannot shift later pictures to the wrong time.
    private func filmstrip(width: CGFloat) -> some View {
        let aspect = document.recordingSize.height > 0 ? document.recordingSize.width / document.recordingSize.height : 16.0 / 10
        let request = StudioFilmstripRequest(viewport: viewport, width: width, aspect: aspect)
        let input = StudioTimelineFilmstrip.Input(source: document.source, request: request)
        return ZStack(alignment: .topLeading) {
            ForEach(request.samples) { sample in
                if let frame = filmstrip.frame(for: sample, in: input),
                   let covers = frame.covers(for: sample, tolerance: request.tolerance,
                                             masks: document.project.redactions, composition: document.composition) {
                    let left = viewport.position(of: sample.start, width: width)
                    let right = viewport.position(of: sample.end, width: width)
                    filmstripFrame(frame.image, covers: covers)
                        .frame(width: max(right - left, 1), height: Self.clipHeight)
                        .clipped()
                        .offset(x: left)
                }
            }
        }
        .frame(width: width, height: Self.clipHeight, alignment: .leading)
        .clipped()
        .accessibilityHidden(true)
        .task(id: input) { await filmstrip.load(source: input.source, request: input.request) }
    }

    private func filmstripFrame(_ picture: CGImage, covers: [StudioTimelineFilmstrip.Cover]) -> some View {
        Canvas { context, size in
            let scale = max(size.width / CGFloat(picture.width), size.height / CGFloat(picture.height))
            let w = CGFloat(picture.width) * scale, h = CGFloat(picture.height) * scale
            let image = CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h)
            context.draw(Image(decorative: picture, scale: 2), in: image)
            for cover in covers {
                let redaction = CGRect(x: image.minX + w * cover.rect.minX, y: image.minY + h * cover.rect.minY,
                                       width: w * cover.rect.width, height: h * cover.rect.height)
                let color = Color(.sRGB, red: cover.color.red, green: cover.color.green, blue: cover.color.blue)
                context.fill(Path(redaction.integral), with: .color(color))
            }
        }
    }

    /// Subtle native peak waveform silhouette along the bottom of the clip track; dimmed while audio is muted.
    @ViewBuilder
    private func waveformOverlay(width: CGFloat) -> some View {
        let bins = document.waveform
        let duration = document.duration
        if !bins.isEmpty, duration > 0, width > 0 {
            let audio = document.project.audio
            let muted = audio.master.gain <= 0.001
                || (!document.sounds.isEmpty && document.sounds.allSatisfy { audio.effectiveGain(for: $0) <= 0.001 })
            let strong = contrast == .increased
            let barOpacity: Double = muted ? (strong ? 0.32 : 0.22) : (strong ? 0.92 : 0.72)
            let count = bins.count
            ZStack(alignment: .bottom) {
                LinearGradient(
                    colors: [.clear, .black.opacity(muted ? 0.14 : 0.28)],
                    startPoint: .top, endPoint: .bottom
                )
                Canvas { context, size in
                    let maxBarHeight = size.height - 3
                    let binDuration = duration / Double(count)
                    let firstBin = max(0, Int((viewport.start / binDuration).rounded(.down)))
                    let lastBin = min(count - 1, Int((viewport.end / binDuration).rounded(.up)))
                    guard firstBin <= lastBin else { return }
                    let fill = Color.white.opacity(barOpacity)
                    for index in firstBin...lastBin {
                        let start = Double(index) * binDuration
                        let end = start + binDuration
                        let barLeft = CGFloat(viewport.position(of: start, width: Double(size.width)))
                        let barRight = CGFloat(viewport.position(of: end, width: Double(size.width)))
                        guard barRight >= 0, barLeft <= size.width else { continue }
                        let peak = CGFloat(min(max(bins[index], 0), 1))
                        let barHeight = max(1, peak * maxBarHeight)
                        let gap: CGFloat = (barRight - barLeft) >= 3 ? 1 : 0.5
                        let barWidth = max(1, (barRight - barLeft) - gap)
                        let rect = CGRect(x: barLeft, y: size.height - barHeight, width: barWidth, height: barHeight)
                        context.fill(Path(roundedRect: rect, cornerRadius: min(1, barWidth / 2)), with: .color(fill))
                    }
                }
            }
            .frame(width: width, height: 15)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private func guide(at position: CGFloat?, opacity: Double, height: CGFloat) -> some View {
        if let position {
            Rectangle()
                .fill(Color.accentColor.opacity(opacity))
                .frame(width: 1, height: height)
                .offset(x: position - 0.5)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    /// Snaps `time` to the nearest candidate boundary within 5 pt on the timeline when `enabled` is true.
    static func snappedTime(
        _ time: Double, candidates: [Double], duration: Double, width: CGFloat, viewport: StudioTimelineViewport,
        enabled: Bool = true
    ) -> (time: Double, snapped: Bool) {
        guard enabled else { return (time, false) }
        let span = max(width - Self.inset * 2, 1)
        let targetX = viewport.position(of: time, width: span)
        let threshold: CGFloat = 5
        var best: (candidate: Double, distance: CGFloat)?
        for candidate in ([0, duration] + candidates) {
            let candidateX = viewport.position(of: candidate, width: span)
            let dist = abs(candidateX - targetX)
            guard dist <= threshold else { continue }
            if best == nil || dist < best!.distance {
                best = (candidate, dist)
            }
        }
        if let best { return (best.candidate, true) }
        return (time, false)
    }

    /// Snaps either the leading or trailing edge of a block (`start...end`) moved by `rawShift` within
    /// `limits` to the nearest candidate boundary within 5 pt on the timeline. Returns the resulting shift
    /// and the snapped edge's time (for the snap guide), or `nil` when neither edge snapped.
    static func snappedMove(
        start: Double, end: Double, rawShift: Double, limits: ClosedRange<Double>,
        candidates: [Double], duration: Double, width: CGFloat, viewport: StudioTimelineViewport,
        enabled: Bool = true, clipRange: ClosedRange<Double>? = nil
    ) -> (shift: Double, snappedTime: Double?) {
        let minShift = limits.lowerBound - start
        let maxShift = limits.upperBound - end
        let clampedShift = min(max(rawShift, minShift), maxShift)
        guard enabled else { return (clampedShift, nil) }

        let length = end - start
        let span = max(width - Self.inset * 2, 1)
        var best: (shift: Double, edgeTime: Double, distance: CGFloat)?
        func consider(edge: Double, lower: Double, upper: Double) {
            let moved = edge + clampedShift
            let allowed = candidates.filter { $0 >= lower - 1e-9 && $0 <= upper + 1e-9 && clipRange?.contains($0) != false }
            let snap = snappedTime(moved, candidates: allowed, duration: duration, width: width, viewport: viewport)
            let shift = snap.time - edge
            guard snap.snapped, clipRange?.contains(snap.time) != false,
                  shift >= minShift - 1e-9, shift <= maxShift + 1e-9 else { return }
            let bounded = min(max(shift, minShift), maxShift)
            let distance = abs(viewport.position(of: edge + bounded, width: span) - viewport.position(of: moved, width: span))
            if best == nil || distance < best!.distance {
                best = (bounded, edge + bounded, distance)
            }
        }
        consider(edge: start, lower: limits.lowerBound, upper: limits.upperBound - length)
        consider(edge: end, lower: limits.lowerBound + length, upper: limits.upperBound)
        if let best { return (best.shift, best.edgeTime) }
        return (clampedShift, nil)
    }

    /// Whether a live preview seek to `target` should be issued given the last seeked time, avoiding redundant
    /// seeks for sub-frame deltas (< 1/60 s). When `force` is true (e.g. snapping onto a boundary), any distinct
    /// timestamp still seeks once so the playhead aligns cleanly with the snap guide.
    static func shouldSeekPreview(to target: Double, lastSeeked: Double?, force: Bool = false) -> Bool {
        guard let lastSeeked else { return true }
        if force { return abs(target - lastSeeked) > 1e-6 }
        return abs(target - lastSeeked) >= scrubStep
    }

    /// What a press at `point` is on: a zoom's end or its middle, a layout's end or its middle, a cut's end or
    /// its middle, a speed band's end or its middle, the rest of the clip, or else the ruler, which scrubs.
    /// The drags, the clicks, and the tests all ask this one question, so what the tests find is what the timeline does.
    static func laneHit(
        at point: CGPoint, width: CGFloat, viewport: StudioTimelineViewport,
        zooms: [StudioProject.Zoom], cuts: [ClosedRange<Double>],
        cameraSegments: [StudioProject.CameraSegment] = [], speeds: [StudioProject.Speed] = [],
        projection: StudioTimelineProjection = .init()
    ) -> LaneHit {
        func x(_ t: Double) -> CGFloat { Self.inset + viewport.position(of: t, width: width - Self.inset * 2) }
        func reaches(_ lower: Double, _ upper: Double) -> Bool {
            viewport.contains(lower, upper) && point.x >= x(lower) - Self.handleReach && point.x <= x(upper) + Self.handleReach
        }
        if point.y < Self.rulerHeight { return .ruler }
        if point.y >= Self.zoomTop, point.y <= Self.zoomTop + Self.zoomHeight,
           let zoom = projection.spans(zooms).last(where: { reaches($0.start, $0.end) }) {
            if abs(point.x - x(zoom.start)) <= Self.handleReach { return .zoomResize(zoom, start: true) }
            if abs(point.x - x(zoom.end)) <= Self.handleReach { return .zoomResize(zoom, start: false) }
            return .zoomMove(zoom)
        }
        if point.y >= Self.layoutTop, point.y <= Self.layoutTop + Self.layoutHeight,
           let seg = projection.spans(cameraSegments).last(where: { reaches($0.start, $0.end) }) {
            if abs(point.x - x(seg.start)) <= Self.handleReach { return .layoutResize(seg, start: true) }
            if abs(point.x - x(seg.end)) <= Self.handleReach { return .layoutResize(seg, start: false) }
            return .layoutMove(seg)
        }
        if point.y >= Self.clipTop, point.y <= Self.clipTop + Self.clipHeight {
            if let cut = cuts.first(where: { reaches($0.lowerBound, $0.upperBound) }) {
                let cutLeft = x(cut.lowerBound), cutRight = x(cut.upperBound)
                if cutRight - cutLeft >= Self.handleReach * 3 {
                    let distStart = abs(point.x - cutLeft)
                    let distEnd = abs(point.x - cutRight)
                    if distStart <= Self.handleReach || distEnd <= Self.handleReach {
                        return .cutResize(cut.lowerBound, start: distStart <= distEnd)
                    }
                    return .cut(cut.lowerBound)
                } else {
                    if point.x >= cutLeft && point.x <= cutRight {
                        return .cut(cut.lowerBound)
                    }
                    return .cutResize(cut.lowerBound, start: point.x < cutLeft)
                }
            }
            // Where the band is drawn, at least `speedWidth` wide; of two drawn over each other, the later, on top.
            if point.y >= Self.clipTop + Self.clipHeight - Self.speedHeight,
               let speed = speeds.last(where: {
                   guard viewport.contains($0.start, $0.end) else { return false }
                   let left = x($0.start), right = x($0.end)
                   if right - left >= Self.handleReach * 3 {
                       return point.x >= left - Self.handleReach && point.x <= right + Self.handleReach
                   }
                   return point.x >= left && point.x < max(right, left + Self.speedWidth)
               }) {
                let speedLeft = x(speed.start), speedRight = x(speed.end)
                if speedRight - speedLeft >= Self.handleReach * 3 {
                    let distStart = abs(point.x - speedLeft)
                    let distEnd = abs(point.x - speedRight)
                    if distStart <= Self.handleReach || distEnd <= Self.handleReach {
                        return .speedResize(speed.start, start: distStart <= distEnd)
                    }
                }
                return .speed(speed.start)
            }
            return .clipRange
        }
        return .ruler
    }

    /// The playhead; for VoiceOver, where the movie is, moved half a second at a time.
    private func playhead(width: CGFloat, height: CGFloat) -> some View {
        let position = x(document.time, width: width)
        return ZStack(alignment: .top) {
            Rectangle()
                .fill(Color.accentColor)
                .frame(width: 2, height: height)
            Circle()
                .fill(Color.accentColor)
                .frame(width: 9, height: 9)
                .offset(y: Self.rulerHeight - 8)
        }
        .offset(x: position - 4.5)
        .opacity(viewport.contains(document.time, document.time) ? 1 : 0)
        .allowsHitTesting(false)
        .accessibilityElement()
        .accessibilityLabel(Text("Playhead", bundle: .module))
        .accessibilityValue(TransportBar.spokenPosition(of: document, controller: model.controller))
        .accessibilityAdjustableAction { direction in
            guard let controller = model.controller else { return }
            let step = direction == .increment ? 0.5 : -0.5
            controller.seek(toMovieTime: controller.currentMovieTime + step)
            viewport.reveal(document.time)
        }
    }

    // MARK: Commands

    private func choose(zoom id: UUID) {
        document.selection = .zoom(id)
    }

    private func choose(cut start: Double) {
        document.selection = .cut(start)
    }

    private func choose(speed start: Double) {
        document.selection = .speed(start)
    }

    private func choose(layout id: UUID) {
        document.selection = .cameraSegment(id)
    }

    private func nudge(cutAt cutStart: Double, start: Bool, by shift: Double) {
        guard let cut = document.project.cuts.first(where: { $0.lowerBound == cutStart }) else { return }
        document.setCutEdge(at: cutStart, start: start, to: (start ? cut.lowerBound : cut.upperBound) + shift)
    }

    private func nudge(speedAt speedStart: Double, start: Bool, by shift: Double) {
        guard let speed = document.project.speeds.first(where: { $0.start == speedStart }) else { return }
        document.setSpeedEdge(at: speedStart, start: start, to: (start ? speed.start : speed.end) + shift)
    }

    // MARK: Dragging

    static func snapCandidates(
        for document: StudioDocument, playhead: Double? = nil,
        excludingZoom zoomID: UUID? = nil,
        excludingSegment segmentID: UUID? = nil,
        excludingSpeed speedStart: Double? = nil,
        excludingCut cutStart: Double? = nil
    ) -> [Double] {
        var points = document.redactionSpans.flatMap { [$0.start, $0.end] }
        if let playhead { points.append(playhead) }
        let projection = StudioTimelineProjection(document)
        if let segments = projection.segments {
            for segment in segments {
                points.append(segment.movieStart)
                points.append(segment.movieStart + segment.duration)
            }
        } else {
            for cut in document.project.cuts where cut.lowerBound != cutStart {
                points.append(cut.lowerBound)
                points.append(cut.upperBound)
            }
            for speed in document.project.speeds where speed.start != speedStart {
                points.append(speed.start)
                points.append(speed.end)
            }
        }
        for zoom in projection.spans(document.project.zooms) where zoom.source.id != zoomID {
            points.append(zoom.start)
            points.append(zoom.end)
        }
        if document.canChangeLayoutAlongTheTimeline {
            for layout in projection.spans(document.project.cameraSegments) where layout.source.id != segmentID {
                points.append(layout.start)
                points.append(layout.end)
            }
        }
        return points
    }

    private func scrubPreview(to time: Double, force: Bool) {
        let clamped = min(max(time, 0), document.timelineDuration)
        guard Self.shouldSeekPreview(to: clamped, lastSeeked: lastScrubTime, force: force) else { return }
        lastScrubTime = clamped
        model.controller?.seek(toRecordingTime: clamped)
    }

    private func dragChanged(_ value: DragGesture.Value, width: CGFloat) {
        let point = value.location
        let rawNow = time(point.x, width: width)
        if drag == nil {
            dragStartPlayhead = document.time
            dragMoved = false
            lastScrubTime = nil
            drag = beginDrag(at: value.startLocation, width: width)
        }
        if !dragMoved, hypot(value.translation.width, value.translation.height) > 3 {
            dragMoved = true
        }
        let snapEnabled = !NSEvent.modifierFlags.contains(.command)
        let playhead = dragStartPlayhead ?? document.time
        func snap(candidates: [Double], duration: Double) -> (time: Double, snapped: Bool) {
            let snapped = Self.snappedTime(
                rawNow, candidates: candidates, duration: duration, width: width, viewport: viewport, enabled: snapEnabled
            )
            snappedX = snapped.snapped ? x(snapped.time, width: width) : nil
            return snapped
        }
        func move<Edit>(_ span: StudioTimelineSpan<Edit>, grabbedAt: Double, candidates: [Double]) {
            let full = span.fullRange
            let moved = Self.snappedMove(
                start: full.lowerBound, end: full.upperBound, rawShift: rawNow - grabbedAt, limits: span.moveLimits(in: document),
                candidates: candidates, duration: document.timelineDuration, width: width, viewport: viewport,
                enabled: snapEnabled, clipRange: span.clipRange
            )
            snappedX = moved.snappedTime.map { x($0, width: width) }
            span.move(in: document, by: moved.shift)
            let visibleStart = max(span.clipRange?.lowerBound ?? 0, full.lowerBound + moved.shift)
            scrubPreview(to: visibleStart, force: moved.snappedTime != nil)
        }
        func resize<Edit>(_ span: StudioTimelineSpan<Edit>, start: Bool, candidates: [Double]) {
            let snapped = snap(candidates: candidates, duration: document.timelineDuration)
            let updated = span.setEdge(in: document, start: start, to: snapped.time)
            let edge = start ? updated.lowerBound : updated.upperBound
            if abs(edge - snapped.time) > 1e-6 { snappedX = nil }
            scrubPreview(to: edge, force: snapped.snapped)
        }
        switch drag {
        case .scrub:
            let snapped = snap(candidates: Self.snapCandidates(for: document), duration: document.timelineDuration)
            scrubPreview(to: snapped.time, force: snapped.snapped)
        case .select(let from):
            guard dragMoved else { return }
            let snapped = snap(candidates: Self.snapCandidates(for: document, playhead: playhead), duration: document.duration)
            let lower = min(from, snapped.time), upper = max(from, snapped.time)
            document.selection = upper - lower > 0.05 ? .range(lower...upper) : .none
            scrubPreview(to: snapped.time, force: snapped.snapped)
        case .moveZoom(let span, let grabbedAt):
            guard dragMoved else { return }
            move(span, grabbedAt: grabbedAt, candidates: Self.snapCandidates(for: document, playhead: playhead, excludingZoom: span.source.id))
        case .resizeZoom(let span, let start):
            guard dragMoved else { return }
            resize(span, start: start, candidates: Self.snapCandidates(for: document, playhead: playhead, excludingZoom: span.source.id))
        case .moveLayout(let span, let grabbedAt):
            guard dragMoved else { return }
            move(span, grabbedAt: grabbedAt, candidates: Self.snapCandidates(for: document, playhead: playhead, excludingSegment: span.source.id))
        case .resizeLayout(let span, let start):
            guard dragMoved else { return }
            resize(span, start: start, candidates: Self.snapCandidates(for: document, playhead: playhead, excludingSegment: span.source.id))
        case .moveSpeed(let currentStart, let grabbedAt, let initialStart, let initialEnd):
            guard dragMoved else { return }
            let limits = document.limits(ofSpeedAt: currentStart)
            let moved = Self.snappedMove(
                start: initialStart, end: initialEnd, rawShift: rawNow - grabbedAt, limits: limits,
                candidates: Self.snapCandidates(for: document, playhead: playhead, excludingSpeed: currentStart),
                duration: document.duration, width: width, viewport: viewport, enabled: snapEnabled
            )
            snappedX = moved.snappedTime.map { x($0, width: width) }
            if let updated = document.moveSpeed(at: currentStart, to: initialStart + moved.shift) {
                drag = .moveSpeed(currentStart: updated.lowerBound, grabbedAt: grabbedAt, initialStart: initialStart, initialEnd: initialEnd)
                scrubPreview(to: updated.lowerBound, force: moved.snappedTime != nil)
            }
        case .resizeSpeed(let speedStart, let start):
            guard dragMoved else { return }
            let snapped = snap(
                candidates: Self.snapCandidates(for: document, playhead: playhead, excludingSpeed: speedStart), duration: document.duration
            )
            if let updated = document.setSpeedEdge(at: speedStart, start: start, to: snapped.time) {
                drag = .resizeSpeed(updated.lowerBound, start: start)
                scrubPreview(to: start ? updated.lowerBound : updated.upperBound, force: snapped.snapped)
            }
        case .cutResize(let cutStart, let leading):
            guard dragMoved else { return }
            let snapped = snap(
                candidates: Self.snapCandidates(for: document, playhead: playhead, excludingCut: cutStart), duration: document.duration
            )
            if let updated = document.setCutEdge(at: cutStart, start: leading, to: snapped.time) {
                drag = .cutResize(updated.lowerBound, leading: leading)
                scrubPreview(to: leading ? updated.lowerBound : updated.upperBound, force: snapped.snapped)
            }
        case nil:
            break
        }
    }

    private func dragEnded(_ value: DragGesture.Value, width: CGFloat) {
        snappedX = nil
        let moved = dragMoved || hypot(value.translation.width, value.translation.height) > 3
        defer {
            dragMoved = false
            lastScrubTime = nil
            dragStartPlayhead = nil
            document.endContinuousChange()
            drag = nil
        }
        let point = value.startLocation
        let position: CGFloat
        if case .scrub = drag {
            // Finish at the release even when the last live preview was less than a frame ago.
            position = value.location.x
        } else {
            guard !moved else { return }
            position = point.x
        }
        var addZoom = false
        if !moved {
            let nowUptime = ProcessInfo.processInfo.systemUptime
            let isDoubleClick: Bool = if let prev = lastClick,
                                        nowUptime - prev.uptime <= NSEvent.doubleClickInterval,
                                        hypot(point.x - prev.location.x, point.y - prev.location.y) <= 6 {
                true
            } else {
                false
            }
            lastClick = isDoubleClick ? nil : (nowUptime, point)
            switch hit(at: point, width: width) {
            case .zoomResize(let span, _), .zoomMove(let span):
                choose(zoom: span.source.id)
            case _ where isDoubleClick && point.y >= Self.zoomTop && point.y <= Self.zoomTop + Self.zoomHeight:
                // A double click on the zooms' lane, off every zoom, adds one there.
                addZoom = true
            case .layoutResize(let span, _), .layoutMove(let span):
                choose(layout: span.source.id)
            case .cutResize(let start, _), .cut(let start):
                choose(cut: start)
            case .speedResize(let start, _), .speed(let start):
                choose(speed: start)
            case .clipRange, .ruler:
                document.selection = .none
            }
        }
        let at = Self.finishScrub(
            at: time(position, width: width), candidates: Self.snapCandidates(for: document), duration: document.timelineDuration,
            width: width, viewport: viewport, enabled: !NSEvent.modifierFlags.contains(.command), lastSeeked: lastScrubTime
        ) { model.controller?.seek(toRecordingTime: $0) }
        if addZoom {
            document.time = at
            if document.canAddZoom { document.addZoom() }
        }
    }

    @discardableResult
    static func finishScrub(
        at time: Double, candidates: [Double], duration: Double, width: CGFloat, viewport: StudioTimelineViewport,
        enabled: Bool, lastSeeked: Double?, seek: (Double) -> Void
    ) -> Double {
        let release = snappedTime(time, candidates: candidates, duration: duration, width: width, viewport: viewport, enabled: enabled)
        let target = min(max(release.time, 0), duration)
        if shouldSeekPreview(to: target, lastSeeked: lastSeeked, force: true) { seek(target) }
        return target
    }

    /// What a drag starting at `point` does: on the ruler, scrub; on a zoom, layout, speed, or cut edge, move or
    /// resize it; on the clip, a cut's middle included, choose a stretch.
    private func beginDrag(at point: CGPoint, width: CGFloat) -> Drag {
        let at = time(point.x, width: width)
        switch hit(at: point, width: width) {
        case .ruler:
            return .scrub
        case .zoomResize(let span, let start):
            choose(zoom: span.source.id)
            document.beginContinuousChange()
            return .resizeZoom(span, start: start)
        case .zoomMove(let span):
            choose(zoom: span.source.id)
            document.beginContinuousChange()
            return .moveZoom(span, grabbedAt: at)
        case .layoutResize(let span, let start):
            choose(layout: span.source.id)
            document.beginContinuousChange()
            return .resizeLayout(span, start: start)
        case .layoutMove(let span):
            choose(layout: span.source.id)
            document.beginContinuousChange()
            return .moveLayout(span, grabbedAt: at)
        case .speedResize(let start, let isStart):
            choose(speed: start)
            document.beginContinuousChange()
            return .resizeSpeed(start, start: isStart)
        case .speed(let start):
            guard let speed = document.project.speeds.first(where: { $0.start == start }) else { return .scrub }
            choose(speed: start)
            document.beginContinuousChange()
            return .moveSpeed(currentStart: speed.start, grabbedAt: at, initialStart: speed.start, initialEnd: speed.end)
        case .cutResize(let start, let isStart):
            choose(cut: start)
            document.beginContinuousChange()
            return .cutResize(start, leading: isStart)
        case .cut, .clipRange:
            if document.isMultiClip {
                return .scrub
            }
            document.selection = .none
            return .select(from: at)
        }
    }

    /// What `point` is on, as the timeline draws it now: the layouts only where the layout can change along the
    /// timeline, which is when their lane is drawn.
    private func hit(at point: CGPoint, width: CGFloat) -> LaneHit {
        Self.laneHit(
            at: point, width: width, viewport: viewport, zooms: document.project.zooms,
            cuts: document.isMultiClip ? [] : document.project.cuts,
            cameraSegments: document.canChangeLayoutAlongTheTimeline ? document.project.cameraSegments : [],
            speeds: document.isMultiClip ? [] : document.project.speeds, projection: StudioTimelineProjection(document)
        )
    }

    // MARK: Colors

    static let chipFill = Color(nsColor: NSColor(name: nil) { appearance in
        NSColor(cgColor: Theme.ChipFill.selectedColor(dark: appearance.isDark, contrast: false)) ?? .clear
    })
    static let chipFillStrong = Color(nsColor: NSColor(name: nil) { appearance in
        NSColor(cgColor: Theme.ChipFill.selectedColor(dark: appearance.isDark, contrast: true)) ?? .clear
    })
    /// The 1 pt contrast hairline's ink (black 0.35, white 0.5 in Dark).
    static let contrastHairline = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.isDark ? NSColor(white: 1, alpha: 0.5) : NSColor(white: 0, alpha: 0.35)
    })
}

private extension View {
    func timelineEdgeActions(_ nudge: @escaping (Bool, Double) -> Void) -> some View {
        let step = 0.25
        return self
            .accessibilityAction(named: Text("Start Earlier", bundle: .module)) { nudge(true, -step) }
            .accessibilityAction(named: Text("Start Later", bundle: .module)) { nudge(true, step) }
            .accessibilityAction(named: Text("End Earlier", bundle: .module)) { nudge(false, -step) }
            .accessibilityAction(named: Text("End Later", bundle: .module)) { nudge(false, step) }
    }
}
