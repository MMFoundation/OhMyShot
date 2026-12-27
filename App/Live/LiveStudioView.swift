import AppKit
import AVFoundation
import CoreMedia
import Foundation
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
        @Bindable var model = model
        HStack(alignment: .center, spacing: 14) {
            LiveScreen(title: String(localized: "Preview"), scene: model.desk.preview.name,
                       frame: model.previewFrame, active: false, format: model.desk.profile.format)
            VStack(spacing: 12) {
                Button { model.take(duration: 0) } label: {
                    Label(String(localized: "LIVE_CUT", defaultValue: "Cut"), systemImage: "arrow.right").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: [.command])
                Button { model.take(duration: model.seconds) } label: {
                    Text("Dissolve").frame(maxWidth: .infinity)
                }
                .disabled(model.desk.program.current == nil || model.transitioning)
                Picker("Duration", selection: $model.seconds) {
                    ForEach([0.25, 0.5, 1.0, 2.0], id: \.self) { value in
                        Text(Duration.seconds(value), format: .units(allowed: [.seconds], width: .abbreviated,
                                                                     fractionalPart: .show(length: 2))).tag(value)
                    }
                }
                .labelsHidden()
                .controlSize(.small)
            }
            .frame(width: 112)
            .disabled(!model.canTake || (model.work[.streaming] != nil && !model.streaming)
                      || (model.work[.recording] != nil && !model.recording))
            LiveScreen(title: String(localized: "Program"), scene: model.desk.program.current?.name,
                       frame: model.programFrame, active: model.active, format: model.desk.profile.format)
        }
    }
}

private struct LiveScreen: View {
    let title: String
    let scene: String?
    let frame: LiveFrame?
    let active: Bool
    let format: LiveFormat

    var body: some View {
        VStack(spacing: 6) {
            HStack {
                if active { Image(systemName: "dot.radiowaves.left.and.right").foregroundStyle(.red) }
                Text(title).font(.headline)
                Spacer()
                if let scene { Text(verbatim: scene).foregroundStyle(.secondary).lineLimit(1) }
            }
            ZStack {
                Color.black
                if let frame {
                    LiveVideoSurface(frame: frame)
                } else {
                    Text(scene == nil ? String(localized: "Use Cut to put the preview on program.") : String(localized: "Add or reconnect a source."))
                        .foregroundStyle(.white).font(.callout).multilineTextAlignment(.center).padding()
                }
            }
            .aspectRatio(CGFloat(format.width) / CGFloat(format.height), contentMode: .fit)
            .clipShape(.rect(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(active ? Color.red : .secondary.opacity(0.25), lineWidth: active ? 2 : 1) }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(Text(title))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// AVFoundation presents shared buffers directly. The render clock never waits on a slow or occluded window.
struct LiveVideoSurface: NSViewRepresentable {
    let frame: LiveFrame

    final class Surface: NSView {
        let video = AVSampleBufferDisplayLayer()
        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            layer = video
            video.videoGravity = .resizeAspect
        }
        required init?(coder: NSCoder) { fatalError() }
    }

    func makeNSView(context: Context) -> Surface { Surface(frame: .zero) }
    func updateNSView(_ view: Surface, context: Context) {
        let renderer = view.video.sampleBufferRenderer
        if renderer.status == .failed { renderer.flush() }
        guard renderer.isReadyForMoreMediaData else { return }
        var desc: CMVideoFormatDescription?
        var sample: CMSampleBuffer?
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
        guard CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: nil, imageBuffer: frame.buffer, formatDescriptionOut: &desc) == noErr, let desc,
              CMSampleBufferCreateReadyWithImageBuffer(
                allocator: nil, imageBuffer: frame.buffer, formatDescription: desc,
                sampleTiming: &timing, sampleBufferOut: &sample) == noErr, let sample else { return }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) as? [NSMutableDictionary] {
            attachments.first?[kCMSampleAttachmentKey_DisplayImmediately] = true
        }
        renderer.enqueue(sample)
    }
}

private struct LiveFooter: View {
    let model: LiveStudioModel

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 12) {
                if model.recording {
                    Label(duration(model.monitor.movieDuration), systemImage: "record.circle.fill")
                        .foregroundStyle(.red)
                    Text("Recording drops \(model.monitor.movieDrops)")
                } else if let file = model.savedFile {
                    Button { NSWorkspace.shared.activateFileViewerSelecting([file]) } label: {
                        Label("Show Recording", systemImage: "folder")
                    }.buttonStyle(.link)
                }
                if model.streaming {
                    Label(connection, systemImage: "antenna.radiowaves.left.and.right")
                    Text(verbatim: duration(model.monitor.streamDuration))
                    Text("\(model.monitor.kbps) kb/s")
                    Text("Missed \(model.monitor.missedFrames) · Encoder \(model.monitor.encoderDrops) · Network \(model.monitor.networkDrops)")
                    Text("Reconnects \(model.monitor.reconnects)")
                } else if !model.recording {
                    Text("Only Program goes to the outputs. Audio changes take effect immediately.")
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                let format = model.desk.profile.format
                Text(verbatim: "\(format.width) × \(format.height) · \(format.framesPerSecond) fps")
            }
            .monospacedDigit()
            if let notice = model.notice {
                HStack {
                    Label(notice, systemImage: "exclamationmark.triangle")
                    Spacer()
                    Button("Dismiss", systemImage: "xmark") { model.notice = nil }
                        .labelStyle(.iconOnly).buttonStyle(.plain)
                }
            }
        }
        .font(.callout)
        .padding(.horizontal, 16).padding(.vertical, 10)
    }

    private func duration(_ seconds: Double) -> String {
        Duration.seconds(max(0, seconds)).formatted(.time(pattern: .hourMinuteSecond))
    }

    private var connection: String {
        switch model.monitor.connection {
        case .idle, .connecting: String(localized: "Connecting…")
        case .publishing: String(localized: "Live")
        case .reconnecting: String(localized: "Reconnecting…")
        case .failed, .rejected: String(localized: "Disconnected")
        }
    }
}
