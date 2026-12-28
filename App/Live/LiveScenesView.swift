import AppKit
import Foundation
import OMSLive
import SwiftUI
import UniformTypeIdentifiers

private extension View {
    func liveListStyle() -> some View {
        listStyle(.inset)
            .environment(\.defaultMinListRowHeight, 32)
            .clipShape(.rect(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(Color(nsColor: .separatorColor))
                    .allowsHitTesting(false)
            }
    }
}

struct LiveSceneList: View {
    let model: LiveStudioModel
    @State private var renaming = false
    @State private var name = ""
    @State private var removing = false

    var body: some View {
        let library = model.desk.library
        let program = model.desk.program.current
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Scenes").font(.headline)
                Spacer(minLength: 4)
                Button("New Scene", systemImage: "plus") {
                    let number = model.desk.library.scenes.count + 1
                    model.edit { $0.saveScene(LiveScene(name: String(localized: "Scene \(number)"))) }
                }
                .controlSize(.small)
                .help("New Scene")
            }
            .frame(height: 24)
            List(library.scenes, selection: Binding<UUID?>(
                get: { model.desk.library.previewID },
                set: { id in
                    if let id, id != model.desk.library.previewID { model.edit { $0.select(id) } }
                }
            )) { scene in
                // An edited scene can share the program's ID while its picture is still private.
                LiveSceneRow(name: scene.name, preview: scene.id == library.previewID, onProgram: scene == program)
                    .tag(scene.id)
            }
            .liveListStyle()
            .onDeleteCommand { if library.scenes.count > 1 { removing = true } }
            HStack {
                Button("Duplicate Scene", systemImage: "plus.square.on.square") {
                    let title = String(localized: "Copy of \(model.desk.preview.name)")
                    model.edit { $0.duplicateScene(name: String(title.prefix(80))) }
                }.help("Duplicate Scene")
                Button("Rename Scene", systemImage: "pencil") {
                    name = model.desk.preview.name
                    renaming = true
                }.help("Rename Scene")
                Spacer()
                Button("Delete Scene", systemImage: "trash", role: .destructive) { removing = true }
                    .help("Delete Scene")
                    .disabled(library.scenes.count == 1)
            }
            .labelStyle(.iconOnly).controlSize(.small)
            .frame(height: 22)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .alert("Rename Scene", isPresented: $renaming) {
            TextField("Scene name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Rename") {
                var scene = model.desk.preview
                scene.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
                model.edit { $0.saveScene(scene) }
            }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || name.count > 80)
        }
        .confirmationDialog("Delete this scene?", isPresented: $removing, titleVisibility: .visible) {
            Button("Delete Scene", role: .destructive) { model.edit { $0.removePreview() } }
        }
    }
}

private struct LiveSceneRow: View {
    let name: String
    let preview: Bool
    let onProgram: Bool

    var body: some View {
        HStack(spacing: 6) {
            if preview {
                Image(systemName: "eye.fill").frame(width: 16)
                    .accessibilityLabel("Preview").help("Preview")
            } else {
                Image(systemName: "rectangle.stack").frame(width: 16)
                    .foregroundStyle(.secondary).accessibilityHidden(true)
            }
            Text(verbatim: name).lineLimit(1).truncationMode(.middle).layoutPriority(1)
            Spacer(minLength: 0)
            if onProgram {
                ViewThatFits(in: .horizontal) {
                    Label("Program", systemImage: "checkmark.circle.fill")
                        .font(.caption.weight(.medium)).fixedSize()
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.tint)
                }
                .frame(minWidth: 14)
                .accessibilityLabel("On program").help("On program")
            }
        }
        .accessibilityElement(children: .combine)
        .help(Text(verbatim: name))
    }
}

struct LiveLayerList: View {
    let model: LiveStudioModel
    @State private var replacing: UUID?
    @State private var adjusting: LiveLayer?

