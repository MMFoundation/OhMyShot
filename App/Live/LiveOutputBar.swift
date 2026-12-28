import AppKit
import Foundation
import OMSCapture
import OMSLive
import SwiftUI
import UniformTypeIdentifiers

struct LiveOutputBar: View {
    let model: LiveStudioModel
    @State private var editing: LiveProfile?
    @State private var confirmLive = false
    @State private var editAfterConfirmation = false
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
            .disabled(model.locked)
            Menu("Manage Profiles", systemImage: "slider.horizontal.3") {
                if model.locked {
                    Button("Edit Server…") { editing = model.desk.profile }
                } else {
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
            }
            .menuStyle(.borderlessButton).labelStyle(.iconOnly).fixedSize()
            .help("Manage Profiles").disabled(!model.canEditServer)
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
            if model.streamSession != nil {
                Button(model.isPreparingStream ? String(localized: "Cancel Stream Start") : String(localized: "Stop Streaming"),
                       systemImage: "stop.fill") { model.endStream() }
                    .buttonStyle(.borderedProminent).tint(.red)
                    .disabled(!model.canStopStream)
            } else {
                Button("Go Live…", systemImage: "antenna.radiowaves.left.and.right") {
                    if model.desk.profile.destination == nil { editing = model.desk.profile }
                    else { confirmLive = true }
                }
                .disabled(!model.canStart || model.audioBusy || model.work[.streaming] != nil)
            }
        }
        .sheet(item: $editing) { profile in LiveProfileEditor(model: model, profile: profile) }
        .sheet(isPresented: $confirmLive, onDismiss: {
            if editAfterConfirmation && model.canEditServer { editing = model.desk.profile }
            editAfterConfirmation = false
        }) {
            LiveStreamSheet(model: model, profile: model.desk.profile) { editAfterConfirmation = true }
                .id(model.desk.profile.destination?.server)
        }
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
    @State private var serverOnly: Bool
    @Environment(\.dismiss) private var dismiss

    init(model: LiveStudioModel, profile: LiveProfile) {
        self.model = model
        _draft = State(initialValue: profile)
        _address = State(initialValue: profile.destination?.server.absoluteString ?? "")
        _serverOnly = State(initialValue: model.locked)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Output Profile").font(.title2.bold())
            Form {
                TextField("Profile name", text: $draft.name).disabled(serverOnly || model.locked)
                if draft.isValid && !model.desk.accepts(draft) {
                    Text("Choose a different profile name.").foregroundStyle(.red)
                }
                Group {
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
                }
                .disabled(serverOnly || model.locked)
                Divider()
                HStack {
                    Button("YouTube") { address = LiveDestination.youtube.server.absoluteString }
                    Button("Twitch") { address = LiveDestination.twitch.server.absoluteString }
                    Button("Local only") { address = "" }
                }
                TextField("Server", text: $address, prompt: Text(verbatim: "rtmps://server/app"))
                    .disableAutocorrection(true)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Enter the RTMP or RTMPS server and application only. Leave blank for local recording. Enter the key separately when going live.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if !address.isEmpty && LiveDestination(address) == nil {
                    Text("Check the server address and remove any stream key or query.").foregroundStyle(.red)
                }
                if !serverOnly && !model.locked {
                    LiveProfileAdvice(format: draft.format, destination: LiveDestination(address))
                }
            }
            if !serverOnly && !model.locked {
                LiveEncoderRehearsalView(format: draft.format)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    if !serverOnly { draft.name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines) }
                    draft.destination = LiveDestination(address)
                    model.saveProfile(draft)
                    dismiss()
                }.keyboardShortcut(.defaultAction)
                    .disabled(!model.acceptsProfile(draft) || (!address.isEmpty && LiveDestination(address) == nil))
            }
        }.padding(22).frame(width: 510)
    }
}

private struct LiveStreamSheet: View {
    let model: LiveStudioModel
    let profile: LiveProfile
    let editServer: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var key = ""
    @State private var remember = false
    @State private var allowInsecure = false
    @State private var acknowledgedMissing: Set<UUID> = []

