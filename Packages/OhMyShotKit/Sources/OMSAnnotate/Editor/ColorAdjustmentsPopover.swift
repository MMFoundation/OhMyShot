import AppKit
import CoreGraphics
import OMSCore
import OMSDesign
import Observation
import SwiftUI

/// Drives the Color Adjustments & Image Filters popover in the annotation editor, coalescing slider drags into
/// single undo steps and syncing with Undo/Redo.
@MainActor
@Observable
final class ColorAdjustmentsModel {
    private(set) var adjustments: MediaColorAdjustments
    private(set) var thumbnails: [MediaImageFilter: CGImage] = [:]
    @ObservationIgnored private let session: AnnotationSession
    @ObservationIgnored private let drag = AdjustmentDrag()
    @ObservationIgnored private var thumbnailTask: Task<Void, Never>?

    init(session: AnnotationSession) {
        self.session = session
        self.adjustments = session.document.adjustments ?? .identity
        session.observe { [weak self] event in
            if event == .document { self?.refresh() }
        }
    }

    func refresh() {
        // The document omits a zero-strength filter or disabled sliders. Keep their controls
        // until an external edit, Undo or Redo changes the effect on the picture.
        let current = session.document.adjustments
        if current?.normalized != adjustments.normalized {
            adjustments = current ?? .identity
        }
    }

    func loadThumbnailsIfNeeded() {
        guard thumbnails.isEmpty, thumbnailTask == nil else { return }
        let base = session.base
        thumbnailTask = Task(priority: .userInitiated) { [weak self] in
            let generated = await MediaColorAdjustments.loadFilterThumbnails(from: base, maxSide: 120)
            guard let self, !Task.isCancelled else { return }
            self.thumbnails = generated
            self.thumbnailTask = nil
        }
    }

    func set(_ name: String, _ change: (inout MediaColorAdjustments) -> Void) {
        var next = adjustments
        change(&next)
        adjustments = next
        session.changeAdjustments(name) { current in
            current = next
        }
    }

    func dragChanged(_ name: String, editing: Bool) {
        drag.update(name, editing: editing, in: session)
    }

    func reset() {
        finish()
        set(String(localized: "Restore Defaults", bundle: .module)) { $0.reset() }
    }

    func finish() {
        dragChanged("", editing: false)
    }

    func cancelTasks() {
        thumbnailTask?.cancel()
        thumbnailTask = nil
    }
}

/// Wallpaper Machine-style Color Adjustments & Image Filters popover for the annotation editor.
struct ColorAdjustmentsPopoverView: View {
    @Bindable var model: ColorAdjustmentsModel

    private static let width: CGFloat = 320

    var body: some View {
        ScrollView {
            Form {
                Section {
                    Toggle(isOn: Binding(
                        get: { model.adjustments.isColorEnabled },
                        set: { enabled in
                            model.set(String(localized: "Color Adjustments", bundle: .module)) {
                                $0.isColorEnabled = enabled
                            }
                        }
                    )) {
                        Text("Color Adjustments", bundle: .module)
                    }

                    colorSlider(String(localized: "Brightness", bundle: .module), keyPath: \.brightness)
                    colorSlider(String(localized: "Contrast", bundle: .module), keyPath: \.contrast)
                    colorSlider(String(localized: "Saturation", bundle: .module), keyPath: \.saturation)
                    colorSlider(String(localized: "Hue Shift", bundle: .module), keyPath: \.hueShift)
                } header: {
                    Text("Color", bundle: .module)
                }

                Section {
                    LazyVGrid(
                        columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3),
                        spacing: 10
                    ) {
                        ForEach(MediaImageFilter.allCases) { filter in
                            MediaFilterTile(
                                title: filter.displayName, thumbnail: model.thumbnails[filter],
                                selected: model.adjustments.filter == filter, height: 44
                            ) {
                                model.set(String(localized: "Image Filter", bundle: .module)) { $0.filter = filter }
                            }
                        }
                    }
                    .padding(.vertical, 2)

                    LabeledContent {
                        HStack(spacing: 8) {
                            Slider(
                                value: Binding(
                                    get: { model.adjustments.filterStrength },
                                    set: { value in
                                        model.set(String(localized: "Filter Strength", bundle: .module)) {
                                            $0.filterStrength = value
                                        }
                                    }
                                ),
                                in: MediaColorAdjustments.strengthRange
                            ) { editing in
                                model.dragChanged(String(localized: "Filter Strength", bundle: .module), editing: editing)
                            }
                            .labelsHidden()
                            .accessibilityLabel(Text("Filter Strength", bundle: .module))
                            .accessibilityValue(Text(verbatim: "\(Int(model.adjustments.filterStrength.rounded()))%"))

                            Text(verbatim: "\(Int(model.adjustments.filterStrength.rounded()))%")
                                .font(.callout.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 40, alignment: .trailing)
                                .accessibilityHidden(true)
                        }
                    } label: {
                        Text("Strength", bundle: .module)
                    }
                    .disabled(model.adjustments.filter == .none)
                } header: {
                    Text("Image Filter", bundle: .module)
                }

                Section {
                    Button {
                        model.reset()
                    } label: {
                        HStack {
                            Spacer()
                            Text("Restore Defaults", bundle: .module)
                            Spacer()
                        }
                    }
                    .disabled(model.adjustments == .identity)
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
        }
        .frame(width: Self.width)
        .frame(maxHeight: 540)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear { model.loadThumbnailsIfNeeded() }
        .onDisappear {
            model.finish()
            model.cancelTasks()
        }
    }

    private func colorSlider(_ title: String, keyPath: WritableKeyPath<MediaColorAdjustments, Double>) -> some View {
        let value = model.adjustments[keyPath: keyPath]
        return LabeledContent {
            HStack(spacing: 8) {
                Slider(
                    value: Binding(
                        get: { model.adjustments[keyPath: keyPath] },
                        set: { newValue in
                            model.set(title) {
                                $0.isColorEnabled = true
                                $0[keyPath: keyPath] = newValue
                            }
                        }
                    ),
                    in: MediaColorAdjustments.sliderRange
                ) { editing in
                    model.dragChanged(title, editing: editing)
                }
                .labelsHidden()
                .accessibilityLabel(Text(verbatim: title))
                .accessibilityValue(Text(verbatim: "\(Int(value.rounded()))"))

                Text(verbatim: "\(Int(value.rounded()))")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 32, alignment: .trailing)
                    .accessibilityHidden(true)
            }
        } label: {
            Text(verbatim: title)
        }
    }
}