    var body: some View {
        @Bindable var model = model
        let scene = model.desk.preview
        let selected = scene.layers.first { $0.id == model.selectedLayer }
        let busy = model.work[.video] != nil
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Sources").font(.headline)
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Menu("Add Source", systemImage: "plus") {
                    LiveSourceCommands(model: model, target: nil, replacing: $replacing)
                    LiveExistingSources(model: model)
                }
                .controlSize(.small).fixedSize().disabled(busy)
            }
            .frame(height: 24)
            List(scene.layers.reversed(), selection: $model.selectedLayer) { layer in
                LiveLayerRow(model: model, layer: layer, title: model.titles[layer.sourceID],
                             busy: busy, replacing: $replacing, adjusting: $adjusting)
                    .tag(layer.id)
            }
            .liveListStyle()
            .overlay {
                if scene.layers.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "rectangle.stack.badge.plus")
                            .font(.title2).accessibilityHidden(true)
                        Text("Add a source to prepare this scene.")
                            .font(.callout).multilineTextAlignment(.center)
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
                    .allowsHitTesting(false)
                }
            }
            HStack(spacing: 6) {
                Menu("Replace") {
                    LiveSourceCommands(model: model, target: selected?.id, replacing: $replacing)
                }.fixedSize().disabled(busy)
                ViewThatFits(in: .horizontal) {
                    Button("Position and Crop") { adjusting = selected }.fixedSize()
                    Button("Crop") { adjusting = selected }.fixedSize()
                        .accessibilityLabel("Position and Crop")
                    Button("Position and Crop", systemImage: "crop") { adjusting = selected }.labelStyle(.iconOnly)
                }
                .help("Position and Crop").disabled(busy)
                Spacer(minLength: 0)
                Button("Move Up", systemImage: "chevron.up") {
                    if let selected { model.arrange(selected.id, step: 1) }
                }.labelStyle(.iconOnly).help("Move Up").disabled(scene.layers.last?.id == selected?.id)
                Button("Move Down", systemImage: "chevron.down") {
                    if let selected { model.arrange(selected.id, step: -1) }
                }.labelStyle(.iconOnly).help("Move Down").disabled(scene.layers.first?.id == selected?.id)
                Button("Remove Source", systemImage: "minus") {
                    if let selected { model.arrange(selected.id, step: 0) }
                }.labelStyle(.iconOnly).help("Remove Source")
            }
            .disabled(selected == nil).controlSize(.small)
            .frame(height: 22)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .sheet(isPresented: $model.showChoices, onDismiss: model.dismissChoices) { LiveSourcesPicker(model: model, replacing: replacing) }
        .sheet(item: $adjusting) { layer in LiveLayerEditor(model: model, original: layer) }
    }
}

private struct LiveLayerRow: View {
    let model: LiveStudioModel
    let layer: LiveLayer
    let title: String?
    let busy: Bool
    @Binding var replacing: UUID?
    @Binding var adjusting: LiveLayer?

    var body: some View {
        HStack(spacing: 6) {
            Button {
                model.layer(layer.id) { $0.visible.toggle() }
            } label: {
                Image(systemName: layer.visible ? "eye" : "eye.slash")
                    .frame(width: 24, height: 24).contentShape(.rect)
                    .accessibilityLabel(layer.visible ? String(localized: "Hide Layer") : String(localized: "Show Layer"))
            }
            .buttonStyle(.plain)
            .help("Hiding a layer keeps its source connected. Remove all uses or close Live Production to stop capturing.")
            if let title {
                Text(verbatim: title)
                    .lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(layer.visible ? .primary : .secondary)
                    .help(Text(verbatim: title))
            } else {
                Menu("Reconnect Source", systemImage: "exclamationmark.triangle.fill") {
                    LiveSourceCommands(model: model, target: layer.id, replacing: $replacing)
                }
                .menuStyle(.borderlessButton).controlSize(.small)
                .fixedSize().disabled(busy)
            }
            Spacer(minLength: 0)
            if layer.opacity < 1, title != nil {
                Text(layer.opacity, format: .percent.precision(.fractionLength(0)))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .help("Opacity")
            }
            Button { adjusting = layer } label: {
                Image(systemName: "crop")
                    .frame(width: 24, height: 24).contentShape(.rect)
            }
            .accessibilityLabel("Position and Crop")
            .help("Position and Crop")
            .disabled(busy)
            .buttonStyle(.plain)
        }
    }
}

private struct LiveExistingSources: View {
    let model: LiveStudioModel

    var body: some View {
        let sources = model.titles.sorted { lhs, rhs in
            let order = lhs.value.localizedStandardCompare(rhs.value)
            return order == .orderedSame ? lhs.key < rhs.key : order == .orderedAscending
        }
        if !sources.isEmpty {
            Divider()
            ForEach(sources, id: \.key) { source in
                Button { model.addExisting(source.key) } label: { Text(verbatim: source.value) }
            }
        }
    }
}

