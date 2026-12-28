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
                       frame: model.previewFrame, active: false, busy: model.monitor.previewBusy,
                       failed: false, format: model.desk.profile.format)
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
            .frame(minWidth: 112)
            .fixedSize(horizontal: true, vertical: false)
            .disabled(!model.canTake || (model.work[.recording] != nil && !model.recording))
            LiveScreen(title: String(localized: "Program"), scene: model.desk.program.current?.name,
                       frame: model.programFrame, active: model.active, busy: model.monitor.programBusy,
                       failed: model.monitor.renderingFailed, format: model.desk.profile.format)
        }
    }
}

private struct LiveScreen: View {
    let title: String
    let scene: String?
    let frame: LiveFrame?
    let active: Bool
    let busy: Bool
    let failed: Bool
    let format: LiveFormat

    private var placeholder: String {
        if scene == nil { return String(localized: "Use Cut to put the preview on program.") }
        if failed { return String(localized: "Couldn’t render the picture.") }
        if busy { return String(localized: "Rendering is busy. Waiting for a video frame…") }
        return String(localized: "Add or reconnect a source.")
    }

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
                    Text(placeholder)
                        .foregroundStyle(.white).font(.callout).multilineTextAlignment(.center).padding()
                }
            }
            .aspectRatio(CGFloat(format.width) / CGFloat(format.height), contentMode: .fit)
            .clipShape(.rect(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(active ? Color.red : .secondary.opacity(0.25), lineWidth: active ? 2 : 1) }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(Text(title))
            .accessibilityValue(Text(frame == nil ? placeholder : (scene ?? "")))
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
    @State private var details = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                if model.recording {
                    Label(duration(model.monitor.movieDuration), systemImage: "record.circle.fill")
                        .foregroundStyle(.red)
                    Text("Recording drops \(model.monitor.movieDrops)")
                } else if let file = model.savedFile {
                    Button { NSWorkspace.shared.activateFileViewerSelecting([file]) } label: {
                        Label("Show Recording", systemImage: "folder")
                    }.buttonStyle(.link)
                }
                if model.streamSession != nil, let report = model.streamReport {
                    Label(model.streamStatusTitle, systemImage: "antenna.radiowaves.left.and.right")
                        .layoutPriority(1)
                    Text(verbatim: duration(report.elapsed)).help("Session duration")
                    if !model.isPreparingStream {
                        Text("\(report.kbps) kb/s").help("Local send rate")
                        Text("Missed \(report.missedFrames) · Encoder \(report.encoderDrops) · Network \(report.networkDrops)")
                        Text("Reconnects \(report.reconnects)")
                    }
                } else if !model.recording {
                    Text("Only Program goes to the outputs. Audio changes take effect immediately.")
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if let report = model.streamReport {
                    Button("Streaming Statistics", systemImage: "chart.xyaxis.line") { details = true }
                        .labelStyle(.iconOnly).buttonStyle(.plain).help("Streaming Statistics")
                        .popover(isPresented: $details) { LiveStreamReportView(report: report) }
                }
                let format = model.desk.profile.format
                Text(verbatim: "\(format.width) × \(format.height) · \(format.framesPerSecond) fps")
            }
            .monospacedDigit()
            ForEach(LiveStudioModel.Notice.allCases, id: \.self) { scope in
                if let notice = model.notices[scope] {
                    HStack {
                        Label(notice, systemImage: "exclamationmark.triangle")
                        Spacer()
                        Button("Dismiss", systemImage: "xmark") { model.notices[scope] = nil }
                            .labelStyle(.iconOnly).buttonStyle(.plain)
                    }
                }
            }
        }
        .font(.callout)
        .padding(.horizontal, 16).padding(.vertical, 10)
    }

    private func duration(_ seconds: Double) -> String {
        Duration.seconds(max(0, seconds)).formatted(.time(pattern: .hourMinuteSecond))
    }
}
