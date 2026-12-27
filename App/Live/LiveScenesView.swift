import AppKit
import Foundation
import OMSLive
import SwiftUI
import UniformTypeIdentifiers

struct LiveSceneList: View {
    let model: LiveStudioModel
    @State private var renaming = false
    @State private var name = ""
    @State private var removing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Scenes").font(.headline)
            List(model.desk.library.scenes, selection: Binding<UUID?>(
                get: { model.desk.preview.id },
                set: { id in if let id { model.edit { $0.select(id) } } }
            )) { scene in
                HStack {
                    Text(verbatim: scene.name).lineLimit(1)
                    Spacer()
                    if model.desk.program.current == scene {
                        Image(systemName: "checkmark.circle").accessibilityLabel("On program")
                    }
                }.tag(scene.id)
            }
            .listStyle(.bordered)
            HStack {
                Button("New Scene", systemImage: "plus") {
                    let number = model.desk.library.scenes.count + 1
                    model.edit { $0.saveScene(LiveScene(name: String(localized: "Scene \(number)"))) }
                }
                Button("Duplicate Scene", systemImage: "plus.square.on.square") {
                    let title = String(localized: "Copy of \(model.desk.preview.name)")
                    model.edit { $0.duplicateScene(name: String(title.prefix(80))) }
                }
                Button("Rename Scene", systemImage: "pencil") {
                    name = model.desk.preview.name
                    renaming = true
                }
                Spacer()
                Button("Delete Scene", systemImage: "trash", role: .destructive) { removing = true }
                    .disabled(model.desk.library.scenes.count == 1)
            }
            .labelStyle(.iconOnly).controlSize(.small)
        }
        .padding(12)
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

struct LiveLayerList: View {
    let model: LiveStudioModel
    @State private var replacing: UUID?
    @State private var adjusting: LiveLayer?

    var body: some View {
        @Bindable var model = model
        let scene = model.desk.preview
        let selected = scene.layers.first { $0.id == model.selectedLayer }
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Sources").font(.headline)
                Spacer()
                if model.work[.video] != nil { ProgressView().controlSize(.small) }
                Menu("Add Source", systemImage: "plus") {
                    Button("Display, Window or Camera…") { replacing = nil; model.requestChoices() }
                    Button("Image…") { addImage(replacing: nil) }
                    if !model.titles.isEmpty {
                        Divider()
                        ForEach(model.titles.keys.sorted(by: { $0.uuidString < $1.uuidString }), id: \.self) { id in
                            Button { model.addExisting(id) } label: { Text(verbatim: model.titles[id] ?? "") }
                        }
                    }
                }
                .fixedSize().disabled(model.work[.video] != nil)
            }
            List(scene.layers.reversed(), selection: $model.selectedLayer) { layer in
                HStack {
                    Button {
                        model.layer(layer.id) { $0.visible.toggle() }
                    } label: {
                        Image(systemName: layer.visible ? "eye" : "eye.slash")
                            .accessibilityLabel(layer.visible ? String(localized: "Hide Layer") : String(localized: "Show Layer"))
                    }.buttonStyle(.plain)
                        .help("Hiding a layer keeps its source connected. Remove all uses or close Live Production to stop capturing.")
                    if let title = model.titles[layer.sourceID] {
                        Text(verbatim: title).lineLimit(1).truncationMode(.middle)
                    } else {
                        Label("Reconnect Source", systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Position and Crop", systemImage: "crop") { adjusting = layer }
                        .disabled(model.work[.video] != nil)
                        .buttonStyle(.plain).labelStyle(.iconOnly)
                }.tag(layer.id)
            }
            .listStyle(.bordered)
            .overlay {
                if scene.layers.isEmpty { Text("Add a source to prepare this scene.").foregroundStyle(.secondary) }
            }
            HStack {
                Menu("Replace") {
                    Button("Display, Window or Camera…") { replacing = selected?.id; model.requestChoices() }
                    Button("Image…") { addImage(replacing: selected?.id) }
                }.fixedSize().disabled(model.work[.video] != nil)
                Button("Position and Crop") { adjusting = selected }.disabled(model.work[.video] != nil)
                Spacer()
                Button("Move Up", systemImage: "chevron.up") {
                    if let selected { model.arrange(selected.id, step: 1) }
                }.labelStyle(.iconOnly).disabled(scene.layers.last?.id == selected?.id)
                Button("Move Down", systemImage: "chevron.down") {
                    if let selected { model.arrange(selected.id, step: -1) }
                }.labelStyle(.iconOnly).disabled(scene.layers.first?.id == selected?.id)
                Button("Remove Source", systemImage: "minus") {
                    if let selected { model.arrange(selected.id, step: 0) }
                }.labelStyle(.iconOnly)
            }
            .disabled(selected == nil).controlSize(.small)
        }
        .padding(12)
        .sheet(isPresented: $model.showChoices, onDismiss: model.dismissChoices) { LiveSourcesPicker(model: model, replacing: replacing) }
        .sheet(item: $adjusting) { layer in LiveLayerEditor(model: model, original: layer) }
    }