private struct LiveSourceCommands: View {
    let model: LiveStudioModel
    let target: UUID?
    @Binding var replacing: UUID?

    var body: some View {
        Button("Display, Window or Camera…") { replacing = target; model.requestChoices() }
        Button("Image…") { addImage() }
    }

    private func addImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        model.connect(title: url.lastPathComponent, replacing: target) { newID in
            try await model.hub.startImage(at: url, id: newID)
        }
    }
}

private struct LiveSourcesPicker: View {
    let model: LiveStudioModel
    let replacing: UUID?
    @State private var selected: String?
    @State private var search = ""

    var body: some View {
        let choices = search.isEmpty ? model.choices : model.choices.filter { $0.title.localizedCaseInsensitiveContains(search) }
        let selection = choices.first { $0.id == selected }
        VStack(alignment: .leading, spacing: 12) {
            Text("Choose a Source").font(.title2.bold())
            if model.hub.screenSourcesUnavailable {
                Label("Couldn’t list sources. Check Screen Recording permission.", systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.secondary)
            }
            TextField("Filter sources", text: $search)
            List(selection: $selected) {
                ForEach(choices) { choice in
                    Label(choice.title, systemImage: symbol(choice.kind))
                        .lineLimit(1).truncationMode(.middle)
                        .help(Text(verbatim: choice.title))
                        .tag(choice.id)
                }
            }
            .liveListStyle()
            .overlay {
                if choices.isEmpty, !search.isEmpty { ContentUnavailableView.search }
            }
            Text("Only the selected source is captured. Reconnect sources when you reopen this window.")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { model.showChoices = false }.keyboardShortcut(.cancelAction)
                Button("Choose") {
                    guard let choice = selection else { return }
                    model.showChoices = false
                    model.connect(title: choice.title, replacing: replacing) { id in
                        try await model.hub.start(choice, id: id, format: model.desk.profile.format)
                    }
                }
                .disabled(selection == nil)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20).frame(width: 520, height: 440)
    }

    private func symbol(_ kind: LiveInputKind) -> String {
        switch kind {
        case .display: "display"
        case .window: "macwindow"
        case .camera: "video"
        }
    }
}

private struct LiveLayerEditor: View {
    let model: LiveStudioModel
    let original: LiveLayer
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let current = model.desk.preview.layers.first { $0.id == original.id } ?? original
        VStack(alignment: .leading, spacing: 12) {
            Text("Position and Crop").font(.title2.bold())
            LiveCropPreview(model: model)
            LiveGeometryEditor(title: String(localized: "Position"), rect: current.frame,
                               finish: model.finishLayerAdjustments) { rect in
                model.layer(original.id, adjusting: true) { $0.frame = rect }
            }
            LiveGeometryEditor(title: String(localized: "Crop"), rect: current.crop,
                               finish: model.finishLayerAdjustments) { rect in
                model.layer(original.id, adjusting: true) { $0.crop = rect }
            }
            HStack {
                Slider(value: Binding(get: { current.opacity }, set: { value in
                    model.layer(original.id, adjusting: true) { $0.opacity = value }
                }), in: 0...1) {
                    Text("Opacity")
                } onEditingChanged: { editing in
                    if !editing { model.finishLayerAdjustments() }
                }
                Text(current.opacity, format: .percent.precision(.fractionLength(0)))
                    .monospacedDigit().frame(minWidth: 38, alignment: .trailing)
                    .accessibilityHidden(true)
            }
            HStack {
                Button("Reset") {
                    model.layer(original.id) {
                        $0.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
                        $0.crop = $0.frame
                        $0.opacity = 1
                    }
                }
                Spacer()
                Button("Cancel") {
                    model.layer(original.id) { layer in
                        guard layer.sourceID == original.sourceID else { return }
                        layer.frame = original.frame
                        layer.crop = original.crop
                        layer.opacity = original.opacity
                    }
                    dismiss()
                }.keyboardShortcut(.cancelAction)
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20).frame(width: 490)
        .onDisappear { model.finishLayerAdjustments() }
    }
}

/// Isolate monitor ticks from all nine sliders. While dragging, allow the previous
/// geometry for this same set of inputs, but never a disconnected or replaced source.
private struct LiveCropPreview: View {
    let model: LiveStudioModel

