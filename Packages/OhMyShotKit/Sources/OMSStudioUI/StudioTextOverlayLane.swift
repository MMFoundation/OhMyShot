import OMSStudio
import SwiftUI

/// Dedicated Titles track on the Studio timeline, shown whenever the project has one or more text overlays.
/// Supports clicking to select, dragging to move, dragging either edge to resize, and context menu / VoiceOver actions.
struct StudioTextOverlayLane: View {
    typealias Overlay = StudioProject.TextOverlay
    enum Edit { case move, start, end }

    let document: StudioDocument
    let model: StudioWindowModel
    let viewport: StudioTimelineViewport
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var drag: (overlay: Overlay, edit: Edit)?

    static let rowHeight = 26.0

    static func rows(_ overlays: [Overlay]) -> [UUID: Int] {
        var ends: [Double] = []
        var rows: [UUID: Int] = [:]
        for overlay in overlays.sorted(by: { $0.start < $1.start || ($0.start == $1.start && $0.id.uuidString < $1.id.uuidString) }) {
            let row = ends.firstIndex(where: { $0 <= overlay.start }) ?? ends.count
            if row == ends.count { ends.append(overlay.end) } else { ends[row] = overlay.end }
            rows[overlay.id] = row
        }
        return rows
    }

    static func height(for overlays: [Overlay]) -> Double {
        guard !overlays.isEmpty else { return 0 }
        return rowHeight * Double(min(3, 1 + (rows(overlays).values.max() ?? 0)))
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
        let overlays = document.project.textOverlays
        let rows = Self.rows(overlays)
        let count = 1 + (rows.values.max() ?? 0)
        GeometryReader { geometry in
            let span = max(1, geometry.size.width)
            ScrollView(.vertical) {
                ZStack(alignment: .topLeading) {
                    ForEach(overlays.filter { viewport.contains($0.start, $0.end) }) { overlay in
                        chip(overlay, span: span)
                            .offset(x: viewport.position(of: overlay.start, width: span), y: Double(rows[overlay.id] ?? 0) * Self.rowHeight)
                    }
                    Rectangle().fill(Color.accentColor)
                        .frame(width: 2)
                        .offset(x: viewport.position(of: document.time, width: span) - 1)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                .frame(width: span, height: Self.rowHeight * Double(count), alignment: .topLeading)
                .coordinateSpace(name: "title-lane")
            }
            .scrollDisabled(count <= 3)
        }
        .onDisappear { endDrag() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Titles timeline", bundle: .module))
    }

    private func chip(_ overlay: Overlay, span: Double) -> some View {
        let left = viewport.position(of: overlay.start, width: span)
        let right = viewport.position(of: overlay.end, width: span)
        let chosen = document.selectedTextOverlay == overlay.id
        let shape = Capsule()
        let edge = contrast == .increased ? StudioTimeline.contrastHairline : Color(nsColor: .separatorColor)
        return shape
            .fill(contrast == .increased ? StudioTimeline.chipFillStrong : StudioTimeline.chipFill)
            .overlay {
                shape.strokeBorder(chosen ? Color.accentColor : edge, lineWidth: chosen ? 2 : contrast == .increased ? 1 : 0.5)
            }
            .overlay {
                if right - left > 20 {
                    HStack(spacing: 4) {
                        if chosen { Capsule().fill(Color.accentColor).frame(width: 3, height: 12) }
                        Spacer(minLength: 0)
                        Image(systemName: "textformat")
                        if right - left > 56 {
                            Text(verbatim: overlay.text.isEmpty ? String(localized: "Title", bundle: .module) : overlay.text)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        if chosen { Capsule().fill(Color.accentColor).frame(width: 3, height: 12) }
                    }
                    .font(.system(size: 11, weight: chosen ? .semibold : .regular))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 5)
                }
            }
            .frame(width: max(8, right - left), height: Self.rowHeight - 3)
            .contentShape(Rectangle())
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
                    let grip = min(7.0, max(1.0, (right - left) / 3))
                    let startX = Double(value.startLocation.x)
                    let edge: Edit = abs(startX - left) <= grip ? .start : abs(startX - right) <= grip ? .end : .move
                    drag = (overlay, edge)
                    document.beginContinuousChange()
                }
                guard let drag, drag.overlay.id == overlay.id, abs(value.translation.width) > 2 else { return }
                let shift = Double(value.translation.width) * viewport.span / span
                let updated = Self.edited(drag.overlay, edge: drag.edit, shift: shift, duration: document.timelineDuration)
                document.updateTextOverlay(updated)
                select(updated)
            }
            .onEnded { _ in endDrag() }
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