    var body: some View {
        if let destination = profile.destination {
            let missing = model.missingProgramSources
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Start Streaming?").font(.title2.bold())
                    Spacer()
                    Button("Edit Server…") {
                        key = ""
                        allowInsecure = false
                        editServer()
                        dismiss()
                    }
                }
                preflight(destination)
                if !missing.isEmpty {
                    Toggle("Stream with the missing Program sources covered", isOn: Binding(
                        get: { acknowledgedMissing == missing },
                        set: { acknowledgedMissing = $0 ? missing : [] }
                    )).tint(.orange).fixedSize(horizontal: false, vertical: true)
                }
                if !destination.encrypted {
                    Toggle("Send video, audio and the key over unencrypted RTMP", isOn: $allowInsecure)
                        .tint(.orange).fixedSize(horizontal: false, vertical: true)
                }
                SecureField("Stream key", text: $key)
                Text("Leave blank to use the key saved for this profile and server.")
                    .foregroundStyle(.secondary).font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                Toggle("Save the key in Keychain", isOn: $remember).disabled(key.isEmpty || !model.libraryReadable)
                HStack {
                    Spacer()
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("Go Live") {
                        model.goLive(profile: profile, key: key, remember: remember, acknowledgedMissing: acknowledgedMissing)
                        key = ""
                        dismiss()
                    }.buttonStyle(.borderedProminent).tint(.red)
                        .disabled(!model.canStart || model.audioBusy || missing != acknowledgedMissing ||
                                  (!destination.encrypted && !allowInsecure))
                }
            }
            .onChange(of: missing) { acknowledgedMissing = [] }
            .onChange(of: key.isEmpty) { if key.isEmpty { remember = false } }
            .onDisappear {
                key = ""
                remember = false
                allowInsecure = false
                acknowledgedMissing = []
            }
            .padding(22).frame(width: 490)
        }
    }

    private func preflight(_ destination: LiveDestination) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: profile.name).font(.headline).lineLimit(1)
            Label {
                let server = Text(verbatim: destination.server.absoluteString).textSelection(.enabled)
                ViewThatFits(in: .horizontal) {
                    server.fixedSize()
                    ScrollView {
                        server.fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(height: 76)
                }
            } icon: {
                Image(systemName: destination.encrypted ? "lock.fill" : "lock.open")
            }
            Text("Program and all enabled audio inputs will be sent to this server.")
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                ZStack {
                    Color.black
                    if let frame = model.programFrame {
                        LiveVideoSurface(frame: frame)
                    }
                }
                .frame(width: 128, height: 72)
                .clipShape(.rect(cornerRadius: 6))
                VStack(alignment: .leading, spacing: 4) {
                    LabeledContent("Program") { Text(verbatim: model.desk.program.current?.name ?? "—") }
                    LabeledContent("Computer Audio") { Text(audioStatus(.computer)) }
                    LabeledContent(model.hub.microphoneName ?? String(localized: "Microphone")) { Text(audioStatus(.microphone)) }
                }
                .lineLimit(1)
            }
            if model.monitor.renderingFailed {
                Text("Couldn’t render the picture.").foregroundStyle(.orange)
            } else if model.monitor.programBusy {
                Text("Rendering is busy. Waiting for a video frame…").foregroundStyle(.secondary)
            } else if !model.canStart {
                Text("Check Program and reconnect a source before streaming.").foregroundStyle(.orange)
            }
            LiveProfileAdvice(format: profile.format, destination: destination)
        }
        .font(.callout)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func audioStatus(_ input: LiveAudioInput) -> String {
        if model.reconnectable.contains(input) { return String(localized: "Disconnected") }
        if !model.enabledAudio.contains(input) { return String(localized: "Off") }
        return model.channels[input]?.muted == true ? String(localized: "Muted") : String(localized: "On")
    }
}

struct LiveCameraSheet: View {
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
                if model.camera.availability == .missingExtension {
                    Text("This version of OhMyShot doesn’t include the virtual camera extension. Granting camera access won’t add it.")
                } else {
                    Text("OhMyShot can’t verify the camera extension or its installation entitlement. Reinstall a build with a valid camera extension.")
                }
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
            .background(CameraSetupWindowMarker())
    }
}

/// Only the information sheet opts in. A subsequent credential sheet must not inherit its marker.
private struct CameraSetupWindowMarker: NSViewRepresentable {
    final class Marker: NSView {
        private var original: NSUserInterfaceItemIdentifier?

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if window?.identifier == WindowCatalog.cameraSetupID { window?.identifier = original }
            super.viewWillMove(toWindow: newWindow)
            guard let newWindow, newWindow.identifier != WindowCatalog.privateMonitorID else { return }
            original = newWindow.identifier
            newWindow.identifier = WindowCatalog.cameraSetupID
        }
    }

    func makeNSView(context: Context) -> Marker { Marker() }
    func updateNSView(_ nsView: Marker, context: Context) {}
}
