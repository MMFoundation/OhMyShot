import AppKit
import KeyboardShortcuts
import OMSCore
import OMSDesign
import SwiftUI

struct ReplayOverlayView: View {
    let model: ReplayOverlayModel
    var shortcutName = CaptureShortcut.saveReplay.name
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.locale) private var locale
    @State private var recordingShortcut = false
    private var labelFont: Font { Font(Theme.Typeface.label() as CTFont) }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
        let dark = scheme == .dark
        let increased = contrast == .increased
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "gobackward")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text("Instant Replay", bundle: .module)
                    .font(.system(size: 13, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                iconButton("gearshape", title: Text("Replay Settings…", bundle: .module)) {
                    model.onDismiss?()
                    model.onOpenSettings?()
                }
                iconButton("xmark", title: Text("Close Panel", bundle: .module), filled: true) { model.onDismiss?() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.bottom, 8)

            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        if model.phase == .starting || model.phase == .saving {
                            ProgressView().controlSize(.mini).accessibilityHidden(true)
                        } else if model.phase == .ready {
                            Circle().fill(Color(nsColor: .systemRed)).frame(width: 6.5, height: 6.5).accessibilityHidden(true)
                        } else {
                            Image(systemName: statusSymbol).font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.secondary).accessibilityHidden(true)
                        }
                        statusTitle.font(Font(Theme.Typeface.reading(size: 13) as CTFont))
                    }
                    statusDetail
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                if model.phase == .off {
                    primaryButton("power", title: Text("Turn On Replay", bundle: .module))
                        .accessibilityIdentifier("replay.start")
                } else if model.isEnabled || model.isRunning {
                    Button {
                        model.feedback = nil
                        model.onSetEnabled?(false)
                    } label: {
                        Text("Turn Off Replay", bundle: .module)
                            .font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                            .padding(.horizontal, 8).frame(minHeight: 24).contentShape(Capsule())
                    }
                    .buttonStyle(LauncherButtonStyle(cornerRadius: 12, filled: true))
                    .fixedSize()
                    .help(Text("Stop buffering. Previously saved clips are kept.", bundle: .module))
                    .accessibilityIdentifier("replay.stop")
                }
            }

            switch model.phase {
            case .unavailable:
                permissionActions.padding(.top, 6)
            case .ready, .saving:
                saveRow.padding(.top, 8)
            case .off, .starting, .waiting, .paused:
                EmptyView()
            }

            if let feedback = model.visibleFeedback {
                switch feedback {
                case .success(let message):
                    if model.recentClips.isEmpty {
                        notice(message, warning: false).padding(.top, 6)
                    }
                case .warning(let message):
                    notice(message, warning: true).padding(.top, 6)
                }
            }
            if let clip = model.recentClips.first {
                latestClip(clip).padding(.top, 8)
            }
            Divider().padding(.top, 10).padding(.bottom, 4)
            quickSaveSetup
            HStack(spacing: 5) {
                displayMenu
                if model.isRunning, model.sound.keepsMicrophone {
                    let muted = model.microphoneMuted || !model.microphoneAvailable
                    let title = muted ? Text("Unmute Microphone", bundle: .module) : Text("Mute Microphone", bundle: .module)
                    iconButton(muted || model.microphoneStalled ? "mic.slash" : "mic", title: title) { model.onToggleMicrophoneMute?() }
                        .disabled(!model.microphoneAvailable)
                }
                Spacer(minLength: 2)
                Button {
                    model.onDismiss?()
                    model.onOpenHistory?()
                } label: {
                    Label { Text("Capture History", bundle: .module) } icon: { Image(systemName: "clock") }
                        .padding(.horizontal, 4).frame(minHeight: 26).contentShape(Rectangle())
                }
                .buttonStyle(LauncherButtonStyle(cornerRadius: 6)).foregroundStyle(.secondary)
            }
            .font(labelFont)
        }
        .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 8)
        .frame(width: ReplayOverlayPanel.panelWidth, alignment: .leading)
        .background(reduceTransparency ? Color(nsColor: .windowBackgroundColor) : Color(cgColor: Theme.Material.cardFill(dark: dark)), in: shape)
        .overlay(shape.strokeBorder(Color(cgColor: Theme.Material.edge(dark: dark, contrast: increased)), lineWidth: Theme.Material.edgeWidth(contrast: increased)))
    }

    private var statusSymbol: String {
        switch model.phase {
        case .off: "circle"
        case .paused: "pause.circle"
        case .unavailable: "exclamationmark.circle"
        default: "clock"
        }
    }

    @ViewBuilder private var permissionActions: some View {
        switch model.permissionAction {
        case .screenSettings, .microphoneSettings:
            primaryButton("gearshape", title: Text("Open System Settings", bundle: .module))
                .accessibilityLabel(Text(verbatim: model.permissionAction == .screenSettings
                    ? Permission.screenRecording.openSettingsLabel
                    : Permission.microphone.openSettingsLabel))
                .accessibilityIdentifier("replay.permission.settings")
        case .requestMicrophone:
            primaryButton("mic", title: Text("Allow Microphone…", bundle: .module))
                .accessibilityIdentifier("replay.permission.request")
        case .requestingMicrophone:
            ProgressView().controlSize(.small).accessibilityLabel(Text("Waiting for microphone access", bundle: .module))
        case .microphoneUnavailable, nil:
            primaryButton("arrow.clockwise", title: Text("Try Again", bundle: .module))
                .accessibilityIdentifier("replay.start")
        }
        if model.permissionAction == .microphoneSettings || model.permissionAction == .requestMicrophone ||
            model.permissionAction == .microphoneUnavailable {
            Button { model.onUseComputerAudio?() } label: {
                Text("Use Computer Audio Only", bundle: .module)
            }
            .buttonStyle(.link)
            .accessibilityIdentifier("replay.permission.computerAudio")
        }
    }

    private var statusTitle: Text {
        switch model.phase {
        case .off: Text("Replay is off", bundle: .module)
        case .starting: Text("Starting replay…", bundle: .module)
        case .waiting: Text("Waiting for the first frame…", bundle: .module)
        case .paused: model.isPausedLowPower
            ? Text("Paused in Low Power Mode", bundle: .module) : Text("Replay paused", bundle: .module)
        case .unavailable: Text("Replay isn’t buffering", bundle: .module)
        case .saving: Text("Saving replay…", bundle: .module)
        case .ready:
            if model.bufferedSeconds < 1 { Text("Ready to save", bundle: .module) }
            else if model.captureDisplayCount > 1 { Text("Up to \(availableTime) available", bundle: .module) }
            else { Text("\(availableTime) available to save", bundle: .module) }
        }
    }

    private var availableTime: String {
        Duration.seconds(Int(model.bufferedSeconds)).formatted(.units(allowed: [.minutes, .seconds], width: .abbreviated).locale(locale))
    }

    /// Resolve the reason in the panel’s locale. Only standalone announcements
    /// need the buffering status repeated before the reason.
    var permissionDetail: Text? {
        guard let warning = model.accessWarning else { return nil }
        switch model.permissionAction {
        case .screenSettings:
            return Text("Allow Screen Recording in System Settings.", bundle: .module)
        case .microphoneSettings, .requestMicrophone:
            return Text("The selected audio requires microphone access.", bundle: .module)
        case .requestingMicrophone:
            return Text("Waiting for microphone access", bundle: .module)
        case .microphoneUnavailable:
            return Text("Microphone unavailable", bundle: .module)
        case nil:
            return Text(verbatim: warning)
        }
    }

    private var statusDetail: Text {
        let limit = lengthName(model.duration)
        switch model.phase {
        case .off: return Text("Keep up to \(limit). Nothing is saved until you ask.", bundle: .module)
        case .paused:
            if let reason = model.displayPause { return Text(verbatim: reason) }
            return Text("Buffering resumes when Low Power Mode ends.", bundle: .module)
        case .unavailable:
            if let permissionDetail { return permissionDetail }
            return Text("Check the capture display, then try again.", bundle: .module)
        default:
            if model.microphoneStalled || model.systemAudioStalled {
                return Text(verbatim: RecordingControlBar.audioStatus(
                    computer: model.sound.keepsSystem, microphone: model.sound.keepsMicrophone ? .metered : .none,
                    muted: model.microphoneMuted, microphoneStalled: model.microphoneStalled, systemStalled: model.systemAudioStalled
                ))
            }
            if model.hasDisconnectedDisplays {
                return Text("Only connected selections are buffering. The others resume on reconnect.", bundle: .module)
            }
            if model.hasTemporaryDisplay {
                return Text("Choose unidentified displays again after disconnecting or restarting.", bundle: .module)
            }
            return model.captureDisplayCount > 1
                ? Text("Keeps up to \(limit). One clip is saved per display.", bundle: .module)
                : Text("Keeps up to \(limit).", bundle: .module)
        }
    }

    private var saveRow: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Length for this clip", bundle: .module).font(.system(size: 10.5)).foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                clipLengthControl
                    .font(labelFont).fixedSize()
                    .accessibilityLabel(Text("Length for this clip", bundle: .module))
                    .accessibilityValue(selectedClipTitle)
                    .accessibilityIdentifier("replay.length")
            }
            Spacer(minLength: 0)
            primaryButton("square.and.arrow.down", title: Text("Save Replay", bundle: .module))
                .disabled(model.phase != .ready).accessibilityIdentifier("replay.save")
        }
    }

    private var selectedClipTitle: Text {
        model.clipLength.map { Text(verbatim: lengthName($0)) } ?? Text("All available", bundle: .module)
    }

    @ViewBuilder private var clipLengthControl: some View {
        if model.clipLengths.isEmpty || model.phase == .saving {
            selectedClipTitle
        } else {
            Menu {
                Picker(selection: Binding(get: { model.clipLength }, set: { model.clipLength = $0 })) {
                    Text("All available", bundle: .module).tag(ReplayDuration?.none)
                    ForEach(model.clipLengths) { length in
                        Text(verbatim: lengthName(length)).tag(Optional(length))
                    }
                } label: {
                    Text("Length for this clip", bundle: .module)
                }
                .pickerStyle(.inline)
            } label: { selectedClipTitle }
            .menuStyle(.borderlessButton)
        }
    }

    private func primaryButton(_ symbol: String, title: Text) -> some View {
        Button(action: model.performPrimaryAction) {
            HStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 12, weight: .semibold)).foregroundStyle(.tint)
                    .accessibilityHidden(true)
                title.font(Font(Theme.Typeface.label(size: 13, weight: .semibold) as CTFont))
            }
            .padding(.horizontal, 11).frame(height: 30).contentShape(Capsule())
        }
        .buttonStyle(LauncherButtonStyle(cornerRadius: 15, filled: true))
        .fixedSize()
        .keyboardShortcut(.defaultAction)
    }

    private func notice(_ message: String, warning: Bool) -> some View {
        Label { Text(verbatim: message) } icon: {
            Image(systemName: warning ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(Color(nsColor: warning ? .systemOrange : .systemGreen))
        }
        .font(.system(size: 11.5, weight: .medium)).fixedSize(horizontal: false, vertical: true)
    }

    private func lengthName(_ length: ReplayDuration) -> String {
        Duration.seconds(length.rawValue).formatted(.units(allowed: [.minutes, .seconds], width: .wide).locale(locale))
    }

    private var quickSaveSetup: some View {
        let length = model.quickSaveDuration.limited(to: model.duration)
        let compact = Duration.seconds(length.rawValue).formatted(.units(allowed: [.minutes, .seconds], width: .abbreviated).locale(locale))
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Menu {
                    Picker(selection: Binding(get: { model.quickSaveDuration.limited(to: model.duration) }, set: model.chooseQuickSaveDuration)) {
                        ForEach(model.duration.quickSliceOptions) { length in
                            Text(verbatim: lengthName(length)).tag(length)
                        }
                    } label: {
                        Text("Quick save length", bundle: .module)
                    }
                    .pickerStyle(.inline)
                } label: {
                    Label { Text("Quick save: \(compact)", bundle: .module) } icon: { Image(systemName: "keyboard") }
                }
                .menuStyle(.borderlessButton).font(labelFont)
                .fixedSize()
                .help(Text("Save without opening the panel", bundle: .module))
                .accessibilityLabel(Text("Quick save length", bundle: .module))
                .accessibilityValue(Text(verbatim: lengthName(length)))
                Spacer(minLength: 0)
                ShortcutRecorder(for: shortcutName) { _ in }
                    .resolvingConflicts(customShortcuts: model.customShortcuts)
                    .capsule { recordingShortcut = $0 }
                    .fixedSize()
                    .modifier(ShortcutCapsuleSurface(recording: recordingShortcut))
                    .accessibilityLabel(Text("Quick save shortcut", bundle: .module))
                    .accessibilityIdentifier("replay.quickSaveShortcut")
                    .help(Text("Press a shortcut for \(CaptureShortcut.saveReplay.title), Delete to clear, or Escape to cancel", bundle: .module))
            }
            .frame(minHeight: 27)
        }
    }

    private var displayMenu: some View {
        Menu {
            ForEach([ReplayTargetMode.activeDisplay, .primaryDisplay]) { mode in
                Button {
                    model.onSelectTargetMode?(mode)
                } label: {
                    if model.targetMode == mode { Label { displayTitle(mode) } icon: { Image(systemName: "checkmark") } }
                    else { displayTitle(mode) }
                }
            }
            if !model.displays.isEmpty {
                Divider()
                ForEach(model.displays) { display in
                    Button {
                        model.onToggleDisplay?(display)
                    } label: {
                        if display.isSelected { Label(display.name, systemImage: "checkmark") }
                        else { Text(verbatim: display.name) }
                    }
                    .disabled(display.isSelected && !model.hasDisconnectedDisplays && model.displays.filter(\.isSelected).count == 1)
                }
            }
            if model.hasDisconnectedDisplays {
                Divider()
                Button { model.onForgetDisconnected?() } label: {
                    Text("Forget Disconnected Displays", bundle: .module)
                }
            }
        } label: {
            Label { displayTitle(model.targetMode) } icon: { Image(systemName: "display") }
                .lineLimit(1)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help(Text("Choose which displays to buffer", bundle: .module))
        .accessibilityIdentifier("replay.displays")
        .confirmationDialog(Text("Change replay displays?", bundle: .module), isPresented: Binding(
            get: { model.pendingDisplayChange != nil },
            set: { if !$0 { model.pendingDisplayChange = nil } }
        ), titleVisibility: .visible, presenting: model.pendingDisplayChange) { change in
            Button(role: .destructive, action: change) { Text("Change Displays", bundle: .module) }
            Button(role: .cancel) {} label: { Text("Cancel", bundle: .module) }
                .keyboardShortcut(.defaultAction)
        } message: { _ in
            Text("Unsaved replay from a display you stop buffering will be lost. Cancel and save a clip first to keep it.", bundle: .module)
        }
    }

    private func displayTitle(_ mode: ReplayTargetMode) -> Text {
        var title = mode.titleResource
        title.locale = locale
        return Text(title)
    }

    private func latestClip(_ clip: ReplayRecentClip) -> some View {
        HStack(spacing: 8) {
            Button {
                model.onDismiss?()
                model.onOpenClip?(clip.id)
            } label: {
                HStack(spacing: 9) {
                    Group {
                        if let image = model.thumbnails[clip.id] {
                            Image(nsImage: image).resizable().scaledToFill()
                        } else {
                            Image(systemName: "film").foregroundStyle(.secondary)
                        }
                    }
                    .frame(width: 48, height: 30)
                    .background(Color(cgColor: Theme.ChipFill.hoverColor(dark: scheme == .dark, contrast: contrast == .increased)))
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(
                        Color(cgColor: Theme.PictureBorder.color(dark: scheme == .dark, contrast: contrast == .increased)),
                        lineWidth: Theme.PictureBorder.width(contrast: contrast == .increased)
                    ))
                    VStack(alignment: .leading, spacing: 2) {
                        if case .success(let message) = model.feedback {
                            notice(message, warning: false)
                        } else {
                            Text("Latest replay", bundle: .module).font(.caption).foregroundStyle(.secondary)
                        }
                        Text(verbatim: "\(clip.title) · \(clip.durationText)").font(labelFont)
                            .lineLimit(1).truncationMode(.middle)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(Text("Open", bundle: .module))
            iconButton("doc.on.doc", title: Text("Copy", bundle: .module)) {
                model.feedback = model.onCopyClip?(clip.id) == true
                    ? .success(String(localized: "Replay copied.", bundle: .module, locale: locale))
                    : .warning(String(localized: "Couldn’t copy", bundle: .module, locale: locale))
            }
            iconButton("folder", title: Text("Show in Finder", bundle: .module)) {
                model.onDismiss?()
                model.onRevealClip?(clip.id)
            }
        }
    }

    private func iconButton(_ image: String, title: Text, filled: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: image).font(.system(size: image == "xmark" ? 10 : 13, weight: .medium))
                .frame(width: 24, height: 24).contentShape(Circle())
        }
        .buttonStyle(LauncherButtonStyle(cornerRadius: 12, filled: filled))
        .foregroundStyle(.secondary)
        .accessibilityLabel(title)
        .help(title)
    }
}