    var body: some View {
        let format = model.desk.profile.format
        ZStack {
            Color.black
            if let frame { LiveVideoSurface(frame: frame) }
        }
        .aspectRatio(CGFloat(format.width) / CGFloat(format.height), contentMode: .fit)
        .frame(maxHeight: 218).clipShape(.rect(cornerRadius: 6))
    }

    private var frame: LiveFrame? {
        let status = model.videoStatus
        let scene = model.desk.preview
        guard let rendered = status.previewScene, rendered.id == scene.id,
              status.format == model.desk.profile.format, rendered.layers.count == scene.layers.count else { return nil }
        for (prior, current) in zip(rendered.layers, scene.layers) {
            guard prior.id == current.id, prior.sourceID == current.sourceID, prior.visible == current.visible,
                  (prior.opacity > 0) == (current.opacity > 0) else { return nil }
            if prior.visible && prior.opacity > 0 && status.shownSources.contains(prior.sourceID),
               model.titles[prior.sourceID] == nil { return nil }
        }
        return model.renderedPreview
    }
}

private struct LiveGeometryEditor: View {
    let title: String
    let rect: CGRect
    let finish: @MainActor () -> Void
    let set: @MainActor @Sendable (CGRect) -> Void

    var body: some View {
        GroupBox(title) {
            Grid(alignment: .trailing, horizontalSpacing: 10, verticalSpacing: 8) {
                GridRow {
                    LiveFraction(label: String(localized: "Width"), value: rect.width, range: 0.01...1, finish: finish) { new in
                        set(CGRect(x: min(rect.minX, 1 - new), y: rect.minY, width: new, height: rect.height))
                    }
                    LiveFraction(label: String(localized: "Height"), value: rect.height, range: 0.01...1, finish: finish) { new in
                        set(CGRect(x: rect.minX, y: min(rect.minY, 1 - new), width: rect.width, height: new))
                    }
                }
                GridRow {
                    LiveFraction(label: "X", value: rect.minX, range: 0...max(0, 1 - rect.width), finish: finish) { new in
                        set(CGRect(x: new, y: rect.minY, width: rect.width, height: rect.height))
                    }
                    LiveFraction(label: "Y", value: rect.minY, range: 0...max(0, 1 - rect.height), finish: finish) { new in
                        set(CGRect(x: rect.minX, y: new, width: rect.width, height: rect.height))
                    }
                }
            }.padding(6)
        }
    }
}

private struct LiveFraction: View {
    let label: String
    let value: CGFloat
    let range: ClosedRange<CGFloat>
    let finish: @MainActor () -> Void
    let change: @MainActor @Sendable (CGFloat) -> Void

    /// AppKit draws a tick for each discrete step. Quantize the value instead
    /// so a hundred ticks don't obscure a short position or crop track.
    private func set(_ proposed: CGFloat) {
        let next = min(range.upperBound, max(range.lowerBound, (proposed * 100).rounded() / 100))
        if next != value { change(next) }
    }

    private func nudge(_ delta: CGFloat) {
        set(value + delta)
        finish()
    }

    var body: some View {
        let reading = Double(value).formatted(.percent.precision(.fractionLength(0)))
        HStack(spacing: 7) {
            Text(verbatim: label)
                .font(.callout).frame(minWidth: 48, alignment: .leading)
                .accessibilityHidden(true)
            Slider(value: Binding(get: { value }, set: set), in: range.upperBound > range.lowerBound ? range : 0...1) {
                Text(verbatim: label)
            } onEditingChanged: { editing in
                if !editing { finish() }
            }
            .labelsHidden()
            .accessibilityValue(Text(verbatim: reading))
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: nudge(0.01)
                case .decrement: nudge(-0.01)
                @unknown default: break
                }
            }
            .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
                guard press.modifiers.isDisjoint(with: [.command, .option, .control, .shift]) else { return .ignored }
                nudge(press.key == .leftArrow || press.key == .downArrow ? -0.01 : 0.01)
                return .handled
            }
            .disabled(range.upperBound == range.lowerBound)
            Text(verbatim: reading)
                .monospacedDigit().frame(minWidth: 42, alignment: .trailing)
                .fixedSize().accessibilityHidden(true)
        }
    }
}
