import AppKit
import Foundation
import OMSLive
import SwiftUI
import UniformTypeIdentifiers

struct LiveOutputBar: View {
    let model: LiveStudioModel
    @State private var editing: LiveProfile?
    @State private var confirmLive = false
    @State private var confirmCamera = false
    @State private var confirmRemoval = false

    var body: some View {
        HStack(spacing: 10) {
            Picker("Profile", selection: Binding(
                get: { model.desk.profile.id }, set: { id in model.edit { $0.selectProfile(id) } }
            )) {
                ForEach(model.desk.library.profiles) { profile in
                    Text(verbatim: profile.name).tag(profile.id)
                }
            }
            .frame(maxWidth: 290)
            .disabled(model.locked || model.work[.key] != nil)
            Menu("Manage Profiles", systemImage: "slider.horizontal.3") {
                Button("Edit Profile…") { editing = model.desk.profile }
                Button("New Profile…") { editing = LiveProfile(name: model.desk.availableProfileName(String(localized: "New Profile"))) }
                Button("Duplicate Profile…") {
                    let name = String(localized: "Copy of \(model.desk.profile.name)")
                    editing = model.desk.profile.duplicate(name: model.desk.availableProfileName(name))
                }
                Divider()
                Button("Forget Stream Key") { model.forgetKey(for: model.desk.profile) }
                Button("Delete Profile…", role: .destructive) { confirmRemoval = true }
                    .disabled(model.desk.library.profiles.count < 2)
            }
            .menuStyle(.borderlessButton).labelStyle(.iconOnly).fixedSize()
            .help("Manage Profiles").disabled(model.locked || model.work[.key] != nil)
            Spacer(minLength: 0)
            if model.sendingCamera {
                Button("Stop Virtual Camera", systemImage: "video.slash") { model.stopCamera() }
            } else {
                Button("Virtual Camera…", systemImage: "video") {
                    model.installedCamera = model.camera.isInstalled
                    confirmCamera = true
                }
                    .disabled(model.work[.camera] != nil)
            }
            if model.recording {
                Button("Stop Recording", systemImage: "stop.fill") { model.endRecording() }
                    .disabled(model.work[.recording] != nil)
            } else {
                Button("Record…", systemImage: "record.circle") { chooseFile() }
                    .disabled(!model.canStart || model.audioBusy || model.work[.recording] != nil)
            }
            if model.streaming {
                Button("Stop Streaming", systemImage: "stop.fill") { model.endStream() }
                    .buttonStyle(.borderedProminent).tint(.red)
                    .disabled(model.work[.streaming] != nil)
            } else {
                Button("Go Live…", systemImage: "antenna.radiowaves.left.and.right") {
                    if model.desk.profile.destination == nil { editing = model.desk.profile }
                    else { confirmLive = true }
                }
                .disabled(!model.canStart || model.audioBusy || model.work[.streaming] != nil ||
                          model.work[.key] != nil || (model.locked && model.desk.profile.destination == nil))
            }
        }
        .sheet(item: $editing) { profile in LiveProfileEditor(model: model, profile: profile) }
        .sheet(isPresented: $confirmLive) { LiveStreamSheet(model: model, profile: model.desk.profile) }
        .sheet(isPresented: $confirmCamera) { LiveCameraSheet(model: model) }
        .confirmationDialog("Delete the profile and its saved stream key?", isPresented: $confirmRemoval, titleVisibility: .visible) {
            Button("Delete Profile", role: .destructive) { model.forgetKey(for: model.desk.profile, removingProfile: true) }
        } message: { Text(verbatim: model.desk.profile.name) }
    }

    private func chooseFile() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.quickTimeMovie]
        panel.nameFieldStringValue = "OhMyShot-\(Date.now.formatted(.iso8601).replacingOccurrences(of: ":", with: "-")).mov"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        model.beginRecording(to: url)
    }
}

private struct LiveProfileEditor: View {
    let model: LiveStudioModel
    @State private var draft: LiveProfile
    @State private var address: String
    @Environment(\.dismiss) private var dismiss

