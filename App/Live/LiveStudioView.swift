import AppKit
import OMSLive
import SwiftUI

struct LiveStudioView: View {
    let model: LiveStudioModel

    var body: some View {
        VStack(spacing: 0) {
            LiveOutputBar(model: model)
                .padding(.horizontal, 16).padding(.vertical, 12)
            Divider()
            LiveScreens(model: model)
                .padding(.horizontal, 16).padding(.vertical, 12)
                .background(.quaternary.opacity(0.45))
            Divider()
            HStack(alignment: .top, spacing: 0) {
                LiveSceneList(model: model).frame(minWidth: 190, idealWidth: 205, maxWidth: 235)
                Divider()
                LiveLayerList(model: model).frame(minWidth: 320, maxWidth: .infinity)
                Divider()
                LiveMixerView(model: model).frame(minWidth: 315, idealWidth: 330, maxWidth: 385)
            }
            .frame(minHeight: 238, idealHeight: 280)
            Divider()
            LiveFooter(model: model)
        }
        .frame(minWidth: 970, minHeight: 660)
        .disabled(model.closing)
    }
}

private struct LiveScreens: View {
    let model: LiveStudioModel

    var body: some View {
        HStack(spacing: 16) {
            LiveScreen(model: model, preview: true)
            LiveTransitionControls(model: model)
            LiveScreen(model: model, preview: false)
        }
    }
}

private struct LiveTransitionControls: View {
    let model: LiveStudioModel

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 10) {
            Button { model.take(duration: 0) } label: {
                Label(String(localized: "LIVE_CUT", defaultValue: "Cut"), systemImage: "arrow.right")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.return, modifiers: [.command])
            Button { model.take(duration: model.seconds) } label: {
                Label("Dissolve", systemImage: "circle.lefthalf.filled")
                    .frame(maxWidth: .infinity)
            }
            .disabled(model.desk.program.current == nil || model.transitioning)
            Picker("Duration", selection: $model.seconds) {
                ForEach([0.25, 0.5, 1.0, 2.0], id: \.self) { value in
                    Text(Duration.seconds(value), format: .units(allowed: [.seconds], width: .abbreviated,
                                                                 fractionalPart: .show(length: 2))).tag(value)
                }
            }
            .controlSize(.small)
            .font(.caption)
            .monospacedDigit()
            .help("Duration")
        }
        .frame(minWidth: 116)
        .fixedSize(horizontal: true, vertical: false)
        .disabled(!model.canTake || (model.work[.recording] != nil && !model.recording))
    }
}

private struct LiveScreen: View {
    let model: LiveStudioModel
    let preview: Bool

    var body: some View {
        let title = preview ? String(localized: "Preview") : String(localized: "Program")
        let scene = preview ? model.desk.preview.name : model.desk.program.current?.name
        let active = !preview && model.hasActivePictureOutput
        let format = model.desk.profile.format
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                if active {
                    LiveOutputIndicators(model: model)
                } else {
                    Image(systemName: preview ? "eye" : "play.rectangle")
                        .foregroundStyle(.tint)
                        .accessibilityHidden(true)
                }
                Text(title).font(.headline).layoutPriority(1)
                Spacer(minLength: 8)
                if let scene {
                    Text(verbatim: scene)
                        .foregroundStyle(.secondary)
                        .truncationMode(.middle)
                        .help(Text(verbatim: scene))
                }
            }
            .lineLimit(1)
            .accessibilityElement(children: .combine)
            LiveMonitorPicture(model: model, preview: preview, scene: scene, title: title)
                .aspectRatio(CGFloat(format.width) / CGFloat(format.height), contentMode: .fit)
                .clipShape(.rect(cornerRadius: 9))
                .overlay {
                    RoundedRectangle(cornerRadius: 9)
                        .strokeBorder(active ? Color.red : .secondary.opacity(0.25), lineWidth: active ? 2 : 1)
                        .allowsHitTesting(false)
                }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// A local recording or an open camera alone must never look like a network broadcast.
private struct LiveOutputIndicators: View {
    let model: LiveStudioModel

    var body: some View {
        HStack(spacing: 5) {
            if model.recording {
                Image(systemName: "record.circle.fill").accessibilityLabel("Local recording").help("Local recording")
            }
            if model.sendingCamera {
                Image(systemName: "video.fill").accessibilityLabel("Virtual Camera").help("Virtual Camera")
            }
            if model.isSendingStreamVideo {
                Image(systemName: "dot.radiowaves.left.and.right").accessibilityLabel("Live").help("Live")
            }
        }
        .foregroundStyle(.red)
        .fixedSize()
    }
}

/// Each monitor observes its own frames. The other monitor and the controls
/// only change when their actual inputs change.
private struct LiveMonitorPicture: View {
    let model: LiveStudioModel
    let preview: Bool
    let scene: String?
    let title: String

    var body: some View {
        let frame = preview ? model.previewFrame : model.programFrame
        Color.black
            .overlay {
                if let frame {
                    LiveVideoSurface(frame: frame)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(Text(title))
                        .accessibilityValue(Text(verbatim: scene ?? ""))
                } else {
                    placeholder
                }
            }
    }

    private var placeholder: some View {
        let status = model.videoStatus
        let busy = preview ? status.previewBusy : status.programBusy
        let failed = !preview && status.renderingFailed
        let symbol: String
        let prompt: String
        if scene == nil {
            symbol = "arrow.right.to.line"
            prompt = String(localized: "Use Cut to put the preview on program.")
        } else if failed {
            symbol = "exclamationmark.triangle"
            prompt = String(localized: "Couldn’t render the picture.")
        } else if busy {
            symbol = "clock"
            prompt = String(localized: "Rendering is busy. Waiting for a video frame…")
        } else {
            symbol = "rectangle.stack.badge.plus"
            prompt = String(localized: "Add or reconnect a source.")
        }
        return ZStack {
            Color(white: 0.115)
            VStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 28, weight: .light))
                    .foregroundStyle(failed ? Color.orange : .white.opacity(0.64))
                    .accessibilityHidden(true)
                Text(prompt)
                    .font(.callout).multilineTextAlignment(.center)
                    .foregroundStyle(.white.opacity(0.88))
            }
            .padding(12)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text(prompt))
    }
}
