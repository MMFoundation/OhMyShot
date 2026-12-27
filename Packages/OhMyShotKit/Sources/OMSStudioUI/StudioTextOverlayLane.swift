@_spi(StudioUI) import OMSStudio
import SwiftUI

/// Dedicated Titles track on the Studio timeline, shown whenever the project has one or more text overlays.
/// Supports clicking to select, dragging to move, dragging either edge to resize, and context menu / VoiceOver actions.
struct StudioTextOverlayLane: View {
    typealias Overlay = StudioProject.TextOverlay
    typealias Edit = StudioRedactionSpan.Edit

    let document: StudioDocument
    let model: StudioWindowModel
    let viewport: StudioTimelineViewport
    @State private var drag: StudioLaneDrag<Overlay>?

    static func height(for overlays: [Overlay]) -> Double {
        StudioLaneLayout(overlays).height
    }

    static func edited(_ overlay: Overlay, edge: Edit, shift: Double, duration: Double) -> Overlay {
        var result = overlay
        let minimum = min(Overlay.shortest, overlay.end - overlay.start)
        switch edge {
        case .start: result.start = min(max(overlay.start + shift, 0), overlay.end - minimum)
        case .end: result.end = max(min(overlay.end + shift, duration), overlay.start + minimum)
        case .move:
            let delta = min(max(shift, -overlay.start), duration - overlay.end)
            result.start += delta
            result.end += delta
        }
        return result
    }

    var body: some View {
        StudioLaneLayout(document.project.textOverlays)
            .track(named: "title-lane", viewport: viewport, time: document.time, dragging: drag?.original.id, chip: chip)
            .onDisappear { endDrag() }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text("Titles timeline", bundle: .module))
    }

    private func chip(_ overlay: Overlay, span: Double) -> some View {
        let left = viewport.position(of: overlay.start, width: span)
        let right = viewport.position(of: overlay.end, width: span)
        let chosen = document.selectedTextOverlay == overlay.id
        return StudioLaneChip(width: right - left, minimum: 8, chosen: chosen) {
            Image(systemName: "textformat")
            if right - left > 56 {
                Text(verbatim: overlay.text.isEmpty ? String(localized: "Title", bundle: .module) : overlay.text)
                    .lineLimit(1)
            }
        }
            .foregroundStyle(.primary)
            .gesture(dragGesture(overlay: overlay, left: left, right: right, span: span))
            .contextMenu {
                Button { document.removeTextOverlay(overlay.id) } label: { Text("Remove Title", bundle: .module) }
            }
            .accessibilityElement()
            .accessibilityLabel(Text("Title \(overlay.text)", bundle: .module))
            .accessibilityValue(Text("\(StudioTimeInput.format(overlay.start)) to \(StudioTimeInput.format(overlay.end))", bundle: .module))
            .accessibilityAddTraits(chosen ? .isSelected : [])
            .accessibilityAction { select(overlay) }
            .accessibilityAction(named: Text("Remove Title", bundle: .module)) { document.removeTextOverlay(overlay.id) }
    }

    private func dragGesture(overlay: Overlay, left: Double, right: Double, span: Double) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named("title-lane"))
            .onChanged { value in
                if drag == nil {
                    select(overlay)
                    drag = StudioLaneDrag(overlay, from: value.startLocation.x, left: left, right: right, secondsPerPoint: viewport.span / span)
                    document.beginContinuousChange()
                }
                updateDrag(overlay.id, translation: value.translation.width)
            }
            .onEnded { value in
                updateDrag(overlay.id, translation: value.translation.width)
                endDrag()
            }
    }

    private func updateDrag(_ id: UUID, translation: Double) {
        guard drag?.original.id == id, let shift = drag?.shift(for: translation), let drag else { return }
        let updated = Self.edited(drag.original, edge: drag.edit, shift: shift, duration: document.timelineDuration)
        document.updateTextOverlay(updated)
        select(updated)
    }

    private func select(_ overlay: Overlay) {
        document.selection = .textOverlay(overlay.id)
        if !overlay.isActive(at: document.shownTime) { model.controller?.seek(toRecordingTime: overlay.start) }
    }

    private func endDrag() {
        guard drag != nil else { return }
        drag = nil
        document.endContinuousChange()
    }
}