    init(model: LiveStudioModel, profile: LiveProfile) {
        self.model = model
        _draft = State(initialValue: profile)
        _address = State(initialValue: profile.destination?.server.absoluteString ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Output Profile").font(.title2.bold())
            Form {
                TextField("Profile name", text: $draft.name)
                if draft.isValid && !model.desk.accepts(draft) {
                    Text("Choose a different profile name.").foregroundStyle(.red)
                }
                Picker("Resolution", selection: Binding(get: { draft.format.height }, set: { height in
                    draft.format.width = height * 16 / 9
                    draft.format.height = height
                })) {
                    ForEach([360, 540, 720, 1080, 1440, 2160], id: \.self) { height in
                        Text(verbatim: "\(height * 16 / 9) × \(height)").tag(height)
                    }
                }
                Picker("Frame rate", selection: $draft.format.framesPerSecond) {
                    ForEach([24, 25, 30, 50, 60], id: \.self) { fps in Text(verbatim: "\(fps) fps").tag(fps) }
                }
                HStack {
                    TextField("Video bitrate", value: $draft.format.bitrateKbps, format: .number.grouping(.never))
                    Text(verbatim: "kb/s")
                    Stepper("Video bitrate", value: $draft.format.bitrateKbps, in: 200...50_000, step: 100)
                        .labelsHidden()
                }
                Picker("H.264 encoder", selection: $draft.format.encoder) {
                    Text("Automatic").tag(LiveEncoderMode.automatic)
                    Text("Hardware").tag(LiveEncoderMode.hardware)
                    Text("Software").tag(LiveEncoderMode.software)
                }
                Divider()
                HStack {
                    Button("YouTube") { address = LiveDestination.youtube.server.absoluteString }
                    Button("Twitch") { address = LiveDestination.twitch.server.absoluteString }
                    Button("Local only") { address = "" }
                }
                TextField("Server", text: $address, prompt: Text(verbatim: "rtmps://server/app"))
                    .disableAutocorrection(true)
                Text("Enter the RTMP or RTMPS server and application only. Leave blank for local recording. Enter the key separately when going live.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if !address.isEmpty && LiveDestination(address) == nil {
                    Text("Check the server address and remove any stream key or query.").foregroundStyle(.red)
                }
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    draft.name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
                    draft.destination = LiveDestination(address)
                    model.edit { $0.saveProfile(draft) }
                    dismiss()
                }.keyboardShortcut(.defaultAction)
                    .disabled(!model.desk.accepts(draft) || (!address.isEmpty && LiveDestination(address) == nil) || model.locked)
            }
        }.padding(22).frame(width: 510)
    }
}

private struct LiveStreamSheet: View {
    let model: LiveStudioModel
    let profile: LiveProfile
    @Environment(\.dismiss) private var dismiss
    @State private var key = ""
    @State private var remember = false
    @State private var allowInsecure = false

    var body: some View {
        if let destination = profile.destination {
            VStack(alignment: .leading, spacing: 12) {
                Text("Start Streaming?").font(.title2.bold())
                Text(verbatim: profile.name).font(.headline)
                Text(verbatim: destination.server.absoluteString).textSelection(.enabled)
                Text("Program and all enabled audio inputs will be sent to this server.")
                if !destination.encrypted {
                    Toggle("Send video, audio and the key over unencrypted RTMP", isOn: $allowInsecure)
                        .foregroundStyle(.orange)
                }
                SecureField("Stream key", text: $key)
                Text("Leave blank to use the key saved for this profile and server.")
                    .foregroundStyle(.secondary).font(.callout)
                Toggle("Save the key in Keychain", isOn: $remember).disabled(key.isEmpty || !model.libraryReadable)
                HStack {
                    Spacer()
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("Go Live") {
                        model.goLive(profile: profile, key: key, remember: remember)
                        key = ""
                        dismiss()
                    }.buttonStyle(.borderedProminent).tint(.red)
                        .disabled(!model.canStart || (!destination.encrypted && !allowInsecure))
                }
            }.padding(22).frame(width: 465)
        }
    }
}

private struct LiveCameraSheet: View {
    let model: LiveStudioModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Virtual Camera").font(.title2.bold())
            if model.camera.isAvailable {
                Text("Share Program as a 720p camera. Select OhMyShot in your meeting app. Audio stays separate.")
                if !model.installedCamera {
                    Text("Install the camera extension and approve it in System Settings.")
                }
            } else {
                Text("Virtual camera requires the optional build signed with the camera system extension.")
                Link("Virtual Camera Setup", destination: URL(string: "https://github.com/MMFoundation/OhMyShot/blob/main/Docs/virtual-camera.md")!)
            }
            HStack {
                if model.installedCamera {
                    Button("Uninstall Camera", role: .destructive) { model.manageCamera(install: false); dismiss() }
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                if model.camera.isAvailable {
                    if model.installedCamera {
                        Button("Start Virtual Camera") { model.startCamera(); dismiss() }.disabled(!model.canStart)
                    } else {
                        Button("Install Camera…") { model.manageCamera(install: true); dismiss() }
                    }
                }
            }
        }.padding(22).frame(width: 460)
    }
}