    private func addImage(replacing id: UUID?) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        model.connect(title: url.lastPathComponent, replacing: id) { newID in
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
        VStack(alignment: .leading, spacing: 12) {
            Text("Choose a Source").font(.title2.bold())
            if model.hub.screenSourcesUnavailable {
                Label("Couldn’t list sources. Check Screen Recording permission.", systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.secondary)
            }
            TextField("Filter sources", text: $search)
            List(selection: $selected) {
                ForEach(choices) { choice in
                    Label(choice.title, systemImage: symbol(choice.kind)).lineLimit(1).tag(choice.id)
                }
            }
            .listStyle(.bordered)
            Text("Only the selected source is captured. Reconnect sources when you reopen this window.")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { model.showChoices = false }.keyboardShortcut(.cancelAction)
                Button("Choose") {
                    guard let choice = choices.first(where: { $0.id == selected }) else { return }
                    model.showChoices = false
                    model.connect(title: choice.title, replacing: replacing) { id in
                        try await model.hub.start(choice, id: id, format: model.desk.profile.format)
                    }
                }
                .disabled(!choices.contains { $0.id == selected })
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20).frame(width: 520, height: 440)
    }

    private var choices: [LiveInputChoice] {
        search.isEmpty ? model.choices : model.choices.filter { $0.title.localizedCaseInsensitiveContains(search) }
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
            ZStack {
                Color.black
                if let frame = model.monitor.preview, model.monitor.previewScene?.id == model.desk.preview.id {
                    LiveVideoSurface(frame: frame)
                }
            }
            .aspectRatio(CGFloat(model.desk.profile.format.width) / CGFloat(model.desk.profile.format.height),
                         contentMode: .fit)
            .frame(maxHeight: 218).clipShape(.rect(cornerRadius: 6))
            LiveGeometryEditor(title: String(localized: "Position"), rect: current.frame) { rect in
                model.layer(original.id) { $0.frame = rect }
            }
            LiveGeometryEditor(title: String(localized: "Crop"), rect: current.crop) { rect in
                model.layer(original.id) { $0.crop = rect }
            }
            Slider(value: Binding(get: { current.opacity }, set: { value in
                model.layer(original.id) { $0.opacity = value }
            }), in: 0...1) { Text("Opacity") }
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
        }.padding(20).frame(width: 490)
    }
}

private struct LiveGeometryEditor: View {
    let title: String
    let rect: CGRect
    let set: @MainActor @Sendable (CGRect) -> Void

    var body: some View {
        GroupBox(title) {
            Grid(alignment: .trailing, horizontalSpacing: 10, verticalSpacing: 8) {
                GridRow {
                    LiveFraction(label: String(localized: "Width"), value: rect.width, range: 0.01...1) { new in
                        set(CGRect(x: min(rect.minX, 1 - new), y: rect.minY, width: new, height: rect.height))
                    }
                    LiveFraction(label: String(localized: "Height"), value: rect.height, range: 0.01...1) { new in
                        set(CGRect(x: rect.minX, y: min(rect.minY, 1 - new), width: rect.width, height: new))
                    }
                }
                GridRow {
                    LiveFraction(label: "X", value: rect.minX, range: 0...max(0, 1 - rect.width)) { new in
                        set(CGRect(x: new, y: rect.minY, width: rect.width, height: rect.height))
                    }
                    LiveFraction(label: "Y", value: rect.minY, range: 0...max(0, 1 - rect.height)) { new in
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
    let change: @MainActor @Sendable (CGFloat) -> Void

    var body: some View {
        HStack {
            Slider(value: Binding(get: { value }, set: change), in: range.upperBound > range.lowerBound ? range : 0...1, step: 0.01) { Text(label) }
                .disabled(range.upperBound == range.lowerBound)
            Text(Double(value), format: .percent.precision(.fractionLength(0)))
                .monospacedDigit().frame(minWidth: 38)
        }
    }
}
