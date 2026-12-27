@_spi(StudioUI) import OMSStudio
import SwiftUI

struct StudioRedactionLane: View {
    typealias Mask = StudioProject.RedactionMask
    typealias Edit = StudioRedactionSpan.Edit

    let document: StudioDocument
    let model: StudioWindowModel
    let viewport: StudioTimelineViewport
    let masks: [StudioRedactionSpan]
    @FocusState private var focus: StudioRedactionSpan.ID?
    @State private var drag: StudioLaneDrag<StudioRedactionSpan>?

    static func rows(_ masks: [Mask]) -> [UUID: Int] {
        let spans = masks.compactMap { StudioRedactionSpan($0, segment: nil) }
        return Dictionary(uniqueKeysWithValues: StudioLaneLayout(spans).rows.map { ($0.key.mask, $0.value) })
    }

    static func height(for masks: [StudioRedactionSpan]) -> Double {
        StudioLaneLayout(masks).height
    }

    var body: some View {
        StudioLaneLayout(masks)
            .track(named: "mask-lane", viewport: viewport, time: document.time, dragging: drag?.original.id, chip: chip)
            .onChange(of: model.focusedRedactionSpan) { _, id in
                if id != focus { focus = id }
            }
            .onChange(of: focus) { previous, id in
                if id == nil, model.focusedRedactionSpan != previous { return }
                model.focusedRedactionSpan = id
                if let mask = masks.first(where: { $0.id == id }) { select(mask) }
            }
            // The keys follow what is chosen: once Escape, Option-arrow, or a click elsewhere lets a redaction go, its chip
            // gives the arrows back to the playhead rather than moving a redaction that no longer shows as chosen.
            .onChange(of: document.selectedRedaction) { _, id in
                if id != focus?.mask && id != model.focusedRedactionSpan?.mask { focus = nil }
            }
            .onKeyPress(keys: [.leftArrow, .rightArrow], phases: [.down, .repeat]) { press in
                guard !press.modifiers.contains(.option), !press.modifiers.contains(.command),
                      let mask = masks.first(where: { $0.id == focus }) else { return .ignored }
                edit(mask, press.modifiers.contains(.control) ? .start : press.modifiers.contains(.shift) ? .end : .move,
                     by: (press.key == .leftArrow ? -1.0 : 1.0) / Double(document.project.resolvedFramesPerSecond))
                return .handled
            }
            .onDeleteCommand { if let focus { document.deleteRedaction(focus.mask) } }
            .onDisappear { endDrag(); model.focusedRedactionSpan = nil }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text("Redaction timeline", bundle: .module))
            .help(Text("Drag a redaction to move it or drag an edge to resize it. Arrow keys move it by one frame; with Command they move its start, with Shift its end.", bundle: .module))
    }

    private func chip(_ mask: StudioRedactionSpan, span: Double) -> some View {
        let left = viewport.position(of: mask.start, width: span)
        let right = viewport.position(of: mask.end, width: span)
        let chosen = document.selectedRedaction == mask.source.id
        return StudioLaneChip(width: right - left, minimum: 6, chosen: chosen) {
            Image(systemName: "eye.slash")
            if right - left > 82 { Text("Redaction", bundle: .module) }
        }
            .focusable()
            .focused($focus, equals: mask.id)
            .gesture(dragGesture(mask: mask, left: left, right: right, span: span))
            .contextMenu { removeButton(for: mask) }
            .accessibilityElement()
            .accessibilityLabel(Text("Redaction", bundle: .module))
            .accessibilityValue(Text("\(StudioTimeInput.format(mask.start)) to \(StudioTimeInput.format(mask.end))", bundle: .module))
            .accessibilityAddTraits(chosen ? .isSelected : [])
            .accessibilityAction { focus = mask.id; select(mask) }
            .accessibilityAction(named: Text("Move Earlier", bundle: .module)) { edit(mask, .move, by: -0.25) }
            .accessibilityAction(named: Text("Move Later", bundle: .module)) { edit(mask, .move, by: 0.25) }
            .accessibilityAction(named: Text("Start Earlier", bundle: .module)) { edit(mask, .start, by: -0.25) }
            .accessibilityAction(named: Text("Start Later", bundle: .module)) { edit(mask, .start, by: 0.25) }
            .accessibilityAction(named: Text("End Earlier", bundle: .module)) { edit(mask, .end, by: -0.25) }
            .accessibilityAction(named: Text("End Later", bundle: .module)) { edit(mask, .end, by: 0.25) }
            .accessibilityActions { removeButton(for: mask) }
    }

    @ViewBuilder
    private func removeButton(for mask: StudioRedactionSpan) -> some View {
        if !mask.source.needsReview {
            Button { document.deleteRedaction(mask.source.id) } label: { Text("Remove Redaction", bundle: .module) }
        }
    }

    private func dragGesture(mask: StudioRedactionSpan, left: Double, right: Double, span: Double) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named("mask-lane"))
            .onChanged { value in
                if drag == nil {
                    focus = mask.id
                    select(mask)
                    drag = StudioLaneDrag(mask, from: value.startLocation.x, left: left, right: right, secondsPerPoint: viewport.span / span)
                    document.beginContinuousChange()
                }
                updateDrag(mask.id, translation: value.translation.width)
            }
            .onEnded { value in
                updateDrag(mask.id, translation: value.translation.width)
                endDrag()
            }
    }

    private func updateDrag(_ id: StudioRedactionSpan.ID, translation: Double) {
        guard drag?.original.id == id, let shift = drag?.shift(for: translation), let drag else { return }
        if let edited = Self.apply(drag, shift: shift, in: document) { select(edited) }
    }

    static func apply(
        _ drag: StudioLaneDrag<StudioRedactionSpan>, shift: Double, in document: StudioDocument
    ) -> StudioRedactionSpan? {
        if shift == 0 {
            // A visible edge can be a split, not the beginning or end of the source mask.
            document.updateRedaction(drag.original.source)
            return drag.original
        }
        return document.editRedaction(drag.original, edge: drag.edit, shift: shift)
    }

    private func select(_ mask: StudioRedactionSpan) {
        document.selection = .redaction(mask.source.id)
        if !mask.contains(document.shownTime) { model.controller?.seek(toRecordingTime: mask.start) }
    }

    private func edit(_ mask: StudioRedactionSpan, _ edge: Edit, by shift: Double) {
        guard let edited = document.editRedaction(mask, edge: edge, shift: shift) else { return }
        if focus == mask.id { focus = edited.id }
        select(edited)
    }

    private func endDrag() {
        guard drag != nil else { return }
        drag = nil
        document.endContinuousChange()
    }
}
